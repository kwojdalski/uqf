"""uqs.mcp_child - how a uqs-mcp tool runs the CLI command it mirrors (#2988): `python -m
uqs ...` in a child process with no terminal, stopped when the call is cancelled, outruns
its limit or prints more than a call returns. uqs.mcp_server's RUN is run_child."""

from __future__ import annotations

import asyncio
import math
import os
import re
import signal
import subprocess
import sys
from dataclasses import dataclass
from decimal import Decimal
from typing import Any

import anyio

from uqs.paths import UqsError
from uqs.ps_env import ps_env

#: The variables under which typer colours its output even with NO_COLOR set.
_FORCES_COLOUR = frozenset({"FORCE_COLOR", "PY_COLORS", "GITHUB_ACTIONS"})


@dataclass(frozen=True)
class Ran:
    """What one run of the CLI left: its exit code and what it printed."""

    exit_code: int
    stdout: str
    stderr: str


#: How long a tool's command may run before it is stopped, in seconds:
#: $UQS_MCP_TIMEOUT_SECONDS when set. The longest a client is held, and how long
#: an abandoned child could keep acting.
TIMEOUT_ENV = "UQS_MCP_TIMEOUT_SECONDS"
DEFAULT_TIMEOUT = 3600.0

#: Seconds a stopped child has to exit on SIGTERM before it is killed, and the
#: longer one a confirmed call gets: SIGTERM runs the command's own rollback
#: (cli/entry.py), which a `deploy push` needs far more than 5 s for (#3612).
GRACE = 5.0
CONFIRMED_GRACE = 120.0

#: The bytes of a tool's command's stdout a call returns: all of it is held and sent twice, so
#: an unbounded `logs --lines` held the server at several times it. Past it: refused. Of
#: stderr, its last MAX_OUTPUT bytes are kept (a long run's log is no reason to stop it).
MAX_OUTPUT = 64 * 1024 * 1024


def timeout() -> float:
    """The seconds a tool's command may run ($UQS_MCP_TIMEOUT_SECONDS, else an hour)."""
    text = os.environ.get(TIMEOUT_ENV, "").strip()
    if not text:
        return DEFAULT_TIMEOUT
    try:
        limit = float(text)
    except ValueError:
        limit = math.nan
    if not limit > 0 or math.isinf(limit):
        raise UqsError(f"${TIMEOUT_ENV}: {text!r} is not a number of seconds above zero")
    return limit


def as_text(value: Any) -> str:
    """A tool argument as the CLI reads it: a float positionally, never in exponent form
    (str(1e-05) is "1e-05", which a DURATION refuses)."""
    return f"{Decimal(repr(value)):f}" if isinstance(value, float) else str(value)


def child_argv(argv: list[str]) -> list[str]:
    """The child's command line for `uqs <argv>`: our own interpreter and module."""
    return [sys.executable, "-m", "uqs", *argv]


#: What torq.sh's own start line gives every process a stack runs (its `findproc` is a
#: `pgrep -f` of exactly this, lib/torq/torq.sh) and what a helper - an ssh, a q probe - does
#: not carry: the identity of a started stack process, which stopping a call must not stop.
_STACK_PROCESS = re.compile(r"-stackid \S+ -proctype \S+ -procname \S+")


def _group(pgid: int) -> list[tuple[int, int, str]] | None:
    """(pid, parent pid, command line) of every process in group `pgid`; None if `ps` fails."""
    try:
        out = subprocess.run(
            ["ps", "-eww", "-o", "pid=,ppid=,pgid=,args="],
            capture_output=True,
            text=True,
            errors="surrogateescape",
            env=ps_env(),
            check=False,
            timeout=10,
        )
    except OSError, subprocess.SubprocessError:
        return None
    if out.returncode != 0:
        return None
    found = []
    for line in out.stdout.splitlines():
        pid, parent, group, args = ([*line.split(None, 3), "", "", ""])[:4]
        if pid.isdigit() and parent.isdigit() and group.isdigit() and int(group) == pgid:
            found.append((int(pid), int(parent), args))
    return found


def _signal_group(child: asyncio.subprocess.Process, sig: int) -> None:
    """`sig` to the child and the helpers in its group (it leads its own session): a helper it
    started, a q or an ssh, holds the output pipe, and left running it kept `wait()` from
    returning and went on acting for no one. NOT to a stack process: torq.sh starts its q
    processes in the child's group (`nohup ... &`), and one the command brought up or is
    running - a backfill it waits for, the stack `uqs start` was half way through, tpreplay1
    holding the HDB - goes on when the wait is abandoned, as it does after a Ctrl-C. They are
    told apart by identity - the `-stackid -proctype -procname` torq.sh's start line gives
    them - and what they run themselves goes with them. Where `ps` cannot say, only the child
    itself is signalled."""
    members = _group(child.pid)
    targets = {child.pid}
    if members is not None:
        spared = {pid for pid, _, args in members if _STACK_PROCESS.search(args)}
        while more := {pid for pid, parent, _ in members if parent in spared} - spared:
            spared |= more
        targets |= {pid for pid, _, _ in members} - spared
    for pid in targets:
        try:
            os.kill(pid, sig)
        except ProcessLookupError, PermissionError:  # gone, or another user's: go on to the rest
            pass


async def _stop(child: asyncio.subprocess.Process, grace: float = GRACE) -> None:
    """Stop `child` and its group: SIGTERM, then SIGKILL after `grace`. Shielded, so it
    runs to the end inside a call that was cancelled."""
    with anyio.CancelScope(shield=True):
        if child.returncode is not None:
            return
        _signal_group(child, signal.SIGTERM)
        try:
            await asyncio.wait_for(child.wait(), grace)
        except TimeoutError:
            _signal_group(child, signal.SIGKILL)
            await child.wait()


async def _read(stream: Any, over: asyncio.Event | None) -> bytes:
    """All of `stream`, read to its end so the child never blocks on a full pipe, of which
    MAX_OUTPUT bytes are kept: stdout's head, setting `over` past it; stderr's (over=None) tail."""
    out = bytearray()
    while chunk := await stream.read(65536):
        if over is None:
            out += chunk
            if len(out) > 2 * MAX_OUTPUT:  # trimmed in steps, not copied per chunk
                del out[:-MAX_OUTPUT]
        elif len(out) + len(chunk) > MAX_OUTPUT:
            over.set()
        else:
            out += chunk
    return bytes(out[-MAX_OUTPUT:])


async def run_child(argv: list[str]) -> Ran:
    """`uqs <argv>` in a child process, as the installed script would run it,
    with no terminal: a command that would ask refuses instead, naming --yes.
    Plain text: typer forces colour under any of _FORCES_COLOUR whatever
    NO_COLOR says, so the child gets none of them (#3063).

    The child is stopped when the call is cancelled - the client gave up, or
    the session closed - and refused once it outruns timeout() or prints more than
    MAX_OUTPUT: it ran on after an abandoned call, acting for no one, and held the session
    open (#3352). Its pipes are read to the end throughout, so a stopped child can exit."""
    limit = timeout()
    inherited = {k: v for k, v in os.environ.items() if k not in _FORCES_COLOUR}
    env = {**inherited, "NO_COLOR": "1", "TERM": "dumb", "COLUMNS": "200"}
    grace = CONFIRMED_GRACE if {"--yes", "--apply"} & set(argv) else GRACE
    child = await asyncio.create_subprocess_exec(
        *child_argv(argv),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
        start_new_session=True,
    )
    over = asyncio.Event()
    output = asyncio.gather(_read(child.stdout, over), _read(child.stderr, None), child.wait())
    capped = asyncio.ensure_future(over.wait())
    try:
        await asyncio.wait({output, capped}, timeout=limit, return_when=asyncio.FIRST_COMPLETED)
    except BaseException:  # cancelled: no one is waiting for its answer
        await _stop(child, grace)
        raise
    finally:
        capped.cancel()
    if over.is_set() or not output.done():
        await _stop(child, grace)
        command = f"`uqs {' '.join(argv)}`"
        if over.is_set():
            raise UqsError(
                f"{command} printed more than {MAX_OUTPUT:,} bytes and was stopped - "
                "ask for less: fewer lines, a shorter window, a narrower query"
            )
        raise UqsError(
            f"{command} did not finish within {limit:g} s and was stopped - "
            f"${TIMEOUT_ENV} sets the limit"
        )
    stdout, stderr, code = output.result()
    return Ran(code, stdout.decode(errors="replace"), stderr.decode(errors="replace"))
