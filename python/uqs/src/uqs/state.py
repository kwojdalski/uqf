"""Durable shared state files: the one way uqs locks, reads, changes and
writes a file that another uqs - another terminal, the frontend, a cron run,
another worktree - may change at the same time (#3306).

Every state file used to reinvent this, and the same mistakes came back one
file at a time: a lock beside a symlink rather than the file it names (two
worktrees took two locks), a read outside the lock (a second writer wrote back
what it read before the first one's change), a write that was not one rename
(a reader saw half a file). The semantics, once:

The real file. Every function here follows a symlink to the file it names
first (`real`). A worktree whose file is a link to a shared one locks, reads
and replaces the shared file, and the link stays a link.

The lock. `locked(path)` holds an exclusive ``flock`` on `lock_beside(path)`,
``<real file>.lock`` in the real file's directory, made if missing and never
removed (removing it would let a waiter and a newcomer lock two inodes). A
caller whose lock must live elsewhere - a site's directory that is not ours to
drop files in - names it with `lock=`. It waits `wait` seconds for another
holder (None: as long as it takes, 0: not at all) and then refuses with
`busy`, by default a message naming the file and its lock. Re-entrant within a
thread only when asked (`reentrant`): a read-modify-write nested in another
of the same file would write back a stale read, so by default a second take
waits like anyone else's. Released by the kernel when the holder dies, so a
crash never leaves it stuck. Advisory: it serializes the writers that take
it, and nothing else.

The write. `write_atomic(path, data)` writes a temporary file of this
process's own in the real file's directory, flushes and fsyncs it, gives it
the old file's mode (a new file: `mode`, or what the umask gives), with
`keep_owner` the old file's owner where this user may set it, and renames it
over the real file with one ``os.replace``. A reader sees the old file or the
new one, never a prefix. A failure or an interrupt anywhere before the rename
removes the temporary file and leaves the old file as it was. `fsync_dir`
also fsyncs the directory, so the rename itself survives a power loss.

The change. `locked_update(path, fn)` is the read-modify-write: under the
lock it reads the file (None when there is none), calls `fn` with that, and
writes what `fn` returns - nothing when it returns None or the same text.
`read_locked` reads under the lock, for a decision that must not interleave
with a change. A plain read needs no lock: every write is one rename.

Standard library only, and no import from the rest of uqs but its error type,
so any module may use it. `tests/test_state_gate.py` refuses a lock or a
rename written anywhere else.
"""

from __future__ import annotations

import fcntl
import os
import secrets
import threading
import time
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import Any

from uqs.paths import UqsError

#: Seconds a change waits for another holder of the file's lock by default.
LOCK_WAIT = 10.0

#: What the lock file's name adds to the real file's.
LOCK_SUFFIX = ".lock"

_held = threading.local()


class StateBusy(UqsError):
    """Another uqs holds a state file's lock past the wait."""


def real(path: Path | str) -> Path:
    """The file `path` names, every symlink followed: the one a write replaces."""
    return Path(os.path.realpath(path))


def lock_beside(path: Path | str) -> Path:
    """The lock file for a change of `path`: beside the real file, so every link
    to one shared file takes one lock, not one each beside its own link (#3251).
    Its directory is made if missing."""
    target = real(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    return target.with_name(target.name + LOCK_SUFFIX)


@contextmanager
def locked(
    path: Path | str,
    wait: float | None = LOCK_WAIT,
    *,
    lock: Path | None = None,
    busy: str | None = None,
    refuse: Callable[[str], BaseException] = StateBusy,
    on_wait: Callable[[], None] | None = None,
    reentrant: bool = False,
) -> Iterator[Path]:
    """Hold the lock on the state file `path`, yielding the real file.

    `wait` is seconds to wait for another holder, None for as long as it takes,
    0 to refuse at once. Past it, raises `refuse(busy)` - by default StateBusy
    naming the file and its lock. `lock` replaces the lock beside the real file.
    `on_wait` is called once when another holder makes this one wait, so a
    command that queues can say why it is not moving. `reentrant` lets a
    thread that holds it take it again at once; otherwise a second take waits
    for the first like any other holder's.
    """
    target = real(path)
    lock = lock_beside(target) if lock is None else lock
    key = str(lock)
    held: set[str] = getattr(_held, "locks", set())
    if reentrant and key in held:
        yield target
        return
    lock.parent.mkdir(parents=True, exist_ok=True)
    message = busy or (
        f"{path} is being changed by another uqs (it holds {lock}) - wait for it, then try again"
    )
    with lock.open("a") as handle:
        if not _taken(handle):
            _wait(handle, wait, message, refuse, on_wait)
        held.add(key)
        _held.locks = held
        try:
            yield target
        finally:
            held.discard(key)
            fcntl.flock(handle, fcntl.LOCK_UN)


def _taken(handle) -> bool:
    """Whether the lock on `handle` was free and is now held."""
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    return True


def _wait(handle, wait: float | None, message: str, refuse, on_wait) -> None:
    """Take the lock on `handle`, another holder having it now: as long as it
    takes (`wait` None), or until `wait` seconds pass, then refuse."""
    if on_wait is not None:
        on_wait()
    if wait is None:
        fcntl.flock(handle, fcntl.LOCK_EX)
        return
    deadline = time.monotonic() + wait
    while not _taken(handle):
        if time.monotonic() >= deadline:
            raise refuse(message) from None
        time.sleep(0.05)


def hold_open(marker: Path) -> int:
    """A shared ``flock`` on `marker`, made if missing, held by the fd returned
    until it is closed (or the holder dies): says "in use" to `is_held` for as
    long as a long-lived process keeps a file open, any number of holders at once."""
    marker.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(marker, os.O_RDWR | os.O_CREAT, 0o644)
    fcntl.flock(fd, fcntl.LOCK_SH)
    return fd


def is_held(marker: Path) -> bool:
    """Whether any process holds `marker` through `hold_open`."""
    try:
        fd = os.open(marker, os.O_RDWR)
    except OSError:
        return False
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return True
    finally:
        os.close(fd)
    return False


def write_atomic(
    path: Path | str,
    data: str | bytes,
    *,
    mode: int | None = None,
    keep_owner: bool = False,
    fsync_dir: bool = False,
) -> Path:
    """Replace the file `path` names with `data` in one rename; the real file.

    Text is written as given (no newline translation, UTF-8), bytes as they are.
    The old file's mode is kept; a new file gets `mode`, or what the umask
    gives a new file. `keep_owner` keeps the old file's owner where this user
    may set it (another account's file this user may write becomes ours, as
    cp would make it). A failure leaves the old file and no temporary file.
    """
    target = real(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    owner = None
    try:
        st = target.stat()
        mode, owner = st.st_mode & 0o777, (st.st_uid, st.st_gid)
    except FileNotFoundError:
        pass
    # A new file with no `mode` is created 0o666 and the kernel applies the umask:
    # reading it with os.umask(0) set it process-wide for a moment, so a file
    # another thread made then was world-writable (#3404).
    tmp = str(target.parent / f".{target.name}.{secrets.token_hex(8)}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o666 if mode is None else 0o600)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data.encode("utf-8") if isinstance(data, str) else data)
            handle.flush()
            os.fsync(handle.fileno())
        if mode is not None:
            os.chmod(tmp, mode)
        if keep_owner and owner is not None:
            try:
                os.chown(tmp, *owner)
            except PermissionError:
                pass
        os.replace(tmp, target)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise
    if fsync_dir:
        _fsync_dir(target.parent)
    return target


def _fsync_dir(directory: Path) -> None:
    """Make a rename in `directory` durable: fsync the directory itself."""
    fd = os.open(directory, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def read(path: Path | str, *, binary: bool = False) -> str | bytes | None:
    """The real file's text (bytes with `binary`), None when there is none."""
    try:
        target = real(path)
        return target.read_bytes() if binary else target.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None


def read_locked(
    path: Path | str, wait: float | None = LOCK_WAIT, *, binary: bool = False, **lock_args
) -> str | bytes | None:
    """`read`, holding the file's lock: no change interleaves with it."""
    with locked(path, wait, **lock_args):
        return read(path, binary=binary)


def locked_update(
    path: Path | str,
    fn: Callable[[Any], Any],
    wait: float | None = LOCK_WAIT,
    *,
    binary: bool = False,
    mode: int | None = None,
    keep_owner: bool = False,
    fsync_dir: bool = False,
    **lock_args,
):
    """Read, change and write the file `path` under its lock: `fn` gets what is
    there now (None for no file) and returns the new content, or None to write
    nothing - text, or bytes with `binary`. Returns the content on disk
    afterwards. `lock_args` go to `locked`."""
    with locked(path, wait, **lock_args):
        old = read(path, binary=binary)
        new = fn(old)
        if new is None or new == old:
            return old
        write_atomic(path, new, mode=mode, keep_owner=keep_owner, fsync_dir=fsync_dir)
        return new
