"""Native write coordination for an attached backfill (#1454, part 2).

There is no lock the native writers honour (see uqs.attach.backfill_coordination), so what is
tested is what replaces it: the admission refusals - each by message, and all reported
together - and, on real q processes, the property the symbol side rests on (kdb+ serialises
sym-file extension between separate processes) and `writer_state`, the read-only question
admission asks each writer.
"""

from __future__ import annotations

import dataclasses
import json
import os
import socket
import subprocess
import time
from datetime import UTC, date, datetime, timedelta
from pathlib import Path

import pytest
from attach_backfill_support import (
    DATASET,
    WORKER,
    facts_of,
    make_world,
    plan_with,
    save_attachment,
    tree_table,
)
from attach_support import SORT_DEFAULT, probe
from typer.testing import CliRunner

from uqs import cli
from uqs.attach import backfill_coordination as coordination
from uqs.attach import backfill_fence, facts
from uqs.attach import backfill_plan as planning
from uqs.attach.facts import Host, filesystem_of
from uqs.attach.remote import Endpoint, KolaIpc, source
from uqs.interpreter import PEACHQ, q_impl, q_interpreter
from uqs.paths import UqsError


@pytest.fixture
def world(monkeypatch, tmp_path):
    return make_world(monkeypatch, tmp_path)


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


def invoke(*argv):
    # Wide, as test_attach_backfill_run.py's: rich truncates a long cell to the
    # terminal, so a longer tmp path (an xdist worker's) cut the plan's lines.
    return CliRunner().invoke(
        cli.app, ["job", "backfill", WORKER, *COMMON, *argv], env={"COLUMNS": "300"}
    )


def refused(world, match, **state):
    for name, over in state.items():
        world.stack.state_over[name] = over
    with pytest.raises(UqsError, match=match) as info:
        plan_with(world, facts_of())
    return str(info.value)


# ------------------------------------------------------------------ the admission gate


def test_a_healthy_stack_reports_how_the_run_is_coordinated(world):
    co = plan_with(world, facts_of())["coordination"]
    assert co["wdb"] == "wdb1"
    assert co["active_date"] == "2026-10-16"
    assert co["next_roll"] == "2026-10-17T00:00:00+00:00"
    assert co["eod_guard_minutes"] == 60 and co["warnings"] == []
    assert co["last_writable_date"] == "2026-10-15"
    assert co["writes_stop_at"] == "2026-10-16T23:00:00+00:00"
    assert "uqf adds no lock the native writers honour" in co["mechanism"]
    assert co["wdb"] == "wdb1" and co["writers"] == ["rdb1", "wdb1"]


@pytest.mark.parametrize("day", ["2026.10.16", "2026.10.17", "2027.01.01"])
def test_the_native_active_write_date_and_later_are_never_backfilled(world, day):
    with pytest.raises(UqsError, match=rf"{day.replace('.', '-')} is not completed history"):
        plan_with(world, facts_of(dates=["2026.09.12", day]))


def test_the_wdbs_current_write_partition_is_the_active_date(world):
    world.stack.state_over["wdb1"] = {"partition": "2026.10.15"}
    with pytest.raises(
        UqsError,
        match="2026-10-15 is not completed history: wdb1's current write partition is 2026-10-15",
    ):
        plan_with(world, facts_of(dates=["2026.10.15"]))
    assert plan_with(world, facts_of(dates=["2026.10.14"]))["coordination"]["active_date"] == (
        "2026-10-15"
    )


# A writer that crossed end of day without a restart: TorQ set .eodtime.d at startup and no
# end-of-day handler advances it (#1914). Neither the old nor a new date there is evidence.
NOV_3 = {"now": "2026.11.03D12:00:00.000000000", "next_roll": "2026.11.04D00:00:00.000000000"}


def long_running(**over):
    return {
        "wdb1": NOV_3 | {"partition": "2026.11.03", "eod_date": "2026.11.01"},
        "rdb1": NOV_3 | {"partitions": ["2026.11.03"], "eod_date": "2026.11.01"},
    } | over


def test_a_stale_startup_date_does_not_refuse_completed_history(world):
    world.stack.state_over.update(long_running())
    co = plan_with(world, facts_of(dates=["2026.11.02"]))["coordination"]
    assert co["active_date"] == "2026-11-03" and co["last_writable_date"] == "2026-11-02"


def test_the_stale_startup_date_is_never_evidence_in_either_direction(world):
    # a startup date AFTER the partitions does not make anything active, nor does it hide it
    over = long_running()
    over["wdb1"]["eod_date"] = over["rdb1"]["eod_date"] = "2026.10.01"
    world.stack.state_over.update(over)
    assert plan_with(world, facts_of(dates=["2026.11.02"]))["coordination"]["active_date"] == (
        "2026-11-03"
    )
    with pytest.raises(UqsError, match="2026-11-03 is not completed history"):
        plan_with(world, facts_of(dates=["2026.11.03"]))


def test_the_rdbs_outstanding_partitions_block_a_date_awaiting_reload(world):
    # the rdb crossed end of day on 2 November and has not finished reloading it
    over = long_running()
    over["rdb1"]["partitions"] = ["2026.11.02", "2026.11.03"]
    world.stack.state_over.update(over)
    with pytest.raises(UqsError) as info:
        plan_with(world, facts_of(dates=["2026.11.02"]))
    assert (
        "2026-11-02 is not completed history: rdb1's outstanding partitions are "
        "2026-11-02, 2026-11-03, the earliest 2026-11-02"
    ) in str(info.value)
    assert "wdb1" not in str(info.value), "the wdb, on 3 November, has no objection"
    assert plan_with(world, facts_of(dates=["2026.11.01"]))["coordination"]["active_date"] == (
        "2026-11-02"
    )


@pytest.mark.parametrize(
    "state",
    [
        {"partitions": []},
        {"partitions": [""]},
        {"partitions": ["2026.11.03", ""]},
        {"partitions": ["not-a-date"]},
        {"partitions": "2026.11.03"},
        {"partitions": None},
        {"partitions": ["2026.11.03"], "proctype": "unheard-of"},
    ],
)
def test_unknown_rdb_partition_state_is_a_refusal_not_a_pass(world, state):
    over = long_running()
    over["rdb1"] = over["rdb1"] | state
    world.stack.state_over.update(over)
    with pytest.raises(UqsError, match="rdb1 does not report which date it is writing"):
        plan_with(world, facts_of(dates=["2026.11.02"]))


def test_a_missing_partitions_key_is_a_refusal(world, monkeypatch):
    """An rdb whose writer_state predates the key, or cannot read its list, says nothing."""
    original = world.stack.writer_state

    def without(name):
        state = original(name)
        state.pop("partitions", None)
        return state

    monkeypatch.setattr(world.stack, "writer_state", without)
    world.stack.state_over.update(long_running())
    del world.stack.state_over["rdb1"]["partitions"]
    with pytest.raises(UqsError, match="rdb1 does not report which date it is writing"):
        plan_with(world, facts_of(dates=["2026.11.02"]))


@pytest.mark.parametrize("wdb", [{"partition": ""}, {"partition": "garbage"}])
def test_unknown_wdb_partition_is_a_refusal_not_a_pass(world, wdb):
    over = long_running()
    over["wdb1"] = over["wdb1"] | wdb
    world.stack.state_over.update(over)
    with pytest.raises(UqsError, match="wdb1 does not report which date it is writing"):
        plan_with(world, facts_of(dates=["2026.11.02"]))


def test_a_startup_date_alone_does_not_stand_in_for_a_missing_partition(world):
    stale = NOV_3 | {"partition": "", "eod_date": "2026.11.03"}
    world.stack.state_over.update(long_running(wdb1=stale))
    with pytest.raises(UqsError, match="wdb1 does not report which date it is writing"):
        plan_with(world, facts_of(dates=["2026.11.02"]))


def test_rollover_and_reload_still_refuse_with_healthy_partitions(world):
    over = long_running()
    over["wdb1"] = over["wdb1"] | {"now": "2026.11.03D23:30:00.000000000", "reloadcomplete": False}
    world.stack.state_over.update(over)
    message = refused(world, "end of day is at 2026-11-04T00:00:00\\+00:00, 30 minutes away")
    assert "wdb1 has an end-of-day reload in progress" in message
    assert "not completed history" not in message


def test_end_of_day_close_by_is_fenced(world):
    refused(
        world,
        "end of day is at 2026-10-17T00:00:00\\+00:00, 30 minutes away",
        wdb1={"now": "2026.10.16D23:30:00.000000000"},
    )


def test_just_after_end_of_day_is_fenced(world):
    refused(
        world,
        "last end of day was 30 minutes ago: its sort, merge and reload may still",
        wdb1={"now": "2026.10.16D00:30:00.000000000"},
    )


def test_a_writer_clock_in_nanoseconds_is_read_to_the_microsecond(world):
    """A Linux writer's `.z.p` has nanoseconds: read, not refused (#1650)."""
    world.stack.state_over["wdb1"] = {"now": "2026.10.16D12:00:00.080122814"}
    assert plan_with(world, facts_of())["coordination"]["next_roll"] == (
        "2026-10-17T00:00:00+00:00"
    )
    refused(
        world,
        "end of day is at 2026-10-17T00:00:00\\+00:00, 30 minutes away",
        wdb1={"now": "2026.10.16D23:29:59.999999999"},
    )


def test_an_open_end_of_day_reload_blocks(world):
    refused(world, "end-of-day reload in progress", wdb1={"reloadcomplete": False})


def test_unknown_clock_blocks(world):
    refused(world, "does not report its clock and next roll", wdb1={"next_roll": ""})


def test_the_earliest_active_date_of_all_writers_wins(world):
    """A second wdb on the same directory still filling an earlier date moves the line."""
    world.stack.add(
        probe(
            "wdb2",
            "wdb",
            6007,
            "6000",
            hdbdir=f":{world.hdb}",
            savedir=":/data/w2",
            mode="save",
            writedownmode="default",
            tablelist=[],
            subscribed=[],
            ignorelist=[],
            sortrows=list(SORT_DEFAULT),
            tables=[],
            schemas={},
            rows={},
            tickerplanttypes=[],
            subtabs=[""],
            subsyms=[""],
        )
    )
    world.stack.refresh_discovery()
    world.stack.state_over["wdb2"] = {"partition": "2026.10.14", "proctype": "wdb"}
    with pytest.raises(
        UqsError, match="2026-10-14 is not completed history: wdb2's current write partition is"
    ):
        plan_with(world, facts_of(dates=["2026.10.14"]))
    co = plan_with(world, facts_of(dates=["2026.10.13"]))["coordination"]
    assert co["active_date"] == "2026-10-14" and co["writers"] == ["rdb1", "wdb1", "wdb2"]


def test_a_sort_config_this_writer_would_not_reproduce_is_refused(world):
    world.stack.named("wdb1")["sortrows"] = [
        {"tabname": "default", "att": "g", "col": "time", "sort": True},
    ]
    refused(
        world,
        f"wdb1's sort.csv sorts {DATASET} by \\['time'\\] with attributes .*'time': 'g'",
    )


def test_a_table_with_its_own_sort_row_is_judged_by_that_row(world):
    world.stack.named("wdb1")["sortrows"] = [
        {"tabname": "default", "att": "g", "col": "time", "sort": True},
        {"tabname": DATASET, "att": "p", "col": "sym", "sort": True},
        {"tabname": DATASET, "att": "", "col": "time", "sort": True},
    ]
    assert plan_with(world, facts_of())["coordination"]["wdb"] == "wdb1"


def _declare(world, rule):
    """The attachment as `uqs job attachment add` would have left it for a table that declares
    `rule` (#1861): the same table, its sort rule set."""
    save_attachment("pb-uat", world.hdb, table=dataclasses.replace(tree_table(), sort=rule))


def test_a_sort_csv_matching_the_declared_rule_is_not_a_finding(world):
    _declare(world, (("time", "s"), ("sym", "")))
    for writer in ("wdb1", "rdb1"):  # a saving rdb sorts at end of day too (#3373)
        world.stack.named(writer)["sortrows"] = [
            {"tabname": DATASET, "att": "s", "col": "time", "sort": True},
            {"tabname": DATASET, "att": "", "col": "sym", "sort": True},
        ]
    assert plan_with(world, facts_of())["coordination"]["wdb"] == "wdb1"


def test_a_sort_csv_that_misses_the_declared_rule_is_refused_with_the_rule_in_the_facts(world):
    _declare(world, (("time", "s"),))
    # the writer's default - sym then time, p# on sym - is what a declared rule replaces
    world.stack.named("wdb1")["sortrows"] = [
        {"tabname": DATASET, "att": "p", "col": "sym", "sort": True},
        {"tabname": DATASET, "att": "", "col": "time", "sort": True},
    ]
    message = refused(world, f"wdb1's sort.csv sorts {DATASET} by \\['sym', 'time'\\]")
    assert "this writer sorts by ['time'] with {'time': 's'}" in message


def test_a_table_declaring_no_rule_is_still_held_to_sym_then_time(world):
    world.stack.named("wdb1")["sortrows"] = [
        {"tabname": DATASET, "att": "s", "col": "time", "sort": True},
    ]
    message = refused(world, f"wdb1's sort.csv sorts {DATASET} by \\['time'\\]")
    assert "this writer sorts by ['sym', 'time'] with {'sym': 'p'}" in message


def test_an_rdb_that_saves_itself_is_only_held_to_its_trading_date(world):
    world.stack.state_over["rdb1"] = {"savetables": True, "reloadenabled": False}
    assert plan_with(world, facts_of())["coordination"]["active_date"] == "2026-10-16"


def test_a_stack_on_another_host_is_refused(world, monkeypatch):
    monkeypatch.setattr(coordination, "HOST", Host(local_names=("elsewhere",)))
    with pytest.raises(UqsError, match="the stack runs on testhost, not this machine"):
        plan_with(world, facts_of())


def test_a_wdb_on_another_host_than_a_local_stack_host_is_refused(world, monkeypatch):
    monkeypatch.setattr(coordination, "HOST", Host(local_names=("localhost", "testhost")))
    world.stack.named("wdb1")["host"] = "hostb"
    world.stack.refresh_discovery()
    with pytest.raises(UqsError, match="the stack runs on hostb, not this machine"):
        plan_with(world, facts_of())


def test_a_network_filesystem_is_refused(world, monkeypatch):
    monkeypatch.setattr(coordination, "filesystem_of", lambda path: "nfs4")
    with pytest.raises(UqsError, match="is on a nfs4 filesystem: .* local file locking"):
        plan_with(world, facts_of())


@pytest.mark.parametrize("kind", ["fuse.sshfs", "fuse.rclone", "fuse.s3fs", "fuse.gcsfuse"])
def test_a_network_fuse_filesystem_is_refused(world, monkeypatch, kind):
    """#2304: Linux reports a FUSE mount as `fuse.<subtype>`, which matched no entry."""
    monkeypatch.setattr(coordination, "filesystem_of", lambda path: kind)
    with pytest.raises(UqsError, match=f"is on a {kind} filesystem: .* local file locking"):
        plan_with(world, facts_of())


@pytest.mark.parametrize("kind", ["lustre", "ceph", "glusterfs", "fuse.glusterfs", "gpfs"])
def test_a_cluster_filesystem_is_refused(world, monkeypatch, kind):
    """#3177: a cluster filesystem was admitted as local."""
    monkeypatch.setattr(coordination, "filesystem_of", lambda path: kind)
    with pytest.raises(UqsError, match=f"is on a {kind} filesystem: .* local file locking"):
        plan_with(world, facts_of())


def test_of_mounts_stacked_on_one_point_the_top_one_counts(tmp_path, monkeypatch):
    """#3177: an automounter's autofs lies under the nfs4 it mounts on the same
    point; the bottom one won, so the NFS refusal never fired."""
    root = tmp_path.resolve()
    table = tmp_path / "mounts"
    table.write_text(
        f"/dev/sda1 / ext4 rw 0 0\nauto.data {root} autofs rw,fd=5 0 0\n"
        f"srv:/export/data {root} nfs4 rw,vers=4.1 0 0\n"
    )
    monkeypatch.setattr(facts, "MOUNTS", table)
    assert filesystem_of(root / "hdb") == "nfs4"


def test_the_filesystem_of_a_real_path_is_found(tmp_path):
    assert filesystem_of(tmp_path) in coordination.LOCAL_FILESYSTEMS


@pytest.mark.parametrize(
    ("kind", "said"),
    [("fuse.juicefs", "a fuse.juicefs filesystem"), ("fuse", "a fuse filesystem"),
     ("macfuse", "a macfuse filesystem"), ("unknown", "a filesystem of unknown type")],
)  # fmt: skip
def test_a_filesystem_not_known_to_be_local_is_refused(world, monkeypatch, kind, said):
    """#3392 (ATTACH3-15): the check was a deny-list, so JuiceFS, a plain FUSE
    mount, macOS's macFUSE and a mount table that could not be read were all
    admitted as local."""
    monkeypatch.setattr(coordination, "filesystem_of", lambda path: kind)
    with pytest.raises(UqsError, match=f"is on {said}: .* local file locking"):
        plan_with(world, facts_of())


@pytest.mark.parametrize(
    ("name", "escaped"),
    [
        ("audit mount", r"audit\040mount"),
        ("a\tb", r"a\011b"),
        ("a\nb", r"a\012b"),
        ("a\\b", r"a\134b"),
    ],
)
def test_a_mount_point_with_an_escaped_character_is_found(tmp_path, monkeypatch, name, escaped):
    """#2305: the mount table escapes a space, tab, newline or backslash in a mount point
    as octal, so the raw text never matched the path and the parent's type won."""
    root = tmp_path.resolve()
    table = tmp_path / "mounts"
    table.write_text(f"/dev/sda1 / ext4 rw 0 0\nsrv:/x {root}/{escaped} nfs4 rw 0 0\n")
    monkeypatch.setattr(facts, "MOUNTS", table)
    assert filesystem_of(root / name / "hdb") == "nfs4"


def test_the_plan_prints_how_the_run_is_coordinated(world, monkeypatch):
    monkeypatch.setattr(planning, "evaluate", lambda *a, **k: facts_of())
    text = " ".join(invoke("--mode", "plan").output.split())
    assert "coordination active write date 2026-10-16 is never touched" in text
    assert "last writable date 2026-10-15); writes stop at 2026-10-16T23:00:00+00:00" in text
    assert "beside root" in text and ".staging (staging)" in text


def test_a_compression_process_is_refused_and_housekeeping_only_warned(world):
    world.stack.add(probe("compress1", "compression", 6010, "6000"), listed_only=True)
    world.stack.refresh_discovery()
    refused(world, "compress1 \\(compression\\) works on HDB partitions in place")
    world.stack.procs.pop(-6010)
    world.stack.add(probe("hk1", "housekeeping", 6011, "6000"), listed_only=True)
    world.stack.refresh_discovery()
    assert any(
        "hk1 (housekeeping)" in w for w in plan_with(world, facts_of())["coordination"]["warnings"]
    )


def test_a_segmented_hdb_is_refused(world):
    (world.hdb / "par.txt").write_text("/elsewhere\n")
    refused(world, "is segmented \\(par.txt\\)")


def test_a_writer_that_cannot_be_asked_is_a_blocker(world, monkeypatch):
    original = world.stack.call

    def call(endpoint, op, request):
        if op == "writer_state" and endpoint.procname == "wdb1":
            from uqs.attach.remote import IpcError

            raise IpcError(endpoint, op, "cannot connect: Connection refused")
        return original(endpoint, op, request)

    monkeypatch.setattr(world.stack, "call", call)
    refused(world, "wdb1 does not answer writer_state")


def test_every_blocker_is_reported_together(world):
    message = refused(
        world,
        "cannot be coordinated",
        wdb1={
            "partition": "2026.09.01",
            "now": "2026.10.16D23:50:00.000000000",
            "reloadcomplete": False,
        },
        rdb1={"partitions": []},
    )
    for fragment in (
        "is not completed history",
        "minutes away",
        "reload in progress",
        "rdb1 does not report which date",
    ):
        assert fragment in message
    assert message.count("\n  - ") >= 4


# ------------------------------------------------------ writer_state, on a real q process


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    # a killed PeachQ leaves /tmp/kx.<port>, beside which none listens again
    return _free_port() if Path(f"/tmp/kx.{port}").exists() else port


def _fake_writer(tmp_path, body: str, procname: str):
    """A real q process that answers `writer_state`; `body` is the q that makes it a wdb or rdb."""
    if q_interpreter(os.environ) is None:
        pytest.skip("no q interpreter")
    hdb = tmp_path / f"{procname}-hdb"
    hdb.mkdir()
    port = _free_port()
    script = tmp_path / f"{procname}.q"
    script.write_text(body.replace("HDB", str(hdb)).replace("TMP", str(tmp_path)))
    proc = subprocess.Popen(
        [str(q_interpreter(os.environ)), str(script), "-p", str(port), "-q"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    ipc = KolaIpc("u", "p", timeout_ms=5000)
    endpoint = Endpoint(procname, "127.0.0.1", port)
    for _ in range(100):
        try:
            ipc.call(endpoint, "writer_state", {})
            break
        except Exception:  # noqa: BLE001 - still starting
            time.sleep(0.1)
    else:
        proc.terminate()
        raise AssertionError(
            f"the fake {procname} did not come up: " + (proc.stdout.read() if proc.stdout else "")
        )
    return proc, type("W", (), {"hdb": hdb, "ipc": ipc, "endpoint": endpoint})


@pytest.fixture
def fake_wdb(tmp_path):
    """A wdb as far as `writer_state` can tell, past an end of day it never restarted for:
    .eodtime.d is the startup date (16 Oct), the maintained partition has advanced (17 Oct),
    and so has the roll - though TorQ's stored .eodtime.nextroll has not."""
    proc, writer = _fake_writer(
        tmp_path,
        ".proc.procname:`wdb1; .proc.proctype:`wdb;\n"
        '.wdb.hdbdir:hsym `$"HDB"; .wdb.savedir:hsym `$"TMP/save";\n'
        ".wdb.mode:`saveandsort;\n"
        ".wdb.writedownmode:`default; .wdb.getpartition:{2026.10.17}; .wdb.permitreload:1b;\n"
        ".wdb.reloadcomplete:1b; .eodtime.d:2026.10.16;\n"
        # TorQ's stored roll is the one after the wdb started, never advanced (#3315); the
        # live one is getroll of the clock
        ".eodtime.nextroll:2026.10.17D00:00:00.000000000;\n"
        ".eodtime.getroll:{[p] 2026.10.18D00:00:00.000000000};\n",
        "wdb1",
    )
    yield writer
    proc.terminate()
    proc.wait(timeout=10)


def _fake_rdb(tmp_path, partitions: str):
    return _fake_writer(
        tmp_path,
        ".proc.procname:`rdb1; .proc.proctype:`rdb;\n"
        '.rdb.hdbdir:hsym `$"HDB"; .rdb.savetables:0b; .rdb.reloadenabled:1b;\n'
        f"{partitions}\n"
        ".eodtime.d:2026.10.16; .eodtime.getroll:{[p] 2026.10.18D00:00:00.000000000};\n",
        "rdb1",
    )


def test_writer_state_reports_what_the_wdb_will_write_and_when(fake_wdb):
    state = fake_wdb.ipc.call(fake_wdb.endpoint, "writer_state", {})
    assert state["proctype"] == "wdb" and state["procname"] == "wdb1"
    assert state["partition"] == "2026.10.17", "the maintained partition, not .eodtime.d"
    assert "eod_date" not in state, ".eodtime.d is not evidence of the active date (#1914)"
    assert state["next_roll"].startswith("2026.10.18D00:00:00"), "the live roll, not the stored one"
    assert state["hdbdir"] == f":{fake_wdb.hdb}" and state["reloadcomplete"] is True
    assert state["now"], "the wdb's own clock is part of the answer"


@pytest.mark.parametrize(
    "q, expected",
    [
        (
            ".rdb.rdbpartition:enlist 2026.10.17; .rdb.getpartition:{.rdb.rdbpartition};",
            ["2026.10.17"],
        ),
        (
            ".rdb.rdbpartition:2026.10.17 2026.10.18; .rdb.getpartition:{.rdb.rdbpartition};",
            ["2026.10.17", "2026.10.18"],
        ),
        (".rdb.getpartition:{2026.10.18};", ["2026.10.18"]),
        (".rdb.getpartition:{0#0Nd};", []),
        (".rdb.getpartition:{enlist 0Nd};", [""]),
        (".rdb.getpartition:{'`boom};", []),
        ("", []),
    ],
)
def test_writer_state_reports_the_rdbs_outstanding_partitions(tmp_path, q, expected):
    """An end of day not yet reloaded leaves its date in the list beside the new one."""
    proc, rdb = _fake_rdb(tmp_path, q)
    try:
        state = rdb.ipc.call(rdb.endpoint, "writer_state", {})
    finally:
        proc.terminate()
        proc.wait(timeout=10)
    assert state["proctype"] == "rdb" and state["partitions"] == expected
    assert "eod_date" not in state and "partition" not in state


def test_writer_state_is_one_lambda_that_changes_nothing():
    text = source("writer_state")
    assert text.startswith("{[req]")
    assert " set " not in text and "insert" not in text and "upsert" not in text


# ---------------------------------------------- the property the symbol side rests on

_WRITER = """
id:first "J"$.z.x 0; n:"J"$.z.x 1;
i:0; acc:([] s:`symbol$(); ix:`long$());
/ the same names in every process: they race to be the first to add each
do[n; i+:1; t:([] s:`$"p",/:(string i),/:"_",/:string til 15);
  e:.Q.en[`:HDB;t]; acc,:([] s:t`s; ix:"j"$e`s)];
(hsym `$"acc",string id) set acc; exit 0
"""

_CHECK = """
final:get `:HDB/sym;
bad:{[i] a:get hsym `$"acc",string i; exec sum not final[ix]=s from a} each 1+til PROCS;
-1 .j.j `size`distinct`bad!(count final;count distinct final;bad); exit 0
"""


def test_separate_processes_enumerating_one_sym_file_never_duplicate_or_misindex(tmp_path):
    """The mechanism for symbols is not ours: every native writer and uqf's own HDB writer
    call .Q.en, and kdb+ extends the sym file atomically between processes. This is the test
    that fails - on any platform CI runs - if a build stops doing that, in which case an
    attached backfill is unsafe beside the native writers and part 2's premise is gone."""
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter")
    if q_impl() == PEACHQ:
        pytest.skip(
            "the writers of a native stack are kdb+ processes; PeachQ's enumeration is its own"
        )
    procs, iterations = 6, 200
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    (tmp_path / "seed.q").write_text(f".Q.en[`:{hdb.name};([] s:`seed`seed2)]; exit 0\n")
    (tmp_path / "writer.q").write_text(_WRITER.replace("HDB", hdb.name))
    (tmp_path / "check.q").write_text(_CHECK.replace("HDB", hdb.name).replace("PROCS", str(procs)))
    run = [str(q)]
    seed = subprocess.run(
        [*run, "seed.q", "-q"],
        cwd=tmp_path,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    assert seed.returncode == 0, seed.stdout + seed.stderr
    writers = [
        subprocess.Popen(
            [*run, "writer.q", str(i), str(iterations), "-q"],
            cwd=tmp_path,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        for i in range(1, procs + 1)
    ]
    outputs = [w.communicate(timeout=120)[0] for w in writers]
    assert [w.returncode for w in writers] == [0] * procs, outputs
    check = subprocess.run(
        [*run, "check.q", "-q"],
        cwd=tmp_path,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    result = json.loads(check.stdout.strip().splitlines()[-1])
    assert result["size"] == result["distinct"] == 2 + iterations * 15, result
    assert result["bad"] == [0] * procs, "every index a writer was given names its symbol"


# --- the stack's own calendar (#2193) ---------------------------------------------------------
# A wdb rolling at 17:00 UTC with the partition named for the next day (rolltimeoffset -07:00):
# at 19:00 UTC on 2026-11-05 it is filling 2026.11.06, which began at 17:00 UTC.

ROLL_17 = {
    "procname": "wdb1",
    "proctype": "wdb",
    "partition": "2026.11.06",
    "now": "2026.11.05D19:00:00.000000000",
    "next_roll": "2026.11.06D17:00:00.000000000",
    "reloadcomplete": True,
    "rolltimeoffset": str(-7 * 3600 * 10**9),
    "rolltz_adj": "0",
    "datatz_adj": "0",
    "native_day": "2026.11.06",
}


def _fence_codes(state, days):
    found: list = []
    backfill_fence.fence(state, days, timedelta(hours=1), found)
    return [f.code for f in found]


def test_a_window_inside_the_active_native_day_is_fenced_though_its_utc_date_is_earlier():
    # the issue's reproduction: UTC 2026-11-05 is "yesterday" but 17:00-24:00 of it is the
    # partition the wdb is writing now
    assert "active-date" in _fence_codes(ROLL_17, [date(2026, 11, 5)])


@pytest.mark.parametrize("now", ["0W", "not-a-time", "0Np"])
def test_a_clock_that_is_not_a_moment_is_an_unknown_clock(now):
    """#3177: a malformed reading (`0W`, the string of an infinite `0Wp`) raised a
    usage error about typing a bound, though nobody typed it."""
    found: list = []
    backfill_fence.fence(ROLL_17 | {"now": now}, [date(2026, 11, 4)], timedelta(hours=1), found)
    assert [f.code for f in found] == ["clock-unknown"]


def test_an_unreadable_calendar_is_said_as_that_not_as_another_zone():
    """#3177: it was reported as a data zone other than UTC."""
    found: list = []
    state = ROLL_17 | {"rolltimeoffset": "0D17:00"}
    backfill_fence.fence(state, [date(2026, 11, 4)], timedelta(hours=1), found)
    (calendar,) = [f for f in found if f.code == "native-calendar"]
    assert "reports a calendar that cannot be read" in calendar.message
    assert "data zone other than UTC" not in calendar.message


def test_a_window_wholly_before_the_active_native_day_is_admitted():
    assert _fence_codes(ROLL_17, [date(2026, 11, 4)]) == []


def test_without_a_calendar_the_utc_date_is_still_the_fence():
    utc = {k: v for k, v in ROLL_17.items() if k not in ("rolltimeoffset", "native_day")}
    utc |= {"partition": "2026.11.05", "next_roll": "2026.11.06D00:00:00.000000000"}
    assert _fence_codes(utc, [date(2026, 11, 4)]) == []
    assert "active-date" in _fence_codes(utc, [date(2026, 11, 5)])


def test_a_data_timezone_the_backfill_does_not_stamp_is_refused_by_name():
    zoned = {**ROLL_17, "datatz_adj": str(5 * 3600 * 10**9)}
    assert "native-calendar" in _fence_codes(zoned, [date(2026, 11, 4)])


def test_the_runner_is_given_the_calendar_in_a_form_that_is_not_a_flag():
    from uqs.attach import writer_calendar

    cal = writer_calendar.of(ROLL_17)
    assert cal is not None
    assert cal.runner_text == "off=-25200000000000,adj=0"
    bare = writer_calendar.of({"proctype": "wdb"})
    assert bare is not None
    assert bare.runner_text == ""


# --- the exact window, not the UTC date (#2974) -----------------------------------------------
# A stack rolling at 17:00 America/Toronto (22:00 UTC in November): at noon UTC on 2026-11-26
# both writers are filling 2026.11.26, which began at 2026-11-25T22:00Z. [00:00, 22:00) of UTC
# 2026-11-25 is completed history; one microsecond more reaches the partition being written.

TORONTO = {
    "now": "2026.11.26D12:00:00.000000000",
    "next_roll": "2026.11.26D22:00:00.000000000",
    "rolltimeoffset": str(-7 * 3600 * 10**9),
    "rolltz_adj": str(-5 * 3600 * 10**9),
    "datatz_adj": "0",
    "native_day": "2026.11.26",
}
NOV_25 = "2026.11.25D00:00:00.000000000"
AT_ROLL = "2026.11.25D22:00:00.000000000"
PAST_ROLL = "2026.11.25D22:00:00.000001000"
ATTACHMENT = COMMON[COMMON.index("--attachment") + 1]


def _toronto(world, *, rdb_partitions=("2026.11.26",), **over):
    world.stack.state_over["wdb1"] = TORONTO | {"partition": "2026.11.26"} | over
    world.stack.state_over["rdb1"] = TORONTO | {"partitions": list(rdb_partitions)} | over


def _window(range_to, *, range_from=NOV_25, decision="fetch", dates=("2026.11.25",)):
    return facts_of(
        windows=[{"range_from": range_from, "range_to": range_to, "decision": decision}],
        dates=list(dates),
    )


def test_a_range_ending_exactly_where_the_active_native_partition_starts_is_admitted(world):
    _toronto(world)
    co = plan_with(world, _window(AT_ROLL))["coordination"]
    assert co["active_date"] == "2026-11-26"
    assert co["last_writable_date"] == "2026-11-25"


def test_a_range_one_microsecond_into_the_active_partition_is_refused_by_both_writers(world):
    _toronto(world)
    with pytest.raises(UqsError) as info:
        plan_with(world, _window(PAST_ROLL))
    text = str(info.value)
    assert "2026-11-25 is not completed history: wdb1's current write partition is 2026-11-26" in (
        text
    )
    assert "rdb1's outstanding partitions are 2026-11-26" in text
    assert "a range ending at or before 2026-11-25T22:00:00+00:00 where 2026-11-26 begins" in text


def test_a_whole_utc_date_crossing_the_roll_is_still_refused(world):
    # --date 2026-11-25 is the half-open day [00:00, next 00:00), which reaches 22:00 onwards
    _toronto(world)
    with pytest.raises(UqsError, match="2026-11-25 is not completed history"):
        plan_with(world, _window("2026.11.26D00:00:00.000000000"))


def test_an_rdb_still_holding_the_earlier_partition_refuses_the_exact_window(world):
    # the rdb's earliest outstanding partition is 2026.11.25 (awaiting reload), which began at
    # 2026-11-24T22:00Z: the window that clears the wdb is inside it
    _toronto(world, rdb_partitions=("2026.11.25", "2026.11.26"))
    with pytest.raises(UqsError) as info:
        plan_with(world, _window(AT_ROLL))
    text = str(info.value)
    assert "rdb1's outstanding partitions are 2026-11-25, 2026-11-26" in text
    assert "wdb1's current write partition" not in text


@pytest.mark.parametrize(
    "facts",
    [
        # every window is already covered: no fetch window accounts for 2026-11-25
        _window(AT_ROLL, decision="covered"),
        # a window that never reaches the date the plan says it writes
        _window("2026.11.24D12:00:00.000000000", range_from="2026.11.24D00:00:00.000000000"),
    ],
    ids=["no-fetch-window", "date-no-window-reaches"],
)
def test_windows_that_do_not_account_for_the_dates_fall_back_to_the_whole_date(world, facts):
    _toronto(world)
    with pytest.raises(UqsError, match="2026-11-25 is not completed history"):
        plan_with(world, facts)


def test_without_spans_the_fence_is_the_whole_date():
    state = TORONTO | {"procname": "wdb1", "proctype": "wdb", "partition": "2026.11.26"}
    whole = _fence_codes(state, [date(2026, 11, 25)])
    assert "active-date" in whole
    found: list = []
    spans = [(datetime(2026, 11, 25, tzinfo=UTC), datetime(2026, 11, 25, 22, tzinfo=UTC))]
    backfill_fence.fence(state, [date(2026, 11, 25)], timedelta(hours=1), found, spans)
    assert [f.code for f in found] == []
    reversed_spans = [(b, a) for a, b in spans]
    backfill_fence.fence(state, [date(2026, 11, 25)], timedelta(hours=1), found, reversed_spans)
    assert [f.code for f in found] == ["active-date"]


def test_skip_eod_fence_does_not_waive_the_active_partition(world):
    # inside the end-of-day guard, so the waiver has something to lift; the active date stays
    _toronto(world, now="2026.11.26D21:30:00.000000000")
    world.monkeypatch.setattr(planning, "evaluate", lambda *a, **k: _window(PAST_ROLL))
    waived = {"eod-fence": "test"}
    with pytest.raises(coordination.CoordinationRefused) as info:
        planning.plan_attached(
            world.paths,
            ATTACHMENT,
            WORKER,
            "v1",
            datetime(2026, 11, 25, tzinfo=UTC),
            datetime(2026, 11, 25, 22, 0, 0, 1, tzinfo=UTC),
            ipc=world.stack,
            on_conflict="replace",
            waived=waived,
        )
    assert [f.code for f in info.value.findings] == ["active-date", "active-date"]
    assert {f.code for f in info.value.accepted} == {"eod-fence"}
    world.monkeypatch.setattr(planning, "evaluate", lambda *a, **k: _window(AT_ROLL))
    plan = planning.plan_attached(
        world.paths,
        ATTACHMENT,
        WORKER,
        "v1",
        datetime(2026, 11, 25, tzinfo=UTC),
        datetime(2026, 11, 25, 22, tzinfo=UTC),
        ipc=world.stack,
        on_conflict="replace",
        waived=waived,
    )
    assert plan["coordination"]["eod_fence_bypassed"] is True


# --- the roll zone, not today's offset (#3249) -------------------------------------------------
# A wdb rolling at 17:00 America/New_York. US daylight saving began 2026-03-08 at 02:00 local:
# the roll on the 7th was 22:00Z (EST), the next on the 8th is 21:00Z (EDT) - 23 hours apart.

NEW_YORK_DST = {
    "procname": "wdb1",
    "proctype": "wdb",
    "partition": "2026.03.08",
    "native_day": "2026.03.08",
    "now": "2026.03.07D22:30:00.000000000",
    "next_roll": "2026.03.08D21:00:00.000000000",
    "reloadcomplete": True,
    "rolltimeoffset": str(-7 * 3600 * 10**9),
    "rolltz_adj": str(-4 * 3600 * 10**9),
    "datatz_adj": "0",
    "rolltimezone": "America/New_York",
}


def test_the_last_end_of_day_is_one_native_day_back_not_24_hours_on_a_dst_day():
    """ATTACH-11: 30 minutes after the 7th's roll, the fence took the previous roll for
    21:00Z on the 7th - 24 hours before the next - and admitted the run."""
    found: list = []
    backfill_fence.fence(NEW_YORK_DST, [], timedelta(hours=1), found)
    (after,) = [f for f in found if f.code == "eod-fence"]
    assert after.facts["window"] == "after-roll"
    assert after.facts["minutes_since_roll"] == "30"


@pytest.mark.parametrize(
    ("rolled", "next_roll"),
    [
        # TorQ rolls with the offset in force at the PREVIOUS roll (eodtime.q's adjtime reads .z.p):
        # spring, it rolled at 22:00Z (EST) and reported the next at 21:00Z (EDT)
        ("2026.03.08D22:00:00.000000000", "2026.03.09D21:00:00.000000000"),
        # autumn, it rolled at 21:00Z (EDT) and reported the next at 21:00Z (EST, 16:00 local)
        ("2026.10.31D21:00:00.000000000", "2026.11.01D21:00:00.000000000"),
    ],
)
def test_the_after_roll_fence_holds_ten_minutes_after_a_dst_roll_as_torq_makes_it(
    rolled, next_roll
):
    """#3342 TIME3-2: the fence took the previous roll for one wall-clock day before the next,
    an hour before TorQ's actual roll on both transition days, said 70 minutes had passed
    when 10 had, and admitted a backfill into the stack's sort, merge and reload."""
    now = rolled.replace("D22:00", "D22:10").replace("D21:00", "D21:10")
    state = NEW_YORK_DST | {"now": now, "next_roll": next_roll}
    found: list = []
    backfill_fence.fence(state, [], timedelta(hours=1), found)
    after = [f for f in found if f.code == "eod-fence" and f.facts["window"] == "after-roll"]
    assert after, [f.facts for f in found]
    assert int(after[0].facts["minutes_since_roll"]) <= 10


def test_the_runner_is_told_the_roll_zone_so_each_date_gets_its_own_offset():
    """TIME-2: the adjustment writer_state reports is today's; the runner was given only it, and
    applied it to every date it wrote."""
    from uqs.attach import writer_calendar

    cal = writer_calendar.of(NEW_YORK_DST)
    assert cal is not None
    assert cal.runner_text == "off=-25200000000000,adj=-14400000000000,zone=America/New_York"
    july, january = (
        datetime(2026, 7, 15, 21, 30, tzinfo=UTC),
        datetime(2026, 1, 15, 22, 30, tzinfo=UTC),
    )
    assert (cal.day_of(july), cal.day_of(january)) == (date(2026, 7, 16), date(2026, 1, 16))
    assert writer_calendar.of_runner_text(cal.runner_text) == dataclasses.replace(cal, data_zone="")


def test_a_roll_zone_with_daylight_saving_is_a_calendar_even_at_zero_offset_today():
    from uqs.attach import writer_calendar

    london = {"rolltimeoffset": "0", "rolltz_adj": "0", "rolltimezone": "Europe/London"}
    cal = writer_calendar.of(london)
    assert cal is not None and not cal.is_utc
    assert cal.runner_text == "off=0,adj=0,zone=Europe/London"
    gmt = writer_calendar.of({**london, "rolltimezone": "GMT"})
    assert gmt is not None and gmt.runner_text == ""


def test_a_roll_zone_this_machine_cannot_read_is_an_unreadable_calendar():
    found: list = []
    state = NEW_YORK_DST | {"rolltimezone": "Nowhere/Atlantis"}
    backfill_fence.fence(state, [], timedelta(hours=1), found)
    (calendar,) = [f for f in found if f.code == "native-calendar"]
    assert "reports a calendar that cannot be read" in calendar.message
    assert "'Nowhere/Atlantis'" in calendar.message


def test_a_named_data_zone_is_refused_even_while_it_is_at_utc():
    """Europe/London stamps `time` at UTC in winter only: its 0 today says nothing of July."""
    state = ROLL_17 | {"datatimezone": "Europe/London"}
    assert "native-calendar" in _fence_codes(state, [date(2026, 11, 4)])


def test_a_calendar_west_of_utc_is_described_with_a_sign():
    """ATTACH-18: timedelta printed -4h as '-1 day, 20:00:00'."""
    from uqs.attach import writer_calendar

    cal = writer_calendar.of(NEW_YORK_DST)
    assert cal is not None
    text = cal.describe
    assert "rolltimeoffset -7:00:00" in text and "America/New_York -4:00:00 from UTC" in text
    assert "day" not in text


def test_the_plan_lists_the_partitions_the_stack_files_the_window_in(world):
    """ATTACH-1: [22:00Z on the 24th, 22:00Z on the 25th) is one Toronto native day, the 25th;
    the plan listed the UTC dates, the 24th and the 25th."""
    _toronto(world)
    facts = _window(AT_ROLL, range_from="2026.11.24D22:00:00.000000000",
                    dates=("2026.11.24", "2026.11.25"))  # fmt: skip
    listed = plan_with(world, facts)["native_partitions"]
    assert [p["date"] for p in listed] == ["2026-11-25"]


def test_a_backfill_is_refused_while_the_attachments_own_wdb_is_down(world):
    """ATTACH-19 (AD2-5 incomplete): a down wdb is in no writer list, so it was never asked and
    the backfill was admitted on another wdb writing the same HDB."""
    w1 = world.stack.named("wdb1")
    world.stack.add({**w1, "procname": "wdb2", "port": 6006, "owned": {}})
    world.stack.refresh_discovery()
    world.stack.down.add(w1["port"])
    with pytest.raises(UqsError) as info:
        plan_with(world, facts_of())
    assert "wdb1 does not answer" in str(info.value)
    assert "what it writes into the HDB, and when, cannot be established" in str(info.value)


def test_a_relative_hdbdir_is_the_writers_own_not_one_under_the_uqs_cwd(world):
    """ATTACH-2 (ATTACH-14 incomplete): TorQ's default `:hdb` is relative to the wdb's working
    directory, and pinning joins it there; admission read it against wherever uqs ran, called
    every default-layout stack ambiguous, and --repin pinned the same path again."""
    for name in ("wdb1", "rdb1"):
        world.stack.named(name).update(hdbdir=":hdb", cwd=str(world.tmp))
    world.stack.refresh_discovery()
    assert plan_with(world, facts_of())["writers"] == ["rdb1", "wdb1"]
