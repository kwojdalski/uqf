"""The throwaway state directory of a shipped backfill's extractor (#3548).

The extractor files coverage as it keeps each window's message in the spool - it cannot tell a
kept message from a written one - so its state directory is a copy, seeded with the destination's
coverage (the windows it plans from) and thrown away with the run. The real ledger moves only for
the batches an import reports committed (scripts/jobs/attached_ship_cover.q).
"""

from __future__ import annotations

import json
import os
import shutil
import socket
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from uqs import state
from uqs.attach.backfill import Destination
from uqs.liveness import local_pid_space, on_this_host, process_gone, process_mark
from uqs.paths import UqsError

#: The coverage ledger's file in a state directory (.qetl.coverage.ledger_path).
LEDGER = "etl_coverage"
#: The snapshot store's files (src/etl/core/config_snapshot.q): the fits a rebuild runs.
#: The tail first, as a q reader takes them: a fold writes the base before it empties the tail.
SNAPSHOTS = ("etl_config_snapshots.tail", "etl_config_snapshots")


def scratch(dest: Destination, spool: Path) -> Path:
    """The extractor's state directory beside `spool`: named as the destination's, which the
    runner checks, and holding its coverage and its configuration snapshots as they stand."""
    mine = spool.parent / "state" / dest.state_dir.name
    mine.mkdir(parents=True, exist_ok=True)
    for name in (LEDGER, *SNAPSHOTS):
        if (dest.state_dir / name).is_file():
            shutil.copy2(dest.state_dir / name, mine / name)
    return mine


#: A spool's stages, in order: extracting (the extractor has not ended), spooled (extracted, nothing
#: sent), copied (on the stack's machine), imported (the import's report is kept), covered
#: (coverage filed here: nothing more to do).
STAGES = ("extracting", "spooled", "copied", "imported", "covered")
STAGE_FILE = "stage.json"


def write(run_dir: Path, **fields: Any) -> dict[str, Any]:
    """Record `fields` in the run's stage file, beside its spool, atomically."""
    now = {**read(run_dir), **fields}
    state.write_atomic(run_dir / STAGE_FILE, json.dumps(now, sort_keys=True))
    return now


def drop_abandoned(state_dir: Path) -> None:
    """Remove the runs whose uqs was killed before the extractor kept a message: they hold nothing
    to ship, and no later run would look at them again. One started on another machine or in
    another container that shares this directory cannot be shown dead from here, and stays."""
    for run_dir in (state_dir / "ship").glob("*"):
        run = read(run_dir).get("uqs")
        if any((run_dir / "spool").glob("*.msg")):
            continue
        if _runs(run) is False:
            shutil.rmtree(run_dir, ignore_errors=True)


def _runs(uqs: Any) -> bool | None:
    """Whether the uqs a stage names still runs; None when nothing here can tell: it is on another
    machine, or the record names no process."""
    try:
        host, pid = str(uqs["host"]), int(uqs["pid"])
    except KeyError, TypeError, ValueError:
        return None
    space = uqs.get("pid_space")
    if process_gone(host, pid, uqs.get("started"), space, uqs.get("proc_start")):
        return False
    return True if on_this_host(host, space) else None


def take(run_dir: Path) -> bool:
    """Make an earlier run's spool this uqs's to deliver. Two would import it at once, and the
    first to finish deletes it under the other. False when it is gone: one has just finished it.

    @raise UqsError while the uqs that extracted it, or resumed it, still runs on this machine.
    shortcut: one on another machine sharing this directory cannot be shown alive, and is taken
    over as an abandoned one is; a heartbeat in the stage file would tell them apart"""
    # beside the runs, not in this one: a lock file there would make a deleted run again
    with state.locked(run_dir.parent.parent / "ship"):
        if not (stage := read(run_dir)):
            return False
        run = stage.get("uqs") or {}
        if _runs(run) and run["pid"] != os.getpid():
            raise UqsError(
                f"another uqs (pid {run['pid']}, since {run.get('started', '?')}) is shipping "
                f"{run_dir}, "
                "a backfill of this worker to this writer: let it finish, then run this again. "
                "Nothing was changed"
            )
        write(run_dir, uqs=this_uqs())
        return True


def this_uqs() -> dict[str, Any]:
    """This process, as `process_gone` tells it from another given its pid."""
    return {"pid": os.getpid(), "host": socket.gethostname(), "pid_space": local_pid_space(),
            "proc_start": process_mark(os.getpid()),
            "started": datetime.now(UTC).isoformat()}  # fmt: skip


def read(run_dir: Path) -> dict[str, Any]:
    try:
        return json.loads((run_dir / STAGE_FILE).read_text())
    except OSError, ValueError:
        return {}


def pending(state_dir: Path, worker: str, writer: str) -> list[Path]:
    """The earlier runs of `worker` for `writer` whose spool was kept but not yet covered, oldest
    first: a run that died after extracting, a failed rsync, import or cover. A run still marked
    extracting is one whose extractor ended without finishing it; its files are whole, so it is
    shipped as it stands."""
    found = []
    for run_dir in sorted((state_dir / "ship").glob("*")):
        info = read(run_dir)
        if info.get("worker") == worker and info.get("writer", "").rstrip("/") == writer.rstrip(
            "/"
        ):
            if info.get("stage") != "covered" and any((run_dir / "spool").glob("*.msg")):
                found.append(run_dir)
    return found
