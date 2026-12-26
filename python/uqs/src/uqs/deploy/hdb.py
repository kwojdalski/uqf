"""The shared HDB against the release's schema, before anything starts (#870).

Releases share the HDB under the data directory across upgrades. A release
that adds a table or a column meets older partitions without it, and a
partitioned query then fails on the first short one. A release that CHANGES a
column's type meets partitions storing the old one - a migration, which no
fill can make right.

prepare runs the release's own `uqs data check --json` against the shared
HDB, once its .venv exists, so the release judges the HDB by its own schema:

  - a column whose type changed is always refused, naming each one;
  - a partition out of its declared sort order is always refused: rewriting it
    is a migration, which needs the stack stopped, and prepare runs while the
    previous release still serves (#3179);
  - so is a check that is not ok for a reason this gate does not name;
  - missing tables or columns are refused unless --override fix-hdb, which runs
    `data check --apply --additive --yes` (additive and idempotent: an empty copy of
    each missing table, each missing column as its type's null - never the
    migrating --apply) and checks again.

A dry run cannot run the release's code - nothing of it is on the server yet -
so the plan judges a listing of the HDB taken on the server (LIST_PY) against
the shape `uqs deploy build` recorded in the manifest (`hdb_shape`), with
stack/hdb_shape.py's own rule. Types need q and the release, so the plan
says they are checked in prepare.
"""

from __future__ import annotations

import json

from uqs.deploy.config import DeployError
from uqs.deploy.lock import lost
from uqs.deploy.remote import diagnostic, q, script
from uqs.deploy.stages import Deployment
from uqs.runtimes import RUNTIMES
from uqs.stack import hdb_shape

#: The HDB at argv[1] much as hdb_shape.listing_and_mismatches reads one:
#: {"partitions": {partition: {table: [columns]}}, "mismatches": {partition:
#: {table: {"no_file", "not_in_d"}}}}, by the same rules - date-named
#: partitions, a column held when `.d` names it and its file is there, a
#: nested column's `#` file never one, the files alone when `.d` cannot be
#: read here (hdb_shape.table_shape and listed_columns; tests hold the two
#: equal). A table whose `.d` and files disagree (#3339) is in "mismatches",
#: which prepare's data check refuses too. Both empty for no HDB. A segmented one
#: (par.txt) prints SEGMENTED instead: its partitions are in the segments,
#: which only q's load finds - prepare's data check asks it.
LIST_PY = r"""
import json, os, re, sys
root = sys.argv[1]
out, odd = {}, {}
if os.path.isfile(os.path.join(root, "par.txt")):
    print("SEGMENTED")
    sys.exit(0)
def listed(d):
    try:
        with open(os.path.join(d, ".d"), "rb") as f:
            data = f.read()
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
if os.path.isdir(root):
    for p in sorted(os.listdir(root)):
        if not re.match(r"^\d{4}\.\d{2}\.\d{2}$", p) or not os.path.isdir(os.path.join(root, p)):
            continue
        tables = {}
        for t in os.listdir(os.path.join(root, p)):
            d = os.path.join(root, p, t)
            if os.path.isdir(d):
                names = (f for f in os.listdir(d) if f != ".d" and not f.endswith("#"))
                files = {f for f in names if os.path.isfile(os.path.join(d, f))}
                named = listed(d)
                if named is None:
                    tables[t] = sorted(files)
                    continue
                tables[t] = sorted(files & set(named))
                no_file, not_in_d = set(named) - files, files - set(named)
                if no_file or not_in_d:
                    m = {"no_file": sorted(no_file), "not_in_d": sorted(not_in_d)}
                    odd.setdefault(p, {})[t] = m
        out[p] = tables
print(json.dumps({"partitions": out, "mismatches": odd}))
"""


def hdb_root(dep: Deployment) -> str:
    """Where the release's processes find the HDB: <data root>/<runtime>/hdb."""
    return f"{dep.cfg.data_root}/{RUNTIMES[dep.runtime].data_dir}/hdb"


def planned(dep: Deployment, manifest: dict) -> str:
    """The dry run's line: what --override fix-hdb would fill, from the server's
    listing and the manifest's declared shape."""
    declared = manifest.get("hdb_shape")
    if not declared:
        return "not judged - the artifact records no hdb_shape (built before #870)"
    out = dep.run("preflight", "listing the HDB", f"python3 -c {q(LIST_PY)} {q(hdb_root(dep))}")
    last = out.strip().splitlines()[-1]
    if last == "SEGMENTED":
        return "not judged - a segmented HDB (par.txt) is judged by q's own load in prepare"
    found = json.loads(last)
    odd = found["mismatches"]
    if odd:
        named = "; ".join(f"{p}/{t}" for p in sorted(odd) for t in sorted(odd[p]))[:300]
        return (
            f"{sum(len(t) for t in odd.values())} table(s) whose .d and column files disagree "
            f"({named}) - refused in prepare, never filled: check each column file on the "
            "server and add it to .d or delete it by hand"
        )
    tables, columns = hdb_shape.shape_gaps(found["partitions"], declared)
    if not tables and not columns:
        return "every partition holds every declared table and column; types checked in prepare"
    n_tables = sum(len(t) for t in tables.values())
    n_cols = sum(len(c) for by in columns.values() for c in by.values())
    parts = len({*tables, *columns})
    return (
        f"{n_tables} missing table(s) and {n_cols} missing column(s) in {parts} partition(s) - "
        + (
            "filled by --override fix-hdb"
            if dep.cfg.fix_hdb
            else "refused without --override fix-hdb"
        )
        + "; types checked in prepare"
    )


def _check(dep: Deployment, release: str, fix: bool) -> dict:
    argv = "--apply --additive --yes --json" if fix else "--json"
    # the fill writes the shared HDB: fenced by deploy.lock, as every other
    # write a push makes beside the running stack is (#2978)
    guard = dep.locker.guard() if fix else []
    r = dep.remote.run(
        script(*guard, *dep.in_release(release, f".venv/bin/uqs data check {argv}")),
        dep.cfg.command_timeout,
        "hdb",
    )
    if guard and (holder := lost(r)) is not None:
        raise dep.locker.lost(holder)
    out = r.stdout or ""
    try:
        found = json.loads(out[out.index("{") :])
    except ValueError:
        raise DeployError(
            "hdb", f"the release's data check printed no result: {diagnostic(r)}"
        ) from None
    # a refusal ({"ok": false, "error"}) is no verdict on the HDB, never "no HDB"
    if not isinstance(found, dict) or "error" in found or "present" not in found:
        said = (found.get("error") if isinstance(found, dict) else None) or diagnostic(r)
        raise DeployError("hdb", f"the release's data check refused (exit {r.returncode}): {said}")
    return found


def _refuse_migrations(found: dict) -> None:
    """Refuse what only a migration with the stack stopped repairs: a changed type,
    an unsorted partition, a table whose .d and files disagree (#3339), or a not-ok
    check this gate cannot name."""
    changed = found.get("type_changes") or []
    if changed:
        named = "; ".join(
            f"{c['partition']} {c['table']}.{c['column']} stored as {c['on_disk']}, "
            f"declared {c['declared']}"
            for c in changed[:10]
        )
        raise DeployError(
            "hdb",
            f"{len(changed)} HDB column(s) changed type - a migration, never filled: {named}",
        )
    unsorted = found.get("unsorted") or []
    if unsorted:
        named = "; ".join(f"{u['partition']} {u['table']}: {u['why']}" for u in unsorted[:6])
        raise DeployError(
            "hdb",
            f"{len(unsorted)} HDB partition(s) out of their declared sort order ({named}) - "
            "rewriting them is a migration, never run beside a running stack: stop the stack "
            "and run `uqs data check --apply` on the server, then push again",
        )
    odd = found.get("column_file_mismatches") or {}
    if odd:
        named = "; ".join(f"{p}/{t}" for p in sorted(odd) for t in sorted(odd[p]))[:300]
        raise DeployError(
            "hdb",
            f"HDB table(s) whose .d and column files disagree ({named}) - a write that stopped "
            "half-way, which no fill writes over: check each column file on the server and add "
            "it to .d or delete it by hand, then push again",
        )
    gaps = found.get("missing_tables") or found.get("missing_columns")
    if why := found.get("hdb_unmounted"):
        raise DeployError("hdb", str(why))
    # `whole` leaves out the days no end of day wrote: the server operator's to replay, before or
    # after a push. A release without it says `ok`.
    if found.get("whole", found.get("ok")) is False and not gaps:
        said = str(found)[:300]
        raise DeployError(
            "hdb", f"the release's data check is not ok for a reason deploy cannot name: {said}"
        )


def check(dep: Deployment, release: str) -> dict:
    """The release's data check against the shared HDB; refuses what a
    deployment must not start on. Returns what the report records."""
    found = _check(dep, release, fix=False)
    if not found.get("present"):
        return {"hdb": "absent"}
    _refuse_migrations(found)
    missing = {
        "tables": found.get("missing_tables", {}),
        "columns": found.get("missing_columns", {}),
    }
    result = {"hdb": "ok", "types_checked": found.get("types_checked", False)}
    if not missing["tables"] and not missing["columns"]:
        return result
    if not dep.cfg.fix_hdb:
        parts = sorted({*missing["tables"], *missing["columns"]})
        raise DeployError(
            "hdb",
            f"{len(parts)} HDB partition(s) lack tables or columns this release declares "
            f"({', '.join(parts[:6])}{' ...' if len(parts) > 6 else ''}) - pass --override fix-hdb "
            "--reason REASON to fill them (additive: missing tables empty, missing columns null)",
        )
    after = _check(dep, release, fix=True)
    if after.get("missing_tables") or after.get("missing_columns"):
        raise DeployError(
            "hdb",
            "data check --apply --additive left tables or columns missing - what only the "
            "migration derives (config_id, say): stop the stack and run `uqs data check --apply` "
            "on the server, then push again",
        )
    _refuse_migrations(after)
    return {**result, "hdb": "filled", "filled": missing}
