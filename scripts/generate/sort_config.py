"""Render scripts/torqconfig/sort.csv from the plant's declared sort rules (#3035).

TorQ's wdb, sort and sortworker processes sort a table by the rows of sort.csv.
uqf's overlay (KDBSERVCONFIG puts it ahead of lib/torq's, which is never edited)
is the whole file for uqf's OWN runtimes, so it is derived, not kept in step by
hand: the `default` rows are TorQ's own, and each plant table's rows are its
`.qetl.plant.sorting` declaration in src/etl/plant_tables.q - as the plant schema
(src/etl/generated/plant_schema.json) carries it, an installed bundle's tables
included, because a bundle's `sorting[...]` lines are woven into that file.

An ATTACHED stack's sort.csv belongs to that stack and is never regenerated:
`uqs attach` appends only the attached tables' rows, reading a declaration
through the same function this does (uqs.attach.sort_file.declared_keys).

It is derive.py's `sort-config` target:

    uv run python scripts/generate/derive.py sort-config           # write
    uv run python scripts/generate/derive.py sort-config --check   # fail if stale

Needs no q.
"""

from __future__ import annotations

from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
OUT = REPO / "scripts" / "torqconfig" / "sort.csv"
#: The vendored file, read only: its `default` rows are the authority for them.
TORQ = REPO / "lib" / "torq" / "config" / "sort.csv"


def render() -> str:
    """The text of sort.csv: TorQ's header and `default` rows, then each own plant table's rules."""
    from uqs.attach.sort_file import HEADER, declared_keys, row_lines
    from uqs.model import plant_metadata

    lines = TORQ.read_text().splitlines()
    header = tuple(lines[0].split(","))
    if header != HEADER:
        raise SystemExit(f"{TORQ} has the header {','.join(header)}, expected {','.join(HEADER)}")
    defaults = [line for line in lines[1:] if line.split(",")[0] == "default"]
    if not defaults:
        raise SystemExit(f"{TORQ} has no `default` rows")
    out = ",".join(HEADER) + "\n" + "".join(f"{line}\n" for line in defaults)
    for name, table in plant_metadata.load().own().items():
        out += row_lines(HEADER, name, declared_keys(table.sorting))
    return out
