"""Who takes over a sort.csv row set when the attachment that wrote it detaches.

Two attachments that share a sorted table could each refuse the other's removal for good: one
owned the sort.csv rows, the other the plant's tables, each in use by the other. So a creator's
detach keeps the rows and passes their ownership to an attachment that relies on them, which
removes them when it is the last (sorting.revert).
"""

from __future__ import annotations

from pathlib import Path

from uqs.attach import config
from uqs.attach.config import AttachmentError
from uqs.attach.manifest import CREATED, DONE, Manifest, Op
from uqs.attach.sort_pending import SORT_OPS


def _settled(om: Manifest, path: str, table: str) -> Op | None:
    """`om`'s settled use of the rows for `table` in `path`, when it is still attached."""
    if om.state in ("rolled_back", "detached"):
        return None
    return next(
        (
            o
            for o in om.operations
            if o.op in SORT_OPS and (o.process, o.table, o.status) == (path, table, DONE)
        ),
        None,
    )


def heirs(name: str, path: str, table: str, state_dir: Path | None) -> list[str]:
    """The other attachments with a settled use of the rows for `table` in `path`."""
    out = []
    for other in config.names(state_dir):
        if other == name or not Manifest.exists(other, state_dir):
            continue
        try:
            if _settled(Manifest.load(other, state_dir), path, table):
                out.append(other)
        except AttachmentError:
            continue  # `sorting._needed_elsewhere` names it as its own blocker
    return out


def hand_over(name: str, op: Op, state_dir: Path | None) -> str | None:
    """Pass the ownership of `op`'s rows to the first heir that still uses them once its own lock
    is held (its state and the use are read again there): its record becomes the creator's, with
    the creator's post, so its own detach removes them when it is the last. The heir's name;
    None when nobody uses the rows. Raises when users exist but none can take them now."""
    users, busy = heirs(name, op.process, op.table, state_dir), []
    for other in users:
        try:
            with config.locked(other, state_dir):
                om = Manifest.load(other, state_dir)
                o = _settled(om, op.process, op.table)
                if o is None:
                    continue
                o.ownership, o.post = CREATED, dict(op.post)
                o.note = "the creator detached: its rows are this attachment's to remove"
                om.save()
                return other
        except AttachmentError as exc:
            busy.append(f"{other}: {exc}")
    if busy:
        raise AttachmentError(
            f"the sort.csv rows for {op.table} in {op.process} are in use by another attachment "
            f"that cannot take them now ({'; '.join(busy)}): detach again"
        )
    return None
