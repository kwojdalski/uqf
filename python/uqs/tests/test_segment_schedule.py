"""The scheduled daily refit of flow segmentation (#3056): declared, admitted by `uqs cron`
and runnable - all without a stack. What the refit does when it runs is q's, and held in
tests/q/test_hdb_flow_segment_backfill.q (a thin fit window is held back and stores no model)
and tests/q/test_flow_segment_live.q (the live job picks the newest model up)."""

from __future__ import annotations

from datetime import UTC, datetime
from pathlib import Path

from uqs.cli.cron.cron import parse_run
from uqs.cli.segment import schedule as refit
from uqs.cron import check, entries
from uqs.cron import schedule as cron_schedule
from uqs.model.jobs import job_rows

REPO = Path(__file__).resolve().parents[3]


def test_the_refit_runs_daily_at_the_declared_time():
    e = refit.entry()
    runs = cron_schedule.next_runs(e.parsed, e.tz, datetime(2026, 11, 29, 12, 0, tzinfo=UTC), 3)
    assert [r.isoformat() for r in runs] == [
        "2026-11-30T01:30:00+00:00",
        "2026-12-01T01:30:00+00:00",
        "2026-12-02T01:30:00+00:00",
    ], "a run each day, a day apart"


def test_the_entry_is_one_cron_add_would_admit():
    e = refit.entry()
    parsed = parse_run(e.args)
    assert parsed.path == check.BACKFILL and parsed.job == "hdb_flow_segment_backfill"
    assert {"--last", "--source-version"} <= parsed.given, (
        "a range and a version, as a backfill needs"
    )
    rows = job_rows(REPO)
    assert any(r["job"] == "hdb_flow_segment_backfill" and r["kind"] == "backfill" for r in rows)
    check.refuse_unschedulable(parsed, rows, [])  # raises UqsError when cron would refuse it


def test_the_entry_survives_a_round_trip_through_the_entries_file(tmp_path):
    e = refit.entry()
    entries.save({e.name: e}, tmp_path)
    assert entries.load(tmp_path) == {e.name: e}


def test_the_guide_prints_the_command_this_module_declares():
    guide = (REPO / "docs/guides/flow-segmentation.md").read_text()
    assert refit.add_command() in guide, "the guide's `uqs cron add` line is the declaration"


class _Launched(Exception):
    """Raised where the backfill would start its worker: every check before it passed."""


def test_every_backfill_the_guide_prints_runs_as_typed(monkeypatch):
    """The guide's backfill lines were refused as written - no --source-version for
    workers that declare no default, and one without the runtime that holds its worker
    (#3063). Each is run through the CLI up to the point it would start the worker."""
    import shlex
    import sys

    from typer.testing import CliRunner

    from uqs import cli
    from uqs.cli.job import backfill as job_backfill

    def launched(*_args, **_kwargs):
        raise _Launched

    monkeypatch.setattr(job_backfill.stack_backfill, "start", launched)
    monkeypatch.setattr(job_backfill.stack_once, "refuse_if_running", lambda *a, **k: None)
    guide = (REPO / "docs/guides/flow-segmentation.md").read_text()
    lines = [  # the `uqs cron add` line is the refit's, held above
        ln
        for ln in guide.splitlines()
        if ln.startswith("uqs ") and " job backfill " in ln and not ln.startswith("uqs cron")
    ]
    assert len(lines) == 2, lines
    for line in lines:
        argv = shlex.split(line)[1:]
        monkeypatch.setattr(sys, "argv", ["uqs", *argv])
        result = CliRunner().invoke(cli.app, argv)
        assert isinstance(result.exception, _Launched), (line, result.output)
