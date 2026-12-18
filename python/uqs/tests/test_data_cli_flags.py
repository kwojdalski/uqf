"""`uqs data` flags refused or carried as they are given (#3246): an empty path is
never the working directory, an option of the other mode is refused rather than
ignored, a zero is a value given, a resume command logs in as the run did, and an
empty listing still refuses an unknown --sort and still writes its --export.

Each refusal happens before anything reads an HDB or starts a process, so nothing
here needs q.
"""

from __future__ import annotations

from dataclasses import replace
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import pytest
import typer
from plain_cli import PlainRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.cli.common.shared import app
from uqs.cli.config import lists
from uqs.cli.data import replay_hdb
from uqs.stack import replay_hdb as engine


def run(*argv: str):
    return PlainRunner().invoke(app, list(argv), env={"COLUMNS": "300"})


def said(result) -> str:
    """A usage error's panel as one line: unstyled (PlainRunner), its border and
    wrapping removed, whatever the terminal's width."""
    return " ".join(result.output.replace("│", " ").split())


@pytest.mark.parametrize(
    "argv",
    [
        ("data", "check", "--hdb", "", "--table", "t"),
        ("data", "alter", "--table", "t", "--hdb", "", "--reorder", "a,b"),
        ("data", "replay", "--hdb", "", "--tplogdir", "x"),
        ("data", "compress", "--report", "--hdb", ""),
        ("data", "sample", "--hdb", "", "--into-hdb", "x", "--date", "2026-11-19"),
    ],
)
def test_an_empty_hdb_is_refused_by_name_never_the_working_directory(argv, tmp_path, monkeypatch):
    """`--hdb ""` was Path("."): check, alter and replay acted on the directory the
    command ran in (#3246). Refused as the flags are read, exit 2."""
    monkeypatch.chdir(tmp_path)
    result = run(*argv)
    assert result.exit_code == 2, result.output
    assert "is empty - give a path, or leave --hdb out" in said(result)


@pytest.mark.parametrize(
    ("argv", "flag"),
    [
        (("data", "compress", "--offline", "--hdb", "h", "--table", "t", "--stop-file", ""),
         "--stop-file"),
        (("data", "compress", "--offline", "--hdb", "h", "--table", "t", "--tmp-dir", ""),
         "--tmp-dir"),
        (("data", "compress", "--report", "--hdb", "h", "--sort-csv", ""), "--sort-csv"),
        (("data", "sample", "--hdb", "h", "--into-hdb", "", "--date", "2026-11-19"),
         "--into-hdb"),
        (("data", "replay", "--tplogdir", ""), "--tplogdir"),
        (("data", "replay", "--tplogdir", "x", "--schema-file", ""), "--schema-file"),
        (("data", "replay", "--into-tickerplant", "--hdb", "h", "--table", "t", "--stop-file", ""),
         "--stop-file"),
        (("config", "sources", "check", "x", "--odbc-home", ""), "--odbc-home"),
    ],
)  # fmt: skip
def test_every_empty_path_option_is_refused_by_name(argv, flag, tmp_path, monkeypatch):
    """#3345 CLIA3-1: CLIA-5's fix covered --hdb alone. `--stop-file ""` was the
    working directory - always there, so every offline run stopped at once, exit 0."""
    monkeypatch.chdir(tmp_path)
    result = run(*argv)
    assert result.exit_code == 2, result.output
    assert f"is empty - give a path, or leave {flag} out" in said(result)


@pytest.mark.parametrize(
    ("argv", "flag"),
    [
        (("--host", "far"), "--host"),
        (("--user", "someone"), "--user"),
        (("--password-env", "SOME_VAR"), "--password-env"),
    ],
)
def test_a_log_replay_refuses_the_options_only_from_hdb_uses(argv, flag, log_text):
    """--host and --user were taken by a log replay and ignored (#3246): one table of
    which mode owns each option, read both ways."""
    result = run("data", "replay", "--tplogdir", "/nowhere", *argv)
    assert result.exit_code == 2, result.output
    assert f"{flag} is for --into-tickerplant" in log_text()


def test_from_hdb_refuses_the_options_only_a_log_replay_uses(log_text):
    result = run("data", "replay", "--into-tickerplant", "--schema-file", "s.q", "--port", "9")
    assert result.exit_code == 2, result.output
    assert "--schema-file is for a log replay: not with --into-tickerplant" in log_text()


def test_from_hdb_given_a_path_points_at_hdb(log_text):
    """ERRMSG3-12: `--into-tickerplant DIR` puts DIR in PROC, and the refusal talked about PROC."""
    result = run("data", "replay", "--into-tickerplant", "/data/hdb", "--table", "trade")
    assert result.exit_code == 2, result.output
    assert (
        "'/data/hdb' is not a process: --into-tickerplant takes no value - name the HDB with --hdb"
        in (log_text())
    )


def _request(**kw: Any) -> engine.Request:
    base = engine.Request(
        root=Path("/data/hdb"), tables=("book",), start=datetime(2026, 11, 17, tzinfo=UTC),
        end=datetime(2026, 11, 18, tzinfo=UTC), speed=2.0, host="tp.example", port=9000,
        offset=0.0, max_rows=1000, stop_file=None, stop_at=None, progress_every=5.0,
        user=replay_hdb.DEFAULT_USER, password="",
    )  # fmt: skip
    return replace(base, **kw)


def test_a_resume_command_logs_in_as_the_run_did_and_keeps_its_stop_file():
    """The resume line dropped --user, --password-env and --stop-file (#3246): the
    rest was sent as the default user, or could not be stopped by the same file."""
    req = _request(user="replayer", password="secret", stop_file=Path("/run/stop"))
    line = replay_hdb.resume_command(req, "2026.11.17D06:00:00", "TP_PASSWORD")
    assert "--user replayer" in line and "--password-env TP_PASSWORD" in line
    assert "--stop-file /run/stop" in line and line.endswith("--apply")
    assert "secret" not in line, "the variable is named, never the password"
    plain = replay_hdb.resume_command(_request(), "2026.11.17D06:00:00")
    assert "--user" not in plain and "--password-env" not in plain and "--stop-file" not in plain


@pytest.mark.parametrize(
    ("argv", "flag"),
    [
        (("--gzip-level", "0"), "--gzip-level"),
        (("--older-than", "0"), "--older-than"),
        (("--blocksize", "0"), "--blocksize"),
        (("--base-port", "7000"), "--base-port"),
    ],
)
def test_report_refuses_a_plan_option_even_at_zero(argv, flag, log_text):
    """--report took `--gzip-level 0` - a value given, read as falsy - and
    --base-port, and ignored both (#3246)."""
    result = run("data", "compress", "--report", *argv)
    assert result.exit_code == 2, result.output
    assert f"--report reads the whole HDB and changes nothing: not with {flag}" in log_text()


@pytest.mark.parametrize("argv", [(), ("--offline",)])
def test_limit_is_refused_where_nothing_lists_partitions(argv, log_text):
    """--limit outside --report was accepted and ignored (#3246)."""
    result = run("data", "compress", "--limit", "3", *argv)
    assert result.exit_code == 2, result.output
    assert "--limit is for --report without --offline" in log_text()


def test_an_empty_listing_refuses_an_unknown_sort_by_its_declared_columns(log_text):
    """A listing whose columns are declared took any --sort while it was empty (#3246)."""
    with pytest.raises(typer.Exit) as exit_:
        lists._print("entries", None, None, "bogus", False, False, False,
                     rows=list, columns=("entry", "cron"))  # fmt: skip
    assert exit_.value.exit_code == 2
    assert "cannot sort by 'bogus'" in log_text()


def test_target_list_with_no_targets_still_writes_its_export(tmp_path, monkeypatch):
    """`target list --export FILE` with no targets wrote nothing, silently (#3246)."""
    monkeypatch.setattr(lists.listing, "list_items", lambda *a, **kw: [])
    out = tmp_path / "targets.csv"
    result = run("target", "list", "--export", str(out))
    assert result.exit_code == 0, result.output
    assert out.exists()


def test_a_resume_command_keeps_the_speed_and_progress_interval_exactly():
    """V15: `:g` rounded --speed to six digits, and --progress-every was dropped."""
    line = replay_hdb.resume_command(
        _request(speed=1.2345678, progress_every=0.5), "2026.11.17D06:00:00"
    )
    assert "--speed 1.2345678 " in line and "--progress-every 0.5" in line
    assert "--progress-every" not in replay_hdb.resume_command(_request(), "2026.11.17D06:00:00")
