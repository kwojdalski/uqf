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


def _tree(root: Path, functions: list[str], mapped=(), baseline=(), gaps=(), recorded=None) -> Path:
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
    (tests / "test_x.q").write_text("/ a suite\n")
    (root / gate.MAP_FILE).write_text(
        "# header\n" + "".join(f"src/x.q\t{fn}\ttest_x.q\n" for fn in mapped)
    )
    (root / gate.BASELINE_FILE).write_text("# why\n\n" + "".join(f"{fn}\n" for fn in baseline))
    (root / gate.GAPS_FILE).write_text("# known\n" + "".join(f"{fn}\n" for fn in gaps))
    snap = root / gate.GAPS_SNAPSHOT
    snap.parent.mkdir(parents=True, exist_ok=True)
    snap.write_text(
        "# recorded\n" + "".join(f"{fn}\n" for fn in (gaps if recorded is None else recorded))
    )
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


def test_a_new_function_added_to_the_gaps_fails(tmp_path):
    """The list "only shrinks", but listing a brand-new function there passed
    (#3188, GH2-3)."""
    root = _tree(
        tmp_path,
        [".qx.a", ".qx.old", ".qx.new"],
        [".qx.a"],
        gaps=[".qx.old", ".qx.new"],
        recorded=[".qx.old"],
    )
    assert gate.problems(root) == [
        "tests/q/coverage_map_gaps.txt: .qx.new was not a gap when the list was recorded "
        "(scripts/gates/policy/coverage_map_gaps_snapshot.txt) - it only shrinks; map a new "
        "function instead of listing it"
    ]


def test_a_new_gap_swapped_for_a_fixed_one_fails(tmp_path):
    """A ceiling on the count let one change map a listed gap and list a new
    function in its place, the count unchanged (GATES3-4)."""
    root = _tree(
        tmp_path,
        [".qx.fixed", ".qx.other", ".qx.swapped_in"],
        [".qx.fixed"],
        gaps=[".qx.other", ".qx.swapped_in"],
        recorded=[".qx.fixed", ".qx.other"],
    )
    out = gate.problems(root)
    assert any(".qx.swapped_in was not a gap when the list was recorded" in o for o in out), out
    assert any(
        o.endswith(".qx.fixed is off tests/q/coverage_map_gaps.txt now - remove its line")
        for o in out
    ), out


def test_a_shorter_gap_list_shrinks_the_snapshot(tmp_path):
    root = _tree(
        tmp_path, [".qx.a", ".qx.b"], [".qx.a"], gaps=[".qx.b"], recorded=[".qx.a", ".qx.b"]
    )
    assert gate.problems(root) == [
        "scripts/gates/policy/coverage_map_gaps_snapshot.txt: .qx.a is off "
        "tests/q/coverage_map_gaps.txt now - remove its line"
    ]


def test_a_map_line_naming_no_suite_fails(tmp_path):
    """Only column 2 was read: a line with no suite column made a function
    "mapped" that the push-time hook could run nothing for (GATES3-3)."""
    root = _tree(tmp_path, [".qx.a", ".qx.b"], [".qx.a"])
    with (root / gate.MAP_FILE).open("a") as fh:
        fh.write("src/x.q\t.qx.b\n")
    assert gate.problems(root) == [
        "tests/q/coverage_map.txt:3: .qx.b names no suite file - the push-time hook has nothing "
        "to run for it; name the suite file that enters it"
    ]


def test_a_map_line_naming_a_missing_suite_fails(tmp_path):
    root = _tree(tmp_path, [".qx.a", ".qx.b"], [".qx.a"])
    with (root / gate.MAP_FILE).open("a") as fh:
        fh.write("src/x.q\t.qx.b\ttest_x.q,test_does_not_exist.q\n")
    assert gate.problems(root) == [
        "tests/q/coverage_map.txt:3: .qx.b names test_does_not_exist.q, "
        "which is not a test_*.q file under tests/q - name the suite file that enters it"
    ]


def test_a_map_line_naming_a_file_that_is_not_a_suite_fails(tmp_path):
    """T19: any file under tests/q counted, so a helper or a data file was a suite."""
    root = _tree(tmp_path, [".qx.a", ".qx.b"], [".qx.a"])
    (root / "tests/q/helper.q").write_text("x:1\n")
    with (root / gate.MAP_FILE).open("a") as fh:
        fh.write("src/x.q\t.qx.b\thelper.q\n")
    assert "helper.q, which is not a test_*.q file" in gate.problems(root)[0]


def _map_private(root: Path, *names: str) -> None:
    with (root / gate.MAP_FILE).open("a") as fh:
        fh.write("".join(f"src/x.q\t{fn}\ttest_x.q\n" for fn in names))


def test_a_map_line_naming_a_function_nothing_defines_fails(tmp_path):
    """The map lists private helpers on purpose, so a name off the surface
    passes - but one no q file defines was renamed or removed (#3376)."""
    root = _tree(tmp_path, [".qx.a"], [".qx.a"])
    (root / "src").mkdir()
    (root / "src" / "x.q").write_text(".qx.helper:{x+1};\n/ .qx.in_a_comment:{x}\n")
    _map_private(root, ".qx.helper", ".qx.gone", ".qx.in_a_comment")
    assert gate.problems(root) == [
        "tests/q/coverage_map.txt:4: .qx.gone is defined by no q file under src, scripts - "
        "it was renamed or removed; remove its line",
        "tests/q/coverage_map.txt:5: .qx.in_a_comment is defined by no q file under src, "
        "scripts - it was renamed or removed; remove its line",
    ]


def test_a_definition_under_a_context_or_by_set_counts(tmp_path):
    root = _tree(tmp_path, [".qx.a"], [".qx.a"])
    (root / "scripts").mkdir(exist_ok=True)
    (root / "scripts" / "y.q").write_text(
        "\\d .qy\nshort:{x};\n\\d .\nbare:{x};\n`.qy.made set {x};\n    .qy.inner:{x};\n"
    )
    _map_private(root, ".qy.short", ".qy.made", ".qy.inner", "bare")
    assert gate.problems(root) == []


def test_a_block_commented_definition_and_a_lambda_local_define_nothing(tmp_path):
    """D07: q loads neither a function inside a block comment nor the local of a lambda."""
    root = _tree(tmp_path, [".qx.a"], [".qx.a"])
    (root / "src").mkdir()
    (root / "src" / "x.q").write_text(
        ".x.keep:{x}\n/\n.x.old:{x+1}\n\\\n\\d .x\nh:{[a]\n  helper:a;\n  helper}\n\\d .\n"
    )
    _map_private(root, ".x.keep", ".x.old", ".x.helper", ".x.h")
    assert gate.problems(root) == [
        f"tests/q/coverage_map.txt:{n}: {fn} is defined by no q file under src, scripts - "
        "it was renamed or removed; remove its line"
        for n, fn in ((4, ".x.old"), (5, ".x.helper"))
    ]


def test_the_real_tree_is_clean():
    assert gate.problems(REPO) == []
