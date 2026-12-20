"""scripts/dev/python_tests_hook.py: which Python tests a commit runs (#1879).

Never the whole suite by default: testmon for staged Python, the reach record
for everything else, the union of the two - and the whole suite only when
that cannot be decided, or full mode (UQF_HOOKS_FULL=1) asks for it.
"""

from __future__ import annotations

import importlib.util
import json
import os
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

import pytest

_SPEC = importlib.util.spec_from_file_location(
    "python_tests_hook", Path(__file__).resolve().parents[1] / "python_tests_hook.py"
)
assert _SPEC and _SPEC.loader
hook = importlib.util.module_from_spec(_SPEC)
sys.modules["python_tests_hook"] = hook
_SPEC.loader.exec_module(hook)

KNOWN = {"python/uqs/src/uqs/paths.py", "python/uqs/tests/test_paths.py"}

#: What three tests did: one read a document, one started q, one ran a gate.
RECORD = {
    "version": 1,
    "owners": {
        "t.py::reads": {"reads": ["docs/guides/x.md"]},
        "fixture:t.py::q": {"starts": ["q"]},
        "t.py::gate": {"starts": ["python"], "scripts": ["scripts/gates/check_x.py"]},
        "t.py::lists": {"lists": ["src/etl"]},
    },
    "tests": {
        "t.py::reads": ["t.py::reads", "module:t.py"],
        "t.py::starts_q": ["t.py::starts_q", "module:t.py", "fixture:t.py::q"],
        "t.py::gate": ["t.py::gate", "module:t.py"],
        "t.py::lists": ["t.py::lists", "module:t.py"],
        "t.py::pure": ["t.py::pure", "module:t.py"],
    },
}


def _no_q_readers(paths):
    return {p: [] for p in paths}


def decide(
    changes, *, full_mode=False, known=KNOWN, record=RECORD, q_readers=_no_q_readers, wide=False
):
    return hook.decide(
        changes, full_mode=full_mode, known=known, record=record, q_readers=q_readers, wide=wide
    )


def test_python_testmon_has_seen_runs_testmon_alone():
    d = decide([("M", "python/uqs/src/uqs/paths.py")])
    assert (d.mode, d.full, d.testmon, d.tests) == ("picked", False, True, {})


def test_a_new_test_module_is_left_to_testmon():
    """testmon runs a test it has no record of, so a new one needs no full run."""
    d = decide([("A", "python/uqs/tests/test_brand_new.py")])
    assert d.testmon and not d.full and not d.tests


def test_wide_a_document_runs_only_the_tests_that_read_it_or_start_a_python_child():
    d = decide([("M", "docs/guides/x.md")], wide=True)
    assert not d.full and not d.testmon
    assert set(d.tests) == {"t.py::reads", "t.py::gate"}
    assert "reads docs/guides/x.md" in d.tests["t.py::reads"]


def test_wide_a_q_file_runs_the_tests_starting_a_q_through_a_fixture():
    d = decide([("M", "src/etl/core/status.q")], wide=True)
    assert set(d.tests) == {"t.py::starts_q", "t.py::gate"}
    assert "starts a q" in d.tests["t.py::starts_q"]


def test_wide_a_data_file_q_names_reaches_the_q_starters_and_one_it_does_not_does_not():
    named = decide(
        [("M", "scripts/torqconfig/x.csv")],
        q_readers=lambda ps: {p: ["src/x.q"] for p in ps},
        wide=True,
    )
    assert "t.py::starts_q" in named.tests
    assert "t.py::starts_q" not in decide([("M", "scripts/torqconfig/x.csv")], wide=True).tests


def test_a_file_added_under_a_listed_directory_reaches_the_lister_and_a_change_does_not():
    assert "t.py::lists" in decide([("A", "src/etl/new.txt")]).tests
    assert "t.py::lists" not in decide([("M", "src/etl/old.txt")]).tests


def test_wide_a_python_file_testmon_has_not_seen_runs_the_python_child_starters():
    d = decide([("M", "scripts/gates/other.py")], wide=True)
    assert d.testmon
    assert set(d.tests) == {"t.py::gate"}


def test_python_and_other_files_run_the_union():
    d = decide([("M", "python/uqs/src/uqs/paths.py"), ("M", "docs/guides/x.md")], wide=True)
    assert d.testmon and set(d.tests) == {"t.py::reads", "t.py::gate"}


def test_a_change_no_test_reaches_runs_nothing():
    record = {**RECORD, "tests": {"t.py::reads": ["t.py::reads"]}}
    d = decide([("M", "docs/guides/other.md")], record=record)
    assert d.mode == "none" and not d.full


@pytest.mark.parametrize(
    ("changes", "why"),
    [
        ([("M", "python/conftest.py")], "conftest"),
        ([("M", "pyproject.toml")], "pyproject.toml"),
        ([("M", "uv.lock")], "uv.lock"),
        ([("M", "scripts/dev/python_test_reach.py")], "recorder"),
        ([], "nothing staged"),
    ],
)
def test_what_shapes_every_test_runs_the_whole_suite(changes, why):
    d = decide(changes)
    assert d.full and d.mode == "full"
    assert why in d.why


def test_wide_without_records_the_whole_suite_runs_and_says_which():
    paths = [("M", "python/uqs/src/uqs/paths.py")]
    assert "testmon record" in decide(paths, known=None, wide=True).why
    assert decide([("M", "docs/x.md")], record=None, wide=True).full
    assert ".testreach.json" in decide([("M", "docs/x.md")], record=None, wide=True).why


def test_full_mode_runs_the_whole_suite_whatever_is_staged():
    """UQF_HOOKS_FULL=1: the switch back to the old behaviour."""
    d = decide([("M", "python/uqs/src/uqs/paths.py")], full_mode=True)
    assert d.full and "UQF_HOOKS_FULL=1" in d.why


def test_full_mode_is_read_from_the_environment(monkeypatch):
    monkeypatch.setenv(hook.hooks_full.ENV, "1")
    assert hook.hooks_full.full()
    monkeypatch.setenv(hook.hooks_full.ENV, "0")
    assert not hook.hooks_full.full()


def test_the_whole_suite_records_into_both_records_and_a_pick_runs_only_its_tests(tmp_path):
    ids = tmp_path / "ids.txt"
    full = hook.commands(hook.Decision("x", full=True), ids, tmp_path / "r.json")
    assert len(full) == 1 and "--testmon" in full[0] and "--record-reach" in full[0]
    assert "--testmon-forceselect" not in full[0] and "--select-tests" not in full[0]
    picked = hook.Decision(
        "x", testmon=True, tests={"scripts/dev/tests/test_python_tests_hook.py::t": "w"}
    )
    testmon, chosen = hook.commands(picked, ids, tmp_path / "r.json")
    assert "--testmon-forceselect" in testmon
    assert chosen[chosen.index("--select-tests") + 1] == str(ids)
    assert chosen[-1] == "scripts/dev/tests/test_python_tests_hook.py"
    for cmd in (*full, testmon, chosen):
        assert cmd[cmd.index("-m") + 1] == "not q_backend and not judges_reach_record"


def test_the_record_s_judges_run_alone_after_the_tests_with_the_same_selection(tmp_path):
    """#2273: a judge of the reach record never runs beside the tests that
    rewrite it; the second pass runs only judges, over the same selection,
    recording into the record itself."""
    ids, record = tmp_path / "ids.txt", tmp_path / ".testreach.json"
    picked = hook.Decision(
        "x", testmon=True, tests={"scripts/dev/tests/test_python_tests_hook.py::t": "w"}
    )
    for decision in (hook.Decision("x", full=True), picked):
        first = hook.commands(decision, ids, tmp_path / "r.json")
        judges = hook.commands(decision, ids, record, judges=True)
        assert len(judges) == len(first)
        for a, b in zip(first, judges, strict=True):
            assert b[b.index("-m") + 1] == "judges_reach_record and not q_backend"
            assert b[b.index("--record-reach") + 1] == str(record)
            assert "-n" not in b and "-n" in a
            assert _after_testmon(a) == _after_testmon(b)
    assert hook.commands(hook.Decision("x"), ids, record, judges=True) == []


def _after_testmon(cmd: list[str]) -> list[str]:
    """What a run selects with: its words from --testmon on, but the record."""
    record = cmd[cmd.index("--record-reach") + 1]
    return [w for w in cmd[cmd.index("--testmon") :] if w != record]


_CONFTEST = """
import importlib.util, sys
from pathlib import Path

spec = importlib.util.spec_from_file_location("python_test_reach", {python_test_reach!r})
reach = importlib.util.module_from_spec(spec)
sys.modules["python_test_reach"] = reach
spec.loader.exec_module(reach)
reach.REPO = Path(__file__).resolve().parent


def pytest_addoption(parser):
    for flag in ("--testmon", "--testmon-forceselect"):
        parser.addoption(flag, action="store_true")
    parser.addoption("--record-reach")
    parser.addoption("--select-tests")


def pytest_configure(config):
    config.addinivalue_line("markers", "judges_reach_record: judges the record")
    config.addinivalue_line("markers", "q_backend: a q script")
    path = config.getoption("--record-reach")
    if path:
        recorder = reach.Recorder(Path(path).resolve())
        reach.install(recorder)
        config.pluginmanager.register(recorder, "test-reach")


def pytest_collection_modifyitems(config, items):
    path = config.getoption("--select-tests")
    if path:
        wanted = {l.strip() for l in Path(path).read_text().splitlines() if l.strip()}
        items[:] = [i for i in items if i.nodeid in wanted]
"""

#: A scan reads every web/*.ts; the judge - CI's rule in miniature - fails
#: when a test reads some web/*.ts files but not all, as a scan judged by a
#: record from before a file was added does.
_TESTS = """
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent


def test_scan():
    for path in sorted((ROOT / "web").glob("*.ts")):
        path.read_text()


@pytest.mark.judges_reach_record
def test_judge():
    if not (ROOT / ".testreach.json").is_file():
        pytest.skip("no record yet, as the real judge skips")
    record = json.loads((ROOT / ".testreach.json").read_text())
    web = {f"web/{p.name}" for p in (ROOT / "web").glob("*.ts")}
    for test, keys in record["tests"].items():
        reads = set()
        for key in keys:
            reads.update(record["owners"].get(key, {}).get("reads", []))
        assert reads & web in (set(), web), f"{test} reads {sorted(reads & web)} of {sorted(web)}"
"""


def test_a_push_adding_a_file_a_scan_reads_passes_the_first_time(tmp_path, monkeypatch):
    """#2273, end to end: a record from before a web/ file was added, and one
    run of what the hook selects for the push adding it, passes - where the
    judge run beside the scan, as it was, failed against the stale record."""
    project = tmp_path / "project"
    (project / "web").mkdir(parents=True)
    (project / "conftest.py").write_text(
        _CONFTEST.replace("{python_test_reach!r}", repr(str(hook.HERE / "python_test_reach.py")))
    )
    (project / "test_web.py").write_text(_TESTS)
    for name in ("a.ts", "b.ts"):
        (project / "web" / name).write_text("export {};\n")
    record = project / ".testreach.json"
    for key in [k for k in os.environ if k.startswith("PYTEST_")]:
        monkeypatch.delenv(key)
    monkeypatch.setattr(hook, "REPO", project)
    monkeypatch.setattr(hook, "REACH_DATA", record)
    monkeypatch.setattr(hook, "SPREAD", [])
    monkeypatch.setattr(
        hook, "PYTEST",
        [sys.executable, "-m", "pytest", "-q", f"--rootdir={project}", "-p", "no:cacheprovider",
         "-p", "no:pytest-testmon", "-p", "no:xdist"],
    )  # fmt: skip

    assert hook.run(hook.Decision("first record", full=True)) == 0
    (project / "web" / "c.ts").write_text("export {};\n")
    stale = record.read_text()
    assert "web/c.ts" not in stale

    beside = subprocess.run(
        [*hook.PYTEST, "--record-reach", str(record), "test_web.py"],
        cwd=project, capture_output=True, text=True,
    )  # fmt: skip
    assert beside.returncode == 1 and "test_judge" in beside.stdout, beside.stdout
    record.write_text(stale)

    push = hook.decide(
        [("A", "web/c.ts")],
        full_mode=False,
        known=set(),
        record=json.loads(stale),
        q_readers=_no_q_readers,
    )
    assert set(push.tests) == {"test_web.py::test_scan", "test_web.py::test_judge"}
    assert hook.run(push) == 0
    assert "web/c.ts" in record.read_text()


def test_a_scan_the_push_does_not_reach_is_rerun_before_the_judge(tmp_path, monkeypatch):
    """#2276: web/c.ts came from master, not from this push, so nothing the
    push reaches rereads web/ - the scan's record still predates c.ts. The
    hook reruns that scan before it runs the judge, which passes."""
    project = tmp_path / "project"
    (project / "web").mkdir(parents=True)
    (project / "conftest.py").write_text(
        _CONFTEST.replace("{python_test_reach!r}", repr(str(hook.HERE / "python_test_reach.py")))
    )
    (project / "test_web.py").write_text(_TESTS)
    for name in ("a.ts", "b.ts"):
        (project / "web" / name).write_text("export {};\n")
    record = project / ".testreach.json"
    for key in [k for k in os.environ if k.startswith("PYTEST_")]:
        monkeypatch.delenv(key)
    monkeypatch.setattr(hook, "REPO", project)
    monkeypatch.setattr(hook, "REACH_DATA", record)
    monkeypatch.setattr(hook, "SPREAD", [])
    monkeypatch.setattr(
        hook, "PYTEST",
        [sys.executable, "-m", "pytest", "-q", f"--rootdir={project}", "-p", "no:cacheprovider",
         "-p", "no:pytest-testmon", "-p", "no:xdist"],
    )  # fmt: skip

    assert hook.run(hook.Decision("first record", full=True)) == 0
    (project / "web" / "c.ts").write_text("export {};\n")
    assert hook._stale_scans() == {"test_web.py::test_scan"}
    assert hook.run(hook.Decision("only the judge", tests={"test_web.py::test_judge": "x"})) == 0
    assert "web/c.ts" in record.read_text()
    assert hook._stale_scans() == set()


def test_the_records_seed_a_new_worktree_and_are_written_back(tmp_path):
    shared, local = tmp_path / "shared", tmp_path / "wt"
    shared.mkdir()
    local.mkdir()
    (shared / ".testmondata").write_text("seed")
    records = (local / ".testmondata", local / ".testreach.json")
    assert hook.seed(records, shared) == [".testmondata"]
    assert (local / ".testmondata").read_text() == "seed"
    (local / ".testreach.json").write_text("{}")
    hook.publish(records, shared)
    assert (shared / ".testreach.json").read_text() == "{}"
    assert hook.seed(records, shared) == [], "a worktree's own record is never overwritten"


def test_staged_changes_are_read_with_their_status(tmp_path, monkeypatch):
    import subprocess

    def git(*a):
        subprocess.run(["git", *a], cwd=tmp_path, check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "t@example.com")
    git("config", "user.name", "t")
    (tmp_path / "old.md").write_text("x\n")
    git("add", "-A")
    git("commit", "-q", "-m", "base")
    git("mv", "old.md", "new.md")
    (tmp_path / "a.q").write_text("a:1\n")
    git("add", "-A")
    monkeypatch.setattr(hook, "REPO", tmp_path)
    # Run by the pre-push hook itself, the suite inherits a pushed range.
    monkeypatch.delenv("PRE_COMMIT_FROM_REF", raising=False)
    monkeypatch.delenv("PRE_COMMIT_TO_REF", raising=False)
    assert sorted(hook.staged_changes()) == [("A", "a.q"), ("A", "new.md"), ("D", "old.md")]


def test_a_push_reads_the_pushed_range_not_the_index(tmp_path, monkeypatch):
    """At `git push` (#1965) pre-commit names the range being pushed; what is
    staged then is unrelated to what is pushed."""
    import subprocess

    def git(*a):
        return subprocess.run(
            ["git", *a], cwd=tmp_path, check=True, capture_output=True, text=True
        ).stdout.strip()

    git("init", "-q")
    git("config", "user.email", "t@example.com")
    git("config", "user.name", "t")
    (tmp_path / "old.md").write_text("x\n")
    git("add", "-A")
    git("commit", "-q", "-m", "base")
    start = git("rev-parse", "HEAD")
    (tmp_path / "pushed.q").write_text("a:1\n")
    git("add", "-A")
    git("commit", "-q", "-m", "pushed")
    end = git("rev-parse", "HEAD")
    (tmp_path / "staged.md").write_text("y\n")
    git("add", "-A")
    monkeypatch.setattr(hook, "REPO", tmp_path)
    env = {"PRE_COMMIT_FROM_REF": start, "PRE_COMMIT_TO_REF": end}
    assert hook.staged_changes(env) == [("A", "pushed.q")]


def test_the_record_is_read_from_testmons_own_table(tmp_path):
    data = tmp_path / ".testmondata"
    with sqlite3.connect(data) as db:
        db.execute("CREATE TABLE file_fp (id INTEGER PRIMARY KEY, filename TEXT)")
        db.executemany("INSERT INTO file_fp (filename) VALUES (?)", [(f,) for f in KNOWN])
    assert hook.testmon_files(data) == KNOWN
    assert hook.testmon_files(tmp_path / "absent") is None


def test_a_wal_record_at_rest_is_still_read(tmp_path):
    """testmon writes WAL; with its -shm gone a read-only open cannot start,
    and that must not read as "no record", which selects no tests (#3268)."""
    data = tmp_path / ".testmondata"
    db = sqlite3.connect(data)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("CREATE TABLE file_fp (id INTEGER PRIMARY KEY, filename TEXT)")
    db.executemany("INSERT INTO file_fp (filename) VALUES (?)", [(f,) for f in KNOWN])
    db.commit()
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    db.close()
    for side in ("-wal", "-shm"):
        data.with_name(data.name + side).unlink(missing_ok=True)
    # Some SQLite builds refuse a read-only open with no -shm outright; every
    # build does when it cannot create one, which a read-only directory forces.
    tmp_path.chmod(0o555)
    try:
        assert hook.testmon_files(data) == KNOWN
    finally:
        tmp_path.chmod(0o755)


def test_an_unreadable_record_says_so(tmp_path, capsys):
    data = tmp_path / ".testmondata"
    data.write_text("not a database")
    assert hook.testmon_files(data) is None
    assert "cannot read" in capsys.readouterr().err


# ------------------------------------------- a light push: by name only (#3018)


def test_a_push_runs_only_the_tests_that_touch_a_file_by_name():
    """The fan-out to every test starting a q or a child is CI's."""
    assert set(decide([("M", "docs/guides/x.md")]).tests) == {"t.py::reads"}
    assert decide([("M", "src/etl/core/status.q")]).mode == "none"
    assert "t.py::lists" in decide([("A", "src/etl/new.q")]).tests
    git = json.loads(json.dumps(RECORD))
    git["owners"]["t.py::lists"] = {"lists": ["."]}
    assert "t.py::lists" not in decide([("A", "src/etl/new.q")], record=git).tests
    assert "t.py::lists" in decide([("A", "src/etl/new.q")], record=git, wide=True).tests


def test_a_python_file_testmon_has_not_seen_runs_only_testmon_on_a_push():
    d = decide([("M", "scripts/gates/check_x.py")])
    assert d.testmon and set(d.tests) == {"t.py::gate"}, "it ran that script by name"
    assert decide([("M", "scripts/gates/other.py")]).tests == {}


def test_without_records_a_push_runs_the_test_files_it_changes():
    d = decide(
        [("M", "python/uqs/src/uqs/paths.py"), ("A", "python/uqs/tests/test_new.py")],
        known=None,
    )
    assert not d.full and d.modules == ["python/uqs/tests/test_new.py"]
    assert "testmon record" in d.why and "CI runs the rest" in d.why
    assert decide([("M", "docs/x.md")], record=None).mode == "none"


def test_records_absent_runs_only_those_modules_recording_nothing(tmp_path):
    d = hook.Decision("x", modules=["scripts/dev/tests/test_python_tests_hook.py"])
    (run,) = hook.commands(d, tmp_path / "ids", tmp_path / "reach")
    assert run[-1] == "scripts/dev/tests/test_python_tests_hook.py"
    assert "--testmon" not in run and "--record-reach" not in run
    assert hook.commands(d, tmp_path / "ids", tmp_path / "reach", judges=True) == []


def test_a_q_suite_is_never_handed_to_pytest():
    """#3316: with no record yet, a push changing tests/q/test_*.q ran
    `pytest tests/q/test_seed.q`, which exits 4 ("not found")."""
    d = decide([("M", "tests/q/test_seed.q"), ("A", "python/uqs/tests/test_new.py")], record=None)
    assert d.modules == ["python/uqs/tests/test_new.py"]
    assert decide([("M", "tests/q/test_seed.q")], record=None).modules == []
    assert not hook._is_test_module("tests/q/test_seed.q")
    assert hook._is_test_module("scripts/dev/tests/test_python_tests_hook.py")


def _root_conftest():
    spec = importlib.util.spec_from_file_location(
        "uqf_root_conftest", Path(__file__).resolve().parents[3] / "conftest.py"
    )
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_select_tests_reads_one_id_per_line_spaces_and_all(tmp_path):
    """#3316: the ids file was read with .split(), so an id with a space -
    2174 of the tree's - matched nothing and its test never ran."""
    spaced = "t.py::test_refuses[argv0---skip-x needs --reason]"
    ids = tmp_path / "ids.txt"
    ids.write_text(f"{spaced}\nt.py::test_plain\n")

    class Item:
        def __init__(self, nodeid):
            self.nodeid, self.keywords = nodeid, {}

    dropped = []

    class Hook:
        @staticmethod
        def pytest_deselected(items):
            dropped.extend(items)

    class Config:
        hook = Hook

        @staticmethod
        def getoption(name):
            return str(ids) if name == "--select-tests" else None

    items = [Item(spaced), Item("t.py::test_plain"), Item("t.py::test_other")]
    _root_conftest()._keep_selected(Config, items)
    assert [i.nodeid for i in items] == [spaced, "t.py::test_plain"]
    assert [i.nodeid for i in dropped] == ["t.py::test_other"]


def test_a_selection_that_runs_nowhere_fails_the_push(tmp_path, monkeypatch, capfd):
    """#3316: "nothing selected" (exit 5) passes one run, but the record's
    whole selection running nowhere - a misread id, a stale record - failed
    nothing and reported green."""
    project = tmp_path / "project"
    (project / "web").mkdir(parents=True)
    (project / "conftest.py").write_text(
        _CONFTEST.replace("{python_test_reach!r}", repr(str(hook.HERE / "python_test_reach.py")))
    )
    (project / "test_web.py").write_text(_TESTS)
    (project / "test_spaced.py").write_text(
        "import pytest\n\n@pytest.mark.parametrize('m', ['needs a reason'])\n"
        "def test_says(m):\n    assert m\n"
    )
    for key in [k for k in os.environ if k.startswith("PYTEST_")]:
        monkeypatch.delenv(key)
    monkeypatch.setattr(hook, "REPO", project)
    monkeypatch.setattr(hook, "REACH_DATA", project / ".testreach.json")
    monkeypatch.setattr(hook, "SPREAD", [])
    monkeypatch.setattr(
        hook, "PYTEST",
        [sys.executable, "-m", "pytest", "-q", f"--rootdir={project}", "-p", "no:cacheprovider",
         "-p", "no:pytest-testmon", "-p", "no:xdist"],
    )  # fmt: skip

    spaced = "test_spaced.py::test_says[needs a reason]"
    assert hook.run(hook.Decision("spaced", tests={spaced: "x"})) == 0
    assert "1 passed" in capfd.readouterr().out
    assert hook.run(hook.Decision("judge only", tests={"test_web.py::test_judge": "x"})) == 0
    capfd.readouterr()
    gone = hook.Decision("stale", tests={"test_spaced.py::test_renamed": "x"})
    assert hook.run(gone) == 1
    assert "none of them was collected" in capfd.readouterr().err


# ------------------------------------------------ records per worktree (#3018)


def _worktree_pair(tmp_path):
    """A main checkout with one linked worktree: (main, worktree, git)."""

    def sh(*a, cwd):
        subprocess.run(["git", *a], cwd=cwd, check=True, capture_output=True)

    main = tmp_path / "main"
    main.mkdir()
    sh("init", "-q", "-b", "master", cwd=main)
    sh("-c", "user.email=t@e", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "x",
       cwd=main)  # fmt: skip
    sh("worktree", "add", "-q", str(tmp_path / "wt"), cwd=main)
    return main, tmp_path / "wt", sh


def test_a_worktree_made_again_at_the_same_path_does_not_inherit_records(tmp_path):
    """#3268: the key was the path alone, so a new worktree where a removed one
    stood restored that one's records, from a branch it has not got."""
    main, wt, sh = _worktree_pair(tmp_path)
    before = hook.worktree_key(wt)
    sh("worktree", "remove", str(wt), cwd=main)
    sh("worktree", "add", "-q", str(wt), cwd=main)
    assert hook.worktree_key(wt) != before


def test_the_records_of_a_removed_worktree_are_pruned(tmp_path):
    main, wt, sh = _worktree_pair(tmp_path)
    shared_root = tmp_path / "shared"
    mine, gone, legacy = shared_root / "mine", shared_root / "gone", shared_root / "legacy"
    for d, root in ((mine, main), (gone, wt)):
        hook.publish([], d, root=root)
    legacy.mkdir()
    sh("worktree", "remove", str(wt), cwd=main)
    later = time.time() + 2 * hook.PRUNE_GRACE
    assert hook.prune(shared_root, now=time.time()) == [], "nothing younger than the grace"
    assert hook.prune(shared_root, now=later) == ["gone", "legacy"]
    assert sorted(p.name for p in shared_root.iterdir()) == ["mine"]
    other = shared_root / "other"
    hook.publish([], other, root=tmp_path / "nowhere")
    assert hook.prune(shared_root, keep=other, now=later) == [], "the caller's own is kept"


def test_each_worktree_keeps_its_records_under_its_own_key(tmp_path):
    sh = lambda *a, cwd: subprocess.run(["git", *a], cwd=cwd, check=True, capture_output=True)  # noqa: E731
    main = tmp_path / "main"
    main.mkdir()
    sh("init", "-q", "-b", "master", cwd=main)
    sh(
        "-c",
        "user.email=t@e",
        "-c",
        "user.name=t",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "x",
        cwd=main,
    )
    sh("worktree", "add", "-q", str(tmp_path / "wt"), cwd=main)
    one, two = hook.shared_dir(main), hook.shared_dir(tmp_path / "wt")
    assert one and two and one != two and one.parent == two.parent
    assert one.parent.name == hook.SHARED
    assert two.name == hook.worktree_key(tmp_path / "wt")
    one.mkdir(parents=True)
    (one / ".testmondata").write_text("main's")
    local = tmp_path / "wt" / ".testmondata"
    assert hook.seed([local], two) == [] and not local.exists(), "never another worktree's"


def test_a_missing_testmon_record_does_not_drop_what_the_reach_record_picks():
    """T13: a .py and a doc staged with no testmon data ran only the changed test files."""
    d = decide([("M", "python/uqs/src/uqs/paths.py"), ("M", "docs/guides/x.md")], known=None)
    assert not d.full and not d.testmon
    assert "t.py::reads" in d.tests


def test_a_missing_reach_record_does_not_drop_what_testmon_picks():
    """hunt1220 devtools #5: a doc added to a push changing a source module, with no reach
    record, ran nothing - testmon's selection for the .py was dropped with the doc's."""
    paths = [("M", "python/uqs/src/uqs/paths.py")]
    assert decide(paths, record=None).testmon
    d = decide([*paths, ("M", "docs/guides/x.md")], record=None)
    assert not d.full and d.testmon and d.mode == "picked"
    assert "CI runs the rest" in d.why


def test_without_a_reach_record_no_run_writes_one(tmp_path):
    """Review of hunt1220 devtools #5: testmon's run with no reach record must not create a
    partial .testreach.json that a later push would trust as complete."""
    for changes in ([("M", "python/uqs/src/uqs/paths.py")],
                    [("M", "python/uqs/src/uqs/paths.py"), ("M", "docs/guides/x.md")]):  # fmt: skip
        d = decide(changes, record=None)
        assert d.testmon and not d.record_reach
        runs = hook.commands(d, tmp_path / "ids", tmp_path / "reach.json")
        assert runs and not any("--record-reach" in r for r in runs)
        assert hook.commands(d, tmp_path / "ids", tmp_path / "reach.json", judges=True) == []
    assert decide([("M", "python/uqs/src/uqs/paths.py")]).record_reach, "a record is added to"
