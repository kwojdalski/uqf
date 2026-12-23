"""A remedy names the scope its refusal was about (#3345): `uqs stop X` printed
for the stack at --base-port 16000 stops the default stack's X, and one that
comes back through `uqs --target T` acts on the workstation's own stack.

Every process listing is faked: nothing here starts, stops or reaches a process.
"""

from __future__ import annotations

import contextlib
import os
import shlex
import subprocess
import sys
from pathlib import Path
from typing import Any, cast

import pytest

from uqs import remedy
from uqs.cli import entry
from uqs.cli.fleet import query as fleet_query
from uqs.deploy import control
from uqs.paths import UqsError, default_paths
from uqs.runtimes import RUNTIME_ENV, RUNTIMES
from uqs.stack import alive, clean, compress, listing, once, procs, replay_hold

BASE = 16000


@pytest.fixture(autouse=True)
def _workstation(monkeypatch):
    """This machine, its default runtime: no target, no runtime chosen."""
    monkeypatch.delenv(remedy.VIA_TARGET_ENV, raising=False)
    monkeypatch.delenv(RUNTIME_ENV, raising=False)


def _refusal(fn) -> str:
    with pytest.raises(UqsError) as refused:
        fn()
    return str(refused.value)


def test_the_command_carries_a_base_port_a_runtime_and_a_target_only_when_chosen(monkeypatch):
    default = next(iter(RUNTIMES.values()))
    assert remedy.command("stop rdb1") == "`uqs stop rdb1`"
    assert remedy.command("stop rdb1", default.base_port) == "`uqs stop rdb1`"
    assert remedy.command("stop rdb1", BASE) == f"`uqs stop rdb1 --base-port {BASE}`"
    other = next(name for name in RUNTIMES if name != default.name)
    monkeypatch.setenv(RUNTIME_ENV, other)
    assert remedy.command("stop rdb1") == f"`uqs --runtime {other} stop rdb1`"
    monkeypatch.setenv(remedy.VIA_TARGET_ENV, "uat")
    assert remedy.command("stop rdb1", BASE) == f"`uqs --target uat stop rdb1 --base-port {BASE}`"


def test_once_and_a_second_range_name_the_base_port_they_found_it_under(monkeypatch):
    """ERRMSG3-1: "Stop it first (`uqs stop deals_backfill1`)" stopped the default's."""
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: {"deals_backfill1"})
    paths = default_paths()
    stop = f"`uqs stop deals_backfill1 --base-port {BASE}`"
    assert stop in _refusal(lambda: once.refuse_if_running(paths, "deals_backfill1", BASE))
    second = _refusal(lambda: once.refuse_if_running(paths, "deals_backfill1", BASE, once=False))
    assert stop in second


def test_a_replay_still_writing_names_its_base_port(monkeypatch):
    """ERRMSG3-1: "already running under base port 16000 ... (`uqs stop tpreplay1`)"."""
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: {"tpreplay1"})
    monkeypatch.setattr(replay_hold, "held", lambda *a, **k: contextlib.nullcontext([0]))
    launch = lambda: subprocess.CompletedProcess([], 0)  # noqa: E731 - never reached
    said = _refusal(lambda: replay_hold.run(default_paths(), Path("/x"), "tpreplay1", BASE, launch))
    assert f"`uqs stop tpreplay1 --base-port {BASE}`" in said


def test_a_query_of_a_process_that_is_down_names_the_start_for_its_base_port(monkeypatch):
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(listing, "configured_ports", lambda paths, base_port=None: {"rdb1": 1})
    said = _refusal(lambda: fleet_query._proc_port("rdb1", BASE))
    assert f"start it with `uqs start rdb1 --base-port {BASE}`" in said


def test_clean_names_the_stop_for_each_base_port_the_stack_runs_under(monkeypatch):
    """ERRMSG3-1: clean refuses a stack under ANY base port (#3172), then said a bare
    `uqs stop` - which stopped nothing there, so clean refused again, in a loop."""
    monkeypatch.setattr(alive, "stoppable", lambda paths, base_port=None, timeout=None: ({}, {}))
    monkeypatch.setattr(alive, "from_process_file", lambda paths, timeout=None: {"rdb1": [42]})
    monkeypatch.setattr(alive, "process_file_stacks", lambda paths, timeout=None: {BASE})
    said = _refusal(lambda: clean.refuse_while_running(default_paths()))
    assert f"Stop it first (`uqs stop --base-port {BASE}`), then clean" in said


@pytest.mark.parametrize(
    ("error", "remedy_said"),
    [
        (ConnectionRefusedError("Connection refused"), "`uqs start housekeeping1 --base-port"),
        (RuntimeError("'.qtorq.compress.survey"), "`uqs restart housekeeping1 --base-port"),
    ],
)
def test_data_compress_names_the_base_port_of_the_housekeeping_it_asked(error, remedy_said):
    """STACKA3-12: `uqs start housekeeping1` started the default stack's."""

    def query(expr, port, timeout=0):
        raise error

    sc = compress.scope([], None, base_port=BASE)
    said = _refusal(lambda: compress.survey(default_paths(), sc, query=query))
    assert f"{remedy_said} {BASE}`" in said


def test_a_target_s_uqs_is_told_it_was_reached_through_the_target(monkeypatch):
    """ERRMSG3-3: the server's remedies stream through verbatim, so its uqs must
    know to name `--target`; `target shell`'s UQS_TARGET is typed on the server."""
    r = control.Remote("uat", "uat-host", "/srv/uqf")
    script = shlex.split(control.remote_command(r, ["stop", "nosuch1"]))[-1]
    assert f"export {remedy.VIA_TARGET_ENV}=uat &&" in script
    monkeypatch.setenv(remedy.VIA_TARGET_ENV, "uat")
    said = str(procs.unknown_processes("nosuch1"))
    assert "`uqs --target uat process list` names them" in said


# --- hand-written remedies, scoped where they leave the server (#3376) -----


def test_a_hand_written_remedy_is_scoped_only_under_a_target(monkeypatch):
    said = "nosuch is not an entry (`uqs cron list` names them)"
    assert remedy.scoped(said) == said
    monkeypatch.setenv(remedy.VIA_TARGET_ENV, "uat")
    assert remedy.scoped(said) == "nosuch is not an entry (`uqs --target uat cron list` names them)"
    # once only, however often it runs: a remedy.command one names the target already
    assert remedy.scoped(remedy.scoped(said)) == remedy.scoped(said)
    assert remedy.scoped(remedy.command("stop rdb1")) == "`uqs --target uat stop rdb1`"


def test_a_workstation_command_is_left_as_written(monkeypatch):
    """`uqs --target T target ...` is refused, and deploy runs from the
    workstation: naming the target in either would be wrong."""
    monkeypatch.setenv(remedy.VIA_TARGET_ENV, "uat")
    said = "`uqs target list` names them; `uqs deploy push` again; `uqs list targets`"
    assert remedy.scoped(said) == said


def test_a_refusal_and_a_log_line_from_a_target_s_uqs_name_the_target(monkeypatch):
    monkeypatch.setenv(remedy.VIA_TARGET_ENV, "uat")
    record = {"message": "stop it first (`uqs stop rdb1`)"}
    entry._scope_remedies(cast(Any, record))  # a loguru Record is a dict
    assert record["message"] == "stop it first (`uqs --target uat stop rdb1`)"
    seen: list[str] = []
    monkeypatch.setattr(entry, "json_refusal", seen.append)
    with pytest.raises(SystemExit):
        entry._refuse("`uqs process list` names them", 1)
    assert seen == ["`uqs --target uat process list` names them"]


def test_a_command_s_own_json_refusal_names_the_target(monkeypatch, capsys):
    """cliout#1: shared._die's JSON document kept the workstation remedy its log line scoped."""
    from uqs.cli.common import shared

    monkeypatch.setenv(remedy.VIA_TARGET_ENV, "uat")
    monkeypatch.setattr(shared, "json_requested", lambda: True)
    with pytest.raises(shared.typer.Exit):
        shared._die(UqsError("no profile 'x' - `uqs profile list` names them"))
    assert "`uqs --target uat profile list`" in capsys.readouterr().out


def test_the_server_s_uqs_scopes_a_hand_written_refusal_end_to_end():
    """ERRMSG3-3: cron's refusal is written by hand, not with remedy.command;
    through `--target` it named the server's own `uqs cron list`."""
    env = {**os.environ, remedy.VIA_TARGET_ENV: "uat"}
    argv = [sys.executable, "-m", "uqs", "cron", "remove", "no_such_entry", "--dry-run"]
    done = subprocess.run(argv, env=env, capture_output=True, text=True, check=False)
    assert done.returncode == 1
    assert "`uqs --target uat cron list` names them" in done.stderr
