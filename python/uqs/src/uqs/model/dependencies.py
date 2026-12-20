"""Who feeds whom: the process graph, and whether it is actually satisfied.

The graph already existed in three places before this module - the
`subscribe_to`/`publishes` fields on each `Pipeline`, the `.qetl.dag` registry in
q that `src/etl/generated/pipeline_dag.q` feeds, and the diagrams derived
from both. What none of them did was answer the question an operator
actually has, which is not "what is the shape of the graph" but "is the
thing I just started going to receive anything".

It will not tell you on its own. A subscriber started without its producer
subscribes SUCCESSFULLY - the table is defined on the plant whether or not
anybody publishes to it - then heartbeats, reports `up`, and receives
nothing for as long as you leave it. There is no error and no symptom
except an output table that stays empty (#290). That became easy to hit
rather than theoretical once seven processes went `startwithall=0` (#285)
and the direct-arbitrage chain landed three processes deep and entirely on
demand (#289).

WARNINGS, NOT REFUSALS. Everything here reports; nothing blocks. Starting a
subscriber before its feed is a legitimate order - it is how you avoid
missing the first batch - and several tables are published by things that
are not processes in this list at all. A guard that refused would make
those workflows impossible, which is a worse failure than the one it
prevents.
"""

from __future__ import annotations

import re
from collections.abc import Collection, Iterable
from pathlib import Path
from typing import Any

from uqs import remedy
from uqs.cells import Shown
from uqs.logger import get_logger
from uqs.model.connectors import CONNECTOR_DIR, bundle_connectors, feed_produces
from uqs.model.plant_schema import _publishers
from uqs.model.registry import PIPELINES
from uqs.paths import repo_root

log = get_logger()


def external_producers(root: Path) -> dict[str, str]:
    """Every table a discovered connector says it produces, and who produces it.

    Tables that ALSO come from something outside the process list, and what
    that something is - each connector's own `produces` (#1776), so a
    connector is the one place that says what it feeds, and a list kept by
    hand beside them cannot drift.

    Additive, not a fallback. `crypto_book` and `crypto_trades` have a
    declared producer (`cryptomock1`) *and* an external one (cryptorust's
    recorder, which the mock exists to stand in for), and the recorder is
    the normal case - cryptomock1 is off by default precisely so the two do
    not interleave. Treating the declared producer as the only one would
    make `marketdata1` and `executions1` warn on every healthy stack, and a
    warning that is usually wrong is one an operator learns to scroll past,
    which costs more than it saves.

    Read from each module's text rather than by importing it: `model/` sits
    below `external/` and imports nothing above it (test_module_split.py).
    `external.feeds.discover` refuses a module whose text and import disagree.

    The tree's own connectors, and every installed bundle's (#1776) - so a
    bundle's raw table is excused only while the bundle is installed. A
    bundle connector whose text cannot be read is left out, with a warning,
    rather than stopping every command that warns about dependencies.
    """
    out: dict[str, str] = {}
    own = sorted((root / CONNECTOR_DIR).glob("*_feed.py"))
    for path in [*own, *bundle_connectors(root).values()]:
        try:
            produced = feed_produces(path)
        except (OSError, ValueError) as exc:
            if path in own:
                raise
            log.warning("a bundle connector is not read: {}", exc)
            continue
        for table, who in produced.items():
            out[table] = f"{out[table]} or {who}" if table in out else who
    return out


def producers_by_table(pipelines: Iterable[Any] = PIPELINES) -> dict[str, set[str]]:
    """{table: the procnames declared to publish onto it}.

    The same `_publishers` the generated `database.q` is built from, so the
    graph an operator is warned about and the schema the plant loads cannot
    describe different systems.

    The PLANT's producers only: the streaming jobs and normalizers that
    publish to the tickerplant. A bounded worker or a reaction writes the
    HDB, and starting one feeds no subscriber, so neither belongs here. For
    the shipped registry this is held equal to `producers.plant_producers`,
    the plant projection of the job graph's whole producer map, by
    test_producer_map.py (#1862).
    """
    return _publishers(pipelines)


def inputs_by_process(pipelines: Iterable[Any] = PIPELINES) -> dict[str, tuple[str, ...]]:
    """{procname: the tables it subscribes to}.

    A process whose subscription is chosen at runtime (`tap1`, via
    `-tables`) has no fixed input to check and is absent rather than
    reported as depending on nothing.
    """
    out: dict[str, tuple[str, ...]] = {}
    for pipeline in pipelines:
        if pipeline.subscribes_dynamic:
            continue
        if subscribe_to := pipeline.subscribed_tables:
            out[pipeline.procname] = subscribe_to
    return out


def outputs_by_process(pipelines: Iterable[Any] = PIPELINES) -> dict[str, tuple[str, ...]]:
    """{procname: the tables it publishes onto}.

    Resolved the same way `_publishers` resolves them - an explicit
    `publishes` if the pipeline declares one, otherwise its single `table` -
    so this and the generated `database.q` cannot describe different systems.
    """
    out: dict[str, tuple[str, ...]] = {}
    for pipeline in pipelines:
        if declared := pipeline.published_tables:
            out[pipeline.procname] = declared
    return out


def depends_on_by_process(pipelines: Iterable[Any] = PIPELINES) -> dict[str, tuple[str, ...]]:
    """{procname: the processes that publish what it subscribes to}.

    The edge an operator actually reasons about. `inputs_by_process` answers
    "what table does this need"; this answers "and who do I have to start to
    get it", which is the question behind every `up, but idle` process.

    A table produced from outside the process list entirely - a vendor's
    feed handler, cryptorust's recorder - resolves to the name in
    `external_producers` rather than being dropped, because "nothing in this
    list provides it" and "nothing provides it" are different facts and only
    one of them is a problem. A process never lists itself: a normalizer that
    republishes onto a table it also reads would otherwise appear to be its
    own dependency.
    """
    producers = producers_by_table(pipelines)
    external = external_producers(repo_root())
    out: dict[str, tuple[str, ...]] = {}
    for procname, tables in inputs_by_process(pipelines).items():
        names: list[str] = []
        for table in tables:
            for source in sorted(producers.get(table, set())):
                if source != procname and source not in names:
                    names.append(source)
            if table in external and table not in names:
                names.append(f"({table}: external)")
        if names:
            out[procname] = tuple(names)
    return out


def external(name: str) -> str | None:
    """The table or source a "(X: external)" node stands for; None for a process."""
    found = re.fullmatch(r"\((.+): external\)", name)
    return found[1] if found else None


def typed(name: str) -> str | dict[str, str]:
    """`name` as a document carries it: a process by its name, an external source as
    {"external": X} - never a name every command refuses as no process (cliout#8)."""
    return {"external": ext} if (ext := external(name)) is not None else name


def worker_edges(
    pipelines: Iterable[Any] = PIPELINES,
) -> dict[str, tuple[tuple[str, ...], tuple[str, ...], tuple[str, ...]]]:
    """{procname: (inputs, outputs, depends on)} for every backfill process,
    from what its bounded worker declares.

    Kept apart from `inputs_by_process` deliberately. A worker's source is a
    system outside the stack - a DuckDB file, another q process, a vendor's API -
    not a plant table, so nothing in the process list publishes it. Folding it
    in would have `starved_processes` report every running backfill as
    unfed, the warning-that-is-usually-wrong `external_producers` exists to
    avoid. The source is labelled as one, so it does not read as a table.
    """
    out = {}
    for pipeline in pipelines:
        if pipeline.worker is None:
            continue
        source = pipeline.source
        out[pipeline.procname] = (
            (f"{source} (source)",) if source else (),
            (pipeline.dataset,) if pipeline.dataset else (),
            (f"({source}: external)",) if source else (),
        )
    return out


#: What `list dependencies` says of a table no process or connector publishes.
NOTHING_DECLARES = "(nothing declares it)"


def dependency_rows(pipelines: Iterable[Any] = PIPELINES) -> list[dict[str, Any]]:
    """One row per (process, input table): who needs what, and who provides it.

    The listing behind `uqs graph --upstream --offline`. Sorted by consumer so
    a process's inputs read together.
    """
    producers = producers_by_table(pipelines)
    external = external_producers(repo_root())
    rows: list[dict[str, Any]] = []
    for procname, tables in sorted(inputs_by_process(pipelines).items()):
        for table in tables:
            sources = sorted(producers.get(table, set()))
            if table in external:
                sources.append(external[table])
            rows.append(
                {
                    "process": procname,
                    "needs": table,
                    # a list of processes; the table says "a or b" (uqs.cells)
                    "published_by": Shown(sources, " or ".join(sources) or NOTHING_DECLARES),
                }
            )
    return rows


def unfed_inputs(
    procname: str,
    running: Iterable[str],
    pipelines: Iterable[Any] = PIPELINES,
    unfed: Collection[tuple[str, str]] = frozenset(),
    base_port: int | None = None,
) -> list[str]:
    """Human-readable lines for *procname*'s inputs that nothing running publishes.

    Empty means every table it subscribes to has a declared producer that is
    up. `running` is the caller's own view of the fleet - the summary's
    status column, plus whatever the same command is about to start, so
    `uqs start marketdata1 superbook1 arbitrage1` is silent rather
    than warning about a process it starts in the same breath.

    A table with no declared producer at all is reported with what to start
    instead, from `external_producers`, rather than as an error - some tables
    genuinely come from outside the process list.

    `unfed` is the (subscriber, table) pairs the stack's profile leaves unfed on
    purpose (deployment.left_unfed): `crypto` has no FX feed, so its normalizers'
    FX inputs are no fault and no reason to start the FX chain (#3509, X02).
    `base_port` is the stack's, so the start advised reaches it.
    """
    running = set(running)
    producers = producers_by_table(pipelines)
    externals = external_producers(repo_root())
    lines: list[str] = []
    for table in inputs_by_process(pipelines).get(procname, ()):
        declared = producers.get(table, set())
        if declared & running or (procname, table) in unfed:
            continue
        # An external source means the table may well be flowing from
        # outside this stack, so this is context rather than a fault, and
        # it is said that way.
        external = externals.get(table)
        if declared:
            names = " ".join(sorted(declared))
            line = (
                f"{procname} subscribes to `{table}`, which no running process "
                f"publishes - start {remedy.command(f'start {names}', base_port)}"
            )
            lines.append(
                f"{line}, unless it is coming from {external}." if external else f"{line}."
            )
        elif external:
            lines.append(
                f"{procname} subscribes to `{table}`, which no process in this "
                f"stack publishes - it comes from {external}."
            )
        elif table in producers_by_table():
            # `pipelines` is a runtime's (stack.deployment.pipelines): another one has it
            lines.append(
                f"{procname} subscribes to `{table}`, which no process of this runtime publishes."
            )
        else:
            lines.append(
                f"{procname} subscribes to `{table}`, which nothing declares a "
                f"producer for at all - check the registry."
            )
    return lines


def starved_processes(
    running: Iterable[str],
    pipelines: Iterable[Any] = PIPELINES,
    unfed: Collection[tuple[str, str]] = frozenset(),
    base_port: int | None = None,
) -> dict[str, list[str]]:
    """{procname: why it is starved} for every RUNNING process going hungry.

    Only processes that are themselves up: a stopped consumer with a stopped
    producer is not a fault, it is a stopped chain. A process here is one
    that answers `ps`, heartbeats, and reports `up` while receiving nothing
    - the exact state that has no other symptom.
    """
    running = set(running)
    starved = {}
    for procname in sorted(running):
        reasons = unfed_inputs(procname, running, pipelines, unfed, base_port)
        if reasons:
            starved[procname] = reasons
    return starved
