"""How the generated configuration is written, and who may write it (#2028).

Every start, stop and restart bootstraps: it rewrites process.csv, setenv.sh
and the rest of the generated files under $TORQDATA, then runs torq.sh. Two
things went wrong with that while anything else was reading:

- each file was truncated and then written, so a reader in between - the
  frontend's Processes view, or the torq.sh of a second lifecycle command,
  which awks process.csv several times per process - saw a prefix of it: a
  short fleet, with nothing to say it was short. torq.sh treats a process
  missing from a torn file as `unavailable processname` and exits 0;
- nothing stopped two lifecycle commands - two browser tabs, or the browser
  and a terminal - from interleaving their bootstraps and torq.sh runs.

So each file is replaced whole (``state.write_atomic``: a temporary file in the same
directory, then one rename), and a lifecycle command holds the stack's lock
(``lifecycle_lock``) from its bootstrap to the end of its torq.sh. The lock is
an ``flock`` on a file beside $TORQDATA, so `uqs` and the frontend serialise
against each other, and the kernel releases it if the holder dies.

Beside it, not in it (#2982): an flock belongs to the file's inode, and `uqs
clean` removes $TORQDATA while holding the lock. With the file inside, the
removal unlinked it, the next start made a new file at the same path and took
a lock on that at once, and two commands held "the" lock together.
"""

from __future__ import annotations

import csv
import io
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path

from uqs import state
from uqs.paths import UqsError, UqsPaths
from uqs.stack.carriable import check_carriable
from uqs.stack.site_fields import process_csv_fields

#: The lock file's suffix: lock_path puts it next to the data directory, as
#: `.<data dir name>.lifecycle.lock`, outside the tree `uqs clean` removes.
LOCK_NAME = ".lifecycle.lock"


class StackBusy(UqsError):
    """Another command holds a lock this one needs: the stack's lifecycle
    lock, or a state.locked of its own."""


def lock_path(paths: UqsPaths) -> Path:
    """The stack's lifecycle lock file: in $TORQDATA's parent, named after it,
    so removing $TORQDATA under the lock leaves the locked inode in place (#2982)."""
    return paths.torqdata.parent / f".{paths.torqdata.name}{LOCK_NAME}"


@contextmanager
def lifecycle_lock(paths: UqsPaths, wait: float | None = None) -> Iterator[None]:
    """Hold the stack's lifecycle lock.

    *wait* is seconds to wait for another holder, None to wait as long as it
    takes (a terminal's `uqs start` queues behind the other one), or 0 to
    refuse at once with StackBusy (the frontend's 409). Re-entrant within a
    thread.
    """
    lock = lock_path(paths)
    busy = (
        f"another start, stop or restart is running on this stack (it holds "
        f"{lock}) - wait for it to finish, then try again"
    )
    with state.locked(lock, wait, lock=lock, busy=busy, refuse=StackBusy, reentrant=True):
        yield


#: The lock every writer of a tree's job files, plant tables and bundle ledger
#: takes turns on, at its root: `uqs job new` (#2919) and every bundle install
#: (#3241), which read those files and write back what they read plus their own.
TREE_LOCK = ".uqs-job.lock"


@contextmanager
def tree_lock(root: Path, on_wait: Callable[[], None] | None = None) -> Iterator[None]:
    """Hold the tree's write lock (TREE_LOCK) at `root`: a second writer waits
    rather than refusing. Re-entrant, so an install holding it may call another
    step that takes it too."""
    lock = root / TREE_LOCK
    busy = f"another `uqs job` is writing this tree (it holds {lock})"
    with state.locked(lock, None, lock=lock, busy=busy, on_wait=on_wait, reentrant=True):
        yield


def write_process_csv(paths: UqsPaths, rows: list[dict[str, str]]) -> None:
    """The process.csv torq.sh starts from: `rows`, as effective_process_rows
    composes them.

    Extend (never edit in place) the vendored process.csv with uqf's own extra
    processes (fxfeed1) and any process_overrides.csv fields set via
    set_process_config()/`config set`/uqs_set_config. Each row TorQ leaves to
    its default interpreter - an empty qcmd, or `q` spelled out, as the starter
    pack and the pipeline rows both do - names the configured one: QCMD, or the
    runtime's own (#764). torq.sh prefers a row's qcmd to $QCMD, so a row saying
    `q` ran PATH's q whatever QCMD named, and a site launcher need not fall back
    to $QCMD at all. An operator's override still wins, even one to bare `q`.
    """
    check_carriable(rows)
    f = io.StringIO()
    # torq.sh's own field lookups are a naive awk -F, parse expecting
    # plain \n line endings, like the vendored csv itself - csv module's
    # default \r\n (the "excel" dialect) corrupts the last column's
    # value (a trailing \r glued onto qcmd breaks the qcmd==qcmd header
    # match, which every single process start looks up), producing a
    # bare `print $` awk syntax error for every process - hard-won via
    # `start all` throwing exactly that for every process at once.
    writer = csv.DictWriter(f, fieldnames=process_csv_fields(), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    # Replaced whole: the Processes view and a second command's torq.sh read
    # it while this rewrites it, and a prefix of it is a short fleet (#2028).
    state.write_atomic(paths.generated_procs, f.getvalue())
