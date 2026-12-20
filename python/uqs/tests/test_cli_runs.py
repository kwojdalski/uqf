"""`uqs job runs` at the CLI: what each command prints for what stack/runs.py returns.

stack/runs.py itself is tested against a real ledger in test_runs.py, which
needs q; these need none.
"""

from __future__ import annotations

import json

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.job import runs as cli_runs
from uqs.cli.job import runs_window
from uqs.paths import UqsError
from uqs.stack import rerun as stack_rerun
from uqs.stack import runs as stack_runs

runner = CliRunner()


@pytest.mark.parametrize(
    ("upgraded", "state", "said"),
    [
        (3, "current", "upgraded 3 run(s)"),
        (0, "current", "already current"),
        (0, "absent", "no run ledger here yet"),
    ],
)
@pytest.mark.parametrize("dry_run", [[], ["--dry-run"]])
def test_migrate_says_what_it_did(monkeypatch, upgraded, state, said, dry_run):
    """#3248: with no ledger at all, `upgrade` said it was "already current"."""
    monkeypatch.setattr(stack_runs, "migrate", lambda paths, dry_run=False: upgraded)
    monkeypatch.setattr(stack_runs, "migration_plan", lambda paths: {"state": state})
    result = runner.invoke(cli.app, ["job", "runs", "upgrade", *dry_run])
    assert result.exit_code == 0, result.output
    if dry_run and state == "current":
        said = f"would upgrade {upgraded} run(s)"
    assert said in result.output
    if dry_run:  # cli.md: an empty dry run ends "...and there is nothing to do."
        empty = upgraded == 0
        assert ("and there is nothing to do." in result.output) is empty
        assert ("Run it again" in result.output) is not empty


def test_a_migrate_refusal_exits_one(monkeypatch):
    def refuse(paths, dry_run=False):
        raise UqsError("not ours to rewrite")

    monkeypatch.setattr(stack_runs, "migrate", refuse)
    assert runner.invoke(cli.app, ["job", "runs", "upgrade"]).exit_code == 1


@pytest.mark.parametrize(
    ("value", "shown"),
    [(None, ""), (3, "3"), (12345678, "12345678"), ("demo_deals", "demo_deals")],
)
def test_a_cell_shows_counts_as_whole_numbers_and_nulls_as_blank(value, shown):
    """Counts reach Python as the ints the ledger holds, and a run that never
    finished as null (#2861)."""
    assert cli_runs._cell(value) == shown


def test_list_shows_each_runs_range_and_counts(monkeypatch):
    row = {
        "run_id": "0a1b2c3d-0000-0000-0000-000000000000",
        "worker": "demo_deals_backfill",
        "dataset": "demo_deals",
        "status": "completed",
        "range_from": "2026-09-13T00:00:00.000000000",
        "range_to": "2026-09-15T00:00:00.000000000",
        "width": "1D00:00:00.000000000",
        "windows_planned": 2,
        "windows_completed": 2,
        "windows_failed": 0,
        "rows_published": 12345678,
    }
    monkeypatch.setattr(stack_runs, "history", lambda paths: [row])
    result = runner.invoke(cli.app, ["job", "runs", "list"], env={"COLUMNS": "400"})
    assert result.exit_code == 0, result.output
    assert "demo_deals_backfill" in result.output
    assert "12345678" in result.output


@pytest.mark.parametrize("blank", [None, ""])
def test_a_run_with_no_recorded_range_meets_no_window(blank):
    """KDB-X's `.j.j` writes a null timestamp as "", PeachQ's as null: a
    rangeless run is left out of a filtered list, not an error about the
    user's input (#2471)."""
    from uqs import timerange

    window = timerange.resolve(None, None, None, "7d", open_ended=True)
    rangeless = {"run_id": "a", "range_from": blank, "range_to": blank}
    ranged = {
        "run_id": "b",
        "range_from": "2000-01-01T00:00:00.000000000",
        "range_to": "2100-01-01T00:00:00.000000000",
    }
    assert [r["run_id"] for r in (rangeless, ranged) if runs_window.overlaps(r, window)] == ["b"]


@pytest.mark.parametrize(
    ("window_from", "window_to", "meets"),
    [
        # the run is [06:30:00.123456789, 06:30:00.500000001)
        ("2026-09-13T06:30:00.123456", "2026-09-13T06:30:00.123457", True),
        ("2026-09-13T06:00:00", "2026-09-13T06:30:00.123456", False),
        ("2026-09-13T06:30:00.500001", "2026-09-13T07:00:00", False),
        ("2026-09-13T06:30:00.500000", "2026-09-13T07:00:00", True),
    ],
)
def test_a_nanosecond_run_range_is_filtered_not_refused(window_from, window_to, meets):
    """A ledger bound can carry nine digits (#1253). It was parsed with the
    parser for an operator's own --from, which refuses that, so any filter
    failed the whole list over one such run, naming an option nobody gave
    (#2864). Read to the nanosecond, the overlap is exact."""
    from uqs import timerange

    window = timerange.resolve(window_from, window_to, None, None, open_ended=True)
    run = {
        "range_from": "2026-09-13T06:30:00.123456789",
        "range_to": "2026-09-13T06:30:00.500000001",
    }
    assert runs_window.overlaps(run, window) is meets


# --- what to do next, from `uqs job runs show` (#636) -----------------------------

_FAILED_RUN = {
    "run_id": "0a1b2c3d-0000-0000-0000-000000000000",
    "worker": "demo_deals_backfill",
    "process": "deals_backfill1",
    "dataset": "demo_deals",
    "source_version": "v1",
    "status": "failed",
    "range_from": "2026-09-13T00:00:00.000000000",
    "range_to": "2026-09-15T00:00:00.000000000",
}


def test_the_rerun_command_is_one_the_cli_accepts():
    """The ledger spells nanoseconds, which fromisoformat refuses: printed
    as-is, the command would fail when pasted."""
    from uqs import timerange

    command = stack_rerun.rerun_command(_FAILED_RUN)
    assert command == (
        "uqs job backfill demo_deals_backfill --from 2026-09-13T00:00:00 "
        "--to 2026-09-15T00:00:00 --source-version v1"
    )
    for bound in (command.split("--from ")[1].split()[0], command.split("--to ")[1].split()[0]):
        timerange.parse_bound("--from", bound)


def test_a_sub_second_bound_keeps_every_digit_as_a_q_literal():
    from uqs import timerange

    run = {**_FAILED_RUN, "range_from": "2026-09-13T06:30:00.123456000"}
    command = stack_rerun.rerun_command(run)
    assert command is not None
    assert "--from 2026.09.13D06:30:00.123456000" in command
    parsed = timerange.parse_bound("--from", "2026.09.13D06:30:00.123456000")
    assert parsed.microsecond == 123456


@pytest.mark.parametrize(
    ("ledger", "upper", "bound"),
    [
        # A whole microsecond is printed as it is, whichever end it bounds.
        ("2026-09-13T06:30:00.123456000", False, "2026.09.13D06:30:00.123456000"),
        ("2026-09-13T06:30:00.123456000", True, "2026.09.13D06:30:00.123456000"),
        ("2026-09-13T06:30:00.000000000", True, "2026-09-13T06:30:00"),
        # Finer than that (#1253): a start rounds down, an end up.
        ("2026-09-13T06:30:00.123456789", False, "2026.09.13D06:30:00.123456000"),
        ("2026-09-13T06:30:00.123456001", True, "2026.09.13D06:30:00.123457000"),
        ("2026-09-13T06:30:00.000000001", False, "2026-09-13T06:30:00"),
        ("2026-09-13T06:30:59.999999999", True, "2026-09-13T06:31:00"),
    ],
)
def test_a_bound_is_rounded_outwards_to_the_microsecond(ledger, upper, bound):
    from uqs import timerange

    assert stack_rerun.as_bound(ledger, upper=upper) == bound
    timerange.parse_bound("--to" if upper else "--from", bound)


def test_a_nanosecond_run_range_reruns_over_a_range_that_covers_it():
    run = {
        **_FAILED_RUN,
        "range_from": "2026-09-13T06:30:00.123456789",
        "range_to": "2026-09-13T07:30:00.987654321",
    }
    command = stack_rerun.rerun_command(run)
    assert command is not None
    assert "--from 2026.09.13D06:30:00.123456000 --to 2026.09.13D07:30:00.987655000" in command


def test_no_rerun_command_without_a_recorded_range():
    """A run begun before the ledger recorded ranges cannot be re-run from its row."""
    assert stack_rerun.rerun_command({**_FAILED_RUN, "range_from": None}) is None


def test_show_prints_the_logs_and_the_command_that_resumes(monkeypatch):
    monkeypatch.setattr(stack_runs, "show", lambda paths, run_id: ([_FAILED_RUN], []))
    result = runner.invoke(
        cli.app, ["job", "runs", "show", _FAILED_RUN["run_id"]], env={"COLUMNS": "400"}
    )
    assert result.exit_code == 0, result.output
    assert "uqs logs deals_backfill1 --level ERROR" in result.output
    assert "err_deals_backfill1.log" in result.output
    assert "uqs job backfill demo_deals_backfill --from 2026-09-13T00:00:00" in result.output
    assert "resumes rather than repeats" in result.output


def test_show_says_so_when_the_run_had_no_torq_process(monkeypatch):
    run = {**_FAILED_RUN, "process": ""}
    monkeypatch.setattr(stack_runs, "show", lambda paths, run_id: ([run], []))
    result = runner.invoke(cli.app, ["job", "runs", "show", run["run_id"]], env={"COLUMNS": "400"})
    assert result.exit_code == 0, result.output
    assert "recorded no TorQ process" in result.output


def test_a_fixture_runs_rerun_asks_for_the_fixture_again():
    """#1082: a run on a fixture records `v1~fixture`, which --source-version refuses;
    the command names the release and passes --fixture instead."""
    command = stack_rerun.rerun_command({**_FAILED_RUN, "source_version": "v1~fixture"})
    assert command is not None
    assert command.endswith("--source-version v1 --fixture")


def test_a_revised_runs_rerun_names_only_the_release():
    """#1097: a run records `v1@r2` - the worker's revision is its own, so the
    command names the release, and the fixture when it was one."""
    for recorded, tail in (
        ("v1@r2", "--source-version v1"),
        ("v1@r2~fixture", "--source-version v1 --fixture"),
    ):
        command = stack_rerun.rerun_command({**_FAILED_RUN, "source_version": recorded})
        assert command is not None
        assert command.endswith(tail), command


def test_a_dry_run_upgrade_counts_and_says_so(monkeypatch):
    """`uqs job runs upgrade --dry-run` (#1732)."""
    seen = {}

    def migrate(paths, dry_run=False):
        seen["dry_run"] = dry_run
        return 2

    monkeypatch.setattr(stack_runs, "migrate", migrate)
    result = runner.invoke(cli.app, ["job", "runs", "upgrade", "-n"])
    assert result.exit_code == 0, result.output
    assert seen == {"dry_run": True} and "would upgrade 2 run(s)" in result.output


def test_the_dry_run_prints_what_q_planned_and_never_applies(monkeypatch):
    calls = []

    def plan(paths, dry_run=False):
        calls.append(dry_run)
        return 4

    monkeypatch.setattr(stack_runs, "migrate", plan)
    result = runner.invoke(cli.app, ["job", "runs", "upgrade", "--dry-run"])
    assert result.exit_code == 0, result.output
    assert "would upgrade 4 run(s)" in result.output
    assert calls == [True]


def test_a_refusing_dry_run_exits_one(monkeypatch):
    def refuse(paths, dry_run=False):
        raise UqsError("migrate: etl_runs is neither the old shape nor the current one")

    monkeypatch.setattr(stack_runs, "migrate", refuse)
    result = runner.invoke(cli.app, ["job", "runs", "upgrade", "-n"])
    assert result.exit_code == 1


def test_runs_py_carries_no_schema_classification_of_its_own():
    import inspect

    src = inspect.getsource(stack_runs)
    assert "_WOULD_MIGRATE" not in src
    assert "previous_schema" not in src and "run_schema" not in src


# --- a run of separate days is not the days between them (#3481) -----------------------------

_DAYS_RUN = {
    "run_id": "d",
    "range_from": "2026-12-01T00:00:00.000000000",
    "range_to": "2026-12-04T00:00:00.000000000",
    "dates": ["2026-12-01", "2026-12-03"],
}


@pytest.mark.parametrize(
    ("day", "meets"),
    [("2026-12-01", True), ("2026-12-02", False), ("2026-12-03", True), ("2026-12-04", False)],
)
def test_a_run_of_separate_days_meets_only_its_days(day, meets):
    from uqs import timerange

    window = timerange.resolve(None, None, day, None, open_ended=True)
    assert runs_window.overlaps(_DAYS_RUN, window) is meets
    # the same span as a plain range meets every day in it
    assert runs_window.overlaps({**_DAYS_RUN, "dates": []}, window) is (day != "2026-12-04")


def test_list_json_names_the_days_a_run_ran(monkeypatch):
    monkeypatch.setattr(stack_runs, "history", lambda paths: [_DAYS_RUN])
    result = runner.invoke(cli.app, ["job", "runs", "list", "--json"])
    assert result.exit_code == 0, result.output
    assert json.loads(result.output)["runs"][0]["dates"] == ["2026-12-01", "2026-12-03"]
    result = runner.invoke(cli.app, ["job", "runs", "list", "--date", "2026-12-02", "--json"])
    assert json.loads(result.output)["runs"] == []


def test_list_limit_keeps_the_first_n_rows(monkeypatch):
    rows = [{**_DAYS_RUN, "run_id": f"r{i}"} for i in range(3)]
    monkeypatch.setattr(stack_runs, "history", lambda paths: rows)
    result = runner.invoke(cli.app, ["job", "runs", "list", "--limit", "2", "--json"])
    assert [r["run_id"] for r in json.loads(result.output)["runs"]] == ["r0", "r1"]
    assert runner.invoke(cli.app, ["job", "runs", "list", "--limit", "0"]).exit_code == 2


def test_the_dates_fact_text_is_read_as_days():
    assert stack_runs.days_of("2026.10.19 2026.11.04") == ["2026-10-19", "2026-11-04"]
    assert stack_runs.days_of("") == stack_runs.days_of(None) == []


def test_a_run_of_plant_days_meets_the_hour_before_utc_midnight():
    # a plant rolling at 21:00 UTC: day 10-09 begins 10-08 21:00, and 21:30-22:30 is in it
    from uqs import timerange

    run = {
        "range_from": "2026-10-08T21:00:00.000000000",
        "range_to": "2026-10-09T21:00:00.000000000",
        "dates": ["2026-10-09"],
    }
    window = timerange.resolve("2026-10-08T21:30:00Z", "2026-10-08T22:30:00Z", None, None)
    assert runs_window.overlaps(run, window)
    late = timerange.resolve("2026-10-09T21:30:00Z", "2026-10-09T22:30:00Z", None, None)
    assert not runs_window.overlaps(run, late)
