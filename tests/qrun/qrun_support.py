"""Running one q script as one test: the process handling every module here shares.

What scripts/test.py's `_run` did for its lanes, kept to what a test needs:

* stdin is /dev/null, so a script that ends without `exit` exits at EOF rather
  than waiting at the q prompt for a terminal (#891) - or, for a script that
  must end by its own `exit` (a timer replay racing EOF, #1338), a pipe that
  never reaches EOF;
* the process leads its own process group, and a timeout, an interrupt or any
  other way out of the wait stops the whole group - q and anything it started;
* QCMD names the interpreter the script runs on, so a script that starts a q
  of its own starts the same one, and QHOME defaults as the README says;
* the output is captured and shown when the test fails.

A q error must not pass for exiting 0 (#1808). q exits 1 when a script it was
given errors with stdin at EOF, but an error in a timer, a callback or a script
fed more input prints its `'error` and carries on - so `failure` also fails a
run whose output has q's error display in it.
"""

from __future__ import annotations

import os
import re
import signal
import subprocess
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

#: q's display of an uncaught error: `'` then the error, KDB-X putting a
#: timestamp first (`'2026.10.30T13:56:52.808 type`), PeachQ not (`'type`).
#: An error a script traps and prints itself does not start with `'`.
Q_ERROR = re.compile(r"^'(?:\d{4}\.\d\d\.\d\dT[\d:.]+ )?\S")

#: How long a process group has to stop on SIGTERM before SIGKILL.
GRACE_SECONDS = 5


@dataclass(frozen=True)
class QRun:
    argv: tuple[str, ...]
    returncode: int | None  #: None when it was stopped at the timeout
    output: str  #: stdout and stderr, interleaved as q wrote them
    timeout: float | None
    #: Whether the output is q's own, so that q's error display in it fails
    #: the run: not for a driver that reports q runs it made itself.
    q_errors: bool = True

    def errors(self) -> list[str]:
        """The lines of the output that are q's display of an uncaught error."""
        return [line for line in self.output.splitlines() if Q_ERROR.match(line)]

    def failure(self) -> str | None:
        """Why this run is not a pass, or None."""
        if self.returncode is None:
            return f"still running after {self.timeout:g}s - stopped"
        if self.returncode != 0:
            return f"exit {self.returncode}"
        errors = self.errors() if self.q_errors else []
        if errors:
            return f"exit 0, but q reported an error: {errors[0]}"
        return None


def q_env(q: Path, extra: Mapping[str, str] | None = None) -> dict[str, str]:
    """This process's environment, with QCMD naming `q` and QHOME defaulted."""
    env = {**os.environ, "QCMD": str(q), **(extra or {})}
    env.setdefault("QHOME", str(Path.home() / ".kx"))
    return env


def _descendants(pid: int) -> list[int]:
    """Every process below `pid`, by parent: found before q is stopped, as they
    are re-parented once it is gone."""
    out = subprocess.run(["ps", "-A", "-o", "pid=,ppid="], capture_output=True, text=True)
    children: dict[int, list[int]] = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 2 and all(p.isdigit() for p in parts):
            children.setdefault(int(parts[1]), []).append(int(parts[0]))
    found, todo = [], [pid]
    while todo:
        for child in children.get(todo.pop(), []):
            found.append(child)
            todo.append(child)
    return found


def _stop(proc: subprocess.Popen[str]) -> None:
    """Stop `proc`'s whole process group and every process below it: SIGTERM,
    then SIGKILL. PeachQ v0.94 starts what `system` runs in a group of its own
    (v0.92 and KDB-X leave it in q's), which the group's signal does not reach (#3531)."""
    below = _descendants(proc.pid)
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(proc.pid, sig)
        except ProcessLookupError:
            pass
        for pid in below:
            try:
                os.kill(pid, sig)
            except ProcessLookupError, PermissionError:
                pass
        try:
            proc.wait(timeout=GRACE_SECONDS)
            return
        except subprocess.TimeoutExpired:
            continue


def run_q(
    q: Path,
    script: Path | str,
    *args: str,
    cwd: Path,
    env: Mapping[str, str],
    timeout: float,
    stdin_open: bool = False,
) -> QRun:
    """Run `q script args` from `cwd` and wait, at most `timeout` seconds."""
    argv = (str(q), str(script), *args)
    return run_process(argv, cwd=cwd, env=env, timeout=timeout, stdin_open=stdin_open)


def run_process(
    argv: Sequence[str],
    *,
    cwd: Path,
    env: Mapping[str, str],
    timeout: float,
    stdin_open: bool = False,
    q_errors: bool = True,
) -> QRun:
    """Run `argv` from `cwd` as `run_q` runs q: its own process group, stopped
    whole at `timeout` or on any way out. `q_errors=False` for a driver whose
    output quotes q runs it judged itself (scripts/peachq/full_suite.py)."""
    read_fd = write_fd = -1
    if stdin_open:
        read_fd, write_fd = os.pipe()
    proc = subprocess.Popen(
        argv,
        cwd=cwd,
        env=dict(env),
        stdin=read_fd if stdin_open else subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
        start_new_session=True,
    )
    try:
        try:
            output, _ = proc.communicate(timeout=timeout)
            code: int | None = proc.returncode
        except subprocess.TimeoutExpired:
            _stop(proc)
            code = None
            try:
                output, _ = proc.communicate(timeout=GRACE_SECONDS)
            except subprocess.TimeoutExpired:
                # Something that left q's process group holds the output open:
                # give up on it rather than wait as long as that process lives.
                if proc.stdout:
                    proc.stdout.close()
                output = "(output not collected: a process q started holds it open)\n"
    finally:
        # An interrupt, or any other way out, leaves no process behind.
        if proc.poll() is None:
            _stop(proc)
        if stdin_open:
            os.close(read_fd)
            os.close(write_fd)
    return QRun(tuple(argv), code, output or "", timeout, q_errors)


def assert_passed(run: QRun, what: str) -> None:
    """Fail the calling test, with the run's output, unless `run` passed."""
    why = run.failure()
    if why is not None:
        raise AssertionError(f"{what}: {why}\n$ {' '.join(run.argv)}\n{run.output}")
