"""What reads this command's output may go before the command is done: `uqs restart rdb1 |
head -1`, a pager quit, `grep -m1`.

A command that only prints ends there, as `tail -f` does: `check`, after each line, for one
that prints through loguru, which reports a failed write and carries on.

A command that changes something must not. Its next line raised BrokenPipeError between a
restart's stop and its start, and torq.sh, which wrote to the same pipe, was killed by SIGPIPE
with half the stack started. So `outlived` puts a pipe of its own between the command - with
every process it starts - and the reader, and goes on emptying it once the reader has gone.
"""

from __future__ import annotations

import contextlib
import errno
import os
import select
import stat
import sys
import threading
from collections.abc import Callable, Iterator
from typing import Any

#: Set once a write to stdout found nobody reading.
_gone = threading.Event()

#: How long the end of a command waits for its output to end: past it, with nothing being
#: written (a pager reads as slowly as it likes), a process it left running holds the pipe.
DRAIN_SECONDS = 2.0

#: Undoes `outlived` while it is in force, for a command that replaces itself (os.exec).
_restore: list[Callable[[], None]] = []


class ReaderGone(BrokenPipeError):
    """Nobody reads stdout any more. An EPIPE, so Click ends the command quietly, exit 1."""


def check() -> None:
    """Raise ReaderGone once stdout's reader has."""
    if _gone.is_set():
        raise ReaderGone(errno.EPIPE, os.strerror(errno.EPIPE))


class Noted:
    """A stream for a loguru sink: a write nobody reads is noted for `check`, not raised -
    loguru would print a traceback for it, one per line."""

    def __init__(self, stream: Any) -> None:
        self._stream = stream

    def __getattr__(self, name: str) -> Any:
        return getattr(self._stream, name)

    def write(self, text: str) -> None:
        try:
            self._stream.write(text)
        except BrokenPipeError:
            _gone.set()

    def flush(self) -> None:
        try:
            self._stream.flush()
        except BrokenPipeError:
            _gone.set()


def _pipe_id(fd: int) -> object | None:
    """What tells the pipe or socket on `fd` from another, None when it is neither."""
    try:
        st = os.fstat(fd)
    except OSError:
        return None
    if stat.S_ISFIFO(st.st_mode):
        return st.st_dev, st.st_ino
    return ("socket", fd) if stat.S_ISSOCK(st.st_mode) else None


def _ours(stream: Any, fd: int) -> bool:
    """Whether `stream` is the process's own on `fd`, not a test's or a caller's stand-in."""
    try:
        return stream.fileno() == fd
    except AttributeError, OSError, ValueError:
        return False


def _write(fd: int, data: bytes) -> None:
    while data:
        try:
            data = data[os.write(fd, data) :]
        except BlockingIOError:  # the caller handed over a non-blocking pipe
            select.select([], [fd], [])


def _carry(
    source: int, to: int, stdout: bool, gone: threading.Event, busy: threading.Event
) -> None:
    """`source`'s bytes to `to` until the last writer closes it, read on when `to` has gone."""
    while chunk := os.read(source, 1 << 16):
        if gone.is_set():
            continue
        busy.set()
        try:
            _write(to, chunk)
        except OSError:
            gone.set()
            if stdout:
                _gone.set()
        busy.clear()
    os.close(source)


def _flush() -> None:
    for stream in (sys.stdout, sys.stderr):
        with contextlib.suppress(OSError, ValueError):
            stream.flush()


@contextlib.contextmanager
def outlived() -> Iterator[None]:
    """Run the block, and what it starts, to its end whether or not its output is read.

    Only an output that is a pipe or a socket is carried; a terminal and a file are left as
    they are. stdout and stderr on one pipe (`2>&1`) share one here too, so their lines keep
    their order."""
    fds = [fd for fd, stream in ((1, sys.stdout), (2, sys.stderr)) if _ours(stream, fd)]
    pipes: dict[object, list[int]] = {}
    for fd in fds:
        if (pipe := _pipe_id(fd)) is not None:
            pipes.setdefault(pipe, []).append(fd)
    if not pipes or _restore:
        yield
        return
    _flush()
    carried = []
    for on in pipes.values():
        reader = os.dup(on[0])
        source, sink = os.pipe()
        for fd in on:
            os.dup2(sink, fd)
        os.close(sink)
        gone, busy = threading.Event(), threading.Event()
        args = (source, reader, 1 in on, gone, busy)
        thread = threading.Thread(target=_carry, args=args, daemon=True)
        thread.start()
        carried.append((on, reader, gone, busy, thread))

    def restore() -> None:
        _flush()
        for on, reader, gone, busy, thread in carried:
            # the pipe's last writer here goes with these, which is what ends the thread
            null = os.open(os.devnull, os.O_WRONLY)
            for fd in on:
                os.dup2(null, fd)
            os.close(null)
            thread.join(DRAIN_SECONDS)
            while busy.is_set():
                thread.join(DRAIN_SECONDS)
            if not gone.is_set():  # else what is still said goes nowhere, and raises nothing
                for fd in on:
                    os.dup2(reader, fd)
            if not thread.is_alive():
                os.close(reader)

    _restore.append(restore)
    try:
        yield
    finally:
        if _restore:
            _restore.pop()()


def release() -> None:
    """Give the command's output back to its reader, before os.exec replaces the process:
    nothing would be left to carry it."""
    if _restore:
        _restore.pop()()
