"""Following process logs live: `uqs logs -f` and `start -f` (split from stack/logs.py).

The reading, parsing, filtering and printing of single records stay in
stack/logs.py; this is the part that keeps a set of files open and feeds their
new lines through it. It calls `logs.emit` and the rest by module attribute, so
what a caller or test replaces in stack/logs.py is what is used here.
"""

from __future__ import annotations

import io
import queue
import subprocess
import sys
import threading
import time
from collections.abc import Callable, Iterable, Mapping
from pathlib import Path
from types import MappingProxyType
from typing import Any

from uqs import reader
from uqs.paths import UqsError, UqsPaths
from uqs.stack import logs

#: Most lines read from the followers and not yet printed. Past it a pump stops
#: reading, so its follower's pipe fills and the follower waits: a stalled
#: printer (a paused pager, a full stdout) holds a bounded backlog, not every
#: line logged meanwhile (GROWTH3-10, #3346).
MAX_QUEUED_LINES = 10_000


def _pump(stream: Any, out_queue: Any, done: threading.Event, stem: str = "-") -> None:
    """Move `stream`'s lines into `out_queue`, each with its file's name, waiting
    while it is full - until `done`, so a pump blocked on a full queue still ends with
    the command."""
    for line in stream:
        while True:
            try:
                out_queue.put((stem, line), timeout=0.2)
                break
            except queue.Full:
                if done.is_set():
                    return


def _ends_on(f: Path, channels: tuple[str, ...]) -> bool:
    """Whether *f*'s last record is on the channels: where a line with no level goes next."""
    last = [r for r in logs._file_records(f, 200) if not r.get("unleveled")] if channels else []
    return not last or logs._on_channels(last[-1], channels)


def follow_logs(
    paths: UqsPaths,
    procs: str = "all",
    min_level: str | None = None,
    lines: int = 20,
    channels: Iterable[str] | None = None,
) -> None:
    """The last *lines* lines of each matching process's out_/err_ log, merged
    and sorted by time as `uqs logs` prints them, then every line appended,
    live, through the shared loguru logger - Ctrl-C to stop.

    The history is the point of opening it: it used to start at the end of
    every file (`tail -n 0`), so `uqs logs -f` on a quiet process showed
    nothing at all where `uqs logs` showed its last lines, and read as broken.
    The history is read once every follower has its file open, so a line
    written while it is printed is shown - at worst twice, never not at all.
    A process whose log does not exist yet is waited for and read from its
    first line once it appears (#3398).
    """
    procnames = logs.resolve_procnames(paths, procs)
    expected = logs._expected_log_files(paths, procnames)
    files = [f for f in expected if f.is_file()]
    if not files:
        raise UqsError(f"no log yet for {procs} under {paths.log_dir} to follow - start it first")
    logs.min_level_name(min_level)  # refuse a bad --level before following anything
    chosen = logs.channel_names(channels)
    follow_files(
        files,
        min_level,
        awaited=[f for f in expected if f not in files],
        history=lambda: logs._recent_records(files, lines, min_level, chosen),
        channels=chosen,
        shown={f.stem: _ends_on(f, chosen) for f in files},
        await_seconds=None,  # a log that has not appeared is waited for as long as it takes
    )


#: How long `follow_during` waits for a log file the start has not created
#: yet. Generous: a process creates its log as it starts, but a fleet start
#: brings up dozens one after another.
AWAIT_LOG_SECONDS = 60.0


def follow_during(
    paths: UqsPaths,
    procnames: list[str],
    start: Callable[[], None],
    min_level: str | None = None,
) -> None:
    """Follow `procnames`' logs from BEFORE `start` runs, until Ctrl-C.

    The order is the point: following after the start would miss everything
    a process prints while it loads, which for fxpositions1 is forty seconds.

    A log that already exists is the previous run's, followed from its end;
    when the process starts, TorQ points the alias at this run's file and the
    follower (stack/follow.py) moves there and reads it from its first line. A
    log that does not exist yet - a first run, or after `uqs clean` -
    is waited for here and read from its first line once it appears.
    """
    expected = logs._expected_log_files(paths, procnames)
    present = [f for f in expected if f.is_file()]
    awaited = [f for f in expected if not f.is_file()]
    logs.min_level_name(min_level)
    follow_files(present, min_level, awaited=awaited, before=start, await_seconds=AWAIT_LOG_SECONDS)


#: What "from its first line" asks the follower for: every line it holds.
_ALL_LINES = 10**9


#: Longest wait for a follower to say its file is open before the history is
#: read anyway: a follower that cannot start must not hold the command.
READY_SECONDS = 5.0


def _follower(path: Path, from_start: bool) -> list[str]:
    """One file's follower: stack/follow.py, which re-checks what the
    out_/err_<procname>.log alias points at. Not the system `tail -F`: TorQ
    re-points the alias on every start and at the daily roll, and whether a
    `tail` follows it there depends on which `tail` it is - BSD's can stay on
    the file the alias used to name, and the stream goes quiet."""
    lines = _ALL_LINES if from_start else 0
    return [sys.executable, "-m", "uqs.stack.follow", str(lines), str(path), "--ready"]


def _await_ready(stream: Any, ready: threading.Event) -> None:
    """Set `ready` at the follower's first stderr line (or its end), then drain
    the rest so a chatty follower never blocks on a full pipe."""
    for _line in stream:
        ready.set()
    ready.set()


def follow_files(
    present: list[Path],
    min_level: str | None,
    *,
    awaited: list[Path] | None = None,
    before: Callable[[], None] | None = None,
    history: Callable[[], list[dict[str, str]]] | None = None,
    parse: Callable[[str], dict[str, str] | None] = logs.parse_or_keep,
    channels: tuple[str, ...] = (),
    await_seconds: float | None = AWAIT_LOG_SECONDS,
    shown: Mapping[str, bool] = MappingProxyType({}),
) -> None:
    """`shown` is, by file, whether the last record already in it is on the channels."""
    log = logs.log_sink()
    line_queue: queue.Queue[tuple[str, str]] = queue.Queue(maxsize=MAX_QUEUED_LINES)
    tails: list[subprocess.Popen[bytes]] = []
    lock = threading.Lock()
    done = threading.Event()

    def attach(path: Path, from_start: bool) -> threading.Event:
        # Under the lock, and not once `done` is set: a file that appears as
        # the command ends must not leave a tail nobody will terminate.
        ready = threading.Event()
        with lock:
            if done.is_set():
                ready.set()
                return ready
            tail = subprocess.Popen(
                _follower(path, from_start),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            tails.append(tail)
        # lines end at "\n" only: text=True would also break them at a bare "\r" (#3404)
        assert tail.stdout is not None  # PIPE
        lines = io.TextIOWrapper(tail.stdout, encoding="utf-8", errors="replace", newline="\n")
        threading.Thread(
            target=_pump, args=(lines, line_queue, done, path.stem), daemon=True
        ).start()
        threading.Thread(target=_await_ready, args=(tail.stderr, ready), daemon=True).start()
        return ready

    def await_new(pending: list[Path]) -> None:
        deadline = time.monotonic() + (await_seconds if await_seconds is not None else 0)
        while (
            pending and not done.is_set() and (await_seconds is None or time.monotonic() < deadline)
        ):
            for path in [p for p in pending if p.is_file()]:
                pending.remove(path)
                attach(path, from_start=True)
            done.wait(0.2)

    started = [attach(path, from_start=False) for path in present]
    deadline = time.monotonic() + READY_SECONDS
    for ready in started:
        # The history is read only once each follower has its file open at its
        # end: read before, a line written in between was in neither (#3398).
        ready.wait(max(0.0, deadline - time.monotonic()))

    try:
        for rec in history() if history is not None else []:
            logs.emit(log, rec, min_level)  # `history` chose the channels
            reader.check()
        if before is not None:
            before()
        if awaited:
            threading.Thread(target=await_new, args=(list(awaited),), daemon=True).start()
        on = dict(shown)
        while True:
            try:
                stem, line = line_queue.get(timeout=1.0)
            except queue.Empty:  # a quiet process: `| head -1` may still have gone
                reader.check()
                continue
            rec = parse(line)
            if rec is not None and rec.get("unleveled") and rec["procname"] == "-":
                # the process the file is of: q's error and its caret carry none
                rec["procname"] = stem.split("_", 1)[-1]
            if rec is None:
                continue
            if not rec.get("unleveled"):  # one of those goes with the record before it
                on[stem] = logs._on_channels(rec, channels)
            if on.get(stem, True):
                logs.emit(log, rec, min_level)
                reader.check()
    except KeyboardInterrupt:
        pass
    finally:
        done.set()
        with lock:
            for tail in tails:
                tail.terminate()
