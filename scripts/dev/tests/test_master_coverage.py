"""scripts/dev/master_coverage.py: the whole-suite coverage run on master (#1719)."""

from __future__ import annotations

import datetime as dt
import importlib.util
import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]


def _load(name: str, rel: str):
    spec = importlib.util.spec_from_file_location(name, REPO / rel)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


mc = _load("master_coverage", "scripts/dev/master_coverage.py")


def _fake_lane(monkeypatch, code: int, failures: str = "", map_text: str | None = "m\n"):
    """The coverage test exiting `code`, having written the outcomes
    and, unless map_text is None, the coverage map."""
    seen = {}

    def fake(argv, cwd, env, check):
        seen["argv"] = argv
        Path(env["UQF_TEST_RESULTS"]).write_text(".qt.a\ttest_one\n")
        Path(env["UQF_TEST_FAILURES"]).write_text(failures + "\n")
        if map_text is not None:
            Path(argv[argv.index("--q-coverage-map") + 1]).write_text(map_text)
        return subprocess.CompletedProcess(argv, code)

    monkeypatch.setattr(mc.subprocess, "run", fake)
    return seen


def test_the_whole_suite_runs_with_no_selection_and_writes_the_map(monkeypatch, tmp_path):
    seen = _fake_lane(monkeypatch, 0)
    code, fresh = mc.run(tmp_path, tmp_path)
    assert code == 0 and fresh.read_text() == "m\n"
    # no -files, no -modules: every function judged, every suite run
    assert seen["argv"][1:] == [
        "-m", "pytest", "-q", "-p", "no:cacheprovider", "-m", "coverage", "--require-q", "kdbx",
        "tests/qrun/test_q_coverage.py", "--q-coverage-map", str(fresh),
    ]  # fmt: skip


def _tree(root: Path, lock: str) -> Path:
    (root / "python" / "uqs" / "src").mkdir(parents=True)
    (root / "uv.lock").write_text(lock)
    return root


def test_the_tree_s_own_sources_come_first_not_the_launcher_s(tmp_path):
    """DEVSCR-14: master's suite ran on the launching worktree's editable uqs."""
    tree, launcher = _tree(tmp_path / "tree", "same"), _tree(tmp_path / "me", "same")
    python, env = mc.interpreter(tree, launcher)
    assert python == [sys.executable]
    assert env["PYTHONPATH"].split(os.pathsep)[0] == str(tree / "python" / "uqs" / "src")


def test_a_tree_locked_differently_gets_its_own_venv(tmp_path):
    tree, launcher = _tree(tmp_path / "tree", "new"), _tree(tmp_path / "me", "old")
    python, env = mc.interpreter(tree, launcher)
    assert python == ["uv", "run", "--frozen", "--project", str(tree), "python"] and env == {}


def test_a_coverage_failure_fails_it(monkeypatch, tmp_path, capsys):
    _fake_lane(monkeypatch, 1)
    assert mc.run(tmp_path, tmp_path)[0] == 1
    assert "q-coverage failed" in capsys.readouterr().err


def test_a_test_that_failed_in_the_run_fails_it(monkeypatch, tmp_path, capsys):
    _fake_lane(monkeypatch, 0, ".qt.a.test_one\tfail\tx")
    assert mc.run(tmp_path, tmp_path)[0] == 1
    assert "q-unit failed" in capsys.readouterr().err


def test_a_run_that_recorded_no_outcome_is_no_verdict(tmp_path):
    assert mc.unit_verdict(tmp_path) == "the q-coverage run recorded no test outcomes"


def test_a_run_that_ran_no_test_is_no_verdict(tmp_path):
    env = mc.outcome_env(tmp_path)
    Path(env[mc.RESULTS_ENV]).write_text("")
    Path(env[mc.FAILURES_ENV]).write_text("\n")
    assert mc.unit_verdict(tmp_path) == "the q-coverage run ran no test"


def test_a_ref_that_is_no_commit_is_refused(monkeypatch, tmp_path, capsys):
    monkeypatch.setattr(mc, "state_dir", lambda root=REPO: tmp_path / "state")
    assert mc.main(["--no-fetch", "--ref", "no-such-ref-1719"]) == 2
    assert "no commit no-such-ref-1719" in capsys.readouterr().err


def test_map_drift_counts_the_rows_either_map_lacks(tmp_path):
    a, b = tmp_path / "a", tmp_path / "b"
    a.write_text("# header\nsrc/a.q\t.a.f\tt.q\nsrc/a.q\t.a.g\tt.q\n")
    b.write_text("# other header\nsrc/a.q\t.a.f\tt.q\nsrc/a.q\t.a.h\tt.q\n")
    assert mc.map_drift(a, b) == 2
    assert mc.map_drift(a, a) == 0


def test_the_status_line_says_when_it_never_ran(monkeypatch, tmp_path):
    monkeypatch.setattr(mc, "state_dir", lambda root=REPO: tmp_path)
    assert "has not run on this machine" in mc.status_line()


def test_the_status_line_reports_the_last_verdict_and_a_stale_map(monkeypatch, tmp_path):
    monkeypatch.setattr(mc, "state_dir", lambda root=REPO: tmp_path)
    now = dt.datetime(2026, 10, 27, 12, tzinfo=dt.UTC)
    last = {"sha": "a" * 40, "verdict": "passed", "finished": "2026-10-27T09:00:00+00:00"}
    (tmp_path / "last.json").write_text(json.dumps(last))
    assert (
        mc.status_line(now=now)
        == f"the whole-suite coverage run on master {'a' * 12} 3h ago: passed"
    )
    (tmp_path / "last.json").write_text(json.dumps({**last, "verdict": "FAILED", "map_drift": 4}))
    line = mc.status_line(now=now)
    assert "FAILED - see" in line and "fix master" in line and "in 4 line(s)" in line


def test_status_prints_the_last_verdict_and_runs_nothing(monkeypatch, tmp_path, capsys):
    monkeypatch.setattr(mc, "state_dir", lambda root=REPO: tmp_path)
    monkeypatch.setattr(mc, "run", lambda *a: (_ for _ in ()).throw(AssertionError("ran")))
    assert mc.main(["--status"]) == 0
    assert "has not run on this machine" in capsys.readouterr().out


def test_if_new_skips_a_tip_already_judged(monkeypatch, tmp_path, capsys):
    monkeypatch.setattr(mc, "state_dir", lambda root=REPO: tmp_path)
    head = mc.git("rev-parse", "HEAD").stdout.strip()
    (tmp_path / "last.json").write_text(json.dumps({"sha": head, "verdict": "passed"}))
    monkeypatch.setattr(mc, "run", lambda *a: (_ for _ in ()).throw(AssertionError("ran")))
    assert mc.main(["--no-fetch", "--ref", head, "--if-new"]) == 0
    assert "already judged: passed" in capsys.readouterr().out


def test_a_run_that_recorded_no_outcome_is_no_verdict_not_a_failure(monkeypatch, tmp_path):
    monkeypatch.setattr(
        mc.subprocess, "run", lambda argv, cwd, env, check: subprocess.CompletedProcess(argv, 1)
    )
    assert mc.run(tmp_path, tmp_path)[0] == 2


def test_if_new_runs_again_a_tip_that_got_no_verdict(monkeypatch, tmp_path, capsys):
    """A run that died before recording any outcome said nothing about master;
    --if-new must not keep it as a failure forever (#3268)."""
    monkeypatch.setattr(mc, "state_dir", lambda root=REPO: tmp_path)
    head = mc.git("rev-parse", "HEAD").stdout.strip()
    (tmp_path / "last.json").write_text(json.dumps({"sha": head, "verdict": mc.NO_VERDICT}))
    real_git = mc.git

    def no_checkout(*args, **kw):
        # Stop at the checkout it would run in: proof it was not skipped,
        # without adding a worktree to this repository.
        if args[0] == "worktree":
            return subprocess.CompletedProcess(args, 1, "", "stopped by the test")
        return real_git(*args, **kw)

    monkeypatch.setattr(mc, "git", no_checkout)
    assert mc.main(["--no-fetch", "--ref", head, "--if-new"]) == 2
    out = capsys.readouterr()
    assert "already judged" not in out.out and "stopped by the test" in out.err
    assert "the next run tries again" in mc.status_line()


# `python3` as a command word: at the start of a line, or after a shell
# separator or `$(` - not inside `uv run python` or a comment's prose.
_BARE_PYTHON = re.compile(r"(?:^|[\s;&|(])python3?(?=\s)")


def test_ship_runs_coverage_on_the_project_interpreter():
    """master_coverage.py is 3.14 code (`except A, B:`); a python3 from PATH may
    be 3.13, so the post-merge coverage run died (#2540)."""
    code = [
        re.sub(r"uv run (?:--project \S+ )?python", "uv-run-python", line.split("#", 1)[0])
        for line in (REPO / "scripts/dev/ship.sh").read_text().splitlines()
        if not line.lstrip().startswith("#")
    ]
    assert [line for line in code if _BARE_PYTHON.search(line)] == []
    assert mc.RUN_HINT.startswith("uv run python ")


def test_ship_resolves_the_worktree_once_and_says_when_coverage_cannot_start():
    """A relative worktree argument was joined onto itself after ship.sh had cd'd
    into it, so the post-merge run looked for <wt>/<wt>/scripts/dev/... and never
    started - for a month, with only a line in a log nobody reads (#3037)."""
    lines = (REPO / "scripts/dev/ship.sh").read_text().splitlines()
    cd_at = next(i for i, line in enumerate(lines) if line.startswith('cd "$wt"'))
    after = [
        line for line in lines[cd_at + 1 :] if line.strip() and not line.lstrip().startswith("#")
    ]
    assert after[0] == "wt=$(pwd -P)", "the worktree is made absolute right after the cd"
    body = "\n".join(lines)
    assert '[ -f "$wt/scripts/dev/master_coverage.py" ] ||' in body, (
        "a run that cannot start is refused, not launched"
    )
    assert "master_coverage || exit 2" in body, "and the merge reports it with a non-zero exit"
