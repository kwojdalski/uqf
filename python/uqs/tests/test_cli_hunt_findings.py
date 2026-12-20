"""Findings of the 2026-12-18 hunt in small places: repeated range options, a log's
blank tail, a crontab comment's `and`, a progress window of zero."""

from __future__ import annotations

import pytest
from plain_cli import PlainRunner

from uqs.cli.common import single_date
from uqs.cron import crontab, schedule
from uqs.cron.entries import Entry
from uqs.paths import UqsUsageError
from uqs.stack import logs

runner = PlainRunner()


class Opt:
    def __init__(self, *opts, multiple=False):
        self.opts, self.param_type_name, self.multiple = list(opts), "option", multiple
        self.is_flag = self.count = False


class Ctx:
    command_path = "uqs demo"

    def fail(self, message):
        raise UqsUsageError(message)


@pytest.mark.parametrize("flag", ["--from", "--to", "--last"])
def test_a_repeated_range_option_is_refused_like_a_repeated_date(flag):
    command = type("C", (), {"params": [Opt("--from"), Opt("--to"), Opt("--last")]})()
    with pytest.raises(UqsUsageError, match=f"{flag} was given 2 times"):
        single_date.refuse_repeated(command, Ctx(), [flag, "a", flag, "b"])
    single_date.refuse_repeated(command, Ctx(), [flag, "a"])
    many = type("C", (), {"params": [Opt(flag, multiple=True)]})()
    single_date.refuse_repeated(many, Ctx(), [flag, "a", flag, "b"])


def test_any_repeated_single_valued_option_is_refused():
    command = type("C", (), {"params": [Opt("--base-port"), Opt("--tag", multiple=True)]})()
    with pytest.raises(UqsUsageError, match="--base-port was given 2 times"):
        single_date.refuse_repeated(command, Ctx(), ["--base-port", "1", "--base-port", "2"])
    single_date.refuse_repeated(command, Ctx(), ["--tag", "a", "--tag", "b"])


def test_trailing_blank_lines_do_not_eat_the_count_of_log_records(tmp_path):
    log = tmp_path / "out_rdb1.log"
    log.write_text("".join(f"line {i}\n" for i in range(5)) + "\n\n\n")
    assert [r["message"] for r in logs._file_records(log, 3)] == ["line 2", "line 3", "line 4"]
    only_blank = tmp_path / "err_rdb1.log"
    only_blank.write_text("\n\n\n")
    assert logs._file_records(only_blank, 3) == []


def test_a_day_of_month_step_and_a_weekday_are_anded_in_the_comment():
    said = crontab.in_words(Entry("e", "10 6 */2 * 1", "x"))
    assert "Mon and day */2" in said
    assert schedule.parse("10 6 */2 * 1").any_day is True
    assert "Mon or day 5" in crontab.in_words(Entry("e", "10 6 5 * 1", "x"))


def test_a_progress_window_keeps_its_fraction_and_refuses_zero():
    from typer.testing import CliRunner

    from uqs import cli
    from uqs.paths import UqsError
    from uqs.stack import job_progress

    assert "time>.z.p-0D00:00:59.990000," in job_progress.query("x", 59.99)
    with pytest.raises(UqsError, match="longer than zero"):
        job_progress.query("x", 0.0000001)
    assert CliRunner().invoke(cli.app, ["job", "progress", "--last", "0"]).exit_code == 2


def test_deploy_check_refuses_a_base_port_outside_the_tcp_range():
    from uqs import cli

    result = runner.invoke(
        cli.app, ["deploy", "check", "--profile", "essential", "--base-port", "0"]
    )
    assert result.exit_code == 2


@pytest.mark.parametrize(
    ("argv", "typed"),
    [
        (["status", "--timeout", "99999999999999d"], "99999999999999d"),
        (["data", "sample", "--days", "99999999"], "99999999"),
        (["data", "sample", "--days", "200000"], "200000"),
        (["job", "gaps", "fx_feed", "--last", "99999999999999d"], "99999999999999d"),
    ],
)
def test_an_absurd_duration_or_day_count_is_refused_at_parse_time_naming_it(argv, typed):
    from uqs import cli

    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 2
    assert typed in result.output


def test_connector_start_crypto_refuses_a_book_depth_no_recorder_can_hold():
    from uqs import cli

    result = runner.invoke(
        cli.app,
        ["connector", "start", "crypto", "--dry-run", "--book-depth", "9223372036854775808"],
    )
    assert result.exit_code == 2
    assert "9223372036854775808" in result.output


def test_a_saved_command_with_an_unknown_runtime_does_not_parse():
    from uqs.cli.cron.cron import parse_run
    from uqs.paths import UqsError

    with pytest.raises(UqsError, match="does not parse: --runtime 'nosuch' is not a runtime"):
        parse_run(["--runtime", "nosuch", "status"])


@pytest.mark.parametrize("argv", [["start", "--dry-run"], ["logs"]])
def test_an_empty_proc_word_is_refused_not_read_as_nothing_to_do(argv):
    # stop and restart share the same _procs; a regression there must not touch a real stack
    from uqs import cli

    assert runner.invoke(cli.app, [*argv, ""]).exit_code == 2


@pytest.mark.parametrize(
    "argv",
    [
        ["config", "set", "rdb1", "--dry-run", "nosuchfield=1"],
        ["config", "set", "rdb1", "--dry-run", "=1"],
        ["config", "unset", "rdb1", "--dry-run", "nosuchfield"],
        ["job", "new", "zz1", "--kind", "streaming", "--subscribe-to", "market_data",
         "--outputs", "zz_out", "--unprofiled", "t", "--cursor-fields", "x", "--dry-run"],
    ],
)  # fmt: skip
def test_a_wrong_field_or_flag_combination_is_a_usage_error(argv):
    from uqs import cli

    assert runner.invoke(cli.app, argv).exit_code == 2
