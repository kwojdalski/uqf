"""uqs/reader.py: what a command does when the program reading its output has gone.

Each case runs a real process with a real pipe whose reading end is closed after the first
line, as `uqs ... | head -1` closes it. torq.sh and the stack are stand-ins.
"""

from __future__ import annotations

import os
import signal
import socket
import subprocess
import sys
import textwrap
import time
from pathlib import Path

import pytest

from uqs import reader

#: The command line with one stack process up, its stop and its launcher faked; argv is uqs's.
CLI = """
    import os, subprocess, sys
    from pathlib import Path
    from uqs import paths
    from uqs.cli import entry
    from uqs.cli.fleet import start_warnings
    from uqs.stack import generated, runtime, start_check, stopping
    tmp = Path(os.environ["TMP_CASE"])
    entry.load_repo_env_files = lambda: None
    generated.lock_path = lambda paths: tmp / "lock"
    start_check.snapshot = lambda *a: {{}}
    start_check.confirm = lambda *a, **k: []
    stopping.stop_stack = lambda *a, **k: (["rdb1"] * 3, [], [])
    stopping.alive.status_table = lambda *a, **k: ""
    for name in ("unfed_inputs", "connection_cap", "monitor_coverage", "stranded_subscribers"):
        setattr(start_warnings, name, lambda *a, **k: None)
    launcher = tmp / "torq.sh"
    runtime.bootstrap = lambda *a, **k: {{}}
    runtime.deployment.planned = runtime.deployment.record = lambda *a: None
    runtime.qtree.is_flattened = lambda paths: False
    runtime.torq_launcher = lambda paths: launcher
    runtime.start_policy.refuse_start = lambda *a, **k: None
    {extra}
    entry.main()
"""


def _head(tmp_path: Path, args: list[str], extra: str = "", merged: bool = False) -> tuple:
    """(first line, exit code, stderr) of uqs `args`, its reader gone after one line."""
    launcher = tmp_path / "torq.sh"
    # bash's echo, like torq.sh's: a SIGPIPE at the second one kills the script
    launcher.write_text(
        f"#!/bin/bash\nfor i in 1 2 3; do echo starting $i; sleep 0.1; done\n"
        f'echo "$*" >> {tmp_path}/launched\n'
    )
    launcher.chmod(0o755)
    script = textwrap.dedent(CLI).format(extra=extra)
    child = subprocess.Popen(
        [sys.executable, "-c", script, *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT if merged else subprocess.PIPE,
        env={**os.environ, "TMP_CASE": str(tmp_path)},
    )
    assert child.stdout is not None
    try:
        line = child.stdout.readline()
        child.stdout.close()
        code = child.wait(timeout=60)
        return line, code, "" if child.stderr is None else child.stderr.read().decode()
    finally:
        child.kill()


@pytest.mark.parametrize("merged", [False, True], ids=["stdout", "2>&1"])
def test_a_restart_whose_reader_goes_still_starts_what_it_stopped(tmp_path: Path, merged: bool):
    """`uqs restart rdb1 | head -1` stopped rdb1, died of the closed pipe and said nothing."""
    line, code, err = _head(tmp_path, ["restart", "rdb1"], merged=merged)
    assert b"rdb1 is not currently running" in line
    assert (tmp_path / "launched").read_text() == "restart rdb1\n", err
    assert code == 0 and err == ""


LOG = "2026.12.26D07:00:00.000000000|host|rdb|rdb1|INF|job|line {}\n"


def _log(tmp_path: Path, lines: int) -> tuple[Path, str]:
    log = tmp_path / "out_rdb1.log"
    log.write_text("".join(LOG.format(i) for i in range(lines)))
    return log, "paths.UqsPaths.torq_log = lambda self, name, stream: tmp / f'{stream}_rdb1.log'"


def test_logs_ends_quietly_when_its_reader_goes(tmp_path: Path):
    """loguru printed a traceback on stderr for each of the lines nobody read."""
    _, extra = _log(tmp_path, 4000)
    line, code, err = _head(tmp_path, ["logs", "rdb1", "--lines", "4000"], extra)
    assert b"line 0" in line and err == "" and code == 1


def test_logs_follow_ends_at_the_first_line_nobody_reads(tmp_path: Path):
    """`uqs logs rdb1 -f | grep -m1 ready` never ended."""
    log, extra = _log(tmp_path, 1)
    writer = subprocess.Popen(
        [sys.executable, "-c",
         "import sys,time\nfor i in range(1200):\n"
         " open(sys.argv[1],'a').write(sys.argv[2]); time.sleep(.05)",
         str(log), LOG.format("later")],
    )  # fmt: skip
    try:
        began = time.monotonic()
        line, code, err = _head(tmp_path, ["logs", "rdb1", "-f"], extra)
    finally:
        writer.kill()
        writer.wait()
    assert line and err == "" and code == 1
    assert time.monotonic() - began < 50


def test_a_followed_start_ends_though_its_process_logs_nothing(tmp_path: Path):
    """`uqs start rdb1 -f | head -1`: torq.sh is not cut off, and the stream then ends."""
    _, extra = _log(tmp_path, 1)
    line, code, err = _head(tmp_path, ["start", "rdb1", "-f"], extra)
    assert line and (tmp_path / "launched").read_text() == "start rdb1\n", err
    assert code == 0 and "Traceback" not in err


ORDER = """
import subprocess, sys
from uqs import reader
with reader.outlived():
    for i in range(50):
        print(f"o{i}", flush=True)
        print(f"e{i}", file=sys.stderr, flush=True)
    reader.run(["/bin/sh", "-c", "echo o50; echo e50 >&2; echo o51"])
    print("e51", file=sys.stderr, flush=True)
"""


@pytest.mark.parametrize("kind", ["pipe", "socket"])
def test_stdout_and_stderr_on_one_descriptor_keep_their_order(kind: str):
    """`2>&1`, on a pipe and on the socket Node gives a child."""
    ends = os.pipe() if kind == "pipe" else [s.detach() for s in socket.socketpair()]
    child = subprocess.Popen([sys.executable, "-c", ORDER], stdout=ends[1], stderr=ends[1])
    os.close(ends[1])
    with open(ends[0], "rb") as out:
        said = out.read().split()
    assert child.wait(timeout=30) == 0
    assert said == [f"{s}{i}".encode() for i in range(52) for s in "oe"]


KILLED = """
import subprocess, sys
from uqs import reader
with reader.outlived():
    reader.run(["/bin/sh", "-c", "for i in 1 2 3 4 5; do echo $i; sleep .1; done; echo > $0",
                sys.argv[1]])
"""


@pytest.mark.parametrize("sig", [signal.SIGKILL, signal.SIGHUP])
def test_a_launcher_goes_on_when_uqs_is_killed(tmp_path: Path, sig: signal.Signals):
    """A caller's timeout kills uqs alone: the start it began is not cut off half way."""
    done = tmp_path / "done"
    child = subprocess.Popen([sys.executable, "-c", KILLED, str(done)], stdout=subprocess.PIPE)
    assert child.stdout is not None and child.stdout.readline() == b"1\n"
    child.send_signal(sig)
    assert child.stdout.read() == b"2\n3\n4\n5\n"
    child.wait(timeout=30)
    until = time.monotonic() + 10
    while not done.exists() and time.monotonic() < until:
        time.sleep(0.05)
    assert done.exists()


def test_what_the_reader_has_not_read_when_uqs_ends_is_not_lost():
    """A pager left open: the relay keeps the launcher's last lines for it."""
    script = "from uqs import reader; reader.RELAY_SECONDS = .1; import sys; " \
        "reader.run([sys.executable, '-c', 'print(\"x\" * 100_000)'])"  # fmt: skip
    child = subprocess.Popen([sys.executable, "-c", script], stdout=subprocess.PIPE)
    assert child.wait(timeout=30) == 0 and child.stdout is not None
    assert child.stdout.read() == b"x" * 100_000 + b"\n"


def test_a_command_with_no_stderr_still_runs(monkeypatch: pytest.MonkeyPatch):
    """`2>&-`: Python gives such a process a sys.stderr of None."""
    monkeypatch.setattr(sys, "stderr", None)
    with reader.outlived():
        assert reader.run(["/bin/sh", "-c", "exit 3"], capture_output=True).returncode == 3
