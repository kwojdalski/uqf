"""`uqs data sym check` and `uqs data sym compact` (#3494): the command line over scripts/hdb/sym.q.

What the script decides is held by tests/q/test_hdb_sym.q; here, that the command names the
HDB as every data command does, shows the plan, asks before a write, runs the script a
second time only to apply, and asks the readers to reload after."""

from __future__ import annotations

import json

import pytest
from plain_cli import PlainRunner

from uqs import cli
from uqs.stack import hdb_sym

runner = PlainRunner()

PLAN = {
    "ok": True, "hdb": "x", "status": "planned", "problems": [],
    "domains": [
        {"domain": "sym", "entries": 7, "used": 3, "unused": 4, "duplicates": 1, "columns": 2}
    ],
    "steps": [{"domain": "sym", "entries": 7, "after": 3, "columns": 2}], "exit_code": 0,
}  # fmt: skip


@pytest.fixture
def calls(tmp_path, monkeypatch):
    seen: list[dict] = []

    def fake(paths, hdb, *, compact, apply):
        seen.append({"hdb": hdb, "compact": compact, "apply": apply})
        if apply:
            return {"ok": True, "status": "applied", "backup": "b", "moved": 3, "exit_code": 0}
        return PLAN if compact else {**PLAN, "status": "ok", "steps": []}

    monkeypatch.setattr(hdb_sym, "run", fake)
    (tmp_path / "hdb").mkdir()
    return {"seen": seen, "hdb": str(tmp_path / "hdb")}


def test_check_reports_and_writes_nothing(calls):
    result = runner.invoke(cli.app, ["data", "sym", "check", "--hdb", calls["hdb"], "--json"])
    assert result.exit_code == 0, result.output
    assert json.loads(result.output)["domains"][0]["unused"] == 4
    assert calls["seen"] == [{"hdb": calls["hdb"], "compact": False, "apply": False}]


def test_compact_without_apply_is_the_plan_alone(calls):
    result = runner.invoke(cli.app, ["data", "sym", "compact", "--hdb", calls["hdb"]])
    assert result.exit_code == 0, result.output
    assert "7 -> 3 entries" in result.output
    assert [c["apply"] for c in calls["seen"]] == [False]


def test_compact_with_apply_and_yes_applies_once_after_the_plan(calls):
    result = runner.invoke(
        cli.app, ["data", "sym", "compact", "--hdb", calls["hdb"], "--apply", "--yes", "--json"]
    )
    assert result.exit_code == 0, result.output
    doc = json.loads(result.output)
    assert doc["status"] == "applied"
    assert [c["apply"] for c in calls["seen"]] == [False, True]
    assert doc["readers"][0]["outcome"] == "not asked", (
        "an --hdb HDB's readers are told how, not asked"
    )


def test_json_without_yes_is_refused_and_writes_nothing(calls, terminal, monkeypatch):
    """#2229: --json never asks - a refusal, exit 1 - though a terminal would say y."""
    line = ["data", "sym", "compact", "--hdb", calls["hdb"], "--apply", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *line])  # json_requested reads it
    result = runner.invoke(cli.app, line, input="y\n")
    assert result.exit_code == 1, result.output
    d = json.loads(result.stdout)
    assert d["ok"] is False and "cannot ask for confirmation: add --yes to write" in d["error"]
    assert [c["apply"] for c in calls["seen"]] == [False], "only the plan ran"


def test_an_attachment_is_refused_saying_why(calls):
    result = runner.invoke(cli.app, ["data", "sym", "check", "--attachment", "prod"])
    assert result.exit_code != 0
    assert not calls["seen"]
