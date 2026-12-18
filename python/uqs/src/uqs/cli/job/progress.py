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

JOB_FIELDS = (
    "{job, run_id, kind: bounded|streaming, state: running|stalled|done|failed, "
    "pct_complete (bounded only), eta_seconds, rows_per_second, refused_per_second (streaming), "
    "lag_seconds, last_beat_age_seconds, deadline, past_deadline, top_items}"
)
ProgressJson = json_opt('{"last_seconds", "jobs": [' + JOB_FIELDS + "]}")


def _cell(value: object) -> str:
    if value is None or value == "":
        return "-"
    return f"{value:.3g}" if isinstance(value, float) else str(value)


def show_jobs(jobs: list[dict]) -> None:
    """The one rendering of progress records, for `job progress`, `job state` and
    `job attachment state`: a table row per job, and its top items below."""
    table = Table(show_header=True, header_style="bold")
    columns = (
        "job",
        "kind",
        "state",
        "pct_complete",
        "eta_seconds",
        "rows_per_second",
        "lag_seconds",
        "last_beat_age_seconds",
        "past_deadline",
    )
    for col in columns:
        table.add_column(col)
    for j in jobs:
        table.add_row(*(_cell(j.get(c)) for c in columns))
    console.print(table)
    for j in jobs:
        if j.get("top_items"):
            console.print(f"  {j['job']}: {j['top_items']}", markup=False)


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
    last: Annotated[
        float,
        duration(
            "--last",
            positive=True,
            help="Up to now, a DURATION: how far back to read (default 3600s)",
            show_default=False,
        ),
    ] = 3600.0,
    base_port: Annotated[
        int | None,
        typer.Option(min=1, max=65535, help="Stack base port the gateway is resolved against"),
    ] = None,
    as_json: ProgressJson = False,
) -> None:
    """Show where jobs are, from what they counted in the plant lately.

    Reads `job_metrics` through the gateway, which runs the same progress definition
    `uqs job state` asks a live process: state, percent complete and ETA for a bounded
    worker, lag and rates for a streaming job, last-beat age and deadline. A stalled
    state is a job whose last beat is older than ten minutes.
    e.g. `uqs job progress demo_deals_backfill --last 30m`
    """
    try:
        expr = job_progress.query(job, last)
        port = _proc_port(stack_gateway.DEFAULT_PROC, base_port)
        rows = runtime.query(expr, port, user=DEFAULT_USER, passwd=q_password(None))
    except UqsError as exc:
        _die(exc)
    except Exception as exc:  # kola raises its own exception types on connect/query failure
        _die(UqsError(f"query failed: {exc}"))
    jobs = plain(rows)
    if as_json:
        emit({"last_seconds": last, "jobs": jobs})
    elif jobs:
        show_jobs(jobs)
    else:
        console.print("no job counted anything in that time", markup=False)
