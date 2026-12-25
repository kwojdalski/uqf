"""`uqs job attachment status`: what each attached backfill did, from the files it leaves (#1454).

An attached backfill (uqs.attach.backfill_run) runs as a process of its own, logs to
`<status dir>/attached/<attachment>-<destination id>/logs/` and holds an owner record in
the attachment's folder while it lives. Reading those is enough to say which attachment
and destination a run was for, which worker, whether it is still running, how far it got,
and - the distinction this exists to keep - whether its rows are only WRITTEN or also
QUERYABLE, with what to do when they are not. Nothing is asked of any process, and nothing is
written; `stack` may not import `attach`, so the owner record's location is read through
attach_state.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from uqs.liveness import process_gone
from uqs.paths import UqsError, UqsPaths
from uqs.stack import attach_state, runs
from uqs.stack.follow import split_lines

#: Where, under the status directory, attached runs keep their state.
STATE_SUBDIR = "attached"
#: The folder of an attachment where a running backfill leaves its owner record.
OWNER_SUBDIR = "backfills"
RESULT_PREFIX = "RESULT "
#: What a spool import's worker name ends in (`<dataset>.receiver-import`): it logs an `IMPORT`
#: line and no RESULT, so it is no worker's run and has no outcome to read.
IMPORT_SUFFIX = ".receiver-import"
#: What a receiver's own log is named for (`<dataset>.receiver`): it serves writers until it is
#: stopped, so it too has no outcome, and a normal stop is not a run that died.
RECEIVER_SUFFIX = ".receiver"


def result_line(log: Path) -> dict[str, Any]:
    """The runner's closing `RESULT {...}` line in `log`, or {} when it wrote none."""
    try:
        text = log.read_text(errors="replace")
        # "\n" only: .j.j writes U+2028 and NEL raw inside a string, and splitlines breaks there
        lines = [x for x in split_lines(text) if x.startswith(RESULT_PREFIX)]
    except OSError:
        return {}
    try:
        return json.loads(lines[-1][len(RESULT_PREFIX) :]) if lines else {}
    except ValueError:
        return {}


def _unreadable(record: dict[str, Any]) -> bool:
    """`record` names no process and host this can judge: a truncated or hand-edited file,
    or a pid of 0 or below, which names no process (#2983)."""
    try:
        return int(record["pid"]) <= 0 or not isinstance(record["host"], str)
    except KeyError, TypeError, ValueError:
        return True


def _live(record: dict[str, Any]) -> bool:
    if _unreadable(record):
        return True  # a record this cannot read is not one it can prove dead
    pid, host = int(record["pid"]), str(record["host"])
    return not process_gone(host, pid, record.get("started"), record.get("pid_space"))


def active(attachment: str, root: Path | None = None) -> list[dict[str, Any]]:
    """The records naming a run that may still be going, each with its file: the one
    reading the guard (uqs.attach.backfill_owner, which re-exports it) and this status
    share, so status never says a run died that the guard still refuses to re-run (#3612)."""
    folder = attach_state.directory(attachment, root) / OWNER_SUBDIR
    found: list[dict[str, Any]] = []
    for path in sorted(folder.glob("*.owner.json")) if folder.is_dir() else []:
        try:
            record = json.loads(path.read_text())
        except OSError, ValueError:
            record = {}
        if not isinstance(record, dict):
            record = {}  # JSON null or a list: unreadable, so not provably dead
        if _live(record):
            # the worker is in the file's name, whatever the record holds (#3405 ATTACH3-7)
            worker = path.name.removesuffix(".owner.json")
            found.append(
                {**record, "worker": worker, "file": str(path), "unreadable": _unreadable(record)}
            )
    return found


def _latest_logs(state: Path) -> dict[str, Path]:
    """Each worker's newest log in `state`, by the `<worker>-<stamp>.log` it is named:
    one destination can hold runs of several workers, and each has its own outcome.
    Newest by the stamp in the name, which is fixed width and so sorts as a time - not
    by a stat of every log, a cost that grew with every run ever made (GROWTH3-5)."""
    latest: dict[str, Path] = {}
    for log in sorted((state / "logs").glob("*.log"), key=lambda p: p.name):
        worker = log.stem.rpartition("-")[0] or log.stem
        if not worker.endswith((IMPORT_SUFFIX, RECEIVER_SUFFIX)):
            latest[worker] = log
    return latest


def _rows_of(state: Path) -> list[dict[str, Any]]:
    """One row per worker that has run to (or is running to) `state`'s destination -
    not one per destination, which showed only the newest worker and hid another's
    failure (STACKA-17); one row with no outcome when nothing has logged there."""
    attachment, _, identity = state.name.rpartition("-")
    latest = _latest_logs(state)
    try:
        records = active(attachment)
    except UqsError:  # a name that is not an attachment's has no records
        records = []
    # an unreadable record cannot say which destination it runs into: a run that may be going
    owners = [o for o in records if o["unreadable"] or str(o.get("destination")) == identity]
    workers = sorted(set(latest) | {str(o.get("worker", "")) for o in owners}) or [""]
    return [
        _row(
            attachment,
            identity,
            worker,
            latest.get(worker),
            [o for o in owners if str(o.get("worker", "")) == worker],
        )
        for worker in workers
    ]


def _row(
    attachment: str, identity: str, worker: str, log: Path | None, owners: list[dict[str, Any]]
) -> dict[str, Any]:
    result = result_line(log) if log else {}
    row = {
        "attachment": attachment,
        "destination": identity,
        "worker": str(result.get("worker") or (owners[0].get("worker") if owners else worker)),
        "state": "running" if owners else str(result.get("state", "no outcome")),
        "outcome": "" if owners else str(result.get("outcome", "")),
        "queryable": None if owners or not result else bool(result.get("queryable")),
        "log": str(log or ""),
        "detail": "",
    }
    if owners:
        row["detail"] = (
            f"owner record {owners[0]['file']} is unreadable: if the run is gone, remove it"
            if owners[0]["unreadable"]
            else f"pid {owners[0].get('pid')} since {owners[0].get('started')}"
        )
    elif result.get("outcome") == "written_not_queryable":
        row["detail"] = (
            "written and covered, NOT queryable - re-run the same command: nothing is "
            "rewritten, the readers are asked again. " + "; ".join(result.get("failed_readers", []))
        )
    elif result.get("error"):
        row["detail"] = str(result["error"])
    elif result.get("outcome") == "stopped":
        row["detail"] = (
            "stopped on request - run the same command again to do the remaining windows"
        )
    elif result.get("outcome") in ("failed", "partial"):
        row["detail"] = "see the log; windows already covered are skipped on a re-run"
    elif not result:
        row["detail"] = (
            "no outcome recorded - the run died or was killed; re-run the same command, "
            "covered windows are skipped"
        )
    return row


def rows(paths: UqsPaths, base_port: int | None = None) -> list[dict[str, Any]]:
    """One row per attached destination and worker that has run (`uqs job attachment
    status`): in name order.
    `base_port` is the listing's signature; the state is on disk and has none."""
    base = runs.status_dir(paths) / STATE_SUBDIR
    if not base.is_dir():
        return []
    return [
        row for d in sorted(base.iterdir()) if d.is_dir() and "-" in d.name for row in _rows_of(d)
    ]
