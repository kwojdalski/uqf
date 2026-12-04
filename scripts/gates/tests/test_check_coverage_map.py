"""`check.py coverage-map`: every public q function is mapped, baselined or a known gap (#3155).

The rule is scripts/gates/policy/coverage_map.py.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "coverage_map", REPO / "scripts" / "gates" / "policy" / "coverage_map.py"
)
assert _SPEC and _SPEC.loader
gate = importlib.util.module_from_spec(_SPEC)
sys.modules["coverage_map"] = gate
_SPEC.loader.exec_module(gate)


def _tree(root: Path, functions: list[str], mapped=(), baseline=(), gaps=()) -> Path:
    surface = root / gate.SURFACE
    surface.parent.mkdir(parents=True, exist_ok=True)
    rows = ["namespace,name,kind,rank,params"]
    for fn in functions:
        ns, name = fn[1:].rsplit(".", 1)
        rows.append(f"{ns},{name},function,1,x")
    rows.append("qx,not_a_function,value,,")
    surface.write_text("\n".join(rows) + "\n")
    tests = root / "tests" / "q"
    tests.mkdir(parents=True, exist_ok=True)
    (root / gate.MAP_FILE).write_text(
        "# header\n" + "".join(f"src/x.q\t{fn}\ttest_x.q\n" for fn in mapped)
    )
    (root / gate.BASELINE_FILE).write_text("# why\n\n" + "".join(f"{fn}\n" for fn in baseline))
    (root / gate.GAPS_FILE).write_text("# known\n" + "".join(f"{fn}\n" for fn in gaps))
    return root


def test_mapped_baselined_and_listed_functions_pass(tmp_path):
    root = _tree(tmp_path, [".qx.a", ".qx.b", ".qx.c"], [".qx.a"], [".qx.b"], [".qx.c"])
    assert gate.problems(root) == []


def test_a_function_nowhere_is_named_with_what_to_do(tmp_path):
    root = _tree(tmp_path, [".qx.a", ".qx.new"], [".qx.a"])
    out = gate.problems(root)
    assert len(out) == 1
    assert out[0].startswith(".qx.new: a public q function the coverage map does not list")
    assert "tests/q/run_coverage.q -map" in out[0]


def test_a_gap_that_is_now_mapped_must_leave_the_list(tmp_path):
    root = _tree(tmp_path, [".qx.a"], [".qx.a"], gaps=[".qx.a"])
    assert gate.problems(root) == [
        "tests/q/coverage_map_gaps.txt: .qx.a is in the coverage map or the baseline now - "
        "remove its line"
    ]


def test_a_gap_that_is_no_longer_public_must_leave_the_list(tmp_path):
    root = _tree(tmp_path, [".qx.a"], [".qx.a"], gaps=[".qx.gone"])
    assert gate.problems(root) == [
        "tests/q/coverage_map_gaps.txt: .qx.gone is no longer a public function - remove its line"
    ]


def test_the_real_tree_is_clean():
    assert gate.problems(REPO) == []
