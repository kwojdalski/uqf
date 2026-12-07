"""Starting, stopping and restarting the fleet as processes.

The commands that drive torq.sh: `start`, `restart` and `stop`, which share
one option set (#1734), and `exec`, any other torq.sh verb. The warnings a
start prints are cli/fleet/start_warnings.py; `--follow` is cli/fleet/start_follow.py.
Split from cli/entry.py, which had grown to 1270 lines across twenty-four
commands - past the 400 this package holds its modules to.

Commands register onto the shared `app` here rather than onto a sub-Typer,
so `uqs start` stays `uqs start`: the split is about where the
code lives, not about what anyone types.
"""

from __future__ import annotations

import time
from typing import Annotated, Any

import typer

from uqs.attach import live as _registers_live_check  # noqa: F401 - the start gate's (#1651)
from uqs.cli.common import completion
from uqs.cli.common.json_out import emit
from uqs.cli.common.safety import ChangesState, Effect, OverrideOpt, ReasonOpt, dry_run_note, marked
from uqs.cli.common.shared import (
    PASS_THROUGH,
    BasePortOpt,
    ProcsArg,
    _die,
    _paths,
    _procs,
    _run_streaming,
    app,
    console,
    log,
)
from uqs.cli.fleet import launch_options, start_follow, start_json, start_warnings
from uqs.cli.fleet.launch_options import FollowOpt, GraceOpt, LevelOpt, StopOnExitOpt, TraceOpt
from uqs.cli.fleet.start_override_opts import parsed as _overrides
from uqs.cli.fleet.start_warnings import running as _running
from uqs.cli.fleet.stop_options import KillOpt, StopJson, stop_document
from uqs.model import profiles
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import procs as procs_model
from uqs.stack import runtime, start_check, start_policy, stopping
from uqs.stack.start_overrides import Overrides

ProfileOpt = Annotated[
    str | None,
    typer.Option(
        "--profile",
        metavar="PROFILE,...",
        help=(
            "Comma-separated named start set(s) - see `uqs profile list`. "
            "Process names given as well are added to the set. Refused if the "
            "total is past the licence's connection cap."
        ),
        autocompletion=completion.profiles,
    ),
]


def _resolve_profiles(
    names: str, extra: list[str] | None, overrides: Overrides, quiet: bool, **how: Any
) -> str:
    """The space-separated process list `names` stands for, plus `extra`
    process names, or exit - refused by stack.start_policy, which every
    front end shares (#887); only the summary line is the CLI's, and `quiet`
    (--json: stdout is one document) leaves it out."""
    try:
        members, what = start_policy.resolve_profiles(
            _paths(), names, extra or [], overrides, **how
        )
    except UqsError as exc:
        _die(exc)
    if not quiet:
        console.print(
            f"[dim]{what}: {len(members)} process(es), "
            f"{profiles.plant_slots(members)}/{profiles.allowance() or 'no cap'} plant slots[/]"
        )
    return " ".join(members)


def _names_to_start(
    procs: list[str] | None, profile: str | None, overrides: Overrides, quiet: bool, **how: Any
) -> str:
    """What torq.sh is asked to start: the names given, `all`, a profile, or a
    profile with names added to it. `how` is the verb and dry_run a skip is recorded under."""
    if profile is not None:
        return _resolve_profiles(profile, procs, overrides, quiet, **how)
    return _procs(procs)


def _reject_unknown(names: str) -> None:
    """Stop on a name that is not a process, before anything else runs.

    Must come before the warnings: they aggregate over the requested set, so
    a typo made `_warn_about_connection_cap` count a process that does not
    exist and print a licence warning about a fleet nobody asked for.
    """
    try:
        procs_model.assert_known_procnames(_paths(), names)
    except UqsError as exc:
        _die(exc)


def _selected(names: str, profile: str | None) -> list[str] | None:
    """A profile start's resolved set - what TorQ is let discover
    (stack/deployment.py) - or None for a start that only adds to it."""
    return names.split() if profile is not None else None


def _launch_checks(verb: str, names: str, port: int | None, profile: str | None) -> None:
    """What runs before torq.sh is asked to start anything: the name check,
    then the advisory warnings, which count the requested set."""
    _reject_unknown(names)
    start_warnings.unfed_inputs(names, port)
    start_warnings.connection_cap(names, port)
    start_warnings.monitor_coverage(verb, names, profile)


DryRunOpt = Annotated[
    bool,
    typer.Option(
        "--dry-run",
        "-n",
        help="Show the exact start line(s), and what a restart stops; change nothing",
    ),
]

#: The options `start` and `restart` share, word for word (#1734): the
#: selection `stop` takes too - PROC..., --profile, --base-port - and what a
#: launch adds to it. A test holds the two signatures equal.
#: `--skip-q-version-check` and `--skip-profile-budget-check` are generated
#: from the guardrails (#1918).


def _launch(
    verb: str,
    procs: list[str] | None,
    port: int | None,
    profile: str | None,
    follow: bool,
    level: str | None,
    print_only: bool,
    override: list[str] | None,
    reason: str | None,
    stop_on_exit: bool = False,
    grace: float = start_check.DEFAULT_GRACE,
    trace: bool = False,
    as_json: bool = False,
) -> None:
    """`start` and `restart`, which differ only in the torq.sh verb they run."""
    refused = launch_options.refusal(
        follow=follow, level=level, stop_on_exit=stop_on_exit, dry_run=print_only
    )
    if refused is None and follow and as_json:
        refused = UqsUsageError(f"{launch_options.FOLLOW_NOT_WITH_JSON}: use --json alone")
    if refused is None and follow and grace != start_check.DEFAULT_GRACE:  # never waited on
        refused = UqsUsageError("--grace does not apply with --follow: the stream shows it")
    if refused is None:
        refused = launch_options.bounded_worker_refusal(procs, port)
    if refused is not None:
        _die(refused)
    overrides = _overrides(verb, override, reason, profile=profile, print_only=print_only)
    names = _names_to_start(procs, profile, overrides, as_json, verb=verb, dry_run=print_only)
    if print_only:
        _reject_unknown(names)
        if as_json:
            start_json.dry_run(verb, names, port, _selected(names, profile), trace)
        _print_startlines(verb, names, port, profile, trace)
        return
    launch = runtime.start if verb == "start" else runtime.restart
    selected = _selected(names, profile)
    kwargs: dict[str, Any] = {"base_port": port, "selected": selected, "skips": overrides}
    kwargs["trace"] = trace  # -extras -trace on each start line (runtime.TRACE_EXTRAS)
    untraced = start_warnings.untraced(verb, names, port, _running) if trace else []
    if as_json:
        run = lambda paths, names, **kw: launch(paths, names, **kwargs, **kw)  # noqa: E731
        checks = lambda: _launch_checks(verb, names, port, profile)  # noqa: E731
        start_json.launch(verb, names, port, run, checks, grace, untraced, _running)
    if not follow:
        _launch_checks(verb, names, port, profile)
        _launch_and_confirm(verb, launch, names, port, grace, kwargs)
        start_warnings.trace_unreached(untraced, port)
        return
    try:
        wanted = start_follow.procnames_started_by(names, port)
    except UqsError as exc:
        _die(exc)
    # A restart restarts what was up, so it is this run's to stop too (as
    # start_json does): only a start leaves what it found running alone.
    try:
        already: set[str] | None = _running(port) if verb == "start" else set()
    except (UqsError, OSError) as exc:  # not knowing only widens the stop
        log.debug("could not tell what was already running: {}", exc)
        already = None

    def before() -> None:
        _launch_checks(verb, names, port, profile)
        start_warnings.trace_unreached(untraced, port)
        start_follow.in_foreground(lambda **kw: launch(_paths(), names, **kwargs, **kw))()

    start_follow.follow(wanted, already, before, port, level, stop=stop_on_exit)


def _launch_and_confirm(
    verb: str, launch: Any, names: str, port: int | None, grace: float, kwargs: dict[str, Any]
) -> None:
    """Launch, then wait `grace` and fail, naming each one, if a process this
    started died or is not the one on its port (#2180): torq.sh returns once
    each is forked, not once it is up."""
    try:
        before = start_check.snapshot(_paths(), port)
        since = time.time()
        result = launch(_paths(), names, capture=False, **kwargs)
    except UqsError as exc:
        _die(exc)
    if result.returncode:
        raise typer.Exit(code=result.returncode)
    failed = start_check.confirm(
        _paths(),
        lambda: start_follow.procnames_started_by(names, port),
        before,
        port,
        grace,
        restarted=verb == "restart",
        since=since,
    )
    if failed:
        _die(UqsError(start_check.describe(failed, grace)))


@app.command(cls=ChangesState)
def start(
    procs: ProcsArg = None,
    port: BasePortOpt = None,
    profile: ProfileOpt = None,
    follow: FollowOpt = False,
    stop_on_exit: StopOnExitOpt = False,
    level: LevelOpt = None,
    print_only: DryRunOpt = False,
    override: OverrideOpt = None,
    reason: ReasonOpt = None,
    grace: GraceOpt = start_check.DEFAULT_GRACE,
    trace: TraceOpt = False,
    as_json: start_json.JsonOpt = False,
) -> None:
    """Start every startwithall=1 process (or specific process name(s)).

    `--profile fx` starts a named set instead: its leaves and everything they
    read, resolved from the dependency graph rather than listed by hand.
    `--profile essential vectorize1` starts the set plus the names given.

    `--follow` (`-f`) stays in the foreground, streaming every started
    process's log until Ctrl-C, which ends the stream and leaves the processes
    running - `start -f`, `start rdb1 fxpositions1 -f`, `start --profile fx -f
    --level WARNING`. `--stop-on-exit` makes it the foreground form `docker
    compose up` is: Ctrl-C then stops what it started, and leaves what was
    already running. `--trace` turns source-query tracing on in each process
    it starts, before its first source request, and names any already running.
    `--json` prints one document instead: what it started, what was already
    running and what `--trace` did not reach - or, with `--dry-run`, the start
    lines. The same options launch `uqs job backfill` and `uqs job attachment add`.
    """
    _launch(
        "start", procs, port, profile, follow, level, print_only,
        override, reason, stop_on_exit, grace, trace, as_json,
    )  # fmt: skip


@app.command(cls=ChangesState)
def restart(
    procs: ProcsArg = None,
    port: BasePortOpt = None,
    profile: ProfileOpt = None,
    follow: FollowOpt = False,
    stop_on_exit: StopOnExitOpt = False,
    level: LevelOpt = None,
    print_only: DryRunOpt = False,
    override: OverrideOpt = None,
    reason: ReasonOpt = None,
    grace: GraceOpt = start_check.DEFAULT_GRACE,
    trace: TraceOpt = False,
    as_json: start_json.JsonOpt = False,
) -> None:
    """Restart every startwithall=1 process (or specific process name(s)).

    Takes exactly `start`'s options: `--profile` restarts a named set,
    `--follow` streams the restarted processes' logs until Ctrl-C, which ends
    the stream and leaves them running; `--stop-on-exit` stops them then;
    `--json` prints what it restarted as one document.
    """
    _launch(
        "restart", procs, port, profile, follow, level, print_only,
        override, reason, stop_on_exit, grace, trace, as_json,
    )  # fmt: skip


def _names_to_stop(procs: list[str] | None, profile: str | None) -> str:
    """What torq.sh is asked to stop: as `_names_to_start`, but with no
    budget - a profile too big to start must still be stoppable."""
    if profile is None:
        return _procs(procs)
    try:
        members, _ = start_policy.profile_members(_paths(), profile, procs or [])
    except UqsError as exc:
        _die(exc)
    return " ".join(members)


@app.command(cls=ChangesState)
def stop(
    procs: ProcsArg = None,
    port: BasePortOpt = None,
    profile: Annotated[
        str | None,
        typer.Option(
            "--profile",
            metavar="PROFILE,...",
            help="Comma-separated named start set(s) to stop - see `uqs profile list`. "
            "Process names given as well are added to the set",
            autocompletion=completion.profiles,
        ),
    ] = None,
    kill: KillOpt = False,
    dry_run: Annotated[
        bool,
        typer.Option("--dry-run", "-n", help="Name what would be stopped; stop nothing"),
    ] = False,
    as_json: StopJson = False,
) -> None:
    """Stop every running process of the stack (or specific process name(s), or a profile's).

    With no names that is every startwithall=1 process and every other one
    of this stack that is up - one started by name since included - each
    named in a line of what was done to it. Every instance, found by command
    line, gets SIGTERM and a grace to exit; one still running then is named
    and the exit is 1, unless `--kill` SIGKILLs it."""
    names = _names_to_stop(procs, profile)
    _reject_unknown(names)
    if dry_run:
        try:
            wanted = stopping.would_stop(_paths(), names, port)
        except UqsError as exc:
            _die(exc)
        if as_json:
            return emit({"dry_run": True, "would_stop": wanted, "ok": True})
        how = "stop, SIGKILL if need be" if kill else "stop"
        console.print(f"would {how}: {' '.join(wanted)}", markup=False)
        console.print(dry_run_note())
        return
    if as_json:
        try:
            raise typer.Exit(code=stop_document(_paths(), names, port, kill))
        except UqsError as exc:
            _die(exc)
    _run_streaming(runtime.stop, names, base_port=port, kill=kill)


def _print_startlines(
    verb: str, names: str, port: int | None, profile: str | None, trace: bool = False
) -> None:
    """`start --dry-run` and `restart --dry-run`: what a restart would stop, then
    each start line - composed, never bootstrapped, so nothing is written here
    or on a server `uqs --target` sent it to (stack/start_lines.py, #1880)."""
    try:  # what is running of it: torq.sh's restart stops only its startwithall=1 rows
        halting = (
            stopping.would_stop(_paths(), names, port, running=False) if verb == "restart" else []
        )
        result = runtime.print_procs(
            _paths(), names, base_port=port, selected=_selected(names, profile), trace=trace
        )
    except UqsError as exc:
        _die(exc)
    if halting:
        console.print(f"would stop: {' '.join(halting)}", markup=False)
    console.print(result.stdout.rstrip("\n"), markup=False, highlight=False)
    if result.returncode:
        raise typer.Exit(code=result.returncode)
    console.print(dry_run_note())


def _exec(ctx: typer.Context, port: BasePortOpt = None) -> None:
    """Run any other torq.sh verb, passed straight through.

    For example:
    `exec -- debug rdb1`, `exec -- qcon gateway1 admin:admin`, `exec -- top feed1`.
    """
    try:
        result = runtime.run_torq_sh(_paths(), ctx.args, base_port=port, capture=False)
    except UqsError as exc:
        _die(exc)
    raise typer.Exit(code=result.returncode)


_EXEC = marked(Effect.CHANGES_STATE, own_output="passes any verb through to torq.sh")
app.command("exec", context_settings=PASS_THROUGH, cls=_EXEC)(_exec)
