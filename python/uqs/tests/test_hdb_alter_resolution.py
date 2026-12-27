"""Which HDB `uqs data check` / `alter` act on, and the refusals before any q runs (#1755).

No q here: the resolution from --target, --attachment and --hdb, the writers check,
the reader reload and ssh's own failure are all decided in Python. What the q
script then does to a database is test_hdb_alter_cli.py's (and the q suite's,
tests/q/test_hdb_alter.q).
"""

from __future__ import annotations

import os
import subprocess
from dataclasses import replace
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any, cast

import pytest
from attach_backfill_support import HdbStack, save_attachment
from attach_support import ListedHosts
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.attach import backfill_admission, backfill_owner, hdb_where, service
from uqs.attach import config as attach_config
from uqs.attach.config import AttachmentError
from uqs.attach.facts import Host
from uqs.cli.common import shared, target_confirm
from uqs.cli.common.shared import app
from uqs.cli.data import hdb_scope, hdb_waivers
from uqs.cli.target import target
from uqs.deploy import control
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, paths_for_root
from uqs.stack import hdb_remote
from uqs.stack.hdb_alter import Request

UQF_ROOT = Path(__file__).resolve().parents[3]


@pytest.fixture
def stack(monkeypatch, tmp_path):
    """An attachment `pb` on a scripted stack whose wdb writes `tmp_path/hdb`."""
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    fake = HdbStack(hdb)
    # 'testhost' is another machine: the commands would reach it over ssh
    monkeypatch.setattr(hdb_where, "HOST", Host(local_names=("localhost",)))
    return fake, hdb


# ------------------------------------------------------------------ --attachment


def test_the_pinned_hdb_is_used_and_named(stack):
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    assert where.hdb == str(hdb)
    assert "pinned storage.hdb_dir" in where.source
    assert where.ssh == "testhost", "the stack's host, as the current user, when none is set"


def test_without_a_pin_the_live_wdb_s_hdbdir_is_used_and_named(stack):
    fake, hdb = stack
    save_attachment("pb", hdb, pin=False)
    where = hdb_where.resolve("pb", fake, writes=False)
    assert where.hdb == str(hdb)
    assert "wdb1's .wdb.hdbdir" in where.source


def test_a_pin_the_live_wdb_contradicts_is_refused(stack, tmp_path):
    fake, hdb = stack
    save_attachment("pb", tmp_path / "elsewhere")
    with pytest.raises(AttachmentError, match=r"wdb1 reports .*ambiguous"):
        hdb_where.resolve("pb", fake, writes=True)


def test_no_pin_and_no_live_wdb_is_refused(stack):
    fake, hdb = stack
    save_attachment("pb", hdb, pin=False)
    fake.down.add(fake.named("wdb1")["port"])
    with pytest.raises(AttachmentError, match="no live wdb reports one"):
        hdb_where.resolve("pb", fake, writes=False)


def test_wdbs_listed_on_another_host_than_a_local_stack_host_are_reached_over_ssh(
    stack, monkeypatch
):
    """Two-host layout: stack.host is this machine, the wdb that writes the HDB is on hostb
    - editing this machine's copy of the pinned path edited nothing the wdb writes."""
    fake, hdb = stack
    here = Host(local_names=("localhost", "testhost"))
    monkeypatch.setattr(hdb_where, "HOST", here)
    for p in fake.procs.values():
        if p["procname"] in ("wdb1", "hdb1"):
            p["host"] = "hostb"
    fake.refresh_discovery()
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, host=here, writes=True)
    assert where.ssh == "hostb"


def test_the_attachment_s_ssh_setting_wins_and_a_local_stack_needs_none(stack, monkeypatch):
    fake, hdb = stack
    att = save_attachment("pb", hdb)
    assert hdb_where.ssh_destination(att)[0] == "testhost"
    with_ssh = replace(att, stack=replace(att.stack, ssh="torq@prod"))
    dest, setting = hdb_where.ssh_destination(with_ssh)
    assert dest == "torq@prod" and "ssh 'torq@prod'" in setting
    here = Host(local_names=("testhost",))
    assert hdb_where.ssh_destination(att, here) == (None, "")


def test_the_table_defaults_to_the_attachment_s_own(stack):
    fake, hdb = stack
    save_attachment("pb", hdb)
    assert hdb_where.resolve("pb", fake, writes=True).table == "duckdb_deals"


# ------------------------------------------------------------------ writers


def test_a_live_backfill_owner_is_refused(stack):
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    backfill_owner.claim("pb", "duckdb_deals_backfill", os.getpid(), "abc")
    with pytest.raises(AttachmentError, match="attached backfill running"):
        hdb_where.refuse_running_writers(where, fake)


def test_a_receiver_another_attach_root_started_is_refused(stack, monkeypatch, tmp_path):
    """Its owner record lies under the other root; the one beside the journal is shared."""
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    monkeypatch.setattr(service, "ipc_for", lambda att: fake)
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "status"))
    state = tmp_path / "status" / "attached" / "pb-0123456789ab"
    until = datetime.now(UTC) + timedelta(hours=1)
    backfill_owner.claim(
        "pb",
        "uqs-receiver",
        os.getpid(),
        "0123456789ab",
        tmp_path / "other",
        journal=(state, until),
    )
    with pytest.raises(AttachmentError, match="another receiver or import is working on"):
        hdb_waivers.writers(_attach_handle(where))


#: apply_plan hands the request to Handle.run, which these tests replace.
NO_REQUEST = cast(Request, None)


def _attach_handle(where) -> hdb_scope.Handle:
    return hdb_scope.Handle("attach", where.hdb, where.source, paths_for_root(UQF_ROOT), where)


def test_writers_are_checked_again_after_the_prompt_under_the_lock(stack, monkeypatch):
    """A backfill that starts while the operator reads the prompt is refused before
    the write, not only before the question (#2984)."""
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    monkeypatch.setattr(service, "ipc_for", lambda att: fake)

    def answer_late(question, *, yes):
        backfill_owner.claim("pb", "duckdb_deals_backfill", os.getpid(), "abc")

    monkeypatch.setattr(hdb_scope.safety, "confirm", answer_late)
    ran = []
    monkeypatch.setattr(hdb_scope.Handle, "run", lambda self, req, apply: ran.append(req))
    with pytest.raises(AttachmentError, match="attached backfill running"):
        hdb_scope.apply_plan(_attach_handle(where), NO_REQUEST, as_json=False, yes=True, what="x")
    assert ran == [], "nothing was written"


def test_the_write_holds_the_attachment_lock(stack, monkeypatch):
    """While the write runs, a backfill or receiver start - which takes the same
    lock - is refused (#2984)."""
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    monkeypatch.setattr(service, "ipc_for", lambda att: fake)
    monkeypatch.setattr(hdb_scope.safety, "confirm", lambda question, *, yes: None)
    monkeypatch.setattr(hdb_scope, "readers", lambda handle: [])

    def write(self, req, apply):
        with pytest.raises(AttachmentError, match="another uqs operation"):
            with attach_config.locked("pb"):
                pass
        return {"status": "applied"}

    monkeypatch.setattr(hdb_scope.Handle, "run", write)
    result = hdb_scope.apply_plan(
        _attach_handle(where), NO_REQUEST, as_json=False, yes=True, what="x"
    )
    assert result["status"] == "applied"


def test_an_end_of_day_reload_in_progress_is_refused(stack):
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    fake.state_over["wdb1"] = {"reloadcomplete": False}
    with pytest.raises(AttachmentError, match="end-of-day reload in progress"):
        hdb_where.refuse_running_writers(where, fake)
    fake.state_over["wdb1"] = {}
    hdb_where.refuse_running_writers(where, fake)


@pytest.mark.parametrize(
    ("now", "said"),
    [
        ("2026.10.16D23:30:00.000000000", "30 minutes away"),
        ("2026.10.16D00:20:00.000000000", "last end of day was 20 minutes ago"),
    ],
)
def test_a_change_near_end_of_day_is_refused(stack, now, said):
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    fake.state_over["wdb1"] = {"now": now}
    with pytest.raises(AttachmentError, match=said):
        hdb_where.refuse_running_writers(where, fake)


def test_a_writer_that_does_not_report_its_clock_is_refused(stack):
    fake, hdb = stack
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    fake.state_over["wdb1"] = {"next_roll": ""}
    with pytest.raises(AttachmentError, match="does not report its clock"):
        hdb_where.refuse_running_writers(where, fake)


class ReloadingStack(HdbStack):
    """hdb1 answers, and reloads when asked."""

    def __init__(self, hdb: Path) -> None:
        super().__init__(hdb)
        reader = self.procs.pop(-self.named("hdb1")["port"])
        self.procs[reader["port"]] = reader
        self.reloaded: list[str] = []

    def call(self, endpoint, op, request):
        if op == "hdb_reload":
            self.reloaded.append(endpoint.procname)
            return {"status": "reloaded", "detail": ""}
        return super().call(endpoint, op, request)


def test_the_readers_serving_the_hdb_are_reloaded(monkeypatch, tmp_path):
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    fake = ReloadingStack(hdb)
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    rows = hdb_where.reload_readers(where, fake)
    assert fake.reloaded == ["hdb1"]
    assert rows == [{"process": "hdb1", "ok": True, "outcome": "reloaded", "detail": ""}]


def test_a_reader_on_a_second_host_is_reloaded_where_discovery_lists_it(monkeypatch, tmp_path):
    """Asked at the stack's host, it read as not running and was skipped (#2907)."""
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    fake = ReloadingStack(hdb)
    fake.named("hdb1")["host"] = "hostb.example.com"
    fake.refresh_discovery()
    ipc = ListedHosts(fake)
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", ipc, writes=True)
    rows = hdb_where.reload_readers(where, ipc)
    assert rows == [{"process": "hdb1", "ok": True, "outcome": "reloaded", "detail": ""}]
    assert [(host, op) for name, host, op in ipc.asked if name == "hdb1"] == [
        ("hostb.example.com", "hdb_reader"),
        ("hostb.example.com", "hdb_reload"),
    ]


def test_a_reader_on_another_machine_is_matched_as_written_and_reloaded(monkeypatch, tmp_path):
    """ATTACH-3: the reader's directory was resolved through THIS machine's links (`/var` is
    `/private/var` on macOS), never equalled the remote one as written, and was skipped."""
    from uqs.attach.config import Attachment, Publisher, Stack, Storage
    from uqs.attach.remote import Endpoint
    from uqs.attach.topology import Observation, Proc

    class _Remote:
        def __init__(self) -> None:
            self.calls: list[tuple[str, str]] = []

        def call(self, endpoint, op, request):
            self.calls.append((endpoint.procname, op))
            if op == "hdb_reader":
                return {"stackid": "6000", "hdbdir": "/var/kdb/hdb", "partitions": 3}
            return {"status": "reloaded", "detail": ""}

    stack = Stack(6000, "kdb1.example.com", "kdb1.example.com", 6001, ssh="kdb@kdb1")
    att = Attachment("a", stack, Publisher("j", "p"), (), Storage(hdb_dir="/var/kdb/hdb"))
    obs = Observation(
        Proc("discovery", "discovery", Endpoint("d", "kdb1", 6001), {}),
        others=[{"procname": "hdb1", "proctype": "hdb", "hpup": ":kdb1.example.com:6005"}],
    )
    where = hdb_where.AttachedHdb(att, "/var/kdb/hdb", "pinned", "kdb@kdb1", "ssh", obs)
    ipc = _Remote()
    rows = hdb_where.reload_readers(where, cast(Any, ipc))
    assert rows == [{"process": "hdb1", "ok": True, "outcome": "reloaded", "detail": ""}]
    assert ipc.calls == [("hdb1", "hdb_reader"), ("hdb1", "hdb_reload")]


def test_a_remote_reader_loaded_through_a_link_is_asked_and_trusted_about_the_pin(
    monkeypatch, tmp_path
):
    """J06: a reader on another machine reports its PHYSICAL working directory, while the pin
    reaches the HDB through a link as written; so the reader is asked the pin and says itself."""
    from uqs.attach.config import Attachment, Publisher, Stack, Storage
    from uqs.attach.remote import Endpoint
    from uqs.attach.topology import Observation, Proc

    class _Remote:
        def __init__(self) -> None:
            self.asked: list[dict] = []

        def call(self, endpoint, op, request):
            if op == "hdb_reader":
                self.asked.append(request)
                return {
                    "stackid": "6000",
                    "hdbdir": "/mnt/data/hdb",
                    "partitions": 3,
                    "serves": True,
                }
            return {"status": "reloaded", "detail": ""}

    stack = Stack(6000, "kdb1.example.com", "kdb1.example.com", 6001, ssh="kdb@kdb1")
    att = Attachment("a", stack, Publisher("j", "p"), (), Storage(hdb_dir="/data/hdb"))
    obs = Observation(
        Proc("discovery", "discovery", Endpoint("d", "kdb1", 6001), {}),
        others=[{"procname": "hdb1", "proctype": "hdb", "hpup": ":kdb1.example.com:6005"}],
    )
    where = hdb_where.AttachedHdb(att, "/data/hdb", "pinned", "kdb@kdb1", "ssh", obs)
    ipc = _Remote()
    rows = hdb_where.reload_readers(where, cast(Any, ipc))
    assert rows == [{"process": "hdb1", "ok": True, "outcome": "reloaded", "detail": ""}]
    assert ipc.asked == [{"dir": "/data/hdb"}], "the pin as written is what it is asked about"


def test_a_reader_that_does_not_answer_fails_its_row_and_the_others_still_reload(
    monkeypatch, tmp_path
):
    """#3177: after an applied write, one hung reader raised, and every other
    reader serving the HDB was never asked to reload."""
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    fake = ReloadingStack(hdb)
    fake.add({**fake.named("hdb1"), "procname": "hdb2", "port": 6004})
    fake.readers["hdb2"] = dict(fake.readers["hdb1"])
    fake.refresh_discovery()
    fake.hung.add(fake.named("hdb1")["port"])
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    rows = hdb_where.reload_readers(where, fake)
    assert fake.reloaded == ["hdb2"]
    assert [(r["process"], r["outcome"]) for r in rows] == [
        ("hdb1", "failed"),
        ("hdb2", "reloaded"),
    ]
    assert "does not answer" in rows[0]["detail"]


def test_a_reader_that_refuses_the_credential_is_not_a_reader_that_is_down(monkeypatch, tmp_path):
    """#3177 (AD2-4): "the credential ... was refused" said "refused" too, so a
    running reader was counted not running and left out of the reload."""
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    hdb = tmp_path / "hdb"
    hdb.mkdir()
    fake = ReloadingStack(hdb)
    fake.refuse.add(fake.named("hdb1")["port"])
    save_attachment("pb", hdb)
    where = hdb_where.resolve("pb", fake, writes=True)
    assert where.observation is not None
    with pytest.raises(UqsError, match="hdb1 .* refuses the stack's credential"):
        backfill_admission.readers_of(where.att, where.observation, hdb, fake)
    (row,) = hdb_where.reload_readers(where, fake)
    assert row["outcome"] == "failed" and "refuses the stack's credential" in row["detail"]


def test_a_managed_wdb_that_is_down_refuses_the_write(stack):
    """#3177 (AD2-5): a down wdb was skipped - no clock, no reload state asked -
    and the write went ahead, though a restart replays and writes down."""
    fake, hdb = stack
    save_attachment("pb", hdb)
    fake.down.add(fake.named("wdb1")["port"])
    where = hdb_where.resolve("pb", fake, writes=True)
    with pytest.raises(AttachmentError, match="wdb1 does not answer .* nothing is written"):
        hdb_where.refuse_running_writers(where, fake)


def test_a_down_wdb_the_attachment_does_not_manage_refuses_the_write(stack):
    """ATTACH2-1: discovery's down wdbs outside --consumer were dropped, so a
    down wdb writing the HDB of an `--consumer rdb1` attachment was not asked
    and the write went ahead."""
    fake, hdb = stack
    save_attachment("pb", hdb, consumers=("rdb1",))
    fake.down.add(fake.named("wdb1")["port"])
    where = hdb_where.resolve("pb", fake, writes=True)
    with pytest.raises(AttachmentError, match="wdb1 does not answer .* nothing is written"):
        hdb_where.refuse_running_writers(where, fake)


# ------------------------------------------------------------------ ssh


def test_an_unreachable_ssh_destination_is_refused_naming_the_setting(tmp_path):
    def unreachable(argv, **kw):
        assert argv[0] == "ssh" and "BatchMode=yes" in argv
        return subprocess.CompletedProcess(argv, 255, "", "ssh: connect to host x: refused")

    req = Request("/data/hdb", "pb", "check")
    with pytest.raises(UqsError) as caught:
        hdb_remote.run_ssh(
            "torq@prod", "attachment pb's ssh 'torq@prod'", UQF_ROOT, req, apply=False,
            runner=unreachable,
        )  # fmt: skip
    said = str(caught.value)
    assert "attachment pb's ssh 'torq@prod'" in said and "--ssh" in said
    assert "Nothing was run" in said


def test_the_remote_script_carries_its_files_and_cleans_up():
    script = hdb_remote.remote_script(UQF_ROOT, Request("/d/hdb", "pb", "check"), apply=False)
    assert script.count("base64 -d") == 6, "hdb/alter.q, dbmaint.q and the four lock files"
    for f in (
        "src/etl/core/backfill_state.q",
        "src/etl/core/io_hdb.q",
        "src/etl/core/io_hdb_staging.q",
        "src/etl/core/io_hdb_claims.q",
    ):
        assert f'> "$tmp/{f}"' in script, f
    assert "trap 'rm -rf \"$tmp\"' EXIT" in script
    assert "${QCMD:-}" in script
    assert "-hdb /d/hdb -table pb -json -q" in script


def test_both_ssh_runners_find_q_alike_including_under_qhome(tmp_path):
    """STACK2-5 (#3175): hdb/alter.q's runner tried only $QCMD and `q` on PATH,
    while the compression report also looked under $QHOME/<arch>/q."""
    qhome = tmp_path / "qhome"
    (qhome / "m64").mkdir(parents=True)
    (qhome / "m64" / "q").write_text("#!/bin/sh\n")
    (qhome / "m64" / "q").chmod(0o755)
    finder = "\n".join(hdb_remote.find_q(None, "set QCMD")) + '\necho "$q_cmd"\n'
    env = {"PATH": "/usr/bin:/bin", "QHOME": str(qhome)}
    found = subprocess.run(["bash", "-c", finder], env=env, capture_output=True, text=True)
    assert found.stdout.strip() == f"{qhome}/m64/q", found.stderr
    script = hdb_remote.remote_script(UQF_ROOT, Request("/d/hdb", "pb", "check"), apply=False)
    hint = "set QCMD or PATH in the account's login profile"
    assert "\n".join(hdb_remote.find_q(None, hint)) in script, "remote_script runs this search"
    del env["QHOME"]
    none = subprocess.run(["bash", "-c", finder], env=env, capture_output=True, text=True)
    assert none.returncode == hdb_remote.NO_Q and "set QCMD" in none.stderr


@pytest.mark.parametrize(
    ("raised", "said"),
    [
        (KeyboardInterrupt(), "interrupted"),
        (subprocess.TimeoutExpired("ssh", 1), "did not finish"),
    ],
)
def test_an_interrupted_apply_says_the_remote_run_may_still_hold_the_lock(raised, said):
    def interrupted(argv, **kw):
        raise raised

    req = Request("/data/hdb", "pb", "reorder")
    with pytest.raises(UqsError) as caught:
        hdb_remote.run_ssh("torq@prod", "ssh", UQF_ROOT, req, apply=True, runner=interrupted)
    assert said in str(caught.value)
    assert "may still be running on torq@prod" in str(caught.value)
    assert "write lock" in str(caught.value)


def test_an_interrupted_plan_says_nothing_was_written():
    def interrupted(argv, **kw):
        raise KeyboardInterrupt

    req = Request("/data/hdb", "pb", "check")
    with pytest.raises(UqsError, match="nothing was written"):
        hdb_remote.run_ssh("torq@prod", "ssh", UQF_ROOT, req, apply=False, runner=interrupted)


# ------------------------------------------------------------------ handles


def test_two_handles_are_refused(monkeypatch):
    monkeypatch.setattr(hdb_scope, "_paths", lambda: paths_for_root(UQF_ROOT))
    with pytest.raises(UqsError, match="one of --target, --attachment and --hdb"):
        hdb_scope.resolve("pb", "/data/hdb", writes=False)


def test_with_no_handle_it_is_this_runtime_s_configured_hdb(monkeypatch):
    paths = paths_for_root(UQF_ROOT)
    monkeypatch.setattr(hdb_scope, "_paths", lambda: paths)
    handle = hdb_scope.resolve(None, None, writes=False)
    assert handle.kind == "runtime" and handle.hdb == str(paths.hdb_dir)
    assert "this runtime's HDB" in handle.source


def test_an_hdb_is_named_as_its_writers_lock_it_symlinks_kept(monkeypatch, tmp_path):
    """STACK3-3: --hdb was resolved through its symlink while a writer started on
    the link locks beside the link: two locks for one HDB. Lexical, as the lock is."""
    from uqs.stack.hdb_lock_path import write_lock

    monkeypatch.setattr(hdb_scope, "_paths", lambda: paths_for_root(UQF_ROOT))
    (tmp_path / "real").mkdir()
    (tmp_path / "link").symlink_to(tmp_path / "real")
    monkeypatch.chdir(tmp_path)
    for given in ("link", "./link/", f"{tmp_path}/real/../link"):
        handle = hdb_scope.resolve(None, given, writes=False)
        assert handle.hdb == f"{tmp_path}/link", given
        assert write_lock(handle.hdb) == write_lock(tmp_path / "link")


def _readers(monkeypatch, raised: BaseException | None = None) -> list[int]:
    from uqs.stack import hdb_alter

    asked: list[int] = []

    def query(text, port, timeout):
        asked.append(port)
        if raised is not None:
            raise raised
        return b"reloaded"

    monkeypatch.setattr(hdb_alter, "query", query)
    return asked


def test_a_reset_connection_is_a_failed_reload_not_a_reader_that_is_down(monkeypatch):
    """STACKA-5: any "connect" in the error read as down - a reader that reset the
    connection answered, and its reload failed (compress's STACK-16 rule)."""
    from uqs.stack import hdb_alter

    _readers(monkeypatch, ConnectionResetError(54, "Connection reset by peer"))
    rows = hdb_alter.reload_own_readers(paths_for_root(UQF_ROOT))
    assert rows and {r["outcome"] for r in rows} == {"failed"}
    _readers(monkeypatch, ConnectionRefusedError(61, "Connection refused"))
    assert {r["outcome"] for r in hdb_alter.reload_own_readers(paths_for_root(UQF_ROOT))} == {
        "down"
    }


def test_the_readers_reloaded_are_the_running_stack_s_on_its_base_port(monkeypatch):
    """STACKA-6: after an --apply the readers were asked on the runtime's default
    ports only; a stack started with --base-port listens elsewhere."""
    from uqs.stack import hdb_alter

    paths = paths_for_root(UQF_ROOT)
    base = paths.runtime_declaration.base_port
    asked = _readers(monkeypatch)
    hdb_alter.reload_own_readers(paths)
    default = list(asked)
    asked.clear()
    monkeypatch.setattr(hdb_scope, "_paths", lambda: paths)
    handle = hdb_scope.resolve(None, None, writes=True, base_port=base + 1000)
    hdb_scope.readers(handle)
    assert asked == [p + 1000 for p in default] and default


def test_a_reader_of_another_stack_is_not_asked_to_reload(monkeypatch, tmp_path):
    """The default port's HDB may be another stack's: it reloaded, and read as this one's."""
    from uqs.stack import hdb_alter

    paths = replace(paths_for_root(UQF_ROOT), torqdata=tmp_path / "it's")
    other = tmp_path / "other"
    for root in (paths.hdb_dir, other):
        root.mkdir(parents=True)

    def served(root):
        """The answer of a q that stands in `root`, as an HDB process does."""

        def query(text, port, timeout):
            script = tmp_path / "ask.q"
            script.write_text(f"n:0i; reload:{{[d] n+:1i}}; r:{text}; -1 r; exit n")
            done = subprocess.run(
                [str(q_interpreter()), str(script), "-q"],
                cwd=root, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60,
            )  # fmt: skip
            assert done.returncode == (root == paths.hdb_dir), done.stdout + done.stderr
            return done.stdout.strip()

        return query

    monkeypatch.setattr(hdb_alter, "query", served(paths.hdb_dir))
    assert {r["outcome"] for r in hdb_alter.reload_own_readers(paths)} == {"reloaded"}
    monkeypatch.setattr(hdb_alter, "query", served(other))
    rows = hdb_alter.reload_own_readers(paths)
    assert rows and {r["outcome"] for r in rows} == {"skipped"}
    assert f"it serves {other.resolve()}, not {paths.hdb_dir}" in rows[0]["detail"]


def test_base_port_beside_an_hdb_is_refused(monkeypatch, tmp_path):
    monkeypatch.setattr(hdb_scope, "_paths", lambda: paths_for_root(UQF_ROOT))
    with pytest.raises(UqsError, match="--base-port names this runtime's own stack"):
        hdb_scope.resolve(None, str(tmp_path), writes=True, base_port=20000)


@pytest.mark.parametrize(
    ("command", "options"), [("check", []), ("alter", ["--table", "pb", "--reorder", "a,b"])]
)
def test_target_runs_both_commands_on_the_release_asking_there(command, options, monkeypatch):
    """`--target` routes both, unclassified as changing the server: each shows its
    plan and asks THERE; the global --yes reaches the command as its own. Each
    with its own words: one it does not take does not parse, and asks (#1780)."""
    args = ["data", command, *options, "--apply"]
    assert not target_confirm.changes_the_server(args)
    seen = {}
    remote = control.Remote("uat", "uat-host", "/srv/uqf")
    monkeypatch.setattr(control, "remote_for", lambda name, root: remote)
    monkeypatch.setattr(control, "run", lambda r, a, tty: seen.setdefault("args", a) and 0)
    target.forward("uat", True, args, interactive=False)
    assert seen["args"] == [*args, "--yes"]
    sent = control.remote_command(remote, seen["args"])
    assert " ".join(["data", command, *options]) in sent and "--hdb" not in sent, (
        "the release's own HDB"
    )


@pytest.mark.parametrize("handle", ["--attachment", "--hdb"])
def test_target_with_another_handle_is_refused(handle):
    with pytest.raises(UqsError, match="one of --target, --attachment and --hdb"):
        target.forward(
            "uat", False, ["data", "alter", "--table", "pb", handle, "x"], interactive=False
        )


# ------------------------------------------------------------------ attachment state (#2769)

STATES = ["verified", "applied", "detached", "rolled_back", None]  # None: planned, no manifest


def _named(state: str | None) -> str:
    return state or "planned"


@pytest.mark.parametrize("pin", [True, False], ids=["pinned", "unpinned"])
@pytest.mark.parametrize("state", STATES, ids=_named)
def test_a_write_needs_a_verified_attachment_that_pins_its_hdb(stack, state, pin):
    """`data check --apply` / `data alter --attachment` hold the HDB to an attached
    backfill's rule: verified (require_verified's own refusal), then pinned."""
    fake, hdb = stack
    save_attachment("pb", hdb, state=state, pin=pin)
    if state != "verified":
        with pytest.raises(UqsError) as caught:
            hdb_where.resolve("pb", fake, writes=True)
        said = str(caught.value)
        assert f"attachment pb is {_named(state)}, not verified: a write to its HDB needs" in said
        assert "`uqs job attachment add pb --no-start`" in said
        assert ("a detached attachment's stack is not ours to write" in said) == (
            state == "detached"
        )
    elif not pin:
        with pytest.raises(AttachmentError) as caught:
            hdb_where.resolve("pb", fake, writes=True)
        said = str(caught.value)
        assert "attachment pb pins no HDB directory (storage.hdb_dir is empty)" in said
        assert "never falls back to a live wdb's .wdb.hdbdir" in said
        assert "re-run `uqs job attachment add pb` while a wdb of the stack is up" in said
        assert "--hdb DIR" in said
    else:
        where = hdb_where.resolve("pb", fake, writes=True)
        assert where.hdb == str(hdb) and "pinned storage.hdb_dir" in where.source


@pytest.mark.parametrize("pin", [True, False], ids=["pinned", "unpinned"])
@pytest.mark.parametrize("state", STATES, ids=_named)
def test_a_read_takes_any_attachment_state_and_the_live_wdb_s_hdb(stack, state, pin):
    """A `data check` plan writes nothing, so it resolves the HDB whatever the
    attachment's state - the pinned one, else the live wdb's."""
    fake, hdb = stack
    save_attachment("pb", hdb, state=state, pin=pin)
    where = hdb_where.resolve("pb", fake, writes=False)
    assert where.hdb == str(hdb)
    assert ("pinned storage.hdb_dir" if pin else "wdb1's .wdb.hdbdir") in where.source


@pytest.fixture
def detached_cli(stack, monkeypatch):
    """`uqs data ...` against a detached attachment `pb`, its q runs recorded, not made."""
    fake, hdb = stack
    save_attachment("pb", hdb, state="detached")
    monkeypatch.setattr(service, "ipc_for", lambda att: fake)
    ran: list[bool] = []

    def run(self, req, *, apply):
        ran.append(apply)
        return {"status": "planned", "steps": [], "table": req.table}

    monkeypatch.setattr(hdb_scope.Handle, "run", run)
    errors: list[str] = []

    class Log:
        def error(self, message, *args):
            errors.append(str(message).format(*args))

        def __getattr__(self, _name):
            return lambda *a, **k: None

    monkeypatch.setattr(shared, "log", Log())
    return type("Cli", (), {"ran": ran, "errors": errors})


def test_check_s_plan_takes_a_detached_attachment(detached_cli):
    result = CliRunner().invoke(app, ["data", "check", "--attachment", "pb", "--json"])
    assert result.exit_code == 0, (result.output, detached_cli.errors)
    assert detached_cli.ran == [False], "the plan alone, which writes nothing"


@pytest.mark.parametrize(
    "argv",
    [
        ["data", "check", "--attachment", "pb", "--apply", "--yes"],
        ["data", "alter", "--attachment", "pb", "--reorder", "a,b"],
        ["data", "alter", "--attachment", "pb", "--reorder", "a,b", "--apply", "--yes"],
    ],
    ids=["check-apply", "alter-plan", "alter-apply"],
)
def test_a_writing_command_refuses_a_detached_attachment_before_any_q(detached_cli, argv):
    result = CliRunner().invoke(app, argv)
    assert result.exit_code == 1
    assert detached_cli.ran == [], "refused before the plan runs"
    said = " ".join(detached_cli.errors)
    assert "attachment pb is detached, not verified: a write to its HDB needs" in said
    assert "a detached attachment's stack is not ours to write" in said


def test_the_stacks_gateways_are_told_reloadstart_before_and_reloadend_after(monkeypatch, tmp_path):
    """#3315: a native end of day tells each gateway reloadstart, reloads, then reloadend,
    which makes it re-read the dates and tables it routes by. A data command told none."""
    from uqs.attach.config import Attachment, Publisher, Stack, Storage
    from uqs.attach.remote import Endpoint, IpcError
    from uqs.attach.topology import Observation, Proc

    class _Remote:
        def __init__(self) -> None:
            self.calls: list[tuple[str, str, str]] = []

        def call(self, endpoint, op, request):
            self.calls.append((endpoint.procname, op, request.get("message", "")))
            if op == "hdb_reader":
                return {"stackid": "6000", "hdbdir": "/var/kdb/hdb", "partitions": 3}
            if endpoint.procname == "gw2" and request.get("message") == "reloadstart":
                raise IpcError(endpoint, op, "cannot connect: Connection refused")
            return {"status": "done" if op == "gateway_reload" else "reloaded", "detail": ""}

    stack = Stack(6000, "kdb1.example.com", "kdb1.example.com", 6001, ssh="kdb@kdb1")
    att = Attachment("a", stack, Publisher("j", "p"), (), Storage(hdb_dir="/var/kdb/hdb"))
    obs = Observation(
        Proc("discovery", "discovery", Endpoint("d", "kdb1", 6001), {}),
        others=[
            {"procname": "hdb1", "proctype": "hdb", "hpup": ":kdb1.example.com:6005"},
            {"procname": "gw1", "proctype": "gateway", "hpup": ":kdb1.example.com:6007"},
            {"procname": "gw2", "proctype": "gateway", "hpup": ":kdb1.example.com:6008"},
        ],
    )
    where = hdb_where.AttachedHdb(att, "/var/kdb/hdb", "pinned", "kdb@kdb1", "ssh", obs)
    ipc = _Remote()
    rows = hdb_where.reload_readers(where, cast(Any, ipc))
    assert ipc.calls == [
        ("gw1", "gateway_reload", "reloadstart"),
        ("gw2", "gateway_reload", "reloadstart"),
        ("hdb1", "hdb_reader", ""),
        ("hdb1", "hdb_reload", ""),
        ("gw1", "gateway_reload", "reloadend"),
        ("gw2", "gateway_reload", "reloadend"),
    ], "reloadend goes to gw2 too, though its reloadstart failed"
    assert [(r["process"], r["outcome"]) for r in rows] == [
        ("hdb1", "reloaded"),
        ("gw1", "reloaded"),
        ("gw2", "failed"),
    ]
    assert rows[2]["detail"] == "reloadstart: cannot connect: Connection refused"


def test_every_file_the_script_loads_for_the_lock_is_one_it_is_sent_with():
    """`uqs data alter --attachment` copies LOCK_FILES beside the script, which refuses to run
    without each file its own `lock_files` names (#3498)."""
    import re

    from uqs.paths import repo_root
    from uqs.stack import hdb_alter

    script = (repo_root() / "scripts" / hdb_alter.SCRIPT).read_text()
    line = re.search(r"(?m)^lock_files:.*$", script)
    assert line
    loads = set(re.findall(r"\.\./\.\./(src/[\w/]+\.q)", line.group()))
    assert loads == {p.as_posix() for p in hdb_alter.LOCK_FILES}
