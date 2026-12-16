"""`uqs job progress`: folding job_metrics rows (#3602)."""

from __future__ import annotations

from datetime import UTC, datetime

import pytest
from typer.testing import CliRunner

from uqs.paths import UqsError
from uqs.stack import job_progress

NOW = datetime(2026, 9, 10, 12, 0, 0, tzinfo=UTC)
BEAT = NOW.timestamp() - job_progress.Q_EPOCH_SECONDS - 90  # a worker last seen 90s ago


def row(t, name, delta, current, item="", run=1, job="demo_deals_backfill"):
    return {
        "time": t,
        "job": job,
        "run_id": run,
        "name": name,
        "item": item,
        "delta": delta,
        "current": current,
    }


ROWS = [
    row("2026-09-10T11:50:00", "windows_planned", None, 5.0),
    row("2026-09-10T11:51:00", "windows_completed", 1.0, 1.0),
    row("2026-09-10T11:52:00", "windows_completed", 1.0, 2.0),
    row("2026-09-10T11:52:00", "markout_excluded", 3.0, 3.0, item="no_route"),
    row("2026-09-10T11:52:00", "last_beat", None, BEAT),
    row("2026-09-10T10:00:00", "windows_completed", 4.0, 4.0, run=0),
]


def test_fold_reads_the_latest_run_and_sums_deltas_for_the_rate():
    (rec,) = job_progress.fold(ROWS, 3600.0, NOW)
    assert rec["run_id"] == 1
    assert rec["counters"] == {"windows_completed": 2.0}
    assert rec["windows_left"] == 3.0
    assert rec["items"] == {"markout_excluded": {"no_route": 3.0}}
    assert rec["rates_per_second"]["windows_completed"] == pytest.approx(6.0 / 3600)
    assert rec["last_beat_age_seconds"] == pytest.approx(90.0)


def test_query_names_the_job_and_refuses_anything_that_is_not_one():
    assert job_progress.query("j_1", 3661).endswith("time>.z.p-0D01:01:01,job=`j_1")
    with pytest.raises(UqsError, match="not a job name"):
        job_progress.query('j; system "x"', 60)


def test_the_command_prints_and_returns_json(monkeypatch):
    from uqs.cli import entry
    from uqs.cli.job import progress

    monkeypatch.setattr(progress, "_proc_port", lambda *_: 1)
    monkeypatch.setattr(progress.runtime, "query", lambda *a, **k: ROWS)
    monkeypatch.setattr(progress, "q_password", lambda _: "x")
    out = CliRunner().invoke(entry.app, ["job", "progress", "--json"])
    assert out.exit_code == 0, out.output
    assert '"windows_left": 3.0' in out.stdout
    text = CliRunner().invoke(entry.app, ["job", "progress"])
    assert text.exit_code == 0 and "windows left: 3" in text.output
