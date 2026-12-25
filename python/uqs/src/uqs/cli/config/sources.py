"""`uqs config sources`: which sources.csv the stack reads, and what is in it.

Its own module rather than more of cli/config/config.py, which is about one
process's process.csv row; this is about what every external source
connects to (#718). See uqs.stack.source_settings for the file's rules.
"""

from __future__ import annotations

from typing import Annotated

import typer
from rich.markup import escape
from rich.table import Table
from typer.core import TyperGroup

from uqs.cli.common.concepts import SourceArg
from uqs.cli.common.safety import ChangesState, Effect, dry_run_note
from uqs.cli.common.shared import _die, _paths, console
from uqs.cli.config.config import config_app
from uqs.model import transports
from uqs.paths import UqsError
from uqs.stack import source_settings


class _ReadsAlone(TyperGroup):
    """`config sources` with no command after it only reads, so `--target` asks nothing."""

    effect = Effect.READ_ONLY


sources_app = typer.Typer(
    cls=_ReadsAlone,
    add_completion=False,
    invoke_without_command=True,
    help="The sources the stack reads: check, stub.\n\n"
    "Alone, show which sources.csv the stack reads, and each configured source - never a "
    "secret; check one against its declaration, or stub a placeholder row.",
)
config_app.add_typer(sources_app, name="sources")


@sources_app.callback()
def sources_show(ctx: typer.Context) -> None:
    """The selected sources.csv and, per source, where its credential comes
    from and anything that would stop it connecting. Secrets are reported as
    set or not set, never shown."""
    if ctx.invoked_subcommand is not None:
        return
    paths = _paths()
    try:
        path, rows = source_settings.describe(paths, transports.names())
    except UqsError as exc:
        _die(exc)
    searched = ", ".join(str(p) for p in source_settings.layers(paths))
    if path is None:
        console.print(
            f"no sources.csv in any config layer (looked in {searched}) - every source "
            "uses UQF_SOURCE_CRED_<SOURCE> or its fixture",
            markup=False,
        )
        return
    console.print(f"reading {path}", markup=False)
    if not rows:
        console.print(
            "no source has a row - every source uses UQF_SOURCE_CRED_<SOURCE> or its fixture"
        )
        return
    table = Table()
    for col in ("source", "transport", "credential from", "secret_env", "problems"):
        table.add_column(col)
    for row in rows:
        shared = row.get("shared_by") or []
        cells = (
            row["source"] + (f" (shared by {', '.join(shared)})" if shared else ""),
            row["transport"],
            row["origin"],
            row["secret_env"],
            "; ".join(row["problems"]) or "-",
        )
        table.add_row(*(escape(str(c)) for c in cells))  # the file's text, never markup
    console.print(table)


@sources_app.command("stub", cls=ChangesState)
def sources_stub(
    source: SourceArg,
    dry_run: Annotated[
        bool, typer.Option("--dry-run", "-n", help="Show the row it would add; write nothing")
    ] = False,
) -> None:
    """Add a placeholder row for SOURCE to the operator's sources.csv.

    The row is SCAFFOLDED, in the operator's sources.csv (the
    application layer, gitignored). Keeps every row the stack reads now and
    never changes an existing one; the source refuses to connect until its
    setting is written."""
    paths = _paths()
    try:
        names = transports.names()
        transport = source_settings.declared_transport(source)
        console.print(
            source_settings.add_stub(paths, source, transport, names, dry_run), markup=False
        )
        if dry_run:
            console.print(dry_run_note())
    except UqsError as exc:
        _die(exc)
