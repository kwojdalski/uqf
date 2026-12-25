"""After a scaffold writes: regenerate what it made stale.

Shared by every command that edits the tree - `uqs job new`, `uqs job remove`
and `uqs job install` - so it lives beside them rather than inside one, which
is where it was until `job new` grew past this package's module budget.
"""

from __future__ import annotations

import subprocess
import sys
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

from rich.text import Text

from uqs.cli.common.safety import dry_run_note
from uqs.cli.common.shared import _die, console
from uqs.interpreter import q_interpreter
from uqs.paths import DERIVE_SCRIPT, TABLES_FILE, UqsError
from uqs.scaffold import write
from uqs.scaffold.plan import ScaffoldPlan
from uqs.stack import generated

#: What a scaffold makes stale, checked in CI with --check: the plant schema
#: metadata a new or removed table changes (needs q, #1781) - FIRST, since the
#: next one reads it - and the registry's derived files (processes.md,
#: src/etl/generated/pipeline_dag.q). docs/man.q is not here: it reads the
#: qDoc blocks when it loads, so a scaffold's new comments are in it with
#: nothing to regenerate. Each is the arguments after `python`, the script's
#: path relative to the tree's root.
#: The contract surface, which a scaffold makes stale too but which needs q.
_CONTRACT_SURFACE = (str(DERIVE_SCRIPT), "contract-surface")
#: What else needs q, in order (#2461): q_facts.py, which records a new
#: source's transport and a worker's dataset - `uqs config sources stub` reads
#: it - then tableproperties.csv, which reads q_facts.py for getdata's table
#: list, then the contract surface.
_WITH_Q: tuple[tuple[str, ...], ...] = (
    (str(DERIVE_SCRIPT), "q-facts"),
    (str(DERIVE_SCRIPT), "table-properties"),
    _CONTRACT_SURFACE,
)
_DERIVED: tuple[tuple[str, ...], ...] = (
    (str(DERIVE_SCRIPT), "plant-schema"),
    # reads plant_schema.json: a table copied with --schema-from carries its sorting
    (str(DERIVE_SCRIPT), "sort-config"),
    (str(DERIVE_SCRIPT), "operational-docs"),
)


def derived_command(derived: tuple[str, ...]) -> str:
    """One of _DERIVED as a contributor types it."""
    return " ".join(("uv run python", *derived))


def _regenerate_derived(repo_root: Path) -> list[subprocess.CompletedProcess[str]]:
    """Rewrite every derived file a scaffold makes stale, and return each run.

    A scaffold that wrote its files and stopped there left the build red on
    files nobody is meant to edit. SUBPROCESSES rather than calls: this process
    imported the registry before the scaffold appended to it, so an in-process
    call would regenerate from the old one.
    """
    return [
        subprocess.run(
            [sys.executable, str(repo_root / script), *args],
            cwd=repo_root,
            capture_output=True,
            text=True,
            errors="replace",
            check=False,
        )
        for script, *args in _DERIVED
    ]


def _regenerate_with_q(repo_root: Path) -> list[subprocess.CompletedProcess[str]] | None:
    """Run each of _WITH_Q in order, or None when no q is installed.

    Separate from `_regenerate_derived` because these need q: they load the
    tree to read what is defined. Every scaffold adds `.qpipe.job.<name>`
    names, and a new table or source changes q_facts.py and getdata's table
    list, so without this their hooks and test_catalog.q fail on the next
    commit, for a change nobody made by hand.
    """
    if q_interpreter() is None:
        return None
    return [
        subprocess.run(
            [sys.executable, str(repo_root / script), *args],
            cwd=repo_root,
            capture_output=True,
            text=True,
            errors="replace",
            check=False,
        )
        for script, *args in _WITH_Q
    ]


def _report(derived: tuple[str, ...], regen: subprocess.CompletedProcess[str]) -> bool:
    if regen.returncode == 0:
        console.print(f"[green]regenerated[/] via {' '.join(derived)}")
        return True
    console.print(
        f"[red]could not regenerate[/] - run `{derived_command(derived)}` and fix what it reports:"
    )
    console.print(regen.stdout + regen.stderr, markup=False)
    return False


def report_regeneration(repo_root: Path) -> bool:
    """Regenerate everything a tree edit made stale, saying what each run did;
    whether every run that could run succeeded.

    The edit is already written either way, and a refusal here (the generator
    verifies every declared edge first) is information about the tree to act
    on, not a reason to pretend the edit did not happen. Whether it fails the
    command is the caller's to decide: `uqs job remove` does (#2843)."""
    ok = [_report(d, r) for d, r in zip(_DERIVED, _regenerate_derived(repo_root), strict=True)]
    with_q = _regenerate_with_q(repo_root)
    if with_q is None:
        steps = ", ".join(f"`{derived_command(d)}`" for d in _WITH_Q)
        console.print(
            f"[yellow]no q on PATH[/] - run {steps} where q is installed, or their "
            "--check hooks fail on the next commit"
        )
        return all(ok)
    ok += [_report(d, r) for d, r in zip(_WITH_Q, with_q, strict=True)]
    return all(ok)


def refuse_a_table_without_q(plan: ScaffoldPlan) -> None:
    """Refuse, before anything is written, a plan that defines a plant table
    on a machine with no q (#2916).

    plant-schema re-exports the plant through q, and every `uqs job new`
    reads that export first, refusing it as stale once plant_tables.q has
    changed. Written without q, the table left the export stale, so every
    later `job new` - even a --dry-run - was refused until q was installed
    or the scaffold undone by hand."""
    if q_interpreter() is None and any(a.path == TABLES_FILE for a in plan.actions):
        raise UqsError(
            f"{plan.name} defines a plant table in {TABLES_FILE.as_posix()}, and recording "
            f"it (`{derived_command(_DERIVED[0])}`) needs q - set $QCMD, or put q on PATH, "
            "and run this again. Nothing was written: without that export every later "
            "`uqs job new` is refused"
        )


#: The lock two `uqs job new` runs in one tree take turns on (#2919), at its
#: root - the one every bundle install takes too (#3241).
TREE_LOCK = generated.TREE_LOCK


@contextmanager
def tree_lock(repo_root: Path) -> Iterator[None]:
    """Hold the tree's scaffold lock from the first read of a file the plan
    appends to until its regeneration is done.

    Two runs at once each read profiles.py, plant_tables.q and the rest, and
    each wrote back what it had read plus its own lines: both exited 0 and one
    job's registrations were gone. Regeneration is inside too, or the first
    run's generators, reading the tree before the second's write, could finish
    last and write the derived files without it. A second run waits, and says
    so, rather than refusing: what it found on the tree was still right.
    """
    lock = repo_root / TREE_LOCK
    with generated.tree_lock(
        repo_root,
        on_wait=lambda: console.print(
            f"[yellow]waiting[/] for another `uqs job` writing this tree (it holds {lock})"
        ),
    ):
        yield


def write_plan(plan: ScaffoldPlan, repo_root: Path, *, dry_run: bool) -> None:
    """Print a plan and, unless --dry-run, write it and regenerate what it
    makes stale. The same for every shape. A regeneration that fails fails
    the command, the scaffold written, as `uqs job remove` does (#2843). A
    plan refused is refused before it is printed: a taken name got a page of
    next steps and then the refusal (ERRMSG3-11)."""
    try:
        refuse_a_table_without_q(plan)
        write.prepare(plan, repo_root)  # a dry run refuses what the real run would (#2827)
    except UqsError as exc:
        _die(exc)
    console.print(plan.render(), markup=False)
    console.print("  then regenerate: " + ", ".join(" ".join(d) for d in (*_DERIVED, *_WITH_Q)))
    try:
        if dry_run:
            console.print(dry_run_note())
            return
        with tree_lock(repo_root):
            written = write.apply_plan(plan, repo_root)
            console.print(f"\n[green]scaffolded {len(written)} file(s)[/]")
            regenerated = report_regeneration(repo_root)
    except (UqsError, OSError) as exc:  # a write failure is one line, not a traceback (#3468)
        _die(UqsError(str(exc)) if isinstance(exc, OSError) else exc)
    for note in plan.notes:
        console.print("  [yellow]next[/]", Text(note))
    if not regenerated:
        _die(
            UqsError(
                f"scaffolded {plan.name}, but the tree does not regenerate - fix what is "
                "reported above, or undo the files listed above with git"
            )
        )
