"""`uqs job state`: where one job is right now, asked of the process running it (#3603).

The process answers `.qetl.metrics.snapshot_json[]`, its snapshot as JSON: its own counters
and, from `.qetl.metrics.progress`, one record per job in it. It needs no tickerplant and works
for a backfill, which publishes only at window boundaries. The same document comes
back from an attachment's publisher (`uqs job attachment state`), whose process is
asked through the attachment's IPC.
"""

from __future__ import annotations

import json
from typing import Any

from uqs.paths import UqsError

#: What a process is asked: read-only, no argument. JSON text, not kola's objects, so one
#: parser serves the live process and an attachment's answer.
SNAPSHOT = ".qetl.metrics.snapshot_json[]"


def procname(job: str) -> str:
    """The process that runs `job`, a streaming job or a bounded worker, or a refusal."""
    from uqs.stack import backfill, once

    by_job = {name: proc for proc, name in once.job_processes().items()}
    if job in by_job:
        return by_job[job]
    return backfill.procname_for(job)


def parse(text: str) -> dict[str, Any]:
    """The snapshot a process answered, as its JSON text."""
    try:
        doc = json.loads(text)
    except TypeError, ValueError:
        raise UqsError(
            f"the process did not answer with a job snapshot: {str(text)[:80]!r}"
        ) from None
    if not isinstance(doc, dict) or not ({"jobs", "error"} & set(doc)):
        raise UqsError(f"the process answered, but not with a job snapshot: {str(doc)[:80]!r}")
    return doc


def of_job(doc: dict[str, Any], job: str | None) -> dict[str, Any]:
    """`doc` narrowed to `job` (every job in the process when None): its progress record
    and the counters behind it. Refuses a job the process has counted nothing for."""
    if doc.get("error"):
        raise UqsError(str(doc["error"]))
    jobs = [j for j in doc["jobs"] if job is None or j["job"] == job]
    if not jobs:
        held = ", ".join(sorted({j["job"] for j in doc["jobs"]})) or "no job"
        what = "nothing" if job is None else f"nothing for {job}"
        raise UqsError(
            f"{doc.get('process')} has counted {what} yet (it holds: {held}) - "
            "a job shows once it has handled a batch or beaten"
        )
    names = {j["job"] for j in jobs}
    counters = [c for c in doc["counters"] if c["job"] in names]
    return {"process": doc.get("process"), "at": doc.get("at"), "jobs": jobs, "counters": counters}
