"""`uqs data replay --into-tickerplant`: replay a range of an HDB into a tickerplant, at a speed.

scripts/hdb/replay_hdb.q does the work, in a q process of this command: it reads the
HDB's tables a chunk at a time, merges them by event time and publishes them through
`.qtorq.publish`, pacing itself, so no timing goes through Python. This module
refuses the dangerous requests, asks the q for its plan or its run, and reads the
result back; cli/data/replay_hdb.py is the command.

WHERE IT WRITES. Nowhere on this machine, and nothing in the HDB it reads: the only
effect of an apply is rows published into the tickerplant that was named. That is why
the target is the safety (`require_target`, `refuse_own_stack`): a tickerplant that is
not named is not guessed, and the stack whose HDB is read is never one it publishes
into, because the rows would be logged, written down at end of day and become history
indistinguishable from the real thing.
"""

from __future__ import annotations

import ipaddress
import json
import math
import socket
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any

from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive, q_child
from uqs.stack.env import with_interpreter
from uqs.stack.hdb_compress_offline import _q_stamp  # noqa: PLC2701 - the one q timestamp format
from uqs.stack.replay import (  # noqa: PLC2701 - start-line words, as replay reads them
    HDB_PROCTYPE,
    _switch,
)

#: The q the command runs, relative to the scripts directory.
SCRIPT = Path("hdb") / "replay_hdb_main.q"
#: The variable the q reads the login's password from: the command line shows in `ps`.
PASSWORD_VAR = "UQS_REPLAY_PASSWORD"
#: The tables a replay takes when none is named.
DEFAULT_TABLES = ("crypto_book", "crypto_public_trades")
#: Rows a message carries unless told otherwise.
DEFAULT_MAX_ROWS = 1000


@dataclass(frozen=True)
class Request:
    """What to ask the q: the HDB, the tables, the event range, the speed and the target."""

    root: Path
    tables: tuple[str, ...]
    #: the range, [start, end), UTC; the partitions are the days it touches
    start: datetime
    end: datetime
    #: how many times faster than recorded; 0 is as fast as possible
    speed: float
    host: str
    port: int | None
    #: seconds of event time to skip from the start of the range
    offset: float = 0.0
    max_rows: int = DEFAULT_MAX_ROWS
    stop_file: Path | None = None
    stop_at: datetime | None = None
    #: seconds between progress lines; 0 for none
    progress_every: float = 5.0
    user: str = ""
    #: the q login's password: handed to the q through the environment, never argv
    password: str = field(default="", repr=False)

    @property
    def first(self) -> date:
        return self.start.date()

    @property
    def last(self) -> date:
        """The last partition the range touches: `end` is excluded."""
        return (self.end - timedelta(microseconds=1)).date()


def require_target(req: Request) -> int:
    """The tickerplant's port, or a refusal: a replay publishes only where it was told to."""
    if req.port is None:
        raise UqsError(
            "name the tickerplant to publish into: --port PORT (and --host HOST when it is not "
            "on this machine). A replay never falls back to this runtime's own tickerplant"
        )
    return req.port


def validate(req: Request) -> Request:
    """The request, or a refusal that names the option at fault."""
    require_target(req)
    if not req.root.is_dir():
        raise UqsError(f"no HDB directory at {req.root}")
    if (req.root / "par.txt").exists():
        raise UqsError(f"{req.root} is a segmented HDB (par.txt): not replayed yet")
    if req.speed < 0:
        raise UqsError("--speed cannot be negative: 0 is as fast as possible")
    if not math.isfinite(req.speed):  # q reads inf as 0w, which its JSON writes as a bare `inf`
        raise UqsError("--speed must be a finite number: 0 is as fast as possible")
    if req.offset < 0:
        raise UqsError("--start-offset cannot be negative")
    if req.max_rows < 1:
        raise UqsError("--max-message-rows must be at least 1")
    if req.progress_every < 0:
        raise UqsError("--progress-every cannot be negative")
    if not req.tables:
        raise UqsError("name the tables to replay: --table TABLE, repeatable")
    return req


def _local(host: str) -> bool:
    """Whether `host` is this machine: a name torq.sh starts locally, or any
    address it resolves to that is a loopback, the wildcard (`0.0.0.0`, `::`)
    or one of this machine's own interfaces - which a socket can be bound to,
    and another machine's address cannot (#3172). A LAN address or
    `localhost.` used to pass as remote, and skip the own-stack refusal."""
    mine = {name.lower() for name in alive._local_hosts()}  # noqa: SLF001 - this machine's names
    name = host.strip().lower().rstrip(".")
    if not name or name in mine:
        return True
    try:
        infos = socket.getaddrinfo(name, None, proto=socket.IPPROTO_TCP)
    except OSError:
        return False
    for family, _type, _proto, _canon, addr in infos:
        text = str(addr[0])
        ip = ipaddress.ip_address(text.split("%", 1)[0])
        if ip.is_loopback or ip.is_unspecified or text in mine:
            return True
        try:
            with socket.socket(family, socket.SOCK_STREAM) as probe:
                probe.bind((text, 0) if family == socket.AF_INET else (text, 0, 0, 0))
        except OSError:
            continue
        return True
    return False


def stacks_reading(paths: UqsPaths, root: Path) -> set[int]:
    """The base ports of the stacks whose HDB is `root`: this runtime's, when it is its own
    directory, and every running hdb process that has it open (its `-load`)."""
    found: set[int] = set()
    resolved = root.resolve()
    if paths.hdb_dir.resolve() == resolved:
        found.add(paths.runtime_declaration.resolve_base_port(None))
    for _pid, command in alive._command_lines(10):  # noqa: SLF001
        if _switch(command, "proctype") != HDB_PROCTYPE:
            continue
        load, stackid = _switch(command, "load"), _switch(command, "stackid")
        if load and stackid and stackid.isdigit() and Path(load).resolve() == resolved:
            found.add(int(stackid))
    return found


def refuse_own_stack(paths: UqsPaths, req: Request) -> None:
    """Refuse a target that belongs to the stack whose HDB is read.

    On this machine only: the processes of that stack are known by their declared ports and
    by the `-stackid` of whatever listens on the port named. A tickerplant on another host
    cannot be looked at from here, and is the operator's to name correctly - which is why
    the target is named at all."""
    port = require_target(req)
    if not _local(req.host):
        return
    stacks = stacks_reading(paths, req.root)
    for base in sorted(stacks):
        for row in alive._process_rows(paths, base):  # noqa: SLF001
            if str(row.get("port", "")) == str(port):
                raise UqsError(
                    f"--port {port} is {row['procname']}, a process of the stack whose HDB "
                    f"{req.root} is read (base port {base}): replaying into it would write "
                    "this history into itself. Name a scratch runtime's tickerplant"
                )
    commands = dict(alive._command_lines(10))  # noqa: SLF001
    for pid in alive.listeners([port], 10).get(port, []):
        command = commands.get(pid, "")
        stackid = _switch(command, "stackid")
        # started from the process file of the data directory holding `root`, under
        # whatever stack id: a `--base-port` stack whose hdb is down (STACK4-2, #3346)
        procfile = alive._procfile(command)  # noqa: SLF001
        if (procfile is not None and (procfile.parent / "hdb").resolve() == req.root.resolve()) or (
            stackid and stackid.isdigit() and int(stackid) in stacks
        ):
            raise UqsError(
                f"--port {port} is held by process {pid}, of the stack (base port {stackid}) "
                f"whose HDB {req.root} is read: replaying into it would write this history "
                "into itself. Name a scratch runtime's tickerplant"
            )


def _day(day: date | None) -> str:
    return "none" if day is None else f"{day:%Y.%m.%d}"


def _argv(req: Request, mode: str) -> list[str]:
    return [
        mode,
        str(req.root),
        ",".join(req.tables),
        _day(req.first),
        _day(req.last),
        _q_stamp(req.start),
        _q_stamp(req.end),
        repr(float(req.speed)),
        repr(float(req.offset)),
        req.host,
        str(require_target(req)),
        str(req.max_rows),
        "none" if req.stop_file is None else str(req.stop_file),
        "none" if req.stop_at is None else _q_stamp(req.stop_at),
        repr(float(req.progress_every)),
        req.user or "none",
        PASSWORD_VAR,
    ]


def _q(paths: UqsPaths, req: Request) -> tuple[Path, dict[str, str]]:
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError("replaying an HDB needs q, and no interpreter is runnable - set QCMD")
    return q, {**env, PASSWORD_VAR: req.password}


def _refusal(stderr: str, stdout: str) -> str:
    """A refusal as the script said it; of an uncaught q error, its message - the line above
    the backtrace, which names the table or file - and the outermost frame."""
    said = [ln.strip() for ln in (stderr or stdout).splitlines() if ln.strip() not in ("", "^")]
    if error := next((ln for ln in said if ln.startswith("'")), None):
        return error if error == said[-1] else f"{error} - at {said[-1]}"
    return " ".join(said[-3:]).removeprefix("replay_hdb: ") or "the q script failed"


def _run(
    paths: UqsPaths,
    req: Request,
    mode: str,
    tag: str,
    on_progress: Callable[[dict[str, Any]], None] | None,
) -> dict[str, Any]:
    """Run the q for `mode`; `on_progress` sees each PROGRESS line as it arrives."""
    q, env = _q(paths, req)
    cmd = [str(q), str(paths.scripts_dir / SCRIPT), *_argv(req, mode)]
    result: dict[str, Any] | None = None

    def read(line: str) -> None:
        nonlocal result
        if line.startswith("PROGRESS|") and on_progress:
            on_progress(json.loads(line[len("PROGRESS|") :]))
        elif line.startswith(tag + "|"):
            result = json.loads(line[len(tag) + 1 :])

    ended = q_child.run(cmd, cwd=paths.repo_root, env=env, on_line=read, stoppable=mode == "apply")
    if ended.signalled and (mode != "apply" or result is None):
        raise KeyboardInterrupt
    if ended.code != 0 or result is None:
        raise UqsError(_refusal(ended.stderr, ended.stdout))
    return {**result, "signalled": ended.signalled}


def plan(paths: UqsPaths, req: Request) -> dict[str, Any]:
    """What the q finds: the rows in range per partition and table, and what is wrong with the
    target (unreachable, a table it lacks, a column that differs). Reads only; publishes nothing."""
    refuse_own_stack(paths, validate(req))
    return _run(paths, req, "plan", "PLAN", None)


def apply(
    paths: UqsPaths, req: Request, on_progress: Callable[[dict[str, Any]], None] | None = None
) -> dict[str, Any]:
    """Replay, after the same refusals as the plan; the q's RESULT, whose `state` is completed,
    stopped or failed, with `signalled` when a signal to uqs asked for the stop. Raises,
    publishing nothing, when the target is not fit to take the rows."""
    refuse_own_stack(paths, validate(req))
    return _run(paths, req, "apply", "RESULT", on_progress)
