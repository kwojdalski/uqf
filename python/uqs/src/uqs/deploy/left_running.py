"""Processes a push left up from a release that is not `current` - its start lost
the connection, or the push was killed there - named with the command that stops
them. `uqs --target NAME stop` cannot: it runs `current`'s uqs, and a first push
that ended so left none (deploy2 #6)."""

from __future__ import annotations

from typing import TYPE_CHECKING

from uqs.deploy import report as deploy_report
from uqs.deploy.config import REPORT, UNREADABLE_REPORT, DeployError
from uqs.deploy.remote import q

if TYPE_CHECKING:
    from uqs.deploy.stages import Deployment


def stop_command(dep: Deployment, release: str, processes: list[str]) -> str:
    """Where, as whom and what to run to stop `processes` from the release at path
    `release`, with its own uqs and deploy.env as the push started them."""
    user = dep.cfg.remote_user
    who = f" as {user} (`sudo -iu {user}`)" if user else ""
    names = " ".join(q(p) for p in processes)
    return (
        f"on {dep.cfg.ssh}{who}, "
        f"`(cd {q(release)} && . ./deploy.env && .venv/bin/uqs stop {names})`"
    )


def holding(dep: Deployment) -> str:
    """What a refusal for ports in use adds: each release a process runs from, or whose
    push never finished or could not stop it, and how to stop it. "" when there is
    none, or it cannot be read: the refusal stands without it."""
    from uqs.deploy.prune import listing  # prune imports stages, whose refusal this is
    from uqs.deploy.status import release_json

    said = ""
    try:
        found = listing(dep)
    except DeployError:
        return said
    for r in found["releases"]:
        name = r["release"]
        left = r["in_use"] or r["status"] == "running" or r["stop_failed"] or r["in_doubt"]
        if not left or name in (dep.release, found["current"]):
            continue
        try:
            procs = deploy_report.started(release_json(dep, name, REPORT) or {})
        except (DeployError, *UNREADABLE_REPORT):
            continue  # no report says what it started: a bare `uqs stop` stops everything
        stop = stop_command(dep, f"{dep.releases}/{name}", procs)
        said += (
            f". Release {name}, left by an earlier push and not current, may hold them: "
            f"stop it, then push again - {stop}"
        )
    return said
