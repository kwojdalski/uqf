"""Replacing an attachment's schema-file block where it stands (persist.py writes the
first one and takes the last one out). A cut and then an append would leave, in between,
a file that defines none of the block's tables: a tickerplant restart then drops them,
published or not. So the new block goes in with the old one out, in one write."""

from __future__ import annotations

from dataclasses import replace

from uqs.attach import block_text
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.persist import BlockRecord, as_written, has_separator, rendering, sha
from uqs.attach.schema import TableSpec
from uqs.attach.schema_files import File


def intact(record: BlockRecord, att: Attachment, file: File) -> BlockRecord | None:
    """`record` with the file outside the block as it is now, when the block itself is
    still as it was written; None when it is gone. An edited one raises."""
    name, text = record.block or att.name, file.read()
    span = None if text is None else block_text.locate(text, name)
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
    span = block_text.locate(text, name)
    if span is None:
        return None
    if record := as_written(name, rendered, file, text, span):
        return record
    found = text[span[0] : span[1]]
    was = next((r for r in old if r.block_sha == sha(found)), None)
    if was is None:
        raise AttachmentError(
            f"the block for {name} in {file.label} was edited: restore it as it was written, "
            "or edit it out by hand"
        )
    separated = has_separator(block_text.split_lines(found)) or was.added_newline
    block = rendered(separated)
    if not check:
        file.swap(text, span, block, name, token)
    outside = sha(block_text.outside_all(text))
    return BlockRecord(file.path, outside, sha(block), separated, name, file.process)
