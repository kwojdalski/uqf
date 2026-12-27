"""The days whose end wdb1 did not see, so no end of day wrote them to the HDB.

TorQ writes a day to the HDB once, when the tickerplant says it is over and the WDB is there to
hear it. A stack stopped in the evening and started the next morning, a wdb1 killed in its save,
a tickerplant down across the roll: the day stays in the WDB's directory (as far as it was
flushed) and, whole, in the plant's log. Nothing moves it later, and no query says it is missing.

It is not finished automatically: the log is replayed over the day's partition, and a day is the
operator's to rewrite. `uqs data replay` does it (stack/replay.py), from the log and not from the
WDB's part of it, so a save stopped half-way is neither lost nor written twice. `set_aside` then
clears the WDB's copy - once the HDB holds at least its rows, else it is kept beside.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import tempfile
from collections.abc import Set
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path

from uqs import remedy
from uqs.interpreter import q_interpreter
from uqs.liveness import pid_alive
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive
from uqs.stack.compress import refused
from uqs.stack.env import with_interpreter
from uqs.stack.hdb_lock_path import SIZE_RECORD, beside, write_lock
from uqs.stack.hdb_shape import _PARTITION, roots  # noqa: PLC2701 - the one date rule
from uqs.stack.listing import _list_processes
from uqs.stack.replay_logs import LOG_DIR
from uqs.stack.runtime import query

log = get_logger()

#: Logs TorQ keeps of its own tables, which no WDB saves.
_NOT_SAVED = ("_heartbeat_", "_logmsg_", "_segmentederrorlogfile_")
#: The tickerplant whose log `uqs data replay` replays: another's, beside it, says nothing of this
#: stack's days (`.qetl.io.replayed_plant`).
REPLAYED_PLANT = "stp1"
#: The starter pack's sample, which a new HDB is seeded with: not this HDB's first days
#: (`.qetl.io.sample_days`).
SAMPLE_DAYS = {"2015.01.07", "2015.01.08"}
#: An empty q log: its header.
_HEADER_BYTES = 8


@dataclass(frozen=True)
class Day:
    """A day no end of day wrote: `YYYY.MM.DD`, and whether the plant's log of it is there."""

    day: str
    logged: bool

    @property
    def iso(self) -> str:
        return self.day.replace(".", "-")


def wdb_dir(paths: UqsPaths) -> Path:
    """wdb1's directory (KDBWDB, stack/env.py)."""
    return paths.torqdata / "wdbhdb"


def _dates(directory: Path) -> set[str]:
    try:
        return {p.name for p in directory.iterdir() if _PARTITION.match(p.name)}
    except OSError:
        return set()


def _has_rows(file: Path) -> bool:
    if any(word in file.name for word in _NOT_SAVED) or file.name.startswith("stpmeta"):
        return False
    try:
        if file.suffix != ".gz":
            return file.stat().st_size > _HEADER_BYTES
        with file.open("rb") as fh:  # gzip's last four bytes are the size it unzips to
            fh.seek(-4, 2)
            return int.from_bytes(fh.read(4), "little") > _HEADER_BYTES
    except OSError:
        return False


def _logs(paths: UqsPaths, plant: str | None = None) -> dict[str, list[Path]]:
    """{day: the tickerplants' log directories of it}, or one tickerplant's."""
    found: dict[str, list[Path]] = {}
    try:
        for entry in (paths.torqdata / "tplogs").iterdir():
            if entry.is_dir() and (named := LOG_DIR.match(entry.name)) is not None:
                if plant in (None, named["procname"]):
                    found.setdefault(named["date"], []).append(entry)
    except OSError:
        pass
    return found


def _being_written(paths: UqsPaths) -> bool:
    """Whether a live process holds the HDB root, as an end of day under way does."""
    try:
        owner = json.loads((write_lock(paths.hdb_dir) / "owner").read_text())
        return pid_alive(int(owner["pid"]))
    except OSError, ValueError, KeyError, TypeError:
        return False


def unmounted(paths: UqsPaths) -> str | None:
    """Why an HDB that holds no day is taken for one whose volume is not mounted, or None: the
    rule of `.qtorq.mounted.refusal` (scripts/processes/uqs_mounted.q)."""
    root = paths.hdb_dir
    marker, record = beside(root, "new"), beside(root, SIZE_RECORD)
    if _dates(root) or (root / "par.txt").exists() or marker.exists():
        return None
    try:
        size = int(record.read_text().split(" ")[0])
    except OSError, ValueError:
        size = 0
    held, today = _dates(wdb_dir(paths)), _utc_day()
    logs = _logs(paths)
    saved = [d for d in sorted(logs) if d < today and d not in held and _day_logged(logs[d])]
    if not saved and (size <= 0 or (root / "sym").exists()):
        return None
    evidence = (
        f"the tickerplant logged {saved[-1]}, which is not in wdb1's directory (saved, unless "
        "wdb1 did not run)"
        if saved
        else f"its sym file is on record with {size} bytes"
    )
    return (
        f"no day in the HDB at {root}, but {evidence}. Volume not mounted? Mount it, then start "
        f"again. New, or emptied on purpose? `touch {marker}`"
    )


def no_longer_new(root: Path) -> None:
    """Take the file away that says the HDB is meant to be empty, once it holds a day: left lying,
    it would hide the day its volume is not mounted."""
    if _dates(root):
        beside(root, "new").unlink(missing_ok=True)


def emptied(paths: UqsPaths) -> None:
    """The HDB was emptied on purpose (`uqs clean`): what is left of its past, the size record and
    the tickerplant's logs, is no sign of an unmounted volume."""
    if paths.torqdata.is_dir() and not _dates(paths.hdb_dir):
        beside(paths.hdb_dir, SIZE_RECORD).unlink(missing_ok=True)
        beside(paths.hdb_dir, "new").touch()


def _utc_day() -> str:
    return datetime.now(UTC).strftime("%Y.%m.%d")


def _day_logged(directories: list[Path]) -> bool:
    return any(_has_rows(f) for at in directories for f in at.iterdir())


def days(paths: UqsPaths, up: Set[str] | None = None) -> list[Day]:
    """The days no end of day wrote and none will, oldest first; none of an unmounted HDB.

    `up` is the stack's running processes, asked of `ps` when not given. A day's end is over when
    the WDB has opened a later one, as TorQ does after the move, or the HDB has a later one - so a
    day being sorted is never named - and it is before the plant's own day, which its newest log
    says, whatever later partition the HDB holds. With no WDB running no end of day is; with no
    plant either, its day is over when the date in UTC is a later one."""
    if _being_written(paths) or unmounted(paths):
        return []
    up = set(alive.from_process_file(paths)) if up is None else up
    held, logs = _dates(wdb_dir(paths)), _logs(paths)
    stored = {d for root in roots(paths.hdb_dir) for d in _dates(root)}
    plant = max(logs, default="") if "wdb1" in up or "stp1" in up else _utc_day()
    # of a stack that runs no WDB, with nothing in the WDB's directory, a day is not asked for
    over = held | stored if "wdb1" in up or not held else {plant}
    now = min(max(over, default=""), plant or "9999")
    # A day the WDB never opened leaves only its log; one before the HDB's oldest was cleaned away.
    own = _logs(paths, REPLAYED_PLANT)
    oldest = min(stored - SAMPLE_DAYS, default="9999")
    missed = {d for d in own if oldest < d < now} - stored - held
    lost = {d for d in missed if _day_logged(own[d])}
    return [Day(d, d in own) for d in sorted(held | lost) if d < now]


def message(paths: UqsPaths, found: Day, port: int | None = None) -> str:
    """What happened to a day, and the command that finishes it."""
    said = (
        f"{found.day} never reached the HDB: wdb1 did not see that day end (the stack was "
        "stopped, or wdb1 or stp1 was down), so no query finds it. "
    )
    if not found.logged:
        return (
            said
            + f"There is no log of it by {REPLAYED_PLANT}, so no replay can write it: what wdb1 "
            f"had saved of it is kept in {wdb_dir(paths) / found.day}"
        )
    command = remedy.command(f"data replay --date {found.iso} --apply", port)
    return said + f"With stp1, wdb1 and hdb1 up, write it from the plant's log: {command}"


#: The tables of which the first partition directory holds more rows than the second's: a
#: column cut short by a killed save counts as many rows as it has.
_MORE_Q = r"""
rows:{[d;t] p:` sv (hsym `$d),t; @[{min count each get each ` sv' x,/:get ` sv x,`.d};p;0]};
t:key hsym `$.z.x 0;
-1 "OK "," " sv string t where rows[.z.x 0]'[t]>rows[.z.x 1]'[t];
exit 0
"""


def _unread(paths: UqsPaths, wdb_day: Path, hdb_day: Path) -> list[str]:
    """The tables whose day the HDB holds fewer rows of than wdb1's directory."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("no q interpreter to compare the day with - set QCMD")
    with tempfile.TemporaryDirectory() as tmp:
        script = Path(tmp) / "more.q"
        script.write_text(_MORE_Q)
        done = subprocess.run(  # noqa: S603 - argv, never a shell
            [str(q), str(script), "-q", str(wdb_day), str(hdb_day)],
            env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace",
        )  # fmt: skip
    said = [ln for ln in done.stdout.splitlines() if ln.startswith("OK")]
    if not said:
        raise UqsError(
            f"the day could not be compared: {(done.stdout + done.stderr).strip()[:300]}"
        )
    return said[-1].split()[1:]


#: An RDB that had the day's end but not the WDB's word that the day is saved: it still holds the
#: day's rows, or only its date, beside the live day's.
_RDB_Q = "{{if[x in @[value;`.rdb.rdbpartition;()]; reload x]; `ok}}[{day}]"
#: What TorQ's own end of day sends: the gateway reads again which dates each tier holds.
_GATEWAY_Q = "{[] reloadend[`]; `ok}[]"


def tell_tiers(paths: UqsPaths, day: str, port: int | None) -> None:
    """The end of `day` as a WDB tells it once the HDB serves it: the RDB lets go of the day, then
    the gateway routes it to the HDB. A query over both tiers else misses the day, or fails."""
    for proctype, expr in (("rdb", _RDB_Q.format(day=day)), ("gateway", _GATEWAY_Q)):
        for row in _list_processes(paths, port):
            if row["proctype"] != proctype:
                continue
            try:
                query(expr, int(row["port"]), timeout=30)
            except Exception as exc:  # noqa: BLE001 - kola raises its own, untyped, errors
                if not refused(exc):
                    name = row["procname"]
                    log.warning(
                        "{} was not told that {} is in the HDB ({}): {} does it",
                        name, day, exc, remedy.command(f"restart {name}", port),
                    )  # fmt: skip


def mark(paths: UqsPaths, day: str) -> None:
    """Keep a day the HDB lacks named until a replay of the whole of it has ended: one killed
    half-way leaves a partition, and a day only the log had would be taken for written."""
    (wdb_dir(paths) / day).mkdir(parents=True, exist_ok=True)


def set_aside(paths: UqsPaths, day: str, hdb_dir: Path) -> None:
    """Clear wdb1's copy of a day the HDB now holds from the log: it keeps every backfill out of
    the day. One with more rows of a table than the HDB is moved beside its directory, not
    deleted: they are in no log.

    @raise UqsError when it is kept, naming where and why"""
    no_longer_new(hdb_dir)
    copy = wdb_dir(paths) / day
    if day not in _dates(wdb_dir(paths)) or copy.is_symlink():
        return
    at = next((r / day for r in roots(hdb_dir) if (r / day).is_dir()), hdb_dir / day)
    try:
        more = _unread(paths, copy, at)
    except UqsError as exc:
        more = [f"({exc})"]
    if not more:
        shutil.rmtree(copy)
        log.info("wdb1's part of {} is no longer needed and is removed: {}", day, copy)
        return
    kept = paths.torqdata / "wdbhdb.kept" / day
    kept.parent.mkdir(parents=True, exist_ok=True)
    n = 1
    while kept.exists():
        n, kept = n + 1, kept.with_name(f"{day}.{n}")
    shutil.move(copy, kept)
    raise UqsError(
        f"{day} is written to the HDB from the plant's log, but wdb1 had saved more rows than "
        f"the log holds of: {', '.join(more)}. Its files are kept in {kept}: they hold rows "
        "that are not in the HDB"
    )
