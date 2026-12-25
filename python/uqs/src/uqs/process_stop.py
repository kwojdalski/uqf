"""Stopping a process: SIGTERM, wait until it is confirmed gone, then SIGKILL
only where the caller allows it - one policy for every stop path (#2689).

A busy q under KDB-X ignores SIGTERM, a Kafka consumer takes a poll interval
to leave its group, and a process that exits slowly is still running a moment
after the signal. Each stop path used to decide for itself what a SIGTERM
meant: `uqs stop` fired torq.sh's `kill -15` at the port holder and returned,
`uqs connector stop` forgot the connector before it had exited (#2688), `uqs
job receiver stop` released ownership at once, and `uqs job attachment
remove` checked the port the instant after the signal. Every one of them now
calls `stop_pids`, and reports what it returns: a pid is stopped only once it
is gone, and one still running after the grace is said to be - never
forgotten, released or reported stopped.

`kill` is the caller's to give: SIGKILL runs no clean shutdown, no `.z.exit`,
no `finally`, and a tickerplant killed mid-write may leave its log's last
message torn. So it is only sent where the operator asked for it (`--kill`),
and only to what outlived the SIGTERM - and still the process that was
SIGTERMed: one whose start time changed in the grace exited and gave its pid
to another, which is not signalled (#2983). On Linux that start time is the
kernel's own (clock ticks since boot, /proc/<pid>/stat), never ps's lstart:
Linux's ps recomputes lstart from the wall clock on every call, so one
process's lstart can move a second between the two reads - and a survivor
that ignored the SIGTERM was then taken for a newcomer, never SIGKILLed, and
reported gone while it ran (#3254, the same drift as #1167).

0 and a negative pid are refused before anything is signalled: `kill` reads
them as process groups - this one's for 0, every process the user owns for
-1 - so a corrupt record naming one would have stopped far more than its run
(#2983).

A leaf: it imports nothing from `uqs` but the leaf liveness, so any layer can
use it.
"""

from __future__ import annotations

import os
import signal
import time
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from pathlib import Path

from uqs.liveness import process_started, process_state

#: How long a SIGTERMed process has to exit before it is reported still
#: running, or - with `kill` - sent SIGKILL.
DEFAULT_GRACE_SECONDS = 15.0

#: How long a SIGKILLed process has to be gone. The kernel ends it at once;
#: this only waits for it to be reaped.
KILL_WAIT_SECONDS = 5.0

#: How often the wait looks again.
_POLL_SECONDS = 0.05

#: Where Linux keeps each process's start time as the kernel stored it.
_PROC = Path("/proc")


@dataclass(frozen=True)
class Stopped:
    """One pid a stop was asked to end, and what became of it."""

    pid: int
    #: confirmed gone - by SIGTERM, by SIGKILL, or already before either
    gone: bool
    #: SIGKILL was sent: it outlived SIGTERM and the grace
    killed: bool = False

    @property
    def verdict(self) -> str:
        """ "stopped", "killed", or "still running"."""
        if not self.gone:
            return "still running"
        return "killed" if self.killed else "stopped"


def pid_running(pid: int) -> bool:
    """Whether `pid` still runs on this machine.

    A zombie does not: it has exited and only waits for its parent to read its
    status, yet signal 0 still finds it - so it is reaped here when it is this
    process's own child, and read from its state otherwise. A pid owned by
    another user (PermissionError) is running."""
    if pid <= 0:
        return False  # 0 and -N name process groups to kill and waitpid
    try:
        if os.waitpid(pid, os.WNOHANG)[0]:
            return False
    except ChildProcessError:
        pass  # not this process's child: nothing to reap
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return not process_state(pid).startswith("Z")


def process_start_mark(pid: int) -> object:
    """What tells the process now numbered `pid` from a later one given its
    number: on Linux its start in clock ticks since boot (field 22 of
    /proc/<pid>/stat), which never moves; elsewhere ps's lstart
    (`process_started`), which macOS reads from a stored timestamp. None when
    neither can be read. Linux's lstart is not used: ps adds the ticks to a
    boot time it derives from the wall clock on each call, so it can move
    between two reads of one process (#1167, #3254)."""
    try:
        stat = (_PROC / str(pid) / "stat").read_text(errors="replace")
    except OSError:
        return process_started(pid)
    # Field 2, the command name, is parenthesised and may hold spaces or ")":
    # the fixed fields start after the LAST ")", at field 3.
    fields = stat[stat.rfind(")") + 1 :].split()
    return f"boot+{fields[19]}" if len(fields) > 19 else process_started(pid)


def send_session(pid: int, sig: int) -> None:
    """`stop_pids`'s `send` for a process started in its own session: a SIGKILL goes to the
    process GROUP `pid` leads, so to every process in it - `stop_pids` alone signals only the
    pids given. A launcher (`uv run`) passes SIGTERM on to its child but cannot pass on
    SIGKILL, so the child outlived it and a next start ran a second one beside it. A pid
    that leads no process group is signalled alone."""
    if sig == signal.SIGKILL and os.getpgid(pid) == pid:
        os.killpg(pid, sig)
    else:
        os.kill(pid, sig)


def stop_pids(
    pids: Iterable[int],
    *,
    kill: bool = False,
    grace: float = DEFAULT_GRACE_SECONDS,
    kill_wait: float = KILL_WAIT_SECONDS,
    running: Callable[[int], bool] = pid_running,
    send: Callable[[int, int], None] = os.kill,
    clock: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
    started: Callable[[int], object] = process_start_mark,
) -> list[Stopped]:
    """SIGTERM every pid, wait up to `grace` seconds for each to be gone, then
    - only with `kill` - SIGKILL the ones still running and wait `kill_wait`
    for those. Returns one Stopped per pid, in order: whether it is gone, and
    whether it took a SIGKILL. Signals only the pids given.

    Raises ValueError, signalling nothing, if a pid is 0 or negative. With
    `kill`, each pid's `started` time is read before the SIGTERM, and a
    survivor whose time has since changed is a newcomer on a recycled pid: the
    one SIGTERMed is gone, and the newcomer is not SIGKILLed. A time that
    cannot be read either side changes nothing. A pid the signal is not
    permitted to reach is reported still running, not raised."""
    targets = list(dict.fromkeys(pids))
    if refused := [pid for pid in targets if pid <= 0]:
        raise ValueError(
            f"refusing to signal pid {refused[0]}: 0 and negative pids name process "
            "groups, not one process"
        )
    born = {pid: started(pid) for pid in targets} if kill else {}
    # A pid another user owns cannot be signalled: it is reported still
    # running, and the rest are stopped as asked (#3204).
    denied = {pid for pid in targets if not _signal(send, pid, signal.SIGTERM)}
    asked = [pid for pid in targets if pid not in denied]
    _wait(asked, grace, running, clock, sleep)
    survivors = [pid for pid in asked if running(pid)]
    recycled = {pid for pid in survivors if kill and _recycled(born[pid], started(pid))}
    survivors = [pid for pid in survivors if pid not in recycled]
    if kill and survivors:
        for pid in survivors:
            _signal(send, pid, signal.SIGKILL)
        _wait(survivors, kill_wait, running, clock, sleep)
    return [
        Stopped(
            pid,
            gone=pid not in denied and (pid in recycled or not running(pid)),
            killed=kill and pid in survivors,
        )
        for pid in targets
    ]


def _recycled(before: object, now: object) -> bool:
    """Whether a pid's start time, read before the SIGTERM and again now, shows
    another process holding it: both read, and different."""
    return before is not None and now is not None and before != now


def _signal(send: Callable[[int, int], None], pid: int, sig: int) -> bool:
    """Send `sig` to `pid`; False when the pid is not this user's to signal."""
    try:
        send(pid, sig)
    except ProcessLookupError:
        pass  # exited before the signal - which is the goal
    except PermissionError:
        return False
    return True


def _wait(
    pids: list[int],
    timeout: float,
    running: Callable[[int], bool],
    clock: Callable[[], float],
    sleep: Callable[[float], None],
) -> None:
    end = clock() + timeout
    while any(running(pid) for pid in pids) and clock() < end:
        sleep(_POLL_SECONDS)
