"""`uqs exec`: any torq.sh verb, passed straight through (cli/fleet/lifecycle.py's
neighbour, split off to keep that module within its line budget)."""

from __future__ import annotations

import typer

from uqs.cli.common.safety import DryRunOpt, Effect, dry_run_note, marked
from uqs.cli.common.shared import PASS_THROUGH, BasePortOpt, _die, _paths, app, console
from uqs.paths import UqsError
from uqs.stack import runtime, start_policy
from uqs.stack.launcher import torq_launcher


def _exec(ctx: typer.Context, port: BasePortOpt = None, dry_run: DryRunOpt = False) -> None:
    """Run any other torq.sh verb, passed straight through.

    For example:
    `exec -- debug rdb1`, `exec -- qcon gateway1 admin:admin`, `exec -- top feed1`.
    `--dry-run` names the launcher and the verb it would get, and starts nothing; the
    verb goes after `--`, so a `--dry-run` there is torq.sh's.
    """
    try:
        if dry_run:
            start_policy.refuse_start(_paths(), ctx.args, port)  # the refusals a run makes
            launcher = torq_launcher(_paths())
            console.print(f"would run: {launcher} {' '.join(ctx.args)}", markup=False)
            return console.print(dry_run_note())
        result = runtime.run_torq_sh(_paths(), ctx.args, base_port=port, capture=False)
    except UqsError as exc:
        _die(exc)
    raise typer.Exit(code=result.returncode)


_EXEC = marked(Effect.CHANGES_STATE, own_output="passes any verb through to torq.sh")
app.command("exec", context_settings=PASS_THROUGH, cls=_EXEC)(_exec)
