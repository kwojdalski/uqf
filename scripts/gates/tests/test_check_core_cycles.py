"""`check.py core-cycles`: src/etl/core's dependency cycles only shrink (#3155).

The rule is scripts/gates/policy/core_cycles.py.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "core_cycles", REPO / "scripts" / "gates" / "policy" / "core_cycles.py"
)
assert _SPEC and _SPEC.loader
gate = importlib.util.module_from_spec(_SPEC)
sys.modules["core_cycles"] = gate
_SPEC.loader.exec_module(gate)

needs_graph = pytest.mark.skipif(
    not gate.qlint_graph.available(),
    reason=f"no qlinter with `analyze graph`; needs {gate.qlint_graph.NEEDED}",
)


def _tree(tmp_path: Path, files: dict[str, str]) -> Path:
    for rel, text in files.items():
        p = tmp_path / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
    return tmp_path


def test_cycles_finds_each_loop_and_no_chain():
    g = {"a": ["b"], "b": ["a"], "c": ["a"], "d": ["e"], "e": ["f"], "f": ["d"], "g": []}
    assert sorted(gate.cycles(g)) == [["a", "b"], ["d", "e", "f"]]


def test_cycles_survives_a_chain_longer_than_the_recursion_limit():
    n = sys.getrecursionlimit() + 100
    g = {str(i): [str(i + 1)] for i in range(n)}
    g[str(n)] = ["0"]
    assert len(gate.cycles(g)) == 1 and len(gate.cycles(g)[0]) == n + 1


def test_a_file_that_joins_a_cycle_is_named():
    g = {"a.q": ["b.q"], "b.q": ["a.q", "c.q"], "c.q": ["b.q"]}
    out = gate.problems(REPO, frozenset({"a.q", "b.q"}), 3, graph=g)
    assert out == [
        "src/etl/core/c.q: joined a dependency cycle of 3 files - break the edge that closed it, "
        "or add it to IN_CYCLE in scripts/gates/policy/core_cycles.py with the reason"
    ]


def test_a_listed_file_out_of_every_cycle_must_leave_the_list():
    g = {"a.q": ["b.q"], "b.q": ["a.q"], "c.q": ["a.q"]}
    out = gate.problems(REPO, frozenset({"a.q", "b.q", "c.q"}), 2, graph=g)
    assert out == [
        "src/etl/core/c.q: is no longer in a dependency cycle - remove it from IN_CYCLE in "
        "scripts/gates/policy/core_cycles.py"
    ]


def test_two_listed_cycles_merging_is_a_new_tangle():
    g = {"a.q": ["b.q"], "b.q": ["a.q", "c.q"], "c.q": ["d.q"], "d.q": ["c.q", "a.q"]}
    out = gate.problems(REPO, frozenset({"a.q", "b.q", "c.q", "d.q"}), 2, graph=g)
    assert out == [
        "src/etl/core: the largest dependency cycle is 4 files, over LARGEST=2 - two cycles "
        "merged; break the new edge between them"
    ]


def test_small_cycles_merging_under_the_cap_is_a_new_tangle():
    """Three small cycles fused into one of seven while the largest (76) stayed
    put, and only the largest was capped (#3188, GH2-4)."""
    big = {f"x{i}.q": [f"x{(i + 1) % 8}.q"] for i in range(8)}
    small = {"a.q": ["b.q"], "b.q": ["a.q"], "c.q": ["d.q"], "d.q": ["c.q"]}
    listed = frozenset({*big, *small})
    separate = (frozenset({"a.q", "b.q"}), frozenset({"c.q", "d.q"}))
    assert gate.problems(REPO, listed, 8, graph={**big, **small}, separate=separate) == []
    merged = {**big, **small, "b.q": ["a.q", "c.q"], "d.q": ["c.q", "a.q"]}
    assert gate.problems(REPO, listed, 8, graph=merged, separate=separate) == [
        "src/etl/core: one dependency cycle of 4 files now holds files of 2 separate ones "
        "(a.q, c.q, ...) - break the new edge between them"
    ]
    into_big = {**big, **small, "a.q": ["b.q", "x0.q"], "x0.q": ["x1.q", "a.q"]}
    (out,) = gate.problems(REPO, listed, 10, graph=into_big, separate=separate)
    assert "cycle of 10 files now holds files of 2 separate ones (a.q, x0.q, ...)" in out


def test_every_separate_cycle_is_listed_and_apart():
    files = [f for cycle in gate.SEPARATE for f in cycle]
    assert len(files) == len(set(files)) and set(files) <= gate.IN_CYCLE


def test_a_smaller_largest_cycle_lowers_the_cap():
    g = {"a.q": ["b.q"], "b.q": ["a.q"]}
    out = gate.problems(REPO, frozenset({"a.q", "b.q"}), 3, graph=g)
    assert out == [
        "src/etl/core: the largest dependency cycle is 2 files, under LARGEST=3 - "
        "lower LARGEST to 2"
    ]


@needs_graph
def test_the_graph_comes_from_qlinter_over_core_alone(tmp_path):
    root = _tree(
        tmp_path,
        {
            "src/etl/core/a.q": ".qetl.a.f:{.qetl.b.g x}\n",
            "src/etl/core/b.q": ".qetl.b.g:{.qetl.a.f x}\n",
            "src/etl/core/c.q": ".qetl.c.h:{.qetl.a.f x}\n",
        },
    )
    assert gate.core_graph(root) == {"a.q": ["b.q"], "b.q": ["a.q"], "c.q": ["a.q"]}
    assert gate.problems(root, frozenset({"a.q", "b.q"}), 2) == []


@needs_graph
def test_the_real_tree_is_clean():
    assert gate.problems(REPO) == []


@needs_graph
def test_the_source_and_mapped_cycles_fusing_is_a_new_tangle():
    """D4: the 7-file source_* and 8-file mapped_*/reference_* cycles sat in the main
    bucket, so an edge pair fusing them into one of fifteen passed."""
    g = gate.core_graph(REPO)
    assert gate.problems(REPO, graph=g) == []
    g["source_fetch.q"] = [*g["source_fetch.q"], "mapped_books.q"]
    g["mapped_books.q"] = [*g["mapped_books.q"], "source_fetch.q"]
    assert any("separate ones" in line for line in gate.problems(REPO, graph=g))


@needs_graph
@pytest.mark.parametrize("call", ["`.qetl.b.g[x;y]", "`.qetl.b.g . (x;y)", "`.qetl.b.g @ x"])
def test_a_symbol_applied_to_arguments_is_an_edge(tmp_path, call):
    """GATEMUT G25: the call by name qlinter draws no edge for."""
    root = _tree(
        tmp_path,
        {
            "src/etl/core/a.q": f".qetl.a.f:{{[x;y] {call}}}\n",
            "src/etl/core/b.q": ".qetl.b.g:{[x;y] .qetl.a.f[x;y]}\n",
        },
    )
    assert gate.core_graph(root) == {"a.q": ["b.q"], "b.q": ["a.q"]}
