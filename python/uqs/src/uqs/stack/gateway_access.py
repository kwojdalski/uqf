"""What the data-access processes are started with, written by bootstrap.

gateway1's and sctp1's access lists: procs.ACCESS_LIST_OVERLAY points their
`U` columns at them - the vendored logins plus, for gateway1, the ordinary
users of scripts/torqconfig/permissions/gateway_users.csv, and for sctp1 the
outside real-time subscribers of subscriber_users.csv (#984).

The `-dataaccess` table list every rdb, hdb and gateway gets
(procs.DATAACCESS_EXTRAS): the tree's tableproperties.csv, keeping only the
tables this runtime's schema holds. TorQ refuses to start an hdb whose list
names a table its database lacks ("Missing table from HDB in schema"), and a
runtime of one profile, or of a bundle's jobs, holds only some of them.

EVERY table a desk may browse is listed: the browser reads through getdata
(#889), and getdata serves no table it is not told about. What a desk may
browse is the plant tables plus the datasets bounded workers write (#1363),
and the file is DERIVED from both - `table_properties_rows`, written by
`scripts/generate/derive.py table-properties` and held by its --check. Which columns a
table is read by is q's declaration, not Python's: a plant table's by
`.qetl.plant.read_time_column` and `.qetl.plant.read_instrument_column`
(src/etl/plant_tables.q, carried by uqs.model.plant_metadata so an installed
bundle's tables are included), a worker dataset's by `.qetl.job.bounded.read_time_column`
and `.qetl.job.bounded.read_instrument_column` (generated/q_facts.py).
Listing a table is not granting it: the gateway's query policies decide who
may read what (scripts/torqcode/gateway/querypolicy.q).

A worker dataset that is not a plant table is in the HDB only once a backfill
has written it, and TorQ exits at start when its list names a table the HDB
lacks. So its row is passed on to a runtime only while the HDB's newest
partition holds the dataset (`table_properties_lines`).
"""

from __future__ import annotations

import csv
import re
from pathlib import Path

from uqs import state
from uqs.generated import q_facts
from uqs.model import plant_metadata, schemas
from uqs.model.runtime_members import plant_tables
from uqs.paths import UqsError, UqsPaths

_DAY = re.compile(r"\d{4}\.\d{2}\.\d{2}")

#: The tree's data-access table list, under UQF_SCRIPTS.
TABLE_PROPERTIES = Path("torqconfig") / "dataaccess" / "tableproperties.csv"


def _users(paths: UqsPaths, name: str) -> list[dict[str, str]]:
    users = paths.scripts_dir / "torqconfig" / "permissions" / name
    if not users.is_file():
        return []
    # utf-8-sig: a hand-saved BOM glued to `user` broke every bootstrap (hunt1220 configedit #4)
    with users.open(newline="", encoding="utf-8-sig") as f:
        rows = list(csv.reader(f))
    out = []
    header = [cell.strip() for cell in rows[0]] if rows else []
    for line, row in enumerate(rows[1:], start=2):
        # the password as written: q's pmusers reader (("S*S";",")0:) trims the user and role only
        cells = {k: v if k == "password" else v.strip() for k, v in zip(header, row, strict=False)}
        if not any(v.strip() for v in cells.values()):
            continue
        if not cells.get("user") or not cells.get("password", "").strip():
            # csv.DictReader made a missing password the login `user:None` (hunt1220 configedit #3)
            raise UqsError(f"{users} line {line}: a user needs a name and a password")
        out.append(cells)
    return out


def gateway_users(paths: UqsPaths) -> list[dict[str, str]]:
    """The ordinary gateway users, with their passwords and roles."""
    return _users(paths, "gateway_users.csv")


def _access_lines(paths: UqsPaths, users: list[dict[str, str]]) -> list[str]:
    """Every vendored login, then each of `users` not already among them."""
    vendored = paths.torqapphome / "appconfig" / "passwords" / "accesslist.txt"
    try:
        text = vendored.read_text()
    except FileNotFoundError:
        raise UqsError(
            f"{vendored} does not exist: gateway1's and sctp1's access lists start from the "
            "starter pack's logins, so this stack cannot be prepared without it. Point "
            "TORQAPPHOME at a TorQ application that has one. A publisher attached to a stack "
            "uqf does not manage needs neither list: start it on its own, `uqs start "
            "<publisher> --base-port <stack id>` (#1847)"
        ) from None
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    known = {line.split(":", 1)[0] for line in lines}
    return lines + [f"{u['user']}:{u['password']}" for u in users if u["user"] not in known]


def gateway_access_lines(paths: UqsPaths) -> list[str]:
    """gateway1's access list: every vendored login, then each ordinary user.

    An ordinary user already in the vendored list is not repeated - and is
    still held to their role, which handlers/pmusers.q checks by name.
    """
    return _access_lines(paths, gateway_users(paths))


def subscriber_access_lines(paths: UqsPaths) -> list[str]:
    """sctp1's access list: every vendored login, then each outside
    real-time subscriber - who may subscribe to the chained tickerplant and
    log in nowhere else."""
    return _access_lines(paths, _users(paths, "subscriber_users.csv"))


#: The header TorQ's readtableproperties reads with a fixed type string.
TABLE_PROPERTIES_HEADER = (
    "proctype,tablename,primarytimecolumn,attributecolumn,instrumentcolumn,"
    "rolltimeoffset,rolltimezone,datatimezone,partitionfield"
)


def _row(table: str, time_column: str, instrument: str) -> str:
    return f",{table},{time_column},{instrument},{instrument},,,,"


def derived_row(table: str) -> str:
    """A table-properties row for a plant table: the time and instrument
    columns q declares for it (`.qetl.plant.read_time_column`,
    `.qetl.plant.read_instrument_column`), as q evaluated the plant - an
    installed bundle's tables included, which q_facts (the core tree's) is not."""
    t = plant_metadata.load().table(table)
    return _row(table, t.time_column, t.instrument_column)


def worker_datasets() -> set[str]:
    """The datasets bounded workers write that are not plant tables."""
    return set(q_facts.BOUNDED_DATASET_TIME_COLUMNS) - schemas.table_names()


def table_properties_rows() -> list[str]:
    """Every row of the tree's table list, header first: one for each plant
    table, then one for each bounded worker's dataset that is not a plant
    table, read from q's transform output (generated/q_facts.py). A dataset
    that IS a plant table takes the plant's row, because the plant definition
    is the shape stored."""
    rows = [derived_row(t) for t in sorted(schemas.table_names())]
    rows += [
        _row(
            d,
            q_facts.BOUNDED_DATASET_TIME_COLUMNS[d],
            q_facts.BOUNDED_DATASET_INSTRUMENT_COLUMNS[d],
        )
        for d in sorted(worker_datasets())
    ]
    return [TABLE_PROPERTIES_HEADER, *rows]


def hdb_tables(paths: UqsPaths) -> set[str]:
    """The tables the HDB's newest date partition holds: what TorQ's `meta`
    sees there, and so what its -dataaccess list may name. A segmented HDB's
    partitions are in the segments its `par.txt` names, not at its root
    (STACKA-9): the newest date across them, in every segment that holds it."""
    if not paths.hdb_dir.is_dir():
        return set()
    par = paths.hdb_dir / "par.txt"
    roots = (
        [
            paths.hdb_dir / ln.strip()
            for ln in par.read_text(errors="surrogateescape").splitlines()
            if ln.strip()
        ]
        if par.is_file()
        else [paths.hdb_dir]
    )
    days = [
        d for r in roots if r.is_dir() for d in r.iterdir() if d.is_dir() and _DAY.fullmatch(d.name)
    ]
    newest = max((d.name for d in days), default=None)
    return {t.name for d in days if d.name == newest for t in d.iterdir() if t.is_dir()}


def table_properties_lines(paths: UqsPaths) -> list[str]:
    """The tree's table list, with only the tables `paths`' runtime holds and
    a derived row for each held plant table it does not list; [] for a tree
    without one."""
    source = paths.scripts_dir / TABLE_PROPERTIES
    if not source.is_file():
        return []
    lines = source.read_text().splitlines()
    held = plant_tables(paths.runtime_declaration)
    rows = [ln for ln in lines[1:] if ln.strip()]
    in_hdb = hdb_tables(paths)
    datasets = worker_datasets()

    def keep(name: str) -> bool:
        if name in datasets:
            return name in in_hdb
        return held is None or name in held

    kept = [ln for ln in rows if keep(ln.split(",")[1])]
    listed = {ln.split(",")[1] for ln in kept}
    plant = schemas.table_names()
    unlisted = sorted((plant if held is None else held & plant) - listed)
    return lines[:1] + kept + [derived_row(t) for t in unlisted]


def _write_private(path: Path, lines: list[str]) -> None:
    """An access list, readable by this account alone: it holds every login's
    password. An existing file is narrowed first, since write_atomic keeps the
    old file's mode."""
    target = state.real(path)
    if target.exists():
        target.chmod(0o600)
    state.write_atomic(target, "\n".join(lines) + "\n", mode=0o600)


def write(paths: UqsPaths) -> None:
    """Both files, into the runtime's data directory."""
    _write_private(paths.generated_gateway_access, gateway_access_lines(paths))
    _write_private(paths.torqdata / "subscriber_accesslist.txt", subscriber_access_lines(paths))
    if lines := table_properties_lines(paths):
        state.write_atomic(paths.torqdata / TABLE_PROPERTIES.name, "\n".join(lines) + "\n")
