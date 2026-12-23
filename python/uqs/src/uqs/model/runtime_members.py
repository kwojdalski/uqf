"""Which of this tree's pipelines, and which plant tables, a runtime has.

A runtime is every pipeline (uqf), none (torq), or one profile's processes
with everything they depend on (crypto, fx - #760). The subset comes from
the job graph through profiles.closure, the same walk `uqs start --profile`
takes, so the two cannot disagree about what a profile needs.

A runtime of one profile also has the on-demand bounded workers that work on what
it holds (#3032): the declared twin of a job it runs (`twin_of`), and a worker
whose `reads` are all tables its processes touch. They are derived from the
workers' own declarations, run only when asked (a backfill is never started with
the stack) and hold no plant connection (profiles.plant_slots).

So is the live half of such a worker (#3045): an on-demand streaming job that
subscribes to a table one of the runtime's workers `reads`, when everything it
subscribes to is held. Flow segmentation's batch worker reads crypto_trade_markout
from the HDB and its live job subscribes to it as it is published; the runtime that
has the one has the other. It is never started with the stack, and no other
on-demand job is in by it: exec_bars1 and the rest read tables no worker here reads.

Installed sidecar bundles are in the runtimes their ledger entry names
(#852, stack/runtime_bundles.py): with their dependencies in a runtime of one
profile, and taken out of a runtime of every pipeline that does not name
them. An entry naming no runtimes, from before, is in every runtime that has
all of this tree's pipelines, as it always was.
"""

from __future__ import annotations

import json

from uqs.logger import get_logger
from uqs.model import profiles
from uqs.model.declarations import Declaration, read_declarations
from uqs.model.dependencies import inputs_by_process, outputs_by_process
from uqs.model.pipeline import PipelineKind
from uqs.paths import BUNDLE_LEDGER, TABLES_FILE, UqsError, UqsPaths, repo_root
from uqs.runtimes import RUNTIMES, Runtime

log = get_logger()


def _ledger() -> dict[str, dict]:
    """The installed bundles, from the ledger stack/bundles.py writes. A half
    done install (half_installed) is warned about, once, not refused: this read
    is under start, stop and status alike, and a stack must stay stoppable."""
    path = repo_root() / BUNDLE_LEDGER
    if not path.is_file():
        return {}
    try:
        ledger = json.loads(path.read_text())
    except ValueError as exc:
        raise UqsError(f"{BUNDLE_LEDGER} is not JSON ({exc}) - fix or remove it") from None
    if not isinstance(ledger, dict) or not all(isinstance(e, dict) for e in ledger.values()):
        raise UqsError(f"{BUNDLE_LEDGER} is not an object of bundles - fix or remove it")
    if (why := half_installed(ledger)) and why not in _warned:
        _warned.add(why)
        log.warning(why)
    return ledger


#: The half-installed warnings this process has given, so each is given once.
_warned: set[str] = set()


def half_installed(ledger: dict[str, dict], exempt: frozenset[str] = frozenset()) -> str:
    """Why `ledger` cannot be read as the tree's bundles, "" when it can: an
    install stopped part-way leaves its entry `pending` (stack/bundles.py's
    _claim), the old version's jobs and tables beside job files that may
    already be the new ones (STACKA3-3). `runtime prepare` and `deploy build`
    refuse it, so it is never shipped as the old version; the stack's process
    list warns. `exempt`: bundles the caller is reinstalling."""
    names = sorted(n for n, e in ledger.items() if e.get("pending") and n not in exempt)
    if not names:
        return ""
    return (
        f"bundle {', '.join(names)}: its install was stopped part-way ({BUNDLE_LEDGER} "
        "marks it pending), so the tree may hold its new job files under its old "
        "version - run the install again (`uqs job install <its folder>`, or "
        "`uqs runtime prepare` for a runtime's bundle) to finish it"
    )


def runtimes_of(entry: dict) -> list[str]:
    """The runtimes a ledger entry is in: its `runtimes`, or - one written before #852 has
    none - every runtime of all pipelines (profile None)."""
    return entry.get("runtimes", [n for n, r in RUNTIMES.items() if r.profile is None])


def _bundle_split(
    runtime: Runtime, selected: set[str] | None = None
) -> tuple[set[str], set[str], set[str], set[str]]:
    """(procnames of bundles in `runtime`, procnames and tables of those not,
    tables of those in it). `selected`, a deployment set, also takes out a
    bundle none of whose processes it names; None takes out none."""
    included: set[str] = set()
    excluded: set[str] = set()
    excluded_tables: set[str] = set()
    included_tables: set[str] = set()
    for entry in _ledger().values():
        member = runtime.name in runtimes_of(entry)
        procs = {j["procname"] for j in entry.get("jobs", []) if "procname" in j}
        if selected is not None and not procs & selected:
            member = False
        if member:
            included |= procs
            included_tables |= set(entry.get("tables", []))
        else:
            excluded |= procs
            excluded_tables |= set(entry.get("tables", []))
    return included, excluded, excluded_tables, included_tables


def pipeline_procnames(runtime: Runtime) -> set[str] | None:
    """The pipeline processes `runtime` has; None means every one."""
    if not runtime.pipelines:
        return set()
    included, excluded, *_ = _bundle_split(runtime)
    if runtime.profile is None:
        return (profiles._procnames() - excluded) if excluded else None
    if runtime.profile not in profiles.PROFILES:
        raise UqsError(
            f"the {runtime.name} runtime is declared from profile {runtime.profile!r}, "
            f"which does not exist - known profiles are {', '.join(sorted(profiles.PROFILES))}"
        )
    streaming = profiles.closure(
        [*profiles.PROFILES[runtime.profile], *sorted(included)],
        profiles.unfed_inputs([runtime.profile]),
    )
    halves = live_halves(streaming, bounded_workers(streaming))
    # a live half's own bounded twin is the runtime's too (hdb_flow_segment_stats_backfill)
    workers = bounded_workers(streaming | halves)
    return streaming | {d.procname for d in workers} | halves


def has_pipelines(runtime: Runtime) -> bool:
    """Whether `runtime` runs any of this tree's pipelines - not only declares that it may:
    peachq-etl's capture profile holds none. What a needs_pipelines command and
    `runtime diff`'s commands both ask (runtimes#4)."""
    return pipeline_procnames(runtime) != set()


def live_halves(members: set[str], workers: list[Declaration]) -> set[str]:
    """The on-demand streaming jobs that are the live half of one of `workers`,
    and those fed by what a live half publishes.

    A job is when it is not started with the stack, subscribes to a table a worker
    reads from the HDB, and subscribes to nothing the runtime's processes do not
    hold (so it can be fed there). One that subscribes to what such a job publishes
    is as well, and so on: flow_segment_stats1 rolls up flow_segment_live1's rows,
    so the runtime that has the one runs the other (E09). A job already in
    `members` is not repeated.
    """
    inputs, outputs = inputs_by_process(), outputs_by_process()
    held = {t for p in members for t in (*inputs.get(p, ()), *outputs.get(p, ()))}
    fed = {t for d in workers for t in d.reads}
    declarations = [
        d
        for d in read_declarations(repo_root())
        if d.kind is not PipelineKind.BACKFILL
        and not d.start_with_all
        and d.procname not in members
    ]
    found: set[str] = set()
    while True:
        new = {
            d.procname
            for d in declarations
            if d.procname not in found and set(d.subscribe_to) & fed and set(d.subscribe_to) <= held
        }
        if not new:
            return found
        found |= new
        for p in new:
            held |= set(inputs.get(p, ()))
            made = set(outputs.get(p, ()))
            held |= made
            fed |= made


def bounded_workers(members: set[str]) -> list[Declaration]:
    """The bounded workers a runtime whose streaming processes are `members` has.

    A worker is in when it is the declared twin of a job in `members`, or when
    every table it `reads` is one those processes subscribe to or publish: it
    reads only what the runtime holds, so it can run there and nowhere else.
    """
    inputs, outputs = inputs_by_process(), outputs_by_process()
    held = {t for p in members for t in (*inputs.get(p, ()), *outputs.get(p, ()))}
    declarations = read_declarations(repo_root())
    jobs = {d.name: d.procname for d in declarations if d.kind is not PipelineKind.BACKFILL}
    return [
        d
        for d in declarations
        if d.kind is PipelineKind.BACKFILL
        and (jobs.get(d.twin_of) in members or (d.reads and set(d.reads) <= held))
    ]


def plant_tables(runtime: Runtime) -> set[str] | None:
    """This tree's plant tables `runtime`'s schema holds: those its pipeline
    processes read or write. None means every one (plant_tables.q whole)."""
    members = pipeline_procnames(runtime)
    if members is None:
        return None
    if runtime.pipelines and runtime.profile is None:
        # every pipeline but the bundles it does not have: every table but theirs
        from uqs.model import schemas

        return schemas.table_names() - _bundle_split(runtime)[2]
    inputs, outputs = inputs_by_process(), outputs_by_process()
    edges = {t for p in members for t in (*inputs.get(p, ()), *outputs.get(p, ()))}
    # a worker it has writes its dataset, which may be on no streaming edge (flow_segment)
    edges |= {d.dataset for d in bounded_workers(members) if d.dataset}
    # and every table of a bundle it has, as uqf leaves out every table of
    # one it has not: a bounded worker's target is on no streaming edge (#1162)
    return edges | _bundle_split(runtime)[3]


def planted(paths: UqsPaths) -> dict[str, str]:
    """{table: q definition} of the plant tables `paths`' runtime holds: plant_tables.q read
    now (with a bundle's tables), less what a subset runtime leaves out (runtimes#1)."""
    from uqs.model.schemas import definitions_in

    file, held = paths.repo_root / TABLES_FILE, plant_tables(paths.runtime_declaration)
    defined = definitions_in(file.read_text()) if file.is_file() else {}
    return {t: d for t, d in defined.items() if held is None or t in held}
