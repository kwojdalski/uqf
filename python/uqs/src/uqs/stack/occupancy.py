"""Whether another stack already holds the ports a start needs (#762).

Two runtimes - or one runtime started twice on different `--base-port`s - can be
on one machine at once. When their port spans overlap, a start used to fail
process by process with bind errors that named no cause. This finds the
other stack first and refuses by name.

Every TorQ process's start line carries `-stackid <KDBBASEPORT>`,
`-procname` and `-procfile <data dir>/process.csv` (lib/torq/torq.sh's
startline). The procfile says which stack the process belongs to - each
runtime has its own data directory - and its own row says which port it
listens on. So this reads `ps` and the other stack's process.csv, and
needs no connection to anything.

A port can be held by something that is no TorQ process at all - a q started
by hand in the checkout root, which answers like an empty stack (#2180). So a
start also asks lsof who LISTENS on each port it needs, and refuses any
listener that is not one of this stack's own processes.
"""

from __future__ import annotations

import csv
from dataclasses import dataclass
from pathlib import Path

from uqs import portexpr
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.runtimes import DEFAULT_RUNTIME, RUNTIMES
from uqs.stack import alive
from uqs.stack.placeholders import PortOutOfRange

log = get_logger()


@dataclass(frozen=True)
class Holder:
    """A process of another stack, listening on a port this one needs."""

    procname: str
    pid: int
    port: int
    stackid: int
    data_dir: Path


def _switch(words: list[str], name: str) -> str | None:
    try:
        return words[words.index(f"-{name}") + 1]
    except ValueError, IndexError:
        return None


def _port_in(procfile: Path, procname: str, stackid: int) -> int | None:
    """`procname`'s port from its own stack's process.csv, resolved."""
    try:
        with procfile.open(newline="", errors="replace") as handle:  # another stack's file
            rows = {row.get("procname"): row for row in csv.DictReader(handle)}
    except OSError:
        return None
    raw = (rows.get(procname) or {}).get("port", "")
    return portexpr.resolve(raw, {"KDBBASEPORT": str(stackid)})


def _needed(row: dict[str, str], procs: str) -> bool:
    """Whether a start of `procs` launches `row`'s process. `all` (or nothing
    named, which torq.sh reads as `all`) launches the startwithall=1 rows
    only, as attach_state._started_by expands it: an optional process's port
    is not one `start all` needs, so whoever holds it is no reason to refuse
    (#3172). A name given outright is launched whatever its startwithall.
    Only `1` is startwithall=1, as torq.sh's own `"1" == "$f"` reads it: an
    empty or any other value is not started by `all` (STACKB-12)."""
    words = set(procs.split())
    if row["procname"] in words:
        return True
    return (not words or "all" in words) and str(row.get("startwithall", "")).strip() == "1"


def holders(
    paths: UqsPaths, base_port: int | None, procs: str = "all", timeout: float | None = 10
) -> list[Holder]:
    """Processes of any OTHER stack on a port that `procs` of this one would
    use on this host (`all`: every startwithall=1 process this runtime declares)."""
    base = paths.runtime_declaration.resolve_base_port(base_port)
    # Only rows that start on this host, as squatters filters them: a port
    # this stack uses only on another host is not one a start here binds.
    here = alive.torq_hostnames()
    ours = {
        int(row["port"]): row["procname"]
        for row in alive._process_rows(paths, base)
        if str(row.get("port", "")).isdigit()
        and _needed(row, procs)
        and alive.starts_here(row.get("host", "localhost"), here)
    }
    found = []
    # Both sides resolved, as alive.stoppable compares them: the same data
    # directory reached through a symlink is still this stack's (STACK3-11).
    own_dir = paths.torqdata.resolve()
    for pid, command in alive._command_lines(timeout):
        words = alive.words_of(command)
        stackid, procname, procfile = (
            _switch(words, n) for n in ("stackid", "procname", "procfile")
        )
        if not (stackid and stackid.isdigit() and procname and procfile):
            continue
        data_dir = Path(procfile).parent
        if data_dir.resolve() == own_dir and int(stackid) == base:
            continue  # this stack's own process
        port = _port_in(Path(procfile), procname, int(stackid))
        if port in ours:
            found.append(Holder(procname, pid, port, int(stackid), data_dir))
    return found


@dataclass(frozen=True)
class Squatter:
    """A process that is not this stack's, listening on a port it needs."""

    procname: str  #: this stack's process the port belongs to
    port: int
    pid: int
    command: str


def squatters(
    paths: UqsPaths, base_port: int | None, procs: str = "all", timeout: float | None = 10
) -> list[Squatter]:
    """Listeners on a port `procs` of this stack would use that are not this
    stack's own processes - another stack's, or anything else's (#2180)."""
    base = paths.runtime_declaration.resolve_base_port(base_port)
    here = alive.torq_hostnames()
    wanted = {
        int(row["port"]): row["procname"]
        for row in alive._process_rows(paths, base)
        if str(row.get("port", "")).isdigit()
        and _needed(row, procs)
        and alive.starts_here(row.get("host", "localhost"), here)
    }
    held = alive.listeners(wanted, timeout)
    if not held:
        return []
    ours = {pid for pids in alive.instances(paths, base, timeout).values() for pid in pids}
    commands = dict(alive._command_lines(timeout))
    return [
        Squatter(wanted[port], port, pid, commands.get(pid, "?"))
        for port, pids in sorted(held.items())
        for pid in pids
        if pid not in ours
    ]


def describe(paths: UqsPaths, holder: Holder) -> tuple[str, str]:
    """(what the other stack is, how to stop it).

    A runtime of this checkout or release keeps its data beside this one's,
    under the same data root - `UQS_DATA_ROOT` when it is set, as in every
    deployed release, else output/ (#2396)."""
    for runtime in RUNTIMES.values():
        if holder.data_dir == paths.torqdata.parent / runtime.data_dir:
            flag = "" if runtime.name == DEFAULT_RUNTIME else f" --runtime {runtime.name}"
            port = "" if holder.stackid == runtime.base_port else f" --base-port {holder.stackid}"
            return (
                f"the {runtime.name} runtime's stack (base port {holder.stackid})",
                f"Stop it with `uqs{flag} stop{port}`",
            )
    # Another checkout's or release's stack. Its data directory is all that is
    # known of it: under UQS_DATA_ROOT it says nothing of the checkout, so none
    # is guessed from it (STACKB-20) - the process file and pid are named instead.
    return (
        f"a stack whose data is in {holder.data_dir} (base port {holder.stackid})",
        f"Stop it from the checkout or release it was started from (its {holder.procname}, "
        f"pid {holder.pid}, runs from {holder.data_dir / 'process.csv'})",
    )


def refuse_if_taken(paths: UqsPaths, base_port: int | None, procs: str = "all") -> None:
    """Raise, naming the holder, when another stack - or any process that is
    not this stack's (#2180) - holds a port this start needs.

    Advisory when it cannot look: a `ps` that fails or hangs is logged and
    the start goes ahead, which is how starts behaved before this check. A base
    port that puts a process's port out of range is no failed look: the start
    could not bind, so it is refused (#2609, #3508).
    """
    try:
        taken = holders(paths, base_port, procs)
        foreign = [] if taken else squatters(paths, base_port, procs)
    except PortOutOfRange:
        raise
    except UqsError as exc:
        log.warning("could not check for another stack on these ports: {}", exc)
        return
    if taken:
        what, stop = describe(paths, taken[0])
        shown = ", ".join(f"{h.procname} :{h.port} (pid {h.pid})" for h in taken[:5])
        more = f" and {len(taken) - 5} more" if len(taken) > 5 else ""
        raise UqsError(
            f"{what} is already using ports this start needs: {shown}{more}. "
            f"{stop}, or start this one elsewhere with --base-port."
        )
    if foreign:
        shown = "; ".join(
            f"port {s.port} ({s.procname}) is held by pid {s.pid}: {s.command[:120]}"
            for s in foreign[:5]
        )
        more = f" and {len(foreign) - 5} more" if len(foreign) > 5 else ""
        raise UqsError(
            f"ports this start needs are held by processes that are not this stack's: "
            f"{shown}{more}. Stop them, or start this stack elsewhere with --base-port."
        )
