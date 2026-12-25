"""`uqs job new ... --bundle DIR`: the CLI half of scaffolding into a bundle.

Apart from cli/job/create.py, which is at the module budget. The planning half -
what the planners see and where the plan lands - is scaffold/bundle.py.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

from rich.markup import escape

from uqs.cli.common.safety import dry_run_note
from uqs.cli.common.shared import _die, console
from uqs.cli.job.regenerate import tree_lock
from uqs.paths import UqsError, UqsUsageError, repo_root
from uqs.scaffold import bundle as bundle_mod
from uqs.scaffold import write
from uqs.scaffold.plan import ScaffoldPlan


@contextmanager
def planning_root(repo_root: Path, bundle: Path | None) -> Iterator[Path]:
    """The root a planner reads: the tree itself, or for --bundle a scratch
    copy of it with the bundle installed (scaffold/bundle.py's tree_with)."""
    if bundle is None:
        yield repo_root
        return
    bundle_mod.check_folder(bundle)
    with bundle_mod.tree_with(bundle, repo_root) as root:
        yield root


def check_bundle_plan(plan: ScaffoldPlan, root: Path, bundle: Path | None) -> None:
    """For --bundle, the refusals a tree scaffold meets in `write.prepare`, run
    on the plan while its paths are still the tree's and against `root`, the
    tree with the bundle installed (#2824, #2836): once redirected into the
    bundle its job files are no longer under src/etl/, so nothing would read
    them as jobs. A tree plan is checked by `write.prepare` itself."""
    if bundle is not None:
        write.check_plan(plan, root)


def refuse_tree_only(options: dict[str, bool]) -> None:
    """Options that write into the tree's own registrations mean nothing for a
    bundle job, so they are refused rather than dropped."""
    for option in (o for o, used in options.items() if used):
        raise UqsUsageError(
            f"{option} does not apply with --bundle: a bundle's processes join a stack "
            "through runtime_bundles.json and `uqs deploy push --jobs`, never a profile"
        )


def write_bundle_plan(plan: ScaffoldPlan, bundle: Path, *, dry_run: bool) -> None:
    """Print `plan` redirected into `bundle` and, unless --dry-run, write it.

    Nothing is regenerated: the tree's derived files describe the tree's
    jobs, and a bundle job is not one until it is installed.
    """
    try:
        plan = bundle_mod.into_bundle(plan, bundle)
    except UqsError as exc:
        _die(exc)
    console.print(plan.render(), markup=False)
    try:
        if dry_run:
            write.prepare(plan, Path.cwd())  # a dry run refuses what the real run would (#2827)
            console.print(dry_run_note())
            return
        # apply_plan reads each file it appends to (tables.q, catalog.q) and writes
        # back that plus its lines: under the lock the read is too, or two runs
        # at once lose one's entry, both exiting 0.
        with tree_lock(repo_root()):
            written = write.apply_plan(plan, Path.cwd())
    except UqsError as exc:
        _die(exc)
    console.print(f"\n[green]scaffolded {len(written)} file(s) into {bundle}[/]")
    for note in plan.notes:
        console.print(f"  [yellow]next[/] {escape(note)}")
