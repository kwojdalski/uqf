"""What a push replaces: the destination's `current`, read under the lock, and
what the release it names runs (#3179, DEPLOY-6).

A push with --restart stops the processes `current` runs and, when it fails,
starts them again. Both come from that release's deploy-report.json - the
profile, the extra processes and the start environment. A release adopted with
`uqs target adopt` (or copied by hand) has none: nothing records what it runs,
and an adopted source-mode release has no `.venv/bin/uqs` to stop it with. So a
push over it is refused under the lock, before anything is transferred, stopped
or started, naming the release and what to do. uqs never guesses a profile for
a release it did not push.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

from uqs.deploy import report as deploy_report
from uqs.deploy.config import REPORT, UNREADABLE_REPORT, DeployError
from uqs.deploy.remote import document, q

if TYPE_CHECKING:
    from uqs.deploy.server import Server


def processes(dep: Server, previous: str) -> tuple[str, list[str], list[str], dict[str, str]]:
    """(profile, what its start ran, its extra processes, the env its start
    needs), from the previous release's report - what to stop, as a rollback
    reads it too (report.started), and what to start it again with (#3179)."""
    out = dep.run(
        "restart",
        "reading the previous deployment's report",
        f"cat {q(dep.releases)}/{q(previous)}/{REPORT}",
    )
    try:
        prev = deploy_report.read(document(out))
        extra = list(prev.get("extra_processes", []))
        env = deploy_report.start_env(prev)
        return prev["profile"], deploy_report.started(prev), extra, env
    except UNREADABLE_REPORT:
        raise DeployError(
            "restart", f"release {previous} has no readable {REPORT} to say what it runs"
        ) from None


def replaced(dep: Server, release: str) -> bool:
    """Whether a report on the server names `release` as one it replaced or was rolled
    back from: proof that it was `current` once (report.settled)."""
    out = dep.run(
        "inspect",
        f"looking for a report that names release {release}",
        f"grep -lF -e {q(f'"previous_release": "{release}"')} "
        f"-e {q(f'"rolled_back_from": "{release}"')} "
        f"{q(dep.releases)}/*/{REPORT} 2>/dev/null || true",
    )
    return bool(out.strip())


def locked_state(dep: Server) -> dict[str, str]:
    """What the destination holds NOW, read under the lock.

    Preflight's reading is from before the lock: another deployment could
    have activated between the two, and acting on the stale `current`
    would stop and roll back the wrong release. So the decisions that
    depend on it are taken again from this - and a `current` with no
    report (an adopted release) is refused here, before anything changes.
    """
    out = dep.run(
        "lock",
        "reading the destination under the lock",
        f"if [ -L {q(dep.current)} ]; then "
        f'echo "current=$(basename "$(readlink {q(dep.current)})")"; '
        f"[ -r {q(dep.current)}/{REPORT} ] || echo current_unreported=yes; fi",
        f"if [ -e {q(dep.releases)}/{q(dep.release)} ]; then echo release_exists=yes; fi",
    )
    state = dict(line.split("=", 1) for line in out.splitlines() if "=" in line)
    if state.get("release_exists"):
        raise DeployError(
            "lock", f"release {dep.release} appeared on the server before the lock was taken"
        )
    if state.get("current") and not dep.cfg.restart:
        raise DeployError(
            "lock",
            f"{dep.cfg.dest} now runs release {state['current']} - pass --restart to replace it",
        )
    if state.get("current") and state.get("current_unreported"):
        raise DeployError("lock", unreported(dep.cfg.dest, state["current"]))
    return state


def unreported(dest: str, current: str) -> str:
    """Why a push over a release with no deploy report is refused, and what to do."""
    return (
        f"{dest} runs release {current}, which has no {REPORT} - it was adopted "
        "(`uqs target adopt`) or copied by hand, so nothing says which processes it runs: "
        "a push could not know what to stop, nor a failed push what to start again. "
        "Nothing was changed. Stop its processes yourself (`uqs --target NAME stop ...`), "
        f"remove the {dest}/current link, then push again"
    )
