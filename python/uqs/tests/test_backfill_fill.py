"""`uqs job backfill --fill-when any|all --fill-columns C[,C]` (#3486): which gaps an on_conflict
fill patches, for one run.

uqs checks only the options' shape and hands them to q as `-fill_when` and `-fill_columns`; q
decides the columns and refuses either option under another strategy
(src/etl/core/bounded_conflict.q, tests/q/test_bounded_conflict.q).
"""

from __future__ import annotations

import re
from datetime import UTC, datetime

import pytest
from plain_cli import PlainRunner

from uqs import cli
from uqs.generated import q_facts
from uqs.paths import UqsError
from uqs.stack import backfill
from uqs.stack import rerun as stack_rerun

runner = PlainRunner()
WORKER = "demo_deals_backfill"
FROM = datetime(2026, 10, 19, tzinfo=UTC)
TO = datetime(2026, 10, 21, tzinfo=UTC)


def _flags(**kw):
    return backfill.backfill_flags(WORKER, "v1", FROM, TO, **kw)


def test_the_quantifiers_are_q_s():
    assert backfill.FILL_WHENS == q_facts.FILL_WHENS == ("any", "all")


def test_the_options_become_q_flags_after_on_conflict():
    flags = _flags(on_conflict="fill", fill_when="all", fill_columns=["bid", "ask"])
    at = flags.index("-fill_when")
    assert flags[flags.index("-on_conflict") + 1] == "fill"
    assert flags[at : at + 2] == ["-fill_when", "all"]
    assert flags[flags.index("-fill_columns") + 1 :][:2] == ["bid", "ask"]


def test_neither_option_adds_no_flag():
    flags = _flags(on_conflict="fill")
    assert "-fill_when" not in flags
    assert "-fill_columns" not in flags


def test_a_quantifier_that_is_not_one_is_refused():
    with pytest.raises(UqsError, match="--fill-when 'most' is not one of any, all"):
        _flags(fill_when="most")


@pytest.mark.parametrize("columns", [[], ["bid;rm"], ["1bid"], ["bid ask"]])
def test_a_column_that_is_not_a_q_name_is_refused_before_the_shell(columns):
    with pytest.raises(UqsError, match="--fill-columns takes output column names"):
        _flags(fill_columns=columns)


def test_an_exported_variable_that_disagrees_is_refused(monkeypatch):
    monkeypatch.setenv("UQF_FILL_WHEN", "any")
    with pytest.raises(UqsError, match="UQF_FILL_WHEN=any is exported and outranks it"):
        _flags(fill_when="all")
    monkeypatch.setenv("UQF_FILL_COLUMNS", "bid")
    with pytest.raises(UqsError, match="UQF_FILL_COLUMNS=bid is exported and outranks it"):
        _flags(fill_columns=["bid", "ask"])
    _flags(fill_columns=["bid"])  # one that agrees is fine


def _invoke(monkeypatch, *argv):
    seen: dict = {}

    def fake(*args, **kwargs):
        seen.update(kwargs)
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    result = runner.invoke(
        cli.app,
        ["job", "backfill", WORKER, "--source-version", "v1", "--date", "2026-10-19", *argv],
    )
    return result, seen


def test_the_command_hands_the_policy_to_start(monkeypatch):
    result, seen = _invoke(
        monkeypatch, "--on-conflict", "fill", "--fill-when", "all",
        "--fill-columns", "bid, ask", "--fill-columns", "mid",
    )  # fmt: skip
    assert result.exit_code == 0, result.output
    assert (seen["on_conflict"], seen["fill_when"]) == ("fill", "all")
    assert seen["fill_columns"] == ["bid", "ask", "mid"]


def test_the_command_hands_nothing_when_neither_is_given(monkeypatch):
    result, seen = _invoke(monkeypatch, "--on-conflict", "fill")
    assert result.exit_code == 0, result.output
    assert "fill_when" not in seen
    assert "fill_columns" not in seen


@pytest.mark.parametrize(
    ("argv", "flag"),
    [(["--fill-when", "all"], "--fill-when"), (["--fill-columns", "bid"], "--fill-columns")],
)
def test_either_is_refused_with_an_attachment(monkeypatch, log_text, argv, flag):
    result, seen = _invoke(monkeypatch, "--on-conflict", "fill", *argv, "--attachment", "prod")
    assert result.exit_code == 2
    said = " ".join(re.sub("[│╭╮╰╯─]", " ", log_text() + result.output).split())
    assert f"{flag} is for a backfill run in this stack" in said
    assert not seen


def test_the_help_names_both_quantifiers():
    result = runner.invoke(cli.app, ["job", "backfill", "--help"], env={"COLUMNS": "200"})
    said = " ".join(re.sub("[│╭╮╰╯─]", " ", result.output).split())
    assert "--fill-when" in said
    assert "--fill-columns" in said
    assert "a null in one of them" in said
    assert "only a row null in every one of them" in said


RUN = {"worker": "w", "range_from": "2026-10-19T00:00:00.000000000",
       "range_to": "2026-10-20T00:00:00.000000000", "source_version": "v1"}  # fmt: skip


def test_a_fill_run_is_replayed_with_its_policy():
    facts = [
        {"label": "fill_columns", "text": "bid,ask"},
        {"label": "on_conflict", "text": "fill"},
        {"label": "fill_when", "text": "all"},
    ]
    command = str(stack_rerun.rerun_command(RUN, facts=facts))
    assert command.endswith(" --on-conflict fill --fill-when all --fill-columns bid,ask")


def test_a_run_on_its_declaration_is_replayed_without_one():
    command = str(stack_rerun.rerun_command(RUN, facts=[]))
    assert "--on-conflict" not in command
    assert "--fill" not in command


def test_a_widened_run_is_replayed_with_its_date_skew():
    command = str(stack_rerun.rerun_command(RUN, facts=[{"label": "date_skew", "text": "3"}]))
    assert " --date-skew 3" in command
    assert "--date-skew" not in str(stack_rerun.rerun_command(RUN, facts=[]))
