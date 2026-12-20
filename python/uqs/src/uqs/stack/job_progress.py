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
    n, micro = divmod(round(seconds * 10**6), 10**6)  # 59.99s is not 59s
    span = f"{n // 86400}D{n % 86400 // 3600:02d}:{n % 3600 // 60:02d}:{n % 60:02d}"
    span += f".{micro:06d}" if micro else ""
    if n == 0 and micro == 0:
        raise UqsError("the window must be longer than zero")
    # The plant stamps `time` on its own clock, .z.p plus the data zone's offset, as
    # reporter.py reads it (#1247): the window is on that clock, and `time` goes back to
    # .z.p's, which run_id and last_beat count in, so progress's rates are over the run.
    adj = ".eodtime.getdailyadjustment[]"
    where = f"time>(.z.p+{adj})-{span}" + (f",job=`{job}" if job else "")
    select = f"select time:time-{adj},job,run_id,name,item,current from job_metrics where {where}"
    return f'.gw.syncexecj["{stack_render.quoted(select)}";enlist `rdb;{{[r] {PROGRESS} raze r}}]'
