"""Who takes over a sort.csv row set when the attachment that wrote it detaches.

Two attachments that share a sorted table could each refuse the other's removal for good: one
owned the sort.csv rows, the other the plant's tables, each in use by the other. So a creator's
detach keeps the rows and passes their ownership to an attachment that relies on them, which
removes them when it is the last (sorting.revert).
"""

from __future__ import annotations

from pathlib import Path

from uqs.attach.config import AttachmentError
from uqs.attach.manifest import CREATED, DONE, Manifest, Op
from uqs.attach.sort_pending import SORT_OPS


def heir_of(name: str, path: str, table: str, state_dir: Path | None) -> tuple[Manifest, Op] | None:
    """The first other attachment with a settled use of the rows for `table` in `path`: it
    takes them over when `name` detaches, so a detach is never refused for rows the user
    holds the plant's tables against (each blocking the other for good)."""
    from uqs.attach import config

    for other in config.names(state_dir):
        if other == name or not Manifest.exists(other, state_dir):
            continue
        try:
            om = Manifest.load(other, state_dir)
        except AttachmentError:
            continue  # `_needed_elsewhere` names it as its own blocker
        if om.state in ("rolled_back", "detached"):
            continue
        for o in om.operations:
            if o.op in SORT_OPS and (o.process, o.table, o.status) == (path, table, DONE):
                return om, o
    return None


def hand_over(op: Op, heir: tuple[Manifest, Op], state_dir: Path | None) -> None:
    """Pass the ownership of `op`'s rows to the heir: its record becomes the creator's, with
    the creator's post, so its own detach removes them when it is the last."""
    from uqs.attach import config

    om, o = heir
    with config.locked(om.attachment, state_dir):
        om = Manifest.load(om.attachment, state_dir)
        o = om.find(o.op, o.process, o.table) or o
        o.ownership, o.post = CREATED, dict(op.post)
        o.note = "the creator detached: its rows are this attachment's to remove"
        om.save()
