"""A TorQ sort.csv as its loader reads it, and the only two edits an attachment
makes to one: append a table's declared rows, and take exactly those rows out
again (#1517). The lifecycle around them is in sorting.py.

`.sort.getsortcsv` reads the file with `("SSSB";enlist",")0:` - a header naming
the columns, fields unquoted and trimmed, `sort` a boolean, an empty line a row
of nulls, and no comment lines; `parse` reads it exactly so (#2914). So nothing
can mark the rows an attachment added: what was added is recorded in the
manifest instead, as the exact text, and a removal proves the text is still
there, once, as whole lines, and alone for its table.
"""

from __future__ import annotations

import hashlib
import json
import shutil
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

from uqs import state
from uqs.attach.config import AttachmentError, file_locked, replace_shared
from uqs.attach.schema import TableSpec

#: sort.csv's columns as TorQ's loader requires them: `sort` last, as the `B` it parses.
HEADER = ("tabname", "att", "column", "sort")
#: The manifest operation that records rows added to (or reused in) one file for one table.
#: How q's `B` parse reads a true boolean: one of these characters, alone.
_TRUE = ("1", "t", "T", "y", "Y")
_CODEC = ("utf-8", "surrogateescape")

#: (att, column, sort) - one sort.csv row without its table
Key = tuple[str, str, bool]


def sha(text: str) -> str:
    return hashlib.sha256(text.encode(*_CODEC)).hexdigest()


def declared_keys(sort: Iterable[tuple[str, str]]) -> list[Key]:
    """The rows a declared rule - (column, attribute) pairs in sort order, as
    `.qetl.plant.sorting` gives them - stands for: each column sorted, in order.
    The one reading of a declaration: attach appends these rows to an attached
    stack's file, and derive.py's `sort-config` writes them into uqf's own."""
    return [(att, column, True) for column, att in sort]


def declared(spec: TableSpec) -> list[Key]:
    """The rows `spec`'s declaration stands for: each column sorted, in order."""
    return declared_keys(spec.sort)


def row_lines(header: Iterable[str], table: str, keys: list[Key], newline: str = "\n") -> str:
    """The lines for `keys` of `table`, columns in `header`'s order."""
    out = []
    for att, column, sorted_ in keys:
        cell = {"tabname": table, "att": att, "column": column, "sort": "1" if sorted_ else "0"}
        out.append(",".join(cell[h] for h in header) + newline)
    return "".join(out)


def keys_of(rows: list[list]) -> list[Key]:
    return [(str(a), str(c), bool(s)) for a, c, s in rows]


def as_lists(keys: list[Key]) -> list[list]:
    return [[a, c, s] for a, c, s in keys]


@dataclass(frozen=True)
class Rule:
    """One sort.csv row, as `.sort.params` holds it."""

    table: str
    att: str
    column: str
    sort: bool

    @property
    def key(self) -> Key:
        return (self.att, self.column, self.sort)


def own(rules: list[Rule] | tuple[Rule, ...], table: str) -> list[Key]:
    return [r.key for r in rules if r.table == table]


def others(rules: list[Rule] | tuple[Rule, ...], tables: set[str]) -> list[Rule]:
    return [r for r in rules if r.table not in tables]


# ---------------------------------------------------------------------- the file


def _lines(text: str) -> list[str]:
    parts = text.split("\n")
    return [p + "\n" for p in parts[:-1]] + ([parts[-1]] if parts[-1] else [])


def _bare(line: str) -> str:
    return line.removesuffix("\n").removesuffix("\r")


def _fields(line: str) -> list[str]:
    """One line's fields as q's `0:` reads them with `enlist ","` (#2914), as
    KDB-X does: a field is quoted only when it starts with `"`, and a comma then
    splits it only outside quotes; its first character, and its last if that is
    a `"`, are dropped, and a doubled `""` stays as it is. Then each is trimmed of
    spaces, tabs and carriage returns, the characters KDB-X's `0:` trims."""
    out, at, n = [], 0, len(line)
    while True:
        if at < n and line[at] == '"':
            end, inside = at, False
            while end < n and (inside or line[end] != ","):
                inside ^= line[end] == '"'
                end += 1
            raw = line[at + 1 : end]
            raw = raw[:-1] if raw.endswith('"') else raw
        else:
            end = line.find(",", at)
            end = n if end < 0 else end
            raw = line[at:end]
        out.append(raw.strip(" \t\r"))
        if end >= n:
            return out
        at = end + 1


@dataclass(frozen=True)
class SortFile:
    """A sort.csv as TorQ's loader reads it, and its exact text."""

    path: Path
    text: str
    header: tuple[str, ...]
    rules: tuple[Rule, ...]
    newline: str

    @property
    def sha(self) -> str:
        return sha(self.text)

    def run(self, table: str, keys: list[Key]) -> str:
        """The lines that add `keys` for `table`, in this file's column order and line ending."""
        return row_lines(self.header, table, keys, self.newline)

    def separator(self) -> str:
        """What goes before a run so it starts on a line of its own."""
        return self.newline if self.text and not self.text.endswith("\n") else ""


def parse(path: Path, text: str) -> SortFile:
    """`text` read as `.sort.getsortcsv` reads it, `("SSSB";enlist",")0:` (#2914):
    the header names the columns; fields are unquoted and trimmed (`_fields`);
    `sort` is true only for one of `_TRUE` alone - `true` or `yes` is false; a
    row short of fields has nulls for the rest and one with more has them
    ignored; an empty line is a row of nulls. Read any other way, a rule in the
    file differs from the one the process holds, and no reload clears that.
    Raises AttachmentError for a header TorQ's loader would not take."""
    lines = _lines(text)
    if not lines:
        raise AttachmentError(f"{path} is empty: TorQ's loader needs the header {','.join(HEADER)}")
    header = tuple(_fields(_bare(lines[0])))
    if sorted(header) != sorted(HEADER) or header[-1] != "sort":
        raise AttachmentError(
            f"{path} has the header {','.join(header)!r}; TorQ's loader parses "
            f"{','.join(HEADER)} with `sort` last"
        )
    rules: list[Rule] = []
    for line in lines[1:]:
        cells = (_fields(_bare(line)) + [""] * len(HEADER))[: len(HEADER)]
        d = dict(zip(header, cells, strict=True))
        rules.append(Rule(d["tabname"], d["att"], d["column"], d["sort"] in _TRUE))
    newline = "\r\n" if lines[0].endswith("\r\n") else "\n"
    return SortFile(path, text, header, tuple(rules), newline)


def read(path: Path) -> SortFile:
    return parse(path, path.read_bytes().decode(*_CODEC))


def _replace(target: Path, text: str, backup_dir: Path) -> str:
    """Back `target` up into `backup_dir`, then replace it whole through
    config.replace_shared, as the schema file and process.csv are. Returns the
    backup's path."""
    backup_dir.mkdir(parents=True, exist_ok=True)
    before = target.read_bytes()
    backup = backup_dir / f"{target.name}.{hashlib.sha256(before).hexdigest()[:12]}.bak"
    if not backup.exists():
        shutil.copy2(target, backup)
    replace_shared(target, text.encode(*_CODEC))
    return str(backup)


def _record_path(path: Path, backup_dir: Path) -> Path:
    """The shared separator record for the sort.csv at `path`: one file beside the
    attachments' folders (backups sit at <root>/<name>/backups), so every
    attachment on that file reads and writes the same one (#3516)."""
    key = hashlib.sha256(str(path.resolve()).encode(*_CODEC)).hexdigest()[:16]
    return backup_dir.parent.parent / "sort_separators" / f"{key}.json"


def _record_read(record: Path) -> dict | None:
    try:
        return json.loads(record.read_text())
    except FileNotFoundError:
        return None


def _record_write(record: Path, data: dict | None) -> None:
    """Replace, or with None delete, the record. Called under the sort.csv's lock."""
    if data is None:
        record.unlink(missing_ok=True)
        return
    state.write_atomic(record, json.dumps(data))


def add(path: Path, expected: str, table: str, keys: list[Key], backup_dir: Path) -> dict:
    """Append `keys` for `table` to the file at `path` - which must still hash to
    `expected` - and say exactly what was added. Raises AttachmentError otherwise.
    The file's lock is held from that check to the replace: the file is shared
    by every attachment on the stack, and one's rows must not be lost to
    another's write landing in between (#2909)."""
    with file_locked(path):
        current = read(path)
        if current.sha != expected:
            raise AttachmentError(
                f"{path} changed since it was planned (another edit is in progress, or was "
                "made): nothing was written - plan again"
            )
        sep, run = current.separator(), current.run(table, keys)
        after = current.text + sep + run
        # The line ending belongs to the attachments as a group, not to the one that
        # added it: the last of their runs to go takes it out (#3516). The record is
        # written first and put back if the file then fails, so no rows are in the
        # file without it; a run already recorded (a killed attempt) is not added twice.
        record_at = _record_path(path, backup_dir)
        before = _record_read(record_at)
        record = before if before is not None or not sep else {"separator": sep, "runs": []}
        mine = None if record is None else {**record, "runs": [*record["runs"], run]}
        if mine is not None:
            mine["runs"] = [*dict.fromkeys(mine["runs"])]
            _record_write(record_at, mine)
        try:
            backup = _replace(path, after, backup_dir)
        except BaseException:
            _record_write(record_at, before)
            raise
    return {
        "path": str(path),
        "run": run,
        "rows": as_lists(keys),
        "separator": sep,
        "sha_before": expected,
        "sha_after": sha(after),
        "backup": backup,
    }


def _whole_line_matches(text: str, run: str) -> list[int]:
    """Where `run` sits in `text` as whole lines - a contiguous slice of lines that
    starts at a line boundary - as character offsets. A plain substring search
    would also find `trade,p,sym,1` inside `fxtrade,p,sym,1` (#1662)."""
    lines, want = _lines(text), _lines(run)
    if not want or not run.endswith("\n"):
        return []
    offsets, at = [], 0
    for i, line in enumerate(lines):
        if lines[i : i + len(want)] == want:
            offsets.append(at)
        at += len(line)
    return offsets


def removal_problems(post: dict, table: str) -> list[str]:
    """Why the rows recorded in `post` cannot be taken out of the file: gone, edited,
    or joined by other rows for the table. Empty when they are exactly as written."""
    path = Path(post["path"])
    if not path.is_file():
        return [f"{path} no longer exists"]
    try:
        current = read(path)
    except AttachmentError as exc:
        return [str(exc)]
    found = len(_whole_line_matches(current.text, post["run"]))
    if not found and post.get("removing"):
        return []  # an earlier detach attempt took them out (remove finishes it)
    if found != 1:
        return [
            f"the sort.csv rows this attachment added for {table} are "
            + ("no longer in" if not found else "more than once in")
            + f" {path} as written (an operator changed them)"
        ]
    if own(current.rules, table) != keys_of(post["rows"]):
        return [f"{path} has sort.csv rows for {table} besides the ones this attachment added"]
    return []


def remove(post: dict, table: str, backup_dir: Path) -> dict:
    """Take out the rows recorded in `post` - only if removal_problems is empty -
    under the file's lock from that check to the replace (#2909)."""
    path, run = Path(post["path"]), post["run"]
    if not path.is_file():
        raise AttachmentError(f"{path} no longer exists")
    with file_locked(path):
        text = read(path).text
        # `removing`: the journal says an earlier attempt began this removal. Its rows
        # being gone then is its own work, not an operator's edit: finish the record.
        if post.get("removing") and not _whole_line_matches(text, run):
            rest, backup = text, post.get("removal_backup", "")
        else:
            if found := removal_problems(post, table):
                raise AttachmentError("; ".join(found))
            (at,) = _whole_line_matches(text, run)
            rest = text[:at] + text[at + len(run) :]
            backup = None
        record_at = _record_path(path, backup_dir)
        record = _record_read(record_at)
        if record is not None:
            runs = list(record["runs"])
            if run in runs:
                runs.remove(run)
            # a run whose add was killed before the file write is not in the file: no run
            runs = [r for r in runs if _whole_line_matches(rest, r)]
            if backup is None and not runs and rest.endswith(record["separator"]):
                rest = rest[: -len(record["separator"])]  # the last run out takes the line ending
        if backup is None:
            backup = _replace(path, rest, backup_dir)
        if record is not None:
            _record_write(record_at, {**record, "runs": runs} if runs else None)
    return {"sha_removed": sha(rest), "removal_backup": backup}


def describe(keys: list[Key]) -> str:
    return "; ".join(f"{c}{'' if s else ' (unsorted)'}{f' {a}#' if a else ''}" for a, c, s in keys)
