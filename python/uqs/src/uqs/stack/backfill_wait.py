"""`uqs job backfill --wait`: following a launched backfill to its outcome.

Apart from stack/backfill.py, which launches it, because waiting is the
half that reads status files and the process listing rather than starting
anything (#637, #768).
"""

from __future__ import annotations

import json
import time
from collections.abc import Callable
from datetime import UTC, date, datetime, timedelta
from datetime import time as day_time

from uqs.generated import q_facts
from uqs.generated.q_facts import (
    STATUS_FILE_PREFIX,
    STATUS_FILE_SUFFIX,
    STATUS_SUCCESS_STATES,
    STATUS_TERMINAL_STATES,
)
from uqs.liveness import process_gone
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive, runs


def _ns_stamp(value: str) -> datetime:
    """A q timestamp from JSON (nanoseconds, no offset, UTC) as a datetime."""
    stamp, _, fraction = value.partition(".")
    return datetime.fromisoformat(f"{stamp}.{(fraction or '0')[:6].ljust(6, '0')}").replace(
        tzinfo=UTC
    )


#: How long after launch a process with no status for this run is given
#: before its absence means it died: torq.sh returns as soon as it has forked,
#: and the worker writes its first status only once the tree has loaded.
STARTUP_GRACE = timedelta(seconds=30)


def wait_for_outcome(
    paths: UqsPaths,
    procname: str,
    source_version: str,
    range_from: datetime,
    range_to: datetime,
    launched_at: datetime,
    *,
    base_port: int | None = None,
    poll_seconds: float = 2.0,
    sleep: Callable[[float], None] = time.sleep,
    now: Callable[[], datetime] = lambda: datetime.now(UTC),
    is_up: Callable[[], bool] | None = None,
    mode: str | None = None,
    live_edge: bool = False,
) -> tuple[str, int, str]:
    """Follow the process's status file to its outcome: (state, exit code, error).

    `uqs job backfill` returns once torq.sh has STARTED the process, so its own
    exit code says only that. This waits for what the worker reports - the
    same file the Airflow sensor reads, with the sensor's rules: a file for
    another run (version, range, or written before this launch) is not this
    one's; a state q's worker exits 0 for (`idle`/`completed`) exits 0, any
    `stopped` (an operator stopped the run between two windows) the stop code; any
    other terminal state (`failed`) 1; and a `starting`/`running` file whose
    process is gone on this host is `abandoned`, 1, because it will never be
    written again. The state sets are q's own, generated into
    uqs.generated.q_facts (#1362), so a state q adds cannot read as
    abandoned. The error is the file's own - why a `failed` run failed, e.g.
    which reactions it left owed (#632) - and "" otherwise.

    A process that dies before it writes any status for this run - the tree
    fails to load, the HDB root is missing, the claim is refused - is
    `abandoned` too (#768): once STARTUP_GRACE has passed with no status for
    this run, the process listing is asked whether it is still up, and if it
    is not, the wait ends rather than polling an absent file forever.

    `mode`, when the launch named one, is the sensor's mode check (#3194,
    TWINS-10): a file recording another mode - a rehearsal's `completed` - is
    not this run's. Left None, the worker resolved the mode from its own
    configuration, and the file is judged on the rest.

    A file a LATER run of the worker has rewritten since the launch - the next DAG run, a
    relaunch - no longer holds this run's outcome, so it is read from the run ledger, which
    keeps every run (`_from_ledger`; X01). Left alone, the wait took the run for abandoned.

    A process found gone is not taken as abandoned on the file read before the
    check: it may have written its outcome and exited in between, so the file
    is read again first (RACES-7).

    An `idle`/`completed` file whose `clipped_to` falls short of range_to exits
    1, with the file's own state and an error saying so - the sensor's FAILURE
    (#3317): the plan stopped where the source stops vouching for its data, so
    the rest of the range is not covered, and exit 0 would tell a script
    chaining on it that the range is there.

    `live_edge` is a range that ends at the launch's own now (`--last`): an HDB-writing
    worker is always clipped at the launch day's midnight, the live day not being its to
    write, so a clip there is all there was to do, not a gap - and a scheduled `--last` run would
    otherwise end failing every day (#3501). A clip anywhere earlier is still a gap.
    """
    path = runs.status_dir(paths) / f"{STATUS_FILE_PREFIX}{procname}{STATUS_FILE_SUFFIX}"
    if is_up is None:

        def is_up() -> bool:
            return procname in alive.running(paths, base_port)

    def this_run() -> dict | None:
        try:
            status = json.loads(path.read_text())
        except OSError, ValueError:
            return None
        ours = _is_this_run(status, source_version, range_from, range_to, launched_at, mode)
        return status if ours else None

    def later_run() -> dict | None:
        """The file when a LATER run of this worker has rewritten it since this launch."""
        try:
            status = json.loads(path.read_text())
            written = _ns_stamp(status["updated_at"])
        except OSError, ValueError, KeyError:
            return None
        return status if written >= launched_at.astimezone(UTC) else None

    live = launched_at.astimezone(UTC).date() if live_edge else None
    asked: str | None = None
    while True:
        status = this_run()
        if status is None and (later := later_run()) is not None:
            if (stamp := str(later["updated_at"])) != asked:  # one ledger read per rewrite
                asked = stamp
                found = _from_ledger(
                    paths, procname, source_version, range_from, range_to, launched_at, later
                )
                if found is not None:
                    return found
        if status is None and now() - launched_at >= STARTUP_GRACE and not is_up():
            # It may have written its outcome and exited since the read above.
            status = this_run()
            if status is None:
                return (
                    "abandoned",
                    1,
                    "its process exited without recording an outcome for this run - "
                    f"see `uqs logs {procname}`",
                )
        if status is not None and (outcome := _outcome(status, live)) is not None:
            return outcome
        if status is not None and _writer_gone(status):
            # It may have written its outcome and exited since the read above.
            again = this_run()
            if again is not None and (outcome := _outcome(again, live)) is not None:
                return outcome
            return "abandoned", 1, "its process is gone and it never recorded an outcome"
        if status is not None and (late := past_deadline(status, now())):
            # still `running after its max_duration: stuck inside a window, where q never
            # looks at it. Reported, not killed: a kill mid-window can leave a lock half
            # taken (#3601)
            return "past_deadline", 1, late
        sleep(poll_seconds)


def _from_ledger(
    paths: UqsPaths,
    procname: str,
    source_version: str,
    range_from: datetime,
    range_to: datetime,
    launched_at: datetime,
    later: dict,
) -> tuple[str, int, str] | None:
    """This run's outcome from the run ledger, once the status file names a later run.

    The file is one per process and every run rewrites it; the ledger keeps every run. The
    run is the first of this process, release and range that began after the launch. None
    when the ledger cannot be read or holds no such run: the file's rules go on.

    The ledger records how a run ended and its window counts, not where the plan clipped the
    range (`clipped_to`), and `idle` and `stopped` say less than the file did. So it vouches
    for success only when every window of the range was run and none failed: anything else is
    `superseded`, non-zero, with the ledger's own words - never a success for a range it
    cannot show covered.
    """
    try:
        rows = runs.history(paths)
    except UqsError:
        return None
    ours = [
        r
        for r in rows
        if r.get("process") == procname
        and runs.untagged(str(r.get("source_version") or "")) == source_version
        and _same_range(r, range_from, range_to)
        and _began_at(r) >= launched_at.astimezone(UTC)
    ]
    if not ours:
        return None
    mine = min(ours, key=_began_at)
    if _fully_run(mine, range_from, range_to):
        return "completed", 0, ""
    counts = ", ".join(
        f"{k.removeprefix('windows_')} {mine[k]}"
        for k in ("windows_planned", "windows_completed", "windows_failed")
        if mine.get(k) is not None
    )
    return (
        "superseded",
        1,
        f"superseded by run {later.get('run_id') or later.get('range_from')}; this run's "
        f"outcome per the ledger: {mine.get('status')}"
        + (f" ({counts})" if counts else "")
        + " - the ledger cannot show its whole range covered; see `uqs job runs show "
        f"{mine['run_id']}`",
    )


def _began_at(row: dict) -> datetime:
    try:
        return runs.ledger_moment(str(row["started_at"]))
    except KeyError, ValueError:
        return datetime.max.replace(tzinfo=UTC)


def _same_range(row: dict, range_from: datetime, range_to: datetime) -> bool:
    try:
        return runs.ledger_moment(str(row["range_from"])) == range_from.astimezone(UTC) and (
            runs.ledger_moment(str(row["range_to"])) == range_to.astimezone(UTC)
        )
    except KeyError, ValueError:
        return False


def _fully_run(row: dict, range_from: datetime, range_to: datetime) -> bool:
    """Whether the ledger shows every window of the range run, none failed: completed, and
    as many windows planned and completed as the range holds at the run's width."""
    try:
        planned, done = int(row["windows_planned"]), int(row["windows_completed"])
        width = _timespan(str(row["width"]))
    except KeyError, TypeError, ValueError:
        return False
    span = range_to - range_from
    return (
        row.get("status") == "completed"
        and not int(row.get("windows_failed") or 0)
        and planned == done > 0
        and width > timedelta(0)
        and (planned - 1) * width < span <= planned * width  # the last window may be short
    )


def _timespan(text: str) -> timedelta:
    """A q timespan as the ledger's JSON spells it: `1D00:00:00.000000000`."""
    days, _, clock = text.partition("D")
    hours, minutes, seconds = clock.split(":")
    whole, _, fraction = seconds.partition(".")
    return timedelta(
        days=int(days), hours=int(hours), minutes=int(minutes), seconds=int(whole),
        microseconds=int(fraction.ljust(9, "0")[:6]),
    )  # fmt: skip


def _outcome(status: dict, live_day: date | None = None) -> tuple[str, int, str] | None:
    """A terminal file's (state, exit code, error), or None while it is still going.
    `live_day` is the UTC day a range ending at now is clipped at the start of, when it is."""
    state = str(status["state"])
    if state in STATUS_SUCCESS_STATES and (tail := uncovered_tail(status, live_day)):
        return state, 1, tail
    if state in STATUS_SUCCESS_STATES:
        return state, 0, ""
    if state in STATUS_TERMINAL_STATES:
        code = q_facts.STOP_EXIT_CODE if state == "stopped" else 1
        return state, code, str(status.get("error") or "")
    return None


def uncovered_tail(status: dict, live_day: date | None = None) -> str:
    """Why a success left the end of its range uncovered, or "" when it did not.

    `clipped_to` is where the plan cut the range short because the source is
    not complete after it; "" or absent (a file written before q recorded it)
    means it did not. The same rule as uqf_airflow_provider.translate's.
    """
    clipped = str(status.get("clipped_to") or "")
    try:
        edge = _ns_stamp(clipped) if clipped else None
        short = edge is not None and edge < _ns_stamp(str(status["range_to"]))
    except KeyError, ValueError:
        return ""
    if live_day is not None and edge == datetime.combine(live_day, day_time(), UTC):
        return ""  # the live day is no worker's to write: all there was to do is done
    if not short:
        return ""
    return (
        f"its plan stopped at {clipped}, short of range_to {status['range_to']}: the source "
        "is not complete after it, or the run reached its max_duration, so the rest of the "
        "range is not covered - re-run it"
    )


def past_deadline(status: dict, at: datetime) -> str:
    """Why a run that has not ended is late, or "" when it is not: its `deadline` (the run's
    start plus its max_duration, "" for none or in a file written before q recorded it) has
    passed at `at`. q checks the limit only between windows, so a run still going after it is
    stuck inside one. The same rule as uqf_airflow_provider.translate's."""
    deadline = str(status.get("deadline") or "")
    try:
        late = bool(deadline) and _ns_stamp(deadline) < at.astimezone(UTC)
    except ValueError:
        return ""
    if not late:
        return ""
    return (
        f"still {status.get('state')} past its deadline {deadline} (its max_duration): stuck "
        "inside a window, which q checks only between windows. Nothing stops it automatically "
        f"- see `uqs logs {status.get('instance_id')}`"
    )


def _writer_gone(status: dict) -> bool:
    """Whether the process that wrote a non-terminal file is provably gone."""
    host, pid = str(status.get("host", "")), int(status["pid"])
    return process_gone(host, pid, status.get("updated_at"), status.get("pid_space"))


def _is_this_run(
    status: dict,
    source_version: str,
    range_from: datetime,
    range_to: datetime,
    launched_at: datetime,
    mode: str | None = None,
) -> bool:
    # The worker records the release tagged - `v1~fixture` on the fixture,
    # `v1@r2` under a declared revision - while the launch named `v1` (#1315).
    # A mode is recorded as q spells it (dry_run); a file with none is judged on the rest.
    if mode is not None and status.get("mode") and status["mode"] != mode.replace("-", "_"):
        return False
    try:
        return (
            runs.untagged(str(status["source_version"])) == source_version
            and _ns_stamp(status["range_from"]) == range_from.astimezone(UTC)
            and _ns_stamp(status["range_to"]) == range_to.astimezone(UTC)
            and _ns_stamp(status["updated_at"]) >= launched_at.astimezone(UTC)
        )
    except KeyError, ValueError:
        return False
