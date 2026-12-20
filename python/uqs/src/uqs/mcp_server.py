"""uqs.mcp_server - the uqs-mcp server itself: the FastMCP object, how a tool
runs the CLI command it mirrors (#2988), and the one refusal every failure
becomes. uqs.mcp derives the tools from the CLI's command tree and registers
them here.

A tool is named after the CLI command it mirrors (`config show` ->
uqs_config_show), and runs that command: `python -m uqs config show ... --json`
in a child process. The child keeps whatever the command or its processes
print off the stdio transport, and its stdout is the command's one document.
Every failure - an old spelling, a refused command, whatever a tool raises, an
unknown tool or a bad argument - reaches the client as the CLI's
`{"ok": false, "error"}` (#1882), marked as an error.
"""

from __future__ import annotations

import asyncio
import json
import math
import os
import re
import signal
import subprocess
import sys
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass
from decimal import Decimal
from typing import Any

import anyio
import typer.main
from fastmcp import FastMCP
from fastmcp.exceptions import FastMCPError
from fastmcp.server.middleware import Middleware
from fastmcp.tools import ToolResult

from uqs import cli as uqs_cli
from uqs.cli.common import vocabulary
from uqs.logger import configure_logging, get_logger
from uqs.paths import UqsError

configure_logging(component="uqs_mcp")
log = get_logger()

mcp = FastMCP(
    name="uqs",
    instructions=(
        "Builds, runs, inspects and deploys the uqf kdb+ stack (TorQ, with uqf's "
        "pipelines on it). Each tool is the `uqs` command it is named after - "
        "uqs_job_backfill is `uqs job backfill` - with that command's options "
        "spelled as identifiers, and returns the document its `--json` prints. "
        "The stack: uqs_start / uqs_stop / uqs_status / uqs_logs / uqs_query; "
        "jobs: uqs_job_*; attached TorQ stacks: uqs_job_attachment_*; HDBs: "
        "uqs_data_*; releases and servers: uqs_deploy_* / uqs_target_*. "
        "uqs_start leaves real q processes running until uqs_stop. A tool whose "
        "command asks before it changes something is a preview unless "
        "confirm=true: show the preview to the user before confirming. "
        "`base_port` is the stack's base port, `port` one process's; `runtime` "
        "picks the stack (uqs_runtime_list). Every failure is "
        '{"ok": false, "error": "..."}.'
    ),
)

# ----------------------------------------------------------------- the mirror

#: The CLI's command tree: each tool mirrors one of its commands (#2120).
CLI = typer.main.get_command(uqs_cli.app)


def cli_command(path: str) -> Any:
    """The CLI command at `path` ("config show"); KeyError if the CLI has none."""
    command = CLI
    for word in path.split():
        command = command.commands[word]  # ty: ignore[unresolved-attribute]
    return command


def tool_name(path: str) -> str:
    """The tool mirroring the CLI command at `path`: `config show` -> uqs_config_show."""
    return "uqs_" + vocabulary.identifier(path.replace(" ", "_"))


#: The parameter a tool takes in place of its CLI command's `--yes/-y` (#2257).
#: MCP has no terminal to ask on, so a tool mirroring a command that asks
#: before it changes something is a preview unless given confirm=true: the
#: command's question answered yes, as the frontend's `confirmed: true` is.
CONFIRM = "confirm"

#: tool name -> the CLI command it mirrors
MIRRORS: dict[str, str] = {}
#: tool name -> its parameters
PARAMETERS: dict[str, frozenset[str]] = {}


# --------------------------------------------------------- running a command


#: The variables under which typer colours its output even with NO_COLOR set.
_FORCES_COLOUR = frozenset({"FORCE_COLOR", "PY_COLORS", "GITHUB_ACTIONS"})

#: A terminal escape sequence (colour, bold): never part of what a client reads.
_ESCAPE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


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

#: The bytes a tool's command may print, stdout and stderr each: all of it is held and sent
#: twice, so an unbounded `logs --lines` held the server at several times it. Past it: refused.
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


def _signal_group(child: asyncio.subprocess.Process, sig: int) -> None:
    """`sig` to the child's whole process group (it leads its own session): a helper it
    started, a q or an ssh, holds the output pipe, and left running it kept `wait()` from
    returning and went on acting for no one."""
    try:
        os.killpg(child.pid, sig)
    except ProcessLookupError:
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


async def _bounded(stream: Any) -> bytes:
    """All of `stream`, refused once it passes MAX_OUTPUT (run_child then stops the child)."""
    out = bytearray()
    while chunk := await stream.read(65536):
        out += chunk
        if len(out) > MAX_OUTPUT:
            raise UqsError(f"the command printed more than {MAX_OUTPUT:,} bytes and was stopped")
    return bytes(out)


async def run_child(argv: list[str]) -> Ran:
    """`uqs <argv>` in a child process, as the installed script would run it,
    with no terminal: a command that would ask refuses instead, naming --yes.
    Plain text: typer forces colour under any of _FORCES_COLOUR whatever
    NO_COLOR says, so the child gets none of them (#3063).

    The child is stopped when the call is cancelled - the client gave up, or
    the session closed - and refused once it outruns timeout(): it ran on
    after an abandoned call, acting for no one, and held the session open (#3352)."""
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
    try:
        stdout, stderr, _ = await asyncio.wait_for(
            asyncio.gather(_bounded(child.stdout), _bounded(child.stderr), child.wait()), limit
        )
    except TimeoutError:
        await _stop(child, grace)
        raise UqsError(
            f"`uqs {' '.join(argv)}` did not finish within {limit:g} s and was stopped - "
            f"${TIMEOUT_ENV} sets the limit"
        ) from None
    except BaseException:  # cancelled, or printed past MAX_OUTPUT: no one gets its answer
        await _stop(child, grace)
        raise
    code = child.returncode if child.returncode is not None else -1
    return Ran(code, stdout.decode(errors="replace"), stderr.decode(errors="replace"))


#: How a tool runs its command. Tests run the CLI in process instead, so what
#: they patch is what the command sees (tests/mcp_support.py).
RUN: Callable[[list[str]], Ran | Awaitable[Ran]] = run_child

#: A log line on stderr: `ERROR    | message`.
_LOGGED = re.compile(r"^(?P<level>[A-Z]+)\s*\|\s?(?P<message>.*)$")


def _errors(text: str) -> list[str]:
    """The ERROR messages logged in `text`, each whole: the lines after an
    ERROR line, up to the next `LEVEL |` line, are its message's own (#3352) -
    a foreign-bundle list, a build log's tail."""
    errors: list[list[str]] = []
    current: list[str] | None = None
    for line in text.splitlines():
        if m := _LOGGED.match(line):
            current = [m["message"]] if m["level"] == "ERROR" else None
            if current is not None:
                errors.append(current)
        elif current is not None:
            current.append(line)
    return ["\n".join(message).strip() for message in errors]


def _said(ran: Ran) -> str:
    """Why a run failed, from what it printed: its ERROR messages, else its last lines."""
    stderr, stdout = (_ESCAPE.sub("", text) for text in (ran.stderr, ran.stdout))
    lines = [line for line in f"{stderr}\n{stdout}".splitlines() if line.strip()]
    if errors := _errors(stderr) + _errors(stdout):
        return "\n".join(errors)
    return " ".join(lines[-5:]) or f"exited {ran.exit_code} with no output"


def _document_text(stdout: str) -> str:
    """The document in what a --json command printed: all of it, or from the
    first line that opens an object - a line printed ahead of it is not part
    of it (a command run in process prints its notes where it was told to at
    import, which is stdout)."""
    if stdout.lstrip().startswith("{") or "\n{" not in stdout:
        return stdout
    return stdout[stdout.index("\n{") + 1 :]


#: The exit codes that report how a command ended rather than refuse it (cli.md, "Exit
#: codes"): done in part (3), stopped on request (4), part unknown (5), no work (6). The
#: document's `ok` is false at each, as at any non-zero exit (#3088 item 34); a tool still
#: answers with it, not an error.
OUTCOME_CODES = frozenset({3, 4, 5, 6})


def outcome(ran: Ran, as_json: bool) -> dict[str, Any] | ToolResult:
    """The tool's result from one run of its command.

    With --json, the one document stdout carries: a bare refusal is the one
    refusal; a refusal with details (a
    backfill's `findings`) comes back whole, marked as an error; any other
    document is the answer, with the exit code beside it where it is not 0 -
    no work (6), stopped (4) and readers not reloaded (3) are outcomes, not
    failures. Without --json, a command that exits 0 or 3-6 answers with what
    it printed (the code beside it where not 0), and any other is refused
    with what it said.

    A refusal is returned, not raised: FastMCP logs a raised tool error as an
    ERROR with its traceback, so an ordinary "no process X" read as a crash in
    the client's server log (#3402).
    """
    if not as_json:
        if ran.exit_code not in {0, *OUTCOME_CODES}:
            return refusal(_said(ran))
        document: dict[str, Any] = {"output": ran.stdout.strip()}
        if ran.stderr.strip():
            document["log"] = ran.stderr.strip()
        if ran.exit_code != 0:
            document["exit_code"] = ran.exit_code
        return document
    try:
        document = json.loads(_document_text(ran.stdout))
    except ValueError:
        return refusal(_said(ran))
    if not isinstance(document, dict):
        return refusal(f"the command printed {type(document).__name__}, not one document")
    if document.get("ok") is False and ran.exit_code not in OUTCOME_CODES:
        if set(document) == {"ok", "error"}:
            return refusal(str(document["error"]))
        return ToolResult(structured_content=document, is_error=True)
    if ran.exit_code != 0:
        document.setdefault("exit_code", ran.exit_code)
    return document


# --------------------------------------------- one refusal, and the old names

#: The tools the redesign retired -> what replaced each (#2120): uqs.mcp fills
#: it, once the tools that replace them are registered. Refused, naming it.
RETIRED_TOOLS: dict[str, str] = {}

#: Parameters the tools no longer take -> (what replaced it, why). The CLI's
#: own retired spellings (vocabulary.TERMS) and the ones only uqs-mcp had.
RETIRED_PARAMETERS: dict[str, tuple[str, str]] = {
    vocabulary.identifier(old): (vocabulary.identifier(term.name), "")
    for term in vocabulary.TERMS
    for old in term.retired
} | {
    "port": (
        "base_port",
        ": the stack's base port. `port` is one process's own port, taken only "
        "where the command takes --port (#1729)",
    ),
    "passwd": (
        "password_env",
        ": the NAME of the environment variable holding the password - a "
        "password given to a tool is kept in the client's transcript (#1853)",
    ),
    "resolve": ("unresolved", ": its opposite - unresolved=true shows ${VAR} placeholders"),
    "dry_run": (
        CONFIRM,
        ": a preview is what the tool does unless confirm=true (#2257, #2988)",
    ),
    "apply": (
        CONFIRM,
        ": a preview is what the tool does unless confirm=true, which applies (#2988)",
    ),
}


def retired_call(name: str, arguments: Mapping[str, Any]) -> str | None:
    """Why a call to tool `name` with `arguments` is refused, if it spells
    something the redesign retired: the old tool, or an old parameter whose
    replacement this tool takes. One-way - nothing old still runs."""
    if name in RETIRED_TOOLS:
        return f"{name} is now {RETIRED_TOOLS[name]}"
    params = PARAMETERS.get(name, frozenset())
    for old in arguments:
        if old in params or old not in RETIRED_PARAMETERS:
            continue
        new, why = RETIRED_PARAMETERS[old]
        if new in params:
            return f"{name}: `{old}` is now `{new}`{why}"
    return None


def refusal(message: str) -> ToolResult:
    """The one failure every tool returns: the CLI's `{"ok": false, "error"}` (#1882)."""
    return ToolResult(structured_content={"ok": False, "error": message}, is_error=True)


def _message(exc: BaseException) -> str:
    """What went wrong, without FastMCP's "Error calling tool" wrapping."""
    while isinstance(exc, FastMCPError) and exc.__cause__ is not None:
        exc = exc.__cause__
    return str(exc) or type(exc).__name__


class OneRefusal(Middleware):
    """Every failure as `{"ok": false, "error"}`: an old spelling, refused
    with its replacement; then whatever a tool raises, an unknown tool or a
    bad argument included - none of it reaches the client another way."""

    async def on_call_tool(self, context, call_next):
        message = context.message
        why = retired_call(message.name, message.arguments or {})
        if why is not None:
            return refusal(why)
        try:
            return await call_next(context)
        except Exception as exc:  # noqa: BLE001 - every failure, one shape
            log.debug("uqs-mcp {} failed: {!r}", message.name, exc)
            return refusal(_message(exc))


mcp.add_middleware(OneRefusal())
