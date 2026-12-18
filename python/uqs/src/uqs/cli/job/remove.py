"""`uqs job remove`: undoing what `uqs job new` wrote.

Its own module because create.py is at its size limit, and because removing is
not a variation of creating: uqs job new works from the command's arguments, this
from the tree. The planning is scaffold/remove.py's; this confirms, applies,
and regenerates what the removal made stale - the same derived files uqs job new
regenerates, since the job graph and the man registry named the job.
"""

from __future__ import annotations

import contextlib
from typing import Annotated

import typer
from rich.markup import escape
from rich.text import Text

from uqs.cli.common import safety
from uqs.cli.common.concepts import job_arg
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ChangesState, OverrideOpt, ReasonOpt, dry_run_note
from uqs.cli.common.shared import (
    EXIT_REFUSED,
    JOB_AUTHORING_PANEL,
    _die,
    _paths,
    console,
    job_app,
    log,
)
from uqs.cli.job.regenerate import report_regeneration, tree_lock
from uqs.paths import UqsError
from uqs.scaffold.remove import plan_removal
from uqs.scaffold.remove_policy import EVEN_IF_EDITED

_NameOpt = job_arg(
    "A job `uqs job new` scaffolded, as it named it (a backfill by its NAME, a reaction by "
    "its own). A job a sidecar bundle installed is refused: it is the bundle's to replace"
)
RemoveJson = json_opt(
    '{"job", "deletes", "edits", "notes", "references", "dry_run", "ok"} - what goes, '
    "and the lines outside it that still name the job"
)


def _document(removal, dry_run: bool) -> dict:
    """The removal as --json prints it (#3088 item 41)."""
    return {"job": removal.name, "deletes": [str(p) for p in removal.deletes],
            "edits": [str(p) for p in removal.rewrites], "notes": removal.notes,
            "references": [r.render() for r in removal.references], "dry_run": dry_run,
            "ok": True}  # fmt: skip


def _replanned(repo_root, confirmed, force: bool):
    """The removal planned again under the tree lock, from the files as they are now: the
    plan shown holds each edited file's whole new text, and written back after another
    `uqs job` appended to it, it dropped that run's lines. Refused when what goes is no
    longer what was confirmed."""
    removal = plan_removal(repo_root, confirmed.name, force=force)
    if (removal.deletes, list(removal.rewrites)) != (confirmed.deletes, list(confirmed.rewrites)):
        raise UqsError(
            f"the tree changed while removing {confirmed.name} was confirmed - nothing was "
            "removed; run it again to see what it would remove now"
        )
    return removal


class _Unregenerated(UqsError):
    """A removal written whose tree no longer regenerates, with what regeneration said."""

    def __init__(self, message: str, report: list[str]) -> None:
        super().__init__(message)
        self.report = report

    def json_details(self) -> dict:
        return {"regeneration": self.report}


@job_app.command(
    "remove",
    rich_help_panel=JOB_AUTHORING_PANEL,
    cls=ChangesState,
)
def remove_job(
    name: _NameOpt,
    dry_run: Annotated[
        bool, typer.Option("--dry-run", "-n", help="Print what would be removed, remove nothing")
    ] = False,
    override: OverrideOpt = None,
    reason: ReasonOpt = None,
    yes: Annotated[bool, typer.Option("--yes", "-y", help="Do not ask before removing")] = False,
    strict: Annotated[
        bool,
        typer.Option(
            "--strict",
            help="Refuse while anything else in the tree still names the job, its process, "
            "its source or its tables",
        ),
    ] = False,
    as_json: RemoveJson = False,
) -> None:
    """Undo a scaffold: the job's files, its table, and every line uqs job new added.

    Takes a job `uqs job new` wrote; a job `uqs job install` took from a sidecar
    bundle is refused, as the install it came from is the bundle's to redo.
    Only files the scaffold wrote go. A table the job published is kept when
    anything else in the tree uses it, and a backfill's source when anything
    else reads it. A job another job depends on - a twin, a reaction on the
    dataset only it fills, or a subscriber to a table only it publishes - is
    refused until that one is removed. A file
    whose SCAFFOLDED marker is gone has been written, and is refused without
    `--override even-if-edited --reason TEXT`. Exits 1 when what the removal
    leaves no longer regenerates.

    Every other line that still names what goes - an example, a docs page, a
    diagram - is listed with its line number and left alone; --strict refuses
    while any remain.

        uqs job remove fx_rates --dry-run
    """
    repo_root = _paths().repo_root
    try:
        waived = safety.given("job remove", override, reason)
        force = EVEN_IF_EDITED in waived
        if force:
            log.warning(
                "uqs job remove: --override {} ({})", EVEN_IF_EDITED, waived[EVEN_IF_EDITED]
            )
        removal = plan_removal(repo_root, name, force=force)
    except UqsError as exc:
        _die(exc)
    refused = strict and bool(removal.references)  # what the real run refuses on
    refusal = UqsError(
        f"--strict: {len(removal.references)} line(s) outside this removal still name "
        f"{removal.name} - edit them, then run it again"
    )
    if as_json and dry_run:
        # the real run's refusal, said: ok:true would read as "go ahead"
        emit(_document(removal, dry_run) | ({"ok": False} if refused else {}))
        if refused:
            raise typer.Exit(code=EXIT_REFUSED)
        return
    if not as_json:
        console.print(escape(removal.render()))
    if dry_run:
        if refused:
            console.print("[yellow]--strict would refuse: the lines above still name it[/]")
        console.print(dry_run_note())
        if refused:
            _die(refusal)  # the dry run exits as the real run does (#3466)
        return
    if refused:
        _die(refusal)
    try:
        safety.json_needs_yes(as_json, yes, "remove the job")
        safety.confirm("Remove these?", yes=yes)
        with tree_lock(repo_root):  # as `job new` writes: a concurrent append is not lost (#2919)
            removal = _replanned(repo_root, removal, force)
            removal.apply(repo_root)
            if not as_json:
                console.print(f"\n[green]removed {removal.name}[/]")
            with console.capture() if as_json else contextlib.nullcontext() as captured:
                regenerated = report_regeneration(repo_root)
    except UqsError as exc:
        _die(exc)
    if not regenerated:
        # The removal is written, but what it left does not regenerate - a
        # tree that may no longer load must not read as success to a script (#2843).
        # --json captured the report: the document carries it, as `regeneration`
        report = [] if captured is None else Text.from_ansi(captured.get()).plain.split("\n")
        _die(
            _Unregenerated(
                f"removed {removal.name}, but the tree no longer regenerates - fix what is "
                f"{'in `regeneration`' if as_json else 'reported above'}, or restore the "
                "removed files from git",
                [line for line in report if line.strip()],
            )
        )
    if as_json:
        emit(_document(removal, dry_run))
