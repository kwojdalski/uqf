"""A site's own TorQ process registry (its process.csv), changed one row at a
time (#1845).

The file is the site's: other processes, other people and a site launcher all
read it, and a launcher may read columns TorQ's does not have (`taskset_no`,
stack/site_fields.py). So this never rewrites it from a parse. It is read as
bytes, split into lines that keep their own endings, and a change is exactly
one line added, replaced or taken out; every other byte - the header and its
column order, unknown columns, quoting, CRLF or LF, a missing final newline on
any line but the one a row is appended after - is written back as it was read.
A CRLF file whose last column is one the row needs is refused (`row`): torq.sh
reads that column with the carriage return still on it.

No comment or marker goes into the file: torq.sh reads every line after the
header as a process (`awk -F,`), and TorQ's q reads it as a table. What row is
an attachment's own is recorded in its manifest instead (native.py).

Every read-change-write of one file holds `locked` on it: two attachments
share one site file, and each holds only its own attachment lock, so without
it the second write drops the first's row (RACES-11).

A write is atomic - a temporary file beside it, the original's mode (and owner,
where this user may set it), then a rename - so a reader sees the old file or
the new one, never half of either. A symlink is followed to the file it names
first: the rename must replace the registry, not the link.
"""

from __future__ import annotations

import csv
import re
from collections.abc import Iterator
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass
from pathlib import Path

from uqs import state
from uqs.attach import config
from uqs.attach.config import AttachmentError

#: Characters a value may not hold: torq.sh splits a line on every comma and
#: does not read quotes, and a line break would make two processes of one.
UNSAFE = re.compile(r'[,"\r\n]')
_LINE = re.compile(rb"[^\n]*\n|[^\n]+$")


@dataclass(frozen=True)
class Registry:
    """One process.csv as read: its lines, each with its own ending."""

    path: Path
    #: every line, header first, as the bytes it was read as (ending included)
    lines: tuple[bytes, ...]
    header: tuple[str, ...]

    @classmethod
    def read(cls, path: Path) -> Registry:
        try:
            data = path.read_bytes()
        except OSError as exc:
            raise AttachmentError(f"the process file {path} cannot be read: {exc}") from None
        lines = tuple(_LINE.findall(data))
        if not lines:
            raise AttachmentError(f"the process file {path} is empty: it has no header")
        header = tuple(_text(lines[0]).lstrip("﻿").split(","))
        if "procname" not in header:
            raise AttachmentError(
                f"{path} is not a TorQ process file: its header has no procname column"
            )
        return cls(path, lines, header)

    @property
    def eol(self) -> bytes:
        """The header's line ending, which a new line is given."""
        return b"\r\n" if self.lines[0].endswith(b"\r\n") else b"\n"

    def rows(self) -> list[dict[str, str]]:
        """Each process line as {column: value}, by the header; blank lines skipped."""
        out = []
        for line in self.lines[1:]:
            text = _text(line)
            if not text.strip():
                continue
            values = next(csv.reader([text]))
            values = [v.strip() for v in (values + [""] * len(self.header))[: len(self.header)]]
            out.append(dict(zip(self.header, values, strict=True)))
        return out

    def line_of(self, procname: str) -> str | None:
        """The text (no line ending) of the one line for `procname`, or None.
        Two lines for it is refused: which one a start reads is not ours to guess."""
        found = [
            _text(line)
            for line in self.lines[1:]
            if _text(line).strip() and _field(self.header, _text(line), "procname") == procname
        ]
        if len(found) > 1:
            raise AttachmentError(
                f"{self.path} has {len(found)} rows for {procname}: torq.sh starts the first "
                "and TorQ reads the other - leave one, then run it again"
            )
        return found[0] if found else None

    def row(self, values: dict[str, str]) -> str:
        """A line for `values`, in the header's order; a column it does not name is empty."""
        for name, value in values.items():
            if UNSAFE.search(value):
                raise AttachmentError(
                    f"the {name} value {value!r} holds a comma, quote or line break, which "
                    "torq.sh would split: it cannot go into a process file"
                )
        last = self.header[-1]
        if self.eol == b"\r\n" and (last == "qcmd" or values.get(last)):
            # torq.sh splits each line with awk and keeps the carriage return on
            # the last field: header `qcmd\r` is never found, so a native start
            # runs plain q and skips the start gate (ATTACH2-3, #1845).
            raise AttachmentError(
                f"{self.path} has CRLF line endings and its last column is {last}: torq.sh "
                f"reads that column with a carriage return on the end, so a native start would "
                f"not use the row's {last} (a missing qcmd runs plain q, without the start "
                "gate). Convert the file to LF line endings, or add a column after "
                f"{last}, then run it again"
            )
        return ",".join(values.get(name, "") for name in self.header)

    # ------------------------------------------------------------ changes

    def with_line(self, old: str | None, new: str) -> bytes:
        """The file with `old`'s line replaced by `new` - or `new` appended,
        after a line ending if the last line had none, when `old` is None."""
        if old is None:
            last = self.lines[-1]
            ended = last if last.endswith(b"\n") else last + self.eol
            return b"".join(self.lines[:-1]) + ended + _bytes(new) + self.eol
        return b"".join(_swap(line, old, new) for line in self.lines)

    def without_line(self, old: str) -> bytes:
        """The file with exactly `old`'s line taken out, ending and all."""
        index = next(i for i, line in enumerate(self.lines) if i and _text(line) == old)
        return b"".join(self.lines[:index] + self.lines[index + 1 :])


@contextmanager
def locked(path: Path | str) -> Iterator[None]:
    """Hold the one lock every attachment takes to change the process file at
    `path` (by the file it resolves to), waiting for another holder.

    The lock is flock on the site's file itself (config.file_locked, with its
    re-check of a file replaced under it, #2909): every checkout and runtime that
    attaches to the site takes the same one, and nothing is left in the site's
    directory. A lock file in the caller's own attachments folder was one lock per
    checkout, so two of them both held "the" lock and one row was lost (#3343)."""
    with ExitStack() as held:
        try:
            held.enter_context(config.file_locked(state.real(path)))
        except OSError as exc:
            raise AttachmentError(f"the process file {path} cannot be locked: {exc}") from None
        yield


def write(path: Path, data: bytes, mode: int | None = None) -> None:
    """Replace `path` with `data` whole or not at all, keeping its mode (and owner
    where allowed) - or `mode` for a file that does not exist yet."""
    config.replace_shared(path, data, mode=0o644 if mode is None else mode)


def _text(line: bytes) -> str:
    """A line's text without its ending, any byte kept (surrogateescape)."""
    return line.rstrip(b"\n").rstrip(b"\r").decode("utf-8", "surrogateescape")


def _bytes(text: str) -> bytes:
    return text.encode("utf-8", "surrogateescape")


def _field(header: tuple[str, ...], text: str, column: str) -> str:
    values = next(csv.reader([text]), [])
    index = header.index(column)
    # q's csv load trims a symbol field, so ` rdb1 ` is the row for rdb1 (V12)
    return values[index].strip() if index < len(values) else ""


def _swap(line: bytes, old: str, new: str) -> bytes:
    if _text(line) != old:
        return line
    ending = line[len(line.rstrip(b"\r\n")) :]
    return _bytes(new) + ending
