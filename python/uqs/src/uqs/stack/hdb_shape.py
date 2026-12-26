"""Is the HDB rectangular? Which partitions are short, and of what.

A partitioned kdb+ database requires every table to exist in every
partition. One missing directory does not produce a missing column or an
empty result - it fails the whole query, naming whichever table happens to
sort first:

    ./2015.01.07/arbitrage. OS reports: No such file or directory

Which is a long way from "a table you added last week is not in Sunday's
partition", and that distance is the reason this module exists. The
symptom points at an arbitrary table in an arbitrary partition; the cause
is every table added since that partition was written.

WHY IT HAPPENS, AND WHY NOTHING SELF-HEALS. TorQ does call `.Q.chk`, in
`lib/torq/code/processes/wdb.q`'s `filldb`, but only against the wdb's own
save directory and only for the partition it is currently writing. It
makes TODAY rectangular. Nothing revisits an earlier one, so a table added
on Monday never reaches Sunday's - and the vendored sample partitions,
which ship holding `quote` and `trade` and nothing else, are never touched
at all. A fresh checkout is therefore broken before it has run anything
(#348).

THE SAME FAULT HAS A SECOND LEVEL. A partition can hold every declared
table and still fail the query, because a table it holds is missing a
COLUMN added to the schema after that partition was written:

    ./2026.01.01/book/venue. OS reports: No such file or directory

Same cause, and the error is actually kinder here - it names the partition
and the column - but nothing detected it until now, and `.Q.chk` does not
address columns at all. `column_gaps` below is the table-level check one
level down.

This module only LOOKS. Filling the gaps needs q - an empty table has to
be written with its schema, a default column has to carry the declared
type, and symbol columns have to be enumerated against the HDB's sym file
- and that is `scripts/hdb/fill.q`, a schema-driven wrapper
around KX's dbmaint.q (`lib/kx-dbmaint`).
"""

from __future__ import annotations

import re
from collections.abc import Iterable
from pathlib import Path

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths

log = get_logger()

#: A partition directory: a date, the only scheme this stack writes.
_PARTITION = re.compile(r"^\d{4}\.\d{2}\.\d{2}$")


def partitions(hdb_root: Path) -> list[str]:
    """Every partition directory in a CONVENTIONAL HDB's root, oldest first.

    Sorted because the report reads as a history - the oldest partition is
    short by the most, and seeing that ordering is most of the diagnosis.

    The root alone, so refused for a segmented database: its partitions are
    in the segments `par.txt` names, and which of them q maps is its load's
    to say (stack/hdb_layout.py, #1783) - a root with no partition of its own
    would otherwise read as a database with nothing wrong.
    """
    if not hdb_root.is_dir():
        return []
    if (hdb_root / "par.txt").exists():
        raise UqsError(
            f"{hdb_root} is a segmented HDB (par.txt): its partitions are in the segments "
            "it names, which only q's load finds - set $QCMD to a KDB-X q to inspect it"
        )
    return sorted(
        entry.name
        for entry in hdb_root.iterdir()
        if entry.is_dir() and _PARTITION.match(entry.name)
    )


def roots(hdb_dir: Path) -> list[Path]:
    """Where the HDB's partitions may lie: its root and its par.txt segments."""
    par = hdb_dir / "par.txt"
    lines = par.read_text(errors="surrogateescape").split("\n") if par.is_file() else []
    return [hdb_dir, *(hdb_dir / ln.strip() for ln in lines if ln.strip())]


def declared_tables(paths: UqsPaths) -> set[str]:
    """Every table the runtime's database.q defines.

    The runtime's schema, not plant_tables.q alone: it is what the tickerplant
    loads, so it is also what every process expects the HDB to hold. A
    table defined in plant_tables.q but never reaching database.q is
    #287's bug, and a different check catches that one. Read from what q
    evaluated (plant_schema.declared_shape), never the file's text (#1781).
    """
    return set(declared_columns(paths))


#: An HDB's shape as `listing` reads it: {partition: {table: its columns}}.
Listing = dict[str, dict[str, list[str]]]

#: Where a table's `.d` and its files disagree (#3339): {partition: {table:
#: {"no_file": columns `.d` names with no file, "not_in_d": column files `.d`
#: does not name}}}. Either is a write that stopped between a column and its
#: `.d` (alter.q's `partial` state), and neither is a column the table holds.
Mismatches = dict[str, dict[str, dict[str, list[str]]]]


def listing(hdb_root: Path) -> Listing:
    """Every partition, the tables it holds and each one's columns (by
    table_shape's rule) - all `gaps` and `column_gaps` need, as data. A
    deployment builds the same thing on the server (deploy/hdb.py), and
    shape_gaps judges either."""
    return listing_and_mismatches(hdb_root)[0]


def listing_and_mismatches(hdb_root: Path) -> tuple[Listing, Mismatches]:
    """`listing`, and where a table's `.d` and files disagree - read once, by
    table_shape, the rule scripts/hdb/layout.q's report is judged by too."""
    found: Listing = {}
    odd: Mismatches = {}
    for name in partitions(hdb_root):
        found[name] = {}
        for entry in (hdb_root / name).iterdir():
            if not entry.is_dir():
                continue
            files = [f.name for f in entry.iterdir() if f.is_file()]
            held, no_file, not_in_d = table_shape(files, listed_columns(entry))
            found[name][entry.name] = sorted(held)
            if no_file or not_in_d:
                odd.setdefault(name, {})[entry.name] = {
                    "no_file": sorted(no_file),
                    "not_in_d": sorted(not_in_d),
                }
    return found, odd


def listed_columns(table_dir: Path) -> list[str] | None:
    """The columns a splayed table's `.d` names: none when there is no `.d` at
    all (q reads a table by it, so the directory holds no column), or None when
    it cannot be read here (a compressed one): then the files alone say.

    `.d` is a q symbol list written by `set`: the bytes ff 01, type 11, an
    attribute byte, four bytes q leaves 0 on disk, then each name ending in a
    NUL. Reading it is what makes a column file `.d` does not name visible: q
    and fill.q's column add go by `.d`, so such a file is no column to it.
    """
    try:
        data = (table_dir / ".d").read_bytes()
    except FileNotFoundError:
        return []
    except OSError:
        return None
    if len(data) < 8 or data[:3] != b"\xff\x01\x0b":
        return None
    names = data[8:].split(b"\0")
    if names and names[-1] == b"":
        names = names[:-1]
    try:
        return [n.decode() for n in names]
    except UnicodeDecodeError:
        return None


def table_shape(
    files: Iterable[str], listed: Iterable[str] | None
) -> tuple[set[str], set[str], set[str]]:
    """(held, no_file, not_in_d) of a splayed table: THE column rule, for the
    check and for scripts/hdb/fill.q's repair alike (#3339).

    A column is held when `.d` names it AND its file is there: q reads a
    table by its `.d`, and a name there without a file fails the query, while
    a file `.d` does not name is invisible to q - and to fill.q's column add,
    which would write declared nulls over it. Each disagreement is its own
    finding. With no readable `.d`, the files alone say (column_names).
    """
    on_disk = column_names(files)
    if listed is None:
        return on_disk, set(), set()
    named = set(listed)
    return on_disk & named, named - on_disk, on_disk - named


def shape_gaps(
    found: Listing, declared: dict[str, list[str]]
) -> tuple[dict[str, set[str]], dict[str, dict[str, set[str]]]]:
    """(missing tables, missing columns) of a listing against the declared
    tables and columns - `gaps` and `column_gaps`, on data rather than a
    directory. A table or a column nobody declares is history, never a gap."""
    tables: dict[str, set[str]] = {}
    columns: dict[str, dict[str, set[str]]] = {}
    for name in sorted(found):
        held = found[name]
        missing = set(declared) - set(held)
        if missing:
            tables[name] = missing
        short = {t: set(c) - set(held[t]) for t, c in declared.items() if t in held}
        short = {t: m for t, m in short.items() if m}
        if short:
            columns[name] = short
    return tables, columns


def gaps(hdb_root: Path, expected: set[str]) -> dict[str, set[str]]:
    """{partition: the expected tables it does not hold}.

    Empty means the database is rectangular. A partition holding tables
    nobody declares is NOT reported: an old table someone stopped
    publishing is history, not a fault, and deleting history is not this
    check's business.
    """
    return shape_gaps(listing(hdb_root), dict.fromkeys(expected, []))[0]


def describe(short: dict[str, set[str]]) -> str:
    """The gaps as a report, oldest partition first.

    Names the cause rather than the symptom: how many tables each partition
    is short, and which, because "2015.01.07 is missing 22 tables" is the
    sentence that explains the error and "arbitrage is missing" is not.
    """
    if not short:
        return "every partition holds every declared table"
    lines = [f"{len(short)} partition(s) are missing declared tables:"]
    for name in sorted(short):
        missing = sorted(short[name])
        shown = ", ".join(missing[:6])
        more = f" (+{len(missing) - 6} more)" if len(missing) > 6 else ""
        lines.append(f"  {name}: {len(missing)} missing - {shown}{more}")
    return "\n".join(lines)


def declared_columns(paths: UqsPaths) -> dict[str, list[str]]:
    """{table: its declared columns, in declaration order}, for the runtime
    at `paths` - as q evaluated them, so a definition's spacing or line
    breaks cannot hide a table or a column (#1781). Order is kept because a
    report that lists columns in schema order is readable beside the file
    the reader will open next; nothing here depends on it.
    """
    from uqs.model.plant_schema import declared_shape

    return declared_shape(paths)


def table_columns(table_dir: Path) -> set[str]:
    """The columns a splayed table holds on disk, by table_shape's rule.

    Every column is one file in the table's directory. Two exceptions make
    a bare listing wrong, and both are why this is a function:

    * `.d` records the column order and is not a column.
    * A nested column - this tree has several, `bid_prices` and friends -
      writes TWO files, `bid_prices` and `bid_prices#`. It is one column,
      named by its `bid_prices` file: a `#` file alone is not a column q
      can read, and deploy's listing (deploy/hdb.py) counts it as a gap too.
    """
    if not table_dir.is_dir():
        return set()
    files = [entry.name for entry in table_dir.iterdir() if entry.is_file()]
    return table_shape(files, listed_columns(table_dir))[0]


def column_names(files: Iterable[str]) -> set[str]:
    """The columns a splayed table's files make, by table_columns' rule: the
    one rule, whether the names come from this listing, from q's
    (stack/hdb_layout.py) or from deploy's on a server (deploy/hdb.py LIST_PY,
    which holds the same rule). A nested column's `#` file is part of the
    column its bare file names, never one by itself (TWINS-4)."""
    return {name for name in files if name != ".d" and not name.endswith("#")}


def column_gaps(hdb_root: Path, declared: dict[str, list[str]]) -> dict[str, dict[str, set[str]]]:
    """{partition: {table: the declared columns it does not hold}}.

    Only tables the partition actually holds are examined: one it lacks
    entirely is `gaps`' finding, not this one, and reporting it twice would
    make a fresh checkout's output twice as long for one fault.

    A column on disk that nothing declares is NOT reported, for the same
    reason `gaps` ignores an undeclared table: it is history.
    """
    return shape_gaps(listing(hdb_root), declared)[1]


def describe_columns(short: dict[str, dict[str, set[str]]]) -> str:
    """The column gaps as a report, oldest partition first.

    One line per (partition, table), because that pair is what the fix acts
    on and what the kdb+ error names.
    """
    if not short:
        return "every table holds every declared column"
    total = sum(len(cols) for tables in short.values() for cols in tables.values())
    lines = [f"{total} column(s) missing across {len(short)} partition(s):"]
    for name in sorted(short):
        for table in sorted(short[name]):
            missing = sorted(short[name][table])
            shown = ", ".join(missing[:6])
            more = f" (+{len(missing) - 6} more)" if len(missing) > 6 else ""
            lines.append(f"  {name}/{table}: {shown}{more}")
    return "\n".join(lines)


def describe_mismatches(odd: Mismatches) -> str:
    """Where a table's `.d` and its files disagree, as a report: a fault of
    its own, which `--apply` refuses to fill over (scripts/hdb/fill.q)."""
    if not odd:
        return "every table's .d names exactly its column files"
    lines = [f"{sum(len(t) for t in odd.values())} table(s) whose .d and column files disagree:"]
    for name in sorted(odd):
        for table in sorted(odd[name]):
            m = odd[name][table]
            said = []
            if m["not_in_d"]:
                said.append(f"file(s) .d does not name: {', '.join(m['not_in_d'])}")
            if m["no_file"]:
                said.append(f".d names, no file: {', '.join(m['no_file'])}")
            lines.append(f"  {name}/{table}: " + "; ".join(said))
    lines.append(
        "  a write stopped between a column and its .d: check each file, then add it to .d "
        "or delete it by hand - --apply never writes over a column file"
    )
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    """`python -m uqs.stack.hdb_shape declared --runtime NAME`: print, as
    JSON, {table: columns} the runtime's schema declares in the tree uqs is
    imported from.

    For `uqs deploy build` (deploy/build.py's declared_shape), which runs it
    with PYTHONPATH at a staged release, so the job graph, the bundle ledger
    and plant_tables.q it reads are all the release's - not the builder's
    (#1163)."""
    import json
    import sys

    from uqs.paths import UqsError, paths_for_root, repo_root

    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) != 3 or args[0] != "declared" or args[1] != "--runtime":
        print("usage: hdb_shape declared --runtime NAME", file=sys.stderr)
        return 2
    try:
        shape = declared_columns(paths_for_root(repo_root(), args[2]))
    except (UqsError, OSError, ValueError) as exc:
        print(f"hdb_shape: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(shape))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
