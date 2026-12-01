"""Flow segmentation, removed from a copy of the tree, and the rest still standing (#3042).

Flow segmentation (#3014) is a leaf: nothing else in the tree calls `.qetl.segment`. This
holds that true by doing the removal - on a copy of the checkout (bundle_suite.copy_checkout),
never the checkout - the way a maintainer would, and then checking what is left:

  1. delete the feature's own files (FEATURE_FILES): its one loader, src/etl/core/segment.q,
     and every file that loads, its q suite, its notebook and its guide;
  2. take out the lines that hook it into shared files (HOOKS): the loader's line in
     src/etl/init.q, the symbol-ids allowlist's entries, the two index rows, and what registers
     `uqs segment` (#3053) - whose commands are uqs-mcp's segmentation tools, so they go with them;
  3. `uqs job remove hdb_flow_segment_backfill` and `uqs job remove flow_segment_live` - the
     copy's own uqs, so it edits the copy - for the two jobs (#3045 is the live one): the
     worker, its source, test and example, the streaming job and its test, the flow_segment
     and flow_segment_live tables with their `expected` entries and catalog lines, and a
     regeneration of what they made stale;

Before all three, `uqs job remove` takes the interval statistics' twin (EARLY_JOBS, #3061); its
live job, flow_segment_stats1, goes with the other jobs, its shared transform after it (AFTER_JOB).

then CHECKS that nothing left names the feature (NAMES), that the tree loads on KDB-X
(src/init.q, src/etl/init.q), that every generator is current (`derive.py TARGET --check`)
and the symbol-ids gate passes, that a release would carry none of lib/ml (the payload's list
is the q's, .qetl.load.vendored), and that SUITES - q suites that load the whole tree, and
run_tests.q loads every test file left - pass. About 40 seconds, so `-m release`.

It fails when any other part of the tree comes to depend on segmentation: a name the scan
sees, or one it cannot (built at run time) that stops the load - each shown below on a copy
where another file was made to depend on it. The scan alone is cheap and runs on every
change, over the checkout itself: test_nothing_outside_flow_segmentation_names_it.
docs/guides/flow-segmentation.md ("Removing flow segmentation") lists the same steps.
"""

from __future__ import annotations

import importlib.util
import re
import runpy
import shutil
import sys
from dataclasses import dataclass
from pathlib import Path

import pytest
from qrun_support import q_env, run_process, run_q

REPO = Path(__file__).resolve().parents[2]

_spec = importlib.util.spec_from_file_location("bundle_suite", REPO / "scripts/dev/bundle_suite.py")
assert _spec and _spec.loader
bundle_suite = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = bundle_suite
_spec.loader.exec_module(bundle_suite)

#: The feature's own files, deleted by hand: globs, relative to the root.
FEATURE_FILES = (
    "src/etl/core/segment.q",
    "src/etl/core/segment_*.q",
    "src/etl/core/segmentations",
    "tests/q/test_flow_segment.q",
    "tests/q/test_flow_segment_core_fixes.q",
    "tests/q/test_flow_segment_logic_fixes.q",
    "tests/q/test_flow_segment_market.q",
    "tests/q/test_flow_segment_tools.q",
    "tests/q/test_flow_segment_drift.q",
    "scripts/examples/notebooks/09_flow_segmentation.qnb",
    "docs/guides/flow-segmentation.md",
    # `uqs segment`, and so uqs-mcp's uqs_segment_* tools, which are derived from it (#3053)
    "python/uqs/src/uqs/cli/segment",
    "python/uqs/src/uqs/stack/segments.py",
    "python/uqs/tests/test_segment_tools.py",
    # the scheduled refit's declaration is in the directory above; its test is here (#3056)
    "python/uqs/tests/test_segment_schedule.py",
)

#: The interval statistics' twin (#3061), removed FIRST, while the tree is whole: before the job
#: it is the twin of (a job another job resolves through is refused), and before
#: hdb_flow_segment_backfill, which defines the flow_segment it reads - so that table goes with
#: the job that defined it, as it would without the statistics. Its source, test and example go
#: with it.
EARLY_JOBS = ("hdb_flow_segment_stats_backfill",)
EARLY_JOB_FILES = (
    "src/etl/streaming/flow_segment_stats.q",
    "tests/q/test_flow_segment_stats.q",
    "src/etl/workers/hdb_flow_segment_stats_backfill.q",
    "src/etl/sources/hdb_flow_segment_stats.q",
    "tests/q/test_hdb_flow_segment_stats_backfill.q",
    "scripts/examples/hdb_flow_segment_stats_example.q",
)

#: The jobs, and what `uqs job remove` takes of them - named here for the scan of the checkout.
#: The batch worker first: it names `.qetl.segment` where it loads (its source declares the
#: segmentation), so the regeneration after the first removal would not load with it left; the
#: live job only calls it inside functions.
JOBS = ("hdb_flow_segment_backfill", "flow_segment_stats", "flow_segment_live")

#: Files that go once a job is gone, which `uqs job remove` does not take: the statistics'
#: shared transform (#3061), which the job's transform calls as it loads, so it outlives
#: segmentation's core until the job is removed - and goes before the last removal's
#: regeneration, so what is generated no longer names it.
AFTER_JOB = {"flow_segment_stats": ("src/etl/transforms/segment_cells.q",)}
JOB_FILES = (
    "src/etl/streaming/flow_segment_stats.q",
    "tests/q/test_flow_segment_stats.q",
    "src/etl/streaming/flow_segment_live.q",
    "tests/q/test_flow_segment_live.q",
    "src/etl/workers/hdb_flow_segment_backfill.q",
    "src/etl/sources/hdb_flow_segment.q",
    "tests/q/test_hdb_flow_segment_backfill.q",
    "scripts/examples/hdb_flow_segment_example.q",
)


@dataclass(frozen=True)
class Hook:
    """Text in a shared file that is there for the feature: removed whole, and present
    exactly once - a hook that moved fails the drill rather than being left behind."""

    path: str
    text: str = ""
    #: Or every line holding this, where a formatter may realign the line itself.
    line_with: str = ""


HOOKS = (
    Hook(
        "src/etl/init.q",
        "/ Flow segmentation (#3014), whole, from its one loader (#3042): its core, the invented"
        " flow its examples use and the shipped\n/ segmentations. A leaf - nothing else calls"
        " it - so removing it starts with this line; segment.q says the rest.\n"
        "\\l src/etl/core/segment.q\n",
    ),
    Hook("scripts/gates/policy/symbol_ids.py", '        "flow_segment",\n'),
    Hook("scripts/gates/policy/symbol_ids.py", '        "flow_segment_live",\n'),
    Hook("scripts/gates/policy/symbol_ids.py", '        "flow_segment_drift",\n'),
    Hook("scripts/gates/policy/symbol_ids.py", '        "flow_segment_stats",\n'),
    Hook(
        "scripts/gates/policy/symbol_ids.py",
        'ALLOWED[("flow_segment", "model_id")] = (\n'
        "    \"names a fitted model's write-once snapshot - one per window assigned, a handful a"
        ' day, "\n    "never one per row"\n)\n',
    ),
    Hook(
        "scripts/gates/policy/symbol_ids.py",
        'ALLOWED[("flow_segment_live", "model_id")] = (\n'
        "    \"names a fitted model's write-once snapshot - one per window fitted, a handful a"
        ' day, "\n    "never one per row"\n)\n',
    ),
    Hook(
        "scripts/gates/policy/symbol_ids.py",
        'ALLOWED[("flow_segment_drift", "model_id")] = (\n'
        "    \"names a fitted model's write-once snapshot - one per window fitted, a handful a"
        ' day, "\n    "never one per row"\n)\n',
    ),
    Hook(
        "scripts/gates/policy/symbol_ids.py",
        'ALLOWED[("flow_segment_stats", "model_id")] = (\n'
        "    \"names a fitted model's write-once snapshot - one per window fitted, a handful a"
        ' day, "\n    "never one per row"\n)\n',
    ),
    Hook("docs/guides/README.md", line_with="(flow-segmentation.md)"),
    Hook("scripts/examples/notebooks/README.md", line_with="(09_flow_segmentation.qnb)"),
    # `uqs segment` (#3053): its registration, its --json cases, its positional's word, and the
    # MCP guide's paragraph on the tools uqs-mcp derives from it
    Hook("python/uqs/src/uqs/cli/entry.py", line_with="from uqs.cli.segment import segment"),
    Hook("python/uqs/tests/test_json_stdout.py", line_with='"segment show": (['),
    Hook("python/uqs/tests/test_json_stdout.py", line_with='"segment model show": (['),
    Hook("python/uqs/tests/test_json_stdout.py", line_with='"segment model diff": (['),
    Hook("python/uqs/tests/test_json_stdout.py", line_with='"segment list": "needs q"'),
    Hook("python/uqs/tests/test_cli_conventions.py", line_with='"SEGMENTATION",'),
    # the processes the stack diagrams leave out, with why (#3061)
    Hook(
        "python/uqs/tests/test_stack_diagrams.py",
        "        # flow segmentation's, removed with it (tests/qrun/test_segmentation_removal.py)\n"
        '        "flow_segment_live1": "on demand, reads crypto_trade_markout; flow-segmentation.md'
        ' has it",\n'
        '        "flow_segment_stats1": "on demand, reads flow_segment_live; flow-segmentation.md'
        ' has it",\n'
        '        "hdb_flow_segment_stats_backfill1": "on demand, a twin; flow-segmentation.md has'
        ' it",\n',
    ),
    Hook(
        "python/uqs/tests/test_stack_diagrams.py",
        "        # flow segmentation's live jobs, removed with it\n"
        '        "flow_segment_live1": "on demand, reads crypto_trade_markout; flow-segmentation.md'
        ' has it",\n'
        '        "flow_segment_stats1": "on demand, reads flow_segment_live; flow-segmentation.md'
        ' has it",\n',
    ),
    Hook(
        "docs/guides/connecting.md",
        "\nFlow segmentation's four tools only read: `uqs_segment_list`, `uqs_segment_show`\n"
        "(a window's segment statistics, at most 31 days), `uqs_segment_model_show` and\n"
        "`uqs_segment_model_diff`. Their inputs, outputs and refusals are in\n"
        "[flow-segmentation.md](flow-segmentation.md#reading-it-back).\n",
    ),
)

#: The feature's names in code: its namespace, and the invented flow it carries.
NAMES = re.compile(r"\.qetl\.segment\b|\.qf\.demo\.flow_")
#: Where code lives, and the kinds of file scanned there.
SCANNED_DIRS = ("src", "scripts", "tests", "python", "sidecars")
SCANNED_SUFFIXES = (".q", ".py", ".qnb")
#: This module, which names the feature to remove it.
SELF = Path(__file__).resolve().relative_to(REPO).as_posix()

#: The generators the removal makes stale, each `--check`ed after it.
TARGETS = (
    "plant-schema",
    "operational-docs",
    "q-facts",
    "table-properties",
    "contract-surface",
    "sort-config",
    "compression-config",
)
#: q suites that load the whole tree and walk all it declares, and the generic helpers that stay.
SUITES = (
    "test_stack_tables.q",
    "test_declared.q",
    "test_docstring_examples.q",
    "test_every_worker_runs.q",
    "test_catalog.q",
    "test_clusters.q",
    "test_synthetic_market.q",
)
#: The whole drill takes about 40 seconds; one step past this is stuck.
STEP_TIMEOUT = 600

LOAD = """\\l src/init.q
\\l src/etl/init.q
if[`segment in key `.qetl; -2 "the tree loaded .qetl.segment, which was removed"; exit 1];
exit 0
"""


class DrillFailed(AssertionError):
    """The tree without flow segmentation does not stand: why, and the output."""


def expand(root: Path, globs: tuple[str, ...]) -> list[Path]:
    return sorted({p for g in globs for p in root.glob(g)})


def mentions(root: Path, allowed: set[str]) -> list[str]:
    """`path:line: text` for every line of code under `root` naming the feature, bar `allowed`."""
    found = []
    for d in SCANNED_DIRS:
        for path in sorted((root / d).rglob("*")):
            rel = path.relative_to(root).as_posix()
            if path.suffix not in SCANNED_SUFFIXES or rel in allowed or rel == SELF:
                continue
            if not path.is_file() or "/.venv/" in f"/{rel}" or "node_modules" in rel:
                continue
            for n, line in enumerate(path.read_text(errors="replace").splitlines(), start=1):
                if NAMES.search(line):
                    found.append(f"{rel}:{n}: {line.strip()[:160]}")
    return found


def feature_paths(root: Path) -> set[str]:
    """Every file of the feature's own, and the job's, under `root`."""
    own = expand(root, FEATURE_FILES)
    files = {f for p in own for f in ([p] if p.is_file() else p.rglob("*"))}
    later = {rel for rels in AFTER_JOB.values() for rel in rels}
    return (
        {f.relative_to(root).as_posix() for f in files}
        | set(JOB_FILES)
        | set(EARLY_JOB_FILES)
        | later
    )


def apply_hook(root: Path, hook: Hook) -> None:
    path = root / hook.path
    text = path.read_text()
    if hook.text:
        if text.count(hook.text) != 1:
            raise DrillFailed(f"{hook.path}: the hook to remove is not there once:\n{hook.text}")
        path.write_text(text.replace(hook.text, ""))
        return
    lines = text.splitlines(keepends=True)
    kept = [ln for ln in lines if hook.line_with not in ln]
    if len(lines) - len(kept) != 1:
        raise DrillFailed(f"{hook.path}: not one line holds {hook.line_with!r}")
    path.write_text("".join(kept))


def uqs_env(root: Path, q: Path) -> dict[str, str]:
    """q's environment, with the COPY's uqs first on the path: its repo_root is the copy."""
    return q_env(q, {"PYTHONPATH": str(root / "python" / "uqs" / "src")})


def python(root: Path, q: Path, *args: str):
    return run_process(
        [sys.executable, *args], cwd=root, env=uqs_env(root, q), timeout=STEP_TIMEOUT,
        q_errors=False,
    )  # fmt: skip


def require(run, what: str) -> None:
    why = run.failure()
    if why is not None:
        raise DrillFailed(f"{what}: {why}\n$ {' '.join(run.argv)}\n{run.output}")


def remove(root: Path, q: Path) -> None:
    """Take flow segmentation out of the tree at `root`, as a maintainer would."""
    where = python(root, q, "-c", "import uqs.paths; print(uqs.paths.repo_root())")
    require(where, "uqs's root")
    assert Path(where.output.strip().splitlines()[-1]) == root, "uqs would edit another tree"
    for job in EARLY_JOBS:
        remove_job(root, q, job)
    for path in expand(root, FEATURE_FILES):
        shutil.rmtree(path) if path.is_dir() else path.unlink()
    for hook in HOOKS:
        apply_hook(root, hook)
    for job in JOBS:
        remove_job(root, q, job)
        for rel in AFTER_JOB.get(job, ()):
            (root / rel).unlink()


def remove_job(root: Path, q: Path, job: str) -> None:
    """`uqs job remove JOB` on the copy, written work and all."""
    require(
        python(root, q, "-m", "uqs", "job", "remove", job, "--yes", "--override",
               "even-if-edited", "--reason", "the flow segmentation removal drill (#3042)"),
        f"uqs job remove {job}",
    )  # fmt: skip


def check(root: Path, q: Path, scratch: Path) -> None:
    """What the tree at `root`, flow segmentation removed, must still do."""
    if left := mentions(root, set()):
        raise DrillFailed("flow segmentation is gone, and code still names it:\n" + "\n".join(left))
    script = scratch / "load.q"
    script.write_text(LOAD)
    require(
        run_q(q, script, cwd=root, env=q_env(q), timeout=STEP_TIMEOUT), "the tree loads on KDB-X"
    )
    for target in TARGETS:
        require(python(root, q, "scripts/generate/derive.py", target, "--check"), target)
    require(python(root, q, "scripts/gates/check.py", "symbol-ids"), "the symbol-ids gate")
    facts = runpy.run_path(str(root / "python/uqs/src/uqs/generated/q_facts.py"))
    shipped = [f for f in facts["VENDORED_LIB_FILES"] if f.startswith("lib/ml/")]
    if shipped:
        raise DrillFailed(f"a release would still carry lib/ml: {shipped}")
    status = scratch / "status"
    status.mkdir(exist_ok=True)
    env = q_env(q, {"UQF_STATUS_DIR": str(status)})
    suites = run_q(
        q, "tests/run_tests.q", "-files", ",".join(SUITES), cwd=root, env=env,
        timeout=STEP_TIMEOUT,
    )  # fmt: skip
    require(suites, "the q suites that load the tree")


def copy(tmp_path: Path) -> Path:
    root = tmp_path / "tree"
    bundle_suite.copy_checkout(root)
    return root.resolve()


def test_nothing_outside_flow_segmentation_names_it():
    """The drill's scan, over the checkout: the feature is a leaf while only its files name it."""
    assert mentions(REPO, feature_paths(REPO)) == []


def test_the_drills_manifest_matches_the_tree():
    """Every file and hook the drill removes is where it says, so a moved one fails here, fast."""
    for glob in FEATURE_FILES:
        assert list(REPO.glob(glob)), f"{glob} matches nothing"
    for rel in JOB_FILES + EARLY_JOB_FILES + sum(AFTER_JOB.values(), ()):
        assert (REPO / rel).is_file(), rel
    for hook in HOOKS:
        text = (REPO / hook.path).read_text()
        if hook.text:
            assert text.count(hook.text) == 1, (hook.path, hook.text)
        else:
            assert sum(hook.line_with in ln for ln in text.splitlines()) == 1, hook


@pytest.mark.release
@pytest.mark.kdbx
def test_the_tree_without_flow_segmentation_loads_regenerates_and_passes(kdbx, tmp_path):
    root = copy(tmp_path)
    remove(root, kdbx)
    check(root, kdbx, tmp_path)
    assert not (root / "src/etl/core/segment.q").exists()
    assert "flow_segment" not in (root / "src/etl/plant_tables.q").read_text()
    assert not (root / "src/etl/streaming/flow_segment_live.q").exists()
    assert not any((root / rel).exists() for rel in EARLY_JOB_FILES + JOB_FILES)


#: Another file made to depend on segmentation: by name, in a function only a call would
#: reach (the scan sees it, the load would not), and by a name built at load (the load fails).
DEPENDENCIES = {
    "by_name": "\n.qetl.compare.segmented:{[t] .qetl.segment.run[`public_trade_curve;t;t;0N;0N]}\n",
    "built_at_load": "\n.qetl.compare.segment_entities:get ` sv `.qetl`segment`entities\n",
}


@pytest.mark.release
@pytest.mark.kdbx
@pytest.mark.parametrize("dependency", sorted(DEPENDENCIES))
def test_the_drill_fails_when_another_file_depends_on_segmentation(kdbx, tmp_path, dependency):
    """About 5 seconds each: the drill stops at the first thing that does not stand."""
    root = copy(tmp_path)
    with (root / "src/etl/core/compare.q").open("a") as f:
        f.write(DEPENDENCIES[dependency])
    with pytest.raises(DrillFailed) as failed:
        remove(root, kdbx)
        check(root, kdbx, tmp_path)
    # the scan names the line; q's load error, which the regeneration reports, names the file
    assert "src/etl/core/compare.q" in str(failed.value), str(failed.value)
