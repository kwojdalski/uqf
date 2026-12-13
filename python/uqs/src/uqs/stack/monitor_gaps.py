"""Which processes monitor1 holds no heartbeat subscription to, and why (#3509, O02).

Beside stack/monitor_budget.py, which plans the subscriptions; this reads them back
for `uqs status`, which must say why a process shows a `-` heartbeat instead of
blaming the licence for every one.
"""

from __future__ import annotations

from collections.abc import Iterable

from uqs.paths import UqsPaths
from uqs.stack.monitor_budget import monitor_connections
from uqs.stack.procs import effective_process_rows, monitor_dropped_proctypes


def monitor_watch_gaps(paths: UqsPaths, selected: Iterable[str] | None = None) -> dict[str, str]:
    """procname -> why monitor1 holds no heartbeat subscription to it, for the processes
    it never will: "unwatched" - a proctype outside the `.servers.CONNECTIONS` it is
    configured with - or "dropped" - given up under the licence's connection budget
    (monitor_dropped_proctypes, the start's own `monitor1 cannot watch` note). Every
    other process is one monitor1 watches, and shows a `-` only until it connects:
    TorQ retries a connection that was dead when monitor1 started every 5 minutes.
    {} when monitor1's configuration cannot be read (#3509, O02)."""
    rows = effective_process_rows(paths)
    connections = monitor_connections(paths, rows)
    if not connections:
        return {}
    dropped = set(monitor_dropped_proctypes(paths, selected))
    out: dict[str, str] = {}
    for row in rows:
        proctype = row.get("proctype", "")
        if proctype not in connections:
            out[row["procname"]] = "unwatched"
        elif proctype in dropped:
            out[row["procname"]] = "dropped"
    return out
