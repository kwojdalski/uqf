"""`uqs job progress`: what jobs have counted lately, read from the plant (#3602).

A bounded worker's status file is local to its host and holds one snapshot; the same
numbers go to `job_metrics` when a tickerplant is reachable, and this reads them back
through the gateway - the road `uqs query` takes - so a backfill's progress, its last beat
and a streaming job's withheld rows are one question over the whole fleet.
"""

from __future__ import annotations

from typing import Annotated

import typer
from rich.table import Table

from uqs.cli.common import completion
from uqs.cli.common.json_out import emit, json_opt, plain
from uqs.cli.common.q_login import DEFAULT_USER, q_password
from uqs.cli.common.safety import ReadOnly
from uqs.cli.common.shared import (
    JOB_OPERATIONS_PANEL,
    _die,
    console,
    job_app,
)
from uqs.cli.common.vocabulary import duration
from uqs.cli.fleet.query import _proc_port
from uqs.paths import UqsError
from uqs.stack import gateway as stack_gateway
from uqs.stack import job_progress, runtime

ProgressJson = json_opt(
    '{"since_seconds", "jobs": [{job, run_id, counters: {name: total}, gauges: {name: value}, '
    "rates_per_second: {name: n}, items: {name: {item: total}}, windows_left, last_beat, "
    "last_beat_age_seconds}]}"
)


def _render(jobs: list[dict]) -> None:
    for j in jobs:
        console.print(f"[bold]{j['job']}[/] (run {j['run_id']})", highlight=False)
        table = Table(show_header=True, header_style="bold")
        for col in ("name", "total", "per second"):
            table.add_column(col)
        for name, total in j["counters"].items():
            rate = j["rates_per_second"].get(name)
            table.add_row(name, f"{total:g}", "" if rate is None else f"{rate:.3g}")
        console.print(table)
        for name, items in j["items"].items():
            console.print(
                f"  {name}: " + ", ".join(f"{i}={v:g}" for i, v in items.items()), markup=False
            )
        if "windows_left" in j:
            console.print(f"  windows left: {j['windows_left']:g}", markup=False)
        if "last_beat" in j:
            console.print(
                f"  last beat: {j['last_beat']} ({j['last_beat_age_seconds']:.0f}s ago)",
                markup=False,
            )


@job_app.command("progress", rich_help_panel=JOB_OPERATIONS_PANEL, cls=ReadOnly)
def progress(
    job: Annotated[
        str | None,
        typer.Argument(
            metavar="JOB",
            help="A job (a streaming job or a bounded worker); every job without it",
            autocompletion=completion.jobs,
        ),
    ] = None,
    since: Annotated[
        float,
        duration(
            "--since", help="How far back to read (DURATION; default 3600s)", show_default=False
        ),
    ] = 3600.0,
    base_port: Annotated[
        int | None,
        typer.Option(min=1, max=65535, help="Stack base port the gateway is resolved against"),
    ] = None,
    as_json: ProgressJson = False,
) -> None:
    """Show what jobs counted in the plant lately: totals, rate, windows left, last beat.

    Reads `job_metrics` through the gateway, so it needs the stack up. A job's last beat
    that is older than its period is a worker that stopped.
    e.g. `uqs job progress demo_deals_backfill --since 30m`
    """
    try:
        q = job_progress.query(job, since)
        port = _proc_port(stack_gateway.DEFAULT_PROC, base_port)
        expr = stack_gateway.expression(q, "rdb", None, carry=True)
        rows = runtime.query(expr, port, user=DEFAULT_USER, passwd=q_password(None))
    except UqsError as exc:
        _die(exc)
    except Exception as exc:  # kola raises its own exception types on connect/query failure
        _die(UqsError(f"query failed: {exc}"))
    jobs = job_progress.fold(plain(rows), since)
    if as_json:
        emit({"since_seconds": since, "jobs": jobs})
    elif jobs:
        _render(jobs)
    else:
        console.print("no job counted anything in that time", markup=False)
