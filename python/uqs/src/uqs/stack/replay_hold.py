"""The HDB root's exclusive hold, kept for the length of a `uqs data replay` run (#3106).

tpreplay1 (TorQ's tickerlogreplay.q) writes partitions into the live HDB - `set`,
`upsert`, `.Q.en` against its sym file - and takes none of uqf's locks. So uqs takes
the root EXCLUSIVELY for it, through scripts/hdb/lock.q as `uqs data migrate` does,
recording this uqs process as the holder: backfills and compressions wait behind the
replay, the end-of-day fence waits for it, and a replay waits for none of them -
it is refused, naming who holds the root.

`torq.sh start` returns as soon as tpreplay1 is launched, so the hold is kept by this
process, waiting until tpreplay1 has gone (`exitwhencomplete`). A hold owned by a
uqs that was killed is a dead holder's, and is broken like any other.
"""

from __future__ import annotations

import contextlib
import os
import signal
import subprocess
import threading
import time
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any

from uqs import remedy
from uqs.interpreter import q_interpreter
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive, hdb_migrate, rehearsal_outcome
from uqs.stack.env import with_interpreter
from uqs.stack.replay_schema import refuse_lost_rows

log = get_logger()

#: What the hold records as its operation, for a writer that waits behind it.
OPERATION = "uqs data replay"
#: Seconds between looks at whether tpreplay1 is still running.
POLL_S = 0.2
#: Seconds an interrupted launch is given for a tpreplay1 torq.sh had just forked to show
#: as itself in `ps`.
LAUNCHED_S = 0.5
#: What TorQ's tickerlogreplay.q logs once every log is replayed and saved:
#: a run that exits without it died before it finished (STACKB3-9, #3346).
FINISHED = "replay complete"


@contextlib.contextmanager
def held(paths: UqsPaths, hdb_dir: Path) -> Iterator[list[int]]:
    """Hold `hdb_dir`'s root exclusively, refusing at once when another process holds it.
    Yields a one-item list: the pid the hold is recorded to, which `run` moves to the replay."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("a replay holds the HDB root, which needs q; set QCMD")
    try:
        hdb_migrate._write_lock(paths, q, env, "acquire", hdb_dir, wait_s=0, op=OPERATION)
    except UqsError as exc:
        raise UqsError(f"not replaying into {hdb_dir}: {exc}") from exc
    holder = [os.getpid()]  # whose the hold is now: handed to the writer once it runs (hand_over)
    try:
        yield holder
    finally:
        hdb_migrate._write_lock(paths, q, env, "release", hdb_dir, holder=holder[0])


#: What asks uqs to stop. `uqs` makes SIGTERM a KeyboardInterrupt (cli/entry.py); a SIGHUP
#: still kills it, and before the hand-over that left a dead holder's hold under the replay.
_STOPS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


class Interrupts:
    """The Ctrl-Cs - and other _STOPS - of one replay. The first ends the launch, which may
    be waiting for another command on the stack; once `launching` is cleared, and after the
    first, one is only noted: raised where it landed, it escaped between two statements and
    the hold was released under a tpreplay1 still writing."""

    def __init__(self) -> None:
        self.pressed = 0
        self.launching = True

    def __call__(self, signum: int, frame: object) -> None:
        self.pressed += 1
        if self.launching and self.pressed == 1:
            raise KeyboardInterrupt


@contextlib.contextmanager
def signals_taken(
    handler: Callable[[int, object], None], signals: tuple[signal.Signals, ...] = _STOPS
) -> Iterator[None]:
    """`handler` in place of whatever took `signals`, for the block."""
    before = {}
    if threading.current_thread() is threading.main_thread():
        before = {s: signal.getsignal(s) for s in signals}
    taken = {s: was for s, was in before.items() if was not in (signal.SIG_IGN, None)}
    try:
        for s in taken:
            signal.signal(s, handler)
        yield
    finally:
        for s, was in taken.items():
            signal.signal(s, was)


@contextlib.contextmanager
def interrupts_held() -> Iterator[Interrupts]:
    """Take _STOPS for the block, and raise one KeyboardInterrupt after it if any came. One
    that is ignored (nohup's SIGHUP) stays so, and off the main thread none is taken."""
    interrupts = Interrupts()
    with signals_taken(interrupts):
        yield interrupts
    if interrupts.pressed:
        raise KeyboardInterrupt


@contextlib.contextmanager
def _then(after: Callable[[], None]) -> Iterator[None]:
    try:
        yield
    finally:
        after()


def run(
    paths: UqsPaths,
    hdb_dir: Path,
    procname: str,
    base_port: int,
    launch: Callable[[], subprocess.CompletedProcess[str]],
    reload: Callable[[], list[dict[str, Any]]] | None = None,
    after: Callable[[], None] = lambda: None,
) -> subprocess.CompletedProcess[str]:
    """Launch `procname` under the hold on `hdb_dir`, and keep it until it has gone.

    A `procname` already up is refused (STACKB-15): torq.sh's `start` of a running
    process only echoes "already running" and exits 0, so the replay asked for was
    reported done and never ran (#2862's class). A Ctrl-C, a SIGTERM or a closed terminal
    from the launch until the replay has gone does not release the hold (STACKB-4): torq.sh
    may have launched it even when the interrupt ended torq.sh itself, so it is looked for
    and waited for like any other, and the interrupt is raised once it has gone. Nor does a
    hand-over that fails: the hold is then still this uqs's, and is kept until then.

    torq.sh's exit says only that it launched `procname`: a replay that died while
    loading (a bad schema file, an unreadable log, a q error) reported success. So
    once it has gone, its out_ log must say FINISHED, or this refuses (STACKB3-9) - as it
    does, after the reload, when TorQ counted rows it could not insert.

    `reload` asks the stack's own HDB readers to reload, and runs while the hold is
    still taken: the replay rewrites partitions under a reader that has them mapped,
    and one left alone answers `count i` from its old map and `select` from the new
    files (#3508). A reader that did not reload is reported, not hidden.

    `after` is called with the hold still taken, however the replay ended or was refused."""
    mark, before = log_mark(paths, procname), rehearsal_outcome.marks(paths, procname)
    with held(paths, hdb_dir) as holder, _then(after):
        if procname in alive.running(paths, base_port):
            raise UqsError(
                f"{procname} is already running under base port {base_port}, so this replay "
                f"would not start: an earlier replay is still writing. Wait for it to exit, or "
                f"stop it ({remedy.command(f'stop {procname}', base_port)}), then run this again"
            )
        done = None
        with interrupts_held() as interrupts:
            try:
                done = launch()
                interrupts.launching = False
            except KeyboardInterrupt:  # raised again once the replay, if there is one, has gone
                time.sleep(LAUNCHED_S)
            if done is None or done.returncode == 0 or interrupts.pressed:
                try:
                    hand_over(paths, hdb_dir, procname, base_port, holder, interrupts)
                finally:
                    try:
                        wait_until_gone(paths, procname, base_port, interrupts)
                    finally:
                        hand_back(paths, hdb_dir, holder)
        if done is None:
            raise KeyboardInterrupt
        if done.returncode == 0:
            confirm_finished(paths, procname, mark, hdb_dir)
            if reload is not None:
                report_readers(reload(), base_port)
            refuse_lost_rows(paths, procname, before, hdb_dir)
    return done


def _pids(paths: UqsPaths, procname: str, base_port: int, interrupts: Interrupts) -> list[int]:
    """`procname`'s pids. A terminal's Ctrl-C also ends the `ps` and `hostname` this runs, and
    the answer - a failure, or no pids - then says nothing of `procname`: look again."""
    while True:
        before = interrupts.pressed
        try:
            found = alive.instances(paths, base_port).get(procname, [])
        except UqsError:
            if interrupts.pressed == before:
                raise
        else:
            if interrupts.pressed == before:
                return found


def hand_over(
    paths: UqsPaths,
    hdb_dir: Path,
    procname: str,
    base_port: int,
    holder: list[int],
    interrupts: Interrupts,
) -> None:
    """Record the hold as `procname`'s, now it is running: it writes, and outlives a uqs that
    is killed (torq.sh detached it), whose hold would read as a dead holder's - broken, and
    the root taken beside a replay still writing. The hold then ends with the replay: a
    process gone is a dead holder, and this uqs gives it back as it goes. A replay already
    gone is left as it is: there is nothing to hand to."""
    pids = _pids(paths, procname, base_port, interrupts)
    if not pids:
        return
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        return
    hdb_migrate._write_lock(
        paths, q, env, "handover", hdb_dir, holder=holder[0], new_holder=pids[-1]
    )
    holder[0] = pids[-1]


def hand_back(paths: UqsPaths, hdb_dir: Path, holder: list[int]) -> None:
    """Take the hold back from the replay that has gone: its owner would be a dead pid, and
    any writer breaks that as stale - while the finish check and the readers' reload still
    need the root. The window between the replay's exit and this is the poll and q's start,
    since lock.q's handover is the only way to move an owner and checks only the record of
    the old one. A hold already broken is said, not hidden: what follows runs without it."""
    me = os.getpid()
    if holder[0] == me:
        return
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        return
    try:
        hdb_migrate._write_lock(paths, q, env, "handover", hdb_dir, holder=holder[0], new_holder=me)
    except UqsError as exc:
        log.warning(
            "the hold on {} was taken from the replay's pid after it exited ({}): the finish "
            "check and the readers' reload run without it",
            hdb_dir,
            exc,
        )
        return
    holder[0] = me


def report_readers(rows: list[dict[str, Any]], base_port: int | None = None) -> None:
    """Say which HDB readers were reloaded after a replay, and warn for each one that
    could not be: it keeps serving what it mapped before the replay wrote."""
    for row in rows:
        if row["outcome"] == "reloaded":
            log.info("{} reloaded: it serves the replayed partitions", row["process"])
        elif row["outcome"] in ("failed", "not asked"):
            log.warning(
                "{} was not reloaded ({}): it may answer from the partitions it mapped "
                "before the replay - {} reloads it",
                row["process"],
                row["detail"],
                remedy.command(f"restart {row['process']}", base_port),
            )


def log_mark(paths: UqsPaths, procname: str) -> tuple[Path | None, int]:
    """The file `procname`'s out_ log alias names now, and its size: where this
    run's own lines start."""
    try:
        current = paths.torq_log(procname, "out").resolve(strict=True)
        return current, current.stat().st_size
    except OSError:
        return None, 0


def confirm_finished(
    paths: UqsPaths, procname: str, mark: tuple[Path | None, int], hdb_dir: Path | None = None
) -> None:
    """Refuse unless `procname`'s out_ log, since `mark`, says FINISHED. TorQ opens
    a new dated log on each start and repoints the alias, so a new file is read
    whole and the same one from where it ended.

    The refusal names the step a run that died after emptying a table needs first
    (M07, #3508): TorQ empties the tables it replays by deleting their directories in
    the partitions it touches, and a later replay of that day dies in `cleanhdb` on the
    missing one - with a message that names no cause - until `data check --apply` has
    written the table back."""
    alias = paths.torq_log(procname, "out")
    before, size = mark
    said = ""
    try:
        current = alias.resolve(strict=True)
        with current.open("rb") as fh:
            fh.seek(size if current == before else 0)
            said = fh.read().decode(errors="replace")
    except OSError:
        pass
    if FINISHED in said:
        return
    tail = [line for line in said.splitlines() if line.strip()][-5:]
    last = ("; last lines: " + " | ".join(tail)) if tail else ""
    check = "data check --apply" + (
        f" --hdb {hdb_dir}" if hdb_dir is not None and hdb_dir != paths.hdb_dir else ""
    )
    raise UqsError(
        f"{procname} exited without finishing the replay: {alias} never said "
        f"{FINISHED!r}{last}. Partitions it touched may be emptied or partly written - "
        f"see `uqs logs {procname}`, fix the cause, write back the tables it removed with "
        f"{remedy.command(check)}, and run the replay again"
    )


def wait_until_gone(paths: UqsPaths, procname: str, base_port: int, interrupts: Interrupts) -> None:
    """Return once no `procname` runs under `base_port`.

    A Ctrl-C does not end the wait while `procname`
    still runs (#3172): the hold would be released under a replay still writing the
    HDB, and the next writer would take the root beside it. It is reported - with how
    to end the replay itself - and the wait goes on."""
    said = 0
    while _pids(paths, procname, base_port, interrupts):
        if interrupts.pressed > said:
            said = interrupts.pressed
            log.warning(
                "{} is still writing the HDB, so its root stays held until it exits - "
                "{} ends the replay",
                procname,
                remedy.command(f"stop {procname}", base_port),
            )
        time.sleep(POLL_S)
