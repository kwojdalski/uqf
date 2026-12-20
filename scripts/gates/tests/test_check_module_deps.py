"""`check.py module-deps`: the library's module graph is reviewed and acyclic (#626).

The rule is scripts/gates/policy/module_deps.py.

Since #1411 the modules load into seven `.qf.<domain>` namespaces, so a module is
a source file (or a few files grouped by concern) and an edge is found by asking
which file defines the name a qualified reference points at.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

# scripts/ is not a package, so the gate is loaded by path, as the other gate
# tests load theirs.
_SPEC = importlib.util.spec_from_file_location(
    "module_deps", REPO / "scripts" / "gates" / "policy" / "module_deps.py"
)
assert _SPEC and _SPEC.loader
cmd = importlib.util.module_from_spec(_SPEC)
sys.modules["module_deps"] = cmd
_SPEC.loader.exec_module(cmd)

# Every edge comes from `qlinter analyze graph`, so a test that draws edges
# needs that binary. Without it they skip, saying why, rather than erroring
# in qlint_graph: CI's "Install qlinter" step fails the job on its own when
# the pinned release cannot be had, so a skip there never reads as a pass.
needs_graph = pytest.mark.skipif(
    not cmd.qlint_graph.available(),
    reason=f"no qlinter with `analyze graph`; needs {cmd.qlint_graph.NEEDED}",
)


def _tree(tmp_path: Path, files: dict[str, str]) -> Path:
    for rel, text in files.items():
        (tmp_path / rel).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / rel).write_text(text)
    return tmp_path


@needs_graph
def test_the_real_library_passes():
    assert cmd.problems() == []


@needs_graph
def test_the_restructured_edges_are_gone():
    """#626's acceptance: execution no longer reaches into forwards, synthetic
    pricing does not depend on execution, and foundation depends on nothing
    above it."""
    found = set(cmd.edges())
    assert ("execution", "forwards") not in found
    assert ("forwards", "execution") not in found
    assert ("cross", "execution") not in found
    assert not {(a, b) for a, b in found if a in cmd.FOUNDATION and b not in cmd.FOUNDATION}


def test_every_library_file_is_in_a_domain_or_the_data_module():
    """No library file may sit outside the seven `.qf` domains, bar the
    deliberately separate `.qdata` (#1411)."""
    namespaces = set(cmd.files().values())
    assert namespaces <= {
        ".qf.px",
        ".qf.mkt",
        ".qf.exec",
        ".qf.port",
        ".qf.math",
        ".qf.util",
        ".qf.demo",
        ".qdata",
    }, namespaces


@needs_graph
def test_a_new_edge_fails_naming_its_file(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/foundation/a.q": ".qf.px.f:{x}\n",
            "src/pricing/b.q": "/ .qf.px.f in a comment\n.qf.mkt.g:{.qf.px.f x}\n",
        },
    )
    out = cmd.problems(root, frozenset())
    assert out == [
        "src/pricing/b.q: b -> a is a new module dependency - add it to ALLOWED in "
        "scripts/gates/policy/module_deps.py in the same change, or call something the "
        "module may already depend on"
    ]


@needs_graph
def test_an_edge_inside_one_domain_is_still_an_edge(tmp_path):
    """Two files of one namespace are still two modules: sharing `.qf.px` is not
    permission to depend on each other unreviewed."""
    root = _tree(
        tmp_path,
        {
            "src/foundation/a.q": ".qf.px.f:{x}\n",
            "src/pricing/b.q": ".qf.px.g:{.qf.px.f x}\n",
        },
    )
    assert set(cmd.edges(root)) == {("b", "a")}


@needs_graph
def test_strings_and_comments_are_not_edges(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/foundation/a.q": ".qf.px.f:{x}\n",
            "src/pricing/b.q": ('.qf.mkt.g:{\'"see .qf.px.f"} / .qf.px.f is the other one\n'),
        },
    )
    assert cmd.edges(root) == {}


@needs_graph
def test_a_reference_to_a_name_nobody_defines_is_not_an_edge(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/foundation/a.q": ".qf.px.f:{x}\n",
            "src/pricing/b.q": ".qf.mkt.g:{.qf.px.nothing x}\n",
        },
    )
    assert cmd.edges(root) == {}


@needs_graph
def test_a_stale_allowed_edge_fails(tmp_path):
    root = _tree(tmp_path, {"src/foundation/a.q": ".qf.px.f:{x}\n"})
    assert cmd.problems(root, frozenset({("a", "b")})) == [
        "ALLOWED lists a -> b, which no code makes - remove it"
    ]


@needs_graph
def test_a_cycle_fails(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/pricing/a.q": ".qf.px.f:{.qf.mkt.g x}\n",
            "src/execution/b.q": ".qf.mkt.g:{.qf.px.f x}\n",
        },
    )
    out = cmd.problems(root, frozenset({("a", "b"), ("b", "a")}))
    assert any("cycle: a -> b -> a" in p for p in out), out


@needs_graph
def test_a_removed_edge_is_refused_even_when_listed(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/execution/execution.q": ".qf.exec.f:{x}\n",
            "src/pricing/cross.q": ".qf.mkt.g:{.qf.exec.f x}\n",
        },
    )
    out = cmd.problems(root, frozenset({("cross", "execution")}))
    assert "src/pricing/cross.q: cross -> execution is refused" in out[0]


@needs_graph
def test_a_module_split_across_files_keeps_every_files_edges(tmp_path):
    """A module split by concern keeps its edges (#990): the second file must
    not hide the first one's dependencies, and its calls into the first are not
    an edge at all."""
    root = _tree(
        tmp_path,
        {
            "src/foundation/a.q": ".qf.px.f:{x}\n",
            "src/foundation/c.q": ".qf.px.h:{x}\n",
            "src/pricing/b.q": ".qf.mkt.g:{.qf.px.f x}\n",
            "src/pricing/b_more.q": ".qf.mkt.k:{.qf.px.h x}\n.qf.mkt.m:{.qf.mkt.g x}\n",
        },
    )
    groups = {"b_more": "b"}
    assert set(cmd.edges(root, groups)) == {("b", "a"), ("b", "c")}


def test_a_name_defined_in_two_files_of_one_namespace_fails(tmp_path):
    """Load order must never pick the winner: the second definition silently
    replaces the first and the first file's callers get the wrong function."""
    root = _tree(
        tmp_path,
        {
            "src/pricing/a.q": ".qf.px.clash:{x}\n.qf.px.only_a:{x}\n",
            "src/pricing/b.q": ".qf.px.clash:{x+1}\n",
        },
    )
    out = cmd.duplicates(root)
    assert out == [
        ".qf.px.clash is defined in src/pricing/a.q and src/pricing/b.q - the later load "
        "silently wins; rename the narrower one"
    ]


def test_the_same_name_in_two_different_domains_is_fine(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/pricing/a.q": ".qf.px.same:{x}\n",
            "src/pricing/b.q": ".qf.mkt.same:{x}\n",
        },
    )
    assert cmd.duplicates(root) == []


def test_a_namespace_only_file_is_read_for_duplicates(tmp_path):
    """src/namespaces.q is no module of the graph, but its names share `.qf.util`."""
    root = _tree(
        tmp_path,
        {
            "src/foundation/schema.q": ".qf.util.owned:{x}\n",
            "src/namespaces.q": ".qf.util.owned:{x}\n",
        },
    )
    assert len(cmd.duplicates(root)) == 1


def test_a_commented_out_or_quoted_definition_is_no_duplicate(tmp_path):
    """D08: q loads neither a block-commented old version nor a name inside a
    multi-line string, so nothing 'silently wins'."""
    root = _tree(
        tmp_path,
        {
            "src/pricing/forwards.q": ".qf.px.fwd:{x}\n",
            "src/pricing/cross.q": ".qf.px.other:{x}\n/\n.qf.px.fwd:{x+1}\n\\\n",
            "scripts/notes.q": 'note:"\n .qf.px.fwd:{x}\n";\n',
        },
    )
    assert cmd.duplicates(root) == []


def test_a_qf_name_defined_outside_the_library_directories_is_read(tmp_path):
    """A `.qf.*` name loads into the library's namespace from any file; only the
    library's own directories were read (GATES-16). A bare name under another
    file's `\\d` is not the library's, and is not read."""
    root = _tree(
        tmp_path,
        {
            "src/foundation/schema.q": ".qf.demo.book:{x}\n",
            "scripts/examples/lib/books.q": ".qf.demo.book:{x}\n",
            "src/etl/core/a.q": "\\d .qetl\nbook:{x}\n",
            "src/etl/core/b.q": "\\d .qetl\nbook:{x}\n",
        },
    )
    assert cmd.duplicates(root) == [
        ".qf.demo.book is defined in scripts/examples/lib/books.q and src/foundation/schema.q"
        " - the later load silently wins; rename the narrower one"
    ]


# --- the graph reader (#1690) -----------------------------------------------
# The gate reads its edges from `qlinter analyze graph`, which the pinned
# qlinter (0.14.15) draws.


@needs_graph
def test_the_graph_finds_exactly_the_reviewed_edges_on_this_tree():
    assert set(cmd.edges()) == set(cmd.ALLOWED)


@needs_graph
def test_the_graph_reader_fails_a_new_edge_too(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/foundation/a.q": ".qf.px.f:{x}\n",
            "src/pricing/b.q": "/ .qf.px.f in a comment\n.qf.mkt.g:{.qf.px.f x}\n",
        },
    )
    assert cmd.edges(root) == {("b", "a"): "src/pricing/b.q"}


@needs_graph
def test_a_comment_or_a_string_draws_no_edge(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/foundation/a.q": ".qf.px.f:{x}\n",
            "src/pricing/b.q": '/ .qf.px.f\n.qf.mkt.g:{"see .qf.px.f"}\n',
        },
    )
    assert cmd.edges(root) == {}


@needs_graph
def test_allowed_itself_is_held_to_the_layers(tmp_path):
    """ALLOWED's own policy - foundation depends only on foundation, and no
    refused edge may be listed - was never exercised: emptying that loop passed
    every test (#3205, PYTEST-13)."""
    root = _tree(
        tmp_path,
        {
            "src/foundation/stats.q": ".qf.math.f:{.qf.px.g x}\n",
            "src/pricing/forwards.q": ".qf.px.g:{x}\n",
            "src/execution/execution.q": ".qf.exec.f:{x}\n",
            "src/pricing/cross.q": ".qf.mkt.g:{.qf.exec.f x}\n",
        },
    )
    out = cmd.problems(root, frozenset({("stats", "forwards"), ("cross", "execution")}))
    assert "ALLOWED lists stats -> forwards: foundation depends only on foundation" in out
    assert (
        "ALLOWED lists cross -> execution, which is refused - synthetic cross pricing does not "
        "depend on execution (#626)"
    ) in out


def _fake_qlinter(tmp_path: Path, version: str) -> str:
    """A qlinter that has `analyze graph` and draws no edge, at `version`."""
    exe = tmp_path / "qlinter"
    exe.write_text(
        "#!/bin/sh\n"
        f'case "$*" in\n  --version) echo "qlinter {version}";;\n'
        '  *--help*) echo "usage: qlinter analyze graph [--direction D] PATHS";;\n'
        '  *) echo "{}";;\nesac\n'
    )
    exe.chmod(0o755)
    return str(exe)


def test_a_qlinter_other_than_the_pin_is_refused(tmp_path, monkeypatch):
    """module-deps and core-cycles took any qlinter with the subcommand, from
    their own $UQF_QLINTER: a build whose graph drew no edge turned both green
    (#3188, GH2-13). They read $QLINTER, as q-traps does, and need the pin."""
    pinned = (REPO / ".qlinter-version").read_text().strip()
    monkeypatch.setenv("QLINTER", _fake_qlinter(tmp_path, "0.0.1"))
    assert cmd.qlint_graph.binary() == str(tmp_path / "qlinter")
    with pytest.raises(cmd.qlint_graph.GraphUnavailable, match=f"pins {pinned}"):
        cmd.problems(REPO)
    (tmp_path / "pin").mkdir()
    monkeypatch.setenv("QLINTER", _fake_qlinter(tmp_path / "pin", pinned.removeprefix("v")))
    assert cmd.qlint_graph.require(root=REPO) == str(tmp_path / "pin" / "qlinter")


def test_a_library_reference_into_the_etl_is_refused_unless_listed(tmp_path):
    # QUANT2-13 (#3201): the graph is drawn over the library's files only, so a
    # call out of the library into .qetl/.qpipe drew no edge and nothing saw it.
    root = _tree(
        tmp_path,
        {
            "src/metadata/meta.q": (
                ".qf.util.reach:{[] .qetl.coverage.gaps[0;1;()]}\n"
                "/ a comment naming .qpipe.job.x draws nothing\n"
                '.qf.util.say:{[] "nor does .qetl.run in a string"}\n'
            )
        },
    )
    found = cmd.etl_ref_problems(root, listed={})
    assert len(found) == 1
    assert found[0].startswith(
        "src/metadata/meta.q:1: the library reaches into the ETL (.qetl.coverage)"
    )
    assert (
        cmd.etl_ref_problems(root, listed={("src/metadata/meta.q", ".qetl.coverage"): "why"}) == []
    )


def test_a_listed_library_etl_reference_nothing_makes_is_reported(tmp_path):
    root = _tree(tmp_path, {"src/metadata/meta.q": ".qf.util.quiet:{[] 1}\n"})
    found = cmd.etl_ref_problems(root, listed={("src/metadata/meta.q", ".qetl.coverage"): "why"})
    assert found == [
        "LIBRARY_ETL_REFS lists src/metadata/meta.q -> .qetl.coverage, "
        "which no code makes - remove it"
    ]


def test_the_real_library_reaches_into_the_etl_only_where_listed():
    assert cmd.etl_ref_problems() == []


def test_foundation_is_read_from_its_directory():
    """GATEMUT G27: clusters.q was missing from a hand list."""
    assert {"clusters", "stats", "schema"} <= cmd.FOUNDATION


@needs_graph
def test_a_foundation_module_may_not_depend_above_it_whichever_it_is():
    found = cmd.problems(allowed=cmd.ALLOWED | {("clusters", "benchmarks")})
    assert "ALLOWED lists clusters -> benchmarks: foundation depends only on foundation" in found


@needs_graph
def test_a_library_file_in_a_subfolder_is_a_module(tmp_path):
    """GATEMUT G26: its edge and its reach into the ETL are both read."""
    root = _tree(
        tmp_path,
        {
            "src/foundation/extra/zz.q": ".qf.util.zz:{[t;m;p] .qf.exec.bench_reversion[t;m;p]"
            " + .qetl.coverage.claims[1;2;3;4]}\n",
            "src/execution/e.q": ".qf.exec.bench_reversion:{[t;m;p] t}\n",
        },
    )
    found = cmd.problems(root)
    assert any("zz -> e is a new module dependency" in f for f in found), found
    assert any("zz.q:1: the library reaches into the ETL" in f for f in found), found
