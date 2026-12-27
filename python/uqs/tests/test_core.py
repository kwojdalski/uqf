import csv
import io
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time
from dataclasses import replace
from pathlib import Path
from types import SimpleNamespace
from typing import Any, cast

import pytest
from which_support import fake_which

from uqs import paths as stack_paths
from uqs.cells import cell, values
from uqs.external import crypto
from uqs.external.crypto import CRYPTORUST_ROOT_ENV
from uqs.external.lifecycle import process_identity
from uqs.model import dependencies, pipeline_edges, plant_schema, profiles, schemas
from uqs.model.pipeline import (
    FROM_DECLARATION,
    PIPELINE_LIB_SCRIPT,
    STREAM_RUNNER_SCRIPT,
    PipelineKind,
)
from uqs.model.pipelines import PIPELINE_OFFSETS, PROCESS_CSV_FIELDS
from uqs.model.registry import PIPELINES
from uqs.paths import UqsError, UqsPaths, repo_root
from uqs.stack import (
    access_list,
    deployment,
    fence_load,
    hdb_types,
    listing,
    monitor_budget,
    process_unset,
    runtime,
)
from uqs.stack import clean as stack_clean
from uqs.stack import logs as stack_logs
from uqs.stack import multitail as stack_multitail
from uqs.stack import overrides as override_files
from uqs.stack import procs as stack_procs
from uqs.stack.generated import lock_path as real_lock_path
from uqs.stack.placeholders import resolve_process_config
from uqs.stack.prerequisites import check_data_dir_was_migrated
from uqs.stack.procs import VENDORED_STARTWITHALL_OVERLAY

#: Every pipeline by procname, for the tests that look one up.
BY_NAME = {p.procname: p for p in PIPELINES}


@pytest.fixture
def fake_paths(tmp_path: Path) -> UqsPaths:
    """A minimal stand-in for lib/torq + lib/torq-finance-starter-pack, so
    bootstrap()'s process.csv/env generation can be tested without touching
    the real vendored trees or needing envsubst on PATH.
    """
    torqhome = tmp_path / "lib" / "torq"
    torqapphome = tmp_path / "lib" / "torq-finance-starter-pack"
    (torqhome).mkdir(parents=True)
    (torqhome / "torq.q").touch()
    (torqapphome / "appconfig").mkdir(parents=True)
    (torqapphome / "database.q").write_text(
        "quote:([]time:`timestamp$(); sym:`g#`symbol$(); bid:`float$())\n"
    )
    (torqapphome / "appconfig" / "process.csv").write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        "localhost,{KDBBASEPORT},discovery,discovery1,,1,0,,,${KDBCODE}/processes/discovery.q,1,,q\n"
        "localhost,{KDBBASEPORT}+1,segmentedtickerplant,stp1,,1,0,,,"
        "${KDBCODE}/processes/segmentedtickerplant.q,1,"
        "-schemafile ${TORQAPPHOME}/database.q -tplogdir ${KDBTPLOG},q\n"
    )
    (torqapphome / "hdb").mkdir()
    (torqapphome / "dqe").mkdir()
    (torqapphome / "appconfig" / "passwords").mkdir()
    (torqapphome / "appconfig" / "passwords" / "accesslist.txt").write_text(
        "rdb:pass\nadmin:admin\n"
    )

    return UqsPaths(
        repo_root=tmp_path,
        torqhome=torqhome,
        torqapphome=torqapphome,
        torqdata=tmp_path / "output" / "uqs",
        scripts_dir=tmp_path / "scripts",
        orchestrator_dir=tmp_path / "python" / "uqs",
    )


#: The vendored rows the fake_paths fixture writes. Every other process is a
#: declared pipeline, so the full set is these plus PIPELINES - derived, so an
#: appended pipeline is not an edit to three hand-kept sets below.
_FIXTURE_VENDORED = {"discovery1", "stp1"}


def test_bootstrap_appends_fxfeed1_without_touching_vendored_csv(fake_paths: UqsPaths, monkeypatch):
    fake_which(monkeypatch, other="/usr/bin/true")

    env = runtime.bootstrap(fake_paths, base_port=7000)

    vendored = (fake_paths.torqapphome / "appconfig" / "process.csv").read_text()
    assert "fxfeed1" not in vendored

    generated = fake_paths.generated_procs.read_text()
    assert "discovery1" in generated
    assert f"localhost,{{KDBBASEPORT}}+{PIPELINE_OFFSETS['fxfeed1']},feed,fxfeed1" in generated

    assert env["KDBBASEPORT"] == "7000"
    assert env["TORQPROCESSES"] == str(fake_paths.generated_procs)
    assert env["SETENV"] == str(fake_paths.generated_setenv)
    assert fake_paths.generated_setenv.is_file()
    assert (fake_paths.torqdata / "hdb").is_dir()
    assert (fake_paths.torqdata / "logs").is_dir()


def test_bootstrap_writes_dqe_its_query_list(fake_paths: UqsPaths, monkeypatch):
    """The generated copy dqe1 is pointed at (stack/dqe.py), written beside
    process.csv and database.q on every bootstrap."""
    fake_which(monkeypatch, other="/usr/bin/true")
    runtime.bootstrap(fake_paths, base_port=7000)
    assert "meta_fx_orderbook_by_sym" in fake_paths.generated_dqe_config.read_text()


def test_setenv_sh_records_the_status_dir_the_workers_are_started_with(
    fake_paths: UqsPaths, monkeypatch, tmp_path
):
    """#2038: a worker writes its status where the starting shell's
    UQF_STATUS_DIR says, and setenv.sh records it - the default pinned too -
    for the frontend, which is started from another shell, to read."""
    monkeypatch.delenv("UQF_STATUS_DIR", raising=False)
    fake_paths.torqdata.mkdir(parents=True)
    runtime.write_setenv(fake_paths, 7000)
    default = fake_paths.torqdata / "status"
    assert f"export UQF_STATUS_DIR={shlex.quote(str(default))}" in (
        fake_paths.generated_setenv.read_text()
    )
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "elsewhere"))
    env = runtime.write_setenv(fake_paths, 7000)
    assert env["UQF_STATUS_DIR"] == str(tmp_path / "elsewhere")
    assert f"export UQF_STATUS_DIR={shlex.quote(str(tmp_path / 'elsewhere'))}" in (
        fake_paths.generated_setenv.read_text()
    )


def test_setenv_sh_gives_bash_exactly_the_values_uqs_computed(
    fake_paths: UqsPaths, monkeypatch, tmp_path
):
    """#2394: torq.sh sources setenv.sh, so a `$`, a backtick, a quote or a
    backslash in a value must reach its processes as written, and run nothing."""
    qcmd = '/x/`echo hi`$HOME"q\\'
    monkeypatch.setenv("QCMD", qcmd)
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "st$HOME 'a'"))
    fake_paths.torqdata.mkdir(parents=True)
    env = runtime.write_setenv(fake_paths, 7000)
    r = subprocess.run(
        ["bash", "-c", 'source "$0"; printf "%s\\n%s" "$QCMD" "$UQF_STATUS_DIR"',
         str(fake_paths.generated_setenv)],
        capture_output=True, text=True, check=True,
    )  # fmt: skip
    assert r.stderr == ""
    assert r.stdout == f"{env['QCMD']}\n{env['UQF_STATUS_DIR']}"
    assert env["UQF_STATUS_DIR"] == str(tmp_path / "st$HOME 'a'")


def test_bootstrap_is_idempotent(fake_paths: UqsPaths, monkeypatch):
    fake_which(monkeypatch, other="/usr/bin/true")

    runtime.bootstrap(fake_paths, base_port=7000)
    runtime.bootstrap(fake_paths, base_port=7000)  # must not raise (e.g. copytree onto itself)

    generated = fake_paths.generated_procs.read_text()
    assert generated.count("fxfeed1") == 1


def test_clean_removes_generated_data_dir(fake_paths: UqsPaths, monkeypatch):
    fake_which(monkeypatch, other="/usr/bin/true")

    runtime.bootstrap(fake_paths, base_port=7000)
    assert fake_paths.torqdata.exists()

    stack_clean.clean(fake_paths)
    assert not fake_paths.torqdata.exists()


def _tree(root: Path) -> None:
    """A data directory with the shapes `clean --match` has to tell apart."""
    (root / "logs").mkdir(parents=True, exist_ok=True)
    (root / "tplogs").mkdir(parents=True, exist_ok=True)
    (root / "hdb" / "2026.09.01").mkdir(parents=True, exist_ok=True)
    (root / "logs" / "out_rdb1.log").write_bytes(b"x" * 300)
    (root / "logs" / "out_stp1.log").write_bytes(b"x" * 500)
    (root / "tplogs" / "tp1.log").write_bytes(b"x" * 200)
    (root / "hdb" / "2026.09.01" / "trade").write_bytes(b"x" * 900)


def test_a_dry_run_removes_nothing(fake_paths: UqsPaths):
    """The whole point of the flag: it reports and does not act."""
    _tree(fake_paths.torqdata)
    before = sorted(p.name for p in fake_paths.torqdata.rglob("*"))

    targets = stack_clean.clean(fake_paths, dry_run=True)

    assert targets, "a dry run still reports what it would remove"
    assert sorted(p.name for p in fake_paths.torqdata.rglob("*")) == before


def test_a_dry_run_reports_what_the_real_run_removes(fake_paths: UqsPaths):
    """Listing and removal come from one walk, so they cannot disagree."""
    _tree(fake_paths.torqdata)
    planned = [entry for entry, _size in stack_clean.clean(fake_paths, r"^logs", dry_run=True)]
    removed = [entry for entry, _size in stack_clean.clean(fake_paths, r"^logs")]
    assert planned == removed


def test_a_matching_directory_goes_whole(fake_paths: UqsPaths):
    """`^logs$` means the logs, not a list of the files under them."""
    _tree(fake_paths.torqdata)
    targets = stack_clean.clean(fake_paths, r"^logs$")
    assert [e.name for e, _s in targets] == ["logs"]
    assert not (fake_paths.torqdata / "logs").exists()
    assert (fake_paths.torqdata / "tplogs" / "tp1.log").exists(), "only logs was asked for"


def test_a_non_matching_directory_is_descended(fake_paths: UqsPaths):
    """`out_rdb1` finds the file although its parent does not match."""
    _tree(fake_paths.torqdata)
    targets = stack_clean.clean(fake_paths, "out_rdb1")
    assert [e.name for e, _s in targets] == ["out_rdb1.log"]
    assert (fake_paths.torqdata / "logs" / "out_stp1.log").exists()
    assert (fake_paths.torqdata / "logs").exists(), "the directory itself was not asked for"


def test_sizes_are_the_bytes_under_each_entry(fake_paths: UqsPaths):
    _tree(fake_paths.torqdata)
    sizes = dict(
        (entry.name, size) for entry, size in stack_clean.clean_targets(fake_paths, r"^logs$")
    )
    assert sizes == {"logs": 800}, "300 + 500, the two files under logs/"


def test_a_match_selecting_nothing_removes_nothing(fake_paths: UqsPaths):
    _tree(fake_paths.torqdata)
    assert stack_clean.clean(fake_paths, "no_such_thing") == []
    assert (fake_paths.torqdata / "logs" / "out_rdb1.log").exists()


def test_an_invalid_regex_is_refused_before_anything_is_removed(fake_paths: UqsPaths):
    """A bad pattern must not fall back to removing everything."""
    _tree(fake_paths.torqdata)
    with pytest.raises(UqsError, match="not a valid regular expression"):
        stack_clean.clean(fake_paths, "[unclosed")
    assert (fake_paths.torqdata / "logs" / "out_rdb1.log").exists()


def test_no_match_still_removes_the_whole_directory(fake_paths: UqsPaths):
    """Unchanged behaviour: `uqs clean` with no flags is the old wipe."""
    _tree(fake_paths.torqdata)
    stack_clean.clean(fake_paths)
    assert not fake_paths.torqdata.exists()


def _stack_up(monkeypatch, **pids: list[int]) -> None:
    """alive.stoppable as it answers with these of this stack's processes up."""
    from uqs.stack import alive

    monkeypatch.setattr(alive, "stoppable", lambda *_a, **_k: (dict(pids), {}))


def test_a_clean_of_the_whole_hdb_says_it_was_on_purpose(fake_paths: UqsPaths, monkeypatch):
    """Its size record and the tickerplant's logs stayed, and hdb1 took the empty HDB for one whose
    volume is not mounted."""
    root = fake_paths.torqdata
    (root / "hdb" / "2026.11.10").mkdir(parents=True)
    (root / "hdb" / "2026.11.11").mkdir()
    (root / "hdb.write.size").write_text("4096\n")
    stack_clean.clean(fake_paths, "^hdb/2026.11.10$")
    assert not (root / "hdb.new").exists() and (root / "hdb.write.size").exists()
    stack_clean.clean(fake_paths, "^hdb$")
    assert (root / "hdb.new").exists() and not (root / "hdb.write.size").exists()


def test_clean_is_refused_while_the_stack_runs(fake_paths: UqsPaths, monkeypatch):
    """#2742: a running tickerplant is writing tplogs/ - removing it loses data."""
    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch, tp1=[4242], rdb1=[])
    refusal = r"the stack is running \(tp1\).*Stop it first \(`uqs stop`\)"
    with pytest.raises(UqsError, match=refusal):
        stack_clean.clean(fake_paths, r"^logs$")
    assert (fake_paths.torqdata / "logs" / "out_rdb1.log").exists()
    with pytest.raises(UqsError, match="the stack is running"):
        stack_clean.clean(fake_paths)
    assert (fake_paths.torqdata / "tplogs" / "tp1.log").exists()


def test_clean_is_refused_while_the_stack_runs_under_another_base_port(fake_paths, monkeypatch):
    """#3172: a stack started with `--base-port` writes this same data directory.
    `stoppable` asks under the default port only, so the start lines naming
    this tree's process file are what clean asks, whatever their -stackid."""
    from uqs.stack import alive

    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch)
    procfile = fake_paths.generated_procs
    monkeypatch.setattr(
        alive,
        "_command_lines",
        lambda timeout=None: [
            (4242, f"q torq.q -stackid 7000 -proctype segmentedtickerplant -procname stp1 "
                   f"-procfile {procfile}"),
            (4343, "q torq.q -stackid 7000 -proctype rdb -procname rdb1 -procfile /other/p.csv"),
        ],
    )  # fmt: skip
    with pytest.raises(UqsError, match=r"the stack is running \(stp1\)"):
        stack_clean.clean(fake_paths)
    assert (fake_paths.torqdata / "tplogs" / "tp1.log").exists()


def test_a_dry_run_still_lists_while_the_stack_runs(fake_paths: UqsPaths, monkeypatch):
    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch, tp1=[4242])
    assert [e.name for e, _s in stack_clean.clean(fake_paths, r"^logs$", dry_run=True)] == ["logs"]


def test_a_refusal_names_a_few_running_processes_and_counts_the_rest(fake_paths, monkeypatch):
    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch, **{f"p{i}": [i + 100] for i in range(7)})
    with pytest.raises(UqsError, match=r"\(p0, p1, p2, p3, p4 and 2 more\)"):
        stack_clean.clean(fake_paths)


def test_clean_is_refused_while_an_attached_backfill_runs(fake_paths, monkeypatch):
    """STACKA3-16 (#3346): an attached run keeps its ledger and checkpoint under
    status/attached/, and is no TorQ process: clean removed them under it."""
    from uqs.stack import backfill_status, runs

    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch)
    state = runs.status_dir(fake_paths) / "attached" / "demo_att-0123456789ab"
    state.mkdir(parents=True)
    owner = {"destination": "0123456789ab", "worker": "demo_backfill", "pid": 4242}
    monkeypatch.setattr(
        backfill_status, "active", lambda attachment: [{**owner, "unreadable": False}]
    )
    with pytest.raises(UqsError, match=r"an attached backfill is running \(demo_att-0123456789ab"):
        stack_clean.clean(fake_paths)
    assert state.is_dir()


def test_clean_is_refused_while_the_hdb_has_a_live_writer(fake_paths, monkeypatch):
    """STACKA3-16 (#3346): an offline compress, migrate, seed or sample holds the
    HDB's write lock or a claim, and is no TorQ process either."""
    from uqs.stack import hdb_compress_offline

    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch)
    held = lambda root: [f"{root}/lock (process 4242 on here)"]  # noqa: E731
    monkeypatch.setattr(hdb_compress_offline, "live_holders", held)
    with pytest.raises(UqsError, match="the HDB is held by a live writer"):
        stack_clean.clean(fake_paths)
    assert (fake_paths.torqdata / "hdb" / "2026.09.01" / "trade").exists()


def test_clean_is_refused_while_a_frontend_holds_its_history_open(fake_paths, monkeypatch):
    """RACES3-5 (#3346): SQLite writes on into a removed file, so a frontend
    lost every later row in silence. Once it lets go, clean removes it."""
    import os

    from uqs import state
    from uqs.activity_log import history_file, history_marker

    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch)
    fd = state.hold_open(history_marker(history_file(fake_paths.torqdata)))
    try:
        with pytest.raises(UqsError, match="a frontend has .*activity.sqlite3 open"):
            stack_clean.clean(fake_paths)
    finally:
        os.close(fd)
    stack_clean.clean(fake_paths)
    assert not fake_paths.torqdata.exists()


def test_clean_is_refused_while_a_lifecycle_command_holds_the_lock(fake_paths, monkeypatch):
    """#2742: a start under way holds the lifecycle lock; clean does not wait on it."""
    import threading

    from uqs.stack import generated

    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch)
    held, done = threading.Event(), threading.Event()

    def start() -> None:
        with generated.lifecycle_lock(fake_paths, wait=0):
            held.set()
            done.wait(10)

    holder = threading.Thread(target=start)
    holder.start()
    try:
        assert held.wait(10)
        with pytest.raises(generated.StackBusy, match="another start, stop or restart is running"):
            stack_clean.clean(fake_paths, r"^logs$")
    finally:
        done.set()
        holder.join()
    assert (fake_paths.torqdata / "logs" / "out_rdb1.log").exists()


def test_clean_holds_the_lifecycle_lock_through_the_whole_removal(fake_paths, monkeypatch):
    """#2982: the lock file sits beside the data directory, not in it.

    flock belongs to the inode: with the file inside, the removal unlinked it
    and a start arriving afterwards made a new one and got the lock at once.
    """
    import threading

    from uqs.stack import generated

    monkeypatch.setattr(generated, "lock_path", real_lock_path)  # conftest moves it
    assert fake_paths.torqdata not in generated.lock_path(fake_paths).parents
    _tree(fake_paths.torqdata)
    _stack_up(monkeypatch)
    answers: list[str] = []

    def second_start() -> None:
        try:
            with generated.lifecycle_lock(fake_paths, wait=0):
                answers.append("got it")
        except generated.StackBusy:
            answers.append("refused")

    real_rmtree = stack_clean.shutil.rmtree

    def rmtree_then_contend(path):
        real_rmtree(path)
        racer = threading.Thread(target=second_start)
        racer.start()
        racer.join()

    monkeypatch.setattr(stack_clean.shutil, "rmtree", rmtree_then_contend)
    stack_clean.clean(fake_paths)
    assert not fake_paths.torqdata.exists()
    assert set(answers) == {"refused"}, "a start after the removal must still wait for clean"
    assert stack_clean.clean_targets(fake_paths, "lock") == [], "nor can --match select it"


@pytest.mark.parametrize(
    ("match", "taken"),
    [
        ("logs", ["logs"]),  # #2742: not tplogs, although `logs` is in its name
        ("log", ["logs"]),
        (r"\.log$", ["out_rdb1.log", "out_stp1.log"]),
        ("tplogs", ["tplogs"]),
        ("^tplogs$", ["tplogs"]),
        ("tplogs/tp1", ["tp1.log"]),
        ("tp1", ["out_stp1.log"]),  # not tplogs/tp1.log: only a pattern naming tplogs is
    ],
)
def test_a_match_reaches_the_tickerplant_logs_only_by_naming_them(
    fake_paths: UqsPaths, match, taken
):
    _tree(fake_paths.torqdata)
    assert [e.name for e, _s in stack_clean.clean_targets(fake_paths, match)] == taken


def test_get_process_config_returns_vendored_row(fake_paths: UqsPaths):
    row = stack_procs.get_process_config(fake_paths, "discovery1", resolve=False)
    assert row["proctype"] == "discovery"
    assert row["port"] == "{KDBBASEPORT}"


def test_get_process_config_unknown_process_raises(fake_paths: UqsPaths):
    with pytest.raises(UqsError):
        stack_procs.get_process_config(fake_paths, "nope1")


def test_get_process_config_resolves_brace_arith_placeholder(fake_paths: UqsPaths):
    row = stack_procs.get_process_config(fake_paths, "fxfeed1", base_port=7000)
    assert row["port"] == str(7000 + PIPELINE_OFFSETS["fxfeed1"])


def test_get_process_config_resolves_dollar_brace_placeholder(fake_paths: UqsPaths):
    row = stack_procs.get_process_config(fake_paths, "discovery1")
    assert row["load"] == str(fake_paths.torqhome / "code" / "processes" / "discovery.q")


def test_get_process_config_resolve_false_leaves_placeholders_literal(
    fake_paths: UqsPaths,
):
    row = stack_procs.get_process_config(fake_paths, "discovery1", resolve=False)
    assert row["load"] == "${KDBCODE}/processes/discovery.q"
    assert row["port"] == "{KDBBASEPORT}"


def test_resolve_process_config_empties_an_unset_variable_as_envsubst_does():
    # The port cell is uqs.portexpr's and stays undetermined; `${VAR}` is
    # torq.sh's envsubst, which empties an unset variable (STACK-10, #3175).
    row = {"port": "{NOT_A_REAL_VAR}", "load": "${ALSO_NOT_REAL}/x.q"}
    resolved = resolve_process_config(row, {"KDBBASEPORT": "6010"})
    assert resolved["port"] == "{NOT_A_REAL_VAR}"
    assert resolved["load"] == "/x.q"


def test_set_process_config_unknown_field_raises(fake_paths: UqsPaths):
    with pytest.raises(UqsError):
        stack_procs.set_process_config(fake_paths, "discovery1", "not_a_field", "x")


def test_set_process_config_refuses_a_rename_onto_another_process(fake_paths: UqsPaths):
    """Process names are the stack's identity - discovery, ports, logs, pid
    files - so two rows may not share one (#2464)."""
    with pytest.raises(UqsError, match="stp1 is another process's name"):
        stack_procs.set_process_config(fake_paths, "discovery1", "procname", "stp1")
    names = stack_procs.list_process_names(fake_paths)
    assert names.count("stp1") == 1 and "discovery1" in names


def test_set_process_config_refuses_a_port_another_process_has(fake_paths: UqsPaths):
    """Two processes of one stack cannot bind one port, so a port another row
    already resolves to is refused, naming that row - as an expression or as
    the number it comes to (#2927)."""
    fxfeed = stack_procs.get_process_config(fake_paths, "fxfeed1", resolve=False)["port"]
    taken = stack_procs.get_process_config(fake_paths, "fxfeed1")["port"]
    for value in (fxfeed, taken):
        with pytest.raises(UqsError, match=r"discovery1\.port cannot be .*fxfeed1 already"):
            stack_procs.set_process_config(fake_paths, "discovery1", "port", value)
    assert not fake_paths.overrides_path.exists()
    # its own port is not another process's: setting it again is no clash
    stack_procs.set_process_config(fake_paths, "fxfeed1", "port", taken)


def test_a_port_on_another_host_is_not_taken(fake_paths: UqsPaths):
    """A port is one host's: a process moved to another host may reuse it (#2927)."""
    stack_procs.set_process_config(fake_paths, "discovery1", "host", "remote.example.com")
    taken = stack_procs.get_process_config(fake_paths, "fxfeed1")["port"]
    stack_procs.set_process_config(fake_paths, "discovery1", "port", taken)


def test_a_port_on_the_same_host_by_another_name_is_taken(fake_paths: UqsPaths):
    """STACK-19 (#3175): hosts were compared as text, so a process moved to
    127.0.0.1 could take a port a localhost process already listens on."""
    host = stack_procs.get_process_config(fake_paths, "fxfeed1")["host"]
    assert host == "localhost"
    stack_procs.set_process_config(fake_paths, "discovery1", "host", "127.0.0.1")
    taken = stack_procs.get_process_config(fake_paths, "fxfeed1")["port"]
    with pytest.raises(UqsError, match=r"discovery1\.port cannot be .*fxfeed1 already"):
        stack_procs.set_process_config(fake_paths, "discovery1", "port", taken)


def test_a_renamed_process_is_set_under_its_new_name(fake_paths: UqsPaths):
    """An override is keyed by the row's own procname, so one set through the
    new name must land there, or it is reported as set and never applied
    (#2464). The old name is still refused, as a process that is gone."""
    stack_procs.set_process_config(fake_paths, "discovery1", "procname", "discovery9")
    stack_procs.set_process_config(fake_paths, "discovery9", "g", "1")
    assert stack_procs.get_process_config(fake_paths, "discovery9", resolve=False)["g"] == "1"
    with pytest.raises(UqsError, match="no process 'discovery1'"):
        stack_procs.set_process_config(fake_paths, "discovery1", "g", "0")
    process_unset.unset_process_config(fake_paths, "discovery9", ["g"])
    assert stack_procs.get_process_config(fake_paths, "discovery9", resolve=False)["g"] == "0"


def test_two_config_sets_at_once_both_land(fake_paths: UqsPaths, monkeypatch):
    """Each set reads, changes and rewrites the file under one lock: two at
    once used to both read the old file, and the second write dropped the
    first's change (#3173)."""
    real = override_files.read_file

    def slow(path: Path) -> dict[str, dict[str, str]]:
        found = real(path)
        if path == fake_paths.overrides_path:
            time.sleep(0.2)  # the other set reads now, if nothing holds it off
        return found

    monkeypatch.setattr(override_files, "read_file", slow)
    sets = [
        threading.Thread(target=stack_procs.set_process_config, args=(fake_paths, p, "g", "1"))
        for p in ("discovery1", "stp1")
    ]
    for t in sets:
        t.start()
    for t in sets:
        t.join()
    monkeypatch.undo()
    assert override_files.read_file(fake_paths.overrides_path) == {
        "discovery1": {"g": "1"},
        "stp1": {"g": "1"},
    }


@pytest.mark.parametrize("name", ["segmentedtickerplant", "localhost", "host", "q"])
def test_a_name_torq_sh_cannot_tell_from_another_cell_is_refused(fake_paths: UqsPaths, name):
    """#3244 (STACKB-8): torq.sh finds a row with awk '/,NAME,/', so a process
    named after a proctype, host, flag or column matched several lines."""
    with pytest.raises(UqsError, match=rf"discovery1\.procname cannot be {name}: .*between commas"):
        stack_procs.set_process_config(fake_paths, "discovery1", "procname", name)
    assert not fake_paths.overrides_path.exists()


def test_a_port_placeholder_the_stack_cannot_resolve_is_refused(fake_paths: UqsPaths):
    """#3244 (ERRMSG-6): only its shape was checked, so an unset variable or a
    sum past 65535 was accepted and the process listened nowhere."""
    with pytest.raises(UqsError, match="its variable is not set to a whole number"):
        stack_procs.set_process_config(fake_paths, "discovery1", "port", "{NO_SUCH_PORT_VAR}+1")
    with pytest.raises(UqsError, match=r"that is \d+, not a port 1-65535"):
        stack_procs.set_process_config(fake_paths, "discovery1", "port", "{KDBBASEPORT}+70000")
    assert not fake_paths.overrides_path.exists()


def test_two_config_sets_of_one_port_cannot_both_pass(fake_paths: UqsPaths, monkeypatch):
    """#3244 (RACES-17): the port check ran before the lock, so two sets of one
    free port both passed it and both wrote."""
    real = stack_procs.effective_process_rows

    def slow(paths, **kw):
        rows = real(paths, **kw)
        time.sleep(0.2)  # the other set checks now, if nothing holds it off
        return rows

    monkeypatch.setattr(stack_procs, "effective_process_rows", slow)
    errors: list[Exception] = []

    def set_port(procname: str) -> None:
        try:
            stack_procs.set_process_config(fake_paths, procname, "port", "39999")
        except UqsError as e:
            errors.append(e)

    sets = [threading.Thread(target=set_port, args=(p,)) for p in ("discovery1", "stp1")]
    for t in sets:
        t.start()
    for t in sets:
        t.join()
    monkeypatch.undo()
    assert len(errors) == 1 and "already listens on" in str(errors[0])


def test_config_set_writes_through_a_shared_overrides_symlink(fake_paths: UqsPaths, tmp_path):
    """#3244 (STACK3-6): the rename replaced a process_overrides.csv a deploy
    shares through a symlink with this checkout's own file, lost at the next
    deploy. The lock follows the real file too."""
    shared = tmp_path / "shared" / "process_overrides.csv"
    shared.parent.mkdir()
    shared.write_text("procname,field,value\nstp1,g,1\n")
    link = fake_paths.overrides_path
    link.parent.mkdir(parents=True, exist_ok=True)
    link.symlink_to(shared)
    stack_procs.set_process_config(fake_paths, "discovery1", "g", "1")
    assert link.is_symlink()
    assert override_files.read_file(shared) == {"stp1": {"g": "1"}, "discovery1": {"g": "1"}}
    assert (shared.parent / ".process_overrides.lock").exists()


@pytest.mark.parametrize(
    ("text", "complaint"),
    [
        (
            "procname,field,value\nstp1,g\n",
            r"process_overrides\.csv:2: expected procname,field,value",
        ),
        ("name,field,value\n", r"process_overrides\.csv:1: the header must be"),
    ],
)
def test_a_malformed_overrides_file_is_refused_by_file_and_line(fake_paths, text, complaint):
    """#3244 (STACKB-13): a hand edit's short row crashed every command with a
    KeyError or a None value; a byte-order mark is read past."""
    path = fake_paths.overrides_path
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    with pytest.raises(UqsError, match=complaint):
        override_files.read_file(path)
    path.write_bytes(b"\xef\xbb\xbfprocname,field,value\nstp1,g,1\n")
    assert override_files.read_file(path) == {"stp1": {"g": "1"}}


def test_unset_names_a_field_a_bundle_sets_and_takes_a_field_twice(fake_paths: UqsPaths):
    """A field only a bundle sets is no host override, and the refusal says
    where it is set instead of `overrides: none`; a field named twice is
    removed once, not a KeyError (#3173)."""
    bundled = fake_paths.repo_root / override_files.BUNDLE_FILE
    bundled.parent.mkdir(parents=True, exist_ok=True)
    bundled.write_text("procname,field,value\nstp1,extras,-x 1\n")
    with pytest.raises(
        UqsError, match=r"overrides: none\. extras is set by an installed bundle .*bundle_overrides"
    ):
        process_unset.unset_process_config(fake_paths, "stp1", ["extras"])
    stack_procs.set_process_config(fake_paths, "discovery1", "g", "1")
    process_unset.unset_process_config(fake_paths, "discovery1", ["g", "g"])
    assert "g" not in override_files.read_file(fake_paths.overrides_path).get("discovery1", {})


def test_a_refused_override_names_its_fix_and_config_set_or_unset_clears_it(fake_paths):
    """rev r6f #1: refusing a padded row in every command blocked the `config set`/`unset`
    that would repair it; the refusal elsewhere names the file and the command."""
    fake_paths.overrides_path.parent.mkdir(parents=True, exist_ok=True)
    fake_paths.overrides_path.write_text("procname,field,value\ndiscovery1,g, 1 \n")
    with pytest.raises(
        UqsError, match=r"process_overrides\.csv: .*`uqs config unset discovery1 g`"
    ):
        stack_procs.list_process_names(fake_paths)
    process_unset.unset_process_config(fake_paths, "discovery1", ["g"])
    assert "discovery1" in stack_procs.list_process_names(fake_paths)
    fake_paths.overrides_path.write_text("procname,field,value\ndiscovery1,g, 1 \n")
    stack_procs.set_process_config(fake_paths, "discovery1", "g", "1")
    assert stack_procs.get_process_config(fake_paths, "discovery1", resolve=False)["g"] == "1"


def test_a_refused_bundle_override_names_the_bundle_file(fake_paths: UqsPaths):
    """rev r6f #2: a bundle's row was blamed on process_overrides.csv, even when absent."""
    bundled = fake_paths.repo_root / override_files.BUNDLE_FILE
    bundled.parent.mkdir(parents=True, exist_ok=True)
    bundled.write_text("procname,field,value\nstp1,extras, -x 1\n")
    with pytest.raises(UqsError, match=r"bundle_overrides\.csv: stp1\.extras .* config set stp1"):
        stack_procs.list_process_names(fake_paths)


def test_unset_of_a_process_that_is_not_there_says_so(fake_paths: UqsPaths):
    """A typo was answered "nosuch has no override of port", where `config set` and
    `config show` say there is no such process (#3396 CLIA3-10)."""
    with pytest.raises(UqsError, match="no process 'nosuch'"):
        process_unset.unset_process_config(fake_paths, "nosuch", ["port"], dry_run=True)
    with pytest.raises(UqsError, match="discovery1 has no override of port"):
        process_unset.unset_process_config(fake_paths, "discovery1", ["port"], dry_run=True)


def test_a_half_seeded_data_dir_is_seeded_again(fake_paths: UqsPaths):
    """The HDB and DQE samples are seeded each on its own: an HDB reset with
    the DQE still there used to fail on the DQE copy, every bootstrap (#3173)."""
    (fake_paths.torqapphome / "hdb" / "sym").write_text("sample")
    runtime._seed_data_dir(fake_paths)
    shutil.rmtree(fake_paths.hdb_dir)
    runtime._seed_data_dir(fake_paths)
    assert (fake_paths.hdb_dir / "sym").read_text() == "sample"
    assert (fake_paths.torqdata / "dqe").is_dir()


def test_a_data_dir_seeded_from_a_read_only_runtime_is_writable(fake_paths: UqsPaths):
    """An installed runtime's files are a-w; copytree kept the modes, so the live HDB's
    sym was 0444 and enumerating any new symbol failed with Permission denied."""
    sample = fake_paths.torqapphome / "hdb"
    (sample / "2020.01.01" / "trade").mkdir(parents=True)
    (sample / "2020.01.01" / "trade" / "sym").write_text("x")
    (sample / "sym").write_text("sample")
    for p in (*sample.rglob("*"), sample):
        p.chmod(p.stat().st_mode & ~0o222)
    # a seed cut short left a copy as read-only as the runtime it came from
    leftover = fake_paths.hdb_dir.with_name(f".{fake_paths.hdb_dir.name}.seeding")
    shutil.copytree(sample, leftover)
    try:
        runtime._seed_data_dir(fake_paths)
        assert not leftover.exists()
    finally:
        for p in (sample, *sample.rglob("*")):
            p.chmod(p.stat().st_mode | 0o200)
    for p in (fake_paths.hdb_dir, *fake_paths.hdb_dir.rglob("*")):
        assert p.stat().st_mode & 0o200, p


def test_set_process_config_persists_and_is_read_back(fake_paths: UqsPaths):
    stack_procs.set_process_config(fake_paths, "discovery1", "port", "9999")

    assert fake_paths.overrides_path.is_file()
    row = stack_procs.get_process_config(fake_paths, "discovery1")
    assert row["port"] == "9999"
    # vendored file itself is never touched
    vendored = (fake_paths.torqapphome / "appconfig" / "process.csv").read_text()
    assert "9999" not in vendored


@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("port", "99999"),
        ("port", "0"),
        ("port", "abc"),
        ("port", "{KDBBASEPORT}+x"),
        ("port", "08080"),  # UQSREST-14 (#3175): bash's octal, q's decimal
        ("port", "{KDBBASEPORT}+010"),
        ("T", "abc"),
        ("w", "-1"),
        ("g", "1.5"),
        ("localtime", "yes"),
        ("startwithall", "2"),
        ("startwithall", "yes"),
    ],
)
def test_set_process_config_refuses_a_value_its_field_cannot_hold(
    fake_paths: UqsPaths, field, value
):
    """A port above 65535, a non-numeric timeout and a startwithall other
    than 0/1 were saved and reached torq.sh's start line (#2465)."""
    with pytest.raises(UqsError, match=rf"discovery1\.{field} value {re.escape(repr(value))}"):
        stack_procs.set_process_config(fake_paths, "discovery1", field, value)
    assert not fake_paths.overrides_path.exists(), "nothing written"


@pytest.mark.parametrize(
    ("field", "value"),
    [("port", "6061"), ("port", "{KDBBASEPORT}"), ("port", "{KDBBASEPORT}-1"), ("T", "60"),
     ("T", ""), ("w", "4096"), ("g", "1"), ("localtime", "0"), ("startwithall", "1")],
)  # fmt: skip
def test_set_process_config_accepts_a_value_in_its_fields_domain(
    fake_paths: UqsPaths, field, value
):
    stack_procs.set_process_config(fake_paths, "discovery1", field, value)
    assert stack_procs.get_process_config(fake_paths, "discovery1", resolve=False)[field] == value


def test_a_hand_written_override_out_of_its_domain_is_refused_at_bootstrap(fake_paths: UqsPaths):
    """_checked_overrides holds a row written by hand to the same domain (#2465)."""
    fake_paths.overrides_path.parent.mkdir(parents=True, exist_ok=True)
    fake_paths.overrides_path.write_text("procname,field,value\ndiscovery1,port,99999\n")
    with pytest.raises(UqsError, match=r"discovery1\.port value '99999'"):
        stack_procs.effective_process_rows(fake_paths)


@pytest.mark.parametrize(
    ("row", "said"),
    [("discovery1,host, localhost ", "leading or trailing space"),
     ("discovery1,proctype,", "cannot be empty")],
)  # fmt: skip
def test_a_hand_written_override_config_set_refuses_is_refused_by_file(fake_paths, row, said):
    """hunt1220 configedit #10: a value `config set` refuses was read from the file in silence."""
    fake_paths.overrides_path.parent.mkdir(parents=True, exist_ok=True)
    fake_paths.overrides_path.write_text(f"procname,field,value\n{row}\n")
    with pytest.raises(UqsError, match=f"process_overrides.csv: discovery1.* {said}"):
        stack_procs.effective_process_rows(fake_paths)


@pytest.mark.parametrize("value", ["-pairs EURUSD,USDJPY", 'say "hi"', "a\nb", "a\rb"])
def test_set_process_config_refuses_what_torq_sh_would_split(fake_paths: UqsPaths, value):
    """torq.sh reads process.csv with awk -F, - a quoted comma still splits."""
    with pytest.raises(
        UqsError, match=r"discovery1\.extras value .* contains a comma, quote or newline"
    ):
        stack_procs.set_process_config(fake_paths, "discovery1", "extras", value)
    assert not fake_paths.overrides_path.exists(), "nothing written"


@pytest.mark.parametrize("field", ["qcmd", "extras", "load", "U", "proctype"])
@pytest.mark.parametrize(
    "value",
    [
        "touch /tmp/x; q",
        "q && id",
        "q | tee x",
        "q $(id)",
        "q `id`",
        "q > /tmp/x",
        "q < x",
        "(q)",
        "q \\x",
        "q 'x'",
        "q $HOME",
    ],
)
def test_set_process_config_refuses_what_torq_sh_would_eval(fake_paths: UqsPaths, field, value):
    """#1041: torq.sh composes qcmd, extras, load, ... into one line and runs
    `eval "nohup $sline ..."`, so a shell metacharacter in an override would
    run as the API's user on the next start."""
    with pytest.raises(UqsError, match=rf"discovery1\.{field} value .* shell"):
        stack_procs.set_process_config(fake_paths, "discovery1", field, value)
    assert not fake_paths.overrides_path.exists(), "nothing written"


#: Characters the #1041 blacklist let through and torq.sh's eval acts on (#1252).
SHELL_CHARS_1252 = "#*?[]~{}!"


@pytest.mark.parametrize("ch", SHELL_CHARS_1252)
def test_set_process_config_refuses_what_eval_would_comment_or_glob(fake_paths: UqsPaths, ch):
    """#1252: `-note #x` comments out -procfile, the log redirect and the `&`,
    so the process runs in the foreground and `uqs start` blocks; `-pairs *`
    becomes the working directory's filenames. Refused, naming the character."""
    value = f"-note a{ch}b"
    with pytest.raises(
        UqsError, match=rf"discovery1\.extras value .* shell metacharacters {re.escape(repr(ch))}"
    ):
        stack_procs.set_process_config(fake_paths, "discovery1", "extras", value)
    assert not fake_paths.overrides_path.exists(), "nothing written"


@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("extras", "-tables quote wide_orderbook"),
        ("extras", "-pairs EURUSD USDJPY"),
        ("extras", "-schemafile ${TORQDATA}/database.q -mine 1"),
        ("load", "${KDBCODE}/processes/x.q ${UQF_SCRIPTS}/a_b-c.q"),
        ("U", "${TORQDATA}/gateway_accesslist.txt"),
        ("qcmd", "/opt/kdbx/q"),
        ("port", "{KDBBASEPORT}+900"),  # an offset no fake row has (#2927)
        ("port", "9999"),
        ("extras", "-cpus 3:5"),
        ("startwithall", "0"),
        ("host", "localhost"),
        ("extras", "-user me@host -pct 50% -level=2"),
        ("extras", ""),
    ],
)
def test_set_process_config_still_accepts_every_plain_value(fake_paths: UqsPaths, field, value):
    """The whitelist must not refuse what this tree writes: the documented
    examples, the overlays' ${NAME} paths and the port column's {NAME}+N."""
    stack_procs.set_process_config(fake_paths, "discovery1", field, value)
    row = stack_procs.get_process_config(fake_paths, "discovery1", resolve=False)
    assert row[field] == value


def test_every_value_the_composed_process_csv_holds_would_be_accepted(fake_paths: UqsPaths):
    """Writing back any value the vendored rows and the pipelines already
    carry must not be refused - the whitelist is checked against all of them."""
    from uqs.stack.carriable import refuse_shell_unsafe

    rows = stack_procs._composed_rows(fake_paths) + stack_procs._pipeline_rows()
    for row in rows:
        for field, value in row.items():
            refuse_shell_unsafe(row["procname"], field, value or "")


def _torq_sh_eval(tmp_path: Path, extras: str) -> tuple[list[str] | None, str]:
    """torq.sh's start, reproduced with a printer for q (lib/torq/torq.sh's
    startline/start): `sline="$qcmd ... $extras -procfile $CSVPATH"` then
    `eval "nohup $sline </dev/null >log 2>&1 &"`. Returns the argv q would
    have got (None if the log was never written) and what reached stdout."""
    printer = tmp_path / "printq"
    printer.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
    printer.chmod(0o755)
    for name in ("a", "b", "c"):
        (tmp_path / name).write_text("")
    log = tmp_path / "torqfeed1.txt"
    script = (
        f'sline="{printer} -procname feed1 $EXTRAS -procfile process.csv"\n'
        f'eval "nohup $sline </dev/null >{log} 2>&1 &"\n'
        "wait\n"
    )
    done = subprocess.run(
        ["bash", "-c", script],
        cwd=tmp_path,
        env={**os.environ, "EXTRAS": extras, "HOME": str(tmp_path)},
        capture_output=True,
        text=True,
        timeout=30,
    )
    argv = log.read_text().splitlines() if log.exists() else None
    return argv, done.stdout


@pytest.mark.parametrize(
    "extras", ["-note #x", "-pairs *", "-pairs ?", "-pairs [ab]", "-dir ~", "-pairs {a..c}"]
)
def test_what_is_refused_would_have_broken_torq_sh_s_start_line(
    fake_paths: UqsPaths, tmp_path: Path, extras
):
    """Not a hypothetical: each refused value, through torq.sh's own eval, is
    not the words it was written as - and `#` loses -procfile, the redirect
    and the `&`, so q runs in the foreground with its output on the terminal."""
    meant = ["-procname", "feed1", *extras.split(), "-procfile", "process.csv"]
    argv, stdout = _torq_sh_eval(tmp_path, extras)
    assert argv != meant
    if "#" in extras:
        assert argv is None, "the log redirect was commented out"
        assert "-procfile" not in stdout
    with pytest.raises(UqsError, match="shell metacharacters"):
        stack_procs.set_process_config(fake_paths, "discovery1", "extras", extras)


def test_an_accepted_value_reaches_q_as_the_words_it_was_written_as(tmp_path: Path):
    """The control for the test above: a plain value survives the eval intact."""
    extras = "-tables quote wide_orderbook -user me@host -level=2 -pct 50%"
    argv, _ = _torq_sh_eval(tmp_path, extras)
    assert argv == ["-procname", "feed1", *extras.split(), "-procfile", "process.csv"]


def test_an_env_placeholder_is_still_accepted(fake_paths: UqsPaths):
    """`${NAME}` is torq.sh's own placeholder, expanded by envsubst before eval."""
    stack_procs.set_process_config(fake_paths, "discovery1", "load", "${KDBCODE}/processes/x.q")
    row = stack_procs.get_process_config(fake_paths, "discovery1", resolve=False)
    assert row["load"] == "${KDBCODE}/processes/x.q"


def test_bootstrap_refuses_an_override_on_disk_torq_sh_would_eval(
    fake_paths: UqsPaths, monkeypatch
):
    """Written by hand, or before the setter refused one: named at bootstrap,
    never handed to torq.sh's eval."""
    fake_which(monkeypatch, other="/usr/bin/true")
    fake_paths.overrides_path.parent.mkdir(parents=True)
    fake_paths.overrides_path.write_text("procname,field,value\nfxfeed1,qcmd,touch x; q\n")
    with pytest.raises(UqsError, match=r"fxfeed1\.qcmd value 'touch x; q' .* shell"):
        runtime.bootstrap(fake_paths)
    assert not fake_paths.generated_procs.exists()


def test_a_list_separated_by_spaces_is_still_accepted(fake_paths: UqsPaths):
    stack_procs.set_process_config(fake_paths, "discovery1", "extras", "-pairs EURUSD USDJPY")
    assert (
        stack_procs.get_process_config(fake_paths, "discovery1")["extras"] == "-pairs EURUSD USDJPY"
    )


def test_bootstrap_refuses_an_override_on_disk_torq_sh_would_split(
    fake_paths: UqsPaths, monkeypatch
):
    """Written before the setter refused one: named at bootstrap, not found as
    a start whose qcmd is the second half of extras."""
    fake_which(monkeypatch, other="/usr/bin/true")
    fake_paths.overrides_path.parent.mkdir(parents=True)
    fake_paths.overrides_path.write_text(
        'procname,field,value\nfxfeed1,extras,"-pairs EURUSD,USDJPY"\n'
    )
    with pytest.raises(UqsError, match=r"fxfeed1\.extras value '-pairs EURUSD,USDJPY'"):
        runtime.bootstrap(fake_paths)
    assert not fake_paths.generated_procs.exists(), "no process.csv torq.sh would misread"


def test_set_process_config_survives_bootstrap_and_flows_into_generated_csv(
    fake_paths: UqsPaths, monkeypatch
):
    import csv

    fake_which(monkeypatch, other="/usr/bin/true")

    base_rows = {r["procname"]: r for r in stack_procs.effective_process_rows(fake_paths)}
    assert base_rows["fxfeed1"]["startwithall"] == "1"  # unaffected by the override below

    stack_procs.set_process_config(fake_paths, "fxfeed1", "startwithall", "0")
    runtime.bootstrap(fake_paths, base_port=7000)

    with fake_paths.generated_procs.open(newline="") as f:
        generated_rows = {r["procname"]: r for r in csv.DictReader(f)}
    assert generated_rows["fxfeed1"]["startwithall"] == "0"


# --------------------------------------------- a site's own columns (#1191)


def _generated_csv(paths: UqsPaths) -> tuple[list[str], dict[str, dict[str, str]]]:
    """The generated process.csv's header, and its rows by procname."""
    with paths.generated_procs.open(newline="") as f:
        reader = csv.DictReader(f)
        rows = {r["procname"]: r for r in reader}
    return list(reader.fieldnames or ()), rows


def test_without_a_declared_site_column_the_header_is_torqs_own(fake_paths: UqsPaths, monkeypatch):
    fake_which(monkeypatch, other="/usr/bin/true")
    monkeypatch.delenv("UQS_PROCESS_FIELDS", raising=False)
    runtime.bootstrap(fake_paths)
    header, _ = _generated_csv(fake_paths)
    assert header == list(PROCESS_CSV_FIELDS)
    assert fake_paths.generated_procs.read_text().splitlines()[0] == (
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd"
    )


def test_a_declared_site_column_is_on_every_row_and_empty_unless_set(
    fake_paths: UqsPaths, monkeypatch
):
    """taskset_no, as a UAT launcher reads it: the values configured reach
    process.csv unchanged, every other row has the column empty - never a
    CPU nobody chose - and both survive the next regeneration."""
    fake_which(monkeypatch, other="/usr/bin/true")
    monkeypatch.setenv("UQS_PROCESS_FIELDS", "taskset_no")
    stack_procs.set_process_config(fake_paths, "fxfeed1", "taskset_no", "3")
    stack_procs.set_process_config(fake_paths, "stp1", "taskset_no", "3:5")
    for _ in range(2):  # every command regenerates it
        runtime.bootstrap(fake_paths)
        header, rows = _generated_csv(fake_paths)
        assert header == [*PROCESS_CSV_FIELDS, "taskset_no"]
        assert rows["fxfeed1"]["taskset_no"] == "3"
        assert rows["stp1"]["taskset_no"] == "3:5"
        assert {r["taskset_no"] for p, r in rows.items() if p not in ("fxfeed1", "stp1")} == {""}
    assert stack_procs.get_process_config(fake_paths, "stp1")["taskset_no"] == "3:5"
    assert {"field": "taskset_no"} in listing.list_items(fake_paths, "fields")


def test_an_undeclared_site_column_is_refused_naming_the_declaration(
    fake_paths: UqsPaths, monkeypatch
):
    """Set without UQS_PROCESS_FIELDS, or left in the overrides where it is no
    longer declared: refused by name, not a column invented or a csv
    writer's ValueError."""
    fake_which(monkeypatch, other="/usr/bin/true")
    monkeypatch.delenv("UQS_PROCESS_FIELDS", raising=False)
    with pytest.raises(UqsError, match="unknown process.csv field: 'taskset_no' .*PROCESS_FIELDS"):
        stack_procs.set_process_config(fake_paths, "fxfeed1", "taskset_no", "3")
    fake_paths.overrides_path.parent.mkdir(parents=True, exist_ok=True)
    fake_paths.overrides_path.write_text("procname,field,value\nfxfeed1,taskset_no,3\n")
    with pytest.raises(UqsError, match=r"sets fxfeed1\.taskset_no: .*UQS_PROCESS_FIELDS"):
        runtime.bootstrap(fake_paths)
    assert not fake_paths.generated_procs.exists()


@pytest.mark.parametrize(
    ("value", "message"),
    [("extras", "already one of process.csv's own columns"), ("task set", "'set'"), ("a=b", "")],
)
def test_a_site_column_is_a_new_plain_name(value, message, fake_paths: UqsPaths, monkeypatch):
    fake_which(monkeypatch, other="/usr/bin/true")
    monkeypatch.setenv("UQS_PROCESS_FIELDS", value)
    if value == "task set":  # two names, both plain: declared, not refused
        runtime.bootstrap(fake_paths)
        assert _generated_csv(fake_paths)[0][-2:] == ["task", "set"]
        return
    with pytest.raises(UqsError, match=f"UQS_PROCESS_FIELDS: .*{message}"):
        runtime.bootstrap(fake_paths)


def test_a_site_launcher_finds_its_column_in_the_generated_process_csv(
    fake_paths: UqsPaths, monkeypatch, tmp_path: Path
):
    """A launcher that looks taskset_no up the way the UAT torq.sh does - by
    header, as the vendored getfield does. With no such column that lookup is
    `print $}`, an awk syntax error for every process; declared, a configured
    row prints its CPUs and an unconfigured one prints nothing, with no error
    either way. Run directly: `start --dry-run` no longer runs the launcher,
    which needs process.csv written first (stack/start_lines.py, #1880)."""
    fake_which(monkeypatch, other="/usr/bin/true")
    launcher = tmp_path / "site" / "torq.sh"
    launcher.parent.mkdir()
    launcher.write_text(
        "#!/bin/sh\n"
        "getfield() {\n"
        "  fieldno=$(awk -F, '{if(NR==1) for(i=1;i<=NF;i++){if($i==\"'$2'\") print i}}'"
        ' "$TORQPROCESSES")\n'
        "  awk -F, '{if(NR == '$1') print $'$fieldno'}' \"$TORQPROCESSES\"\n"
        "}\n"
        "procno=$(awk '/,'$2',/{print NR}' \"$TORQPROCESSES\")\n"
        'echo "$2 taskset_no=[$(getfield $procno taskset_no)]"\n'
    )
    launcher.chmod(0o755)
    monkeypatch.setenv("UQS_TORQ_LAUNCHER", str(launcher))
    monkeypatch.setenv("UQS_PROCESS_FIELDS", "taskset_no")
    stack_procs.set_process_config(fake_paths, "stp1", "taskset_no", "3:5")
    printed = runtime.run_torq_sh(fake_paths, ["print", "stp1"], capture=True)
    assert (printed.stdout.strip(), printed.stderr) == ("stp1 taskset_no=[3:5]", "")
    printed = runtime.run_torq_sh(fake_paths, ["print", "discovery1"], capture=True)
    assert (printed.stdout.strip(), printed.stderr) == ("discovery1 taskset_no=[]", "")


def test_bootstrap_generates_schema_with_the_fx_orderbook_table(fake_paths: UqsPaths, monkeypatch):
    fake_which(monkeypatch, other="/usr/bin/true")

    runtime.bootstrap(fake_paths, base_port=7000)

    vendored = (fake_paths.torqapphome / "database.q").read_text()
    assert "fx_orderbook:" not in vendored  # vendored file itself is never touched

    generated = fake_paths.generated_schema.read_text()
    assert "quote:" in generated  # vendored table still present
    assert schemas.definition("fx_orderbook") in generated
    assert schemas.definition("trades") in generated
    # The file the processes load is the schema `declared_schema` names, the one
    # place "which database.q a runtime uses" is decided (#1370).
    assert generated == hdb_types.declared_schema(fake_paths)
    assert schemas.definition("position") in generated
    assert schemas.definition("crypto_markout") in generated


def _torq(paths: UqsPaths) -> UqsPaths:
    """The same fixture, as the torq runtime builds it."""
    return replace(paths, runtime="torq", torqdata=paths.torqdata.parent / "uqs-torq")


def test_each_runtime_has_its_own_data_directory(monkeypatch):
    monkeypatch.delenv("UQS_RUNTIME", raising=False)
    root = Path("/repo")
    assert stack_paths.paths_for_root(root).torqdata == root / "output" / "uqs"
    monkeypatch.setenv("UQS_RUNTIME", "torq")
    torq = stack_paths.paths_for_root(root)
    assert (torq.torqdata, torq.runtime, torq.runtime_declaration.overlays) == (
        root / "output" / "uqs-torq",
        "torq",
        False,
    )


def test_an_unknown_runtime_is_refused_naming_the_real_ones(monkeypatch):
    monkeypatch.setenv("UQS_RUNTIME", "pure")
    with pytest.raises(
        UqsError, match="UQS_RUNTIME='pure' is not a runtime - choose one of: uqf, torq"
    ):
        stack_paths.paths_for_root(Path("/repo"))


def test_a_fresh_torq_data_directory_is_not_a_missed_migration(tmp_path):
    """The former data directories only ever held the default runtime's."""
    (tmp_path / "scripts" / "output" / "uqs").mkdir(parents=True)
    check_data_dir_was_migrated(stack_paths.paths_for_root(tmp_path, "torq"))
    with pytest.raises(UqsError, match="the data directory has moved"):
        check_data_dir_was_migrated(stack_paths.paths_for_root(tmp_path, "uqf"))


def test_the_torq_runtime_has_no_service_layer_and_says_which_it_is(fake_paths: UqsPaths):
    from uqs.stack.env import build_env

    uqf, torq = build_env(fake_paths), build_env(_torq(fake_paths))
    assert {"KDBSERVCONFIG", "KDBSERVCODE"} <= set(uqf)
    assert not {"KDBSERVCONFIG", "KDBSERVCODE"} & set(torq)
    assert (uqf["UQS_RUNTIME"], torq["UQS_RUNTIME"]) == ("uqf", "torq")


def test_the_torq_runtime_runs_the_vendored_process_csv_unchanged(fake_paths: UqsPaths):
    """No pipelines, no overlays: feed1 and monitor1 as shipped, stp1 on the
    vendored schema - but none without an access list (stack/access_list.py)."""
    vendored = fake_paths.torqapphome / "appconfig" / "process.csv"
    vendored.write_text(
        vendored.read_text()
        + "localhost,{KDBBASEPORT}+2,monitor,monitor1,,1,0,,,${KDBCODE}/processes/monitor.q,0,,q\n"
        + "localhost,{KDBBASEPORT}+3,feed,feed1,,1,0,,,${KDBCODE}/processes/feed.q,1,,q\n"
        + "localhost,{KDBBASEPORT}+4,gateway,gateway1,a.txt,1,0,,,"
        + "${KDBCODE}/processes/gateway.q,1,,q\n"
    )
    with vendored.open(newline="") as f:
        shipped = [{**r, "U": r["U"] or access_list.ACCESS_LIST} for r in csv.DictReader(f)]
    assert stack_procs.effective_process_rows(_torq(fake_paths)) == shipped
    uqf = {r["procname"]: r for r in stack_procs.effective_process_rows(fake_paths)}
    assert (uqf["feed1"]["startwithall"], uqf["monitor1"]["startwithall"]) == ("0", "1")


def test_the_torq_runtime_bootstraps_on_the_vendored_schema(fake_paths: UqsPaths, monkeypatch):
    # The tools torq.sh needs are found; q is not, so the HDB filler skips.
    fake_which(monkeypatch, {"q": None}, other="/usr/bin/true")
    torq = _torq(fake_paths)
    runtime.bootstrap(torq)
    assert torq.generated_schema.read_text() == (fake_paths.torqapphome / "database.q").read_text()
    assert torq.generated_schema.read_text() == hdb_types.declared_schema(torq)
    assert not torq.generated_dqe_config.exists(), "dqe1 is not pointed at it here"
    assert not torq.generated_gateway_access.exists(), "gateway1 keeps the vendored list"
    assert not fake_paths.torqdata.exists(), "the default runtime's data is untouched"


def test_the_torq_runtime_lists_its_own_profiles(fake_paths: UqsPaths):
    from uqs.model.infra import ESSENTIAL_INFRA

    vendored = fake_paths.torqapphome / "appconfig" / "process.csv"
    vendored.write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        + "".join(f"localhost,1,x,{name},,1,0,,,x.q,1,,q\n" for name in ESSENTIAL_INFRA)
    )
    listed = [row["profile"] for row in listing.LISTABLE_KINDS["profiles"](_torq(fake_paths), 6050)]
    assert listed == ["essential", "feed", "full"], "torq's own profiles, not uqf's filtered"


def test_bootstrap_writes_gateway1_an_access_list_with_the_ordinary_users(
    fake_paths: UqsPaths, monkeypatch
):
    """The vendored logins, then each ordinary user - who can log in at the
    gateway and nowhere else, so .pm can hold them to getdata."""
    fake_which(monkeypatch, other="/usr/bin/true")
    users = fake_paths.scripts_dir / "torqconfig" / "permissions" / "gateway_users.csv"
    users.parent.mkdir(parents=True)
    users.write_text("user,password,role\nanalyst,secret,analyst\nadmin,other,analyst\n")
    runtime.bootstrap(fake_paths)
    lines = fake_paths.generated_gateway_access.read_text().splitlines()
    assert lines == ["rdb:pass", "admin:admin", "analyst:secret"], (
        "admin is not given a second password"
    )


def test_dataaccess_is_on_for_every_gateway_rdb_and_hdb_and_only_gateway1_takes_the_new_list(
    fake_paths: UqsPaths,
):
    vendored = fake_paths.torqapphome / "appconfig" / "process.csv"
    vendored.write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        "localhost,1,rdb,rdb1,${A}/accesslist.txt,1,1,,,${KDBCODE}/processes/rdb.q,1,,q\n"
        "localhost,2,hdb,hdb2,${A}/accesslist.txt,1,1,,,${KDBHDB},1,-x 1,q\n"
        "localhost,3,gateway,gateway1,${A}/accesslist.txt,1,1,,,${KDBCODE}/processes/gateway.q,1,,q\n"
        "localhost,4,discovery,discovery1,${A}/accesslist.txt,1,0,,,${KDBCODE}/processes/discovery.q,1,,q\n"
    )
    rows = {r["procname"]: r for r in stack_procs.effective_process_rows(fake_paths)}
    tables = "-dataaccess ${TORQDATA}/tableproperties.csv"
    assert rows["rdb1"]["extras"] == tables
    assert rows["hdb2"]["extras"] == f"-x 1 {tables}", "appended to what the row already passes"
    assert rows["gateway1"]["extras"] == tables
    assert "-dataaccess" not in rows["discovery1"]["extras"]
    assert rows["gateway1"]["U"] == "${TORQDATA}/gateway_accesslist.txt"
    assert rows["rdb1"]["U"] == "${A}/accesslist.txt", "no ordinary login reaches a backend"


def test_the_shipped_query_policy_files_exist_where_the_gateway_looks():
    """querypolicy.q reads them from KDBSERVCONFIG, which env.py points at
    scripts/torqconfig - and getdata is only ever on with them."""
    root = Path(__file__).resolve().parents[3] / "scripts" / "torqconfig"
    for name in (
        "dataaccess/tableproperties.csv",
        "dataaccess/querypolicy.csv",
        "permissions/gateway.q",
        "permissions/gateway_users.csv",
        "settings/gateway.q",
    ):
        assert (root / name).is_file(), name


def _generated_qcmds(fake_paths: UqsPaths, monkeypatch, qcmd: str | None) -> dict[str, str]:
    """Bootstrap over a vendored process.csv whose rows spell the default
    interpreter every way TorQ allows, plus one custom one; the qcmd column
    of what it generates, by procname."""
    fake_which(monkeypatch, other="/usr/bin/true")
    if qcmd is None:
        monkeypatch.delenv("QCMD", raising=False)
    else:
        monkeypatch.setenv("QCMD", qcmd)
    vendored = fake_paths.torqapphome / "appconfig" / "process.csv"
    vendored.write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        "localhost,1,discovery,discovery1,,1,0,,,discovery.q,1,,q\n"
        "localhost,2,segmentedtickerplant,stp1,,1,0,,,stp.q,1,,\n"
        "localhost,3,rdb,rdb1,,1,1,,,rdb.q,1,,/opt/custom/q\n"
        "localhost,4,hdb,hdb1,,1,1,,,hdb.q,1,,q\n"
    )
    before = vendored.read_text()
    runtime.bootstrap(fake_paths)
    assert vendored.read_text() == before, "the starter pack's own csv is never edited"
    with fake_paths.generated_procs.open(newline="") as f:
        return {r["procname"]: r["qcmd"] for r in csv.DictReader(f)}


def test_the_generated_process_csv_names_the_configured_interpreter(
    fake_paths: UqsPaths, monkeypatch
):
    """torq.sh prefers a row's qcmd to $QCMD, so a row saying `q` ran PATH's
    q whatever QCMD named: a deployment's wrapper validated in preflight was
    never what started the fleet. Every default row now names QCMD itself."""
    qcmds = _generated_qcmds(fake_paths, monkeypatch, "/opt/site/torq/bin/q.sh")
    assert qcmds["discovery1"] == "/opt/site/torq/bin/q.sh", "a vendored `q`"
    assert qcmds["stp1"] == "/opt/site/torq/bin/q.sh", "an empty qcmd"
    assert qcmds["fxfeed1"] == "/opt/site/torq/bin/q.sh", "a pipeline row's `q`"
    assert qcmds["rdb1"] == "/opt/custom/q", "a custom interpreter is kept"


def test_without_qcmd_default_rows_still_run_q(fake_paths: UqsPaths, monkeypatch):
    qcmds = _generated_qcmds(fake_paths, monkeypatch, None)
    assert {qcmds[p] for p in ("discovery1", "stp1", "hdb1", "fxfeed1")} == {"q"}
    assert qcmds["rdb1"] == "/opt/custom/q"


def test_an_operators_qcmd_override_beats_the_global_one(fake_paths: UqsPaths, monkeypatch):
    """Applied after the default is resolved - so one to bare `q` is kept too."""
    fake_which(monkeypatch, other="/usr/bin/true")
    (fake_paths.torqapphome / "appconfig" / "process.csv").write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        "localhost,1,discovery,discovery1,,1,0,,,discovery.q,1,,q\n"
        "localhost,4,hdb,hdb1,,1,1,,,hdb.q,1,,q\n"
    )
    stack_procs.set_process_config(fake_paths, "discovery1", "qcmd", "/opt/kdbx/q")
    stack_procs.set_process_config(fake_paths, "hdb1", "qcmd", "q")
    monkeypatch.setenv("QCMD", "/opt/site/torq/bin/q.sh")
    runtime.bootstrap(fake_paths)
    with fake_paths.generated_procs.open(newline="") as f:
        got = {r["procname"]: r["qcmd"] for r in csv.DictReader(f)}
    assert got["discovery1"] == "/opt/kdbx/q"
    assert got["hdb1"] == "q", "an intentional override to bare q"
    assert got["fxfeed1"] == "/opt/site/torq/bin/q.sh"


def test_the_exported_qcmd_agrees_with_the_generated_rows(fake_paths: UqsPaths, monkeypatch):
    qcmds = _generated_qcmds(fake_paths, monkeypatch, "/opt/site/torq/bin/q.sh")
    from uqs.interpreter import q_command

    env = {**os.environ, **runtime.bootstrap(fake_paths)}
    assert q_command(env) == qcmds["discovery1"] == "/opt/site/torq/bin/q.sh"


def test_bootstrap_repoints_stp1_schemafile_at_generated_copy(fake_paths: UqsPaths, monkeypatch):
    fake_which(monkeypatch, other="/usr/bin/true")

    runtime.bootstrap(fake_paths, base_port=7000)

    generated_procs = fake_paths.generated_procs.read_text()
    assert "${TORQDATA}/database.q" in generated_procs
    assert "${TORQAPPHOME}/database.q" not in generated_procs


def test_list_items_unknown_kind_raises(fake_paths: UqsPaths):
    with pytest.raises(UqsError):
        listing.list_items(fake_paths, "not_a_kind")


def test_list_processes_includes_vendored_and_fxfeed1_resolved(fake_paths: UqsPaths):
    items = listing.list_items(fake_paths, "processes", base_port=7000)
    by_name = {item["procname"]: item for item in items}
    assert set(by_name) == _FIXTURE_VENDORED | {p.procname for p in PIPELINES}
    assert by_name["discovery1"]["port"] == 7000
    assert by_name["fxfeed1"]["port"] == 7000 + PIPELINE_OFFSETS["fxfeed1"]
    assert by_name["fxorderbookfeed1"]["port"] == 7000 + PIPELINE_OFFSETS["fxorderbookfeed1"]
    assert by_name["cross1"]["port"] == 7000 + PIPELINE_OFFSETS["cross1"]
    assert by_name["widefeed1"]["port"] == 7000 + PIPELINE_OFFSETS["widefeed1"]
    assert by_name["vectorize1"]["port"] == 7000 + PIPELINE_OFFSETS["vectorize1"]
    assert by_name["tap1"]["port"] == 7000 + PIPELINE_OFFSETS["tap1"]
    assert by_name["tap1"]["startwithall"] is False
    assert stack_procs.get_process_config(fake_paths, "tap1")["extras"] == (
        "-tables quote wide_orderbook"
    )
    assert by_name["fxtradesfeed1"]["port"] == 7000 + PIPELINE_OFFSETS["fxtradesfeed1"]
    assert by_name["posbook1"]["port"] == 7000 + PIPELINE_OFFSETS["posbook1"]
    assert by_name["crypto_markout1"]["port"] == 7000 + PIPELINE_OFFSETS["crypto_markout1"]


def test_list_processes_shows_what_each_process_reads_and_writes(fake_paths: UqsPaths):
    by_name = {i["procname"]: i for i in listing.list_items(fake_paths, "processes")}
    assert by_name["fxpositions1"]["inputs"] == ["executions"]
    # fx_position_open: the book as each day opens, which a restart restores (#943);
    # config_change: its limits, watched by the config audit (#1112)
    assert set(by_name["fxpositions1"]["outputs"]) == {
        "fx_position",
        "fx_limit_breach",
        "fx_position_open",
        "config_change",
    }
    assert by_name["fxfeed1"]["inputs"] == [], "a feed reads nothing"
    assert by_name["discovery1"]["outputs"] == [], "a vendored process declares no edges"


def test_list_processes_edges_are_the_ones_summary_draws(fake_paths: UqsPaths):
    """One source for both views, so `list` and `summary` cannot disagree."""
    inputs, outputs = dependencies.inputs_by_process(), dependencies.outputs_by_process()
    for item in listing.list_items(fake_paths, "processes"):
        name = item["procname"]
        assert item["outputs"] == list(outputs.get(name, ())), name
        if item["inputs"] != listing.CHOSEN_AT_START:
            assert item["inputs"] == list(inputs.get(name, ())), name


def test_list_processes_gives_a_bounded_worker_its_dataset_as_output(fake_paths: UqsPaths):
    """A worker writes through its IO manager, so it has no publish edge; the
    dataset it fills is still its output. Without a procname it runs as <name>1."""
    workers = fake_paths.repo_root / "src" / "etl" / "workers"
    workers.mkdir(parents=True)
    (workers / "w.q").write_text(
        "/ .qetl.job.bounded.define[`commented;`source`outputs!(`s;enlist `nope)];\n"
        ".qetl.job.bounded.define[`demo_deals_backfill;`source`outputs`width`procname!(\n"
        "    `demo_deals;enlist `demo_deals;1D;`deals_backfill1)];\n"
        ".qetl.job.bounded.define[`x_backfill;`source`outputs`width!(`x;enlist `x_rows;1D)];\n"
    )
    assert listing._worker_datasets(fake_paths) == {
        "deals_backfill1": "demo_deals",
        "x_backfill1": "x_rows",
    }
    by_name = {i["procname"]: i for i in listing.list_items(fake_paths, "processes")}
    assert by_name["deals_backfill1"]["outputs"] == ["demo_deals"]


def test_list_processes_says_a_runtime_input_is_chosen_at_start(fake_paths: UqsPaths):
    """tap1 picks its tables with -tables; an empty cell would say it reads nothing."""
    by_name = {i["procname"]: i for i in listing.list_items(fake_paths, "processes")}
    dynamic = [p.procname for p in PIPELINES if p.subscribes_dynamic]
    assert dynamic, "the case this covers must still exist"
    assert all(by_name[name]["inputs"] == listing.CHOSEN_AT_START for name in dynamic)
    # the table says so; the document says it reads nothing yet (#1882)
    assert all(cell(by_name[name]["inputs"]) == listing.RUNTIME_INPUTS for name in dynamic)
    assert all(values(by_name[name])["inputs"] is None for name in dynamic)


def test_list_processes_reflects_overrides(fake_paths: UqsPaths):
    stack_procs.set_process_config(fake_paths, "fxfeed1", "startwithall", "0")
    items = listing.list_items(fake_paths, "processes")
    by_name = {item["procname"]: item for item in items}
    assert by_name["fxfeed1"]["startwithall"] is False


def test_bundle_and_host_overrides_have_separate_owners(fake_paths: UqsPaths):
    bundle_path = fake_paths.repo_root / "python/uqs/bundle_overrides.csv"
    bundle_path.parent.mkdir(parents=True, exist_ok=True)
    bundle_path.write_text("procname,field,value\nfxfeed1,startwithall,0\n")
    stack_procs.set_process_config(fake_paths, "fxfeed1", "extras", "-pairs EURUSD USDJPY")
    assert bundle_path.read_text() == "procname,field,value\nfxfeed1,startwithall,0\n"
    assert "startwithall" not in fake_paths.overrides_path.read_text()
    row = stack_procs.get_process_config(fake_paths, "fxfeed1")
    assert row["startwithall"] == "0"
    assert row["extras"] == "-pairs EURUSD USDJPY"
    stack_procs.set_process_config(fake_paths, "fxfeed1", "startwithall", "1")
    assert stack_procs.get_process_config(fake_paths, "fxfeed1")["startwithall"] == "1"
    assert bundle_path.read_text() == "procname,field,value\nfxfeed1,startwithall,0\n"


def test_list_fields_matches_process_csv_fields(fake_paths: UqsPaths):
    items = listing.list_items(fake_paths, "fields")
    assert [item["field"] for item in items] == list(PROCESS_CSV_FIELDS)


def test_list_overrides_empty_then_populated(fake_paths: UqsPaths):
    assert listing.list_items(fake_paths, "overrides") == []

    stack_procs.set_process_config(fake_paths, "discovery1", "port", "9999")
    items = listing.list_items(fake_paths, "overrides")
    assert items == [{"procname": "discovery1", "field": "port", "value": "9999"}]


def test_parse_log_line_splits_seven_fields():
    line = (
        "2026.08.22D14:21:10.644413000|mac.lan|segmentedtickerplant|stp1|"
        "INFO|fileload|loading /some/path with | a pipe in it"
    )
    rec = stack_logs.parse_log_line(line)
    assert rec == {
        "time": "2026.08.22D14:21:10.644413000",
        "host": "mac.lan",
        "proctype": "segmentedtickerplant",
        "procname": "stp1",
        "loglevel": "INFO",
        "id": "fileload",
        "message": "loading /some/path with | a pipe in it",
    }


def test_parse_log_line_returns_none_for_non_matching_line():
    assert stack_logs.parse_log_line("some banner line with no pipes") is None
    assert stack_logs.parse_log_line("a|b|c") is None


def test_resolve_procnames_all_returns_every_process(fake_paths: UqsPaths):
    assert set(stack_logs.resolve_procnames(fake_paths, "all")) == _FIXTURE_VENDORED | {
        p.procname for p in PIPELINES
    }


def test_resolve_procnames_specific_splits_on_space(fake_paths: UqsPaths):
    assert stack_logs.resolve_procnames(fake_paths, "stp1 fxfeed1") == ["stp1", "fxfeed1"]


def test_resolve_procnames_refuses_a_name_no_process_has(fake_paths: UqsPaths):
    """An unknown name used to be returned as given.

    This test previously asserted exactly that, using `"stp1 rdb1"` - and
    `rdb1` is not a process in this fixture. So the test passed a name
    nothing had and got it straight back, which is the defect rather than the
    contract: `logs posbook1 typo1` returned one process's log as though one
    had been asked for, and a reader diagnosing a quiet process saw an empty
    section and concluded it was idle.
    """
    with pytest.raises(UqsError) as excinfo:
        stack_logs.resolve_procnames(fake_paths, "stp1 rdb1")
    message = str(excinfo.value)
    assert "rdb1" in message, "the refusal must name the offending process"
    assert "stp1" not in message.split(" - ")[0], "only the unknown name is the problem"


def test_resolve_procnames_still_allows_a_process_with_no_log_file(
    fake_paths: UqsPaths,
):
    """The distinction that makes it fixable rather than a trade-off.

    A name absent from process.csv is a typo. A name present in process.csv
    with no log file yet is legitimate - a process that has never started has
    no log - and must still resolve, with the skipping left to `_log_files`
    downstream. Conflating the two is what the old docstring did by calling
    both "just skipped".
    """
    assert stack_logs.resolve_procnames(fake_paths, "discovery1") == ["discovery1"]


#: TorQ's own `summary` output shape. The load-bearing detail is that a
#: `down` row STOPS after its status field rather than emitting empty pid and
#: port cells, which is why the parser pads instead of requiring an exact
#: width - and why every down process used to show a blank port.
_SUMMARY_STDOUT = """TIME | PROCESS | STATUS | PID | PORT
2026.09.16 | crypto_markout1 | up | 4242 | 6081
2026.09.16 | tap1 | down
2026.09.16 | dqc1 | down
"""


def test_summary_fills_the_port_torq_omits_for_a_stopped_process():
    """The whole point: a `down` row has a known port and used to show none.

    "What port will this be on when I start it" is a question you ask about a
    process that is NOT running, so the blank was precisely where the answer
    was wanted.
    """
    rows = listing.summary_rows(_SUMMARY_STDOUT, {"tap1": "6078", "dqc1": "6070"})
    by_name = {r["Process"]: r for r in rows}
    assert by_name["tap1"]["Port"] == "6078"
    assert by_name["dqc1"]["Port"] == "6070"
    assert [r["Port"] for r in rows] == ["6081", "6078", "6070"], "no row is left portless"


def test_heartbeat_absent_is_distinguished_from_heartbeat_silent():
    """The distinction this whole change turns on.

    `None` means monitor1 could not be reached, so NOTHING is known about any
    process. An empty dict means the collector is up and has heard from
    nobody — a fleet-wide outage. Rendering both as a blank column would turn
    a monitoring gap into an all-clear, or an all-clear into a panic.
    """
    absent = listing.summary_rows(_SUMMARY_STDOUT, {}, None)
    silent = listing.summary_rows(_SUMMARY_STDOUT, {}, {})
    assert absent[0]["Heartbeat"] == "not collected"
    assert silent[0]["Heartbeat"] == "-"
    assert absent[0]["Heartbeat"] != silent[0]["Heartbeat"]


def test_heartbeat_state_is_reported_per_process():
    rows = listing.summary_rows(_SUMMARY_STDOUT, {}, {"crypto_markout1": "ok", "tap1": "error"})
    by_name = {r["Process"]: r for r in rows}
    assert by_name["crypto_markout1"]["Heartbeat"] == "ok"
    assert by_name["tap1"]["Heartbeat"] == "error"
    # dqc1 is in the stdout fixture but not in the heartbeat map: the
    # collector is up and simply has no row for it.
    assert by_name["dqc1"]["Heartbeat"] == "-"


def test_a_process_can_be_up_by_pid_and_failing_by_heartbeat():
    """The case that motivates the column.

    torq.sh reports `up` from a PID lookup, and a hung process still has a
    PID. A row showing `up` beside `error` is exactly what this is for — and
    it must not be collapsed into one verdict.
    """
    rows = listing.summary_rows(_SUMMARY_STDOUT, {}, {"crypto_markout1": "error"})
    markout = next(r for r in rows if r["Process"] == "crypto_markout1")
    assert markout["Status"] == "up"
    assert markout["Heartbeat"] == "error"


def test_error_wins_over_warning():
    """A process past the error tolerance is also past the warning one, so
    reporting the lesser would understate it."""
    from uqs.stack import listing

    got = listing._heartbeat_by_procname([{"procname": "a", "warning": True, "error": True}])
    assert got == {"a": "error"}


def test_a_heartbeat_row_without_a_procname_is_skipped():
    """A malformed row must not become a process called empty-string."""
    from uqs.stack import listing

    got = listing._heartbeat_by_procname(
        [{"procname": "", "error": True}, {"procname": "b", "error": False}]
    )
    assert got == {"b": "ok"}


def test_summary_marks_a_filled_port_as_configured_not_reported():
    """A filled port is a different claim, and the row has to say which.

    Collapsing "configured to listen here" into "listening here" would mean a
    reader could not tell a running process from a planned one by looking at
    the port - worse than the blank it replaced.
    """
    rows = listing.summary_rows(_SUMMARY_STDOUT, {"tap1": "6078", "dqc1": "6070"})
    by_name = {r["Process"]: r for r in rows}
    assert by_name["crypto_markout1"]["PortSource"] == "reported"
    assert by_name["tap1"]["PortSource"] == "configured"


def test_summary_never_overwrites_a_reported_port():
    """If the running stack and process.csv disagree, the running truth wins.

    Someone restarting with a different base port is exactly when a summary
    must not tidy the disagreement away.
    """
    rows = listing.summary_rows(_SUMMARY_STDOUT, {"crypto_markout1": "9999", "tap1": "6078"})
    by_name = {r["Process"]: r for r in rows}
    assert by_name["crypto_markout1"]["Port"] == "6081"
    assert by_name["crypto_markout1"]["PortSource"] == "reported"


def test_summary_leaves_a_port_blank_when_nothing_declares_one():
    """The one case where the answer genuinely is not known.

    A process TorQ reports but process.csv does not contain gets a blank and
    `unknown`, rather than an invented number.
    """
    rows = listing.summary_rows("2026.09.16 | mystery1 | down\n", {"tap1": "6078"})
    assert rows[0]["Port"] == ""
    assert rows[0]["PortSource"] == "unknown"


def test_summary_skips_the_header_and_blank_lines():
    rows = listing.summary_rows(_SUMMARY_STDOUT, {})
    assert [r["Process"] for r in rows] == ["crypto_markout1", "tap1", "dqc1"]


def test_every_process_has_a_configured_port(fake_paths: UqsPaths):
    """The fill can only work if every process declares a port.

    process.csv carries `{KDBBASEPORT}+N` and `resolve_process_config`
    evaluates it, so this should hold for every row - and if a future process
    is added without a port, this fails here rather than showing one blank
    cell in a table nobody is diffing.
    """
    ports = listing.configured_ports(fake_paths, base_port=6050)
    names = stack_procs.list_process_names(fake_paths)
    missing = [n for n in names if not ports.get(n)]
    assert not missing, f"no configured port for {missing}"


def test_process_choices_cover_every_process_and_apply_overrides(fake_paths: UqsPaths):
    """The list a picker offers is the list `start all` acts on, overrides
    included: a startwithall set through config set must be the value
    reported, or the picker's "started by all" hint lies about exactly the
    processes someone deliberately changed."""
    stack_procs.set_process_config(fake_paths, "discovery1", "startwithall", "0")
    choices = {row["procname"]: row for row in stack_procs.list_process_choices(fake_paths)}
    assert set(choices) == set(stack_procs.list_process_names(fake_paths))
    assert choices["discovery1"] == {
        "procname": "discovery1",
        "proctype": "discovery",
        "startwithall": "0",
    }
    assert all(row["startwithall"] in ("0", "1") for row in choices.values())


def _touch_logs(paths: UqsPaths, *names: str) -> Path:
    log_dir = paths.torqdata / "logs"
    log_dir.mkdir(parents=True, exist_ok=True)
    for name in names:
        (log_dir / name).touch()
    return log_dir


def test_multitail_opens_one_titled_following_pane_per_log_file(fake_paths: UqsPaths):
    log_dir = _touch_logs(fake_paths, "out_stp1.log", "err_stp1.log")
    argv = stack_multitail.multitail_command(fake_paths, "stp1", lines=5)
    assert argv[0] == "multitail"
    assert "-s" not in argv, "multitail refuses -s 1; stacked panes are its default"
    follower = [sys.executable, "-m", "uqs.stack.follow", "5"]
    assert argv[1:] == [
        "-t", "out_stp1.log", "-l", shlex.join([*follower, str(log_dir / "out_stp1.log")]),
        "-t", "err_stp1.log", "-l", shlex.join([*follower, str(log_dir / "err_stp1.log")]),
    ]  # fmt: skip


def test_multitail_stream_and_columns_shape_the_panes(fake_paths: UqsPaths):
    _touch_logs(fake_paths, "out_stp1.log", "err_stp1.log", "err_discovery1.log")
    argv = stack_multitail.multitail_command(fake_paths, "stp1 discovery1", stream="err", columns=2)
    assert argv[1:3] == ["-s", "2"]
    titles = [argv[i + 1] for i, a in enumerate(argv) if a == "-t"]
    assert titles == ["err_stp1.log", "err_discovery1.log"], "only err files, in the order asked"


def test_multitail_skips_a_process_with_no_log_yet(fake_paths: UqsPaths):
    """resolve_procnames' rule: never started is not a typo."""
    _touch_logs(fake_paths, "out_stp1.log")
    argv = stack_multitail.multitail_command(fake_paths, "stp1 discovery1", stream="out")
    assert [argv[i + 1] for i, a in enumerate(argv) if a == "-t"] == ["out_stp1.log"]


def test_multitail_refuses_an_unknown_process(fake_paths: UqsPaths):
    _touch_logs(fake_paths, "out_stp1.log")
    with pytest.raises(UqsError, match="typo1"):
        stack_multitail.multitail_command(fake_paths, "stp1 typo1")


def test_multitail_refuses_when_there_is_nothing_to_show(fake_paths: UqsPaths):
    with pytest.raises(UqsError, match="no both log files found"):
        stack_multitail.multitail_command(fake_paths, "stp1")


@pytest.mark.parametrize(
    ("kwargs", "message"),
    [
        ({"stream": "stdout"}, "--stream"),
        ({"columns": 0}, "--pane-columns"),
        ({"lines": -1}, "--lines"),
    ],
)
def test_multitail_refuses_bad_options(fake_paths: UqsPaths, kwargs, message):
    _touch_logs(fake_paths, "out_stp1.log")
    with pytest.raises(UqsError, match=message):
        stack_multitail.multitail_command(fake_paths, "stp1", **kwargs)


def test_run_multitail_without_the_binary_names_the_install_and_the_fallback(monkeypatch):
    fake_which(monkeypatch)
    with pytest.raises(UqsError) as excinfo:
        stack_multitail.run_multitail(["multitail", "-f", "x.log"])
    assert "brew install multitail" in str(excinfo.value)
    assert "uqs logs -f" in str(excinfo.value)


def test_run_multitail_execs_the_binary_with_the_argv(monkeypatch):
    """exec, not a child: multitail needs the terminal to itself."""
    seen = []
    fake_which(monkeypatch, {"multitail": "/usr/bin/multitail"})
    monkeypatch.setattr(
        stack_multitail.os, "execv", lambda binary, argv: seen.append((binary, argv))
    )
    stack_multitail.run_multitail(["multitail", "-f", "x.log"])
    assert seen == [("/usr/bin/multitail", ["multitail", "-f", "x.log"])]


def test_print_recent_logs_prints_nothing_when_no_log_files(fake_paths: UqsPaths):
    """No log yet is an empty result, not a refusal (#1885)."""
    stack_logs.print_recent_logs(fake_paths, "discovery1")


def test_print_recent_logs_emits_sorted_by_time(fake_paths: UqsPaths, capsys):
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    (log_dir / "out_discovery1.log").write_text(
        "2026.08.22D14:21:11.000000000|h|discovery|discovery1|INFO|x|second\n"
        "2026.08.22D14:21:10.000000000|h|discovery|discovery1|INFO|x|first\n"
    )

    stack_logs.print_recent_logs(fake_paths, "discovery1")

    # print_recent_logs reconfigures loguru's sink onto sys.stdout at call
    # time (see log_sink), i.e. after capsys has already
    # patched sys.stdout - unlike loguru's own un-configured default sink
    # (bound once, at import time), this one is reliably captured here.
    out = capsys.readouterr().out
    assert out.index("first") < out.index("second")


def test_print_recent_logs_filters_by_min_level(fake_paths: UqsPaths, capsys):
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    (log_dir / "out_discovery1.log").write_text(
        "2026.08.22D14:21:10.000000000|h|discovery|discovery1|INFO|x|quiet info\n"
        "2026.08.22D14:21:11.000000000|h|discovery|discovery1|ERROR|x|loud error\n"
    )

    stack_logs.print_recent_logs(fake_paths, "discovery1", min_level="ERROR")

    out = capsys.readouterr().out
    assert "loud error" in out
    assert "quiet info" not in out


def test_get_recent_logs_returns_sorted_field_dicts(fake_paths: UqsPaths):
    # the data source uqs.mcp's uqs_logs tool returns
    # directly - print_recent_logs just formats/prints this same data.
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    (log_dir / "out_discovery1.log").write_text(
        "2026.08.22D14:21:11.000000000|h|discovery|discovery1|INFO|x|second\n"
        "2026.08.22D14:21:10.000000000|h|discovery|discovery1|INFO|x|first\n"
    )

    records = stack_logs.get_recent_logs(fake_paths, "discovery1")

    assert [r["message"] for r in records] == ["first", "second"]


def test_get_recent_logs_filters_by_min_level(fake_paths: UqsPaths):
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    (log_dir / "out_discovery1.log").write_text(
        "2026.08.22D14:21:10.000000000|h|discovery|discovery1|INFO|x|quiet info\n"
        "2026.08.22D14:21:11.000000000|h|discovery|discovery1|ERROR|x|loud error\n"
    )

    records = stack_logs.get_recent_logs(fake_paths, "discovery1", min_level="ERROR")

    assert [r["message"] for r in records] == ["loud error"]


_ALL_LEVELS = (
    "2026.08.22D14:21:10.000000000|h|discovery|discovery1|TRACE|odbc|"
    'sql sent statement="SELECT 1"\n'
    "2026.08.22D14:21:11.000000000|h|discovery|discovery1|DEBUG|bf|window start\n"
    "2026.08.22D14:21:12.000000000|h|discovery|discovery1|INFO|bf|run finished\n"
)


def test_debug_and_trace_lines_are_labelled_as_what_they_are(fake_paths: UqsPaths, capsys):
    """DEBUG and TRACE are .qetl.log's levels below TorQ's own. They were missing
    from the mapping, so both printed as INFO."""
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    (log_dir / "out_discovery1.log").write_text(_ALL_LEVELS)

    stack_logs.print_recent_logs(fake_paths, "discovery1")

    lines = capsys.readouterr().out.splitlines()
    label = {
        m: next(line for line in lines if m in line)
        for m in ("sql sent", "window start", "run finished")
    }
    assert "| TRACE " in label["sql sent"]
    assert "| DEBUG " in label["window start"]
    assert "| INFO " in label["run finished"]


@pytest.mark.parametrize(
    ("min_level", "kept"),
    [
        (None, ["sql sent", "window start", "run finished"]),
        ("TRACE", ["sql sent", "window start", "run finished"]),
        ("DEBUG", ["window start", "run finished"]),
        ("INFO", ["run finished"]),
    ],
)
def test_the_level_filter_ranks_trace_below_debug(fake_paths: UqsPaths, min_level, kept):
    """`--level INFO` used to keep DEBUG and TRACE lines, since both read as INFO."""
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    (log_dir / "out_discovery1.log").write_text(_ALL_LEVELS)

    records = stack_logs.get_recent_logs(fake_paths, "discovery1", min_level=min_level)

    assert [r["message"].split(" statement")[0] for r in records] == kept


def test_uqs_logs_shows_the_block_with_its_trace_label(fake_paths: UqsPaths, capsys):
    """Through the real reader: the raw record is ONE line, pipes in the code
    included, and is shown as a block under TRACE."""
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    msg = 'query sent call="{[a;b] select from t where s like \\"x|y\\"}" range_from=1 range_to=2'
    (log_dir / "out_discovery1.log").write_text(
        f"2026.08.22D14:21:10.000000000|h|discovery|discovery1|TRACE|ipc|{msg}\n"
    )

    stack_logs.print_recent_logs(fake_paths, "discovery1")

    out = capsys.readouterr().out
    header = next(line for line in out.splitlines() if "query sent" in line)
    assert "| TRACE " in header and header.endswith("query sent range_from=1 range_to=2")
    assert '    {[a;b] select from t where s like "x|y"}' in out.splitlines()


@pytest.mark.parametrize(
    ("given", "means"),
    [
        ("WARNING", "WARNING"),
        ("error", "ERROR"),
        ("INFO", "INFO"),
        ("Debug", "DEBUG"),
        ("trace", "TRACE"),
        (None, None),
    ],
)
def test_level_accepts_the_names_the_log_lines_print(given, means):
    """The five names a log line carries, in any case."""
    assert stack_logs.min_level_name(given) == means


@pytest.mark.parametrize("short", ["WARN", "ERR", "INF", "DBG", "TRC"])
def test_the_short_names_are_not_levels(short):
    """One vocabulary: the short names are read from an old file, never chosen."""
    with pytest.raises(UqsError, match="TRACE, DEBUG, INFO, WARNING, ERROR"):
        stack_logs.min_level_name(short)


def test_a_line_written_with_a_short_name_reads_as_the_full_one():
    """A log from before the rename still parses, in the one vocabulary."""
    for short, full in [
        ("INF", "INFO"),
        ("WARN", "WARNING"),
        ("ERR", "ERROR"),
        ("DBG", "DEBUG"),
        ("TRC", "TRACE"),
    ]:
        rec = stack_logs.parse_log_line(f"2026.08.22D14:21:10.000000000|h|p|p1|{short}|x|m")
        assert rec is not None and rec["loglevel"] == full


def test_an_unknown_level_is_refused_rather_than_showing_everything(fake_paths: UqsPaths):
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    (log_dir / "out_discovery1.log").write_text(_ALL_LEVELS)
    with pytest.raises(UqsError, match="--level 'NOPE' is not a level"):
        stack_logs.get_recent_logs(fake_paths, "discovery1", min_level="NOPE")


def test_warn_filters_out_info(fake_paths: UqsPaths):
    log_dir = fake_paths.torqdata / "logs"
    log_dir.mkdir(parents=True)
    (log_dir / "out_discovery1.log").write_text(
        _ALL_LEVELS + "2026.08.22D14:21:13.000000000|h|discovery|discovery1|WARNING|bf|slow\n"
    )
    records = stack_logs.get_recent_logs(fake_paths, "discovery1", min_level="WARNING")
    assert [r["message"] for r in records] == ["slow"]


def test_get_recent_logs_is_empty_when_no_log_files(fake_paths: UqsPaths):
    assert stack_logs.get_recent_logs(fake_paths, "discovery1") == []


def test_list_env_includes_kdbbaseport(fake_paths: UqsPaths):
    items = listing.list_items(fake_paths, "env", base_port=7000)
    by_name = {item["name"]: item["value"] for item in items}
    assert by_name["KDBBASEPORT"] == "7000"
    assert by_name["KDBHDB"] == str(fake_paths.torqdata / "hdb")


def test_the_service_code_layer_carries_the_fixed_password_loader():
    """KDBSERVCONFIG adds a third config layer, and TorQ's own
    .servers.loadpassword then never reads the base passwords/ files - so
    every process came up with no credential. KDBSERVCODE is how the fixed
    loader gets in; without it set, or with no handler there, the bug is back.
    """
    from uqs.stack.env import build_env

    env = build_env(stack_paths.default_paths())
    assert "KDBSERVCONFIG" in env, "the layer that triggers the bug is still set"
    handler = Path(env["KDBSERVCODE"]) / "handlers" / "loadpassword.q"
    assert handler.is_file(), f"{handler} is what torq.q loads after trackservers.q"
    assert "reverse each" in handler.read_text(), "and it reads base first, every layer"


def test_cryptorust_root_defaults_to_sibling_dir(fake_paths: UqsPaths, monkeypatch):
    monkeypatch.delenv(CRYPTORUST_ROOT_ENV, raising=False)
    assert crypto.cryptorust_root(fake_paths) == fake_paths.repo_root.parent / "cryptorust"


def test_cryptorust_root_respects_env_override(fake_paths: UqsPaths, monkeypatch, tmp_path):
    override = tmp_path / "elsewhere"
    monkeypatch.setenv(CRYPTORUST_ROOT_ENV, str(override))
    assert crypto.cryptorust_root(fake_paths) == override


def test_crypto_recorder_config_yaml_contains_overrides():
    content = crypto._crypto_recorder_config_yaml(
        stp1_port=7000,
        venues=["binance_spot"],
        symbols=["BTC-USDT", "ETH-USDT"],
        credential="feed:pass",
        table="crypto_book",
        book_depth=5,
        interval_ms=1000,
    )
    assert "port: 7000" in content
    assert '- "binance_spot"' in content
    assert '- "BTC-USDT"' in content
    assert '"feed:pass"' in content
    assert "table: crypto_book" in content


#: The keys cryptorust's `kdb_market_data_recorder` section accepts (its config struct is
#: `deny_unknown_fields`: any other key is a parse error and the binary exits at once, #3007).
RECORDER_SECTION_KEYS = {
    "enabled", "host", "port", "credential", "table", "book_depth", "interval_ms", "stall_after_ms",
}  # fmt: skip


def test_crypto_recorder_config_yaml_writes_only_keys_the_recorder_accepts():
    """#3007: `top_n_levels` was refused by current cryptorust; its key is `book_depth`."""
    yaml = pytest.importorskip("yaml")
    content = crypto._crypto_recorder_config_yaml(
        stp1_port=7000,
        venues=["binance_spot"],
        symbols=["BTC-USDT"],
        credential="feed:pass",
        table="crypto_book",
        book_depth=7,
        interval_ms=250,
    )
    section = yaml.safe_load(content)["kdb_market_data_recorder"]
    assert section == {
        "enabled": True,
        "host": section["host"],
        "port": 7000,
        "credential": "feed:pass",
        "table": "crypto_book",
        "book_depth": 7,
        "interval_ms": 250,
    }
    assert set(section) <= RECORDER_SECTION_KEYS
    assert "top_n_levels" not in content


def _recorder_yaml(**extra):
    return crypto._crypto_recorder_config_yaml(
        stp1_port=7000,
        venues=["binance_spot"],
        symbols=["BTC-USDT"],
        credential="feed:pass",
        table="crypto_book",
        book_depth=5,
        interval_ms=1000,
        **extra,
    )


def test_crypto_recorder_config_yaml_publishes_trades_only_when_asked():
    """cryptorust's `kdb_market_data_recorder.trades_table`: absent is off (#3013)."""
    yaml = pytest.importorskip("yaml")
    assert "trades_table" not in _recorder_yaml()
    on = yaml.safe_load(_recorder_yaml(trades_table="crypto_public_trades"))
    assert on["kdb_market_data_recorder"]["trades_table"] == "crypto_public_trades"
    assert on["kdb_market_data_recorder"]["table"] == "crypto_book", "books are untouched"


def test_crypto_recorder_config_yaml_quotes_every_venue_and_symbol():
    """#2633: written bare, `#x` became a YAML comment and `a: b` a mapping."""
    yaml = pytest.importorskip("yaml")
    content = crypto._crypto_recorder_config_yaml(
        stp1_port=7000,
        venues=["a: b"],
        symbols=["#x", "y"],
        credential="feed:pass",
        table="crypto_book",
        book_depth=5,
        interval_ms=1000,
    )
    parsed = yaml.safe_load(content)
    assert parsed["market_symbol"] == "#x"
    assert parsed["market_symbols"] == ["#x", "y"]
    assert parsed["venues"] == ["a: b"]


@pytest.mark.parametrize("flag", ["--symbols", "--venues"])
@pytest.mark.parametrize("value", [",", ""])
def test_an_empty_symbol_or_venue_list_is_refused_not_a_traceback(flag, value, log_text):
    """#2633: `--symbols ,` split to nothing, passed the bindings check and the
    dry run, then crashed the start on symbols[0] with an IndexError."""
    from typer.testing import CliRunner

    from uqs import cli

    result = CliRunner().invoke(cli.app, ["connector", "start", "crypto", "-n", flag, value])
    assert result.exit_code != 0
    assert not isinstance(result.exception, IndexError)
    assert f"{flag} names no" in log_text()


def test_start_crypto_recorder_rejects_non_cryptorust_dir(
    fake_paths: UqsPaths, monkeypatch, tmp_path
):
    monkeypatch.setenv(CRYPTORUST_ROOT_ENV, str(tmp_path / "not-a-checkout"))
    with pytest.raises(UqsError):
        crypto.start_crypto_recorder(fake_paths)


def _fake_cryptorust(root: Path, script: str) -> None:
    """A checkout whose built recorder is `script` (a shell script)."""
    (root / "target" / "debug").mkdir(parents=True)
    (root / "Cargo.toml").write_text("[package]\n")
    binary = root / "target" / "debug" / "kdb-market-data-recorder"
    binary.write_text(f"#!/bin/sh\n{script}\n")
    binary.chmod(0o755)


@pytest.fixture
def fake_recorder_start(fake_paths: UqsPaths, monkeypatch, tmp_path):
    """start_crypto_recorder with the build and stp1 lookup stubbed, and a short settle."""
    root = tmp_path / "cryptorust"
    root.mkdir()
    monkeypatch.setenv(CRYPTORUST_ROOT_ENV, str(root))
    monkeypatch.setattr(crypto.connection, "tickerplant_port", lambda paths, base_port=None: 7000)
    monkeypatch.setattr(crypto.connection, "tp_credential", lambda given=None: "feed:pass")
    real_run = subprocess.run

    def run(cmd, *args, **kwargs):
        if cmd[0] == "cargo":  # only the build is stubbed; `ps` and the rest are real
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
        return real_run(cmd, *args, **kwargs)

    monkeypatch.setattr(subprocess, "run", run)
    monkeypatch.setattr(crypto, "START_SETTLE_SECONDS", 0.5)
    return root


def test_start_crypto_recorder_that_exits_at_once_is_not_reported_started(
    fake_paths: UqsPaths, fake_recorder_start, monkeypatch
):
    """#3007: the recorder refused its config and exited; start said it was started."""
    # wait() returns the moment the fake exits, so a long settle costs nothing here - and a
    # loaded machine can take longer than the fixture's 0.5s just to start its shell
    monkeypatch.setattr(crypto, "START_SETTLE_SECONDS", 30.0)
    _fake_cryptorust(
        fake_recorder_start,
        'echo "Error: ParseError(unknown field top_n_levels)"; exit 1',
    )
    with pytest.raises(UqsError) as raised:
        crypto.start_crypto_recorder(fake_paths)
    message = str(raised.value)
    assert "exited with status 1" in message and "unknown field" in message
    assert str(fake_paths.log_dir / "crypto_recorder.log") in message
    assert not fake_paths.crypto_recorder_pid_path.exists(), "no pid of a dead process"
    assert crypto.is_crypto_recorder_running(fake_paths) is False


def test_start_crypto_recorder_that_stays_up_returns_its_pid(
    fake_paths: UqsPaths, fake_recorder_start
):
    _fake_cryptorust(fake_recorder_start, "exec sleep 30")
    pid = crypto.start_crypto_recorder(fake_paths)
    try:
        assert crypto.is_crypto_recorder_running(fake_paths) is True
        assert fake_paths.crypto_recorder_pid_path.read_text().startswith(f"{pid}\n")
    finally:
        crypto.stop_crypto_recorder(fake_paths, kill=True)


def test_crypto_recorder_status_when_never_started(fake_paths: UqsPaths):
    status = crypto.crypto_recorder_status(fake_paths)
    assert status["running"] == "False"
    assert status["pid"] == ""


def test_is_crypto_recorder_running_reflects_live_pid(fake_paths: UqsPaths):
    fake_paths.torqdata.mkdir(parents=True, exist_ok=True)
    fake_paths.crypto_recorder_pid_path.write_text(
        f"{os.getpid()}\n{process_identity(os.getpid())}\n"
    )
    assert crypto.is_crypto_recorder_running(fake_paths) is True


def test_is_crypto_recorder_running_false_for_dead_pid(fake_paths: UqsPaths):
    fake_paths.torqdata.mkdir(parents=True, exist_ok=True)
    # a pid essentially guaranteed not to be a running process
    fake_paths.crypto_recorder_pid_path.write_text("999999")
    assert crypto.is_crypto_recorder_running(fake_paths) is False


def test_stop_crypto_recorder_without_pidfile_says_none_ran(fake_paths: UqsPaths):
    """#3247: as every connector's stop does - nothing to stop is not an error."""
    assert crypto.stop_crypto_recorder(fake_paths) is None


# --- the PIPELINES registry ------------------------------------------------
#
# Ports, process.csv rows and database.q definitions are all derived from one
# Pipeline() entry each, so these tests guard the derivation rather than the
# nine literal dicts they replaced.


def test_pipeline_offsets_are_stable():
    """Offsets come from scripts/processes/process_ports.csv, the generated
    port lock, and a running demo's processes move if one changes. Pin every
    one that exists today: an edited or regenerated lock that moved a port
    fails here instead of silently breaking someone's running stack.

    A pin, not an inventory. A pipeline APPENDED after these moves no pinned
    offset, so it passes without an edit here - it only has to land above
    every pinned one, which is what "appended, never inserted" means.
    """
    pinned = {
        "fxfeed1": 19,
        "fxorderbookfeed1": 24,
        "cross1": 25,
        "widefeed1": 26,
        "vectorize1": 27,
        "tap1": 28,
        "fxtradesfeed1": 29,
        "posbook1": 30,
        # 31 was a markout job, retired: its row stays in
        # process_ports.csv so the offset is never handed to anything else.
        "deals_backfill1": 32,
        "events_backfill1": 33,
        # Appended last so the eleven above keep their ports; a new
        # pipeline inserted mid-list renumbers everything after it.
        # 34 was databento1, now the databento bundle's: its row stays in
        # process_ports.csv, so installing the bundle gives it the same port.
        "cryptomock1": 35,
        "executions1": 36,
        # 37 was marks1, retired: its row stays in process_ports.csv so the
        # offset is never handed to anything else.
        "fxordersfeed1": 38,
        "fxpositions1": 39,
        # 40 is databento_backfill1, the same bundle's.
        "upstream_backfill1": 41,
        "marketdata1": 42,
        "superbook1": 43,
        "arbitrage1": 44,
        "crossarb1": 45,
    }
    actual = PIPELINE_OFFSETS
    moved = {n: (o, actual.get(n)) for n, o in pinned.items() if actual.get(n) != o}
    assert not moved, f"pinned pipelines moved or vanished (pinned, now): {moved}"
    ceiling = max(pinned.values())
    inserted = {n: o for n, o in actual.items() if n not in pinned and o <= ceiling}
    assert not inserted, f"new pipelines must be appended after offset {ceiling}: {inserted}"


def test_pipeline_offsets_are_unique():
    offsets = list(PIPELINE_OFFSETS.values())
    assert len(offsets) == len(set(offsets))


def test_feed_and_etl_kinds_derive_proctype():
    for pipeline in PIPELINES:
        if pipeline.kind is PipelineKind.FEED:
            assert pipeline.proctype == "feed"
        elif pipeline.kind is PipelineKind.BACKFILL:
            # Its OWN proctype, because proctype is what discovery indexes by:
            # gethandlebytype on `backfill` must find backfill workers and not
            # the metrics pipelines they share a code path with.
            assert pipeline.proctype == "backfill"
        else:
            # A normalizer is an etl of one shape - it subscribes and
            # republishes - so discovery sees the two alike.
            assert pipeline.kind in (PipelineKind.ETL, PipelineKind.NORMALIZER)
            assert pipeline.proctype == "metrics"


def test_qpipe_library_loads_before_the_pipeline_that_needs_it():
    """scripts/processes/torq_pipeline.q must come FIRST in the load column: the
    pipeline script calls .qtorq.load_uqf at top level, and TorQ's
    .proc.reloadf each loads -load's files in the order given.
    """
    markout = BY_NAME["crypto_markout1"]
    assert markout.loads_qtorq
    loaded = markout.load_column().split()
    assert loaded[0].endswith(PIPELINE_LIB_SCRIPT)
    # The streaming jobs all run under one generic runner now; which job a
    # process runs is decided in q, from its own procname.
    assert loaded[1].endswith(STREAM_RUNNER_SCRIPT)


def test_pipelines_not_loading_qpipe_load_only_their_own_script():
    for pipeline in PIPELINES:
        if not pipeline.loads_qtorq:
            assert pipeline.load_column() == f"${{UQF_SCRIPTS}}/{pipeline.script}"
            assert PIPELINE_LIB_SCRIPT not in pipeline.load_column()


def test_every_pipeline_script_exists_on_disk():
    """Catches a typo in a Pipeline(script=...) at test time rather than as a
    process that silently fails to start.
    """
    scripts_dir = stack_paths.default_paths().scripts_dir
    for pipeline in PIPELINES:
        assert (scripts_dir / pipeline.script).is_file(), pipeline.script
        if pipeline.loads_qtorq:
            assert (scripts_dir / PIPELINE_LIB_SCRIPT).is_file()


def test_table_and_schema_are_declared_together():
    """A pipeline that names a published table must carry that table's
    definition, and vice versa - otherwise it publishes into a table the
    tickerplant has no schema for.
    """
    for pipeline in PIPELINES:
        assert (pipeline.owned_table is None) == (pipeline.schema is None), pipeline.procname
        if pipeline.owned_table:
            # Restated rather than inferred from the assert above: the
            # equivalence there means a table implies a schema, but nothing
            # in the type says so, and a reader (or a checker) should not
            # have to derive it two lines later.
            assert pipeline.schema is not None, pipeline.procname
            assert pipeline.schema.startswith(f"{pipeline.owned_table}:(["), pipeline.procname


def test_pipeline_rows_are_appended_to_the_base_rows(fake_paths: UqsPaths):
    rows = {r["procname"]: r for r in stack_procs.effective_process_rows(fake_paths)}
    for pipeline in PIPELINES:
        row = rows[pipeline.procname]
        assert row["port"] == f"{{KDBBASEPORT}}+{PIPELINE_OFFSETS[pipeline.procname]}"
        assert row["proctype"] == pipeline.proctype
        assert row["U"] == access_list.ACCESS_LIST
        assert row["localtime"] == pipeline.localtime
        assert row["startwithall"] == pipeline.startwithall
        assert row["load"] == pipeline.load_column()
        assert row["host"] == "localhost"
        assert row["qcmd"] == "q"


def test_no_pipeline_overrides_the_process_clock():
    """Every process reads the same clock, because the CODE names its own.

    This used to assert the opposite: five processes carried `localtime="0"`
    so that `.proc.cp[]` returned UTC, because `.u.upd` stamps data in UTC
    and comparing a local-time clock against it skews every comparison by the
    machine's offset. It was found live - markout scoring trades an hour
    before their horizon had elapsed on a UTC+1 machine.

    Starting one process on a different clock fixed that arithmetic and left
    a worse problem. The override spread by association rather than by need:
    of the five that carried it, `superbook` and `cross_arbitrage` read `.z.p`
    directly and never needed it, `marketdata` and `arbitrage` read no clock
    at all, and `cross1` - which compares `.proc.cp[]` against UTC data
    exactly as markout did - never got it and carried the bug.

    So the clock is named in the code now (`now:{[] .z.p}`), the override is
    gone, and the fleet reads one clock. A new `localtime="0"` means someone
    is fixing a timestamp bug in process configuration again, which is the
    thing that produced a permanent false `error` in monitor1's heartbeat
    table: crypto_markout1 stamped its heartbeat in UTC while the monitor compared
    against local time.
    """
    assert all(p.localtime == "1" for p in PIPELINES), [
        p.procname for p in PIPELINES if p.localtime != "1"
    ]


def test_tap_and_the_on_demand_chain_do_not_autostart():
    """The rows that deviate from the startwithall default, kept honest."""
    # Every backfill is a bounded job triggered with a range, so it never
    # belongs in `uqs start` - held as a RULE over the kind, so a new
    # worker is covered the moment it is declared.
    backfills = [p for p in PIPELINES if p.kind is PipelineKind.BACKFILL]
    assert backfills, "no backfill pipelines found - the rule below would hold vacuously"
    assert all(p.startwithall == "0" for p in backfills), [
        p.procname for p in backfills if p.startwithall != "0"
    ]
    # tap1 is a diagnostic subscriber, cryptomock1 a mock. cross1, widefeed1,
    # vectorize1 and the direct-arbitrage chain are on demand for
    # a different reason: the licence allows a q process sixteen inbound
    # connections and the default start would want more (#285). Each is a
    # leaf or a closed pair, so shedding it strands nothing - which is held
    # by test_every_on_demand_plant_client_still_has_a_producer_to_start_with.
    on_demand = {
        "tap1",
        "cryptomock1",
        "cross1",
        "widefeed1",
        "vectorize1",
        "superbook1",
        "arbitrage1",
        "crossarb1",
    }
    # And the ones `uqs start` does bring up. Pinned by name rather than
    # as "everything else", because a scaffolded job is written with
    # startwithall="0" - joining the default start is a connection-budget
    # decision someone makes on purpose, and this is where it gets recorded.
    always_on = {
        "fxfeed1",
        "fxorderbookfeed1",
        "fxtradesfeed1",
        "posbook1",
        "executions1",
        "marketdata1",
        "fxordersfeed1",
        "fxpositions1",
    }
    assert all(BY_NAME[n].startwithall == "0" for n in on_demand)
    assert all(BY_NAME[n].startwithall == "1" for n in always_on)
    unpinned = {
        p.procname for p in PIPELINES if p.startwithall == "1" and p.procname not in always_on
    }
    assert not unpinned, f"these start with the stack but are not in always_on: {unpinned}"


def _real_starter_pack_schema(paths: UqsPaths) -> None:
    """The starter pack's real database.q in the stand-in: its tables are read
    from q's metadata (#1781), which answers only for the file it was made from."""
    from uqs.model.plant_metadata import vendored_schema
    from uqs.paths import repo_root

    (paths.torqapphome / "database.q").write_text(vendored_schema(repo_root()).read_text())


def test_generated_schema_covers_every_published_table(fake_paths: UqsPaths):
    """Both directions, because for a long time this ran only one.

    The body used to be `if pipeline.schema: assert pipeline.schema in
    generated` - every declared schema reaches the generated file. That is
    not what the name says, and the gap was not hypothetical: fxpositions1
    declares `fx_position` and `fx_limit_breach`, carries no `schema`, and
    so contributed nothing to check. Both tables were defined in
    plant_tables.q all along, `database.q` never mentioned them, and the
    service published a correct book onto tables the plant had never heard
    of - silently, every five seconds, for as long as it had been running
    (#287).

    So the direction that matters is the other one: every table a pipeline
    sends rows to has a definition the tickerplant will load.
    """
    _real_starter_pack_schema(fake_paths)
    undefined = plant_schema.undefined_published_tables(fake_paths)
    assert not undefined, (
        "published with no definition in the generated database.q, so stp1 "
        f"would not know the table and the rows would go nowhere: {undefined}"
    )

    generated = plant_schema._generated_schema_content(fake_paths)
    # and the original direction, so a definition cannot quietly stop being
    # emitted either
    for pipeline in PIPELINES:
        if pipeline.schema:
            assert pipeline.schema in generated, pipeline.procname
    # and every table plant_tables.q defines, including the ones only an
    # outside producer writes (crypto_sim_fills from cryptorust's recorder,
    # kafka_message from a Kafka consumer) - no list names them
    for definition in schemas._definitions().values():
        assert definition in generated, definition.split(":")[0]


def test_declared_dataflow_edges_match_the_q_scripts():
    """Every pipeline's `subscribe_to`/`outputs` declaration agrees with the
    `.sub.subscribe` / `.u.upd` calls in its own
    script.

    `verify_pipeline_edges` existed and passed - when someone ran it by hand.
    Nothing exercised it in the suite, so a declaration could drift from the
    script it describes and the diagrams derived from it would go stale with
    no signal. That is the same dormant-guard shape as `.qetl.coverage.require_schema`
    before it was wired into a worker's init: a check that cannot fire
    protects nothing, and its existence reads as protection to anyone
    auditing the code.
    """
    problems = pipeline_edges.verify_pipeline_edges(
        stack_paths.default_paths().scripts_dir, PIPELINES
    )
    assert not problems, "\n".join(problems)


def test_the_edge_verifier_detects_a_drifted_declaration(tmp_path):
    """A verifier nobody has seen fail might match nothing.

    Make a copy of the tree in which one pipeline subscribes to a table the
    registry does not declare for it, point the verifier at that copy, and
    require the mismatch to be reported by pipeline name.

    Where the drift is INTRODUCED depends on the pipeline: a streaming job
    declares its edges in its own file under src/etl/streaming/, because the
    process script it runs under is generic and names no table at all.
    Anything else spells the subscribe out in its own script. Both paths are
    exercised here rather than assumed, so a pipeline moving from one to the
    other fails this test rather than quietly skipping the check.
    """
    real = stack_paths.default_paths().scripts_dir
    scripts = tmp_path / "scripts"
    scripts.mkdir()

    def _copy(name: str) -> None:
        # A script name carries its subdirectory since #241 foldered
        # scripts/, and that subdirectory is part of what lands in
        # process.csv - so the fake tree has to have it too.
        dest = scripts / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text((real / name).read_text())

    for pipeline in PIPELINES:
        _copy(pipeline.script)
    _copy(PIPELINE_LIB_SCRIPT)
    real_jobs = real.parent / "src" / "etl" / "streaming"
    jobs = tmp_path / "src" / "etl" / "streaming"
    jobs.mkdir(parents=True)
    for path in real_jobs.glob("*.q"):
        (jobs / path.name).write_text(path.read_text())

    # A pipeline that DEFERS its edges cannot drift from them - there is one
    # declaration, not two - so the verifier deliberately skips it and there
    # is nothing here to detect. What this test still has a job to check is
    # the other case: an entry that spells its edges out. Since every
    # streaming entry now defers, one is copied and given the edges back, so
    # the drift path stays exercised rather than quietly covering nothing.
    deferred = next(
        p
        for p in PIPELINES
        # ...and SUBSCRIBES: feeds defer too now that every entry is read
        # from q, and a feed has no subscription to drift.
        if p.subscribe_to is FROM_DECLARATION
        and p.script == STREAM_RUNNER_SCRIPT
        and p.subscribed_tables
    )
    target = replace(deferred, subscribe_to=deferred.subscribed_tables)
    first = target.subscribed_tables[0]

    if target.script == STREAM_RUNNER_SCRIPT:
        # The job file that claims this process - found the same way the
        # runner finds it, by procname, rather than by guessing the filename.
        job_file = next(
            path for path in jobs.glob("*.q") if f"`{target.procname};" in path.read_text()
        )
        original = job_file.read_text()
        # Inside the register call, not the first backtick-name in the file:
        # a job's own schemas and comments mention its tables by name long
        # before it declares them, and drifting one of those would leave the
        # declaration intact and this "negative" test passing over an
        # unmodified file.
        head, _, tail = original.partition(".qetl.job.stream.define[")
        assert tail, f"no .qetl.job.stream.define call in {job_file.name}"
        drifted_tail = tail.replace(f"`{first}", "`not_a_declared_table", 1)
        assert drifted_tail != tail
        job_file.write_text(head + ".qetl.job.stream.define[" + drifted_tail)
    else:
        original = (scripts / target.script).read_text()
        prefix = ".sub.subscribe[`"
        call = f"{prefix}{first}"
        if call not in original:
            raise AssertionError(f"no readable subscribe call for {first!r} in {target.script}")
        (scripts / target.script).write_text(
            original.replace(call, f"{prefix}not_a_declared_table", 1)
        )

    # The spelled-out copy is passed in, not PIPELINES: the real entry defers
    # and would report nothing, which is the point of the copy.
    problems = pipeline_edges.verify_pipeline_edges(
        scripts, [target, *(p for p in PIPELINES if p.procname != target.procname)]
    )
    assert any(target.procname in problem for problem in problems), problems


def test_pipeline_procnames_are_unique():
    """A procname identifies a process, so two entries cannot share one.

    Nothing enforced this. `PIPELINE_OFFSETS` and every lookup by name are
    dict comprehensions over `PIPELINES`, so a repeated name does not raise -
    it drops one pipeline from the registry and hands the survivor the
    other's port offset.
    """
    names = [pipeline.procname for pipeline in PIPELINES]
    assert len(names) == len(set(names)), f"duplicate procname in PIPELINES: {names}"


def test_monitor1_starts_with_the_stack_so_heartbeats_are_actually_collected():
    """The vendored overlay, in both directions: monitor1 on, feed1 off.

    Every process publishes a heartbeat; only monitor1 collects them.

    TorQ ships monitor1 `startwithall=0`, which made `.hb.hb` empty on a
    fully healthy stack and `uqs summary`'s Heartbeat column read
    "not collected" unless an operator knew to start one more process by
    hand. VENDORED_STARTWITHALL_OVERLAY fixes that without editing the
    vendored file.

    Read against the REAL vendored csv rather than the fixture's two-row
    stand-in, because the whole point is what upstream ships.
    """
    real = stack_paths.default_paths()
    vendored = (real.torqapphome / "appconfig" / "process.csv").read_text()
    upstream = {
        row["procname"]: row["startwithall"] for row in csv.DictReader(io.StringIO(vendored))
    }

    # If upstream ever flips this itself, the overlay becomes a no-op that
    # still looks load-bearing - fail here so it gets deleted instead.
    assert upstream["monitor1"] == "0", (
        "the vendored csv no longer ships monitor1 off by default - "
        "VENDORED_STARTWITHALL_OVERLAY is now redundant and should be removed"
    )

    # feed1 is the other half of the overlay, in the other direction: the
    # starter pack's random demo feed, turned OFF because fxfeed1 already
    # publishes `quote` and because it held one of the sixteen plant
    # connections the licence allows (#285).
    assert upstream["feed1"] == "1", (
        "the vendored csv no longer ships feed1 on by default - the feed1 half "
        "of VENDORED_STARTWITHALL_OVERLAY is now redundant and should be removed"
    )

    composed = {row["procname"]: row for row in stack_procs.effective_process_rows(real)}
    assert composed["monitor1"]["startwithall"] == "1"
    assert composed["feed1"]["startwithall"] == "0"

    # Nothing else moved: the overlay changes one field, on the processes it
    # names and no others.
    for procname, value in upstream.items():
        if procname in VENDORED_STARTWITHALL_OVERLAY:
            continue
        assert composed[procname]["startwithall"] == value, (
            f"{procname} changed, but the overlay only declares "
            f"{sorted(VENDORED_STARTWITHALL_OVERLAY)}"
        )


def test_an_operator_can_put_monitor1_back_to_the_upstream_default(
    fake_paths: UqsPaths,
):
    """The overlay is a default, not a decree.

    It sits at the vendored layer, so process_overrides.csv still outranks
    it - which is what makes it safe to change the shape of the running
    stack on everyone's behalf.
    """
    (fake_paths.torqapphome / "appconfig" / "process.csv").write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        "localhost,{KDBBASEPORT}+9,monitor,monitor1,,1,0,,,"
        "${KDBCODE}/processes/monitor.q,0,,q\n"
    )
    assert (
        stack_procs.get_process_config(fake_paths, "monitor1", base_port=7000)["startwithall"]
        == "1"
    )

    stack_procs.set_process_config(fake_paths, "monitor1", "startwithall", "0")
    assert (
        stack_procs.get_process_config(fake_paths, "monitor1", base_port=7000)["startwithall"]
        == "0"
    )


def test_the_process_csv_layers_compose_in_a_stated_order(fake_paths: UqsPaths):
    """What is the precedence between the vendored `process.csv`, the
    pipelines and `process_overrides.csv`?

    Answered by the code, asserted here so it stays answered. The order is:

        vendored process.csv  ->  PIPELINES  (appended)
        then process_overrides.csv applied LAST, per procname, field by field

    So an override wins over every other source, and the vendored file is
    never edited. The failure mode of an unstated precedence is "works on my
    machine"; this test sets the same field in two layers and checks which
    one wins, which is the only way an order is observable.
    """
    # the pipeline row supplies extras=""; an override says otherwise
    stack_procs.set_process_config(fake_paths, "fxfeed1", "extras", "from-override")

    row = stack_procs.get_process_config(fake_paths, "fxfeed1", base_port=7000)
    assert row["extras"] == "from-override", (
        "process_overrides.csv must outrank a pipeline's own row for the same field"
    )

    # ...and an override on a VENDORED process outranks the vendored file too,
    # without the vendored file being touched.
    stack_procs.set_process_config(fake_paths, "stp1", "extras", "vendored-overridden")
    assert stack_procs.get_process_config(fake_paths, "stp1", base_port=7000)["extras"] == (
        "vendored-overridden"
    )
    vendored = (fake_paths.torqapphome / "appconfig" / "process.csv").read_text()
    assert "vendored-overridden" not in vendored


def test_the_default_start_fits_inside_the_licence_connection_budget():
    """The stack must fit on the licence it is actually run under.

    The community edition in `~/.kx/kc.lic` refuses a q process's
    seventeenth concurrent inbound connection, and every streaming job is
    its own process holding one handle to stp1. The plant does not report
    the refusal in any way an operator sees: it resets the handle, the
    process retries forever inside `torq_stream.q`'s init, and a PID check
    calls it `up`. So going over the cap does not fail — it silently makes
    *which* jobs run depend on which sixteen won the race to start, and that
    changes on every boot. `fxpositions1` and `executions1` lost it (#285).

    Declaring a job and running it are separate decisions here: a pipeline
    that need not start with the stack says so with `startwithall="0"` and a
    note. This holds the sum.
    """
    clients = {
        p.procname
        for p in PIPELINES
        if p.startwithall == "1" and p.kind is not PipelineKind.BACKFILL
    } | pipeline_edges.VENDORED_PLANT_CLIENTS
    allowance = pipeline_edges.LICENCE_CONNECTION_LIMIT - pipeline_edges.INBOUND_RESERVE
    assert len(clients) <= allowance, (
        f"the default start opens {len(clients)} tickerplant connections but only "
        f"{allowance} are available: {sorted(clients)}"
    )


def test_the_connection_budget_check_fires_when_the_default_start_grows(
    monkeypatch: pytest.MonkeyPatch,
):
    """The gate, not just the current sum.

    A check that only ever passes is indistinguishable from one that cannot
    fail, so this turns every shed pipeline back on and asserts the message
    names them and says how to get back under.
    """
    grown = tuple(
        replace(p, startwithall="1") if p.kind is not PipelineKind.BACKFILL else p
        for p in PIPELINES
    )

    problems = pipeline_edges.verify_pipeline_edges(stack_paths.default_paths().scripts_dir, grown)
    budget = [p for p in problems if "tickerplant connections" in p]
    assert len(budget) == 1, problems
    assert 'startwithall="0"' in budget[0]
    # the ones this tree sheds on purpose have to be in the list, or the
    # message sends the reader looking in the wrong place
    for shed in ("cross1", "widefeed1", "vectorize1"):
        assert shed in budget[0]


def test_every_on_demand_plant_client_still_has_a_producer_to_start_with():
    """Shedding a process must leave it *startable*, not stranded.

    The point of `startwithall="0"` is that the job is still declared and
    one command away. That only holds if whatever publishes the tables it
    subscribes to is either in the default set or shed alongside it — a job
    whose producer was removed from the registry entirely would start and
    then consume nothing, which is the failure this guards.
    """
    producers: dict[str, set[str]] = {}
    for pipeline in PIPELINES:
        for table in pipeline.published_tables:
            producers.setdefault(table, set()).add(pipeline.procname)
    declared = {p.procname for p in PIPELINES}
    external = dependencies.external_producers(repo_root())
    for pipeline in PIPELINES:
        if pipeline.startwithall == "1" or pipeline.subscribes_dynamic:
            continue
        for table in pipeline.subscribed_tables:
            # A table fed from outside the stack has no in-stack producer by
            # definition. Read from what the connectors produce rather than
            # named here: this was a hardcoded `databento_mbp10` until a
            # second external feed arrived, and a list that has to be
            # remembered in two places is one that will be updated in one.
            if table in external:
                continue
            assert producers.get(table, set()) & declared, (
                f"{pipeline.procname} is on-demand and subscribes to {table!r}, "
                "which no declared pipeline publishes - starting it would consume "
                "nothing"
            )


def test_a_pipeline_publishing_an_undefined_table_is_reported(
    fake_paths: UqsPaths, monkeypatch: pytest.MonkeyPatch
):
    """The gate firing, which is the half #287 never had.

    The old check could not fail for the case it was named after: it
    iterated declared *schemas*, so a pipeline that declared a publish and
    no schema contributed nothing to assert. This adds one and expects to
    be told.
    """
    invented = replace(
        BY_NAME["fxpositions1"],
        procname="ghost1",
        # An invented process has no q file to defer to, so it states its
        # own edges - which is the resolver's strictness working.
        subscribe_to=(),
        publishes=("fx_position", "a_table_nothing_defines"),
    )
    monkeypatch.setattr(plant_schema, "PIPELINES", (*PIPELINES, invented))
    _real_starter_pack_schema(fake_paths)

    undefined = plant_schema.undefined_published_tables(fake_paths)
    assert len(undefined) == 1, undefined
    assert "a_table_nothing_defines" in undefined[0]
    # and it names who to go and ask
    assert "ghost1" in undefined[0]


def test_the_fx_positions_tables_reach_the_tickerplant(fake_paths: UqsPaths):
    """The regression itself, named so it cannot be quietly undone.

    fxpositions1 publishes two tables and owns neither `table` nor
    `schema`. Both were defined in plant_tables.q and neither reached
    `database.q`, so the whole FX positions service published into nothing.
    """
    generated = plant_schema._generated_schema_content(fake_paths)
    assert schemas.definition("fx_position") in generated
    assert schemas.definition("fx_limit_breach") in generated
    assert plant_schema._published_tables([BY_NAME["fxpositions1"]]) == {
        "fx_position",
        "fx_limit_breach",
        "fx_position_open",
        "config_change",
    }


# ----------------------------------------------------- the renamed data dir


def _data_dir_paths(tmp_path):
    """Only the two fields the migration guard looks at."""
    return UqsPaths(
        repo_root=tmp_path,
        torqhome=tmp_path / "lib" / "torq",
        torqapphome=tmp_path / "lib" / "starter",
        torqdata=tmp_path / "output" / "uqs",
        scripts_dir=tmp_path / "scripts",
        orchestrator_dir=tmp_path / "python" / "uqs",
    )


def test_a_fresh_checkout_is_not_asked_to_migrate_anything(tmp_path):
    """Neither directory exists, which is every first run and every CI job.

    This is the assertion that stops the guard from being a permanent error
    for people who never had the old name.
    """
    check_data_dir_was_migrated(_data_dir_paths(tmp_path))


def test_the_new_data_dir_alone_is_fine(tmp_path):
    paths = _data_dir_paths(tmp_path)
    paths.torqdata.mkdir(parents=True)
    check_data_dir_was_migrated(paths)


def test_the_old_data_dir_alone_is_refused_with_the_command_that_fixes_it(tmp_path):
    """The failure this exists to prevent is silent: bootstrap regenerates
    process.csv and database.q on every command, so the stack would have
    started cleanly against an empty HDB and every historical query would
    have returned no rows rather than erroring.

    The message must carry the `mv`, because a reader who has just pulled has
    no reason to know the directory was renamed at all.
    """
    paths = _data_dir_paths(tmp_path)
    (tmp_path / "scripts" / "output" / "uqf-stack").mkdir(parents=True)
    with pytest.raises(UqsError) as exc:
        check_data_dir_was_migrated(paths)
    message = str(exc.value)
    assert "mv " in message
    assert "uqf-stack" in message and str(paths.torqdata) in message
    assert "empty HDB" in message


def test_the_data_dir_under_scripts_is_refused_with_the_command_that_moves_it(tmp_path):
    """The second move: out of scripts/ into output/. Same silent failure
    if it is skipped, so the same refusal - and the `mkdir -p`, because
    output/ does not exist on a checkout that has only ever used scripts/."""
    paths = _data_dir_paths(tmp_path)
    old = tmp_path / "scripts" / "output" / "uqs"
    old.mkdir(parents=True)
    with pytest.raises(UqsError) as exc:
        check_data_dir_was_migrated(paths)
    message = str(exc.value)
    assert f"mkdir -p {paths.torqdata.parent} && mv {old} {paths.torqdata}" in message


def test_the_newer_old_location_is_the_one_moved_when_both_remain(tmp_path):
    """scripts/output/uqs holds the data the stack last wrote; uqf-stack is
    what was left behind by a copy rather than a move the first time."""
    paths = _data_dir_paths(tmp_path)
    (tmp_path / "scripts" / "output" / "uqs").mkdir(parents=True)
    (tmp_path / "scripts" / "output" / "uqf-stack").mkdir(parents=True)
    with pytest.raises(UqsError) as exc:
        check_data_dir_was_migrated(paths)
    assert f"mv {tmp_path / 'scripts' / 'output' / 'uqs'} " in str(exc.value)


def test_the_refusal_does_not_tell_you_to_stop_the_stack_first(tmp_path):
    """The first version of this message said "Stop the stack, then: mv ...",
    which is an order this guard makes impossible.

    `stop` reaches the guard through `bootstrap`, so it is refused like
    everything else - and that is deliberate, because `process.csv` lives
    inside the data directory and a bootstrap allowed through would CREATE the
    new one, leaving both present, the guard permanently quiet and the old HDB
    orphaned in silence.

    Since the block cannot move, the instruction has to. The move needs no
    downtime: every location is inside the one checkout, so `mv` is a rename on
    one filesystem and every running process keeps its open files.
    """
    paths = _data_dir_paths(tmp_path)
    (tmp_path / "scripts" / "output" / "uqf-stack").mkdir(parents=True)
    with pytest.raises(UqsError) as exc:
        check_data_dir_was_migrated(paths)
    message = str(exc.value).lower()
    assert "stop the stack" not in message, (
        "the guard blocks `stop`, so telling the reader to stop first is a deadlock"
    )
    assert "safe with the stack up" in message


def test_both_present_is_allowed_rather_than_guessed_at(tmp_path):
    """A copy rather than a move is a legitimate thing to have done - keeping
    the old tree as a backup. Refusing would force a choice the tool is not
    entitled to make."""
    paths = _data_dir_paths(tmp_path)
    paths.torqdata.mkdir(parents=True)
    (tmp_path / "scripts" / "output" / "uqf-stack").mkdir(parents=True)
    check_data_dir_was_migrated(paths)


def test_gateway1_loads_the_desk_catalog_after_its_own_script():
    """The other vendored overlay: `.qcat` has to be on the gateway, because
    that is the process the front end's `Gateway.call` reaches.

    Read against the REAL vendored csv, for the reason the startwithall test
    gives: the point is what upstream ships. Order matters and is asserted -
    the vendored script must load FIRST, since appending to the `load` column
    is what makes this an overlay rather than a replacement.
    """
    real = stack_paths.default_paths()
    vendored = (real.torqapphome / "appconfig" / "process.csv").read_text()
    upstream = {row["procname"]: row["load"] for row in csv.DictReader(io.StringIO(vendored))}

    composed = {row["procname"]: row for row in stack_procs.effective_process_rows(real)}
    loaded = composed["gateway1"]["load"].split()

    assert loaded[0] == upstream["gateway1"], (
        "the vendored gateway script must still load first - this overlay appends"
    )
    # pathed through the env var the pipeline rows use, not a literal path
    assert "${UQF_SCRIPTS}/processes/uqs_catalog.q" in loaded[1:]
    # The frontend's /coverage calls .qetl.coverage.compose and gaps on the
    # gateway; without this they are undefined names there.
    assert "${UQF_ROOT}/src/etl/core/intervals.q" in loaded[1:]
    # `uqs job progress` runs .qetl.metrics.progress here, over job_metrics rows (#3603).
    assert "${UQF_ROOT}/src/etl/core/metrics_progress.q" in loaded[1:]


def test_hdb1_loads_the_metatables_after_its_database():
    """DQE sends `.dqe.uqf_metatable` to hdb1 by value and it runs there, so
    `.qf.util` has to be loaded on hdb1 - after the database, which the vendored
    `load` column names and must stay first."""
    real = stack_paths.default_paths()
    vendored = (real.torqapphome / "appconfig" / "process.csv").read_text()
    upstream = {row["procname"]: row["load"] for row in csv.DictReader(io.StringIO(vendored))}
    composed = {row["procname"]: row for row in stack_procs.effective_process_rows(real)}

    assert composed["hdb1"]["load"].split() == [
        upstream["hdb1"],
        # whether the database is mounted, and the declared tables it lacks yet; the log with them
        *fence_load.FIRST_DAY,
        "${UQF_ROOT}/src/metadata/metatables.q",
        # the query road the mapped reads are logged through, which stands alone
        "${UQF_ROOT}/src/etl/core/declared.q",
        "${UQF_ROOT}/src/etl/core/qsql_text.q",
        "${UQF_ROOT}/src/etl/core/query_log.q",
        # a markout's as-of join runs here, against the mapped partitions (#2288)
        "${UQF_ROOT}/src/etl/core/mapped_books.q",
        "${UQF_ROOT}/src/etl/core/mapped_depth.q",
        # a reference price's trailing windows are read here too (#3009)
        "${UQF_ROOT}/src/etl/core/mapped_windows.q",
    ]


def test_dqe1_is_pointed_at_the_generated_config_before_its_own_script_loads():
    """dqe.q reads `.dqe.configcsv` once, as it loads, keeping a value that is
    already set - so the file that sets it must come FIRST, and the adapter it
    schedules after."""
    real = stack_paths.default_paths()
    vendored = (real.torqapphome / "appconfig" / "process.csv").read_text()
    upstream = {row["procname"]: row["load"] for row in csv.DictReader(io.StringIO(vendored))}
    composed = {row["procname"]: row for row in stack_procs.effective_process_rows(real)}

    assert composed["dqe1"]["load"].split() == [
        "${UQF_SCRIPTS}/processes/uqs_dqe_config.q",
        upstream["dqe1"],
        "${UQF_ROOT}/src/metadata/metatables.q",
        "${UQF_SCRIPTS}/processes/torq_metatables.q",
    ]


def test_every_overlaid_file_exists():
    """A path in the `load` column that does not exist fails only when that
    process starts - and dqe1 does not start with the stack."""
    real = stack_paths.default_paths()
    roots = {
        "${UQF_ROOT}": real.repo_root,
        "${UQF_SCRIPTS}": real.scripts_dir,
        "${KDBCODE}": real.torqhome / "code",
    }
    for before, after in stack_procs.VENDORED_LOAD_OVERLAY.values():
        for entry in (*before, *after):
            var, rest = entry.split("/", 1)
            assert (roots[var] / rest).is_file(), entry


def test_dqe1_still_does_not_start_with_the_stack():
    """Starting DQE is a separate decision from wiring it: dqe.q subscribes to
    the tickerplant, and stp1's inbound budget has one slot to spare."""
    real = stack_paths.default_paths()
    composed = {row["procname"]: row for row in stack_procs.effective_process_rows(real)}
    assert composed["dqe1"]["startwithall"] == "0"
    assert composed["dqedb1"]["startwithall"] == "0"


def test_the_load_overlay_touches_no_other_process():
    """A vendored row this tree does not mean to change must come through
    byte-identical - the failure mode of a field-level overlay is reaching
    one row too many."""
    real = stack_paths.default_paths()
    vendored = {
        row["procname"]: row["load"]
        for row in csv.DictReader(
            io.StringIO((real.torqapphome / "appconfig" / "process.csv").read_text())
        )
    }
    composed = {row["procname"]: row for row in stack_procs.effective_process_rows(real)}
    for procname, original in vendored.items():
        if procname in stack_procs.VENDORED_LOAD_OVERLAY:
            continue
        assert composed[procname]["load"] == original, f"{procname}'s load column was altered"


# ------------------------------------- monitor1's per-retry log lines, off


def test_monitor1_starts_without_tracing_every_retry():
    """monitor1 retries each stopped optional process every five minutes, and
    with TorQ's default `.servers.DEBUG:1b` logs two INFO lines per attempt.
    The override turns those lines off and leaves the retries alone. Read
    against the real vendored csv, as the overlay tests above are."""
    rows = {
        r["procname"]: r for r in stack_procs.effective_process_rows(stack_paths.default_paths())
    }
    extras = rows["monitor1"]["extras"].split()
    assert "-.servers.DEBUG" in extras
    assert extras[extras.index("-.servers.DEBUG") + 1] == "0"
    assert "-.servers.CONNECTIONS" in extras, "the connection budget is still passed beside it"
    others = [
        name
        for name, row in rows.items()
        if name != "monitor1" and "-.servers.DEBUG" in row["extras"]
    ]
    assert others == [], "only monitor1 retries the whole fleet; nothing else is quietened"


def test_servers_debug_is_still_what_gates_the_retry_lines():
    """The override works only while TorQ gates both lines on `.servers.DEBUG`
    and defines it in its settings - which `.proc.override` requires, since it
    only overrides a variable that already exists. If an upgrade moves either,
    the override silently does nothing; fail here instead."""
    torq = stack_paths.default_paths().torqhome
    track = (torq / "code" / "handlers" / "trackservers.q").read_text()
    assert 'if[DEBUG;.lg.o[`conn;"attempting to open handle to "' in track
    assert 'if[DEBUG;.lg.o[`conn;"connection to "' in track
    assert "procupdate:{[procs] addprocs[procs;exec distinct proctype from procs;0b];}" in track, (
        "a process started by hand is no longer added unconnected - re-check whether "
        "monitor1 still needs its retries, which is why only the lines were turned off"
    )
    settings = (torq / "config" / "settings" / "default.q").read_text()
    servers = settings.split("\\d .servers", 1)[1].split("\n\\d ", 1)[0]
    assert re.search(r"(?m)^DEBUG:1b", servers), ".servers.DEBUG is no longer set in the settings"


# ------------------------------------- one composition of process.csv (#624)


def test_monitor1_plans_its_connections_from_the_overridden_fleet(
    fake_paths: UqsPaths, monkeypatch
):
    """The budget used to be decided before process_overrides.csv applied, so
    `config set X startwithall=...` never reached it."""
    seen: list[list[dict[str, str]]] = []

    def plan(paths, rows, selected=None):
        seen.append([dict(r) for r in rows])
        return ""

    monkeypatch.setattr(stack_procs, "monitor_connection_extras", plan)
    (fake_paths.torqapphome / "appconfig" / "process.csv").write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        "localhost,{KDBBASEPORT}+9,monitor,monitor1,,1,0,,,${KDBCODE}/processes/monitor.q,1,,q\n"
        "localhost,{KDBBASEPORT}+2,rdb,rdb1,,1,0,,,${KDBCODE}/processes/rdb.q,1,,q\n"
    )
    stack_procs.set_process_config(fake_paths, "rdb1", "startwithall", "0")
    stack_procs.effective_process_rows(fake_paths)
    planned = {r["procname"]: r for r in seen[-1]}
    assert planned["rdb1"]["startwithall"] == "0", "the plan sees the operator's override"


def test_an_override_of_monitor1s_own_extras_still_wins(fake_paths: UqsPaths):
    (fake_paths.torqapphome / "appconfig" / "process.csv").write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        "localhost,{KDBBASEPORT}+9,monitor,monitor1,,1,0,,,${KDBCODE}/processes/monitor.q,1,,q\n"
    )
    stack_procs.set_process_config(fake_paths, "monitor1", "extras", "-mine 1")
    rows = {r["procname"]: r for r in stack_procs.effective_process_rows(fake_paths)}
    assert rows["monitor1"]["extras"] == "-mine 1"


def _monitor_connections(rows: list[dict[str, str]]) -> list[str]:
    """The proctypes monitor1's composed `extras` subscribe it to."""
    extras = next(r["extras"] for r in rows if r["procname"] == "monitor1")
    match = re.search(r"-\.servers\.CONNECTIONS ((?:\S+ )*?)(?=-|$)", extras)
    assert match, extras
    return match.group(1).split()


@pytest.fixture
def _community_licence(monkeypatch):
    """The real tree on the community licence, with no operator overrides:
    the budget the committed profiles are sized for."""
    for name in ("UQS_LICENCE_CONNECTIONS", "UQS_RUNTIME"):
        monkeypatch.delenv(name, raising=False)
    # Whichever q runs the suite (CI's is PeachQ, which has no cap).
    monkeypatch.setattr("uqs.model.profiles.q_impl", lambda env=None: "kdbx")
    monkeypatch.setattr(stack_procs, "_read_overrides", lambda paths: {})


@pytest.mark.usefixtures("_community_licence")
def test_a_profile_start_plans_monitor1_against_the_profiles_fleet():
    """#1318, over the real tree. The default start's fleet is over budget
    and gives up `feed`; `--profile crypto` starts twenty processes (the two
    normalizers crypto_markout1 reads through since #1936 among them), and its
    only producer - cryptomock1, a `feed` - got no heartbeat subscription
    because the plan it was handed was the default fleet's. Essential lost
    reporter1 and housekeeping1 the same way. (tpreplay1's `tickerlogreplay` is
    not on the vendored list, so no plan hears it.)"""
    real = stack_paths.default_paths()
    default = _monitor_connections(stack_procs.effective_process_rows(real))
    assert "feed" not in default, "the default fleet does give feed up"
    crypto = _monitor_connections(
        stack_procs.effective_process_rows(real, selected=profiles.resolve(["crypto"]))
    )
    assert "feed" in crypto, "cryptomock1 is heard under the profile it belongs to"
    essential = _monitor_connections(
        stack_procs.effective_process_rows(real, selected=profiles.resolve(["essential"]))
    )
    assert {"reporter", "housekeeping"} <= set(essential)
    # twenty handles no longer all fit: the plan gives up the sortworkers first, the least
    # useful to watch, then housekeeping, and keeps every process type the crypto chain runs as
    assert stack_procs.monitor_dropped_proctypes(real, profiles.resolve(["crypto"])) == [
        "sortworker",
        "housekeeping",
    ]


@pytest.mark.usefixtures("_community_licence")
def test_a_start_with_no_set_keeps_the_default_fleets_plan():
    """`uqs start` with nothing recorded is the `startwithall=1` fleet, as
    before: the plan written and the gap reported are unchanged."""
    real = stack_paths.default_paths()
    rows = stack_procs.effective_process_rows(real)
    kept, dropped = monitor_budget.monitor_connection_plan(
        monitor_budget.monitor_connections(real, rows), rows, profiles.licence_limit()
    )
    assert _monitor_connections(rows) == kept
    assert _monitor_connections(stack_procs.effective_process_rows(real, selected=None)) == kept
    running = {r["proctype"] for r in rows if r["startwithall"] == "1"}
    assert stack_procs.monitor_dropped_proctypes(real) == [p for p in dropped if p in running]


def test_bootstrap_plans_monitor1_for_the_set_it_is_handed(fake_paths: UqsPaths, monkeypatch):
    """bootstrap composes process.csv for every command and used to never
    see a profile start's set: the plan is now made for the set the start is
    about to record, or the recorded one when a stop or summary bootstraps."""
    seen: list[Any] = []
    compose = stack_procs.effective_process_rows

    def record(paths, default_qcmd=None, selected=None):
        seen.append(selected)
        return compose(paths, default_qcmd=default_qcmd, selected=selected)

    fake_which(monkeypatch, other="/usr/bin/true")
    monkeypatch.setattr(runtime, "effective_process_rows", record)
    runtime.bootstrap(fake_paths, base_port=7000, selected=("discovery1", "stp1"))
    runtime.bootstrap(fake_paths, base_port=7000)
    deployment.select(fake_paths, ["stp1"])
    runtime.bootstrap(fake_paths, base_port=7000)
    assert seen == [("discovery1", "stp1"), None, ("stp1",)]


def test_no_module_outside_procs_merges_the_overrides_itself():
    """The re-merge idiom - overrides looked up per row - lives only in
    procs.effective_process_rows, so no reader can forget it again. (Listing
    the overrides themselves, as `uqs list overrides` does, is not a merge.)"""
    src = Path(__file__).resolve().parents[1] / "src" / "uqs"
    offenders = [
        str(p.relative_to(src))
        for p in src.rglob("*.py")
        if p.name != "procs.py" and 'overrides.get(row["procname"]' in p.read_text()
    ]
    assert offenders == []


# ---------------------------------------------- one pip rule (#623)


def test_no_pip_factor_literal_is_left_in_src():
    """`pip_factor:` followed by a number is a hand-typed factor; every one
    now comes from .qf.px.pip_factor."""
    root = Path(__file__).resolve().parents[3] / "src"
    hits = [
        f"{p.relative_to(root)}:{n}"
        for p in root.rglob("*.q")
        for n, line in enumerate(p.read_text().splitlines(), 1)
        if re.search(r"\bpip_factor:\s*[0-9]", line) and not line.lstrip().startswith("/")
    ]
    assert hits == []


def test_clean_of_a_symlinked_data_dir_is_refused_naming_the_target(tmp_path, monkeypatch):
    """STACKA-18: removing the link removed none of the data, reported it cleaned, and
    left it orphaned where the link pointed."""
    target = tmp_path / "big" / "data"
    _tree(target)
    link = tmp_path / "output" / "uqs"
    link.parent.mkdir()
    link.symlink_to(target, target_is_directory=True)
    paths = UqsPaths(
        repo_root=tmp_path, torqhome=tmp_path / "torq", torqapphome=tmp_path / "app",
        torqdata=link, scripts_dir=tmp_path / "scripts", orchestrator_dir=tmp_path / "orch",
    )  # fmt: skip
    monkeypatch.setattr(stack_clean, "refuse_while_running", lambda paths: None)
    with pytest.raises(UqsError, match=rf"is a symlink to {re.escape(str(target.resolve()))}"):
        stack_clean.clean(paths)
    assert link.is_symlink() and (target / "hdb").is_dir(), "nothing was removed"
    taken = [e.name for e, _s in stack_clean.clean(paths, ".")]  # tplogs only when named
    assert taken == ["hdb", "logs"] and link.is_symlink()
    # and the file that says the HDB was emptied on purpose, since the logs of its days are left
    assert sorted(e.name for e in target.iterdir()) == ["hdb.new", "tplogs"]


def test_the_symlinked_data_dir_refusal_advises_a_match_that_takes_tplogs(tmp_path):
    """#3396 CLIB3-16: the refusal advised `--match .`, which leaves tplogs/ behind.
    The pattern it advises now takes every entry, tplogs/ included."""
    target = tmp_path / "data"
    _tree(target)
    link = tmp_path / "uqs"
    link.symlink_to(target, target_is_directory=True)
    paths = cast(Any, SimpleNamespace(torqdata=link))
    with pytest.raises(UqsError) as refused:
        stack_clean.clean_targets(paths)
    advised = re.search(r"`--match '([^']+)'`", str(refused.value))
    assert advised, str(refused.value)
    taken = sorted(e.name for e, _s in stack_clean.clean_targets(paths, advised.group(1)))
    assert taken == sorted(e.name for e in target.iterdir()) and "tplogs" in taken


def test_two_refused_rows_never_block_each_other_s_repair(fake_paths):
    """Each row's `config set` and `unset` was refused by the other row, each naming the
    other's command: only a hand edit got out."""
    rows = "procname,field,value\ndiscovery1,extras, -a\nstp1,extras, -b\n"
    fake_paths.overrides_path.parent.mkdir(parents=True, exist_ok=True)
    fake_paths.overrides_path.write_text(rows)
    with pytest.raises(UqsError) as refused:
        stack_procs.list_process_names(fake_paths)
    said = str(refused.value)  # both at once, so what it prints can be followed
    assert (
        "`uqs config unset discovery1 extras`" in said and "`uqs config unset stp1 extras`" in said
    )
    with pytest.raises(UqsError, match="spaces|space"):
        stack_procs.set_process_config(
            fake_paths, "discovery1", "extras", " -c"
        )  # judged itself, still
    process_unset.unset_process_config(fake_paths, "discovery1", ["extras"])
    stack_procs.set_process_config(fake_paths, "stp1", "extras", "-b")
    assert fake_paths.overrides_path.read_text() == "procname,field,value\nstp1,extras,-b\n"
    assert "discovery1" in stack_procs.list_process_names(fake_paths)
