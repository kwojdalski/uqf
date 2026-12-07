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
import subprocess
import time
from collections.abc import Callable, Iterator
from pathlib import Path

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


@contextlib.contextmanager
def held(paths: UqsPaths, hdb_dir: Path) -> Iterator[None]:
    """Hold `hdb_dir`'s root exclusively, refusing at once when another process holds it."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("a replay holds the HDB root, which needs q; set QCMD")
    try:
        hdb_migrate._write_lock(paths, q, env, "acquire", hdb_dir, wait_s=0, op=OPERATION)
    except UqsError as exc:
        raise UqsError(f"not replaying into {hdb_dir}: {exc}") from exc
    try:
        yield
    finally:
        hdb_migrate._write_lock(paths, q, env, "release", hdb_dir)


def run(
    paths: UqsPaths,
    hdb_dir: Path,
    procname: str,
    base_port: int,
    launch: Callable[[], subprocess.CompletedProcess[str]],
) -> subprocess.CompletedProcess[str]:
    """Launch `procname` under the hold on `hdb_dir`, and keep it until it has gone.

    A `procname` already up is refused (STACKB-15): torq.sh's `start` of a running
    process only echoes "already running" and exits 0, so the replay asked for was
    reported done and never ran (#2862's class). A Ctrl-C while torq.sh is launching
    does not release the hold either (STACKB-4): the process may be up by then, so it
    is waited for like any other, and the interrupt is raised once it has gone."""
    with held(paths, hdb_dir):
        if procname in alive.running(paths, base_port):
            raise UqsError(
                f"{procname} is already running under base port {base_port}, so this replay "
                f"would not start: an earlier replay is still writing. Wait for it to exit, or "
                f"stop it ({remedy.command(f'stop {procname}', base_port)}), then run this again"
            )
        try:
            done = launch()
        except KeyboardInterrupt:
            wait_until_gone(paths, procname, base_port)
            raise
        if done.returncode == 0:
            wait_until_gone(paths, procname, base_port)
    return done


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
