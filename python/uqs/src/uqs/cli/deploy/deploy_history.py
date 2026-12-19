"""`uqs deploy history`: the deployments pushed from this machine (#1756),
with every listing's flags (#1858) - moved out of cli/target/target.py beside them.
"""

from __future__ import annotations

from typing import Annotated
from urllib.parse import urlsplit

import typer
from rich.markup import escape
from rich.table import Table

from uqs.cli.common import completion
from uqs.cli.common.concepts import limit_opt
from uqs.cli.common.json_out import emit, json_opt
from uqs.cli.common.safety import ReadOnly
from uqs.cli.common.shared import ExportOpt, InteractiveOpt, _die, _export, _show, console
from uqs.cli.common.sorting import ReverseOpt, SortOpt, _sorted_items
from uqs.cli.deploy.deploy import deploy_app
from uqs.deploy import history, inspection, targets
from uqs.deploy.config import DeployError
from uqs.paths import UqsError, repo_root
from uqs.timefmt import timestamp

HistoryJson = json_opt(
    '{"deployments": [{default: bool, at, target, ssh, dest, release, profile, status, '
    "stage}]}, newest first"
)
_KEYS = ("at", "target", "ssh", "dest", "release", "profile", "status", "stage")
#: The table's titles that are not the row's keys: `--sort when` sorts by `at`.
_TITLES = {"when": "at", "server": "ssh"}


_HistoryLimitOpt = limit_opt("Most recent N")


@deploy_app.command("history", cls=ReadOnly)
def deploy_history(
    target: Annotated[
        str | None,
        typer.Argument(
            metavar="TARGET",
            help="Only this target, or server (host, with or without user@)",
            show_default=False,
            autocompletion=completion.targets,
        ),
    ] = None,
    limit: _HistoryLimitOpt = 20,
    export: ExportOpt = None,
    sort: SortOpt = None,
    reverse: ReverseOpt = False,
    interactive: InteractiveOpt = False,
    as_json: HistoryJson = False,
) -> None:
    """Show deployment history recorded on this machine, newest first.

    Every `uqs deploy push` and `rollback` made from THIS machine - not what
    a server has installed (`uqs deploy status`) nor the declared servers
    (`uqs target list`). `*` marks each server's default: its latest successful
    deployment, which `uqs --target <server>` and `uqs target shell` use."""
    root = repo_root()
    try:
        entries = history.read(root)
    except DeployError as exc:
        _die(UqsError(str(exc)))
    defaults = history.defaults(root)
    found = [
        (i, e)
        for i, e in enumerate(entries)
        if target is None
        or target in (e.get("target"), e.get("ssh"), history.server_of(str(e.get("ssh"))))
        or _same_host(target, e.get("ssh"))
    ]
    rows = [
        {"default": i in defaults, **{k: e.get(k) for k in _KEYS}}
        for i, e in reversed(found[len(found) - limit :])
    ]
    try:
        rows = _sorted_items(rows, sort, reverse, (*_KEYS, "default"), _TITLES)
    except UqsError as exc:
        _die(exc)
    if target is not None and not found:
        _unmatched(root, target, entries)
    _export(rows, export)
    if as_json:
        # the time ISO-8601 with its offset, as every document's (#1882)
        emit({"deployments": [r | {"at": timestamp(r["at"], naive="utc")} for r in rows]})
        return
    if not rows:
        console.print(f"no deployments recorded in {history.history_path(root)}", markup=False)
        return
    table = Table("", "when", "target", "server", "dest", "release", "profile", "status")
    for r in rows:
        # what the history holds is printed literally: a `[core]` profile is no markup
        status = escape(str(r.get("status")))
        if status == "failed":
            status = f"[red]failed[/] at {escape(str(r.get('stage')))}"
        cells = (str(r.get(k) or "") for k in ("at", "target", "ssh", "dest", "release", "profile"))
        table.add_row("*" if r["default"] else "", *(escape(c) for c in cells), status)
    _show(table, interactive)


def _same_host(target: str, ssh: object) -> bool:
    """TARGET names the machine and port `ssh` reaches, however spelled: case and login
    aside (#726). Two ports on one host are two servers."""
    want = inspection.host_of(target)
    return want is not None and want == inspection.host_of(ssh) and _port(target) == _port(ssh)


def _port(ssh: object) -> int:
    """The ssh port a destination names: 22 when it names none (or none that parses)."""
    text = str(ssh).strip()
    try:
        return urlsplit(text if "://" in text else f"ssh://{text}").port or 22
    except ValueError:
        return 22


def _unmatched(root, target: str, entries: list[dict]) -> None:
    """A TARGET that matched nothing: a declared target or a recorded server with no
    deployment yet is said so; any other word is refused, naming what there is, rather
    than read as an empty history."""
    try:
        declared = set(targets.read(root))
    except UqsError, DeployError:  # an unreadable declaration declares nothing here
        declared = set()
    if target in declared:
        return
    servers = {str(e.get("target")) for e in entries if e.get("target")}
    servers |= {history.server_of(str(e.get("ssh"))) for e in entries if e.get("ssh")}
    known = ", ".join(sorted(declared | servers)) or "none"
    _die(
        UqsError(
            f"{target!r} is no target or server any recorded deployment went to - "
            f"the known ones: {known}"
        )
    )
