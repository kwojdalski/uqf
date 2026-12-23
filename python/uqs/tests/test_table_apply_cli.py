"""`uqs table apply --experimental` (stack/live_schema.py, cli/table/apply.py), with the running
   stack and the
disk work stood in for: each refusal and its reason, the preview, and the ORDER of an apply
(regenerate, fill,
reload, then the plant - last, so a failure before it leaves the plant as it was)."""

from __future__ import annotations

import json
from types import SimpleNamespace
from typing import Any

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
    deadline: Any = None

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

    def add_column(self, table, names, types, declared, deadline=None):
        FakePlant.calls.append(f"plant {table} {names} {types} {declared}")
        FakePlant.deadline = deadline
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


def test_a_configured_attachment_does_not_stop_a_local_apply_or_get_asked(world, monkeypatch):
    """A local apply changes this machine's stack whatever attachments are configured: none is
    loaded, listed or reached through its channel."""
    import uqs.attach.config as attach_config

    for fn in ("names", "load"):
        monkeypatch.setattr(
            attach_config, fn, lambda *a, **k: pytest.fail("an attachment was consulted")
        )
    r = run("--experimental", "--apply", "--yes")
    assert r.exit_code == 0, r.output
    assert FakePlant.calls[-1].startswith("plant quote")


def test_a_table_the_wdb_saved_today_is_no_refusal_the_wdb_widens_its_pieces(world):
    (world / "wdbhdb" / "2026.12.20" / "quote").mkdir(parents=True)
    r = run("--experimental")
    assert r.exit_code == 0, r.output
    assert "add venue (s) at the end" in r.output


def test_a_new_column_with_a_sort_role_is_refused_the_running_wdb_keeps_its_rules(
    world, monkeypatch, capsys
):
    found = {"tables": [{**FOUND["tables"][0], "sorting": [["sym", "p"], ["venue", ""]]}]}
    monkeypatch.setattr(table_apply.plant_metadata_gen, "export", lambda root: found)
    r = run("--experimental", "--apply", "--yes")
    assert r.exit_code == 1
    assert "venue has a sort role in plant_tables.q" in said(r, capsys)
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
    assert live_schema.column_bytes(1_000_000, "j") == 8_388_608
    assert live_schema.column_bytes(50_000_000, "pf") == 2 * 536_870_912


def test_a_column_costs_its_types_width_and_a_nested_one_a_conservative_constant():
    assert live_schema.column_bytes(1_000_000, "g") == 16_777_216  # guid: 16 B a row
    assert live_schema.column_bytes(1_000_000, "c") == 1_048_576  # char: 1 B a row
    nested = live_schema.column_bytes(1_000_000, "C")
    assert nested == 67_108_864  # 64 B a row, rounded up


def test_a_frozen_plant_is_not_reported_as_started_without_the_switch(world, monkeypatch, capsys):
    def frozen(self):
        raise live_schema.UqsError("the plant (stp1) did not answer within 10s")

    monkeypatch.setattr(FakePlant, "has_change_function", frozen)
    r = run("--experimental")
    out = said(r, capsys)
    assert r.exit_code == 1 and "did not answer" in out and "started without" not in out


def test_the_roll_is_surveyed_again_before_the_plant_and_a_deadline_is_passed(world, monkeypatch):
    from datetime import UTC, datetime, timedelta

    surveys = iter([36000, 100])  # the plan sees a quiet day; after the fill the roll is near
    monkeypatch.setattr(FakePlant, "roll_s", property(lambda self: next(surveys)))
    r = run("--experimental", "--apply", "--yes")
    assert r.exit_code == 1
    assert FakePlant.calls == ["regenerate", "fill", "reload"], "refused before the plant"

    monkeypatch.setattr(FakePlant, "roll_s", 3600)
    FakePlant.calls = []
    start = datetime.now(UTC)
    r = run("--experimental", "--apply", "--yes")
    assert r.exit_code == 0, r.output
    want = start + timedelta(seconds=3600 - 900)
    assert abs((FakePlant.deadline - want).total_seconds()) < 30


def test_the_call_to_the_plant_carries_the_deadline_as_a_q_timestamp():
    from datetime import UTC, datetime

    from uqs.stack.live_schema_plant import q_timestamp

    assert q_timestamp(datetime(2026, 12, 20, 14, 5, 6, 250000, tzinfo=UTC)) == (
        "2026.12.20D14:05:06.250000000"
    )
    assert q_timestamp(None) == "0Np"


def test_holder_stats_use_each_process_own_free_memory(monkeypatch):
    from uqs.stack.live_schema_plant import IpcPlant

    answers = {
        "rdb1": {"rows": 5, "used": 100, "mphy": 1000, "wmax": 300},
        "wdb1": {"rows": 7, "used": 200, "mphy": 1000, "wmax": 0},
        "sctp1": {"rows": 3, "used": 50, "mphy": 1000, "wmax": 0},
        "job1": {"rows": 9, "used": 10, "mphy": 1000, "wmax": 0},
        "hdb1": {"rows": -1, "used": 40, "mphy": 1000, "wmax": 0},
    }
    plant = IpcPlant.__new__(IpcPlant)
    plant.ports = dict.fromkeys(answers, "1")
    monkeypatch.setattr(plant, "_ask", lambda proc, expr, timeout=60: answers[proc])
    monkeypatch.setattr(plant, "survey", lambda t: {"subscribers": [{"who": "job1"}]})
    got = {s["process"]: s for s in plant.holder_stats("quote")}
    assert set(got) == {"rdb1", "wdb1", "sctp1", "job1"}  # hdb1 holds nothing
    assert got["rdb1"]["free"] == 200  # its -w limit less what it uses
    assert got["wdb1"]["free"] == 1000 - 400  # the machine less every process's use


def _plant_answering(monkeypatch, sent, notices):
    from uqs.stack.live_schema_plant import IpcPlant

    plant = IpcPlant.__new__(IpcPlant)
    plant.ports = {"stp1": "1"}
    asked: list[str] = []

    def ask(proc, expr, timeout=60):
        asked.append(expr)
        return sent if "add_column_declared" in expr else notices

    monkeypatch.setattr(plant, "_ask", ask)
    return plant, asked


def test_the_wait_ends_when_every_capable_subscriber_has_acked_and_plain_ones_are_not_awaited(
    monkeypatch,
):
    sent = [
        {"handle": 7, "who": "rdb1", "capable": True, "outcome": "sent"},
        {"handle": 8, "who": "metrics1", "capable": False, "outcome": "plain: old shape kept"},
    ]
    notices = [
        {"handle": 7, "who": "rdb1", "state": "acked", "detail": ""},
        {"handle": 8, "who": "metrics1", "state": "sent", "detail": ""},  # never answers
    ]
    plant, asked = _plant_answering(monkeypatch, sent, notices)
    monkeypatch.setattr("time.sleep", lambda s: pytest.fail("waited for an answer nobody owes"))
    out = plant.add_column("quote", ["venue"], "s", ["time", "venue"])
    assert [o["outcome"] for o in out] == ["applied", "plain: old shape kept"]
    assert "version=max version" in asked[-1], "this change's notices only"


def test_a_capable_subscriber_that_does_not_ack_is_named_with_the_wait(monkeypatch):
    sent = [{"handle": 7, "who": "job1", "capable": True, "outcome": "sent"}]
    notices = [{"handle": 7, "who": "job1", "state": "sent", "detail": ""}]
    plant, _ = _plant_answering(monkeypatch, sent, notices)
    out = plant.add_column("quote", ["venue"], "s", ["time", "venue"], wait_s=0.3)
    assert out[0]["who"] == "job1" and out[0]["outcome"] == "no answer within 0.3s"


def test_the_cli_logs_in_to_stp1_as_the_control_login_when_one_is_set(monkeypatch):
    from uqs.stack import live_schema_plant as lsp

    assert lsp.plant_login({}) == ("admin", "admin")
    assert lsp.plant_login({lsp.CREDENTIAL_ENV: "ctl:s3cret:x"}) == ("ctl", "s3cret:x")
    with pytest.raises(live_schema.UqsError, match="must be user:password"):
        lsp.plant_login({lsp.CREDENTIAL_ENV: "ctl"})
    seen = []
    monkeypatch.setattr(
        lsp, "query", lambda expr, port, user, passwd, timeout=0: seen.append((user, passwd)) or "1"
    )
    monkeypatch.setenv(lsp.CREDENTIAL_ENV, "ctl:pw")
    plant = lsp.IpcPlant.__new__(lsp.IpcPlant)
    plant.ports = {"stp1": "1", "rdb1": "2"}
    plant._ask("stp1", "1")
    plant._ask("rdb1", "1")
    assert seen == [("ctl", "pw"), ("admin", "admin")], (
        "only the plant is asked as the control login"
    )


def test_a_nothing_to_do_plan_that_is_also_refused_is_not_ok():
    p = live_schema.Plan("quote", nothing_to_do=True, refusals=["venue is already a column as s"])
    assert table_apply._document(p, dry_run=True)["ok"] is False
    assert table_apply._document(live_schema.Plan("quote", nothing_to_do=True), dry_run=True)["ok"]
