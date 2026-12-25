"""What `uqs deploy rollback` leaves in its target's report, and the one thing it
reads back from there: a rollback whose operator was never told it landed.

Each rollback has an id, its `rolled_back_at`. Before `current` moves, the
target's report takes the id, the release it replaces, and the id again as
UNCONFIRMED; once this side has seen the move, a second write drops that. So a
`current` whose report is still UNCONFIRMED was moved to by a rollback that was
killed, interrupted, or could not read `current` back - and its operator runs the
same command again. Rolling back from there would return to the release he just
left (deploy2 #4), so `finish` checks the processes and says it is done.

An operator who WAS told is asking for a new rollback. The second write can fail
after he was, so this machine's history has the last word (`Told`): it records
each rollback's id, and whether its outcome was given."""

from __future__ import annotations

import json
from collections.abc import Callable
from datetime import UTC, datetime

from uqs.deploy.config import REPLACE_PY, REPORT, DeployError, redact
from uqs.deploy.remote import q
from uqs.deploy.selection import Selection
from uqs.deploy.stages import Deployment
from uqs.logger import get_logger

log = get_logger()

#: In the report of a rollback's target: the id of the rollback nobody saw land. One
#: that is not the report's own `rolled_back_at` is an older rollback's, carried along by
#: a uqs from before the key, and says nothing.
UNCONFIRMED = "rollback_unconfirmed"

#: Whether a rollback's operator was given its outcome, by its id; None when this
#: machine did not run it (history.rollback_told).
Told = Callable[[str], bool | None]


def begun(then: dict, current: str) -> dict:
    """The target's report `then`, saying it now replaced `current`, unconfirmed."""
    at = datetime.now(UTC).isoformat(timespec="milliseconds")
    body = {k: v for k, v in then.items() if k != "start_env"}
    body.update(previous_release=current, rolled_back_from=current, rolled_back_at=at)
    return {**body, UNCONFIRMED: at}


def write(dep: Deployment, target: str, body: dict) -> bool:
    """The target's report says it now replaced `current` (#3252): so status
    names `current` as previous, prune keeps it, and a second rollback returns
    to it rather than further back. Written before `current` moves, so
    an interruption between the two cannot leave a moved `current` with no
    record (prune --keep 0 would delete the replaced release). A failed write
    is logged, and False: the verified target is still activated."""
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
        return False
    return True


def confirm(dep: Deployment, target: str, body: dict) -> bool:
    """Drop UNCONFIRMED from the target's report; whether that was written."""
    return write(
        dep, target, {k: v for k, v in body.items() if k not in ("start_env", UNCONFIRMED)}
    )


def unfinished(now: dict, told: Told) -> bool:
    """Whether `current`, whose report is `now`, was moved to by a rollback whose
    operator was not given the outcome."""
    at = now.get("rolled_back_at")
    if not at or not now.get("rolled_back_from"):
        return False
    known = told(at)
    return now.get(UNCONFIRMED) == at if known is None else not known


def finish(dep: Deployment, plan: dict, now: dict) -> dict:
    """The document of a repeated rollback whose move had landed: done only when the
    release's processes still pass its verifier. Nothing is stopped, started or moved -
    starting them, or leaving the release, is the operator's to ask for."""
    left, target = plan["from"], plan["to"]
    try:
        sel = Selection(processes=now["extra_processes"])
        result = dep.verify(f"{dep.releases}/{target}", now["profile"], "rollback", sel)
    except DeployError as exc:
        result = {"passed": False, "reason": str(exc)}
    if result.get("passed"):
        done = confirm(dep, target, now)
        return {"ok": True, "rollback": "done", **plan, "current": target, "confirmed": done}
    reason = result.get("reason") or "verification failed"
    return {
        "ok": False, "rollback": "failed", **plan, "current": target,
        "reason": f"the last rollback made {target} current, but it does not verify: {reason}",
        "restore": f"is left as it is - `uqs deploy rollback --release {left}` returns to {left}",
    }  # fmt: skip


def render(doc: dict) -> str:
    """A rollback's document for a terminal."""
    start = doc["start"]
    extra = start["extra_processes"]
    starts = f"profile {start['profile']}" + (f" and {', '.join(extra)}" if extra else "")
    stops = ", ".join(doc["stop"]) or "nothing"
    verdict = doc["rollback"]
    if verdict == "planned" and not doc["moves"]:
        return (
            f"release {doc['to']} is current since the last rollback, from {doc['from']}, whose "
            "outcome was not seen: would check its processes, and stop, start and move nothing"
        )
    if verdict == "planned":
        return f"would roll back from {doc['from']} to {doc['to']}: stop {stops}; start {starts}"
    if verdict == "done" and not doc["moves"]:
        said = (
            f"nothing moved: the last rollback, from {doc['from']}, already made {doc['to']} "
            f"current, and its processes verify ({starts}); run it again to return to {doc['from']}"
        )
    elif verdict == "done":
        said = f"rolled back from {doc['from']} to {doc['to']} ({starts}); current is {doc['to']}"
    else:
        return (
            f"rollback from {doc['from']} to {doc['to']} FAILED: {redact(str(doc['reason']))}; "
            f"release {doc['current']} {doc['restore']}"
        )
    if not doc["confirmed"]:
        said += (
            f"; its report on the server could not be marked so - from another machine, name the "
            f"release to roll back again: `--release {doc['from']}`"
        )
    return said
