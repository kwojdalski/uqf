"""What reads this command's output may go before the command is done: `uqs restart rdb1 |
head -1`, a pager quit, `grep -m1`.

A command that only prints ends there, as `tail -f` does (`check`). One that changes
something must not: its next line raised BrokenPipeError between a restart's stop and its
start. So `outlived` drops what it can no longer say, and `run` gives torq.sh a pipe that is
read to its end.

Not SIGPIPE ignored for torq.sh, which would need no pipe: macOS's bash 3.2, its shebang's,
keeps the text of a failed echo and puts it into the next `$(...)`. A start of six started
one, and a stop took itself for forced.
"""

from __future__ import annotations

import contextlib
import errno
import os
import select
import stat
import subprocess
import sys
from collections.abc import Iterator
from typing import Any

#: Passes its input on, then reads what is left to nowhere once nobody takes it. Of its own
#: session, so nothing that ends uqs ends it: torq.sh goes on, as it does without a pipe.
_RELAY = ["/bin/sh", "-c", "cat; exec cat >/dev/null"]

#: How long `run` waits for the last of the output, so that it comes before uqs's next line.
#: Past it the relay goes on alone: a slow pager, or something left running that holds it.
RELAY_SECONDS = 2.0


class ReaderGone(BrokenPipeError):
    """Nobody reads stdout any more. An EPIPE, so Click ends the command quietly, exit 1."""


class Noted:
    """A stream whose writes nobody reads are dropped and noted, not raised."""

    def __init__(self, stream: Any) -> None:
        self._stream = stream
        self._gone = False

    def __getattr__(self, name: str) -> Any:
        return getattr(self._stream, name)

    def write(self, text: str) -> int:
        try:
            return self._stream.write(text)
        except BrokenPipeError:
            self._lost()
            return len(text)

    def flush(self) -> None:
        try:
            self._stream.flush()
        except BrokenPipeError:
            self._lost()

    def _lost(self) -> None:
        self._gone = True
        with contextlib.suppress(OSError, ValueError):  # a stand-in has no descriptor
            null = os.open(os.devnull, os.O_WRONLY)
            os.dup2(null, self._stream.fileno())  # what is still buffered, and what starts next
            os.close(null)

    def gone(self) -> bool:
        """Whether a write failed, or would: a pipe says so without one."""
        if not self._gone and _pipe(self._stream) is not None:
            poll = select.poll()
            poll.register(
                self._stream.fileno(), select.POLLOUT
            )  # with no event asked, macOS says none
            self._gone = any(on & (select.POLLHUP | select.POLLERR) for _, on in poll.poll(0))
        return self._gone


#: The stdout `check` asks about.
_out: Noted | None = None


def noted_stdout() -> Noted:
    """sys.stdout for a loguru sink, which prints a traceback for each write that raises."""
    global _out
    _out = sys.stdout if isinstance(sys.stdout, Noted) else Noted(sys.stdout)
    return _out


def check() -> None:
    """Raise ReaderGone once the reader of `noted_stdout` has gone."""
    if _out is not None and _out.gone():
        raise ReaderGone(errno.EPIPE, os.strerror(errno.EPIPE))


def _pipe(stream: Any) -> tuple[int, int] | None:
    """What tells the pipe or socket under `stream` from another; None when it is neither."""
    try:
        st = os.fstat(stream.fileno())
    except AttributeError, OSError, ValueError:  # none, closed, or a stand-in
        return None
    piped = stat.S_ISFIFO(st.st_mode) or stat.S_ISSOCK(st.st_mode)
    return (st.st_dev, st.st_ino) if piped else None


@contextlib.contextmanager
def outlived() -> Iterator[None]:
    """Run the block to its end whether or not its output is read."""
    before = sys.stdout, sys.stderr
    sys.stdout, sys.stderr = (Noted(s) if _pipe(s) is not None else s for s in before)
    try:
        yield
    finally:
        for stream in (sys.stdout, sys.stderr):
            if isinstance(stream, Noted):
                stream.flush()
        sys.stdout, sys.stderr = before


def run(cmd: list[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
    """subprocess.run for a script that must run to its end, its output read or not. stdout
    and stderr on one pipe (`2>&1`) share one here too, so their lines keep their order."""
    sinks: dict[tuple[int, int], int] = {}
    relays = []
    try:
        for name in () if kwargs.get("capture_output") else ("stdout", "stderr"):
            stream = getattr(sys, name)
            if (pipe := _pipe(stream)) is None:
                continue
            if pipe not in sinks:
                source, sinks[pipe] = os.pipe()
                relays.append(
                    subprocess.Popen(
                        _RELAY,
                        stdin=source,
                        stdout=stream.fileno(),
                        stderr=subprocess.DEVNULL,
                        start_new_session=True,
                        restore_signals=False,  # a cat ended by SIGPIPE says so to sh's stderr
                    )
                )
                os.close(source)
            kwargs[name] = sinks[pipe]
        return subprocess.run(cmd, **kwargs)
    finally:
        for sink in sinks.values():
            os.close(sink)
        for relay in relays:
            with contextlib.suppress(subprocess.TimeoutExpired):
                relay.wait(RELAY_SECONDS)
