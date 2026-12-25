"""The five-field cron expression, matched against a time in the entry's own zone (#2987).

Standard cron, written here rather than taken from a library: `minute hour
day-of-month month day-of-week`, each `*`, a number, a range `a-b`, a step `*/n`
or `a-b/n`, or a comma-separated list of those; months and days of the week also
by their three-letter names, and day of week 7 is Sunday as 0 is. When both
day fields are restricted (neither starts with `*`) a day matches if EITHER does,
as every cron does; otherwise both must.

Each entry has a zone, UTC unless it says otherwise, written as the zone
database spells it (`europe/london` is Europe/London on every host, #3253).
cron runs lines in the system's zone - /etc/localtime, never the TZ of the
shell that installed them (#3253) - and not every cron reads CRON_TZ (macOS's
does not), so when that zone is not the entry's the crontab line fires every
hour at the entry's minute - every minute when the two zones can differ by a
fraction of an hour - and `uqs cron run` checks the five fields here, in the
entry's zone, through zoneinfo, rather than a crontab rewritten twice a year.

A clock change is taken as cron takes it (Vixie cron and cronie, #3253): an
entry at a fixed time - neither its minute nor its hour a `*` - whose wall time
the clocks skip runs once, that minute after the jump, and one whose wall time
they repeat runs only the first time. An entry whose minute or hour is a `*`
fires at each wall time the clock shows.

A leaf: no uqs import, so guard.py can match before anything slow loads.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from zoneinfo import TZPATH, ZoneInfo, ZoneInfoNotFoundError, available_timezones

DEFAULT_TZ = "UTC"
#: The fields in order: their names, and the values each takes.
FIELDS = (
    ("minute", 0, 59),
    ("hour", 0, 23),
    ("day of month", 1, 31),
    ("month", 1, 12),
    ("day of week", 0, 7),
)
_NAMES: dict[int, dict[str, int]] = {
    3: {m: i + 1 for i, m in enumerate("jan feb mar apr may jun jul aug sep oct nov dec".split())},
    4: {d: i for i, d in enumerate("sun mon tue wed thu fri sat".split())},
}
#: How far ahead `next_runs` looks before deciding an expression never fires
#: (`0 0 30 2 *`): far enough for a 29 February on a given weekday.
_HORIZON = timedelta(days=366 * 28)
#: The names zoneinfo gives the one zone with no offset ever.
_UTC_KEYS = {"UTC", "Etc/UTC", "Etc/UCT", "UCT", "Etc/GMT", "GMT", "Zulu", "Etc/Zulu"}


class CronError(ValueError):
    """An expression or zone that cannot be scheduled, saying why."""


@dataclass(frozen=True)
class Cron:
    """A parsed expression: the values each field allows, and whether each day field was `*`."""

    text: str
    minutes: frozenset[int]
    hours: frozenset[int]
    days: frozenset[int]
    months: frozenset[int]
    weekdays: frozenset[int]
    any_day: bool
    any_weekday: bool

    @property
    def fixed_time(self) -> bool:
        """Whether neither the minute nor the hour is a `*`: cron's test for whether a
        clock change moves the entry (a wall time skipped runs late, one repeated once)."""
        minute, hour = self.text.split()[:2]
        return not (minute.startswith("*") or hour.startswith("*"))

    def matches(self, local: datetime) -> bool:
        """Whether `local` - a wall time in the entry's zone - is one this expression names."""
        if local.minute not in self.minutes or local.hour not in self.hours:
            return False
        if local.month not in self.months:
            return False
        dom = local.day in self.days
        dow = (local.isoweekday() % 7) in self.weekdays
        if self.any_day or self.any_weekday:
            return dom and dow
        return dom or dow


def _value(text: str, index: int) -> int:
    name, low, high = FIELDS[index]
    names = _NAMES.get(index, {})
    if text.lower() in names:
        return names[text.lower()]
    if not (text.isascii() and text.isdigit()):  # str.isdigit takes any script's digits
        raise CronError(f"{text!r} is not a {name}")
    value = int(text)
    if not low <= value <= high:
        raise CronError(f"{name} {value} is outside {low}-{high}")
    return value


def _field(text: str, index: int) -> frozenset[int]:
    name, low, high = FIELDS[index]
    out: set[int] = set()
    for part in text.split(","):
        body, _, step_text = part.partition("/")
        step = 1
        if "/" in part and not step_text:
            raise CronError(f"{part!r}: a step needs a number after the /, e.g. */5")
        if step_text:
            if not (step_text.isascii() and step_text.isdigit()) or int(step_text) == 0:
                raise CronError(f"{part!r}: the step of a {name} is a whole number from 1")
            step = int(step_text)
        if body == "*":
            first, last = low, high
        elif "-" in body:
            a, _, b = body.partition("-")
            first, last = _value(a, index), _value(b, index)
            if first > last:
                raise CronError(f"{part!r}: a {name} range runs low to high")
        else:
            first = _value(body, index)
            if step_text:  # cron takes a step only after * or a range
                raise CronError(
                    f"{part!r}: a step goes after * or a range, e.g. */{step_text} or "
                    f"{body}-{high}/{step_text}"
                )
            last = first
        out.update(range(first, last + 1, step))
    if index == 4 and 7 in out:  # 7 is Sunday, as 0 is
        out = (out - {7}) | {0}
    return frozenset(out)


def parse(text: str) -> Cron:
    """`text` as five cron fields, or a CronError naming the field that is wrong."""
    words = text.split()
    if len(words) != 5:
        raise CronError(
            f"{text!r} is not a cron expression: it takes five fields - minute, hour, day of "
            "month, month and day of week, e.g. '10 6 * * 1-5'"
        )
    sets = [_field(w, i) for i, w in enumerate(words)]
    minutes, hours, days, months, weekdays = sets
    return Cron(
        " ".join(words),
        minutes,
        hours,
        days,
        months,
        weekdays,
        any_day=words[2].startswith("*"),
        any_weekday=words[4].startswith("*"),
    )


def zone(key: str) -> ZoneInfo:
    """The zone named `key` (an IANA name such as Europe/London), or a CronError."""
    try:
        return ZoneInfo(key)
    except ZoneInfoNotFoundError, ValueError:
        raise CronError(
            f"{key!r} is not a time zone: give an IANA name, e.g. UTC or Europe/London"
        ) from None


def _spelled_exactly(key: str) -> bool:
    """Whether a zone file named `key`, in exactly that case, is on the zone path: a
    case-insensitive file system (macOS's) opens `europe/london` too."""
    for root in TZPATH:
        here, found = Path(root), True
        for part in key.split("/"):
            try:
                found = part in os.listdir(here)
            except OSError:
                found = False
            if not found:
                break
            here = here / part
        if found:
            return True
    return False


def canonical(key: str) -> str:
    """`key` as the zone database spells it - `europe/london` is Europe/London - or a
    CronError (#3253). An entry's zone is compared by name with the host's, and a
    spelling only a case-insensitive file system opens would be refused on Linux. The
    spelling is matched without case against the database's names, never the disk's."""
    if key in _UTC_KEYS or _spelled_exactly(key):
        zone(key)
        return key
    known = {k.casefold(): k for k in available_timezones()}
    if key.casefold() not in known:
        raise CronError(f"{key!r} is not a time zone: give an IANA name, e.g. UTC or Europe/London")
    zone(known[key.casefold()])
    return known[key.casefold()]


def _skipped(local: datetime, where: ZoneInfo, instant: datetime) -> datetime | None:
    """The wall time the clocks skipped that `local` stands in for - the same minute
    before the jump, when `instant` is within a jump's length after one - else None."""
    before = (instant - timedelta(hours=3)).astimezone(where).utcoffset()
    now = local.utcoffset()
    if before is None or now is None or now <= before:
        return None
    wall = local.replace(tzinfo=None) - (now - before)
    back = wall.replace(tzinfo=where).astimezone(UTC).astimezone(where).replace(tzinfo=None)
    return wall if back != wall else None  # a wall time that exists was not skipped


def _fires(cron: Cron, where: ZoneInfo, instant: datetime) -> bool:
    """Whether cron would run the entry at `instant`, a clock change taken as cron takes it."""
    local = instant.astimezone(where)
    if cron.matches(local):
        return not (cron.fixed_time and local.fold)  # a repeated wall time runs once
    if not cron.fixed_time:
        return False
    wall = _skipped(local, where, instant)
    return wall is not None and cron.matches(wall)


def due(cron: Cron, tz: str, now: datetime) -> bool:
    """Whether the entry is due at `now` (aware, any zone): its minute, in its own zone,
    with a clock change taken as cron takes it (the module's docstring, #3253)."""
    return _fires(cron, zone(tz), now)


def next_runs(
    cron: Cron, tz: str, after: datetime, count: int = 3, until: datetime | None = None
) -> list[datetime]:
    """The next `count` times the entry fires after `after` (and before `until`, when
    given), as aware times in its zone - `due`'s times, clock changes included.

    Stepped in real (UTC) minutes, so a clock change is crossed as it happens; an hour
    or a day the expression cannot match is skipped whole, never past its end, and
    never across the hours just after a clock change, when a skipped time runs."""
    where = zone(tz)
    t = after.astimezone(UTC).replace(second=0, microsecond=0) + timedelta(minutes=1)
    end = t + _HORIZON if until is None else min(t + _HORIZON, until.astimezone(UTC))
    out: list[datetime] = []
    while len(out) < count and t < end:
        local = t.astimezone(where)
        changed = (t - timedelta(hours=3)).astimezone(where).utcoffset() != local.utcoffset()
        day_ok = local.month in cron.months and (
            (local.day in cron.days and (local.isoweekday() % 7) in cron.weekdays)
            if cron.any_day or cron.any_weekday
            else (local.day in cron.days or (local.isoweekday() % 7) in cron.weekdays)
        )
        if changed:
            if _fires(cron, where, t):
                out.append(local)
            t += timedelta(minutes=1)
        elif not day_ok or local.hour not in cron.hours:
            # Skip only across a constant UTC offset. A transition can remove
            # two hours (Troll) or only half an hour (Lord Howe).
            left = 60 - local.minute if day_ok else (24 - local.hour) * 60 - local.minute
            target = t + timedelta(minutes=left)
            if target.astimezone(where).utcoffset() != local.utcoffset():
                t += timedelta(minutes=1)
            else:
                t = target
        else:
            if _fires(cron, where, t):
                out.append(local)
            t += timedelta(minutes=1)
    return out


#: Where the system's zone is set: what cron, started by the system, runs lines in.
LOCALTIME = Path("/etc/localtime")
#: Debian's and Ubuntu's name for the system zone, beside a copied /etc/localtime.
TIMEZONE_FILE = Path("/etc/timezone")


def host_zone(localtime: Path | None = None, timezone_file: Path | None = None) -> str | None:
    """The zone cron runs this machine's lines in: where /etc/localtime points; where
    it is a copy, not a link, the name /etc/timezone gives, else the zone file whose
    bytes it holds; else None (unknown - treated as differing from every entry's).
    Never `TZ`: that is the installing shell's, and cron, started by the system, does
    not see it - a TZ=UTC in a profile on a London machine wrote lines that fired an
    hour off (#3253). The system's /etc/timezone is read only beside the system's
    /etc/localtime: a `localtime` given is answered from it and `timezone_file` alone."""
    if timezone_file is None and localtime is None:
        timezone_file = TIMEZONE_FILE
    localtime = localtime or LOCALTIME
    try:
        if not localtime.exists():
            return None
        target = str(localtime.resolve())
    except OSError:
        return None
    _, found, key = target.partition("zoneinfo/")
    if not (found and key):
        try:
            key = timezone_file.read_text(errors="replace").strip() if timezone_file else ""
        except OSError:
            key = ""
        key = key or _zone_holding(localtime) or ""
    try:
        return canonical(key) if key else None
    except CronError:
        return None


def _zone_holding(localtime: Path) -> str | None:
    """The zone whose file on the zone path has `localtime`'s bytes: a copied
    /etc/localtime names no zone of its own. None when no zone file matches."""
    try:
        data = localtime.read_bytes()
    except OSError:
        return None
    found = []
    for root in TZPATH:
        for key in available_timezones():
            try:
                if (Path(root) / key).read_bytes() == data:
                    found.append(key)
            except OSError:
                continue
        if found:
            break
    # an Area/City name first (Europe/London, not its alias GB): any of them has the
    # zone's rules, and a name that differs from the entry's only makes its line guarded
    named = [k for k in found if "/" in k and not k.startswith(("posix/", "right/", "Etc/"))]
    return min(named or found, key=lambda k: (len(k), k)) if found else None


def _zone_bytes(key: str) -> bytes | None:
    """The bytes of zone `key`'s file on the zone path, None when there is none."""
    for root in TZPATH:
        try:
            return (Path(root) / key).read_bytes()
        except OSError, ValueError:
            continue
    return None


def _same(a: str, b: str) -> bool:
    """Whether zones a and b are one: the same name, both UTC, or byte-identical
    files - a copied /etc/localtime may be named by a link (Europe/Jersey, US/Eastern)
    whose rules are the entry's zone's own (#3404)."""
    if a == b or (a in _UTC_KEYS and b in _UTC_KEYS):
        return True
    data = _zone_bytes(a)
    return data is not None and data == _zone_bytes(b)


def _whole_hours_apart(a: str, b: str, around: datetime) -> bool:
    """Whether zones a and b differ by whole hours at every instant of two years from `around`."""
    za, zb = zone(a), zone(b)
    t = around.astimezone(UTC)
    for _ in range(2 * 365):
        ta, tb = t.astimezone(za).utcoffset(), t.astimezone(zb).utcoffset()
        assert ta is not None and tb is not None
        if (ta - tb).total_seconds() % 3600:
            return False
        t += timedelta(days=1)
    return True


def line_schedule(cron: Cron, tz: str, host: str | None, now: datetime) -> str:
    """The five fields the crontab line carries for an entry in zone `tz` on a host in `host`.

    The entry's own fields where the zones are one; otherwise its minute every hour,
    or every minute where the zones can be a fraction of an hour apart. guard.py
    then decides, in the entry's zone, whether the line's firing is the entry's."""
    if host is not None and _same(tz, host):
        return cron.text
    if host is not None and _whole_hours_apart(tz, host, now):
        return f"{cron.text.split()[0]} * * * *"
    return "* * * * *"


def guarded(cron: Cron, tz: str, host: str | None, now: datetime) -> bool:
    """Whether the crontab line fires more often than the entry, so `uqs cron run` must check."""
    return line_schedule(cron, tz, host, now) != cron.text
