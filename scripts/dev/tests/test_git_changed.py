"""scripts/dev/_git.py: the changed-paths read its callers share (#3192)."""

from __future__ import annotations

import importlib.util
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
_SPEC = importlib.util.spec_from_file_location("_git", REPO / "scripts" / "dev" / "_git.py")
assert _SPEC and _SPEC.loader
g = importlib.util.module_from_spec(_SPEC)
sys.modules["_git"] = g
_SPEC.loader.exec_module(g)


def _run(root: Path, *args: str) -> None:
    subprocess.run(["git", *args], cwd=root, check=True, capture_output=True)


def test_a_rename_reports_its_new_path_and_keeps_the_records_after_it(tmp_path):
    _run(tmp_path, "init", "-q")
    _run(tmp_path, "config", "user.email", "t@t")
    _run(tmp_path, "config", "user.name", "t")
    (tmp_path / "old.q").write_text("a:1\nb:2\nc:3\nd:4\n")
    (tmp_path / "x.q").write_text("x:1\n")
    _run(tmp_path, "add", ".")
    _run(tmp_path, "commit", "-q", "-m", "one")
    _run(tmp_path, "mv", "old.q", "new.q")
    (tmp_path / "x.q").write_text("x:2\n")
    _run(tmp_path, "add", ".")
    found = g.changed("--cached", cwd=tmp_path, renames=True)
    assert found == [("R", "new.q"), ("M", "x.q")]
    assert g.changed("--cached", cwd=tmp_path) == [("A", "new.q"), ("D", "old.q"), ("M", "x.q")]


def test_a_non_ascii_path_comes_back_as_its_name_not_git_s_quoting(tmp_path):
    _run(tmp_path, "init", "-q")
    _run(tmp_path, "config", "user.email", "t@t")
    _run(tmp_path, "config", "user.name", "t")
    (tmp_path / "base.q").write_text("a:1\n")
    _run(tmp_path, "add", ".")
    _run(tmp_path, "commit", "-q", "-m", "one")
    (tmp_path / "test_\u00e9.q").write_text("b:1\n")
    _run(tmp_path, "add", ".")
    assert g.changed("--cached", cwd=tmp_path, status=False) == ["test_\u00e9.q"]
    assert g.changed("--cached", cwd=tmp_path) == [("A", "test_\u00e9.q")]
