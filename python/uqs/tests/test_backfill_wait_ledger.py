"""`uqs job backfill --wait` when a later run of the worker has rewritten its status file (X01).

The status file is one per process and every run rewrites it. A run whose file the next run
overwrote before the waiter looked is read from the run ledger, which keeps every run - not
taken for abandoned because "its process exited without recording an outcome".
"""

from __future__ import annotations

import json
import os
import socket
from datetime import UTC, datetime, timedelta

import pytest

from uqs import paths as stack_paths
from uqs.paths import UqsError
from uqs.stack import backfill_wait, runs

FROM = datetime(2026, 9, 13, tzinfo=UTC)
TO = datetime(2026, 9, 15, tzinfo=UTC)
LAUNCH = datetime(2026, 10, 4, 12, 0, tzinfo=UTC)


def _next_runs_file(tmp_path) -> None:
    """The file as run B (2026-09-15..17) left it, written after A's launch."""
    body = {
        "worker": "demo_deals_backfill",
        "instance_id": "deals_backfill1",
        "state": "completed",
        "source_version": "v1",
        "range_from": "2026-09-15T00:00:00.000000000",
        "range_to": "2026-09-17T00:00:00.000000000",
        "updated_at": "2026-10-04T12:05:00.000000000",
        "run_id": "r-2026-09-15",
        "pid": os.getpid(),
        "host": socket.gethostname().lower(),
        "error": "",
    }
    (tmp_path / "airflow_status_deals_backfill1.txt").write_text(json.dumps(body))


def _row(**over) -> dict:
    row = {
        "run_id": "a-run",
        "process": "deals_backfill1",
        "source_version": "v1",
        "status": "completed",
        "range_from": "2026-09-13T00:00:00.000000000",
        "range_to": "2026-09-15T00:00:00.000000000",
        "width": "1D00:00:00.000000000",
        "windows_planned": 2,
        "windows_completed": 2,
        "windows_failed": 0,
        "started_at": "2026-10-04T12:00:03.000000000",
    }
    return {**row, **over}


def _wait(tmp_path, monkeypatch, rows):
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    monkeypatch.setattr(runs, "history", lambda paths, **_k: rows)
    _next_runs_file(tmp_path)
    return backfill_wait.wait_for_outcome(
        stack_paths.default_paths(), "deals_backfill1", "v1", FROM, TO, LAUNCH,
        sleep=lambda _s: (_ for _ in ()).throw(AssertionError("polled on")),
        now=lambda: LAUNCH + timedelta(minutes=10), is_up=lambda: False,
    )  # fmt: skip


def test_a_run_whose_file_the_next_run_overwrote_is_read_from_the_ledger(tmp_path, monkeypatch):
    other = _row(run_id="b-run", range_from="2026-09-15T00:00:00.000000000",
                 range_to="2026-09-17T00:00:00.000000000")  # fmt: skip
    assert _wait(tmp_path, monkeypatch, [other, _row()]) == ("completed", 0, "")


@pytest.mark.parametrize(
    "over",
    [
        {"status": "idle", "windows_planned": 0, "windows_completed": 0},
        {"status": "stopped", "windows_completed": 1},
        {"status": "failed", "windows_completed": 1, "windows_failed": 1},
        {"status": "completed", "windows_planned": 1, "windows_completed": 1},  # a clipped plan
        {"status": "running", "windows_planned": None, "windows_completed": None},
    ],
)
def test_a_ledger_that_cannot_show_the_range_covered_is_never_a_success(
    tmp_path, monkeypatch, over
):
    state, code, error = _wait(tmp_path, monkeypatch, [_row(**over)])
    assert (state, code) == ("superseded", 1)
    assert "superseded by run r-2026-09-15" in error
    assert f"outcome per the ledger: {over['status']}" in error


def test_a_ledger_with_no_such_run_leaves_the_files_rules_in_force(tmp_path, monkeypatch):
    """A run before this launch, or of another range, is not this one's."""
    early = _row(started_at="2026-10-04T11:00:00.000000000")
    elsewhere = _row(range_to="2026-09-16T00:00:00.000000000")
    state, code, error = _wait(tmp_path, monkeypatch, [early, elsewhere])
    assert (state, code) == ("abandoned", 1)
    assert "without recording an outcome" in error


def test_an_unreadable_ledger_leaves_the_files_rules_in_force(tmp_path, monkeypatch):
    def broken(*_a, **_k):
        raise UqsError("reading the run ledger failed")

    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    monkeypatch.setattr(runs, "history", broken)
    _next_runs_file(tmp_path)
    got = backfill_wait.wait_for_outcome(
        stack_paths.default_paths(), "deals_backfill1", "v1", FROM, TO, LAUNCH,
        sleep=lambda _s: None, now=lambda: LAUNCH + timedelta(minutes=10), is_up=lambda: False,
    )  # fmt: skip
    assert got[:2] == ("abandoned", 1)


def test_a_range_not_a_whole_number_of_widths_is_fully_run_when_the_last_window_is_short():
    to = FROM + timedelta(days=2, hours=12)  # U3: three windows of 1D, the last half-width
    assert backfill_wait._fully_run(_row(windows_planned=3, windows_completed=3), FROM, to)
    assert not backfill_wait._fully_run(_row(windows_planned=2, windows_completed=2), FROM, to)
