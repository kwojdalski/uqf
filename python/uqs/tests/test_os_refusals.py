"""What the operating system refuses about a file is one line naming it, not a traceback."""

from __future__ import annotations

import errno
import json
import os
import signal
import sys

import pytest

from uqs import state
from uqs.cli import entry

ADD = ["target", "add", "t1", "--ssh", "u@h.invalid", "--dest", "/srv/x"]


@pytest.fixture
def targets(tmp_path, monkeypatch):
    """The declaration a `target add` writes, on a disk with nothing left."""
    path = tmp_path / "targets.toml"
    path.write_text("")

    def full(fd):
        raise OSError(errno.ENOSPC, os.strerror(errno.ENOSPC))

    monkeypatch.setattr(state.os, "fsync", full)
    monkeypatch.setenv("UQS_DEPLOY_TARGETS", str(path))
    monkeypatch.setattr(entry, "load_repo_env_files", lambda: None)
    monkeypatch.delenv("LOG_LEVEL", raising=False)
    before = signal.getsignal(signal.SIGTERM)
    yield path
    signal.signal(signal.SIGTERM, before)


def _uqs(monkeypatch, capsys, *argv: str) -> tuple[object, str, str]:
    monkeypatch.setattr(sys, "argv", ["uqs", *argv])
    with pytest.raises(SystemExit) as ended:
        entry.main()
    return ended.value.code, *capsys.readouterr()


def test_a_full_disk_is_a_refusal_that_names_the_file(targets, monkeypatch, capsys):
    pending = targets.with_name("targets.log.jsonl.pending")  # the first file an add writes
    said = f"{pending}: {os.strerror(errno.ENOSPC)}"
    code, out, err = _uqs(monkeypatch, capsys, *ADD)
    assert (code, err.strip()) == (1, f"ERROR    | {said}"), out
    code, out, _ = _uqs(monkeypatch, capsys, *ADD, "--json")
    assert code == 1 and json.loads(out) == {"ok": False, "error": said}
    assert targets.read_text() == ""


def test_debug_still_shows_where_it_came_from(targets, monkeypatch, capsys):
    code, _, err = _uqs(monkeypatch, capsys, "--debug", *ADD)
    assert code == 1 and "Traceback" in err and "write_atomic" in err


def test_an_os_error_about_no_path_keeps_its_traceback(targets, monkeypatch):
    def broken(**kw):
        raise ConnectionRefusedError(errno.ECONNREFUSED, "Connection refused")

    monkeypatch.setattr(entry, "app", broken)
    monkeypatch.setattr(sys, "argv", ["uqs"])
    with pytest.raises(ConnectionRefusedError):
        entry.main()
