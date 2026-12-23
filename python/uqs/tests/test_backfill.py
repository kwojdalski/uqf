"""Tests for `uqs job backfill` and the flags it hands torq_backfill.q.

The flags reach q on a start line torq.sh builds as a string and `eval`s, so
what is refused here is as much the point as what is built.
"""

from __future__ import annotations

import json
import os
import socket
import subprocess
from datetime import UTC, datetime, timedelta

import pytest
import typer
from plain_cli import PlainRunner
from typer.testing import CliRunner

from uqs import cli
from uqs import paths as stack_paths
from uqs.cli.common import shared
from uqs.cli.fleet import cleanup as cli_cleanup
from uqs.paths import UqsError
from uqs.stack import backfill, backfill_wait, rehearsal_outcome, runtime

runner = CliRunner()

FROM = datetime(2026, 9, 13, tzinfo=UTC)
TO = datetime(2026, 9, 15, tzinfo=UTC)


def test_every_declared_worker_resolves_to_the_process_that_runs_it():
    workers = backfill.backfill_workers()
    assert workers["demo_deals_backfill"] == "deals_backfill1"
    assert len(set(workers.values())) == len(workers), "one process per worker"


def test_an_unknown_worker_is_refused_naming_the_known_ones():
    with pytest.raises(UqsError, match="known workers: .*demo_deals_backfill"):
        backfill.procname_for("nope")


def test_the_flags_carry_q_timestamps():
    """torq_backfill.q parses the bounds with "P"$."""
    flags = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)
    assert flags == [
        "-worker",
        "demo_deals_backfill",
        "-version",
        "v1",
        "-from",
        "2026.09.13D00:00:00.000000000",
        "-to",
        "2026.09.15D00:00:00.000000000",
    ]


def test_a_version_with_at_and_plus_reaches_q_and_the_refusal_names_the_character():
    """One set, declared in q: `@` and `+` pass, and a refusal says what was wrong."""
    assert "-version" in backfill.backfill_flags("demo_deals_backfill", "v1.2@rc+3", FROM, TO)
    with pytest.raises(UqsError, match=r"'v1 x' holds ' ', which is not allowed.*\.:-@\+"):
        backfill.backfill_flags("demo_deals_backfill", "v1 x", FROM, TO)


@pytest.mark.parametrize(
    ("variable", "held", "kw", "said"),
    [
        ("UQF_MODE", "run", {"mode": "plan"},
         "--mode plan would be ignored - UQF_MODE=run is exported and outranks it; "
         "unset UQF_MODE and run this again"),
        ("UQF_ON_CONFLICT", "upsert", {"on_conflict": "replace"},
         "--on-conflict replace would be ignored - UQF_ON_CONFLICT=upsert is exported and "
         "outranks it; unset UQF_ON_CONFLICT and run this again"),
        ("UQF_WINDOW_ORDER", "oldest_first", {"window_order": "newest-first"},
         "--window-order newest-first would be ignored - UQF_WINDOW_ORDER=oldest_first is "
         "exported and outranks it; unset UQF_WINDOW_ORDER and run this again"),
    ],
)  # fmt: skip
def test_a_flag_an_exported_variable_outranks_is_refused_before_a_launch(
    monkeypatch, variable, held, kw, said
):
    """#3345 ERRMSG3-2: refused only in the process's log, offering "drop the flag" -
    which makes a plan asked for a run that writes the HDB. Never offered here."""
    monkeypatch.setenv(variable, held)
    with pytest.raises(UqsError) as refused:
        backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, **kw)
    assert str(refused.value) == said
    flag, _ = next(iter(kw.items()))
    monkeypatch.setenv(variable, held.upper())  # one that agrees, in any case, is no conflict
    assert backfill.backfill_flags(
        "demo_deals_backfill", "v1", FROM, TO, **{flag: held.replace("_", "-")}
    )


@pytest.mark.parametrize("version", ["v1;rm -rf x", "v 1", "$(id)", "v1`x"])
def test_a_value_a_shell_would_interpret_is_refused(version):
    """torq.sh `eval`s the start line."""
    with pytest.raises(UqsError, match="which is not allowed"):
        backfill.backfill_flags("demo_deals_backfill", version, FROM, TO)


@pytest.mark.parametrize("version", ["v1-csv", "extras2"])
def test_a_value_torq_sh_would_read_as_its_own_flag_is_refused_by_the_torq_sh_start(
    version, monkeypatch
):
    """torq.sh greps every argument for `csv` and `extras`."""
    seen = []
    monkeypatch.setattr(runtime, "run_torq_sh", lambda paths, args, **kw: seen.append(args))
    with pytest.raises(
        UqsError,
        match=rf"version '{version}' contains 'csv' or 'extras', which torq.sh reads as its own "
        "flags wherever they appear: pass another --source-version, or backfill with "
        "--attachment",
    ):
        backfill.start(stack_paths.default_paths(), "demo_deals_backfill", version, FROM, TO)
    assert seen == [], "nothing reached torq.sh"


def test_a_worker_torq_sh_would_read_as_its_own_flag_is_told_the_way_out():
    with pytest.raises(
        UqsError,
        match="worker 'csv_trades_backfill' contains 'csv' or 'extras', which torq.sh reads as "
        "its own flags wherever they appear: backfill with --attachment, which does not go "
        "through torq.sh, or give the job a name without either",
    ):
        backfill._refuse_torq_sh_words("csv_trades_backfill", "v1")


@pytest.mark.parametrize(
    ("worker", "version"),
    [("csv_trades_backfill", "v1"), ("demo_deals_backfill", "2026.csv"),
     ("demo_deals_backfill", "extras-1")],
)  # fmt: skip
def test_the_flags_an_attached_run_starts_q_with_take_csv_and_extras(worker, version):
    """#2931: the attached runners start their q directly, never through torq.sh - so a job
    `uqs job new` scaffolded as csv_trades, or a release labelled 2026.csv, is theirs to run."""
    flags = backfill.backfill_flags(worker, version, FROM, TO)
    assert flags[:4] == ["-worker", worker, "-version", version]


def test_an_empty_range_is_refused():
    with pytest.raises(UqsError, match="the range is empty"):
        backfill.backfill_flags("demo_deals_backfill", "v1", TO, FROM)


def test_start_passes_the_flags_through_torq_sh_extras(monkeypatch):
    """`-extras` is torq.sh's own way to add to one process's start line, so
    the process still starts the way every other one does."""
    seen = []
    monkeypatch.setattr(runtime, "run_torq_sh", lambda paths, args, **kw: seen.append(args))
    backfill.start(stack_paths.default_paths(), "demo_deals_backfill", "v1", FROM, TO)
    assert seen[0][:3] == ["start", "deals_backfill1", "-extras"]
    assert seen[0][3:] == backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)


def test_the_command_reaches_start_with_parsed_bounds(monkeypatch):
    seen = {}

    def fake(
        paths,
        worker,
        version,
        range_from,
        range_to,
        base_port,
        verbose,
        trace,
        on_conflict,
        mode,
        fixture,
    ):
        seen.update(worker=worker, version=version, range=(range_from, range_to), port=base_port)
        seen["verbose"] = verbose
        seen["trace"] = trace
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--base-port", "7000"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen == {
        "worker": "demo_deals_backfill",
        "version": "v1",
        "range": (FROM, TO),
        "port": 7000,
        "verbose": False,
        "trace": False,
    }


def test_debug_starts_the_process_verbose(monkeypatch):
    """The global --debug starts the backfill verbose."""
    seen = {}

    def fake(
        paths,
        worker,
        version,
        range_from,
        range_to,
        base_port,
        verbose,
        trace,
        on_conflict,
        mode,
        fixture,
    ):
        seen["verbose"] = verbose
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    # The global flag reconfigures logging for the whole process, which would
    # leak DEBUG output into every later test's captured stdout.
    monkeypatch.setattr(shared, "configure_logging", lambda **kw: None)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15"]
    result = runner.invoke(cli.app, ["--debug", *argv])
    assert result.exit_code == 0, result.output
    assert seen["verbose"] is True


def test_on_conflict_reaches_the_process_as_a_flag():
    flags = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, on_conflict="replace")
    assert flags[-2:] == ["-on_conflict", "replace"]


def test_max_read_span_reaches_the_process_as_a_q_timespan_flag():
    flags = backfill.backfill_flags(
        "demo_deals_backfill", "v1", FROM, TO, max_read_span="0D12:00:00"
    )
    assert flags[flags.index("-max_read_span") + 1] == "0D12:00:00"
    assert "-max_read_span" not in backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)


def test_the_cli_turns_a_duration_into_the_q_timespan_the_worker_reads(monkeypatch):
    seen = {}

    def fake(*args, **kwargs):
        seen.update(kwargs)
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v2"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--max-read-span", "36h"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen["max_read_span"] == "1D12:00:00"


def test_max_read_span_is_refused_with_an_attachment(log_text):
    argv = ["job", "backfill", "demo_deals_backfill", "--attachment", "x", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--max-read-span", "1h"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code != 0
    assert "--max-read-span is for a backfill run in this stack" in log_text() + result.output


def test_max_duration_reaches_the_process_as_a_q_timespan_flag():
    """#3601: --max-duration is the process's -max_duration, and only when given."""
    flags = backfill.backfill_flags(
        "demo_deals_backfill", "v1", FROM, TO, max_duration="0D01:00:00"
    )
    assert flags[flags.index("-max_duration") + 1] == "0D01:00:00"
    assert "-max_duration" not in backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)


def test_the_cli_turns_max_duration_into_the_q_timespan_the_worker_reads(monkeypatch):
    seen = {}

    def fake(*args, **kwargs):
        seen.update(kwargs)
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v2"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--max-duration", "90m"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen["max_duration"] == "0D01:30:00"


def test_max_duration_is_refused_with_an_attachment(log_text):
    argv = ["job", "backfill", "demo_deals_backfill", "--attachment", "x", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--max-duration", "1h"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code != 0
    assert "--max-duration is for a backfill run in this stack" in log_text() + result.output


@pytest.mark.parametrize("value", ["0", "soon", "-5m"])
def test_a_max_duration_that_is_no_positive_duration_is_refused(value):
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--max-duration", value]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code != 0


def test_window_order_reaches_the_process_spelled_as_q_spells_it(monkeypatch):
    """#3456: --window-order newest-first is the process's -window_order newest_first."""
    seen = {}

    def fake(*args, **kwargs):
        seen.update(kwargs)
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v2"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--window-order", "newest-first"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    flags = backfill.backfill_flags(
        "demo_deals_backfill", "v1", FROM, TO, window_order=seen["window_order"]
    )
    assert flags[flags.index("-window_order") + 1] == "newest_first"
    assert "-window_order" not in backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)
    with pytest.raises(UqsError, match="is not one of oldest-first, newest-first"):
        backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, window_order="newest")


def test_window_order_is_refused_with_an_attachment(log_text):
    argv = ["job", "backfill", "demo_deals_backfill", "--attachment", "x", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--window-order", "newest-first"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code != 0
    assert "--window-order is for a backfill run in this stack" in log_text() + result.output


def test_oldest_first_the_attachment_runners_own_order_is_accepted():
    """#3460: only newest-first is refused with --attachment; oldest-first is what it runs."""
    from uqs.cli.fleet import launch_options

    def opts(order):
        return launch_options.stack_run_options(order, None, None)

    assert launch_options.stack_run_refusal(opts("oldest-first"), "x") is None
    assert launch_options.stack_run_refusal(opts("newest-first"), "x") is not None
    assert launch_options.stack_run_refusal(opts("newest-first"), None) is None


def test_a_newest_first_runs_rerun_command_goes_newest_first():
    """#3461: the run's window_order fact is carried into its re-run line."""
    from uqs.stack import rerun as stack_rerun

    run = {"worker": "w", "range_from": "2026-09-13T00:00:00.000000000",
           "range_to": "2026-09-14T00:00:00.000000000", "source_version": "v1"}  # fmt: skip
    fact = {"label": "window_order", "text": "newest_first"}
    assert str(stack_rerun.rerun_command(run, facts=[fact])).endswith(
        " --window-order newest-first"
    )
    assert "--window-order" not in str(stack_rerun.rerun_command(run, facts=[]))
    assert "--window-order" not in str(stack_rerun.rerun_command(run))


def test_no_on_conflict_leaves_the_worker_its_own():
    assert "-on_conflict" not in backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)


def test_an_unknown_on_conflict_is_refused_naming_the_strategies():
    with pytest.raises(UqsError, match="append, fail, fill, ignore, replace, upsert"):
        backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, on_conflict="merge")


def test_fixture_reaches_the_process_as_a_flag():
    """#1082: a run with no credential writes its fixture only when asked."""
    assert "-fixture" in backfill.backfill_flags(
        "demo_deals_backfill", "v1", FROM, TO, fixture=True
    )
    assert "-fixture" not in backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)


def test_the_cli_passes_fixture_through(monkeypatch):
    seen = {}

    def fake(
        paths,
        worker,
        version,
        range_from,
        range_to,
        base_port,
        verbose,
        trace,
        on_conflict,
        mode,
        fixture,
    ):
        seen["fixture"] = fixture
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = [
        "job",
        "backfill",
        "demo_deals_backfill",
        "--source-version",
        "v2",
        "--from",
        "2026-09-13",
    ]
    argv += ["--to", "2026-09-15", "--fixture"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen == {"fixture": True}


def test_the_cli_passes_on_conflict_through(monkeypatch):
    seen = {}

    def fake(
        paths,
        worker,
        version,
        range_from,
        range_to,
        base_port,
        verbose,
        trace,
        on_conflict,
        mode,
        fixture,
    ):
        seen["on_conflict"] = on_conflict
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = [
        "job",
        "backfill",
        "demo_deals_backfill",
        "--source-version",
        "v2",
        "--from",
        "2026-09-13",
    ]
    argv += ["--to", "2026-09-15", "--on-conflict", "replace"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen == {"on_conflict": "replace"}


def test_on_conflict_fill_is_accepted_and_reaches_the_process_as_a_flag(monkeypatch):
    flags = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, on_conflict="fill")
    assert flags[-2:] == ["-on_conflict", "fill"]
    seen = {}

    def fake(
        paths,
        worker,
        version,
        range_from,
        range_to,
        base_port,
        verbose,
        trace,
        on_conflict,
        mode,
        fixture,
    ):
        seen["on_conflict"] = on_conflict
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = [
        "job",
        "backfill",
        "demo_deals_backfill",
        "--source-version",
        "v2",
        "--from",
        "2026-09-13",
    ]
    result = runner.invoke(cli.app, argv + ["--to", "2026-09-15", "--on-conflict", "fill"])
    assert result.exit_code == 0, result.output
    assert seen == {"on_conflict": "fill"}


def test_verbose_adds_the_flag_torq_backfill_reads():
    plain = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)
    loud = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, verbose=True)
    assert loud == [*plain, "-verbose"]


def test_trace_adds_its_own_flag_independent_of_verbose():
    plain = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)
    traced = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, trace=True)
    both = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, verbose=True, trace=True)
    assert traced == [*plain, "-trace"]
    assert both == [*plain, "-verbose", "-trace"]


def test_trace_on_the_command_line_reaches_the_process(monkeypatch):
    seen = {}

    def fake(
        paths,
        worker,
        version,
        range_from,
        range_to,
        base_port,
        verbose,
        trace,
        on_conflict,
        mode,
        fixture,
    ):
        seen.update(verbose=verbose, trace=trace)
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--trace"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen == {"verbose": False, "trace": True}


@pytest.mark.parametrize("missing", ["--source-version", "--from", "--to"])
def test_every_part_of_the_range_is_required(monkeypatch, missing):
    """No default range, anywhere: a guessed one would be recorded as covered."""
    monkeypatch.setattr(backfill, "start", lambda *a, **k: pytest.fail("must not start"))
    args = {"--source-version": "v1", "--from": "2026-09-13", "--to": "2026-09-15"}
    del args[missing]
    argv = ["job", "backfill", "demo_deals_backfill", *[x for kv in args.items() for x in kv]]
    assert runner.invoke(cli.app, argv).exit_code != 0


def test_a_refusal_exits_one_rather_than_raising():
    result = runner.invoke(
        cli.app,
        [
            "job",
            "backfill",
            "nope",
            "--source-version",
            "v1",
            "--from",
            "2026-09-13",
            "--to",
            "2026-09-15",
        ],
    )
    assert result.exit_code == 1
    assert not isinstance(result.exception, UqsError)


# --- job checkpoint remove ---------------------------------------------------

WORKER = "demo_deals_backfill"


@pytest.fixture
def status(tmp_path, monkeypatch):
    """A status directory of this test's own, through the variable q reads."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    return tmp_path


def _lock(status, owner: dict | None):
    lock = status / f"{WORKER}.lock"
    lock.mkdir()
    if owner is not None:
        (lock / "owner").write_text(json.dumps(owner))


def _dead_pid() -> int:
    proc = subprocess.Popen(["true"])
    proc.wait()
    return proc.pid


def test_clearing_deletes_the_checkpoint_and_names_it(status):
    (status / f"{WORKER}.checkpoint").write_text("{}")
    path = backfill.clear_checkpoint(stack_paths.default_paths(), WORKER)
    assert path is not None
    assert path == status / f"{WORKER}.checkpoint"
    assert not path.exists()


def test_clearing_also_deletes_the_previous_generation(status):
    """q falls back to `.checkpoint.bak` when the checkpoint will not parse, so
    a clear that left it would let the next run resume from before the clear."""
    for suffix in ("", ".bak", ".tmp"):
        (status / f"{WORKER}.checkpoint{suffix}").write_text("{}")
    backfill.clear_checkpoint(stack_paths.default_paths(), WORKER)
    assert not list(status.glob(f"{WORKER}.checkpoint*"))


def test_clearing_a_worker_with_no_checkpoint_is_not_an_error(status):
    assert backfill.clear_checkpoint(stack_paths.default_paths(), WORKER) is None


def test_clearing_an_unknown_worker_is_refused(status):
    with pytest.raises(UqsError, match="known workers"):
        backfill.clear_checkpoint(stack_paths.default_paths(), "nope")


@pytest.mark.parametrize(
    "owner",
    [
        pytest.param({"pid": os.getpid(), "host": socket.gethostname()}, id="running-here"),
        pytest.param({"pid": 1, "host": "some-other-box"}, id="another-host"),
        pytest.param({"started": "2026.10.01D00:00"}, id="no-pid-or-host"),
        pytest.param(None, id="mid-acquire-no-owner-file"),
    ],
)
def test_a_lock_that_may_be_live_keeps_the_checkpoint(status, owner):
    """The same rule as lock_is_stale: whatever cannot be proved dead is live."""
    (status / f"{WORKER}.checkpoint").write_text("{}")
    _lock(status, owner)
    with pytest.raises(UqsError, match="may still be running"):
        backfill.clear_checkpoint(stack_paths.default_paths(), WORKER)
    assert (status / f"{WORKER}.checkpoint").exists()


def test_a_lock_left_by_an_exited_run_does_not_block_clearing(status):
    (status / f"{WORKER}.checkpoint").write_text("{}")
    _lock(status, {"pid": _dead_pid(), "host": socket.gethostname()})
    assert backfill.clear_checkpoint(stack_paths.default_paths(), WORKER) is not None


def test_remove_checkpoint_reports_what_it_did(status, terminal):
    (status / f"{WORKER}.checkpoint").write_text("{}")
    declined = PlainRunner().invoke(cli.app, ["job", "checkpoint", "remove", WORKER], input="n\n")
    assert declined.exit_code == 1 and (status / f"{WORKER}.checkpoint").exists(), "#1854: it asks"
    result = PlainRunner().invoke(cli.app, ["job", "checkpoint", "remove", WORKER, "--yes"])
    assert result.exit_code == 0, result.output
    said = "".join(result.output.split())  # the console wraps a long path
    assert f"cleared{WORKER}'scheckpoint({status / f'{WORKER}.checkpoint'})" in said
    assert not (status / f"{WORKER}.lock").exists(), "the lock the clear took is released"
    again = PlainRunner().invoke(cli.app, ["job", "checkpoint", "remove", WORKER, "--yes"])
    assert f"{WORKER} has no checkpoint - nothing to clear" in again.output
    dry = PlainRunner().invoke(cli.app, ["job", "checkpoint", "remove", WORKER, "--dry-run"])
    assert "and there is nothing to do." in " ".join(dry.output.split()), dry.output


def test_remove_checkpoint_json_without_yes_is_refused(status, monkeypatch, terminal):
    """#3088 item 41: --json never asks, so it removes only with --yes."""
    (status / f"{WORKER}.checkpoint").write_text("{}")
    argv = ["job", "checkpoint", "remove", WORKER, "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    refused = PlainRunner().invoke(cli.app, argv, input="y\n")
    doc = json.loads(refused.stdout)
    assert refused.exit_code == 1 and "add --yes to delete the checkpoint" in doc["error"]
    assert (status / f"{WORKER}.checkpoint").exists()
    done = PlainRunner().invoke(cli.app, [*argv, "--yes"])
    doc = json.loads(done.stdout)
    assert done.exit_code == 0 and doc["ok"] is True and doc["dry_run"] is False, done.output
    assert doc["checkpoint"] == str(status / f"{WORKER}.checkpoint")
    assert not (status / f"{WORKER}.checkpoint").exists()


def test_remove_checkpoint_refusal_names_the_holder_and_exits_one(status, monkeypatch):
    """The race test: a lock held by a live run means no clear at all, so there
    is no window in which a start could keep the old cursor and rewrite it."""
    (status / f"{WORKER}.checkpoint").write_text("{}")
    (status / f"{WORKER}.checkpoint.bak").write_text("{}")
    _lock(status, {"pid": os.getpid(), "host": socket.gethostname()})
    refused = []

    def die(exc):
        refused.append(str(exc))
        raise typer.Exit(code=1)

    monkeypatch.setattr(cli_cleanup, "_die", die)
    result = PlainRunner().invoke(cli.app, ["job", "checkpoint", "remove", WORKER])
    assert result.exit_code == 1
    assert not isinstance(result.exception, UqsError)
    said = " ".join(refused)
    assert f"{WORKER} may still be running" in said
    assert f"pid {os.getpid()} on {socket.gethostname()}" in said
    assert str(status / f"{WORKER}.lock") in said
    assert (status / f"{WORKER}.checkpoint").exists()
    assert (status / f"{WORKER}.checkpoint.bak").exists()


def test_a_generation_file_q_adds_is_removed_with_no_python_edit(status):
    """Python names no file: whatever `durable_remove` removes, goes."""
    (status / f"{WORKER}.checkpoint").write_text("{}")
    (status / f"{WORKER}.checkpoint.bak").write_text("{}")
    backfill.clear_checkpoint(stack_paths.default_paths(), WORKER)
    assert not list(status.glob(f"{WORKER}.checkpoint*"))


@pytest.mark.parametrize(
    ("mode", "sent"),
    [("validate", "validate"), ("plan", "plan"), ("dry-run", "dry_run"), ("run", "run")],
)
def test_a_mode_reaches_the_process_spelled_as_q_spells_it(mode, sent):
    flags = backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, mode=mode)
    assert flags[-2:] == ["-mode", sent]


def test_no_mode_runs_for_real():
    """Left out, the process decides - which is `run` unless UQF_DRY_RUN says otherwise."""
    assert "-mode" not in backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO)


def test_an_unknown_mode_is_refused_naming_the_four():
    with pytest.raises(UqsError, match="validate, plan, dry-run, run"):
        backfill.backfill_flags("demo_deals_backfill", "v1", FROM, TO, mode="rehearse")


def test_the_cli_passes_the_mode_through(monkeypatch):
    seen = {}

    def fake(
        paths,
        worker,
        version,
        range_from,
        range_to,
        base_port,
        verbose,
        trace,
        on_conflict,
        mode,
        fixture,
    ):
        seen["mode"] = mode
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    monkeypatch.setattr(rehearsal_outcome, "require_ok", lambda *a, **k: None)
    argv = [
        "job",
        "backfill",
        "demo_deals_backfill",
        "--source-version",
        "v2",
        "--from",
        "2026-09-13",
    ]
    argv += ["--to", "2026-09-15", "--mode", "plan"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen == {"mode": "plan"}


def test_a_given_version_is_used_as_is():
    assert backfill.resolve_version("demo_deals_backfill", "v9") == "v9"


def test_a_worker_with_a_declared_default_needs_no_version():
    """The event tape is append-only, so its worker declares v1."""
    assert backfill.resolve_version("demo_events_backfill", None) == "v1"


def test_a_worker_with_no_default_refuses_a_missing_version():
    """Deals can be restated upstream, so the release must be named."""
    with pytest.raises(
        UqsError, match="declares no default source_version - pass --source-version"
    ):
        backfill.resolve_version("demo_deals_backfill", None)


def test_the_cli_runs_without_version_for_a_worker_with_a_default(monkeypatch):
    seen = {}

    def fake(
        paths,
        worker,
        version,
        range_from,
        range_to,
        base_port,
        verbose,
        trace,
        on_conflict,
        mode,
        fixture,
    ):
        seen["version"] = version
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = ["job", "backfill", "demo_events_backfill", "--from", "2026-09-13", "--to", "2026-09-15"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen == {"version": "v1"}


# --- --wait: exit with the run's outcome, not torq.sh's (#637) -------------

_LAUNCH = datetime(2026, 10, 4, 12, 0, tzinfo=UTC)


def _status(tmp_path, **over) -> None:
    """A status file as .qetl.status.write_status writes it, for this run."""
    body = {
        "worker": "demo_deals_backfill",
        "instance_id": "deals_backfill1",
        "state": "completed",
        "source_version": "v1",
        "range_from": "2026-09-13T00:00:00.000000000",
        "range_to": "2026-09-15T00:00:00.000000000",
        "updated_at": "2026-10-04T12:00:05.000000000",
        "pid": os.getpid(),
        "host": socket.gethostname().lower(),
        "error": "",
    }
    body.update(over)
    (tmp_path / "airflow_status_deals_backfill1.txt").write_text(json.dumps(body))


def _wait(tmp_path, monkeypatch, sleeps=None, now=lambda: _LAUNCH, is_up=lambda: True):
    """Within the startup grace, with the process up, unless a test says otherwise."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    return backfill_wait.wait_for_outcome(
        stack_paths.default_paths(),
        "deals_backfill1",
        "v1",
        FROM,
        TO,
        _LAUNCH,
        sleep=sleeps if sleeps is not None else (lambda s: None),
        now=now,
        is_up=is_up,
    )


_LATER = _LAUNCH + backfill_wait.STARTUP_GRACE


@pytest.mark.parametrize(("state", "code"), [("completed", 0), ("idle", 0), ("failed", 1)])
def test_wait_returns_the_runs_own_outcome(tmp_path, monkeypatch, state, code):
    _status(tmp_path, state=state)
    assert _wait(tmp_path, monkeypatch)[:2] == (state, code)


def test_wait_ignores_the_previous_runs_file_until_this_one_writes(tmp_path, monkeypatch):
    """The file is rewritten by every run: one written before this launch,
    or for another version, is not this run's outcome."""
    _status(tmp_path, state="failed", updated_at="2026-10-04T11:00:00.000000000")
    calls = []

    def sleep(_):
        calls.append(1)
        if len(calls) == 1:
            _status(tmp_path, state="completed", source_version="v0")
        elif len(calls) == 2:
            _status(tmp_path, state="completed")

    assert _wait(tmp_path, monkeypatch, sleep)[:2] == ("completed", 0)
    assert len(calls) == 2


@pytest.mark.parametrize("recorded", ["v1~fixture", "v1@r2", "v1@r2~fixture"])
def test_wait_matches_the_release_the_worker_records_tagged(tmp_path, monkeypatch, recorded):
    """#1315: the launch names `v1`; the worker records `v1~fixture` on the
    fixture (#1082) or `v1@r2` under its revision (#1097). The file is this
    run's all the same - `--fixture --wait` reported every finished run as
    abandoned, since no file ever said plain `v1`."""
    _status(tmp_path, state="completed", source_version=recorded)
    assert _wait(tmp_path, monkeypatch, now=lambda: _LATER, is_up=lambda: False)[:2] == (
        "completed",
        0,
    )


def test_a_tagged_file_for_another_release_is_still_not_this_run(tmp_path, monkeypatch):
    _status(tmp_path, state="completed", source_version="v2~fixture")
    assert _wait(tmp_path, monkeypatch, now=lambda: _LATER, is_up=lambda: False)[:2] == (
        "abandoned",
        1,
    )


def test_a_process_that_died_before_writing_any_status_ends_the_wait(tmp_path, monkeypatch):
    """#768: no status file at all, the grace gone, the process down."""
    state, code, error = _wait(tmp_path, monkeypatch, now=lambda: _LATER, is_up=lambda: False)
    assert (state, code) == ("abandoned", 1)
    assert error.endswith("see `uqs logs deals_backfill1`")


def test_a_previous_runs_failure_does_not_hide_a_process_that_died(tmp_path, monkeypatch):
    """The stale file never matches this run, so it cannot end the wait either."""
    _status(tmp_path, state="failed", updated_at="2026-10-04T11:00:00.000000000")
    assert _wait(tmp_path, monkeypatch, now=lambda: _LATER, is_up=lambda: False)[:2] == (
        "abandoned",
        1,
    )


def test_a_slow_start_is_not_read_as_a_death(tmp_path, monkeypatch):
    """Down within the grace is a process still forking, not one that died."""
    clock = [_LAUNCH]
    asked = []

    def sleep(_):
        clock[0] += timedelta(seconds=10)
        if clock[0] - _LAUNCH >= timedelta(seconds=20):
            _status(tmp_path, state="completed")

    def is_up():
        asked.append(1)
        return False

    assert _wait(tmp_path, monkeypatch, sleep, now=lambda: clock[0], is_up=is_up)[:2] == (
        "completed",
        0,
    )
    assert asked == [], "never asked while inside the grace"


def test_an_outcome_written_just_before_the_process_exited_is_still_read(tmp_path, monkeypatch):
    """Down, but the file now holds this run's outcome: that, not abandoned."""

    def is_up():
        _status(tmp_path, state="completed")
        return False

    assert _wait(tmp_path, monkeypatch, now=lambda: _LATER, is_up=is_up)[:2] == ("completed", 0)


def test_wait_reports_a_run_an_operator_stopped_with_the_stop_code_not_a_failures(
    tmp_path, monkeypatch
):
    """`stopped` is terminal and not a success; its code is q's own (#2679), 1 stays a failure's."""
    from uqs.generated import q_facts

    why = "stopped on request after 2 of 5 window(s) - the rest are uncovered"
    _status(tmp_path, state="stopped", error=why)
    assert _wait(tmp_path, monkeypatch) == ("stopped", q_facts.STOP_EXIT_CODE, why)
    _status(tmp_path, state="failed", error="boom")
    assert _wait(tmp_path, monkeypatch)[:2] == ("failed", 1)


def test_wait_reports_a_run_whose_process_died_as_abandoned(tmp_path, monkeypatch):
    proc = subprocess.Popen(["true"])  # noqa: S603, S607
    proc.wait()
    _status(tmp_path, state="running", pid=proc.pid)
    assert _wait(tmp_path, monkeypatch)[:2] == ("abandoned", 1)


def test_the_command_exits_with_the_runs_outcome_under_wait(monkeypatch):
    monkeypatch.setattr(
        backfill, "start", lambda *a, **k: type("Completed", (), {"returncode": 0})()
    )
    owed = "1 reaction(s) owed over 1 window(s) (rebuild_positions)"
    monkeypatch.setattr(backfill_wait, "wait_for_outcome", lambda *a, **k: ("failed", 1, owed))
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--wait"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 1, result.output
    assert "failed" in result.output
    assert "rebuild_positions" in result.output, "why it failed is printed, not just that it did"


def test_wait_returns_why_a_failed_run_failed(tmp_path, monkeypatch):
    """#632: a run whose reactions are owed reads `failed`; the error names them."""
    owed = "1 reaction(s) owed over 1 window(s) (rebuild_positions)"
    _status(tmp_path, state="failed", error=owed)
    state, code, error = _wait(tmp_path, monkeypatch)
    assert (state, code) == ("failed", 1)
    assert "rebuild_positions" in error


def test_a_successful_run_returns_no_error(tmp_path, monkeypatch):
    _status(tmp_path, state="completed")
    assert _wait(tmp_path, monkeypatch)[2] == ""


def test_wait_with_a_mode_that_writes_no_status_is_refused(monkeypatch):

    from uqs.cli.job import backfill as cli_backfill

    started, refused = [], []

    def die(exc):
        refused.append(str(exc))
        raise typer.Exit(code=1)

    monkeypatch.setattr(backfill, "start", lambda *a, **k: started.append(a))
    monkeypatch.setattr(cli_backfill, "_die", die)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--wait", "--mode", "plan"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 1
    assert refused and "nothing to wait for" in refused[0]
    assert started == []


def test_a_dry_run_names_the_checkpoint_and_deletes_nothing(status):
    """`uqs job checkpoint remove --dry-run` (#1732)."""
    (status / f"{WORKER}.checkpoint").write_text("{}")
    path = backfill.clear_checkpoint(stack_paths.default_paths(), WORKER, dry_run=True)
    assert path == status / f"{WORKER}.checkpoint"
    assert path is not None and path.exists()


def test_the_source_release_is_source_version(monkeypatch):
    """#1739: `uqs --version` prints uqs's version, so the source release a
    backfill records coverage under is --source-version."""
    seen = {}

    def fake(paths, worker, version, *a, **k):
        seen["version"] = version
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = [
        "job",
        "backfill",
        "demo_deals_backfill",
        "--source-version",
        "v7",
        "--date",
        "2026-09-13",
    ]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen["version"] == "v7"


def test_a_process_name_torq_sh_would_read_as_its_own_flag_is_refused(monkeypatch):
    """STACK3-2: torq.sh greps the process name too; `start csvdeals1` was misparsed and
    exited 0 having started nothing."""
    seen = []
    monkeypatch.setattr(runtime, "run_torq_sh", lambda paths, args, **kw: seen.append(args))
    monkeypatch.setattr(backfill, "procname_for", lambda worker: "csvdeals1")
    with pytest.raises(UqsError, match="process 'csvdeals1' contains 'csv' or 'extras'"):
        backfill.start(stack_paths.default_paths(), "demo_deals_backfill", "v1", FROM, TO)
    assert seen == [], "nothing reached torq.sh"


def test_a_backfill_process_is_answered_with_its_worker():
    """ERRMSG3-9: `job checkpoint remove deals_backfill1` said no process runs it."""
    with pytest.raises(UqsError, match="deals_backfill1 is a process, not a worker: it runs demo_"):
        backfill.procname_for("deals_backfill1")


def test_an_unknown_worker_is_named_before_its_version_is_asked_for():
    """ERRMSG-2: it was told to pass --source-version, which fixes nothing."""
    with pytest.raises(UqsError, match="no backfill process runs worker 'no_such_backfill'"):
        backfill.resolve_version("no_such_backfill", None)


def test_an_unknown_mode_is_refused_before_anything_is_looked_for(monkeypatch):
    """ERRMSG-2: --mode was checked only as the start line was built, after the
    running-process check and a --no-lock override's record."""
    from uqs.cli.job import backfill as cli_backfill
    from uqs.stack import once as stack_once

    looked, died = [], []
    monkeypatch.setattr(stack_once, "refuse_if_running", lambda *a, **k: looked.append(a))
    monkeypatch.setattr(cli_backfill, "_die", lambda exc: died.append(str(exc)) or shared._die(exc))
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v1"]
    result = runner.invoke(cli.app, [*argv, "--from", "2026-09-13", "--mode", "rehearse"])
    assert result.exit_code != 0
    assert died == ["--mode 'rehearse' is not one of validate, plan, run"]
    assert looked == []


def test_wait_rereads_a_file_whose_process_finished_between_the_read_and_the_check(
    tmp_path, monkeypatch
):
    """RACES-7: read `running`, then the worker wrote `completed` and exited before its
    pid was checked - that is the run's outcome, not `abandoned`."""
    _status(tmp_path, state="running")

    def finished_meanwhile(*_a):
        _status(tmp_path, state="completed")
        return True

    monkeypatch.setattr(backfill_wait, "process_gone", finished_meanwhile)
    assert _wait(tmp_path, monkeypatch) == ("completed", 0, "")


def test_a_wait_for_a_run_is_not_satisfied_by_a_rehearsals_file(tmp_path, monkeypatch):
    """TWINS-10: the sensor's mode check (#3194) - a dry run's `completed` published nothing."""

    class Polled(Exception):
        pass

    def stop(_seconds):
        raise Polled

    _status(tmp_path, state="completed", mode="dry_run")
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    with pytest.raises(Polled):
        backfill_wait.wait_for_outcome(
            stack_paths.default_paths(), "deals_backfill1", "v1", FROM, TO, _LAUNCH,
            sleep=stop, now=lambda: _LAUNCH, is_up=lambda: True, mode="run",
        )  # fmt: skip
    got = backfill_wait.wait_for_outcome(
        stack_paths.default_paths(), "deals_backfill1", "v1", FROM, TO, _LAUNCH,
        sleep=stop, now=lambda: _LAUNCH, is_up=lambda: True, mode="dry-run",
    )  # fmt: skip
    assert got == ("completed", 0, "")


@pytest.mark.parametrize(
    ("text", "ms"),
    [
        ("0D00:01:00", 60000),
        ("1D", 86400000),
        ("01:00", 3600000),
        ("01:00:00", 3600000),
        ("0D01", 3600000),
        ("0D00:00:01.0025", 1003),
        ("0D00:00:00.0004", 0),
        ("junk", None),
        ("60", None),
        ("0D24", None),
    ],
)
def test_a_timespan_reads_as_q_reads_it(text, ms):
    from uqs.stack.backfill_wait import timespan_ms

    assert timespan_ms(text) == ms


@pytest.mark.parametrize("text", ["1D", "01:00", "01:00:00"])
def test_every_q_timespan_form_is_compared_in_milliseconds(monkeypatch, text):
    from uqs.stack.backfill_wait import timespan_ms

    monkeypatch.setenv("UQF_MAX_DURATION_MS", str(timespan_ms(text)))
    backfill.backfill_flags("w", "v1", FROM, TO, max_duration=text)


def test_an_unparsed_max_duration_is_still_compared_raw(monkeypatch):
    monkeypatch.setenv("UQF_MAX_DURATION_MS", "60000")
    with pytest.raises(UqsError, match="would be ignored"):
        backfill.backfill_flags("w", "v1", FROM, TO, max_duration="junk")


def test_a_max_duration_equal_to_the_exported_milliseconds_is_accepted(monkeypatch):
    """UQF_MAX_DURATION_MS holds milliseconds; q compares them with the flag's (hunt 1223)."""
    monkeypatch.setenv("UQF_MAX_DURATION_MS", "60000")
    flags = backfill.backfill_flags("w", "v1", FROM, TO, max_duration="0D00:01:00")
    assert flags[-2:] == ["-max_duration", "0D00:01:00"]
    with pytest.raises(UqsError, match="--max-duration 0D00:02:00 would be ignored"):
        backfill.backfill_flags("w", "v1", FROM, TO, max_duration="0D00:02:00")


@pytest.mark.parametrize(("columns", "settings"), [("csv_ref", ""), ("", "fmt=csv")])
def test_a_column_or_setting_torq_sh_would_read_as_its_own_flag_is_refused(columns, settings):
    name = "--fill-columns" if columns else "--set"
    with pytest.raises(UqsError, match=rf"{name} '.*' contains 'csv' or 'extras'"):
        backfill._refuse_torq_sh_words("w", "v1", "", columns, settings)
