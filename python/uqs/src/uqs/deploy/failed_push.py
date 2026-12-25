"""The rollback a push makes of itself when a stage fails or is interrupted: what
the new release started is stopped, and the previous release brought back.
`uqs deploy rollback` - on purpose, later - is rollback.py's."""

from __future__ import annotations

from uqs.deploy import left_running
from uqs.deploy.config import DeployError
from uqs.deploy.lock import LockLost
from uqs.deploy.selection import Selection
from uqs.logger import get_logger

log = get_logger()


def rollback_failed_push(dep, release, started, stopped_previous, previous, prev) -> str:
    """Stop what the failed release started, and bring the previous one back:
    its profile and the sidecar processes it ran beside it (`prev`). It beats
    between steps, as the push does, so a slow rollback never looks dead - and
    stops where it is if the lock turns out to be another run's (#2978) - and
    does not start over a fenced step still in doubt on the server (#2979)."""
    doubt = dep.locker.in_doubt
    if doubt is not None and doubt.destructive:
        said = _in_doubt(dep, doubt, release, previous)
        log.error("NOT ROLLED BACK: {}", said)
        return said + (f"; current still names {previous}" if previous else "")
    notes: list[str] = []
    try:
        _rolling_back(dep, release, started, stopped_previous, previous, prev, notes)
    except LockLost as exc:
        notes.append(f"STOPPED rolling back: {exc}")
    return "; ".join(notes) or "nothing to roll back"


def _in_doubt(dep, doubt, release, previous) -> str:
    """Why nothing is rolled back over `doubt`, and what to do once that step has ended.
    With no previous release there is no `current` for `uqs deploy status` or `uqs
    --target` to act on, and the next push finds its ports taken: the release is named,
    with the command that stops it (deploy2 #6)."""
    if previous or not release:
        return doubt.not_rolled_back()
    names = [*dict.fromkeys([*(dep.members or []), *dep.selection.processes])]
    stop = left_running.stop_command(dep, release, names)
    # the step may have been the move of `current`, landing after it was read back: the
    # command stops nothing then
    return doubt.not_rolled_back(
        "unless `uqs deploy status` shows the release as current, stop what it started, "
        f"then push again: {stop}"
    )


def _racing(dep, release, previous) -> str:
    """Why a rollback must not go on: a step that moves processes may still be running (#2979)."""
    doubt = dep.locker.in_doubt
    racing = doubt is not None and doubt.destructive
    return _in_doubt(dep, doubt, release, previous) if racing else ""


def _rolling_back(dep, release, started, stopped_previous, previous, prev, notes) -> None:
    prev_profile, prev_extra, prev_env = prev
    if started and release:
        try:
            dep.uqs(release, "rollback", "stopping the new processes", "stop",
                    *dict.fromkeys([*dep.members, *dep.selection.processes]))  # fmt: skip
            notes.append("stopped the new release's processes")
        except LockLost:
            raise
        except DeployError as exc:
            notes.append(f"FAILED to stop the new release's processes: {exc}")
            # that stop may still run: a restart would race it (W7)
            if racing := _racing(dep, release, previous):
                notes.append(racing)
                return
        dep.beat()
    if stopped_previous and previous and prev_profile:
        prev_release = f"{dep.releases}/{previous}"
        try:
            dep.uqs(
                prev_release,
                "rollback",
                "restarting the previous processes",
                "start",
                "--profile",
                prev_profile,
                *prev_extra,
                env=prev_env,  # the token of an override it was accepted under (#3179)
            )
        except LockLost:
            raise
        except DeployError as exc:
            notes.append(f"FAILED to restart release {previous}: {exc}")
        else:
            dep.beat()
            # A start command that returned is not a recovery: the previous
            # release's own verifier, with its own deploy.env, must pass.
            try:
                sel = Selection(processes=prev_extra)
                result = dep.verify(prev_release, prev_profile, "rollback", sel)
            except DeployError as exc:
                result = {"passed": False, "reason": str(exc)}
            if result.get("passed"):
                notes.append(f"restarted and verified release {previous}'s profile {prev_profile}")
            else:
                notes.append(
                    f"FAILED to verify release {previous} after restarting {prev_profile}: "
                    + str(result.get("reason") or "verification failed")
                )
    if previous:
        notes.append(f"current still names {previous}")
