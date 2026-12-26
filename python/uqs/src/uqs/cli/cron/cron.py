"""`uqs cron`: add, list, remove, install, run, status (#2987).

The command line of uqs.cron, which holds the logic. What only this layer can
do is parse an entry's `run` with the real command tree - strictly, every value
converted, and nothing executed - and hand uqs.cron.check the command's path
and the options it was given.
"""

from __future__ import annotations

import shlex
import shutil
import sys
from collections.abc import Sequence
from dataclasses import replace
from datetime import UTC, datetime
from pathlib import Path
from typing import Annotated, Any

import typer
from rich.text import Text
from typer._click.exceptions import ClickException

from uqs import remedy
from uqs.attach import config as attach_config
from uqs.cells import Shown
from uqs.cli.common import safety
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.shared import _die, app, console
from uqs.cli.common.target_confirm import root_command, subcommands
from uqs.cron import check, crontab, crontab_env, entries, runs, schedule
from uqs.cron.entries import Entry
from uqs.model.jobs import job_rows
from uqs.paths import UqsError, repo_root, runtime_from_env
from uqs.runtimes import RUNTIMES

cron_app = typer.Typer(
    no_args_is_help=True,
    add_completion=False,
    help="Scheduled uqs commands: add, list, remove, install, run, status.\n\nEach entry is "
    "a five-field cron expression, a time zone (UTC unless given) and the uqs command to "
    "run, installed into your crontab inside one managed block.",
)
app.add_typer(cron_app, name="cron")

EntryArg = Annotated[
    str, typer.Argument(metavar="ENTRY", help="The entry's name, e.g. deals-daily")
]


def parse_run(words: Sequence[str]) -> check.Parsed:
    """`words` parsed by the uqs command tree as `uqs WORDS` would be, running nothing:
    a word it does not take, a missing argument or a bad value is refused here. So is a
    help option: parsing it would print the help and exit (#3247)."""
    root = root_command()
    asked = set(words) & set(root.context_settings.get("help_option_names") or ["--help"])
    if asked:
        raise UqsError(
            f"`uqs {' '.join(words)}` asks for help ({', '.join(sorted(asked))}), which a "
            "scheduled run cannot show: read the help now, and schedule the command without it"
        )
    # an eager or action-only option (--version, --install-completion) acts as it is parsed:
    # it would print, or install into the shell, from `preset add` itself
    eager = {
        o
        for p in root.params
        if p.is_eager or not p.expose_value
        for o in (*p.opts, *p.secondary_opts)
    }
    if acts := {w.partition("=")[0] for w in words} & eager:
        raise UqsError(
            f"`uqs {' '.join(words)}` does not parse: {', '.join(sorted(acts))} acts as soon as "
            "it is read, so it cannot be saved or scheduled - run it now"
        )
    try:
        ctx = root.make_context("uqs", list(words))
        if (named := ctx.params.get("runtime_name")) is not None and named not in RUNTIMES:
            # the root callback, which refuses this on a run, does not run when only parsing
            raise UqsError(
                f"`uqs {' '.join(words)}` does not parse: --runtime {named!r} is not a runtime"
            )
        cmd, path = root, []
        while subcommands(cmd):
            rest = [*ctx._protected_args, *ctx.args]
            if not rest:
                raise UqsError(f"`uqs {' '.join(words)}` names a group, not a command")
            name, sub, rest = cmd.resolve_command(ctx, rest)
            if subcommands(sub) and not rest:  # a group alone would print its help
                raise UqsError(f"`uqs {' '.join(words)}` names a group, not a command")
            ctx = sub.make_context(name, list(rest), parent=ctx)
            cmd = sub
            path.append(name)
    except UqsError, typer.Exit:  # Exit: a command's gate refused it, and said why
        raise
    except Exception as exc:  # Click's UsageError, BadParameter, Exit for --help
        message = exc.format_message() if isinstance(exc, ClickException) else str(exc)
        raise UqsError(f"`uqs {' '.join(words)}` does not parse: {message}") from None
    given = set()
    for param in cmd.params:
        if getattr(ctx.get_parameter_source(param.name), "name", None) == "COMMANDLINE":
            given.update(param.opts)
    params = ctx.params
    positional: list[str] = []
    for param in cmd.params:
        if param.param_type_name == "argument":
            value = params.get(param.name)
            values = value if isinstance(value, list | tuple) else [value]
            positional += [str(v) for v in values if v is not None]
    return check.Parsed(
        tuple(path),
        job=params.get("worker") or params.get("job"),
        attachment=params.get("attach"),
        given=frozenset(given),
        positional=tuple(positional),
        runtime=named,
    )


def resolved(e: Entry) -> tuple[Entry, check.Parsed]:
    """An entry as it runs, and its command parsed: an entry whose command is `preset run
    PRESET ...` runs that preset (#3491) - as it is saved NOW, on its runtime, with the entry's
    further words appended - so it is checked and fired as that command."""
    parsed = parse_run(e.args)
    if parsed.path != ("preset", "run"):
        return e, parsed
    from uqs.cli.preset.preset import compose

    r, args, parsed = compose(parsed.positional[0], list(parsed.positional[1:]))
    return replace(e, run=shlex.join(args), runtime=r.runtime), parsed


def _uqs() -> list[str]:
    """The absolute uqs to put on a crontab line, as words the line shell-quotes: this
    one, else the one on PATH, else this Python running the package."""
    own = Path(sys.argv[0])
    if own.name == "uqs" and own.exists():
        return [str(own.absolute())]
    found = shutil.which("uqs")
    return [str(Path(found).absolute())] if found else [sys.executable, "-m", "uqs"]


def _context(now: datetime, table: str) -> crontab.Context:
    return crontab.Context(repo=repo_root(), uqs=_uqs(), schedules=entries.path(),
                           log_dir=entries.directory(), host_tz=schedule.host_zone(),
                           now=now, shell=crontab_env.shell(table, repo_root()))  # fmt: skip


def _load(only: str | None = None) -> dict[str, Entry]:
    try:
        return entries.load(only=only)
    except UqsError as exc:
        _die(exc)


def _entry(name: str, all_: dict[str, Entry]) -> Entry:
    if name not in all_:
        _die(UqsError(f"{name} is not an entry (`uqs cron list` names them)"))
    return all_[name]


AddJson = json_opt('{"entry", "cron", "tz", "run", "runtime", "next_run", "file", "dry_run", "ok"}')


@cron_app.command(
    "add",
    cls=safety.marked(
        safety.Effect.CHANGES_STATE,
        dry_run_starts="it runs a backfill once with --mode plan, which starts the worker",
    ),
)
def add(
    name: EntryArg,
    words: Annotated[
        list[str],
        typer.Argument(
            metavar="COMMAND...",
            help="After --, the uqs command to run, as typed after `uqs`",
        ),
    ],
    cron: Annotated[
        str, typer.Option("--cron", metavar="EXPR", help="Five-field cron, e.g. '10 6 * * 1-5'")
    ],
    tz: Annotated[
        str,
        typer.Option(
            "--tz", help="The IANA time zone the expression is read in, e.g. Europe/London"
        ),
    ] = schedule.DEFAULT_TZ,
    dry_run: safety.DryRunOpt = False,
    as_json: AddJson = False,
) -> None:
    """Check an entry and save it: uqs cron add ENTRY --cron EXPR [--tz ZONE] -- COMMAND...

    COMMAND is parsed by uqs itself and must be `job backfill JOB ...` or
    `job run JOB --once`: a streaming job is supervised by TorQ, and a reaction
    runs when its window is published. `preset run` and a preset's name schedules
    that preset, checked as the command it runs; each firing runs it as it is saved
    then. A backfill is run once with `--mode plan`, so the stack must be up; with
    `--attachment`, a time inside its end-of-day fence is refused. `uqs cron
    install` puts it in the crontab.

    e.g.

        uqs cron add up --cron '10 6 * * 1-5' -- job backfill upstream_trades_backfill --last 3d
    """
    now = datetime.now(UTC)
    try:
        if name in entries.load():
            raise UqsError(f"{name} is an entry already: `uqs cron remove {name}` first")
        # the entry's runtime, the check's (#3253): the command's own --runtime wins (runtimes#10)
        e = entries.entry(name, cron, shlex.join(words), tz, runtime_from_env())
        if named := parse_run(words).runtime:
            e = replace(e, runtime=named)
        if not schedule.next_runs(e.parsed, e.tz, now, 1):
            raise UqsError(f"{e.cron} never fires")
        # a preset (`-- preset run ...`) is checked as the command it runs (#3491)
        runs_as, parsed = resolved(e)
        check.refuse_unschedulable(parsed, job_rows(repo_root()), attach_config.names())
        plan = check.run_plan(runs_as, parsed, check.default_runner(repo_root()))
        if plan is not None:
            check.refuse_in_fence(runs_as, plan, now)
        nexts = schedule.next_runs(e.parsed, e.tz, now, 1)
        doc = {"entry": name, "cron": e.cron, "tz": e.tz, "run": e.run, "runtime": e.runtime,
               "next_run": nexts[0].isoformat(), "file": str(entries.path()),
               "dry_run": dry_run, "ok": True}  # fmt: skip
        if dry_run:
            if as_json:
                return emit(doc)
            console.print(Text(f"{name}: {e.cron} {e.tz} - uqs {e.run} (next {doc['next_run']})"))
            console.print(safety.dry_run_note())
            return
        with entries.locked():  # read again: another add may have saved since (#3253)
            current = entries.load()
            if name in current:
                raise UqsError(f"{name} is an entry already: `uqs cron remove {name}` first")
            file = entries.save({**current, name: e})
    except UqsError as exc:
        _die(exc)
    if as_json:
        return emit(doc | {"file": str(file)})
    console.print(f"saved {name} in {file}: next run {nexts[0].isoformat()}", markup=False)
    console.print(f"{remedy.command('cron install')} puts it in the crontab")


def _rows() -> list[dict[str, Any]]:
    now = datetime.now(UTC)
    out = []
    for e in entries.load().values():
        nexts = schedule.next_runs(e.parsed, e.tz, now, 3)
        utc = [t.astimezone(UTC) for t in nexts]
        # --json reads ISO 8601 instants; the table the readable text (#3181)
        out.append(
            {
                "entry": e.name,
                "cron": e.cron,
                "tz": e.tz,
                "run": e.run, "runtime": e.runtime,
                "next": Shown([t.isoformat() for t in nexts],
                              ", ".join(t.strftime("%Y-%m-%d %H:%M %Z") for t in nexts)),
                "next_utc": Shown([t.isoformat() for t in utc],
                                  ", ".join(t.strftime("%Y-%m-%d %H:%M") for t in utc)),
            }
        )  # fmt: skip
    return out


def _list_command() -> Any:
    from uqs.cli.config.lists import _noun_list

    return _noun_list(
        "entries",
        "List the scheduled entries: each with its next runs in its own zone and in UTC.",
        rows=_rows,
        columns=("entry", "cron", "tz", "run", "runtime", "next", "next_utc"),
    )


cron_app.command("list", cls=safety.ReadOnly)(_list_command())


InstallJson = json_opt('{"changed", "diff", "findings": [{kind, entry, line, message}]}')


@cron_app.command("install", cls=safety.ChangesState)
def install(dry_run: safety.DryRunOpt = False, as_json: InstallJson = False) -> None:
    """Write the entries into your crontab, inside the uqs cron block.

    Reads `crontab -l` and writes `crontab -`; every line outside the block is
    written back as it was. An unchanged block writes nothing. A block edited
    by hand is refused, with the edit shown, and so is a crontab that changed
    while this ran. Another checkout's lines are kept unless that checkout is
    gone. A variable the line carries and this shell lacks is kept: set it to
    nothing to take it off. `--dry-run` prints the diff."""
    try:
        with crontab.locked():
            current = _load()  # under the lock: an add + install may have finished meanwhile
            text = crontab.read()
            ctx = _context(datetime.now(UTC), text)
            planned = crontab.plan(text, current, ctx)
            orphans = [
                f for f in crontab.findings(text, current, ctx) if f.kind in ("orphan", "zone")
            ]
            if planned.changed and not dry_run:
                crontab.write_over(text, planned.after)
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit({"changed": planned.changed, "diff": planned.diff(), "dry_run": dry_run,
              "findings": [vars(f) for f in orphans]})  # fmt: skip
        return
    for f in orphans:
        console.print(Text.assemble((f.message, "yellow"), f": {f.line}"))
    if not planned.changed:
        console.print("the crontab already holds these entries: nothing written")
        if dry_run:
            console.print(safety.nothing_to_do_note())
        return
    console.print(planned.diff(), markup=False, highlight=False, end="")
    if dry_run:
        console.print(safety.dry_run_note())
    else:
        console.print(f"installed {len(current)} entr{'y' if len(current) == 1 else 'ies'}")


@cron_app.command(
    "run",
    cls=safety.marked(
        safety.Effect.CHANGES_STATE,
        own_output="what the crontab calls: the command's output goes to the entry's log",
    ),
)
def run(name: EntryArg, dry_run: safety.DryRunOpt = False) -> None:
    """Run an entry now, as the crontab does: log it, record its outcome, exit with its code.

    A backfill gets --wait. On a crontab line that fires more often than the
    entry (another zone than the host's), a firing that is not the entry's
    exits 0 at once and records nothing. Typed by hand, it runs now. `--dry-run` names
    the command and runs nothing."""
    from uqs.cron import guard

    now = guard.STARTED or datetime.now(UTC)  # as the process started (U14)
    e = _entry(name, _load(name))
    if (
        guard.fired(name)
        and schedule.guarded(e.parsed, e.tz, schedule.host_zone(), now)
        and not schedule.due(e.parsed, e.tz, now)
    ):
        raise typer.Exit(code=0)
    try:
        runs_as, parsed = resolved(e)
        if runs_as is not e:  # a preset, as it is saved now, is checked as `cron add` would
            check.refuse_unschedulable(parsed, job_rows(repo_root()), attach_config.names())
    except UqsError as exc:
        try:
            runs.refused(e, str(exc))
        except OSError:  # the refusal is still said
            pass
        _die(exc)
    if dry_run:
        console.print(
            f"would run {name}: uqs {runs_as.run} (runtime {runs_as.runtime})", markup=False
        )
        return console.print(safety.dry_run_note())
    raise typer.Exit(code=runs.run(runs_as, parsed.path, repo_root()))


StatusJson = json_opt(
    '{"entries": [{entry, cron, tz, last_started, last_exit_code, state}], '
    '"findings": [{kind, entry, line, message}]}'
)


@cron_app.command("status", cls=safety.ReadOnly)
def status(as_json: StatusJson = False) -> None:
    """Show each entry's last outcome, and crontab lines that do not match the entries.

    An entry is running, ok, failing, overdue or never run. A line in the block is
    reported when no entry owns it (unknown), its entry changed since it was
    installed (stale), its variables are not this shell's (environment) or its
    checkout is gone (dead); an entry not in the block is missing; a line outside it
    that calls `uqs cron run` is an orphan, which uqs never changes."""
    current = _load()
    now = datetime.now(UTC)
    rows = [runs.status(e, now) for e in current.values()]
    try:
        found = crontab.findings(table := crontab.read(), current, _context(now, table))
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit({"entries": rows, "findings": [vars(f) for f in found]})
        return
    if not rows:
        console.print(f"no entries in {entries.path()} - add one with {remedy.command('cron add')}")
    for r in rows:
        when = r["last_started"] or "-"
        code = "-" if r["last_exit_code"] is None else r["last_exit_code"]
        console.print(f"{r['entry']}: {r['state']} (last {when}, exit {code})", highlight=False)
    for f in found:
        said = f.message + (f"\n  {f.line}" if f.line else "")
        console.print(Text.assemble((f.kind, "yellow"), f": {said}"))
