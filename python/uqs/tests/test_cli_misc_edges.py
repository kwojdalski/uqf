"""Small `uqs` CLI defects from one hunt (#3247): each test fails before its fix.

Nothing here starts a process or opens a port: every connector stop, live
check and HDB write is replaced by a stand-in.
"""

from __future__ import annotations

import subprocess
from types import SimpleNamespace

import pytest
import typer
from plain_cli import PlainRunner

from uqs import cli
from uqs.cli.common import shared
from uqs.cli.common.vocabulary import span_seconds
from uqs.cli.config import sources
from uqs.cli.connector import attach_output
from uqs.cli.connector.connector_logs import line_record
from uqs.cli.cron.cron import parse_run
from uqs.cli.data import hdb_scope
from uqs.cli.job import regenerate
from uqs.external import crypto
from uqs.paths import UqsError
from uqs.stack import live_check

runner = PlainRunner()

#: A diagnostic as unixODBC writes one: its bracketed prefix is data.
ODBC = "[unixODBC][Driver Manager]Data source name not found"


def _printed(fn, *args, **kwargs) -> str:
    """What `fn` prints on the shared console, wide enough not to wrap; an Exit it
    raises (a command's exit code) is taken, as its output is what is asked about."""
    with shared.console.capture() as captured:
        width, shared.console.width = shared.console.width, 400
        try:
            fn(*args, **kwargs)
        except typer.Exit:
            pass
        finally:
            shared.console.width = width
    return captured.get()


# --------------------------------------------- CLIA-1: a FIELD given twice


def test_config_set_refuses_a_field_given_twice(log_text):
    result = runner.invoke(cli.app, ["config", "set", "rdb1", "port=7061", "port=7099", "-n"])
    assert result.exit_code == 2  # a usage error, like a malformed FIELD=VALUE
    assert "port is given twice: give each field once" in log_text()


# ---------------------------------- CLIA-2: bracketed data is text, not markup


def test_attach_findings_keep_their_brackets():
    msg = "older than 5.0 [an earlier acceptance no longer applies: it was for 4.0]"
    finding = {"level": "blocker", "code": "TORQ_VERSION", "component": "stp1",
               "message": msg, "action": "upgrade [TorQ]"}  # fmt: skip
    out = _printed(attach_output.render_findings, attach_output.Output(False, False), [finding])
    assert "[an earlier acceptance no longer applies: it was for 4.0]" in out
    assert "upgrade [TorQ]" in out


def test_attach_stage_and_step_tables_keep_their_brackets():
    out = attach_output.Output(False, False)
    stages = [{"stage": "apply", "status": "failed", "detail": ODBC}]
    steps = [{"op": "create", "process": "rdb1", "table": "t", "outcome": "failed",
              "detail": ODBC}]  # fmt: skip
    checks = [{"name": "reach", "ok": False, "detail": ODBC}]
    assert ODBC in _printed(attach_output.stages_table, out, stages)
    assert ODBC in _printed(attach_output.steps_table, out, "Apply", steps)
    assert ODBC in _printed(attach_output.checks_table, out, checks)


def test_sources_check_keeps_a_bracketed_diagnostic(monkeypatch):
    from uqs.cli.config.source_check import sources_check

    row = {"source": "demo_src", "status": "failed", "stage": "connect", "rows": None,
           "elapsed_ms": 3, "diagnostic": ODBC}  # fmt: skip
    monkeypatch.setattr(live_check, "check", lambda *a, **k: [row])
    kw = {"range_from": None, "range_to": None, "day": None, "odbc": None, "as_json": False}
    assert ODBC in _printed(sources_check, ["demo_src"], timeout=1.0, last=60.0, **kw)


def test_hdb_scope_refusal_keeps_its_brackets():
    handle = hdb_scope.Handle(kind="hdb", hdb="/nowhere", source="--hdb", paths=None)  # ty: ignore[invalid-argument-type]
    plan = {"status": "refused", "refused": ODBC}
    assert ODBC in _printed(hdb_scope.finish, handle, plan, None, False)


# -------------------------------- CLIA-3: a stop with nothing running says so


@pytest.mark.parametrize(("pid", "said"), [(None, "was not running"), (42, "connector stopped")])
def test_connector_stop_says_whether_anything_ran(monkeypatch, pid, said):
    monkeypatch.setattr(crypto, "stop_crypto_recorder", lambda paths, kill=False: pid)
    result = runner.invoke(cli.app, ["connector", "stop", "crypto"])
    assert result.exit_code == 0, result.output
    assert said in result.output


# --------------------------- CLIA-4: a capitalized first word is not a level


def test_logs_json_keeps_a_capitalized_first_word():
    rec = line_record("2026-01-02T03:04:05Z Error connecting to broker")
    assert (rec["level"], rec["message"]) == (None, "Error connecting to broker")


@pytest.mark.parametrize(
    "line", ["2026-01-02T03:04:05Z ERROR boom", "2026-01-02T03:04:05Z [error] boom"]
)
def test_logs_json_reads_an_upper_case_or_bracketed_level(line):
    assert line_record(line) == {"time": "2026-01-02T03:04:05+00:00", "level": "ERROR",
                                 "message": "boom"}  # fmt: skip


# ---------------------------------------- CLIA-19: --help in a cron entry's run


@pytest.mark.parametrize("flag", ["--help", "-h"])
def test_cron_run_refuses_a_help_option_and_prints_nothing(capsys, flag):
    with pytest.raises(UqsError, match=rf"asks for help \({flag}\)"):
        parse_run(["status", flag])
    assert capsys.readouterr().out == ""


# ----------------------------------------- CLIA-20: no hidden-alias leftovers


def test_attachment_add_extra_words_are_a_usage_error():
    result = runner.invoke(cli.app, ["job", "attachment", "add", "demo_att", "demo_job", "plan"])
    assert result.exit_code == 2
    assert "unexpected extra argument" in result.output.lower()


# ------------------------------------- ERRMSG-18: --last 0m names what was given


def test_last_zero_names_the_value_as_written():
    with pytest.raises(typer.BadParameter, match="'0m': the range must be longer than zero"):
        span_seconds("0m")
    assert span_seconds("5m") == 300.0


def test_last_zero_on_a_command_names_the_value_as_written():
    result = runner.invoke(cli.app, ["config", "sources", "check", "demo_src", "--last", "0m"])
    assert result.exit_code == 2
    assert "'0m': the range must be longer than zero" in result.output
    assert "0.0" not in result.output


def test_a_loguru_line_with_pipes_in_its_message_is_not_read_as_a_torq_line():
    rec = line_record("2026-01-02 03:04:05.123 | INFO | m:f:1 | a | b | c | d")  # U5
    assert rec["level"] == "INFO" and rec["time"] is not None
    assert rec["message"].endswith("a | b | c | d")


def test_tail_lines_splits_on_newline_only(tmp_path):
    from uqs.stack import follow

    f = tmp_path / "x.log"
    f.write_bytes(b"one\ntwo\x0cstill two\nthree\n")  # U4: a form feed is not a line end
    assert follow.tail_lines(f, 2) == ["two\x0cstill two", "three"]


@pytest.mark.parametrize(
    ("line", "level", "message"),
    [
        ("2026-12-01T10:00:00Z INFO -5 bps slippage", "INFO", "-5 bps slippage"),
        ("2026-12-01T10:00:00Z -5 bps slippage", None, "-5 bps slippage"),
        ("2026-12-01 10:00:00,123 - INFO - -5 bps", "INFO", "-5 bps"),
        ("[2026-12-01 10:00:00] - started", None, "started"),
        ("2026-12-01T10:00:00Z -EURUSD fell", None, "-EURUSD fell"),
        # Python logging's asctime-levelname-message, dashes glued on
        ("2026-12-01 10:00:00,123-INFO-msg", "INFO", "msg"),
        ("2026-12-01 10:00:00,123-[INFO]-x", "INFO", "x"),
        ("2026-12-01T10:00:00Z -INFO- x", "INFO", "x"),
        ("2026-12-01T10:00:00Z--INFO x", "INFO", "x"),
        ("2026-12-01T10:00:00Z INFO -", "INFO", ""),
        ("2026-12-01T10:00:00Z INFO ---", "INFO", ""),
    ],
)
def test_logs_json_keeps_a_messages_leading_minus(line, level, message):
    rec = line_record(line)
    assert (rec["level"], rec["message"]) == (level, message)


def test_what_a_generator_a_file_or_an_error_said_is_printed_not_read_as_markup(monkeypatch):
    """Each raised MarkupError at `[/var/x]`, and dropped `[red]` (hunt 1225)."""
    said = "see [/var/x] [red] C:\\"  # Rich's escape() doubles a last backslash
    refused = subprocess.CompletedProcess([], 1, "", said)
    assert said + "\n" in _printed(regenerate._report, ("derive.py",), refused)
    monkeypatch.setattr(sources.source_settings, "describe", lambda *_: (said, [{
        "source": "s", "transport": "odbc", "origin": said, "secret_env": "", "problems": [said],
    }]))  # fmt: skip
    shown = _printed(sources.sources_show, SimpleNamespace(invoked_subcommand=None))
    assert shown.count(said) == 3 and said + "\\" not in shown
