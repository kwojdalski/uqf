"""Every ETL job the tree declares, as rows: what `uqs job list` shows.

The process table (`uqs process list`) answers "what runs where"; this
answers "what jobs are there": each streaming job, normalizer and bounded
worker, read from its own q declaration - the same files the process
registry is built from, so the two cannot disagree about which jobs exist -
and each reaction, which has no process of its own and is listed with the
processes that publish what it watches.

`state` says whether a job is still a scaffold, by the rule `uqs job remove`
acts on without --override even-if-edited (`still_scaffold`): a marker other
than the prose ones, and its stub unwritten. Any marker at all was the rule
here, so a job remove refused as written was listed as a scaffold (#3402).
One case is left on purpose (MODSCAF3-6): a `--transform` job carries no
marker, and remove proves it untouched by comparing it with the scaffold's own
templates (scaffold/remove_policy.transform_untouched), which this layer may not
import. So it lists as `written` though remove would take it out. That errs
toward calling a job written, never toward calling a written job a scaffold.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any

from uqs.cells import Shown
from uqs.model.declaration_files import declaration_paths
from uqs.model.declarations import (
    declaration_calls,
    declared_outputs,
    reaction_calls,
    read_file_text,
    symbols,
)
from uqs.model.kinds import LISTED_KIND, REACTION
from uqs.model.pipeline import PipelineKind
from uqs.model.producers import BOUNDED, processes_by_table
from uqs.model.runtime_members import pipeline_procnames
from uqs.paths import REACTION_DIR, SOURCE_DIR, STREAM_DIR, WORKER_DIR, UqsError
from uqs.runtimes import DEFAULT_RUNTIME, Runtime

#: The marker `uqs job new` writes into every placeholder.
SCAFFOLD_MARKER = "SCAFFOLDED"
#: The markers a WRITTEN file keeps: a one-line description and a note are
#: prose left to fill in, not code, so a file whose only markers are these
#: has been written - the handler done, the header not (MODSCAF-3).
_PROSE = re.compile(r"SCAFFOLDED: (?:<one line|say why|bounded - say what|why losing)")
#: A generated stub, and the comment the scaffold writes beside it.
_STUB = 'not implemented"'
_THROWS = re.compile(r"[Tt]hrows until (?:it is )?written")


def still_scaffold(text: str, path: Path | None = None) -> bool:
    """Whether the q file `path` still reads as the scaffold left it: a MARKER
    other than the prose ones remains, and its stub is not written - in a
    directory where every scaffold writes one (a job, a source, a reaction),
    it is still there; elsewhere none is gone from beside the comment saying it
    throws. Any MARKER at all was the rule, so a job whose handler was written,
    its header and note not, was deleted as a scaffold (MODSCAF-3)."""
    lines = text.splitlines()
    if not any(SCAFFOLD_MARKER in line and not _PROSE.search(line) for line in lines):
        return False
    if path is not None and path.parent in (STREAM_DIR, SOURCE_DIR, REACTION_DIR):
        return _STUB in text
    return _STUB in text or not any(_THROWS.search(line) for line in lines)


def _starts(kind: PipelineKind, start_with_all: bool) -> str:
    if kind is PipelineKind.BACKFILL:
        return "triggered"
    return "with all" if start_with_all else "on demand"


def bounded_producers(repo_root: Path) -> dict[str, list[str]]:
    """{dataset: the processes whose bounded workers fill it}.

    The datasets a reaction can watch - only a bounded worker's published
    window fires one - and the processes it will then run inside. A projection
    of the one producer map (model/producers.py, #1862), so each worker's
    process is its declaration's, q's `<worker>1` default included, and is
    not worked out a second time here.
    """
    return {t: list(ps) for t, ps in processes_by_table(repo_root, frozenset({BOUNDED})).items()}


def job_rows(repo_root: Path) -> list[dict[str, Any]]:
    """One row per declared job, streaming jobs first, then bounded workers,
    then reactions, each directory in filename order - the order src/etl/init.q
    loads them in. `reads` and `writes` are lists of names (uqs.cells: a
    worker's table says "source x"), and `partition` a bounded worker's slice of them."""
    rows = []
    for directory in (STREAM_DIR, WORKER_DIR):
        for path in declaration_paths(repo_root / directory):
            text = path.read_text()
            rel = path.relative_to(repo_root)
            calls = declaration_calls(text)
            for decl, (verb, _, fields) in zip(read_file_text(text, rel), calls, strict=True):
                if decl.kind is PipelineKind.BACKFILL:
                    sources = symbols(fields.get("source", ""))
                    reads = Shown(sources, ", ".join(f"source {s}" for s in sources))
                    # its own key, so a document tells two workers' slices of one dataset apart
                    partition = (symbols(fields.get("partition", "")) or [None])[0]
                    writes = declared_outputs(fields, decl.name)
                else:
                    reads = list(decl.subscribe_to)
                    writes, partition = list(decl.publishes), None
                rows.append(
                    {
                        "job": decl.name,
                        "kind": LISTED_KIND[verb.lstrip(".")],
                        "subscribes": bool(decl.subscribe_to),
                        "procname": decl.procname,
                        "reads": reads,
                        "writes": writes,
                        "partition": partition,
                        "starts": _starts(decl.kind, decl.start_with_all),
                        "state": "scaffolded" if still_scaffold(text, rel) else "written",
                        "file": str(rel),
                    }
                )
    producers = bounded_producers(repo_root)
    for path in declaration_paths(repo_root / REACTION_DIR):
        text = path.read_text()
        rel = path.relative_to(repo_root)
        for r in reaction_calls(text):
            rows.append(
                {
                    "job": r.name,
                    "kind": REACTION,
                    "subscribes": False,
                    # No process of its own: it runs in whichever publishes.
                    "procname": ", ".join(producers.get(r.dataset, [])) or Shown(None, "-"),
                    "reads": [r.dataset],
                    "writes": list(r.outputs),
                    "partition": None,
                    "starts": "triggered",
                    "state": "scaffolded" if still_scaffold(text, rel) else "written",
                    "file": str(rel),
                }
            )
    return rows


def runtime_job_rows(repo_root: Path, runtime: Runtime) -> list[dict[str, Any]]:
    """job_rows' jobs that run in one of `runtime`'s processes, a reaction by any of its
    producers; refused for a runtime with none of the pipelines, as `graph` is (cliout#6)."""
    rows, members = job_rows(repo_root), pipeline_procnames(runtime)
    if members == set():
        raise UqsError(
            f"`uqs job list` lists this tree's pipeline jobs; the {runtime.name} runtime has "
            f"none of them. Use --runtime {DEFAULT_RUNTIME}"
        )
    return (
        rows
        if members is None
        else [r for r in rows if members & set(str(r["procname"]).split(", "))]
    )


def refuse_a_process(rows: list[dict[str, Any]], name: str) -> None:
    """Refuse `name` when it is the process of a job in `rows` (job_rows) rather
    than a job: `job gaps demo_deals_feed1` was told there is no such streaming
    job, as `job run` is not (ERRMSG3-9)."""
    for row in rows:
        if row.get("procname") == name and row["job"] != name:
            raise UqsError(
                f"{name} is a process, not a job: it runs {row['kind']} {row['job']} - name the job"
            )
