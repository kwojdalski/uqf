"""`uqs data replay`: replay a tickerplant log into the HDB.

Registers the `data` group on the app (see cli/common/shared.py), which
cli/data/hdb_check.py's `data check` joins.

What it wraps is TorQ's tickerlogreplay, unchanged. What it adds is aim: which
log, which database, which schema and which stack, all read from the processes
that are up. See stack/replay.py for why that is read from `ps` rather than
from the configuration.
"""

from __future__ import annotations

from pathlib import Path
from typing import Annotated

import typer
from rich.table import Table

from uqs import timerange
from uqs.attach import backfill_remote
from uqs.cli.common import completion, safety
from uqs.cli.common.concepts import refuse_empty_text
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.q_login import DEFAULT_USER, QPasswordEnvOpt, QUserOpt
from uqs.cli.common.range_options import DAYS_FLAG, DateOpt, days_opt
from uqs.cli.common.safety import ConfirmsOnServer, dry_run_note
from uqs.cli.common.shared import (
    BasePortOpt,
    _die,
    _paths,
    app,
    console,
    data_app,
)
from uqs.cli.data import replay_hdb
from uqs.cli.data.hdb_scope import AttachOpt, HdbOpt, local_hdb, tables_given
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import replay as stack_replay
from uqs.stack import replay_tables
from uqs.stack.env import with_interpreter

app.add_typer(data_app, name="data")

_DaysOpt = days_opt(
    "The N whole days before today: --days 1 is yesterday, a log takes one day only. "
    "Today, the live day, is never in it"
)


def _day(
    day: str | None, range_from: str | None, range_to: str | None, last: float | None = None
) -> str | None:
    """The one day to replay, as the log directories spell it (2026.09.23), or
    None for the plant's newest. A log is one day's, so the range must be one -
    given any way a range is given, `--days` too (#1858): `--days 1` is
    yesterday, as on every whole-partition command (#2245). `last` is its span in seconds."""
    if day is None and range_from is None and range_to is None and last is None:
        return None
    window = timerange.resolve(range_from, range_to, day, last, last_flag=DAYS_FLAG)
    return window.day("data replay replays").strftime("%Y.%m.%d")


#: Why `data replay --attachment` is refused (#2237).
_NO_ATTACHMENT = (
    "a replay runs this machine's TorQ tickerlogreplay over a log here, and cannot check or "
    "pause an attached stack's writers - replay on that stack's own host"
)

ReplayJson = json_opt(
    '{"ok", "plan": [{what, value, from}], "tables", "day", "refills", "refill_by_hand", '
    '"start", "applied", '
    '"exit_code"} - tables is what is emptied and written, refills the commands that put back '
    "backfilled rows it deletes, refill_by_hand what to do for the rows no command puts back "
    "safely, exit_code null on the dry run"
)


@data_app.command("replay", cls=ConfirmsOnServer)
def replay(
    proc: Annotated[
        str | None,
        typer.Argument(
            metavar="PROC",
            help="Which running tickerplant's log to replay. Only needed when more than one is up",
            autocompletion=completion.procname,
            show_default=False,
        ),
    ] = None,
    day: DateOpt = None,
    range_from: replay_hdb.ReplayFromOpt = None,
    range_to: replay_hdb.ReplayToOpt = None,
    days: _DaysOpt = None,
    last: replay_hdb.ReplayLastOpt = None,
    dir_: Annotated[
        str | None,
        typer.Option(
            "--tplogdir",
            callback=refuse_empty_text,
            help="Replay this log directory, instead of resolving a running plant",
        ),
    ] = None,
    hdb: HdbOpt = None,
    attach: AttachOpt = None,
    schema: Annotated[
        str | None,
        typer.Option(
            "--schema-file",
            metavar="FILE",
            callback=refuse_empty_text,
            help="Load this schema file, instead of the plant's -schemafile",
        ),
    ] = None,
    table: Annotated[
        list[str] | None,
        typer.Option(
            "--table",
            metavar="TABLE",
            help="Replay only this table, which the log must hold; repeatable, and TABLE,TABLE "
            "also works. Default: every table the log has rows of",
            autocompletion=completion.plant_table,
        ),
    ] = None,
    replace_backfilled: Annotated[
        list[str] | None,
        typer.Option(
            "--replace-backfilled",
            metavar="TABLE",
            help="Accept losing the rows a backfill published for the day into TABLE: their "
            "coverage is withdrawn and the refill command is printed; repeatable",
            autocompletion=completion.plant_table,
        ),
    ] = None,
    port: BasePortOpt = None,
    from_hdb: replay_hdb.FromHdbOpt = False,
    speed: replay_hdb.SpeedOpt = replay_hdb.SPEED,
    start_offset: replay_hdb.StartOffsetOpt = None,
    tp_port: replay_hdb.PortOpt = None,
    host: replay_hdb.HostOpt = replay_hdb.HOST,
    max_rows: replay_hdb.MaxRowsOpt = replay_hdb.MAX_ROWS,
    stop_file: replay_hdb.StopFileOpt = None,
    stop_at: replay_hdb.StopAtOpt = None,
    progress_every: replay_hdb.ProgressOpt = replay_hdb.PROGRESS,
    user: QUserOpt = DEFAULT_USER,
    password_env: QPasswordEnvOpt = None,
    apply: safety.ApplyOpt = False,
    yes: safety.ApplyYesOpt = False,
    as_json: ReplayJson = False,
) -> None:
    """Replay a tickerplant log into the HDB, aimed by what is running.

    With nothing passed it finds the tickerplant that is up, takes the log
    directory and schema file off that process's own start line, finds the
    database the HDB process has open (`--hdb DIR` names another), and
    replays the plant's newest day that end of day has handed over into it.
    Every one of those is an option, and an option that is given wins.
    `--base-port` defaults to the runtime's own, as on every command; a plant
    running under another is refused, naming the `--base-port` to give.

    THIS EMPTIES WHAT IT WRITES: the tables being replayed - the ones named, or
    every table the log has rows of - are deleted from the day's partition before
    they are written, whatever wrote their rows. No other table is touched. A
    table whose day holds rows a backfill published is refused until
    --replace-backfilled names it. So without --apply it prints the plan and the
    start line and runs nothing; --apply shows the plan, asks, then replays;
    --yes does not ask. A name the log does not hold, a torn log file, or a log
    whose tables cannot be told is refused before anything starts.

    The day is --date D, --from D --to D+1, or --days 1 (yesterday): a log
    is one day's, so a range of anything else is refused. Default: the plant's newest day that
    end of day has handed over; today (the live day) is refused, as is any day
    the wdb still holds.

    e.g. `uqs data replay --date 2026-09-22 --table quote --table trade`

    `--into-tickerplant` replays the other way: a range of an HDB's tables into a tickerplant
    you name, to stress-test or rehearse a stack with recorded market data. It reads
    `--hdb` (default this runtime's), merges the tables (default crypto_book and
    crypto_public_trades) by `source_time`, ties in the order the tables are named, and
    publishes them through the target's tickerplant at `--speed` times the recorded pace
    (0: as fast as it takes them), from `--start-offset` into the range. It only reads
    the HDB, and refuses a tickerplant that is not named by `--port`, or that belongs
    to the stack whose HDB it reads. Without --apply it prints the plan and publishes
    nothing; `--stop-file` and `--stop-at` end a run cleanly and print the `--from` that
    sends the rest. The tickerplant stamps `time` itself: on the target it is when a
    row was replayed, `source_time` is when it happened.
    """
    try:
        # one table of which mode each option belongs to, read both ways (#3246): a
        # value at its default counts as not given
        log_only = {"PROC": proc, "--tplogdir": dir_, "--schema-file": schema,
                    "--base-port": port, "--attachment": attach, "--days": days,
                    "--replace-backfilled": replace_backfilled}  # fmt: skip
        hdb_only = {
            "--last": last,
            "--speed": speed != replay_hdb.SPEED or None,
            "--start-offset": start_offset,
            "--port": tp_port,
            "--host": host != replay_hdb.HOST or None,
            "--max-message-rows": max_rows != replay_hdb.MAX_ROWS or None,
            "--stop-file": stop_file,
            "--stop-at": stop_at,
            "--progress-every": progress_every != replay_hdb.PROGRESS or None,
            "--user": user != DEFAULT_USER or None,
            "--password-env": password_env,
        }
        other, why = (
            (log_only, "is for a log replay: not with --into-tickerplant")
            if from_hdb
            else (hdb_only, "is for --into-tickerplant")
        )
        if from_hdb and proc is not None:  # ERRMSG3-12: `--into-tickerplant DIR` lands DIR in PROC
            raise UqsUsageError(
                f"{proc!r} is not a process: --into-tickerplant takes no value - "
                "name the HDB with --hdb"
            )
        if given := [f for f, v in other.items() if v is not None]:
            raise UqsUsageError(f"{given[0]} {why}")
        if from_hdb:
            replay_hdb.run(
                replay_hdb.Args(
                    table, range_from, range_to, day, last, hdb, speed, start_offset, host,
                    tp_port, max_rows, stop_file, stop_at, progress_every, user, password_env,
                    apply, yes, as_json,
                )
            )  # fmt: skip
            return
        hdb_dir = local_hdb(attach, hdb, command="data replay", why=_NO_ATTACHMENT)
        plan = stack_replay.plan(
            procname=proc,
            date=_day(day, range_from, range_to, days),
            # absolute: tpreplay1 does not run in this directory
            log_dir=Path(dir_).absolute() if dir_ else None,
            hdb_dir=hdb_dir.absolute() if hdb_dir else None,
            schema_file=Path(schema).absolute() if schema else None,
            tables=tables_given(table) or None,
            base_port=_paths().runtime_declaration.resolve_base_port(port),
            base_port_given=port is not None,
            wdb_dir=_paths().torqdata / "wdbhdb",
            env=with_interpreter(_paths()),
        )
        plan = replay_tables.settle(
            _paths(),
            plan,
            replace_backfilled=tables_given(replace_backfilled),
            writer_of=backfill_remote.writer_of,
        )
    except UqsError as exc:
        _die(exc)

    line = (
        " ".join([stack_replay.REPLAY_PROCNAME, "-extras", *plan.flags()])
        if plan.tables
        else "nothing - the log of that day holds no rows, only wdb1's empty copy of it is cleared"
    )
    doc = {
        "plan": [{"what": w, "value": v, "from": f} for w, v, f in plan.rows()],
        "tables": list(plan.tables),
        "day": plan.day,
        "refills": list(plan.refills),
        "refill_by_hand": list(plan.by_hand),
        "start": line,
        "applied": False,
        "exit_code": None,
    }
    if not as_json:
        _show(plan)
    if not apply:
        if as_json:
            emit({"ok": True, **doc, "dry_run": True})
            return
        console.print(f"would start: {line}", markup=False, highlight=False)
        console.print(dry_run_note("with --apply"))
        return

    try:
        safety.json_needs_yes(as_json, yes, "replay")
        safety.confirm(
            _question(plan),
            yes=yes,
        )
        result = stack_replay.start(_paths(), plan, capture=as_json)
    except UqsError as exc:
        _die(exc)
    if as_json:
        for said in (result.stdout, result.stderr):
            if said:
                typer.echo(said.rstrip("\n"), err=True)  # stdout is the document's
        emit({**doc, "ok": result.returncode == 0, "applied": True, "dry_run": False,
              "exit_code": result.returncode})  # fmt: skip
    raise typer.Exit(code=result.returncode)


def _question(plan: stack_replay.ReplayPlan) -> str:
    """What --apply asks: which tables lose which day, and what is lost with it."""
    tables = ", ".join(plan.tables)
    if not tables:
        return f"Clear wdb1's copy of {plan.day}, of which the log holds no rows?"
    if not plan.day_in_hdb:
        return f"Replay {tables} into {plan.hdb_dir}, which has no {plan.day} partition yet?"
    return (
        f"Replay {tables} into {plan.hdb_dir}, deleting each one's {plan.day} partition first? "
        "Rows there that are not in the log (a backfill's, a seed's) are lost"
    )


def _show(plan: stack_replay.ReplayPlan) -> None:
    rendered = Table(title="replay plan")
    rendered.add_column("what")
    # Folded, not truncated: every value here is a path, and a path with its
    # middle replaced by an ellipsis is exactly the part that distinguishes
    # the log this replay found from the one the reader expected.
    rendered.add_column("value", overflow="fold")
    rendered.add_column("from", style="dim")
    for what, value, source in plan.rows():
        rendered.add_row(what, value, source)
    console.print(rendered)
    lost = "deletes backfilled rows" if plan.day_in_hdb else "the HDB lacks backfilled rows"
    for command in plan.refills:  # rows a backfill published that go with the partition
        console.print(f"{lost}; refill: {command}", markup=False, highlight=False)
    for said in plan.by_hand:
        console.print(f"{lost}; {said}", markup=False, highlight=False)
