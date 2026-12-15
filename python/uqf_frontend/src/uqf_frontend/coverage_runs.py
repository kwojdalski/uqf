"""Every run of a backfill worker, for the coverage chart (#3516).

A worker's status file is one per process and each run overwrites it, so the
chart drawn from status files alone knew only the LAST run of each worker: a day
an earlier run completed turned "not covered" as soon as the worker ran another
range. The run ledger (`etl_runs`) keeps every run; the gateway serves it
(`.uqf.worker_runs`, scripts/torqcode/gateway/runs.q) and this turns the rows
it adds into the chart's own: a run the status files already describe is left
to them, which know more (a clip, a dry run, an abandoned run).
"""

from __future__ import annotations

import datetime as dt
from typing import Any

import polars as pl

from uqf_frontend import instants, queries, status
from uqf_frontend.errors import FrontendError
from uqf_frontend.gateway import Gateway
from uqf_frontend.routes.common import _wire


def _instant(value: Any) -> str:
    """Normalize both q timestamps and nanosecond wire values to UTC."""
    if isinstance(value, dt.datetime):
        value = value.isoformat()
    if not isinstance(value, str) or value in ("", "inf", "-inf"):
        return ""
    return instants.from_q(value)


def _records(result: Any) -> list[dict[str, Any]]:
    if result is None:
        return []
    if isinstance(result, pl.DataFrame):
        return _wire(result)  # to_dicts truncates timestamp columns to microseconds
    return list(result)


#: The ledger statuses the chart draws, as the state each is drawn as. q's
#: `partial` is a run that ended with work left, which the status files call
#: `failed`; a `running` one no status file says is going was interrupted.
_DRAWN = {
    "completed": "completed",
    "idle": "idle",
    "failed": "failed",
    "partial": "failed",
    "stopped": "stopped",
    "running": "abandoned",
}


def _clean(run: dict[str, Any]) -> bool:
    """Whether a run's state may be drawn over its range: a `completed` run that
    did not complete every window it planned covered only some of it."""
    if run["status"] not in ("completed", "idle"):
        return True
    planned, done, failed = (
        run.get(k) for k in ("windows_planned", "windows_completed", "windows_failed")
    )
    return not failed and (planned is None or done == planned)


def ledger_rows(
    gateway: Gateway, statuses: list[status.WorkerStatus]
) -> tuple[list[dict[str, str]], list[str]]:
    """The chart's rows for the runs the status files do not describe, and the
    notes to show: one when the ledger cannot be read, which leaves the chart
    with what the status files say."""
    try:
        runs = _records(gateway.call(queries.WORKER_RUNS, ""))
    except FrontendError as exc:
        return [], [
            f"the run ledger could not be read ({exc}): only each worker's last run is drawn"
        ]
    known = {str(s.run_id).lower() for s in statuses if s.run_id}
    # A dry run's file is not drawn (it wrote nothing), so it must not hide the
    # real run of the same range either (FE-2).
    held = {(s.worker, s.range_from, s.range_to) for s in statuses if not s.dry_run}
    rows = []
    for run in runs:
        start, end = _instant(run["range_from"]), _instant(run["range_to"])
        if str(run["run_id"]).lower() in known or (str(run["worker"]), start, end) in held:
            continue
        if not (start and end) or run["status"] not in _DRAWN:
            continue
        if not _clean(run):
            continue
        state = _DRAWN[run["status"]]
        rows.append(
            {
                "worker": str(run["worker"]),
                "state": state,
                "range_from": start,
                "range_to": end,
                "updated_at": _instant(run["ended_at"]) or _instant(run["started_at"]),
            }
        )
    return rows, []
