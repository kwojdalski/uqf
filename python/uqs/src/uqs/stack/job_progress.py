"""What `uqs job progress` shows: a job's counters, from `job_metrics` (#3602).

Bounded workers and streaming jobs publish their counters to the plant table
`job_metrics` (src/etl/core/metrics.q); this module asks the gateway for the rows of
the last stretch and folds them per job. The folding is plain Python over rows, so
it is tested without a plant.

A counter row carries a `delta` (what it gained since the process's last flush) and
`current` (its running total in that process's run); a gauge row carries only
`current`. A restart is a new `run_id`, so a total is read within the latest run and
a rate is the sum of deltas, which no restart double counts.
"""

from __future__ import annotations

import re
from datetime import UTC, datetime, timedelta
from typing import Any

from uqs.paths import UqsError

#: The seconds between the Unix epoch and q's, 2000.01.01: `last_beat` is published in q's.
Q_EPOCH_SECONDS = 946_684_800

#: Gauges, read at their latest value; every other name is a counter.
GAUGES = ("windows_planned", "reactions_owed", "cursor_lag_seconds", "last_beat")

_JOB = re.compile(r"[A-Za-z0-9_]+")


def query(job: str | None, seconds: float) -> str:
    """The q that reads the rows since `seconds` ago. Only `rdb` holds them until end of day,
    and a partitioned scan of the HDB for a minutes-long reading would cost more than it shows
    (shortcut: a reading across midnight sees today's rows only)."""
    if job is not None and not _JOB.fullmatch(job):
        raise UqsError(f"{job!r} is not a job name")
    span = f"0D{int(seconds) // 3600:02d}:{int(seconds) % 3600 // 60:02d}:{int(seconds) % 60:02d}"
    where = f"time>.z.p-{span}" + (f",job=`{job}" if job else "")
    return f"select time,job,run_id,name,item,delta,current from job_metrics where {where}"


def _moment(q_seconds: float) -> datetime:
    return datetime.fromtimestamp(q_seconds + Q_EPOCH_SECONDS, UTC)


def fold(rows: list[dict[str, Any]], seconds: float, now: datetime | None = None) -> list[dict]:
    """One record per job: its latest run's totals, the rate over the stretch, windows left,
    last beat and its age, and each counter's items. `rows` as the gateway returns them."""
    now = now or datetime.now(UTC)
    out = []
    for job in sorted({r["job"] for r in rows}):
        mine = sorted((r for r in rows if r["job"] == job), key=lambda r: str(r["time"]))
        run = mine[-1]["run_id"]
        latest: dict[tuple[str, str], float] = {}
        gained: dict[str, float] = {}
        for r in mine:
            name, item = r["name"], r["item"] or ""
            if r["run_id"] == run:
                latest[(name, item)] = r["current"]
            if r["delta"] is not None and not item:
                gained[name] = gained.get(name, 0.0) + r["delta"]
        totals = {n: v for (n, i), v in latest.items() if not i}
        rec: dict[str, Any] = {
            "job": job,
            "run_id": run,
            "counters": {n: v for n, v in totals.items() if n not in GAUGES},
            "gauges": {n: v for n, v in totals.items() if n in GAUGES},
            "rates_per_second": {n: v / seconds for n, v in sorted(gained.items())},
            "items": {},
        }
        for (name, item), v in sorted(latest.items()):
            if item:
                rec["items"].setdefault(name, {})[item] = v
        planned = totals.get("windows_planned")
        if planned is not None:
            done = totals.get("windows_completed", 0.0) + totals.get("windows_failed", 0.0)
            rec["windows_left"] = max(planned - done, 0.0)
        if "last_beat" in totals:
            beat = _moment(totals["last_beat"])
            rec["last_beat"] = beat.isoformat()
            rec["last_beat_age_seconds"] = max((now - beat) / timedelta(seconds=1), 0.0)
        out.append(rec)
    return out
