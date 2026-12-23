"""`uqs status` and a live schema change: one line a change today (summary/summary_live.py)."""

from __future__ import annotations

import json
from types import SimpleNamespace
from typing import Any, cast

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.summary import summary as summary_cli
from uqs.cli.summary import summary_live

CHANGE = {
    "table": "quote",
    "ts": "2026-12-20T14:02:31.123456789",
    "version": 1,
    "columns": ["venue"],
    "padded": 312,
}


def test_the_line_names_the_table_the_time_and_the_padded_rows():
    assert (
        summary_live.line(CHANGE)
        == "quote: live schema change at 14:02 (experimental), 312 old-shape rows padded"
    )


def test_a_stack_whose_plant_is_down_has_no_changes_and_asks_nobody(monkeypatch):
    def refuse(*_a, **_k):
        raise AssertionError("asked a plant that is not up")

    monkeypatch.setattr(summary_live, "IpcPlant", refuse)
    assert summary_live.changes(cast(Any, SimpleNamespace()), None, {"rdb1"}) == []


def test_status_json_carries_the_live_change(monkeypatch):
    rows = [{"Process": "stp1", "Status": "up", "Port": "6000"}]
    gathered = SimpleNamespace(
        result=SimpleNamespace(returncode=0), rows=rows, heartbeats=None, silent=[], failing=[]
    )
    monkeypatch.setattr(summary_cli, "gather", lambda *_a: gathered)
    monkeypatch.setattr(summary_live, "changes", lambda *_a: [CHANGE])
    monkeypatch.setattr("sys.argv", ["uqs", "status", "--json"])
    doc = json.loads(CliRunner().invoke(cli.app, ["status", "--json"]).stdout)
    assert doc["live_schema"] == [CHANGE]


class _Plant:
    def __init__(self, has):
        self.has = has

    def has_change_function(self):
        return self.has

    def status(self):
        return [CHANGE]


def test_a_plant_without_the_function_shows_nothing_whatever_this_shell_exports(monkeypatch):
    monkeypatch.setenv("UQF_EXPERIMENTAL_LIVE_SCHEMA", "1")
    monkeypatch.setattr(summary_live, "IpcPlant", lambda *a: _Plant(False))
    assert summary_live.changes(cast(Any, SimpleNamespace()), None, {"stp1"}) == []


def test_a_plant_with_the_function_is_read_though_this_shell_has_no_switch(monkeypatch):
    monkeypatch.delenv("UQF_EXPERIMENTAL_LIVE_SCHEMA", raising=False)
    monkeypatch.setattr(summary_live, "IpcPlant", lambda *a: _Plant(True))
    assert summary_live.changes(cast(Any, SimpleNamespace()), None, {"stp1"}) == [CHANGE]


def test_a_malformed_credential_is_logged_not_asked(monkeypatch):
    said = []
    monkeypatch.setenv("UQF_LIVE_SCHEMA_CREDENTIAL", "ops")
    monkeypatch.setattr(summary_live, "log", SimpleNamespace(warning=lambda *a: said.append(a)))
    monkeypatch.setattr(summary_live, "IpcPlant", lambda *a: pytest.fail("asked"))
    assert summary_live.changes(cast(Any, SimpleNamespace()), None, {"stp1"}) == []
    assert said and "must be user:password" in str(said[0][1])
