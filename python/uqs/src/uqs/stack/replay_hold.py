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
import time
from collections.abc import Iterator
from pathlib import Path

from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive, hdb_migrate
from uqs.stack.env import with_interpreter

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


def wait_until_gone(paths: UqsPaths, procname: str, base_port: int) -> None:
    """Return once no `procname` runs under `base_port`."""
    while alive.instances(paths, base_port).get(procname):
        time.sleep(POLL_S)
