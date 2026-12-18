"""`uqs data alter`: change one table across an HDB - reorder, rename,
attribute, cast, or undo one of those - dry run by default (#1755).

Only partitions holding the table are touched; partitions that disagree on
its shape are refused before any write; a journal is written beside the HDB
before the first write and `--undo JOURNAL` reverses the run; every partition
is read again at the end. All of that is scripts/hdb/alter.q's
(stack/hdb_alter.py); cli/data/hdb_scope.py resolves the HDB and runs it.
"""

from __future__ import annotations

from pathlib import Path
from typing import Annotated

import typer

from uqs.cli.common import completion, safety
from uqs.cli.common.json_out import json_opt
from uqs.cli.common.renames import refused
from uqs.cli.common.safety import ConfirmsOnServer
from uqs.cli.common.shared import BasePortOpt, _die, data_app
from uqs.cli.data.hdb_scope import ApplyOpt, AttachOpt, HdbOpt, YesOpt, _table, resolve, run_scoped
from uqs.generated.q_facts import Q_ATTRIBUTES
from uqs.paths import UqsError, UqsUsageError
from uqs.stack.hdb_alter import Request

#: What `--attr COL:` takes to clear an attribute - scripts/hdb/alter.q's word.
CLEAR_ATTRIBUTE = "none"

AlterJson = json_opt(
    '{"ok", "hdb", "resolved_from", "ssh", "warnings", "plan", "result", "dry_run", '
    '"nothing_to_do", "overrides", '
    '"overrides_log"} - plan and result are what hdb/alter.q reports: partitions, shapes, '
    "steps, journal, final_check; overrides are the waivers given, as data check reports them"
)


@data_app.command(
    "alter",
    cls=refused(
        {}, ConfirmsOnServer,
        extra_argument="`data alter TABLE` is now `data alter --table TABLE`, as on the other "
        "data commands",
    ),
)  # fmt: skip
def hdb_alter(
    table: Annotated[
        str | None,
        typer.Option(
            "--table",
            metavar="TABLE",
            help="Change this table, one per run (default with --attachment: the attachment's own)",
            autocompletion=completion.plant_table,
            show_default=False,
        ),
    ] = None,
    attach: AttachOpt = None,
    hdb: HdbOpt = None,
    base_port: BasePortOpt = None,
    reorder: Annotated[
        str | None,
        typer.Option("--reorder", help="C1,C2,...: every existing column, in a new order"),
    ] = None,
    rename: Annotated[
        list[str] | None,
        typer.Option(
            "--rename", help="OLD:NEW - rename a column (file and .d); one operation per run"
        ),
    ] = None,
    attr: Annotated[
        list[str] | None,
        typer.Option(
            "--attr",
            help=f"COL:{'|'.join((*Q_ATTRIBUTES, CLEAR_ATTRIBUTE))} - set or clear a column's "
            "attribute; one per run",
        ),
    ] = None,
    cast: Annotated[
        list[str] | None,
        typer.Option(
            "--cast",
            help="COL:TYPE - cast a column (long, float, ... or a type letter); never "
            "to or from symbol; one per run",
        ),
    ] = None,
    value_map: Annotated[
        list[str] | None,
        typer.Option(
            "--map",
            help="COL:FROM=TO,FROM=TO - replace a symbol column's values by longs through a "
            "one-to-one map, e.g. side:buy=1,sell=-1; one per run",
        ),
    ] = None,
    undo: Annotated[
        str | None,
        typer.Option("--undo", help="A run's journal (as the plan names it): reverse that run"),
    ] = None,
    apply: ApplyOpt = False,
    yes: YesOpt = False,
    override: safety.OverrideOpt = None,
    reason: safety.ReasonOpt = None,
    as_json: AlterJson = False,
) -> None:
    """Change one table in every partition that holds it, and only those.

    One operation per run: --reorder, --rename, --attr, --cast, --map, or --undo of
    an earlier run. Name the HDB with --attachment ATTACHMENT (run on the stack's host),
    --hdb DIR, or `uqs --target TARGET data alter ...` for a release's own;
    with none, this runtime's. Shows the plan and writes nothing unless
    --apply, which asks first (--yes does not). Refused when the partitions
    holding the table disagree on its columns, order or types - `data check`
    repairs a missing table, anything else is for a person to decide. With
    --attachment, the attachment must be verified and pin its HDB - for the
    plan too, as an attached backfill's plan is refused;
    `--override unverified-attachment --reason TEXT` waives that one, warned
    and recorded. The end-of-day fence is never waived here: a change of shape
    racing an end of day leaves partitions of two shapes.
    """
    try:
        waived = safety.given("data alter", override, reason)
        given = {
            "reorder": reorder,
            "rename": _rename(_one("--rename", rename)),
            "attr": _one("--attr", attr),
            "cast": _one("--cast", cast),
            "map": _one("--map", value_map),
            "undo": undo,
        }
        chosen = {k: v for k, v in given.items() if v is not None}
        if len(chosen) != 1:
            raise UqsUsageError(
                "give one operation: --reorder, --rename, --attr, --cast, --map or --undo"
                + (f" (not {len(chosen)})" if chosen else "")
            )
        (op, value), *_ = chosen.items()
        handle = resolve(
            attach, hdb, writes=True, command="data alter", waived=waived, base_port=base_port
        )
        if op == "undo" and handle.kind != "target" and not handle.ssh:
            # alter.q runs with cwd = the repo root: a relative journal, as --hdb is,
            # is the operator's, resolved here (ERRMSG3-5)
            value = str(Path(value).expanduser().resolve())
        name = _table(handle, table, required=op != "undo")
        req = Request(handle.hdb, name, op, value)
        what = f"Undo {value}" if op == "undo" else f"{op} {value} on {name}"
        run_scoped(handle, req, apply=apply, yes=yes, as_json=as_json, what=what)
    except UqsError as exc:
        _die(exc)


def _one(flag: str, values: list[str] | None) -> str | None:
    """The one value of a repeatable `data` option (#1856): `data migrate`
    takes several, and an alter is one operation per run."""
    if values and len(values) > 1:
        raise UqsError(f"{flag} once: an alter is one operation per run (not {len(values)})")
    return values[0] if values else None


def _rename(value: str | None) -> str | None:
    """`--rename OLD:NEW`, as `data migrate` spells it (#1856), passed as given: the
    plan and the journal print it as typed (#3239). hdb/alter.q reads OLD=NEW too,
    so a journal written before then still undoes and resumes."""
    if value is None:
        return None
    old, sep, new = value.partition(":")
    if not sep or not old or not new:
        raise UqsError(f"--rename {value!r} must be OLD:NEW")
    return value
