"""When a streaming job was down: `uqs job gaps` (#630).

A streaming job's output has no coverage ledger, so a job that died left a
hole in its table that nothing recorded. `src/etl/core/uptime.q` now records
each session a job was up and subscribed, in the status directory; this
reads it back, the way `stack/runs.py` reads the run ledger - a short-lived
q, because the processes that wrote it may be long gone.

It loads ETL declarations rather than the ledger's few files, because the
second question - which bounded worker can refill the hole - is answered by
the job declarations (.qetl.uptime.twins). Only the job's and its twins',
as their processes load them (#3324): a whole-tree load died on any job whose
table the site's schema lacks, whatever job was asked about.
"""

from __future__ import annotations

import re
from datetime import datetime

from uqs.model import load_plan_q
from uqs.model.declarations import read_declarations
from uqs.model.jobs import job_rows, refuse_a_process
from uqs.paths import UqsError, UqsPaths
from uqs.stack import runs

#: A job name as q declares it - checked before it is spliced into q.
_JOB = re.compile(r"[A-Za-z][A-Za-z0-9_]*")

#: What a failed read names: not the run ledger, which it is not (#3398).
_UPTIME = "the stream uptime record"


def selection(paths: UqsPaths, job: str) -> list[str]:
    """`job` and the bounded workers that can refill it - .qetl.uptime.twins's
    rule, read from the declarations: a worker filling one of the job's
    outputs that names no twin_of, or names this job."""
    decls = read_declarations(paths.repo_root)
    outputs = {o for d in decls if d.name == job for o in d.publishes}
    twins = [d.name for d in decls if d.worker and d.dataset in outputs and d.twin_of in ("", job)]
    return [job, *twins]


def gaps(
    paths: UqsPaths, job: str, range_from: datetime, range_to: datetime
) -> tuple[list[dict], dict[str, int | None], int]:
    """(the gaps in [range_from, range_to), the job's twins, its session count).

    The twins map each worker to the `align` it declares, in nanoseconds, or
    None when it builds no bars (#1323): a worker that refuses a range off its
    grain (#1306) must be advised one on it, and the declaration is the one
    place that grain is written.

    No session at all is not an error - it is a job that never ran here, or
    ran before uptime was recorded - and the whole range is then one gap.
    """
    if not _JOB.fullmatch(job):
        raise UqsError(f"{job!r} is not a streaming job name")
    _refuse_unless_streaming(paths, job)
    if range_from >= range_to:
        raise UqsError(
            f"the range is empty: from {range_from.isoformat()} "
            f"is not before {range_to.isoformat()}"
        )
    bounds = f"{runs.to_q_timestamp(range_from)};{runs.to_q_timestamp(range_to)}"
    tree = load_plan_q.selected_tree(selection(paths, job))
    attach = ".qetl.uptime.attach[];"
    holes = runs.query(
        paths,
        f"{{{attach} .qetl.uptime.gaps[`{job};{bounds}]}}[]",
        attach=False,
        loads=(),
        lines=tree,
        what=_UPTIME,
    )
    twins = runs.query(
        paths,
        '{([] worker:x; align:{"j"$(.qetl.job.bounded.def x)`align} each x)} '
        f".qetl.uptime.twins`{job}",
        attach=False,
        loads=(),
        lines=tree,
        what=_UPTIME,
    )
    seen = runs.query(
        paths,
        f"{{{attach} ([] n:enlist count select from .qetl.uptime.sessions[] where job=`{job})}}[]",
        attach=False,
        loads=(),
        lines=tree,
        what=_UPTIME,
    )
    grains = {str(t["worker"]): t["align"] for t in twins}
    return holes, grains, int(seen[0]["n"])


def _refuse_unless_streaming(paths: UqsPaths, job: str) -> None:
    """A name that is no streaming job is a lookup miss, answered from the
    declarations before any q starts - q's own refusal is a backtrace calling
    it a wiring bug (#2466). A bounded worker is named as one: its coverage
    is in the run ledger, not in uptime."""
    rows = job_rows(paths.repo_root)
    kinds = {r["job"]: r["kind"] for r in rows}
    if job not in kinds:
        refuse_a_process(rows, job)
    if kinds.get(job) == "backfill":
        raise UqsError(
            f"{job} is a bounded worker: gaps reads a streaming job's uptime, and a "
            "worker's coverage is in `uqs job runs list`"
        )
    if kinds.get(job) == "reaction":  # ERRMSG3-9: job list lists it, so "no job" was false
        raise UqsError(
            f"{job} is a reaction: it runs on its worker's published windows, and gaps "
            "reads a streaming job's uptime"
        )
    if job not in kinds:
        raise UqsError(f"no streaming job {job!r} - `uqs job list` names them")
