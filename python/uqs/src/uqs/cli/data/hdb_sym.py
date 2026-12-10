"""`uqs data sym check` and `uqs data sym compact`: an HDB's enumeration domains (#3494).

Every decision is scripts/hdb/sym.q's (stack/hdb_sym.py runs it); this layer names the
HDB as every data command does, shows the report or the plan, asks before a write,
and asks the readers to reload after one.
"""

from __future__ import annotations

from typing import Any

import typer

from uqs.cli.common import safety
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ConfirmsOnServer
from uqs.cli.common.shared import BasePortOpt, _die, console, data_app
from uqs.cli.data.hdb_scope import (
    ON_TARGET,
    ApplyOpt,
    AttachOpt,
    HdbOpt,
    YesOpt,
    confirm,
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

CheckJson = json_opt(
    '{"hdb", "domains": [{domain, file, entries, bytes, used, unused, duplicates, columns, '
    'problems}], "problems", "status", "exit_code"}'
)
CompactJson = json_opt(
    '{"hdb", "domains", "problems", "steps": [{domain, entries, after, columns}], "status", '
    '"backup", "journal", "moved", "readers", "exit_code"}'
)


def _handle(
    attach: str | None, hdb: Any, command: str, *, writes: bool, base_port: int | None = None
):
    if ON_TARGET.get() is not None:
        raise UqsUsageError(f"{command} runs on this machine: run it on the target's host")
    root = local_hdb(attach, hdb, command=command, why=NOT_ATTACHED)
    return resolve(None, root, writes=writes, command=command, base_port=base_port)


def _show(doc: dict[str, Any]) -> None:
    for d in doc.get("domains") or []:
        console.print(
            f"{d['domain']}: {d['entries']} entries, {d['used']} used, {d['unused']} unused, "
            f"{d['duplicates']} duplicate(s), {d['columns']} column(s)",
            markup=False,
        )
    for p in doc.get("problems") or []:
        console.print(f"  [red]problem:[/] {p}")
    for s in doc.get("steps") or []:
        console.print(
            f"compact {s['domain']}: {s['entries']} -> {s['after']} entries, "
            f"{s['columns']} column(s) re-enumerated",
            markup=False,
        )


@sym_app.command("check", cls=safety.ReadOnly)
def check(attach: AttachOpt = None, hdb: HdbOpt = None, as_json: CheckJson = False) -> None:
    """Check an HDB's enumeration domains, its sym file: what each holds and what is used.

    Every partition, every table, every enumerated column, nested ones too. A missing
    domain file, one that is not a symbol list, a column holding a position past the
    end - rows that read as blank symbols - and a compaction stopped part way are
    problems, and exit 1. The unused share and duplicate symbols are reported:
    `uqs data sym compact` removes them."""
    try:
        handle = _handle(attach, hdb, "data sym check", writes=False)
        doc = hdb_sym.run(handle.paths, handle.hdb, compact=False, apply=False)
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
    apply: ApplyOpt = False,
    yes: YesOpt = False,
    as_json: CompactJson = False,
) -> None:
    """Rewrite each domain to hold only the symbols some column uses, each once.

    Shows the plan and writes nothing unless --apply, which asks first (--yes does
    not). Refused while a domain has a problem (`uqs data sym check`). With --apply,
    holding the HDB exclusively: each domain is backed up beside the root, every
    re-enumerated column and the new domain are written beside their live files,
    a journal records the renames, and then they are made - a run stopped there is
    finished by the next `--apply`. Values, attributes and compression are kept. The
    HDB's readers are asked to reload after."""
    try:
        handle = _handle(attach, hdb, "data sym compact", writes=True, base_port=base_port)
        plan = hdb_sym.run(handle.paths, handle.hdb, compact=True, apply=False)
        if not as_json:
            console.print(f"{handle.hdb} ({handle.source})", markup=False)
            _show(plan)
        due = plan.get("status") == "interrupted" or (
            plan.get("status") == "planned" and plan.get("steps")
        )
        if not apply or not due:
            if as_json:
                emit(plan)
            else:
                if plan.get("status") == "planned" and not plan.get("steps"):
                    console.print("nothing to compact")
                elif plan.get("status") == "interrupted":
                    console.print("a compaction was stopped part way: --apply finishes it")
                console.print(safety.dry_run_note("with --apply"))
            raise typer.Exit(code=int(plan.get("exit_code") or 0))
        what = (
            "Finish the stopped compaction"
            if plan.get("status") == "interrupted"
            else "Compact the domains"
        )
        confirm(handle, what, yes=yes, as_json=as_json)
        result = hdb_sym.run(handle.paths, handle.hdb, compact=True, apply=True)
        result["readers"] = readers(handle) if result.get("status") == "applied" else []
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit(result)
    else:
        status = result.get("status")
        console.print(f"[{'green' if status == 'applied' else 'red'}]{status}[/]")
        if result.get("backup"):
            console.print(f"  the old domain(s): {result['backup']}", markup=False)
        for r in result["readers"]:
            console.print(f"  reload {r['process']}: {r['outcome']} - {r['detail']}", markup=False)
    raise typer.Exit(code=int(result.get("exit_code") or 0))
