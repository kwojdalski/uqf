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


_DAY_NS = 86_400 * 10**9


def _midnight(day: str) -> int:
    """A day as q (2026.09.11) or ISO (2026-09-11) writes it, as nanoseconds at its UTC midnight."""
    return (dt.date.fromisoformat(day.replace(".", "-")) - dt.date(1970, 1, 1)).days * _DAY_NS


def spans(start: str, end: str, dates: str = "", clipped_to: str = "") -> list[tuple[str, str]]:
    """The pieces of a run's `[start, end)` it covered: none past its clip (where its plan
    stopped short, #3317, #3519), and only its named days when it was given days (`dates`, q's
    "2026.09.11 2026.09.13" fact, #3481) - drawn over the whole span, the days between read
    covered. Its days are plant days, which begin where its range does."""
    try:
        lo, hi = instants.nanoseconds(start), instants.nanoseconds(end)
        if clipped_to:
            hi = min(hi, instants.nanoseconds(clipped_to))
        days = sorted(str(dates or "").split())
        if days:
            # shortcut: one offset for every day, an hour out across a DST change;
            # serve the plant's day starts if that matters
            shift = lo - _midnight(days[0])
            pieces: list[tuple[int, int]] = []
            for m in map(_midnight, days):
                a, b = max(lo, m + shift), min(hi, m + shift + _DAY_NS)
                if pieces and a <= pieces[-1][1]:  # consecutive days are one span, cut only at gaps
                    pieces[-1] = (pieces[-1][0], max(b, pieces[-1][1]))
                else:
                    pieces.append((a, b))
        else:
            pieces = [(lo, hi)]
    except ValueError:
        return []
    return [(instants.text(a), instants.text(b)) for a, b in pieces if a < b]


def rows(
    gateway: Gateway, statuses: list[status.WorkerStatus]
) -> tuple[list[dict[str, str]], list[str]]:
    """The chart's rows - each status file's run, then the runs only the ledger
    holds - each drawn over only what it covered (`spans`), and the notes to show."""
    runs, notes = _runs(gateway)
    dated = {str(r["run_id"]).lower(): str(r.get("dates") or "") for r in runs}
    # A dry run wrote nothing, so it covers no day (FRONTPY-9).
    drawn = [
        {
            "worker": s.worker,
            "state": "abandoned" if s.abandoned else s.state,
            "range_from": a,
            "range_to": b,
            "updated_at": s.updated_at,
        }
        for s in statuses
        if not s.dry_run
        for a, b in spans(
            s.range_from, s.range_to, dated.get(str(s.run_id).lower(), ""), s.clipped_to or ""
        )
    ]
    return drawn + _ledger_rows(runs, statuses), notes


def _runs(gateway: Gateway) -> tuple[list[dict[str, Any]], list[str]]:
    """The run ledger's rows, or none and the note to show when it cannot be read,
    which leaves the chart with what the status files say."""
    try:
        return _records(gateway.call(queries.WORKER_RUNS, "")), []
    except FrontendError:
        # not the error's text: it names the gateway's host:port and login variables
        return [], ["the run ledger could not be read: only each worker's last run is drawn"]


def ledger_rows(
    gateway: Gateway, statuses: list[status.WorkerStatus]
) -> tuple[list[dict[str, str]], list[str]]:
    """The chart's rows for the runs the status files do not describe, and the
    notes to show: one when the ledger cannot be read."""
    runs, notes = _runs(gateway)
    return _ledger_rows(runs, statuses), notes


def _ledger_rows(
    runs: list[dict[str, Any]], statuses: list[status.WorkerStatus]
) -> list[dict[str, str]]:
    known = {str(s.run_id).lower() for s in statuses if s.run_id}
    # A dry run's file is not drawn (it wrote nothing), so it must not hide the
    # real run of the same range either (FE-2).
    held = {(s.worker, s.range_from, s.range_to) for s in statuses if not s.dry_run}
    drawn: list[dict[str, str]] = []
    for run in runs:
        start, end = _instant(run["range_from"]), _instant(run["range_to"])
        if str(run["run_id"]).lower() in known or (str(run["worker"]), start, end) in held:
            continue
        if not (start and end) or run["status"] not in _DRAWN:
            continue
        if not _clean(run):
            continue
        state = _DRAWN[run["status"]]
        clip = _instant(run.get("clipped_to"))
        drawn += [
            {
                "worker": str(run["worker"]),
                "state": state,
                "range_from": a,
                "range_to": b,
                "updated_at": _instant(run["ended_at"]) or _instant(run["started_at"]),
            }
            for a, b in spans(start, end, str(run.get("dates") or ""), clip)
        ]
    return drawn
