"""scripts/dev/hook_reach.py: a hook scoped by `files:` still runs for a removal (D02)."""

from __future__ import annotations

import importlib.util
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
_SPEC = importlib.util.spec_from_file_location("hook_reach", REPO / "scripts/dev/hook_reach.py")
assert _SPEC and _SPEC.loader
hr = importlib.util.module_from_spec(_SPEC)
sys.modules["hook_reach"] = hr
_SPEC.loader.exec_module(hr)


def _git(root: Path, *args: str) -> None:
    subprocess.run(["git", *args], cwd=root, check=True, capture_output=True)


def test_a_deleted_path_reaches_the_hook_pre_commit_would_skip(tmp_path):
    _git(tmp_path, "init", "-q")
    _git(tmp_path, "config", "user.email", "t@t")
    _git(tmp_path, "config", "user.name", "t")
    (tmp_path / "m.q").write_text("a:1\n")
    (tmp_path / "n.md").write_text("x\n")
    _git(tmp_path, "add", ".")
    _git(tmp_path, "commit", "-qm", "c")
    _git(tmp_path, "rm", "-q", "m.q")
    paths = hr.changed("commit", {}, root=tmp_path)
    assert paths == ["m.q"]
    assert hr.reached(paths, r"\.q$")
    assert not hr.reached(paths, r"\.py$")


def test_an_empty_change_reaches_every_hook_as_all_files_does():
    assert hr.reached([], r"\.q$")


def test_the_scope_is_the_hooks_own_files_regex():
    assert hr.hook_files("q-tests").startswith("\\.q(nb)?$|")
    assert hr.hook_files("module-deps").startswith("\\.q$|")


def test_a_command_runs_when_reached_and_not_when_not(tmp_path, monkeypatch, capsys):
    monkeypatch.delenv("UQF_HOOKS_FULL", raising=False)
    monkeypatch.delenv("UQF_Q_TESTS_FULL", raising=False)
    monkeypatch.setattr(hr, "changed", lambda stage, *a, **k: ["docs/a.md"])
    cmd = [sys.executable, "-c", "raise SystemExit(7)"]
    assert hr.main(["--stage", "push", "module-deps", "--", *cmd]) == 0
    assert "not run" in capsys.readouterr().out
    monkeypatch.setattr(hr, "changed", lambda stage, *a, **k: ["src/x.q"])
    assert hr.main(["--stage", "push", "module-deps", "--", *cmd]) == 7
    monkeypatch.setattr(hr, "changed", lambda stage, *a, **k: ["docs/a.md"])
    monkeypatch.setenv("UQF_HOOKS_FULL", "1")
    assert hr.main(["--stage", "push", "module-deps", "--", *cmd]) == 7
