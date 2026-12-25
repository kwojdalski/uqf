"""No pytest run leaves a TorQ process of this checkout behind (#3044).

A test that reached a real `torq.sh start all` - test_json_stdout.py's
`uqs start --json` in a subprocess, which none of conftest.py's monkeypatches
reach - left the whole uqf stack running after every run: 22 processes on
-stackid 6050, holding the runtime's ports and licence connections, found
hours later. The test passed; nothing said so.

This is the backstop. At the start of a run it notes which processes run this
checkout's lib/torq/torq.q - a stack the developer started is theirs, and is
left alone - and at the end it stops every one that was not there before AND
that a test of this run started, then fails the run naming them. A test's
process is told by the environment marker the run exports (MARKER, a token
unique to the run, set once and inherited by every child and daemon a test starts, xdist
workers included): a stack another session or the developer starts while the
suite runs has no such marker and is never touched. A process of another checkout runs another
torq.q (a worktree's is under .claude/worktrees/...), and matches only by its
own path, never by this one's. Two `ps` calls a run, in the xdist controller
or a plain run - never in a worker, which would see the other workers'
stacks mid-test.

Loaded by the root conftest.py.
"""

from __future__ import annotations

import os
import subprocess
import uuid
from pathlib import Path

import pytest

#: Each leftover's SIGTERM grace, then SIGKILL (uqs.process_stop.stop_pids).
GRACE_SECONDS = 5.0

#: The environment variable carrying the run's token to every process a test starts.
MARKER = "UQF_STACK_GUARD_RUN"


def torq_script(root: Path) -> set[str]:
    """The spellings of `root`'s lib/torq/torq.q a command line may carry."""
    script = root / "lib" / "torq" / "torq.q"
    return {str(script), str(script.resolve())}


def running(root: Path) -> dict[int, str]:
    """{pid: command line} of every live process running `root`'s torq.q: the
    script is one of its arguments, exactly - another checkout's torq.q, or a
    path that merely starts with this one, is not."""
    spellings = torq_script(root)
    listed = subprocess.run(
        ["ps", "-A", "-ww", "-o", "pid=,stat=,command="],
        capture_output=True,
        text=True,
        errors="surrogateescape",  # any process may hold bytes that are not UTF-8
        timeout=30,
        check=True,
    )
    found: dict[int, str] = {}
    for line in listed.stdout.splitlines():
        pid, stat, command = (line.split(None, 2) + ["", ""])[:3]
        if not pid.isdigit() or stat.startswith("Z"):
            continue
        # ps joins the arguments with spaces, so a spaced path is matched as a whole word run
        if any(f" {s} " in f" {command} " for s in spellings):
            found[int(pid)] = command
    return found


def environment(pid: int) -> str:
    """`pid`'s environment as text ('' when unreadable): /proc on Linux, `ps -E` on macOS."""
    try:
        return (
            Path(f"/proc/{pid}/environ").read_bytes().replace(b"\0", b" ").decode(errors="replace")
        )
    except OSError:
        pass
    done = subprocess.run(
        ["ps", "-E", "-ww", "-p", str(pid), "-o", "command="],
        capture_output=True, text=True, errors="surrogateescape", timeout=30, check=False,
    )  # fmt: skip
    return done.stdout


def started_by_run(pid: int, token: str) -> bool:
    """Whether `pid` carries this run's marker: a test started it, or a child of one."""
    return f"{MARKER}={token}" in environment(pid).split()


def leftovers(root: Path, before: dict[int, str], token: str) -> dict[int, str]:
    """What runs `root`'s torq.q now, did not when the run began, and a test of this
    run started - not what another session or the developer started meanwhile."""
    return {
        pid: cmd
        for pid, cmd in running(root).items()
        if before.get(pid) != cmd and started_by_run(pid, token)
    }


def stop(pids) -> list:
    """SIGTERM, then SIGKILL after GRACE_SECONDS: the tree's one stop policy."""
    from uqs.process_stop import stop_pids

    return stop_pids(pids, kill=True, grace=GRACE_SECONDS)


def describe(root: Path, left: dict[int, str], stopped) -> str:
    """The failure: each leftover by pid and command line, and what became of it."""
    verdicts = {s.pid: s.verdict for s in stopped}
    lines = [
        f"{len(left)} process(es) running {root / 'lib' / 'torq' / 'torq.q'} were started "
        "during this run and still running at its end - a test started a stack it did "
        "not stop (#3044). Stopped now:"
    ]
    lines += [f"  pid {pid} ({verdicts.get(pid, '?')}): {cmd}" for pid, cmd in sorted(left.items())]
    return "\n".join(lines)


class StackGuard:
    """The pytest plugin: snapshot at sessionstart, check at sessionfinish."""

    def __init__(self, root: Path) -> None:
        self.root = root
        # An xdist worker (and a nested pytest) inherits the controller's token.
        self.token = os.environ.setdefault("UQF_STACK_GUARD_RUN", uuid.uuid4().hex)
        self.before: dict[int, str] | None = None
        self.problem: str | None = None

    @staticmethod
    def _worker(config) -> bool:
        return hasattr(config, "workerinput")

    def pytest_sessionstart(self, session) -> None:
        if not self._worker(session.config):
            self.before = running(self.root)

    @pytest.hookimpl(trylast=True)
    def pytest_sessionfinish(self, session) -> None:
        if self.before is None:
            return
        left = leftovers(self.root, self.before, self.token)
        if not left:
            return
        self.problem = describe(self.root, left, stop(left))
        if session.exitstatus in (pytest.ExitCode.OK, pytest.ExitCode.NO_TESTS_COLLECTED):
            session.exitstatus = pytest.ExitCode.TESTS_FAILED

    def pytest_terminal_summary(self, terminalreporter) -> None:
        if self.problem:
            terminalreporter.section("TorQ processes left running", sep="=", red=True)
            terminalreporter.write_line(self.problem)
