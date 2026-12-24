"""Running a child uqs for a wrapper (`uqs preset run`, `uqs cron run`) so the wrapper is
transparent to signals (#3501).

`subprocess.run` answers a Ctrl-C by waiting a quarter of a second and then killing the
child, so a command that cleans up on Ctrl-C (an attached backfill's --stop-on-exit, a
receiver) was cut off, and a SIGTERM to the wrapper left the child running on, acting for
no one. Here the terminal's Ctrl-C reaches the child by itself (the same process group), so
the wrapper only waits on; a SIGTERM to the wrapper is passed on to the child, which is
waited for, and its exit code returned either way.
"""

from __future__ import annotations

import signal
import subprocess
import threading
from typing import Any


def run(argv: list[str], **kwargs: Any) -> subprocess.CompletedProcess[None]:
    """`argv` as a child, waited for however the wrapper is interrupted; its exit code."""
    proc: subprocess.Popen[Any] | None = None
    previous = None
    pending: list[int] = []

    def forward(signum: int, _frame: Any) -> None:
        if proc is None:
            pending.append(signum)
            return
        try:
            proc.send_signal(signum)
        except OSError:  # it has gone already
            pass

    main = threading.current_thread() is threading.main_thread()
    if main:  # a handler is reset to its default by the child's exec, so it is not inherited
        previous = signal.signal(signal.SIGTERM, forward)
    try:
        started = proc = subprocess.Popen(argv, **kwargs)
        for signum in pending:
            forward(signum, None)
        while True:
            try:
                code = started.wait()
                break
            except KeyboardInterrupt:
                continue  # the terminal's Ctrl-C reached the child as well: let it finish
    finally:
        if main and previous is not None:
            signal.signal(signal.SIGTERM, previous)
    if code < 0:  # killed by a signal: the shell's 128+N, not sys.exit's -N & 0xFF
        code = 128 - code
    return subprocess.CompletedProcess(argv, code)
