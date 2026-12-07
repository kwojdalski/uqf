"""How many logs an attached run keeps per worker (GROWTH3-5).

Every attached backfill, remote backfill and receiver run opens a new
`<worker>-<stamp>.log` under its destination's state directory
(`status/attached/<attachment>-<id>/logs`). Nothing else removes them - the
housekeeping rules reach only $TORQDATA/logs - so an attachment scheduled every
five minutes left about 105k a year, each of which `uqs job attachment status`
and `uqs logs --attachment` then listed.

So each writer prunes its worker's logs as it opens a new one: the newest
`UQS_ATTACHED_LOGS_MAX_KEPT` (100 unless set) are kept, the new one among
them, and older ones are removed. Logs only: a run's outcome is also on record
in its audit and owner files, which this never touches. The newest is never
removed, so the run a stop or a status reads is always there.
"""

from __future__ import annotations

import os
from pathlib import Path

from uqs.paths import UqsError

MAX_KEPT_ENV = "UQS_ATTACHED_LOGS_MAX_KEPT"
DEFAULT_MAX_KEPT = 100


def max_kept() -> int:
    """The logs each worker keeps: UQS_ATTACHED_LOGS_MAX_KEPT, else 100.
    Refused, naming the variable, when it is not a whole number of at least 1."""
    raw = os.environ.get(MAX_KEPT_ENV, "").strip()
    if not raw:
        return DEFAULT_MAX_KEPT
    try:
        kept = int(raw)
    except ValueError:
        kept = 0
    if kept < 1:
        raise UqsError(f"{MAX_KEPT_ENV} is {raw!r}: it must be a whole number of logs, 1 or more")
    return kept


def worker_of(log: Path) -> str:
    """The worker a `<worker>-<stamp>.log` belongs to; a stamp has no dash, a worker may."""
    return log.stem.rpartition("-")[0] or log.stem


def prune(logs: Path, worker: str) -> list[Path]:
    """Remove `worker`'s oldest logs in `logs`, leaving room for the one about to be
    opened: max_kept() - 1 are left, newest by the stamp they are named with (fixed
    width, so names sort as times). Another worker's logs are not touched, even one
    whose name starts with this one's. Returns what was removed."""
    keep = max_kept() - 1
    mine = sorted(
        (log for log in logs.glob(f"{worker}-*.log") if worker_of(log) == worker),
        key=lambda log: log.name,
        reverse=True,
    )
    gone = mine[keep:]
    for log in gone:
        log.unlink(missing_ok=True)
    return gone
