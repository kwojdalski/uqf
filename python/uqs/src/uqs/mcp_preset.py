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
    if _remote(args):
        return (
            f"preset {name} runs `uqs {shlex.join(args)}` on a target or answering for itself, "
            "which tools do not offer: run it from a terminal"
        )
    if path in excluded:
        return f"preset {name} runs `uqs {path}`, which is not a tool: {excluded[path]}"
    if path in CRON and (why := cron_refusal(path, _cron_arguments(parsed.positional))):
        return f"preset {name}: {why}"
    command = cli_command(path)
    # as parsed: a clustered `-fl50` is -f and -l (#3501)
    if used := sorted(parsed.given & terminal_flags(path, command)):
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


def _remote(args: list[str]) -> bool:
    """Whether uqs, given `args`, runs them on a target or answers yes for itself - read as
    the child reads its global options (split_global), not up to the first command word."""
    from uqs.deploy.control import split_global

    target, yes, _ = split_global(args)
    return target is not None or yes


#: The cron tools, whose saved command runs later, unattended, as uqs_preset_run's does now.
CRON = ("cron add", "cron run")


def _cron_arguments(positional: tuple[str, ...]) -> dict[str, Any]:
    """A `cron add NAME -- WORDS` or `cron run NAME` command line as its tool's arguments."""
    return {"entry": positional[0] if positional else "", "commands": list(positional[1:])}


def cron_refusal(path: str, arguments: dict[str, Any]) -> str | None:
    """Why `uqs_cron_add` must not save, or `uqs_cron_run` run, this command, or None: one
    that runs on a target or answers for itself (--target, --yes), itself or through the
    preset it runs - what uqs_preset_run refuses, and tools do not offer. Failing closed: an
    entry that is not there, or a command that does not parse, is refused with why."""
    from uqs.cli.cron.cron import resolved
    from uqs.cron import entries
    from uqs.paths import UqsError

    try:
        if path == "cron add":
            words = [str(c) for c in arguments.get("commands") or []]
            e = entries.Entry(name="tool", cron="* * * * *", run=shlex.join(words))
        else:
            name = str(arguments.get("entry"))
            if (e := entries.load(only=name).get(name)) is None:
                return f"{name} is not an entry (`uqs cron list` names them)"
        runs_as, _ = resolved(e)
    except (UqsError, ValueError) as exc:
        return str(exc)
    if _remote(e.args) or _remote(runs_as.args):
        return (
            f"`{path}` would run `uqs {runs_as.run}` on a target or answering for itself, "
            "which tools do not offer: run it from a terminal"
        )
    return None


def call_refusal(
    path: str,
    arguments: dict[str, Any],
    excluded: Mapping[str, str],
    confirms: Callable[[str, Any], bool],
    terminal_flags: Callable[[str, Any], frozenset[str]],
) -> str | None:
    """Why the tool for `path` must not run this call, or None: a preset or a cron entry,
    each a command saved to run later, is held to what its own tool may do. Looked up with
    the repository's env files as they are now, as the tool's child will look it up."""
    from uqs.stack.envfiles import repo_env_files_applied

    with repo_env_files_applied():
        if path == "preset run":
            return preset_refusal(arguments, excluded, confirms, terminal_flags)
        return cron_refusal(path, arguments) if path in CRON else None
