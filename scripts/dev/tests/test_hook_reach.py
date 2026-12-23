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
    monkeypatch.setenv("PRE_COMMIT_TO_REF", "HEAD")  # a push git started
    monkeypatch.setenv("PRE_COMMIT_REMOTE_NAME", "origin")
    monkeypatch.setattr(hr, "changed", lambda stage, *a, **k: ["docs/a.md"])
    cmd = [sys.executable, "-c", "raise SystemExit(7)"]
    assert hr.main(["--stage", "push", "module-deps", "--", *cmd]) == 0
    assert "not run" in capsys.readouterr().out
    monkeypatch.setattr(hr, "changed", lambda stage, *a, **k: ["src/x.q"])
    assert hr.main(["--stage", "push", "module-deps", "--", *cmd]) == 7
    monkeypatch.setattr(hr, "changed", lambda stage, *a, **k: ["docs/a.md"])
    monkeypatch.setenv("UQF_HOOKS_FULL", "1")
    assert hr.main(["--stage", "push", "module-deps", "--", *cmd]) == 7


def test_a_run_git_did_not_start_runs_the_command_whatever_is_staged(monkeypatch, capsys):
    """D05: `pre-commit run --all-files` or `--files` with an unrelated path staged."""
    monkeypatch.delenv("UQF_HOOKS_FULL", raising=False)
    monkeypatch.delenv("UQF_Q_TESTS_FULL", raising=False)
    monkeypatch.delenv("GIT_INDEX_FILE", raising=False)
    monkeypatch.delenv("PRE_COMMIT_TO_REF", raising=False)
    monkeypatch.setattr(hr, "changed", lambda stage, *a, **k: ["README.md"])
    cmd = [sys.executable, "-c", "raise SystemExit(7)"]
    assert hr.main(["--stage", "commit", "module-deps", "--", *cmd]) == 7
    assert hr.main(["--stage", "push", "module-deps", "--", *cmd]) == 7
    monkeypatch.setenv("GIT_INDEX_FILE", ".git/index")  # a commit git started
    assert hr.main(["--stage", "commit", "module-deps", "--", *cmd]) == 0
    assert "not run" in capsys.readouterr().out


def test_git_starts_a_commit_with_its_index_and_a_push_with_the_pushed_ref():
    assert hr.started_by_git("commit", {"GIT_INDEX_FILE": ".git/index"})
    assert hr.started_by_git(
        "push", {"PRE_COMMIT_TO_REF": "abc", "PRE_COMMIT_REMOTE_NAME": "origin"}
    )
    assert not hr.started_by_git("push", {"PRE_COMMIT_TO_REF": "abc"}), "a manual --to-ref run"
    assert not hr.started_by_git("commit", {"PRE_COMMIT_TO_REF": "abc"})
    assert not hr.started_by_git("push", {})


#: Scoped by `files:` and not wrapped: both run only in full mode (hooks_full.py).
_FULL_MODE_ONLY = {"q-docs-peachq", "doc-links"}


def test_every_files_scoped_command_hook_sees_a_removal_only_change():
    """pre-commit drops a deleted path before `files:`, so a hook scoped that way and not
    wrapped is "(no files to check) Skipped" for a commit that only removes a file (D02)."""
    import yaml

    bare = []
    for repo in yaml.safe_load((REPO / ".pre-commit-config.yaml").read_text())["repos"]:
        for hook in repo.get("hooks", []):
            if (
                "files" not in hook
                or hook.get("pass_filenames", True)
                or hook["id"] in _FULL_MODE_ONLY
            ):
                continue  # a hook taking the filenames (ruff) judges those files only
            wrapped = "hook_reach.py" in hook["entry"] and hook.get("always_run")
            if not wrapped and not hook.get("always_run"):
                bare.append(hook["id"])
    assert bare == []


def test_a_path_the_hook_excludes_does_not_reach_it():
    assert hr.hook_exclude("ty") == "^lib/"
    assert not hr.reached(["lib/torq/x.py"], r"\.py$", "^lib/")
    assert hr.reached(["lib/torq/x.py", "a.py"], r"\.py$", "^lib/")


def test_bundle_load_is_reached_by_the_library_a_bundle_loads():
    """A bundle's load runs src/init.q first and reads library names (wide_markout's
    .qf.mkt.reference_max_age): narrowing the scope to src/etl again lets that break unseen."""
    assert hr.reached(["src/market_data/asof.q"], hr.hook_files("bundle-load"))
