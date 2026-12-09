"""`uqs job backfill --no-lock [--reason TEXT]`: one run without its locks.

Locking is the default and stays it. This lifts, for the one run that asks, the
worker's instance lock, the HDB write coordinator (claims, exclusive holds, the
sym mutex) and, for an attached backfill, the attachment's file lock. It is
carried to the q process as `-no_lock` and, when a reason was given,
`-lock_reason` (hex, because the start line goes through a shell):
`.qetl.io.use_no_lock` reads them. The reason is optional; what is always
recorded is that the run was unlocked.

What it lifts is never saved: nothing here writes a config, so the next run is
locked again. Where it is recorded: the warning at the start, the plan's
`locks` line, the attached run's backfill_overrides.jsonl (an `override`
entry named `no-lock`), and for a run in a stack the runtime's
start_overrides.jsonl.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any

from uqs.logger import get_logger
from uqs.paths import UqsPaths
from uqs.stack import prerequisites

log = get_logger()

#: The name the run is recorded under, beside `eod-fence` and `any-writer`.
NAME = "no-lock"
#: What it risks, said once in help, the warning and the record.
RISK = "a run writing alongside compression, end of day or another writer can corrupt a partition"
#: What a run without locks is told to skip, for the record's `effect`.
EFFECT = (
    "the worker's instance lock, the HDB write coordinator (claims, exclusive holds, sym mutex) "
    "and, for an attached backfill, the attachment's file lock are not taken for this run"
)


@dataclass(frozen=True)
class NoLock:
    """A run's request to go without locks; `reason` is None when none was given."""

    reason: str | None = None

    @property
    def text(self) -> str:
        """`locks lifted for this run`, with `: <reason>` when there is one: q's warning too."""
        return "locks lifted for this run" + (f": {self.reason}" if self.reason else "")


def requested(no_lock: bool, reason: str | None) -> NoLock | None:
    """The request the options make: None for a locked run. A blank reason is none."""
    if not no_lock:
        return None
    return NoLock((reason or "").strip() or None)


def reason_for_overrides(
    request: NoLock | None, overrides: list[str] | None, reason: str | None
) -> str | None:
    """What `--reason` means to the `--override`s: it is theirs when any is given, and otherwise
    - `--no-lock` alone - it is the lock's, so the overrides' own check (a reason with no
    override) is not tripped by it."""
    return reason if overrides or request is None else None


def flags(request: NoLock | None) -> list[str]:
    """The q process's flags for `request`: none for a locked run."""
    if request is None:
        return []
    out = ["-no_lock"]
    if request.reason:
        out += ["-lock_reason", request.reason.encode().hex()]
    return out


def warn(request: NoLock | None, where: str, command: str = "uqs job backfill") -> None:
    """Say, once, that this command's run goes without locks."""
    if request is not None:
        log.warning("{}: {} ({}). Risk: {}", command, request.text, where, RISK)


def plan_line(plan: dict[str, Any]) -> list[str]:
    """The plan's line for a run without locks (render): none for a locked one."""
    lifted = plan.get("locks")
    if not lifted or not lifted.get("lifted"):
        return []
    why = lifted.get("reason")
    return [
        f"  LOCKS         lifted for this run{f': {why}' if why else ' (no reason given)'}",
        f"                risk: {RISK}",
    ]


def annotate(plan: dict[str, Any], request: NoLock | None) -> dict[str, Any]:
    """`plan` with a `locks` entry when this run's locks are lifted, and why; a locked run's
    plan is left as it was."""
    if request is not None:
        plan["locks"] = {"lifted": True, "reason": request.reason}
    return plan


def audit_entry(
    request: NoLock, plan: dict[str, Any], *, run: str, mode: str, command: str, log_path: Any
) -> dict[str, Any]:
    """The `override` entry of a run without locks, in backfill_overrides.jsonl: the shape of
    backfill_audit.entries's, with no finding accepted - nothing was checked that it lifts."""
    import getpass  # noqa: PLC0415
    import socket  # noqa: PLC0415

    co = plan["coordination"]
    return {
        "at": datetime.now(UTC).isoformat(timespec="seconds"),
        "event": "override",
        "run": run,
        "mode": mode,
        "override": NAME,
        "reason": request.reason,
        "requested": True,
        "needed": True,
        "effect": EFFECT,
        "operator": getpass.getuser(),
        "host": socket.gethostname(),
        "command": command,
        "job": plan["job"],
        "destination": plan["destination"],
        "range_from": plan["range_from"],
        "range_to": plan["range_to"],
        "bounds": {
            "last_writable_date": co["last_writable_date"],
            "writes_stop_at": co["writes_stop_at"],
            "eod_fence_bypassed": co["eod_fence_bypassed"],
        },
        "accepted": [],
        "observed": [],
        "log": str(log_path),
    }


def record_start(paths: UqsPaths, request: NoLock, command: str, procs: str) -> None:
    """Append a stack run's use to start_overrides.jsonl, where `--override` uses are kept."""
    from uqs.stack import start_overrides  # noqa: PLC0415 - it imports nothing of ours

    entry = {
        "at": datetime.now(UTC).isoformat(timespec="seconds"),
        "override": "--no-lock",
        "risk": RISK,
        "reason": request.reason,
        "command": command,
        "processes": procs,
        "runtime": paths.runtime,
    }
    prerequisites.make_data_dir(paths)
    with (paths.torqdata / start_overrides.OVERRIDES_LOG).open("a") as fh:
        fh.write(json.dumps(entry) + "\n")
