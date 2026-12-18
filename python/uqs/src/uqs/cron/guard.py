"""The not-due check of `uqs cron run ENTRY`, before anything slow loads (#2987).

When the host's zone is not the entry's, the crontab line fires every hour (or
every minute) and most firings are not the entry's. Each one would otherwise
load the whole command line, `.env` and `.envrc` (direnv, possibly a command)
only to exit; this answers first, from schedule.py and the entries file alone.

It may only ever say "not due". When the entry cannot be found here - the
directory `.env` would move is not yet loaded - it says nothing, and the
command's own check, after `.env`, decides. `now` is taken as the process
starts, so a slow start does not slip the firing into the next minute.

Only a firing is checked: the crontab line sets `UQS_CRON_ENTRY` to the entry,
and a `uqs cron run ENTRY` typed by hand, without it, runs the entry now (#3181).
"""

from __future__ import annotations

import os
from datetime import UTC, datetime

from uqs.cron import entries, schedule
from uqs.cron.crontab import ENTRY_ENV

#: `not_due`'s host zone when none is given: this machine's, looked up.
LOCAL = "local"

#: When the process started, set by `exit_if_not_due`: `uqs cron run`'s own check, after the
#: whole command line has loaded, reads it, not a clock that may be in the next minute (U14).
STARTED: datetime | None = None


def fired(name: str, environ: dict[str, str] | None = None) -> bool:
    """Whether this `uqs cron run NAME` is the crontab's firing, not one typed by hand."""
    return (os.environ if environ is None else environ).get(ENTRY_ENV) == name


def _env_may_move_entries(environ: dict[str, str] | None = None) -> bool:
    """Whether the entries file this check would read is the checkout's default while the
    checkout's `.env` or `.envrc`, not yet loaded, may move it (UQS_DATA_ROOT, UQS_ATTACH_DIR):
    a stale file there, holding an entry of the name, would end the firing for good (#3501)."""
    env = os.environ if environ is None else environ
    if any(env.get(k, "").strip() for k in ("UQS_ATTACH_DIR", "UQS_DATA_ROOT")):
        return False  # already set: the path read is the one the command reads
    try:
        from uqs.paths import repo_root

        root = repo_root()
        return (root / ".env").exists() or (root / ".envrc").exists()
    except Exception:  # anything odd: say nothing
        return True


def not_due(name: str, now: datetime | None = None, host: str | None = LOCAL) -> bool:
    """Whether entry `name` is certainly not due now: a guarded line firing off its time."""
    now = now or datetime.now(UTC)
    if not fired(name):
        return False  # by hand: run it now
    if _env_may_move_entries():
        return False  # the file read here may not be the one `.env` selects: the command decides
    try:
        e = entries.load(only=name).get(name)
    except Exception:  # anything odd: let the command say what is wrong
        return False
    if e is None:
        return False
    host_tz = schedule.host_zone() if host == LOCAL else host
    if not schedule.guarded(e.parsed, e.tz, host_tz, now):
        return False  # the line is the entry's own: cron has already decided
    return not schedule.due(e.parsed, e.tz, now)


def exit_if_not_due(argv: list[str], now: datetime) -> None:
    """`argv` = uqs's words: exit 0 at once for `cron run ENTRY` when ENTRY is not due."""
    global STARTED
    STARTED = now
    if len(argv) >= 3 and argv[0] == "cron" and argv[1] == "run" and not argv[2].startswith("-"):
        if not_due(argv[2], now):
            raise SystemExit(0)
