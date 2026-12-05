"""scripts/dev/odbc_rosetta.sh: which checkout's code a backfill runs (#3192).

The build is shared from the main checkout, but the code run must be the
checkout the script was invoked from: run_backfill.q loads src/ relative to
the working directory, so a worktree's script run from the main root - or the
main root's script run from a worktree - mixes two trees.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
SCRIPT = REPO / "scripts" / "dev" / "odbc_rosetta.sh"


def _git(*args: str, cwd: Path) -> None:
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True)


def test_a_worktree_backfill_runs_its_own_script_from_its_own_root(tmp_path):
    main, tree = tmp_path / "main", tmp_path / "wt"
    main.mkdir()
    _git("init", "-q", cwd=main)
    _git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "i",
         cwd=main)  # fmt: skip
    _git("worktree", "add", "-q", str(tree), cwd=main)
    (tree / "scripts" / "dev").mkdir(parents=True)
    shutil.copy(SCRIPT, tree / "scripts" / "dev" / "odbc_rosetta.sh")
    # The shared build, as setup leaves it, with a q that reports where it ran.
    prefix = main / "output" / "odbc-x86_64"
    (prefix / "qhome" / "m64").mkdir(parents=True)
    (prefix / "qhome" / "bin").mkdir()
    (prefix / "qhome" / "m64" / "odbc.so").write_text("")
    (prefix / "odbcinst.ini").write_text("")
    fake_q = prefix / "qhome" / "bin" / "q"
    fake_q.write_text('#!/bin/sh\necho "cwd=$(pwd -P)"\necho "script=$1"\n')
    fake_q.chmod(0o755)
    # `arch -x86_64 cmd...` runs cmd: Rosetta is not what is under test.
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "arch").write_text('#!/bin/sh\nshift\nexec "$@"\n')
    (bin_dir / "arch").chmod(0o755)

    r = subprocess.run(
        ["bash", str(tree / "scripts" / "dev" / "odbc_rosetta.sh"), "backfill", "w1"],
        cwd=main,
        env={**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}"},
        capture_output=True,
        text=True,
        check=False,
    )
    assert r.returncode == 0, r.stderr
    real = tree.resolve()
    assert f"cwd={real}" in r.stdout
    assert f"script={real}/scripts/jobs/run_backfill.q" in r.stdout
