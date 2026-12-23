"""`uqs data sym check` and `uqs data sym compact`: an HDB's enumeration domains (#3494).

Every decision is scripts/hdb/sym.q's (stack/hdb_sym.py runs it); this layer names the
HDB as every data command does, shows the report or the plan, asks before a write,
and asks the readers to reload after one.
"""

from __future__ import annotations

from pathlib import Path
from typing import Annotated, Any

import typer
from rich.markup import escape

from uqs.cli.common import safety
from uqs.cli.common.concepts import NonEmptyPath
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ConfirmsOnServer
from uqs.cli.common.shared import BasePortOpt, _die, console, data_app
from uqs.cli.data.hdb_scope import (
    ON_TARGET,
    ApplyOpt,
    AttachOpt,
    Handle,
    HdbOpt,
    YesOpt,
    confirm,
    done_without_default_hdb,
    local_hdb,
    readers,
    resolve,
)
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import hdb_sym

sym_app = typer.Typer(
    no_args_is_help=True,
    add_completion=False,
    help="An HDB's sym file and other enumeration domains: check, compact.",
)
data_app.add_typer(sym_app, name="sym")

#: Why an attached stack's HDB is not compacted here, nor checked, for one rule.
NOT_ATTACHED = (
    "a compaction needs every reader of the HDB reloaded and its writers stopped, which only "
    "this runtime's own stack, or an HDB named with --hdb, is asked to do here"
)

WdbOpt = Annotated[
    Path | None,
    typer.Option(
        "--wdb",
        click_type=NonEmptyPath(path_type=Path),
        help=(
            "The WDB save directory whose splays are enumerated against this HDB's sym "
            "file; a compaction refuses while it holds anything. This runtime's own HDB "
            "names its own"
        ),
    ),
]
NoWdbOpt = Annotated[
    bool,
    typer.Option(
        "--no-wdb",
        help="Say no WDB saves into this HDB, for one named with --hdb that is not this runtime's",
    ),
]

CheckJson = json_opt(
    '{"hdb", "domains": [{domain, file, entries, bytes, used, unused, duplicates, columns, '
    'problems}], "problems", "blockers", "status", "exit_code"}'
)
CompactJson = json_opt(
    '{"hdb", "domains", "problems", "blockers", "steps": [{domain, entries, after, columns}], '
    '"status", "refused", "backup", "journal", "moved", "readers", "exit_code"}'
)


def _handle(
    attach: str | None, hdb: Any, command: str, *, writes: bool, base_port: int | None = None
):
    if ON_TARGET.get() is not None:
        raise UqsUsageError(f"{command} runs on this machine: run it on the target's host")
    root = local_hdb(attach, hdb, command=command, why=NOT_ATTACHED)
    return resolve(None, root, writes=writes, command=command, base_port=base_port)


def _wdb(handle: Handle, wdb: Path | None, no_wdb: bool) -> dict[str, Any]:
    """Which WDB save directory the compaction must find empty - the rule sym.q states.

    `--wdb DIR` names it, `--no-wdb` says there is none. Neither: this runtime's own
    HDB (named or not) has this runtime's WDB directory, and any other HDB is left for
    the script to refuse - it cannot see a WDB it was not told of."""
    if wdb is not None and no_wdb:
        raise UqsUsageError(
            "--wdb names a WDB save directory and --no-wdb says there is none: not both"
        )
    if wdb is not None:
        # absolute: sym.q runs from the repo root, a relative path would name another
        return {"wdb": str(wdb.expanduser().absolute())}
    if no_wdb:
        return {"no_wdb": True}
    own = handle.paths
    if handle.kind == "runtime" or Path(handle.hdb).resolve() == own.hdb_dir.resolve():
        # a runtime that never wrote one has no such directory, and sym.q refuses a missing one
        wdb_dir = own.torqdata / "wdbhdb"
        return {"wdb": str(wdb_dir)} if wdb_dir.is_dir() else {"no_wdb": True}
    return {}


def _show(doc: dict[str, Any]) -> None:
    for d in doc.get("domains") or []:
        if d.get("entries") is None:
            # a domain that could not be read has no counts: its problem line says why
            console.print(f"{d['domain']}: unreadable, {d['columns']} column(s)", markup=False)
            continue
        console.print(
            f"{d['domain']}: {d['entries']} entries, {d['used']} used, {d['unused']} unused, "
            f"{d['duplicates']} duplicate(s), {d['columns']} column(s)",
            markup=False,
        )
    for p in doc.get("problems") or []:
        console.print(f"  [red]problem:[/] {escape(p)}")
    for b in doc.get("blockers") or []:
        console.print(f"  [yellow]a compaction would refuse:[/] {escape(b)}")
    for s in doc.get("steps") or []:
        console.print(
            f"compact {s['domain']}: {s['entries']} -> {s['after']} entries, "
            f"{s['columns']} column(s) re-enumerated",
            markup=False,
        )
    for key in ("refused", "failed"):
        if doc.get(key):
            console.print(f"[red]{key}:[/] {escape(doc[key])}")


@sym_app.command("check", cls=safety.ReadOnly)
def check(
    attach: AttachOpt = None,
    hdb: HdbOpt = None,
    wdb: WdbOpt = None,
    no_wdb: NoWdbOpt = False,
    as_json: CheckJson = False,
) -> None:
    """Check an HDB's enumeration domains, its sym file: what each holds and what is used.

    Every partition, every table, every enumerated column, nested ones too. A missing
    domain file, one that is not a symbol list, a column holding a position past the
    end - rows that read as blank symbols - a par.txt segment that is missing, a column
    this q cannot read, a table a killed write left in staging, and a compaction
    stopped part way are problems, and exit 1. The unused share and duplicate symbols
    are reported: `uqs data sym compact` removes them. What `compact` would refuse
    without the HDB being defective - a WDB save directory holding rows, a flat table
    enumerated against a domain - is listed, and does not exit 1."""
    try:
        handle = _handle(attach, hdb, "data sym check", writes=False)
        done_without_default_hdb(handle, hdb, as_json, "check")
        doc = hdb_sym.run(
            handle.paths, handle.hdb, compact=False, apply=False, **_wdb(handle, wdb, no_wdb)
        )
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit(doc)
    else:
        console.print(f"{handle.hdb} ({handle.source})", markup=False)
        _show(doc)
        if doc.get("status") == "ok":
            console.print("[green]ok[/]")
    raise typer.Exit(code=int(doc.get("exit_code") or 0))


@sym_app.command("compact", cls=ConfirmsOnServer)
def compact(
    attach: AttachOpt = None,
    hdb: HdbOpt = None,
    base_port: BasePortOpt = None,
    wdb: WdbOpt = None,
    no_wdb: NoWdbOpt = False,
    apply: ApplyOpt = False,
    yes: YesOpt = False,
    as_json: CompactJson = False,
) -> None:
    """Rewrite each domain to hold only the symbols some column uses, each once.

    Shows the plan and writes nothing unless --apply, which asks first (--yes does
    not). Refused while the HDB has a problem or something this tool cannot see
    (`uqs data sym check` says which): a segment that is missing, a column it cannot
    read, a table a killed write left in staging, a flat table, a directory it cannot
    classify, a WDB save directory that holds rows or was not named. With --apply,
    holding the HDB exclusively from before it reads anything, until it is done: each
    domain is backed up beside the root, every
    re-enumerated column and the new domain are written beside their live files and
    read back, a journal records the renames, and then they are made and the whole
    HDB read again. A run stopped there stops every writer of the HDB until the next
    `--apply` finishes it - which refuses, moving nothing, if any file changed since.
    Values, attributes and compression are kept. The HDB's readers are asked to
    reload after."""
    try:
        handle = _handle(attach, hdb, "data sym compact", writes=True, base_port=base_port)
        where = _wdb(handle, wdb, no_wdb)
        plan = hdb_sym.run(handle.paths, handle.hdb, compact=True, apply=False, **where)
        if not as_json:
            console.print(f"{handle.hdb} ({handle.source})", markup=False)
            _show(plan)
        due = plan.get("status") == "interrupted" or (
            plan.get("status") == "planned" and plan.get("steps")
        )
        if not due or not apply:
            code = int(plan.get("exit_code") or 0)
            if as_json:
                emit(plan)
            else:
                if plan.get("status") == "planned" and not plan.get("steps"):
                    console.print("nothing to compact")
                elif plan.get("status") == "interrupted":
                    console.print("a compaction was stopped part way: --apply finishes it")
                # the note is a dry run's: not when --apply was given, nor when it was refused
                if not apply and code == 0:
                    console.print(safety.dry_run_note("with --apply"))
            raise typer.Exit(code=code)
        what = (
            "Finish the stopped compaction"
            if plan.get("status") == "interrupted"
            else "Compact the domains"
        )
        confirm(handle, what, yes=yes, as_json=as_json)
        # the plan shown and confirmed is the plan the script must find under its hold
        result = hdb_sym.run(
            handle.paths,
            handle.hdb,
            compact=True,
            apply=True,
            planned=hdb_sym.planned_spec(plan),
            **where,
        )
        result["readers"] = readers(handle) if result.get("status") == "applied" else []
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit(result)
    else:
        status = result.get("status")
        console.print(f"[{'green' if status == 'applied' else 'red'}]{status}[/]")
        for key in ("refused", "failed"):
            if result.get(key):
                console.print(f"  {key}: {result[key]}", markup=False)
        if result.get("backup"):
            console.print(f"  the old domain(s): {result['backup']}", markup=False)
        for r in result["readers"]:
            console.print(f"  reload {r['process']}: {r['outcome']} - {r['detail']}", markup=False)
    raise typer.Exit(code=int(result.get("exit_code") or 0))
