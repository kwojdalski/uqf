"""scripts/dev/q_test_impact.py: which q suites a change reaches (#1690).

The reading of q text is tested on its own. What needs the graph - a tree
built and walked - runs only where a qlinter with `qlinter analyze graph` is
installed ($QLINTER or PATH), and is skipped elsewhere, saying so.
"""

from __future__ import annotations

import importlib.util
import stat
import subprocess
import sys
from collections import Counter
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "q_test_impact", REPO / "scripts" / "dev" / "q_test_impact.py"
)
assert _SPEC and _SPEC.loader
ti = importlib.util.module_from_spec(_SPEC)
sys.modules["q_test_impact"] = ti
_SPEC.loader.exec_module(ti)


@pytest.fixture(autouse=True)
def _not_in_a_push(monkeypatch):
    """The pre-push hook that runs these tests sets the pushed range, which
    _changed honors (#3268); it names commits no test repository has."""
    monkeypatch.delenv("PRE_COMMIT_FROM_REF", raising=False)
    monkeypatch.delenv("PRE_COMMIT_TO_REF", raising=False)


GRAPH = pytest.mark.skipif(
    not ti.qlint_graph.available(),
    reason="no qlinter with `analyze graph` ($QLINTER or PATH): scripts/gates/qlint_graph.py",
)


# --- reading q text ----------------------------------------------------------


def test_scan_drops_comments_and_collects_strings():
    code, strings = ti.scan('.a.f:{x} / trailing\n/ a whole line\nb:"x / not a comment";c:1\n')
    assert code == [".a.f:{x}", "", 'b:"";c:1']
    assert strings == ["x / not a comment"]


def test_scan_skips_a_block_comment_and_stops_at_a_lone_backslash():
    code, _ = ti.scan('a:1\n/\n.b.f:"in block"\n\\\nc:2\n\\\nd:"after exit"\n')
    assert [c for c in code if c] == ["a:1", "c:2"]


def test_an_indented_slash_is_a_comment_not_a_block():
    # q defines all three names: an indented `/` opens no block (#3192).
    code, _ = ti.scan(".x.a:1\n  /\n.x.b:2\n  \\\n.x.c:3\n")
    assert [c for c in code if c.strip() and c.strip() != "\\"] == [".x.a:1", ".x.b:2", ".x.c:3"]
    # ...and an indented backslash does not close a block a column-0 `/` opened.
    code, _ = ti.scan(".x.a:1\n/\n.x.b:2\n  \\\n.x.c:3\n\\\n.x.d:4\n")
    assert [c for c in code if c] == [".x.a:1", ".x.d:4"]


def test_path_literals_reads_strings_symbols_and_command_strings():
    text = (
        "f:read0 `:tests/run_tests.q\n"
        'system "l src/etl/core/log.q"\n'
        'g:"src/etl/sources/",string x\n'
        'h:"run tests/q/try_acquire.q, then look"\n'
        'k:"src"\n'
        'm:"no path here"\n'
    )
    got = ti.path_literals(text, {"src", "tests", "docs"})
    assert got == {
        "tests/run_tests.q",
        "src/etl/core/log.q",
        "src/etl/sources/",
        "tests/q/try_acquire.q",
        "src",
    }


def test_a_bare_file_name_is_read_beside_the_script_that_names_it():
    """#3542 SC-1: fill.q builds `script_dir,"clock_rules.csv"`, a name with no directory."""
    text = 'f:hsym `$script_dir,"clock_rules.csv"\n'
    assert ti.path_literals(text, {"scripts"}) == set()
    assert ti.path_literals(text, {"scripts"}, "scripts/hdb") == {"scripts/hdb/clock_rules.csv"}
    reached = ti.q_readers(["scripts/hdb/clock_rules.csv"])["scripts/hdb/clock_rules.csv"]
    assert "scripts/hdb/fill.q" in reached


def test_covers_a_file_a_directory_and_a_computed_prefix():
    known = {"src/a.q", "src", "tests/q/test_a.q", "tests/q"}
    assert ti.covers("src", "src/a.q", known)
    assert ti.covers("src/a.q", "src/a.q", known)
    assert ti.covers("tests/q/test_", "tests/q/test_a.q", known)
    assert not ti.covers("src/a", "src/ab.q", known | {"src/a"})
    assert not ti.covers("tests/q/test_a.q", "tests/q/test_a.qx", known)


def test_chunks_cut_a_harness_file_at_each_top_level_definition():
    text = (
        "/ header\n"
        ".qt.support.a:{[x]\n"
        "    x+1}\n"
        "\n"
        "// the doc of b\n"
        ".qt.support.b:{[] .qt.support.a 1}\n"
        'system "l tests/lib/discovery.q";\n'
    )
    got = ti.chunks(text)
    assert [name for name, _ in got] == [".qt.support.a", ".qt.support.b", "line2"]
    assert "x+1" in got[0][1]
    assert got[1][1].startswith("// the doc of b\n")


def test_literal_loads():
    assert ti.literal_loads('\\l src/init.q\n  system "l ./tests/lib/x.q";\n') == [
        "src/init.q",
        "tests/lib/x.q",
    ]


def test_the_harness_and_the_loaders_run_everything():
    for path in (
        "tests/lib/support.q",
        "tests/run_tests.q",
        "src/init.q",
        "src/etl/init.q",
        "src/etl/generated/load_plan.q",
        "scripts/processes/torq_pipeline.q",
        "lib/torq/code/x.q",
    ):
        assert ti.full_suite_reason(path), path
    assert ti.full_suite_reason("src/etl/core/log.q") is None


def test_render():
    sub = ti.Selection(["tests/q/test_a.q", "tests/q/test_b.q"], 3, [])
    assert ti.render(sub, "text") == "tests/q/test_a.q\ntests/q/test_b.q"
    assert ti.render(sub, "args") == "-files test_a.q,test_b.q"
    every = ti.Selection(["tests/q/test_a.q"], 1, ["tests/run_tests.q: the runner"])
    assert ti.render(every, "text") == "ALL\nreason: tests/run_tests.q: the runner"
    assert ti.render(every, "args") == ""
    assert ti.render(ti.Selection([], 3, []), "args") == ""


# --- without a graph: refuse, never guess ------------------------------------


def _fake_qlinter(tmp_path: Path) -> str:
    """A qlinter like 0.14.14: `analyze` is read as a path that does not exist."""
    exe = tmp_path / "qlinter"
    exe.write_text('#!/bin/sh\necho "qlinter: Path does not exist: $1" >&2\nexit 2\n')
    exe.chmod(exe.stat().st_mode | stat.S_IEXEC)
    return str(exe)


def test_a_qlinter_without_the_graph_is_refused_naming_what_is_needed(
    tmp_path, monkeypatch, capsys
):
    monkeypatch.setenv("QLINTER", _fake_qlinter(tmp_path))
    assert not ti.qlint_graph.available()
    with pytest.raises(ti.qlint_graph.GraphUnavailable, match="analyze graph"):
        ti.build(REPO)
    assert ti.main(["src/pricing/forwards.q"]) == 2
    err = capsys.readouterr().err
    assert "has no `qlinter analyze graph`" in err and "0.14.15" in err


def test_a_missing_binary_is_refused(tmp_path, monkeypatch):
    monkeypatch.setenv("QLINTER", str(tmp_path / "nowhere"))
    with pytest.raises(
        ti.qlint_graph.GraphUnavailable, match="neither a file nor a command on PATH"
    ):
        ti.qlint_graph.binary()


# --- a tree, built and walked ------------------------------------------------


def _tree(root: Path, files: dict[str, str]) -> Path:
    for rel, text in files.items():
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        (root / rel).write_text(text)
    return root


_SMALL = {
    "tests/run_tests.q": "\\l tests/lib/support.q\n\\l src/init.q\n",
    "tests/lib/support.q": ".qt.support.h:{[] .qf.a.f 1}\n.qt.support.k:{[] read0 `:data/h.txt}\n",
    "data/h.txt": "x\n",
    "src/init.q": "\\l src/a.q\n\\l src/b.q\n",
    "src/a.q": ".qf.a.f:{x+1}\n",
    "src/b.q": ".qf.b.g:{.qf.a.f x}\n",
    "src/c.q": ".qf.c.h:{x}\n",
    "src/etl/core/reg.q": (
        ".qetl.r.registry:(`symbol$())!()\n"
        ".qetl.r.define:{[name;fn] .qetl.r.registry[name]:fn}\n"
        ".qetl.r.run:{[name;x] .qetl.r.registry[name] x}\n"
    ),
    "src/etl/transforms/d1.q": ".qpipe.d1.f:{x*2}\n.qetl.r.define[`d1;.qpipe.d1.f]\n",
    "src/etl/transforms/d2.q": ".qetl.r.define[`d2;{x}]\n",
    "tests/q/test_a.q": ".qt.qf.a.test_f:{[t] .qf.a.f 1}\n.qt.qf.a.helper:{[] 1}\n",
    "tests/q/test_b.q": ".qt.qf.b.test_g:{[t] .qf.b.g 1}\n",
    "tests/q/test_c.q": ".qt.qf.c.test_h:{[t] .qf.c.h 1}\n",
    "tests/q/test_d.q": ".qt.qf.d.test_reuse:{[t] .qt.qf.a.helper[]}\n",
    "tests/q/test_reg.q": ".qt.qetl.r.test_run:{[t] .qetl.r.run[`d2;1]}\n",
    "tests/q/test_d1.q": ".qt.qpipe.d1.test_it:{[t] .qt.support.k[]; `d1}\n",
    "tests/q/test_text.q": ".qt.text.test_reads:{[t] read0 `:src/c.q}\n",
    "tests/q/test_layout.q": ".qt.layout.test_scans:{[t] .qt.support.k[]}\n",
    "tests/q/test_helper_user.q": ".qt.hu.test_h:{[t] .qt.support.h[]}\n",
    "tests/q/child.q": "\\l src/c.q\nx:get ` sv `.qf.c,`h\n",
    "tests/q/test_child.q": '.qt.child.test_runs:{[t] system "q tests/q/child.q"}\n',
    "data/fixture.csv": "a,b\n",
    "src/reads.q": '.qf.r.load:{("SS";enlist",") 0: `:data/fixture.csv}\n',
    "src/dyn.q": ".qf.dyn.f:{[nm] get ` sv `.qf.c,nm}\n",
    "python/x.py": "print(1)\n",
}


@pytest.fixture(scope="module")
def small(tmp_path_factory):
    root = _tree(tmp_path_factory.mktemp("tree"), _SMALL)
    return ti.build(root)


def _pick(tree, *changed):
    return ti.select(list(changed), tree)


@GRAPH
def test_a_cached_build_is_the_fresh_one_until_a_q_file_changes(tmp_path, monkeypatch):
    """$UQF_TEST_IMPACT_CACHE reuses a tree only while its q files are the same (#3527)."""
    root = _tree(tmp_path / "tree", _SMALL)
    monkeypatch.delenv(ti.CACHE_ENV, raising=False)
    fresh = ti.build(root)
    monkeypatch.setenv(ti.CACHE_ENV, str(tmp_path / "cache"))
    assert ti.build(root) == fresh  # drawn, then stored
    assert len(list((tmp_path / "cache").glob("*.pickle"))) == 1
    assert ti.build(root) == fresh  # read back
    (root / "src/c.q").write_text(".qf.c.h:{.qf.a.f x}\n")
    changed = ti.build(root)
    assert changed != fresh
    monkeypatch.delenv(ti.CACHE_ENV)
    assert changed == ti.build(root)


@GRAPH
def test_a_change_reaches_its_suites_through_every_dependent(small):
    sel = _pick(small, "src/a.q")
    assert not sel.all
    # test_b through src/b.q; test_d through test_a's helper, which it calls
    assert sel.files == [
        "tests/q/test_a.q",
        "tests/q/test_b.q",
        "tests/q/test_d.q",
        "tests/q/test_helper_user.q",
    ]


@GRAPH
def test_a_suite_changed_reaches_the_suites_reusing_its_helpers(small):
    assert _pick(small, "tests/q/test_a.q").files == ["tests/q/test_a.q", "tests/q/test_d.q"]
    assert _pick(small, "tests/q/test_d.q").files == ["tests/q/test_d.q"]


@GRAPH
def test_a_declaration_reaches_the_suites_of_its_shell_and_the_suites_naming_it(small):
    sel = _pick(small, "src/etl/transforms/d1.q")
    assert sel.files == ["tests/q/test_d1.q", "tests/q/test_reg.q"]
    assert small.registries == {".qetl.r.define": "src/etl/core/reg.q"}
    assert small.registered == {
        "src/etl/transforms/d1.q": {"d1"},
        "src/etl/transforms/d2.q": {"d2"},
    }


@GRAPH
def test_a_shell_reached_by_a_declaration_does_not_fan_out_to_its_siblings(small):
    """d1's change runs the shell's suites, not every suite of d2."""
    assert "tests/q/test_d1.q" not in _pick(small, "src/etl/transforms/d2.q").files


@GRAPH
def test_a_suite_reading_a_file_as_text_or_starting_it_as_a_child_is_reached(small):
    assert _pick(small, "src/c.q").files == [
        "tests/q/test_c.q",
        "tests/q/test_child.q",
        "tests/q/test_text.q",
    ]


@GRAPH
def test_a_helper_reaches_only_the_suites_calling_it(small):
    """tests/lib is cut per definition: a src change reached by .qt.support.h
    does not reach test_layout, which calls only .qt.support.k."""
    assert "tests/q/test_layout.q" not in _pick(small, "src/a.q").files


@GRAPH
@pytest.mark.parametrize(
    ("path", "why"),
    [
        ("tests/lib/support.q", "test harness"),
        ("tests/run_tests.q", "the runner"),
        ("src/gone.q", "deleted q file"),
        ("src/dyn.q", "DYNAMIC_REVIEWED does not explain"),
    ],
)
def test_what_the_graph_cannot_judge_runs_everything(small, path, why):
    sel = _pick(small, path)
    assert sel.all and sel.files == small.suites
    assert any(why in r for r in sel.reasons), sel.reasons


@GRAPH
def test_a_file_q_reads_is_walked_from_its_reader(small):
    """data/fixture.csv is named by src/reads.q, which no suite reaches - and
    which is the production file the change reaches."""
    assert _pick(small, "data/fixture.csv") == ti.Selection([], 10, [], ["src/reads.q"])


@GRAPH
def test_a_file_a_harness_helper_reads_reaches_the_suites_calling_it(small):
    """data/h.txt is read by .qt.support.k, which test_d1 and test_layout call."""
    assert _pick(small, "data/h.txt").files == ["tests/q/test_d1.q", "tests/q/test_layout.q"]


@GRAPH
def test_a_change_reaches_the_suites_through_a_harness_helper(small):
    """src/a.q is read by .qt.support.h; a suite calling h is reached."""
    tree = small
    assert "tests/q/test_helper_user.q" in _pick(tree, "src/a.q").files


@GRAPH
def test_a_child_reaching_names_at_run_time_reaches_only_the_suite_starting_it(small):
    assert _pick(small, "tests/q/child.q") == ti.Selection(["tests/q/test_child.q"], 10, [])


@GRAPH
def test_a_path_no_q_reads_runs_nothing(small):
    assert _pick(small, "python/x.py").files == []


# --- the real tree -----------------------------------------------------------


@pytest.fixture(scope="module")
def real():
    return ti.build(REPO)


#: The tests of the real tree share one xdist worker, so `real` - the graph
#: of the whole tree, the slowest thing in this module - is drawn once rather
#: than once on every worker that happens to run one of them (#1879).
REAL = pytest.mark.xdist_group("test-impact-real-tree")


@GRAPH
@REAL
def test_the_registries_the_issue_names_are_found_not_listed(real):
    shells = set(real.registries)
    assert {
        ".qetl.transform.define",
        ".qetl.source.define",
        ".qetl.job.stream.define",
        ".qetl.job.stream.normalizer.define",
        ".qetl.job.bounded.define",
    } <= shells


@GRAPH
@REAL
def test_every_declaration_registers_through_an_entry_point_the_selector_knows(real):
    """The guard on the found list: a top-level call from a declaration into
    src/etl/core/ that is not an entry point is a registry the links miss -
    name its entry point so ENTRY_POINT matches it."""
    assert ti.unregistered_calls(real) == []


@GRAPH
@REAL
def test_every_reviewed_dynamic_file_still_has_a_dynamic_entry(real):
    stale = [f for f in ti.DYNAMIC_REVIEWED if f not in real.dynamic]
    assert stale == [], "remove these from DYNAMIC_REVIEWED: nothing in them is dynamic now"


@GRAPH
@REAL
def test_a_declaration_reaches_its_own_suite_and_the_shell_suite(real):
    sel = _pick(real, "src/etl/transforms/order_quality.q")
    assert not sel.all
    assert {"tests/q/test_order_quality.q", "tests/q/test_transform.q"} <= set(sel.files)


@GRAPH
@REAL
def test_every_module_with_a_namesake_suite_selects_it(real):
    """A module's own suite is the first a change to it must run. The lob
    features register into .qf.mkt.lob_register, outside src/etl/core/, and
    their suites drive them by name: neither selected its suite (#3316)."""
    modules = [
        f for f in sorted(real.files) if f.startswith(("src/", "scripts/")) and f.endswith(".q")
    ]
    stems = Counter(Path(f).stem for f in modules)
    missed = []
    for f in modules:
        suite = f"tests/q/test_{Path(f).stem}.q"
        if suite not in real.files or not real.nodes_of(f):
            continue
        if stems[Path(f).stem] > 1:
            continue  # two compression.q: the suite is the namesake of one only
        sel = _pick(real, f)
        if not sel.all and suite not in sel.files:
            missed.append(f"{f} -> {suite}")
    assert missed == []


@GRAPH
@REAL
def test_a_library_change_selects_a_subset(real):
    sel = _pick(real, "src/pricing/forwards.q")
    assert not sel.all
    assert "tests/q/test_forwards.q" in sel.files
    assert len(sel.files) < len(real.suites) / 4


@GRAPH
@REAL
def test_the_selection_is_what_the_runner_can_load(real):
    """Every selected name is a suite file support.q's suite_files globs."""
    names = {Path(f).name for f in _pick(real, "src/etl/core/transform.q").files}
    on_disk = {p.name for p in (REPO / "tests/q").glob("test_*.q")}
    assert names <= on_disk


@GRAPH
def test_the_cli_prints_the_runner_arguments(capsys):
    assert ti.main(["--format", "args", "src/pricing/forwards.q"]) == 0
    out = capsys.readouterr().out.strip()
    assert out.startswith("-files ") and "test_forwards.q" in out


# --- the q-tests gate: what the hook runs (step 4) ---------------------------


def _git(root: Path, *args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=root, capture_output=True, text=True, check=True
    ).stdout.strip()


@pytest.fixture
def small_repo(tmp_path, monkeypatch):
    """_SMALL as a git repository: (root, the base commit)."""
    monkeypatch.delenv(ti.FULL_ENV, raising=False)
    root = _tree(tmp_path, _SMALL)
    _git(root, "init", "-q", "-b", "master")
    _git(root, "config", "user.email", "t@example.com")
    _git(root, "config", "user.name", "t")
    _git(root, "add", "-A")
    _git(root, "commit", "-q", "-m", "base")
    return root, _git(root, "rev-parse", "HEAD")


def _change(root: Path, rel: str, commit: bool = True) -> None:
    (root / rel).write_text((root / rel).read_text() + "/ changed\n")
    if commit:
        _git(root, "commit", "-q", "-am", f"change {rel}")


@pytest.mark.parametrize(
    ("plan", "line"),
    [
        (ti.Plan(None, "x"), "ALL"),
        (ti.Plan([], "x"), "NONE"),
        (ti.Plan(["test_a.q", "test_b.q"], "x"), "-files test_a.q,test_b.q"),
    ],
)
def test_a_plan_is_one_hook_line(plan, line):
    assert plan.line == line


def test_full_env_runs_the_whole_suite_without_reading_anything(monkeypatch, tmp_path):
    monkeypatch.setenv(ti.FULL_ENV, "1")
    assert ti.plan(root=tmp_path).files is None


def test_no_graph_qlinter_runs_the_whole_suite_and_says_why(small_repo, monkeypatch, tmp_path):
    root, base = small_repo
    _change(root, "src/c.q")
    monkeypatch.setenv("QLINTER", _fake_qlinter(tmp_path))
    plan = ti.plan(base, root)
    assert plan.files is None and plan.line == "ALL"
    assert "the selector cannot run" in plan.why and ".qlinter-version" in plan.why


def test_an_unreadable_base_runs_the_whole_suite(small_repo):
    root, _ = small_repo
    plan = ti.plan("no-such-ref", root)
    assert plan.files is None and "cannot diff against no-such-ref" in plan.why


def test_the_hook_cli_always_prints_a_line(small_repo, monkeypatch, tmp_path, capsys):
    root, _ = small_repo
    monkeypatch.setenv("QLINTER", _fake_qlinter(tmp_path))
    assert ti.main(["--hook", "--root", str(root)]) == 0
    out = capsys.readouterr()
    assert out.out.strip() == "ALL" and "q-tests:" in out.err


@GRAPH
def test_a_change_outside_most_suites_runs_fewer_files(small_repo):
    root, base = small_repo
    _change(root, "src/c.q")
    plan = ti.plan(base, root)
    total = len(list((root / "tests/q").glob("test_*.q")))
    assert plan.files == ["test_c.q", "test_child.q", "test_text.q"]
    assert len(plan.files) < total
    assert plan.line == "-files test_c.q,test_child.q,test_text.q"


@GRAPH
def test_what_is_being_committed_counts_in_a_hook(small_repo):
    """In a commit hook the change is the branch AND the staged commit."""
    root, base = small_repo
    _change(root, "src/c.q")
    _change(root, "src/a.q", commit=False)
    _git(root, "add", "src/a.q")
    hook = ti.plan(base, root).files
    committed = ti.plan_for(ti.changed_paths(base, root), root).files
    assert set(committed) < set(hook) and "test_a.q" in hook


@GRAPH
def test_a_change_the_selector_says_all_for_runs_everything(small_repo):
    root, base = small_repo
    _change(root, "src/init.q")
    plan = ti.plan(base, root)
    assert plan.files is None and plan.line == "ALL"
    assert "the library loader" in plan.why


# --- q-coverage over what the change reaches (#1719) -------------------------

COV_FILES = ["test_a.q", "test_b.q"]
COV_MODULES = ["src/a.q", "src/b.q"]


def test_a_coverage_plan_is_one_hook_line():
    sub = ti.CoveragePlan(COV_FILES, COV_MODULES, "x")
    assert sub.line == "-files test_a.q,test_b.q -modules src/a.q,src/b.q"
    assert sub.args == ["-files", "test_a.q,test_b.q", "-modules", "src/a.q,src/b.q"]
    every = ti.CoveragePlan(None, None, "x")
    assert (every.line, every.args) == ("ALL", [])


def test_coverage_runs_q_tests_suites_and_judges_the_modules_the_change_reaches():
    plan = ti.Plan(COV_FILES, "x", COV_MODULES)
    cov = ti.coverage_for(plan, ["src/a.q"])
    assert cov.files == plan.files and cov.modules == COV_MODULES


@pytest.mark.parametrize(
    ("plan", "changed", "why"),
    [
        (ti.Plan(None, "the selector says ALL: x"), ["src/a.q"], "q-tests runs the whole suite"),
        (ti.Plan([], "x", []), ["src/a.q"], "no suite reaches the change"),
        (ti.Plan(COV_FILES, "x", []), ["tests/q/test_a.q"], "no production .q file"),
        (ti.Plan(COV_FILES, "x", None), ["src/a.q"], "no production .q file"),
        (
            ti.Plan(COV_FILES, "x", COV_MODULES),
            ["src/a.q", "scripts/dev/coverage.q"],
            "instrumenter",
        ),
        (ti.Plan(COV_FILES, "x", COV_MODULES), ["tests/q/run_coverage.q"], "coverage driver"),
        (ti.Plan(COV_FILES, "x", COV_MODULES), ["tests/q/coverage_baseline.txt"], "baseline"),
    ],
)
def test_coverage_runs_the_whole_suite_as_before_when_a_subset_cannot_judge(plan, changed, why):
    cov = ti.coverage_for(plan, changed)
    assert cov.files is None and cov.line == "ALL"
    assert why in cov.why


def test_the_coverage_hook_runs_the_whole_suite_when_told_to(monkeypatch, tmp_path):
    monkeypatch.setenv(ti.FULL_ENV, "1")
    cov = ti.coverage_hook_line(tmp_path)
    assert cov.files is None and cov.why == f"${ti.FULL_ENV}=1"


def test_the_coverage_hook_cli_always_prints_a_line(small_repo, monkeypatch, tmp_path, capsys):
    root, _ = small_repo
    monkeypatch.setenv("QLINTER", _fake_qlinter(tmp_path))
    assert ti.main(["--coverage-hook", "--root", str(root)]) == 0
    out = capsys.readouterr()
    assert out.out.strip() == "ALL" and "q-coverage:" in out.err


@GRAPH
def test_the_modules_a_change_reaches_are_it_and_its_production_dependents(small):
    """src/b.q calls src/a.q; the loader src/init.q loads both and is not one."""
    assert _pick(small, "src/a.q").modules == ["src/a.q", "src/b.q"]
    # src/dyn.q builds `.qf.c` names; qlinter 0.41.0 reads that as reaching src/c.q
    assert _pick(small, "src/c.q").modules == ["src/c.q", "src/dyn.q"]
    # a suite is no module; a child process's file is not loaded here
    assert _pick(small, "tests/q/test_a.q").modules == []
    assert _pick(small, "tests/q/child.q").modules == []


@GRAPH
def test_a_src_change_runs_a_coverage_subset_of_q_tests_suites(small_repo):
    root, base = small_repo
    _change(root, "src/a.q")
    changed = ti.changed_paths(base, root)
    plan = ti.plan(base, root)
    cov = ti.coverage_for(plan, changed, root)
    assert cov.files == plan.files and cov.modules == ["src/a.q", "src/b.q"]
    assert cov.line == f"-files {','.join(plan.files)} -modules src/a.q,src/b.q"


@GRAPH
def test_a_test_only_change_runs_the_whole_coverage_suite(small_repo):
    """A test change can drop coverage in any module, so nothing narrower judges it."""
    root, base = small_repo
    _change(root, "tests/q/test_a.q")
    cov = ti.coverage_for(ti.plan(base, root), ti.changed_paths(base, root), root)
    assert cov.files is None and "no production .q file" in cov.why


# --- the coverage map widens a subset (#1719) --------------------------------

MAP_TEXT = (
    "# header\n"
    "src/a.q\t.a.f\ttest_a.q\n"
    "src/a.q\t.a.g\ttest_c.q,test_d.q\n"
    "src/a.q\t.a.h\ttest_d.q\n"
    "src/b.q\t.b.f\ttest_e.q\n"
    "not a row\n"
)
SUITES = ["test_a.q", "test_b.q", "test_c.q", "test_d.q", "test_e.q"]


def _map_root(tmp_path, text=MAP_TEXT, suites=SUITES):
    (tmp_path / "tests/q").mkdir(parents=True)
    (tmp_path / ti.COVERAGE_MAP).write_text(text)
    for s in suites:
        (tmp_path / "tests/q" / s).write_text("")
    return tmp_path


def test_the_coverage_map_is_read_by_module_then_function(tmp_path):
    cmap = ti.read_coverage_map(_map_root(tmp_path))
    assert cmap == {
        "src/a.q": {".a.f": ["test_a.q"], ".a.g": ["test_c.q", "test_d.q"], ".a.h": ["test_d.q"]},
        "src/b.q": {".b.f": ["test_e.q"]},
    }
    assert ti.read_coverage_map(tmp_path / "nowhere") == {}


def test_a_function_covered_only_outside_the_selection_brings_its_suite_in(tmp_path):
    """q-tests runs test_a.q; .a.g and .a.h are entered only by other files.
    test_d.q enters both, so it alone is added - not test_c.q too."""
    cmap = ti.read_coverage_map(_map_root(tmp_path))
    assert ti.widen(["test_a.q"], ["src/a.q"], cmap, SUITES) == ["test_d.q"]
    # nothing to add when the selection already enters every function
    assert ti.widen(["test_a.q", "test_d.q"], ["src/a.q"], cmap, SUITES) == []
    # only the modules judged: src/b.q's function brings in nothing here
    assert "test_e.q" not in ti.widen(["test_a.q"], ["src/a.q"], cmap, SUITES)


def test_a_stale_map_naming_a_deleted_suite_adds_nothing_for_it(tmp_path):
    cmap = ti.read_coverage_map(_map_root(tmp_path))
    assert ti.widen(["test_a.q"], ["src/a.q"], cmap, ["test_a.q", "test_c.q"]) == ["test_c.q"]


def test_coverage_runs_the_map_s_suites_too_and_records_them(tmp_path):
    root = _map_root(tmp_path)
    plan = ti.Plan(["test_a.q"], "x", ["src/a.q"])
    cov = ti.coverage_for(plan, ["src/a.q"], root)
    assert cov.files == ["test_a.q", "test_d.q"] and cov.added == ["test_d.q"]
    assert "1 q-tests suite files and 1 more" in cov.why
    # without a map, q-tests' suites alone
    (root / ti.COVERAGE_MAP).unlink()
    assert ti.coverage_for(plan, ["src/a.q"], root).files == ["test_a.q"]


def test_all_is_unchanged_by_the_map(tmp_path):
    root = _map_root(tmp_path)
    cov = ti.coverage_for(ti.Plan(None, "the selector says ALL: x"), ["src/a.q"], root)
    assert cov.files is None and cov.line == "ALL" and cov.added == []


# --- declaration directories, from the layering gate (#1794) ----------------


def test_a_new_declaring_directory_is_scanned_without_naming_it_here(tmp_path):
    """The declaring directories are the etl-layering rule's - every src/etl/
    subdirectory but core/ and generated/ - not a list kept here, so a call
    into core from a directory added later is still checked."""
    for d in ("core", "generated", "sources", "rollups"):
        (tmp_path / "src" / "etl" / d).mkdir(parents=True)
    texts = {
        "src/etl/core/x.q": ".qetl.rollup.add:{[x] x}\n",
        "src/etl/rollups/r.q": ".qetl.rollup.add[`r]\n",
        "src/etl/generated/g.q": ".qetl.rollup.add[`g]\n",
    }
    tree = ti.Tree(
        root=tmp_path,
        files=sorted(texts),
        texts=texts,
        runner=set(),
        children=set(),
        nodes={},
        deps={},
        dynamic={},
        literals={},
    )
    assert ti.unregistered_calls(tree) == ["src/etl/rollups/r.q:1: .qetl.rollup.add"]


def _plain_repo(root: Path) -> str:
    """A git repository at `root` with one commit; that commit."""
    _git(root, "init", "-q")
    _git(root, "config", "user.email", "t@t")
    _git(root, "config", "user.name", "t")
    (root / "base.q").write_text("a:1\n")
    _git(root, "add", "-A")
    _git(root, "commit", "-q", "-m", "base")
    return _git(root, "rev-parse", "HEAD")


def test_a_push_selects_for_the_commit_pushed_not_head_or_the_dirty_tree(tmp_path):
    """`git push origin <commit>:<branch>` from a checkout that has moved on
    (#3268): the pushed commit is the change, not HEAD and its edits."""
    base = _plain_repo(tmp_path)
    (tmp_path / "pushed.q").write_text("p:1\n")
    _git(tmp_path, "add", "-A")
    _git(tmp_path, "commit", "-q", "-m", "pushed")
    pushed = _git(tmp_path, "rev-parse", "HEAD")
    (tmp_path / "later.q").write_text("l:1\n")
    _git(tmp_path, "add", "-A")
    _git(tmp_path, "commit", "-q", "-m", "later")
    (tmp_path / "base.q").write_text("a:2\n")
    env = {"PRE_COMMIT_FROM_REF": base, "PRE_COMMIT_TO_REF": pushed}
    assert ti._changed(base, tmp_path, env) == ["pushed.q"]
    assert sorted(ti._changed(base, tmp_path, {})) == ["base.q", "later.q", "pushed.q"]


def test_a_non_ascii_path_is_read_as_its_name(tmp_path):
    base = _plain_repo(tmp_path)
    (tmp_path / "test_é.q").write_text("b:1\n")
    _git(tmp_path, "add", "-A")
    assert ti.uncommitted(tmp_path) == ["test_é.q"]
    _git(tmp_path, "commit", "-q", "-m", "accent")
    assert ti.changed_paths(base, tmp_path) == ["test_é.q"]
    assert "test_é.q" in ti.tracked(tmp_path)


@GRAPH
def test_a_cache_the_script_pickled_is_rebuilt_not_a_crash(tmp_path, monkeypatch):
    """T14: run as a script, the pickle names `__main__.Tree`, which the importer cannot load."""
    root = _tree(tmp_path / "tree", _SMALL)
    monkeypatch.setenv(ti.CACHE_ENV, str(tmp_path / "cache"))
    expect = ti.build(root)
    (cached,) = (tmp_path / "cache").glob("*.pickle")
    cached.write_bytes(cached.read_bytes().replace(b"q_test_impact", b"__main__\0\0\0\0\0\0"))
    assert ti.build(root) == expect


@GRAPH
@REAL
def test_a_file_read_as_the_harness_loads_runs_every_suite(real):
    """T25: support.q reads variables.csv in `env_names:{...}[]`, for every suite that loads it."""
    assert _pick(real, "docs/reference/surfaces/current/variables.csv").all


# --- a child the harness starts, a directory named in prose, the qlinter pin ----

_MINI = {
    "tests/run_tests.q": "\\l tests/lib/support.q\n\\l src/init.q\n",
    "tests/lib/support.q": '.qt.support.run_child:{[] system "q tests/q/hchild.q"}\n',
    "src/init.q": '\\l src/a.q\n.qf.note:"every function in src/ expects its inputs"\n',
    "src/a.q": ".qf.a.f:{x+1}\n",
    "src/gen/schema.json": "{}\n",
    "tests/q/hchild.q": "x:1\n",
    "tests/q/test_h.q": ".qt.h.test_x:{[t] .qt.support.run_child[]}\n",
}


@GRAPH
def test_a_child_the_harness_runs_reaches_the_suites_calling_its_helper(tmp_path):
    tree = ti.build(_tree(tmp_path, _MINI))
    assert _pick(tree, "tests/q/hchild.q").files == ["tests/q/test_h.q"]


@GRAPH
def test_a_directory_named_in_prose_does_not_read_the_files_under_it(tmp_path):
    sel = _pick(ti.build(_tree(tmp_path, _MINI)), "src/gen/schema.json")
    assert sel.reasons == [] and sel.files == []


@GRAPH
def test_the_selector_refuses_a_qlinter_other_than_the_pin(tmp_path, monkeypatch):
    real = ti.qlint_graph.binary()
    fake = tmp_path / "bin" / "qlinter"
    fake.parent.mkdir()
    fake.write_text(
        f'#!/bin/sh\n[ "$1" = --version ] && echo "qlinter 0.0.1" && exit 0\nexec {real} "$@"\n'
    )
    fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("QLINTER", str(fake))
    with pytest.raises(ti.qlint_graph.GraphUnavailable, match="pins"):
        ti.build(_tree(tmp_path / "t", _MINI))
