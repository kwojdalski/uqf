"""What `uqs job progress` shows: where jobs are, from `job_metrics` (#3602, #3603).

Bounded workers and streaming jobs publish their counters to the plant table
`job_metrics` (src/etl/core/metrics.q). The reading is not computed here: the gateway
runs `.qetl.metrics.progress` - the one definition `uqs job state` also asks of a live
process - over the rows of the last stretch, so the two agree on the same rows.
"""

from __future__ import annotations

import re

from uqs.paths import UqsError
from uqs.stack import render as stack_render

#: The one definition of progress, in q (src/etl/core/metrics_progress.q, loaded on gateway1).
PROGRESS = ".qetl.metrics.progress"

_JOB = re.compile(r"[A-Za-z0-9_]+")


def query(job: str | None, seconds: float) -> str:
    """The gateway expression that answers progress for the rows since `seconds` ago. Only
    `rdb` holds them until end of day, and a partitioned scan of the HDB for a minutes-long
    reading would cost more than it shows (shortcut: a reading across midnight sees today's
    rows only). It is a `.gw.syncexecj` so the join - progress over the razed rows - runs on
    the gateway, before its deferred reply."""
    if job is not None and not _JOB.fullmatch(job):
        raise UqsError(f"{job!r} is not a job name")
    n = int(seconds)
    span = f"{n // 86400}D{n % 86400 // 3600:02d}:{n % 3600 // 60:02d}:{n % 60:02d}"
    where = f"time>.z.p-{span}" + (f",job=`{job}" if job else "")
    select = f"select time,job,run_id,name,item,current from job_metrics where {where}"
    return f'.gw.syncexecj["{stack_render.quoted(select)}";enlist `rdb;{{[r] {PROGRESS} raze r}}]'
