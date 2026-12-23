"""`uqs table apply --experimental --attachment` (#3674) with the attachment's channel stood in
for: the plant and its holders answer through a scripted `Ipc`, the attached HDB through a scripted
handle. Nothing here may touch this machine's own stack: its plant is a double that fails on any
call, and every step is recorded in one list to assert the order."""

from __future__ import annotations

import json
from types import SimpleNamespace
from typing import Any, cast

import pytest
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs import remedy
from uqs.attach import live_schema_remote, topology
from uqs.attach.remote import Endpoint, IpcError
from uqs.cli.common.shared import app
from uqs.cli.table import apply as table_apply
from uqs.cli.table import apply_attached

runner = CliRunner()
EVENTS: list[str] = []
DIED: list[str] = []
OVERRIDE = ["--override", "no-hdb-coordinator", "--reason", "attended, wdb idle"]


class LocalPlant:
    """This machine's own stack: any use is the bug."""

    def __init__(self, *_a, **_k):
        EVENTS.append("LOCAL plant constructed")
        raise AssertionError("the local plant was used for an attachment")


def proc(name: str, proctype: str, port: int) -> Any:
    return SimpleNamespace(
        procname=name, proctype=proctype, up=True, endpoint=Endpoint(name, "prod-host", port)
    )


class Ipc:
    """The attached stack, as attach/q/live_schema*.q answer it."""

    change = True
    columns = ["time", "sym", "px"]
    types = ["p", "s", "f"]
    subscribers = [{"handle": 7, "who": "rdb1", "capable": True}]
    roll_s = 36000
    rows = 1000
    state = "acked"

    def call(self, endpoint, op, request):
        EVENTS.append(f"ipc {op} {endpoint.procname}")
        if op == "live_schema":
            survey = {
                "columns": self.columns,
                "types": self.types,
                "subscribers": self.subscribers,
                "roll_s": self.roll_s,
            }
            return {
                "change": self.change,
                "survey": survey if self.change else None,
                "subscribers": self.subscribers,
            }
        if op == "live_schema_check":
            return {"why": ""}
        if op == "live_schema_memory":
            held = endpoint.procname in ("rdb1", "wdb1")
            return {
                "rows": self.rows if held else -1,
                "used": 10**6,
                "mphy": 10**10,
                "wmax": 0,
                "proctype": endpoint.procname[:3],
            }
        if op == "live_schema_notices":
            return {
                "notices": [{"handle": 7, "who": "rdb1", "state": self.state, "detail": "boom"}]
            }
        if op == "live_schema_apply":
            self.applied = request
            return {"outcomes": [{"handle": 7, "who": "rdb1", "capable": True, "outcome": "sent"}]}
        raise AssertionError(op)


class Handle:
    """The attached stack's HDB as `uqs data alter --attachment` resolves it."""

    hdb = "/prod/hdb"
    source = "attachment prod's pinned storage.hdb_dir, on prod-host over ssh"
    ssh = "prod-host"

    def __init__(self):
        self.where = SimpleNamespace(accepted=[], att=SimpleNamespace(name="prod"))
        self.accepted = []
        self.waived = {}

    #: columns the HDB already holds, name -> type (an earlier run stopped after them)
    present: dict[str, str] = {}

    def run(self, req, *, apply):
        EVENTS.append(f"hdb {'apply' if apply else 'plan'} {req.operation} {req.value}")
        name = req.value.partition(":")[0]
        if name in self.present:
            return {
                "status": "refused",
                "refused": f"{name} is already a column of quote",
                "source": {"cols": ["time", name], "types": "p" + self.present[name]},
            }
        return {
            "status": "planned",
            "steps": [{"partition": "2026.12.18"}],
            "partitions_touched": ["2026.12.18", "2026.12.19"],
            "journal": "/prod/hdb.uqf-alter/j.json",
        }


@pytest.fixture
def world(monkeypatch):
    EVENTS.clear()
    DIED.clear()
    monkeypatch.setattr(Handle, "present", {})
    real_die = table_apply._die

    def die(exc):
        DIED.append(str(exc))
        real_die(exc)

    monkeypatch.setattr(table_apply, "_die", die)
    ipc = Ipc()
    for key, val in (("change", True), ("columns", ["time", "sym", "px"]), ("roll_s", 36000),
                     ("types", ["p", "s", "f"]),
                     ("subscribers", [{"handle": 7, "who": "rdb1", "capable": True}])):  # fmt: skip
        monkeypatch.setattr(Ipc, key, val)
    att = SimpleNamespace(name="prod", live_schema=True, tables=())
    obs = SimpleNamespace(
        tickerplant=proc("stp1", "tickerplant", 1),
        consumers=[proc("rdb1", "rdb", 2), proc("wdb1", "wdb", 3)],
        unmanaged=[],
        chained=[],
    )
    monkeypatch.setattr(remedy, "VIA_TARGET_ENV", remedy.VIA_TARGET_ENV)
    monkeypatch.delenv(remedy.VIA_TARGET_ENV, raising=False)
    monkeypatch.setattr(apply_attached.attach_config, "load", lambda name: att)
    monkeypatch.setattr(apply_attached.service, "ipc_for", lambda a: ipc)
    monkeypatch.setattr(topology, "observe", lambda a, i: (obs, []))
    monkeypatch.setattr(live_schema_remote.topology, "observe", lambda a, i: (obs, []))
    monkeypatch.setattr(table_apply, "IpcPlant", LocalPlant)
    monkeypatch.setattr(table_apply, "_paths", lambda: pytest.fail("local paths were read"))
    monkeypatch.setattr(table_apply, "_regenerate", lambda p: pytest.fail("local regenerate"))
    monkeypatch.setattr(table_apply, "_fill", lambda p: pytest.fail("local fill"))
    handle = Handle()
    monkeypatch.setattr(apply_attached.hdb_scope, "resolve", lambda *a, **k: handle)

    def apply_plan(h, req, **kw):
        EVENTS.append(f"hdb apply {req.operation} {req.value}")
        return {"status": "applied", "readers": [{"process": "hdb1", "outcome": "reloaded"}]}

    monkeypatch.setattr(apply_attached.hdb_scope, "apply_plan", apply_plan)
    return ipc


def run(*argv, json_out=False, monkeypatch=None):
    line = ["table", "apply", "--table", "quote", "--attachment", "prod", *argv]
    if json_out:
        line.append("--json")
        assert monkeypatch is not None
        monkeypatch.setattr("sys.argv", ["uqs", *line])
    return runner.invoke(app, line)


def said(r, capsys):
    return r.output + "\n".join(DIED)


def test_the_dry_run_prints_the_remote_plan_and_asks_nothing_of_the_local_stack(world):
    r = run("--experimental", "--column", "venue:s", *OVERRIDE)
    assert r.exit_code == 0, r.output
    assert "add venue (s) at the end" in r.output
    assert "rdb1 (handle 7): takes the notice" in r.output
    assert "HDB /prod/hdb: venue (s) is added, null, to 2 earlier partition(s)" in r.output
    assert "no HDB coordinator" in r.output
    assert not any(e.startswith(("LOCAL", "hdb apply", "ipc live_schema_apply")) for e in EVENTS)


def test_apply_goes_through_the_attachments_channel_in_order_and_never_to_the_local_plant(
    world, monkeypatch
):
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE)
    assert r.exit_code == 0, r.output
    assert not any(e.startswith("LOCAL") for e in EVENTS)
    hdb_apply = EVENTS.index("hdb apply addcol venue:s")
    plant = max(i for i, e in enumerate(EVENTS) if e == "ipc live_schema_apply stp1")
    assert hdb_apply < plant, "the HDB is filled before the plant is called"
    assert EVENTS[plant - 1] == "ipc live_schema stp1", "the roll is surveyed again just before"
    assert world.applied["names"] == ["venue"] and world.applied["types"] == "s"
    assert world.applied["declared"] == ["time", "sym", "px", "venue"]
    assert world.applied["deadline"].count(":") == 2  # a q timestamp
    assert "added in the running stack" in r.output
    assert "attachment prod's own declaration" in r.output


def test_json_apply_reports_the_outcomes_of_their_subscribers(world, monkeypatch):
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE,
            json_out=True, monkeypatch=monkeypatch)  # fmt: skip
    doc = json.loads(r.output)
    assert doc["applied"] and doc["outcomes"][0]["who"] == "rdb1"
    assert doc["readers"][0]["process"] == "hdb1"


@pytest.mark.parametrize(
    ("setup", "text"),
    [
        (lambda m, w: m.setattr(Ipc, "change", False), "has no live schema change"),
        (
            lambda m, w: m.setattr(
                Ipc,
                "subscribers",
                [
                    {"handle": 7, "who": "rdb1", "capable": True},
                    {"handle": 8, "who": "theirs1", "capable": False},
                ],
            ),  # fmt: skip
            "subscriber theirs1 of quote is not registered as taking the schema notice",
        ),
        (lambda m, w: m.setattr(Ipc, "roll_s", 60), "day rolls in 60s"),
        (lambda m, w: m.setattr(Ipc, "rows", 200_000_000), "cap 100,000,000"),
    ],
    ids=["no-capability", "plain-subscriber", "eod", "rows"],
)
def test_each_refusal_names_its_reason_and_changes_nothing(world, monkeypatch, capsys, setup, text):
    setup(monkeypatch, world)
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE)
    assert r.exit_code == 1, r.output
    assert text in said(r, capsys)
    assert not any(e.startswith(("hdb apply", "ipc live_schema_apply", "LOCAL")) for e in EVENTS)


def test_a_column_the_plant_has_with_another_type_is_a_type_clash(world, capsys):
    r = run("--experimental", "--column", "px:j", "--apply", "--yes", *OVERRIDE)
    assert r.exit_code == 1
    assert "px is already a column of the plant as type f, not j" in said(r, capsys)
    assert not any(e.startswith(("hdb apply", "ipc live_schema_apply")) for e in EVENTS)


def test_no_coordinator_is_refused_unless_the_override_is_given(world, capsys):
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes")
    assert r.exit_code == 1
    out = said(r, capsys)
    assert "take no part in uqf's HDB write lock" in out
    assert "--override no-hdb-coordinator --reason TEXT" in out
    assert not any(e.startswith(("hdb apply", "ipc live_schema_apply")) for e in EVENTS)


def test_an_attachment_needs_its_columns_given_explicitly(world, capsys):
    r = run("--experimental")
    assert r.exit_code == 2
    assert "give each new column as --column NAME:TYPE" in said(r, capsys)


def test_a_nested_column_cannot_be_added_to_an_attached_hdb(world, capsys):
    r = run("--experimental", "--column", "note:C")
    assert r.exit_code == 2 and "one simple q type letter" in said(r, capsys)


def test_an_attachment_that_has_not_opted_in_is_refused(world, monkeypatch, capsys):
    monkeypatch.setattr(
        apply_attached.attach_config, "load", lambda n: SimpleNamespace(name=n, live_schema=False)
    )
    r = run("--experimental", "--column", "venue:s")
    assert r.exit_code == 1 and "has not opted in" in said(r, capsys)
    assert EVENTS == []


def test_without_experimental_it_refuses_before_any_ipc(world, capsys):
    r = run("--column", "venue:s", *OVERRIDE)
    assert r.exit_code == 1 and "pass --experimental" in said(r, capsys)
    assert not any(e.startswith(("hdb apply", "ipc live_schema_apply")) for e in EVENTS)


def test_column_and_override_belong_to_attachments_only(world):
    r = runner.invoke(
        app, ["table", "apply", "--table", "quote", "--experimental", "--column", "venue:s"]
    )
    assert r.exit_code == 2


def test_holder_stats_use_each_processs_own_limit_or_its_hosts_memory(world):
    plant = live_schema_remote.AttachedPlant(
        cast(Any, SimpleNamespace(name="prod")), world, "quote"
    )
    got = {s["process"]: s for s in plant.holder_stats("quote")}
    assert set(got) == {"rdb1", "wdb1"}  # the stp and non-holders are not asked
    assert got["rdb1"]["free"] == 10**10 - 2 * 10**6  # the host's memory less its processes' use


def test_an_attachment_that_records_the_table_is_warned_it_will_drift(world, monkeypatch):
    spec = SimpleNamespace(name="quote", columns=(("time", "p"), ("sym", "s"), ("px", "f")))
    monkeypatch.setattr(
        apply_attached.attach_config,
        "load",
        lambda n: SimpleNamespace(name=n, live_schema=True, tables=(spec,)),
    )
    r = run("--experimental", "--column", "venue:s", *OVERRIDE)
    assert r.exit_code == 0, r.output
    assert "attachment prod records quote with 3 column(s)" in r.output
    assert "report quote as drifted" in r.output


def test_a_rerun_skips_a_column_an_earlier_run_already_put_in_the_hdb(world, monkeypatch):
    monkeypatch.setattr(Handle, "present", {"venue": "s"})
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE)
    assert r.exit_code == 0, r.output
    assert "nothing to add venue (s) to in quote's partitions" in r.output
    assert not any(e.startswith("hdb apply") for e in EVENTS), "nothing written twice"
    assert "ipc live_schema_apply stp1" in EVENTS, "the plant is still changed"


def test_a_column_the_hdb_holds_as_another_type_is_refused(world, monkeypatch, capsys):
    monkeypatch.setattr(Handle, "present", {"venue": "j"})
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE)
    assert r.exit_code == 1
    assert "already has venue as type j, not s" in said(r, capsys)
    assert "ipc live_schema_apply stp1" not in EVENTS


def test_the_journal_the_plan_shows_is_the_one_the_fill_applies(world, monkeypatch):
    seen = []
    n = iter(range(10))

    def run_(self, req, *, apply):  # every dry run names a fresh journal, as alter.q does
        return {
            "status": "planned",
            "steps": [{"partition": "2026.12.18"}],
            "partitions_touched": ["2026.12.18"],
            "journal": f"/prod/hdb.uqf-alter/j{next(n)}.json",
        }

    def apply_plan(h, req, **kw):
        seen.append(req.journal)
        return {"status": "applied", "readers": []}

    monkeypatch.setattr(Handle, "run", run_)
    monkeypatch.setattr(apply_attached.hdb_scope, "apply_plan", apply_plan)
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE)
    assert r.exit_code == 0, r.output
    assert "--undo /prod/hdb.uqf-alter/j0.json" in r.output
    assert seen == ["/prod/hdb.uqf-alter/j0.json"]


def test_a_table_with_no_saved_partition_has_nothing_to_fill_and_the_apply_proceeds(
    world, monkeypatch
):
    monkeypatch.setattr(
        Handle,
        "run",
        lambda self, req, *, apply: {"status": "refused", "refused": "no partition holds quote"},
    )
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE)
    assert r.exit_code == 0, r.output
    assert "none saved yet" in r.output
    assert "ipc live_schema_apply stp1" in EVENTS


def test_a_column_named_twice_is_refused(world):
    r = run("--experimental", "--column", "venue:s", "--column", "venue:f", *OVERRIDE)
    assert r.exit_code != 0
    assert "venue is given twice" in r.output + "".join(DIED)


def test_a_subscriber_that_failed_its_notice_is_reported_failed_not_sent(world, monkeypatch):
    monkeypatch.setattr(Ipc, "state", "failed")
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE)
    assert "rdb1 (handle 7): FAILED: boom" in r.output


def test_a_notice_poll_that_fails_leaves_the_change_reported_not_failed(world, monkeypatch):
    real = Ipc.call

    def call(self, endpoint, op, request):
        if op == "live_schema_notices":
            raise IpcError(endpoint, op, "gone")
        return real(self, endpoint, op, request)

    monkeypatch.setattr(Ipc, "call", call)
    r = run("--experimental", "--column", "venue:s", "--apply", "--yes", *OVERRIDE)
    assert r.exit_code == 0, r.output
    assert "added in the running stack" in r.output
