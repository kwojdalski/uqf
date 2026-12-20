"""Named start sets, each a closure over the dependency graph.

THE CONSTRAINT THIS EXISTS FOR. The licence caps a q process at
`LICENCE_CONNECTION_LIMIT` concurrent connections and `INBOUND_RESERVE` are
held back for ad-hoc handles, leaving fourteen tickerplant slots. The default
start held thirteen of them when this was written (`uqs profile list` shows
each set's count now). So the arbitrage chain - four processes - could not run
without first stopping something, and the only dial was
`uqs config set <proc> startwithall=0/1`: one process at a time, persisted to
disk, easy to forget you changed.

Past the cap nothing complains. The plant RESETS the extra connection, the
process wedges in its retry loop in scripts/processes/torq_stream.q, and
`uqs status` still reports it `up` because that is a PID check. Which jobs
actually run then depends on which fourteen won the race to start (#285).

A PROFILE NAMES LEAVES, NOT PROCESSES. `arbitrage` is `crossarb1` and
`arbitrage1`; everything they need is derived from
`dependencies.depends_on_by_process()`, the same graph `uqs status`'s
"Depends on" column and its "up, but idle" warning are built from. A
hand-kept list of processes would be a second copy of that graph, free to
disagree with it the first time a job gains an input - which is the failure
this tree keeps finding and deleting. Name the thing you want; the tool works
out what it rests on.

CLOSURES STOP AT AN EXTERNALLY-FED TABLE, and that is not an optimisation.
`crypto_book` and `crypto_trades` have a declared in-stack producer,
`cryptomock1`, AND an external one - cryptorust's recorder, which the mock
stands in for. cryptomock1's own declaration says: "start it INSTEAD of them,
never as well as - it publishes onto the same two tables, and an invented
ladder or fill must not interleave with a real one". A mechanical closure
over `posbook1` pulls cryptomock1 in and would recommend exactly that
interleaving. So a table in `dependencies.external_producers` counts as
satisfied, and the mock is reachable only by naming it - which is the
documented workflow, and why `crypto` is a profile of its own.

VERIFIED AGAINST A RUNNING STACK, 2026-09-24. The arithmetic here is
computed from the registry, so it was worth checking against the wire before
anyone relied on it. `lsof -nP -iTCP:6050 -sTCP:ESTABLISHED` on a stack
running the default set showed fifteen established connections against a
predicted thirteen, and both extras are outside what this counts:

    13  the clients this module predicts - name for name, no difference
     1  stp1 itself, which is the LISTENER rather than a client
     1  cryptorust's kdb-market-data-recorder, an external process that is
        in no Pipeline and so in no profile

So `plant_slots` is right about the processes it knows, and blind to
anything outside `PIPELINES` that opens a handle. That is a real limit
rather than a rounding error: an external recorder holds a slot the budget
cannot see, and the two held back by INBOUND_RESERVE are what absorb it.

WHY PYTHON AND NOT q. Every other fact about a process is declared in its q
file and read back by model/declarations.py, `start_with_all` included - so
"does this start by default" already lives in q. A profile does not: it spans
jobs, so no single job can own it, and nothing in q consumes it. Declaring it
in q would mean parsing it back out for a reader that is only ever the CLI.
"""

from __future__ import annotations

import os
from collections.abc import Iterable

from uqs import remedy
from uqs.interpreter import PEACHQ, q_impl
from uqs.model.dependencies import (
    external_producers,
    inputs_by_process,
    producers_by_table,
)
from uqs.model.infra import CORE_INFRA, PROFILE_INFRA
from uqs.model.pipeline import PipelineKind
from uqs.model.pipeline_edges import (
    INBOUND_RESERVE,
    LICENCE_CONNECTION_LIMIT,
    VENDORED_PLANT_CLIENTS,
)
from uqs.model.registry import PIPELINES
from uqs.paths import UqsError, no_such, repo_root, runtime_from_env
from uqs.runtimes import RUNTIMES

#: What each profile is FOR, keyed by name, valued by the leaves it wants.
#:
#: Leaves, not members: see the module docstring. A leaf is the process whose
#: output you actually came for, and adding one to a chain does not mean
#: editing whatever profile contains it.
PROFILES: dict[str, tuple[str, ...]] = {
    #: What a `start all` runs today, named so it can be asked about and
    #: diffed. Deliberately NOT the union of the others.
    "default": ("posbook1", "fxpositions1", "fxorderbookfeed1"),
    #: Positions and P&L on the FX chain.
    "fx": ("posbook1", "fxpositions1", "last_value1"),
    #: Cross-source and cross-currency opportunities, three processes deep.
    "arbitrage": ("arbitrage1", "crossarb1"),
    #: The depth-aware book path: a wide feed folded into vector columns, and
    #: synthetic crosses off fx_orderbook.
    "depth": ("vectorize1", "cross1"),
    #: cryptorust's recorders replaced by the in-tree mock. INSTEAD of the
    #: real ones, never alongside - see the module docstring.
    "crypto": (
        "cryptomock1",
        "crypto_markout1",
        "crypto_book_1s1",
        "crypto_trade_markout1",
    ),
    #: No uqf job at all: just ESSENTIAL_INFRA, via PROFILE_INFRA.
    "essential": (),
    #: The starter pack with its own demo feed: essential plus feed1 (model/infra.py).
    "feed": (),
    #: Every process the starter pack starts by default, and monitor1.
    "full": (),
    #: The starter pack's processes that run on PeachQ, with feed1: the
    #: peachq runtime's profile (model/infra.py).
    "capture": (),
}

#: Profiles `all` leaves out, and why. An exemption carries its reason, the
#: same shape as UNPROFILED (model/unprofiled.py).
NOT_IN_ALL: dict[str, str] = {
    "crypto": (
        "cryptomock1 runs INSTEAD of cryptorust's recorders, never alongside them, "
        "so it stays something you ask for: `--profile all,crypto`"
    ),
}

#: Every standing set at once. DERIVED - the union of the other profiles'
#: leaves - rather than listed, so a leaf added to any profile is in `all`
#: without anyone remembering to add it here too.
PROFILES["all"] = tuple(
    sorted({leaf for name, leaves in PROFILES.items() if name not in NOT_IN_ALL for leaf in leaves})
)

#: Profiles that need more plant slots than the community licence has, and
#: why that is deliberate. Every other profile must fit that licence
#: (test_profiles holds them to it); these are refused on it, with the
#: reason, and start once UQS_LICENCE_CONNECTIONS says the licence allows more.
NEEDS_LARGER_LICENCE: dict[str, str] = {
    "all": "every standing set at once holds more plant connections than the community licence has",
}

#: Inputs a profile leaves unfed on purpose, by the subscriber they are exempt for,
#: each with the reason (as UNPROFILED does).
#:
#: A normalizer (`executions1`, `marketdata1`) subscribes to every source it maps but
#: maps each on its own, so closing over all of them would drag the FX feeds into a
#: crypto stack that has no FX to normalize (#1936: crypto_markout1 reads the canonical
#: tables). The table is still on the plant, never fed. The exemption is the
#: subscriber's, not the table's: any other process reading `trades` in crypto
#: would never receive a row, so it pulls the table's producer in (MODSCAF3-17).
_NO_FX = "the FX source of a normalizer the crypto chain reads; crypto has no FX feed"
_NO_LP = "an LP's book levels, from a site's gateway or booklevelsmock1; crypto has no LP feed"
PROFILE_UNFED_INPUTS: dict[str, dict[str, dict[str, str]]] = {
    "crypto": {
        "executions1": dict.fromkeys(("trades", "orders"), _NO_FX),
        "marketdata1": {
            **dict.fromkeys(("quote", "fx_orderbook"), _NO_FX),
            "book_levels": _NO_LP,
        },
    },
}


def unfed_inputs(names: Iterable[str]) -> frozenset[tuple[str, str]]:
    """The (subscriber, table) pairs ALL the named profiles leave unfed:
    `crypto` with `fx` needs the FX feeds. A profile with no leaves of its own (`essential`
    adds only infrastructure) starts nothing that reads a table, so it does not vote."""
    sets = [
        frozenset(
            (proc, table)
            for proc, tables in PROFILE_UNFED_INPUTS.get(name, {}).items()
            for table in tables
        )
        for name in names
        if PROFILES.get(name)
    ]
    return frozenset.intersection(*sets) if sets else frozenset()


def unfed_reason(profile: str, table: str) -> str | None:
    """Why `profile` leaves `table` unfed for some subscriber, or None when it
    leaves it fed for every one."""
    for tables in PROFILE_UNFED_INPUTS.get(profile, {}).values():
        if table in tables:
            return tables[table]
    return None


#: The environment variable saying how many concurrent connections this
#: machine's q licence allows, when that is not the community licence's
#: LICENCE_CONNECTION_LIMIT.
#:
#: It sets the budget a START is held to - a profile, and the warning on a
#: positional `uqs start` - and nothing else. verify_pipeline_edges keeps the
#: committed default start within the community limit whatever this machine's
#: licence is, because that start has to work on the licence anyone can get.
LICENCE_CONNECTIONS_ENV = "UQS_LICENCE_CONNECTIONS"


def licence_limit() -> int | None:
    """Concurrent connections a q process may hold on this machine's licence,
    or None for no cap.

    None when the interpreter is PeachQ (`$QCMD` answers as PeachQ), which has no
    connection licence - the reason to run it for a fleet past sixteen. An
    explicit UQS_LICENCE_CONNECTIONS still wins, as a budget chosen on purpose.

    Read on every call. A value that is not a whole number, or that leaves no
    slot once INBOUND_RESERVE is held back, is refused rather than ignored: a
    budget silently back at the default is the wrong budget with no sign of it.
    """
    raw = os.environ.get(LICENCE_CONNECTIONS_ENV, "").strip()
    if not raw:
        on_peachq = q_impl() == PEACHQ or RUNTIMES[runtime_from_env()].interpreter == PEACHQ
        return None if on_peachq else LICENCE_CONNECTION_LIMIT
    try:
        limit = int(raw)
    except ValueError:
        raise UqsError(
            f"{LICENCE_CONNECTIONS_ENV}={raw!r} is not a whole number of connections"
        ) from None
    if limit <= INBOUND_RESERVE:
        raise UqsError(
            f"{LICENCE_CONNECTIONS_ENV}={limit} leaves no tickerplant slot once "
            f"{INBOUND_RESERVE} are held back for ad-hoc handles"
        )
    return limit


def allowance() -> int | None:
    """Plant slots a profile may hold on this machine's licence; None for no cap."""
    limit = licence_limit()
    return None if limit is None else limit - INBOUND_RESERVE


def _procnames() -> set[str]:
    return {pipeline.procname for pipeline in PIPELINES}


def closure(
    leaves: Iterable[str],
    unfed: Iterable[tuple[str, str]] = (),
    satisfied: Iterable[str] = (),
) -> set[str]:
    """Every uqf process `leaves` need, themselves included.

    Walks inputs to the processes that publish them, transitively. A table in
    `external_producers` is treated as already fed and its in-stack producer
    is NOT pulled in - the module docstring says why that matters rather than
    merely being tidy.

    `unfed` (a profile's PROFILE_UNFED_INPUTS, as unfed_inputs gives it) counts
    as external for the subscriber it names, and only for it: satisfied, no
    producer pulled in.

    `satisfied` names processes already part of the deployment: neither returned
    nor walked, since what they read was settled when they were added - a
    profile's own exemptions (`unfed`) are not known later, and walking a member
    again pulled in the FX feeds a crypto stack left out on purpose (#3508).

    Vendored infrastructure is not here: it is `CORE_INFRA` (or a profile's
    own PROFILE_INFRA set), not derivable from a graph that only knows
    uqf's own jobs.
    """
    inputs = inputs_by_process()
    producers = producers_by_table()
    external = external_producers(repo_root())
    exempt = set(unfed)
    done = set(satisfied)
    seen: set[str] = set()
    pending = list(leaves)
    while pending:
        procname = pending.pop()
        if procname in seen or procname in done:
            continue
        seen.add(procname)
        for table in inputs.get(procname, ()):
            if table in external or (procname, table) in exempt:
                continue
            pending.extend(sorted(producers.get(table, ())))
    return seen


#: The vendored processes that hold a plant slot WHEN STARTED. The default
#: start's set (VENDORED_PLANT_CLIENTS) leaves out feed1, which that start never
#: runs; the feed, full and capture profiles do, and feed1 holds an stp1 handle
#: it publishes `.u.upd` through - uncounted, an over-budget start passed (#3402).
_STARTED_PLANT_CLIENTS: frozenset[str] = VENDORED_PLANT_CLIENTS | {"feed1"}


def plant_slots(procnames: Iterable[str]) -> int:
    """Tickerplant connections `procnames` would hold, with the vendored ones.

    Two exclusions, both load-bearing:

    * A BACKFILL is bounded - it registers with discovery, runs its window
      and exits, and never subscribes to the plant. The same distinction
      `verify_pipeline_edges` draws when it counts the default start.
    * A VENDORED process is counted only if it is in
      `_STARTED_PLANT_CLIENTS`, and only when it is one of `procnames`. Most of
      `CORE_INFRA` opens no plant handle: the gateway queries the databases,
      discovery is registered WITH, and stp1 is the plant. Counting every
      infrastructure process as a client put a bare `crypto` profile over a
      budget it uses five slots of - and counting ones that are not being
      started would charge `essential` for sctp1 and metrics1.
    """
    wanted = set(procnames)
    kinds = {pipeline.procname: pipeline.kind for pipeline in PIPELINES}
    subscribers = {
        procname
        for procname in wanted
        if procname in kinds and kinds[procname] is not PipelineKind.BACKFILL
    }
    return len(subscribers | (_STARTED_PLANT_CLIENTS & wanted))


def resolve(names: Iterable[str]) -> tuple[str, ...]:
    """Every process to start for `names`, infrastructure first.

    Order matters to nothing here - torq.sh starts what it is given - but
    infrastructure leads so the printed list reads as the stack does, and a
    reader can see the plant is included.

    Raises rather than guessing on an unknown name: a typo that silently
    resolved to a smaller set would start a subset and look like it worked.
    """
    wanted = list(names)
    if not wanted:
        raise UqsError("--profile needs at least one name")
    unknown = [name for name in wanted if name not in PROFILES]
    if unknown:
        raise UqsError(
            no_such(
                "profile",
                sorted(unknown),
                f"{remedy.command('profile list')} names them ({', '.join(sorted(PROFILES))})",
            )  # fmt: skip
        )
    leaves = [leaf for name in wanted for leaf in PROFILES[name]]
    members = closure(leaves, unfed_inputs(wanted))
    return infrastructure(wanted) + tuple(sorted(members))


def infrastructure(names: Iterable[str]) -> tuple[str, ...]:
    """The vendored processes `names` start: the union of each profile's
    PROFILE_INFRA set, or CORE_INFRA for a profile without one. CORE_INFRA's
    own in its order, so every profile's list reads the same way, then any a
    profile adds beyond it (essential's reporter1 and tpreplay1) in the order
    that profile declares them."""
    sets = [PROFILE_INFRA.get(name, CORE_INFRA) for name in names]
    wanted = {proc for infra in sets for proc in infra}
    core = tuple(proc for proc in CORE_INFRA if proc in wanted)
    extra = tuple(dict.fromkeys(p for infra in sets for p in infra if p not in CORE_INFRA))
    return core + extra


def over_budget(names: Iterable[str]) -> str | None:
    """Why `names` cannot be started together, or None when they fit.

    A REFUSAL rather than the advisory warning a positional start gets: the
    operator named a set by a name this tree defined, so a set that cannot
    run is this tree's mistake to report, not theirs to discover when a
    handle is reset.
    """
    wanted = sorted(names)
    return over_budget_procs(resolve(wanted), f"profile(s) {', '.join(wanted)}")


def over_budget_procs(
    procnames: Iterable[str], what: str, undeclared: Iterable[str] = ()
) -> str | None:
    """Why the processes `procnames` cannot be started together, or None.

    over_budget's check on a resolved set, for a start that is not only
    profiles: `--profile essential vectorize1` is held to the budget of what it
    actually starts, the profile's members AND the names added to it. `what`
    is how the refusal names the request, e.g. "profile(s) fx". `undeclared`
    are subscribers no declaration names yet - a scaffold's new process - a
    slot each (#2921).
    """
    held = plant_slots(procnames) + len(set(undeclared))
    slots = allowance()
    if slots is None or held <= slots:
        return None
    return (
        f"{what} need {held} tickerplant connections, "
        f"and only {slots} are available ({licence_limit()} on this "
        f"licence, {INBOUND_RESERVE} held back for ad-hoc handles). The plant "
        f"resets the extras rather than refusing them, so the processes past the "
        f"cap wedge in their retry loop while still reporting `up`. Start fewer "
        f"profiles, or stop what you are not using - or, if your q licence "
        f"allows more concurrent connections, say how many with "
        f"{LICENCE_CONNECTIONS_ENV}."
    )
