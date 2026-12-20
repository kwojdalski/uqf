"""Tests for monitor1's connection budget (stack/monitor_budget.py).

WHY THIS FILE EXISTS. monitor1 opens one handle per process it monitors, and
the licence caps a q process at LICENCE_CONNECTION_LIMIT concurrent
connections. Untrimmed on this tree it wants 32, so it saturated - and a
saturated monitor cannot ACCEPT the handle `uqs summary` needs to read
`.hb.hb`. The result was the worst shape of monitoring failure available:
heartbeats collected correctly, and nothing able to read them, reported as
"monitor1 is not running".

The arithmetic is pure and lives here rather than in test_core, because it is
the part that has to stay right when the fleet grows again.
"""

from __future__ import annotations

from types import SimpleNamespace
from typing import cast

from uqs.model.pipeline import PipelineKind
from uqs.model.pipeline_edges import INBOUND_RESERVE, LICENCE_CONNECTION_LIMIT
from uqs.model.registry import PIPELINES
from uqs.paths import UqsPaths
from uqs.stack import monitor_budget, procs
from uqs.stack.monitor_budget import (
    MONITOR_CONNECTION_SACRIFICE_ORDER,
    monitor_connection_plan,
    planned_fleet,
)

ALLOWANCE = LICENCE_CONNECTION_LIMIT - INBOUND_RESERVE


def _rows(**per_type: int) -> list[dict[str, str]]:
    """One startable row per process, `n` of each proctype."""
    rows = []
    for proctype, n in per_type.items():
        for i in range(n):
            rows.append({"procname": f"{proctype}{i}", "proctype": proctype, "startwithall": "1"})
    return rows


def _held(kept: list[str], rows: list[dict[str, str]]) -> int:
    return sum(1 for r in rows if r["proctype"] in kept)


def test_a_fleet_inside_the_budget_is_left_alone():
    """Trimming a fleet that fits would cost heartbeat coverage for nothing."""
    rows = _rows(rdb=1, hdb=2, metrics=3)
    kept, dropped = monitor_connection_plan(["rdb", "hdb", "metrics"], rows)
    assert dropped == []
    assert kept == ["rdb", "hdb", "metrics"]


def test_a_fleet_past_the_budget_is_trimmed_to_fit():
    rows = _rows(rdb=1, hdb=2, metrics=10, sortworker=4, reporter=2)
    kept, _ = monitor_connection_plan(["rdb", "hdb", "metrics", "sortworker", "reporter"], rows)
    assert _held(kept, rows) <= ALLOWANCE


def test_the_reserve_is_actually_held_back():
    """The whole point. A monitor sized exactly to the cap collects
    heartbeats nothing can read, because it has no slot left to accept the
    query - so the plan must leave INBOUND_RESERVE spare, not merely
    come in under the cap."""
    rows = _rows(rdb=8, metrics=8, sortworker=8)
    kept, _ = monitor_connection_plan(["rdb", "metrics", "sortworker"], rows)
    assert LICENCE_CONNECTION_LIMIT - _held(kept, rows) >= INBOUND_RESERVE


def test_proctypes_are_given_up_in_the_declared_order():
    """Which subscriptions are lost is a stated policy, not an accident of
    dict ordering: the cheapest absences go first."""
    rows = _rows(rdb=1, metrics=10, sortworker=4, reporter=4)
    _, dropped = monitor_connection_plan(["rdb", "metrics", "sortworker", "reporter"], rows)
    order = [t for t in MONITOR_CONNECTION_SACRIFICE_ORDER if t in dropped]
    assert dropped == order, "dropped in sacrifice order"
    assert "sortworker" in dropped and dropped.index("sortworker") == 0


def test_core_infrastructure_is_never_given_up():
    """A stack whose rdb or plant is unheard is not monitored in any useful
    sense, so those types are absent from the sacrifice order and survive
    even a fleet that cannot be made to fit."""
    rows = _rows(rdb=20, discovery=20)
    kept, dropped = monitor_connection_plan(["rdb", "discovery"], rows)
    assert kept == ["rdb", "discovery"]
    assert dropped == []


def test_only_startable_processes_count():
    """A declared-but-stopped process holds no handle, so counting it would
    trim coverage to fit connections that are never opened - the same rule
    the plant budget applies."""
    rows = _rows(metrics=4)
    for row in rows[2:]:
        row["startwithall"] = "0"
    kept, dropped = monitor_connection_plan(["metrics"], rows)
    assert dropped == []
    assert kept == ["metrics"]


def test_an_empty_connection_list_stays_empty():
    """`_vendored_monitor_connections` returns [] when it cannot parse the
    settings file, and that must remain a no-op rather than becoming a
    truncation."""
    assert monitor_connection_plan([], _rows(rdb=40)) == ([], [])


def test_no_cap_keeps_every_subscription():
    """On PeachQ (licence_limit() None) monitor1 watches the whole fleet."""
    connections = ["rdb", "metrics", "sortworker", "reporter"]
    assert monitor_connection_plan(connections, _rows(rdb=40), None) == (connections, [])


def test_the_extra_connections_cover_every_standing_pipeline_proctype():
    """Heartbeats are collected only for proctypes monitor1 subscribes to, so
    the extras follow what `Pipeline.proctype` returns (#1370). A backfill is
    the one kind deliberately absent: its heartbeat would outlive the job."""
    standing = {p.proctype for p in PIPELINES if p.kind is not PipelineKind.BACKFILL}
    backfill = {p.proctype for p in PIPELINES if p.kind is PipelineKind.BACKFILL}
    assert standing and backfill
    assert standing <= set(monitor_budget.MONITOR_EXTRA_CONNECTIONS)
    assert not backfill & set(monitor_budget.MONITOR_EXTRA_CONNECTIONS)


# ------------------------------------------------- reporting what is dropped (#620)


def _fleet(monkeypatch, rows, overrides=None, connections=("rdb", "metrics", "sortworker", "feed")):
    """procs.monitor_dropped_proctypes over a fleet of our choosing - the
    composed process.csv, the operator's overrides and monitor1's vendored list."""
    monkeypatch.setattr(procs, "_composed_rows", lambda paths: rows)
    monkeypatch.setattr(procs, "_read_overrides", lambda paths: overrides or {})
    monkeypatch.setattr(
        monitor_budget, "_vendored_monitor_connections", lambda paths: list(connections)
    )
    monkeypatch.setattr("uqs.model.profiles.q_impl", lambda env=None: "kdbx")
    monkeypatch.delenv("UQS_LICENCE_CONNECTIONS", raising=False)


_MONITOR = {"procname": "monitor1", "proctype": "monitor", "startwithall": "1"}
#: `_fleet` stubs every reader of paths but the runtime's overlays: a runtime
#: with overlays, which is the one that budgets monitor1's subscriptions.
_NO_PATHS = cast("UqsPaths", SimpleNamespace(runtime_declaration=SimpleNamespace(overlays=("x",))))


def test_an_over_budget_fleet_names_what_monitor1_gives_up(monkeypatch):
    """The acceptance of #620: what the plan drops is what gets reported."""
    rows = [_MONITOR, *_rows(rdb=ALLOWANCE - 1, sortworker=2, feed=2)]
    _fleet(monkeypatch, rows)
    reported = procs.monitor_dropped_proctypes(_NO_PATHS)
    kept, dropped = monitor_connection_plan(["rdb", "metrics", "sortworker", "feed"], rows)
    assert reported == dropped == ["sortworker", "feed"]


def test_a_proctype_nothing_runs_as_is_not_reported(monkeypatch):
    """The plan gives sortworker up first whether or not one runs; reporting
    it would name a monitoring gap nothing falls into."""
    _fleet(monkeypatch, [_MONITOR, *_rows(rdb=ALLOWANCE - 1, feed=4)])
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == ["feed"]


def test_a_fleet_that_fits_reports_nothing(monkeypatch):
    _fleet(monkeypatch, [_MONITOR, *_rows(rdb=2, feed=1)])
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == []


def test_an_operator_override_of_monitor1s_extras_replaces_the_plan(monkeypatch):
    """It wins outright in effective_process_rows, so nothing of ours is dropped."""
    rows = [_MONITOR, *_rows(rdb=ALLOWANCE, feed=4)]
    _fleet(monkeypatch, rows, overrides={"monitor1": {"extras": "-.servers.CONNECTIONS rdb"}})
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == []


def test_an_override_of_a_renamed_monitors_extras_replaces_the_plan(monkeypatch):
    """By proctype, as effective_process_rows: the report looked for monitor1 by name."""
    rows = [{**_MONITOR, "procname": "mon9"}, *_rows(rdb=ALLOWANCE, feed=4)]
    _fleet(monkeypatch, rows, overrides={"mon9": {"extras": "-.servers.CONNECTIONS rdb"}})
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == []


def test_a_runtime_without_overlays_has_no_budget_and_reports_nothing(monkeypatch):
    """STACK-9 (#3174): effective_process_rows applies no budget to monitor1 on
    a runtime without overlays, so nothing is dropped - and nothing reported."""
    _fleet(monkeypatch, [_MONITOR, *_rows(rdb=ALLOWANCE - 1, feed=4)])
    bare = cast("UqsPaths", SimpleNamespace(runtime_declaration=SimpleNamespace(overlays=())))
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == ["feed"]
    assert procs.monitor_dropped_proctypes(bare) == []


def test_a_monitor1_that_does_not_start_reports_nothing(monkeypatch):
    rows = [{**_MONITOR, "startwithall": "0"}, *_rows(rdb=ALLOWANCE, feed=4)]
    _fleet(monkeypatch, rows)
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == []


def test_a_config_set_override_reaches_the_report(monkeypatch):
    """`uqs config set X startwithall=0` changes the fleet monitor1 is planned
    against, so the report is planned against the overridden rows too."""
    feeds = _rows(feed=4)
    rows = [_MONITOR, *_rows(rdb=ALLOWANCE - 1), *feeds]
    off = {r["procname"]: {"startwithall": "0"} for r in feeds}
    _fleet(monkeypatch, rows)
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == ["feed"]
    _fleet(monkeypatch, rows, overrides=off)
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == []


# ------------------------------------------------- the fleet a start brings up (#1318)


def test_a_starts_set_is_written_over_the_startwithall_column():
    """The plan counts `startwithall=1` rows, so a profile's set becomes
    exactly those rows - its members on, every other row off, whatever the
    column said - and None leaves the rows as composed."""
    rows = [_MONITOR, *_rows(rdb=1, feed=2)]
    for row in rows[-2:]:
        row["startwithall"] = "0"
    fleet = planned_fleet(rows, ["monitor1", "feed0"])
    assert [r["startwithall"] for r in fleet] == ["1", "0", "1", "0"]
    assert planned_fleet(rows, None) is rows
    assert [r["startwithall"] for r in rows] == ["1", "1", "0", "0"], "the rows are untouched"


def test_a_profile_start_is_planned_against_its_own_set(monkeypatch):
    """The default fleet is over budget and gives up feed; a profile that
    starts one rdb and one feed fits with room to spare, and used to be
    handed the default fleet's plan - its only producer unheard."""
    rows = [_MONITOR, *_rows(rdb=ALLOWANCE - 1, feed=4)]
    _fleet(monkeypatch, rows)
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == ["feed"]
    assert procs.monitor_dropped_proctypes(_NO_PATHS, ["monitor1", "rdb0", "feed0"]) == []


def test_a_profile_that_starts_more_than_the_default_fleet_is_trimmed_for_it(monkeypatch):
    """The other direction: feeds the default start leaves stopped, started by
    a profile, hold handles the default fleet's plan never counted."""
    feeds = _rows(feed=4)
    for row in feeds:
        row["startwithall"] = "0"
    rows = [_MONITOR, *_rows(rdb=ALLOWANCE - 1), *feeds]
    _fleet(monkeypatch, rows)
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == []
    everything = [r["procname"] for r in rows]
    assert procs.monitor_dropped_proctypes(_NO_PATHS, everything) == ["feed"]


def test_a_set_without_monitor1_reports_nothing(monkeypatch):
    """No monitor1 in the set, no subscriptions to give up."""
    _fleet(monkeypatch, [_MONITOR, *_rows(rdb=ALLOWANCE - 1, feed=4)])
    assert procs.monitor_dropped_proctypes(_NO_PATHS, ["rdb0", "feed0", "feed1"]) == []


def test_a_monitor1_renamed_through_an_override_keeps_its_budget(monkeypatch):
    """#3390: matched by its effective name, a renamed monitor1 lost its
    subscriptions, its quiet extras and the report of what it gives up."""
    rows = [_MONITOR, *_rows(rdb=ALLOWANCE - 1, sortworker=2, feed=2)]
    _fleet(monkeypatch, rows, overrides={"monitor1": {"procname": "hbmon"}})
    assert procs.monitor_dropped_proctypes(_NO_PATHS) == ["sortworker", "feed"]
    paths = cast(
        "UqsPaths",
        SimpleNamespace(
            overrides_path="overrides.csv", runtime_declaration=_NO_PATHS.runtime_declaration
        ),
    )
    monkeypatch.setattr(
        procs, "_defaulted", lambda paths, qcmd: [{"extras": "", **r} for r in rows]
    )
    (renamed,) = [r for r in procs.effective_process_rows(paths) if r["procname"] == "hbmon"]
    assert renamed["extras"].startswith("-.servers.CONNECTIONS rdb metrics")
    assert renamed["extras"].endswith(monitor_budget.MONITOR_QUIET_EXTRAS)


def test_an_app_layer_without_monitor_settings_budgets_torqs_all(monkeypatch, tmp_path):
    """#3390: with no settings/monitor.q in the app layer, TorQ's base layer's
    `ALL applied - every proctype, unbudgeted and unreported."""
    base = tmp_path / "torq" / "config" / "settings"
    base.mkdir(parents=True)
    (base / "monitor.q").write_text("CONNECTIONS:`ALL\t\t// every connection\n")
    paths = cast(
        "UqsPaths", SimpleNamespace(torqapphome=tmp_path / "app", torqhome=tmp_path / "torq")
    )
    monkeypatch.setattr("uqs.model.profiles.q_impl", lambda env=None: "kdbx")
    monkeypatch.delenv("UQS_LICENCE_CONNECTIONS", raising=False)
    rows = [_MONITOR, *_rows(rdb=ALLOWANCE - 1, sortworker=2, feed=2)]
    assert monitor_budget.monitor_dropped(paths, rows) == ["sortworker", "feed"]
    extras = monitor_budget.monitor_connection_extras(paths, rows)
    assert extras.split()[1:3] == ["rdb", "metrics"]
    assert "ALL" not in extras and "monitor" not in extras.split()


def test_a_type_that_frees_no_slot_is_kept_and_an_early_drop_fits_again():
    """The greedy loop gave up `reporter` though none starts (it freed nothing, and
    a later `uqs start reporter1` went unmonitored), and never took back
    `housekeeping` once dropping `feed` had made room for it (#3398)."""
    rows = _rows(rdb=ALLOWANCE - 2, sortworker=2, housekeeping=1, feed=4)
    connections = ["rdb", "sortworker", "reporter", "housekeeping", "feed"]
    kept, dropped = monitor_connection_plan(connections, rows)
    assert dropped == ["sortworker", "feed"]
    assert kept == ["rdb", "reporter", "housekeeping"]
    assert _held(kept, rows) <= ALLOWANCE
