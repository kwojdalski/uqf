"""`uqs start --dry-run` and `restart --dry-run`: the start lines, printed (split from
cli/fleet/lifecycle.py, which holds its modules to 400 lines)."""

from __future__ import annotations

import typer

from uqs.cli.common.safety import dry_run_note
from uqs.cli.common.shared import _die, _paths, console
from uqs.paths import UqsError
from uqs.stack import runtime, stopping
from uqs.stack.no_lock import NoLock


def print_startlines(
    verb: str, names: str, port: int | None, profile: str | None, trace: bool = False,
    no_lock: NoLock | None = None,
) -> None:  # fmt: skip
    """`start --dry-run` and `restart --dry-run`: what a restart would stop, then
    each start line - composed, never bootstrapped, so nothing is written here
    or on a server `uqs --target` sent it to (stack/start_lines.py, #1880)."""
    try:  # what is running of it: torq.sh's restart stops only its startwithall=1 rows
        halting = (
            stopping.would_stop(_paths(), names, port, running=False) if verb == "restart" else []
        )
        result = runtime.print_procs(
            _paths(),
            names,
            base_port=port,
            selected=names.split() if profile is not None else None,
            trace=trace,
            no_lock=no_lock,
        )
    except UqsError as exc:
        _die(exc)
    if halting:
        console.print(f"would stop: {' '.join(halting)}", markup=False)
    console.print(result.stdout.rstrip("\n"), markup=False, highlight=False)
    if result.returncode:
        raise typer.Exit(code=result.returncode)
    console.print(dry_run_note())
