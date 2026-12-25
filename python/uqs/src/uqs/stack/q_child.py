"""A q that does one uqs command's work, and ends with it.

`uqs data replay --into-tickerplant` and `uqs data compress --offline` read their q's lines
until it exits. A signal to uqs alone (`kill`, a supervisor) ended uqs and not the q, which went
on publishing history, or rewriting columns, with nobody reading; one to the whole group (a
terminal's Ctrl-C, or its closing) ended the q wherever it was. So the q starts with the signals
that end a command blocked (BLOCKED), uqs takes them (replay_hold.signals_taken), and the first
one asks the q to stop at its next safe point, through the file STOP_VAR names, which both
scripts look for where they look for --stop-file. uqs then waits for it, and reads its closing
document as for any stop. A later signal ends the q at once: a batch may then have been sent, or
a column be left for the next run to recover.

The q stays in uqs's own process group: what cannot be taken, or is not a request to end, still
reaches both at once - a Ctrl-Z and the `fg` after it, a SIGSTOP or a SIGKILL of the group.

A SIGKILL of the uqs pid alone cannot be passed on, and nothing but another SIGKILL ends a q
that has the rest blocked. So the q is told uqs's pid (`<STOP_VAR's file>.parent`) and stops at
its next safe point once that is no longer its parent (scripts/hdb/stop_signal.q).
"""

from __future__ import annotations

import contextlib
import os
import signal
import subprocess
import tempfile
import time
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path

from uqs.stack.replay_hold import signals_taken

#: The environment variable naming the file whose existence asks the q to stop.
STOP_VAR = "UQF_STOP_FILE"
#: Seconds in which another signal is the same request: `timeout` signals a command and
#: then its group, and a supervisor sends SIGTERM and SIGHUP together.
FORCE_AFTER_S = 2.0
#: Taken by uqs, and blocked in the q: a blocked signal stays so across exec.
BLOCKED = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT)
#: What a command ended by a signal exits with.
EXIT_INTERRUPTED = 130


@dataclass(frozen=True)
class Ended:
    """How the q ended: its exit code, all it said, and whether uqs was signalled."""

    code: int
    stdout: str
    stderr: str
    signalled: bool


def run(
    cmd: list[str],
    *,
    cwd: Path,
    env: Mapping[str, str],
    on_line: Callable[[str], None],
    stoppable: bool,
) -> Ended:
    """Run `cmd`, giving each line it prints to `on_line`, until it has exited - never
    returning or raising while it runs. `stoppable`: it looks for STOP_VAR's file; a q that
    does not (a plan, which only reads) is ended at once. An `on_line` that raises stops the
    q the same way, and is raised once it has gone."""
    out: list[str] = []
    child: subprocess.Popen[str] | None = None
    asked = 0.0
    signals = 0
    failed: Exception | None = None
    with (
        tempfile.TemporaryDirectory(prefix="uqs-stop-") as tmp,
        tempfile.TemporaryFile("w+") as err,
    ):
        stop = Path(tmp) / "stop"
        Path(f"{stop}.parent").write_text(f"{os.getpid()}\n")

        def end(*, again: bool = False) -> None:
            nonlocal asked
            if stoppable and not again:
                asked = time.monotonic()
                stop.touch()
            elif child is not None:
                child.kill()

        def signalled(signum: int, frame: object) -> None:
            nonlocal signals
            signals += 1
            if not asked:
                end()  # before anything is said: the terminal may be what has gone
                if stoppable:  # not logged: the signal may have landed inside the logger
                    with contextlib.suppress(OSError):
                        os.write(2, b"stopping at the next safe point; signal again to end it\n")
            elif time.monotonic() - asked > FORCE_AFTER_S:
                end(again=True)

        with signals_taken(signalled, BLOCKED):
            before = signal.pthread_sigmask(signal.SIG_BLOCK, BLOCKED)
            try:  # one that lands meanwhile is delivered once the mask is back, to `signalled`
                child = subprocess.Popen(  # noqa: S603 - argv, never a shell
                    cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=err,
                    text=True, errors="replace", cwd=cwd, env={**env, STOP_VAR: str(stop)},
                )  # fmt: skip
            finally:
                signal.pthread_sigmask(signal.SIG_SETMASK, before)
            assert child.stdout is not None
            for line in child.stdout:
                out.append(line)
                if failed is None:
                    try:
                        on_line(line)
                    except Exception as exc:  # noqa: BLE001 - raised below, once the q has gone
                        failed = exc
                        end()
            code = child.wait()
        err.seek(0)
        ended = Ended(code, "".join(out), err.read(), signals > 0)
    if failed is not None:
        raise failed
    return ended
