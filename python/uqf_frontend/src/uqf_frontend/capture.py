"""Usage-log capture.

``.usage.usage`` rows are flushed to disk and dropped from memory after
``.usage.flushtime`` - **one day** in a standard TorQ stack. So any frontend
view of error or latency history longer than that window is not a query
against a live process; it is a capture pipeline that has to run *before*
the rows are pruned.

The number is worth getting right because it was got wrong here twice, in
both directions. ``code/handlers/logusage.q`` reads
``@[value;`flushtime;0D03]`` - three hours - and that line is what earlier
comments in this package quoted. But it is a FALLBACK for a value already
defined, and ``config/settings/default.q`` defines ``flushtime:1D00``
first, so the fallback never fires. Measured on three running processes:
one day. Query ``.usage.flushtime`` rather than assuming either figure - a
deployment may override it again.

Getting this wrong is unrecoverable in a way most bugs are not: if capture is
added later, the history in between is simply gone. That is why B2 builds it
rather than deferring it with the views that read it.

The design is deliberately dull: a watermark of the newest row captured, a
fetch of everything strictly newer, an append to a sink, then the watermark
advances - and only after the append succeeds, so a failed write is retried
rather than skipped. That ordering is the same publish-before-checkpoint rule
the ETL framework follows for cursors.
"""

from __future__ import annotations

import json
import logging
import re
import threading
import time
from collections import Counter
from collections.abc import Callable, Iterator
from dataclasses import dataclass, field
from datetime import UTC, date, datetime, timedelta
from pathlib import Path
from typing import Any, Protocol, runtime_checkable

from uqf_frontend import ops
from uqf_frontend.config import DEFAULT_CAPTURE_INTERVAL, DEFAULT_CAPTURE_RETENTION_DAYS
from uqf_frontend.fleet import Fleet

log = logging.getLogger(__name__)

#: Rows to pull per process per pass. A bound rather than "everything",
#: because an unbounded fetch against a busy process is how a capture job
#: becomes the reason the process is slow.
DEFAULT_BATCH = 50_000


@runtime_checkable
class Sink(Protocol):
    """Where captured rows go. Append-only by contract."""

    def append(self, process: str, rows: list[dict[str, Any]]) -> None: ...

    def last_watermark(self, process: str) -> int | None:
        """The ``time_ns`` of the newest row already appended for `process`,
        or None - what a new :class:`UsageCapture` resumes from (#2413)."""
        ...

    def rows_at(self, process: str, stamp: int) -> list[dict[str, Any]]:
        """The rows already appended for `process` whose ``time_ns`` is
        `stamp` - the newest, so the last rows of the archive. What a resumed
        capture leaves out when it fetches that instant again (RACES-5)."""
        ...

    def rows_since(self, process: str, stamp: int) -> list[dict[str, Any]]:
        """The rows already appended for `process` whose ``time_ns`` is at least
        `stamp` - what a capture re-reading an overlap leaves out (#3516)."""
        ...


class JsonlSink:
    """Append rows as JSON Lines, one file per process, rotated daily.

    JSONL because it is append-only by nature: a partial write damages one
    line rather than the file, and a reader can skip it.

    ROTATION (GROWTH3-12). Each process's rows go to ``usage-<process>.jsonl``.
    The first append on a later UTC day than that file was last written renames
    it to ``usage-<process>.<YYYYMMDD>.jsonl``, its own last day, and removes
    every rotated day older than ``retention_days``. Most rows on an idle stack
    are the frontend's own probes, so an archive kept whole grew with uptime
    (about 140 MB a day for 20 processes) whether anyone used the stack or not.
    The resume path reads the newest file first and an older one only when the
    newer holds no complete row, or ends inside the instant it is asked about.
    """

    def __init__(
        self, directory: Path, retention_days: int = DEFAULT_CAPTURE_RETENTION_DAYS
    ) -> None:
        self._dir = directory
        self._retention_days = retention_days

    def _active(self, process: str) -> Path:
        return self._dir / f"usage-{process}.jsonl"

    def _rotated(self, process: str) -> list[Path]:
        """`process`'s rotated days, newest first."""
        found = []
        for path in self._dir.glob(f"usage-{process}.*.jsonl"):
            named = _ROTATED.fullmatch(path.name)
            if named and named["process"] == process:
                found.append((named["day"], int(named["n"] or 0), path))
        return [path for _, _, path in sorted(found, reverse=True)]

    def _chain(self, process: str) -> list[Path]:
        """Every archive file of `process`, newest first: the active one, then each day."""
        active = self._active(process)
        return ([active] if active.is_file() else []) + self._rotated(process)

    def rotate(self, process: str, today: date | None = None) -> None:
        """Rotate `process`'s active file when it was last written before `today`
        (UTC), then remove every rotated day older than the retention."""
        today = today or datetime.now(UTC).date()
        active = self._active(process)
        try:
            written = datetime.fromtimestamp(active.stat().st_mtime, UTC).date()
        except FileNotFoundError:
            written = None
        if written is not None and written < today:
            stem = f"usage-{process}.{written:%Y%m%d}"
            target = self._dir / f"{stem}.jsonl"
            n = 0
            while target.exists():
                n += 1
                target = self._dir / f"{stem}.{n}.jsonl"
            active.rename(target)
        oldest = (today - timedelta(days=self._retention_days)).strftime("%Y%m%d")
        for path in self._rotated(process):
            named = _ROTATED.fullmatch(path.name)
            if named and named["day"] < oldest:
                path.unlink(missing_ok=True)

    def append(self, process: str, rows: list[dict[str, Any]]) -> None:
        if not rows:
            return
        self._dir.mkdir(parents=True, exist_ok=True)
        self.rotate(process)
        path = self._active(process)
        torn = _ends_torn(path)
        # One write of the whole batch, its torn-line repair first: a process
        # killed part-way through a row-at-a-time loop left the archive ending
        # inside a group of rows sharing one time_ns (RACES-5). A cut can
        # still fall anywhere; UsageCapture resumes AT the archive's newest
        # instant and leaves out the rows `rows_at` finds there.
        text = "".join(json.dumps(row, default=str) + "\n" for row in rows)
        with path.open("a", encoding="utf-8") as fh:
            # End the torn line first: last_watermark skipped it so its row
            # is fetched again, and written straight after the partial bytes
            # that row would be lost inside them (#2584).
            fh.write(("\n" if torn else "") + text)

    def last_watermark(self, process: str) -> int | None:
        """The last complete line's ``time_ns``: ``USAGE_SINCE`` returns rows
        in time order, so the archive's last row is the newest captured. Read
        from the end, so an archive of any size costs one chunk; a torn last
        line - a write cut short - is skipped, and its row fetched again. An
        active file with no complete row falls back to the newest rotated day."""
        for path in self._chain(process):
            for line in _lines_from_end(path):
                stamp = _time_ns(line)
                if stamp is not None:
                    return stamp
        return None

    def rows_at(self, process: str, stamp: int) -> list[dict[str, Any]]:
        """The archive's last complete rows whose ``time_ns`` is `stamp`.
        Read from the end, as last_watermark reads, until a row is older -
        across into the previous day when an instant straddles a rotation."""
        found: list[dict[str, Any]] = []
        for path in self._chain(process):
            for line in _lines_from_end(path):
                seen = _time_ns(line)
                if seen is None:
                    continue
                if seen != stamp:
                    return found
                found.append(json.loads(line))
        return found

    def rows_since(self, process: str, stamp: int) -> list[dict[str, Any]]:
        """The archive's rows whose ``time_ns`` is at least `stamp`, read from
        the end until a row is more than `_SKEW_NS` older: after a clock goes
        back the archive is no longer in time order, so the first older row is
        not the edge (#3516)."""
        found: list[dict[str, Any]] = []
        for path in self._chain(process):
            for line in _lines_from_end(path):
                seen = _time_ns(line)
                if seen is None:
                    continue
                if seen < stamp - _SKEW_NS:
                    return found
                if seen >= stamp:
                    found.append(json.loads(line))
        return found


#: A rotated day of one process's archive: usage-<process>.<YYYYMMDD>[.<n>].jsonl.
_ROTATED = re.compile(r"usage-(?P<process>.+)\.(?P<day>\d{8})(?:\.(?P<n>\d+))?\.jsonl")


def _lines_from_end(path: Path) -> Iterator[bytes]:
    """`path`'s lines, last first, read a chunk at a time from the end; nothing
    for a file that is not there."""
    try:
        fh = path.open("rb")
    except FileNotFoundError:
        return
    with fh:
        pos = fh.seek(0, 2)
        tail = b""
        while pos > 0:
            step = min(_TAIL_CHUNK, pos)
            pos -= step
            fh.seek(pos)
            tail = fh.read(step) + tail
            lines = tail.split(b"\n")
            # the first piece may be the end of a line that starts earlier
            tail = lines[0] if pos > 0 else b""
            yield from reversed(lines if pos == 0 else lines[1:])


#: How far back a process's clock goes when daylight saving ends, and so how much of
#: its recent log a capture re-reads on a day the clock changes (#3516).
CLOCK_BACK_NS = 3600 * 1_000_000_000
#: How far past that an archive's order is read for an edge (`rows_since`).
_SKEW_NS = 2 * CLOCK_BACK_NS


def clock_changed_lately(now: float | None = None) -> bool:
    """Whether this host's clock changed its UTC offset in the last day - the
    days a `-localtime 1` process's log can run backwards (#3516). A day, not
    the hour of the change: a capture that was down through the repeated hour
    must still read it back when it returns."""
    at = time.time() if now is None else now
    return (
        datetime.fromtimestamp(at).astimezone().utcoffset()
        != datetime.fromtimestamp(at - 86400).astimezone().utcoffset()
    )


def _key(row: dict[str, Any]) -> str:
    """A row as one comparable text: what it is archived as, keys sorted."""
    return json.dumps(row, default=str, sort_keys=True)


def _ends_torn(path: Path) -> bool:
    """Does *path* end part-way through a line - a write cut short?"""
    try:
        with path.open("rb") as fh:
            if fh.seek(0, 2) == 0:
                return False
            fh.seek(-1, 2)
            return fh.read(1) != b"\n"
    except FileNotFoundError:
        return False


#: How much of a JSONL archive's end `last_watermark` reads at a time.
_TAIL_CHUNK = 64 * 1024


def _time_ns(line: bytes) -> int | None:
    """One archived row's ``time_ns``, or None for a torn or foreign line."""
    try:
        stamp = json.loads(line).get("time_ns")
        return None if stamp is None else int(stamp)
    except ValueError, TypeError, AttributeError:
        return None


class MemorySink:
    """A :class:`Sink` for tests."""

    def __init__(self) -> None:
        self.rows: dict[str, list[dict[str, Any]]] = {}
        self.fail_on: set[str] = set()

    def append(self, process: str, rows: list[dict[str, Any]]) -> None:
        if process in self.fail_on:
            raise OSError(f"simulated sink failure for {process}")
        self.rows.setdefault(process, []).extend(rows)

    def last_watermark(self, process: str) -> int | None:
        stamps = [int(r["time_ns"]) for r in self.rows.get(process, []) if "time_ns" in r]
        return max(stamps, default=None)

    def rows_at(self, process: str, stamp: int) -> list[dict[str, Any]]:
        return [r for r in self.rows.get(process, []) if r.get("time_ns") == stamp]

    def rows_since(self, process: str, stamp: int) -> list[dict[str, Any]]:
        return [r for r in self.rows.get(process, []) if int(r.get("time_ns", stamp - 1)) >= stamp]


@dataclass
class CaptureResult:
    """What one pass did, per process."""

    captured: dict[str, int] = field(default_factory=dict)
    failed: dict[str, str] = field(default_factory=dict)

    @property
    def total(self) -> int:
        return sum(self.captured.values())


class UsageCapture:
    """Captures each process's usage log into a sink before it is pruned.

    The watermark is a q LONG - the newest captured row's ``time`` as
    nanoseconds since 2000.01.01, which is what ``"j"$`` makes of a timestamp
    - and it is held, compared and sent as that long from end to end. It is
    never a ``datetime``: kola hands a timestamp column back as a Python
    ``datetime``, which keeps microseconds, and ``.usage.usage.time`` is
    ``.z.p`` with a nanosecond tail. A watermark that went through
    ``datetime`` was up to 999 ns before the row it came from, so that row
    was "newer than the watermark" again on every sweep and was appended to
    the sink once per interval (#1316). ``USAGE_SINCE`` returns the long per
    row as ``time_ns`` so nothing here has to reconstruct it.
    """

    #: Epoch for a process never captured before: 1970.01.01 as a q long
    #: (nanoseconds since 2000.01.01, so negative). Deliberately far in the
    #: past so the first pass takes whatever is currently in memory.
    EPOCH = -946_684_800_000_000_000

    def __init__(
        self,
        fleet: Fleet,
        sink: Sink,
        *,
        batch: int = DEFAULT_BATCH,
        clock_changed: Callable[[], bool] = clock_changed_lately,
    ) -> None:
        self._fleet = fleet
        #: Asked every pass: on a day the clock changes the pass re-reads an hour (#3516).
        self._clock_changed = clock_changed
        self._sink = sink
        self._batch = batch
        self._watermarks: dict[str, int] = {}
        #: Per process resumed from the sink: the rows it already holds at its
        #: newest instant, as `_key`s, to leave out of the first pass.
        self._archived: dict[str, Counter[str]] = {}

    def watermark(self, process: str) -> int:
        """The newest row captured for `process`: this object's own, or - the
        first time it is asked, as after an API restart - the sink's, so a
        restart does not append every row still in memory again (#2413).

        Resumed from the sink, it is one before the archive's newest instant
        (RACES-5): a capture killed mid-append may have written only some of
        the rows sharing that instant, and resuming strictly after it lost
        the rest. That instant is fetched again, and the rows the archive
        already holds there are left out (`_unarchived`)."""
        if process not in self._watermarks:
            recovered = self._sink.last_watermark(process)
            if recovered is None:
                self._watermarks[process] = self.EPOCH
            else:
                self._watermarks[process] = recovered - 1
                self._archived[process] = Counter(
                    _key(r) for r in self._sink.rows_at(process, recovered)
                )
        return self._watermarks[process]

    def _unarchived(
        self, process: str, rows: list[dict[str, Any]], held: Counter[str] | None = None
    ) -> list[dict[str, Any]]:
        """`rows` without those the archive already held - when this capture
        resumed, or over an overlap (`held`) - each one once, so two identical
        rows fetched where one was archived still append the other."""
        held = held if held is not None else self._archived.get(process)
        if not held:
            return rows
        # a copy: the count is spent only when the pass is - `_advance` drops it. A
        # pass whose append fails keeps the watermark, so the next fetches the
        # instant again and must leave out the same rows (E11)
        archived = Counter(held)
        kept = []
        for row in rows:
            key = _key(row)
            if archived[key] > 0:
                archived[key] -= 1
            else:
                kept.append(row)
        return kept

    def capture_once(self) -> CaptureResult:
        """One pass over the fleet. Safe to call repeatedly.

        A process whose sink write fails keeps its old watermark, so the next
        pass retries the same rows rather than losing them. A row exactly at
        the watermark is never re-fetched, because ``USAGE_SINCE`` filters
        strictly greater on the same long the watermark was taken from - so a
        successful pass is idempotent, and a pass after a successful pass
        with nothing new on the process captures nothing.
        """
        result = CaptureResult()

        for process in self._fleet.processes:
            # A local clock that goes back makes the rows of the repeated hour older
            # than the watermark, so q's strictly-newer filter never returns them.
            # On a day the clock changes, an hour before the watermark is read again
            # and the rows the sink holds - by their whole content - are left out (#3516).
            held: Counter[str] | None = None
            since, limit = self.watermark(process), self._batch
            if self._clock_changed():
                since -= CLOCK_BACK_NS
                held = Counter(_key(r) for r in self._sink.rows_since(process, since))
                limit += sum(held.values())
            proc_result = self._fleet.one(process, ops.USAGE_SINCE, since, limit)
            if not proc_result.ok:
                result.failed[proc_result.process] = proc_result.error or "unreachable"
                continue
            # As a route sends them (FRONT3-2): a timestamp as UTC text to the
            # nanosecond. Archived raw, kola's datetime was written naive and
            # to the microsecond, and rows of one microsecond read as one.
            fetched = ops._wired_rows(proc_result.value)
            rows = self._unarchived(proc_result.process, fetched, held)
            if not rows:
                self._advance(proc_result.process, fetched)
                result.captured[proc_result.process] = 0
                continue
            try:
                self._sink.append(proc_result.process, rows)
            except Exception as exc:
                result.failed[proc_result.process] = f"sink write failed: {exc}"
                continue
            self._advance(proc_result.process, fetched)
            result.captured[proc_result.process] = len(rows)

        return result

    def _advance(self, process: str, fetched: list[dict[str, Any]]) -> None:
        """Move `process`'s watermark past `fetched`, once it is all in the
        sink (publish, then acknowledge). From time_ns, the long q compared
        against - never from `time`, which lost its nanoseconds on the way
        into Python. The rows the archive held at resume matter only to the
        first pass past them."""
        before = self.watermark(process)
        self._watermarks[process] = max(
            (int(r["time_ns"]) for r in fetched if r.get("time_ns") is not None),
            default=self.watermark(process),
        )
        # never back: an overlap's rows are older than the watermark (#3516)
        self._watermarks[process] = max(self._watermarks[process], before)
        self._archived.pop(process, None)


class CaptureScheduler:
    """Runs a :class:`UsageCapture` on a fixed interval, in a daemon thread.

    WHY THIS EXISTS AT ALL. ``capture_once`` was written, tested and called
    by nothing. Capture is the one requirement whose failure is invisible
    while it is failing - a view of the last day looks exactly like
    a view of everything, right up to the day someone asks about yesterday -
    which is why the requirements call it "the trap" and why the pipeline
    needs a thing that actually runs it rather than a README line saying it
    could be run.

    A THREAD, not an asyncio task: ``capture_once`` is synchronous and
    blocking (kola IPC, one round trip per process), so on the event loop it
    would stall every request for the length of a fleet sweep. It is a
    daemon thread so that it can never hold the process open at shutdown.

    THE CLOCK AND THE SLEEP ARE INJECTABLE, which is what makes the B2 gate
    runnable: a test advances a fake clock past the flush window and asserts
    the rows were captured before they would have been pruned, with no real
    time passing.
    """

    def __init__(
        self,
        capture: UsageCapture,
        *,
        interval_seconds: float = DEFAULT_CAPTURE_INTERVAL,
        sleep: Callable[[float], None] | None = None,
        on_result: Callable[[CaptureResult], None] | None = None,
    ) -> None:
        if interval_seconds <= 0:
            raise ValueError("interval_seconds must be positive")
        self._capture = capture
        self._interval = interval_seconds
        self._sleep = sleep or time.sleep
        self._on_result = on_result
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None

    @property
    def running(self) -> bool:
        return self._thread is not None and self._thread.is_alive()

    def run_once(self) -> CaptureResult:
        """One pass, with failures reported rather than raised.

        A sweep that throws must not kill the loop: the next interval is the
        retry, and a capture that stopped silently is the failure mode this
        class exists to prevent.
        """
        try:
            result = self._capture.capture_once()
        except Exception as exc:  # noqa: BLE001 - a sweep must never kill the loop
            log.warning("usage capture failed: %s", exc)
            result = CaptureResult()
            result.failed["*"] = str(exc)
        if self._on_result is not None:
            self._on_result(result)
        return result

    def _loop(self) -> None:
        while not self._stop.is_set():
            self.run_once()
            # Event.wait, not sleep: a stop during the interval is acted on
            # at once rather than after up to a full period.
            if self._stop.wait(self._interval):
                return

    def start(self) -> None:
        """Begin capturing. Captures immediately, then every interval - the
        first sweep is the one that matters most after a restart, since
        whatever accumulated while the API was down is still within the
        window only for a while.
        """
        if self.running:
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, name="uqf-usage-capture", daemon=True)
        self._thread.start()

    def stop(self, timeout: float = 5.0) -> None:
        """Stop and wait for the current sweep to finish."""
        self._stop.set()
        thread = self._thread
        if thread is not None:
            thread.join(timeout)
        self._thread = None
