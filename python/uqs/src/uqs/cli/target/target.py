"""`uqs target ...` and `uqs deploy history`: the servers `uqs --target TARGET`
drives, and what was deployed where (#956).

Targets are the entries `uqs deploy push ARTIFACT TARGET...` reads, in
deploy_targets.toml (deploy/targets.py): a server is declared once, then
pushed to and driven from that entry - and a push to a server no target
names registers one (deploy/history.py).

Every change - add, set, unset, rename, remove, edit, revert, adopt, and a
push's registration - is one transaction (deploy/target_changes.py): locked,
made to the file's text so comments and order survive, validated whole,
written atomically and recorded in the change log `uqs target log` reads.
The file may still be edited by hand; the next change records that edit.

`uqs --target TARGET <command>` itself is handled by the entry point before any
command parses (cli/entry.py), because what follows it is the SERVER's
command line, for the server's uqs to parse.
"""

from __future__ import annotations

import contextlib
import os
import re
import shlex
import sys
from collections.abc import Callable
from typing import Annotated

import typer
from typer._click.exceptions import ClickException, UsageError

from uqs.cli.common import safety
from uqs.cli.common.concepts import LatestTargetArg
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ChangesState, Effect, ReadOnly, dry_run_note, marked
from uqs.cli.common.shared import _die, app, console, log
from uqs.cli.common.skip_options import forwarded
from uqs.cli.common.target_confirm import (
    changes_the_server,
    for_the_server,
    may_change_the_server,
    parse,
    root_command,
)
from uqs.cli.data import hdb_scope
from uqs.deploy import control, inspection, target_changelog, target_changes, targets
from uqs.deploy.config import DeployError
from uqs.logger import json_requested
from uqs.paths import UqsError, UqsUsageError, repo_root
from uqs.runtimes import RUNTIME_ENV

target_app = typer.Typer(
    no_args_is_help=True,
    add_completion=False,
    help="Deploy targets: add, set, unset, rename, remove, edit, list, check, log, revert, "
    "adopt, shell, config, tunnel.\n\nThe servers `uqs --target TARGET <command>` runs on.",
)
app.add_typer(target_app, name="target")

_ACCOUNT = re.compile(r"[a-z_][a-z0-9_-]{0,31}")
#: key=value; any value, a space too, as `target set` takes it (#3396 CLIB3-13)
_LABEL = re.compile(r"([A-Za-z0-9_.-]+)=(.*)", re.S)
Name = LatestTargetArg


Reach = Annotated[
    bool,
    typer.Option(
        "--reach",
        help="Reach the server first, as `uqs target check` does, and save nothing it cannot reach",
    ),
]
DryRun = Annotated[
    bool,
    typer.Option("--dry-run", "-n", help="Show the change and check it; write nothing"),
]


def _command(*words: str) -> str:
    """The command as the change log records it."""
    return shlex.join(["uqs", "target", *words])


def _reach(merged: dict, name: str | None) -> None:
    """--reach: the changed target, as it would be saved, answers over ssh."""
    if name is None or name not in merged:
        return
    try:
        r = control.remote_from(name, merged[name])
        release = control.current_release(r)
    except UqsError as exc:
        raise DeployError("arguments", f"not saved: {exc}") from None
    console.print(f"[green]✓[/] reached {name} ({r.describe()}): release {release}")


def _done(result: target_changes.Result, said: str, dry_run: bool) -> None:
    """Report a change: what it did, each changed table before and after,
    and its number in the log."""
    if result.outside is not None:
        verb = "will record" if dry_run else "recorded"
        console.print(
            f"[yellow]![/] {result.path} was edited outside uqs since its last change - "
            f"{verb} that first (`uqs target log`)"
        )
    if result.entry is None:
        console.print(f"nothing to change: {said}")
    else:
        console.print(result.entry["diff"].rstrip("\n"), markup=False, highlight=False)
    if dry_run:
        console.print(dry_run_note())
    elif result.entry is not None:
        number = len(target_changelog.read_log(repo_root()))
        console.print(f"[green]✓[/] {said} in {result.path} (change {number}, `uqs target log`)")


ChangeJson = json_opt(
    '{"target", "path", "changed", "diff", "dry_run", "ok"} - changed false when there was '
    "nothing to change"
)


def document(name: str, result: target_changes.Result, dry_run: bool) -> dict:
    """A target change as --json prints it: one document for every verb that edits the file."""
    entry = result.entry
    return {"target": name or (entry or {}).get("target"), "path": result.path,
            "changed": entry is not None, "diff": entry["diff"] if entry else None,
            "dry_run": dry_run, "ok": True}  # fmt: skip


def _declared_root():
    """The repo root, refused when $UQS_DEPLOY_TARGETS names a file that is not there
    (environment.md: set but absent is refused), so a mistyped path does not fork an empty file."""
    root = repo_root()
    path = targets.declaration_path(root)
    if os.environ.get(targets.DECLARATION_ENV, "").strip() and not path.exists():
        raise DeployError(targets.TARGET, f"{targets.DECLARATION_ENV}={path} does not exist")
    return root


def _change(
    run: Callable[[], target_changes.Result],
    said: str,
    dry_run: bool,
    as_json: bool = False,
    name: str = "",
) -> None:
    try:
        with console.capture() if as_json else contextlib.nullcontext():  # --reach's line
            result = run()
    except (DeployError, UqsError) as exc:
        _die(UqsError(str(exc)))
    if as_json:
        emit(document(name, result, dry_run))
    else:
        _done(result, said, dry_run)


def _labels(label: list[str] | None) -> dict[str, str]:
    labels: dict[str, str] = {}
    for pair in label or []:
        m = _LABEL.fullmatch(pair)
        if m is None:
            _die(UqsError(f"--label {pair!r}: give key=value"))
        elif "." in m.group(1):  # `target set labels.a.b` would read a table `a` in labels
            _die(UqsUsageError(f"--label {pair!r}: a key holds no '.' - set and unset split on it"))
        elif m.group(1) in labels:
            _die(UqsUsageError(f"--label {m.group(1)} is given twice: give each key once"))
        else:
            labels[m.group(1)] = m.group(2)
    return labels


Ssh = Annotated[str, typer.Option("--ssh", help="The ssh destination: user@host, or a Host alias")]
Dest = Annotated[str, typer.Option("--dest", help="Where `uqs deploy push` installs, absolute")]
RemoteUser = Annotated[
    str | None,
    typer.Option("--remote-user", help="Run commands as this account (`sudo -n -iu`)"),
]


@target_app.command("add", cls=ChangesState)
def add(
    name: Annotated[str, typer.Argument(metavar="TARGET", help="Its name, for `uqs --target`")],
    ssh: Ssh,
    dest: Dest,
    remote_user: RemoteUser = None,
    label: Annotated[
        list[str] | None,
        typer.Option("--label", help="`key=value`, shown by `uqs target list`; repeatable"),
    ] = None,
    reach: Reach = False,
    dry_run: DryRun = False,
    as_json: ChangeJson = False,
) -> None:
    """Declare a server: its ssh destination and deployment root, nothing else.

    Processes, ports and configuration are read from the server when used. A
    push registers its server itself; this is for one deployed some other way.
    Other settings: `uqs target set`."""
    labels = _labels(label)
    for flag, value in (("--ssh", ssh), ("--dest", dest)):
        if not value.strip():
            _die(UqsError(f"{flag} is empty: a target needs both --ssh and --dest"))
    if remote_user is not None and not _ACCOUNT.fullmatch(remote_user):
        _die(UqsError(f"--remote-user {remote_user!r} is not an account name"))
    entry = {"ssh": ssh, "dest": dest, "remote_user": remote_user, "labels": labels or None}
    words = [name, "--ssh", ssh, "--dest", dest]
    words += ["--remote-user", remote_user] if remote_user else []
    words += [w for pair in label or [] for w in ("--label", pair)]
    _change(
        lambda: target_changes.add(
            _declared_root(), name, entry, _command("add", *words),
            check=_reach if reach else None, dry_run=dry_run,
        ),
        f"target {name} added",
        dry_run,
        as_json,
        name,
    )  # fmt: skip
    if not dry_run and not as_json:
        console.print(f"  try: uqs --target {name} status")


CheckJson = json_opt('{"ok": true, "target", "ssh", "dest", "remote_user", "release"}')


@target_app.command("check", cls=ReadOnly)
def check(name: Name = None, as_json: CheckJson = False) -> None:
    """Reach the target and name its release - or which failed: ssh, or no release."""
    try:
        r = control.remote_for(name, repo_root())
        release = control.current_release(r)
    except UqsError as exc:
        _die(exc)
    if as_json:
        emit({
            "ok": True, "target": r.name, "ssh": r.host, "dest": r.dest,
            "remote_user": r.remote_user, "release": release,
        })  # fmt: skip
        return
    console.print(f"[green]✓[/] {r.name} ({r.describe()}) runs release {release}")


@target_app.command(
    "shell",
    cls=marked(Effect.CHANGES_STATE, own_output="opens an interactive shell on the server"),
)
def shell(
    name: LatestTargetArg = None,
) -> None:
    """Open a shell on the server, in the deployed release.

    Like `poetry shell`:
    its deploy.env loaded, its uqs first on PATH, as the target's account.
    `exit` comes back."""
    try:
        r = control.remote_for(name, repo_root())
        # a shell can change anything there (#2032)
        inspection.refuse(repo_root(), "`uqs target shell`", name=r.name, ssh=r.host, dest=r.dest)
        console.print(f"connecting to {r.name} ({r.describe()})")
        code = control.run(r, [], tty=True, command=control.shell_command(r))
    except UqsError as exc:
        _die(exc)
    raise typer.Exit(code=code)


#: The one command --target and --hdb reach together (#2219).
REPORT_ON_TARGET = ("data", "compress")


def _report_here(name: str, args: list[str]) -> int | None:
    """`uqs --target TARGET data compress --report --hdb DIR`, run HERE: DIR is
    read on the target by a fixed helper over its ssh (stack/hdb_compression.py),
    so the target needs q and the HDB, not uqf. None for any other command line,
    which forward sends to the release as before.

    Not refused on an inspection-only target: the helper is a program this tree
    wrote, and it reads - file headers and sort columns - and writes nothing
    but its own temporary directory, which it removes. `--apply` is refused
    before anything reaches the target: compressing an arbitrary directory
    would bypass the writer lock, the coverage hold, the policy and the reload a
    managed deployment's housekeeping1 runs it under."""
    p = parse(args)
    if p is None or p.help or p.path != REPORT_ON_TARGET or p.given("--hdb") is None:
        return None
    if p.given("--offline"):
        raise UqsUsageError(
            f"--offline runs q on the machine uqs runs on, and --hdb is on target {name}: "
            f"run `uqs data compress --offline --hdb {p.given('--hdb')}` there"
        )
    if p.given("--apply"):
        raise UqsUsageError(
            f"`--apply` is not run on a directory --hdb names on target {name}: only "
            "`--report` reads one. Compressing goes through a managed deployment's "
            f"writer lock, policy and reload - `uqs --target {name} data compress --apply`, "
            "without --hdb, on its configured HDB"
        )
    token = hdb_scope.ON_TARGET.set(name)
    try:
        code = root_command().main(args=list(args), prog_name="uqs", standalone_mode=False)
        return int(code or 0)
    except ClickException as exc:
        if not json_requested():
            exc.show()
            return exc.exit_code
        # as entry._run_for_json words it: the --json refusal, not Click's box (cliout#4)
        ctx = exc.ctx if isinstance(exc, UsageError) else None
        where = f" - `{ctx.command_path} --help` shows its usage" if ctx else ""
        kind = UqsUsageError if exc.exit_code == 2 else UqsError
        raise kind(f"{exc.format_message()}{where}") from None
    except typer.Exit as exc:
        return exc.exit_code
    finally:
        hdb_scope.ON_TARGET.reset(token)


def _names_runtime(args: list[str]) -> bool:
    """Whether the global options before the command give --runtime."""
    for a in args:
        if a == "--runtime" or a.startswith("--runtime="):
            return True
        if not a.startswith("-"):
            return False
    return False


def forward(name: str, yes: bool, args: list[str], *, interactive: bool) -> int:
    """`uqs --target TARGET <args>`: run args on the target's release, after
    asking - or `--yes` - when they may change the server."""
    words = control.command_words(args)
    if words[:1] == ("target",):
        raise UqsUsageError(
            "`uqs target ...` manages this machine's targets - run it without --target"
        )
    if words[:2] == ("list", "targets"):
        raise UqsUsageError(
            "`uqs target list` lists this machine's targets - run it without --target"
        )
    tunnel = ("--tunnel", "--target")  # --target: query's old spelling (#1729)
    if words[:1] in (("query",), ("schema",)) and any(a.partition("=")[0] in tunnel for a in args):
        # Each names a different machine to run the query on (#1561, #1858).
        raise UqsError(
            f"give the target once: `uqs --target NAME {words[0]}` runs it on the server, "
            f"`uqs {words[0]} --tunnel NAME` runs it here through an ssh tunnel"
        )
    if (code := _report_here(name, args)) is not None:
        return code
    # UQS_RUNTIME is --runtime, here as on the tunnel paths (query_target, tunnel) (runtimes#5)
    if (chosen := os.environ.get(RUNTIME_ENV)) and not _names_runtime(args):
        args = ["--runtime", chosen, *args]
    # a --skip-<id> goes as its --override, which an older server's uqs takes (#1826)
    args = for_the_server(forwarded(args), yes)
    r = control.remote_for(name, repo_root())
    shown = " ".join(["uqs", *args])
    if may_change_the_server(args):
        # before --yes is read: inspection mode is not a question (#2032)
        inspection.refuse(repo_root(), f"`{shown}`", name=r.name, ssh=r.host, dest=r.dest)
    if changes_the_server(args) and not yes:
        if not interactive:
            raise UqsError(
                f"`{shown}` may change {r.name} ({r.describe()}) - pass --yes "
                f"(`uqs --target {name} --yes ...`) to run it without a terminal to confirm on"
            )
        if not safety.ask(f"Run `{shown}` on {r.name} ({r.describe()})?"):
            log.warning("not confirmed - nothing was run")
            return safety.EXIT_DECLINED
    return control.run(r, args, tty=interactive and sys.stdout.isatty())
