"""Follow a log file by NAME, re-resolving it on every poll: one multitail pane.

`uqs logs --multitail` runs one of these per pane (multitail's `-l`) instead
of handing multitail the file (`-f`). With `-f`, multitail follows through the
system `tail`, and what that does when the name starts pointing at a different
file depends on which `tail` it is. TorQ's `out_<procname>.log` is a symlink
it re-points with `ln -sf` on every start and at the daily roll, so a pane that
kept reading the file the link USED to name went quiet after the first
restart, while the process logged on into the new one.

This checks what the name points at whenever it runs out of lines, and
switches when that changes - after reading what the old file still held.
Standard library only: a pane per log file means dozens of these start at once.
"""

from __future__ import annotations

import os
import sys
import time
from collections.abc import Callable
from pathlib import Path
from typing import BinaryIO, TextIO


def _identity(st: os.stat_result) -> tuple[int, int]:
    return (st.st_dev, st.st_ino)


def follow(
    path: Path,
    lines: int,
    out: TextIO,
    *,
    stop: Callable[[], bool] = lambda: False,
    poll: float = 0.25,
    ready: Callable[[], None] = lambda: None,
) -> None:
    """Write `path`'s last `lines` lines to `out`, then every line appended,
    until `stop()` is true - and then whatever the file still holds, so a
    caller that stops when the writer has exited (`uqs job backfill
    --follow`, #2677) is shown its last lines, even when it had exited
    before the first poll.

    A file `path` comes to name later is read from its first line: it is a
    new run's log, and all of it is new. A file that does not exist yet is
    waited for. Only whole lines are written, so a line the process is still
    writing never arrives in two halves. `ready` is called once the file is
    open and placed, so a caller can read its history after that point and
    lose no line written in between (#3398).
    """
    handle: BinaryIO | None = None
    identity: tuple[int, int] | None = None
    first = True
    pending = b""
    while not stop():
        if handle is None:
            try:
                handle = path.open("rb")
            except FileNotFoundError:
                time.sleep(poll)
                continue
            identity = _identity(os.fstat(handle.fileno()))
            if first:
                _seek_last_lines(handle, lines)
                first = False
                ready()
        chunk = handle.readline()
        if chunk:
            pending += chunk
            if pending.endswith(b"\n"):
                out.write(_text(pending))
                out.flush()
                pending = b""
            continue
        try:
            current = os.stat(path)
        except FileNotFoundError:
            time.sleep(poll)
            continue
        if _identity(current) != identity:
            # Re-pointed. What the old file got before the switch is still
            # owed - then the new one, from its start.
            _write_rest(out, pending + handle.read())
            pending = b""
            handle.close()
            handle = None
            continue
        if current.st_size < handle.tell():
            # Truncated in place: the half line the old content ended on is
            # its own, never the start of the new content's first.
            if pending:
                _write_rest(out, pending)
                pending = b""
            handle.seek(0)
        time.sleep(poll)
    _drain(path, handle, pending, lines if first else None, out)


def _text(data: bytes) -> str:
    """Bytes of whole lines as text. Decoded only here, once a line is complete: a text-mode
    file decoded a character the writer had flushed half of as U+FFFD (#3404)."""
    return data.decode(errors="replace")


def _write_rest(out: TextIO, rest: bytes) -> None:
    """What a file still held, ended with a newline if its last line had none."""
    if rest:
        out.write(_text(rest if rest.endswith(b"\n") else rest + b"\n"))
        out.flush()


def split_lines(text: str) -> list[str]:
    r"""`text`'s lines, split on "\n" only: `str.splitlines` also breaks at \r, \f, \x1c,
    U+2028, NEL... inside a line, which a log or q's output may hold (#3404)."""
    lines = text.split("\n")
    if lines[-1] == "":  # the newline that ends the last line starts no line
        lines.pop()
    return lines


def _seek_last_lines(handle: BinaryIO, lines: int, block: int = 1 << 16) -> None:
    """Put `handle` at the start of its last `lines` whole lines, for the
    caller to read on from as it reads every append: the half line after them
    is then held back as any other (STACK2-1, #3175). Found back from the end
    a block at a time and never held whole, so a follower started on a log
    that has grown for weeks neither reads all of it to reach its end nor
    keeps it in memory when told to start from the first line (#3390)."""
    fd = handle.fileno()
    start = os.fstat(fd).st_size
    target = 0
    # A line is at least its newline, so more lines than bytes is all of it.
    if lines < start:
        # The (lines+1)th newline from the end: the last `lines` start after it.
        owed = lines + 1
        while start > 0:
            step = min(block, start)
            start -= step
            data = os.pread(fd, step, start)
            found = data.count(b"\n")
            if found >= owed:
                at = len(data)
                for _ in range(owed):
                    at = data.rindex(b"\n", 0, at)
                target = start + at + 1
                break
            owed -= found
    handle.seek(target)


def tail_lines(path: Path, count: int, block: int = 1 << 16) -> list[str]:
    """`path`'s last `count` lines, read back from its end a block at a time:
    a log that has grown for weeks is never read whole to show its last few
    (STACK-20, #3175). The one tail logs.py, attached_logs.py and
    start_check.py read through."""
    if count <= 0:
        return []
    with path.open("rb") as handle:
        start = handle.seek(0, os.SEEK_END)
        data = b""
        # count+1 newlines: the bytes before the first may be part of a line
        while start > 0 and data.count(b"\n") <= count:
            step = min(block, start)
            start -= step
            handle.seek(start)
            data = handle.read(step) + data
    return split_lines(_text(data))[-count:]


def _drain(
    path: Path, handle: BinaryIO | None, pending: bytes, lines: int | None, out: TextIO
) -> None:
    """What is left once `stop()` is true: the rest of the open file, or - when
    none was opened yet - the file's last `lines` lines (None: all of it was
    owed already)."""
    if handle is None:
        try:
            handle = path.open("rb")
        except FileNotFoundError:
            return
        if lines is not None:
            _seek_last_lines(handle, lines)
    _write_rest(out, pending + handle.read())
    handle.close()


#: What `--ready` writes to stderr once the file is open and placed.
READY = "ready"


def _say_ready() -> None:
    sys.stderr.write(READY + "\n")
    sys.stderr.flush()


def main(argv: list[str]) -> int:
    """`python -m uqs.stack.follow LINES PATH [--ready]` - what each multitail pane
    runs. With `--ready`, a line on stderr says the file is open and placed:
    `uqs logs -f` reads its history only after that (#3398)."""
    lines, path = int(argv[0]), Path(argv[1])
    try:
        follow(path, lines, sys.stdout, ready=_say_ready if "--ready" in argv[2:] else lambda: None)
    except KeyboardInterrupt, BrokenPipeError:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
