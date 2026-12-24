"""Hold the q library's module graph to a reviewed, acyclic edge list (#626).

The library modules under src/ - one file each, or a few files for one
concern - used to depend on each other in a cycle: forwards used execution's
sweep_price and markout, and execution read forwards' output-column state. q
resolves names when they are called, so nothing failed; the cycle only made
every change to either module a change to both. #626 broke it - shared book
maths into `book`, synthetic cross pricing into `cross`, cross markouts into
`execution`, schema checks into `schema` - and this keeps it broken.

A MODULE here is a source file (a few files that belong together are grouped
in GROUPS), and no longer a namespace: since #1411 the modules load into seven
`.qf.<domain>` namespaces, so several modules share one namespace and the
namespace says nothing about who depends on whom. An edge is found by reading
a fully qualified reference, `.qf.px.fwd_simple`, and asking which file DEFINES
`fwd_simple` in `.qf.px`. That works because a call from one module to another
is always fully qualified (a bare name only reaches the file's own
definitions), and because of the fourth rule below.

Five rules, each a failure on its own:

* **Every edge is listed.** A reference from one library module to another
  that ALLOWED does not hold fails, naming the file and line. Adding the edge
  to ALLOWED in the same change is the point: a new dependency becomes a line
  a reviewer sees, not one nobody noticed.
* **Every listed edge exists.** A stale entry would let the dependency come
  back unreviewed later, so an edge the code no longer has fails too.
* **No cycle, and the layers hold.** ALLOWED itself must be acyclic,
  foundation must depend only on foundation, and the edges #626 removed are
  refused by name even if someone lists them.
* **A name is defined once per namespace.** Two files that load into the same
  `.qf.<domain>` and both define `name:` leave the winner to load order, and
  the loser's callers silently get the other function. Refused, naming both
  files; rename the one that means something narrower.
* **The library does not reach into the ETL.** A reference from a library
  file to `.qetl`, `.qpipe` or `.qtorq` is refused unless LIBRARY_ETL_REFS
  lists it with its reason (#3201 QUANT2-13): the graph is drawn over the
  library's files only, so such an edge was invisible to the rules above.

A `\\d` that opens a nested context is refused by `check.py nested-contexts`.

EDGES COME FROM `qlinter analyze graph` (#1690): q-lint's file graph over the
library files, mapped to modules. The pinned qlinter (.qlinter-version, 0.43.0)
draws it; scripts/gates/qlint_graph.py finds the binary and refuses, naming
what is needed, when it cannot. Until 0.14.15 a regex reader did this; both
found the same 31 edges on this tree when the pin moved.

STRING AND COMMENT AWARE: q-lint reads past strings and comments, so an error
message or a comment naming another module's function documents it and draws
no edge.

    python3 scripts/gates/check.py module-deps
"""

from __future__ import annotations

import importlib.util
import re
import sys
from pathlib import Path

#: This checkout: scripts/gates/policy/<this file>.
REPO = Path(__file__).resolve().parents[3]


def _load_qlint_graph():
    """scripts/gates/qlint_graph.py, which q_test_impact.py shares."""
    spec = importlib.util.spec_from_file_location(
        "qlint_graph", Path(__file__).resolve().parents[1] / "qlint_graph.py"
    )
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules.setdefault("qlint_graph", module)
    spec.loader.exec_module(module)
    return module


qlint_graph = _load_qlint_graph()


def _load_q_source():
    """scripts/gates/q_source.py: the q comment model every rule shares (#3187)."""
    path = Path(__file__).resolve().parents[1] / "q_source.py"
    loaded = sys.modules.get("q_source")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("q_source", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["q_source"] = module
    spec.loader.exec_module(module)
    return module


q_source = _load_q_source()

#: The library: one module per file under these src/ directories (subfolders too).
#: Not src/etl/ (held by `check.py etl-layering`) and not the loaders.
LIBRARY_DIRS = (
    "foundation",
    "pricing",
    "portfolio",
    "execution",
    "market_data",
    "examples",
    "metadata",
    "integrations",
)

#: Files that load into a library namespace but are not modules of the graph:
#: the namespace-discovery file and the synthetic-market constants the ETL
#: loads. They are read for the duplicate-definition rule only, since a name
#: they define shares its namespace with the modules above.
NAMESPACE_ONLY_FILES = ("src/namespaces.q", "src/etl/synthetic_market.q")

#: Where else a `.qf.*` name can be defined: every q file this tree writes. A
#: fully qualified `.qf.<domain>.name:` loads into the library's namespace from
#: wherever it sits (scripts/examples/lib/, src/etl/core/), and the rule saw only
#: the library's own directories (GATES-16). Read for that form alone: a bare name
#: under another file's `\d` is not the library's.
QF_SCAN_DIRS = ("src", "scripts", "sidecars", "tests", "docs")

#: File stem -> the module it belongs to, for a module split by concern under
#: the size gate (#990). The split keeps the module's edges: every file's
#: references are the module's.
GROUPS = {
    "attribution_routes": "cross",
    "execution_attribution": "execution",
    "microstructure_shape": "microstructure",
    "microstructure_tape": "microstructure",
    "microstructure_venues": "microstructure",
    "benchmarks_cost": "benchmarks",
    "benchmarks_market": "benchmarks",
    "benchmarks_venues": "benchmarks",
    "benchmarks_fill": "benchmarks",
    "benchmarks_parent": "benchmarks",
    "benchmarks_shortfall": "benchmarks",
    "parent_rollup": "execution",
    "volatility_forecast": "volatility",
    "volatility_models": "volatility",
    "volatility_range": "volatility",
    "volatility_realised": "volatility",
    "volatility_ticks": "volatility",
    "volatility_micro": "volatility",
    "volatility_cross": "volatility",
    "volatility_tails": "volatility",
    "lob_features_price": "lob",
    "lob_features_depth": "lob",
    "lob_features_flow": "lob",
    "lob_features_quality": "lob",
}

#: Foundation: depends on nothing above it.
#: Read from src/foundation/ itself, not listed by hand: a hand list lacked `clusters` (G27).
FOUNDATION = frozenset(
    GROUPS.get(p.stem, p.stem) for p in (REPO / "src" / "foundation").rglob("*.q")
)

#: Edges the restructuring removed, refused even if listed, with the reason.
FORBIDDEN = {
    ("forwards", "execution"): "pricing does not depend on execution (#626)",
    ("cross", "execution"): "synthetic cross pricing does not depend on execution (#626)",
    ("execution", "forwards"): "execution reads no forwards state or helpers (#626)",
    ("book", "cross"): "shared book maths sits below synthetic pricing (#626)",
    ("book", "execution"): "shared book maths sits below execution (#626)",
}

#: Every allowed edge (from, to): `from` calls into `to`.
ALLOWED = frozenset(
    {
        ("allocation", "risk"),
        ("allocation", "schema"),
        ("asof", "schema"),
        ("benchmarks", "asof"),
        ("benchmarks", "execution"),
        ("benchmarks", "markout_curve"),
        ("benchmarks", "microstructure"),
        ("benchmarks", "schema"),
        ("book", "schema"),
        ("calendar", "ccy"),
        ("calendar", "daycount"),
        ("cross", "asof"),
        ("cross", "book"),
        ("cross", "ccy"),
        ("cross", "schema"),
        ("desk_positions", "ccy"),
        ("desk_positions", "risk"),
        ("desk_positions", "schema"),
        ("dqchecks", "book"),
        ("dqchecks", "render"),
        ("dqchecks", "schema"),
        ("execution", "asof"),
        ("execution", "ccy"),
        ("execution", "cross"),
        ("execution", "schema"),
        ("forwards", "book"),
        ("lob", "asof"),
        ("lob", "book"),
        ("lob", "microstructure"),
        ("lob", "schema"),
        ("lob", "stats"),  # .qf.math.is_flat: a flat flow, float noise set aside (#3265)
        ("lob", "volatility"),
        ("clusters", "stats"),  # .qf.math.is_constant: a constant feature has scale 1 (#3265)
        ("example_defaults", "lob"),
        ("forwards", "ccy"),
        ("forwards", "rates"),
        ("forwards", "schema"),
        ("limits", "render"),  # .qf.util.full: a long string scope keeps its whole identity (#3401)
        ("limits", "schema"),
        ("microstructure", "asof"),  # best_across_venues reads max_age by asof's rule (#3265)
        ("microstructure", "book"),
        ("microstructure", "execution"),
        ("microstructure", "schema"),
        ("microstructure", "stats"),  # .qf.math.is_constant (#3265)
        ("options", "rates"),
        ("options", "schema"),
        ("options", "stats"),
        ("positions", "ccy"),
        ("positions", "cross"),
        ("positions", "risk"),
        ("positions", "schema"),
        ("risk", "schema"),
        ("rates", "schema"),
        ("rates", "stats"),  # Horner evaluation of small-period rate conversions
        ("risk", "stats"),
        ("volatility", "asof"),
        ("volatility", "book"),
        ("volatility", "microstructure"),
        ("volatility", "schema"),
        ("volatility", "stats"),
    }
)

#: The ETL's namespaces. The library sits below the ETL, so a reference out of
#: it into one of these is an edge the graph above cannot see - it is read from
#: the library's files only (QUANT2-13, #3201).
ETL_NAMESPACES = (".qetl", ".qpipe", ".qtorq")

#: Library references into the ETL kept on purpose: (file, namespace prefix) ->
#: why. Any other is refused, and an entry nothing makes any more is reported.
LIBRARY_ETL_REFS: dict[tuple[str, str], str] = {}

_ETL_REF = re.compile(r"(?<![\w.])(\.(?:qetl|qpipe|qtorq)(?:\.[A-Za-z_]\w*)?)")

_NS_LINE = re.compile(r"^(?:\\d\s+(\.qdata)\s*$|(\.qf\.[a-z]+)\.[A-Za-z_]\w*\s*:)", re.MULTILINE)
_NS_ANY = re.compile(r"^\\d\s+(\S+)\s*$")
_DEF = re.compile(r"^([A-Za-z_]\w*)\s*:")
_QDEF = re.compile(r"^(\.qf\.[a-z]+)\.([A-Za-z_]\w*)\s*:")


def module_of(path: Path, groups: dict[str, str] = GROUPS) -> str:
    return groups.get(path.stem, path.stem)


def files(root: Path = REPO) -> dict[Path, str]:
    """{file: its namespace} for every module file of the library."""
    out: dict[Path, str] = {}
    for d in LIBRARY_DIRS:
        for path in sorted((root / "src" / d).rglob("*.q")):
            m = _NS_LINE.search(path.read_text(errors="replace"))
            if m:
                out[path] = m.group(1) or m.group(2)
    return out


def modules(root: Path = REPO, groups: dict[str, str] = GROUPS) -> dict[str, list[Path]]:
    """{module: its files} for every library module."""
    out: dict[str, list[Path]] = {}
    for path in files(root):
        out.setdefault(module_of(path, groups), []).append(path)
    return out


def definitions(root: Path = REPO) -> dict[tuple[str, str], list[Path]]:
    """{(namespace, name): the files defining `name:` at column 0 inside it}.

    The same reading docs/man.q and the doc-references check make: a definition is
    a fully qualified `.qf.<domain>.name:` at column 0 - in a library file or in
    any other q file of QF_SCAN_DIRS - or (for the one module that still opens a
    context, `.qdata`) `name:` at column 0 of a library file between a
    `\\d .ns` line and the next `\\d` line.
    """
    found: dict[tuple[str, str], list[Path]] = {}
    paths = list(files(root))
    paths += [root / rel for rel in NAMESPACE_ONLY_FILES if (root / rel).is_file()]
    seen = set(paths)
    for d in QF_SCAN_DIRS:
        for path in sorted((root / d).rglob("*.q")) if (root / d).is_dir() else []:
            if path in seen:
                continue
            # code only: a commented-out old version is no second definition (D08)
            text = path.read_text(errors="replace")
            for line in q_source.code_lines(text, blank_strings=True):
                if m := _QDEF.match(line):
                    found.setdefault((m.group(1), m.group(2)), []).append(path)
    for path in paths:
        ns = ""
        for line in q_source.code_lines(path.read_text(errors="replace"), blank_strings=True):
            if m := _NS_ANY.match(line):
                ns = m.group(1) if m.group(1) != "." else ""
                continue
            if m := _QDEF.match(line):
                found.setdefault((m.group(1), m.group(2)), []).append(path)
            elif ns and (m := _DEF.match(line)):
                found.setdefault((ns, m.group(1)), []).append(path)
    return found


def graph_edges(
    root: Path = REPO, groups: dict[str, str] = GROUPS, qlinter: str | None = None
) -> dict[tuple[str, str], str]:
    """{(from, to): the first file that makes the edge}, from `qlinter analyze graph`.

    Only the library's own files are given to the graph, so a name the ETL
    or a test also defines does not draw an edge out of the library.
    """
    lib = {str(p.relative_to(root)): p for p in files(root)}
    g = qlint_graph.graph(sorted(lib), cwd=root, qlinter=qlinter, root=root)
    found: dict[tuple[str, str], str] = {}
    for src in sorted(g):
        if src not in lib:
            continue
        me = module_of(lib[src], groups)
        for dep in g[src]:
            if dep in lib and (to := module_of(lib[dep], groups)) != me:
                found.setdefault((me, to), src)
    return found


def edges(root: Path = REPO, groups: dict[str, str] = GROUPS) -> dict[tuple[str, str], str]:
    """{(from, to): the first file that makes the edge}, from `qlinter analyze graph`."""
    return graph_edges(root, groups)


def duplicates(root: Path = REPO) -> list[str]:
    """Two files of one namespace defining the same name."""
    out: list[str] = []
    for (ns, name), paths in sorted(definitions(root).items()):
        if len(paths) > 1:
            where = " and ".join(str(p.relative_to(root)) for p in paths)
            out.append(
                f"{ns}.{name} is defined in {where} - the later load silently wins; "
                "rename the narrower one"
            )
    return out


def cycle(graph: frozenset[tuple[str, str]] | set[tuple[str, str]]) -> list[str]:
    """One cycle in `graph`, as a path, or [] when it is acyclic."""
    succ: dict[str, list[str]] = {}
    for a, b in sorted(graph):
        succ.setdefault(a, []).append(b)
    state: dict[str, int] = {}

    def visit(node: str, path: list[str]) -> list[str]:
        state[node] = 1
        for nxt in succ.get(node, []):
            if state.get(nxt) == 1:
                return path[path.index(nxt) :] + [nxt]
            if not state.get(nxt):
                found = visit(nxt, path + [nxt])
                if found:
                    return found
        state[node] = 2
        return []

    for start in sorted(succ):
        if not state.get(start):
            found = visit(start, [start])
            if found:
                return found
    return []


def etl_refs(root: Path = REPO) -> dict[tuple[str, str], int]:
    """{(library file, `.ns.sub` it names): first line}, comments and strings aside."""
    found: dict[tuple[str, str], int] = {}
    for path in files(root):
        rel = str(path.relative_to(root))
        text = path.read_text(errors="replace")
        for n, line in enumerate(q_source.code_lines(text, blank_strings=True), 1):
            for m in _ETL_REF.finditer(line):
                found.setdefault((rel, m.group(1)), n)
    return found


def etl_ref_problems(root: Path = REPO, listed: dict = LIBRARY_ETL_REFS) -> list[str]:
    out: list[str] = []
    found = etl_refs(root)
    for (rel, ref), line in sorted(found.items()):
        if (rel, ref) not in listed:
            out.append(
                f"{rel}:{line}: the library reaches into the ETL ({ref}) - the library sits "
                "below src/etl; take what it needs as an argument, or list it in "
                "LIBRARY_ETL_REFS in scripts/gates/policy/module_deps.py with its reason"
            )
    for rel, ref in sorted(set(listed) - set(found)):
        out.append(f"LIBRARY_ETL_REFS lists {rel} -> {ref}, which no code makes - remove it")
    return out


def problems(
    root: Path = REPO,
    allowed: frozenset[tuple[str, str]] = ALLOWED,
    groups: dict[str, str] = GROUPS,
) -> list[str]:
    found = edges(root, groups)
    out: list[str] = []
    for edge, where in sorted(found.items()):
        if edge in FORBIDDEN:
            out.append(f"{where}: {edge[0]} -> {edge[1]} is refused - {FORBIDDEN[edge]}")
        elif edge not in allowed:
            out.append(
                f"{where}: {edge[0]} -> {edge[1]} is a new module dependency - add it to "
                "ALLOWED in scripts/gates/policy/module_deps.py in the same change, or call "
                "something the module may already depend on"
            )
    for edge in sorted(allowed - set(found)):
        out.append(f"ALLOWED lists {edge[0]} -> {edge[1]}, which no code makes - remove it")
    for a, b in sorted(allowed):
        if a in FOUNDATION and b not in FOUNDATION:
            out.append(f"ALLOWED lists {a} -> {b}: foundation depends only on foundation")
        if (a, b) in FORBIDDEN:
            out.append(f"ALLOWED lists {a} -> {b}, which is refused - {FORBIDDEN[(a, b)]}")
    loop = cycle(allowed | set(found))
    if loop:
        out.append("the module graph has a cycle: " + " -> ".join(loop))
    out.extend(duplicates(root))
    # LIBRARY_ETL_REFS names this tree's files; a scratch tree is held to none.
    out.extend(etl_ref_problems(root, LIBRARY_ETL_REFS if root.resolve() == REPO else {}))
    return out
