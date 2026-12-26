"""`uqs cron run ENTRY` - what the crontab calls - and what `uqs cron status` reads back (#2987).

A run is the entry's command as a child uqs in the checkout, with `--wait`
added to a backfill (without it the exit code says only whether the worker
started; `job run --once` waits already), and `UQS_CRON_ENTRY` in its
environment. Its output is appended to the entry's log, under a line naming
the entry, and one outcome record per run - the entry, when it started and
ended, the command and its exit code - to the entry's outcomes file. The run
exits with the command's own code. A firing that is not due (guard.py) records
nothing: that is cron's hourly or per-minute line, not a run.

The child runs on the entry's runtime (`UQS_RUNTIME`), the one it was added
on, whatever cron's environment says (#3253). One run of an entry at a time:
a run holds the entry's lock for as long as its command runs, and a firing
while it is held logs that it was skipped and exits 0, recording no outcome.
Outcomes are appended as runs END, so status reads the one that STARTED last.
Both files are rotated at a size limit before a run appends to them (retention.py).
"""

from __future__ import annotations

import contextlib
import json
import os
import subprocess
import sys
from contextlib import ExitStack
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from uqs import state
from uqs.cron import child, entries, retention, schedule
from uqs.cron.check import BACKFILL
from uqs.cron.crontab import ENTRY_ENV
from uqs.cron.entries import Entry
from uqs.paths import UqsError
from uqs.runtimes import RUNTIME_ENV

#: How late a run may be before status calls it overdue: a backfill takes time, and
#: its outcome is written when it ends.
GRACE = timedelta(hours=1)

#: Exit codes a scheduled unit ends with that are not failures (docs/reference/cli.md,
#: Exit codes): 6, `--once` had nothing to do now; 4, a bounded run an operator
#: stopped between two windows. Reading them as "failing" sent an operator after an
#: entry that was fine (#3254).
NOT_FAILED = {6: "no work", 4: "stopped"}


def command(e: Entry, path: tuple[str, ...]) -> list[str]:
    """The words the child uqs is given: the entry's, with --wait for a backfill."""
    args = e.args
    if path == BACKFILL and "--wait" not in args:
        args.append("--wait")
    return args


def lock_path(name: str, root: Path | None = None) -> Path:
    """The lock a run of entry `name` holds while its command runs."""
    return (root or entries.directory()) / f".{name}.run.lock"


def run(e: Entry, path: tuple[str, ...], repo: Path, root: Path | None = None) -> int:
    """Run the entry once, logging and recording it; its exit code. While another run
    of it holds its lock, log that this one is skipped and return 0 (#3253)."""
    args = command(e, path)
    log = entries.log_path(e.name, root)
    log.parent.mkdir(parents=True, exist_ok=True)
    with ExitStack() as held:
        try:
            held.enter_context(state.locked(log, 0, lock=lock_path(e.name, root)))
        except state.StateBusy:
            with log.open("a") as out:
                out.write(f"--- {datetime.now(UTC).isoformat()} uqs cron run {e.name}: "
                          "skipped - the previous run is still running\n")  # fmt: skip
            return 0
        retention.rotate(log)
        return _run_locked(e, args, repo, log, root)


def _run_locked(e: Entry, args: list[str], repo: Path, log: Path, root: Path | None) -> int:
    """`run`, under the entry's lock."""
    started = datetime.now(UTC)
    env = {**os.environ, ENTRY_ENV: e.name, RUNTIME_ENV: e.runtime}
    with state.naming(log), log.open("a") as out:
        out.write(f"--- {started.isoformat()} uqs cron run {e.name}: uqs {' '.join(args)}\n")
        out.flush()
        try:
            code = child.run(
                [sys.executable, "-m", "uqs", *args],
                cwd=repo,
                env=env,
                stdout=out,
                stderr=subprocess.STDOUT,
            ).returncode
        except OSError as exc:
            out.write(f"uqs cron run {e.name}: cannot start uqs: {exc}\n")
            code = 1
        finished = datetime.now(UTC)
        out.write(f"--- {finished.isoformat()} uqs cron run {e.name}: exit {code}\n")
    _record(e, started, finished, args, code, root)
    return code


def _record(
    e: Entry, started: datetime, finished: datetime, args: list[str], code: int, root: Path | None
) -> None:
    """Append one run's outcome to the entry's outcomes file, unless the entry was removed
    meanwhile, or removed and added again on another schedule: its outcomes went with it, and one
    added later under the name must not inherit this one's. Under the entries lock, as `drop`
    is; where that is held past its wait, the outcome is dropped and logged, never the exit code."""
    record = {
        "entry": e.name,
        "started": started.isoformat(),
        "finished": finished.isoformat(),
        "command": ["uqs", *args],
        "exit_code": code,
    }
    outcomes = entries.outcomes_path(e.name, root)
    try:
        with entries.locked(root):
            try:
                now = entries.load(root, only=e.name).get(e.name)
                # a preset runs resolved (run, runtime differ): its schedule identifies it
                if now is None or (now.cron, now.tz) != (e.cron, e.tz):
                    return
            except UqsError:  # an unreadable file cannot say it was removed: record
                pass
            retention.rotate(outcomes)
            state.append_lines(outcomes, [json.dumps(record)])
    except state.StateBusy as exc:  # the run's own exit code is not lost to a held lock
        with entries.log_path(e.name, root).open("a") as out:
            out.write(f"uqs cron run {e.name}: outcome not recorded: {exc}\n")


def refused(e: Entry, message: str, root: Path | None = None) -> int:
    """A firing whose command cannot start - its preset is gone, its words no longer parse -
    is a failed run like any other: the message in the entry's log, a failed outcome, so
    `status` says failing and not the last good run's ok (#3501). Its exit code, 1."""
    log = entries.log_path(e.name, root)
    log.parent.mkdir(parents=True, exist_ok=True)
    retention.rotate(log)
    now = datetime.now(UTC)
    with log.open("a") as out:
        out.write(f"--- {now.isoformat()} uqs cron run {e.name}: refused: {message}\n")
    _record(e, now, now, e.args, 1, root)
    return 1


#: How much of the end of an outcomes file `last_outcome` reads: the file only grows (#3181).
TAIL_BYTES = 64 * 1024


def last_outcome(name: str, root: Path | None = None) -> dict[str, Any] | None:
    """The entry's last outcome record, or None when it never ran (or it is unreadable).
    Read the last TAIL_BYTES, extending back to the start of the first
    record in that window so a long command cannot hide the latest run."""
    try:
        with entries.outcomes_path(name, root).open("rb") as f:
            size = f.seek(0, os.SEEK_END)
            start = max(0, size - TAIL_BYTES)
            while start:
                pos = max(0, start - TAIL_BYTES)
                f.seek(pos)
                boundary = f.read(start - pos).rfind(b"\n")
                if boundary >= 0:
                    start = pos + boundary + 1
                    break
                start = pos
            f.seek(start)
            lines = f.read(size - start).decode(errors="replace").splitlines()
    except OSError:
        return None
    records = []
    for i, line in enumerate(lines):
        try:
            record = json.loads(line)
            records.append((datetime.fromisoformat(record["started"]), i, record))
        except json.JSONDecodeError, KeyError, TypeError, ValueError:
            continue
    if not records:
        return None
    # appended as each run ends, so the last line ended last. One that started later may have
    # ended before it (an overlapping run); one that starts after that end was written by a
    # clock that ran ahead, and is not the last (it was, until that date came)
    with contextlib.suppress(KeyError, TypeError, ValueError):
        ended = datetime.fromisoformat(records[-1][2]["finished"])
        records = [r for r in records if r[0] <= ended] or records[-1:]
    return max(records, key=lambda r: r[:2])[2]


def status(e: Entry, now: datetime, root: Path | None = None) -> dict[str, Any]:
    """One entry's state: its last outcome and when, and running, ok, no work,
    stopped, failing, overdue or never run. One recorded as starting in the future, by a clock
    that ran ahead, says nothing of when the entry ran: overdue, until it runs again. A run
    that holds the entry's lock is running, however long ago it was due: its outcome is
    written when it ends."""
    last = last_outcome(e.name, root)
    row: dict[str, Any] = {
        "entry": e.name,
        "cron": e.cron,
        "tz": e.tz,
        "last_started": None,
        "last_exit_code": None,
        "state": "never run",
    }
    running = state.is_held(lock_path(e.name, root))
    if last is None:
        return {**row, "state": "running"} if running else row
    started = datetime.fromisoformat(last["started"])
    row["last_started"] = last["started"]
    row["last_exit_code"] = last["exit_code"]
    due = schedule.next_runs(e.parsed, e.tz, started, 1)
    if running:
        row["state"] = "running"
    elif started > now + GRACE or (due and due[0] < now - GRACE):
        row["state"] = "overdue"
    elif last["exit_code"] in NOT_FAILED:
        row["state"] = NOT_FAILED[last["exit_code"]]
    elif last["exit_code"] != 0:
        row["state"] = "failing"
    else:
        row["state"] = "ok"
    return row
