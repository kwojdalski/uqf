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
import subprocess
import time
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any

from uqs import remedy
from uqs.interpreter import q_interpreter
from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive, hdb_migrate
from uqs.stack.env import with_interpreter

log = get_logger()

#: What the hold records as its operation, for a writer that waits behind it.
OPERATION = "uqs data replay"
#: Seconds between looks at whether tpreplay1 is still running.
POLL_S = 1.0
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


def run(
    paths: UqsPaths,
    hdb_dir: Path,
    procname: str,
    base_port: int,
    launch: Callable[[], subprocess.CompletedProcess[str]],
    reload: Callable[[], list[dict[str, Any]]] | None = None,
) -> subprocess.CompletedProcess[str]:
    """Launch `procname` under the hold on `hdb_dir`, and keep it until it has gone.

    A `procname` already up is refused (STACKB-15): torq.sh's `start` of a running
    process only echoes "already running" and exits 0, so the replay asked for was
    reported done and never ran (#2862's class). A Ctrl-C while torq.sh is launching
    does not release the hold either (STACKB-4): the process may be up by then, so it
    is waited for like any other, and the interrupt is raised once it has gone.

    torq.sh's exit says only that it launched `procname`: a replay that died while
    loading (a bad schema file, an unreadable log, a q error) reported success. So
    once it has gone, its out_ log must say FINISHED, or this refuses (STACKB3-9).

    `reload` asks the stack's own HDB readers to reload, and runs while the hold is
    still taken: the replay rewrites partitions under a reader that has them mapped,
    and one left alone answers `count i` from its old map and `select` from the new
    files (#3508). A reader that did not reload is reported, not hidden."""
    mark = log_mark(paths, procname)
    with held(paths, hdb_dir) as holder:
        if procname in alive.running(paths, base_port):
            raise UqsError(
                f"{procname} is already running under base port {base_port}, so this replay "
                f"would not start: an earlier replay is still writing. Wait for it to exit, or "
                f"stop it ({remedy.command(f'stop {procname}', base_port)}), then run this again"
            )
        try:
            done = launch()
        except KeyboardInterrupt:
            hand_over(paths, hdb_dir, procname, base_port, holder)
            wait_until_gone(paths, procname, base_port)
            raise
        if done.returncode == 0:
            hand_over(paths, hdb_dir, procname, base_port, holder)
            wait_until_gone(paths, procname, base_port)
            confirm_finished(paths, procname, mark, hdb_dir)
            if reload is not None:
                report_readers(reload(), base_port)
    return done


def hand_over(
    paths: UqsPaths, hdb_dir: Path, procname: str, base_port: int, holder: list[int]
) -> None:
    """Record the hold as `procname`'s, now it is running: it writes, and outlives a uqs that
    is killed (torq.sh detached it), whose hold would read as a dead holder's - broken, and
    the root taken beside a replay still writing. The hold then ends with the replay: a
    process gone is a dead holder, and this uqs gives it back as it goes. A replay already
    gone is left as it is: there is nothing to hand to."""
    pids = alive.instances(paths, base_port).get(procname)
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


def wait_until_gone(paths: UqsPaths, procname: str, base_port: int) -> None:
    """Return once no `procname` runs under `base_port`.

    A Ctrl-C does not end the wait while `procname` still runs (#3172): the
    hold would be released under a replay still writing the HDB, and the next
    writer would take the root beside it. It is reported - with how to end
    the replay itself - and the wait goes on; once the process has gone, the
    interrupt is raised so the command still ends as interrupted. One that
    lands while the processes are being listed counts the same as one in the
    sleep (STACKB-4)."""
    interrupted = False
    while True:
        try:
            if not alive.instances(paths, base_port).get(procname):
                break
            time.sleep(POLL_S)
        except KeyboardInterrupt:
            interrupted = True
            log.warning(
                "{} is still writing the HDB, so its root stays held until it exits - "
                "{} ends the replay",
                procname,
                remedy.command(f"stop {procname}", base_port),
            )
    if interrupted:
        raise KeyboardInterrupt
