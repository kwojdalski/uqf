"""`uqs data check`: which HDB partitions lack a table or a column, and -
with --apply, after asking - the empty table or null column written in.

Two scopes (#1755). Without --table, --attachment or --hdb it judges this
runtime's own HDB against every table this runtime declares, as it always
has: stack/hdb_layout.py asks q which partitions there are (in the segments
par.txt names, for a segmented database - #1783), stack/hdb_shape.py judges
what they hold, scripts/hdb/fill.q fills it, and
stack/hdb_types.py compares the stored types. With any of them it
checks ONE table in the HDB they name - an attached stack's, say, where
filling uqf's whole schema would add tables production never asked for - and
fills only the partitions lacking it, from this runtime's declaration of the
table when there is one, else from a partition that holds it
(scripts/hdb/alter.q -fill, cli/data/hdb_scope.py).
"""

from __future__ import annotations

import tempfile
from pathlib import Path
from typing import Annotated

import typer

from uqs import state
from uqs.cli.common import completion, safety, shared
from uqs.cli.common.json_out import Verbatim, emit, json_opt
from uqs.cli.common.safety import ConfirmsOnServer
from uqs.cli.common.shared import EXIT_REFUSED, BasePortOpt, _die, _paths, console, data_app
from uqs.cli.data.hdb_scope import (
    ApplyOpt,
    AttachOpt,
    HdbOpt,
    YesOpt,
    _table,
    confirm,
    print_readers,
    resolve,
    run_scoped,
    tables_given,
)
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import (
    generated,
    hdb_alter,
    hdb_fill,
    hdb_layout,
    hdb_shape,
    hdb_sorting,
    hdb_types,
    left_over,
)
from uqs.stack.hdb_alter import Request
from uqs.timerange import DAY_FORMS, parse_day

CheckJson = json_opt(
    '{"ok", "whole", "hdb", "present", "segmented", "partitions", '
    '"missing_tables": {partition: [table]}, '
    '"missing_columns": {partition: {table: [column]}}, "types_checked", "type_changes": [...], '
    '"unsorted": [{partition, table, why}], "source_time_order": [{partition, table, checked, '
    'backwards, null_pairs}], "hdb_unmounted": reason | null, '
    '"days_not_in_hdb": [date]} '
    '- or, with --table, --attachment or --hdb, {"ok", "hdb", "resolved_from", "plan", '
    '"result", "overrides": [{override, reason, requested, needed, accepted, effect}], '
    '"overrides_log", ...}'
)


@data_app.command("check", cls=ConfirmsOnServer)
def hdb_check(
    table: Annotated[
        list[str] | None,
        typer.Option(
            "--table",
            metavar="TABLE",
            help="Check and fill only this table (default with --attachment: the attachment's "
            "own); repeatable, and TABLE,TABLE also works",
            autocompletion=completion.plant_table,
        ),
    ] = None,
    template: Annotated[
        str | None,
        typer.Option(
            "--template",
            metavar="DATE",
            help=f"The partition ({DAY_FORMS}) whose table is the schema to fill from, when "
            "this runtime declares none (default: the latest holding it)",
        ),
    ] = None,
    attach: AttachOpt = None,
    hdb: HdbOpt = None,
    base_port: BasePortOpt = None,
    apply: ApplyOpt = False,
    additive: Annotated[
        bool,
        typer.Option(
            "--additive",
            help="With --apply on the whole runtime: write only the missing tables and columns, "
            "never fold or rewrite a partition - safe beside a running stack (what deploy's "
            "--override fix-hdb runs)",
        ),
    ] = False,
    yes: YesOpt = False,
    override: safety.OverrideOpt = None,
    reason: safety.ReasonOpt = None,
    as_json: CheckJson = False,
) -> None:
    """Check the HDB for missing tables and columns, and columns of the wrong type.

    Reports HDB partitions missing a table or a column - the cause behind
    "./2015.01.07/arbitrage. OS reports: No such file or directory" -,
    columns stored as another type than the schema declares, and whole days
    that no end of day wrote, with the replay that writes each.

    A partitioned kdb+ database needs every table in every partition, each
    holding the same columns; a gap fails the whole query, naming whichever
    table sorts first. Without --table, --attachment or --hdb: this runtime's HDB,
    against every table it declares. With one: that table alone, in the HDB
    they name (`uqs --target TARGET data check` is a release's own). --apply
    shows the plan, asks, and writes only what is missing - additive: a table
    directory or column file that exists is never touched. On the whole runtime,
    --apply also migrates - folds the markout configuration columns and rewrites a
    partition out of its declared sort order - so stop the stack first; --apply
    --additive writes only what is missing and migrates nothing. With --attachment,
    --apply needs the attachment verified and pinning its HDB, as an attached
    backfill does; the plan alone writes nothing and takes any attachment.
    Before writing an attachment's HDB, no attached backfill may own it and no
    wdb writing it may be in or near its end of day. `--skip-eod-fence` and
    `--override unverified-attachment` waive those two checks, with --reason:
    warned, and recorded in the attachment's override log; the rest never are.
    """
    try:
        tables = tables_given(table)
    except UqsError as exc:
        _die(exc)
    # `is not None`: an empty value is given, and refused below, never "no scope"
    scoped = bool(tables or template is not None or attach is not None or hdb)
    if additive and (scoped or not apply):
        # accepted and ignored, as round two refused elsewhere (#3246, #3396 CLIA3-5)
        _die(
            UqsUsageError(
                "--additive is for --apply on the whole runtime: not with "
                "--table, --template, --attachment or --hdb, nor without --apply"
            )
        )
    if base_port is not None and not (scoped or apply):
        _die(
            UqsUsageError(
                "--base-port is for --apply or --table: it is where the HDB processes are asked to "
                "reload, and the whole runtime's check reads its HDB's files and uses no port"
            )
        )
    try:
        waived = safety.given("data check", override, reason)
    except UqsError as exc:
        _die(exc)
    if scoped:
        try:
            if as_json and len(tables) > 1:
                raise UqsError("--json reports one table: give --table once")
            handle = resolve(
                attach, hdb, writes=apply, command="data check", waived=waived,
                base_port=base_port,
            )  # fmt: skip
            schema = hdb_types.declared_schema(handle.paths)
            declared = hdb_shape.declared_tables(handle.paths)
            day = f"{parse_day('--template', template):%Y.%m.%d}" if template is not None else None
            names: list[str] = tables or [_table(handle, None) or ""]
        except UqsError as exc:
            _die(exc)
        # each table checked, a refusal of one not stopping the rest (#3182)
        failed = [
            n for n in names if not _one(handle, schema, declared, n, day, apply, yes, as_json)
        ]
        if failed:
            summary = f"data check: {', '.join(failed)} refused, failed or incomplete - see above"
            if as_json:  # _one already printed the table's own document: one document only
                shared.log.error("{}", summary)
                raise typer.Exit(code=EXIT_REFUSED)
            _die(UqsError(summary))
        return
    if waived:
        try:
            resolve(None, None, writes=apply, command="data check", waived=waived)
        except UqsError as exc:
            _die(exc)
    _whole_runtime(apply=apply, yes=yes, as_json=as_json, additive=additive, base_port=base_port)


def _one(handle, schema, declared, name, day, apply, yes, as_json) -> bool:
    """One --table's check, and whether it was neither refused, failed nor incomplete."""
    try:
        with hdb_alter.declaration(schema, name, declared) as decl:
            req = Request(handle.hdb, name, "fill", schema=decl, template=day)
            what = f"Write an empty {name} into each partition lacking it"
            run_scoped(handle, req, apply=apply, yes=yes, as_json=as_json, what=what)
    except UqsError as exc:
        if as_json:  # one table: its refusal is the document
            _die(exc)
        shared.log.error("{}", exc)
        return False
    except typer.Exit as exc:
        if exc.exit_code != EXIT_REFUSED:
            raise
        return False
    return True


#: What --apply asks before it writes: the migrating pass, and --additive's fill alone.
MIGRATING = ("Write every missing declared table and column, fold the markout "
             "configuration columns (contract_version, rate_timing, report_ccy) into "
             "configuration snapshots, dropping them, and REWRITE each partition of a table "
             "with a declared sort order (market_data: sym, venue, source_time, p# on sym) "
             "that is not in it, numbering its rows (rid) - stop the stack first")  # fmt: skip
ADDITIVE = ("Write every missing declared table (empty) and column (its type's null); "
            "no partition is folded or rewritten")  # fmt: skip


def _whole_runtime(
    *, apply: bool, yes: bool, as_json: bool, additive: bool = False, base_port: int | None = None
) -> None:
    """Every declared table, in this runtime's own HDB. `additive` (#3179): --apply
    writes only what is missing - never the migration, which needs the stack stopped.
    `base_port` is where the running stack's HDB processes are asked to reload."""
    paths = _paths()
    hdb_root = paths.hdb_dir
    if not hdb_root.is_dir():
        if as_json:
            emit({"ok": True, "hdb": str(hdb_root), "present": False})
        else:
            console.print(f"[yellow]no HDB at {hdb_root}[/] - nothing to check")
        return
    schema = hdb_types.declared_schema(paths)
    try:
        # before any write: a layout q cannot load whole is refused, never filled
        layout = hdb_layout.inspect(paths, hdb_root)
    except UqsError as exc:
        _die(exc)
    reloaded: list[dict] = []
    if apply:
        try:
            handle = resolve(None, None, writes=True)
            confirm(handle, ADDITIVE if additive else MIGRATING, yes=yes, as_json=as_json)
        except UqsError as exc:
            _die(exc)
        try:
            # what bootstrap writes, so the filler fills from THIS release's schema: under
            # the lifecycle lock, as bootstrap writes it, and in one rename - a start cannot
            # read it half-written or rewrite it mid-fill (RACES-15). The fill runs to its
            # end, and a failure refuses rather than warns (STACK3-5).
            with generated.lifecycle_lock(paths, wait=0):
                state.write_atomic(paths.generated_schema, schema)
                hdb_fill.fill_hdb_partitions(paths, migrate=not additive, strict=True)
            layout = hdb_layout.inspect(paths, hdb_root)
        except UqsError as exc:
            _die(exc)
        # a running hdb keeps what it loaded: ask it to reload what was just written, as
        # every other in-place HDB writer does (#3509, X03)
        try:
            reloaded = hdb_alter.reload_own_readers(paths, base_port)
        except Exception as exc:  # noqa: BLE001 - the fill is done: say the reload failed, not crash
            reloaded = [hdb_alter.reader_row("-", "failed", f"could not list the processes: {exc}")]
        if not as_json:
            print_readers(reloaded)
    declared = hdb_shape.declared_columns(paths)
    expected = set(declared)
    short, thin = hdb_shape.shape_gaps(layout.listing, declared)
    # a .d and its files disagreeing is a fault of its own, which --apply never fills over (#3339)
    odd = layout.mismatches
    with tempfile.TemporaryDirectory() as tmp:
        schema_file = Path(tmp) / "database.q"
        schema_file.write_text(schema)
        try:
            changed = hdb_types.type_changes(paths, schema_file, layout.dirs)
        except UqsError as exc:
            _die(exc)
    try:
        found = hdb_sorting.sort_findings(paths, hdb_root, layout.dirs)
    except UqsError as exc:
        _die(exc)
    unordered, stamps = (None, []) if found is None else found
    whole = not (short or thin or odd or changed or unordered)
    why, missed = left_over.unmounted(paths), left_over.days(paths)
    if as_json:
        emit({
            "ok": whole and not (why or missed),
            "whole": whole,  # what is there, whatever is not: what a deployment asks
            "hdb": str(hdb_root),
            "present": True,
            "segmented": layout.segmented,
            "partitions": len(layout.listing),
            # keyed by partition, then table: names, not keys the document spells
            "missing_tables": Verbatim({p: sorted(t) for p, t in short.items()}),
            "missing_columns": Verbatim(
                {p: {t: sorted(c) for t, c in by.items()} for p, by in thin.items()}
            ),
            "column_file_mismatches": Verbatim(odd),
            "types_checked": changed is not None,
            "type_changes": changed or [],
            "unsorted": unordered or [],
            # a report: whether source_time ascends within each (sym, venue) of a table sorted by
            # sym, venue, time. It never changes "ok" or the exit code (#3006).
            "source_time_order": stamps,
            # days no end of day wrote, and `uqs data replay` will (stack/left_over.py)
            "hdb_unmounted": why,
            "days_not_in_hdb": [d.iso for d in missed],
            "readers": reloaded,
        })  # fmt: skip
        if why or missed or not whole:
            raise typer.Exit(code=1)
        return
    if changed is None:
        console.print("[dim]column types not checked: no q interpreter[/]")
    for st in stamps:
        if st["backwards"]:
            console.print(
                f"[yellow]{st['partition']} {st['table']}: source_time goes backwards in "
                f"{st['backwards']} of {st['checked']} sampled neighbouring rows of a (sym, venue) "
                f"({st['null_pairs']} with a null source_time not judged)[/] - plant time still "
                "orders the run; an as-of on source_time needs it ascending"
            )
    for said in [why] if why else [left_over.message(paths, day) for day in missed]:
        console.print(said, style="red", markup=False, highlight=False)
    if whole:
        where = " in the segments par.txt names" if layout.segmented else ""
        console.print(
            f"[green]{hdb_shape.describe(short)}, "
            f"and every declared column[/] ({len(expected)} tables, "
            f"{len(layout.listing)} partitions{where})"
        )
        if why or missed:
            raise typer.Exit(code=1)
        return
    if short:
        console.print(f"[yellow]{hdb_shape.describe(short)}[/]")
    if thin:
        console.print(f"[yellow]{hdb_shape.describe_columns(thin)}[/]")
    if odd:
        console.print(f"[red]{hdb_shape.describe_mismatches(odd)}[/]")
    for c in changed or []:
        console.print(
            f"[red]{c['partition']} {c['table']}.{c['column']}: stored as {c['on_disk']}, "
            f"declared {c['declared']}[/] - a migration, never filled"
        )
    for u in unordered or []:
        console.print(
            f"[yellow]{u['partition']} {u['table']}: {u['why']}[/] - `uqs data check --apply` "
            "rewrites it in its declared order (stop the stack first)"
        )
    # CLIA3-6: this named plain --apply as additive, which on the whole runtime migrates
    console.print(
        "\n[dim]`uqs data check --apply --additive` writes an empty copy of each missing "
        "table, and each missing column as its declared type's null (the `clock` of executions and "
        "market_data is attributed from the rows by scripts/hdb/clock_rules.csv instead, and "
        "the markout contract's columns of fx_markout and fx_markout_wide are derived from the "
        "stored rows by scripts/hdb/fill.q), "
        "after asking - safe beside a running stack: "
        "an existing table directory or column file is never touched, and a column whose "
        "declared TYPE changed is not repaired here. Plain `--apply` also MIGRATES - folds the "
        "markout configuration columns and rewrites unsorted partitions - so stop the stack "
        "first.[/]"
    )
    raise typer.Exit(code=1)
