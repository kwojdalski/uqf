"""Two rules about a backfill status file that every reader of it applies alike.

`uqs job backfill --wait` and the frontend's status view read the file through this module; the
Airflow provider, which depends on nothing, carries a copy of `nanoseconds` and `uncovered` that
python/uqs/tests/test_status_rules.py holds equal to these. A leaf: it imports nothing of uqs, as
`uqs.liveness` does, because the frontend's read path must not load the orchestrator.

  - a timestamp is compared to the nanosecond: a q file carries nine digits, and `datetime` cuts
    them to six, so two instants 400 ns apart read as one (S16);
  - a run `idle`/`completed` whose plan was clipped short of range_to left the tail uncovered,
    unless the clip is the live edge: the start of the day range_to is in, for a run that ended
    within two days of it. The source is never complete for the day it is still writing, so an
    HDB-writing worker is always clipped there and a scheduled `--last` run would otherwise end
    failing every day (#3501, S10).
"""

from __future__ import annotations

import json
from datetime import UTC, datetime
from pathlib import Path

_DAY = 86_400 * 10**9


def nanoseconds(text: str) -> int:
    """A q timestamp as JSON writes it - nanoseconds, no offset, UTC (a trailing Z allowed) - as
    nanoseconds since 1970, exactly."""
    stamp, _, fraction = text.strip().removesuffix("Z").partition(".")
    whole = datetime.fromisoformat(stamp).replace(tzinfo=UTC)
    return int(whole.timestamp()) * 10**9 + int((fraction + "0" * 9)[:9])


def uncovered(clipped_to: str, range_to: str, updated_at: str) -> bool:
    """Did a success clipped at `clipped_to` ("" for none) leave the end of its range bare?"""
    if not clipped_to:
        return False
    edge, end = nanoseconds(clipped_to), nanoseconds(range_to)
    if edge >= end:
        return False
    day = end - end % _DAY
    return not (edge == day and nanoseconds(updated_at) < day + 2 * _DAY)


def unreadable(path: Path) -> str:
    """Why the status file at `path` cannot be read - "" when it can, or is not there. A file that
    is there but is not UTF-8 JSON is no run that never started: it is the reason."""
    try:
        json.loads(path.read_text())
    except FileNotFoundError:
        return ""
    except (OSError, ValueError) as exc:
        return f"{type(exc).__name__}: {exc}"
    return ""
