"""`uqs preset`: a uqs command saved under a name, run by it (#3491).

    uqs preset add PRESET [--note TEXT] [--shared] -- COMMAND...
    uqs preset run PRESET [OPTIONS...]    options for this one time, appended
    uqs preset list | show PRESET | remove PRESET [--shared]

The logic is uqs.preset's; what only this layer can do is parse a preset's
command with the real command tree (uqs.cli.cron.cron.parse_run: strictly,
nothing executed) and see which of its options repeat.
"""

from __future__ import annotations

import shlex
from dataclasses import replace
from typing import Annotated, Any

import typer
from rich.console import Console

from uqs.cli.common import safety
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.shared import _die, app, console
from uqs.cli.common.target_confirm import find
from uqs.paths import UqsError, runtime_from_env
from uqs.preset import execute, store

#: The header a run prints: a diagnostic, so it stays off the stdout the command owns.
err_console = Console(stderr=True, soft_wrap=True)

preset_app = typer.Typer(
    no_args_is_help=True,
    add_completion=False,
    help="Presets: a uqs command saved under a name - add, run, list, show, remove.\n\nA preset "
    "is the command exactly as typed after `uqs`, its runtime and a note. `runs.toml` at the "
    "repository root holds the shared presets (`add --shared`); this machine's own, which may "
    "name its attachments, override them by name. `uqs preset run PRESET OPTIONS...` appends "
    "options for that one time; one the preset already gives is refused, unless it repeats "
    "(--date, --set).",
)
app.add_typer(preset_app, name="preset")

PresetArg = Annotated[
    str, typer.Argument(metavar="PRESET", help="The preset's name, e.g. deals-catchup")
]
SharedOpt = Annotated[
    bool,
    typer.Option(
        "--shared",
        help="The tracked runs.toml at the repository root, not this machine's own runs",
    ),
]


def compose(name: str, extra: list[str]) -> tuple[store.Run, list[str], Any]:
    """The preset `name` and the words its child uqs is given - its command, then `extra` -
    parsed as uqs will read them. Refuses a run that is not saved, an option of `extra` the run
    already sets, and words that do not parse."""
    from uqs.cli.cron.cron import parse_run

    r = store.get(name)
    saved = r.args
    parsed = parse_run(saved)
    if parsed.path[:2] == ("preset", "run"):
        raise UqsError(
            f"preset {name} runs `uqs {r.run}`, another preset - save the command itself"
        )
    both = execute.clashes(find(parsed.path).params, saved, extra)
    if both:
        raise UqsError(
            f"preset {name} already gives {', '.join(both)} (`uqs preset show {name}`): an "
            "option given twice would silently take the last value - save another preset for "
            "another value"
        )
    args = [*saved, *extra]
    return r, args, parse_run(args)


@preset_app.command(
    "run",
    context_settings={"ignore_unknown_options": True, "allow_extra_args": True},
    cls=safety.marked(
        safety.Effect.CHANGES_STATE,
        own_output="it runs a saved command, whose output and exit code are that command's",
    ),
)
def run(
    name: PresetArg,
    extra: Annotated[
        list[str] | None,
        typer.Argument(
            metavar="COMMAND...",
            help="More of the command for this one time: options appended to it",
        ),
    ] = None,
    dry_run: safety.DryRunOpt = False,
) -> None:
    """Run a preset: its command on its runtime, with options for this one time appended.

    Exits with the command's code, and records the outcome `uqs preset show` reads.
    `--dry-run` names the command and runs nothing; put the command's own `--dry-run`
    after `--`."""
    try:
        r, args, _ = compose(name, list(extra or []))
    except UqsError as exc:
        _die(exc)
    if dry_run:
        console.print(
            f"would run {name}: uqs {shlex.join(args)} (runtime {r.runtime})", markup=False
        )
        return console.print(safety.dry_run_note())
    # The command is data, not markup; and on stderr, so a --json command's stdout is its one
    # document (#3501).
    err_console.print(
        f"{name}: uqs {shlex.join(args)} (runtime {r.runtime})", style="dim", markup=False
    )
    raise typer.Exit(code=execute.execute(r, args))


AddJson = json_opt('{"run", "layer", "command", "runtime", "file", "dry_run", "ok"}')
RemoveJson = json_opt('{"run", "layer", "file", "dry_run", "ok"}')


@preset_app.command("add", cls=safety.ChangesState)
def add(
    name: PresetArg,
    words: Annotated[
        list[str],
        typer.Argument(
            metavar="COMMAND...", help="After --, the uqs command, as typed after `uqs`"
        ),
    ],
    note: Annotated[
        str, typer.Option("--note", help="What the run is for, shown by list and show")
    ] = "",
    shared: SharedOpt = False,
    dry_run: safety.DryRunOpt = False,
    as_json: AddJson = False,
) -> None:
    """Check a command and save it under PRESET: uqs preset add PRESET [--note TEXT] -- COMMAND...

    COMMAND is parsed by uqs itself, as `uqs cron add` parses its command: a word it
    does not take, a missing argument, a bad value, a help option or a group alone is
    refused, and so is another `uqs preset run`. It is saved on the runtime this command runs
    on (`uqs --runtime`), in this machine's presets, or with --shared in the repository's.

    e.g.

        uqs preset add deals-catchup -- job backfill demo_deals_backfill --date 2026-10-19
    """
    from uqs.cli.cron.cron import parse_run

    layer = "shared" if shared else "machine"
    try:
        r = store.run(name, shlex.join(words), runtime_from_env(), note, layer)
        parsed = parse_run(r.args)
        if parsed.runtime:  # the command's own --runtime is the one it runs on (runtimes#10)
            r = replace(r, runtime=parsed.runtime)
        if parsed.path[:2] == ("preset", "run"):
            raise UqsError(f"`uqs {r.run}` runs a preset - save the command itself")
        hides = layer == "machine" and name in store.load_layer("shared")
        if name in store.load_layer(layer):  # a dry run predicts the real one
            raise UqsError(f"{name} is saved already: `uqs preset remove {name}` first")
        doc = {"run": name, "layer": layer, "command": f"uqs {r.run}", "runtime": r.runtime,
               "file": str(store.path(layer)), "dry_run": dry_run, "ok": True}  # fmt: skip
        if dry_run and as_json:
            return emit(doc)
        if dry_run:
            console.print(
                f"would save {name}: uqs {r.run} (runtime {r.runtime}) in {store.path(layer)}",
                markup=False,
            )
            console.print(safety.dry_run_note())
            return
        with store.locked(layer):  # read again: another add may have saved since
            current = store.load_layer(layer)
            if name in current:
                raise UqsError(f"{name} is saved already: `uqs preset remove {name}` first")
            file = store.save(layer, {**current, name: r})
    except UqsError as exc:
        _die(exc)
    if as_json:
        return emit(doc)
    if layer == "shared" and name in store.load_layer("machine"):
        console.print(
            f"saved {name} in {file}, where this machine's own preset {name} overrides it: "
            f"`uqs preset run {name}` runs that one here",
            markup=False,
        )
    else:
        console.print(f"saved {name} in {file}: `uqs preset run {name}` runs it", markup=False)
    if hides:
        console.print(f"  it overrides the shared preset {name} on this machine")


def _rows() -> list[dict[str, Any]]:
    hidden = store.overridden()
    out = []
    for r in store.load().values():
        last = store.last_outcome(r.name) or {}
        out.append(
            {
                "run": r.name,
                "layer": r.layer + (" (over shared)" if r.name in hidden else ""),
                "command": f"uqs {r.run}",  # as add and show spell it
                "runtime": r.runtime,
                "note": r.note,
                "last_exit_code": last.get("exit_code"),
                "last_ended": last.get("ended"),
            }
        )
    return out


def _list_command() -> Any:
    from uqs.cli.config.lists import _noun_list

    return _noun_list(
        "presets",
        "List the presets: each with the file it comes from, its command and how it last ended.",
        rows=_rows,
        columns=("run", "layer", "command", "runtime", "note", "last_exit_code", "last_ended"),
    )


preset_app.command("list", cls=safety.ReadOnly)(_list_command())

ShowJson = json_opt('{"run", "layer", "command", "runtime", "note", "file", "last": {...} | null}')


@preset_app.command("show", cls=safety.ReadOnly)
def show(name: PresetArg, as_json: ShowJson = False) -> None:
    """Show a preset: its command, runtime, note, the file it comes from and its last outcome."""
    try:
        r = store.get(name)
    except UqsError as exc:
        _die(exc)
    doc = {
        "run": r.name,
        "layer": r.layer,
        "command": f"uqs {r.run}",
        "runtime": r.runtime,
        "note": r.note,
        "file": str(store.path(r.layer)),
        "last": store.last_outcome(r.name),
    }
    if as_json:
        emit(doc)
        return
    last = store.last_outcome(r.name)
    said = (
        "never run here"
        if last is None
        else f"exit {last['exit_code']}, {last['started']} - {last['ended']}"
    )
    for key, value in {**doc, "last": said}.items():
        console.print(f"{key:8} {value}", markup=False)


@preset_app.command("remove", cls=safety.ChangesState)
def remove(
    name: PresetArg,
    shared: SharedOpt = False,
    dry_run: safety.DryRunOpt = False,
    yes: safety.YesOpt = False,
    as_json: RemoveJson = False,
) -> None:
    """Remove a preset, after asking: this machine's, or with --shared the repository's."""
    layer = "shared" if shared else "machine"
    try:
        if name not in store.names(layer):
            other = "machine" if shared else "shared"
            hint = (
                f" - it is in the {other} presets ({'without' if shared else 'with'} --shared)"
                if name in store.names(other)
                else " (`uqs preset list` names them)"
            )
            raise UqsError(f"{name} is not in the {layer} presets{hint}")
        doc = {"run": name, "layer": layer, "file": str(store.path(layer)), "dry_run": dry_run,
               "ok": True}  # fmt: skip
        if dry_run:
            if as_json:
                return emit(doc)
            console.print(f"would remove {name} from {store.path(layer)}", markup=False)
            console.print(safety.dry_run_note())
            return
        safety.json_needs_yes(as_json, yes, "remove the preset")
        safety.confirm(f"Remove preset {name} from {store.path(layer)}?", yes=yes)
        with store.locked(layer):
            store.drop(layer, name)
            if layer == "machine" or name not in store.names("machine"):
                # the outcomes are keyed by name: a preset saved later under it has not run
                store.outcomes_path(name).unlink(missing_ok=True)
    except UqsError as exc:
        _die(exc)
    if as_json:
        return emit(doc)
    console.print(f"removed {name} from {store.path(layer)}", markup=False)
