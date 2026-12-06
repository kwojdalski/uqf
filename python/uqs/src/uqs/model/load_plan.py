"""Which declaration files a process loads: the closure of its own jobs (#902).

src/etl/init.q used to load EVERY declaration in every process. A declaration
asks the plant for its tables at load time (`.qetl.plant.columns[`quote;...]`),
so one job whose table a deployment's schema lacks stopped every unrelated
process from starting - a sidecar against a managed TorQ schema without
`quote` could not load because the demo's market_data job needed it.

So a process may name what it runs, and loads only that: its declarations,
plus everything they reach - the sources and transforms they use, the peer
jobs whose helpers they call (superbook calls market_data's), the reactions
on what their BOUNDED WORKERS fill (only a worker's published window fires
one, and registering one needs that worker loaded; a streaming job writing the
same dataset pulls in none, #3324) - closed transitively. A reaction file
holding an `on_worker` reaction is listed in `.qetl.load.plain_q` too: it
runs in plain q only, so a TorQ process leaves it out of its load. With no selection the whole
tree still loads, which is what tests and the docs tooling want.

READ AS TEXT, like the registry (model/declarations.py): resolving what a
process needs must not run the declarations whose failure this exists to
avoid. A reference is any of

  - `.qpipe.job.<name>`, `.qpipe.source.<name>` or `.qpipe.transform.<name>`
    (a shared transform's namespace, #884), outside a comment;
    - its helper namespace is a kind of its own, `transform_ns`: a job may
      register transform `<name>` while `.qpipe.transform.<name>.*` lives in another
      file, and one key for both hid that file (#2177);
  - `.qetl.transform.apply[`X` (and its variants), or a declared `transform`;
    `.qetl.transform.define` and `.qetl.transform.passthrough` register one;
  - `.qetl.job.stream.normalizer.normalize[`X` or
    `.qetl.job.stream.rolling.series[`X` (and their variants): the live job
    `X`, whose registration a bounded twin computes through;
  - a worker's declared `source`;
  - a Kafka topic declaration's mapping,
    `.qetl.kafka.topic.define[`topic;`mapping`output!(`transform;`table)]`
    (#1481): the job whose file holds it reaches the transform, so a decoder
    process that loads only its own closure has its topics' mappings;
  - a declared `upstream`, `.qpipe.<kind>.<name>.upstream:`worker` (one
    symbol or several, `` `a`b ``): the worker whose coverage a declaration
    reads by name (#3314). A symbol is otherwise invisible here, so the twin
    hdb_flow_segment_stats_backfill loaded without hdb_flow_segment_backfill
    and its complete_through found nothing covered, every run. Followed for a
    job's or a process's closure, not a source check's: the worker is a run's
    need, and a source check runs no worker (#902);

and it resolves to the file that defines that name. A reference nothing defines is
someone else's (a library namespace) and is ignored. Over-including is safe;
the closure only has to be a superset of what the load needs, never the whole
tree.

The order is init.q's: sources, transforms, workers, streaming, reactions,
each alphabetical - so a selected load is the full load with files left out,
and every within-directory rule init.q states still holds: init.q's own
.qetl.load.sort puts a file after the peers .qetl.load.after says it reads at
load time, for both loads (#3155), and those peers are references here, so the
closure always holds them.

scripts/generate/operational_docs.py writes this down as
src/etl/generated/load_plan.q, which init.q reads; CI holds the two equal.
"""

from __future__ import annotations

import re
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from pathlib import Path

from uqs.model.declaration_files import declaration_paths
from uqs.model.declarations import (
    declaration_calls,
    declared_outputs,
    reaction_calls,
    read_file_text,
    symbols,
)
from uqs.model.kinds import BOUNDED_DEFINE
from uqs.model.q_source import strip_q_comments
from uqs.paths import UqsError

#: init.q's directory order, which is load-bearing (see its header).
DIRS = ("sources", "transforms", "workers", "streaming", "reactions")
ETL = Path("src") / "etl"
PLAN_FILE = ETL / "generated" / "load_plan.q"

#: A declaration file defines its namespace by writing names in it from the root
#: (`.qpipe.job.demo_deals_backfill.quality_check:{...}`), never by opening it
#: with `\\d` (#1411): the first segment after the kind is the namespace.
_NAMESPACE = re.compile(
    r"^\.qpipe\.(job|source|transform)\.(\w+)\.[A-Za-z_][\w.]*\s*::?", re.MULTILINE
)
#: The old spelling, still read so a site's own declaration written as
#: `\\d .qpipe.job.<name>` loads on KDB-X: this tree writes none.
_NAMESPACE_BLOCK = re.compile(r"^\\d\s+\.qpipe\.(job|source|transform)\.(\w+)\s*$", re.MULTILINE)
_QPIPE_REF = re.compile(r"\.qpipe\.(job|source|transform)\.([a-zA-Z_]\w*)")
#: Every verb that puts a transform in the registry: `passthrough` registers
#: through `define`, and a file using it defines that transform (#2177).
_TRANSFORM_DEF = re.compile(r"\.qetl\.transform\.(?:define|passthrough)\[\s*`(\w+)")
_TRANSFORM_USE = re.compile(r"\.qetl\.transform\.\w+\[\s*`(\w+)")
#: A call naming a normalizer or rolling job by its name
#: (`.qetl.job.stream.normalizer.normalize[`X;...]`,
#: `.qetl.job.stream.rolling.series[`X;...]`): a bounded twin that computes
#: through the live job's registration needs that job's declaration.
_JOB_USE = re.compile(r"\.qetl\.job\.stream\.(?:normalizer|rolling)\.\w+\[\s*`(\w+)")
#: A declaration naming, by symbol, a worker whose coverage it reads (#3314):
#: `.qpipe.source.hdb_flow_segment_stats.upstream:`hdb_flow_segment_backfill`.
_UPSTREAM = re.compile(
    r"^\.qpipe\.(?:job|source|transform)\.\w+\.upstream\s*::?\s*((?:`\w+)+)", re.MULTILINE
)
_SOURCE_DEF = re.compile(r"\.qetl\.source\.define\[\s*`(\w+)")
#: A topic declaration as the one shape the plan can read: a literal topic, and
#: `mapping` the first key, so the first value is the transform it maps through.
_TOPIC_DEF = re.compile(
    r"\.qetl\.kafka\.topic\.define\[\s*`(?P<topic>[\w.\-]+)\s*;"
    r"\s*`mapping(?:`\w+)*!\(\s*`(?P<mapping>\w+)"
)
_TOPIC_ANY = re.compile(r"\.qetl\.kafka\.topic\.define\[")


@dataclass(frozen=True)
class FileFacts:
    """What one declaration file defines and refers to, as `kind:name` keys."""

    path: str
    defines: frozenset[str]
    refers: frozenset[str]
    #: the jobs (and workers) it declares, and the process each runs in
    jobs: tuple[tuple[str, str], ...]
    #: the datasets this file's jobs write, which a reaction may watch
    writes: frozenset[str]
    #: for a reaction file, the datasets it watches
    watches: frozenset[str]
    #: the Kafka topics it declares, each owned by the one job the file declares
    topics: tuple[str, ...] = ()
    #: the sources and transforms it REGISTERS: a transform's namespace
    #: (its helpers under one name) is a `transform_ns` key in `defines`, but
    #: only `.qetl.transform.define` or `passthrough` puts a transform in the
    #: registry (#1545, #2177)
    registers: frozenset[str] = frozenset()
    #: the workers it names under `upstream`, whose coverage a run reads (#3314)
    upstream: frozenset[str] = frozenset()
    #: the datasets its BOUNDED WORKERS write: only a worker's published window
    #: fires a reaction (.qetl.job.bounded.do_window), so only these pull a
    #: reaction in - and registering one needs such a worker loaded (#3324)
    fills: frozenset[str] = frozenset()
    #: what its `on_writing` reactions declare they write
    reaction_writes: frozenset[str] = frozenset()
    #: it registers an `on_worker` reaction, which runs only in plain q: a TorQ
    #: process leaves the file out of its load (.qetl.load.plain_q, #3324)
    plain_q: bool = False


def declaration_files(root: Path) -> list[str]:
    """Every declaration file, relative to `root`, in init.q's load order."""
    found = []
    for d in DIRS:
        found += [p.relative_to(root).as_posix() for p in declaration_paths(root / ETL / d)]
    return found


def _ns(kind: str) -> str:
    """The key kind of a `.qpipe.<kind>.<name>` namespace. A transform's
    helper namespace is not the registered transform of the same name: a job
    may register `exec_bars` in its own file and call the helpers
    `.qpipe.transform.exec_bars.*` from another, so the two keys must differ
    or the registration hides the reference to the helpers' file (#2177)."""
    return "transform_ns" if kind == "transform" else kind


def facts(rel: str, text: str) -> FileFacts:
    """What `text` (the file at `rel`) defines and refers to."""
    code = strip_q_comments(text)
    defines = {f"{_ns(k)}:{n}" for k, n in _NAMESPACE.findall(code)}
    defines |= {f"{_ns(k)}:{n}" for k, n in _NAMESPACE_BLOCK.findall(code)}
    registers = {f"transform:{n}" for n in _TRANSFORM_DEF.findall(code)}
    registers |= {f"source:{n}" for n in _SOURCE_DEF.findall(code)}
    defines |= registers
    registers |= {k for k in defines if k.startswith("source:")}
    refers = {f"{_ns(k)}:{n}" for k, n in _QPIPE_REF.findall(code)}
    refers |= {f"transform:{n}" for n in _TRANSFORM_USE.findall(code)}
    refers |= {f"job:{n}" for n in _JOB_USE.findall(code)}
    jobs, writes, fills = [], set(), set()
    for fn, name, fields in declaration_calls(text):
        defines.add(f"job:{name}")
        for key, kind in (("source", "source"), ("transform", "transform")):
            refers |= {f"{kind}:{s}" for s in symbols(fields.get(key, ""))}
        writes |= set(declared_outputs(fields, name))
        if fn.lstrip(".") == BOUNDED_DEFINE:
            fills |= set(declared_outputs(fields, name))
    for d in read_file_text(text, Path(rel)):
        jobs.append((d.name, d.procname))
    reactions = reaction_calls(text)
    watches = {r.dataset for r in reactions}
    defines |= {f"job:{r.name}" for r in reactions if not r.worker}
    # an on_worker reaction runs a worker another file declares (#2848)
    refers |= {f"job:{r.worker}" for r in reactions if r.worker}
    topics = _topics(rel, code, jobs)
    upstream = {f"job:{n}" for m in _UPSTREAM.findall(code) for n in symbols(m)}
    refers |= {f"transform:{m.group('mapping')}" for m in _TOPIC_DEF.finditer(code)}
    return FileFacts(
        rel,
        frozenset(defines),
        frozenset(refers - defines),
        tuple(jobs),
        frozenset(writes),
        frozenset(watches),
        topics,
        frozenset(registers),
        frozenset(upstream - defines),
        frozenset(fills),
        frozenset(o for r in reactions for o in r.outputs),
        any(r.worker for r in reactions),
    )


def _topics(rel: str, code: str, jobs: list[tuple[str, str]]) -> tuple[str, ...]:
    """The topics `code` declares. Each must be a literal the plan can read and
    sit in a file of exactly one job: a topic is owned by one decoder."""
    found = [m.group("topic") for m in _TOPIC_DEF.finditer(code)]
    if len(_TOPIC_ANY.findall(code)) != len(found):
        raise UqsError(
            f"{rel}: a .qetl.kafka.topic.define must read "
            "define[`topic;`mapping`output!(`transform;`table)] - a literal topic, mapping first"
        )
    if found and len(jobs) != 1:
        raise UqsError(
            f"{rel}: declares topic(s) {', '.join(found)} in a file of {len(jobs)} jobs - "
            "a topic belongs to exactly one decoder job, so its file declares exactly one"
        )
    return tuple(found)


def read_facts(root: Path, extra: Mapping[str, str] | None = None) -> list[FileFacts]:
    """Every declaration file's facts, in load order. `extra` (relative path ->
    q) stands in for files on disk, or adds them."""
    texts = {rel: (root / rel).read_text(encoding="utf-8") for rel in declaration_files(root)}
    texts.update(extra or {})
    order = {d: i for i, d in enumerate(DIRS)}
    rels = sorted(texts, key=lambda r: (order.get(Path(r).parent.name, len(DIRS)), r))
    return [facts(rel, texts[rel]) for rel in rels]


class LoadPlan:
    """The closure of each job and each process over the declaration files."""

    def __init__(self, files: Iterable[FileFacts]):
        self.files = list(files)
        self._order = {f.path: i for i, f in enumerate(self.files)}
        self._definer: dict[str, str] = {}
        registered: dict[str, str] = {}
        for f in self.files:
            for key in f.defines:
                # Two files defining one name (a transform declared twice) both
                # count; the first in load order is the one a reference needs.
                self._definer.setdefault(key, f.path)
            for key in sorted(f.registers):
                # q upserts a source or transform of an existing name, so the
                # LAST file to load wins a full load while a selected load
                # gets whichever file it reaches (#1545). Refused, not ranked.
                if key in registered:
                    kind, name = key.split(":", 1)
                    raise UqsError(
                        f"{kind} {name} is defined by both {registered[key]} and {f.path} - "
                        "q would silently keep one, and which depends on what loads"
                    )
                registered[key] = f.path
        self.jobs: dict[str, str] = {}
        self.procs: dict[str, list[str]] = {}
        #: each source and the file declaring it - what a source check loads
        self.sources: dict[str, str] = {
            key.split(":", 1)[1]: path
            for key, path in self._definer.items()
            if key.startswith("source:")
        }
        #: each Kafka topic and the one job that decodes it (#1481)
        self.topics: dict[str, str] = {}
        for f in self.files:
            for name, procname in f.jobs:
                # q keeps the last declaration of a name (#2851): refused for the
                # reason a source or transform declared twice is (#1545).
                if name in self.jobs and self.jobs[name] != f.path:
                    raise UqsError(
                        f"job {name} is declared by both {self.jobs[name]} and {f.path} - "
                        "q would silently keep one, and which depends on what loads"
                    )
                self.jobs[name] = f.path
                self.procs.setdefault(procname, []).append(name)
            for topic in f.topics:
                if topic in self.topics:
                    raise UqsError(
                        f"kafka topic {topic} is declared by both {self.topics[topic]} and "
                        f"{f.jobs[0][0]} - two decoders would both handle (or both dead-letter) "
                        "its records"
                    )
                self.topics[topic] = f.jobs[0][0]

    def _deps(self, f: FileFacts, upstream: bool = True) -> set[str]:
        found = {self._definer[k] for k in f.refers if k in self._definer}
        if upstream:
            found |= {self._definer[k] for k in f.upstream if k in self._definer}
        # A reaction runs inside the process of the bounded worker that fills
        # what it watches - never a streaming job's, which fires none and lacks
        # the worker its registration requires (.qetl.reaction.require_fillable):
        # pulled into a live job writing a twin's dataset, it stopped that job
        # loading (#3324).
        found |= {r.path for r in self.files if r.watches & f.fills}
        return found - {f.path}

    def closure(self, paths: Iterable[str], upstream: bool = True) -> list[str]:
        """`paths` and everything they reach, in load order; the workers named
        under `upstream` too unless `upstream` is false."""
        by_path = {f.path: f for f in self.files}
        seen: set[str] = set()
        todo = list(paths)
        while todo:
            p = todo.pop()
            if p in seen:
                continue
            seen.add(p)
            todo += sorted(self._deps(by_path[p], upstream) - seen)
        return sorted(seen, key=self._order.__getitem__)

    def for_job(self, name: str) -> list[str]:
        return self.closure([self.jobs[name]])

    def for_source(self, name: str) -> list[str]:
        """A source's file and what it reaches: all `uqs config sources check`
        loads, so an unrelated job whose plant table is absent cannot stop it."""
        return self.closure([self.sources[name]], upstream=False)

    def for_proc(self, procname: str) -> list[str]:
        return self.closure(self.jobs[j] for j in self.procs[procname])

    def producers(self, dataset: str) -> list[str]:
        """The jobs that write `dataset` - each file writing it, every job that
        file declares - and, for a reaction declaring it writes `dataset`, the
        bounded workers filling what that reaction watches, whose closure loads
        it. What a tool reading one dataset selects (#3324): over-including is
        safe, and a dataset nothing writes selects no job at all."""
        names: set[str] = set()
        for f in self.files:
            if dataset in f.writes:
                names |= {n for n, _ in f.jobs}
            if dataset in f.reaction_writes:
                names |= {n for g in self.files if g.fills & f.watches for n, _ in g.jobs}
        return sorted(names)

    def select(self, names: Iterable[str]) -> list[str]:
        """The files a process naming `names` (procnames or job names) loads;
        none for no names - the infrastructure-only selection."""
        paths: list[str] = []
        unknown = []
        for n in names:
            if n in self.procs:
                paths += [self.jobs[j] for j in self.procs[n]]
            elif n in self.jobs:
                paths.append(self.jobs[n])
            else:
                unknown.append(n)
        if unknown:
            raise UqsError(
                f"no declared job or process named {', '.join(unknown)} - "
                f"the load plan knows {len(self.jobs)} job(s) under src/etl"
            )
        return self.closure(paths)


def load_plan(root: Path, extra: Mapping[str, str] | None = None) -> LoadPlan:
    return LoadPlan(read_facts(root, extra))


_NAME = re.compile(r"[A-Za-z_]\w*")


def selected_tree(names: Iterable[str]) -> tuple[str, ...]:
    """The q lines that load the tree selectively, as a process does: src/init.q,
    `.qetl.load.only` set to `names` (jobs or processes; none is the
    infrastructure-only selection), then src/etl/init.q. A tool's child q
    loading the whole tree died on any job whose table the site's schema lacks,
    whatever it was asked about (#3324); it loads what it asks about instead.

    @raise UqsError for a name q would read as something other than a symbol
    """
    names = list(names)
    bad = [n for n in names if not _NAME.fullmatch(n)]
    if bad:
        raise UqsError(f"{bad[0]!r} is not a job or process name")
    only = "(),`" + "`".join(names) if names else "`symbol$()"
    return ("\\l src/init.q", f".qetl.load.only:{only};", "\\l src/etl/init.q")


def _q_strings(paths: list[str]) -> str:
    body = ";".join(f'"{p}"' for p in paths)
    return f"enlist {body}" if len(paths) == 1 else f"({body})" if paths else "()"


def render(plan: LoadPlan) -> str:
    """The plan as q: every file in load order, and each job's and process's
    files, and the jobs each file declares (for a load error to name)."""
    lines = [
        "/ GENERATED BY scripts/generate/operational_docs.py - DO NOT EDIT.",
        "/ .",
        "/ Each job's and each process's declaration files, closed over what they",
        "/ use (python/uqs/src/uqs/model/load_plan.py, #902), in src/etl/init.q's",
        "/ load order. init.q loads only these when a process names what it runs;",
        "/ the whole tree otherwise (src/etl/core/declaration_load.q).",
        "",
        f".qetl.load.order:{_q_strings([f.path for f in plan.files])}",
        ".qetl.load.declares:(`symbol$())!()",
    ]
    for f in plan.files:
        if f.jobs:
            names = "".join(f"`{n}" for n, _ in f.jobs)
            value = names if len(f.jobs) > 1 else f"enlist {names}"
            lines.append(f'.qetl.load.declares[`$"{f.path}"]:{value}')
    lines.append(".qetl.load.jobs:(`symbol$())!()")
    for name in sorted(plan.jobs):
        lines.append(f".qetl.load.jobs[`{name}]:{_q_strings(plan.for_job(name))}")
    lines.append(".qetl.load.procs:(`symbol$())!()")
    for proc in sorted(plan.procs):
        lines.append(f".qetl.load.procs[`{proc}]:{_q_strings(plan.for_proc(proc))}")
    lines.append(".qetl.load.sources:(`symbol$())!()")
    for name in sorted(plan.sources):
        lines.append(f".qetl.load.sources[`{name}]:{_q_strings(plan.for_source(name))}")
    plain = [f.path for f in plan.files if f.plain_q]
    lines.append(f".qetl.load.plain_q:{_q_strings(plain)}")
    lines.append(".qetl.load.topics:(`symbol$())!`symbol$()")
    for topic in sorted(plan.topics):
        lines.append(f'.qetl.load.topics[`$"{topic}"]:`{plan.topics[topic]}')
    return "\n".join(lines) + "\n"
