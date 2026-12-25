"""A q child that works under an attachment's owner record, from its first write to its exit.

The record keeps a second import, backfill or detach out while q writes, so it must exist before q
does anything and last as long as q does. Two rules give that:

  - q starts in a session of its own, so the terminal's Ctrl-C and hangup reach uqs alone, and it
    waits on stdin for GO (`-await_claim`) before it loads or writes anything. uqs sends that once
    the record names q's pid: a uqs interrupted or killed at any instant before closes the pipe,
    and q exits having done nothing.
  - the record is dropped only once q has exited. A Ctrl-C asks q to stop, where it can, and is
    raised when q has gone (as `uqs data replay` does, stack/replay_hold.py). A uqs killed
    outright leaves q running and the record naming it, which reads as live until q ends.
"""

from __future__ import annotations

import contextlib
import subprocess
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import IO

from uqs.attach import backfill_owner, config, journal_owner
from uqs.attach.backfill_run import abandoned_unless_claimed
from uqs.attach.config import AttachmentError
from uqs.logger import get_logger

log = get_logger()

#: The line q waits for (scripts/jobs/attached_receiver.q, attached_ship_cover.q).
GO = b"go\n"


def start(
    argv: list[str],
    *,
    cwd: Path,
    env: Mapping[str, str],
    out: IO[bytes],
    claim: Callable[[int], object],
) -> subprocess.Popen[bytes]:
    """Start q and let it work once `claim(pid)` has recorded it. The caller holds the
    attachment's lock and has refused a second run."""
    proc = subprocess.Popen(
        [*argv, "-await_claim"], cwd=cwd, env=env, stdin=subprocess.PIPE,
        stdout=out, stderr=subprocess.STDOUT, start_new_session=True,
    )  # fmt: skip
    assert proc.stdin is not None
    with abandoned_unless_claimed(proc):
        try:
            claim(proc.pid)
        except BaseException:
            proc.stdin.close()  # no GO: q ends by itself
            raise
    with contextlib.suppress(BrokenPipeError):  # q has exited already: its exit code says why
        try:
            proc.stdin.write(GO)
        finally:
            proc.stdin.close()
    return proc


def finish(
    proc: subprocess.Popen[bytes],
    attachment: str,
    worker: str,
    *,
    attach_root: Path | None = None,
    stop: Path | None = None,
    journal_of: Path | None = None,
) -> int:
    """Wait until q has gone, drop its owner record, and return its exit code. However many times
    it is interrupted meanwhile, the wait goes on - with `stop` touched, the file that asks q to
    stop at its next safe point - and KeyboardInterrupt is raised at the end. `journal_of` is the
    state directory whose batch journal it was recorded on (journal_owner), if on any."""
    presses = said = 0
    while True:
        try:
            if presses > said:  # inside the try: a second Ctrl-C may land here
                said = presses
                if stop is not None:
                    stop.touch()
                log.warning(
                    "{} (pid {}) is still writing for attachment {}{} - waiting for it to exit",
                    worker, proc.pid, attachment,
                    "" if stop is None else ", and stops after the batch in hand",
                )  # fmt: skip
            code = proc.wait()
            break
        except KeyboardInterrupt:
            presses += 1
    if stop is not None:
        stop.unlink(missing_ok=True)
    # another uqs may hold the lock for a moment: a record left naming a gone pid is no owner
    with contextlib.suppress(AttachmentError), config.locked(attachment, attach_root):
        backfill_owner.release(attachment, worker, attach_root, pid=proc.pid)
    if journal_of is not None:
        journal_owner.release(journal_of, proc.pid)
    if presses:
        raise KeyboardInterrupt
    return code
