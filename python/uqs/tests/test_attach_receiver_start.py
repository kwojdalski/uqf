"""`uqs job receiver start`'s own half (#3343): the receiver it starts is either claimed
by an owner record or stopped. Every collaborator is a stand-in - no q, no process, no
port: Popen returns a fake that only records what was asked of it."""

from __future__ import annotations

import io
import socket
from contextlib import nullcontext
from types import SimpleNamespace
from typing import Any

import pytest

from uqs.attach import backfill_owner
from uqs.attach import backfill_receiver as br
from uqs.attach.backfill import Destination
from uqs.paths import UqsError


class _FakeProc:
    """A started receiver that never was: it only records a terminate."""

    pid = 999999
    terminated = False
    stdin = io.BytesIO()

    def poll(self):
        return None

    def terminate(self):
        self.terminated = True

    def wait(self, timeout=None):
        return 0

    def kill(self):
        pass


@pytest.fixture
def started(tmp_path, monkeypatch):
    """`receive` with everything before its start stood in; yields the fake process."""
    dest = Destination(
        "a1", 6000, "localhost", tmp_path / "hdb", "fx", "0123456789ab", tmp_path / "state"
    )
    contract = SimpleNamespace(identity="c1", dataset="fx", conflict_policies=["append"])
    monkeypatch.setattr(br, "q_interpreter", lambda env: "/nonexistent/q")
    monkeypatch.setattr(
        br.receiver_contract,
        "approved",
        lambda *a: (contract, {"users": ["admin"]}, dest, tmp_path / "c.json"),
    )
    att = SimpleNamespace(stack=SimpleNamespace(user="admin", password=lambda: "pw"))
    monkeypatch.setattr(br.config, "load", lambda *a: att)
    monkeypatch.setattr(br.config, "locked", lambda *a: nullcontext())
    monkeypatch.setattr(
        br,
        "admit",
        lambda *a: SimpleNamespace(
            observation=object(), writers=[], reload_targets=[], gateways=[]
        ),
    )
    monkeypatch.setattr(
        br,
        "assess",
        lambda *a: SimpleNamespace(
            as_dict=lambda: {
                "last_writable_date": "2026-12-05",
                "writes_stop_at": "2026-12-06T23:00:00+00:00",
                "calendar": "",
            }
        ),
    )
    monkeypatch.setattr(br, "require_verified", lambda *a, **k: None)
    monkeypatch.setattr(br.backfill_owner, "refuse_while_active", lambda *a, **k: None)
    monkeypatch.setattr(br.journal_owner, "refuse_while_held", lambda *a, **k: None)
    proc = _FakeProc()
    monkeypatch.setattr(br.backfill_child.subprocess, "Popen", lambda *a, **k: proc)
    return proc


def _receive(root):
    paths: Any = SimpleNamespace(repo_root=root)
    no_ipc: Any = None  # admission is stood in: nothing is asked of the stack
    return br.receive(paths, "a1", "c1", port=7777, ipc=no_ipc, attach_root=root)


def test_a_ctrl_c_before_the_claim_stops_the_receiver_it_started(tmp_path, started, monkeypatch):
    def ctrl_c(*a, **k):
        raise KeyboardInterrupt

    monkeypatch.setattr(br.backfill_owner, "claim", ctrl_c)
    with pytest.raises(KeyboardInterrupt):
        _receive(tmp_path)
    assert started.terminated is True
    assert backfill_owner.active("a1", tmp_path) == []


def test_a_receiver_that_cannot_start_is_refused_by_name(tmp_path, started, monkeypatch):
    def no_q(*a, **k):
        raise FileNotFoundError(2, "No such file or directory")

    monkeypatch.setattr(br.backfill_child.subprocess, "Popen", no_q)
    with pytest.raises(UqsError, match="could not start the receiver"):
        _receive(tmp_path)


def test_stop_never_signals_a_process_that_took_an_exited_receivers_pid(tmp_path, monkeypatch):
    """A receiver's pid reused by a process started after its claim is the receiver gone:
    the stop's wait follows the record, not the bare pid (#3343)."""
    from datetime import UTC, datetime

    from uqs import liveness

    record = {"worker": "fx.receiver", "pid": 424242, "host": socket.gethostname(),
              "started": "2026-12-06T10:00:00+00:00", "pid_space": None}  # fmt: skip
    monkeypatch.setattr(br.backfill_owner, "active", lambda *a: [dict(record)])
    monkeypatch.setattr(br.backfill_owner, "release", lambda *a, **k: None)
    monkeypatch.setattr(br.config, "locked", lambda *a: nullcontext())
    monkeypatch.setattr(liveness, "pid_alive", lambda pid: True)
    monkeypatch.setattr(
        liveness, "process_started", lambda pid: datetime(2026, 12, 6, 10, 5, tzinfo=UTC)
    )
    seen = {}

    def stop_pids(pids, *, running, **kw):
        seen.update({pid: running(pid) for pid in pids})
        return [SimpleNamespace(verdict="stopped", gone=True) for _ in pids]

    monkeypatch.setattr(br, "stop_pids", stop_pids)
    br.stop_receivers("a1", tmp_path, kill=True)
    assert seen == {424242: False}
