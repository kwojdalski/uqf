"""Which ledger runs a `--from/--to/--date/--last` window keeps: `uqs job runs list`'s filter."""

from __future__ import annotations

from datetime import UTC, datetime, timedelta

from uqs import timerange
from uqs.stack import runs as stack_runs


def overlaps(row: dict, window: timerange.TimeRange) -> bool:
    """Whether a run's [range_from, range_to) meets `window`.

    A run with no recorded range meets no window. q spells that null as JSON
    `null` on PeachQ and as `""` on KDB-X (`.j.j` formats `string 0Np`), so
    both are read as absent rather than parsed as a bound (#2471). A bound is
    read as the ledger's own value, nine digits and all (#2864).
    """
    lo, hi = row.get("range_from"), row.get("range_to")
    if not lo or not hi:
        return False
    if row.get("dates"):
        # a run of separate days did nothing between them: it meets a window only on its days.
        # Its days are plant days, which start where its range does, not at UTC midnight.
        # shortcut: one offset for every day, an hour out across a DST change;
        # ask the plant's calendar if that matters
        shift = stack_runs.ledger_moment(str(lo)) - _day_start(min(row["dates"]))
        return any(
            _meets(_day_start(d) + shift, _day_start(d) + shift + timedelta(days=1), window)
            for d in row["dates"]
        )
    return _meets(
        stack_runs.ledger_moment(str(lo)), stack_runs.ledger_moment(str(hi), upper=True), window
    )


def _day_start(day: str) -> datetime:
    return datetime.fromisoformat(day).replace(tzinfo=UTC)


def _meets(start: datetime, end: datetime, window: timerange.TimeRange) -> bool:
    return (window.end is None or start < window.end) and (
        window.start is None or end > window.start
    )
