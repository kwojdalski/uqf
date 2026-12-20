"""Regressions from the 2026-12-20 hunt of the uqs CLI under --runtime and --target
(cliout#n / runtimes#n in each test's docstring)."""

from __future__ import annotations

import json

import pytest
from typer.testing import CliRunner

from uqs.cli import app
from uqs.runtimes import RUNTIME_ENV


def _json(args: list[str], runtime: str, monkeypatch: pytest.MonkeyPatch) -> tuple[int, dict]:
    monkeypatch.setenv(RUNTIME_ENV, runtime)
    monkeypatch.setattr("sys.argv", ["uqs", *args, "--json"])  # json_requested reads argv
    done = CliRunner().invoke(app, [*args, "--json"])
    return done.exit_code, json.loads(done.stdout)


def test_profile_show_refuses_what_start_refuses(monkeypatch):
    """cliout#5: `--runtime torq profile show fx` listed 23 processes torq does not have."""
    code, doc = _json(["profile", "show", "fx"], "torq", monkeypatch)
    assert code == 1
    assert "no profile 'fx' in the torq runtime - `uqs --runtime torq profile list`" in doc["error"]
    code, doc = _json(["profile", "show", "essential"], "torq", monkeypatch)
    assert code == 0 and "fxfeed1" not in doc["processes"]


def test_a_dry_run_of_a_job_the_runtime_lacks_is_refused(monkeypatch):
    """cliout#9: `--runtime fx job run alert_sink --once --dry-run` was ok with nothing to run."""
    code, doc = _json(["job", "run", "alert_sink", "--once", "--dry-run"], "fx", monkeypatch)
    assert code == 1 and "no process 'alert_sink1'" in doc["error"], doc


def test_job_list_lists_only_the_runtime_s_jobs(monkeypatch):
    """cliout#6: `--runtime torq job list` listed all of uqf's jobs; under fx, ones fx lacks."""
    code, doc = _json(["job", "list"], "torq", monkeypatch)
    assert code == 1 and "the torq runtime has none of them" in doc["error"]
    code, doc = _json(["job", "list"], "fx", monkeypatch)
    assert code == 0 and "alert_sink" not in {j["job"] for j in doc["jobs"]}
    assert "fx_feed" in {j["job"] for j in doc["jobs"]}


def test_an_override_is_judged_against_every_runtime_that_applies_it():
    """cliout#7: under torq, `config set rdb1 port=<uqf's hdb1 port>` passed, and uqf's
    rdb1 and hdb1 then shared a port: process_overrides.csv is every runtime's."""
    from uqs.paths import UqsError, paths_for_root, repo_root
    from uqs.stack import procs

    uqf, torq = paths_for_root(repo_root(), "uqf"), paths_for_root(repo_root(), "torq")
    taken = procs.get_process_config(uqf, "hdb1", resolve=True)["port"]
    assert taken != procs.get_process_config(torq, "hdb1", resolve=True)["port"]
    with pytest.raises(UqsError, match="in the uqf runtime, which applies the same override"):
        procs.set_process_configs(torq, "rdb1", [("port", taken)], dry_run=True)


def test_a_connector_is_held_to_the_runtime_s_plant():
    """runtimes#1: under fx, the kafka connector passed the plant check for kafka_message,
    a table fx's plant does not hold, so the tickerplant would drop every row."""
    from uqs.external import feeds
    from uqs.model.runtime_members import plant_tables
    from uqs.paths import paths_for_root, repo_root
    from uqs.runtimes import RUNTIMES

    kafka = feeds.discover()["kafka"]
    assert "kafka_message" not in (plant_tables(RUNTIMES["fx"]) or {"kafka_message"})
    assert "kafka_message" in feeds.unplanted(kafka, paths_for_root(repo_root(), "fx"))
    assert feeds.unplanted(kafka, paths_for_root(repo_root(), "uqf")) == []
