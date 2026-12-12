"""What `uqs_preset_run` refuses to run for an MCP client: a preset must not widen what the
client may do (#3501). The rules are uqs.mcp's, handed in."""

from __future__ import annotations

import shlex
from collections.abc import Callable, Mapping
from typing import Any

from uqs.mcp_server import cli_command, tool_name


def preset_refusal(
    arguments: dict[str, Any],
    excluded: Mapping[str, str],
    confirms: Callable[[str, Any], bool],
    terminal_flags: Callable[[str, Any], frozenset[str]],
) -> str | None:
    """Why `uqs_preset_run` must not run this call, or None. A preset is a command saved
    under a name, so running it must not widen what a client may do: the command it resolves
    to is held to the rules its own tool is - not a tool at all (excluded), not on another
    machine (`--target`), not one that asks or changes a server unless confirm=true. The tool
    has no confirm, so a preset of such a command is refused: call that command's own tool.
    A flag only a terminal can use (--follow, --subscribe, -i, --every: `terminal_flags`)
    is refused too - the call would hold the client until the timeout and return nothing.
    Failing closed: a preset that does not resolve or parse is refused too (#3501)."""
    from uqs.cli.preset.preset import compose
    from uqs.paths import UqsError

    name = str(arguments.get("preset"))
    try:
        _, args, parsed = compose(name, [str(c) for c in arguments.get("commands") or []])
    except UqsError as exc:
        return str(exc)
    path = " ".join(parsed.path)
    lead = args[: args.index(parsed.path[0])] if parsed.path[0] in args else args
    if any(w in ("--target", "--yes", "-y") or w.startswith("--target=") for w in lead):
        return (
            f"preset {name} runs `uqs {shlex.join(args)}` on a target or answering for itself, "
            "which tools do not offer: run it from a terminal"
        )
    if path in excluded:
        return f"preset {name} runs `uqs {path}`, which is not a tool: {excluded[path]}"
    command = cli_command(path)
    if used := sorted({w.split("=")[0] for w in args} & terminal_flags(path, command)):
        return (
            f"preset {name} runs `uqs {path}` with {', '.join(used)}, which only a terminal "
            f"can use - a tool returns one result and is called again for more: run it from a "
            "terminal"
        )
    if confirms(path, command):
        return (
            f"preset {name} runs `uqs {path}`, which is a preview unless confirm=true, and "
            f"uqs_preset_run has no confirm: call {tool_name(path)} with its arguments instead"
        )
    return None
