"""A crontab as text: the uqs block within the user's own lines, which are theirs and go back
byte for byte (#3501). What the block holds is uqs.cron.crontab's."""

from __future__ import annotations

import re
from dataclasses import dataclass

from uqs.cron.entries import Entry
from uqs.paths import UqsError

BEGIN = "# >>> uqs cron (managed by `uqs cron install`; edit with `uqs cron`, not by hand) >>>"
END = "# <<< uqs cron <<<"


class CrontabError(UqsError):
    """The crontab cannot be read, written or changed as asked."""


@dataclass(frozen=True)
class Split:
    before: list[str]
    block: list[str] | None
    after: list[str]


def split(text: str) -> Split:
    """The crontab around the block, and the block (markers included), or None."""
    # Only a newline ends a line: str.splitlines also breaks at form feed, U+0085, U+2028 and
    # \x1c, which cron does not, so a user's line holding one would be cut in two (#3501).
    lines = (text[:-1] if text.endswith("\n") else text).split("\n") if text else []
    if BEGIN not in lines:
        return Split(lines, None, [])
    i = lines.index(BEGIN)
    try:
        j = lines.index(END, i)
    except ValueError:
        raise CrontabError(
            "the crontab has the start of the uqs cron block but not its end - fix it with "
            "`crontab -e` (delete the block from its first line), then `uqs cron install`"
        ) from None
    return Split(lines[:i], lines[i : j + 1], lines[j + 1 :])


#: A CRON_TZ assignment line: its value.
CRON_TZ = re.compile(r"(?m)^[ \t]*CRON_TZ[ \t]*=[ \t]*(.*?)[ \t]*$")


def printable(text: str) -> str:
    """`text` as read (`read`) made fit to print: a byte that was not UTF-8, kept as a
    surrogate for the write back, shown as the replacement character."""
    return text.encode("utf-8", errors="surrogateescape").decode("utf-8", errors="replace")


_DAYS = "Sun Mon Tue Wed Thu Fri Sat".split()


def in_words(e: Entry) -> str:
    """The schedule said plainly where it is simple - `06:10, Mon-Fri, UTC` - else the fields."""
    m, h, dom, mon, dow = e.cron.split()
    if not (m.isdigit() and h.isdigit()):
        return f"{e.cron}, {e.tz}"
    days = []
    if "/" in dow:  # a step's digits are a count, not days (#3181)
        days.append(f"weekdays {dow}")
    elif dow != "*":
        dow = re.sub(r"\b(\d)-\1\b", r"\1", dow)  # 0-0 is one day, not `Sun-Sun`
        days.append(re.sub(r"\d", lambda d: _DAYS[int(d.group()) % 7], dow))
    if dom != "*":
        # cron runs a line restricting both a day of month and of week on either, not both -
        # but a field that starts with `*` (`*/2`) makes it both
        both = " and " if dom.startswith("*") or dow.startswith("*") else " or "
        days = [both.join([*days, f"day {dom}"])]
    if mon != "*":
        days.append(f"month {mon}")
    return ", ".join([f"{int(h):02d}:{int(m):02d}", *(days or ["every day"]), e.tz])
