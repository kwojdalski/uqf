"""`uqs table apply --experimental --attachment NAME`: the same change, on an attached stack.

Everything goes through the attachment's own channel (attach/live_schema_remote.py for the plant and
its holders, the existing `--attachment` HDB path of `uqs data alter` for the earlier partitions);
this machine's own stack is never asked or changed. There is no plant_tables.q for the attached
stack here, so the declared shape is the attached plant's live columns plus the `--column NAME:TYPE`
given on the command line, and a column the plant already has with another type is refused.

The earlier partitions get the column through hdb/alter.q's `-addcol`, with its plan, journal and
undo, on the stack's host over ssh. The attached stack's own writers take no part in uqf's HDB
write lock, so the write is refused unless `--override no-hdb-coordinator --reason TEXT` says the
run is attended; what could race is printed.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass, replace
from typing import Any

from uqs.attach import config as attach_config
from uqs.attach import hdb_where, service
from uqs.attach import hdb_write_policy as policy
from uqs.attach.live_schema_remote import AttachedPlant
from uqs.cli.data import hdb_scope
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import live_schema
from uqs.stack.hdb_alter import Request

#: Simple types hdb/alter.q's -addcol takes (a nested column cannot be added to a saved partition).
SIMPLE = "bgxhijefcpmdznuvts"
COMMAND = policy.LIVE_SCHEMA_COMMAND


@dataclass
class Prepared:
    """The plan, and the three steps `live_schema.apply` runs for it."""

    plan: live_schema.Plan
    plant: AttachedPlant
    regenerate: Callable[[], bool]
    fill: Callable[[], bool]
    reload: Callable[[], list[dict[str, Any]]]


def parse_columns(values: list[str] | None) -> list[tuple[str, str]]:
    """`--column NAME:TYPE`, each a simple type letter; required for an attachment."""
    if not values:
        raise UqsUsageError(
            "an attached stack has no plant_tables.q here: give each new column as "
            "--column NAME:TYPE (a q type letter, e.g. venue:s)"
        )
    out = []
    for v in values:
        name, _, ty = v.partition(":")
        if not name or len(ty) != 1 or ty not in SIMPLE:
            raise UqsUsageError(
                f"--column {v!r}: expected NAME:TYPE with one simple q type letter "
                f"({SIMPLE}); a nested column (a string) cannot be added to the attached "
                "HDB's saved partitions"
            )
        if any(name == n for n, _ in out):
            raise UqsUsageError(f"--column {v!r}: {name} is given twice")
        out.append((name, ty))
    return out


def declared_with(live: dict | None, wanted: list[tuple[str, str]]) -> tuple[list, list[str]]:
    """(the declared shape, the clashes): the plant's live columns, then each wanted column it
    lacks. A wanted column the plant has with another type is a clash, left out of the shape."""
    have = list(zip(live["columns"], live["types"], strict=True)) if live else []
    kinds = dict(have)
    clash = [
        f"{n} is already a column of the plant as type {kinds[n]}, not {t}: "
        "a live change only adds columns"
        for n, t in wanted
        if n in kinds and kinds[n] != t
    ]
    return have + [(n, t) for n, t in wanted if n not in kinds], clash


def prepare(
    name: str,
    table: str,
    columns: list[str] | None,
    *,
    experimental: bool,
    on_target: bool,
    waived: dict[str, str],
    base_port: int | None,
) -> Prepared:
    if base_port is not None:
        raise UqsUsageError(
            "--base-port names this machine's own stack, not the attachment's: drop one"
        )
    att = attach_config.load(name)
    if not att.live_schema:
        raise UqsError(
            f"attachment {name} has not opted in to live schema changes: set "
            '"live_schema": true in its attachment.json (docs/guides/live-schema-change.md) - '
            "or restart the attached stack instead"
        )
    wanted = parse_columns(columns)
    plant = AttachedPlant(att, service.ipc_for(att), table)
    live = plant.survey(table) if plant.has_change_function() else None
    declared, clash = declared_with(live, wanted)
    p = live_schema.plan(
        table,
        declared,
        plant,
        experimental=experimental,
        on_target=on_target,
        require_capable=True,
    )
    p.refusals += clash
    spec = next((t for t in att.tables if t.name == table), None)
    if spec is not None and p.added:
        # attach/schema.py compares a table exactly, so verify and drift report the new column as
        # a difference, and the attachment's own job keeps publishing the old shape: padded by the
        # plant today, refused tomorrow
        p.warnings.append(
            f"attachment {name} records {table} with {len(spec.columns)} column(s): until it is "
            "planned again with the new column, its job publishes the old shape (padded today, "
            f"refused after the day rolls) and `uqs job attachment` checks report {table} as "
            "drifted"
        )
    fill, readers = _no_fill, []
    if p.added and not p.refusals:
        try:
            fill, readers = _hdb(p, att.name, table, waived)
        except UqsError as exc:
            p.refusals.append(str(exc))
    return Prepared(p, plant, lambda: False, fill, lambda: readers)


def _no_fill() -> bool:
    return False


def _planned(handle: Any, req: Request, n: str, t: str) -> dict[str, Any] | None:
    """The dry run of adding `n:t` to the attached HDB, or None when there is nothing to fill: every
    partition holding the table already has it as `t` (an earlier run of this apply stopped after
    it: a re-run skips it), or no partition holds the table yet (its first day). Another type is
    refused naming both; any other refusal is passed on."""
    doc = handle.run(req, apply=False)
    if doc.get("status") == "planned":
        return doc
    why = str(doc.get("refused") or doc.get("failed"))
    if "no partition holds" in why:
        return None
    src = doc.get("source") or {}
    have = dict(zip(src.get("cols", []), src.get("types", ""), strict=False))
    if "already a column" in why and n in have:
        if have[n] == t:
            return None
        raise UqsError(
            f"the attached HDB already has {n} as type {have[n]}, not {t}: a live change only "
            "adds columns"
        )
    raise UqsError(f"the attached HDB ({handle.source}) refuses {n}: {why}")


def _hdb(
    p: live_schema.Plan, name: str, table: str, waived: dict[str, str]
) -> tuple[Callable[[], bool], list[dict[str, Any]]]:
    """The attached HDB: resolved as `uqs data alter --attachment` resolves it (verified, pinned,
    its writers and end-of-day fence checked), each column's dry run shown, and the fill closure."""
    handle = hdb_scope.resolve(name, None, writes=True, command=COMMAND, waived=waived)
    assert handle.where is not None
    # nothing says the stack's own writers honor uqf's HDB write lock: refused unless waived
    hdb_where.require_coordinator(handle.where, waived=waived, command=COMMAND)
    handle.accepted = list(handle.where.accepted)
    readers: list[dict[str, Any]] = []
    shown: dict[str, str] = {}  # column -> the journal the plan told the operator to undo with

    def request(n: str, t: str) -> Request:
        return Request(handle.hdb, table, "addcol", f"{n}:{t}")

    for n, t in p.added:
        doc = _planned(handle, request(n, t), n, t)
        if doc is None:
            p.warnings.append(
                f"HDB {handle.hdb}: nothing to add {n} ({t}) to in {table}'s partitions (already "
                "there from an earlier run, or none saved yet): left as it is"
            )
            continue
        shown[n] = str(doc.get("journal") or "")
        touched = len(doc.get("partitions_touched", []))
        p.warnings.append(
            f"HDB {handle.hdb}: {n} ({t}) is added, null, to {touched}"
            f" earlier partition(s) of {table} ({handle.source}); undo with "
            f"`uqs data alter --attachment {name} --undo {doc.get('journal')}`"
        )
    p.warnings.append(
        f"no HDB coordinator: {name}'s own writers do not honor uqf's write lock; a wdb, sort or "
        "compression job rewriting or reloading a partition while the column is added to it can "
        "race (the end-of-day check is made just before the write)"
    )

    def fill() -> bool:
        for n, t in p.added:
            req = request(n, t)
            doc = _planned(handle, req, n, t)
            if doc is None or not doc.get("steps"):
                continue
            done = hdb_scope.apply_plan(
                handle,
                replace(req, journal=shown.get(n) or doc.get("journal") or None),
                as_json=False,
                yes=True,  # the operator was asked once, before the whole apply
                what=f"Add {n} to {table}",
            )
            if done.get("status") != "applied":
                raise UqsError(f"the attached HDB write of {n}: {done.get('failed') or done}")
            readers.extend(done.get("readers", []))
        return True

    return fill, readers
