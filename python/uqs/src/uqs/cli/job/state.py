"""`uqs job state JOB`: where a job is right now, asked of the process running it (#3603)."""

from __future__ import annotations

from typing import Annotated

import typer

from uqs.cli.common import completion
from uqs.cli.common.json_out import emit, json_opt, plain
from uqs.cli.common.q_login import DEFAULT_USER, q_password
from uqs.cli.common.safety import ReadOnly
from uqs.cli.common.shared import JOB_OPERATIONS_PANEL, _die, job_app
from uqs.cli.fleet.query import _proc_port
from uqs.cli.job.progress import JOB_FIELDS, show_jobs
from uqs.paths import UqsError
from uqs.stack import job_state, runtime

StateJson = json_opt(
    '{"process", "at", "jobs": [' + JOB_FIELDS + '], "counters": [{job, name, item, total}]}'
)


@job_app.command("state", rich_help_panel=JOB_OPERATIONS_PANEL, cls=ReadOnly)
def state(
    job: Annotated[
        str,
        typer.Argument(
            metavar="JOB",
            help="A job (a streaming job or a bounded worker)",
            autocompletion=completion.jobs,
        ),
    ],
    base_port: Annotated[
        int | None,
        typer.Option(min=1, max=65535, help="Stack base port the process is resolved against"),
    ] = None,
    as_json: StateJson = False,
) -> None:
    """Show where one job is right now, asked of the process that runs it.

    Needs no tickerplant, so it also answers for a backfill. A bounded worker's counters
    move at window boundaries, so its percent is (completed + failed) / planned as of the
    last window; a streaming job has no percent, only lag, throughput and its refusal rate.
    Read-only: the process is asked for its counters and changes nothing.
    e.g. `uqs job state demo_deals_backfill`
    """
    try:
        proc = job_state.procname(job)
        port = _proc_port(proc, base_port)
        text = runtime.query(
            job_state.SNAPSHOT, port, user=DEFAULT_USER, passwd=q_password(None), timeout=10
        )
        doc = job_state.of_job(job_state.parse(text), job)
    except UqsError as exc:
        _die(exc)
    except Exception as exc:  # kola raises its own exception types on connect/query failure
        _die(UqsError(f"query failed: {exc}"))
    if as_json:
        emit(plain(doc))
        return
    show_jobs(doc["jobs"])
