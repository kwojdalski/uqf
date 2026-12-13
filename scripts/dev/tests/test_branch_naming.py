"""scripts/dev/branch_naming.sh: a branch under the user's prefix is left alone (D07, D08);
the prefix is the configured login, never the remote's owner (D02)."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "branch_naming.sh"


def _git(root: Path, *args: str) -> str:
    out = subprocess.run(["git", *args], cwd=root, check=True, capture_output=True, text=True)
    return out.stdout.strip()


def _repo(tmp_path: Path) -> Path:
    _git(tmp_path, "init", "-q")
    _git(tmp_path, "config", "user.email", "t@t")
    _git(tmp_path, "config", "user.name", "t")
    _git(tmp_path, "config", "uqf.login", "someone")
    _git(tmp_path, "remote", "add", "origin", "https://github.com/someone/uqf.git")
    (tmp_path / "f").write_text("x")
    _git(tmp_path, "add", ".")
    _git(tmp_path, "commit", "-qm", "c")
    return tmp_path


def _fake_gh(root: Path, login: str | None) -> dict[str, str]:
    """An environment whose `gh` answers `login` (or fails): the tests never reach GitHub."""
    bin_dir = root.parent / f"{root.name}-bin"
    bin_dir.mkdir(exist_ok=True)
    gh = bin_dir / "gh"
    gh.write_text("#!/bin/sh\n" + (f'[ "$1" = auth ] || echo {login}\n' if login else "exit 1\n"))
    gh.chmod(0o755)
    return {**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}"}


def _run(root: Path, env: dict[str, str] | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["bash", str(SCRIPT)],
        cwd=root,
        capture_output=True,
        text=True,
        env=env or _fake_gh(root, None),
    )


@pytest.mark.parametrize("name", ["someone/sweep/d3", "someone/fix+x", "someone/plain"])
def test_a_branch_already_under_the_users_prefix_is_not_renamed(tmp_path, name):
    root = _repo(tmp_path)
    _git(root, "checkout", "-q", "-b", name)
    r = _run(root)
    assert r.returncode == 0, r.stdout + r.stderr
    assert _git(root, "branch", "--show-current") == name


def test_a_branch_without_the_prefix_is_renamed(tmp_path):
    root = _repo(tmp_path)
    _git(root, "checkout", "-q", "-b", "fix-x")
    assert _run(root).returncode == 0
    assert _git(root, "branch", "--show-current") == "someone/fix-x"


def test_another_users_single_slash_branch_is_refused(tmp_path):
    root = _repo(tmp_path)
    _git(root, "checkout", "-q", "-b", "other/fix")
    r = _run(root)
    assert r.returncode == 1
    assert "doesn't match GitHub username 'someone'" in r.stdout


def test_a_detached_head_is_left_alone_and_nothing_is_said_to_be_renamed(tmp_path):
    root = _repo(tmp_path)
    _git(root, "checkout", "-q", "--detach")
    r = _run(root)
    assert r.returncode == 0
    assert "renamed" not in r.stdout and "Renaming" not in r.stdout


@pytest.mark.parametrize(
    "url",
    [
        "ssh://git@github.com:22/org/uqf.git",
        "git@github.com:org/uqf.git",
        "https://github.com/org/uqf.git",
    ],
)
def test_the_configured_login_names_the_branch_whatever_the_remote_says(tmp_path, url):
    """D02: neither an ssh:// port nor the repository's owner is the user."""
    root = _repo(tmp_path)
    _git(root, "remote", "set-url", "origin", url)
    _git(root, "checkout", "-q", "-b", "plain")
    assert _run(root).returncode == 0
    assert _git(root, "branch", "--show-current") == "someone/plain"


def test_a_contributors_own_branch_is_not_refused_for_the_owners_name(tmp_path):
    root = _repo(tmp_path)
    _git(root, "config", "uqf.login", "alice")
    _git(root, "remote", "set-url", "origin", "https://github.com/someone/uqf.git")
    _git(root, "checkout", "-q", "-b", "alice/fix")
    assert _run(root).returncode == 0
    assert _git(root, "branch", "--show-current") == "alice/fix"


def test_without_a_configured_login_github_is_asked_not_the_remote(tmp_path):
    root = _repo(tmp_path)
    _git(root, "config", "--unset", "uqf.login")
    _git(root, "remote", "set-url", "origin", "ssh://git@github.com:22/org/uqf.git")
    _git(root, "checkout", "-q", "-b", "plain")
    assert _run(root, _fake_gh(root, "alice")).returncode == 0
    assert _git(root, "branch", "--show-current") == "alice/plain"
