"""Changing deploy_targets.toml's text without disturbing the rest (#1756).

The file is the operator's: comments, blank lines and ordering written by
hand must survive every `uqs target` change, byte for byte outside the
table that changed. So a change edits text, not a re-rendered document:

  - a value is set or unset in place with tomlkit, which keeps the comments,
    spacing and order around it;
  - a table is added by appending its text, removed or replaced by splicing
    out its BLOCK, and renamed by rewriting its headers.

A table's block is uqs.toml_blocks's: its header, body and sub-tables, and
the comment run directly above its header. A table no header declares - an
inline `a = {...}` under `[targets]` - is changed through tomlkit instead.

Every function here returns new text and nothing more; the caller
(deploy/target_changes.py) parses it, checks it holds exactly the data the
change meant, validates it and only then writes it. So a block cut in the
wrong place is refused, never saved.
"""

from __future__ import annotations

import datetime
import tomllib
from collections.abc import Mapping
from pathlib import Path

import tomlkit
import tomlkit.items

from uqs import toml_blocks as blocks
from uqs.deploy.config import DeployError
from uqs.toml_blocks import Key


def restore(text: str, key: Key, before: str | None) -> str:
    """Table `key` back to `before` (a block's text), or removed when None."""
    present = blocks.lookup(tomllib.loads(text), key) is not None
    if before is None:
        return blocks.remove(text, key) if present else text
    return blocks.replace(text, key, before) if present else blocks.append(text, before)


def rename(text: str, key: Key, new: Key) -> str:
    """Table `key` - its headers, sub-tables' too - renamed to `new`, in place."""
    b = blocks.block(text, key)
    if b is None:
        doc = tomlkit.parse(text)
        parent = blocks.node(doc, key[:-1])
        value = parent[key[-1]]
        del parent[key[-1]]
        blocks.node(doc, new[:-1])[new[-1]] = value
        return blocks.keep_eol(text, doc.as_string())
    lines = text.splitlines(keepends=True)
    for i in range(b.start, b.end):
        m = blocks.HEADER.match(lines[i])
        if m and blocks.key_of(m.group(1))[: len(key)] == key:
            rest = blocks.key_of(m.group(1))[len(key) :]
            indent = lines[i][: len(lines[i]) - len(lines[i].lstrip())]
            comment = f" {m.group(2)}" if m.group(2) else ""
            eol = lines[i][len(lines[i].rstrip("\r\n")) :]
            lines[i] = f"{indent}[{blocks.name_of(new + rest)}]{comment}{eol}"
    return "".join(lines)


#: set_values's marker for a key to remove.
UNSET = object()


def set_values(text: str, key: Key, changes: Mapping[str, object]) -> str:
    """Table `key`'s settings changed in place - each key in `changes` set
    to its value, or removed when UNSET - everything else as it was. A
    dotted key (`labels.tier`) reaches into a table value."""
    doc = tomlkit.parse(text)
    table = blocks.node(doc, key)
    for dotted, value in changes.items():
        *outer, last = dotted.split(".")
        node = table
        for part in outer:
            if part not in node:
                if value is UNSET:
                    break
                node[part] = tomlkit.inline_table()
            node = node[part]
        else:
            if value is UNSET:
                if last in node:
                    del node[last]
            elif last in node or not isinstance(node, tomlkit.items.Table):
                node[last] = value
            else:
                _add_key(node, last, value)
    return blocks.keep_eol(text, doc.as_string())


def _add_key(table: tomlkit.items.Table, key: str, value: object) -> None:
    """A new key after the table's last setting - not after the comments
    that follow it, which describe the next table, nor after a sub-table's
    header, where it would join the sub-table."""
    body = table.value.body
    settings = [
        k.key
        for k, v in body
        if k is not None and not isinstance(v, tomlkit.items.Table | tomlkit.items.AoT)
    ]
    try:
        if settings:
            table.value._insert_after(settings[-1], key, value)
        else:
            table.value._insert_at(0, key, value)
    except AttributeError, KeyError, ValueError:  # tomlkit's private API moved
        table[key] = value


def tables(data: Mapping) -> list[Key]:
    """Every table a change may touch: the defaults, each environment, each
    target."""
    out: list[Key] = []
    if "defaults" in data:
        out.append(("defaults",))
    out += [("environments", n) for n in data.get("environments", {})]
    out += [("targets", n) for n in data.get("targets", {})]
    return out


def changed(before: str, after: str) -> list[dict]:
    """[{table, before, after}] for each table whose settings differ between
    two texts, with each side's block (None where it is absent); none when
    either is not TOML - a hand edit that broke the file, and its mend."""
    try:
        old, new = tomllib.loads(before), tomllib.loads(after)
    except tomllib.TOMLDecodeError:
        return []
    seen = list(dict.fromkeys([*tables(old), *tables(new)]))
    return [
        {
            "table": blocks.name_of(key),
            "before": blocks.block_text(before, key)
            if blocks.lookup(old, key) is not None
            else None,
            "after": blocks.block_text(after, key) if blocks.lookup(new, key) is not None else None,
        }
        for key in seen
        if blocks.lookup(old, key) != blocks.lookup(new, key)
    ]


def _holds_float_or_time(value: object) -> bool:
    """A float, date or time - itself or inside a list or inline table: TOML
    would write `[1.10]` back as `[1.1]` (UQS-9)."""
    if isinstance(value, float | datetime.date | datetime.time):
        return True
    if isinstance(value, list):
        return any(map(_holds_float_or_time, value))
    return isinstance(value, dict) and any(map(_holds_float_or_time, value.values()))


def parse_value(text: str) -> object:
    """A value given on the command line: a TOML value when it is one
    (`20`, `true`, `["a", "b"]`, `"quoted"`), else the text itself, so
    `ssh=deploy@prod` needs no quotes. A spelling TOML would rewrite stays
    text: a float (`1.10` is not 1.1), a date or time, an int not spelled as
    TOML writes it (`0x1F`, `+5`, `-0`) - no setting takes those, and a label meant the
    text; quote it to mean otherwise."""
    try:
        doc = tomllib.loads(f"v = {text}")
    except tomllib.TOMLDecodeError:
        return text
    if list(doc) != ["v"]:
        return text  # a line break began another key: the whole text is the value (hunt1220 #7)
    value = doc["v"]
    if _holds_float_or_time(value):
        return text
    if isinstance(value, int) and not isinstance(value, bool):
        # only as TOML writes it back: `+5` and `-0` would come back `5` and `0` (#3251)
        return value if str(value) == text.strip() else text
    return value


def text_of(path: Path) -> str:
    """The file's text, refused - not a UnicodeDecodeError's traceback - when
    it is not UTF-8, as TOML must be: one Latin-1 byte in a comment blanked
    the Services view (#2026)."""
    try:
        # bytes, not read_text: CRLF stays CRLF in every table the change leaves alone, and a
        # Windows editor's BOM is read past, not "Invalid statement" (hunt1220 configedit #9)
        return path.read_bytes().decode("utf-8-sig")
    except UnicodeDecodeError as exc:
        raise DeployError(
            "arguments", f"{path}: not UTF-8 ({exc}) - TOML is UTF-8; re-save the file as UTF-8"
        ) from None
