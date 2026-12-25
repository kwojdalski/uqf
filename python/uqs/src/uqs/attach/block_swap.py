"""Replacing an attachment's schema-file block where it stands (persist.py writes the
first one and takes the last one out). A cut and then an append would leave, in between,
a file that defines none of the block's tables: a tickerplant restart then drops them,
published or not. So the new block goes in with the old one out, in one write. Stopped
between that write and the manifest's, the file holds a block the manifest does not
list: `adopt` recognizes it by its content, for apply, the plan and detach alike."""

from __future__ import annotations

import re
from dataclasses import asdict, replace
from pathlib import Path

from uqs.attach import block_text, schema_files
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.manifest import CREATED, DONE, RETAINED, REVERTED, SHARED, Manifest, Op, now
from uqs.attach.persist import (
    BlockRecord,
    as_written,
    has_separator,
    rendering,
    sha,
    uses_name,
)
from uqs.attach.remote import Ipc
from uqs.attach.schema import TableSpec
from uqs.attach.schema_files import File
from uqs.attach.topology import Proc

#: How a block names a table it lists: a definition's ownership record, a `+uses` entry.
_LISTED = {
    "schema_block": re.compile(r"^\.uqfattach\.owned\[`([^\]]+)\]:", re.M),
    "schema_uses": re.compile(r"^\.uqfattach\.uses\[`([^\]]+)\]:", re.M),
}


def place(op: Op) -> tuple[str, str]:
    """(path, process) of the file `op`'s block is in, or was to go into."""
    by = str(op.pre.get("by", "uqs"))
    path = str(op.post.get("path") or op.pre.get("path", ""))
    process = str(op.post.get("process", "")) if op.post else "" if by == "uqs" else by
    return (path if process or not path else str(Path(path).resolve())), process


def own_uses(m: Manifest, table: str, ipc: Ipc, procs: dict[str, Proc]) -> bool:
    """Whether the name a restart read from a `+uses` block into `table`'s users is this
    attachment's: a step of this manifest lists it, and the block in the file now, if there
    is one, is not another machine's under the same name. An unreadable file says no."""
    steps = [o for o in m.operations if o.op == "schema_uses"]
    if not any(table in o.table.split(",") and o.ownership == SHARED for o in steps):
        return False
    try:
        file = schema_files.file_of(*place(max(steps, key=lambda o: o.at)), ipc, procs)
        text, name = file.read(), uses_name(m.attachment)
        if text is None:
            return False
        return not block_text.locate(text, name) or bool(block_text.written_by(text, name, m.token))
    except AttachmentError, OSError:
        return False


def adopt(att: Attachment, m: Manifest, ipc: Ipc, procs: dict[str, Proc], *, save: bool) -> None:
    """Make the manifest list the blocks the schema file holds, where a write landed and
    its journal did not: a kill or a lost answer after a swap.

    The block under this attachment's name is read for the tables it lists and rendered
    for them with this attachment's token. Byte for byte the same, and for tables a step
    in place records or was being replaced for (`swap_to`), it is ours: its step is
    recorded done, and any other step of that kind in that file is over. Any other block
    is left for the caller to refuse as edited, and a file that cannot be read likewise."""
    changed = False
    for kind, listed in _LISTED.items():
        uses = kind == "schema_uses"
        name = uses_name(att.name) if uses else att.name
        ops = [o for o in m.operations if o.op == kind and o.status != REVERTED]
        for path in dict.fromkeys(place(o)[0] for o in ops):
            here = [o for o in ops if place(o)[0] == path]
            process = place(max(here, key=lambda o: o.at))[1]
            try:
                file = schema_files.file_of(path, process, ipc, procs)
                text = file.read()
                span = None if text is None else block_text.locate(text, name)
            except AttachmentError, OSError:
                continue
            if text is None or span is None:
                continue
            found = text[span[0] : span[1]]
            ours = next(
                (o for o in here if o.status in (DONE, RETAINED) and o.ownership
                 and o.post.get("block_sha") == sha(found)), None,
            )  # fmt: skip
            if ours is None:
                tables = listed.findall(found)
                specs = tuple(s for s in att.tables if s.name in tables)
                known = {t for o in here for t in (o.table, o.pre.get("swap_to"))}
                if ",".join(s.name for s in specs) not in known:
                    continue  # whole lines were taken out: edited, though it still renders
                _, rendered = rendering(att, m.token, specs, uses)
                record = as_written(name, rendered, file, text, span) if specs else None
                if record is None:
                    continue
                table = ",".join(s.name for s in specs)
                ours = m.find(kind, "schema-file", table)
                if ours is None:
                    ours = Op(len(m.operations) + 1, kind, "schema-file", table)
                    m.operations.append(ours)
                ours.status, ours.ownership = DONE, SHARED if uses else CREATED
                ours.pre, ours.post = {"path": path, "by": process or "uqs"}, asdict(record)
                ours.at, ours.note = now(), "found in the schema file as this attachment writes it"
                changed = True
            for op in here:
                if op is not ours:
                    op.status, op.note = REVERTED, f"the file holds the block for {ours.table}"
                    changed = True
    if changed and save:
        m.save()


def intact(record: BlockRecord, att: Attachment, token: str, file: File) -> BlockRecord | None:
    """`record` with the file outside the block as it is now, when the block itself is
    still as it was written; None when it is gone, another token's being none of ours. An
    edited one raises."""
    name, text = record.block or att.name, file.read()
    span = None if text is None else block_text.written_by(text, name, token)
    if text is None or span is None:
        return None
    if sha(text[span[0] : span[1]]) != record.block_sha:
        raise AttachmentError(f"the block in {file.label} was edited: restore it first")
    return replace(record, outside_sha=sha(block_text.outside_all(text)))


def swap(
    att: Attachment, token: str, old: list[BlockRecord], specs: tuple[TableSpec, ...],
    file: File, uses: bool = False, check: bool = False,
) -> BlockRecord | None:  # fmt: skip
    """Replace this attachment's block - as one of `old` records it - by the one for
    `specs`, in ONE write, so no restart ever reads a file without either. Already
    replaced, it is reported; gone, it is None and nothing is written; anything else
    raises. `check` runs every check and writes nothing."""
    name, rendered = rendering(att, token, specs, uses)
    text = file.read()
    if text is None:
        return None
    if half := block_text.unclosed(text):
        raise AttachmentError(f"{file.label} has a BEGIN marker for {half} and no END")
    span = block_text.written_by(text, name, token)
    if span is None:
        return None
    if record := as_written(name, rendered, file, text, span):
        return record
    found = text[span[0] : span[1]]
    was = next((r for r in old if r.block_sha == sha(found)), None)
    if was is None:
        raise AttachmentError(
            f"the block for {name} in {file.label} was edited: restore it as it was "
            "written, then apply again"
        )
    separated = has_separator(block_text.split_lines(found)) or was.added_newline
    block = rendered(separated)
    if not check:
        file.swap(text, span, block, name, token)
    outside = sha(block_text.outside_all(text))
    return BlockRecord(file.path, outside, sha(block), separated, name, file.process)
