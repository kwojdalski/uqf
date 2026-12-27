"""`uqs data locks` over a real register, judged by the real q (scripts/hdb/locks.q)."""

from __future__ import annotations

import json
import os
import shutil
import socket
import subprocess
from pathlib import Path

import pytest
from plain_cli import PlainRunner

from uqs import cli

runner = PlainRunner()


def _claim(reg, name, owner):
    d = reg / name
    d.mkdir(parents=True)
    (d / "owner").write_text(json.dumps(owner))
    (d / "resources").write_text("trade/2026.01.01\n")


@pytest.fixture
def root(tmp_path):
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    reg = tmp_path / "hdb.write.claims"
    host = socket.gethostname()
    gone = subprocess.Popen(["true"])
    gone.wait()  # a pid that has exited: dead on this host, and not yet reused
    _claim(reg, "c.1.1", {"pid": gone.pid, "host": host})
    _claim(reg, "c.2.1", {"pid": os.getpid(), "host": host})
    _claim(reg, "c.3.1", {"pid": 1, "host": "another-machine"})
    return hdb, reg


def _states(doc):
    return {e["path"].rsplit("/", 1)[1]: e["state"] for e in doc["entries"]}


def test_listing_names_each_state_and_removes_nothing(root):
    hdb, reg = root
    result = runner.invoke(cli.app, ["data", "locks", "--hdb", str(hdb), "--json"])
    assert result.exit_code == 0, result.output
    assert _states(json.loads(result.output)) == {
        "c.1.1": "stale", "c.2.1": "live", "c.3.1": "other-host"
    }  # fmt: skip
    assert len(list(reg.iterdir())) == 3


def test_break_frees_only_the_stale_entry(root):
    hdb, reg = root
    result = runner.invoke(cli.app, ["data", "locks", "--hdb", str(hdb), "--break", "--json"])
    doc = json.loads(result.output)
    assert result.exit_code == 1, result.output  # the live and other-host holders remain
    assert {e["path"].rsplit("/", 1)[1] for e in doc["entries"] if e["freed"]} == {"c.1.1"}
    assert sorted(p.name for p in reg.iterdir()) == ["c.2.1", "c.3.1"]


def test_break_exits_0_when_nothing_is_left(root):
    hdb, reg = root
    for name in ("c.2.1", "c.3.1"):
        for f in (reg / name).iterdir():
            f.unlink()
        (reg / name).rmdir()
    result = runner.invoke(cli.app, ["data", "locks", "--hdb", str(hdb), "--break"])
    assert result.exit_code == 0, result.output
    assert not list(reg.iterdir())


def test_a_note_says_how_to_end_a_lock_an_older_uqf_recorded(root, monkeypatch):
    """q writes it where nothing can show the pid to be the holder's; the listing passes it on."""
    from uqs.cli.data import hdb_locks as command

    hdb, _reg = root
    real, note = command.hdb_locks.run, "recorded by an older uqf: if pid 7 is not a uqs process"

    def noted(*args, **kwargs):
        doc = real(*args, **kwargs)
        assert all(isinstance(e["note"], str) for e in doc["entries"])
        return {**doc, "entries": [{**e, "note": note} for e in doc["entries"]]}

    monkeypatch.setattr(command.hdb_locks, "run", noted)
    result = runner.invoke(cli.app, ["data", "locks", "--hdb", str(hdb)])
    assert result.exit_code == 0 and result.output.count(note) == 3, result.output


def test_no_hdb_yet_is_nothing_to_list_not_a_refusal(tmp_path, monkeypatch):
    (tmp_path / "data").mkdir()
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path / "data"))
    result = runner.invoke(cli.app, ["data", "locks"])
    assert result.exit_code == 0 and "nothing to list" in result.output, result.output
    named = runner.invoke(cli.app, ["data", "locks", "--hdb", str(tmp_path / "nope")])
    assert named.exit_code == 1, named.output


def test_locks_runs_from_a_checkout_whose_path_holds_a_space(tmp_path):
    """The script loads its modules with load_file; a bare `\\l` throws 'nyi on a space."""
    repo = next(p for p in Path(__file__).resolve().parents if (p / "scripts/hdb/locks.q").exists())
    spaced = tmp_path / "rep o"
    (spaced / "scripts/hdb").mkdir(parents=True)
    shutil.copy(repo / "scripts/hdb/locks.q", spaced / "scripts/hdb/locks.q")
    shutil.copytree(repo / "src/etl/core", spaced / "src/etl/core")
    (tmp_path / "lk").mkdir()
    q = os.environ.get("QCMD") or shutil.which("q") or "q"
    env = {k: v for k, v in os.environ.items() if k != "UQF_PEACHQ"}
    out = subprocess.run(
        [q, str(spaced / "scripts/hdb/locks.q"), "-hdb", str(tmp_path / "lk"), "-q"],
        capture_output=True, text=True, timeout=120, check=False, env=env,
    )  # fmt: skip
    assert json.loads(out.stdout)["ok"] is True, out.stdout + out.stderr
