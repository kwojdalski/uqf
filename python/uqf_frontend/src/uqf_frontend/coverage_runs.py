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

from uqf_frontend import queries, status
from uqf_frontend.errors import FrontendError
from uqf_frontend.gateway import Gateway

#: The instant text a status file carries: UTC to the nanosecond.
_STAMP = "%Y-%m-%dT%H:%M:%S.%f"


def _instant(value: Any) -> str:
    """`value` - a kola datetime, or none - as a status file spells an instant;
    "" for none, and for q's end-of-time sentinel (a run still going)."""
    if not isinstance(value, dt.datetime) or value.year >= 2262:
        return ""
    return value.strftime(_STAMP) + "000"


def _records(result: Any) -> list[dict[str, Any]]:
    if result is None:
        return []
    if isinstance(result, pl.DataFrame):
        return result.to_dicts()
    return list(result)


def _clean(run: dict[str, Any]) -> bool:
    """Whether a run's state may be drawn over its range: a `completed` run that
    did not complete every window it planned covered only some of it."""
    if run["status"] != "completed":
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
    held = {(s.worker, s.range_from[:19], s.range_to[:19]) for s in statuses}
    rows = []
    for run in runs:
        start, end = _instant(run["range_from"]), _instant(run["range_to"])
        if (
            str(run["run_id"]).lower() in known
            or (str(run["worker"]), start[:19], end[:19]) in held
        ):
            continue
        if not (start and end) or run["status"] not in ("completed", "failed", "running"):
            continue
        if not _clean(run):
            continue
        # A run still `running` that no status file says is going was interrupted
        # (src/etl/core/run.q): the worker is on another run, or gone.
        state = "abandoned" if run["status"] == "running" else run["status"]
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
