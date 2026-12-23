"""`uqs stop`: a stack's processes, found by command line and stopped by the
one stop policy (uqs/process_stop.py, #2689).

torq.sh's stop is `kill -15` to whatever LISTENS on each process's configured
port, and returns. That missed a process stuck before it opened its port
(nothing listening, so `kill -15` with no pid at all), a duplicate started by
hand (only the port holder was signalled), and one that ignores SIGTERM - a
busy q under KDB-X does - which it then reported as stopped; `restart` started
the next one beside it. So the processes are found the way `uqs status` finds
them - by command line, `-stackid <base port> -proctype <type> -procname
<name>` (stack/alive.py), started from this tree's own process.csv or, for
an attachment's publisher, from the site process file its native
registration wrote (#2757) - and EVERY matching pid gets SIGTERM, a grace to
exit, and SIGKILL only with `kill`. Another stack's processes carry another
-stackid, another checkout's on the same base port another -procfile, and a
stray q carries neither: nothing else is touched. An attachment's publisher
that matches by name but not by process file is still up as `uqs status` and
detach see it, so the stop does not call it "not currently running": it names
it, the command that does stop it, and fails. Another checkout's or test
stack's process on a shared base port is left alone without a word.

`all` is every startwithall=1 row AND every other process of this stack that
is running - one started by name after the stack (`uqs start
crypto_book_1s1`) included (#3033). torq.sh's `all` was the startwithall=1
rows alone, so a stop of the stack left those listening on their ports and
holding licence connections, and `uqs clean` then refused because the stack
was still up. A restart's stop keeps torq.sh's meaning (`running=False`):
it starts only the startwithall=1 rows again, so stopping the others there
would take them down and leave them down. A stop needs no bootstrap - it
writes nothing - but it holds the stack's lifecycle lock, as torq.sh's did,
so it cannot interleave with a start.
"""

from __future__ import annotations

import subprocess
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass

from uqs.paths import UqsError, UqsPaths
from uqs.process_stop import DEFAULT_GRACE_SECONDS, Stopped, stop_pids
from uqs.stack import alive, generated
from uqs.stack import procs as stack_procs


@dataclass(frozen=True)
class ProcessStopped:
    """One pid of a named process, and what the stop did to it."""

    name: str
    result: Stopped

    def line(self) -> str:
        return f"{self.name}: {self.result.verdict} pid {self.result.pid}"


def _wanted(
    paths: UqsPaths, procs: str, found: dict[str, list[int]], running: bool = True
) -> list[str]:
    """The names `procs` selects: `all` is every startwithall=1 row this
    machine runs and, with `running`, every other one of this stack's
    processes that is up; anything else the names themselves - each a local
    process."""
    if procs.strip() == "all":
        starting = {
            r["procname"]
            for r in stack_procs.effective_process_rows(paths)
            if r.get("startwithall") == "1"
        }
        return [name for name in found if name in starting or (running and found[name])]
    wanted = list(dict.fromkeys(procs.split()))
    unknown = [n for n in wanted if n not in found]
    if unknown:
        raise UqsError(f"not a local process of this stack: {', '.join(unknown)}")
    return wanted


def _elsewhere_line(name: str, other: alive.Elsewhere) -> str:
    """Why an attachment's publisher `uqs stop` matched by name is left running,
    and what stops it."""
    if other.procfile is None:
        return (
            f"{name}: left running pid {other.pid} - its start line names no -procfile, so "
            "uqs did not start it; stop it by its pid"
        )
    return (
        f"{name}: left running pid {other.pid} - started from {other.procfile}, which is neither "
        "this tree's process.csv nor a process file an attachment registered it in; stop it "
        f"with the torq.sh that reads that file: `torq.sh stop {name} -csv {other.procfile}`"
    )


def stop_stack(
    paths: UqsPaths,
    procs: str = "all",
    base_port: int | None = None,
    *,
    kill: bool = False,
    grace: float = DEFAULT_GRACE_SECONDS,
    lock_wait: float | None = None,
    timeout: float | None = None,
    running: bool = True,
) -> tuple[list[str], list[ProcessStopped], list[str]]:
    """Stop every running instance of `procs` this stack may stop: the names
    that were not running, what became of each pid that was, and a line for
    each attachment publisher it may not stop (alive.stoppable). `running`
    is _wanted's: False keeps `all` to the startwithall=1 rows."""
    stack_procs.assert_known_procnames(paths, procs)  # below every front end (#887)
    with generated.lifecycle_lock(paths, wait=lock_wait):
        found, others = alive.stoppable(paths, base_port, timeout)
        wanted = _wanted(paths, procs, found, running)
        targets = [(name, pid) for name in wanted for pid in found[name]]
        results = stop_pids([pid for _, pid in targets], kill=kill, grace=grace)
    by_pid = {r.pid: r for r in results}
    idle = [name for name in wanted if not found[name] and not others[name]]
    left = [_elsewhere_line(name, other) for name in wanted for other in others[name]]
    return idle, [ProcessStopped(name, by_pid[pid]) for name, pid in targets], left


def would_stop(
    paths: UqsPaths,
    procs: str = "all",
    base_port: int | None = None,
    timeout: float | None = None,
    running: bool = True,
) -> list[str]:
    """The names stop_stack would signal, signalling nothing: `uqs stop
    --dry-run`'s list, and `restart --dry-run`'s with `running` False. It reads
    the process table, so a process started by name since the stack is in it,
    as the stop itself will find it - and one that is not running is not in it:
    the stop would only say it was not running."""
    stack_procs.assert_known_procnames(paths, procs)
    found, _ = alive.stoppable(paths, base_port, timeout)
    return [name for name in _wanted(paths, procs, found, running) if found[name]]


def stop(
    paths: UqsPaths,
    procs: str = "all",
    base_port: int | None = None,
    *,
    kill: bool = False,
    grace: float = DEFAULT_GRACE_SECONDS,
    capture: bool = False,
    lock_wait: float | None = None,
    timeout: float | None = None,
    running: bool = True,
) -> subprocess.CompletedProcess[str]:
    """stop_stack, reported as the torq.sh run it replaces was: a line per
    process, exit 0 when every pid is gone and 1 when any survives - one it
    may not stop included (an attachment's publisher only). Printed
    unless `capture`, which returns the lines as stdout. `timeout` bounds the
    process listing, as it bounds `uqs status`'s. `running` is stop_stack's."""
    idle, stopped, left = stop_stack(
        paths,
        procs,
        base_port,
        kill=kill,
        grace=grace,
        lock_wait=lock_wait,
        timeout=timeout,
        running=running,
    )
    now = time.strftime("%H:%M:%S")
    lines = [f"{now} | {name} is not currently running" for name in idle]
    lines += [f"{now} | {s.line()}" for s in stopped]
    lines += [f"{now} | {line}" for line in left]
    survivors = [s for s in stopped if not s.result.gone]
    if survivors:
        names = " ".join(dict.fromkeys(s.name for s in survivors))
        names += f" --base-port {base_port}" if base_port is not None else ""
        after = (
            "SIGTERM and SIGKILL" if kill else f"SIGTERM - `uqs stop {names} --kill` SIGKILLs them"
        )
        lines.append(f"{len(survivors)} still running {grace:g}s after {after}")
    text = "".join(f"{line}\n" for line in lines)
    if not capture:
        sys.stdout.write(text)
        sys.stdout.flush()
    code = 1 if survivors or left else 0
    return subprocess.CompletedProcess(["stop", procs], code, text if capture else None, "")


def budgeted(
    before: Callable[[], subprocess.CompletedProcess[str]],
    timeout: float | None,
    args: list[str],
) -> tuple[subprocess.CompletedProcess[str], float | None]:
    """`before()` - a restart's stop - and what is left of `timeout` after it.

    ONE budget for the stop and the launcher together: the stop's time is not
    given to the launcher again, so a restart cannot run past the deadline its
    caller set - the frontend's, just inside the browser's own wait (#3185).
    Refused when the stop took all of it: the processes are down, and the
    caller is told so rather than given a launch with no time left.
    """
    started = time.monotonic()
    first = before()
    if first.returncode or timeout is None:
        return first, timeout
    left = timeout - (time.monotonic() - started)
    if left <= 0:
        raise UqsError(
            f"torq.sh {' '.join(args)} was not run: the stop before it took the whole "
            f"{timeout:g}s - the processes are stopped, start them again"
        )
    return first, left
