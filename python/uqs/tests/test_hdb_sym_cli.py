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

    def fake(paths, hdb, *, compact, apply, wdb=None, no_wdb=False, planned=None):
        seen.append(
            {"hdb": hdb, "compact": compact, "apply": apply, "wdb": wdb, "no_wdb": no_wdb,
             "planned": planned}
        )  # fmt: skip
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
    assert [(c["hdb"], c["compact"], c["apply"]) for c in calls["seen"]] == [
        (calls["hdb"], False, False)
    ]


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


def test_a_directory_named_with_hdb_must_say_its_wdb_or_that_there_is_none(calls):
    """#3498: a compaction cannot see a WDB's splays outside the root, so an HDB that is
    not this runtime's is told where it is (--wdb) or that there is none (--no-wdb)."""
    base = ["data", "sym", "check", "--hdb", calls["hdb"]]
    runner.invoke(cli.app, base)
    runner.invoke(cli.app, [*base, "--no-wdb"])
    runner.invoke(cli.app, [*base, "--wdb", "/somewhere/wdb"])
    got = [(c["wdb"], c["no_wdb"]) for c in calls["seen"]]
    assert got == [(None, False), (None, True), ("/somewhere/wdb", False)]
    both = runner.invoke(cli.app, [*base, "--no-wdb", "--wdb", "/x"])
    assert both.exit_code != 0


def test_a_runtimes_own_hdb_names_its_wdb_directory_when_it_has_one(tmp_path):
    from types import SimpleNamespace
    from typing import Any, cast

    from uqs.cli.data import hdb_sym as cli_sym

    handle = cast(
        Any, SimpleNamespace(kind="runtime", hdb="x", paths=SimpleNamespace(torqdata=tmp_path))
    )
    assert cli_sym._wdb(handle, None, False) == {"no_wdb": True}  # none written: none to name
    (tmp_path / "wdbhdb").mkdir()
    assert cli_sym._wdb(handle, None, False) == {"wdb": str(tmp_path / "wdbhdb")}


def test_apply_passes_the_plan_it_confirmed_to_the_script(calls):
    runner.invoke(
        cli.app,
        ["data", "sym", "compact", "--hdb", calls["hdb"], "--apply", "--yes", "--no-wdb"],
    )
    assert [c["planned"] for c in calls["seen"]] == [None, "sym:7:3:2"]


def test_a_refusal_says_why_in_the_text_output(tmp_path, monkeypatch):
    """C06: the reason was only in --json; the text said `refused` and nothing else."""
    refused = {
        "ok": False, "status": "refused", "exit_code": 1, "problems": [],
        "refused": "the HDB write lock is held - held by pid 7",
    }  # fmt: skip
    plan = {**PLAN, "domains": [{"domain": "ven", "entries": None, "columns": 1}]}

    def fake(paths, hdb, *, compact, apply, **kw):
        return refused if apply else plan

    monkeypatch.setattr(hdb_sym, "run", fake)
    (tmp_path / "hdb").mkdir()
    result = runner.invoke(
        cli.app,
        [
            "data",
            "sym",
            "compact",
            "--hdb",
            str(tmp_path / "hdb"),
            "--apply",
            "--yes",
            "--no-wdb",
        ],
    )
    assert result.exit_code == 1, result.output
    assert "refused: the HDB write lock is held - held by pid 7" in result.output
    assert "ven: unreadable" in result.output and "None" not in result.output
    only = runner.invoke(
        cli.app, ["data", "sym", "check", "--hdb", str(tmp_path / "hdb"), "--no-wdb"]
    )
    assert "dry run" not in only.output


def test_a_refused_plan_does_not_say_to_run_it_with_apply(tmp_path, monkeypatch):
    refused = {
        "ok": False, "status": "refused", "exit_code": 1, "problems": [],
        "refused": "/x does not exist",
    }  # fmt: skip
    monkeypatch.setattr(hdb_sym, "run", lambda *a, **k: refused)
    (tmp_path / "hdb").mkdir()
    result = runner.invoke(
        cli.app, ["data", "sym", "compact", "--hdb", str(tmp_path / "hdb"), "--apply", "--yes"]
    )
    assert result.exit_code == 1
    assert "refused: /x does not exist" in result.output
    assert "dry run" not in result.output and "--apply" not in result.output


def test_the_plan_a_run_confirmed_is_spelt_as_the_script_reads_it():
    assert hdb_sym.planned_spec(PLAN) == "sym:7:3:2"
    assert hdb_sym.planned_spec({"status": "interrupted"}) == "interrupted"
    assert hdb_sym.planned_spec({"status": "planned", "steps": []}) == "nothing"
    argv = hdb_sym.args("/h", compact=True, apply=True, wdb="/w", planned="sym:7:3:2")
    assert argv == ["-hdb", "/h", "-wdb", "/w", "-compact", "-apply", "-planned", "sym:7:3:2",
                    "-json", "-q"]  # fmt: skip


def test_no_hdb_yet_is_nothing_to_check_not_a_refusal(tmp_path, monkeypatch):
    """cli.md: no HDB is "nothing to show or do" (exit 0), as `data check` has it; an HDB
    named with --hdb that is not there is still refused."""
    (tmp_path / "data").mkdir()
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path / "data"))
    result = runner.invoke(cli.app, ["data", "sym", "check", "--no-wdb"])
    assert result.exit_code == 0 and "nothing to check" in result.output, result.output
    named = runner.invoke(cli.app, ["data", "sym", "check", "--hdb", str(tmp_path / "nope")])
    assert named.exit_code == 1, named.output


def test_a_relative_wdb_is_named_from_the_callers_directory(tmp_path, monkeypatch):
    """sym.q runs from the repository root: a relative --wdb would name another directory."""
    from pathlib import Path
    from types import SimpleNamespace
    from typing import Any, cast

    from uqs.cli.data import hdb_sym as cli_sym

    monkeypatch.chdir(tmp_path)
    handle = cast(Any, SimpleNamespace(kind="dir", hdb=str(tmp_path / "hdb"), paths=None))
    assert cli_sym._wdb(handle, Path("hs.wdb"), False) == {
        "wdb": str(tmp_path.resolve() / "hs.wdb")
    }
