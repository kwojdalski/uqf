#!/usr/bin/env python3
"""Which q test files a change reaches, read from q-lint's dependency graph (#1690).

Given the paths a change touches, prints the tests/q/test_*.q files whose
suites can see it - or ALL, with the reason, when the selection cannot be
trusted. `q tests/run_tests.q -files a.q,b.q` runs the suites those files
define - every file is still loaded - and `--format args` prints those
arguments (nothing for ALL, which is the runner without them).

    uv run python scripts/dev/q_test_impact.py --base origin/master
    uv run python scripts/dev/q_test_impact.py src/pricing/forwards.q
    uv run python scripts/dev/q_test_impact.py --format json --base origin/master
    uv run python scripts/dev/q_test_impact.py --hook   # the q-tests hook's line
    uv run python scripts/dev/q_test_impact.py --coverage-hook   # the q-coverage hook's

The q-tests hook runs what `--hook` (plan()) decides: the suites
`origin/master...HEAD`, plus what is being committed, reaches - or the whole
suite when this says ALL, cannot run, or UQF_Q_TESTS_FULL=1 or
UQF_HOOKS_FULL=1 is set.

Needs a qlinter with `qlinter analyze graph` - scripts/gates/qlint_graph.py
says which and where it looks - and refuses without one rather than guess.

WHAT THE GRAPH IS DRAWN OVER. The files the test process loads: every .q
under src/ (src/init.q and src/etl/init.q load the whole tree, as the runner
wants), the suites, the runner's own `\\l` lines and what those load by a
literal path. tests/lib/ is cut into one node per top-level definition, so a
change reaching one helper reaches the suites calling THAT helper and not
every suite that calls any. A .q a test runs as a CHILD process (try_acquire.q,
an example script) is a node too, reached only by the path a test names it by:
its globals live in another process, so a suite reading a name it happens to
define is not reading it.

THE EDGES, beyond the graph's own:

* Path literals. A file naming a tracked path in a string or a `:path`
  symbol - `"src/etl/sources/"`, `read0 `:tests/run_tests.q` - depends on every
  file under it. A child it names by its own (or a computed) path is RUN, and
  reaches it as code does; anything else named is READ as text, and only a
  change to that file itself reaches the reader - one hop, not the walk.
* Registry links. A declaration registers into a shell by calling the shell's
  entry point (`.qetl.transform.define`, `.qetl.source.define`,
  `.qetl.job.stream.define`, ...), and the shell calls it back by a name built
  at run time, which no reading of the source resolves. So every file calling
  an entry point is linked to the shell that defines it, and a change to one
  declaration reaches every test that runs through that shell. The entry points
  are FOUND, not listed: a function under src/etl/core/ named define,
  register*, declare* or watch, and any there that calls one (at_bars,
  passthrough). The suites linked are the shell's own direct dependents - the
  walk does not fan out from the shell to every sibling declaration - plus any
  suite naming the symbol the declaration registers (`fx_markout). tests:
  scripts/dev/tests/test_q_test_impact.py fails when a declaration calls into
  src/etl/core/ at load through anything else, unless NOT_REGISTRIES says why.
* Into a suite only by a `.qt` name. A suite is reached from another file only
  through a `.qt.*` name it defines (test_docstring_examples reusing
  test_execution's builders; a harness helper building `.qt.qpipe.job.<job>`
  reaches every job suite) or a path literal. Production code never depends
  on a test file: a suite redefining a production name as a double is not one.

THE WALK. From the changed files, backwards through dependents until nothing
new is reached (cycles are fine), never on through a loader or the harness -
those LOAD what changed, they do not use it. The suites reached are selected.

ALL INSTEAD, with the reason, when:

* the harness changed: tests/lib/, tests/run_tests.q, the loaders (src/init.q,
  src/etl/init.q, src/etl/generated/load_plan.q), scripts/processes/, or
  vendored lib/;
* a changed file, outside the suites, has a `dynamic` entry - a name reached
  by a value computed at run time - that DYNAMIC_REVIEWED does not explain;
* a changed file that is not .q is read by the harness or a loader. One
  that another q file names by a path literal (a CSV, a fixture, a baseline)
  is walked from THAT file, as if it had changed: the literal is the edge.
  A non-.q file no q file names is read by no suite;
* a .q file was deleted (what depended on its names is no longer in the tree
  to read), or a .q file is not one this can place.

The full suite on master is the backstop for what the graph cannot see.

COVERAGE (#1719). The q-coverage gate runs q-tests' suites, plus a suite
that enters each function it judges per tests/q/coverage_map.txt, and judges
only the functions defined in the production files the walk reached
(`modules`) - or the whole suite as before. See CoveragePlan, and
coverage_for for when.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import pickle
import re
import subprocess
import sys
import tempfile
from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def _load_gate(name: str, folder: str = "gates"):
    spec = importlib.util.spec_from_file_location(
        name, Path(__file__).resolve().parents[1].joinpath(*folder.split("/"), f"{name}.py")
    )
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules.setdefault(name, module)
    spec.loader.exec_module(module)
    return module


qlint_graph = _load_gate("qlint_graph")
etl_layering = _load_gate("etl_layering", "gates/policy")

#: The suites, as tests/lib/support.q's .qt.support.suite_files globs them.
SUITE_DIR = "tests/q"
RUNNER = "tests/run_tests.q"
HARNESS_DIR = "tests/lib/"
#: Vendored and not cut into helper nodes: it is the framework, not a helper.
QUNIT = "tests/lib/qunit.q"

#: A changed path under one of these runs the whole suite.
FULL_SUITE = {
    "tests/lib/": "the test harness every suite loads",
    "tests/run_tests.q": "the runner",
    "src/init.q": "the library loader",
    "src/etl/init.q": "the ETL loader",
    "src/etl/generated/load_plan.q": "the generated ETL load plan",
    "scripts/processes/": "a TorQ process script",
    "lib/": "vendored code",
}

#: The directory a registry's entry points are defined in.
CORE_DIR = "src/etl/core/"
#: An entry point's last name segment: how a declaration registers. add_vendored
#: is how a worker declares the vendored code a release must carry for it (#3064).
ENTRY_POINT = re.compile(r"^(define|register\w*|declare\w*|watch|add_vendored)$")
#: Registries outside CORE_DIR, {entry point: the shell defining it}: a module
#: registers by a top-level call, and a suite drives it by the symbol it
#: registered, which is no name the graph reads. The lob features register
#: into .qf.mkt.lob_register and their suites reach them through
#: `.qf.mkt.lob_measure[`depth_size;...]`, so without this a change to
#: lob_features_depth.q never selected test_lob_features_depth.q (#3316).
OTHER_REGISTRIES = {".qf.mkt.lob_register": "src/market_data/lob.q"}


def declaration_dirs(root: Path) -> tuple[str, ...]:
    """Declaration directories under `root`, each `src/etl/<name>/`: every
    top-level call in them registers something. The etl-layering rule's, not a
    list kept here - one left a new directory unscanned (#1794)."""
    return tuple(f"{d.relative_to(root).as_posix()}/" for d in etl_layering.declaring_dirs(root))


#: Files outside the suites whose `dynamic` entries (names reached by a value
#: computed at run time) have been read and found not to hide a dependent,
#: each with the reason. A file with one that is NOT here runs the whole suite
#: when it changes. `reflective` files walk live namespaces and may read any
#: name at all, so they are also taken to depend on every file.
#:
#: Kinds:
#:   job-state  - names built from a registered job's own namespace
#:                (`` ` sv ns,`pending ``): read and written by the shell that
#:                owns the kind, and reached through the registry links;
#:   own        - names inside the file's own namespace;
#:   data       - a table or a file on disk named by a value: data, not code;
#:   reflective - walks live namespaces; depends on everything.
DYNAMIC_REVIEWED: dict[str, tuple[str, str]] = {
    "src/etl/core/bars.q": ("job-state", "a bar job's buffers and callbacks in its namespace"),
    "src/etl/core/bounded_worker.q": (
        "own",
        "a worker's state and the delegates to .qetl.job.bounded.<method> it builds",
    ),
    "src/etl/core/compression.q": (
        "data",
        "a column file and its temp file, read back to check a rewrite",
    ),
    "src/etl/core/config_audit.q": (
        "job-state",
        "the settings a job registers through .qetl.cfg.audit.watch, and its publish",
    ),
    "src/etl/core/horizon.q": ("job-state", "a horizon job's buffers and callbacks"),
    "src/etl/core/io_hdb.q": ("data", "partition files and the tables written to them"),
    "src/etl/core/io_manager.q": ("data", "the in-memory target table a batch is written to"),
    "src/etl/core/lock_wait.q": (
        "data",
        "process_name.q, found by file path and loaded when absent",
    ),
    "src/etl/core/log.q": (
        "data",
        "render.q and process_name.q, found by file path and loaded when absent",
    ),
    "src/etl/core/kafka_decoder.q": ("job-state", "a decoder job's marks, held and done"),
    "src/etl/core/normalizer.q": ("job-state", "a normalizer job's on_batch and publish"),
    "src/etl/core/react.q": (
        "job-state",
        "a reaction's init/run/cleanup, registered through .qetl.reaction.register",
    ),
    "src/etl/core/rolling.q": ("job-state", "a rolling job's buffers and callbacks"),
    "src/etl/core/source_local_hdb.q": ("data", "HDB partition directories and column files"),
    "src/etl/core/source_zones.q": ("data", "the zone table file"),
    "src/etl/core/stream_delivery.q": (
        "job-state",
        "a delivery's definition under .qetl.job.stream.delivery and a job's publish",
    ),
    "src/etl/core/stream_job.q": ("job-state", "a stream job's state and publish"),
    "src/etl/core/stream_buffer.q": ("job-state", "a stream job's buffer tables, by name"),
    "src/etl/core/stream_carry.q": ("job-state", "a carrying stream job's state and its snapshot"),
    "src/etl/core/tick.q": ("data", "the tick log file"),
    "src/etl/plant_registry.q": (
        "own",
        "the .qetl.plant registries (elements, sort_rules, equivalence_of) and vendored tables",
    ),
    "src/namespaces.q": ("reflective", "walks every live namespace to list what is defined"),
    "scripts/jobs/attached_lib.q": (
        "data",
        "TorQ's eodtime settings and the timezone table, set by name, and the file it loads",
    ),
    "scripts/jobs/attached_forced.q": ("data", "a partition's column files, read to compare types"),
    "scripts/dev/coverage.q": ("reflective", "instruments every function it finds by name"),
}

_DEF = re.compile(r"^(\.[A-Za-z_][\w.]*)\s*::?")
_QT_DEF = re.compile(r"^(\.qt\.[A-Za-z_][\w.]*)\s*::?")
_QT_REF = re.compile(r"(?<![\w.])\.qt\.[A-Za-z_][\w.]*")
_LOAD = re.compile(r'^\\l\s+(\S+)|system\s*"l\s+([^"\s]+)"')
_SYMBOL_PATH = re.compile(r"`:([A-Za-z0-9_./-]+)")


# --------------------------------------------------------------------------
# Reading q text
# --------------------------------------------------------------------------
def scan(text: str) -> tuple[list[str], list[str]]:
    """(code lines with comments and strings blanked, the string literals).

    Line-based, the way q reads a script: `/` at the start of a line or after
    whitespace begins a comment, a line holding only `/` (in column 0) opens a
    block comment that a line holding only a backslash closes, and a backslash alone outside
    one ends the script.
    """
    code: list[str] = []
    strings: list[str] = []
    in_block = False
    for line in text.splitlines():
        # Only trailing space: an indented `/` is an ordinary comment, not a
        # block opener - q defines the names after one (#3192).
        stripped = line.rstrip()
        if in_block:
            if stripped == "\\":
                in_block = False
            code.append("")
            continue
        if stripped == "/":
            in_block = True
            code.append("")
            continue
        if line == "\\":
            break
        out: list[str] = []
        i, n = 0, len(line)
        while i < n:
            c = line[i]
            if c == '"':
                j, buf = i + 1, []
                while j < n and line[j] != '"':
                    if line[j] == "\\" and j + 1 < n:
                        buf.append(line[j : j + 2])
                        j += 2
                        continue
                    buf.append(line[j])
                    j += 1
                strings.append("".join(buf))
                out.append('""')
                i = j + 1
                continue
            if c == "/" and (i == 0 or line[i - 1] in " \t"):
                break
            out.append(c)
            i += 1
        code.append("".join(out).rstrip())
    return code, strings


#: A bare file name, "clock_rules.csv": a file read beside the script that names it.
_BARE_FILE = re.compile(r"^[\w-]+\.[A-Za-z]{1,5}$")


def path_literals(text: str, tops: set[str], here: str = "") -> set[str]:
    """The repository paths a q file names in a string or a `:path symbol. A bare
    file name is read beside the script that names it (`script_dir,"x.csv"`, #3542
    SC-1), so given `here`, the directory of that script, it also names `here/x.csv`."""
    code, strings = scan(text)
    found = set(strings)
    for line in code:
        found.update(_SYMBOL_PATH.findall(line))
    out: set[str] = set()
    for lit in found:
        lit = lit.strip()
        if here and _BARE_FILE.match(lit):
            out.add(f"{here}/{lit}")
        if lit.startswith(":"):
            lit = lit[1:]
        if lit.startswith("./"):
            lit = lit[2:]
        if lit in tops:  # a top-level directory on its own: "src"
            out.add(lit)
            continue
        # a path in a q command or a message - "l src/x.q", "run tests/q/x.q"
        for word in lit.split():
            word = word.rstrip(".,;:)'")
            if word.split("/", 1)[0] in tops:  # "find src scripts -name '*.q'" too
                out.add(word)
    return out


def covers(lit: str, path: str, known: set[str]) -> bool:
    """Whether a path literal names `path`: the file, a directory above it, or
    - when the literal is no path that exists - a prefix a computed name ends."""
    if path == lit:
        return True
    if path.startswith(lit.rstrip("/") + "/"):
        return True
    return lit not in known and path.startswith(lit)


def q_readers(paths: Iterable[str], root: Path = REPO) -> dict[str, list[str]]:
    """{path: the q files naming it by a path literal} for each path that is
    not a .q file - the edge select() walks a data file from - and {path:
    [path]} for a .q file. Read without drawing the graph: no qlinter, about
    a second. For callers that only need to know whether a q process can read
    a file at all: which Python tests a commit reaches
    (scripts/dev/python_tests_hook.py, #1879) and whether CI's q job runs
    (scripts/dev/ci_scope.py). Vendored lib/ is not read, as in build()."""
    files = tracked(root)
    dirs = {str(p) for f in files for p in Path(f).parents if str(p) != "."}
    known = set(files) | dirs
    tops = {f.split("/", 1)[0] for f in files}
    lits = {
        f: path_literals((root / f).read_text(errors="replace"), tops, str(Path(f).parent))
        for f in files
        if f.endswith(".q") and not f.startswith("lib/")
    }
    out: dict[str, list[str]] = {}
    for path in paths:
        if path.endswith(".q"):
            out[path] = [path]
            continue
        out[path] = sorted(
            f for f, ls in lits.items() if any("/" in x and covers(x, path, known) for x in ls)
        )
    return out


def definitions(text: str) -> list[str]:
    """The names a file defines at column 0, fully qualified."""
    code, _ = scan(text)
    return [m.group(1) for line in code if (m := _DEF.match(line))]


def literal_loads(text: str) -> list[str]:
    """The paths a file loads by `\\l path` or `system "l path"`."""
    out = []
    for line in text.splitlines():
        for m in _LOAD.finditer(line.strip()):
            out.append((m.group(1) or m.group(2)).lstrip("./"))
    return out


def chunks(text: str) -> list[tuple[str, str]]:
    """A harness file cut into its top-level definitions: [(name, text)].

    A chunk starts at a column-0 line that is neither blank nor a comment and
    runs to the next. Comment lines above a definition travel with it, so
    a docstring's path is the helper's own.
    """
    out: list[tuple[str, list[str]]] = []
    pending: list[str] = []
    for line in text.splitlines():
        top = line[:1] not in ("", " ", "\t", "/", "}", ")", "]")
        if top:
            m = _DEF.match(line)
            out.append((m.group(1) if m else f"line{len(out)}", pending + [line]))
            pending = []
        elif out and not line.startswith("/"):
            out[-1][1].append(line)
        else:
            pending.append(line)
    return [(name, "\n".join(lines) + "\n") for name, lines in out]


# --------------------------------------------------------------------------
# The tree
# --------------------------------------------------------------------------
def tracked(root: Path) -> list[str]:
    """Every file of the tree: git's view when it is a checkout, else a walk."""
    try:
        out = subprocess.run(
            ["git", "ls-files", "-co", "--exclude-standard", "-z"],
            cwd=root,
            capture_output=True,
            text=True,
            check=True,
        ).stdout.split("\0")
        # -z: one per line C-quotes a non-ASCII path, which then is no file.
        return sorted(p for p in out if p and (root / p).is_file())
    except subprocess.CalledProcessError, FileNotFoundError:
        found = []
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [d for d in dirnames if d not in (".git", ".venv", "node_modules")]
            for f in filenames:
                found.append(str(Path(dirpath, f).relative_to(root)))
        return sorted(found)


def is_suite(path: str) -> bool:
    return (
        path.startswith(SUITE_DIR + "/")
        and "/" not in path[len(SUITE_DIR) + 1 :]
        and Path(path).name.startswith("test_")
        and path.endswith(".q")
    )


def runs_at_load(tree: Tree, node: str) -> bool:
    """Whether every suite runs `node` as it loads: a file, or a harness chunk that is
    called where it is defined, `name:{...}[]` - a helper is run only by its callers.
    shortcut: only that spelling of a load-time call is seen; a chunk that is a bare
    expression reading a file is not, and is a call for its own suites (T25)."""
    file = tree.nodes[node]
    if node == file:
        return True
    text = chunks(tree.texts[file])[int(node.rsplit("/", 1)[1][:4])][1]
    return text.rstrip().endswith("}[]")


def full_suite_reason(path: str) -> str | None:
    for prefix, why in FULL_SUITE.items():
        if path == prefix or (prefix.endswith("/") and path.startswith(prefix)):
            return f"{path}: {why}"
    return None


@dataclass
class Tree:
    """The q files the suite loads or starts, and the edges between them."""

    root: Path
    files: list[str]
    texts: dict[str, str]
    runner: set[str]  # loaded into the test process
    children: set[str]  # started as child processes, by path
    nodes: dict[str, str]  # node -> the file it is (a harness chunk -> its file)
    deps: dict[str, set[str]]  # node -> nodes it depends on
    dynamic: dict[str, list[dict]]  # file -> its dynamic entries
    literals: dict[str, set[str]]  # node -> the path literals it names
    text_deps: dict[str, set[str]] = field(default_factory=dict)  # node -> files it reads
    registries: dict[str, str] = field(default_factory=dict)  # entry point -> shell
    declarations: dict[str, set[str]] = field(default_factory=dict)  # shell -> declarations
    registered: dict[str, set[str]] = field(default_factory=dict)  # declaration -> names

    @property
    def suites(self) -> list[str]:
        return sorted(f for f in self.files if is_suite(f))

    def dependents(self, text: bool = False) -> dict[str, set[str]]:
        """Inverted deps - or, with `text`, the files that read each one."""
        inv: dict[str, set[str]] = {n: set() for n in self.nodes}
        for a, bs in (self.text_deps if text else self.deps).items():
            for b in bs:
                inv.setdefault(b, set()).add(a)
        return inv

    def nodes_of(self, path: str) -> list[str]:
        return [n for n, f in self.nodes.items() if f == path]


def runner_files(files: list[str], texts: dict[str, str]) -> set[str]:
    """What the test process loads: src/, the suites, the harness, the runner's
    own loads, and what those load by a literal path."""
    known = set(files)
    out = {f for f in files if f.endswith(".q") and f.startswith("src/")}
    out |= {f for f in files if is_suite(f)}
    out |= {f for f in files if f.startswith(HARNESS_DIR) and f.endswith(".q")}
    todo = [RUNNER, *sorted(out)]
    seen = set()
    while todo:
        f = todo.pop()
        if f in seen or f not in texts:
            continue
        seen.add(f)
        for p in literal_loads(texts[f]):
            if p in known and p.endswith(".q") and not p.startswith("lib/"):
                if p != RUNNER:
                    out.add(p)
                todo.append(p)
    return out


#: A directory to keep built trees in between runs (CI's actions/cache, #3527);
#: unset, every build draws the graph afresh.
CACHE_ENV = "UQF_TEST_IMPACT_CACHE"


def build(root: Path = REPO, qlinter: str | None = None) -> Tree:
    """Read the tree and draw its graph - or, with $UQF_TEST_IMPACT_CACHE set,
    reuse the tree built from the same q files, file list, qlinter and code."""
    # held to the pin as the other graph gates are: another release draws other edges
    qlinter = qlint_graph.require(qlinter, root=root)
    cache = os.environ.get(CACHE_ENV)
    if not cache:
        return _build(root, qlinter)
    files = tracked(root)
    h = hashlib.sha256(qlint_graph.installed_version(qlinter).encode())
    for mod in (__file__, qlint_graph.__file__, etl_layering.__file__):
        h.update(Path(mod).read_bytes())
    for f in files:
        h.update(f.encode() + b"\0")
        if f.endswith(".q"):
            h.update((root / f).read_bytes())
    key = h.hexdigest()
    # one file per root, so a tree rebuilt replaces its own stale entry
    path = Path(cache, hashlib.sha256(str(root).encode()).hexdigest()[:16] + ".pickle")
    if path.is_file():
        try:
            stored_key, tree = pickle.loads(path.read_bytes())
        except Exception:  # a tree pickled by the script (`__main__.Tree`) is not this module's
            pass
        else:
            if stored_key == key:
                return tree
    tree = _build(root, qlinter)
    path.parent.mkdir(parents=True, exist_ok=True)
    # replaced whole, so a parallel worker never reads half a file
    tmp = path.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_bytes(pickle.dumps((key, tree)))
    tmp.replace(path)
    return tree


def _build(root: Path, qlinter: str) -> Tree:
    files = tracked(root)
    dirs = {str(p) for f in files for p in Path(f).parents if str(p) != "."}
    known = set(files) | dirs
    tops = {f.split("/", 1)[0] for f in files}
    qfiles = [f for f in files if f.endswith(".q") and not f.startswith("lib/")]
    texts = {f: (root / f).read_text(errors="replace") for f in qfiles}
    runner = runner_files(files, texts)

    # children: .q files outside the process that a loaded file names by path
    lits = {f: path_literals(texts[f], tops, str(Path(f).parent)) for f in qfiles}
    children: set[str] = set()
    frontier = set(runner)
    while frontier:
        new = set()
        for f in frontier:
            for lit in lits[f]:
                for q in qfiles:
                    if q not in runner and q not in children and covers(lit, q, known):
                        new.add(q)
        children |= new
        frontier = new

    # nodes: one per file, the harness cut into its definitions
    nodes: dict[str, str] = {}
    node_text: dict[str, str] = {}
    for f in sorted(runner | children):
        if f.startswith(HARNESS_DIR) and f != QUNIT:
            for i, (name, text) in enumerate(chunks(texts[f])):
                node = f"{f}.chunks/{i:04d}_{re.sub(r'[^A-Za-z0-9_]', '_', name)}.q"
                nodes[node] = f
                node_text[node] = text
        elif f != QUNIT:
            nodes[f] = f
            node_text[f] = texts[f]

    with tempfile.TemporaryDirectory(prefix="test_impact_") as tmp:
        for node, text in node_text.items():
            p = Path(tmp, node)
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(text)
        g = qlint_graph.graph(
            sorted(node_text), cwd=Path(tmp), detail=True, symbols=True, qlinter=qlinter, root=root
        )

    def kind(n: str) -> str:
        f = nodes[n]
        if is_suite(f):
            return "suite"
        if f.startswith(HARNESS_DIR):
            return "harness"
        if f in children:
            return "child"
        return "prod"

    # the .qt names each suite defines, for the only name edges into a suite
    qt_defs: dict[str, set[str]] = {}
    for n in nodes:
        if kind(n) == "suite":
            qt_defs[n] = {
                m.group(1) for line in scan(node_text[n])[0] if (m := _QT_DEF.match(line))
            }
    qt_refs = {n: set(_QT_REF.findall("\n".join(scan(t)[0]))) for n, t in node_text.items()}
    # a helper naming .qt.support or .qt.fixture is about the reserved
    # subtrees, not a suite: `.qt.support.job_suite` building
    # `.qt.qpipe.job.<job>` reaches the job suites, the reserved check does not
    for n in nodes:
        if kind(n) == "harness":
            qt_refs[n] = {r for r in qt_refs[n] if not r.startswith((".qt.support", ".qt.fixture"))}

    node_lits = {n: path_literals(node_text[n], tops, str(Path(nodes[n]).parent)) for n in nodes}
    deps: dict[str, set[str]] = {n: set() for n in nodes}
    dynamic: dict[str, list[dict]] = {}
    for n, entry in g.items():
        if n not in nodes:
            continue
        if entry.get("dynamic"):
            dynamic.setdefault(nodes[n], []).extend(entry["dynamic"])
        for d in entry.get("dependencies", []):
            if d not in nodes or d == n:
                continue
            kd = kind(d)
            if kd in ("suite", "child"):
                continue  # only by a .qt name or a path, below
            if kind(n) in ("prod", "child") and nodes[d].startswith("tests/"):
                continue  # production never calls test code: a test's double of its name
            deps[n].add(d)
    # into a suite: a .qt name it defines
    for n in nodes:
        for s, defs in qt_defs.items():
            builder = kind(n) == "harness"
            if s != n and defs and any(_names(r, defs, builder) for r in qt_refs[n]):
                deps[n].add(s)
    # path literals: a file named, a directory above it, a computed prefix
    # - but production and the harness never depend on a test file by naming
    # it: that is an error message's hint (`run tests/q/smoke_kafka_feed.q`).
    # A child named is RUN, so what it loads reaches the namer as code does;
    # any other file named is READ, and only its own change reaches the
    # reader - not every change that reaches it (text_deps).
    text_deps: dict[str, set[str]] = {n: set() for n in nodes}
    for n, ls in node_lits.items():
        for lit in ls:
            for m, f in nodes.items():
                if m == n or not covers(lit, f, known):
                    continue
                # (a child the harness starts is not a hint: it is run)
                if (
                    kind(n) in ("prod", "harness")
                    and f.startswith("tests/q/")
                    and kind(m) != "child"
                ):
                    continue
                # a child named by its own path, or by a computed one, is run;
                # one under a directory named whole is only listed or read
                run = kind(m) == "child" and lit.rstrip("/") not in dirs
                (deps if run else text_deps)[n].add(m)

    tree = Tree(root, files, texts, runner, children, nodes, deps, dynamic, node_lits)
    tree.text_deps = text_deps
    _link_registries(tree)
    # a reflective file may read any name at all
    for f, (k, _why) in DYNAMIC_REVIEWED.items():
        if k == "reflective":
            for n in tree.nodes_of(f):
                deps[n] |= {m for m in nodes if m != n and kind(m) == "prod"}
    return tree


def _names(ref: str, defs: set[str], prefix: bool = False) -> bool:
    """Whether a `.qt` reference reads one of `defs`, or something under one.

    With `prefix`, a reference that is the namespace ABOVE a definition counts
    too: a helper building `.qt.qpipe.job.<job>` reaches every job suite.
    """
    return any(
        ref == d or ref.startswith(d + ".") or (prefix and d.startswith(ref + ".")) for d in defs
    )


def entry_points(tree: Tree) -> dict[str, str]:
    """{entry point: the shell defining it}.

    A function under src/etl/core/ whose last name segment is define,
    register*, declare* or watch - and every function there that calls one,
    since a wrapper (`.qetl.job.stream.at_bars` calling
    `.qetl.job.stream.bars.define`) registers just the same - and each of
    OTHER_REGISTRIES.
    """
    bodies: dict[str, tuple[str, str]] = {}
    for f in sorted(tree.texts):
        if f.startswith(CORE_DIR):
            for name, text in chunks(tree.texts[f]):
                if name.startswith("."):
                    bodies[name] = (f, text)
    out = {n: f for n, (f, _) in bodies.items() if ENTRY_POINT.match(n.rsplit(".", 1)[-1])}
    out.update({n: f for n, f in OTHER_REGISTRIES.items() if f in tree.texts})
    grew = True
    while grew:
        grew = False
        for n, (f, text) in bodies.items():
            if n not in out and any(_calls(text, e) for e in out):
                out[n] = f
                grew = True
    return out


def _calls(text: str, name: str) -> bool:
    code = "\n".join(scan(text)[0])
    return re.search(re.escape(name) + r"(?![\w.])", code) is not None


def _link_registries(tree: Tree) -> None:
    """Find each shell's declarations, and the suites that name what they register.

    A declaration is a file outside tests/ calling an entry point. What it
    registers - the symbol its call starts with, `.qetl.transform.define[`fx_markout;...]`,
    or the `name of the spec it is given,
    `.qf.mkt.lob_register`name`kind!(`depth_size;`state)`
    - is how a suite drives it through the shell (`.qetl.transform.apply[`fx_markout;...]`),
    and that symbol is no name the graph reads, so a suite naming it is linked
    to the declaration here.
    """
    tree.registries = entry_points(tree)
    for name, shell in tree.registries.items():
        call = re.compile(
            re.escape(name) + r"(?![\w.])\s*(?:\[\s*|`name(?:`\w+)*\s*!\s*\(\s*)`([A-Za-z_]\w*)"
        )
        for f in sorted(set(tree.nodes.values())):
            if f == shell or f.startswith("tests/") or f not in tree.texts:
                continue
            if not _calls(tree.texts[f], name):
                continue
            tree.declarations.setdefault(shell, set()).add(f)
            code = "\n".join(scan(tree.texts[f])[0])
            tree.registered.setdefault(f, set()).update(call.findall(code))
    symbol = {
        n: set(re.findall(r"`([A-Za-z_]\w*)", "\n".join(scan(tree.texts[f])[0])))
        for n, f in tree.nodes.items()
        if is_suite(f)
    }
    for decl, names in tree.registered.items():
        for n, syms in symbol.items():
            if names & syms:
                for d in tree.nodes_of(decl):
                    tree.deps[n].add(d)


def through_shell(tree: Tree, inv: dict[str, set[str]]) -> dict[str, set[str]]:
    """{declaration node: the suites that run through the shell it registers into}.

    The suites depending on the shell directly. The walk does not go on from
    the shell to everything else that depends on it: what changed is one
    entry in its registry, not the shell, and every other declaration
    registered beside it is untouched.
    """
    out: dict[str, set[str]] = {}
    for shell, decls in tree.declarations.items():
        suites = {
            m for n in tree.nodes_of(shell) for m in inv.get(n, ()) if is_suite(tree.nodes[m])
        }
        for d in decls:
            for n in tree.nodes_of(d):
                out.setdefault(n, set()).update(suites)
    return out


#: Top-level calls a declaration makes into src/etl/core/ that register
#: nothing, with the reason - the only hand list here, and
#: scripts/dev/tests/test_q_test_impact.py fails on any top-level call that is
#: neither an entry point nor in it, so a new registry cannot go unlinked.
NOT_REGISTRIES = {
    ".qetl.kafka.decoder.init": "seeds a decoder job's own state, under its namespace",
    ".qetl.kafka.decoder.check": "validates a decoder job's declaration at load",
}


def unregistered_calls(tree: Tree) -> list[str]:
    """Top-level calls in a declaration file into src/etl/core/ that are
    neither an entry point nor in NOT_REGISTRIES (`file:line: name`)."""
    core_names = {
        name for f in tree.texts if f.startswith(CORE_DIR) for name in definitions(tree.texts[f])
    }
    declaring = declaration_dirs(tree.root)
    out = []
    for f in sorted(tree.texts):
        if not f.startswith(declaring):
            continue
        for i, line in enumerate(scan(tree.texts[f])[0], 1):
            if not line[:1] == "." or _DEF.match(line):
                continue
            m = re.match(r"(\.[A-Za-z_][\w.]*)", line)
            if (
                m
                and m.group(1) in core_names
                and m.group(1) not in tree.registries
                and m.group(1) not in NOT_REGISTRIES
            ):
                out.append(f"{f}:{i}: {m.group(1)}")
    return out


# --------------------------------------------------------------------------
# Selecting
# --------------------------------------------------------------------------
@dataclass
class Selection:
    files: list[str]  # the suites to run, when not all
    total: int
    reasons: list[str]  # why ALL; empty for a subset
    #: the production .q files the change reaches - what changed and what the
    #: walk reached from it, loaded into the test process - which a subset
    #: coverage run instruments and judges (#1719); empty for ALL
    modules: list[str] = field(default_factory=list)

    @property
    def all(self) -> bool:
        return bool(self.reasons)


def select(changed: Iterable[str], tree: Tree) -> Selection:
    """The suites `changed` reaches in `tree`, or ALL with the reasons."""
    changed = sorted(set(changed))
    total = len(tree.suites)
    reasons: list[str] = []
    starts: set[str] = set()
    known = set(tree.files) | {str(Path(f).parent) for f in tree.files}
    directories = known - set(tree.files)
    for path in changed:
        if why := full_suite_reason(path):
            reasons.append(why)
            continue
        exists = (tree.root / path).is_file()
        if path.endswith(".q"):
            if not exists:
                reasons.append(f"{path}: a deleted q file - what read its names is not in the tree")
                continue
            nodes = tree.nodes_of(path)
            if not nodes:
                if path.startswith("lib/") or path in tree.texts:
                    # a .q nothing in the suite loads or starts: no suite sees it
                    continue
                reasons.append(f"{path}: a q file this cannot place")
                continue
            # a child's run-time names live in its own process: only the
            # suite starting it can see them, and that suite names it
            hidden = path in tree.runner and not is_suite(path)
            if hidden and path in tree.dynamic and path not in DYNAMIC_REVIEWED:
                lines = sorted({d["line"] for d in tree.dynamic[path]})
                reasons.append(
                    f"{path}: names reached at run time (lines {', '.join(map(str, lines[:8]))}"
                    f"{', ...' if len(lines) > 8 else ''}) that DYNAMIC_REVIEWED does not explain"
                )
                continue
            starts.update(nodes)
            continue
        # a file q reads (a CSV, a fixture, a baseline): what reads it changed.
        # A bare top-level directory (`find src scripts ...`) lists q files; it
        # does not read a Dockerfile under tests/ - nor does any directory named,
        # in code or in a message's prose: it lists q files, it reads a file named.
        readers = sorted(
            n
            for n, ls in tree.literals.items()
            if any(
                "/" in lit and covers(lit, path, known) and lit.rstrip("/") not in directories
                for lit in ls
            )
        )
        # a harness helper reading it is a node of its own: its suites, not all
        loaders = [n for n in readers if runs_at_load(tree, n) and full_suite_reason(n)]
        if loaders:
            reasons.append(f"{path}: read by {tree.nodes[loaders[0]]}, which every suite loads")
            continue
        starts.update(readers)
    if reasons:
        return Selection(list(tree.suites), total, reasons)

    inv = tree.dependents()
    via_shell = through_shell(tree, inv)
    # what reads a changed file as text: one hop, from the changed files only
    read_by = tree.dependents(text=True)
    readers = {m for n in starts for m in read_by.get(n, ())}
    reached = set(starts) | readers
    todo = list(reached)
    while todo:
        n = todo.pop()
        if n not in starts and n == tree.nodes[n] and full_suite_reason(n):
            continue  # a loader: it loads what changed, it does not use it
        for m in inv.get(n, set()) | via_shell.get(n, set()):
            if m not in reached:
                reached.add(m)
                todo.append(m)
    picked = {tree.nodes[n] for n in reached if is_suite(tree.nodes[n])}
    modules = {tree.nodes[n] for n in reached if is_module(tree, tree.nodes[n])}
    return Selection(sorted(picked), total, [], sorted(modules))


#: Not a module a coverage run judges: the instrumenter, which reaches every
#: file (DYNAMIC_REVIEWED) and whose own namespace it never instruments.
COVERAGE_TOOL = "scripts/dev/coverage.q"


def is_module(tree: Tree, path: str) -> bool:
    """Whether `path` is production code the test process loads, whose
    functions a coverage run instruments (#1719). Not a loader or a TorQ
    process script: the walk stops at those (they LOAD what changed), so
    reaching one says nothing about which suites enter what it defines - and
    a change to one runs the whole suite anyway."""
    return (
        path in tree.runner
        and not path.startswith("tests/")
        and path != COVERAGE_TOOL
        and not full_suite_reason(path)
    )


def changed_paths(base: str, root: Path = REPO, head: str = "HEAD") -> list[str]:
    """What `head` changes against `base`: the three-dot diff, as CI reads a PR.

    `--no-renames`, so a renamed file is its old path deleted and its new one
    added - a deleted .q runs the whole suite, which a rename must too."""
    return _diff_names(f"{base}...{head}", root=root)


def uncommitted(root: Path = REPO) -> list[str]:
    """What the index and the working tree change against HEAD - in a commit
    hook, the commit being made (pre-commit has set unstaged changes aside)."""
    return _diff_names("HEAD", root=root)


def _diff_names(*revs: str, root: Path) -> list[str]:
    """`git diff --name-only` over `revs`, read NUL-separated: without `-z`
    git C-quotes a path holding a non-ASCII byte, and the quoted text names no
    file the selector knows (#3268)."""
    out = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", "-z", *revs],
        cwd=root,
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    return [p for p in out.split("\0") if p]


# --------------------------------------------------------------------------
# The q-tests gate (#1690 step 4)
# --------------------------------------------------------------------------
#: What the q-tests hook selects against: the branch's whole change, as a pull
#: request would show it.
BASE = "origin/master"
#: `1` runs the whole q suite whatever changed.
FULL_ENV = "UQF_Q_TESTS_FULL"
#: `1` runs every commit hook in full (scripts/dev/hooks_full.py, #1879): the
#: whole q suite among them.
HOOKS_FULL_ENV = "UQF_HOOKS_FULL"


def full_requested() -> str | None:
    """The variable asking for the whole q suite, when one does."""
    for name in (FULL_ENV, HOOKS_FULL_ENV):
        if os.environ.get(name) == "1":
            return name
    return None


@dataclass
class Plan:
    """What the q-tests gate runs: `files` (bare suite file names, sorted),
    or None for the whole suite; `why` says which and why. `modules` are the
    production files the change reaches, for coverage_for: None when unknown
    (the whole suite)."""

    files: list[str] | None
    why: str
    modules: list[str] | None = None

    @property
    def line(self) -> str:
        """The hook's one line: ALL, NONE, or the runner's `-files` argument."""
        if self.files is None:
            return "ALL"
        if not self.files:
            return "NONE"
        return "-files " + ",".join(self.files)


def plan_for(changed: Iterable[str], root: Path = REPO) -> Plan:
    """The subset `changed` reaches in the tree at `root`, or the whole suite -
    when the selector says ALL, or cannot run (no graph-capable qlinter)."""
    try:
        tree = build(root)
    except qlint_graph.GraphUnavailable as e:
        short = str(e).split(". Needed:")[0]
        return Plan(None, f"the selector cannot run: {short} (see .qlinter-version)")
    except RuntimeError as e:
        return Plan(None, f"the selector failed: {e}")
    sel = select(changed, tree)
    if sel.all:
        return Plan(None, "the selector says ALL: " + "; ".join(sel.reasons))
    files = sorted(Path(f).name for f in sel.files)
    return Plan(files, f"{len(files)} of {sel.total} suite files reach the change", sel.modules)


def _changed(base: str, root: Path, environ: dict[str, str] | None = None) -> list[str]:
    """What the gate selects for: `base...HEAD` and what is uncommitted - or,
    in a pre-push hook, `base...` the commit being pushed, which need not be
    HEAD (`git push origin other:other`) and holds nothing uncommitted (#3268)."""
    env = os.environ if environ is None else environ
    if pushed := env.get("PRE_COMMIT_TO_REF"):
        return changed_paths(base, root, head=pushed)
    return changed_paths(base, root) + uncommitted(root)


def plan(base: str = BASE, root: Path = REPO) -> Plan:
    """What the q-tests gate runs here: the whole suite under FULL_ENV or
    HOOKS_FULL_ENV, else what `base...HEAD` and the commit being made reach -
    falling back to the whole suite, never to nothing."""
    if name := full_requested():
        return Plan(None, f"${name}=1")
    try:
        changed = _changed(base, root)
    except subprocess.CalledProcessError as e:
        return Plan(None, f"cannot diff against {base}: {(e.stderr or '').strip()}")
    return plan_for(changed, root)


# --------------------------------------------------------------------------
# The q-coverage gate (#1704)
# --------------------------------------------------------------------------
#: A change to one of these runs the whole coverage gate, whatever q-tests
#: runs: what measures, what drives it and what it is judged against.
COVERAGE_FULL = {
    COVERAGE_TOOL: "the instrumenter",
    "tests/q/run_coverage.q": "the coverage driver",
    "tests/q/coverage_baseline.txt": "the coverage baseline",
}


@dataclass
class CoveragePlan:
    """What the q-coverage gate runs: the whole suite judging every function
    (`files` None), or the suites `files` judging only the functions the
    production files `modules` define. `why` says which and why.

    The guarantee (#1719): every function `modules` define that the whole
    suite leaves never entered is never entered here too, since these suites
    are among the whole suite's - so a newly uncovered function in a module
    the change reaches is caught. What a subset finds never entered is
    checked by a run of the whole suite, which decides
    (tests/qrun/test_q_coverage.py), so a function covered only by a suite outside `files` cannot
    fail a change; the coverage map adds such suites up front, so that is
    rare. A baseline entry a subset enters, the whole suite enters too: that
    fails the subset outright. What a subset cannot see - coverage moving in
    a module the change does not reach, or a baseline entry only an outside
    suite now enters - the whole run on master catches
    (scripts/dev/master_coverage.py)."""

    files: list[str] | None
    modules: list[str] | None
    why: str
    #: the files among `files` that the coverage map added (#1719)
    added: list[str] = field(default_factory=list)

    @property
    def line(self) -> str:
        """The hook's one line: ALL, or the driver's `-files ... -modules ...`."""
        if self.files is None or self.modules is None:
            return "ALL"
        return f"-files {','.join(self.files)} -modules {','.join(self.modules)}"

    @property
    def args(self) -> list[str]:
        """What tests/qrun/test_q_coverage.py passes tests/q/run_coverage.q."""
        return [] if self.files is None else self.line.split()


#: Which suite files enter each function, from a whole coverage run (#1719):
#: `module<TAB>function<TAB>a.q,b.q` lines, written by
#: `q tests/q/run_coverage.q -map tests/q/coverage_map.txt`.
COVERAGE_MAP = "tests/q/coverage_map.txt"


def read_coverage_map(root: Path = REPO) -> dict[str, dict[str, list[str]]]:
    """module -> function -> the suite files that enter it, from COVERAGE_MAP
    in `root`; empty when there is none. A malformed line is skipped: the map
    only widens a subset, and a subset that misses a covering file hands its
    verdict to a whole run."""
    try:
        text = (root / COVERAGE_MAP).read_text()
    except OSError:
        return {}
    cmap: dict[str, dict[str, list[str]]] = {}
    for line in text.splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 3:
            continue
        module, function, files = parts
        cmap.setdefault(module, {})[function] = [f for f in files.split(",") if f]
    return cmap


def widen(
    files: Iterable[str],
    modules: Iterable[str],
    cmap: dict[str, dict[str, list[str]]],
    suites: Iterable[str],
) -> list[str]:
    """The suite files to add to `files` so that, for every function the
    `modules` define that the map says some suite enters, a suite that enters
    it runs (#1719). Greedy: the file entering the most functions still
    without one first, then by name - deterministic, so a rerun picks the
    same set. Only files that are suite files now (`suites`) are added: a stale map
    may name one since deleted."""
    have = {Path(f).name for f in files}
    exists = {Path(f).name for f in suites}
    need: list[set[str]] = []
    for module in sorted(set(modules)):
        for covering in cmap.get(module, {}).values():
            options = {f for f in covering if f in exists}
            if options and not options & have:
                need.append(options)
    added: list[str] = []
    while need:
        counts: dict[str, int] = {}
        for options in need:
            for f in options:
                counts[f] = counts.get(f, 0) + 1
        best = min(counts, key=lambda f: (-counts[f], f))
        added.append(best)
        need = [o for o in need if best not in o]
    return sorted(added)


def suite_files(root: Path = REPO) -> list[str]:
    """Every suite file under tests/q/, by bare name."""
    return sorted(p.name for p in (root / "tests/q").glob("test_*.q"))


def coverage_for(plan_: Plan, changed: Iterable[str], root: Path = REPO) -> CoveragePlan:
    """What q-coverage runs, given q-tests' plan for the same change.

    The suites are q-tests' own and, for each function the reached modules
    define, one that enters it per the coverage map (widen).
    The whole suite when q-tests runs it; when no suite reaches the change, or
    no production file - there is then nothing a subset could judge, and a
    test change can drop coverage anywhere; and when the change touches what
    measures (COVERAGE_FULL)."""
    if plan_.files is None:
        return CoveragePlan(None, None, f"q-tests runs the whole suite ({plan_.why})")
    full = [why for p in sorted(set(changed)) if (why := COVERAGE_FULL.get(p))]
    if full:
        return CoveragePlan(None, None, f"the change touches {', '.join(full)}")
    if not plan_.files:
        return CoveragePlan(None, None, "no suite reaches the change")
    if not plan_.modules:
        return CoveragePlan(None, None, "the change reaches no production .q file")
    added = widen(plan_.files, plan_.modules, read_coverage_map(root), suite_files(root))
    files = sorted({*plan_.files, *added})
    return CoveragePlan(
        files,
        list(plan_.modules),
        f"{len(plan_.files)} q-tests suite files and {len(added)} more that enter a "
        f"function they judge, judging the {len(plan_.modules)} production files the "
        "change reaches",
        added,
    )


def coverage_hook_line(root: Path = REPO) -> CoveragePlan:
    """The q-coverage hook's decision: the whole suite under FULL_ENV or
    HOOKS_FULL_ENV, else coverage_for what `BASE...HEAD` and the commit being
    made reach."""
    if name := full_requested():
        return CoveragePlan(None, None, f"${name}=1")
    try:
        changed = _changed(BASE, root)
    except subprocess.CalledProcessError as e:
        return CoveragePlan(None, None, f"cannot diff against {BASE}: {(e.stderr or '').strip()}")
    return coverage_for(plan_for(changed, root), changed, root)


def render(sel: Selection, fmt: str) -> str:
    if fmt == "json":
        return json.dumps(
            {"all": sel.all, "reasons": sel.reasons, "files": sel.files, "total": sel.total},
            indent=2,
        )
    if fmt == "args":
        # nothing for ALL - the runner without -files - and nothing for an
        # empty selection either, which `--format json` tells apart
        if sel.all or not sel.files:
            return ""
        return "-files " + ",".join(Path(f).name for f in sel.files)
    if sel.all:
        return "\n".join(["ALL", *(f"reason: {r}" for r in sel.reasons)])
    return "\n".join(sel.files)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("paths", nargs="*", help="changed paths, relative to the repository root")
    ap.add_argument("--base", help="select for what HEAD changes against this ref (three-dot)")
    ap.add_argument("--root", type=Path, default=REPO, help=argparse.SUPPRESS)
    ap.add_argument("--format", choices=("text", "json", "args"), default="text")
    ap.add_argument(
        "--hook",
        action="store_true",
        help=(
            f"the q-tests hook's line: ALL, NONE or `-files ...`, for {BASE}...HEAD and "
            f"what is uncommitted; ALL when ${FULL_ENV}=1 or ${HOOKS_FULL_ENV}=1, or the "
            "selector cannot run. Always exits 0 with a line"
        ),
    )
    ap.add_argument(
        "--coverage-hook",
        action="store_true",
        help=(
            "the q-coverage hook's line: ALL or `-files ... -modules ...` (coverage_for). "
            "Always exits 0 with a line"
        ),
    )
    args = ap.parse_args(argv)
    if args.coverage_hook:
        cov = coverage_hook_line(args.root)
        print(f"q_test_impact: q-coverage: {cov.why}", file=sys.stderr)
        print(cov.line)
        return 0
    if args.hook:
        decision = plan(root=args.root)
        print(f"q_test_impact: q-tests: {decision.why}", file=sys.stderr)
        print(decision.line)
        return 0
    if not args.paths and not args.base:
        ap.error("give changed paths, or --base REF")
    changed = list(args.paths)
    if args.base:
        changed += changed_paths(args.base, args.root)
    try:
        tree = build(args.root)
    except qlint_graph.GraphUnavailable as e:
        print(f"q_test_impact: {e}", file=sys.stderr)
        return 2
    print(render(select(changed, tree), args.format))
    return 0


if __name__ == "__main__":
    sys.exit(main())
