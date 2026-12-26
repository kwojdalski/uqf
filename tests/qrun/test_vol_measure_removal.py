"""The volatility jobs, removed from a copy of the tree, and the rest still standing (#3064).

The volatility LIBRARY (src/market_data/volatility*.q, .qf.mkt.vol_*) is the quant library and
stays. The jobs that publish it - two rolling jobs, their two twins, the daily fit - their
tables, notebook and guide are a leaf: nothing else in the tree calls `.qpipe.transform.vol_measure`
or names a vol job. This holds that true by doing the removal on a copy of the checkout
(bundle_suite.copy_checkout), never the checkout, the way a maintainer would:

  1. `uqs job remove` the three bounded workers - the twins first, while the tree is whole (a job
     another job resolves through is refused) - which takes each worker, its test and the source
     only it reads;
  2. delete by hand what `uqs job remove` leaves: the live jobs' file (two declarations in one file
     is the one thing it will not remove), the shared transform, their tests, the notebook and the
     guide, and the sources the workers shared;
  3. take out the lines that hook the feature into shared files (HOOKS): the two plant tables, their
     catalog lines, the symbol-ids entries, the profile and diagram exclusions, the index rows;
  4. regenerate what the removal made stale, then CHECK: nothing left names the feature, the tree
     loads on KDB-X, every generator is current, a release would carry none of the optimiser the
     fit shipped, and the q suites that load the whole tree pass.

The scan alone is cheap and runs on every change: test_nothing_outside_the_vol_jobs_names_them.
About a minute, so `-m release`. docs/guides/volatility.md ("Removing it") lists the same steps.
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

#: The bounded workers, removed by `uqs job remove`: the twins first.
WORKERS = (
    "hdb_vol_measure_backfill",
    "hdb_vol_measure_trades_backfill",
    "hdb_vol_fit_backfill",
)

#: What `uqs job remove` leaves, deleted by hand: the two live jobs' files, the shared
#: transform, the sources the workers shared (the first worker's own goes with it), the
#: tests, notebook and guide.
FEATURE_FILES = (
    "src/etl/streaming/vol_measure.q",
    "src/etl/streaming/vol_measure_trades.q",
    "src/etl/transforms/vol_measure.q",
    "src/etl/sources/hdb_vol_*.q",
    "tests/q/test_vol_measure.q",
    "tests/q/test_vol_measure_trades.q",
    "tests/q/test_hdb_vol_*.q",
    "scripts/examples/notebooks/11_volatility.qnb",
    "docs/guides/volatility.md",
)


@dataclass(frozen=True)
class Hook:
    """Text in a shared file that is there for the feature: removed whole, and present exactly
    once - or every line holding `line_with`, or everything from `from_marker` up to
    `to_marker`, the next feature's block - so a hook that moved fails the drill."""

    path: str
    text: str = ""
    line_with: str = ""
    from_marker: str = ""
    to_marker: str = ""
    #: `uqs job remove` may already have taken it with a worker: absent is then fine.
    optional: bool = False


_SYMBOL_ID = (
    'ALLOWED[("{t}", "model_id")] = (\n'
    "    \"names a fitted volatility model's write-once snapshot - one per sym, venue and model "
    'per day, "\n'
    '    "never one per row"\n)\n'
)

HOOKS = (
    Hook(
        "src/etl/plant_tables.q",
        from_marker="/ The volatility measures of #3064",
        to_marker="/ One FIX ExecutionReport (35=8) per row",
    ),
    Hook(
        "scripts/processes/uqs_catalog.q",
        from_marker=".qcat.describe[`vol_measure]:",
        to_marker=".qcat.describe[`order_events]:",
    ),
    Hook("scripts/gates/policy/symbol_ids.py", _SYMBOL_ID.format(t="vol_measure")),
    Hook("scripts/gates/policy/symbol_ids.py", _SYMBOL_ID.format(t="vol_fit"), optional=True),
    Hook("tests/q/test_stack_tables.q", "`vol_measure`vol_fit", optional=True),
    Hook("docs/guides/README.md", line_with="(volatility.md)"),
    Hook("scripts/examples/notebooks/README.md", line_with="(11_volatility.qnb)"),
    Hook("python/uqs/src/uqs/model/unprofiled.py", line_with='"vol_measure1": ('),
    Hook(
        "python/uqs/tests/test_stack_diagrams.py",
        "        # the volatility measures' jobs, removed with them"
        " (tests/qrun/test_vol_measure_removal.py)\n"
        '        "vol_measure1": "on demand, reads market_data; volatility.md has it",\n'
        '        "vol_measure_trades1": "on demand, reads crypto_public_trades;'
        ' volatility.md has it",\n'
        '        "hdb_vol_measure_backfill1": "on demand, a twin; volatility.md has it",\n'
        '        "hdb_vol_measure_trades_backfill1": "on demand, a twin; volatility.md has it",\n'
        '        "hdb_vol_fit_backfill1": "on demand, the daily model fit;'
        ' volatility.md has it",\n',
    ),
    Hook(
        "python/uqs/tests/test_stack_diagrams.py",
        "        # the volatility measures' live jobs, removed with them\n"
        '        "vol_measure1": "on demand, reads market_data; volatility.md has it",\n'
        '        "vol_measure_trades1": "on demand, reads crypto_public_trades;'
        ' volatility.md has it",\n',
    ),
)

#: The feature's names in code: its transform's namespace, its jobs and its tables.
NAMES = re.compile(
    r"\.qpipe\.(?:transform|job)\.(?:vol_measure|hdb_vol_)|\bhdb_vol_(?:book|trades|history|fit|measure)"
    r"|\bvol_measure1\b|\bvol_measure_trades1?\b|\.qetl\.plant\.(?:vol_measure|vol_fit)\b"
)
SCANNED_DIRS = ("src", "scripts", "tests", "python", "sidecars")
SCANNED_SUFFIXES = (".q", ".py", ".qnb")
#: Generated files, rewritten by the regeneration; and this module, which names the feature to
#: remove it.
SELF = Path(__file__).resolve().relative_to(REPO).as_posix()
GENERATED = frozenset(
    {
        "src/etl/generated/load_plan.q",
        "src/etl/generated/plant_schema.json",
        "python/uqs/src/uqs/generated/q_facts.py",
        "python/uqs/src/uqs/generated/q_producers.py",
    }
)

#: The generators the removal makes stale: regenerated, then `--check`ed.
TARGETS = (
    "plant-schema",
    "operational-docs",
    "q-facts",
    "table-properties",
    "contract-surface",
)
CHECKED_ONLY = ("sort-config", "compression-config")
#: q suites that load the whole tree and walk all it declares, and the twin suites. Not the
#: docstring and every-worker suites: each takes a quarter of an hour on a loaded machine.
SUITES = (
    "test_stack_tables.q",
    "test_declared.q",
    "test_catalog.q",
    "test_twins.q",
    "test_twin_contracts.q",
    "test_job_output_contracts.q",
)
STEP_TIMEOUT = 900

LOAD = """\\l src/init.q
\\l src/etl/init.q
if[`vol_measure in .qetl.job.stream.defined[]; -2 "vol_measure is back"; exit 1];
if[`vol_measure in .qetl.plant.names[]; -2 "the tree still declares the table vol_measure"; exit 1];
if[not `vol_measures in key `.qf.mkt; -2 "the volatility library went with the jobs"; exit 1];
exit 0
"""


class DrillFailed(AssertionError):
    """The tree without the volatility jobs does not stand: why, and the output."""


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
            if rel in GENERATED:
                continue
            for n, line in enumerate(path.read_text(errors="replace").splitlines(), start=1):
                if NAMES.search(line):
                    found.append(f"{rel}:{n}: {line.strip()[:160]}")
    return found


def feature_paths(root: Path) -> set[str]:
    """Every file of the feature's own under `root`."""
    own = expand(root, FEATURE_FILES)
    own += [root / "src/etl/workers" / f"{w}.q" for w in WORKERS]
    return {p.relative_to(root).as_posix() for p in own if p.is_file()}


def apply_hook(root: Path, hook: Hook) -> None:
    path = root / hook.path
    text = path.read_text()
    if hook.from_marker:
        before, start, rest = text.partition(hook.from_marker)
        _, end, after = rest.partition(hook.to_marker)
        if not (start and end) or text.count(start) != 1 or text.count(end) != 1:
            raise DrillFailed(
                f"{hook.path}: the block to remove does not run once from "
                f"{hook.from_marker!r} to {hook.to_marker!r}"
            )
        path.write_text(before + end + after)
        return
    if hook.text:
        want = hook.text
        if want not in text and hook.optional:
            # `uqs job remove` took part of it with a worker: what is left goes too
            want = want.replace("`vol_measure`vol_fit", "`vol_measure")
            if want not in text:
                return
        if text.count(want) != 1:
            raise DrillFailed(f"{hook.path}: the hook to remove is not there once:\n{want}")
        path.write_text(text.replace(want, ""))
        return
    lines = text.splitlines(keepends=True)
    kept = [ln for ln in lines if hook.line_with not in ln]
    # an entry may span lines (a parenthesised string): take its continuation with it
    if hook.line_with == '"vol_measure1": (':
        out, skipping = [], False
        for ln in lines:
            if hook.line_with in ln or '"vol_measure_trades1": (' in ln:
                skipping = True
            if skipping:
                if ln.strip() == "),":
                    skipping = False
                continue
            out.append(ln)
        path.write_text("".join(out))
        return
    if len(lines) - len(kept) != 1:
        raise DrillFailed(f"{hook.path}: not one line holds {hook.line_with!r}")
    path.write_text("".join(kept))


def uqs_env(root: Path, q: Path) -> dict[str, str]:
    """q's environment, with the COPY's uqs first on the path: its repo_root is the copy."""
    return q_env(q, {"PYTHONPATH": str(root / "python" / "uqs" / "src"), "QCMD": str(q)})


def python(root: Path, q: Path, *args: str):
    return run_process(
        [sys.executable, *args], cwd=root, env=uqs_env(root, q), timeout=STEP_TIMEOUT,
        q_errors=False,
    )  # fmt: skip


def require(run, what: str) -> None:
    why = run.failure()
    if why is not None:
        raise DrillFailed(f"{what}: {why}\n$ {' '.join(run.argv)}\n{run.output}")


def remove_worker(root: Path, q: Path, job: str) -> None:
    """`uqs job remove JOB` on the copy, written work and all."""
    require(
        python(root, q, "-m", "uqs", "job", "remove", job, "--yes", "--override",
               "even-if-edited", "--reason", "the volatility removal drill (#3064)"),
        f"uqs job remove {job}",
    )  # fmt: skip


def remove(root: Path, q: Path) -> None:
    """Take the volatility jobs out of the tree at `root`, as a maintainer would."""
    where = python(root, q, "-c", "import uqs.paths; print(uqs.paths.repo_root())")
    require(where, "uqs's root")
    assert Path(where.output.strip().splitlines()[-1]) == root, "uqs would edit another tree"
    for job in WORKERS:
        remove_worker(root, q, job)
    for path in expand(root, FEATURE_FILES):
        shutil.rmtree(path) if path.is_dir() else path.unlink()
    for hook in HOOKS:
        apply_hook(root, hook)
    for target in TARGETS:
        require(python(root, q, "scripts/generate/derive.py", target), f"regenerate {target}")


def check(root: Path, q: Path, scratch: Path) -> None:
    """What the tree at `root`, the volatility jobs removed, must still do."""
    if left := mentions(root, set()):
        raise DrillFailed("the vol jobs are gone, and code still names them:\n" + "\n".join(left))
    script = scratch / "load.q"
    script.write_text(LOAD)
    require(
        run_q(q, script, cwd=root, env=q_env(q), timeout=STEP_TIMEOUT), "the tree loads on KDB-X"
    )
    for target in TARGETS + CHECKED_ONLY:
        require(python(root, q, "scripts/generate/derive.py", target, "--check"), target)
    require(python(root, q, "scripts/gates/check.py", "symbol-ids"), "the symbol-ids gate")
    facts = runpy.run_path(str(root / "python/uqs/src/uqs/generated/q_facts.py"))
    shipped = [f for f in facts["VENDORED_LIB_FILES"] if "optimize" in f]
    if shipped:
        raise DrillFailed(f"a release would still carry the fit's optimiser: {shipped}")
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


def test_nothing_outside_the_vol_jobs_names_them(tmp_path):
    """The drill's scan, over the checkout: the feature is a leaf while only its files name it.

    A shared file a hook cuts is scanned as the hooks leave it, not skipped whole: a mention
    outside its hook is a dependency on the feature, which removing the hook would break."""
    hooked = {h.path for h in HOOKS}
    assert mentions(REPO, feature_paths(REPO) | hooked) == []
    assert _left_after_the_hooks(REPO, tmp_path) == []


def _left_after_the_hooks(root: Path, scratch: Path) -> list[str]:
    """`path:line: text` for every mention a hooked shared file keeps once every hook is cut
    from a copy of it under `scratch` (line numbers are the cut copy's)."""
    hooked = sorted({h.path for h in HOOKS})
    for rel in hooked:
        (scratch / rel).parent.mkdir(parents=True, exist_ok=True)
        (scratch / rel).write_text((root / rel).read_text())
    for hook in HOOKS:
        apply_hook(scratch, hook)
    found = []
    for rel in hooked:
        if Path(rel).suffix not in SCANNED_SUFFIXES or rel in GENERATED:
            continue
        for n, line in enumerate((scratch / rel).read_text().splitlines(), start=1):
            if NAMES.search(line):
                found.append(f"{rel}:{n}: {line.strip()[:160]}")
    return found


def test_the_drills_manifest_matches_the_tree():
    """Every file and hook the drill removes is where it says, so a moved one fails here, fast."""
    for glob in FEATURE_FILES:
        assert list(REPO.glob(glob)), f"{glob} matches nothing"
    for job in WORKERS:
        assert (REPO / "src/etl/workers" / f"{job}.q").is_file(), job
    for hook in HOOKS:
        text = (REPO / hook.path).read_text()
        if hook.from_marker:
            assert text.count(hook.from_marker) == 1, (hook.path, hook.from_marker)
        elif hook.text:
            assert text.count(hook.text) == 1, (hook.path, hook.text)
        else:
            assert sum(hook.line_with in ln for ln in text.splitlines()) >= 1, hook


@pytest.mark.release
@pytest.mark.kdbx
def test_the_tree_without_the_vol_jobs_loads_regenerates_and_passes(kdbx, tmp_path):
    root = copy(tmp_path)
    remove(root, kdbx)
    check(root, kdbx, tmp_path)
    assert not (root / "src/etl/transforms/vol_measure.q").exists()
    assert "vol_measure" not in (root / "src/etl/plant_tables.q").read_text()
    assert (root / "src/market_data/volatility.q").is_file(), "the library stays"
    assert not any((root / rel).exists() for rel in feature_paths(REPO))


#: Another file made to depend on the jobs: by name, in a function only a call would reach (the
#: scan sees it, the load would not), and by a name built at load (the load fails).
DEPENDENCIES = {
    "by_name": "\n.qetl.compare.vol:{[t] .qpipe.transform.vol_measure.book_stats t}\n",
    "built_at_load": "\n.qetl.compare.vol_windows:get ` sv `.qpipe`transform`vol_measure`windows\n",
}


@pytest.mark.release
@pytest.mark.kdbx
@pytest.mark.parametrize("dependency", sorted(DEPENDENCIES))
def test_the_drill_fails_when_another_file_depends_on_the_vol_jobs(kdbx, tmp_path, dependency):
    """The drill stops at the first thing that does not stand."""
    root = copy(tmp_path)
    with (root / "src/etl/core/compare.q").open("a") as f:
        f.write(DEPENDENCIES[dependency])
    with pytest.raises(DrillFailed) as failed:
        remove(root, kdbx)
        check(root, kdbx, tmp_path)
    assert "src/etl/core/compare.q" in str(failed.value), str(failed.value)
