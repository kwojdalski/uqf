"""The one reader of a process.csv `port` cell.

TorQ evaluates a port two ways, and they agree on exactly this grammar:
torq.sh (`startqcon`) strips the braces and lets bash do arithmetic, and
torq.q (`.rmvr.removeenvvar` then `value`, torq.q's readprocs) replaces each
`{NAME}` with that environment variable and evaluates the text. So a cell is

    <digits>                    a literal port
    {NAME}                      an environment variable
    {NAME}+<digits>             that variable plus an offset
    {NAME}-<digits>             that variable minus an offset

`NAME` is any variable, not only KDBBASEPORT; the caller supplies the
environment. A number never starts with a zero (other than 0 itself): bash
reads `{NAME}+010` as octal 8 and refuses `08080`, q reads both as decimal,
so the two would start the process on different ports. Longer arithmetic
is deliberately NOT accepted: bash reads `a-3+1` left to right and q right
to left, so the two would disagree, and a reader that guessed would probe a port nothing listens on.

A leaf: it imports nothing from `uqs`, because uqf_frontend's fleet-health
poll imports it on every request and must not load the process-launch surface
(python/uqs/tests/test_portexpr.py holds that, as test_timefmt.py does for
timefmt). uqs.stack.procs, uqs.stack.occupancy and uqf_frontend.procfile all
resolve through `resolve`; none keeps a grammar of its own.
"""

from __future__ import annotations

import re
from collections.abc import Mapping

#: A number bash and q read alike: no leading zero, so neither reads it as octal.
_NUMBER = r"(?:0|[1-9][0-9]*)"
_NAME = r"[A-Za-z_][A-Za-z0-9_]*"
_PORT_CELL = re.compile(
    rf"^(?:(?P<literal>{_NUMBER})|\{{(?P<name>{_NAME})\}}(?P<offset>[+-]{_NUMBER})?)$"
)
_INTEGER = re.compile(rf"-?{_NUMBER}")
MAX_PORT = 65535


def is_placeholder(raw: str | None) -> bool:
    """Whether a cell is the grammar's `{NAME}` form, with or without an
    offset, rather than a literal port - what stack/placeholders.py resolves
    and stack/carriable.py lets through as a port, both by this grammar."""
    match = _PORT_CELL.match((raw or "").strip())
    return match is not None and match["name"] is not None


def evaluate(raw: str | None, env: Mapping[str, str]) -> int | None:
    """The number a cell evaluates to under *env*, unbounded: `resolve`
    without the 1..65535 check, for a caller that refuses an out-of-range
    result rather than treating it as unknown (stack/placeholders.py). None
    and never-raises as `resolve`, otherwise."""
    match = _PORT_CELL.match((raw or "").strip())
    if match is None:
        return None
    try:
        if match["literal"] is not None:
            return int(match["literal"])
        value = env.get(match["name"], "").strip()
        if not _INTEGER.fullmatch(value):
            return None
        return int(value) + int(match["offset"] or 0)
    except ValueError:  # Python's decimal integer digit limit
        return None


def in_range(port: int) -> bool:
    """Whether a socket can listen on *port*."""
    return 0 < port <= MAX_PORT


def resolve(raw: str | None, env: Mapping[str, str]) -> int | None:
    """The port a cell names under *env*, or None when it cannot be known.

    None covers an empty cell, text outside the grammar, a variable that is
    absent from *env* or not an integer, and a result outside 1..65535: no
    socket listens on such a number, so naming it would only mislead. Never
    raises: one unreadable row
    must not take down a whole fleet view, and the caller reports the row as
    undetermined rather than as some other port.
    """
    port = evaluate(raw, env)
    return port if port is not None and in_range(port) else None
