"""`uqs stop` and `uqs restart` by the one stop policy (#2689): every instance
of a stack's process, found by its command line, gets SIGTERM, a grace, and
SIGKILL only with `--kill`; one still running is named and fails the stop,
and a restart starts nothing beside it.

The dummies are real processes whose command line carries the stack's match,
under a base port no runtime declares - one of them ignoring SIGTERM, as a
busy q under KDB-X does - and a dummy of another stack that must survive.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path
from typing import cast

import pytest
from stop_children import IGNORES, OBEYS, reap, spawn
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.fleet import lifecycle
from uqs.paths import UqsError, UqsPaths, default_paths
from uqs.process_stop import Stopped
from uqs.stack import alive, generated, runtime, stopping

#: A base port no runtime declares, one per test process: two pytest workers
#: each stopping "rdb1" under one base port would stop each other's dummies.
BASE = 30001 + (os.getpid() % 9000) * 2


def _dummy(
    script: str,
    stackid: int = BASE,
    procfile: Path | None = None,
    proc: tuple[str, str] = ("rdb", "rdb1"),
) -> subprocess.Popen:
    """A child whose command line carries the match torq.sh starts q with
    (`proc` is its proctype and procname), from this tree's process.csv
    unless `procfile` names another."""
    procfile = procfile or default_paths().generated_procs
    return spawn(
        script, "-stackid", str(stackid), "-proctype", proc[0], "-procname", proc[1],
        "-procfile", str(procfile),
    )  # fmt: skip


@pytest.fixture(autouse=True)
def _own_lock(tmp_path, monkeypatch):
    """The lifecycle lock in tmp, not the tree's data directory."""
    monkeypatch.setattr(generated, "lock_path", lambda _paths: tmp_path / "lifecycle.lock")


def test_every_instance_is_stopped_and_another_stack_or_checkout_is_not(tmp_path):
    ours = [_dummy(OBEYS), _dummy(OBEYS)]  # a duplicate, which holds no port
    other_stack = _dummy(OBEYS, BASE + 1)
    # Same base port and name, started from another tree's process.csv: another
    # checkout's stack, or a test's - never this stop's to signal.
    other_tree = _dummy(OBEYS, procfile=tmp_path / "process.csv")
    try:
        idle, stopped, left = stopping.stop_stack(default_paths(), "rdb1", BASE, grace=10)
        assert idle == []
        assert left == [], "another checkout's process is not this stop's to report"
        assert sorted(s.result.pid for s in stopped) == sorted(p.pid for p in ours)
        assert all(s.result.verdict == "stopped" for s in stopped)
        assert other_stack.poll() is None, "another stack's process is left alone"
        assert other_tree.poll() is None, "another checkout's process is left alone"
    finally:
        reap(*ours, other_stack, other_tree)


def test_another_checkouts_process_alone_is_no_failure_and_is_not_signalled(tmp_path):
    """Worktrees and live test stacks share base ports routinely (#2689): a
    stop finding only another tree's process says not running, exits 0."""
    other_tree = _dummy(OBEYS, procfile=tmp_path / "process.csv")
    try:
        done = stopping.stop(default_paths(), "rdb1", BASE, grace=10, capture=True)
        assert done.returncode == 0 and "rdb1 is not currently running" in done.stdout
        assert "left running" not in done.stdout
        assert other_tree.poll() is None, "another checkout's process is left alone"
    finally:
        reap(other_tree)


def test_one_that_ignores_sigterm_fails_the_stop_and_is_named():
    stubborn = _dummy(IGNORES)
    try:
        done = stopping.stop(default_paths(), "rdb1", BASE, grace=0.5, capture=True)
        assert done.returncode == 1
        assert f"rdb1: still running pid {stubborn.pid}" in done.stdout
        assert f"`uqs stop rdb1 --base-port {BASE} --kill` SIGKILLs them" in done.stdout
        assert stubborn.poll() is None, "never escalated without --kill"
    finally:
        reap(stubborn)


def test_with_kill_it_is_sigkilled_after_the_grace():
    stubborn = _dummy(IGNORES)
    try:
        done = stopping.stop(default_paths(), "rdb1", BASE, kill=True, grace=0.5, capture=True)
        assert done.returncode == 0, done.stdout
        assert f"rdb1: killed pid {stubborn.pid}" in done.stdout
        assert alive.instances(default_paths(), BASE)["rdb1"] == []
    finally:
        reap(stubborn)


def test_a_process_not_running_is_said_so_and_is_no_failure():
    done = stopping.stop(default_paths(), "rdb1", BASE, capture=True)
    assert done.returncode == 0 and "rdb1 is not currently running" in done.stdout


def test_a_name_that_is_not_a_local_process_is_refused_before_anything_is_signalled(
    monkeypatch,
):
    monkeypatch.setattr(
        alive, "stoppable", lambda paths, base_port, *_a, **_k: ({"rdb1": [11]}, {"rdb1": []})
    )
    monkeypatch.setattr(stopping.stack_procs, "assert_known_procnames", lambda *_a: None)
    sent = []
    monkeypatch.setattr(stopping, "stop_pids", lambda pids, **_k: sent.extend(pids) or [])
    with pytest.raises(UqsError, match="not a local process of this stack: nope"):
        stopping.stop_stack(default_paths(), "rdb1 nope", BASE)
    assert sent == []


def _restart(monkeypatch, tmp_path, stopped: int) -> tuple[subprocess.CompletedProcess, list]:
    """runtime.restart with a stop that exits `stopped`: what it returned, and
    what reached the launcher."""
    launched: list = []
    monkeypatch.setattr(runtime, "torq_launcher", lambda _p: tmp_path / "torq.sh")
    monkeypatch.setattr(runtime.start_policy, "refuse_start", lambda *_a: None)
    monkeypatch.setattr(
        stopping, "stop", lambda *_a, **_k: subprocess.CompletedProcess([], stopped, "s", "")
    )
    monkeypatch.setattr(
        runtime,
        "_bootstrap_and_run",
        lambda paths, args, *_a: launched.append(args) or subprocess.CompletedProcess(args, 0),
    )
    return runtime.restart(default_paths(), "rdb1", BASE), launched


def test_a_restart_whose_stop_leaves_one_running_starts_nothing(monkeypatch, tmp_path):
    done, launched = _restart(monkeypatch, tmp_path, stopped=1)
    assert done.returncode == 1 and launched == []


def test_a_restart_launches_once_the_stop_is_confirmed(monkeypatch, tmp_path):
    done, launched = _restart(monkeypatch, tmp_path, stopped=0)
    assert done.returncode == 0 and launched == [["restart", "rdb1"]]


def _timed_restart(monkeypatch, tmp_path, stop_takes: float, timeout: float) -> list:
    """runtime.restart under `timeout`, its stop taking `stop_takes` seconds of
    a fake clock: the timeout each launch was given."""
    clock = [1000.0]

    def stop(*_a, **_k):
        clock[0] += stop_takes
        return subprocess.CompletedProcess([], 0, "s", "")

    given: list = []
    monkeypatch.setattr(stopping.time, "monotonic", lambda: clock[0])
    monkeypatch.setattr(runtime, "torq_launcher", lambda _p: tmp_path / "torq.sh")
    monkeypatch.setattr(runtime.start_policy, "refuse_start", lambda *_a: None)
    monkeypatch.setattr(stopping, "stop", stop)
    monkeypatch.setattr(
        runtime,
        "_bootstrap_and_run",
        lambda paths, args, launcher, base_port, capture, timeout, selected: (
            given.append(timeout) or subprocess.CompletedProcess(args, 0)
        ),
    )
    runtime.restart(default_paths(), "rdb1", BASE, timeout=timeout)
    return given


def test_a_restarts_stop_comes_out_of_its_timeout(monkeypatch, tmp_path):
    """The stop phase ran on top of the launcher's whole timeout, so a restart
    could outlast the browser's wait the frontend sets it inside (#3185)."""
    assert _timed_restart(monkeypatch, tmp_path, stop_takes=15, timeout=40) == [25]


def test_a_stop_that_takes_the_whole_timeout_launches_nothing(monkeypatch, tmp_path):
    with pytest.raises(UqsError, match="the stop before it took the whole 40s"):
        _timed_restart(monkeypatch, tmp_path, stop_takes=41, timeout=40)


def test_uqs_stop_kill_passes_the_escalation_down(monkeypatch):
    monkeypatch.setattr(lifecycle, "_reject_unknown", lambda names: None)
    seen = []

    def stop(paths, names, base_port=None, **kw):
        seen.append(kw)
        return subprocess.CompletedProcess([], 0, None, "")

    monkeypatch.setattr(runtime, "stop", stop)
    runner = CliRunner()
    assert runner.invoke(cli.app, ["stop", "rdb1", "--kill"]).exit_code == 0
    assert runner.invoke(cli.app, ["stop", "rdb1"]).exit_code == 0
    assert [kw["kill"] for kw in seen] == [True, False]


def test_the_report_line_says_what_happened():
    assert stopping.ProcessStopped("rdb1", Stopped(7, True, True)).line() == "rdb1: killed pid 7"


# ------------------------- `all` and the processes started by name since (#3033)

#: The stack as alive.stoppable finds it: two startwithall=1 processes up, one
#: process started by name after them up, one that never starts with the
#: stack down - and, under this stack's base port but another tree's process
#: file, one that is not this stop's at all (stoppable leaves it out).
ROWS = [
    {"procname": "tp1", "startwithall": "1"},
    {"procname": "rdb1", "startwithall": "1"},
    {"procname": "crypto_book_1s1", "startwithall": "0"},
    {"procname": "crypto_trade_markout1", "startwithall": "0"},
]
FOUND = {"tp1": [101], "rdb1": [102], "crypto_book_1s1": [103], "crypto_trade_markout1": []}


@pytest.fixture
def stack(monkeypatch):
    """stopping over FOUND/ROWS: no process listed, none signalled. Returns
    the pids the stop signalled."""
    monkeypatch.setattr(alive, "stoppable", lambda *_a, **_k: (FOUND, {name: [] for name in FOUND}))
    monkeypatch.setattr(stopping.stack_procs, "assert_known_procnames", lambda *_a: None)
    monkeypatch.setattr(stopping.stack_procs, "effective_process_rows", lambda _paths: ROWS)
    sent: list[int] = []

    def stop_pids(pids, **_k):
        sent.extend(pids)
        return [Stopped(pid, True) for pid in pids]

    monkeypatch.setattr(stopping, "stop_pids", stop_pids)
    return sent


def test_stop_all_stops_a_process_started_by_name_after_the_stack(stack):
    done = stopping.stop(default_paths(), "all", BASE, capture=True)
    assert done.returncode == 0, done.stdout
    assert sorted(stack) == [101, 102, 103]
    assert "crypto_book_1s1: stopped pid 103" in done.stdout
    assert "tp1: stopped pid 101" in done.stdout and "rdb1: stopped pid 102" in done.stdout


def test_stop_all_is_silent_about_a_process_outside_the_stack_start_that_is_down(stack):
    done = stopping.stop(default_paths(), "all", BASE, capture=True)
    assert "crypto_trade_markout1" not in done.stdout


def test_stop_by_name_still_stops_only_the_names(stack):
    done = stopping.stop(default_paths(), "rdb1", BASE, capture=True)
    assert stack == [102]
    assert "crypto_book_1s1" not in done.stdout and "tp1" not in done.stdout


def test_a_restarts_stop_of_all_leaves_what_it_will_not_start_again(stack):
    """runtime.restart's stop: torq.sh's restart starts only the startwithall=1
    rows, so a process started by name stays up rather than being left down."""
    done = stopping.stop(default_paths(), "all", BASE, capture=True, running=False)
    assert sorted(stack) == [101, 102]
    assert "crypto_book_1s1" not in done.stdout


def test_restart_asks_its_stop_for_the_startwithall_rows_alone(monkeypatch, tmp_path):
    seen: list[dict] = []
    monkeypatch.setattr(runtime, "torq_launcher", lambda _p: tmp_path / "torq.sh")
    monkeypatch.setattr(runtime.start_policy, "refuse_start", lambda *_a: None)
    monkeypatch.setattr(
        stopping,
        "stop",
        lambda *_a, **k: seen.append(k) or subprocess.CompletedProcess([], 0, "", ""),
    )
    monkeypatch.setattr(
        runtime, "_bootstrap_and_run", lambda paths, args, *_a: subprocess.CompletedProcess(args, 0)
    )
    runtime.restart(default_paths(), "all", BASE)
    assert [k["running"] for k in seen] == [False]


def test_would_stop_names_what_the_stop_of_all_acts_on(stack):
    assert stopping.would_stop(default_paths(), "all", BASE) == ["tp1", "rdb1", "crypto_book_1s1"]
    assert stack == [], "a dry run signals nothing"


def test_uqs_stop_dry_run_lists_a_process_started_by_name(stack):
    result = CliRunner().invoke(cli.app, ["stop", "--dry-run", "--base-port", str(BASE)])
    assert result.exit_code == 0, result.output
    assert "would stop: tp1 rdb1 crypto_book_1s1" in result.output
    assert stack == []


def test_a_real_name_started_process_is_stopped_by_all_and_another_trees_is_not(tmp_path):
    """Real children: one of this tree's processes that does not start with
    the stack, as `uqs start NAME` would have run it, and the same process
    of another checkout under the same base port."""
    row = next(
        r
        for r in stopping.stack_procs.effective_process_rows(default_paths())
        if r.get("startwithall") == "0" and r.get("host", "localhost") == "localhost"
    )
    proc = (row["proctype"], row["procname"])
    ours = _dummy(OBEYS, proc=proc)
    other_tree = _dummy(OBEYS, procfile=tmp_path / "process.csv", proc=proc)
    try:
        done = stopping.stop(default_paths(), "all", BASE, grace=10, capture=True)
        assert done.returncode == 0, done.stdout
        assert f"{row['procname']}: stopped pid {ours.pid}" in done.stdout
        assert other_tree.poll() is None, "another checkout's process is left alone"
    finally:
        reap(ours, other_tree)


def test_a_name_given_twice_is_one_process():
    """`stop discovery1 discovery1` reported each pid twice and counted a survivor twice."""
    found = {"discovery1": [4242]}
    assert stopping._wanted(cast(UqsPaths, None), "discovery1 discovery1", found) == ["discovery1"]
