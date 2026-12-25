"""`uqs job backfill --attachment NAME --writer HOST:PORT --override any-writer`: no receiver,
no checks.

What the launcher hands the runner, and what it does NOT refuse. The runner's own forced
manager (scripts/jobs/attached_backfill.q) writes over plain IPC into whatever process listens
at HOST:PORT; that half is exercised against a live q in the remote-writer tests.
"""

from __future__ import annotations

import os
import socket
from datetime import UTC, datetime
from pathlib import Path

import pytest
from attach_backfill_support import FROM, TO, WORKER, make_world, save_attachment
from typer.testing import CliRunner

from uqs import cli
from uqs.attach import backfill as attached
from uqs.attach import backfill_audit, backfill_remote
from uqs.attach.remote import IpcError
from uqs.paths import UqsError


@pytest.fixture
def world(monkeypatch, tmp_path):
    return make_world(monkeypatch, tmp_path)


class _Popen:
    """Records the runner's command line in place of starting it."""

    argv: list[str] = []

    def __init__(self, argv, **kw) -> None:
        _Popen.argv = [str(a) for a in argv]
        self.pid = 4242


class _Writer:
    """The --writer process answering `writer_state`: filling `partition`, on `eod_date`."""

    def __init__(self, partition: str = "2026-09-14", eod_date: str = "2026-09-14") -> None:
        self.state = {
            "procname": "wdb1", "proctype": "wdb", "partition": partition, "eod_date": eod_date,
            "now": "2026.09.14D10:00:00.000000000", "next_roll": "2026.09.15D00:00:00.000000000",
        }  # fmt: skip
        self.asked: list[tuple[str, int, str]] = []

    def call(self, endpoint, op, request):
        self.asked.append((endpoint.host, endpoint.port, op))
        return self.state


class _Silent:
    def call(self, endpoint, op, request):
        raise IpcError(endpoint, op, "refused")


def _launch(world, monkeypatch, **kw):
    kw.setdefault("ipc", _Writer())
    if kw.get("force"):
        kw.setdefault("reason", "approved by the desk")
    monkeypatch.setattr(backfill_remote, "q_interpreter", lambda env: Path("/bin/q"))
    monkeypatch.setattr(
        backfill_remote,
        "evaluate",
        lambda *a: {
            "custom_io": False,
            "live": True,
            "source": "s",
            "dataset": "d",
            "windows": [],
            "reload_owed": False,
        },
    )
    monkeypatch.setattr(backfill_remote.subprocess, "Popen", kw.pop("popen", _Popen))
    monkeypatch.setattr(backfill_remote.backfill_owner, "claim", lambda *a: None)
    return backfill_remote.launch_remote(
        world.paths, "pb-uat", WORKER, "v1", FROM, TO,
        writer="uat-box:6055", mode="run", on_conflict="append", **kw,
    )  # fmt: skip


def test_a_forced_destination_needs_no_verification_pinned_hdb_or_published_table(world):
    save_attachment("pb-uat", world.hdb, state="applied", pin=False)
    with pytest.raises(Exception, match="is applied, not verified"):
        attached.resolve(world.paths, "pb-uat", WORKER, on_this_machine=False)
    dest = backfill_remote.forced_destination(world.paths, "pb-uat", WORKER, "uat-box:6055")
    assert dest.hdb_dir == Path(backfill_remote.FORCED_HDB), "the writer's own HDB"
    assert dest.host == "uat-box"


def test_forced_coverage_is_filed_apart_from_the_checked_destinations(world):
    save_attachment("pb-uat", world.hdb)
    checked = attached.resolve(world.paths, "pb-uat", WORKER, on_this_machine=False)
    forced = backfill_remote.forced_destination(world.paths, "pb-uat", WORKER, "testhost:6055")
    assert forced.hdb_dir == checked.hdb_dir, "a pinned HDB is the one written"
    assert forced.state_dir != checked.state_dir, "but a forced run's coverage is its own"


def test_one_writer_spelled_in_another_case_keeps_one_ledger(world):
    """#3177: the identity was the host as typed, so kdb1 and KDB1 were two
    ledgers - and a range covered under one ran again under the other."""
    save_attachment("pb-uat", world.hdb, state="applied", pin=False)
    spelled = {
        backfill_remote.forced_destination(world.paths, "pb-uat", WORKER, w).identity
        for w in ("uat-box:6055", "UAT-BOX:6055", "uat-box.:6055")
    }
    assert len(spelled) == 1


def test_a_writer_spelled_short_after_its_full_name_is_refused(world):
    """ATTACH-19: kdb1 and kdb1.example.com need DNS to be told apart, so a forced run
    through one after a run through the other is refused, not filed apart."""
    save_attachment("pb-uat", world.hdb, state="applied", pin=False)
    full = backfill_remote.forced_destination(world.paths, "pb-uat", WORKER, "uat-box.lan:6055")
    full.state_dir.mkdir(parents=True)
    backfill_remote.note_writer(full.state_dir, 1, "uat-box.lan:6055", forced=True)
    with pytest.raises(UqsError, match="pass --writer uat-box.lan:6055"):
        backfill_remote.forced_destination(world.paths, "pb-uat", WORKER, "uat-box:6055")


def test_a_forced_launch_passes_force_and_skips_verification(world, monkeypatch):
    save_attachment("pb-uat", world.hdb, state="applied", pin=False)
    run_, plan = _launch(world, monkeypatch, force=True)
    argv = _Popen.argv
    assert plan["forced"] is True
    assert argv[argv.index("-writer") + 1] == "uat-box:6055"
    assert argv[argv.index("-force_hdb") + 1] == "_own_", "the writer's .wdb.hdbdir"
    assert "-force" in argv


def test_a_forced_launch_names_a_pinned_hdb(world, monkeypatch):
    save_attachment("pb-uat", world.hdb)
    _launch(world, monkeypatch, force=True)
    assert _Popen.argv[_Popen.argv.index("-force_hdb") + 1] == str(world.hdb)


def test_without_force_an_unverified_attachment_is_still_refused(world, monkeypatch):
    save_attachment("pb-uat", world.hdb, state="applied")
    with pytest.raises(Exception, match="is applied, not verified"):
        _launch(world, monkeypatch)


def test_force_without_a_writer_is_refused(world, monkeypatch):
    errors: list[str] = []
    monkeypatch.setattr(
        "uqs.cli.common.shared.log.error", lambda m, *a: errors.append(str(m).format(*a))
    )
    result = CliRunner().invoke(
        cli.app,
        ["job", "backfill", WORKER, "--attachment", "pb-uat", "--from", "2015-01-07",
         "--to", "2015-01-08", "--source-version", "v1", "--override", "any-writer",
         "--reason", "a test"],
        catch_exceptions=False,
    )  # fmt: skip
    assert result.exit_code != 0
    assert any("--override any-writer is for --writer" in m for m in errors), result.output


def test_force_refuses_any_strategy_but_append(world, monkeypatch):
    errors: list[str] = []
    monkeypatch.setattr(
        "uqs.cli.common.shared.log.error", lambda m, *a: errors.append(str(m).format(*a))
    )
    result = CliRunner().invoke(
        cli.app,
        ["job", "backfill", WORKER, "--attachment", "pb-uat", "--from", "2015-01-07",
         "--to", "2015-01-08", "--source-version", "v1", "--writer", "uat-box:6055",
         "--override", "any-writer", "--reason", "a test", "--on-conflict", "upsert"],
        catch_exceptions=False,
    )  # fmt: skip
    assert result.exit_code != 0
    assert any("--override any-writer only appends" in m for m in errors), result.output


def test_a_forced_launch_always_passes_the_completed_history_bound(world, monkeypatch):
    """#1866: --any-writer skips the receiver's checks, not the date fence. The bound is
    the day before the date the writer reports it is filling."""
    save_attachment("pb-uat", world.hdb, state="applied", pin=False)
    writer = _Writer(partition="2026-09-14")
    _launch(world, monkeypatch, force=True, ipc=writer)
    argv = _Popen.argv
    assert argv[argv.index("-max_date") + 1] == "2026.09.13"
    assert writer.asked == [("uat-box", 6055, "writer_state")], "asked of the --writer process"


def test_a_checked_remote_launch_takes_no_max_date_from_the_launcher(world, monkeypatch):
    """The receiver owns its bound; only the forced runner is told one."""
    save_attachment("pb-uat", world.hdb)
    monkeypatch.setattr(backfill_remote, "require_verified", lambda *a: None)
    _launch(world, monkeypatch)
    assert "-max_date" not in _Popen.argv


def test_a_forced_launch_is_refused_when_the_writer_does_not_say_its_date(world, monkeypatch):
    save_attachment("pb-uat", world.hdb, state="applied", pin=False)
    _Popen.argv = []
    with pytest.raises(UqsError, match="does not report which date it is writing"):
        _launch(world, monkeypatch, force=True, ipc=_Writer(partition="", eod_date=""))
    assert _Popen.argv == [], "nothing started"


def test_a_forced_launch_is_refused_when_the_writer_does_not_answer(world, monkeypatch):
    save_attachment("pb-uat", world.hdb, state="applied", pin=False)
    _Popen.argv = []
    with pytest.raises(UqsError, match="does not answer writer_state"):
        _launch(world, monkeypatch, force=True, ipc=_Silent())
    assert _Popen.argv == []


# --- the forced write is on record (#2928) ---------------------------------------------


def test_a_forced_launch_is_recorded_before_the_runner_starts(world, monkeypatch):
    save_attachment("pb-uat", world.hdb)
    seen: list[list[dict]] = []

    class _Recording(_Popen):
        def __init__(self, argv, **kw) -> None:
            dest = backfill_remote.forced_destination(world.paths, "pb-uat", WORKER, "uat-box:6055")
            seen.append(backfill_audit.read(backfill_audit.path_for(dest.state_dir)))
            super().__init__(argv, **kw)

    run_, _ = _launch(world, monkeypatch, force=True, popen=_Recording)
    [entry] = seen[0]
    assert run_.audit == backfill_audit.path_for(run_.state_dir)
    assert entry["event"] == "override" and entry["override"] == "any-writer"
    assert entry["reason"] == "approved by the desk"
    assert entry["run"] == run_.run_id and entry["log"] == str(run_.log)
    assert entry["writer"] == "uat-box:6055"
    # the run's --on-conflict is part of the command: rerun without it, the run differs (#3249)
    assert entry["command"].endswith("--writer uat-box:6055 --mode run --from "
                                     f"{FROM.isoformat()} --to {TO.isoformat()} "
                                     "--source-version v1 --on-conflict append "
                                     "--override any-writer")  # fmt: skip
    assert entry["bounds"] == {
        "last_writable_date": "2026-09-13", "writes_stop_at": None, "eod_fence_bypassed": True,
    }  # fmt: skip
    assert entry["operator"] and entry["host"]


def test_a_forced_launch_that_cannot_be_recorded_starts_nothing(world, monkeypatch):
    save_attachment("pb-uat", world.hdb)
    _Popen.argv = []

    def _unwritable(path, lines):
        raise OSError("read-only file system")

    monkeypatch.setattr(backfill_audit, "_append", _unwritable)
    with pytest.raises(UqsError, match="could not record the override .* nothing was started"):
        _launch(world, monkeypatch, force=True)
    assert _Popen.argv == [], "the runner was started without its record"


def test_a_forced_launch_without_a_reason_is_refused(world, monkeypatch):
    save_attachment("pb-uat", world.hdb)
    _Popen.argv = []
    with pytest.raises(UqsError, match="--override any-writer needs a --reason"):
        _launch(world, monkeypatch, force=True, reason="")
    assert _Popen.argv == []


def test_a_checked_remote_launch_writes_no_override_record(world, monkeypatch):
    run_, _ = _launch(world, monkeypatch)
    assert run_.audit is None
    assert not backfill_audit.path_for(run_.state_dir).exists()


def test_attachment_show_lists_the_forced_write(world, monkeypatch):
    """`uqs job attachment show` reads the attachment's record: a forced run's is filed under
    the writer, apart from the pinned destination's, and is listed all the same."""
    save_attachment("pb-uat", world.hdb)
    run_, _ = _launch(world, monkeypatch, force=True)
    record, found = backfill_audit.of_attachment(world.paths, "pb-uat")
    assert [e["run"] for e in found] == [run_.run_id]
    assert record is not None
    [line] = backfill_audit.lines_of(found)
    assert "OVERRIDE any-writer" in line and "reason: approved by the desk" in line


def test_attachment_show_lists_the_forced_write_of_an_attachment_with_no_pinned_hdb(
    world, monkeypatch
):
    save_attachment("pb-uat", world.hdb, state="applied", pin=False)
    run_, _ = _launch(world, monkeypatch, force=True)
    record, found = backfill_audit.of_attachment(world.paths, "pb-uat")
    assert record == run_.audit
    assert [e["override"] for e in found] == ["any-writer"]


def test_another_attachments_forced_write_is_not_listed(world, monkeypatch):
    save_attachment("pb-uat", world.hdb)
    _launch(world, monkeypatch, force=True)
    save_attachment("pb", world.hdb)
    assert backfill_audit.of_attachment(world.paths, "pb") == (
        backfill_audit.path_for(attached.state_dir_of(world.paths, "pb")),
        [],
    )


def test_a_remote_launch_on_a_busy_attachment_is_told_to_run_again(world, monkeypatch):
    """#2932: not detach's wording, and not `uqs job backfill ... --wait`, the command refused."""
    save_attachment("pb-uat", world.hdb)
    from uqs.attach import backfill_owner
    from uqs.stack import backfill_status

    backfill_owner.claim("pb-uat", "other_worker", os.getpid(), "abc")
    # alive: the Popen double below would answer liveness's own `ps`
    monkeypatch.setattr(backfill_status, "process_gone", lambda *a: False)
    with pytest.raises(UqsError, match=r"`uqs job runs stop other_worker --attachment pb-uat` "
                       r"stops it\), then run this backfill again\."):  # fmt: skip
        _launch(world, monkeypatch, force=True)


def test_a_launch_removes_a_stop_request_an_earlier_process_of_its_pid_left(world, monkeypatch):
    """#2930: `<worker>.<pid>.stop` left by a run that ended without reading it would stop the
    next run given the same pid before its first window; nobody can have asked the new run to
    stop before the launcher hands its pid out, so what is there is stale."""
    from uqs.attach import backfill_run

    save_attachment("pb-uat", world.hdb)
    dest = attached.resolve(world.paths, "pb-uat", WORKER, on_this_machine=False)
    left = backfill_run.stop_file_for(dest.state_dir, WORKER, 4242)  # _Popen's pid
    other = backfill_run.stop_file_for(dest.state_dir, WORKER, 4343)
    left.parent.mkdir(parents=True, exist_ok=True)
    left.touch()
    other.touch()
    run_, _ = _launch(world, monkeypatch)
    assert run_.state_dir == dest.state_dir
    assert not left.exists(), "the leftover for this pid stops nothing now"
    assert other.exists(), "another pid's request is not this launch's to remove"


def test_a_remote_launch_names_its_worker_in_its_stop_file(world, monkeypatch):
    """`launch_remote` built Launched without its worker: its stop_file was `.<pid>.stop`."""
    save_attachment("pb-uat", world.hdb)
    run_, _ = _launch(world, monkeypatch)
    assert run_.worker == WORKER
    assert run_.stop_file.name == f"{WORKER}.4242.stop"


@pytest.mark.parametrize("force", [False, True])
def test_runs_show_re_runs_a_writer_run_through_its_writer(world, monkeypatch, force):
    """#2950: the re-run `job runs show` printed had no --writer, so it took the local
    attached path, which refuses an HDB that is not on this machine - or writes one that is
    directly, past the receiver."""
    from uqs.stack import rerun as stack_rerun

    save_attachment("pb-uat", world.hdb)
    run_, _ = _launch(world, monkeypatch, force=force)
    row = {
        "worker": WORKER, "range_from": "2026-09-13T00:00:00.000000000",
        "range_to": "2026-09-14T00:00:00.000000000", "source_version": "v1",
        "host": socket.gethostname().upper(), "pid": 4242, "started_at": "2999-01-01T00:00:00",
    }  # fmt: skip
    noted = backfill_remote.writer_of(run_.state_dir, row)
    command = stack_rerun.rerun_command(row, "pb-uat", noted)
    assert command is not None and command.endswith(
        "--attachment pb-uat --writer uat-box:6055" + (" --override any-writer" if force else "")
    ), command
    assert backfill_remote.writer_of(run_.state_dir, row | {"pid": 4343}) is None
    earlier = row | {"started_at": "2000-01-01T00:00:00"}
    assert backfill_remote.writer_of(run_.state_dir, earlier) is None, "an earlier run, same pid"


def test_a_runner_that_opens_its_run_at_once_keeps_its_writer(world, monkeypatch):
    """The note was stamped after Popen, but must not be later than the run's own
    start: a runner that opened its run before uqs reached note_writer read as one
    that wrote directly, and its rerun lost --writer (#3398)."""
    opened: list[str] = []

    class _Prompt(_Popen):
        def __init__(self, argv, **kw) -> None:
            super().__init__(argv, **kw)
            opened.append(datetime.now(UTC).replace(tzinfo=None).isoformat())

    save_attachment("pb-uat", world.hdb)
    run_, _ = _launch(world, monkeypatch, popen=_Prompt)
    row = {"host": socket.gethostname(), "pid": 4242, "started_at": opened[0]}
    noted = backfill_remote.writer_of(run_.state_dir, row)
    assert noted is not None and noted["writer"] == "uat-box:6055"


def test_an_interrupt_before_the_claim_stops_the_remote_runner(world, monkeypatch):
    """#3253: as on the local path, a Ctrl-C between the runner's start and its claim
    left a runner nothing owned; it is now stopped before the interrupt goes on."""
    stopped: list[bool] = []

    class _Runner(_Popen):
        def poll(self):
            return 0 if stopped else None

        def terminate(self):
            stopped.append(True)

        def wait(self, timeout=None):
            return 0

    def interrupted(*a, **k):
        raise KeyboardInterrupt

    save_attachment("pb-uat", world.hdb)
    monkeypatch.setattr(backfill_remote, "note_writer", interrupted)
    with pytest.raises(KeyboardInterrupt):
        _launch(world, monkeypatch, popen=_Runner)
    assert stopped == [True]
