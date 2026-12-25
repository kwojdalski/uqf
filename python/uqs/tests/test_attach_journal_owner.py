"""One receiver or import on a destination's batch journal, whatever attach root it came from
(uqs.attach.journal_owner). The import itself is in test_attach_backfill_child.py."""

from __future__ import annotations

import json
import os
import socket
from datetime import UTC, datetime, timedelta

import pytest

from uqs import state as state_files
from uqs.attach import backfill_owner, journal_owner
from uqs.attach.config import AttachmentError
from uqs.liveness import local_pid_space
from uqs.stack import alive, backfill_status

LATER = datetime.now(UTC) + timedelta(hours=1)


@pytest.fixture
def state(tmp_path, monkeypatch):
    monkeypatch.setattr(alive, "_command_lines", lambda timeout: [])
    state = tmp_path / "status" / "attached" / "a1-0123456789ab"
    state.mkdir(parents=True)
    return state


def _claim(tmp_path, state, root: str, pid: int) -> None:
    backfill_owner.claim(
        "a1", "deals.receiver", pid, "0123456789ab", tmp_path / root, journal=(state, LATER)
    )


def test_a_claim_from_another_root_is_refused_and_records_nothing(tmp_path, state):
    parent = os.getppid()  # a live process that is not the one asking
    _claim(tmp_path, state, "one", parent)
    with pytest.raises(AttachmentError, match=f"working on {state}/remote_journal: pid {parent}"):
        _claim(tmp_path, state, "two", os.getpid())
    assert not (tmp_path / "two").exists()
    journal_owner.release(state, os.getpid())  # not its own to drop
    assert (backfill_status.journal_owner(state) or {}).get("pid") == parent
    journal_owner.release(state, parent)
    _claim(tmp_path, state, "two", os.getpid())


def test_one_that_is_gone_owns_nothing(tmp_path, state, monkeypatch):
    _claim(tmp_path, state, "one", 2**22 + 12345)  # past any pid_max
    assert backfill_status.journal_owner(state) is None
    _claim(tmp_path, state, "two", os.getpid())
    record = json.loads((state / backfill_status.JOURNAL_OWNER).read_text())
    path = state / backfill_status.JOURNAL_OWNER
    # on another host nothing can say it ended, but its own deadline
    for until, owned in ((LATER, True), (datetime.now(UTC) - timedelta(minutes=1), False)):
        path.write_text(json.dumps({**record, "host": "db7.example", "until": until.isoformat()}))
        assert (backfill_status.journal_owner(state) is not None) is owned
    path.write_text("{")  # unreadable: not provably gone, and named
    with pytest.raises(AttachmentError, match="owner.json is unreadable.*remove it once that run"):
        journal_owner.refuse_while_held(state, then="import again")


def test_a_release_that_cannot_take_the_lock_does_not_raise(tmp_path, state, monkeypatch):
    """A finished import's report was lost when another uqs held the record's lock past the wait."""
    _claim(tmp_path, state, "one", os.getpid())

    def busy(*a, **k):
        raise state_files.StateBusy("held")

    monkeypatch.setattr(journal_owner.state, "locked", busy)
    journal_owner.release(state, os.getpid())


def test_a_receiver_of_an_older_uqs_is_known_by_its_start_line(state, monkeypatch):
    line = f"q scripts/jobs/attached_receiver.q -journal {state}/remote_journal -writers a"
    monkeypatch.setattr(alive, "_command_lines", lambda timeout: [(4242, line)])
    with pytest.raises(
        AttachmentError, match="process 4242 .* started just now, or by an older uqs"
    ):
        journal_owner.refuse_while_held(state, then="import again")
    journal_owner.refuse_while_held(state.parent / "a1-ffffffffffff", then="import again")


def test_the_status_shows_a_receiver_started_from_another_root(tmp_path, state, monkeypatch):
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "mine"))
    record = {"pid": os.getpid(), "host": socket.gethostname(), "worker": "deals.receiver",
              "attachment": "a1", "pid_space": local_pid_space()}  # fmt: skip
    journal_owner.claim(state, record, LATER)
    (row,) = backfill_status._rows_of(state)
    assert (row["worker"], row["state"]) == ("deals.receiver", "running")
