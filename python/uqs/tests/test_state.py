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
    with state.locked(path, wait=None):
        state.write_atomic(path, f"{int(state.read(path) or 0) + 1}\\n")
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
    with pytest.raises(KeyboardInterrupt), state.locked(path):
        state.write_atomic(path, f"{state.read(path)}new\n")
    assert path.read_text() == "old\n"
    assert sorted(p.name for p in tmp_path.iterdir()) == ["settings.csv", "settings.csv.lock"]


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
    given = state.write_atomic(tmp_path / "given", "z", mode=0o600)
    assert given.stat().st_mode & 0o777 == 0o600


def test_a_new_file_never_touches_the_process_umask(tmp_path, monkeypatch):
    """#3404: os.umask(0) to read the mask set it process-wide for a moment, so a
    file another thread created then was world-writable."""
    calls = []
    monkeypatch.setattr(state.os, "umask", lambda m: calls.append(m) or 0o022)
    state.write_atomic(tmp_path / "fresh", "x")
    assert calls == []


def test_a_missing_file_reads_as_none(tmp_path):
    assert state.read(tmp_path / "missing") is None


def test_an_append_never_joins_a_torn_last_line(tmp_path):
    """A record torn by a crash or ENOSPC swallowed the next append onto its line, and
    readers that skip a bad line lost both (cron outcomes, writer notes, audits)."""
    log = tmp_path / "x.jsonl"
    state.append_lines(log, ['{"n": 1}'])
    with open(log, "a") as f:
        f.write('{"n": 2, "ha')
    state.append_lines(log, ['{"n": 3}'])
    assert log.read_text() == '{"n": 1}\n{"n": 3}\n'
    with open(log, "a") as f:
        f.write('{"n": 4}')
    state.append_lines(log, ['{"n": 5}'])
    assert log.read_text().splitlines()[-2:] == ['{"n": 4}', '{"n": 5}']


def test_two_appenders_repairing_one_torn_tail_both_keep_their_record(tmp_path, monkeypatch):
    """The repair is a read-modify-write: unlocked, each replaced the file with its own copy."""
    import threading
    import time

    log = tmp_path / "x.jsonl"
    log.write_text('{"n": 0}\n{"n": 1')
    real_write = state.write_atomic

    def slow(*args, **kwargs):  # the first repairer is still writing when the second has read
        time.sleep(0.3)
        return real_write(*args, **kwargs)

    monkeypatch.setattr(state, "write_atomic", slow)
    threads = [
        threading.Thread(target=state.append_lines, args=(log, [f'{{"who": "{w}"}}'])) for w in "AB"
    ]
    for t in threads:
        t.start()
        time.sleep(0.05)
    for t in threads:
        t.join()
    text = log.read_text()
    assert '"A"' in text and '"B"' in text


def test_a_marker_this_user_cannot_write_still_reads_as_held(tmp_path):
    marker = tmp_path / "m"
    fd = state.hold_open(marker)
    try:
        marker.chmod(0o444)
        assert state.is_held(marker)
    finally:
        os.close(fd)
