"""monitor1's connection budget: what it subscribes to, and what it gives up.

Split out of stack/procs.py the same way model/plant_schema.py was, and for the same
reason - stack/procs.py composes process.csv, and deciding how many handles one
process may hold is a different question that had grown its own constants,
its own ordering policy and its own arithmetic.

The rule this module exists for: monitor1 opens one handle per process it
monitors, and the licence caps a q process at LICENCE_CONNECTION_LIMIT
concurrent connections - the same cap LICENCE_CONNECTION_LIMIT names for
inbound handles on stp1, since it is a per-process limit and not a
per-direction one. A monitor sized exactly to the cap collects heartbeats
that nothing can read, because it has no slot left to ACCEPT the query.
"""

from __future__ import annotations

from collections.abc import Iterable

from uqs.logger import get_logger
from uqs.model import profiles
from uqs.model.pipeline import PipelineKind
from uqs.model.pipeline_edges import INBOUND_RESERVE, LICENCE_CONNECTION_LIMIT
from uqs.model.registry import PIPELINES
from uqs.paths import UqsPaths

log = get_logger()


# Proctypes monitor1 must also subscribe to, on top of the ten the vendored
# settings file lists.
#
# Starting monitor1 is only half of collecting heartbeats. It subscribes to
# the proctypes in `.servers.CONNECTIONS`, and the vendored
# appconfig/settings/monitor.q lists TorQ's own types only - so the four
# standing uqf ETLs (cross1, vectorize1, posbook1, crypto_markout1, all proctype
# `metrics`) published heartbeats that nothing was listening for. The feeds
# were already covered, since `feed` is on the vendored list.
#
# `backfill` is deliberately NOT here. A backfill is a bounded job that
# registers, runs a window and exits. Its `.hb.hb` row would
# outlive it, and `checkheartbeat` would age that row into `warning` and
# then `error` - reporting a job that SUCCEEDED as a fault, permanently.
# Absence is the expected end state for a bounded worker, so the thing to
# monitor is its run record, not its heartbeat.
#
# Derived from the registry, not typed: it is the proctype of every standing
# pipeline (everything but a backfill), so a change to `Pipeline.proctype`
# cannot silently stop heartbeats being collected (#1370). `feed` comes along
# and is a no-op where the vendored list already has it.
MONITOR_EXTRA_CONNECTIONS = tuple(
    sorted({p.proctype for p in PIPELINES if p.kind is not PipelineKind.BACKFILL})
)

# The licence's per-process connection cap and the inbound slots held back
# below it are the same two numbers the plant is budgeted with, so they are
# imported rather than restated: LICENCE_CONNECTION_LIMIT is a per-process
# limit, not a per-direction one, and monitor1 spends it on OUTBOUND handles.
# INBOUND_RESERVE is what it must NOT spend on subscriptions, so it can still
# answer - a monitor sized exactly to the cap has no slot left to accept a
# connection, `uqs status`'s heartbeat query is refused, and the
# Heartbeat column is empty for the entire fleet.

#: The order proctypes are given up in when the budget cannot hold them all,
#: least valuable first.
#:
#: Dropping a proctype costs the Heartbeat column for every process of that
#: type, so the order is a statement about which absences a reader can most
#: afford. `sortworker` and `reporter` are pool and batch processes whose
#: failure surfaces in their own output; `housekeeping` runs on a timer and
#: its failure is visible in the logs it does not rotate. `metrics` is last
#: because it is the one this tree added on purpose (MONITOR_EXTRA_CONNECTIONS)
#: and covers the standing uqf ETLs, and the core infrastructure types below
#: it are never given up - a stack whose rdb or plant is unheard is not
#: monitored in any useful sense.
MONITOR_CONNECTION_SACRIFICE_ORDER = ("sortworker", "reporter", "housekeeping", "feed", "metrics")


def _vendored_monitor_connections(paths: UqsPaths) -> list[str]:
    """The proctypes the vendored monitor settings file subscribes to.

    Parsed out rather than restated, so that if upstream adds a proctype to
    its list we extend THEIR list instead of silently pinning a copy of it
    made on the day this was written. The line looks like:

        CONNECTIONS:`discovery`rdb`hdb`...`sortworker

    An app layer whose settings do not set it leaves TorQ's own base layer
    (config/settings/monitor.q) in force, as TorQ loads them - and that one
    says `ALL, which is every proctype and the saturation this module exists
    to prevent (#3390). So the base layer is read next, and `ALL comes back
    as ["ALL"] for _monitor_connections to expand.

    Returns [] if neither file has the line, which makes the override below
    a no-op rather than a truncation - losing nine subscriptions would be a
    far worse failure than not adding one.
    """
    for settings in (
        paths.torqapphome / "appconfig" / "settings" / "monitor.q",
        paths.torqhome / "config" / "settings" / "monitor.q",
    ):
        if not settings.is_file():
            continue
        for line in settings.read_text().splitlines():
            stripped = line.split("//")[0].strip()
            if stripped.startswith("CONNECTIONS:`"):
                return [part for part in stripped[len("CONNECTIONS:") :].split("`") if part]
    return []


def planned_fleet(
    rows: list[dict[str, str]], selected: Iterable[str] | None
) -> list[dict[str, str]]:
    """`rows` as the start that brings up `selected` leaves them: startwithall
    1 for exactly its members, 0 for the rest. None - a start with no set, or
    no start at all - is the rows as composed, the `startwithall=1` fleet.

    The plan below counts handles per `startwithall=1` row, which is the
    default start's fleet - and under `uqs start --profile crypto` it is not
    the fleet monitor1 faces. That start brings up seventeen processes, four
    of them in proctypes the default fleet's plan gives up, and since #1207 a
    profile start also narrows what monitor1 can discover to exactly that
    set. Planned from the default rows, monitor1 dropped `feed` under
    `--profile crypto` - cryptomock1, the only producer in the set, had no
    heartbeat subscription - with four handles spare (#1318). The reverse
    is as silent: a set that starts more of a kept type than the default
    fleet has is not trimmed for it.

    So a start's set is written over the column, and the plan reads the
    column it always read; reporter1's checks are validated against the same
    set (#1248).
    """
    if selected is None:
        return rows
    chosen = set(selected)
    return [{**r, "startwithall": "1" if r.get("procname") in chosen else "0"} for r in rows]


def monitor_connection_plan(
    connections: list[str], rows: list[dict[str, str]], limit: int | None = LICENCE_CONNECTION_LIMIT
) -> tuple[list[str], list[str]]:
    """Trim monitor1's subscriptions to fit its connection budget.

    Returns (kept, dropped) proctypes. Pure, so the arithmetic is testable
    without a filesystem or a running stack.

    monitor1 opens one handle per process it monitors, and the licence caps a
    q process at LICENCE_CONNECTION_LIMIT concurrent connections. Left
    untrimmed on this tree it wants 32 - so it saturates, and a saturated
    monitor cannot ACCEPT the handle `uqs status` needs to read
    `.hb.hb`. The failure is silent and total: heartbeats are still collected,
    and nothing can read them.

    So the budget reserves INBOUND_RESERVE slots and gives up
    proctypes in MONITOR_CONNECTION_SACRIFICE_ORDER until the rest fit. Only
    processes that actually start are counted, for the same reason the plant
    budget counts them: a declared-but-stopped process holds no handle.

    `limit` is the licence's cap, profiles.licence_limit() at the call site;
    None - PeachQ, which has no cap - keeps every subscription.
    """
    if limit is None:
        return list(connections), []
    startable = [r for r in rows if r.get("startwithall") == "1"]
    per_type: dict[str, int] = {}
    for row in startable:
        per_type[row.get("proctype", "")] = per_type.get(row.get("proctype", ""), 0) + 1

    allowance = limit - INBOUND_RESERVE
    kept = list(connections)
    dropped: list[str] = []

    def projected() -> int:
        return sum(per_type.get(t, 0) for t in kept)

    for proctype in MONITOR_CONNECTION_SACRIFICE_ORDER:
        if projected() <= allowance:
            break
        # A type with no process that starts frees no slot: giving it up only
        # left a later `uqs start` of one unmonitored (#3398).
        if proctype in kept and per_type.get(proctype, 0):
            kept.remove(proctype)
            dropped.append(proctype)
    # A type given up early may fit again once a later, bigger one went: the
    # most valuable (last sacrificed) back first, while each fits (#3398).
    for proctype in reversed(list(dropped)):
        if projected() + per_type[proctype] <= allowance:
            dropped.remove(proctype)
            kept.append(proctype)
    kept = [c for c in connections if c in kept]

    # Everything left is core infrastructure, deliberately never given up. If
    # it still does not fit, the honest thing is to say so rather than trim
    # into the part of the fleet whose silence would be misread as health.
    if projected() > allowance:
        log.warning(
            "monitor1 needs {} connections for core proctypes but only {} are "
            "available ({} on the licence, {} reserved so it stays reachable). "
            "Heartbeat coverage will be partial and monitor1 may be unqueryable.",
            projected(),
            allowance,
            limit,
            INBOUND_RESERVE,
        )
    return kept, dropped


#: monitor1 retries every dead connection on `.servers.RETRY` (5 minutes),
#: and with TorQ's default `.servers.DEBUG:1b` logs "attempting to open handle"
#: and "connection ... failed: Connection refused" at INFO for each attempt.
#: Every optional process left stopped (startwithall=0) is a dead row it
#: retries for as long as it runs - thousands of INFO lines making a job that
#: was stopped on purpose read as a fault.
#:
#: The retries themselves stay: a process started by hand registers with
#: discovery, which hands it to monitor1 WITHOUT connecting (procupdate,
#: connect=0b), and the retry timer is what connects it. Only the per-attempt
#: lines go. A process that should be up and is not still shows - as `down`
#: and an ageing heartbeat in `uqs status`, the signal that was always the
#: real one.
MONITOR_QUIET_EXTRAS = "-.servers.DEBUG 0"


def _monitor_connections(paths: UqsPaths, rows: list[dict[str, str]]) -> list[str]:
    """Every proctype monitor1 would subscribe to with no budget: the vendored
    list plus this tree's extras. [] when the vendored list cannot be read.
    TorQ's `ALL is every proctype in `rows` but the monitor's own."""
    connections = _vendored_monitor_connections(paths)
    if not connections:
        return []
    if connections == ["ALL"]:
        connections = sorted({t for r in rows if (t := r.get("proctype", "")) and t != "monitor"})
    return connections + [p for p in MONITOR_EXTRA_CONNECTIONS if p not in connections]


def monitor_dropped(
    paths: UqsPaths, rows: list[dict[str, str]], selected: Iterable[str] | None = None
) -> list[str]:
    """The proctypes monitor1 gives up for the fleet in `rows` - the same plan
    monitor_connection_extras applies, so what is reported is what happens.

    For `uqs start` and `uqs status` to say out loud (#620): a dropped
    proctype's processes have no heartbeat subscription, which `heartbeat.q`
    cannot report because it never subscribed - the gap is otherwise invisible
    exactly where it matters.

    `selected` is the fleet the start brings up, as planned_fleet; [] when
    monitor1 is not among what starts - no collector, nothing given up.
    """
    fleet = planned_fleet(rows, selected)
    # By proctype: a monitor1 renamed through an override is still the monitor.
    if not any(r.get("proctype") == "monitor" and r.get("startwithall") == "1" for r in fleet):
        return []
    connections = _monitor_connections(paths, rows)
    if not connections:
        return []
    dropped = monitor_connection_plan(connections, fleet, profiles.licence_limit())[1]
    # Only proctypes something actually runs as. The plan gives up a type in
    # sacrifice order whether or not any process has it - harmless there,
    # but reported it would name a gap nothing falls into.
    running = {r.get("proctype") for r in fleet if r.get("startwithall") == "1"}
    return [p for p in dropped if p in running]


def monitor_connection_extras(
    paths: UqsPaths, rows: list[dict[str, str]], selected: Iterable[str] | None = None
) -> str:
    """`.servers.CONNECTIONS` as a command-line override for monitor1, planned
    for the fleet `selected` brings up (planned_fleet).

     `.proc.override[]` runs after every config layer, including the vendored
     appconfig, so a command-line value wins without that file being edited
    . It REPLACES rather than appends, which is why the vendored list
     is read back above and passed through in full.
    """
    connections = _monitor_connections(paths, rows)
    if not connections:
        return ""
    fleet = planned_fleet(rows, selected)
    kept, dropped = monitor_connection_plan(connections, fleet, profiles.licence_limit())
    if dropped:
        # DEBUG, not INFO: process.csv is composed several times per command,
        # so at INFO this printed three times above every `uqs status` table. It
        # is a standing property of the licence, not news.
        log.debug(
            "monitor1 gives up {} to stay inside its connection budget, so it can "
            "still be queried: {}",
            "subscription" if len(dropped) == 1 else "subscriptions",
            ", ".join(dropped),
        )
    return "-.servers.CONNECTIONS " + " ".join(kept)
