"""`uqs target adopt`: take over a release copied onto a server by hand
(#1756). What it asks the server and changes is deploy/adopt.py's; this is
the command: a dry run by default, `--apply` to do it, `--yes` not to ask.
"""

from __future__ import annotations

import contextlib
import os
from typing import Annotated

import typer
from rich.markup import escape

from uqs import toml_blocks
from uqs.cli.common import safety
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ChangesState, dry_run_note
from uqs.cli.common.shared import _die, console
from uqs.cli.target.target import (
    _ACCOUNT,
    RemoteUser,
    Ssh,
    _command,
    _declared_root,
    _reach,
    target_app,
)
from uqs.deploy import (
    adopt,
    control,
    history,
    inspection,
    target_changelog,
    target_changes,
    targets,
)
from uqs.deploy.config import DeployError
from uqs.paths import UqsError

Dest = Annotated[str, typer.Option("--dest", help="The deployment root on the server, absolute")]
AdoptJson = json_opt(
    '{"target", "ssh", "dest", "release_dir", "current", "mode", "server_changes", '
    '"entry", "adopted", "dry_run", "ok"} - adopted is the release linked as current'
)


def _document(name: str, r: control.Remote, s: adopt.Survey, entry: dict, dry_run: bool,
              adopted: str | None = None) -> dict:  # fmt: skip
    """The adoption as --json prints it (#3088 item 41)."""
    return {"target": name, "ssh": r.host, "dest": s.dest, "release_dir": s.release_dir,
            "current": s.current, "mode": s.mode, "server_changes": adopt.server_changes(s),
            "entry": entry, "adopted": adopted, "dry_run": dry_run, "ok": True}  # fmt: skip


def _say(s: adopt.Survey, r: control.Remote) -> None:
    console.print(
        f"{r.name}: {r.host}:{s.dest}" + (f", as {r.remote_user}" if r.remote_user else "")
    )
    if s.current is not None:
        console.print(f"  current      links to {s.current} ({s.release_dir}) - left as it is")
    else:
        console.print(f"  current      none; {s.release_dir} would become the release")
        for step in adopt.server_changes(s):
            console.print(f"               would {step}")
    if s.mode == "release":
        console.print("  launches     as pushed: .venv/bin/uqs and deploy.env")
        return
    console.print("  launches     from source: no .venv/bin/uqs with a deploy.env")
    env = f"{s.env_file} (from {s.env_source})" if s.env_file else "none found"
    console.print(f"  environment  {env}", markup=False)
    for p in s.probes:
        verdict = "[green]imports uqf[/]" if p.ok else f"[red]{escape(p.said or 'fails')}[/]"
        where = p.path or p.given
        console.print(
            f"  python       {p.source}: {escape(str(where))} - {verdict}", highlight=False
        )


@target_app.command("adopt", cls=ChangesState)
def adopt_(
    name: Annotated[
        str, typer.Argument(metavar="TARGET", help="What to call it: `uqs --target TARGET ...`")
    ],
    ssh: Ssh,
    dest: Dest,
    remote_user: RemoteUser = None,
    release: Annotated[
        str | None,
        typer.Option(
            "--release-dir",
            help="The copied tree, absolute; default: DEST itself. Moved to "
            "DEST/releases/adopted-<time> with DEST/current linked to it",
        ),
    ] = None,
    launch_python: Annotated[
        str | None,
        typer.Option(
            "--launch-python",
            help="A Python on the server that imports uqf's dependencies; default: the "
            "release's .venv/bin/python, else python3",
        ),
    ] = None,
    launch_env_file: Annotated[
        str | None,
        typer.Option(
            "--launch-env-file",
            help="The environment file to load; default: the release's deploy.env, else "
            "its output/uqs/setenv.sh",
        ),
    ] = None,
    dry_run: safety.DryRunOpt = False,
    yes: safety.YesOpt = False,
    as_json: AdoptJson = False,
) -> None:
    """Adopt a release copied onto a server by hand (scp, rsync).

    Says
    what the server holds, how it would launch uqs and the target it would
    save. Unless --dry-run, it asks, then links it as DEST/current, saves the target - checked by
    reaching it - and records it in `uqs deploy history`."""
    try:
        root = _declared_root()
    except DeployError as exc:
        _die(UqsError(str(exc)))
    try:
        if not dry_run:  # before the server is reached
            safety.json_needs_yes(as_json, yes, "adopt it")
        declared = targets.read(root) if targets.declaration_path(root).is_file() else {}
        if name in declared:
            raise UqsError(
                f"target {name} is already declared - pick another name, or "
                f"`uqs target remove {name}` first"
            )
        if not targets.NAME.fullmatch(name):
            raise UqsError(f"target name {name!r}: lower-case letters, digits, - and _")
        if remote_user is not None and not _ACCOUNT.fullmatch(remote_user):
            raise UqsError(f"--remote-user {remote_user!r} is not an account name")
        targets.remote_shape(name, {"ssh": ssh, "dest": dest})
        r = control.Remote(name, ssh, dest.rstrip("/") or "/", remote_user)
        survey = adopt.survey(r, release, launch_python, launch_env_file)
    except (UqsError, DeployError) as exc:  # a malformed declaration is the latter
        _die(UqsError(str(exc)))
    if not as_json:
        _say(survey, r)
    refused = adopt.problems(survey)
    if refused:
        _die(UqsError("cannot adopt: " + "; ".join(refused)))
    entry = adopt.block(survey, r)
    if not as_json:
        console.print("  target       would save:")
        rendered = toml_blocks.render(("targets", name), entry).splitlines()
        console.print("\n".join(f"    {ln}" for ln in rendered), markup=False, highlight=False)
    words = [name, "--ssh", ssh, "--dest", dest]
    for flag, value in (("--remote-user", remote_user), ("--release-dir", release),
                        ("--launch-python", launch_python),
                        ("--launch-env-file", launch_env_file)):  # fmt: skip
        words += [flag, value] if value else []
    command = _command("adopt", *words)
    try:
        # the target is checked whole before the server is touched
        target_changes.add(root, name, entry, command, kind=target_changelog.ADOPTED, dry_run=True)
    except DeployError as exc:
        _die(UqsError(str(exc)))
    if dry_run:
        if as_json:
            return emit(_document(name, r, survey, entry, dry_run=True))
        console.print(dry_run_note())
        return
    try:
        # #2231: the server is matched by its ssh and dest as well as by name, so
        # adopting an inspection-only server under a new name is refused too
        inspection.refuse(root, "`uqs target adopt`", name=name, ssh=ssh, dest=dest)
    except UqsError as exc:
        _die(exc)
    changes = adopt.server_changes(survey)
    if changes and not yes:
        try:
            safety.confirm(f"On {r.host}: {'; '.join(changes)}?", yes=False)
        except UqsError as exc:
            _die(exc)
    try:
        adopt.apply(r, survey)  # all or nothing on the server: it says which
    except UqsError as exc:
        _die(exc)
    try:
        with console.capture() if as_json else contextlib.nullcontext():  # the reach's line
            done = target_changes.add(
                root, name, entry, command, kind=target_changelog.ADOPTED, check=_reach
            )
    except (UqsError, DeployError) as exc:
        moved = " - the server WAS changed: current is linked" if changes else ""
        _die(UqsError(f"{exc}{moved}"))
    current = survey.release_name or os.path.basename(str(survey.current).rstrip("/"))
    history.record_adopted(root, name, r.host, r.dest, r.remote_user, current)
    if as_json:
        return emit(_document(name, r, survey, entry, dry_run=False, adopted=current))
    number = len(target_changelog.read_log(root))
    console.print(
        f"[green]✓[/] adopted {current} as target {name} in {done.path} "
        f"(change {number}, `uqs target log`)"
    )
    console.print(f"  try: uqs --target {name} status")
