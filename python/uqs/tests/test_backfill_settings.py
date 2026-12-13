"""`uqs job backfill --set KEY=VALUE` (#3480): a run's own process settings.

Python checks the shape and the shell-safe characters; q (src/etl/core/run_settings.q) owns
which keys exist and which values they take, so no key is checked here.
"""

from __future__ import annotations

from datetime import UTC, datetime

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.fleet import launch_options
from uqs.paths import UqsError
from uqs.stack import backfill
from uqs.stack import rerun as stack_rerun

runner = CliRunner()
FROM = datetime(2026, 9, 13, tzinfo=UTC)
TO = datetime(2026, 9, 15, tzinfo=UTC)
WORKER = "demo_deals_backfill"


def test_settings_reach_the_process_as_one_set_flag_of_several_words():
    flags = backfill.backfill_flags(
        WORKER, "v1", FROM, TO, settings=["T=30", "hdb_lock_wait_seconds=1800"]
    )
    at = flags.index("-set")
    assert flags[at + 1 : at + 3] == ["T=30", "hdb_lock_wait_seconds=1800"]
    assert "-set" not in backfill.backfill_flags(WORKER, "v1", FROM, TO)
    assert "-set" not in backfill.backfill_flags(WORKER, "v1", FROM, TO, settings=[])


def test_an_unknown_key_is_not_python_s_to_refuse():
    flags = backfill.backfill_flags(WORKER, "v1", FROM, TO, settings=["not_a_setting=1"])
    assert "not_a_setting=1" in flags


@pytest.mark.parametrize("word", ["T30", "=5", "T=", "T=5;rm", "T=$(x)", "T=a b", "T=1=2"])
def test_a_word_that_is_not_shell_safe_key_value_is_refused(word):
    with pytest.raises(UqsError, match="--set takes KEY=VALUE") as raised:
        backfill.backfill_flags(WORKER, "v1", FROM, TO, settings=["T=5", word])
    assert repr(word) in str(raised.value)


def test_set_is_refused_with_an_attachment(log_text):
    argv = ["job", "backfill", WORKER, "--attachment", "x", "--source-version", "v1"]
    argv += ["--from", "2026-09-13", "--to", "2026-09-15", "--set", "T=30"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code != 0
    assert "--set is for a backfill run in this stack" in log_text() + result.output


def test_set_is_carried_into_the_start_call(monkeypatch):
    seen = {}

    def fake(*args, **kwargs):
        seen.update(kwargs)
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    argv = ["job", "backfill", WORKER, "--source-version", "v2", "--from", "2026-09-13"]
    argv += ["--to", "2026-09-15", "--set", "T=30", "--set", "g=1"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert seen["settings"] == ["T=30", "g=1"]


def test_no_settings_leaves_the_options_alone():
    assert launch_options.stack_run_options(None, None, None) == {}
    assert launch_options.stack_run_options(None, None, None, []) == {}
    assert launch_options.stack_run_options(None, None, None, ["T=1"]) == {"settings": ["T=1"]}


def test_a_run_s_set_facts_are_replayed_as_set_flags():
    run = {"worker": "w", "range_from": "2026-09-13T00:00:00.000000000",
           "range_to": "2026-09-14T00:00:00.000000000", "source_version": "v1"}  # fmt: skip
    facts = [
        {"label": "set_T", "text": "30"},
        {"label": "window_order", "text": "newest_first"},
        {"label": "set_hdb_lock_wait_seconds", "text": "1800"},
    ]
    command = str(stack_rerun.rerun_command(run, facts=facts))
    assert command.endswith(" --set T=30 --set hdb_lock_wait_seconds=1800")
    assert "--set" not in str(stack_rerun.rerun_command(run, facts=[]))
    assert "--set" not in str(stack_rerun.rerun_command(run))
