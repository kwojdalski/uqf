"""`uqs status`: the status table, and the graph beside it.

Its own module because it is the largest single command in the CLI by a
distance - a status table, a derived process graph, a shared timeout budget
and the messaging that distinguishes an unreachable monitor from a stopped
one. See cli/fleet/lifecycle.py for why the split is shaped this way.
"""

from __future__ import annotations

from pathlib import Path
from typing import Annotated

import typer
from rich.table import Table

from uqs.cli.common import completion
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import Effect, marked
from uqs.cli.common.shared import (
    BasePortOpt,
    ExportOpt,
    InteractiveOpt,
    _debug_requested,
    _die,
    _export,
    _paths,
    _show,
    app,
    console,
    log,
)
from uqs.cli.common.vocabulary import (
    EVERY_DEFAULT,
    EveryOpt,
    duration,
    every_needs_interactive,
)
from uqs.cli.summary.summary_actions import process_actions
from uqs.cli.summary.summary_columns import presets_help, resolve_columns, resolve_sort_column
from uqs.cli.summary.summary_table import exported, gather, record, render
from uqs.interpreter import interpreter_status
from uqs.model import dependencies, profiles
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import deployment, listing, probe, startup
from uqs.stack import env as stack_env
from uqs.stack import procs as stack_procs
from uqs.stack.listing import (
    MONITOR_PROCNAME,
    SUMMARY_ALL_COLUMNS,
)

#: Seconds `status` will spend gathering its table before giving up.
#:
#: It is a read-only command an operator runs to find out what is going on,
#: which makes it the worst possible thing to hang: the one time you run it
#: is when something is already wrong. Both of its blocking steps can hang
#: indefinitely without this - the process listing shells out to `ps` and
#: `lsof`, and the heartbeat query talks to a process that, at its
#: licence connection cap, accepts the TCP connection and then does not
#: answer.
#:
#: A BUDGET for the whole command rather than a per-call limit, because two
#: calls each given ten seconds is a twenty-second hang, which is not what
#: anyone means by a ten-second timeout.
SUMMARY_TIMEOUT_SECONDS = 120.0

#: How often `status -i` re-reads the fleet: often enough that a process
#: going down shows within a glance, without anyone pressing R. A re-read
#: that takes longer than this - a wedged process holding a probe up to
#: --probe-timeout - just skips the ticks it overlaps, so a slow fleet is
#: read back to back rather than piled up.
SUMMARY_REFRESH_SECONDS = EVERY_DEFAULT


def _print_startups(log_dir: Path, procnames: list[str]) -> None:
    """How long each process took to load on its latest start, slowest first.

    A second table rather than a column: it is a debug question, and the
    processes that never finished loading - the ones worth reading about -
    carry a sentence, not a number.
    """
    found = startup.read_startups(log_dir, procnames)
    found.sort(key=lambda s: (s.seconds is None, -(s.seconds or 0.0)))
    table = Table(title="Load time on each process's latest start, from its own log")
    for col in ("Process", "Started", "Load time", "Note"):
        table.add_column(col)
    for s in found:
        started = s.started.strftime("%Y-%m-%d %H:%M:%S") if s.started else ""
        took = f"{s.seconds:.2f}s" if s.seconds is not None else ""
        table.add_row(s.procname, started, took, f"[dim]{s.note}[/]" if s.note else "")
    console.print(table)


def _note_monitor_coverage() -> None:
    """One dim line naming what monitor1 gives up under the budget (#620): a
    `-` in the Heartbeat column for those processes is that, not a fault.
    Planned for the recorded deployment's set, the fleet the running monitor1
    was started for, when a profile start recorded one (#1318)."""
    try:
        dropped = stack_procs.monitor_dropped_proctypes(_paths(), deployment.members(_paths()))
    except Exception as exc:  # noqa: BLE001 - advisory; never fail the table
        log.debug("monitor coverage note skipped: {}", exc)
        return
    if dropped:
        console.print(
            f"[dim]monitor1 cannot watch {', '.join(dropped)}: the connection "
            f"budget ({profiles.licence_limit()} on this licence) has no slot left "
            "for them, so their processes show no heartbeat.[/]"
        )


SummaryJson = json_opt(
    '{"interpreter": {binary, actual, problem, runnable, connection_limit, summary}, '
    '"processes": [{time, process, status, pid, port, heartbeat, responds, '
    'batches, depends_on: [], inputs: [], outputs: [], port_source}], "silent": [process], '
    '"failing": [{job, process, ...}], "starved": [{process, reasons}], "heartbeats_collected"}'
)


def _interpreter(status) -> dict:
    """The interpreter line as fields - all it says, `runnable` and the
    connection budget included, which the bare status left out (#1882)."""
    out = {
        "binary": status.binary,
        "actual": status.actual,
        "problem": status.problem,
        "runnable": status.binary is not None,
        "connection_limit": None,
        "summary": listing.interpreter_line(status),
    }
    if status.binary is not None:
        try:  # null: no cap; unreadable, the summary line says why
            out["connection_limit"] = profiles.licence_limit()
        except UqsError:
            pass
    return out


def _json(rows: list[dict], gathered, status) -> None:
    """The table and what is printed under it, as one document."""
    up = {row["Process"] for row in rows if row["Status"] == "up"}
    emit({
        "interpreter": _interpreter(status),
        "processes": [record(row) for row in rows],
        "silent": gathered.silent,
        "failing": gathered.failing,
        "starved": [
            {"process": p, "reasons": list(r)}
            for p, r in sorted(dependencies.starved_processes(up).items())
        ],
        "heartbeats_collected": gathered.heartbeats is not None,
    })  # fmt: skip


#: `status`'s mark: with --interactive, its browser starts, stops and restarts
#: processes with single keys, so `uqs --target` asks first (#1893).
_STATUS = marked(Effect.READ_ONLY, acts_when="--interactive")


@app.command("status", cls=_STATUS)
def summary(
    ctx: typer.Context,
    port: BasePortOpt = None,
    export: ExportOpt = None,
    columns: Annotated[
        str | None,
        typer.Option(
            "--columns",
            metavar="COLUMN,...",
            help=presets_help(),
            autocompletion=completion.summary_columns,
        ),
    ] = None,
    timeout: Annotated[
        float,
        duration(
            "--timeout",
            help=(
                f"Seconds (a DURATION) to spend gathering the table before giving up "
                f"(default {SUMMARY_TIMEOUT_SECONDS:g}). 0 waits forever."
            ),
            show_default=False,
        ),
    ] = SUMMARY_TIMEOUT_SECONDS,
    probe_timeout: Annotated[
        float,
        duration(
            "--probe-timeout",
            help=(
                "How long (a DURATION) each up process gets to complete the kdb+ handshake, "
                f"for the Responds column (default {probe.DEFAULT_PROBE_TIMEOUT:g}s). "
                "All are probed at once. 0 skips the probe."
            ),
            show_default=False,
        ),
    ] = probe.DEFAULT_PROBE_TIMEOUT,
    sort: Annotated[
        str | None,
        typer.Option(
            "--sort",
            help=(
                "Sort by this column (case-insensitive, numeric-aware), shown or not: "
                "`--sort Port`, `--sort Status`, `--sort Inputs`."
            ),
            autocompletion=completion.summary_sort_column,
        ),
    ] = None,
    reverse: Annotated[
        bool, typer.Option("--reverse", help="Sort descending. Only meaningful with --sort.")
    ] = False,
    interactive: InteractiveOpt = False,
    every: EveryOpt = SUMMARY_REFRESH_SECONDS,
    as_json: SummaryJson = False,
) -> None:
    """Show the status of every process in process.csv, with its declared graph.

    The graph columns - what each process subscribes to, what it publishes,
    and which processes it therefore needs running - answer the question
    behind every `up, but idle` process, from the same declarations
    `verify_pipeline_edges` checks.

    Every column needs a wide terminal. `--columns status` leaves the graph
    columns out, and any subset can be named explicitly.

    `--sort` orders the rows by any column, including one `--columns` leaves
    out, numerically where the column is numeric (`Port`, `PID`) and with
    empty cells last. The order reaches `--export` too.

    Run as `uqs --debug status` (or LOG_LEVEL=DEBUG) to see where each column came
    from: the two lookups below degrade rather than fail, so on the default
    level a missing port map and an unreachable monitor1 look the same as a
    stack that simply has nothing to report. Debug also prints how long each
    process took to load - see stack/startup.py for how that is measured.
    """
    if refused := every_needs_interactive(ctx, interactive):
        _die(UqsUsageError(refused))
    chosen = resolve_columns(columns)
    sort_column = resolve_sort_column(sort)
    # The columns whose data has to be gathered: those shown, and the one
    # sorted on - which may be a graph or probe column left out of the table.
    # --json carries every key whatever --columns says (#3345 CLIB3-2): a
    # probe not run would otherwise read as `silent: []`, an all-clear.
    shown = list(SUMMARY_ALL_COLUMNS) if as_json else chosen
    needed = [*shown, *([sort_column] if sort_column else [])]
    try:
        # Resolved once, here: the title names the port the rows came from.
        port = _paths().runtime_declaration.resolve_base_port(port)
        gathered = gather(port, needed, timeout, probe_timeout, sort_column, reverse)
    except UqsError as exc:
        _die(exc)
    result, rows = gathered.result, gathered.rows
    heartbeats, silent, failing = gathered.heartbeats, gathered.silent, gathered.failing
    paths = _paths()

    # Which q runs the fleet and the connection budget that follows (#518):
    # a 20-process fleet is fine on PeachQ and wedged past the cap on KDB-X.
    status = interpreter_status(stack_env.with_interpreter(paths))
    if as_json:
        # first: a failed export is the only document
        _export([exported(r, chosen) for r in rows], export)
        _json(rows, gathered, status)
        raise typer.Exit(code=result.returncode)
    console.print(listing.interpreter_line(status), style="dim", markup=False)
    if status.problem:
        console.print(f"warning: {status.problem}", style="yellow", markup=False)
    table = render(rows, chosen, port)
    _show(
        table,
        interactive,
        actions=process_actions(port),
        refresh=lambda: render(
            gather(port, needed, timeout, probe_timeout, sort_column, reverse).rows,
            chosen,
            port,
        ),
        every=every or None,
    )
    if _debug_requested(ctx):
        _print_startups(paths.log_dir, [row["Process"] for row in rows])
    if silent:
        # Up by PID, and silent when asked: the case neither Status nor a
        # heartbeat within its tolerance shows yet.
        console.print(
            f"\n[bold red]{len(silent)} up process(es) did not answer within "
            f"{probe_timeout:g}s:[/] {', '.join(silent)}"
        )

    if failing:
        # Up, heartbeat ok, and answering - and dropping batches: the transport
        # traps the error, so nothing else in this table shows it (#832).
        console.print(
            f"\n[bold red]{len(failing)} streaming job(s) failed a batch since their last beat:[/]"
        )
        for record in failing:
            console.print(
                f"  {record['job']} ({record['process']}), last at "
                f"{record.get('last_failure_at', '')}: {record.get('last_error', '')} - "
                f"`uqs job gaps {record['job']}` shows the span it dropped, "
                f"`uqs logs {record['process']}` the error",
                markup=False,
            )

    # Up and fed are different questions, and the table above only answers
    # the first. A process can hold a PID, heartbeat `ok`, and still be
    # receiving nothing because whatever publishes its input is stopped -
    # which has no other symptom at all (#290).
    starved = dependencies.starved_processes(
        {row["Process"] for row in rows if row["Status"] == "up"}
    )
    log.debug("starved process(es): {}", ", ".join(sorted(starved)) or "none")
    if starved:
        console.print(
            f"\n[yellow]{len(starved)} running process(es) have an input nothing "
            "running publishes - up, but idle:[/]"
        )
        for reason in (r for reasons in starved.values() for r in reasons):
            console.print(f"  [yellow]·[/] {reason}")

    if heartbeats is None:
        # This used to assert "monitor1 is not running", which is one cause
        # and not the common one. Saturation looks identical from here and is
        # what actually happens on a full stack: monitor1 opens a handle to
        # every process it monitors, the licence caps a q process at
        # profiles.licence_limit() concurrent connections, and once it is at
        # the cap it cannot accept the inbound handle this query needs - so a
        # monitor that is running perfectly, and collecting heartbeats
        # correctly, is unreachable. Telling the reader to restart it then
        # sends them to fix a process that has nothing wrong with it.
        monitor_up = any(r["Process"] == MONITOR_PROCNAME and r["Status"] == "up" for r in rows)
        limit = profiles.licence_limit()
        cause = (
            (
                "It is up, so it is most likely at its connection cap "
                f"({limit} on this licence) and cannot accept another handle"
                if limit is not None
                else "It is up but did not answer, and PeachQ has no connection cap"
            )
            + " - check `err_monitor1.log`, which will still be recording the "
            "heartbeats it collected"
            if monitor_up
            else "It is not running - it starts with the stack, so it died or was "
            "stopped. Run `uqs start monitor1`"
        )
        console.print(
            f"[dim]Heartbeats not collected: monitor1 could not be reached. {cause}. "
            "Status above is a PID check, which cannot tell a hung process from a "
            "working one.[/]"
        )
    else:
        # A "-" on an `up` process is not an all-clear and not a fault: it
        # means monitor1 holds no subscription to it. On the KDB-X community
        # edition that is the usual cause - the licence caps concurrent
        # connections (~16 in practice), so monitor1 saturates partway
        # through the fleet and the rest are simply never subscribed. Saying
        # so beats leaving a dash the reader has to guess at.
        unheard = [r["Process"] for r in rows if r["Status"] == "up" and r["Heartbeat"] == "-"]
        if unheard:
            console.print(
                f"[dim]No heartbeat collected for {len(unheard)} running "
                f"process(es): {', '.join(unheard)}. monitor1 holds no "
                "subscription to them - on the KDB-X community edition its "
                "connection count is licence-capped, so it cannot reach the "
                "whole fleet. This is a monitoring gap, not a fault in those "
                "processes.[/]"
            )
    _note_monitor_coverage()
    if any(r["PortSource"] == "configured" for r in rows):
        console.print(
            "[dim]Dimmed ports come from process.csv: that is where the process "
            "will listen, not where it is listening.[/]"
        )
    _export([exported(r, chosen) for r in rows], export)
    raise typer.Exit(code=result.returncode)
