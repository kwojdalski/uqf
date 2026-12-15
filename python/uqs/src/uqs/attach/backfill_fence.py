"""One native writer's active date and end-of-day fence, read from its `writer_state` (#1454).

Split from backfill_coordination.py, which asks every writer and decides admission; the
forced path (backfill_forced.py) reads the same rule for its date bound. This reads one
answer: the date it is filling (only dates before it are completed history), its calendar,
and how near its clock is to the next roll. Each problem is appended as a blocker; nothing
here refuses.
"""

from __future__ import annotations

from datetime import date, datetime, timedelta
from typing import Any

from uqs.attach import writer_calendar, writer_clock
from uqs.attach.backfill_policy import blocker
from uqs.attach.findings import Finding
from uqs.paths import UqsError


def _reading(text: Any) -> datetime | None:
    """A writer's clock reading, or None when it sent none or one that is not a
    moment (`0W`, the string of an infinite `0Wp`): a clock nobody typed is
    unknown, never a usage error about typing a bound (#3177)."""
    try:
        return writer_clock.moment(text) if isinstance(text, str) else None
    except UqsError:
        return None


def fence(
    state: dict[str, Any],
    dates: list[date],
    guard: timedelta,
    blockers: list[Finding],
    spans: list[tuple[datetime, datetime]] | None = None,
) -> tuple[date | None, datetime | None, datetime | None]:
    """One writer's active date and end-of-day fence: blockers appended, facts returned.

    `spans` are the plan's exact [from, to) windows over `dates` (#2974): with them, a date
    the active partition starts inside is admitted up to that start. Without them, or when they
    do not account for every date, each date is fenced whole."""
    who = state.get("procname", "a writer")
    held, unreadable = writer_clock.partitions(state)
    if not held or unreadable:
        what = (
            "current write partition"
            if state.get("proctype") == "wdb"
            else "outstanding partitions"
        )
        blockers.append(
            blocker(
                "active-date-unknown",
                who,
                f"{who} does not report which date it is writing: its {what} are missing, "
                "empty or unreadable, so the active write date cannot be excluded",
                proctype=state.get("proctype"),
                partition=state.get("partition"),
                partitions=state.get("partitions"),
            )
        )
    active = min(held) if held and not unreadable else None
    now, roll = _reading(state.get("now", "")), _reading(state.get("next_roll", ""))
    cal = writer_calendar.of(state)
    if cal is None:
        blockers.append(
            blocker(
                "native-calendar",
                who,
                f"{who} reports a calendar that cannot be read (rolltimeoffset "
                f"{state.get('rolltimeoffset')!r}, rolltz_adj {state.get('rolltz_adj')!r}, "
                f"datatz_adj {state.get('datatz_adj')!r}, rolltimezone "
                f"{state.get('rolltimezone')!r}, datatimezone {state.get('datatimezone')!r}): "
                "which partition it files a row in, and whether it stamps `time` in UTC as a "
                "backfill does, cannot be established"
                + (f" - {why}" if (why := writer_calendar.probe_refusal(state)) else ""),
                datatz_adj=state.get("datatz_adj"),
                rolltimezone=state.get("rolltimezone"),
            )
        )
    elif not cal.data_is_utc:
        # a named data zone counts even at 0 today: Europe/London is UTC only in winter (#3249)
        blockers.append(
            blocker(
                "native-calendar",
                who,
                f"{who} stamps `time` in a data zone other than UTC ({cal.describe}): a "
                "backfill stamps no zone, so its rows would sit hours away from the live rows "
                "of the same table",
                datatz_adj=state.get("datatz_adj"),
                datatimezone=state.get("datatimezone"),
            )
        )
    ahead = writer_clock.day(str(state.get("native_day") or ""))
    if held and not unreadable and ahead is not None and max(held) > ahead:
        # TorQ's STP advances its date by one per roll and rolled twice on the day the roll
        # zone's clock went back: until it restarts, it files every row a day later than its
        # calendar - and than the backfill, which cannot know when that ends (#3373 TIME3-2)
        blockers.append(
            blocker(
                "native-ahead",
                who,
                f"{who} is filling {max(held)} while its calendar names {ahead}: the stack "
                "runs a day ahead of its own calendar (TorQ's STP rolls twice when the roll "
                "zone's clock goes back, and keeps the extra day until it restarts), so a "
                "backfill cannot file rows where the stack filed them",
                partition=max(held).isoformat(),
                native_day=ahead.isoformat(),
            )
        )
    if active is not None:
        touched = [
            d.isoformat() for d in writer_calendar.touched_days(state, dates, active, roll, spans)
        ]
        start = writer_calendar.active_start(state, active, roll)
        if touched:
            blockers.append(
                blocker(
                    "active-date",
                    who,
                    f"{', '.join(touched)} is not completed history: "
                    f"{writer_clock.boundary(state, held)} and native end of day will write it. "
                    + (
                        f"Only dates before it, or a range ending at or before "
                        f"{start.isoformat()} where {active} begins, can be backfilled"
                        if start is not None
                        else "Only dates before it can be backfilled"
                    ),
                    active_date=active.isoformat(),
                    active_start=start.isoformat() if start is not None else None,
                    touched_dates=",".join(touched),
                    partitions=",".join(d.isoformat() for d in held),
                )
            )
    if now is None or roll is None:
        blockers.append(
            blocker(
                "clock-unknown",
                who,
                f"{who} does not report its clock and next roll: the end-of-day fence is unknown",
                now=state.get("now"),
                next_roll=state.get("next_roll"),
            )
        )
        return active, now, roll
    minutes = int(guard.total_seconds() // 60)
    to_roll = int((roll - now).total_seconds() // 60)
    if roll - now < guard:
        blockers.append(
            blocker(
                "eod-fence",
                who,
                f"end of day is at {roll.isoformat()}, {to_roll} minutes away on {who}'s clock; "
                f"reloads, sorts and merges cluster there (guard {minutes} minutes)",
                window="overdue" if roll <= now else "before-roll",
                now=now.isoformat(),
                next_roll=roll.isoformat(),
                minutes_to_roll=to_roll,
                guard_minutes=minutes,
            )
        )
    # the previous roll is one native day back in the roll zone: 23 or 25 hours on a day the
    # clocks change, so "24 hours" admitted runs into the hour after a DST roll (#3249); and
    # TorQ rolls with the offset of the roll before, so near a change it is the LATEST the
    # roll can have been, which can be after now: no less than zero minutes, then (#3342)
    since = max(now - writer_calendar.previous_roll(state, roll), timedelta(0))
    if since < guard:
        blockers.append(
            blocker(
                "eod-fence",
                who,
                f"{who}'s last end of day was {int(since.total_seconds() // 60)} minutes ago: "
                "its sort, merge and reload may still be running",
                window="after-roll",
                now=now.isoformat(),
                next_roll=roll.isoformat(),
                minutes_since_roll=int(since.total_seconds() // 60),
                guard_minutes=minutes,
            )
        )
    if state.get("reloadcomplete") is False:
        blockers.append(
            blocker(
                "reload-in-progress",
                who,
                f"{who} has an end-of-day reload in progress",
                reloadcomplete=False,
            )
        )
    return active, now, roll
