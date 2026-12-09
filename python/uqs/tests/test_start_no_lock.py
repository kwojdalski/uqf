"""`uqs start` / `uqs restart --no-lock [--reason TEXT]`: no locks for what it starts (#3484).

The q half is tests/q/test_uqs_hdb_fence.q, test_torq_pipeline.q and
test_torq_compress_survey.q (a process loaded with `-no_lock` has its locks
lifted). Here: what reaches torq.sh's start line, what is recorded, and that a
start without the option changes nothing.
"""

from __future__ import annotations

import dataclasses
import json
from types import SimpleNamespace
from typing import Any

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs import paths as stack_paths
from uqs.cli.fleet import lifecycle, start_override_opts
from uqs.stack import no_lock, runtime, start_overrides, stopping

runner = CliRunner()
WHY = "reload the day beside the end of day"


@pytest.fixture
def launch(monkeypatch, tmp_path):
    """The torq.sh command lines `start`/`restart` would run, and the record's directory."""
    paths = dataclasses.replace(stack_paths.default_paths(), torqdata=tmp_path / "data")
    monkeypatch.setattr(start_override_opts, "_paths", lambda: paths)
    monkeypatch.setattr(lifecycle, "_running", lambda port: set())
    seen: list[list[str]] = []

    def run(_paths, args, **_kw):
        seen.append(list(args))
        return SimpleNamespace(returncode=0, stdout="", stderr="")

    monkeypatch.setattr(runtime, "run_torq_sh", run)
    monkeypatch.setattr(stopping, "stop", lambda *a, **k: SimpleNamespace(returncode=0))
    monkeypatch.setattr(lifecycle.start_check, "confirm", lambda *a, **k: [])
    monkeypatch.setattr(lifecycle.start_check, "snapshot", lambda *a, **k: None)
    monkeypatch.setattr(lifecycle.start_follow, "procnames_started_by", lambda n, p: n.split())
    monkeypatch.setattr(lifecycle, "_launch_checks", lambda *a, **k: None)
    return SimpleNamespace(seen=seen, log=paths.torqdata / start_overrides.OVERRIDES_LOG)


def _record(launch) -> list[dict[str, Any]]:
    return (
        [json.loads(x) for x in launch.log.read_text().splitlines()] if launch.log.is_file() else []
    )


@pytest.mark.parametrize("verb", ["start", "restart"])
def test_no_lock_puts_the_flag_and_the_hex_reason_on_the_start_line(launch, verb):
    result = runner.invoke(cli.app, [verb, "rdb1", "--no-lock", "--reason", WHY])
    assert result.exit_code == 0, result.output
    (args,) = launch.seen
    assert args == [verb, "rdb1", "-extras", "-no_lock", "-lock_reason", WHY.encode().hex()]


def test_no_lock_without_a_reason_carries_the_flag_alone(launch):
    assert runner.invoke(cli.app, ["start", "rdb1", "--no-lock"]).exit_code == 0
    assert launch.seen == [["start", "rdb1", "-extras", "-no_lock"]]


def test_no_lock_joins_trace_in_one_extras(launch):
    assert runner.invoke(cli.app, ["start", "rdb1", "--no-lock", "--trace"]).exit_code == 0
    assert launch.seen == [["start", "rdb1", "-extras", "-trace", "-no_lock"]]


@pytest.mark.parametrize("verb", ["start", "restart"])
def test_without_no_lock_nothing_changes_and_nothing_is_recorded(launch, verb):
    assert runner.invoke(cli.app, [verb, "rdb1"]).exit_code == 0
    assert launch.seen == [[verb, "rdb1"]]
    assert _record(launch) == []


def test_a_start_without_locks_is_recorded_naming_the_processes_and_the_reason(launch):
    assert (
        runner.invoke(cli.app, ["start", "wdb1", "rdb1", "--no-lock", "--reason", WHY]).exit_code
        == 0
    )
    (entry,) = _record(launch)
    assert entry["override"] == "--no-lock"
    assert (entry["command"], entry["processes"], entry["reason"]) == ("start", "wdb1 rdb1", WHY)
    assert entry["risk"] == no_lock.RISK


def test_it_warns_loudly_at_the_start(launch, capsys):
    from loguru import logger

    lines: list[str] = []
    sink = logger.add(lambda m: lines.append(str(m)), level="WARNING")
    try:
        assert (
            runner.invoke(cli.app, ["restart", "wdb1", "--no-lock", "--reason", WHY]).exit_code == 0
        )
    finally:
        logger.remove(sink)
    text = " ".join(lines)
    assert "uqs restart: locks lifted for this run: " + WHY in text
    assert "Risk: " + no_lock.RISK in text


def test_a_dry_run_shows_the_flag_and_records_nothing(launch):
    result = runner.invoke(cli.app, ["start", "rdb1", "--no-lock", "--dry-run"])
    assert result.exit_code == 0, result.output
    assert "-no_lock" in result.output
    assert launch.seen == [] and _record(launch) == []


def test_a_reason_alone_is_refused(launch):
    result = runner.invoke(cli.app, ["start", "rdb1", "--reason", WHY])
    assert result.exit_code != 0
    assert launch.seen == []
