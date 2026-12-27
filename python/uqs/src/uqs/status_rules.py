"""Two rules about a backfill status file that every reader of it applies alike.

`uqs job backfill --wait` and the frontend's status view read the file through this module; the
Airflow provider, which depends on nothing, carries a copy of `nanoseconds` and `uncovered` that
python/uqs/tests/test_status_rules.py holds equal to these. A leaf: it imports nothing of uqs, as
`uqs.liveness` does, because the frontend's read path must not load the orchestrator.

  - a timestamp is compared to the nanosecond: a q file carries nine digits, and `datetime` cuts
    them to six, so two instants 400 ns apart read as one (S16);
  - a run `idle`/`completed` whose plan was clipped short of range_to left the tail uncovered,
    unless the clip is the live edge: the start of the stack's day (its calendar's, not UTC's)
    within a day of range_to, for a run that ended within a day of it. The source is never complete
    for the day it is still writing, so an HDB-writing worker is always clipped there and a
    scheduled `--last` run would otherwise end
    failing every day (#3501, S10). A `max_duration` stop (the error leads with it) is mid-range
    and never the live edge.
"""

from __future__ import annotations

import json
from datetime import UTC, datetime
from pathlib import Path

#: What leads the error of a run that says itself why it left the end of its range: a --once run,
#: and one stopped at a day end of day never wrote (`.qetl.io.missed_why`). To its first "; ".
OWN_WORDS = ("once: ", "missed: ")

_HOUR = 3_600 * 10**9
_DAY = 24 * _HOUR


def nanoseconds(text: str) -> int:
    """A q timestamp as JSON writes it - nanoseconds, no offset, UTC (a trailing Z allowed) - as
    nanoseconds since 1970, exactly."""
    stamp, _, fraction = text.strip().removesuffix("Z").partition(".")
    whole = datetime.fromisoformat(stamp).replace(tzinfo=UTC)
    return int(whole.timestamp()) * 10**9 + int((fraction + "0" * 9)[:9])


def uncovered(clipped_to: str, range_to: str, updated_at: str, error: str = "") -> bool:
    """Did a success clipped at `clipped_to` ("" for none) leave the end of its range bare?"""
    if not clipped_to:
        return False
    edge, end = nanoseconds(clipped_to), nanoseconds(range_to)
    if edge >= end:
        return False
    # the live edge is the start of the stack's current day, whatever its calendar rolls at: no more
    # than a day behind range_to, and the run ended within a day (and an hour) of it
    # a max_duration stop, or a run that says why in its own words, is not at the live edge
    if error.startswith(("max_duration ", *OWN_WORDS)):
        return True
    ran = nanoseconds(updated_at) - edge
    return not (end - edge <= _DAY and 0 <= ran < _DAY + _HOUR)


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
