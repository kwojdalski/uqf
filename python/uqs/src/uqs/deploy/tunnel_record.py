"""The record of each tunnel mapping's last successful check (#2030): what
`uqs target tunnel check` (deploy/tunnel_check.py) keeps, and what a plan
(deploy/tunnel_plan.py) reads to call a mapping verified, stale or unverified.

One JSON document beside the registry, `{"targets": {target: {process:
record}}}`, each record carrying the ssh destination it was proved on, so a
name reused for another server inherits nothing (#3252). A record follows its
target when it is renamed, and goes when it is removed (target_changes, #3251).
"""

from __future__ import annotations

import fcntl
import json
import os
from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from datetime import datetime
from pathlib import Path
from typing import Any

from uqs.deploy import target_changes, targets

#: The record of each mapping's last successful check, beside the registry.
CHECKS = "tunnel_checks.json"
CHECKS_ENV = "UQS_TUNNEL_CHECKS"


def checks_path(root: Path) -> Path:
    configured = os.environ.get(CHECKS_ENV, "").strip()
    if configured:
        return Path(configured).expanduser()
    return targets.declaration_path(root).with_name(CHECKS)


def read_checks(root: Path) -> dict[str, dict[str, dict[str, Any]]]:
    """target -> process -> its last successful check; none when unreadable -
    a lost record makes a mapping unverified, never a plan fail. A target
    entry or a process record that is not an object is dropped (#2064), and
    so is one kept before #2236, with no `reported_process` (#2723): `uqs
    target tunnel check` verifies that mapping again and records it anew."""
    path = checks_path(root)
    try:
        doc = json.loads(path.read_text())
    except OSError, ValueError:
        return {}
    found = doc.get("targets") if isinstance(doc, dict) else None
    if not isinstance(found, dict):
        return {}
    return {
        target: {
            proc: rec
            for proc, rec in records.items()
            if isinstance(rec, dict) and "reported_process" in rec
        }
        for target, records in found.items()
        if isinstance(records, dict)
    }


def record_checks(root: Path, target: str, succeeded: Mapping[str, dict[str, Any]]) -> None:
    """Keep each process's newest successful check; a failure changes nothing,
    so the last success stays visible beside it (`_updating` says how it is
    written)."""
    if not succeeded:
        return
    with _updating(root) as every:
        kept = every.setdefault(target, {})
        for proc, rec in succeeded.items():
            # the newest check, not the last to finish (#3252)
            old, new = checked_at(kept.get(proc)), checked_at(rec)
            if old is None or (new is not None and new >= old):
                kept[proc] = rec


def move_checks(root: Path, old: str, new: str | None) -> None:
    """Target `old`'s records kept under `new` (`uqs target rename`), or
    dropped with None (`uqs target remove`), so a name reused later starts
    unverified (#3251). Nothing is written when `old` has no record."""
    if old not in read_checks(root):
        return
    with _updating(root) as every:
        records = every.pop(old, None)
        if new is not None and records is not None:
            every[new] = records


@contextmanager
def _updating(root: Path) -> Iterator[dict[str, dict[str, dict[str, Any]]]]:
    """The record to change in place, written back on exit: under an ``flock``
    beside the file it lands in, so a check from the frontend and one from
    `uqs target tunnel check` at the same moment each keep the other's targets
    (#2063) - one lock even where worktrees share the record through a
    symlink (#3251) - and through a temp file and one rename, so a reader
    never sees half of it. A write that fails raises, and leaves the record."""
    path = checks_path(root)
    with target_changes.lock_beside(path).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            every = read_checks(root)
            yield every
            text = json.dumps({"targets": every}, indent=2, sort_keys=True) + "\n"
            target_changes.write_atomically(path, text)
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def same_server(last: object, ssh: str) -> bool:
    """Whether the record `last` proved a mapping on the server `ssh` reaches: a name
    reused for another server inherits no record of the old one (#3252)."""
    return isinstance(last, Mapping) and last.get("ssh", ssh) == ssh  # none kept: stale in 1h


def checked_at(last: object) -> datetime | None:
    """When the record `last` says its check ran - an aware datetime - or
    None when it is not a record, has no `at`, or one without a zone, which
    cannot be compared with now (#2064)."""
    if not isinstance(last, Mapping) or not isinstance(last.get("at"), str):
        return None
    try:
        at = datetime.fromisoformat(last["at"])
    except ValueError:
        return None
    return at if at.utcoffset() is not None else None
