"""`uqs table apply --experimental` (stack/live_schema.py, cli/table/apply.py), with the running
   stack and the
disk work stood in for: each refusal and its reason, the preview, and the ORDER of an apply
(regenerate, fill,
reload, then the plant - last, so a failure before it leaves the plant as it was)."""

from __future__ import annotations

import json
from types import SimpleNamespace

import pytest
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs import remedy
from uqs.cli.common.shared import app
from uqs.cli.table import apply as table_apply
from uqs.stack import live_schema

runner = CliRunner()

FOUND = {
    "tables": [
        {
            "name": "quote",
            "columns": [
                {"name": "time", "type": "p"},
                {"name": "sym", "type": "s"},
                {"name": "px", "type": "f"},
                {"name": "venue", "type": "s"},
            ],
        }
    ]
}


class FakePlant:
    """A stack that answers as scripted and records what it was asked."""

    calls: list[str] = []

    def __init__(self, *_a, **_k):
        pass

    live = ["time", "sym", "px"]
    types = ["p", "s", "f"]
    switch = True
    why = ""
    roll_s: int | None = 36000
    holders = [{"process": "rdb1", "rows": 1000, "free": 10**9}]

    def has_change_function(self):
        return self.switch

    def survey(self, table):
        if table != "quote":
            return None
        subs = [
            {"handle": 7, "who": "rdb1", "capable": True},
            {"handle": 8, "who": "metrics1", "capable": False},
        ]
        return {
            "columns": self.live,
            "types": self.types,
            "subscribers": subs,
            "roll_s": self.roll_s,
        }

    def check(self, table, names, types, declared):
        return self.why

    def holder_stats(self, table):
        return self.holders

    def add_column(self, table, names, types, declared, window_s=0):
        FakePlant.calls.append(f"plant {table} {names} {types} {declared}")
        return [{"handle": 7, "who": "rdb1", "capable": True, "outcome": "applied"}]


@pytest.fixture
def world(monkeypatch, tmp_path):
    FakePlant.calls = []
    for key, val in (
        ("switch", True),
        ("why", ""),
        ("roll_s", 36000),
        ("live", ["time", "sym", "px"]),
        ("types", ["p", "s", "f"]),
        ("holders", [{"process": "rdb1", "rows": 1000, "free": 10**9}]),
    ):
        monkeypatch.setattr(FakePlant, key, val)
    monkeypatch.delenv(remedy.VIA_TARGET_ENV, raising=False)
    monkeypatch.setattr(table_apply, "IpcPlant", FakePlant)
    monkeypatch.setattr(table_apply.plant_metadata_gen, "export", lambda root: FOUND)
    monkeypatch.setattr(table_apply, "_paths", lambda: SimpleNamespace(torqdata=tmp_path))
    monkeypatch.setattr(table_apply.attach_config, "names", lambda: [])
    monkeypatch.setattr(
        table_apply, "_regenerate", lambda paths: FakePlant.calls.append("regenerate") or True
    )
    monkeypatch.setattr(table_apply, "_fill", lambda paths: FakePlant.calls.append("fill") or True)
    monkeypatch.setattr(
        table_apply.hdb_alter,
        "reload_own_readers",
        lambda paths, port=None: FakePlant.calls.append("reload") or [],
    )
    return tmp_path


def said(r, capsys):
    """Everything the command printed: its stdout, and the refusal it logged to stderr."""
    return r.output + capsys.readouterr().err


def run(*argv, json_out=False, monkeypatch=None):
    line = ["table", "apply", "--table", "quote", *argv]
    if json_out:
        line.append("--json")
        if monkeypatch is not None:
            monkeypatch.setattr("sys.argv", ["uqs", *line])
    return runner.invoke(app, line)


def test_without_experimental_it_refuses_and_names_the_restart(world, capsys):
    r = run()
    assert r.exit_code == 1
    out = said(r, capsys)
    assert "live schema changes are experimental; pass --experimental" in out
    assert "restart the stack to pick up plant_tables.q" in out


def test_the_preview_says_what_would_be_added_and_who_is_plain_and_changes_nothing(world):
    r = run("--experimental")
    assert r.exit_code == 0, r.output
    assert "add venue (s) at the end" in r.output
    assert "rdb1 (handle 7): takes the notice" in r.output
    assert "metrics1 (handle 8): PLAIN: keeps the old shape" in r.output
    assert "dry run: nothing was changed" in r.output
    assert FakePlant.calls == []


def test_the_preview_as_json(world, monkeypatch):
    r = run("--experimental", json_out=True, monkeypatch=monkeypatch)
    doc = json.loads(r.output)
    assert doc["ok"] and doc["dry_run"] and not doc["applied"]
    assert doc["added"] == [{"column": "venue", "type": "s"}]
    assert [s["capable"] for s in doc["subscribers"]] == [True, False]


@pytest.mark.parametrize(
    ("setup", "said_text"),
    [
        (
            lambda m, w: m.setattr(FakePlant, "switch", False),
            "started without UQF_EXPERIMENTAL_LIVE_SCHEMA=1",
        ),
        (lambda m, w: m.setenv(remedy.VIA_TARGET_ENV, "prod"), "on a target need a release"),
        (
            lambda m, w: m.setattr(table_apply.attach_config, "names", lambda: ["prod"]),
            "attachments exist (prod)",
        ),
        (
            lambda m, w: m.setattr(
                FakePlant, "why", "qtorq.schema: quote is keyed - restart the stack instead"
            ),
            "is keyed",
        ),
        (
            lambda m, w: (
                m.setattr(FakePlant, "live", ["time", "px"])
                or m.setattr(FakePlant, "types", ["p", "f"])
            ),
            "only columns appended at the end",
        ),
        (lambda m, w: m.setattr(FakePlant, "roll_s", 60), "day rolls in 60s"),
        (
            lambda m, w: m.setattr(
                FakePlant, "holders", [{"process": "rdb1", "rows": 200_000_000, "free": 10**12}]
            ),
            "cap 100,000,000",
        ),
        (
            lambda m, w: m.setattr(
                FakePlant, "holders", [{"process": "wdb1", "rows": 5_000_000, "free": 10_000_000}]
            ),
            "over 25%",
        ),
    ],
    ids=[
        "switch-off",
        "target",
        "attachment",
        "plant-refusal",
        "non-append",
        "eod",
        "rows",
        "headroom",
    ],
)
def test_each_refusal_names_its_reason_and_applies_nothing(
    world, monkeypatch, capsys, setup, said_text
):
    setup(monkeypatch, world)
    r = run("--experimental", "--apply", "--yes")
    assert r.exit_code == 1, r.output
    assert said_text in said(r, capsys)
    assert FakePlant.calls == []


def test_a_large_table_is_a_warning_not_a_refusal(world, monkeypatch):
    monkeypatch.setattr(
        FakePlant, "holders", [{"process": "rdb1", "rows": 20_000_000, "free": 10**12}]
    )
    r = run("--experimental")
    assert r.exit_code == 0 and "warning:" in r.output and "pause it briefly" in r.output


def test_nothing_to_do_when_the_plant_already_has_the_columns(world, monkeypatch):
    monkeypatch.setattr(FakePlant, "live", ["time", "sym", "px", "venue"])
    monkeypatch.setattr(FakePlant, "types", ["p", "s", "f", "s"])
    r = run("--experimental", "--apply", "--yes")
    assert r.exit_code == 0 and "already has every column" in r.output
    assert FakePlant.calls == []


def test_apply_runs_regenerate_then_fill_then_reload_then_the_plant(world):
    r = run("--experimental", "--apply", "--yes")
    assert r.exit_code == 0, r.output
    assert FakePlant.calls == [
        "regenerate",
        "fill",
        "reload",
        "plant quote ['venue'] s ['time', 'sym', 'px', 'venue']",
    ]
    assert "added in the running stack" in r.output
    assert (
        "1 subscriber(s) take no notice" not in r.output
    )  # the stub plant's outcome list has none plain


def test_a_failing_step_before_the_plant_leaves_the_plant_alone(world, monkeypatch):
    def boom(paths):
        raise live_schema.UqsError("the HDB is locked")

    monkeypatch.setattr(table_apply, "_fill", boom)
    r = run("--experimental", "--apply", "--yes")
    assert r.exit_code == 1  # the lock's refusal is logged to stderr by _die
    assert FakePlant.calls == ["regenerate"]
    assert not any(c.startswith("plant") for c in FakePlant.calls)


def test_json_without_yes_apply_is_refused(world, monkeypatch, capsys):
    r = run("--experimental", "--apply", json_out=True, monkeypatch=monkeypatch)
    assert r.exit_code == 1
    assert "cannot ask for confirmation: add --yes to change the running stack" in said(r, capsys)
    assert FakePlant.calls == []


def test_json_apply_reports_the_outcomes(world, monkeypatch):
    r = run("--experimental", "--apply", "--yes", json_out=True, monkeypatch=monkeypatch)
    doc = json.loads(r.output)
    assert doc["applied"] and doc["outcomes"][0]["outcome"] == "applied"
    assert any("restart the producers of quote" in s for s in doc["next_steps"])


def test_one_table_per_run(world):
    r = runner.invoke(
        app, ["table", "apply", "--table", "quote", "--table", "trade", "--experimental"]
    )
    assert r.exit_code == 2


def test_the_orchestrator_knows_a_column_costs_eight_bytes_a_row_rounded_up_to_a_power_of_two():
    assert live_schema.column_bytes(1_000_000) == 8_388_608
    assert live_schema.column_bytes(50_000_000, 2) == 2 * 536_870_912


def test_a_table_the_wdb_saved_today_is_no_refusal_the_wdb_widens_its_pieces(world):
    (world / "wdbhdb" / "2026.12.20" / "quote").mkdir(parents=True)
    r = run("--experimental")
    assert r.exit_code == 0, r.output
    assert "add venue (s) at the end" in r.output
