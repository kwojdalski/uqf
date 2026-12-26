"""The process registry: one Pipeline per uqf process, DERIVED from q.

A process is declared where its code is. Every streaming job
(`.qetl.job.stream.define`/`.qetl.job.stream.normalize` under src/etl/streaming/) and every
bounded worker (`.qetl.job.bounded.define` under src/etl/workers/) names the process that
runs it, the tables it reads and writes, whether it starts with the stack and
why - see model/declarations.py. This module turns those declarations into
Pipelines; model/pipelines.py derives the rows, offsets and constants.

Adding a job is adding its q file. There is no entry to write here: this was
a hand-kept tuple restating every declaration, which made each new job two
edits in two languages, and a job whose entry was forgotten a declaration no
process ran.

Two things are not read from a declaration:

* NON_JOB_PIPELINES - processes that are not a job at all (tap1 is a
  diagnostic subscriber with its own script), so there is no q to read.
* Ports. A port has to survive processes being added around it, which no
  order over files can promise, so each process's offset is remembered in
  scripts/processes/process_ports.csv - generated and append-only, like a
  lockfile, and the lock is the only place a port comes from: a process
  not yet in it is allocated the next free offset here, and
  operational_docs.py writes that down.
"""

from __future__ import annotations

import csv
import threading
from collections.abc import Iterable, Iterator, Sequence
from dataclasses import replace
from itertools import pairwise
from pathlib import Path

from uqs.model.declaration_files import declaration_paths
from uqs.model.declarations import Declaration, reaction_calls, read_declarations
from uqs.model.pipeline import (
    BACKFILL_RUNNER_SCRIPT,
    FROM_DECLARATION,
    STREAM_RUNNER_SCRIPT,
    Pipeline,
    PipelineKind,
)
from uqs.model.pipeline_edges import _stream_edge_cache
from uqs.paths import (
    PROCESS_PORTS_FILE,
    REACTION_DIR,
    STREAM_DIR,
    WORKER_DIR,
    UqsError,
    repo_root,
)
from uqs.runtimes import DEFAULT_RUNTIME, RUNTIMES

#: The default runtime's base port. Every other default is that runtime's
#: own `base_port`: a `base_port=None` resolves through
#: Runtime.resolve_base_port, for the runtime the paths were built for.
DEFAULT_BASE_PORT = RUNTIMES[DEFAULT_RUNTIME].base_port

#: Processes that run no declared job, so nothing in q describes them.
NON_JOB_PIPELINES: tuple[Pipeline, ...] = (
    Pipeline(
        procname="tap1",
        script="processes/torq_tap.q",
        kind=PipelineKind.ETL,
        subscribes_dynamic=True,
        startwithall="0",
        extras="-tables quote wide_orderbook",
        note="diagnostic subscriber - started on demand, not with the whole stack",
    ),
)


#: The starter pack's own processes, which the stack starts beside every job.
VENDORED_PROCESSES = Path("lib") / "torq-finance-starter-pack" / "appconfig" / "process.csv"


def _vendored_csv(root: Path) -> Path | None:
    """`root`'s copy of the starter pack's process.csv, or, for a partial tree (a
    scaffold's scratch view), the one uqs was installed from - the same fallback
    scaffold/write.py's converter takes."""
    return next((b / VENDORED_PROCESSES for b in (root, repo_root())
                 if (b / VENDORED_PROCESSES).is_file()), None)  # fmt: skip


def vendored_procnames(root: Path) -> frozenset[str]:
    """The procnames the vendored TorQ stack runs (#2823)."""
    path = _vendored_csv(root)
    if path is None:
        return frozenset()
    with path.open(newline="") as f:
        return frozenset(row["procname"] for row in csv.DictReader(f))


def process_csv_cells(root: Path, declarations: Iterable[Declaration]) -> set[str]:
    """Every cell process.csv will hold besides a procname: the vendored rows' values and
    every column's name, and the rows `declarations` and NON_JOB_PIPELINES generate. A
    new process name equal to one of them matches several lines of the file (#3519)."""
    from uqs.model.pipelines import PROCESS_CSV_FIELDS

    cells = set(PROCESS_CSV_FIELDS) | {"localhost", "q", "0", "1"}
    if (path := _vendored_csv(root)) is not None:
        with path.open(newline="") as f:
            reader = csv.DictReader(f)
            cells.update(reader.fieldnames or ())
            for row in reader:
                cells.update(v for k, v in row.items() if k != "procname" and v)
    for p in [_pipeline(d, (), 0) for d in declarations] + list(NON_JOB_PIPELINES):
        cells.update(
            (p.proctype, p.startwithall, p.access_list, p.localtime, p.load_column(), p.extras)
        )
    return cells


def refuse_taken(new: Iterable[Declaration], existing: Iterable[Declaration], root: Path) -> None:
    """Refuse a declaration whose job name or procname is already taken.

    THE one rule, asked by every writer - `uqs job new` into the tree or a
    bundle, real or dry run, and the bundle installer - so none admits what
    another refuses (#2824, #2835). A job name is one namespace,
    `.qpipe.job.<name>`, across kinds (#2500); a procname is one process
    (#1572), and is taken if a declaration in `existing` claims it, tap1-like
    NON_JOB_PIPELINES run it, or the vendored TorQ stack does (#2823). A procname
    may not be another job's name, nor a job name another's procname (#3348). Each of
    `new` is checked against the others too. And a new process must have a
    port: one whose offset would leave this runtime's span is refused (#2949). A
    procname that is also another cell of process.csv - a proctype, host, flag or
    column - is refused as `uqs config set` refuses it: torq.sh finds a process's row
    by searching for its name between commas (#3244, #3519).
    """
    names = {d.name: d.kind.value for d in existing}
    # A reaction is `.qpipe.job.<name>` too, with no declaration of its own
    # kind: a streaming job or worker named like one replaced its handler (MODSCAF-13).
    for path in declaration_paths(root / REACTION_DIR):
        names |= {r.name: "reaction" for r in reaction_calls(path.read_text())}
    vendored = vendored_procnames(root)
    existing = list(existing)
    cells = process_csv_cells(root, [*existing, *new])
    taken = {p: f"the vendored TorQ stack ({VENDORED_PROCESSES})" for p in vendored}
    taken |= {p.procname: p.procname for p in NON_JOB_PIPELINES}
    taken |= {d.procname: d.name for d in existing}
    for d in new:
        if d.name in names:
            raise UqsError(
                f"a job called {d.name!r} already exists (a {names[d.name]} job), and every job "
                f"shares one namespace (.qpipe.job.{d.name}) - pick another name"
            )
        if d.procname in taken:
            raise UqsError(
                f"{d.name} would run as {d.procname}, which {taken[d.procname]} already runs - "
                "one process runs one job: pick another --proc"
            )
        # A selected load (.qetl.load.files) reads a name as a procname first and
        # a job name second, so a procname that is another job's name - or a job
        # named like another's procname - took over that job's load (#3348).
        if d.procname in names:
            raise UqsError(
                f"{d.name} would run as {d.procname}, which is the name of a {names[d.procname]} "
                "job - a selected load would load this job in its place: pick another --proc"
            )
        if d.name in taken:
            raise UqsError(
                f"a job called {d.name!r} would share its name with process {d.name}, which "
                f"{taken[d.name]} runs - a selected load would load that job in its place: "
                "pick another name"
            )
        if d.procname in cells:
            raise UqsError(
                f"{d.name} would run as {d.procname}, which is also a value or column of "
                "process.csv, and torq.sh finds a process's row by searching for its name "
                "between commas - pick another --proc, one nothing else in the file uses"
            )
        names[d.name] = d.kind.value
        taken[d.procname] = d.name
    _refuse_past_port_span([p for p in taken if p not in vendored], root)


def _refuse_past_port_span(procnames: list[str], root: Path) -> None:
    """Refuse when a process would be given an offset at or past PORT_SPAN -
    a port of the next runtime's span. The lock is append-only and retired
    rows keep their offsets, so the span runs out and stays out (#2949).

    A tree with no lock (a bundle's own directory) has no offsets to give:
    the install that lands the job in the tree asks again."""
    if not (root / PROCESS_PORTS_FILE).is_file():
        return
    offsets = allocate_offsets(procnames, read_port_lock(root))
    if over := sorted((o, p) for p, o in offsets.items() if o >= PORT_SPAN):
        offset, procname = over[0]
        raise UqsError(
            f"{procname} would get port offset {offset}, but each runtime's ports span only "
            f"{PORT_SPAN} offsets (the gap between base ports in runtimes.py), so it would "
            f"listen on the next runtime's ports. Every offset below {PORT_SPAN} is taken in "
            f"{PROCESS_PORTS_FILE}, retired rows included - widen the runtimes' base-port gap first"
        )


def read_port_lock(root: Path) -> dict[str, int]:
    """procname -> offset, from the lock file.

    Refuses a missing or empty lock rather than allocating from nothing: the
    lock is committed, and a registry built without it would renumber every
    process - the one thing it exists to prevent.
    """
    path = root / PROCESS_PORTS_FILE
    if not path.is_file():
        raise FileNotFoundError(f"{PROCESS_PORTS_FILE} is missing - it is committed; restore it")
    rows = (line for line in path.read_text().splitlines() if not line.startswith("#"))
    entries = [(row["procname"], int(row["offset"])) for row in csv.DictReader(rows)]
    if repeated := sorted({n for n, _ in entries if [m for m, _ in entries].count(n) > 1}):
        raise ValueError(
            f"{PROCESS_PORTS_FILE} lists {', '.join(repeated)} more than once - one row per "
            "process: the later row would replace the earlier and its offset could be reused"
        )
    locked = dict(entries)
    if not locked:
        raise ValueError(f"{PROCESS_PORTS_FILE} holds no processes - restore it from git")
    return locked


#: How many offsets one runtime's ports hold: the smallest gap between two
#: runtimes' base ports. An offset at or past it is a port of the next
#: runtime's span, which `uqs` promises is clear of every other's (#761).
_BASE_PORTS = sorted(runtime.base_port for runtime in RUNTIMES.values())
PORT_SPAN = min(b - a for a, b in pairwise(_BASE_PORTS))


def allocate_offsets(procnames: list[str], locked: dict[str, int]) -> dict[str, int]:
    """Every procname's offset: its locked one, or the next free after ALL
    locked offsets - retired ones included, so an offset is never reused.
    New names are allocated in sorted order, so two added at once land the
    same way on every machine.

    No ceiling here: PIPELINES is built with it at import, so a refusal would
    stop every command, `uqs job remove` too. Writers ask refuse_taken, which
    refuses an offset past PORT_SPAN before a file is written (#2949)."""
    offsets = {name: locked[name] for name in procnames if name in locked}
    nxt = max(locked.values()) + 1
    for name in sorted(set(procnames) - set(locked)):
        offsets[name] = nxt
        nxt += 1
    return offsets


_PORT_LOCK_HEADER = """\
# GENERATED by scripts/generate/operational_docs.py - do not edit.
# Every uqf process's port, as {KDBBASEPORT}+offset. APPEND-ONLY: a process
# keeps its offset for as long as this file exists, and a retired one keeps
# its row so the offset is never handed to anything else. The processes
# themselves are read from their q declarations; this file only remembers
# where each one was put, which nothing in the tree could derive.
procname,offset
"""


def render_port_lock(locked: dict[str, int], offsets: dict[str, int]) -> str:
    """The lock file: every row it already had, plus every process it lacked,
    in offset order. Rows are never dropped - see the header it writes."""
    merged = {**offsets, **locked}
    rows = sorted(merged.items(), key=lambda item: (item[1], item[0]))
    return _PORT_LOCK_HEADER + "".join(f"{name},{offset}\n" for name, offset in rows)


def _sole_publishes(declarations: list[Declaration]) -> dict[str, tuple[str, ...]]:
    """procname -> the tables it publishes that no other job does.

    Half of ownership - what processes.md's "owns" column shows and where a
    pipeline's `schema` comes from: a table this tree defines that no other
    job publishes. Which of these the tree DEFINES is q's answer, read from
    the schema metadata only when ownership is asked (Pipeline.owned_table),
    so building the registry - which every uqs command does - needs none
    (#1781). A job publishing onto the vendored `quote` owns nothing; one
    sharing `config_change` still owns its own table; one with two tables of
    its own owns neither, which is how the registry has always described those.
    """
    publishers: dict[str, int] = {}
    for d in declarations:
        for table in d.publishes:
            publishers[table] = publishers.get(table, 0) + 1
    return {d.procname: tuple(t for t in d.publishes if publishers[t] == 1) for d in declarations}


def _pipeline(d: Declaration, sole: tuple[str, ...], offset: int) -> Pipeline:
    if d.kind is PipelineKind.BACKFILL:
        return Pipeline(
            procname=d.procname,
            script=BACKFILL_RUNNER_SCRIPT,
            kind=d.kind,
            # .qtorq.reload_hdb: a backfill writes into the HDB, then tells it.
            loads_qtorq=True,
            worker=d.name,
            source=d.source or None,
            dataset=d.dataset or None,
            default_version=d.source_version or None,
            startwithall="0",
            offset=offset,
            note=d.note,
        )
    return Pipeline(
        procname=d.procname,
        script=STREAM_RUNNER_SCRIPT,
        kind=d.kind,
        loads_qtorq=True,
        sole_publisher_of=sole,
        # Deferred rather than copied: the edges are resolved from the same
        # declaration by pipeline_edges, which RAISES when there is none to
        # read - the guard against a pipeline resolving to no tables (#288).
        subscribe_to=FROM_DECLARATION,
        publishes=FROM_DECLARATION,
        startwithall="1" if d.start_with_all else "0",
        offset=offset,
        note=d.note,
    )


def build_pipelines(root: Path) -> tuple[Pipeline, ...]:
    """Every uqf process, in port order."""
    declarations = read_declarations(root)
    names = [d.procname for d in declarations] + [p.procname for p in NON_JOB_PIPELINES]
    duplicates = sorted({n for n in names if names.count(n) > 1})
    if duplicates:
        raise ValueError(f"procnames claimed more than once: {duplicates}")
    if vendored := sorted(set(names) & vendored_procnames(root)):
        raise ValueError(f"procnames the vendored TorQ stack already runs: {vendored}")
    offsets = allocate_offsets(names, read_port_lock(root))
    sole = _sole_publishes(declarations)
    built = [_pipeline(d, sole[d.procname], offsets[d.procname]) for d in declarations]
    built += [replace(p, offset=offsets[p.procname]) for p in NON_JOB_PIPELINES]
    return tuple(sorted(built, key=lambda p: p.offset or 0))


class _Registry(Sequence[Pipeline]):
    """The uqf processes as last read. One object, which every module holds under its own name,
    so a `refresh` reaches them all; iterating it is over one reading, whatever comes meanwhile."""

    def __init__(self, held: tuple[Pipeline, ...]) -> None:
        self.held = held
        self.read_at: object = None

    def __iter__(self) -> Iterator[Pipeline]:
        return iter(self.held)

    def __len__(self) -> int:
        return len(self.held)

    def __getitem__(self, at):
        return self.held[at]


PIPELINES = _Registry(build_pipelines(repo_root()))
_REFRESH = threading.Lock()


def _read_at(root: Path) -> list[tuple[Path, int, int]]:
    """What the declarations and the port lock are on disk: changed when any of them is."""
    files = [p for d in (STREAM_DIR, WORKER_DIR) for p in declaration_paths(root / d)]
    return [
        (p, s.st_mtime_ns, s.st_size) for p in (*files, root / PROCESS_PORTS_FILE)
        for s in [p.stat()]
    ]  # fmt: skip


def refresh() -> None:
    """Read the declarations again if one changed, for a process that outlives a change of the
    tree - the web API: composing process.csv from those it started with drops every job added
    since. PIPELINES is as it was when this raises.

    @raise UqsError when they cannot be read whole: the tree is in the middle of a change"""
    root = repo_root()
    with _REFRESH:
        try:
            if (now := _read_at(root)) == PIPELINES.read_at:
                return
            built = build_pipelines(root)
            settled = _read_at(root) == now and len(built) > len(NON_JOB_PIPELINES)
        except (OSError, ValueError, UqsError) as exc:
            raise UqsError(f"the job declarations of {root} cannot be read: {exc}") from None
        if not settled:
            raise UqsError(f"the job declarations of {root} are being changed - try again")
        PIPELINES.held, PIPELINES.read_at = built, now
        _stream_edge_cache.cache_clear()
