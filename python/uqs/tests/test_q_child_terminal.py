"""What a terminal, a shell or a supervisor can do to a uqs whose q is working: once uqs has
ended no q is left, and nothing more is published or rewritten (uqs.stack.q_child).

uqs is a job of a stand-in shell on a pty: a job in its own process group, which is what a
Ctrl-Z needs to act and what a closing terminal hangs up - twice, as bash does. Both callers
run, `data replay --into-tickerplant` into a tickerplant double and `data compress --offline`
over a scratch HDB, on each q."""

from __future__ import annotations

import contextlib
import os
import pty
import signal
import subprocess
import sys
import time
from collections.abc import Callable
from pathlib import Path

import pytest
import test_data_compress_offline as offline
import test_data_replay_hdb as replay
from test_data_replay_hdb import q  # noqa: F401 - the fixture, one case per engine

ROOT = replay.ROOT

#: argv: the directory of its files, then the job. Runs the job in the foreground and tells
#: what became of it: `status` once it has ended, `stopped` while it is.
SHELL = """
import fcntl, os, signal, sys, termios, time
fcntl.ioctl(0, termios.TIOCSCTTY, 0)
box, job = sys.argv[1], sys.argv[2:]
say = lambda name, text="": open(f"{box}/{name}", "w").write(str(text))
signal.signal(signal.SIGTTOU, signal.SIG_IGN)
r, w = os.pipe()  # `uqs ... |& head`, whose head goes when told (SIGUSR1)
signal.signal(signal.SIGUSR1, lambda *_: (os.close(r), say("deaf")))
pid = os.fork()
if pid == 0:
    os.setpgid(0, 0)
    for s in (signal.SIGHUP, signal.SIGINT, signal.SIGQUIT, signal.SIGTTOU):
        signal.signal(s, signal.SIG_DFL)  # whatever pytest was started with (nohup, a `&`)
    if os.environ.get("PIPED"): os.dup2(w, 1); os.dup2(w, 2)
    os.close(r); os.close(w)
    os.execv(job[0], job)
os.close(w)
try: os.setpgid(pid, pid)
except OSError: pass
os.tcsetpgrp(0, pid)
def hup(*_):
    for _ in range(2):
        try: os.killpg(pid, signal.SIGHUP)
        except ProcessLookupError: pass
signal.signal(signal.SIGHUP, hup)
say("pid", pid)
while True:
    _, st = os.waitpid(pid, os.WUNTRACED)
    if not os.WIFSTOPPED(st): break
    say("stopped")
    while not os.path.exists(f"{box}/fg"): time.sleep(0.05)
    os.tcsetpgrp(0, pid); os.killpg(pid, signal.SIGCONT)
say("status", os.waitstatus_to_exitcode(st))
"""

#: uqs, with the engine's script swapped where a hook has to slow it.
JOB = """
import os, sys
from pathlib import Path
from uqs.stack import hdb_compress_offline
if os.environ.get("WRAPPER"): hdb_compress_offline.SCRIPT = Path(os.environ["WRAPPER"])
from uqs.launch import main
main()
"""


def _until(what, why: str | Callable[[], str], seconds: float = 40.0) -> None:
    deadline = time.monotonic() + seconds
    while not what():
        assert time.monotonic() < deadline, why if isinstance(why, str) else why()
        time.sleep(0.02)


class Job:
    """uqs at work in the stand-in shell, its q running."""

    def __init__(self, tmp: Path, argv: list[str], env: dict[str, str]):
        self.box = tmp / "box"
        self.box.mkdir()
        self.hdb = tmp / "hdb"
        (tmp / "shell.py").write_text(SHELL)
        (tmp / "job.py").write_text(JOB)
        words = [sys.executable, str(tmp / "shell.py"), str(self.box),
                 sys.executable, str(tmp / "job.py"), *argv]  # fmt: skip
        (tmp / "data").mkdir()  # uqs keeps its own records there, not in the checkout
        env = {**os.environ, "UQS_DATA_ROOT": str(tmp / "data"), **env}
        self.tty, end = pty.openpty()
        self.proc = subprocess.Popen(  # noqa: S603
            words, stdin=end, stdout=end, stderr=end, cwd=ROOT, env=env,
            start_new_session=True,
        )  # fmt: skip
        os.close(end)
        os.set_blocking(self.tty, False)
        self.said = b""

    def read(self) -> bool:
        """Drain the terminal, or the job would block on it."""
        try:
            while chunk := os.read(self.tty, 65536):
                self.said += chunk
        except OSError:
            pass
        return True

    @property
    def pid(self) -> int:
        return int((self.box / "pid").read_text())

    def qs(self) -> list[int]:
        """The q processes working on this test's HDB. Not one's own fork: until its exec, the
        child of a q's `system` is listed under the q's command line."""
        ps = subprocess.run(
            ["ps", "-axww", "-o", "pid=,ppid=,command="], capture_output=True, text=True
        )
        ours = {int(ln.split()[0]): int(ln.split()[1]) for ln in ps.stdout.splitlines()
                if str(self.hdb) in ln and ("_main.q" in ln or "wrapper.q" in ln)}  # fmt: skip
        return [pid for pid, parent in ours.items() if parent not in ours]

    def ended(self) -> bool:
        return self.read() and (self.box / "status").exists()

    def finish(self) -> None:
        for pid in self.qs():
            os.kill(pid, signal.SIGKILL)
        for act in (lambda: os.killpg(self.pid, signal.SIGKILL), lambda: os.close(self.tty)):
            with contextlib.suppress(OSError, ValueError):
                act()
        self.proc.kill()
        self.proc.wait()


def close(job: Job) -> None:
    os.close(job.tty)


def ctrl_c(job: Job) -> None:
    os.write(job.tty, b"\x03")


def ctrl_c_twice(job: Job) -> None:
    os.write(job.tty, b"\x03\x03")


def ctrl_backslash(job: Job) -> None:
    os.write(job.tty, b"\x1c")


def ctrl_z_then_fg_then_ctrl_c(job: Job) -> None:
    os.write(job.tty, b"\x1a")
    _until((job.box / "stopped").exists, "Ctrl-Z did not stop uqs")
    (child,) = job.qs()
    state = subprocess.run(["ps", "-o", "stat=", "-p", str(child)], capture_output=True, text=True)
    assert state.stdout.startswith("T"), "the q went on while uqs was stopped"
    (job.box / "fg").touch()
    time.sleep(0.2)
    os.write(job.tty, b"\x03")


def two_hangups(job: Job) -> None:
    os.kill(job.pid, signal.SIGHUP)
    os.kill(job.pid, signal.SIGHUP)


def term_to_the_group(job: Job) -> None:
    os.killpg(job.pid, signal.SIGTERM)


def kill_of_the_group(job: Job) -> None:
    os.killpg(job.pid, signal.SIGKILL)


def kill_of_uqs_alone(job: Job) -> None:
    os.kill(job.pid, signal.SIGKILL)


def term_with_nobody_reading(job: Job) -> None:
    job.proc.send_signal(signal.SIGUSR1)
    _until((job.box / "deaf").exists, "the reader did not go")
    os.kill(job.pid, signal.SIGTERM)


ACTS = [close, ctrl_c, ctrl_c_twice, ctrl_backslash, ctrl_z_then_fg_then_ctrl_c, two_hangups,
        term_to_the_group, kill_of_the_group, kill_of_uqs_alone,
        term_with_nobody_reading]  # fmt: skip


def _skip_most_on_peachq(engine: str, act) -> None:
    """The signals are Python's to take on either q: PeachQ runs the acts the q itself feels."""
    if engine == "peachq" and act not in (
        close,
        ctrl_backslash,
        ctrl_z_then_fg_then_ctrl_c,
        kill_of_uqs_alone,
    ):
        pytest.skip("run on KDB-X")


def _wrapped(tmp: Path, binary: Path, act) -> str:
    """QCMD for `act`: for a killed uqs a wrapper that does not exec, so the q's parent is not
    uqs, and outlives it."""
    if act is not kill_of_uqs_alone:
        return str(binary)
    wrapper = tmp / "q-wrapper.sh"
    wrapper.write_text(f'#!/bin/sh\n"{binary}" "$@"\n')
    wrapper.chmod(0o755)
    return str(wrapper)


def _act(job: Job, act, working, changed) -> None:
    try:
        _until(lambda: job.read() and working(), lambda: f"q never began: {job.said[-800:]!r}")
        act(job)
        _until(job.ended, lambda: f"uqs did not end: {job.said[-800:]!r}")
        if act in (kill_of_the_group, kill_of_uqs_alone):  # its next safe point, or at once
            _until(lambda: not job.qs(), "the q outlived its uqs", 6.0)
        assert job.qs() == [], "a q is left with no uqs"
        was = changed()
        time.sleep(1.2)
        assert changed() == was, "and it went on"
    finally:
        job.finish()


@pytest.mark.parametrize("act", ACTS)
def test_no_replay_outlives_its_uqs(q, tmp_path, act):  # noqa: F811 - the fixture
    _skip_most_on_peachq(q[0], act)
    script = tmp_path / "build.q"
    script.write_text(replay.BUILD)
    replay.run_q(q[1], script, {**os.environ, "HDB": str(tmp_path / "hdb")})
    target = replay.Double(q[1], tmp_path)
    try:
        empty = target.log.stat().st_size
        job = Job(tmp_path, [
            "data", "replay", "--into-tickerplant", "--hdb", str(tmp_path / "hdb"), "--from",
            "2026-11-17", "--to", "2026-11-19", "--port", str(target.port), "--speed", "2",
            "--progress-every", "0.3" if act is term_with_nobody_reading else "0", "--apply",
            "--yes",
        ], {"PIPED": "1" if act is term_with_nobody_reading else "",
            "QCMD": _wrapped(tmp_path, q[1], act)})  # fmt: skip
        size = lambda: target.log.stat().st_size  # noqa: E731
        _act(job, act, lambda: size() > empty, size)
    finally:
        target.stop()


@pytest.mark.parametrize("act", ACTS)
def test_no_compression_outlives_its_uqs(q, tmp_path, act):  # noqa: F811 - the fixture
    _skip_most_on_peachq(q[0], act)
    script = tmp_path / "build.q"
    script.write_text(offline.BUILD)
    replay.run_q(q[1], script, {**os.environ, "HDB": str(tmp_path / "hdb")})
    (tmp_path / "scratch").mkdir()
    started = tmp_path / "started"
    (tmp_path / "wrapper.q").write_text(offline.WRAPPER.replace(
        "@HOOKS@", f'.qcmpo.hook[`copied]:{{[c] system "touch {started}; sleep 0.8"}};'
    ))  # fmt: skip
    job = Job(tmp_path, [
        "data", "compress", "--offline", "--hdb", str(tmp_path / "hdb"), "--table", "deal_a",
        "--from", "2026-11-17", "--to", "2026-11-19", "--tmp-dir", str(tmp_path / "scratch"),
        "--apply", "--yes", "--quiesced",
    ], {"WRAPPER": str(tmp_path / "wrapper.q"),
        "PIPED": "1" if act is term_with_nobody_reading else "",
            "QCMD": _wrapped(tmp_path, q[1], act)})  # fmt: skip

    def files():
        return sorted((str(p), p.stat().st_mtime_ns) for p in tmp_path.rglob("hdb/**/*"))

    _act(job, act, started.exists, files)
