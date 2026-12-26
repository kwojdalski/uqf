"""How a started `--mode plan` or `--mode validate` process ended (C27).

torq.sh detaches the process, so `uqs job backfill --mode plan` returned torq.sh's status:
whether the process STARTED. A worker's own refusal - a range its width does not divide, a
release it does not know, a fill policy it rejects - is raised inside it, logged, and leaves
the process with exit code 1; nothing else records it, because a read-only mode writes no
status file and no ledger row (and a status file a rehearsal rewrote would be taken for the
real run's by a sensor). So `uqs cron add`, which runs the entry once with `--mode plan` to
refuse what the worker would refuse, saw a plan that "worked" for a backfill that fails every
night.

What the process leaves is its own log: `torq_backfill.q` ends with an `exiting` line carrying
the code, and a failure logs `backfill process failed error=...` before it. This reads those
lines from the log files as they stood before the launch (`marks`), so an earlier run's are
never taken for this one's.
"""

from __future__ import annotations

import re
import time
from collections.abc import Callable
from pathlib import Path

from uqs import remedy
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive
from uqs.stack.logs import parse_log_line

#: How long a rehearsal is waited for: a plan may open a live source to ask what it holds.
WAIT_SECONDS = 120.0

#: How long a process that is not listed is given to appear: torq.sh returns once it has forked.
STARTUP_GRACE = 30.0

_CODE = re.compile(r"\bcode=(\d+)")
_ERROR = re.compile(r"\berror=(.*)$")

#: A log file as it stood at the launch: its identity and length.
Marks = dict[Path, tuple[int, int]]


def _files(paths: UqsPaths, procname: str) -> list[Path]:
    return [paths.torq_log(procname, stream) for stream in ("out", "err")]


def marks(paths: UqsPaths, procname: str) -> Marks:
    """Where each of the process's log files ends now, to read only what the launch adds."""
    found: Marks = {}
    for file in _files(paths, procname):
        try:
            seen = file.stat()
        except OSError:
            continue
        found[file] = (seen.st_ino, seen.st_size)
    return found


def new_lines(paths: UqsPaths, procname: str, before: Marks) -> list[str]:
    """What the process has logged since `before`."""
    lines: list[str] = []
    for file in _files(paths, procname):
        try:
            seen = file.stat()
            start = before.get(file, (0, 0))
            # a new log (the alias moved to this run's file) is read whole; a file shorter than the
            # mark is new too, though the filesystem gave it the old file's inode back
            same = seen.st_ino == start[0] and seen.st_size >= start[1]
            offset = start[1] if same else 0
            with file.open("rb") as handle:
                handle.seek(offset)
                text = handle.read().decode("utf-8", "replace")
        except OSError:
            continue
        lines.extend(text.splitlines())
    return lines


def read(lines: list[str]) -> tuple[int, str] | None:
    """The process's exit code and why, from the log lines it wrote since the launch: None
    until it has logged that it is exiting."""
    why = ""
    for line in lines:
        record = parse_log_line(line)
        message = record["message"] if record else line
        if "backfill process failed" in message and (found := _ERROR.search(message)):
            why = found.group(1).strip().strip('"')
        elif record and message.startswith("exiting") and (code := _CODE.search(message)):
            return int(code.group(1)), why
        elif "could not load the uqf tree" in message:
            return 1, message.split("could not load the uqf tree:", 1)[-1].strip()
    return None


def logged(paths: UqsPaths, procname: str, before: Marks) -> tuple[int, str] | None:
    """`read` over what the process has logged since `before`."""
    return read(new_lines(paths, procname, before))


def wait(
    paths: UqsPaths,
    procname: str,
    before: Marks,
    *,
    base_port: int | None = None,
    timeout: float = WAIT_SECONDS,
    poll_seconds: float = 0.5,
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
    is_up: Callable[[], bool] | None = None,
) -> tuple[int, str] | None:
    """The rehearsal's (exit code, error), or None when it never said: it was still going when
    `timeout` ran out, or its process is gone with no `exiting` line in its log."""
    if is_up is None:

        def is_up() -> bool:
            return procname in alive.running(paths, base_port)

    began = clock()
    deadline = began + timeout
    while True:
        if (found := read(new_lines(paths, procname, before))) is not None:
            return found
        if clock() >= deadline:
            return None
        if (
            clock() - began >= STARTUP_GRACE and not is_up()
        ):  # it may have logged and exited since the read above
            return read(new_lines(paths, procname, before))
        sleep(poll_seconds)


def require_ok(
    paths: UqsPaths, procname: str, mode: str, before: Marks, *, base_port: int | None = None
) -> None:
    """Refuse, with the worker's own reason, a rehearsal whose process ended failed - and one
    that never said how it ended, since a check that cannot see the outcome must not pass it."""
    found = wait(paths, procname, before, base_port=base_port)
    if found is None:
        raise UqsError(
            f"--mode {mode} started, but the worker did not report how it ended within "
            f"{WAIT_SECONDS:g}s (still running, or gone without an `exiting` line) - "
            f"{remedy.command(f'logs {procname}')}"
        )
    if found[0] == 0:
        return
    code, why = found
    raise UqsError(
        f"--mode {mode} was refused by the worker (exit {code}): "
        f"{why or 'see its log'} - {remedy.command(f'logs {procname} --level ERROR')}"
    )
