"""What a streaming job's batches did: `uqs status`'s Batches column (#832).

A batch handler that throws is trapped by TorQ, so the process stays up and
its heartbeat stays green while it drops every batch. Status (a pid) and
Heartbeat (TorQ's) cannot see that; this column can. Each running job writes
`stream_health_<job>.txt` in the status directory on every uptime beat -
src/etl/core/stream_health.q, whose keys this reads as literals - saying
whether a batch failed since the beat before.

A file is believed only for the process that wrote it: its `process` names
the row and its `pid` must be that row's, so a file left by an earlier run
of the job never marks the current one.
"""

from __future__ import annotations

import json
import os
from datetime import UTC, datetime, timedelta

from uqs.paths import UqsPaths
from uqs.stack import runs

#: The files' names: stream_health_<job>.txt.
PREFIX = "stream_health_"

#: A record older than this was written by a writer that stopped beating (every beat throwing): its
#: `failing` judged no batch since. Three of `.qetl.uptime.period` (60s, src/etl/core/uptime.q).
STALE_AFTER = timedelta(minutes=3)

#: A record stamped further ahead of this clock than this was written before a clock was set back,
#: so its age is unknown and says nothing of now. A minute: two hosts' clocks differ a little.
AHEAD = timedelta(minutes=1)


def read(paths: UqsPaths) -> dict[str, dict]:
    """Every job's latest record, by the process that wrote it. Of several files for one
    process - a renamed job's stale one beside the live one - the live writer's wins, else
    the newest beat, never the one that happens to sort last by name."""
    found: dict[str, dict] = {}
    for path in sorted(runs.recorded_status_dir(paths).glob(f"{PREFIX}*.txt")):
        try:
            # q writes a handler's error text raw: a non-UTF-8 byte must not hide a failing job
            record = json.loads(path.read_text(errors="replace"))
        except OSError, ValueError:
            continue
        if isinstance(record, dict) and record.get("process"):
            name = str(record["process"])
            if name not in found or _rank(record) >= _rank(found[name]):
                found[name] = record
    return found


def _rank(record: dict) -> tuple[bool, bool, str]:
    """Live writer first, then the latest `at` (q's `.z.p` text sorts as a time) - behind any other
    when it is in the future."""
    age = _age(record)
    return running(record), age is None or age >= -AHEAD, str(record.get("at") or "")


def running(record: dict) -> bool:
    """Does the pid that wrote `record` still run? `kill -0` sends nothing; a pid owned by
    another user is running too. A dead writer's last beat says nothing about its job (#3322)."""
    try:
        pid = int(record.get("pid"))  # ty: ignore[invalid-argument-type]
    except TypeError, ValueError:
        return False
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except PermissionError:
        return True
    except OSError:
        return False
    return True


def _is_pid(record: dict, pid: str) -> bool:
    try:
        return str(int(record.get("pid", -1))) == pid
    except TypeError, ValueError:
        return False


def _age(record: dict) -> timedelta | None:
    """How long ago the record was written by its `at`; None when it has no readable one."""
    try:
        return datetime.now(UTC) - runs.ledger_moment(str(record["at"]))
    except KeyError, TypeError, ValueError:
        return None


def _stale(record: dict) -> bool:
    """Whether the record's `at` is older than STALE_AFTER, or in the future: a job that died
    before the clock was set back read as fresh until it caught up. No `at` is not judged."""
    age = _age(record)
    return age is not None and not -AHEAD <= age <= STALE_AFTER


def cell(record: dict | None, pid: str) -> str:
    """The Batches cell for a running process: `failing` with how many of its
    batches have failed, `ok`, `stale` for a record its writer stopped renewing,
    or `-` for a process that runs no job (or whose record is another run's).
    Short, so `--columns status` still fits eighty columns: the note under the
    table says when, and why."""
    if record is None or not _is_pid(record, pid):
        return "-"
    if _stale(record):
        return "stale"
    if not record.get("failing"):
        return "ok"
    try:
        return f"failing ({int(record['failed'])})"
    except KeyError, TypeError, ValueError:
        return "failing (?)"  # a record that parses but is not the writer's shape


def attach_batches_column(rows: list[dict[str, str]], paths: UqsPaths) -> list[dict]:
    """Fill each row's Batches cell, in place; return the failing records."""
    records = read(paths)
    failing = []
    for row in rows:
        record = records.get(row["Process"]) if row["Status"] == "up" else None
        row["Batches"] = cell(record, row.get("PID", ""))
        if row["Batches"].startswith("failing") and record is not None:
            failing.append(record)
    return failing
