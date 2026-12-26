#!/usr/bin/env python3
"""This tree's public contract surface: exported, read back and compared.

The half of WP2 (#139, "lock the contracts before implementation ports") that
does **not** need the authority checkout. Locking contracts means comparing
two surfaces; this produces one of them mechanically, so when the other tree
is readable the comparison is a diff rather than a person reading 29 q
namespaces and nine Python modules side by side.

Writing the committed surface and checking it is current are derive.py's
`contract-surface` target, which this module renders for:

    uv run python scripts/generate/derive.py contract-surface             # export
    uv run python scripts/generate/derive.py contract-surface --out DIR   # export elsewhere
    uv run python scripts/generate/derive.py contract-surface --check     # contract diff

Comparing two arbitrary surfaces is an audit, not a generation step, so it is
this script's own command:

    uv run python scripts/generate/contract_surface.py diff A B

WHAT COUNTS AS A CONTRACT. A public function's name, rank and parameter names;
a table's columns and types; a process name and its port offset; an
environment variable. **Not** a CLI command: the surface exports no command tree, so
renaming or removing a `uqs` command does not show in `--check` (J04); the commands are
documented by the CLI's own reference and tested there. **Not** implementation bodies - two trees
may implement a function differently and still honour the same contract, and
diffing bodies would bury the handful of differences that matter under
hundreds that do not.

Parameter names are included even though q does not enforce them at call
sites, because they are the closest thing q has to a signature. A silently
reordered pair of same-typed arguments compiles, passes every shape check, and
returns a wrong number - a defect this repository has already shipped and
fixed once.

The q half is produced by `scripts/generate/export_contract_surface.q`, which must run
under KDB-X; `build_surface` invokes it and merges the result.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Any, Literal

# parents[2], not parent.parent: this file sits one level deeper since
# scripts/ was foldered (#241). Getting it wrong does not raise - it
# resolves to scripts/ and the checker reports over an empty tree.
REPO = Path(__file__).resolve().parents[2]
Q_EXPORTER = REPO / "scripts" / "generate" / "export_contract_surface.q"

#: The committed export of this tree's own surface, gated below so it cannot
#: quietly go stale - a committed baseline nothing verifies is the
#: `.qetl.coverage.require_schema` shape, where a file's existence reads as
#: protection it is not providing.
#:
#: `current/`, not `uqf-local/`. The old name distinguished this tree's
#: surface from the canonical authority's, which WP2 meant to export the same
#: way and diff against. That authority is frozen and this tree is the
#: primary lineage, so the sibling it was named against cannot now exist and
#: the suffix asked a question with no answer.
#:
#: The `diff` subcommand still takes two surface directories, so a comparison
#: against another checkout remains possible - it simply has no standing
#: counterpart to compare with. What keeps this file honest today is a
#: different job it acquired: check.py doc-references reads functions.csv as
#: its list of the functions that exist.
#:
#: A DIRECTORY OF CSVs rather than one JSON file, and the reason is review.
#: The surface is read by people comparing two trees, and JSON at indent=2
#: puts every list element on its own line: adding nine tables cost 208 diff
#: lines, where the same change is 54 rows here. A renamed function is one
#: changed line instead of a multi-line block, and the whole surface is ~670
#: rows rather than 4,911 lines.
#:
#: Not q, despite this being a q repository. Nothing in q reads this - it is
#: produced by Python merging three sources (q via subprocess, the pipeline
#: registry, an env scan) and consumed by Python alone. A q file no q process
#: loads is the shape this tree keeps finding and deleting. `docs/man.q` is a
#: q artifact because a q session loads it; this is not that. CSV keeps the
#: door open anyway: q reads it natively with `0:` if a consumer appears.
BASELINE = REPO / "docs" / "reference" / "surfaces" / "current"


def _q() -> tuple[str, dict[str, str]]:
    """Locate the q $QCMD (else q on PATH) names, or fail with the reason.

    No fallback interpreter: a q found some other way would be one the tree
    is not verified on. KDB-X or PeachQ - CI's hooks job checks the surface
    on PeachQ (#3132), and `--check` compares contracts, so a PeachQ export
    that missed a name would fail the check rather than pass it.
    """
    from uqs.interpreter import q_interpreter

    env = os.environ.copy()
    q = q_interpreter(env)
    if q is not None:
        env.setdefault("QHOME", str(Path.home() / ".kx"))
        return str(q), env
    raise SystemExit(
        "no q interpreter - set $QCMD, or put q on PATH. There is deliberately no "
        "fallback: another interpreter would export a partial surface rather "
        "than fail, which is the one outcome this must not produce."
    )


def export_q_surface() -> dict[str, Any]:
    """Run the q exporter and parse its JSON."""
    qbin, env = _q()
    result = subprocess.run(
        [qbin, str(Q_EXPORTER.relative_to(REPO)), "-q"],
        cwd=REPO,
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        timeout=120,
    )
    if result.returncode != 0:
        raise SystemExit(
            f"the q exporter failed:\n{result.stdout.decode(errors='replace')}\n"
            f"{result.stderr.decode(errors='replace')}"
        )
    out = result.stdout.decode(errors="replace").strip()
    try:
        # the document is the last line: a loaded file may print before it, as q_facts.py allows
        return json.loads(out.split("\n")[-1])
    except json.JSONDecodeError as exc:
        raise SystemExit(f"the q exporter did not emit JSON: {exc}\n{out[:400]}") from None


def export_python_surface() -> dict[str, Any]:
    """The Python side: processes and their ports (not the CLI commands: J04).

    Imported rather than parsed, because `PIPELINE_OFFSETS` is *computed* -
    an auto-allocated pipeline has `offset=None` and its real port is
    assigned at import. Reading the literal would export the declaration
    rather than the contract, and those differ for 8 of 9 processes.
    """
    sys.path.insert(0, str(REPO / "python" / "uqs" / "src"))
    from uqs.model.pipelines import PIPELINE_OFFSETS  # noqa: PLC0415
    from uqs.model.registry import PIPELINES  # noqa: PLC0415

    processes = [
        {
            "procname": p.procname,
            "proctype": p.proctype,
            "offset": PIPELINE_OFFSETS[p.procname],
            "subscribe_to": sorted(p.subscribed_tables),
            "publishes": sorted(p.published_tables),
        }
        for p in sorted(PIPELINES, key=lambda p: p.procname)
    ]
    return {"processes": processes}


def export_env_surface() -> dict[str, Any]:
    """Environment variables, from the reference page the gate already holds
    to the code. Reusing it rather than re-deriving means the two
    cannot disagree.
    """
    doc = REPO / "docs" / "reference" / "environment.md"
    if not doc.is_file():
        return {"variables": []}
    names = []
    for line in doc.read_text(encoding="utf-8").splitlines():
        # `lstrip` because the markdown formatter indents tables by two
        # spaces. Without it this loop matches nothing and the export is
        # silently EMPTY - no error, no warning, just a contract surface
        # that has stopped mentioning environment variables.
        line = line.lstrip()
        if not line.startswith("|"):
            continue
        cell = line.split("|")[1].strip()
        if cell.startswith("`") and cell.endswith("`"):
            inner = cell[1:-1]
            if inner and inner[0].isupper():
                names.append(inner)
    return {"variables": sorted(set(names))}


def build_surface() -> dict[str, Any]:
    surface = export_q_surface()
    surface.update(export_python_surface())
    surface.update(export_env_surface())
    return surface


# ------------------------------------------------------------ serialisation

#: One file per relation. The surface is four relations once flattened, and
#: one wide file with a `kind` discriminator and mostly-empty cells would be
#: worse than the JSON it replaces.
FILES = (
    "functions.csv",
    "table_columns.csv",
    "processes.csv",
    "variables.csv",
    "transports.csv",
    "meta.csv",
)

#: transports.csv's columns. `query_note` is multi-line q comment text, which is
#: why that file is written QUOTE_ALL.
TRANSPORT_FIELDS = ["name", "default", "expects", "example", "query_note"]

#: Lists live in one cell, space-separated. Safe because no q identifier,
#: table name or parameter name contains a space - asserted by
#: test_contract_surface.py rather than assumed, since the day one does the
#: surface would silently mis-round-trip rather than fail.
_SEP = " "


def _join(values: list[str]) -> str:
    return _SEP.join(values)


def _split(cell: str) -> list[str]:
    return cell.split(_SEP) if cell else []


def write_surface(out_dir: Path, surface: dict[str, Any]) -> None:
    """Write the surface as one CSV per relation, sorted for stable diffs."""
    out_dir.mkdir(parents=True, exist_ok=True)

    rows = []
    for ns in sorted(surface.get("functions", {})):
        for entry in sorted(surface["functions"][ns], key=lambda e: e["name"]):
            rows.append(
                {
                    "namespace": ns,
                    "name": entry["name"],
                    "kind": entry["kind"],
                    # Empty for a non-function. That is not just a blank: it is
                    # what tells the reader back that `params` was [] rather
                    # than [""], the q spelling of a niladic. The two always
                    # coincide, and test_contract_surface.py holds them to it.
                    "rank": "" if entry["rank"] is None else str(entry["rank"]),
                    "params": _join(entry["params"]),
                }
            )
    _write_csv(out_dir / "functions.csv", ["namespace", "name", "kind", "rank", "params"], rows)

    rows = []
    for table in sorted(surface.get("tables", {})):
        spec = surface["tables"][table]
        for column, qtype in zip(spec["columns"], spec["types"], strict=True):
            rows.append({"table": table, "column": column, "type": qtype})
    # QUOTE_ALL here and nowhere else. q's `meta` reports a GENERAL (mixed)
    # column's type as a literal SPACE, so `crypto_book,bid_prices, ` ends in
    # whitespace that is invisible in review and - worse - stripped by this
    # repository's own trailing-whitespace pre-commit hook, which would turn
    # the type into an empty string and leave `check` failing against a file
    # nothing could regenerate. Quoting makes the space survive.
    _write_csv(
        out_dir / "table_columns.csv",
        ["table", "column", "type"],
        rows,
        quoting=csv.QUOTE_ALL,
    )

    rows = [
        {
            "procname": p["procname"],
            "proctype": p["proctype"],
            "offset": str(p["offset"]),
            "subscribe_to": _join(p["subscribe_to"]),
            "publishes": _join(p["publishes"]),
        }
        for p in sorted(surface.get("processes", []), key=lambda p: p["procname"])
    ]
    _write_csv(
        out_dir / "processes.csv",
        ["procname", "proctype", "offset", "subscribe_to", "publishes"],
        rows,
    )

    _write_csv(
        out_dir / "variables.csv",
        ["name"],
        [{"name": v} for v in sorted(surface.get("variables", []))],
    )

    # How a source is reached (#616): read by the scaffold and the CLI, so
    # Python keeps no list of its own. In registration order, which is the
    # order q reports them in.
    _write_csv(
        out_dir / "transports.csv",
        TRANSPORT_FIELDS,
        [
            {**{f: t[f] for f in TRANSPORT_FIELDS}, "default": "1" if t["default"] else "0"}
            for t in surface.get("transports", [])
        ],
        quoting=csv.QUOTE_ALL,
    )

    # Provenance has nowhere else to go: CSV has no comment syntax, and
    # dropping it would lose which interpreter produced the export.
    _write_csv(
        out_dir / "meta.csv",
        ["key", "value"],
        [{"key": "generated_by", "value": surface.get("generated_by", "")}],
    )


def _write_csv(
    path: Path,
    fieldnames: list[str],
    rows: list[dict[str, str]],
    quoting: Literal[0, 1, 2, 3, 4, 5] = csv.QUOTE_MINIMAL,
) -> None:
    with path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=fieldnames, lineterminator="\n", quoting=quoting)
        writer.writeheader()
        writer.writerows(rows)


def read_surface(in_dir: Path) -> dict[str, Any]:
    """Read a CSV surface back into the same shape `build_surface` produces.

    The round trip must be exact, because `diff_surfaces` compares the two and
    any asymmetry would read as a contract change that never happened.
    """
    functions: dict[str, list[dict[str, Any]]] = {}
    for row in _read_csv(in_dir / "functions.csv", "namespace", "name"):
        rank = int(row["rank"]) if row["rank"] else None
        # A blank `params` means [""] for a function and [] for anything
        # else - see write_surface's note on `rank`.
        if row["params"]:
            params = _split(row["params"])
        else:
            params = [] if rank is None else [""]
        functions.setdefault(row["namespace"], []).append(
            {"kind": row["kind"], "name": row["name"], "params": params, "rank": rank}
        )

    tables: dict[str, dict[str, list[str]]] = {}
    for row in _read_csv(in_dir / "table_columns.csv", "table", "column"):
        spec = tables.setdefault(row["table"], {"columns": [], "types": []})
        spec["columns"].append(row["column"])
        spec["types"].append(row["type"])

    processes = [
        {
            "procname": row["procname"],
            "proctype": row["proctype"],
            "offset": int(row["offset"]),
            "subscribe_to": _split(row["subscribe_to"]),
            "publishes": _split(row["publishes"]),
        }
        for row in _read_csv(in_dir / "processes.csv", "procname")
    ]

    meta = {row["key"]: row["value"] for row in _read_csv(in_dir / "meta.csv", "key")}
    if extra := sorted(set(meta) - {"generated_by"}):
        raise ValueError(
            f"{in_dir / 'meta.csv'} holds {', '.join(extra)}, which nothing writes - "
            "regenerate it rather than editing it"
        )
    transports = [
        {**row, "default": row["default"] == "1"}
        for row in _read_csv(in_dir / "transports.csv", "name")
    ]

    return {
        "functions": functions,
        "generated_by": meta.get("generated_by", ""),
        "namespaces": sorted(functions),
        "processes": processes,
        "tables": tables,
        "transports": transports,
        "variables": [row["name"] for row in _read_csv(in_dir / "variables.csv", "name")],
    }


def _read_csv(path: Path, *key: str) -> list[dict[str, str]]:
    """One relation's rows, refusing a file that repeats a key.

    `diff_surfaces` indexes rows by key, so a duplicated row - say a stale
    copy of a transport - would vanish from the comparison while uqs, which
    reads the first copy, used the stale one (#2628).
    """
    if not path.is_file():
        raise FileNotFoundError(f"{path} is missing from the surface")
    with path.open(newline="", encoding="utf-8") as handle:
        rows = list(csv.DictReader(handle))
    counts = Counter(tuple(row[k] for k in key) for row in rows)
    repeated = sorted("/".join(k) for k, n in counts.items() if n > 1)
    if repeated:
        raise ValueError(
            f"{path} repeats {', '.join(repeated)} - one row per {'/'.join(key)}; "
            "regenerate it rather than editing it"
        )
    return rows


# --------------------------------------------------------------------- diff


def _fn_index(surface: dict[str, Any]) -> dict[tuple[str, str], dict[str, Any]]:
    """(namespace, name) -> its entry, flattened for comparison. Keyed by the pair, not the
    joined `.ns.name`: a row re-split between the two columns reads as another function."""
    out: dict[tuple[str, str], dict[str, Any]] = {}
    for ns, entries in surface.get("functions", {}).items():
        for entry in entries:
            out[(ns, entry["name"])] = entry
    return out


def _dotted(key: tuple[str, str]) -> str:
    return f".{key[0]}.{key[1]}"


def diff_surfaces(a: dict[str, Any], b: dict[str, Any], a_name: str, b_name: str) -> list[str]:
    """Report every contract difference, grouped by kind.

    Ordered most-consequential first: a function that exists on one side only
    is a bigger fact than one whose parameter was renamed, and burying the
    former under fifty of the latter is how a reviewer misses it.
    """
    lines: list[str] = []
    fa, fb = _fn_index(a), _fn_index(b)

    only_a = sorted(set(fa) - set(fb))
    only_b = sorted(set(fb) - set(fa))
    both = sorted(set(fa) & set(fb))

    rank_changed = [n for n in both if fa[n].get("rank") != fb[n].get("rank")]
    params_changed = [
        n
        for n in both
        if fa[n].get("rank") == fb[n].get("rank") and fa[n].get("params") != fb[n].get("params")
    ]
    kind_changed = [n for n in both if fa[n].get("kind") != fb[n].get("kind")]

    if rank_changed:
        lines.append(f"## Rank changed ({len(rank_changed)}) - a caller WILL break")
        for n in rank_changed:
            lines.append(f"  {_dotted(n)}: {fa[n]['rank']} -> {fb[n]['rank']}")
    if kind_changed:
        lines.append(f"\n## Kind changed ({len(kind_changed)})")
        for n in kind_changed:
            lines.append(f"  {_dotted(n)}: {fa[n]['kind']} -> {fb[n]['kind']}")
    if only_a:
        lines.append(f"\n## Only in {a_name} ({len(only_a)})")
        lines += [f"  {_dotted(n)}" for n in only_a]
    if only_b:
        lines.append(f"\n## Only in {b_name} ({len(only_b)})")
        lines += [f"  {_dotted(n)}" for n in only_b]
    if params_changed:
        lines.append(
            f"\n## Parameter names changed ({len(params_changed)}) - same rank, so this "
            "compiles either way"
        )
        for n in params_changed:
            lines.append(f"  {_dotted(n)}: {fa[n]['params']} -> {fb[n]['params']}")

    ta, tb = a.get("tables", {}) or {}, b.get("tables", {}) or {}
    for name in sorted(set(ta) | set(tb)):
        if name not in ta:
            lines.append(f"\n## Table only in {b_name}: {name}")
        elif name not in tb:
            lines.append(f"\n## Table only in {a_name}: {name}")
        elif ta[name] != tb[name]:
            lines.append(f"\n## Table schema differs: {name}")
            # strict=True: a table whose column and type lists differ in
            # length is a malformed export, and silently truncating to the
            # shorter one would hide exactly the schema drift being hunted.
            lines.append(
                f"  {a_name}: {list(zip(ta[name]['columns'], ta[name]['types'], strict=True))}"
            )
            lines.append(
                f"  {b_name}: {list(zip(tb[name]['columns'], tb[name]['types'], strict=True))}"
            )

    pa = {p["procname"]: p for p in a.get("processes", [])}
    pb = {p["procname"]: p for p in b.get("processes", [])}
    for name in sorted(set(pa) | set(pb)):
        if name not in pa:
            lines.append(f"\n## Process only in {b_name}: {name}")
        elif name not in pb:
            lines.append(f"\n## Process only in {a_name}: {name}")
        elif pa[name] != pb[name]:
            lines.append(f"\n## Process differs: {name}")
            lines.append(f"  {a_name}: {pa[name]}")
            lines.append(f"  {b_name}: {pb[name]}")

    ea = set(a.get("variables", []))
    eb = set(b.get("variables", []))
    if ea - eb:
        lines.append(f"\n## Environment variables only in {a_name}")
        lines += [f"  {v}" for v in sorted(ea - eb)]
    if eb - ea:
        lines.append(f"\n## Environment variables only in {b_name}")
        lines += [f"  {v}" for v in sorted(eb - ea)]

    if a.get("generated_by") != b.get("generated_by"):
        lines.append(
            f"\n## Generated by differs: {a.get('generated_by')!r} -> {b.get('generated_by')!r}"
        )

    xa = {t["name"]: t for t in a.get("transports", [])}
    xb = {t["name"]: t for t in b.get("transports", [])}
    for name in sorted(set(xa) | set(xb)):
        if name not in xa:
            lines.append(f"\n## Transport only in {b_name}: {name}")
        elif name not in xb:
            lines.append(f"\n## Transport only in {a_name}: {name}")
        elif xa[name] != xb[name]:
            fields = [f for f in xa[name] if xa[name][f] != xb[name].get(f)]
            lines.append(f"\n## Transport differs: {name} ({', '.join(fields)})")
    # Registration order is part of the contract (transports.csv keeps it), and the
    # comparison above is by name: a reordering alone differed in nothing (#3542 GEN-5).
    order_a = [n for n in (t["name"] for t in a.get("transports", [])) if n in xb]
    order_b = [n for n in (t["name"] for t in b.get("transports", [])) if n in xa]
    if order_a != order_b:
        lines.append(
            f"\n## Transport order differs: {a_name} {', '.join(order_a)} -> "
            f"{b_name} {', '.join(order_b)}"
        )

    return lines


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Report the contract differences between two exported surfaces. "
        "Exporting and checking this tree's own surface is "
        "`scripts/generate/derive.py contract-surface [--check]`."
    )
    sub = ap.add_subparsers(dest="command", required=True)
    dif = sub.add_parser("diff", help="report contract differences between two exports")
    dif.add_argument("a", type=Path, help="a surface directory")
    dif.add_argument("b", type=Path, help="a surface directory")
    args = ap.parse_args()

    a = read_surface(args.a)
    b = read_surface(args.b)
    lines = diff_surfaces(a, b, args.a.name, args.b.name)
    if not lines:
        print("no contract differences")
        return 0
    print("\n".join(lines))
    return 1


if __name__ == "__main__":
    sys.exit(main())
