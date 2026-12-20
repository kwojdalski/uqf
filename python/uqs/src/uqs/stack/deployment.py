"""The deployment set: which process.csv rows this stack's TorQ discovers (#1207).

process.csv lists every process uqs knows, started or not - torq.sh starts
from it, so `uqs start <name>` must find any of them there. TorQ's discovery
service registers every row it reads and hands them all out, so under the
`essential` profile sort1 is told about sortworker2, which nothing started,
and retries its port every few seconds for as long as the stack runs.

So the file this module writes names the processes this deployment runs, and
scripts/torqcode/handlers/deployment.q - loaded into every TorQ process -
drops the other process.csv rows before they reach .servers.SERVERS. A row
that does get in is retried and reconnected exactly as TorQ does it.

WHAT IS IN IT. A profile start REPLACES it with what the profile resolved to,
named extras included (start_policy.resolve_profiles). Every later start ADDS
to it - the names started and, for this tree's jobs, what they read
(profiles.closure) - so `uqs start sortworker2` makes sortworker2 discoverable
from then on, to processes already running as well as new ones: the q side
reads the file on every registration. `all` adds every startwithall=1 row.

A stack never started from a profile has no file, and the q side then filters
nothing: TorQ discovers exactly as it always has. Stopping a process leaves it
in the set - a selected process that goes down is a failure to retry and
report, not a deselection.
"""

from __future__ import annotations

from collections.abc import Iterable, Sequence

from uqs import state
from uqs.model import dependencies, profiles
from uqs.model.registry import PIPELINES
from uqs.model.runtime_members import pipeline_procnames
from uqs.paths import UqsPaths
from uqs.stack import start_policy
from uqs.stack.procs import effective_process_rows


def members(paths: UqsPaths) -> tuple[str, ...] | None:
    """The deployment set as written, or None when no profile start wrote one."""
    try:
        text = paths.generated_deployment.read_text()
    except FileNotFoundError:
        return None
    return tuple(line.strip() for line in text.splitlines() if line.strip())


def left_unfed(paths: UqsPaths) -> frozenset[tuple[str, str]]:
    """The (subscriber, table) pairs this stack's profiles leave unfed on purpose.

    `crypto` has no FX feed (profiles.PROFILE_UNFED_INPUTS), so its normalizers' FX
    inputs are no fault and no reason to start the FX chain: `uqs status` and the
    start warning must not say so (#3509, X02). A profile counts when the runtime is
    declared from it, or when the recorded deployment holds all its processes; and
    a pair only while the deployment holds no producer of its table - a stack that
    also runs the FX feeds is held to them again.
    """
    held = members(paths)
    named = {paths.runtime_declaration.profile} - {None}
    if held is not None:
        named |= {
            name
            for name in profiles.PROFILE_UNFED_INPUTS
            if name in profiles.PROFILES and set(profiles.resolve([name])) <= set(held)
        }
    pairs = {pair for name in named for pair in profiles.unfed_inputs([str(name)])}
    if held is None:
        return frozenset(pairs)
    producers = dependencies.producers_by_table()
    return frozenset(p for p in pairs if not producers.get(p[1], set()) & set(held))


def pipelines(paths: UqsPaths) -> list:
    """The runtime's own pipelines: what feeding is judged by, so a producer only another
    runtime has is never the start advised (health #9)."""
    held = pipeline_procnames(paths.runtime_declaration)
    return list(PIPELINES) if held is None else [p for p in PIPELINES if p.procname in held]


def _write(paths: UqsPaths, procnames: Iterable[str]) -> None:
    paths.generated_deployment.parent.mkdir(parents=True, exist_ok=True)
    names = list(dict.fromkeys(procnames))
    state.write_atomic(paths.generated_deployment, "".join(f"{name}\n" for name in names))


def select(paths: UqsPaths, procnames: Iterable[str]) -> None:
    """A profile start: the set is exactly `procnames`, what it resolved to."""
    _write(paths, procnames)


def _admitted(paths: UqsPaths, procs: str) -> tuple[str, ...] | None:
    """The set after `admit(paths, procs)`, written or not."""
    current = members(paths)
    if current is None:
        return None
    names = procs.split()
    if "all" in names:
        rows = effective_process_rows(paths)
        names = [row["procname"] for row in rows if row.get("startwithall") == "1"]
    # What a member reads was settled when it was added, under that start's own
    # profile exemptions (PROFILE_UNFED_INPUTS): restarting one must not walk its
    # inputs again and admit the producers the profile left out (#3508).
    return (*current, *sorted(profiles.closure(names, satisfied=current) - set(current)))


def admit(paths: UqsPaths, procs: str) -> None:
    """Any other start: add what `procs` starts - and what it reads - to a set
    a profile start wrote. No set, nothing to add to: no filter either."""
    names = _admitted(paths, procs)
    if names is not None and names != members(paths):
        _write(paths, names)


def planned(
    paths: UqsPaths, args: Sequence[str], selected: Iterable[str] | None = None
) -> tuple[str, ...] | None:
    """The set the torq.sh command `args` records, without writing it: what
    bootstrap validates reporter1's checks against before a start records it
    (stack/reporter.py, #1248). None for a command that is not a start, and
    for no set."""
    if not args or args[0] not in start_policy.STARTING_VERBS:
        return None
    if selected is not None:
        return tuple(dict.fromkeys(selected))
    return _admitted(paths, start_policy.started_procs(args))


def record(paths: UqsPaths, procs: str, selected: Iterable[str] | None = None) -> None:
    """What a start does to the set: `selected` replaces it (a profile start),
    otherwise `procs` joins it."""
    if selected is not None:
        select(paths, selected)
    else:
        admit(paths, procs)
