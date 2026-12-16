"""monitor1's checks: TorQ's own, plus a stale beat and a passed deadline per job (#3609).

TorQ's monitor process reads one pipe-delimited `monitorconfig.csv` when it loads, runs
each row's `query` on the row's processes and hands the answer to its `resultchecker`.
The starter pack's file holds one row (datadog); this module writes a copy with two more
rows - `.qetl.metrics.beat_ok[]` and `.qetl.metrics.deadline_ok[]`, each 1b while the
job's processes are healthy (src/etl/core/metrics.q) - naming every job process of this
deployment. monitor1 is pointed at the copy by scripts/processes/uqs_monitor_config.q,
loaded BEFORE it reads the path (VENDORED_LOAD_OVERLAY, stack/procs.py), as the reporter's is.
The starter pack's file is never read for its checks by TorQ again, and never written.
"""

from __future__ import annotations

import csv
import io
from collections.abc import Iterable

from uqs.paths import UqsPaths
from uqs.stack import generated

FIELDS = ("family", "metric", "process", "query", "resultchecker", "params", "period", "runtime")

#: (metric, query, how long between runs): healthy is the query answering 1b.
CHECKS = (
    ("beatstale", ".qetl.metrics.beat_ok[]", "0D00:01"),
    ("deadlinepassed", ".qetl.metrics.deadline_ok[]", "0D00:01"),
)


def job_procnames(procnames: Iterable[str]) -> list[str]:
    """The processes of `procnames` that run a job: a streaming job's or a bounded worker's."""
    from uqs.stack import backfill, once

    jobs = set(once.job_processes()) | set(backfill.backfill_workers().values())
    return sorted(set(procnames) & jobs)


def rows(procnames: Iterable[str]) -> list[dict[str, str]]:
    """The rows this tree adds, none when no job process is in the deployment."""
    procs = job_procnames(procnames)
    if not procs:
        return []
    return [
        {
            "family": "uqf", "metric": metric, "process": ";".join(procs), "query": query,
            "resultchecker": "truefalse", "params": f"`varname`cond!(`{metric};`true)",
            "period": period, "runtime": "0D00:00:05",
        }
        for metric, query, period in CHECKS
    ]  # fmt: skip


def write_monitor_config(paths: UqsPaths, procnames: Iterable[str]) -> int:
    """Write the file monitor1 reads: the starter pack's rows, then ours. Returns the rows added."""
    source = paths.torqapphome / "appconfig" / "monitorconfig.csv"
    # a tree without the starter pack's file has no rows of its own to keep
    text = source.read_text() if source.is_file() else ""
    held = list(csv.DictReader(text.splitlines(), delimiter="|"))
    added = rows(procnames)
    f = io.StringIO()
    writer = csv.DictWriter(
        f, fieldnames=FIELDS, delimiter="|", lineterminator="\n", quoting=csv.QUOTE_NONE,
        escapechar=None,
    )  # fmt: skip
    writer.writeheader()
    writer.writerows([*held, *added])
    generated.write_text(paths.generated_monitor_config, f.getvalue())
    return len(added)
