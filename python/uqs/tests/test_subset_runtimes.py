"""Runtimes with one profile's pipelines (#760): crypto and fx."""

from __future__ import annotations

from pathlib import Path

import pytest

from uqs import paths as stack_paths
from uqs import runtimes
from uqs.model import profiles
from uqs.model.declarations import read_declarations
from uqs.model.pipeline import PipelineKind
from uqs.model.plant_schema import _generated_schema_content
from uqs.model.registry import PIPELINES
from uqs.model.runtime_members import (
    bounded_workers,
    live_halves,
    pipeline_procnames,
    plant_tables,
)
from uqs.paths import UqsError
from uqs.runtimes import Runtime
from uqs.stack import runtime_profiles
from uqs.stack.dqe import dqe_config_rows
from uqs.stack.procs import effective_process_rows

REPO = Path(stack_paths.__file__).resolve().parents[4]
#: Runtimes of one profile's own pipelines. peachq-etl names a profile too, but
#: one with no pipeline: its jobs are its bundles' (test_peachq_pipelines.py).
SUBSETS = [r for r in runtimes.RUNTIMES.values() if r.profile and profiles.PROFILES[r.profile]]
PIPELINE_NAMES = {p.procname for p in PIPELINES}


def _paths(name: str):
    return stack_paths.paths_for_root(REPO, name)


def test_there_are_subset_runtimes_and_each_names_a_real_profile():
    assert {r.name for r in SUBSETS} == {"crypto", "fx"}
    for runtime in SUBSETS:
        assert runtime.pipelines and runtime.overlays
        assert runtime.profile in profiles.PROFILES


def test_a_runtime_naming_a_profile_that_does_not_exist_is_refused():
    ghost = Runtime("ghost", "x", "uqs-ghost", True, True, 6450, profile="nope")
    with pytest.raises(UqsError, match=r"ghost runtime is declared from profile 'nope'"):
        pipeline_procnames(ghost)


@pytest.mark.parametrize("runtime", SUBSETS, ids=lambda r: r.name)
def test_a_subset_runtime_has_exactly_its_profile_s_pipelines(runtime):
    rows = effective_process_rows(_paths(runtime.name))
    pipelines = {r["procname"] for r in rows} & PIPELINE_NAMES
    streaming = profiles.closure(
        profiles.PROFILES[runtime.profile], profiles.unfed_inputs([runtime.profile])
    )
    halves = live_halves(streaming, bounded_workers(streaming))
    workers = bounded_workers(streaming | halves)
    assert pipelines == streaming | {d.procname for d in workers} | halves


def test_crypto_has_only_the_crypto_chain():
    """The mock, the two jobs, and the two normalizers crypto_markout1 reads the
    canonical tables through (#1936) - and none of the FX feeds those normalizers
    also map, which PROFILE_UNFED_INPUTS leaves unfed."""
    assert pipeline_procnames(runtimes.RUNTIMES["crypto"]) == {
        "cryptomock1",
        "crypto_markout1",
        "crypto_book_1s1",
        "crypto_trade_markout1",
        "executions1",
        "marketdata1",
        # the on-demand bounded workers that work on what the stack records (#3032)
        "hdb_crypto_book_backfill1",
        "hdb_crypto_markout_backfill1",
        "hdb_crypto_trade_markout_backfill1",
        "hdb_flow_segment_backfill1",
        # the twins of its two normalizers (#3566): a date of executions and of market_data
        "hdb_executions_rebuild_backfill1",
        "hdb_market_data_rebuild_backfill1",
        # the live half of flow segmentation: on demand, fed by what a worker reads (#3045)
        "flow_segment_live1",
        # what rolls the live half up, and its bounded twin (E09)
        "flow_segment_stats1",
        "hdb_flow_segment_stats_backfill1",
    }


def test_uqf_and_torq_are_unchanged_by_subsets():
    uqf = {r["procname"] for r in effective_process_rows(_paths("uqf"))}
    torq = {r["procname"] for r in effective_process_rows(_paths("torq"))}
    assert PIPELINE_NAMES <= uqf
    assert not PIPELINE_NAMES & torq
    assert pipeline_procnames(runtimes.RUNTIMES["uqf"]) is None
    assert plant_tables(runtimes.RUNTIMES["uqf"]) is None


@pytest.mark.parametrize("runtime", SUBSETS, ids=lambda r: r.name)
def test_a_subset_schema_defines_only_the_tables_its_pipelines_use(runtime):
    paths = _paths(runtime.name)
    schema = _generated_schema_content(paths)
    full = _generated_schema_content(_paths("uqf"))
    wanted = plant_tables(runtime)
    assert wanted, f"{runtime.name} uses no tables"
    for table in wanted:
        if f"{table}:" in full:
            assert f"{table}:" in schema, f"{runtime.name} lacks {table}"
    assert len(schema) < len(full)


def test_crypto_s_schema_has_no_fx_outputs():
    """The normalizers crypto_markout1 reads through subscribe to their FX sources, so
    those few tables exist on the plant (never fed, see PROFILE_UNFED_INPUTS); what the
    FX chain PRODUCES does not."""
    schema = _generated_schema_content(_paths("crypto"))
    assert "crypto_markout:" in schema
    assert "crypto_execution_quality:" not in schema
    assert "fx_position:" not in schema
    assert "wide_orderbook:" not in schema
    assert "crypto_book:" in schema


def test_a_dqe_metatable_on_a_table_the_runtime_lacks_is_left_out(monkeypatch):
    def metatables(name: str) -> list[str]:
        return [r["params"] for r in dqe_config_rows(_paths(name)) if r["query"] == "uqf_metatable"]

    assert metatables("uqf") and metatables("fx")
    # crypto holds fx_orderbook since #1936 (marketdata1 subscribes to it, never fed), so the
    # metatable stays; a runtime that really lacks the table is simulated
    assert metatables("crypto")
    monkeypatch.setattr("uqs.stack.dqe.plant_tables", lambda declaration: {"crypto_book"})
    assert metatables("crypto") == []


def test_a_subset_runtime_starts_only_the_profiles_it_declares():
    crypto = _paths("crypto")
    assert set(crypto.runtime_declaration.profiles) == {"crypto", "essential"}
    with pytest.raises(UqsError, match="no profile 'fx' in the crypto runtime"):
        runtime_profiles.refuse_undeclared(crypto, ["fx"])


def test_the_plant_s_clients_fit_the_licence_with_room_to_spare():
    """The point of a focused runtime: far fewer plant subscribers."""
    for runtime in SUBSETS:
        names = {r["procname"] for r in effective_process_rows(_paths(runtime.name))}
        slots = profiles.plant_slots(names)
        full = profiles.plant_slots({r["procname"] for r in effective_process_rows(_paths("uqf"))})
        assert slots < full, (runtime.name, slots, full)


def test_the_crypto_runtime_runs_flow_segmentation_over_its_own_hdb():
    """`uqs --runtime crypto job backfill hdb_flow_segment_backfill` resolves its process,
    on demand, and its table is in the runtime's HDB schema (#3032)."""
    crypto = _paths("crypto")
    rows = {r["procname"]: r for r in effective_process_rows(crypto)}
    for name in ("hdb_flow_segment_backfill1", "hdb_crypto_trade_markout_backfill1"):
        assert name in rows, name
        assert rows[name]["startwithall"] == "0", f"{name} must be on demand, never with the stack"
    assert "flow_segment:" in _generated_schema_content(crypto)
    assert "flow_segment" in (plant_tables(runtimes.RUNTIMES["crypto"]) or set())
    crypto_procs = {r["procname"] for r in rows.values()}
    stopped = {n for n in crypto_procs if n.startswith("hdb_") and n.endswith("_backfill1")}
    assert profiles.plant_slots(stopped) == 0, "a backfill was counted against the licence"


def test_the_crypto_runtime_has_the_live_half_of_flow_segmentation_on_demand():
    """`flow_segment_live1` subscribes to crypto_trade_markout, which the flow segmentation
    worker reads, so the runtime has it - never started with the stack - and no other
    on-demand job (#3045) but the one that rolls its rows up, `flow_segment_stats1`: the
    guide runs both on this runtime (E09)."""
    crypto = _paths("crypto")
    rows = {r["procname"]: r for r in effective_process_rows(crypto)}
    assert rows["flow_segment_live1"]["startwithall"] == "0", "on demand, never with the stack"
    assert "flow_segment_live:" in _generated_schema_content(crypto)
    assert "flow_segment_live" in (plant_tables(runtimes.RUNTIMES["crypto"]) or set())
    members = pipeline_procnames(runtimes.RUNTIMES["crypto"]) or set()
    in_by_profile = profiles.closure(profiles.PROFILES["crypto"], profiles.unfed_inputs(["crypto"]))
    extra = {
        d.procname
        for d in read_declarations(REPO)
        if d.kind is not PipelineKind.BACKFILL
        and not d.start_with_all
        and d.procname in members
        and d.procname not in in_by_profile
    }
    assert extra == {"flow_segment_live1", "flow_segment_stats1"}, (
        "an on-demand job came in that no worker reads for, nor a live half feeds"
    )
    assert "flow_segment_stats" in (plant_tables(runtimes.RUNTIMES["crypto"]) or set())


def test_a_worker_reading_what_the_fx_runtime_lacks_is_not_in_it():
    """flow segmentation reads crypto_trade_markout, which no fx process touches."""
    fx = pipeline_procnames(runtimes.RUNTIMES["fx"]) or set()
    assert "hdb_flow_segment_backfill1" not in fx
    assert "flow_segment_live1" not in fx
    assert "flow_segment" not in (plant_tables(runtimes.RUNTIMES["fx"]) or set())


@pytest.mark.parametrize("runtime", SUBSETS, ids=lambda r: r.name)
def test_every_declared_twin_of_a_job_a_runtime_runs_is_in_it(runtime):
    """The twin of a job a runtime runs is reachable there, with no exception to list."""
    declarations = read_declarations(REPO)
    procs = {d.name: d.procname for d in declarations}
    members = pipeline_procnames(runtime) or set()
    for d in declarations:
        if d.kind is PipelineKind.BACKFILL and d.twin_of in procs and procs[d.twin_of] in members:
            assert d.procname in members, (
                f"{d.procname} (twin of {d.twin_of}) is not in {runtime.name}"
            )
