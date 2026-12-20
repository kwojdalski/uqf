"""SIGTERM takes the Ctrl-C path (#3612): the MCP server cancels a call by
terminating `uqs`, and before this nothing ran - no rollback, no `finally`, and
the child the command had started kept running."""

from __future__ import annotations

import asyncio
import os
import signal
import subprocess
import sys
import textwrap
import time
from pathlib import Path

import pytest

from uqs import mcp_child, mcp_server
from uqs.paths import UqsError

#: Runs the real `entry.main` with the CLI app replaced by one that starts a
#: child, then waits as a command would; its `finally` is the rollback.
SCRIPT = textwrap.dedent(
    """
    import subprocess, sys, time
    from pathlib import Path
    from uqs.cli import entry

    marker, pidfile = Path(sys.argv[1]), Path(sys.argv[2])

    def app(prog_name=None):
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
        pidfile.write_text(str(child.pid))
        try:
            time.sleep(60)
        finally:
            child.kill()
            marker.write_text("rolled back")

    entry.app = app
    sys.argv = ["uqs"]
    entry.main()
    """
)


def _gone(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


def test_a_uqs_child_given_sigterm_runs_its_finally_and_kills_its_own_child(tmp_path: Path):
    marker, pidfile = tmp_path / "marker", tmp_path / "pid"
    proc = subprocess.Popen([sys.executable, "-c", SCRIPT, str(marker), str(pidfile)])
    try:
        deadline = time.monotonic() + 30
        while not pidfile.exists() or not pidfile.read_text():
            assert time.monotonic() < deadline and proc.poll() is None, "the command never started"
            time.sleep(0.05)
        grandchild = int(pidfile.read_text())
        proc.send_signal(signal.SIGTERM)
        proc.wait(timeout=30)
        assert marker.read_text() == "rolled back"
        deadline = time.monotonic() + 10
        while not _gone(grandchild) and time.monotonic() < deadline:
            time.sleep(0.05)
        assert _gone(grandchild), "the command's own child outlived it"
    finally:
        proc.kill()
        if pidfile.exists() and pidfile.read_text() and not _gone(int(pidfile.read_text())):
            os.kill(int(pidfile.read_text()), signal.SIGKILL)


def test_a_confirmed_call_gets_time_to_roll_back(monkeypatch):
    graces = []

    async def stop(child, grace=mcp_child.GRACE):
        graces.append(grace)
        child.kill()
        await child.wait()

    monkeypatch.setattr(mcp_child, "_stop", stop)
    monkeypatch.setattr(
        mcp_child, "child_argv", lambda argv: [sys.executable, "-c", "import time; time.sleep(30)"]
    )
    monkeypatch.setenv(mcp_child.TIMEOUT_ENV, "0.3")
    for argv in (["deploy", "push", "--yes"], ["deploy", "push", "--dry-run"]):
        with pytest.raises(UqsError, match="did not finish"):
            asyncio.run(mcp_server.run_child(argv))
    assert graces == [mcp_child.CONFIRMED_GRACE, mcp_child.GRACE]
