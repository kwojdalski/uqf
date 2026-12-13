"""A tickerplant's own log directories, and which one a replay reads.

Split from stack/replay.py: `<procname>_<YYYY.MM.DD>`, one per day, holding a file per
table per period plus the `stpmeta` table that names them.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import TYPE_CHECKING

from uqs.paths import UqsError

if TYPE_CHECKING:
    from uqs.stack.replay import RunningPlant

#: A segmented log directory: `<procname>_<YYYY.MM.DD>`, one per day, holding
#: a file per table per period plus the `stpmeta` table that names them.
LOG_DIR = re.compile(r"^(?P<procname>.+)_(?P<date>\d{4}\.\d{2}\.\d{2})$")


def log_dirs(plant: RunningPlant) -> list[Path]:
    """The plant's own log directories, oldest first.

    Only the ones named for THIS plant: one `tplogdir` holds every plant's
    logs side by side, and replaying `sctp1_...` because it sorted last would
    be the same wrong-log mistake as reading the configured path.
    """
    if not plant.tplogdir.is_dir():
        raise UqsError(
            f"{plant.procname} is running with -tplogdir {plant.tplogdir}, which does not "
            "exist - the plant has written no log yet, or it cannot be read from here"
        )
    found = []
    for entry in plant.tplogdir.iterdir():
        match = LOG_DIR.match(entry.name)
        if entry.is_dir() and match and match["procname"] == plant.procname:
            found.append((match["date"], entry))
    return [entry for _date, entry in sorted(found)]


def log_date(directory: Path) -> str | None:
    """The `YYYY.MM.DD` a log directory is named for, or None."""
    match = LOG_DIR.match(directory.name)
    return match["date"] if match else None


def resolve_log_dir(
    plant: RunningPlant, date: str | None = None, replayable: frozenset[str] | None = None
) -> Path:
    """The log directory to replay: the day asked for, or the plant's newest
    REPLAYABLE one.

    The newest log is today's while the plant is writing, and today is not the
    HDB's to take (#2196), so the default is the newest day in `replayable` -
    the dates end of day has handed over. `replayable` None means "no
    restriction", which is only right when nothing can be judged.
    """
    dirs = log_dirs(plant)
    if not dirs:
        raise UqsError(
            f"{plant.tplogdir} holds no log directory for {plant.procname} - it is named "
            f"{plant.procname}_<date>, and nothing there matches"
        )
    if date is None:
        eligible = [d for d in dirs if replayable is None or log_date(d) in replayable]
        if not eligible:
            days = ", ".join(str(log_date(d)) for d in dirs)
            raise UqsError(
                f"{plant.procname} has no log for a day end of day has handed over to the "
                f"HDB (it has: {days}) - the live day is the rdb's and the wdb's to write. "
                "Pass --date for a handed-over day, or --tplogdir for a log of your own"
            )
        return eligible[-1]
    wanted = plant.tplogdir / f"{plant.procname}_{date}"
    if wanted not in dirs:
        # Split rather than re-matched: every name here came back from
        # log_dirs, which only returns what already matched.
        days = ", ".join(d.name.rsplit("_", 1)[-1] for d in dirs)
        raise UqsError(f"{plant.procname} has no log for {date} - it has: {days}")
    return wanted
