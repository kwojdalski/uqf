"""`uqs target adopt --apply` when a move fails half-way (deploy/adopt_move.py). `mv` is a stub
that fails as GNU mv does across disks: a half copy left beside the original, or a whole
copy beside what is left of it. The scripts themselves are the real ones."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

from uqs.deploy import adopt

#: `full`: the disk fills while NAME is copied. `stuck`: NAME is copied, and one of its
#: files goes before the rest cannot be removed. `noback`: neither can what had moved return.
MV = """#!/bin/bash
src=$1 to=$2; [ -d "$to" ] && to="${to%/}/${src##*/}"
case "$src" in */new/*|*/releases/*) [ "$HOW" = noback ] && exit 1;; esac
if [ "${src##*/}" = "$NAME" ] && [ "$HOW" != stuck ]; then
  if [ -d "$src" ]; then mkdir "$to"; src=$src/a to=$to/a; fi
  head -c 3 "$src" > "$to"
  echo "mv: error writing: No space left on device" >&2; exit 1
fi
if [ "${src##*/}" = "$NAME" ]; then
  cp -R "$src" "$to"; /bin/mv "$src/a" "$src/../../gone"
  echo "mv: cannot remove: Operation not permitted" >&2; exit 1
fi
exec /bin/mv "$src" "$to"
"""


@pytest.fixture
def dest(tmp_path) -> Path:
    (tmp_path / "bin").mkdir()
    (tmp_path / "bin/mv").write_text(MV)
    (tmp_path / "bin/mv").chmod(0o755)
    d = tmp_path / "srv"
    for name, text in {"aaa": "first", "big": "whole file", "tree/a": "whole tree",
                       "tree/b": "whole b", "shared/keep": "k"}.items():  # fmt: skip
        (d / name).parent.mkdir(parents=True, exist_ok=True)
        (d / name).write_text(text)
    return d


def _tree(d: Path) -> dict[str, str]:
    return {str(p.relative_to(d)): p.read_text() for p in sorted(d.rglob("*")) if p.is_file()}


def _adopt(dest: Path, release: Path, name: str, how: str) -> subprocess.CompletedProcess:
    s = adopt.Survey(
        dest=str(dest), current=None, release_dir=str(release), dest_real=str(dest), exists=True,
        is_uqf=True, pushed=False, env_file=None, env_source=None, release_name="new",
        given=str(release),
    )  # fmt: skip
    env = {**os.environ, "PATH": f"{dest.parent}/bin:{os.environ['PATH']}", "NAME": name,
           "HOW": how}  # fmt: skip
    return subprocess.run(["bash", "-c", adopt.apply_script(s)], env=env, capture_output=True,
                          text=True, check=False)  # fmt: skip


@pytest.mark.parametrize("name", ["big", "tree"])
def test_a_half_copy_never_replaces_the_original(dest, name):
    """It was moved back over it, and the message said nothing had changed."""
    before = _tree(dest)
    done = _adopt(dest, dest, name, "full")
    assert done.returncode == 1 and "is unchanged" in done.stderr
    assert _tree(dest) == before
    assert not (dest / "current").is_symlink()


def test_a_release_elsewhere_keeps_its_original_and_no_half_copy(dest, tmp_path):
    release = tmp_path / "rel"
    (dest / "tree").rename(release)
    before = _tree(release)
    done = _adopt(dest, release, "rel", "full")
    assert done.returncode == 1 and "it is unchanged" in done.stderr
    assert _tree(release) == before and not (dest / "releases/new").exists()


def test_a_copy_that_holds_what_the_original_lost_is_kept_and_named(dest):
    """The original could not all be removed: the copy is the only whole one."""
    done = _adopt(dest, dest, "tree", "stuck")
    assert done.returncode == 1 and "unchanged" not in done.stderr
    assert f"each is in {dest}/releases/new" in done.stderr and " tree " in done.stderr
    assert _tree(dest / "releases/new") == {"tree/a": "whole tree", "tree/b": "whole b"}
    assert (dest / "aaa").read_text() == "first" and (dest / "big").exists(), "the rest is back"


def test_what_cannot_be_put_back_is_named_not_called_unchanged(dest):
    done = _adopt(dest, dest, "big", "noback")
    assert done.returncode == 1 and "nor put back: aaa -" in done.stderr
    assert (dest / "releases/new/aaa").read_text() == "first"
    assert (dest / "big").read_text() == "whole file"


def test_an_adoption_that_moves_everything_is_as_before(dest):
    before = _tree(dest)
    done = _adopt(dest, dest, "none", "")
    assert done.returncode == 0, done.stderr
    assert os.readlink(dest / "current") == "releases/new"
    moved = {k: v for k, v in before.items() if not k.startswith("shared/")}
    assert _tree(dest / "releases/new") == moved
