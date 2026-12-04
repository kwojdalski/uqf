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
