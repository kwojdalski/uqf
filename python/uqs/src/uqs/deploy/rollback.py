"""`uqs deploy rollback`: put a server back on an earlier release, on purpose (#865).

A push rolls back by itself when a stage fails before activation. Once a
release HAS activated there was no way back but symlinks and restarts by hand
- for a wrong number found an hour later, say. This is that way back, built
from the same stages a push uses:

  1. the lock, as a push takes it;
  2. what `current` names, and which release to return to: --release, else the
     one `current`'s own deploy-report.json says it replaced
     (`previous_release`) - recorded by the push that activated it, so this
     never guesses from directory order;
  3. stop `current`'s processes - the profile and sidecar processes its
     report lists - from its own release;
  4. start the target's, from the TARGET's release, with its own deploy.env;
  5. the target's own verifier must pass (verify_command, which also reads a
     release from before `uqs deploy verify` existed);
  6. `current` moves to the target in one rename.

If the target fails to start or verify, its processes are stopped, `current`'s
are started again and verified, and `current` never moves: the server ends
where it began. So does an interruption - Ctrl-C in the verify wait, say -
before `current` moves, and the interruption then goes on, as a push's does
(#1664, #2175); one while `current` moves leaves the verified target running
and says what `current` names. Nothing is deleted - the release rolled back from stays in
releases/, so a push of the same artifact is refused and a rollback with
--release can return to it. Once `current` moves, the target's report records
the release it replaced: the one rolled back from, which status shows as the
previous release, prune keeps, and a second rollback returns to.

When the connection drops as `current` moves, `current` is read back, as a push
does: a move that landed is a rollback that is done. When even that cannot be
read, the target's report still says so (UNCONFIRMED), and the same command
again finishes that rollback rather than returning to the release just left.
"""

from __future__ import annotations

import json
from collections.abc import Callable
from datetime import UTC, datetime

from uqs.deploy import previous as previous_release
from uqs.deploy import report as deploy_report
from uqs.deploy.config import (
    REPLACE_PY,
    REPORT,
    UNREADABLE_REPORT,
    Config,
    DeployError,
    redact,
    shared_config_lines,
)
from uqs.deploy.lock import LockLost
from uqs.deploy.remote import Transport, document, q
from uqs.deploy.selection import Selection
from uqs.deploy.stages import Deployment
from uqs.logger import get_logger

log = get_logger()

#: In the report of a release a rollback made `current`, until the rollback saw it
#: happen: the connection dropped at the move, say, and `current` could not be read back.
UNCONFIRMED = "rollback_unconfirmed"


def _report(dep: Deployment, release: str) -> dict:
    out = dep.run(
        "inspect",
        f"reading release {release}'s report",
        f"cat {q(dep.releases)}/{q(release)}/{REPORT}",
    )
    try:
        report = deploy_report.read(document(out))
        if not all(isinstance(p, dict) and "process" in p for p in report["processes"]):
            raise KeyError("process")  # a report naming no process for one is unreadable
        return {
            **report,
            "profile": report["profile"],
            "extra_processes": list(report.get("extra_processes", [])),
            "start_env": deploy_report.start_env(report),
        }
    except UNREADABLE_REPORT:
        raise DeployError(
            "rollback", f"release {release} has no readable {REPORT} to say what it runs"
        ) from None


def _started(report: dict) -> list[str]:
    """What a release's start ran: report.started, the one reading a push's
    stop of the previous release uses too (#3179, #3252)."""
    return deploy_report.started(report)


def _record(
    dep: Deployment, target: str, then: dict, current: str, confirmed: bool = False
) -> None:
    """The target's report says it now replaced `current` (#3252): so status
    names `current` as previous, prune keeps it, and a second rollback returns
    to it rather than further back. Written before `current` moves, so
    an interruption between the two cannot leave a moved `current` with no
    record (prune --keep 0 would delete the replaced release). A failed write
    is logged: the verified target is still activated.

    Until it is `confirmed`, once this side has seen the move end, the report holds
    UNCONFIRMED: `_plan` says what that is for."""
    body = {k: v for k, v in then.items() if k not in ("start_env", UNCONFIRMED)}
    if not confirmed:
        body[UNCONFIRMED] = True
    at = datetime.now(UTC).isoformat(timespec="seconds")
    body.update(previous_release=current, rolled_back_from=current, rolled_back_at=at)
    path = f"{dep.releases}/{target}"
    try:
        dep.run(
            "rollback",
            "recording the rollback in the target's report",
            f"cat > {q(path)}/{REPORT}.new <<'DEPLOYREPORT'",
            json.dumps(body, indent=2),
            "DEPLOYREPORT",
            # the report's time stays its push's: status ranks the last push by it,
            # and a rollback is not one - a later failed push must stay last (#3403)
            f"touch -r {q(path)}/{REPORT} {q(path)}/{REPORT}.new 2>/dev/null || true",
            f"python3 -c {q(REPLACE_PY)} {q(path)}/{REPORT}.new {q(path)}/{REPORT}",
        )
    except DeployError as exc:
        log.warning("could not record the rollback in {}'s report: {}", target, redact(str(exc)))


def _current(dep: Deployment) -> str:
    """The release `current` names, read under the lock; "" when none."""
    out = dep.run(
        "inspect",
        "reading what current names",
        f'if [ -L {q(dep.current)} ]; then basename "$(readlink {q(dep.current)})"; fi',
    )
    return out.strip().splitlines()[-1] if out.strip() else ""


def read_current(dep: Deployment) -> str | None:
    """The release `current` names now ("" none), or None when it cannot be read back."""
    try:
        return _current(dep)
    except DeployError:
        return None


def _start_and_verify(dep: Deployment, release: str, report: dict, what: str) -> dict:
    """A start that fails is a failed verification, not an escape: the caller
    must still stop what it part-started and restore `current` (#1541)."""
    path = f"{dep.releases}/{release}"
    try:
        dep.uqs(
            path, "rollback", f"starting {what}", "start", "--profile", report["profile"],
            *report["extra_processes"], env=report["start_env"],
        )  # fmt: skip
        dep.beat()
        return dep.verify(
            path, report["profile"], "rollback", Selection(processes=report["extra_processes"])
        )
    except LockLost:
        raise
    except DeployError as exc:
        if (doubt := dep.locker.in_doubt) is not None and doubt.destructive:
            raise  # a start still running on the server: restoring would race it (#2979, W6)
        return {"passed": False, "reason": str(exc)}


def _plan(dep: Deployment, cfg: Config, to: str | None) -> tuple[dict, dict, dict]:
    """(what a rollback would stop and start, current's report, the target's):
    read from the server, changing nothing.

    A `current` whose report is UNCONFIRMED is the last rollback's target, and nobody
    was told it got there: the same command again finishes that rollback - the plan is
    the one already carried out, and the target's report is `current`'s own - where it
    would otherwise return to the release just left (deploy2 #4)."""
    current = _current(dep)
    if not current:
        raise DeployError("rollback", f"{cfg.dest} has no current release to roll back from")
    now = _report(dep, current)
    left = now.get("rolled_back_from")
    if now.get(UNCONFIRMED) and left and to in (None, current):
        start = {"profile": now["profile"], "extra_processes": now["extra_processes"]}
        return {"from": left, "to": current, "stop": [], "start": start}, now, now
    target = to or now.get("previous_release")
    if not target:
        raise DeployError(
            "rollback",
            f"release {current}'s report names no release it replaced - pass --release RELEASE",
        )
    if target == current:
        raise DeployError("rollback", f"{target} is already current")
    then = _report(dep, target)
    was = now.get("previous_release") == target or previous_release.replaced(dep, target)
    seen = deploy_report.settled(then, current=False, replaced=was)
    if then.get("status") == "deployed" and seen["status"] != "deployed":
        # it passed every check its push had, so it is returned to: only the move is unproven,
        # and the report that proved it may have been pruned
        log.warning("nothing on the server shows that release {} was ever current", target)
    else:
        then = seen
    if then.get("status") != "deployed":
        # a release whose own push failed (smoke, HDB check, prepare) or never
        # finished: starting it would skip the gates that push refused it on (#3392)
        how = f"status {then.get('status') or 'unrecorded'}"
        if then.get("stage"):
            how += f" at {then['stage']}"
        raise DeployError(
            "rollback",
            f"release {target} was never deployed ({how}), so it is not rolled back to - "
            "push it again to put it through its checks",
        )
    plan = {
        "from": current,
        "to": target,
        "stop": _started(now),
        "start": {"profile": then["profile"], "extra_processes": then["extra_processes"]},
    }
    return plan, now, then


def rollback(
    cfg: Config,
    remote: Transport,
    *,
    to: str | None = None,
    dry_run: bool = False,
    on_done: Callable[[dict], None] | None = None,
) -> tuple[int, dict]:
    """Move the server at cfg.ssh:cfg.dest back to an earlier release.
    Returns (0 when the target is running, verified and `current`, else 1;
    what happened, as the command's document - its verdict under `rollback`:
    planned, done or failed). Printed by the command, never here (#2125).
    `on_done` is handed that document once `current` names the target, for the
    history: an interruption after that goes on to the caller, the rollback done."""
    dep = Deployment(cfg, remote)
    dep.check_sudo()
    if dry_run:  # reads the lock, takes nothing: Deployment.read_lock says why
        dep.read_lock("rollback")
        plan, now, then = _plan(dep, cfg, to)
        if then is now:
            return 0, {"ok": True, "rollback": "done", **plan, "current": plan["to"]}
        return 0, {"ok": True, "rollback": "planned", **plan}
    dep.take_lock("rollback")
    # How far it got, for an interruption: "stop" once current's processes may
    # be going down, "start" once the target's may be coming up, "restore"
    # once current is being restored, "activate" once `current` may move.
    reached = ""
    done: dict | None = None  # the document, once `current` names the target
    try:
        plan, now, then = _plan(dep, cfg, to)
        current, target = plan["from"], plan["to"]
        landed = {"ok": True, "rollback": "done", **plan, "current": target}
        if then is now:
            log.warning("the last rollback already made {} current, and never saw it happen: "
                        "nothing is stopped or started", target)  # fmt: skip
            done = landed
            _record(dep, target, now, current, confirmed=True)
            return 0, done
        log.info("stopping release {}'s processes", current)
        reached = "stop"  # before it: a stop that fails part-way took some down
        dep.uqs(f"{dep.releases}/{current}", "rollback", "stopping the current processes",
                "stop", *_started(now))  # fmt: skip
        dep.beat()
        log.info("starting release {}'s profile {}", target, then["profile"])
        reached = "start"
        # as a push links them: a target pushed before shared/config held a file kept a plain
        # copy, so an edit made since was not in effect and `config set` wrote past the shared one
        links = shared_config_lines(dep.shared_config, f"{dep.releases}/{current}")
        dep.run("rollback", "linking the shared configuration",
                f"cd {q(f'{dep.releases}/{target}')}", *links)  # fmt: skip
        result = _start_and_verify(dep, target, then, f"release {target}")
        dep.beat()
        if not result.get("passed"):
            reason = result.get("reason") or "verification failed"
            log.error(
                "release {} did not start or verify: {}; restoring {}", target, reason, current
            )
            reached = "restore"
            outcome = _restore(dep, plan, now, then, stop_target=True)
            failed = {"rollback": "failed", **plan, "reason": reason, "current": current}
            return 1, {"ok": False, **failed, "restore": outcome}
        reached = "activate"
        _record(dep, target, then, current)  # before `current` moves, as a push's report is
        dep.activate(target)
        done = landed
        _record(dep, target, then, current, confirmed=True)
        return 0, done
    except BaseException as exc:
        # the answer was lost, or the wait interrupted, not the move: read back, as a push
        # does (W5). The report stays UNCONFIRMED: this command repeated changes nothing
        if reached == "activate" and not isinstance(exc, LockLost):
            if done or read_current(dep) == target:
                done = landed
                log.warning("{}, but current names {}: the rollback is done",
                            str(exc) or "interrupted", target)  # fmt: skip
                if isinstance(exc, DeployError):
                    return 0, done
                raise
        # A stop that failed, or Ctrl-C in the target's verify wait: the same
        # restore a target that fails to verify gets, then the exception goes
        # on to the caller - as a push does (#1664, #2175).
        # Not once the lock is another run's: restoring would act beside it (#2978).
        # Nor restoring over a stop or start that may still be running on the
        # server: it would race it. The lock is kept, and the operator told (#2979).
        doubt = dep.locker.in_doubt
        if reached in ("stop", "start") and doubt is not None and doubt.destructive:
            log.error("rollback NOT restored: {}", doubt.not_rolled_back())
        elif reached and not isinstance(exc, LockLost):
            _recover(dep, plan, now, then, reached, exc)
        raise
    finally:
        try:
            dep.release_lock()
        except KeyboardInterrupt:
            if done:
                log.warning("interrupted, but the rollback is done: current names {}", target)
            raise
        finally:
            if done and on_done:
                on_done(done)


def _restore(dep: Deployment, plan: dict, now: dict, then: dict, *, stop_target: bool) -> str:
    """Stop what the target started (when it was started), then start and
    verify `current`'s release again: "restored" or "NOT restored - ..."."""
    current, target = plan["from"], plan["to"]
    if stop_target:
        try:
            dep.uqs(f"{dep.releases}/{target}", "rollback", "stopping the target's processes",
                    "stop", *_started(then))  # fmt: skip
        except LockLost:
            raise
        except DeployError as exc:
            if (doubt := dep.locker.in_doubt) is not None and doubt.destructive:
                raise  # that stop may still run: starting beside it would race it (W6)
            log.error("stopping release {}'s processes failed: {}; restoring anyway", target,
                      redact(str(exc)))  # fmt: skip
        dep.beat()
    restored = _start_and_verify(dep, current, now, f"release {current} again")
    return "restored" if restored.get("passed") else "NOT restored - check by hand"


def _recover(dep, plan, now, then, reached: str, exc: BaseException) -> None:
    """After `exc` at `reached`: leave a running release, or say exactly why
    there is none. Logged, since the exception - not a document - goes on."""
    current, target = plan["from"], plan["to"]
    what = "FAILED" if isinstance(exc, DeployError) else "INTERRUPTED"
    why = redact(": ".join(filter(None, (type(exc).__name__, str(exc)))))
    lost = (f"current still names {current}, but neither release may be running - "
            "check by hand")  # fmt: skip
    if reached == "restore":  # a second Ctrl-C, while current was being restored
        log.error("rollback {} ({}) while restoring release {}: {}", what, why, current, lost)
        return
    if reached == "activate":
        # The target is up and verified: undoing it now would trade a running
        # release for a guess. Say what `current` names, read back.
        try:
            names = _current(dep) or "nothing"
        except Exception:  # noqa: BLE001 - the original exception is what goes on
            names = f"{current} or {target} (it could not be read back)"
        log.error("rollback {} ({}) while moving current: release {}'s processes are running "
                  "and verified; current names {} - the same command again finishes it", what,
                  why, target, names)  # fmt: skip
        return
    doing = f"stopping release {current}" if reached == "stop" else f"starting release {target}"
    log.error("rollback {} ({}) while {}: restoring release {}", what, why, doing, current)
    try:
        outcome = _restore(dep, plan, now, then, stop_target=reached == "start")
    except BaseException:
        log.error("rollback interrupted again while restoring release {}: {}", current, lost)
        raise
    if outcome == "restored":
        log.error("release {} restored - the server is where it began; current still names {}",
                  current, current)  # fmt: skip
    else:
        log.error("release {} NOT restored: {}", current, lost)


def render(doc: dict) -> str:
    """A rollback's document for a terminal."""
    start = doc["start"]
    extra = start["extra_processes"]
    starts = f"profile {start['profile']}" + (f" and {', '.join(extra)}" if extra else "")
    stops = ", ".join(doc["stop"]) or "nothing"
    verdict = doc["rollback"]
    if verdict == "planned":
        return f"would roll back from {doc['from']} to {doc['to']}: stop {stops}; start {starts}"
    if verdict == "done":
        return f"rolled back from {doc['from']} to {doc['to']} ({starts}); current is {doc['to']}"
    return (
        f"rollback from {doc['from']} to {doc['to']} FAILED: {redact(str(doc['reason']))}; "
        f"release {doc['current']} {doc['restore']}"
    )
