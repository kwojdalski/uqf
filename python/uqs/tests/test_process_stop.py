"""One stop policy for every stop path (#2689): uqs.process_stop.

The stop reaps a child it ends (a zombie is gone), so a test reads what
happened from the Stopped it returns, not from the child's exit status.

SIGTERM, wait until the process is confirmed gone, SIGKILL only where the
caller allows it, and report honestly. The fakes pin the rules; the rest
signal real children - one that obeys SIGTERM, one slow to, and one that
ignores it.
"""

from __future__ import annotations

import inspect
import signal
import time

import pytest
from stop_children import IGNORES, OBEYS, SLOW, reap, spawn

from uqs.process_stop import Stopped, pid_running, stop_pids


def _stop(alive: set[int], pids, *, kill: bool, dies_on=signal.SIGTERM, vanished=()):
    sent: list[tuple[int, int]] = []

    def send(pid: int, sig: int) -> None:
        if pid in vanished:
            raise ProcessLookupError
        sent.append((pid, sig))
        if sig in (dies_on, signal.SIGKILL):
            alive.discard(pid)

    results = stop_pids(
        pids,
        kill=kill,
        grace=3,
        kill_wait=3,
        running=lambda pid: pid in alive,
        send=send,
        clock=iter(range(1000)).__next__,
        sleep=lambda _s: None,
        started=lambda _pid: None,
    )
    return results, sent


def test_sigterm_goes_to_every_pid_and_a_gone_one_is_stopped():
    results, sent = _stop({11, 12}, [11, 12], kill=True)
    assert sent == [(11, signal.SIGTERM), (12, signal.SIGTERM)]
    assert results == [Stopped(11, True), Stopped(12, True)]
    assert [r.verdict for r in results] == ["stopped", "stopped"]


def test_without_kill_a_survivor_is_reported_still_running_and_never_sigkilled():
    results, sent = _stop({11}, [11], kill=False, dies_on=None)
    assert sent == [(11, signal.SIGTERM)]
    assert results == [Stopped(11, gone=False, killed=False)]
    assert results[0].verdict == "still running"


def test_with_kill_only_the_survivors_get_sigkill():
    alive = {11, 12}
    sent: list[tuple[int, int]] = []

    def send(pid, sig):
        sent.append((pid, sig))
        if sig == signal.SIGKILL or pid == 11:
            alive.discard(pid)

    results = stop_pids(
        [11, 12], kill=True, grace=3, running=lambda p: p in alive, send=send,
        clock=iter(range(1000)).__next__, sleep=lambda _s: None, started=lambda _p: None,
    )  # fmt: skip
    assert sent == [(11, signal.SIGTERM), (12, signal.SIGTERM), (12, signal.SIGKILL)]
    assert [r.verdict for r in results] == ["stopped", "killed"]


def test_a_pid_owned_by_another_user_is_still_running_and_the_rest_are_stopped():
    """#3204 UQS3-8: PermissionError from the first pid's SIGTERM escaped,
    so the pids after it were never signalled."""
    alive = {11, 12}
    sent: list[tuple[int, int]] = []

    def send(pid, sig):
        if pid == 11:
            raise PermissionError
        sent.append((pid, sig))
        alive.discard(pid)

    results = stop_pids(
        [11, 12], kill=True, grace=3, running=lambda p: p in alive, send=send,
        clock=iter(range(1000)).__next__, sleep=lambda _s: None, started=lambda _p: None,
    )  # fmt: skip
    assert sent == [(12, signal.SIGTERM)]
    assert [r.verdict for r in results] == ["still running", "stopped"]


def test_a_pid_already_gone_is_not_an_error():
    results, sent = _stop(set(), [11], kill=True, vanished={11})
    assert sent == [] and results == [Stopped(11, True)]


def test_a_real_process_that_obeys_sigterm_is_stopped_not_killed():
    child = spawn(OBEYS)
    try:
        [result] = stop_pids([child.pid], kill=True, grace=10)
        assert result == Stopped(child.pid, gone=True, killed=False)
    finally:
        reap(child)


def test_a_slow_exit_is_waited_for_and_confirmed_not_given_up_on():
    child = spawn(SLOW)
    try:
        began = time.monotonic()
        [result] = stop_pids([child.pid], kill=True, grace=10)
        assert result == Stopped(child.pid, gone=True, killed=False), "waited, not escalated"
        assert time.monotonic() - began >= 0.9, "it took its second to exit"
    finally:
        reap(child)


def test_a_process_that_ignores_sigterm_is_reported_still_running_without_kill():
    child = spawn(IGNORES)
    try:
        [result] = stop_pids([child.pid], kill=False, grace=0.5)
        assert result == Stopped(child.pid, gone=False, killed=False)
        assert child.poll() is None, "still running: nothing escalated"
    finally:
        reap(child)


def test_a_process_that_ignores_sigterm_is_sigkilled_with_kill():
    child = spawn(IGNORES)
    try:
        [result] = stop_pids([child.pid], kill=True, grace=0.5)
        assert result == Stopped(child.pid, gone=True, killed=True)
    finally:
        reap(child)


def test_an_exited_child_reads_as_gone_although_it_is_a_zombie():
    child = spawn(OBEYS)
    child.send_signal(signal.SIGTERM)
    time.sleep(0.3)  # exited, not yet reaped by its parent: a zombie
    try:
        assert not pid_running(child.pid)
    finally:
        reap(child)


@pytest.mark.parametrize("pid", [0, -1])
def test_a_process_group_selector_is_never_running(pid):
    assert not pid_running(pid)


@pytest.mark.parametrize("pid", [0, -1])
@pytest.mark.parametrize("kill", [False, True])
def test_a_process_group_selector_is_refused_and_nothing_is_signalled(pid, kill):
    """#2983: kill(0) is this process group, kill(-1) every process the user owns."""
    sent: list[tuple[int, int]] = []
    with pytest.raises(ValueError, match=f"refusing to signal pid {pid}: 0 and negative"):
        stop_pids([4242, pid], kill=kill, send=lambda p, s: sent.append((p, s)))
    assert sent == [], "not even the valid pid before it"


def test_a_pid_recycled_during_the_grace_is_not_sigkilled():
    """#2983: the SIGTERMed process left, another took its number - not SIGKILLed."""
    sent: list[tuple[int, int]] = []
    starts = iter(["09:00:00", "09:00:07"])  # before the SIGTERM, then at the SIGKILL
    results = stop_pids(
        [11], kill=True, grace=3, running=lambda _p: True, send=lambda p, s: sent.append((p, s)),
        clock=iter(range(1000)).__next__, sleep=lambda _s: None, started=lambda _p: next(starts),
    )  # fmt: skip
    assert sent == [(11, signal.SIGTERM)]
    assert results == [Stopped(11, gone=True, killed=False)], "the one SIGTERMed is gone"


def test_an_unreadable_start_time_still_allows_the_sigkill():
    sent: list[tuple[int, int]] = []
    starts = iter(["09:00:00", None])
    stop_pids(
        [11], kill=True, grace=3, running=lambda _p: True, send=lambda p, s: sent.append((p, s)),
        clock=iter(range(1000)).__next__, sleep=lambda _s: None, started=lambda _p: next(starts),
    )  # fmt: skip
    assert sent == [(11, signal.SIGTERM), (11, signal.SIGKILL)]


def _fake_proc(tmp_path, pid: int, ticks: str):
    """A /proc holding one process's stat, its start at `ticks` since boot."""
    (tmp_path / str(pid)).mkdir()
    fields = ["S"] + ["0"] * 18 + [ticks, "0", "0"]
    (tmp_path / str(pid) / "stat").write_text(f"{pid} (q (busy)) " + " ".join(fields) + "\n")
    return tmp_path


def test_a_survivor_whose_lstart_drifts_is_still_sigkilled(monkeypatch, tmp_path):
    """#3254: Linux's lstart moves between two reads of one process; the kernel's
    start ticks do not, so a SIGTERM-ignoring survivor is SIGKILLed, not taken
    for a newcomer and reported gone while it runs. No real process is signalled."""
    import uqs.process_stop as process_stop

    monkeypatch.setattr(process_stop, "_PROC", _fake_proc(tmp_path, 11, "4242"))
    drift = iter(["10:00:00", "10:00:01"])
    monkeypatch.setattr(process_stop, "process_started", lambda _p: next(drift))
    sent: list[tuple[int, int]] = []
    alive = {11}

    def send(pid: int, sig: int) -> None:
        sent.append((pid, sig))
        if sig == signal.SIGKILL:
            alive.discard(pid)

    results = stop_pids(
        [11], kill=True, grace=3, kill_wait=3, running=lambda p: p in alive, send=send,
        clock=iter(range(1000)).__next__, sleep=lambda _s: None,
        started=process_stop.process_start_mark,
    )  # fmt: skip
    assert sent == [(11, signal.SIGTERM), (11, signal.SIGKILL)]
    assert results == [Stopped(11, gone=True, killed=True)]
    default = inspect.signature(stop_pids).parameters["started"].default
    assert default is process_stop.process_start_mark, "every stop path reads the stable mark"


def test_the_start_mark_falls_back_to_lstart_without_proc(monkeypatch, tmp_path):
    import uqs.process_stop as process_stop

    monkeypatch.setattr(process_stop, "_PROC", tmp_path / "absent")
    monkeypatch.setattr(process_stop, "process_started", lambda p: f"lstart-{p}")
    assert process_stop.process_start_mark(11) == "lstart-11"
    monkeypatch.setattr(process_stop, "_PROC", _fake_proc(tmp_path, 12, "77"))
    assert process_stop.process_start_mark(12) == "boot+77"
