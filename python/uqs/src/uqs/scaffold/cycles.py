"""Refuse a scaffold that would close a dependency cycle (#1594).

`src/etl/init.q` ends its load with `.qetl.dag.check_acyclic[]`: one job that
subscribes to a table it, or something downstream of it, publishes stops the
whole tree loading. The planner checked that subscriptions exist and which
outputs are new, never the edges themselves - so a cycle was found only after
the files were written. This reads the tree's streaming declarations and the
plan's own, joins them on the tables between them, and refuses before writing.

A bounded worker reads its source's table and writes its dataset. q keys that
input apart from the local table of the same name - except when another job
writes the table and the worker does not, when .qetl.dag.resolve_local_inputs
links it to that producer (#3155) - so a worker chain closes a cycle too, and
is read here the same way. A reaction reads the dataset
it is triggered by and writes what `on_writing` claims - q registers it as the
job `<dataset>~<name>` - so two reactions writing each other's trigger close
one (#2826).
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

from uqs.model.declaration_files import declaration_paths
from uqs.model.declarations import (
    Declaration,
    dictionary_fields,
    reaction_calls,
    read_declarations,
    read_file_text,
)
from uqs.model.pipeline import PipelineKind
from uqs.model.producers import reaction_job
from uqs.model.q_source import call_body, split_top_level, strip_q_comments
from uqs.paths import REACTION_DIR, SOURCE_DIR, UqsError
from uqs.scaffold.plan import ScaffoldPlan


@dataclass(frozen=True)
class Node:
    """One job in the graph: what it reads and what it writes."""

    name: str
    subscribe_to: tuple[str, ...]
    publishes: tuple[str, ...]


def source_table(text: str) -> str:
    """The table a source file's `.qetl.source.define` reads, "" when its text
    does not say: a literal symbol, or the file's own `table_name` variable."""
    text = strip_q_comments(text)
    at = text.find(".qetl.source.define[")
    if at < 0:
        return ""
    args = split_top_level(call_body(text, text.index("[", at)))
    value = dictionary_fields(args[1]).get("table_name", "") if len(args) == 2 else ""
    if m := re.fullmatch(r"(\.qpipe\.source\.\w+\.table_name)", value):
        found = re.search(rf"^{re.escape(m.group(1))}:(`\w+)", text, re.M)
        value = found.group(1) if found else ""
    return value[1:] if re.fullmatch(r"`\w+", value) else ""


def _node(d: Declaration, tables: dict[str, str]) -> Node:
    """`d` as a node; a bounded worker reads its source's table unless it writes it."""
    if d.kind is not PipelineKind.BACKFILL:
        return Node(d.name, d.subscribe_to, d.publishes)
    table = tables.get(d.source, "")
    reads = (table,) if table and table != d.dataset else ()
    return Node(d.name, reads, (d.dataset,) if d.dataset else ())


def _source_tables(root: Path, plan: ScaffoldPlan | None = None) -> dict[str, str]:
    """{source: the table it reads} for the tree's sources and the plan's own."""
    texts = {p.stem: p.read_text() for p in declaration_paths(root / SOURCE_DIR)}
    for action in plan.actions if plan else ():
        if action.path.parent == SOURCE_DIR and action.path.suffix == ".q":
            texts[action.path.stem] = action.body
    return {name: source_table(text) for name, text in texts.items()}


def _reaction_nodes(source: str) -> list[Node]:
    return [Node(reaction_job(r.dataset, r.name), (r.dataset,), r.outputs)
            for r in reaction_calls(source)]  # fmt: skip


def planned_declarations(plan: ScaffoldPlan, root: Path | None = None) -> list[Node]:
    """The jobs and reactions the plan's q files declare, read as the tree
    at `root` (its sources) would read them."""
    tables = _source_tables(root, plan) if root else {}
    found: list[Node] = []
    for action in plan.actions:
        if action.path.suffix == ".q":
            found += [_node(d, tables) for d in read_file_text(action.body, action.path)]
            found += _reaction_nodes(action.body)
    return found


def tree_nodes(root: Path) -> list[Node]:
    """Every job and reaction the tree at `root` declares."""
    tables = _source_tables(root)
    found = [_node(d, tables) for d in read_declarations(root)]
    for path in declaration_paths(root / REACTION_DIR):
        found += _reaction_nodes(path.read_text())
    return found


def dependency_cycle(declarations: list[Node]) -> list[str] | None:
    """One cycle as [job, table, job, table, ..., job], or None when acyclic.

    A job depends on another when it reads (subscribes to, or for a reaction
    is triggered by) a table the other writes - the edge
    `.qetl.dag.topological` orders by.
    """
    writers: dict[str, list[str]] = {}
    for d in declarations:
        for table in d.publishes:
            writers.setdefault(table, []).append(d.name)
    reads = {d.name: d.subscribe_to for d in declarations}
    state: dict[str, int] = {}  # 1 on the current path, 2 done
    path: list[str] = []

    def visit(job: str) -> list[str] | None:
        state[job] = 1
        path.append(job)
        for table in reads.get(job, ()):
            for writer in writers.get(table, []):
                if state.get(writer) == 1:
                    return _with_tables(path[path.index(writer) :], reads, writers)
                if writer not in state and (found := visit(writer)):
                    return found
        path.pop()
        state[job] = 2
        return None

    for job in sorted(reads):
        if job not in state and (found := visit(job)):
            return found
    return None


def _with_tables(
    jobs: list[str], reads: dict[str, tuple[str, ...]], writers: dict[str, list[str]]
) -> list[str]:
    """The cycle through `jobs` as [job, table, ..., job], closed on its first.

    The DFS walks readers to writers, so the cycle is reversed into the
    direction rows flow: writer, the table it publishes, the job reading it.
    """
    flow = list(reversed(jobs))
    out: list[str] = []
    for i, job in enumerate(flow):
        nxt = flow[(i + 1) % len(flow)]
        table = next(t for t in reads[nxt] if job in writers.get(t, []))
        out += [job, table]
    return [*out, flow[0]]


def refuse_cycles(root: Path, plan: ScaffoldPlan) -> None:
    """Raise when the tree plus `plan` would no longer load as an acyclic graph."""
    new = planned_declarations(plan, root)
    names = {d.name for d in new}
    for d in new:
        overlap = sorted(set(d.subscribe_to) & set(d.publishes))
        if overlap:
            raise UqsError(
                f"{d.name} would subscribe to {', '.join(overlap)} and publish it too - a job "
                "that reads its own output is a cycle, and the tree would not load"
            )
    tree = [d for d in tree_nodes(root) if d.name not in names]
    cycle = dependency_cycle(tree + new)
    if cycle:
        raise UqsError(
            "this job would close a dependency cycle, and src/etl/init.q's "
            f"check_acyclic would stop the tree loading: {' -> '.join(cycle)}"
        )
