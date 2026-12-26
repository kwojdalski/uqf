"""A q that does a command's work ends with it (uqs.stack.q_child): a signal to uqs alone
left the q publishing, or rewriting an HDB, with nobody reading. The q's side is in
test_data_replay_hdb.py and test_data_compress_offline.py; here the child is a script."""

from __future__ import annotations

import os
import signal
import sys
from pathlib import Path

import pytest

from uqs.stack import q_child

#: Prints a line until the stop file is there, then "stopped"; one with @LOOKS@ False never does.
CHILD = """
import os, sys, time
print(os.getpid(), os.getpgid(0), flush=True)
for _ in range(600):
    if @LOOKS@ and os.path.exists(os.environ["UQF_STOP_FILE"]):
        print("stopped", flush=True); sys.exit(0)
    print("tick", flush=True); time.sleep(0.05)
"""


@pytest.fixture(autouse=True)
def no_signal_is_a_later_one(monkeypatch):
    """A second signal ends the child at once when it comes FORCE_AFTER_S after the first, which
    a loaded machine can make of two sent together. The test of that sets its own."""
    monkeypatch.setattr(q_child, "FORCE_AFTER_S", 600.0)


def _run(on_line, *, looks: bool = True, stoppable: bool = True) -> q_child.Ended:
    script = CHILD.replace("@LOOKS@", str(looks))
    return q_child.run(
        [sys.executable, "-c", script], cwd=Path.cwd(), env=dict(os.environ),
        on_line=on_line, stoppable=stoppable,
    )  # fmt: skip


def _gone(ended_or_out: str) -> bool:
    pid = int(ended_or_out.split()[0])
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


@pytest.mark.parametrize("sig", [signal.SIGTERM, signal.SIGHUP, signal.SIGINT])
def test_a_signal_asks_the_child_to_stop_and_is_waited_out(sig):
    was = signal.getsignal(sig)
    sent = []

    def on_line(line):
        if line == "tick\n" and len(sent) < 2:  # `timeout` signals the command, then its group
            sent.append(line)
            signal.raise_signal(sig)

    ended = _run(on_line)
    assert (ended.code, ended.signalled) == (0, True)
    assert ended.stdout.endswith("stopped\n") and _gone(ended.stdout)
    assert signal.getsignal(sig) is was


def test_a_later_signal_ends_a_child_that_does_not_stop(monkeypatch):
    monkeypatch.setattr(q_child, "FORCE_AFTER_S", 0.2)
    ended = _run(lambda line: signal.raise_signal(signal.SIGTERM), looks=False)
    assert ended.code == -signal.SIGKILL and _gone(ended.stdout)


def test_a_child_that_only_reads_is_ended_at_once():
    ended = _run(lambda line: signal.raise_signal(signal.SIGTERM), looks=False, stoppable=False)
    assert ended.code == -signal.SIGKILL and ended.signalled and _gone(ended.stdout)


def test_a_reader_that_fails_does_not_leave_the_child_running():
    """`uqs ... | head`: the progress line's BrokenPipeError left the q publishing."""
    seen = []

    def on_line(line):
        seen.append(line)
        if line == "tick\n":
            raise BrokenPipeError("the pipe is closed")

    with pytest.raises(BrokenPipeError):
        _run(on_line)
    assert _gone(seen[0]) and seen.count("tick\n") == 1


def test_the_child_stays_in_the_commands_group():
    """In a session of its own it outlived a closed terminal, a Ctrl-Z and a kill of the group:
    the signals uqs does not take must still reach it."""
    ended = _run(lambda line: None if line != "tick\n" else signal.raise_signal(signal.SIGINT))
    pid, group = ended.stdout.split("\n")[0].split()
    assert group == str(os.getpgid(0)) != pid


@pytest.mark.parametrize("sig", q_child.BLOCKED)
def test_a_signal_the_terminal_sends_the_child_too_does_not_end_it(sig):
    sent = []

    def on_line(line):
        if not sent:
            sent.append(int(line.split()[0]))
            os.kill(sent[0], sig)
        elif line == "tick\n" and len(sent) < 5:
            sent.append(line)
        elif len(sent) == 5:
            sent.append(line)
            signal.raise_signal(signal.SIGTERM)

    assert _run(on_line).code == 0


def test_the_child_is_stopped_although_nothing_can_be_said(monkeypatch):
    """A closed terminal: the notice raised EIO out of the handler, before the stop."""

    def gone(fd, data):
        raise OSError(5, "Input/output error")

    monkeypatch.setattr(q_child.os, "write", gone)
    ended = _run(lambda line: line == "tick\n" and signal.raise_signal(signal.SIGHUP))
    assert (ended.code, ended.signalled) == (0, True) and _gone(ended.stdout)
