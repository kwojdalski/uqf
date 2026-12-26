"""Hold src/etl/core's dependency cycles to what they are today, and let them only shrink (#3155).

module-deps keeps the quant library's module graph acyclic (#626); nothing
watched src/etl/core. Its files depend on each other in one strongly connected
component of 68 - log.q calls run.q, which logs; lock_wait.q and
backfill_state.q call each other - so a change to any of them can reach all of
them, and nothing stopped a new edge from pulling another file in. Untangling it
is its own work; this only stops it growing.

A file is IN A CYCLE when it can reach itself through the files it depends on,
as `qlinter analyze graph` draws them (the edges module-deps reads, over
src/etl/core alone). Three rules, each a failure on its own:

* **No new file joins a cycle.** A file outside IN_CYCLE that is now in one
  fails, naming it: break the edge that closed the loop (call through a
  registry or a hook, or move the shared function down), or, when the cycle is
  the design - a namespace spanning a few files - add it to IN_CYCLE with the
  change, where a reviewer sees it.
* **IN_CYCLE only ratchets down.** A listed file no longer in a cycle (or gone)
  fails until it is removed, so a list that only grows cannot hide a fix.
* **The largest cycle may not grow** past LARGEST, and a smaller one must lower
  it.
* **No two cycles merge.** SEPARATE lists the smaller cycles of today, each
  apart from the rest (the largest is IN_CYCLE less them): a cycle holding
  files of two of them is a new tangle even though no new file joined and the
  largest did not grow - capping only the largest let three small cycles fuse
  into one of seven (#3188).

    python3 scripts/gates/check.py core-cycles
"""

from __future__ import annotations

import importlib.util
import re
import sys
from pathlib import Path

#: This checkout: scripts/gates/policy/<this file>.
REPO = Path(__file__).resolve().parents[3]

#: The directory held, relative to the repository root.
CORE = "src/etl/core"


def _load_qlint_graph():
    """scripts/gates/qlint_graph.py, which module_deps.py shares."""
    spec = importlib.util.spec_from_file_location(
        "qlint_graph", Path(__file__).resolve().parents[1] / "qlint_graph.py"
    )
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules.setdefault("qlint_graph", module)
    spec.loader.exec_module(module)
    return module


qlint_graph = _load_qlint_graph()


def _load_q_source():
    """scripts/gates/q_source.py: the q comment and string model every rule shares."""
    path = Path(__file__).resolve().parents[1] / "q_source.py"
    loaded = sys.modules.get("q_source")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("q_source", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["q_source"] = module
    spec.loader.exec_module(module)
    return module


q_source = _load_q_source()

#: A global defined at column 0: `.ns.name:`.
_DEFINED = re.compile(r"^(\.[\w.]+)\s*::?")
#: A symbol applied to arguments, which calls the global it names: `` `.ns.f[x;y] ``,
#: `` `.ns.f . (x;y) `` and `` `.ns.f @ x ``. qlinter draws no edge for these (GATEMUT G25).
_APPLIED = re.compile(r"`(\.[A-Za-z_][\w.]*?)(?:\[|\s+\.\s*\(|\s*@(?![\w`]))")


def _symbol_edges(root: Path, files: list[str]) -> dict[str, set[str]]:
    """file -> the files whose globals it calls by applying a symbol to arguments."""
    lines = {f: q_source.code_lines((root / f).read_text(), blank_strings=True) for f in files}
    defined = {m.group(1): f for f in files for ln in lines[f] if (m := _DEFINED.match(ln))}
    return {
        f: {
            defined[name]
            for ln in lines[f]
            for name in _APPLIED.findall(ln)
            if name in defined and defined[name] != f
        }
        for f in files
    }


#: Files of the largest cycle today: the cap, which can only come down.
#: 77 since io_hdb.q's staging area became a file of its own (io_hdb_staging.q,
#: #3260): the same code, one more file - the edges between them are a split.
#: 76 since worker_dependencies.q lost its guards (#3432) and left the cycle.
#: 52 since log.q names the process through process_name.q, not run.q (#3166
#: ARCH-2): log.q, and the files that reach the cycle only through it, left it.
#: 53 since the reactions ledger became a file of its own (react_outcomes.q, #3567):
#: the same code, one more file.
#: 54 since the writer's streamed date became a file of its own (io_hdb_stream.q,
#: #3566): it calls the claims and the staging as io_hdb.q does.
#: 53 since the files that only REPLACED a name another defines (io_manager.q's default,
#: source_fetch.q's fetch_window, in verify_behaviour_bounded.q) call a function that does it,
#: and react.q and materialisation.q ask for one name, not a whole namespace: io_manager.q,
#: io_hdb_window.q and both verify_behaviour files left the cycle (#3576); the split of
#: bounded_worker.q (#3575) added bounded_define.q, bounded_window.q and bounded_run_ledger.q,
#: the same code.
#: 55 since backfill_state.q's checkpoint (backfill_checkpoint.q) and what an HDB holds of a
#: batch (io_hdb_held.q, from io_hdb.q and io_hdb_staging.q) became files of their own: the same
#: code.
LARGEST = 55

#: The cycles of today other than the largest, each a set of files apart from
#: every other cycle. A cycle may shrink or split; it may not take in a file of
#: another one. Every file here is also in IN_CYCLE.
SEPARATE: tuple[frozenset[str], ...] = (
    frozenset({"io_remote.q", "io_remote_chunks.q", "io_remote_contract.q"}),
    frozenset({"kafka_diagnostics.q", "kafka_ingest.q"}),
    frozenset({"segment_market.q", "segment_registry.q"}),
    frozenset(
        {
            "source_batch_read.q",
            "source_credentials.q",
            "source_fetch.q",
            "source_registry.q",
            "source_transports.q",
            "source_validation.q",
            "source_zones.q",
        }
    ),
    frozenset(
        {
            "mapped_books.q",
            "mapped_depth.q",
            "mapped_windows.q",
            "reference_consolidated.q",
            "reference_library.q",
            "reference_policy.q",
            "reference_variant.q",
            "variant_run.q",
        }
    ),
)

#: Every file under src/etl/core in a dependency cycle today, relative to it.
IN_CYCLE: frozenset[str] = frozenset(
    {
        # joined by #3161 (refprice clock) and #3162 (stream_once, carry inputs), which
        # merged before this gate existed - recorded as found, to be untangled later
        "mapped_depth.q",
        "mapped_windows.q",
        "reference_policy.q",
        "stream_once.q",
        "backfill_checkpoint.q",
        "backfill_state.q",
        "bars.q",
        "bounded_batch_read.q",
        "bounded_batching.q",
        "bounded_connect.q",
        "bounded_define.q",
        "bounded_flags.q",
        "bounded_once.q",
        "bounded_pin.q",
        "bounded_ready.q",
        "bounded_run_ledger.q",
        "bounded_stop.q",
        "bounded_window.q",
        "bounded_worker.q",
        "compression.q",
        "config_audit.q",
        "continuous_state.q",
        "dag.q",
        "heartbeat.q",
        "horizon.q",
        "horizon_reference.q",
        "horizon_shared.q",
        "io_hdb.q",
        "io_hdb_claims.q",
        "io_hdb_eod.q",
        "io_hdb_held.q",
        "io_hdb_scoped.q",
        "io_hdb_staging.q",
        "io_hdb_stream.q",
        "io_remote.q",
        "io_remote_chunks.q",
        "io_remote_contract.q",
        "job_facts.q",
        "kafka_diagnostics.q",
        "kafka_ingest.q",
        "lock_wait.q",
        "mapped_books.q",
        "materialisation.q",
        "materialisation_versions.q",
        "normalizer.q",
        "once.q",
        "react.q",
        "react_outcomes.q",
        "react_replay.q",
        "reference_consolidated.q",
        "reference_library.q",
        "reference_variant.q",
        "retention.q",
        "rolling.q",
        "run.q",
        "segment_market.q",
        "segment_registry.q",
        "source_batch_read.q",
        "source_credentials.q",
        "source_fetch.q",
        "source_registry.q",
        "source_transports.q",
        "source_validation.q",
        "source_zones.q",
        "status.q",
        "stream_carry.q",
        "stream_carry_recovery.q",
        "stream_delivery.q",
        "stream_health.q",
        "stream_job.q",
        "stream_poll.q",
        "stream_replay_guard.q",
        "twin.q",
        "uptime.q",
        "variant_run.q",
        "verify_schema.q",
        "worker_runtime.q",
    }
)


def cycles(graph: dict[str, list[str]]) -> list[list[str]]:
    """The strongly connected components of `graph` with more than one file, each sorted.

    Iterative Tarjan: a recursive one would hit Python's recursion limit on a
    long dependency chain.
    """
    index: dict[str, int] = {}
    low: dict[str, int] = {}
    stack: list[str] = []
    on: set[str] = set()
    found: list[list[str]] = []
    counter = 0
    for start in sorted(graph):
        if start in index:
            continue
        work = [(start, iter(graph[start]))]
        index[start] = low[start] = counter
        counter += 1
        stack.append(start)
        on.add(start)
        while work:
            node, deps = work[-1]
            advanced = False
            for dep in deps:
                if dep not in index:
                    index[dep] = low[dep] = counter
                    counter += 1
                    stack.append(dep)
                    on.add(dep)
                    work.append((dep, iter(graph[dep])))
                    advanced = True
                    break
                if dep in on:
                    low[node] = min(low[node], index[dep])
            if advanced:
                continue
            work.pop()
            if work:
                low[work[-1][0]] = min(low[work[-1][0]], low[node])
            if low[node] == index[node]:
                comp = []
                while True:
                    top = stack.pop()
                    on.discard(top)
                    comp.append(top)
                    if top == node:
                        break
                if len(comp) > 1:
                    found.append(sorted(comp))
    return found


def core_graph(root: Path = REPO, qlinter: str | None = None) -> dict[str, list[str]]:
    """Each src/etl/core file (relative to it) -> the core files it depends on."""
    base = root / CORE
    files = sorted(p.relative_to(root).as_posix() for p in base.rglob("*.q"))
    if not files:
        return {}
    g = qlint_graph.graph(files, cwd=root, qlinter=qlinter, root=root)
    keep = set(files)
    prefix = CORE + "/"
    applied = _symbol_edges(root, files)
    return {
        f.removeprefix(prefix): sorted(
            d.removeprefix(prefix) for d in {*g.get(f, []), *applied[f]} if d in keep and d != f
        )
        for f in files
    }


def problems(
    root: Path = REPO,
    in_cycle: frozenset[str] = IN_CYCLE,
    largest: int = LARGEST,
    graph: dict[str, list[str]] | None = None,
    separate: tuple[frozenset[str], ...] = SEPARATE,
) -> list[str]:
    """Every breach of the ratchet, one message each."""
    g = core_graph(root) if graph is None else graph
    comps = cycles(g)
    now = {f for c in comps for f in c}
    out: list[str] = []
    for f in sorted(now - in_cycle):
        comp = next(c for c in comps if f in c)
        out.append(
            f"{CORE}/{f}: joined a dependency cycle of {len(comp)} files - break the edge that "
            "closed it, or add it to IN_CYCLE in scripts/gates/policy/core_cycles.py "
            "with the reason"
        )
    for f in sorted(in_cycle - now):
        out.append(
            f"{CORE}/{f}: is no longer in a dependency cycle - remove it from IN_CYCLE in "
            "scripts/gates/policy/core_cycles.py"
        )
    apart = [*separate, in_cycle - frozenset().union(*separate)]
    for comp in comps:
        known = set(comp) & in_cycle
        if known and not any(known <= cycle for cycle in apart):
            fused = sorted(min(cycle & known) for cycle in apart if cycle & known)
            out.append(
                f"{CORE}: one dependency cycle of {len(comp)} files now holds files of "
                f"{len(fused)} separate ones ({', '.join(fused)}, ...) - break the new edge "
                "between them"
            )
    big = max((len(c) for c in comps), default=0)
    if big > largest:
        out.append(
            f"{CORE}: the largest dependency cycle is {big} files, over LARGEST={largest} - "
            "two cycles merged; break the new edge between them"
        )
    elif big < largest:
        out.append(
            f"{CORE}: the largest dependency cycle is {big} files, under LARGEST={largest} - "
            f"lower LARGEST to {big}"
        )
    return out
