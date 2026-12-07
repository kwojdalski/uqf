"""uqs.state: the one locked read-modify-write and atomic write for durable
shared state files (#3306). Every path here is under tmp_path: nothing reads
or writes ~/.uqs."""

from __future__ import annotations

import os
import subprocess
import sys
import textwrap
from pathlib import Path

import pytest

from uqs import state


def _python(code: str, *args: str, **kw) -> subprocess.Popen:
    """Another process running `code`, with uqs importable as in this one."""
    return subprocess.Popen(
        [sys.executable, "-c", textwrap.dedent(code), *args],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
        **kw,
    )


@pytest.fixture
def linked(tmp_path: Path) -> tuple[Path, Path]:
    """A worktree's file that is a symlink to a shared one."""
    shared = tmp_path / "shared" / "ledger.json"
    shared.parent.mkdir()
    shared.write_text("old\n")
    link = tmp_path / "worktree" / "ledger.json"
    link.parent.mkdir()
    link.symlink_to(shared)
    return link, shared


def test_a_symlinked_file_keeps_its_link_and_locks_beside_the_real_file(linked):
    link, shared = linked
    assert state.lock_beside(link) == shared.with_name("ledger.json.lock")
    with state.locked(link) as real:
        assert real == Path(os.path.realpath(shared))
    assert shared.with_name("ledger.json.lock").exists()
    assert not link.with_name("ledger.json.lock").exists(), "no lock beside the link"
    state.write_atomic(link, "new\n")
    assert link.is_symlink(), "the write replaced the link with a file"
    assert shared.read_text() == "new\n" == link.read_text()


def test_two_links_to_one_file_take_one_lock(linked, tmp_path):
    link, shared = linked
    other = tmp_path / "other" / "ledger.json"
    other.parent.mkdir()
    other.symlink_to(shared)
    with state.locked(link):
        with pytest.raises(state.StateBusy, match="ledger.json.lock"):
            with state.locked(other, wait=0):
                pass


COUNTER = """
import sys
from uqs import state
path, times = sys.argv[1], int(sys.argv[2])
for _ in range(times):
    state.locked_update(path, lambda old: f"{int(old or 0) + 1}\\n", wait=None)
"""


def test_two_processes_updating_at_once_lose_no_write(tmp_path):
    counter = tmp_path / "counter"
    times = 150
    workers = [_python(COUNTER, str(counter), str(times)) for _ in range(2)]
    for w in workers:
        w.communicate(timeout=120)
        assert w.returncode == 0
    assert counter.read_text() == f"{2 * times}\n"


def test_an_interrupted_write_leaves_the_old_file_and_no_temp_file(tmp_path, monkeypatch):
    path = tmp_path / "settings.csv"
    path.write_text("old\n")

    def killed(src, dst):
        raise KeyboardInterrupt

    monkeypatch.setattr(state.os, "replace", killed)
    with pytest.raises(KeyboardInterrupt):
        state.locked_update(path, lambda old: f"{old}new\n")
    assert path.read_text() == "old\n"
    assert sorted(p.name for p in tmp_path.iterdir()) == ["settings.csv", "settings.csv.lock"]


def test_a_change_that_raises_writes_nothing(tmp_path):
    path = tmp_path / "settings.csv"
    path.write_text("old\n")

    def refuses(old):
        raise ValueError("no")

    with pytest.raises(ValueError):
        state.locked_update(path, refuses)
    assert path.read_text() == "old\n"


HOLDER = """
import sys
from uqs import state
with state.locked(sys.argv[1]):
    print("held", flush=True)
    sys.stdin.read()
"""


def test_a_lock_held_past_the_wait_refuses_naming_the_file_and_its_lock(tmp_path):
    path = tmp_path / "entries.toml"
    holder = _python(HOLDER, str(path))
    try:
        assert holder.stdout is not None
        assert holder.stdout.readline().strip() == "held"
        with pytest.raises(state.StateBusy) as busy:
            with state.locked(path, wait=0.2):
                pass
        said = str(busy.value)
        assert str(path) in said and "entries.toml.lock" in said
        with pytest.raises(LookupError, match="custom refusal"):
            with state.locked(path, wait=0, busy="custom refusal", refuse=LookupError):
                pass
    finally:
        holder.communicate("", timeout=30)
    with state.locked(path, wait=0):  # free once the holder goes
        pass


def test_the_lock_can_live_elsewhere(tmp_path):
    path = tmp_path / "site" / "process.csv"
    lock = tmp_path / "ours" / "abc.lock"
    with state.locked(path, lock=lock):
        assert lock.exists()
    assert not (tmp_path / "site").exists(), "nothing is dropped beside the site's file"


def test_reentrant_only_when_asked(tmp_path):
    path = tmp_path / "f"
    with state.locked(path, reentrant=True):
        with state.locked(path, wait=0, reentrant=True):
            pass
        with pytest.raises(state.StateBusy):
            with state.locked(path, wait=0):
                pass


def test_the_write_keeps_the_old_mode_and_a_new_file_takes_the_umask(tmp_path):
    kept = tmp_path / "kept"
    kept.write_text("x")
    kept.chmod(0o640)
    state.write_atomic(kept, "y")
    assert kept.stat().st_mode & 0o777 == 0o640
    mask = os.umask(0o027)
    try:
        fresh = state.write_atomic(tmp_path / "fresh", b"\x00raw\r\n")
    finally:
        os.umask(mask)
    assert fresh.stat().st_mode & 0o777 == 0o640
    assert fresh.read_bytes() == b"\x00raw\r\n"
    given = state.write_atomic(tmp_path / "given", "z", mode=0o600, fsync_dir=True)
    assert given.stat().st_mode & 0o777 == 0o600


def test_a_new_file_never_touches_the_process_umask(tmp_path, monkeypatch):
    """#3404: os.umask(0) to read the mask set it process-wide for a moment, so a
    file another thread created then was world-writable."""
    calls = []
    monkeypatch.setattr(state.os, "umask", lambda m: calls.append(m) or 0o022)
    state.write_atomic(tmp_path / "fresh", "x")
    assert calls == []


def test_an_unchanged_or_declined_update_writes_nothing(tmp_path):
    path = tmp_path / "f"
    path.write_text("same")
    before = path.stat().st_ino
    assert state.locked_update(path, lambda old: old) == "same"
    assert state.locked_update(path, lambda old: None) == "same"
    assert path.stat().st_ino == before
    assert state.locked_update(tmp_path / "missing", lambda old: None) is None
    assert state.read_locked(path) == "same"
    assert state.read(tmp_path / "missing") is None
