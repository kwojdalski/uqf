"""`uqs target set`, `unset` and `rename`: the in-place edits of one target, each
one transaction (deploy/target_changes.py) and one --json document (target.document)."""

from __future__ import annotations

import re
from typing import Annotated

import typer

from uqs.cli.common.concepts import TargetArg, target_arg
from uqs.cli.common.safety import ChangesState
from uqs.cli.common.shared import _die
from uqs.cli.target.target import ChangeJson, DryRun, Reach, _change, _command, _reach, target_app
from uqs.deploy import target_changes, target_file
from uqs.paths import UqsError, UqsUsageError, repo_root

#: `target rename OLD NEW`'s OLD: a target there is.
_OldTarget = target_arg("The target to rename")

_PAIR = re.compile(r"([a-z_][a-z0-9_]*(?:\.[A-Za-z0-9_.-]+)?)=(.*)", re.S)
_KEY = re.compile(r"[a-z_][a-z0-9_]*(?:\.[A-Za-z0-9_.-]+)?")


@target_app.command("set", cls=ChangesState)
def set_(
    name: TargetArg,
    pairs: Annotated[
        list[str],
        typer.Argument(
            metavar="KEY=VALUE...",
            help="Settings, spelt as in the file: ssh=deploy@prod connect_timeout=20 "
            'launch_mode=source labels.tier=uat live_check=\'["a", "b"]\'. A VALUE is '
            'read as TOML when it is one (20, true, [..], "quoted"), else as text',
            show_default=False,
        ),
    ],
    reach: Reach = False,
    dry_run: DryRun = False,
    as_json: ChangeJson = False,
) -> None:
    """Change settings of one target in place.

    Any key the file accepts,
    including launch_mode, launch_python, launch_env_file, connect_timeout
    and environment. The rest of the file, comments included, is untouched."""
    changes: dict[str, object] = {}
    for pair in pairs:
        m = _PAIR.fullmatch(pair)
        if m is None:
            _die(UqsError(f"{pair!r}: give KEY=VALUE, the key as the file spells it"))
        if m.group(1) in changes:
            _die(UqsUsageError(f"{m.group(1)} is given twice: give each key once"))
        changes[m.group(1)] = target_file.parse_value(m.group(2))
    _change(
        lambda: target_changes.set_keys(
            repo_root(), name, changes, _command("set", name, *pairs),
            check=_reach if reach else None, dry_run=dry_run,
        ),
        f"target {name} set {', '.join(changes)}",
        dry_run,
        as_json,
        name,
    )  # fmt: skip


@target_app.command("unset", cls=ChangesState)
def unset(
    name: TargetArg,
    keys: Annotated[
        list[str],
        typer.Argument(metavar="KEY...", help="Settings to remove: launch_python labels.tier"),
    ],
    dry_run: DryRun = False,
    as_json: ChangeJson = False,
) -> None:
    """Remove settings from one target.

    The target then takes the layer beneath's
    value ([defaults], its environment) or push's default."""
    for key in keys:
        if not _KEY.fullmatch(key):
            _die(UqsError(f"{key!r} is not a key as the file spells it"))
    changes = dict.fromkeys(keys, target_file.UNSET)
    _change(
        lambda: target_changes.set_keys(
            repo_root(), name, changes, _command("unset", name, *keys),
            kind="unset", dry_run=dry_run,
        ),
        f"target {name} unset {', '.join(keys)}",
        dry_run,
        as_json,
        name,
    )  # fmt: skip


@target_app.command("rename", cls=ChangesState)
def rename(
    old: _OldTarget,
    new: Annotated[str, typer.Argument(metavar="NEW", help="Its new name")],
    dry_run: DryRun = False,
    as_json: ChangeJson = False,
) -> None:
    """Rename a target in place; `uqs deploy history NEW` then shows its deployments."""
    _change(
        lambda: target_changes.rename(
            repo_root(), old, new, _command("rename", old, new), dry_run=dry_run
        ),
        f"target {old} renamed {new}",
        dry_run,
        as_json,
        new,
    )
