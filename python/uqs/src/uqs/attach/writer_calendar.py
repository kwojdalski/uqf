"""The calendar a native stack files its rows by, as `writer_state` reports it (#2193).

A TorQ stack names a row's partition `.eodtime.getday` of its UTC instant: shifted by the roll
zone's adjustment, less `rolltimeoffset`. A stack that rolls at 17:00 therefore files 17:30 under
the NEXT day, and stamps `time` in its data zone. A backfill that partitions by the UTC date
writes into a partition the stack has already finished (or is filling now). Nothing here
reimplements `getday` for the write: the runner loads TorQ's own `eodtime.q` over the roll zone
reported here (`.qetl.io.use_calendar`); this reads the calendar, names the partitions a span
reaches for the plan (`days_of`), and works out where a day starts for the fence.

The roll zone is named (#3249): an adjustment is the one in force NOW, and a zone with daylight
saving has another one half the year. A writer that names no zone (an older `writer_state`) is
read by its one adjustment, as before.
"""

from __future__ import annotations

import dataclasses
from dataclasses import dataclass
from datetime import UTC, date, datetime, time, timedelta
from functools import cache
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from uqs.attach import writer_clock
from uqs.paths import UqsError

_NS = 1_000
#: zone names that are UTC by another spelling: a stack rolling at midnight there needs no calendar
UTC_ZONES = frozenset({"", "GMT", "UTC", "Etc/UTC", "Etc/GMT"})
#: the years a zone is checked over for an offset other than zero (is_utc_zone)
_YEARS = range(1970, 2101)


@cache
def is_utc_zone(name: str) -> bool:
    """Is `name` UTC by any spelling: zero offset from UTC at both solstices of every year
    from 1970 to 2100? TorQ's tzinfo lists 16 such zone IDs (Etc/UCT, Universal, Zulu,
    GMT0, Greenwich ...); a fixed set of four refused a stack using any other one every
    attached backfill (#3405 ATTACH3-8). False for a name the tz database lacks."""
    if name in UTC_ZONES:
        return True
    try:
        zone = ZoneInfo(name)
    except ZoneInfoNotFoundError, ValueError:
        return False
    days = (datetime(y, m, 21, 12, tzinfo=UTC) for y in _YEARS for m in (1, 6, 12))
    return all(not d.astimezone(zone).utcoffset() for d in days)


def _gl(local: datetime, zone: ZoneInfo) -> datetime:
    """TorQ's `.tz.gl`: a zone's local time as UTC, by the offset of the last rule whose local
    start is not after it. A time repeated by a clock going back takes the second (standard
    time) occurrence, one in the gap of a clock going forward the offset from before: of the two
    readings, the one with the smaller offset, which is the later UTC (#W1, #W2)."""
    first, second = local.replace(tzinfo=zone, fold=0), local.replace(tzinfo=zone, fold=1)
    return max(first, second, key=lambda t: t.astimezone(UTC)).astimezone(UTC)


def _signed(ns: int) -> str:
    """A signed duration: `-4:00:00`, not timedelta's `-1 day, 20:00:00` (#3249)."""
    span = timedelta(microseconds=abs(ns) // _NS)
    return f"-{span}" if ns < 0 else str(span)


@dataclass(frozen=True)
class Calendar:
    """rolltimeoffset, the roll zone's adjustment and the data zone's, in nanoseconds, and the
    roll and data zones' names ('' when the writer named none)."""

    roll_offset_ns: int = 0
    roll_adj_ns: int = 0
    data_adj_ns: int = 0
    roll_zone: str = ""
    data_zone: str = ""
    #: how the stack's eodtime rolls: 5 (the offset in force at the roll before; the DST-day hour
    #: and the autumn double roll) or 6 (in the zone's local time, one roll a day). A stack that
    #: reports none is 5. A stack upgraded 5 -> 6 keeps its earlier DST-day partitions as 5 filed
    #: them: the model is the stack's today (a known limit, #3551).
    roll_model: int = 5

    @property
    def zone(self) -> ZoneInfo | None:
        """The roll zone, when it is named and not UTC: its adjustment changes with the date."""
        return None if is_utc_zone(self.roll_zone) else ZoneInfo(self.roll_zone)

    @property
    def data_is_utc(self) -> bool:
        """Does the stack stamp `time` in UTC on every date, not only today?"""
        return not self.data_adj_ns and is_utc_zone(self.data_zone)

    @property
    def is_utc(self) -> bool:
        return (
            not (self.roll_offset_ns or self.roll_adj_ns) and self.zone is None and self.data_is_utc
        )

    @property
    def runner_text(self) -> str:
        """The `-calendar` flag for the q runner ('' when UTC midnight, which needs none)."""
        if self.is_utc:
            return ""
        zone = f",zone={self.roll_zone}" if self.zone is not None else ""
        model = ",roll=6" if self.roll_model == 6 else ""
        return f"off={self.roll_offset_ns},adj={self.roll_adj_ns}{zone}{model}"

    @property
    def describe(self) -> str:
        roll = f"roll zone {self.roll_zone} " if self.roll_zone else "roll zone "
        data = f"data zone {self.data_zone} " if self.data_zone else "data zone "
        return (
            f"rolltimeoffset {_signed(self.roll_offset_ns)}, {roll}"
            f"{_signed(self.roll_adj_ns)} from UTC, {data}"
            f"{_signed(self.data_adj_ns)} from UTC"
        )

    def adjustment_at(self, when: datetime) -> timedelta:
        """The roll zone's offset from UTC at `when`: what the live stack used for a row then."""
        zone = self.zone
        if zone is None:
            return timedelta(microseconds=self.roll_adj_ns // _NS)
        return when.astimezone(zone).utcoffset() or timedelta(0)

    def _getday(self, when: datetime) -> date:
        """TorQ's getday of a UTC instant, at that instant's adjustment."""
        utc = when.astimezone(UTC).replace(tzinfo=None)
        return (
            utc + self.adjustment_at(when) - timedelta(microseconds=self.roll_offset_ns // _NS)
        ).date()

    def _getroll(self, when: datetime, clock: datetime | None = None) -> datetime:
        """TorQ's getroll: the first roll after `when`. Model 5 uses the adjustment in force at
        `when` (at `clock` when given: a live TorQ 5's getroll reads `.z.p`); model 6 the one at
        the roll itself (the zone's local time)."""
        zone = self.zone
        if self.roll_model == 6 and zone is not None:
            tod = timedelta(microseconds=self.roll_offset_ns // _NS) % timedelta(days=1)
            local = when.astimezone(zone).replace(tzinfo=None)
            roll = datetime.combine(local.date(), time.min) + tod
            if roll <= local:
                roll += timedelta(days=1)
            return _gl(roll, zone)
        off = timedelta(microseconds=self.roll_offset_ns // _NS)
        z = (off - self.adjustment_at(clock or when)) % timedelta(days=1)
        utc = when.astimezone(UTC)
        midnight = utc.replace(hour=0, minute=0, second=0, microsecond=0)
        return midnight + z + (timedelta(days=1) if z <= utc - midnight else timedelta(0))

    def day_of(self, when: datetime) -> date:
        """The native partition of a UTC instant: the date the stack's STP filed it under.

        TorQ computes each roll at the roll before (eodtime.q's adjtime reads `.z.p`), so on
        a day the roll zone's clock changes it rolls an hour off the zone's rule; the period
        a roll opens is filed under getday AT that roll, and the extra period of an autumn
        double roll under the next date (#3373 TIME3-2). A model 6 stack rolls in local time, the
        roll itself found by `_getroll`, and is filed the same way. The q runner's
        `.qdev.calendar.day` (scripts/jobs/attached_lib.q) walks the same rolls."""
        if self.zone is None:
            return self._getday(when)
        before, roll = None, self._getroll(when - timedelta(days=7))
        while (nxt := self._getroll(roll)) <= when:
            before, roll = roll, nxt
        day = self._getday(roll)
        return day + timedelta(days=1) if before and self._getday(before) == day else day

    def days_of(self, begin: datetime, end: datetime) -> list[date]:
        """The native partitions the half-open span [begin, end) reaches, in order."""
        if end <= begin:
            return []
        first, last = self.day_of(begin), self.day_of(end - timedelta(microseconds=1))
        return [first + timedelta(days=i) for i in range((last - first).days + 1)]

    def days_before(self, roll: datetime, days: int) -> datetime:
        """The roll `days` native days before `roll`: the same wall time in the roll zone, so a
        day that changed the clocks is 23 or 25 hours long, as it is for the stack."""
        zone = self.zone
        if zone is None:
            return roll - timedelta(days=days)
        return (roll.astimezone(zone) - timedelta(days=days)).astimezone(UTC)


def of(state: dict[str, Any]) -> Calendar | None:
    """The calendar a writer reported; UTC when it reported none; None when it is unreadable
    (an adjustment that is not an integer, or a zone this machine's tz database lacks)."""
    keys = ("rolltimeoffset", "rolltz_adj", "datatz_adj")
    zones = ("rolltimezone", "datatimezone")
    if not any(k in state for k in (*keys, *zones)):
        return Calendar()
    try:
        a, b, c = (int(state.get(k) or 0) for k in keys)
        roll, data = (str(state.get(k) or "") for k in zones)
        cal = Calendar(a, b, c, roll, data)
        _ = cal.zone
        if not is_utc_zone(data):
            ZoneInfo(data)
    except TypeError, ValueError, ZoneInfoNotFoundError:
        return None
    model, _why = _probed_model(state, cal)
    return None if model is None else dataclasses.replace(cal, roll_model=model)


def _probed_model(state: dict[str, Any], cal: Calendar) -> tuple[int | None, str]:
    """The roll model a writer's own getroll answers fit (#3551), and why none when it fits neither.

    `writer_state` only CALLS getroll, at the instants just before the roll zone's last clock
    changes, and reports the answers (`roll_probe_at`, `roll_probe_got`): an attached stack is
    someone else's, and nothing is assigned on it. TorQ 5's getroll reads the zone's offset NOW
    (`adjtime` reads `.z.p`), TorQ 6's the offset at the roll: the two differ just before a change.
    A writer that sent none (UTC, a zone without changes, an older `writer_state`) has nothing to
    tell them apart and both models agree everywhere, so it is recorded as 5, the default."""
    ats, got = state.get("roll_probe_at") or [], state.get("roll_probe_got") or []
    if not ats or cal.zone is None:
        return 5, ""
    try:
        if len(ats) != len(got):
            raise ValueError("a different number of answers than probe instants")
        probes = [writer_clock.moment(str(t)) for t in ats]
        answers = [writer_clock.moment(str(t)) for t in got]
        now = writer_clock.moment(str(state.get("now") or ""))
        if now is None or None in probes or None in answers:
            raise ValueError("a missing clock reading")
        times = [t for t in probes if t is not None]
        clock: datetime = now
    except (ValueError, UqsError) as exc:
        return None, f"its roll-model probe cannot be read ({exc})"
    six = dataclasses.replace(cal, roll_model=6)
    if answers == [cal._getroll(t, clock) for t in times]:
        return 5, ""
    if answers == [six._getroll(t) for t in times]:
        return 6, ""
    return None, (
        f"its getroll at {', '.join(map(str, ats))} answered {', '.join(map(str, got))}, which is "
        "neither TorQ 5's nor TorQ 6's roll: which partition it files a row in cannot be told"
    )


def probe_refusal(state: dict[str, Any]) -> str:
    """Why the writer's roll model cannot be told ('' when it can, or the calendar is unreadable
    for another reason): what a refusal names, with the instants."""
    try:
        keys = ("rolltimeoffset", "rolltz_adj", "datatz_adj")
        a, b, c = (int(state.get(k) or 0) for k in keys)
        cal = Calendar(
            a, b, c, str(state.get("rolltimezone") or ""), str(state.get("datatimezone") or "")
        )
        _ = cal.zone
    except TypeError, ValueError, ZoneInfoNotFoundError:
        return ""
    return _probed_model(state, cal)[1]


def native_day(state: dict[str, Any]) -> date | None:
    """The date the writer says it is filling, in its own calendar (None when not reported)."""
    return writer_clock.day(str(state.get("native_day") or ""))


def previous_roll(state: dict[str, Any], roll: datetime) -> datetime:
    """The LATEST instant the roll before `roll` can have been: what the after-roll fence needs.

    One native day earlier in the roll zone is 23 or 25 hours on a day the clocks change
    (#3249) - but that is the zone's rule, and TorQ does not follow it. eodtime.q's `adjtime`
    reads `.z.p`, so the STP computes each next roll with the offset in force at the PREVIOUS
    roll: a 17:00 New York stack rolled at 22:00Z on 2026-03-08 and reported 21:00Z on the 9th,
    and on 2026-11-01 it rolls at 21:00Z and again at 22:00Z (#3342 TIME3-2). So when the
    roll zone's offset changed in the two days before `roll`, the previous roll is taken a
    whole day before `roll` plus that change - the latest it can have been - so that the fence
    holds back, never admits, a run in the hour after an end of day."""
    cal = of(state) or Calendar()
    rule = cal.days_before(roll, 1)
    if cal.zone is None:
        return rule
    # Walk the stack's own rolls, as day_of does: on the autumn double-roll day the roll before
    # 22:00Z is 21:00Z, an hour back, not a day (UQS2-8).
    before, at = None, roll - timedelta(days=3)
    while (nxt := cal._getroll(at)) < roll:
        before, at = nxt, nxt
    return rule if before is None else before


def earliest_day_start(state: dict[str, Any], roll: datetime) -> datetime:
    """The EARLIEST instant the native day that `roll` closes can have begun: previous_roll's
    counterpart, for a bound a write must stay on the safe side of (uqs job gaps).

    The day before `roll` is one native day earlier in the roll zone, and TorQ computes each roll
    from the one before, so on a day the zone's clock changes the true start is within that change
    of a whole day. The earliest is returned."""
    cal = of(state) or Calendar()
    rule = cal.days_before(roll, 1)
    if cal.zone is None:
        return rule
    if cal.roll_model == 6:  # one roll a day, found exactly: the wall-clock rule misses a gap (W3)
        return previous_roll(state, roll)
    shift = abs(cal.adjustment_at(roll) - cal.adjustment_at(roll - timedelta(days=2)))
    return min(rule, roll - timedelta(days=1) - shift)


def day_start(state: dict[str, Any], day: date, roll: datetime) -> datetime | None:
    """The UTC instant at which native day `day` begins, from the next roll and today's native day.

    The roll closes today's native day, so today began one native day before it, and earlier
    days one native day apart each (`Calendar.days_before`: a clock change in the roll zone
    is kept). None when the writer did not say its native day, in which case the caller
    compares calendar dates as before."""
    today = native_day(state)
    if today is None:
        return None
    return (of(state) or Calendar()).days_before(roll, 1 + (today - day).days)


def active_start(state: dict[str, Any], active: date, roll: datetime | None) -> datetime | None:
    """The UTC instant the partition the stack is filling began (None when it cannot be said)."""
    return day_start(state, active, roll) if roll is not None else None


def _spans_cover(dates: list[date], spans: list[tuple[datetime, datetime]] | None) -> bool:
    """Do `spans` account for every date in `dates`? Only then may they stand in for them.

    Each span must be a non-empty, zone-aware [from, to) and every date must meet one; anything
    else (no spans, a reversed or naive span, a date no span reaches) is inconsistent."""
    if not spans or any(a.tzinfo is None or b.tzinfo is None or a >= b for a, b in spans):
        return False
    return all(any(_meets(d, a, b) for a, b in spans) for d in dates)


def _day_bounds(d: date) -> tuple[datetime, datetime]:
    begin = datetime.combine(d, time.min, tzinfo=UTC)
    return begin, begin + timedelta(days=1)


def _meets(d: date, a: datetime, b: datetime) -> bool:
    begin, end = _day_bounds(d)
    return a < end and b > begin


def touched_days(
    state: dict[str, Any],
    dates: list[date],
    active: date,
    roll: datetime | None,
    spans: list[tuple[datetime, datetime]] | None = None,
) -> list[date]:
    """The window days that reach the partition the stack is filling.

    A window is a UTC calendar day; the stack's day starts where its roll puts it. With the
    plan's exact half-open `spans` (#2974), a day is touched only where a span on it ends after
    that start: [00:00, 22:00) of a day the stack's partition starts at 22:00 is completed
    history. Without them, or when they do not account for every date, the whole day counts.
    """
    start = active_start(state, active, roll)
    if start is None:
        return [d for d in dates if d >= active]
    if spans is not None and _spans_cover(dates, spans):
        return [
            d
            for d in dates
            if any(min(b, _day_bounds(d)[1]) > start for a, b in spans if _meets(d, a, b))
        ]
    return [d for d in dates if _day_bounds(d)[1] > start]


def of_runner_text(text: str) -> Calendar:
    """The calendar a `runner_text` names ('' is UTC midnight): what a plan carries forward."""
    if not text:
        return Calendar()
    fields = dict(part.split("=", 1) for part in text.split(","))
    return Calendar(
        int(fields["off"]),
        int(fields["adj"]),
        roll_zone=fields.get("zone", ""),
        roll_model=int(fields.get("roll", 5)),
    )


def rolls_from(text: str, roll: datetime, count: int) -> list[datetime]:
    """`roll` and the `count - 1` rolls after it, for the calendar a `runner_text` names: each
    the next TorQ's getroll gives from the one before, so a clock change in a named roll
    zone moves them as it moves the stack's (UQSREST-12). What a plan reports as its
    writers' next rolls, for `uqs cron add`'s fence."""
    cal, out = of_runner_text(text), [roll]
    while len(out) < count:
        out.append(cal._getroll(out[-1]))
    return out


def runner_text_of(state: dict[str, Any]) -> str:
    """The runner's calendar text for a reported state; UTC when it reports none."""
    return (of(state) or Calendar()).runner_text
