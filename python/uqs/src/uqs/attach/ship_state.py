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
from uqs.liveness import local_pid_space, on_this_host, process_gone
from uqs.paths import UqsError

#: The coverage ledger's file in a state directory (.qetl.coverage.ledger_path).
LEDGER = "etl_coverage"


def scratch(dest: Destination, spool: Path) -> Path:
    """The extractor's state directory beside `spool`: named as the destination's, which the
    runner checks, and holding its coverage as it stands."""
    mine = spool.parent / "state" / dest.state_dir.name
    mine.mkdir(parents=True, exist_ok=True)
    if (dest.state_dir / LEDGER).is_file():
        shutil.copy2(dest.state_dir / LEDGER, mine / LEDGER)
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
        if not run or any((run_dir / "spool").glob("*.msg")):
            continue
        if process_gone(run["host"], run["pid"], run["started"], run["pid_space"]):
            shutil.rmtree(run_dir, ignore_errors=True)


def take(run_dir: Path) -> None:
    """Make an earlier run's spool this uqs's to deliver. Two would import it at once, and the
    first to finish deletes it under the other.

    @raise UqsError while the uqs that extracted it, or resumed it, still runs on this machine.
    shortcut: one on another machine sharing this directory cannot be shown alive, and is taken
    over as an abandoned one is; a heartbeat in the stage file would tell them apart"""
    with state.locked(run_dir / STAGE_FILE):
        run = read(run_dir).get("uqs")
        if (
            run
            and run["pid"] != os.getpid()
            and on_this_host(run["host"], run["pid_space"])
            and not process_gone(run["host"], run["pid"], run["started"], run["pid_space"])
        ):
            raise UqsError(
                f"another uqs (pid {run['pid']}, since {run['started']}) is shipping {run_dir}, "
                "a backfill of this worker to this writer: let it finish, then run this again. "
                "Nothing was changed"
            )
        write(run_dir, uqs=this_uqs())


def this_uqs() -> dict[str, Any]:
    """This process, as `process_gone` tells it from another given its pid."""
    return {"pid": os.getpid(), "host": socket.gethostname(), "pid_space": local_pid_space(),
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
