"""`uqs clean`: removing the data directory, or the parts of it a pattern
selects - and saying how much that frees before it does.

Apart from paths.py, which says where the data directory is; this decides
what in it goes. Split out when paths.py passed the module budget taking on
TORQHOME, TORQAPPHOME and UQS_DATA_ROOT (#773).
"""

from __future__ import annotations

import re
import shutil
from pathlib import Path

from uqs import remedy, state
from uqs.activity_log import history_file, history_marker
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import (
    alive,
    backfill_status,
    coverage_loss,
    generated,
    hdb_compress_offline,
    left_over,
)
from uqs.stack.replay_refills import WriterOf

log = get_logger()

#: The tickerplant's log directory under the data directory: env.py's KDBTPLOG.
#: Today's may be the only copy of data not yet in the HDB, so a `--match` takes
#: it only by naming it (#2742) - `logs` is a substring of `tplogs`.
TPLOG_DIR = "tplogs"

#: How many running processes a refusal names before it says how many more.
_NAMED = 5


#: One entry `clean` would remove: its path, and the bytes it holds.
CleanTarget = tuple[Path, int]


def _entry_size(entry: Path) -> int:
    """Bytes under `entry`, following no symlinks and raising on nothing.

    A file that vanishes mid-walk (a live stack rotating a log) contributes
    zero rather than failing the whole listing - the size is here to tell an
    operator how much is about to go, not to be an audited total.
    """
    if entry.is_file() or entry.is_symlink():
        try:
            return entry.lstat().st_size
        except OSError:
            return 0
    total = 0
    for child in entry.rglob("*"):
        try:
            if child.is_file() and not child.is_symlink():
                total += child.lstat().st_size
        except OSError:
            continue
    return total


def clean_targets(paths: UqsPaths, match: str | None = None) -> list[CleanTarget]:
    """What `clean` would remove, deepest-matching-first, with sizes.

    Without `match` this is the whole data directory as a single entry, which
    is what `clean` has always removed - refused when the data directory is a
    symlink, whose removal would leave its data in place. With one, the tree is walked top-down
    and each path is tested as a POSIX-style path RELATIVE to the data
    directory (`logs`, `logs/out_rdb1.log`), so the pattern reads the way the
    operator sees the tree rather than against an absolute path whose prefix
    is different on every machine.

    A directory that matches is taken whole and not descended into: matching
    `^logs$` means the operator asked for the logs, not for a list of 937
    files that happens to be the same thing. A directory that does not match
    is descended, so `logs/out_rdb1` can be reached without naming `logs`.

    `re.search`, not `re.fullmatch`: `--match logs` should find the logs.
    Anchor with `^`/`$` to be exact. Except under `tplogs/` (TPLOG_DIR): there
    the match must start at the path's start and cover that whole component,
    so `logs` does not take the tickerplant logs and `^tplogs` or
    `tplogs/tp1` does (#2742).
    """
    root = paths.torqdata
    if not root.exists():
        return []
    if match is None:
        if root.is_symlink():
            # removing it would remove only the link, report the data cleaned, and orphan it
            # where the link pointed (STACKA-18)
            raise UqsError(
                f"{root} is a symlink to {root.resolve()}: clean would remove only the link "
                "and leave the data there. `--match '^[^/]+$'` removes everything under it, "
                "tplogs/ included, and keeps the link; or remove the target yourself"
            )
        return [(root, _entry_size(root))]
    try:
        pattern = re.compile(match)
    except re.error as exc:
        raise UqsError(f"--match is not a valid regular expression: {exc}") from exc
    if not match.strip() or pattern.search(""):
        # the pattern matches the empty path, so it selects every entry (`|` is what "$A|$B" is
        # with both unset): the HDB would go with the rest
        raise UqsError(
            f"--match {match!r} matches the empty path, so it selects every entry, the HDB "
            "included: name what to remove (`--match '^logs$'`), anchor an exclusion so that "
            "it needs a character (`^(?!hdb).` or `.+`), or leave --match out to clean "
            "everything on purpose"
        )

    found: list[CleanTarget] = []

    def selects(relative: str) -> bool:
        hit = pattern.search(relative)
        if hit is None:
            return False
        if relative.split("/", 1)[0] != TPLOG_DIR:
            return True
        return hit.start() == 0 and hit.end() >= len(TPLOG_DIR)

    def walk(directory: Path) -> None:
        for entry in sorted(directory.iterdir()):
            relative = entry.relative_to(root).as_posix()
            if selects(relative):
                found.append((entry, _entry_size(entry)))
            elif entry.is_dir() and not entry.is_symlink():
                walk(entry)

    walk(root)
    return found


def takes_everything(paths: UqsPaths, targets: list[CleanTarget]) -> bool:
    """Whether `targets` leave nothing under the data directory: a pattern such as
    `.*` selects every entry, the HDB among them, and the question must say so."""
    taken = {entry for entry, _size in targets}
    return paths.torqdata in taken or (
        bool(taken) and all(child in taken for child in paths.torqdata.iterdir())
    )


def includes_hdb(paths: UqsPaths, targets: list[CleanTarget]) -> bool:
    """Whether `targets` take the HDB, or part of it: the question says so, whatever the pattern."""
    hdb = paths.hdb_dir
    return hdb.exists() and any(
        e == hdb or e in hdb.parents or hdb in e.parents for e, _size in targets
    )


def refuse_while_running(paths: UqsPaths) -> None:
    """Refuse while any of this stack's processes is up (#2742).

    The ones `uqs stop` would stop (alive.stoppable): started from this
    tree's process file, so another checkout's stack on the same base port
    does not block this one. A running stack is writing the data directory -
    the tickerplant its log, which may be the only copy of today's data not
    yet in the HDB - so removing it under them loses data, and stopping first
    is the way to clean on purpose.

    Under ANY base port, not only the default: a stack started with
    `--base-port` writes this same data directory, so it is asked for by the
    process file its start lines name (alive.from_process_file, #3172).
    """
    ours, _elsewhere = alive.stoppable(paths, timeout=10)
    for name, pids in alive.from_process_file(paths, timeout=10).items():
        ours[name] = sorted({*ours.get(name, []), *pids})
    up = sorted(name for name, pids in ours.items() if pids)
    if not up:
        _refuse_other_writers(paths)
        return
    named = ", ".join(up[:_NAMED]) + (f" and {len(up) - _NAMED} more" if len(up) > _NAMED else "")
    # A bare `uqs stop` stops the default base port's stack only: name the stop
    # for each base port it runs under, or the refusal loops (#3345 ERRMSG3-1).
    try:
        ports = sorted(alive.process_file_stacks(paths, timeout=10))
    except Exception as exc:  # noqa: BLE001 - advisory: the refusal stands without it
        log.debug("could not tell which base ports the stack runs under: {}", exc)
        ports = []
    # the default's own stop is bare, so it is named once however it is reached
    stops = " and ".join(dict.fromkeys(remedy.command("stop", p) for p in ports or [None]))
    raise UqsError(
        f"the stack is running ({named}): clean would remove data its processes are "
        f"writing, the tickerplant log among it. Stop it first ({stops}), then clean"
    )


def _refuse_other_writers(paths: UqsPaths) -> None:
    """Refuse while a writer that is not a TorQ process has live state under the
    data directory (STACKA3-16, RACES3-5, #3346): alive knows none of them.

    An attached backfill keeps its ledger, checkpoint and stop files under
    `status/attached/`; an offline compress, migrate, seed or sample holds the
    HDB's write lock or a claim on it; a frontend holds its activity history
    open, and SQLite would write on into the removed file, losing every row.
    """
    running = [
        f"{row['attachment']}-{row['destination']} ({row['worker']}, {row['detail']})"
        for row in backfill_status.rows(paths)
        if row["state"] == "running"
    ]
    if running:
        raise UqsError(
            f"an attached backfill is running ({', '.join(running)}): clean would remove "
            "its coverage ledger and checkpoint. Let it finish "
            f"({remedy.command('job attachment status')} shows it), then clean"
        )
    if held := hdb_compress_offline.live_holders(paths.hdb_dir):
        raise UqsError(
            f"the HDB is held by a live writer: {'; '.join(held)}. Wait for it to "
            "finish, then clean"
        )
    if state.is_held(history_marker(history_file(paths.torqdata))):
        raise UqsError(
            f"a frontend has {history_file(paths.torqdata)} open: clean would remove "
            "the history it is writing, and every later row would be lost. Stop the "
            "frontend first, then clean"
        )


def _remove_days(hdb: Path) -> None:
    """The days of an HDB that goes whole, before the rest of it: stopped half way, what is left
    can still be read, its sym file among it."""
    if hdb.is_symlink() or not hdb.is_dir():
        return
    for day in sorted(hdb.glob("[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]")):
        if day.is_dir() and not day.is_symlink():
            shutil.rmtree(day)


def clean(
    paths: UqsPaths,
    match: str | None = None,
    dry_run: bool = False,
    *,
    lost: list[coverage_loss.Emptied] | None = None,
    writer_of: WriterOf | None = None,
) -> list[CleanTarget]:
    """Remove the data directory, or the parts of it `match` selects.

    Returns what was removed - or, with `dry_run`, what would have been, having
    removed nothing. The caller reports; this decides and acts, so that the
    listing a dry run shows is produced by the same walk that the real
    removal uses and cannot describe a different set.

    A real removal holds the stack's lifecycle lock, refusing at once if a
    start, stop or restart holds it - the lock file lives beside the data
    directory, so removing the directory does not release it (#2982) - and
    refuses while the stack runs
    (refuse_while_running): a dry run only lists, so it does neither. Rows a backfill
    published go with their claims, wherever the ledger is kept (coverage_loss.of_removed);
    `lost` is what the caller's plan was told of them, asked here when it is None;
    `writer_of` is replay_tables.settle's.
    """
    targets = clean_targets(paths, match)
    if not targets:
        if match is not None:
            log.info("nothing under {} matches {!r}", paths.torqdata, match)
        else:
            log.info("{} does not exist, nothing to clean", paths.torqdata)
        return []
    if dry_run:
        return targets  # the caller lists them: logged too, each was shown twice (#1880)
    with generated.lifecycle_lock(paths, wait=0):
        refuse_while_running(paths)
        entries = [entry for entry, _size in targets]
        took_hdb = includes_hdb(paths, targets)
        if lost is None:
            lost = coverage_loss.of_removed(paths, entries, writer_of=writer_of)
        with coverage_loss.withdrawn(paths, lost, writer_of=writer_of):
            for entry in entries:
                log.info("Removing {}", entry)
                if entry == paths.hdb_dir or entry in paths.hdb_dir.parents:
                    _remove_days(paths.hdb_dir)
                if entry.is_dir() and not entry.is_symlink():
                    shutil.rmtree(entry)
                else:
                    entry.unlink(missing_ok=True)
            if took_hdb:
                left_over.emptied(paths)
    return targets
