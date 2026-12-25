"""`uqs job attachment status`: what an attached run left behind, read back (#1454).

No process is started: the files a run leaves - its log's closing RESULT line and the owner
record in the attachment's folder - are written by hand, and the listing must tell written
from queryable, running from dead, and say what to do next.
"""

from __future__ import annotations

import json
import os
import subprocess

import pytest
from attach_backfill_support import UQF_ROOT
from typer.testing import CliRunner

from uqs import cli
from uqs.attach import backfill_owner, config
from uqs.paths import paths_for_root
from uqs.stack import backfill_status, listing


@pytest.fixture
def world(monkeypatch, tmp_path):
    monkeypatch.setenv(config.ATTACH_DIR_ENV, str(tmp_path / "attachments"))
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "status"))
    return type("W", (), {"status": tmp_path / "status", "paths": paths_for_root(UQF_ROOT)})


def leave(world, attachment: str, identity: str, result: dict | None, *, stamp: str = "a"):
    state = world.status / "attached" / f"{attachment}-{identity}"
    (state / "logs").mkdir(parents=True, exist_ok=True)
    body = "2026.10.16D12:00:00|INFO|w|something\n"
    if result is not None:
        body += "RESULT " + json.dumps(result) + "\n"
    (state / "logs" / f"w-{stamp}.log").write_text(body)
    return state


def test_nothing_run_lists_nothing(world):
    assert backfill_status.rows(world.paths) == []


def test_written_and_queryable_are_told_apart(world):
    leave(
        world,
        "pb-uat",
        "abc123",
        {
            "worker": "w",
            "state": "completed",
            "outcome": "queryable",
            "queryable": True,
            "failed_readers": [],
        },
    )
    leave(
        world,
        "pb-prod",
        "def456",
        {
            "worker": "w",
            "state": "completed",
            "outcome": "written_not_queryable",
            "queryable": False,
            "failed_readers": ["hdb1: cannot connect"],
        },
    )
    rows = {r["attachment"]: r for r in backfill_status.rows(world.paths)}
    assert (rows["pb-uat"]["outcome"], rows["pb-uat"]["queryable"]) == ("queryable", True)
    bad = rows["pb-prod"]
    assert (bad["outcome"], bad["queryable"]) == ("written_not_queryable", False)
    assert "NOT queryable" in bad["detail"] and "re-run the same command" in bad["detail"]
    assert "hdb1: cannot connect" in bad["detail"], "the failure is named, not just counted"
    assert bad["destination"] == "def456" and bad["worker"] == "w"


def test_a_run_that_left_no_outcome_says_it_died(world):
    leave(world, "pb-uat", "abc123", None)
    (row,) = backfill_status.rows(world.paths)
    assert row["state"] == "no outcome" and "died or was killed" in row["detail"]


def test_a_failed_run_carries_its_error(world):
    leave(
        world,
        "pb-uat",
        "abc123",
        {
            "worker": "w",
            "state": "failed",
            "outcome": "failed",
            "error": "hdb_scoped: the fence began",
            "queryable": False,
        },
    )
    (row,) = backfill_status.rows(world.paths)
    assert row["state"] == "failed" and row["detail"] == "hdb_scoped: the fence began"


def test_a_live_owner_record_makes_the_run_running(world):
    leave(world, "pb-uat", "abc123", {"worker": "w", "state": "completed", "outcome": "queryable"})
    backfill_owner.claim("pb-uat", "w", os.getpid(), "abc123")
    (row,) = backfill_status.rows(world.paths)
    assert (
        row["state"] == "running" and row["outcome"] == "" and f"pid {os.getpid()}" in row["detail"]
    )
    gone = subprocess.Popen(["true"])
    gone.wait()
    backfill_owner.claim("pb-uat", "w", gone.pid, "abc123")
    (row,) = backfill_status.rows(world.paths)
    assert row["state"] == "completed", "a dead owner is not running"


def test_an_unreadable_owner_record_is_running_as_the_guard_counts_it(world):
    """#3612: status said "died, re-run it" for a record the guard refuses a re-run
    over, because the two read the owner records by different rules."""
    leave(world, "pb-uat", "abc123", None)
    record = backfill_owner.owner_file("pb-uat", "w")
    record.parent.mkdir(parents=True)
    record.write_text("{not json")
    assert [r["worker"] for r in backfill_owner.active("pb-uat")] == ["w"]
    (row,) = backfill_status.rows(world.paths)
    assert row["state"] == "running", row
    assert "unreadable" in row["detail"] and str(record) in row["detail"]


def test_the_latest_log_of_a_destination_is_the_one_shown(world):
    state = leave(
        world, "pb-uat", "abc123", {"worker": "w", "state": "failed", "outcome": "failed"}
    )
    old = next((state / "logs").glob("*.log"))
    os.utime(old, (1, 1))
    leave(
        world,
        "pb-uat",
        "abc123",
        {"worker": "w", "state": "completed", "outcome": "queryable", "queryable": True},
        stamp="b",
    )
    (row,) = backfill_status.rows(world.paths)
    assert row["outcome"] == "queryable"


def test_list_backfills_is_a_listable_kind_and_prints(world):
    assert "backfills" in listing.LISTABLE_KINDS
    leave(
        world,
        "pb-uat",
        "abc123",
        {"worker": "w", "state": "completed", "outcome": "queryable", "queryable": True},
    )
    result = CliRunner().invoke(
        cli.app, ["job", "attachment", "status"], catch_exceptions=False, env={"COLUMNS": "260"}
    )
    assert result.exit_code == 0
    assert "pb-uat" in result.output and "queryable" in result.output


def test_each_worker_of_a_destination_has_its_own_row(world):
    """STACKA-17: one row per destination showed only the newest worker's outcome, so
    another worker's failure to the same destination was hidden."""
    state = world.status / "attached" / "pb-uat-abc123def456" / "logs"
    state.mkdir(parents=True)
    failed = {
        "worker": "fills_backfill",
        "state": "failed",
        "outcome": "failed",
        "error": "refused",
    }
    done = {"worker": "orders_backfill", "state": "completed", "outcome": "queryable"}
    (state / "fills_backfill-20261205T100000000000.log").write_text(
        f"RESULT {json.dumps(failed)}\n"
    )
    (state / "orders_backfill-20261205T110000000000.log").write_text(f"RESULT {json.dumps(done)}\n")
    os.utime(state / "fills_backfill-20261205T100000000000.log", (1, 1))
    got = {r["worker"]: (r["destination"], r["state"]) for r in backfill_status.rows(world.paths)}
    assert got == {
        "fills_backfill": ("abc123def456", "failed"),
        "orders_backfill": ("abc123def456", "completed"),
    }


def test_the_newest_log_is_found_by_its_stamp_not_its_mtime(world):
    """GROWTH3-5: the newest log is read off the stamp in its name, so status does not
    stat every log an attachment ever wrote - an older run touched since is not newer."""
    state = leave(
        world, "pb-uat", "abc123", {"worker": "w", "state": "failed", "outcome": "failed"}
    )
    leave(
        world,
        "pb-uat",
        "abc123",
        {"worker": "w", "state": "completed", "outcome": "queryable", "queryable": True},
        stamp="b",
    )
    os.utime(state / "logs" / "w-b.log", (1, 1))
    (row,) = backfill_status.rows(world.paths)
    assert row["outcome"] == "queryable"


def test_a_receivers_own_log_is_no_run(world):
    """A receiver has no RESULT line, so one stopped the normal way read "the run died or was
    killed; re-run the same command" for good - and nothing re-runs a receiver."""
    state = leave(world, "pb-uat", "abc123", {"worker": "w", "state": "completed"})
    (state / "logs" / "demo_deals.receiver-20261224T120000000000.log").write_text("served\n")
    assert [r["worker"] for r in backfill_status.rows(world.paths)] == ["w"]
