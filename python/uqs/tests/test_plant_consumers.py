"""A restarted tickerplant strands its subscribers (#3516, L03)."""

from __future__ import annotations

from datetime import UTC, datetime, timedelta
from typing import cast

from uqs.cli.fleet import start_warnings
from uqs.cli.summary import summary_notes
from uqs.paths import UqsPaths
from uqs.stack import plant_consumers

T0 = datetime(2026, 1, 1, tzinfo=UTC)
START = {10: T0 + timedelta(minutes=5), 11: T0, 12: T0, 13: T0 + timedelta(minutes=9)}
ROWS = [
    {"Process": "stp1", "Status": "up", "PID": "10"},
    {"Process": "rdb1", "Status": "up", "PID": "11"},
    {"Process": "wdb1", "Status": "up", "PID": "12"},
    {"Process": "metrics1", "Status": "up", "PID": "13"},
    {"Process": "sctp1", "Status": "down", "PID": ""},
]


def test_only_the_subscribers_older_than_their_plant_are_stranded():
    got = plant_consumers.stranded(ROWS, ["stp1"], START.get)
    assert got == {"stp1": ["rdb1", "wdb1"]}


def test_a_start_time_that_cannot_be_read_names_nothing():
    assert plant_consumers.stranded(ROWS, ["stp1"], lambda pid: None) == {}
    assert plant_consumers.stranded(ROWS[1:], ["stp1"], START.get) == {}


def test_the_status_note_names_them_and_the_command(monkeypatch):
    monkeypatch.setattr(plant_consumers, "process_started", START.get)
    monkeypatch.setattr(
        summary_notes.stack_procs,
        "effective_process_rows",
        lambda paths: [{"procname": "stp1", "proctype": "segmentedtickerplant"}],
    )
    (line,) = summary_notes.stranded_notes(cast(UqsPaths, object()), ROWS, 48000)
    assert "stp1 was restarted after rdb1 wdb1 subscribed to it" in line
    assert "missing from the RDB and, at end of day, from the HDB" in line
    assert "uqs restart rdb1 wdb1" in line and "--base-port 48000" in line


def test_a_restart_names_the_running_subscribers_it_left_behind():
    up = {"stp1", "rdb1", "wdb1", "fxfeed1"}
    left = plant_consumers.to_restart(["stp1"], ["stp1"], up, up, "restart")
    assert left == {"stp1": ["rdb1", "wdb1"]}


def test_a_start_of_a_plant_already_up_changed_nothing():
    up = {"stp1", "rdb1"}
    assert plant_consumers.to_restart(["stp1"], ["stp1"], up, up, "start") == {}
    assert plant_consumers.to_restart(["stp1"], ["stp1"], up, set(), "start") == {"stp1": ["rdb1"]}


def test_a_subscriber_restarted_in_the_same_command_is_not_named():
    up = {"stp1", "rdb1", "wdb1"}
    left = plant_consumers.to_restart(["stp1", "rdb1"], ["stp1"], up, up, "restart")
    assert left == {"stp1": ["wdb1"]}


def test_the_start_command_prints_the_warning(monkeypatch, capsys):
    monkeypatch.setattr(
        start_warnings.procs_model,
        "effective_process_rows",
        lambda paths: [{"procname": "stp1", "proctype": "segmentedtickerplant"}],
    )
    monkeypatch.setattr(start_warnings, "_paths", lambda: object())
    monkeypatch.setattr(start_warnings.start_follow, "procnames_started_by", lambda n, p: n.split())
    monkeypatch.setattr(start_warnings, "running", lambda port: {"stp1", "rdb1", "wdb1"})
    start_warnings.stranded_subscribers("restart", "stp1", 48000, {"stp1", "rdb1", "wdb1"})
    out = " ".join(capsys.readouterr().out.split())
    assert "stp1 was restarted" in out and "uqs restart rdb1 wdb1 --base-port 48000" in out


def test_a_plant_that_accepts_and_publishes_nothing_is_named(monkeypatch):
    """After a suspension TorQ's plant had switched its timer off: up, answering, heartbeat ok,
    and no row it took reached anyone."""
    rows = [{**r, "Port": "5000"} for r in ROWS]
    said = {"off": "[false,true]", "late": b"[true,false]", "well": "[true,true]"}
    for state, names in (("off", ["stp1"]), ("late", ["stp1"]), ("well", [])):
        got = plant_consumers.not_delivering(
            rows, ["stp1", "sctp1"], lambda _q, _p, s=state: said[s]
        )
        assert got == names, state

    def silent(expr, port):
        raise ConnectionError("no answer")

    assert plant_consumers.not_delivering(rows, ["stp1"], silent) == []
    monkeypatch.setattr(summary_notes, "not_delivering", lambda paths, rows: ["stp1"])
    (line,) = summary_notes.delivery_notes(cast(UqsPaths, object()), rows, 48000)
    assert "accepts rows and delivers none" in line and "uqs restart stp1 rdb1 wdb1" in line
