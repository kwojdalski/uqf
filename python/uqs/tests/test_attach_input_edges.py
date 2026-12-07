"""Attach's readers given input they used to crash on or misread (#3178).

Each test names the finding it pins: a q spelling, a file or a lost answer the
attach code read wrong, or answered with a traceback instead of a refusal.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from dataclasses import replace
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
from attach_support import make_bundle

from uqs.attach import (
    backfill,
    backfill_audit,
    backfill_owner,
    backfill_plan,
    config,
    jobs,
    native_row,
    outcome,
    resolution,
    service,
    sort_file,
)
from uqs.attach import receiver_contract as rc
from uqs.attach.config import Attachment, Publisher, Stack, Storage
from uqs.attach.durability import local_text
from uqs.attach.facts import Facts, Host, PublisherPort
from uqs.attach.manifest import CREATED, DONE, EXISTING, PENDING, Manifest, Op
from uqs.attach.plan import Plan
from uqs.attach.preflight_persistence import persistence
from uqs.attach.remote import Endpoint
from uqs.attach.schema import TableSpec, parse_sorting
from uqs.attach.topology import Observation, Proc
from uqs.paths import UqsError, repo_root

ROOT = repo_root()
SPEC = TableSpec("fxdemo", (("time", "p"), ("sym", "s")))
DISC = Proc("discovery", "discovery", Endpoint("discovery", "localhost", 6001), {})


def _att(**kw) -> Attachment:
    stack = Stack(6000, "localhost", "localhost", 6001)
    return Attachment("fx-demo", stack, Publisher("fx_demo", "fx_demo"), (SPEC,), **kw)


def test_a_q_general_list_of_sort_attributes_reads_as_its_symbols():
    """ATTACH-10: `(`p;`)` is the same two symbols as `p`."""
    line = "sorting[`t;(`sym;`time)!(`p;`)]"
    assert parse_sorting(line) == ("t", (("sym", "p"), ("time", "")))


@pytest.mark.parametrize("text", ["null\n", "[1, 2]\n"])
def test_an_owner_record_that_is_not_an_object_is_an_unreadable_live_run(tmp_path, text):
    """ATTACH-12: JSON null or a list is unreadable, so not provably dead - not a TypeError."""
    folder = config.directory("pb-uat", tmp_path) / backfill_owner.SUBDIR
    folder.mkdir(parents=True)
    (folder / "w.owner.json").write_text(text)
    file = str(folder / "w.owner.json")
    want = [{"worker": "w", "file": file, "unreadable": True}]  # worker from the name (#3405)
    assert backfill_owner.active("pb-uat", tmp_path) == want


def test_a_contract_column_type_that_is_a_list_is_refused_as_a_contract_error():
    """ATTACH-13: a list where a type char goes is a ContractError, not a TypeError."""
    doc = {
        "format": rc.FORMAT, "version": 1, "dataset": "d", "columns": [["time", ["p"]]],
        "time_column": "time", "window_column": "", "row_key": [], "partition_column": "",
        "partition": "", "conflict_policies": [rc.STRATEGIES[0]], "origin": {},
    }  # fmt: skip
    with pytest.raises(rc.ContractError, match="time's type \\['p'\\] is not a concrete type"):
        rc.parse(doc, require_identity=False)


def test_an_approval_record_that_is_not_an_object_is_skipped(tmp_path):
    """ATTACH-13: records() skips a non-object as it skips bad JSON."""
    folder = rc.approved_dir("pb-uat", tmp_path)
    folder.mkdir(parents=True)
    (folder / "a.json").write_text("[1]\n")
    (folder / "b.json").write_text('{"binding": null}\n')
    assert [Path(r["path"]).name for r in rc.records("pb-uat", tmp_path)] == ["b.json"]


def test_attach_and_backfill_read_a_table_defined_twice_the_same_way(tmp_path):
    """ATTACH-15: the last definition wins in both, as q's load of tables.q."""
    tables = tmp_path / "tables.q"
    tables.write_text(
        "t:([] time:`timestamp$(); amount:`float$())\nt:([] time:`timestamp$(); amount:`long$())\n"
    )
    assert jobs.definitions(tables.read_text())["t"].endswith("`long$())")
    spec = backfill._table_in(tables, "t")
    assert spec is not None and dict(spec.columns)["amount"] == "j"


def test_a_definition_inside_a_block_comment_is_not_read(tmp_path):
    """ATTACH-4 (#3250): a line of only `/` opens a q block comment; attach and
    backfill read the old definition inside one as the table, keeping the last."""
    tables = tmp_path / "tables.q"
    tables.write_text(
        "t:([] time:`timestamp$(); amount:`float$())\n"
        "/\n"
        "t:([] time:`timestamp$(); amount:`long$())\n"
        "\\\n"
    )
    assert jobs.definitions(tables.read_text())["t"].endswith("`float$())")
    spec = backfill._table_in(tables, "t")
    assert spec is not None and dict(spec.columns)["amount"] == "f"


def test_consumers_named_in_another_order_are_the_same_attachment(tmp_path):
    """ATTACH-16: the consumers are a set; a reorder neither differs nor drops the pins."""
    att = service.create(
        "pb-uat", "pb_general_ledger", make_bundle(tmp_path / "pb"), 6000, ROOT,
        runtime_only=True, consumers=("rdb1", "wdb1"),
    )  # fmt: skip
    pins = Storage(tplogdir="/data/tplogs", wdb_savedir="/data/wdbhdb", hdb_dir="/data/hdb")
    att = replace(att, storage=pins)
    given = resolution.Given(consumers=("wdb1", "rdb1"))
    assert resolution.differences(att, given, ROOT) == []
    assert resolution.carried(att, given, ROOT).storage == pins


def test_sort_csv_fields_are_trimmed_of_tabs_and_carriage_returns_as_q_does(tmp_path):
    """ATTACH-17: KDB-X's `0:` trims spaces, tabs and CRs around a field."""
    text = "tabname,att,column,sort\n\tfx3\t,p,sym,1\n\r fx4 \r,p,sym,1\n"
    parsed = sort_file.parse(tmp_path / "sort.csv", text)
    assert [r.table for r in parsed.rules] == ["fx3", "fx4"]


def test_a_lost_answer_that_subscribed_a_held_table_records_the_subscription(tmp_path):
    """AD2-2: the table was the consumer's, the subscription the lost call's: detach
    must take it back, so it is journalled `consumer_subscribe`, created."""
    m = Manifest("fx-demo", "tok", path=tmp_path / "manifest.json")
    pre = {"table_present": True, "subscribers_before": 0, "subscribed_before": False}
    m.operations.append(Op(1, "consumer_attach", "rdb1", "fxdemo", PENDING, "", pre=pre))
    held = {"schemas": {"fxdemo": [["time", "p"]]}, "subscribed": ["fxdemo"]}
    rdb = Proc("rdb1", "rdb", Endpoint("rdb1", "localhost", 6003), held)
    assert outcome.unresolved(m, set(), {"rdb1": rdb}, save=False) == []
    attach, sub = m.operations
    assert (attach.status, attach.ownership) == (DONE, EXISTING)
    assert (sub.op, sub.status, sub.ownership) == ("consumer_subscribe", DONE, CREATED)
    assert (sub.post["subscribers_before"], sub.post["subscribers_after"]) == (0, 1)


def test_a_lost_attach_to_a_table_the_consumer_held_is_not_settled_as_created(tmp_path):
    """ATTACH3-11 (#3343): with the tickerplant's table this attachment's own, a lost
    consumer_attach was settled `created` even though the consumer held the table before
    it - so detach would drop the consumer's own copy. It stays `existing`; only the
    subscription the call added is this attachment's."""
    m = Manifest("fx-demo", "tok", path=tmp_path / "manifest.json")
    pre = {"table_present": True, "subscribers_before": 0, "subscribed_before": False}
    m.operations.append(Op(1, "consumer_attach", "rdb1", "fxdemo", PENDING, "", pre=pre))
    held = {"schemas": {"fxdemo": [["time", "p"]]}, "owned": {}, "subscribed": ["fxdemo"]}
    rdb = Proc("rdb1", "rdb", Endpoint("rdb1", "localhost", 6003), held)
    assert outcome.unresolved(m, {"fxdemo"}, {"rdb1": rdb}, save=False) == []
    attach, sub = m.operations
    assert (attach.status, attach.ownership) == (DONE, EXISTING)
    assert (sub.op, sub.ownership) == ("consumer_subscribe", CREATED)


def test_a_lost_attach_that_made_the_consumers_copy_is_settled_as_created(tmp_path):
    m = Manifest("fx-demo", "tok", path=tmp_path / "manifest.json")
    pre = {"table_present": False, "subscribers_before": 0, "subscribed_before": False}
    m.operations.append(Op(1, "consumer_attach", "rdb1", "fxdemo", PENDING, "", pre=pre))
    held = {"schemas": {"fxdemo": [["time", "p"]]}, "owned": {}, "subscribed": ["fxdemo"]}
    rdb = Proc("rdb1", "rdb", Endpoint("rdb1", "localhost", 6003), held)
    assert outcome.unresolved(m, {"fxdemo"}, {"rdb1": rdb}, save=False) == []
    (attach,) = m.operations
    assert (attach.status, attach.ownership) == (DONE, CREATED)
    assert "did not before" in attach.note


def test_preflight_checks_the_directory_a_symlinked_schema_file_is_written_in(tmp_path):
    """AD2-7: persist writes the link's target, so the target's directory is the one checked."""
    if os.geteuid() == 0:
        pytest.skip("root writes any directory")
    (tmp_path / "ro").mkdir()
    (tmp_path / "rw").mkdir()
    target = tmp_path / "ro" / "schema.q"
    target.write_text("x:1\n")
    (tmp_path / "rw" / "schema.q").symlink_to(target)
    tp = Proc("stp1", "segmentedtickerplant", Endpoint("stp1", "localhost", 6002),
              {"schemafile": str(tmp_path / "rw" / "schema.q")})  # fmt: skip
    (tmp_path / "ro").chmod(0o555)
    try:
        found = persistence(_att(), Observation(DISC, tickerplant=tp), Facts(host=Host()))
    finally:
        (tmp_path / "ro").chmod(0o755)
    assert [f.code for f in found] == ["PERSIST_UNAVAILABLE"]
    assert f"{tmp_path.resolve() / 'ro'} is not writable" in found[0].message


def test_an_unreadable_schema_file_reads_as_none_not_a_traceback(tmp_path):
    """AD2-8: live.needed reads it through local_text; a PermissionError restores nothing."""
    if os.geteuid() == 0:
        pytest.skip("root reads any file")
    schema = tmp_path / "schema.q"
    schema.write_text("x:1\n")
    m = Manifest("fx-demo", "tok", path=tmp_path / "manifest.json")
    post = {"path": str(schema), "outside_sha": "x", "block_sha": "y"}
    m.operations.append(Op(1, "schema_block", "schema-file", "fxdemo", DONE, CREATED, post=post))
    schema.chmod(0)
    try:
        assert local_text(_att(), m) is None
    finally:
        schema.chmod(0o644)


def test_the_launcher_runs_a_qcmd_of_several_words(tmp_path):
    """AD2-9: QCMD is split into words, as torq.sh runs it (`rlwrap q`)."""
    if shutil.which("sh") is None:
        pytest.skip("no sh")
    log = tmp_path / "calls.log"
    wrap = tmp_path / "wrap"
    wrap.write_text(f'#!/bin/sh\necho "wrap $*" >> {log}\n')
    wrap.chmod(0o755)
    text = native_row.launcher_text(_att(), {}, state_dir=tmp_path, python="/usr/bin/true",
                                    odbc_home="")  # fmt: skip
    launcher = tmp_path / "native_start.sh"
    launcher.write_text(text)
    launcher.chmod(0o755)
    env = {**os.environ, "QCMD": f"{wrap} q"}
    done = subprocess.run([str(launcher), "-stackid", "6000"], env=env, check=False)
    assert done.returncode == 0
    assert log.read_text().splitlines() == ["wrap q -stackid 6000"]


def test_a_plan_q_that_runs_too_long_is_a_uqs_error(tmp_path, monkeypatch):
    """AD2-13: a TimeoutExpired is said as a refusal, not a traceback."""

    def slow(*args, **kwargs):
        raise subprocess.TimeoutExpired(args[0], 120)

    monkeypatch.setattr(backfill_plan, "q_interpreter", lambda env: Path(sys.executable))
    monkeypatch.setattr(backfill_plan.subprocess, "run", slow)
    paths: Any = SimpleNamespace(repo_root=tmp_path)
    dest: Any = SimpleNamespace(state_dir=tmp_path)
    start = backfill_plan.datetime(2026, 1, 1, tzinfo=backfill_plan.UTC)
    end = backfill_plan.datetime(2026, 1, 2, tzinfo=backfill_plan.UTC)
    with pytest.raises(UqsError, match="the plan could not be evaluated: q ran past 120s"):
        backfill_plan.evaluate(paths, dest, "fx_demo", "v1", start, end, None)


def test_the_waiver_audit_command_keeps_on_conflict():
    """AD2-14: rerun without --on-conflict, the audited run would differ."""
    plan = {"range_from": "a", "range_to": "b", "overrides": [{"override": "eod-fence"}]}
    command = backfill_audit.command_of("w", "pb-uat", plan, "live", "v1", "replace")
    assert command.endswith("--source-version v1 --on-conflict replace --override eod-fence")


def test_the_plan_says_a_subscription_to_a_held_table_is_undone():
    """AD2-15: detach unsubscribes it (consumer_unsubscribe), so the plan says so."""
    sch = {"fxdemo": [["time", "p"], ["sym", "s"]]}
    tp = Proc("stp1", "segmentedtickerplant", Endpoint("stp1", "localhost", 6002),
              {"schemas": {}, "owned": {}})  # fmt: skip
    rdb = Proc("rdb1", "rdb", Endpoint("rdb1", "localhost", 6003),
               {"schemas": sch, "subscribed": [], "owned": {}})  # fmt: skip
    att = _att(persist="runtime-only")
    p = Plan(att, Observation(DISC, tickerplant=tp, consumers=[rdb]), [], PublisherPort(None))
    step = next(s for s in p.changes() if s["process"] == "rdb1")
    assert step["reversible_before"] == "unsubscribe"
    assert outcome.INVERSE["consumer_subscribe"] == "consumer_unsubscribe"


def test_a_git_that_runs_too_long_names_no_origin(tmp_path, monkeypatch):
    """AD2-13: deploy's origin lookup gives None on a timeout, as on any other failure."""
    from uqs.deploy import fetch

    def slow(*args, **kwargs):
        raise subprocess.TimeoutExpired(args[0], 10)

    monkeypatch.setattr(fetch.subprocess, "run", slow)
    assert fetch.origin_repo(tmp_path) is None


@pytest.mark.parametrize("port", ["0", "65536", "99999"])
def test_a_discovery_port_outside_the_tcp_range_is_refused(port):
    """ATTACH-5 (#3250): 65536, 99999 and 0 were saved as discovery's port."""
    with pytest.raises(config.AttachmentError, match=f"port {port} is not a TCP port"):
        service.parse_discovery(f"localhost:{port}")


def test_a_base_port_outside_the_tcp_range_is_refused():
    """ATTACH-5 (#3250): only a base port below 1024 was refused."""
    with pytest.raises(config.AttachmentError, match="--base-port 99999 is not a TCP port"):
        service.create("x", "fx_demo", None, 99999, ROOT)


def test_a_short_host_name_and_its_fqdn_are_one_machine_for_discovery():
    """ATTACH-13 (#3250): `--host box` with `--discovery box.example.invalid:6001`
    was refused as two machines; facts.Host already took them as one."""
    assert service.same_machine("testhost", "testhost.example.invalid")
    assert service.same_machine("TESTHOST.example.invalid", "testhost")
    assert not service.same_machine("box-a.example.invalid", "box-b.example.invalid")


def test_a_live_log_the_probe_could_not_size_is_unknown_not_empty(tmp_path):
    """ATTACH-7 (#3250): the probe answers -1 for a log it cannot size, and -1
    is not more than an empty log's bytes, so it counted as nothing published."""
    from uqs.attach.evidence import evidence

    for d in ("tplogs", "wdb", "hdb"):
        (tmp_path / d).mkdir()
    att = _att(storage=Storage(*(str(tmp_path / d) for d in ("tplogs", "", "wdb", "hdb"))))
    log = {"name": "/elsewhere/stp1_fxdemo20261016090000", "size": -1, "open": True}
    tp = Proc("stp1", "segmentedtickerplant", Endpoint("stp1", "localhost", 6000),
              {"logfiles": {"fxdemo": [log]}})  # fmt: skip
    unused: Any = None  # a local stack: no call is made
    ev = evidence(att, Observation(DISC, tickerplant=tp), Host(local_names=("localhost",)), unused)
    assert ev.published
    assert ev.unknown == ["fxdemo: log stp1_fxdemo20261016090000 could not be sized"]


def test_a_schema_file_with_a_half_block_is_refused_by_the_plan_as_apply_refuses_it(tmp_path):
    """ATTACH-12 (#3250): another attachment's BEGIN with no END made apply refuse
    the schema step part way (#2910) while the plan approved it."""
    schema = tmp_path / "database.q"
    schema.write_text(
        "quote:([] time:`timestamp$(); sym:`symbol$())\n"
        "/ BEGIN uqs-attach other 0123abcd\n"
        "x:([] time:`timestamp$())\n"
    )
    tp = Proc("stp1", "segmentedtickerplant", Endpoint("stp1", "localhost", 6002),
              {"schemafile": str(schema)})  # fmt: skip
    found = persistence(_att(), Observation(DISC, tickerplant=tp), Facts(host=Host()))
    assert [f.code for f in found] == ["PERSIST_UNAVAILABLE"]
    assert "has a BEGIN marker for other and no END" in found[0].message


def test_a_tree_path_with_a_space_is_refused_before_it_is_written_into_a_row():
    """ATTACH2-8 (#3250): only the launcher's path was checked; a tree path written
    out into the row (`${UQF_SCRIPTS}` in its load) with a space went in, and
    torq.sh evaluates the row unquoted."""
    att = _att()
    uqf = {"procname": "fx_demo", "load": "${UQF_SCRIPTS}/processes/torq_stream.q"}
    env = {"UQF_SCRIPTS": "/home/someone/my work/uqf/scripts"}
    with pytest.raises(config.AttachmentError, match="UQF_SCRIPTS is .* torq.sh would split"):
        native_row.row_values(att, uqf, 20, Path("/plain/native_start.sh"), env)
    plain = native_row.row_values(att, uqf, 20, Path("/plain/native_start.sh"),
                                  {"UQF_SCRIPTS": "/opt/uqf/scripts"})  # fmt: skip
    assert plain["load"] == "/opt/uqf/scripts/processes/torq_stream.q"
