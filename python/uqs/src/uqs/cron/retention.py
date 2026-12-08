"""How much of a cron entry's log and outcomes a run keeps (UQSREST-17).

`uqs cron run` appends every run's output to `<entry>.log` and one record to
`<entry>.outcomes.jsonl`, and nothing else ever removed either: an entry that
fires every five minutes grew both for as long as it was scheduled.

So a run rotates each file, under the entry's lock, before it appends to it:
once a file holds `UQS_CRON_LOG_MAX_BYTES` (10 MiB unless set) or more, it is
renamed to `<file>.1`, replacing the previous `.1`, and the run starts a new
one. Each file therefore holds at most about twice the limit, and the last
generation is still there to read. The outcomes file is rotated before the run's
record is appended, so the active file always holds the newest outcome and
`runs.last_outcome` never has to look in `.1`.
"""

from __future__ import annotations

import os
from pathlib import Path

from uqs import state
from uqs.paths import UqsError

MAX_BYTES_ENV = "UQS_CRON_LOG_MAX_BYTES"
DEFAULT_MAX_BYTES = 10 * 1024 * 1024


def max_bytes() -> int:
    """The size at which an entry's log or outcomes file is rotated: UQS_CRON_LOG_MAX_BYTES,
    else 10 MiB. Refused, naming the variable, when it is not a whole number of at least 1."""
    raw = os.environ.get(MAX_BYTES_ENV, "").strip()
    if not raw:
        return DEFAULT_MAX_BYTES
    try:
        limit = int(raw)
    except ValueError:
        limit = 0
    if limit < 1:
        raise UqsError(f"{MAX_BYTES_ENV} is {raw!r}: it must be a whole number of bytes, 1 or more")
    return limit


def rotated(path: Path) -> Path:
    """The one earlier generation of `path` that is kept."""
    return path.with_name(path.name + ".1")


def rotate(path: Path) -> bool:
    """Rename `path` to its `.1` generation when it holds max_bytes() or more; whether it did.
    A file that is missing or smaller is left alone."""
    try:
        size = path.stat().st_size
    except FileNotFoundError:
        return False
    if size < max_bytes():
        return False
    return state.rotate(path, rotated(path))
