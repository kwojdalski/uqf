"""`uqs job backfill --date D --date D2` (#3481): a run over specific days, and none between.

The days travel to q as one `-dates` flag (src/etl/core/bounded_days.q); a repeated `--date`
on any other command is refused rather than left to Click's last-wins.
"""

from __future__ import annotations

import re
from datetime import UTC, date, datetime

import pytest
from plain_cli import PlainRunner

from uqs import cli, timerange
from uqs.paths import UqsUsageError
from uqs.stack import backfill
from uqs.stack import rerun as stack_rerun

runner = PlainRunner()
WORKER = "demo_deals_backfill"
FROM = datetime(2026, 10, 19, tzinfo=UTC)
TO = datetime(2026, 11, 21, tzinfo=UTC)
DAYS = (date(2026, 10, 19), date(2026, 11, 4), date(2026, 11, 20))


def test_several_days_are_one_dates_flag_in_place_of_from_and_to():
    flags = backfill.backfill_flags(WORKER, "v1", FROM, TO, dates=DAYS)
    at = flags.index("-dates")
    assert flags[at + 1 : at + 4] == ["2026.10.19", "2026.11.04", "2026.11.20"]
    assert "-from" not in flags
    assert "-to" not in flags


def test_one_day_or_none_is_the_range_as_before():
    one = date(2026, 10, 19)
    for dates in ((), (one,), (one, one)):
        flags = backfill.backfill_flags(WORKER, "v1", FROM, TO, dates=dates)
        assert "-dates" not in flags
        assert flags[flags.index("-from") + 1].startswith("2026.10.19")


def test_days_range_gives_the_span_and_the_days_once_ascending():
    start, end, days = timerange.days_range(
        None, None, ["2026-11-20", "2026.10.19", "2026-11-04", "2026-11-04"]
    )
    assert (start, end) == (FROM, TO)
    assert days == DAYS


def test_one_day_repeated_is_one_day():
    start, end, days = timerange.days_range(None, None, ["2026-10-19", "2026.10.19"])
    assert (start, end, days) == (FROM, datetime(2026, 10, 20, tzinfo=UTC), ())
    assert timerange.days_range(None, None, ["2026-10-19"]) == (
        *timerange.resolve(None, None, "2026-10-19").bounds,
        (),
    )


@pytest.mark.parametrize(
    ("extra", "named"),
    [
        ({"range_from": "2026-10-01"}, "--from"),
        ({"range_to": "2026-10-01"}, "--to"),
        ({"last": "7d"}, "--last"),
    ],
)
def test_days_mixed_with_a_range_are_refused(extra, named):
    kw = {"range_from": None, "range_to": None, "last": None, **extra}
    with pytest.raises(UqsUsageError, match=f"--date and {named} cannot be given together"):
        timerange.days_range(
            kw["range_from"], kw["range_to"], ["2026-10-19", "2026-11-04"], kw["last"]
        )


def test_a_single_date_mixed_with_a_range_is_still_refused():
    with pytest.raises(UqsUsageError, match="cannot be given together"):
        timerange.days_range("2026-10-01", None, ["2026-10-19"])


def test_a_bad_day_is_named():
    with pytest.raises(UqsUsageError, match="--date must be a day"):
        timerange.days_range(None, None, ["2026-10-19", "soon"])


def _invoke(monkeypatch, *argv):
    seen: dict = {}

    def fake(*args, **kwargs):
        seen.update(kwargs)
        seen["args"] = args
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    result = runner.invoke(cli.app, ["job", "backfill", WORKER, "--source-version", "v1", *argv])
    return result, seen


def test_the_command_hands_the_days_and_their_span_to_start(monkeypatch):
    result, seen = _invoke(
        monkeypatch, "--date", "2026-11-20", "--date", "2026-10-19", "--date", "2026-11-04"
    )
    assert result.exit_code == 0, result.output
    assert seen["dates"] == DAYS
    assert seen["args"][3:5] == (FROM, TO)


def test_one_date_is_handed_over_as_a_plain_range(monkeypatch):
    result, seen = _invoke(monkeypatch, "--date", "2026-10-19")
    assert result.exit_code == 0, result.output
    assert "dates" not in seen  # a plain range: start is not handed `dates` at all


def test_dates_with_a_range_are_refused_by_the_command(monkeypatch, log_text):
    result, seen = _invoke(
        monkeypatch, "--date", "2026-10-19", "--date", "2026-11-04", "--last", "7d"
    )
    assert result.exit_code == 2
    assert "--date and --last cannot be given together" in log_text() + result.output
    assert not seen


def test_several_days_are_refused_with_an_attachment(monkeypatch, log_text):
    result, seen = _invoke(
        monkeypatch, "--date", "2026-10-19", "--date", "2026-11-04", "--attachment", "prod"
    )
    assert result.exit_code == 2
    assert "--attachment takes one --date" in log_text() + result.output
    assert not seen


@pytest.mark.parametrize(
    "command",
    [
        ["data", "replay", "trade"],
        ["data", "migrate"],
        ["data", "compress", "--table", "trade"],
        ["data", "sample"],
        ["data", "seed"],
        ["job", "gaps"],
        ["job", "check"],
        ["job", "runs", "list"],
    ],
)
def test_every_other_command_refuses_a_repeated_date(command):
    result = runner.invoke(cli.app, [*command, "--date", "2026-10-19", "--date", "2026-11-04"])
    assert result.exit_code == 2, result.output
    said = " ".join(re.sub("[│╭╮╰╯─]", " ", result.output).split())  # rich wraps it in a box
    assert "--date was given 2 times" in said
    assert "takes one day" in said


def test_the_equals_form_counts_too_and_a_value_that_looks_like_the_flag_does_not():
    from uqs.cli.common import single_date

    class Opt:
        def __init__(self, *opts, **kw):
            self.opts, self.param_type_name = list(opts), "option"
            self.multiple = kw.get("multiple", False)
            self.is_flag = False
            self.count = False

    class Ctx:
        command_path = "uqs demo"

        def fail(self, message):
            raise UqsUsageError(message)

    command = type("C", (), {"params": [Opt("--date"), Opt("--reason")]})()
    with pytest.raises(UqsUsageError, match="given 2 times"):
        single_date.refuse_repeated(command, Ctx(), ["--date=2026-10-19", "--date", "2026-11-04"])
    days = type("C", (), {"params": [Opt("--days")]})()
    with pytest.raises(UqsUsageError, match="--days was given 2 times"):
        single_date.refuse_repeated(days, Ctx(), ["--days", "1", "--days", "3"])
    single_date.refuse_repeated(command, Ctx(), ["--reason", "--date", "--date", "2026-11-04"])
    single_date.refuse_repeated(command, Ctx(), ["--date", "2026-11-04", "--", "--date"])
    multi = type("C", (), {"params": [Opt("--date", multiple=True)]})()
    single_date.refuse_repeated(multi, Ctx(), ["--date", "a", "--date", "b"])


def test_a_run_over_days_is_replayed_as_those_days():
    run = {"worker": "w", "range_from": "2026-10-19T00:00:00.000000000",
           "range_to": "2026-11-21T00:00:00.000000000", "source_version": "v1"}  # fmt: skip
    facts = [{"label": "dates", "text": "2026.10.19 2026.11.04 2026.11.20"}]
    command = str(stack_rerun.rerun_command(run, facts=facts))
    assert command == (
        "uqs job backfill w --date 2026-10-19 --date 2026-11-04 --date 2026-11-20 "
        "--source-version v1"
    )
    assert " --from " in str(stack_rerun.rerun_command(run, facts=[]))
