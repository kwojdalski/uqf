"""Did what a start launched stay up? (#2180)

torq.sh's `start` returns once each process is FORKED, not once it is up, so
a process that dies while loading - a missing load-plan entry, a port another
process already holds ("failed to set port") - left `uqs start` exiting 0.
The only sign was an ERROR line in a log nobody had opened yet.

So after the launcher returns, the start waits a short grace period and asks
the same two questions `uqs status` asks (stack/alive.py): is there a process
whose command line is this stack's `-stackid -proctype -procname`, and does
the process listening on its port belong to it. Polled, so a process that has
already died ends the wait early; a healthy start waits the grace period and
no longer.

Not a failure: a one-shot that exits once started (infra.ONE_SHOT, as
`uqs deploy check` skips it), and a process configured on another host,
which no local check can see.
"""

from __future__ import annotations

import time
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from pathlib import Path

from uqs.logger import get_logger
from uqs.model import infra
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive
from uqs.stack.follow import tail_lines

log = get_logger()

#: Seconds a start waits before it calls what it launched up (`--grace`).
DEFAULT_GRACE = 3.0
#: How often the wait looks for a process that has already died.
POLL_S = 0.5
#: How much of a failed process's log the refusal shows.
TAIL_LINES = 10
#: The line TorQ's tickerplant floods its log with, and how far back to read for what is under
#: it: q's stack ends the flood at 660 lines.
FLOOD = "|stpexit|Bad exit!"
FLOOD_LINES = 2000
#: How far a log's mtime may read before `since` and still be this start's.
#: A file's timestamp comes from the kernel's coarse clock (a jiffy behind
#: `time.time()` on Linux ext4, a whole second on a 1s-granular filesystem),
#: so a log written just after the launch began can stamp earlier than it
#: (#3304). A stale log from a previous run is older than this by far.
MTIME_SLACK_S = 1.0


@dataclass(frozen=True)
class Failure:
    """One started process that is not up, and why."""

    procname: str
    why: str
    log: Path | None = None
    tail: tuple[str, ...] = ()


def snapshot(paths: UqsPaths, base_port: int | None) -> dict[str, list[int]]:
    """Every local process's pids before the launch, so a restart can tell a
    new process from the one it meant to replace. Empty when `ps` fails."""
    try:
        return alive.instances(paths, base_port, timeout=10)
    except UqsError as exc:
        log.warning("could not list processes before the start: {}", exc)
        return {}


def _ports(paths: UqsPaths, base_port: int | None) -> dict[str, int]:
    base = paths.runtime_declaration.resolve_base_port(base_port)
    return {
        row["procname"]: int(row["port"])
        for row in alive._process_rows(paths, base)
        if str(row.get("port", "")).isdigit()
    }


def _other_release(paths: UqsPaths, pids: Iterable[int]) -> dict[int, str]:
    """pid -> the release its command line runs files of, for each of `pids` that runs another
    release of this tree's server (releases/<id>, deploy/): they share one process file, so
    `alive.stoppable` calls them ours. Empty for a tree that is not a release."""
    mine = paths.repo_root.resolve()
    releases = mine.parent
    if releases.name != "releases" or not (wanted := set(pids)):
        return {}
    found: dict[int, str] = {}
    for pid, args in alive._command_lines(10):
        if pid not in wanted:
            continue
        for word in alive.words_of(args):
            path = Path(word)
            if path.is_absolute() and path.resolve().is_relative_to(releases):
                release = path.resolve().relative_to(releases).parts[0]
                here = releases / release
                if release != mine.name and not (here.exists() and here.samefile(mine)):
                    found[pid] = release
    return found


def _why(
    pids: list[int], before: list[int], holders: list[int], port: int | None, restarted: bool
) -> str:
    """'' when the process is up and is the one launched, else why not."""
    foreign = [pid for pid in holders if pid not in pids]
    held = f"port {port} is held by pid {foreign[0]}" if foreign else ""
    if not pids:
        return "exited during startup" + (f": {held}" if held else "")
    if restarted and set(pids) <= set(before):
        return f"no new process: pid {pids[-1]} is the one from before the restart"
    if foreign and not set(holders) & set(pids):
        return f"{held}, not by its own pid {pids[-1]}"
    return ""


def failures(
    paths: UqsPaths,
    procnames: list[str],
    before: dict[str, list[int]],
    base_port: int | None,
    *,
    restarted: bool = False,
    since: float = 0.0,
) -> list[Failure]:
    """Which of `procnames` are not up as this stack's own process - one look.
    `since` is when the launch began, so a stale log is not shown as this
    start's."""
    found = alive.instances(paths, base_port, timeout=10)
    # judged on this tree's own pids: another checkout's process under the same
    # stack id is not the one launched - torq.sh skipped the start (STACK4-5, #3346)
    ours, _elsewhere = alive.stoppable(paths, base_port, timeout=10)
    checked = [n for n in procnames if n in found and n not in infra.ONE_SHOT]
    ports = _ports(paths, base_port)
    held = alive.listeners([ports[n] for n in checked if n in ports], timeout=10)
    newest = {name: ours[name][-1] for name in checked if ours.get(name)}
    elsewhere = _other_release(paths, newest.values())
    out = []
    for name in checked:
        port = ports.get(name)
        pids = ours.get(name, [])
        why = (
            f"not started: pid {found[name][-1]}, another process file's {name} under this "
            "stack id, is up and torq.sh took it for this one"
            if found[name] and not pids
            else f"not started: pid {pids[-1]}, up from release {elsewhere[pids[-1]]}, "
            "was taken for this one by torq.sh - stop it, then start again"
            if pids and pids[-1] in elsewhere
            else _why(pids, before.get(name, []), held.get(port, []), port, restarted)
        )
        if why:
            out.append(Failure(name, why, *log_tail(paths, name, since)))
    return out


def confirm(
    paths: UqsPaths,
    started: Callable[[], list[str]],
    before: dict[str, list[int]],
    base_port: int | None,
    grace: float = DEFAULT_GRACE,
    *,
    restarted: bool = False,
    since: float = 0.0,
    clock: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
) -> list[Failure]:
    """After `grace` seconds, which started processes are not up. Returns as
    soon as one has died; a start that cannot look (`ps` fails) passes.
    `started` names what the start covered, asked once the launch is done;
    `since` is the wall-clock time the launch began."""
    end = clock() + grace
    try:
        procnames = started()
    except UqsError as exc:
        log.warning("could not tell what the start covered: {}", exc)
        return []
    while True:
        try:
            found = failures(paths, procnames, before, base_port, restarted=restarted, since=since)
        except UqsError as exc:
            log.warning("could not check what the start launched: {}", exc)
            return []
        if any(f.why.startswith("exited") for f in found) or clock() >= end:
            return found
        sleep(min(POLL_S, max(0.0, end - clock())))


def _last_words(path: Path) -> tuple[str, ...]:
    """The last lines of a failed start's log, without TorQ's "Bad exit!" flood: a tickerplant
    whose load failed on KDB-X logs it hundreds of times over the line that says why, where
    this tree's exit.q is not loaded (the torq runtime)."""
    tail = tail_lines(path, TAIL_LINES)
    if any(FLOOD in line for line in tail):
        said = [line for line in tail_lines(path, FLOOD_LINES) if FLOOD not in line]
        tail = said[-TAIL_LINES:] or tail
    return tuple(tail)


def log_tail(
    paths: UqsPaths, procname: str, since: float = 0.0
) -> tuple[Path | None, tuple[str, ...]]:
    """A process's log written since `since` (wall clock) and its last lines:
    TorQ's err_ log first - where `.lg.e` writes the error that killed it -
    then its out_ log, then torq.sh's nohup file, where a process that dies
    before TorQ redirects its output leaves its last words. A log stamped up
    to MTIME_SLACK_S before `since` counts, as its clock is coarser than ours -
    but only when no log is stamped at or after `since`: a restart's stopped
    run writes its shutdown line inside that second, and taking it first
    showed the old run's last words instead of this launch's (#3389)."""
    stamped: list[tuple[Path, float]] = []
    for path in (
        paths.torq_log(procname, "err"),
        paths.torq_log(procname, "out"),
        paths.log_dir / f"torq{procname}.txt",
    ):
        try:
            stat = path.stat()
        except OSError:
            continue
        if stat.st_size:
            stamped.append((path, stat.st_mtime))
    for floor in (since, since - MTIME_SLACK_S):
        for path, mtime in stamped:
            if mtime >= floor:
                return path, _last_words(path)
    return None, ()


def describe(failed: list[Failure], grace: float) -> str:
    """The refusal: each failed process, why, and the tail of its log."""
    parts = [f"{len(failed)} started process(es) not up after {grace:g}s:"]
    for f in failed:
        parts.append(f"  {f.procname}: {f.why}")
        if f.log is not None:
            parts.append(f"    last lines of {f.log}:")
            parts.extend(f"      {line}" for line in f.tail)
    # torq.sh's own capture is not a log `uqs logs` reads: name it rather than
    # send the reader to the previous run's lines (#3398).
    captures = [str(f.log) for f in failed if f.log is not None and f.log.suffix == ".txt"]
    if captures:
        parts.append(
            "See `uqs status`; what q printed before TorQ took over its output is in "
            f"{', '.join(captures)} - `uqs logs <proc>` reads only the out_/err_ logs."
        )
    else:
        parts.append("See `uqs status`, and `uqs logs <proc>` for the whole log.")
    return "\n".join(parts)
