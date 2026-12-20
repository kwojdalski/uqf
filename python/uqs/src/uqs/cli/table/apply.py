"""`uqs table apply --experimental`: add the columns plant_tables.q now declares at the END of a
   table
to the RUNNING stack, with no restart (stack/live_schema.py has the rules and the order).

A dry run by default: it prints what it would add, who is subscribed and whether each takes the
notice, the memory the new column needs, and every reason it would refuse. `--apply` asks, then
regenerates the plant metadata, fills the column into earlier HDB partitions, reloads the readers
and
changes the plant. Off by default and experimental: without `--experimental` it refuses and names
the
restart that does the same thing safely.
"""

from __future__ import annotations

import os
from pathlib import Path
from typing import Annotated

import typer

from uqs import remedy, state
from uqs.attach import config as attach_config
from uqs.cli.common import completion, safety
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ConfirmsOnServer
from uqs.cli.common.shared import BasePortOpt, _die, _paths, app, console
from uqs.model import plant_metadata_gen
from uqs.paths import UqsError, UqsUsageError, repo_root
from uqs.stack import generated, hdb_alter, hdb_fill, live_schema
from uqs.stack.hdb_types import declared_schema
from uqs.stack.live_schema_plant import IpcPlant

table_app = typer.Typer(
    no_args_is_help=True,
    add_completion=False,
    help="Live tables: apply.\n\nAdd a column to a running stack without a restart (experimental).",
)
app.add_typer(table_app, name="table")

ApplyJson = json_opt(
    '{"ok", "table", "added": [{"column", "type"}], "refusals", "warnings", "subscribers": '
    '[{"handle", "who", "capable"}], "memory": [{"process", "rows", "bytes", "free"}], "dry_run", '
    '"nothing_to_do", "applied", "outcomes", "readers", "next_steps"}'
)


def _wdb_dir(paths) -> Path:
    return paths.torqdata / "wdbhdb"


def _document(
    p: live_schema.Plan, *, dry_run: bool, done: live_schema.Result | None = None
) -> dict:
    doc = {
        "ok": p.ok or p.nothing_to_do,
        "table": p.table,
        "added": [{"column": n, "type": t} for n, t in p.added],
        "refusals": p.refusals,
        "warnings": p.warnings,
        "subscribers": p.subscribers,
        "memory": p.memory,
        "dry_run": dry_run,
        "nothing_to_do": p.nothing_to_do,
        "applied": done is not None,
        "outcomes": done.outcomes if done else [],
        "readers": done.readers if done else [],
        "next_steps": done.next_steps if done else [],
    }
    return doc


def _show(p: live_schema.Plan) -> None:
    if p.nothing_to_do:
        console.print(f"{p.table}: the plant already has every column plant_tables.q declares")
        return
    if p.added:
        console.print(
            f"{p.table}: add " + ", ".join(f"{n} ({t})" for n, t in p.added) + " at the end"
        )
    for s in p.subscribers:
        how = (
            "takes the notice"
            if s["capable"]
            else "PLAIN: keeps the old shape; it will fail a restart replay of today's log"
            " until restarted on the new code"
        )
        console.print(f"  subscriber {s['who']} (handle {s['handle']}): {how}")
    for m in p.memory:
        console.print(
            f"  {m['process']}: {m['rows']:,} rows, {m['bytes']:,} bytes for the new column(s)"
        )
    for w in p.warnings:
        console.print(f"[yellow]warning:[/] {w}")
    for r in p.refusals:
        console.print(f"[red]refused:[/] {r}")


@table_app.command("apply", cls=ConfirmsOnServer)
def table_apply(
    table: Annotated[
        list[str],
        typer.Option(
            "--table",
            metavar="TABLE",
            help="Add plant_tables.q's new columns to this table - one per run",
            autocompletion=completion.plant_table,
        ),
    ],
    experimental: Annotated[
        bool,
        typer.Option(
            "--experimental",
            help="Acknowledge that this is experimental: without it, the change is refused",
        ),
    ] = False,
    base_port: BasePortOpt = None,
    apply: safety.ApplyOpt = False,
    yes: safety.ApplyYesOpt = False,
    as_json: ApplyJson = False,
) -> None:
    """Add the columns plant_tables.q declares at the end of TABLE to the running stack.

    Shows the plan and changes nothing unless --apply, which asks first (--yes answers). Only
    columns
    appended at the end of an unkeyed table can be added; anything else, a table the WDB already
    saved
    today, a day roll close by, an attachment or --target is refused with the reason, and the
    restart
    that does it safely. The change lasts until end of day or a restart; both start again from
    plant_tables.q. The plant must have been started with UQF_EXPERIMENTAL_LIVE_SCHEMA=1.
    """
    try:
        if len(table) != 1:
            raise UqsUsageError("--table once: a live change is one table per run")
        name = table[0]
        paths = _paths()
        found = plant_metadata_gen.export(repo_root())
        declared = live_schema.declared_columns(found, name)
        plant = IpcPlant(paths, base_port)
        p = live_schema.plan(
            name,
            declared,
            plant,
            experimental=experimental,
            on_target=bool(os.environ.get(remedy.VIA_TARGET_ENV)),
            attachments=attach_config.names(),
            wdb_dir=_wdb_dir(paths),
        )
        if not apply or not p.ok:
            if as_json:
                emit(_document(p, dry_run=True))
            else:
                _show(p)
                if p.ok:
                    console.print(safety.dry_run_note("with --apply"))
            if p.refusals:
                raise typer.Exit(code=1)
            return
        safety.json_needs_yes(as_json, yes, "change the running stack")
        if not as_json:
            _show(p)
        safety.confirm(
            f"Add the column(s) to {name} in the running stack, with no restart?", yes=yes
        )
        done = live_schema.apply(
            p,
            plant,
            regenerate=lambda: _regenerate(paths),
            fill=lambda: _fill(paths),
            reload=lambda: hdb_alter.reload_own_readers(paths, base_port),
        )
        if as_json:
            emit(_document(p, dry_run=False, done=done))
        else:
            _report(done)
    except UqsError as exc:
        _die(exc)


def _regenerate(paths) -> bool:
    """plant_schema.json, then the database.q the plant's own start would load."""
    wrote = plant_metadata_gen.write(repo_root())
    state.write_atomic(paths.generated_schema, declared_schema(paths))
    return wrote


def _fill(paths) -> bool:
    """The new column into every earlier partition, under the HDB's write lock and the lifecycle
    lock."""
    with generated.lifecycle_lock(paths, wait=0), hdb_alter.write_lock(paths, op="table apply"):
        return hdb_fill.fill_hdb_partitions(paths, strict=True)


def _report(done: live_schema.Result) -> None:
    console.print(f"{done.plan.table}: added in the running stack")
    for o in done.outcomes:
        console.print(f"  {o.get('who')} (handle {o.get('handle')}): {o.get('outcome')}")
    for r in done.readers:
        console.print(f"  {r['process']}: {r['outcome']}")
    for line in done.next_steps:
        console.print(f"[dim]next:[/] {line}")
