"""`--writer [USER@]HOST:/ABS/PATH`: ship the batches instead of streaming them (#3548).

The third `--writer` form (the others are HOST:PORT and ssh://[USER@]HOST:PORT). PATH is the uqf
root on the stack's machine. The form is told by its `:/` - an absolute path - so HOST:PORT stays
unambiguous; a relative path is refused rather than guessed at.
"""

from __future__ import annotations

import re
from typing import NamedTuple

from uqs.paths import UqsError

_SHIP = re.compile(
    r"(?:(?P<user>(?!-)[^@/:\s]+)@)?(?P<host>[A-Za-z0-9_][A-Za-z0-9._-]*):(?P<path>/[^\s'\"\\]*)"
)
# HOST:PORT, with or without a user, is the streamed form
_STREAM = re.compile(r"(?:(?!-)[^@/:\s]+@)?[^@/:\s]+:\d+")


class Ship(NamedTuple):
    ssh: str  # [USER@]HOST, as ssh and rsync name it
    root: str  # the uqf root on that machine, absolute


def is_ship(text: str) -> bool:
    """Is `--writer` this form: one that is not ssh:// and holds `:/`?"""
    return "://" not in text and ":/" in text


def parse(text: str) -> Ship:
    """--writer [USER@]HOST:/ABS/PATH -> where to ship it; refused when it is anything else."""
    found = _SHIP.fullmatch(text.strip())
    if not found:
        raise UqsError(
            f"--writer {text!r}: a shipped writer is [USER@]HOST:/ABS/PATH - the uqf root on "
            "the stack's machine, with a host and an absolute path"
        )
    user = f"{found['user']}@" if found["user"] else ""
    return Ship(f"{user}{found['host']}", found["path"].rstrip("/") or "/")


def refuse_relative(text: str) -> None:
    """A `HOST:something` that is neither a port nor an absolute path is a relative path."""
    if "://" in text or ":" not in text or ":/" in text or _STREAM.fullmatch(text.strip()):
        return
    raise UqsError(
        f"--writer {text!r}: a path after HOST: must be absolute (HOST:/ABS/PATH); "
        "a port is HOST:PORT"
    )
