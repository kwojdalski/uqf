"""`uqs job backfill --attachment NAME --mode plan`: resolving an attached destination and
planning against it, read-only (#1454, part 1).

The stack is scripted (attach_backfill_support.HdbStack, plus an HDB reader that answers
`hdb_reader`); the plan itself is evaluated by a real q (scripts/jobs/attached_plan.q)
against a state directory this test owns. What is under test is what is refused,
what is reported, and that nothing - on disk or on the stack - changes.
"""

from __future__ import annotations

import json
import os
import subprocess
from dataclasses import replace
from pathlib import Path

import pytest
from attach_backfill_support import (
    DATASET,
    FROM,
    TO,
    UQF_ROOT,
    WORKER,
    HdbStack,
    facts_of,
    make_world,
    plan,
    plan_with,
    save_attachment,
    snapshot,
    tree_table,
)
from attach_support import ListedHosts, blocked
from typer.testing import CliRunner

from uqs import cli
from uqs.attach import backfill as attached
from uqs.attach import backfill_plan as planning
from uqs.attach import config, service
from uqs.attach.manifest import DONE, SHARED, Manifest
from uqs.attach.schema import parse_definition
from uqs.interpreter import PEACHQ, q_impl, q_interpreter
from uqs.paths import UqsError

runner = CliRunner()


def test_a_plant_table_with_nested_columns_is_read_with_its_element_types() -> None:
    """crypto_book's book columns are untyped `()` with their element types on
    a separate nested[...] line; reading the table without them refused every
    worker whose dataset has list columns (#1451 tightened parse_definition)."""
    spec = attached._table_in(UQF_ROOT / "src/etl/plant_tables.q", "crypto_book")
    assert spec is not None


@pytest.fixture
def world(monkeypatch, tmp_path):
    return make_world(monkeypatch, tmp_path)


# ------------------------------------------------------------ destination resolution


def test_the_destination_is_the_attachments_canonical_hdb_never_the_runtimes(world, monkeypatch):
    link = world.tmp / "hdb-link"
    link.symlink_to(world.hdb)
    save_attachment("pb-uat", link)
    dest = attached.resolve(world.paths, "pb-uat", WORKER)
    assert dest.hdb_dir == world.hdb.resolve(), (
        "symlinks are resolved: one destination, one identity"
    )
    assert dest.hdb_dir != world.paths.hdb_dir, "uqf's own KDBHDB is never the destination"
    assert dest.identity == attached.identity_of("testhost", 6000, world.hdb.resolve())
    assert dest.state_dir.parent == world.status / "attached"
    assert dest.state_dir.name == f"pb-uat-{dest.identity}"


def test_a_writer_runs_state_is_the_one_its_ledger_readers_look_in(world, monkeypatch):
    """#2950: an HDB on the writer's machine whose path crosses a symlink HERE (`/tmp` on
    macOS) was realpath'd by state_dir_of and not by a --writer run, so `runs list
    --attachment` read another directory than the run wrote."""
    here = world.tmp / "link"
    here.symlink_to(world.tmp, target_is_directory=True)
    remote = here / "only-on-the-writer" / "hdb"  # no such directory on this machine
    save_attachment("pb-uat", world.hdb)
    att = config.load("pb-uat")
    monkeypatch.setattr(
        config,
        "load",
        lambda *a, **k: replace(att, storage=replace(att.storage, hdb_dir=str(remote))),
    )
    dest = attached.resolve(world.paths, "pb-uat", WORKER, on_this_machine=False)
    assert dest.hdb_dir == remote, "a path that is not here is kept as pinned"
    assert attached.state_dir_of(world.paths, "pb-uat") == dest.state_dir


def test_two_destinations_never_share_state(world):
    other = world.tmp / "other-hdb"
    other.mkdir()
    save_attachment("pb-prod", other, stack_id=7000)
    a = attached.resolve(world.paths, "pb-uat", WORKER)
    b = attached.resolve(world.paths, "pb-prod", WORKER)
    assert a.identity != b.identity and a.state_dir != b.state_dir
    same_path_other_stack = attached.identity_of("testhost", 7000, world.hdb.resolve())
    assert same_path_other_stack != a.identity, "the stack id is part of the identity"


@pytest.mark.parametrize("state", ["planned", "applied", "detached", "partial", "rolled_back"])
def test_an_attachment_that_is_not_verified_is_refused(world, state):
    save_attachment("pb-uat", world.hdb, state=None if state == "planned" else state)
    with pytest.raises(UqsError, match=f"attachment pb-uat is {state}, not verified"):
        attached.resolve(world.paths, "pb-uat", WORKER)


def test_a_detached_attachment_says_the_stack_is_not_ours(world):
    save_attachment("pb-uat", world.hdb, state="detached")
    with pytest.raises(UqsError, match="detached attachment's stack is not ours to write"):
        attached.resolve(world.paths, "pb-uat", WORKER)


def test_unpinned_storage_is_refused_not_defaulted(world):
    save_attachment("pb-uat", world.hdb, pin=False)
    with pytest.raises(
        UqsError, match="pins no HDB directory .* never falls back to uqf's own HDB"
    ):
        attached.resolve(world.paths, "pb-uat", WORKER)


def test_a_missing_hdb_directory_is_refused_and_not_created(world):
    gone = world.tmp / "not-there"
    save_attachment("pb-uat", gone)
    with pytest.raises(UqsError, match="is not a directory on this machine"):
        attached.resolve(world.paths, "pb-uat", WORKER)
    assert not gone.exists()


def test_a_dataset_the_attachment_does_not_publish_is_refused(world):
    other = parse_definition("demo_other:([]time:`timestamp$(); sym:`g#`symbol$(); px:`float$())")
    save_attachment("pb-uat", world.hdb, table=other)
    with pytest.raises(
        UqsError, match=f"writes {DATASET}, which attachment pb-uat does not publish"
    ):
        attached.resolve(world.paths, "pb-uat", WORKER)


def test_schema_drift_between_attachment_and_worker_is_refused(world):
    table = tree_table()
    drifted = type(table)(table.name, (*table.columns[:-1], ("extra", "f")))
    save_attachment("pb-uat", world.hdb, table=drifted)
    with pytest.raises(
        UqsError, match="differs between attachment pb-uat and the worker's definition"
    ):
        attached.resolve(world.paths, "pb-uat", WORKER)


def test_a_port_naming_another_stack_is_refused_and_the_stacks_own_is_fine(world):
    with pytest.raises(
        UqsError, match="--base-port 6051 conflicts with attachment pb-uat, which is stack 6000"
    ):
        attached.resolve(world.paths, "pb-uat", WORKER, port=6051)
    assert attached.resolve(world.paths, "pb-uat", WORKER, port=6000).stack_id == 6000


def test_fixture_is_refused_with_attach(world):
    with pytest.raises(UqsError, match="--fixture is refused with --attachment"):
        attached.resolve(world.paths, "pb-uat", WORKER, fixture=True)


def test_an_unknown_attachment_and_an_unknown_worker_are_refused(world):
    with pytest.raises(UqsError, match="no attachment 'nope'"):
        attached.resolve(world.paths, "nope", WORKER)
    with pytest.raises(UqsError, match="no backfill process runs worker 'nope_backfill'"):
        attached.resolve(world.paths, "pb-uat", "nope_backfill")


# ------------------------------------------------------------------ admission


def test_the_writers_and_the_readers_that_serve_the_destination_are_found(world):
    plan_ = plan_with(world, facts_of())
    assert plan_["writers"] == ["rdb1", "wdb1"]
    assert plan_["reload_targets"] == [{"process": "hdb1", "host": "testhost", "port": 6003}]


def test_a_reader_on_a_second_host_is_asked_where_discovery_lists_it(world):
    """Asked at the stack's host instead, nothing answered: the reader that serves
    the destination read as `not running` and was left out of the reload (#2907)."""
    world.stack.named("hdb1")["host"] = "hostb.example.com"
    world.stack.refresh_discovery()
    ipc = ListedHosts(world.stack)
    plan_ = plan_with(world, facts_of(), ipc=ipc)
    assert plan_["reload_targets"] == [
        {"process": "hdb1", "host": "hostb.example.com", "port": 6003}
    ]
    assert plan_["readers_not_serving"] == []
    assert {host for name, host, _ in ipc.asked if name == "hdb1"} == {"hostb.example.com"}


def test_a_reader_of_another_directory_is_not_a_reload_target(world, monkeypatch):
    elsewhere = world.tmp / "elsewhere"
    elsewhere.mkdir()
    stack = HdbStack(world.hdb, other=elsewhere)
    monkeypatch.setattr(service, "ipc_for", lambda att: stack)
    plan_ = plan_with(world, facts_of(), ipc=stack)
    assert [t["process"] for t in plan_["reload_targets"]] == ["hdb1"]
    assert plan_["readers_not_serving"] == [{"process": "hdb2", "detail": f"serves {elsewhere}"}]


def test_an_hdb_reader_that_is_not_running_is_not_a_reload_target_and_is_said_so(world):
    world.stack.down.add(6003)
    p = plan_with(world, facts_of())
    assert p["reload_targets"] == []
    assert p["readers_not_serving"] == [
        {"process": "hdb1", "detail": "not running (connection refused)"}
    ]


def test_an_hdb_reader_that_listens_but_does_not_answer_blocks_the_plan(world):
    world.stack.hung.add(6003)
    with pytest.raises(UqsError, match="HDB reader hdb1 .* does not answer: q error: timed out"):
        plan_with(world, facts_of())


def test_wdb_reporting_another_hdb_makes_the_destination_ambiguous(world):
    world.stack.named("wdb1")["hdbdir"] = ":/somewhere/else"
    with pytest.raises(UqsError, match="wdb1 report another HDB directory .* ambiguous"):
        plan_with(world, facts_of())


def test_an_unmanaged_wdb_that_moved_the_hdb_is_refused_until_the_attachment_is_repinned(world):
    """`--consumer rdb1`: the pin came from wdb1, which the attachment does not
    manage. The stack restarted on another HDB is refused naming the re-pin, and
    the configuration that re-pin saves is admitted (#2767; the re-pin itself,
    applied and verified, is test_attach_cli's)."""
    save_attachment("pb-uat", world.hdb, consumers=("rdb1",))
    moved = world.tmp / "moved"
    (moved / "2026.09.11" / DATASET).mkdir(parents=True)
    for name in ("rdb1", "wdb1"):
        world.stack.named(name)["hdbdir"] = f":{moved}"
    world.stack.readers["hdb1"]["hdbdir"] = str(moved)
    with pytest.raises(UqsError, match="rdb1, wdb1 report another HDB directory") as refused:
        plan_with(world, facts_of())
    assert "re-pin it: `uqs job attachment add pb-uat --replace --repin-storage`" in str(
        refused.value
    )
    save_attachment("pb-uat", moved, consumers=("rdb1",))
    assert plan_with(world, facts_of())["writers"] == ["rdb1", "wdb1"]


def test_no_process_reporting_the_directory_is_a_blocker(world):
    for name in ("rdb1", "wdb1"):
        world.stack.named(name)["hdbdir"] = ""
    with pytest.raises(UqsError, match="no wdb on stack 6000 reports"):
        plan_with(world, facts_of())


def test_an_unreachable_discovery_is_a_blocker(world):
    world.stack.down.add(6001)
    with pytest.raises(UqsError, match="discovery"):
        plan_with(world, facts_of())


# ------------------------------------- the start gate's live check, at admission (#2761)
#
# A `verified` manifest survives a tickerplant restart that dropped a runtime-only
# registration. Admission asks the tickerplant, as `uqs start` of the publisher does
# (live.py), whenever the start gate would: a stack elsewhere, or a table a restart
# would not restore.


def _attached(world, *, persist: str, host: str = "testhost", restored: bool = False) -> None:
    att = save_attachment("pb-uat", world.hdb, host=host)
    config.save(replace(att, persist=persist))
    if restored:
        blocked(Manifest.load("pb-uat"), [DATASET])


def _lose_the_table(world) -> None:
    for key in ("tables", "published"):
        world.stack.named("stp1")[key].remove(DATASET)


def test_a_transient_attachment_whose_table_the_tickerplant_lost_is_not_backfilled(world):
    _attached(world, persist="runtime-only")
    _lose_the_table(world)
    with pytest.raises(UqsError) as caught:
        plan_with(world, facts_of())
    text = str(caught.value)
    assert text.startswith("attachment pb-uat cannot be backfilled: ")
    assert f"{DATASET} is no longer registered on stp1 at testhost:6000" in text
    assert "(stack 6000 at testhost): the tickerplant has restarted or changed" in text
    assert "Re-apply with `uqs job attachment add pb-uat`" in text
    assert "a table no process holds, and no end of day writes" in text
    assert world.stack.ops() <= {"probe"}, "refused before any reader or writer was asked"


def test_a_transient_user_the_tickerplant_forgot_is_not_backfilled(world):
    """#2764: the table is still registered, but its ownership record - rebuilt by
    a restart from the creator's block - no longer lists this attachment among
    its users, which verify would fail on too."""
    _attached(world, persist="runtime-only")
    m = Manifest.load("pb-uat")
    m.finish(m.begin("stp_register", "stp1", DATASET, {}), DONE, SHARED, {"owner": "pb-a"})
    world.stack.named("stp1")["owned"][DATASET] = {"attachment": "pb-a", "token": "a"}
    with pytest.raises(UqsError) as caught:
        plan_with(world, facts_of())
    text = " ".join(str(caught.value).split())
    assert text.startswith(f"attachment pb-uat cannot be backfilled: {DATASET} is still ")
    assert (
        "record does not show that this pb-uat has joined: the tickerplant has restarted since"
        in text
    )
    assert text.endswith("Re-apply with `uqs job attachment add pb-uat` to join again.")
    world.stack.named("stp1")["owned"][DATASET]["users"] = ["pb-uat"]  # joined again
    assert plan_with(world, facts_of())["writers"] == ["rdb1", "wdb1"]


def test_a_transient_attachment_whose_table_is_still_registered_is_admitted(world):
    _attached(world, persist="runtime-only")
    assert plan_with(world, facts_of())["writers"] == ["rdb1", "wdb1"]


def test_a_transient_attachment_whose_tickerplant_does_not_answer_is_not_backfilled(world):
    _attached(world, persist="runtime-only")
    world.stack.down.add(6000)
    with pytest.raises(UqsError) as caught:
        plan_with(world, facts_of())
    text = str(caught.value)
    assert "whether attachment pb-uat's tables are still registered on stack 6000" in text
    assert "cannot be told: stp1 at testhost:6000 (" in text and "Connection refused" in text
    assert "a backfill is refused until it does" in text


def test_a_durable_attachment_here_whose_table_a_restart_restores_is_not_asked(world):
    """Documented design (live.py): a restart of a tickerplant on this machine reloads
    a table its block defines, so neither the start gate nor admission asks."""
    _attached(world, persist="schema-file", restored=True)
    _lose_the_table(world)
    assert plan_with(world, facts_of())["writers"] == ["rdb1", "wdb1"]


def test_a_durable_attachment_on_another_machine_whose_table_was_lost_is_not_backfilled(world):
    _attached(world, persist="schema-file", host="uat-box.example", restored=True)
    _lose_the_table(world)
    with pytest.raises(UqsError) as caught:
        plan_with(world, facts_of())
    text = str(caught.value)
    assert f"{DATASET} is no longer registered on stp1" in text
    assert "(stack 6000 at uat-box.example)" in text
    assert "Re-apply with `uqs job attachment add pb-uat`" in text


# ----------------------------------------------------------------------- plan


def test_the_plan_reports_everything_the_issue_asks_for(world):
    p = plan_with(world, facts_of())
    assert p["job"] == WORKER and p["attachment"] == "pb-uat" and p["mutates"] is False
    assert p["source"] == {"name": DATASET, "live": True}
    assert p["range_from"] == "2026-09-11T00:00:00+00:00"
    assert p["range_to"] == "2026-09-13T00:00:00+00:00"
    assert "range" not in p, "one range, spelt as its windows are (#2122)"
    assert p["conflict_policy"] == "upsert"
    assert [w["decision"] for w in p["windows"]] == ["covered", "fetch"]
    assert p["coverage"] == {"fetch": 1, "covered": 1, "deferred": 0}
    assert p["native_partitions"] == [{"date": "2026-09-12", "exists": False, "has_dataset": False}]
    assert p["destination"]["hdb_dir"] == str(world.hdb.resolve())
    assert p["reload_targets"] == [{"process": "hdb1", "host": "testhost", "port": 6003}]


def test_native_partitions_say_what_already_exists(world):
    # the partitions are those the fetched windows are filed in (#3249), so both days are fetched
    fetch = [
        {"range_from": f"2026.09.{d}D00:00:00.000000000",
         "range_to": f"2026.09.{d + 1}D00:00:00.000000000", "decision": "fetch"}
        for d in (11, 12)
    ]  # fmt: skip
    p = plan_with(world, facts_of(windows=fetch, dates=["2026.09.11", "2026.09.12"]))
    assert p["native_partitions"] == [
        {"date": "2026-09-11", "exists": True, "has_dataset": True},
        {"date": "2026-09-12", "exists": False, "has_dataset": False},
    ]


def test_a_custom_io_manager_is_refused(world):
    with pytest.raises(UqsError, match="declares its own IO manager"):
        plan_with(world, facts_of(custom_io=True))


def test_a_source_without_a_credential_is_refused_not_run_on_its_fixture(world):
    with pytest.raises(
        UqsError, match="has no credential configured: .* FIXTURE into a native HDB"
    ):
        plan_with(world, facts_of(live=False))


def test_a_plan_changes_nothing_on_disk_or_on_the_stack(world):
    before = snapshot(world.hdb, world.status, world.attach_dir, world.status / "attached")
    calls = len(world.stack.calls)
    plan_with(world, facts_of())
    assert snapshot(world.hdb, world.status, world.attach_dir, world.status / "attached") == before
    assert {op for _, op, _ in world.stack.calls[calls:]} <= {"probe", "hdb_reader", "writer_state"}
    assert not world.status.exists(), "not even the state directory is created by a plan"


# ------------------------------------------- the real q: coverage and the fixture refusal


def _q_plan(world, **kw):
    return planning.evaluate(
        world.paths,
        attached.resolve(world.paths, "pb-uat", WORKER),
        WORKER,
        "v1",
        FROM,
        TO,
        kw.get("on_conflict"),
    )


def test_q_evaluates_windows_and_an_unconfigured_source_is_seen_as_not_live(world):
    facts = _q_plan(world, on_conflict="replace")
    assert facts["live"] is False and facts["custom_io"] is False
    assert facts["on_conflict"] == "replace"
    assert [w["decision"] for w in facts["windows"]] == ["fetch"] * len(facts["windows"])
    assert facts["dates"][0] == "2026.09.11"
    assert not world.status.exists(), "q created no state directory either"
    with pytest.raises(UqsError, match="has no credential configured"):
        plan(world)


def test_coverage_recorded_for_this_destination_decides_its_windows_and_no_other(world):
    dest = attached.resolve(world.paths, "pb-uat", WORKER)
    other = world.tmp / "other-hdb"
    other.mkdir()
    save_attachment("pb-prod", other, stack_id=7000)
    other_dest = attached.resolve(world.paths, "pb-prod", WORKER)
    assert dest.state_dir != other_dest.state_dir
    _record_coverage(world, dest, "v1~fixture")
    here = planning.evaluate(world.paths, dest, WORKER, "v1", FROM, TO, None)
    there = planning.evaluate(world.paths, other_dest, WORKER, "v1", FROM, TO, None)
    assert [w["decision"] for w in here["windows"]][0] == "covered"
    assert {w["decision"] for w in there["windows"]} == {"fetch"}, (
        "another HDB's coverage is invisible"
    )


def _record_coverage(world, dest, version: str, to: str = "2026.09.12D00:00") -> None:
    script = f"""
\\l src/init.q
\\l src/etl/init.q
.qetl.coverage.attach[];
.qetl.coverage.stage_completion[`{DATASET};`;`$"{version}";2026.09.11D00:00;{to};5];
exit 0
"""
    path = world.tmp / "cov.q"
    path.write_text(script)
    dest.state_dir.mkdir(parents=True)
    result = subprocess.run(
        [str(q_interpreter(os.environ)), str(path), "-q"],
        cwd=UQF_ROOT,
        stdin=subprocess.DEVNULL,
        env={**os.environ, "UQF_STATUS_DIR": str(dest.state_dir), "QCMD": "q"},
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr


# ------------------------------------------------------------------------ CLI


def invoke(*argv: str):
    return runner.invoke(cli.app, ["job", "backfill", WORKER, *argv], catch_exceptions=False)


COMMON = [
    "--attachment",
    "pb-uat",
    "--from",
    "2026-09-11",
    "--to",
    "2026-09-13",
    "--source-version",
    "v1",
]


def test_coverage_ending_mid_window_still_plans_the_windows_it_leaves_and_their_dates(world):
    """#1479: the plan cuts windows from each gap's own start, so a gap that begins mid-window
    must not read as 'deferred' with no dates."""
    dest = attached.resolve(world.paths, "pb-uat", WORKER)
    _record_coverage(world, dest, "v1~fixture", to="2026.09.11D05:30")
    facts = planning.evaluate(world.paths, dest, WORKER, "v1", FROM, TO, None)
    decisions = [w["decision"] for w in facts["windows"]]
    assert "deferred" not in decisions
    assert (
        decisions.count("fetch") == facts["planned"] + 0
        or decisions.count("fetch") >= facts["planned"]
    )
    assert facts["dates"] == ["2026.09.11", "2026.09.12"]


def test_cli_run_of_an_unconfigured_source_is_refused_before_anything_starts(world):
    """run is admitted like plan: the fixture that would be written is a refusal, and
    no process, directory or owner record exists afterwards."""
    before = snapshot(world.hdb, world.status, world.attach_dir)
    for extra in ([], ["--mode", "run"], ["--dry-run"]):
        result = invoke(*COMMON, *extra)
        assert result.exit_code != 0
        assert "has no credential configured" in world.errors[-1]
    assert snapshot(world.hdb, world.status, world.attach_dir) == before


def test_cli_refuses_a_conflicting_port(world):
    result = invoke(*COMMON, "--mode", "plan", "--base-port", "6051")
    assert result.exit_code != 0
    assert "conflicts with attachment pb-uat" in world.errors[-1]


def test_cli_validate_resolves_the_destination_and_opens_nothing(world):
    result = invoke(*COMMON, "--mode", "validate", "--json")
    assert result.exit_code == 0, result.output
    out = json.loads(result.output)
    assert out["destination"]["hdb_dir"] == str(world.hdb.resolve()) and out["mutates"] is False
    assert world.stack.calls == [], "validate asks the stack nothing"


def test_cli_plan_prints_the_report_and_json_matches(world, monkeypatch):
    monkeypatch.setattr(planning, "evaluate", lambda *a, **k: facts_of())
    text = invoke(*COMMON, "--mode", "plan")
    assert text.exit_code == 0, text.output
    out = " ".join(text.output.split())
    assert "attachment pb-uat (nothing was written)" in out and "reload hdb1:6003" in out
    as_json = invoke(*COMMON, "--mode", "plan", "--json")
    assert json.loads(as_json.output)["reload_targets"] == [
        {"process": "hdb1", "host": "testhost", "port": 6003}
    ]


def test_json_without_attach_reports_the_local_run(world):
    """#1858: --json on the local path prints what started, as one document -
    no longer refused for want of --attachment."""
    invoke("--from", "2026-09-11", "--to", "2026-09-13", "--source-version", "v1", "--json")
    assert not any("--json is for --attachment" in e for e in world.errors)


# ----------------------------------------------------- the hdb_reader operation, on a real q


def test_hdb_reader_reports_the_directory_a_real_q_loaded(world):
    """The operation a stack's HDB reader answers: the loaded directory and what it maps."""
    from uqs.attach.remote import source

    if q_impl() == PEACHQ:
        pytest.skip(
            "a stack's HDB is a kdb+ process; PeachQ has no .Q.dpft to build the one it loads"
        )

    hdb = world.tmp / "real-hdb"
    hdb.mkdir()
    script = world.tmp / "reader.q"
    script.write_text(
        f'system"cd {hdb}";\n'
        "t:([] sym:`a`b; px:1 2f);\n"
        ".Q.dpft[`:.;2026.09.11;`sym;`t];\n"
        ".Q.dpft[`:.;2026.09.12;`sym;`t];\n"
        f'system"cd {world.tmp}";\n'
        f"\\l {hdb}\n"
        f"f:{source('hdb_reader')};\n"
        '-1 f "{}";\n'
        "exit 0\n"
    )
    result = subprocess.run(
        [str(q_interpreter(os.environ)), str(script), "-q"],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    answer = json.loads(result.stdout.strip().splitlines()[-1])
    assert Path(answer["hdbdir"]).resolve() == hdb.resolve()
    assert answer["partitions"] == 2 and answer["lastpartition"] == "2026.09.12"
    assert answer["stackid"] == "" and answer["procname"] == ""
