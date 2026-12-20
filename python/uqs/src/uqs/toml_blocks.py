"""A TOML file's tables as blocks of its text (#1756), for the files an operator writes by
hand and uqs changes: deploy_targets.toml, cron.toml, runs.toml.

A table's block is its header and body, its sub-tables (`[targets.a.x]`), and the comment
lines directly above its header with no blank line between: they describe it, so they go
with it. Comments after a blank line belong to the table above. Adding a table appends its
text, removing or replacing one splices its block, so every other line - comments, blank
lines, order, line endings - stays as it was written.
"""

from __future__ import annotations

import re
import tomllib
from collections.abc import Mapping
from dataclasses import dataclass

import tomlkit

Key = tuple[str, ...]

HEADER = re.compile(r"^\s*\[(?!\[)\s*([^\]#]+?)\s*\]\s*(#.*)?$")
_COMMENT = re.compile(r"^\s*#")


#: One key part of a header: a quoted one may hold dots (`"db1.eu"`), a bare one may not.
_PART = re.compile(r"""\s*("[^"]*"|'[^']*'|[^.\s"'][^."']*?)\s*(?:\.|$)""")


def name_of(key: Key) -> str:
    """The header text of `key`: a part holding a dot is quoted, as key_of reads it."""
    return ".".join(f'"{part}"' if "." in part else part for part in key)


def key_of(header: str) -> Key:
    """ "targets.prod" -> ("targets", "prod"); `environments."eu.prod"` keeps its dot."""
    return tuple(m.group(1).strip().strip('"').strip("'") for m in _PART.finditer(header))


@dataclass(frozen=True)
class Block:
    """Lines [start, end) of the file are table `key`'s block."""

    start: int
    end: int


def _headers(lines: list[str]) -> list[tuple[int, Key]]:
    out = []
    for i, line in enumerate(lines):
        m = HEADER.match(line)
        if m:
            out.append((i, key_of(m.group(1))))
    return out


def _attached(lines: list[str], header: int) -> int:
    """Where the comment run directly above line `header` starts."""
    i = header
    while i > 0 and _COMMENT.match(lines[i - 1]):
        i -= 1
    return i


def block(text: str, key: Key) -> Block | None:
    """Table `key`'s block in `text`, or None when no header declares it, or
    its sub-tables are not contiguous with it (then tomlkit changes it)."""
    lines = text.splitlines(keepends=True)
    headers = _headers(lines)
    mine = [i for i, (_, path) in enumerate(headers) if path[: len(key)] == key]
    if not mine or headers[mine[0]][1] != key or mine != list(range(mine[0], mine[-1] + 1)):
        return None
    start = _attached(lines, headers[mine[0]][0])
    after = mine[-1] + 1
    end = _attached(lines, headers[after][0]) if after < len(headers) else len(lines)
    return Block(start, end)


def block_text(text: str, key: Key) -> str | None:
    """Table `key`'s block as it is written, or rendered when no header
    declares it; None when the file has no such table."""
    b = block(text, key)
    if b is not None:
        return "".join(text.splitlines(keepends=True)[b.start : b.end])
    value = lookup(tomllib.loads(text), key)
    return None if value is None else render(key, value)


def lookup(data: Mapping, key: Key) -> dict | None:
    node: object = data
    for part in key:
        if not isinstance(node, Mapping) or part not in node:
            return None
        node = node[part]
    return dict(node) if isinstance(node, Mapping) else None


def render(key: Key, table: Mapping) -> str:
    """`[key]` and its settings, as a block appended to the file writes
    them: a table value (labels) inline, so the block is one table."""
    body = tomlkit.document()
    for k, v in table.items():
        if isinstance(v, Mapping):
            inline = tomlkit.inline_table()
            inline.update(v)
            body[k] = inline
        else:
            body[k] = v
    return f"[{name_of(key)}]\n" + body.as_string()


_LONE_LF = re.compile(r"(?<!\r)\n")


def keep_eol(before: str, after: str) -> str:
    """`after` with `before`'s line ending: a file written CRLF throughout gets CRLF on the
    lines a change wrote too, never mixed endings. A file already mixed is left as it is."""
    if "\r\n" in before and not _LONE_LF.search(before):
        return _LONE_LF.sub("\r\n", after)
    return after


def _separated(text: str) -> str:
    """`text` ready for a block after it: a blank line between."""
    if not text:
        return ""
    if text.endswith(("\n\n", "\n\r\n")):
        return text
    return text + ("\n" if text.endswith("\n") else "\n\n")


def append(text: str, block_: str) -> str:
    """`block_` after everything else; nothing before it changes but the
    blank line that separates it."""
    return keep_eol(text, _separated(text) + block_.rstrip("\r\n") + "\n")


def remove(text: str, key: Key) -> str:
    """`text` without table `key`'s block. Removing the last table takes the
    blank lines that separated it too, so an add then a remove leaves the
    file as it was."""
    b = block(text, key)
    if b is not None:
        lines = text.splitlines(keepends=True)
        if b.end < len(lines):
            return "".join(lines[: b.start] + lines[b.end :])
        rest = "".join(lines[: b.start])
        return keep_eol(text, rest.rstrip("\r\n") + "\n") if rest.strip() else rest
    doc = tomlkit.parse(text)
    parent = node(doc, key[:-1])
    del parent[key[-1]]
    return keep_eol(text, doc.as_string())


def replace(text: str, key: Key, block_: str) -> str:
    """Table `key`'s block replaced by `block_`, in its place; the blank
    lines between it and the next table stay as they were."""
    b = block(text, key)
    if b is None:
        return append(remove(text, key), block_)
    lines = text.splitlines(keepends=True)
    old = "".join(lines[b.start : b.end])
    gap = old[len(old.rstrip("\r\n")) :] or "\n"
    new = "".join(lines[: b.start]) + block_.rstrip("\r\n") + gap + "".join(lines[b.end :])
    return keep_eol(text, new)


def node(doc: tomlkit.TOMLDocument, key: Key):
    """The table at `key` in a tomlkit document."""
    out = doc
    for part in key:
        out = out[part]
    return out
