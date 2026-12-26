"""`uqs start` and `restart` fail when what they launched did not stay up,
and refuse a port another process already holds (#2180).

The processes here are real - a Python process whose command line is a TorQ
start line's `-stackid <base> -proctype rdb -procname rdb1`, and a plain socket
listener - so ps and lsof judge them exactly as `uqs status` would. Only
torq.sh is faked. Every process a test starts, it stops.

Every port is one the OS handed out free a moment before (#2211): a fixed range
collides with xdist workers and with any stack already running on the machine.
"""

from __future__ import annotations

import dataclasses
import os
import socket
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

import pytest
import typer
from attach_backfill_support import free_port
from typer.testing import CliRunner

from uqs import cli
from uqs import paths as stack_paths
from uqs.cli.fleet import lifecycle
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive, occupancy, runtime, start_check, start_policy

# The real checks, which conftest swaps out for every other test.
REAL_LISTENERS = alive.listeners
REAL_SNAPSHOT = start_check.snapshot
REAL_CONFIRM = start_check.confirm

runner = CliRunner()

#: Listens on argv[1] (when given) and sleeps, or exits at once.
_PROC = """
import socket, sys, time
if sys.argv[1] != "exit":
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", int(sys.argv[1]))); s.listen(); time.sleep(60)
"""


@dataclass
class Stack:
    """One test's stack: its base port (the stackid), rdb1's port, where it
    logs, what the operator was told, and every process it started."""

    base: int
    port: int
    logs: Path
    said: list[str] = field(default_factory=list)
    started: list[subprocess.Popen] = field(default_factory=list)

    def spawn(self, argv: list[str]) -> subprocess.Popen:
        proc = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.started.append(proc)
        return proc

    def torq_like(self, what: str) -> list[str]:
        """A command line `alive.instances` takes for this stack's rdb1."""
        return [sys.executable, "-c", _PROC, what,
                "-stackid", str(self.base), "-proctype", "rdb", "-procname", "rdb1",
                "-procfile", str(stack_paths.default_paths().generated_procs)]  # fmt: skip


@pytest.fixture
def stack(monkeypatch, tmp_path):
    """rdb1 alone, on a free port, of a stack whose base is another free port
    (so no running stack shares its stackid), logging under tmp_path; the real
    liveness checks; and every process started here stopped after."""
    st = Stack(base=free_port(), port=free_port(), logs=tmp_path)
    monkeypatch.setattr(alive, "listeners", REAL_LISTENERS)
    monkeypatch.setattr(start_check, "snapshot", REAL_SNAPSHOT)
    monkeypatch.setattr(start_check, "confirm", REAL_CONFIRM)
    rows = [{"procname": "rdb1", "proctype": "rdb", "port": str(st.port), "host": "localhost"}]
    monkeypatch.setattr(alive, "_process_rows", lambda _p, _b: rows)
    monkeypatch.setattr(alive, "running", lambda *_a, **_k: set())
    monkeypatch.setattr(UqsPaths, "log_dir", property(lambda _s: tmp_path))

    def die(exc):  # what the operator is told, recorded; and the exit it makes
        st.said.append(str(exc))
        raise typer.Exit(code=1)

    monkeypatch.setattr(lifecycle, "_die", die)
    yield st
    for proc in st.started:
        proc.kill()
        proc.wait(timeout=30)


def _launcher(st: Stack, what: str, log: Path | None = None, line: str = ""):
    """A runtime.start that forks rdb1 the way torq.sh does, and returns."""

    def launch(_paths, _names, **_kw):
        if log is not None:
            log.write_text(f"{line}\n")
        st.spawn(st.torq_like(what))
        return subprocess.CompletedProcess(["start"], 0, "", "")

    return launch


def _wait_listening(proc: subprocess.Popen, port: int, timeout: float = 30.0) -> None:
    """Until `proc` listens on `port`: bounded by a deadline a loaded machine
    meets, and failing at once if it died (say, its port was taken)."""
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if proc.poll() is not None:
            pytest.fail(f"the listener for {port} exited ({proc.returncode})")
        with socket.socket() as s:
            if s.connect_ex(("127.0.0.1", port)) == 0:
                return
        time.sleep(0.05)
    pytest.fail(f"nothing came to listen on {port} in {timeout}s")


def test_a_process_that_dies_at_startup_fails_the_start_by_name(stack, monkeypatch):
    error = "2026.11.06D10:00:00.000|host|rdb1|ERROR|fileload|torq_stream.q: not in the load plan"
    launch = _launcher(stack, "exit", stack.logs / "err_rdb1.log", error)
    monkeypatch.setattr(runtime, "start", launch)
    # a long grace: the check returns as soon as it sees rdb1 gone, so this
    # only gives a loaded machine time to start and reap it
    args = ["start", "rdb1", "--base-port", str(stack.base), "--grace", "30"]
    result = runner.invoke(cli.app, args)
    assert result.exit_code != 0
    out = "\n".join(stack.said)
    assert "1 started process(es) not up" in out
    assert "rdb1: exited during startup" in out
    assert "torq_stream.q: not in the load plan" in out  # the tail of its log


def test_a_log_stamped_a_tick_before_the_launch_is_still_this_start_s(stack):
    """The kernel stamps a file from a coarser clock than time.time() (#3304):
    a log written just after the launch began can read a few ms before it,
    and its tail was dropped - the dies-at-startup test failed on Linux CI."""
    since = time.time()
    log = stack.logs / "err_rdb1.log"
    log.write_text("2026.11.06D10:00:00.000|host|rdb1|ERROR|fileload|boom\n")
    os.utime(log, (since - 0.01, since - 0.01))  # what ext4's coarse clock writes
    path, tail = start_check.log_tail(stack_paths.default_paths(), "rdb1", since)
    assert path == log
    assert tail == ("2026.11.06D10:00:00.000|host|rdb1|ERROR|fileload|boom",)


def test_a_flood_of_bad_exits_does_not_hide_the_first_error(stack):
    """A tickerplant whose load failed on KDB-X wrote its reason once and "Bad exit!" 660 times."""
    why = "2026.12.26D10:00:00.000|host|segmentedtickerplant|stp1|ERROR|uqs_old_log|not started"
    bad = "2026.12.26D10:00:00.000|host|segmentedtickerplant|stp1|ERROR|stpexit|Bad exit!"
    log = stack.logs / "err_stp1.log"
    log.write_text("\n".join([why, *[bad] * 660, "'2026.12.26T10:00:00.000 stack"]) + "\n")
    _, tail = start_check.log_tail(stack_paths.default_paths(), "stp1")
    assert tail == (why, "'2026.12.26T10:00:00.000 stack")
    log.write_text(f"{bad}\n" * 3)
    assert start_check.log_tail(stack_paths.default_paths(), "stp1")[1] == (bad,) * 3, "all it has"


def test_a_log_from_a_previous_run_is_not_shown_as_this_start_s(stack):
    since = time.time()
    log = stack.logs / "err_rdb1.log"
    log.write_text("an error from yesterday\n")
    os.utime(log, (since - 3600, since - 3600))
    assert start_check.log_tail(stack_paths.default_paths(), "rdb1", since) == (None, ())


def test_a_log_written_after_the_launch_beats_one_inside_the_slack(stack):
    """#3389: a restart's stopped run stamps its out_ log with a shutdown line
    inside the slack second; the new process's real error is in the nohup
    file, stamped after the launch, and that is the one the refusal shows."""
    since = time.time()
    out = stack.logs / "out_rdb1.log"
    out.write_text("previous run: .z.exit - shutting down\n")
    os.utime(out, (since - 0.5, since - 0.5))
    nohup = stack.logs / "torqrdb1.txt"
    nohup.write_text("q: error while loading shared libraries: libssl.so.3\n")
    os.utime(nohup, (since + 0.2, since + 0.2))
    path, tail = start_check.log_tail(stack_paths.default_paths(), "rdb1", since)
    assert path == nohup
    assert tail == ("q: error while loading shared libraries: libssl.so.3",)


def test_a_port_another_process_answers_fails_the_start_naming_its_pid(stack, monkeypatch):
    """The port case after the fact: rdb1 is alive, but what listens on its
    port is someone else - the start must not call that up."""
    squatter = stack.spawn([sys.executable, "-c", _PROC, str(stack.port)])
    _wait_listening(squatter, stack.port)
    monkeypatch.setattr(runtime, "start", _launcher(stack, str(free_port())))
    args = ["start", "rdb1", "--base-port", str(stack.base), "--grace", "1"]
    result = runner.invoke(cli.app, args)
    assert result.exit_code != 0
    assert f"rdb1: port {stack.port} is held by pid {squatter.pid}" in "\n".join(stack.said)


def test_a_process_up_from_another_release_is_not_the_one_started(stack, monkeypatch, tmp_path):
    """Every release of a server shares the process file, so torq.sh takes a process left up from
    another release for this one's, and the start was called up."""
    new, old = (tmp_path / "releases" / r for r in ("new", "old"))
    here = dataclasses.replace(stack_paths.default_paths(), repo_root=new)
    up = stack.spawn([*stack.torq_like(str(stack.port)), "-load", f"{old}/scripts/a.q"])
    _wait_listening(up, stack.port)

    def look(paths):
        before = {"rdb1": [up.pid]}
        return [f.why for f in start_check.failures(paths, ["rdb1"], before, stack.base)]

    (why,) = look(here)
    assert why.startswith(f"not started: pid {up.pid}, up from release old, was taken for")
    assert look(dataclasses.replace(here, repo_root=old)) == [], "its own release's"
    assert look(stack_paths.default_paths()) == [], "a checkout has no releases to tell apart"
    old.mkdir(parents=True)
    if (shouted := old.with_name("OLD")).exists():  # a disk that ignores letter case
        assert look(dataclasses.replace(here, repo_root=shouted)) == [], "its own, in other letters"


def test_a_port_held_by_a_foreign_listener_refuses_the_start_before_launching(stack, monkeypatch):
    squatter = stack.spawn([sys.executable, "-c", _PROC, str(stack.port)])
    _wait_listening(squatter, stack.port)
    monkeypatch.setattr(start_policy.qtree, "refuse_unloadable", lambda *_a: None)
    monkeypatch.setattr(
        runtime, "torq_launcher", lambda *_a: pytest.fail("launched despite the held port")
    )
    result = runner.invoke(cli.app, ["start", "rdb1", "--base-port", str(stack.base)])
    assert result.exit_code != 0
    said = "\n".join(stack.said)
    assert f"port {stack.port} (rdb1) is held by pid {squatter.pid}" in said
    assert "not this stack's" in said


def test_this_stack_s_own_process_on_its_port_is_no_squatter(stack):
    """A restart's own rdb1 holds its port while torq.sh replaces it."""
    rdb1 = stack.spawn(stack.torq_like(str(stack.port)))
    _wait_listening(rdb1, stack.port)
    occupancy.refuse_if_taken(stack_paths.default_paths(), stack.base, "rdb1")


def test_a_healthy_start_exits_zero_waiting_no_more_than_the_grace(stack, monkeypatch):
    grace = 3.0
    monkeypatch.setattr(runtime, "start", _launcher(stack, str(stack.port)))
    began = time.monotonic()
    result = runner.invoke(
        cli.app, ["start", "rdb1", "--base-port", str(stack.base), "--grace", str(grace)]
    )
    took = time.monotonic() - began
    assert result.exit_code == 0, result.output
    # the grace, plus the ps and lsof around it - not a second wait on top of
    # it. Bounded by twice the grace, not by a fixed slack: a second wait would
    # cross it however fast the machine, and a loaded one still fits under it
    assert grace <= took < 2 * grace, took


def test_a_restart_whose_old_process_survived_fails():
    """No new pid after a restart: what answers is the process it meant to replace."""
    port = free_port()
    why = start_check._why([41], [41], [41], port, restarted=True)
    assert why == "no new process: pid 41 is the one from before the restart"
    assert start_check._why([41], [41], [41], port, restarted=False) == ""


def test_a_one_shot_and_another_host_s_process_are_not_failures(stack, monkeypatch):
    monkeypatch.setattr(alive, "instances", lambda *_a, **_k: {"rdb1": []})
    paths = stack_paths.default_paths()
    assert start_check.failures(paths, ["tpreplay1", "elsewhere1"], {}, stack.base) == []
    monkeypatch.setattr(start_check.infra, "ONE_SHOT", frozenset({"rdb1"}))
    assert start_check.failures(paths, ["rdb1"], {}, stack.base) == []


def test_a_check_that_cannot_list_processes_lets_the_start_stand(monkeypatch):
    def broken(*_a, **_k):
        raise UqsError("ps failed (1)")

    monkeypatch.setattr(alive, "instances", broken)
    assert REAL_CONFIRM(stack_paths.default_paths(), lambda: ["rdb1"], {}, free_port(), 0.0) == []


def test_another_checkout_s_process_under_this_stack_id_is_not_this_start_s(stack):
    """STACK4-5 (#3346): torq.sh skips a start when a process of that name and stack
    id runs, from any process file - so another checkout's rdb1 on its own port
    confirmed this start, though nothing was launched."""
    other = [*stack.torq_like(str(stack.port))[:-1], "/other/checkout/output/uqs/process.csv"]
    rdb1 = stack.spawn(other)
    _wait_listening(rdb1, stack.port)
    (failed,) = start_check.failures(stack_paths.default_paths(), ["rdb1"], {}, stack.base)
    assert failed.why.startswith(f"not started: pid {rdb1.pid}, another process file's rdb1")


def test_a_refusal_quoting_torq_shs_capture_names_that_file(tmp_path):
    """`uqs logs` reads only the out_/err_ logs, so a refusal quoting torq.sh's
    capture sent people to the previous run's lines; it names the file (#3398)."""
    capture = tmp_path / "torqrdb1.txt"
    failed = [start_check.Failure("rdb1", "exited", capture, ("'15002: Address already in use",))]
    text = start_check.describe(failed, 5)
    assert f"is in {capture}" in text
    assert "for the whole log" not in text
    plain = start_check.describe(
        [start_check.Failure("rdb1", "exited", tmp_path / "err_rdb1.log")], 5
    )
    assert "`uqs logs <proc>` for the whole log" in plain
