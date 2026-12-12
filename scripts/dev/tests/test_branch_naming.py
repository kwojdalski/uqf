"""scripts/dev/branch_naming.sh: a branch under the user's prefix is left alone (D07, D08)."""

from __future__ import annotations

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
    _git(tmp_path, "remote", "add", "origin", "https://github.com/someone/uqf.git")
    (tmp_path / "f").write_text("x")
    _git(tmp_path, "add", ".")
    _git(tmp_path, "commit", "-qm", "c")
    return tmp_path


def _run(root: Path) -> subprocess.CompletedProcess:
    return subprocess.run(["bash", str(SCRIPT)], cwd=root, capture_output=True, text=True)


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
        "ssh://git@github.com:22/someone/uqf.git",
        "git@github.com:someone/uqf.git",
        "ssh://git@github.com/someone/uqf.git",
    ],
)
def test_the_owner_is_read_past_a_port_and_a_scp_colon(tmp_path, url):
    """D02: an ssh:// URL's port is not the user name."""
    root = _repo(tmp_path)
    _git(root, "remote", "set-url", "origin", url)
    _git(root, "checkout", "-q", "-b", "plain")
    assert _run(root).returncode == 0
    assert _git(root, "branch", "--show-current") == "someone/plain"
