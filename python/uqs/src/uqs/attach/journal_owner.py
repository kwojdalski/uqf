"""Who works on a destination's batch journal, whatever attach root it was started from.

A receiver and an import commit batches into one HDB and record each in one journal, read
whole as they start (scripts/jobs/attached_receiver.q): two at once each append every batch.
The attachment's own lock and owner record keep them apart (backfill_owner), but those lie
under the attach root, and the journal lies in the status directory. Two shells whose
UQS_ATTACH_DIR differs share the journal and not the record. So the one that works on it is
recorded beside it as well, checked and written under that file's own lock.

An owner that names a process gone is none (liveness, as every owner record is judged), and
so is one past its deadline on another host, where nothing can say that it ended: a receiver
stops itself then. A receiver an older uqs started left no record here, and is found by its
start line, on this host.
"""

from __future__ import annotations

import contextlib
import json
from datetime import datetime
from pathlib import Path
from typing import Any

from uqs import state
from uqs.attach.config import AttachmentError
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive
from uqs.stack.backfill_status import JOURNAL_OWNER, journal_owner, journal_owners

#: The batch journal, in a destination's state directory.
JOURNAL = "remote_journal"


def claim(state_dir: Path, record: dict[str, Any], until: datetime) -> None:
    """Record that `record`'s process works on `state_dir`'s journal until `until` at the latest.

    @raise AttachmentError, recording nothing, while another does"""
    path = state_dir / JOURNAL_OWNER
    with state.locked(path):
        refuse_while_held(state_dir, then="try again", but=int(record["pid"]))
        text = json.dumps({**record, "until": until.isoformat()}, sort_keys=True)
        state.write_atomic(path, text + "\n")


def refuse_while_held(state_dir: Path, *, then: str, but: int | None = None) -> None:
    """Raise while a receiver or an import works on the journal; `but`: the one claiming it now."""
    held = journal_owner(state_dir)
    if held is not None and held["unreadable"]:
        raise AttachmentError(
            f"{held['file']} is unreadable, so a receiver or an import may be working on "
            f"{state_dir / JOURNAL}: remove it once that run is gone, then {then}. "
            "Nothing was changed."
        )
    if held is not None and (but is None or held.get("pid") != but):
        raise AttachmentError(
            f"another receiver or import is working on {state_dir / JOURNAL}: "
            f"pid {held.get('pid', '?')} on {held.get('host', '?')} since "
            f"{held.get('started', '?')}, started from this or another attach root "
            f"($UQS_ATTACH_DIR); record {held['file']}. Let it finish or stop it "
            f"(`uqs job receiver stop --attachment {held.get('attachment', '?')}`), then {then}. "
            "Nothing was changed."
        )
    if but is not None:
        return  # start lines were asked before it started; two starting would refuse each other
    # one of an older uqs left no record here; ps failing leaves the answer above
    lines: list[tuple[int, str]] = []
    with contextlib.suppress(UqsError):
        lines = alive._command_lines(10)  # noqa: SLF001 - the one process listing
    for pid, line in lines:
        if f" -journal {state_dir / JOURNAL} " in f"{line} ":
            raise AttachmentError(
                f"process {pid} is a receiver or an import working on {state_dir / JOURNAL}, "
                "started just now, or by an older uqs, from another attach root "
                f"($UQS_ATTACH_DIR). Stop it from there, then {then}. Nothing was changed."
            )


def refuse_while_any(paths: UqsPaths, attachment: str, *, then: str) -> None:
    """refuse_while_held, for each destination of `attachment` in this status directory."""
    for held in journal_owners(paths, attachment):
        refuse_while_held(Path(held["file"]).parent, then=then)


def release(state_dir: Path, pid: int) -> None:
    """Drop the record while it still names `pid`. Never raises: a record left naming a gone pid
    is no owner, and the caller has a finished run to report."""
    path = state_dir / JOURNAL_OWNER
    if not path.exists():
        return
    with (
        contextlib.suppress(state.StateBusy, OSError, ValueError, AttributeError),
        state.locked(path),
    ):
        if json.loads(path.read_text()).get("pid") == pid:
            path.unlink()
