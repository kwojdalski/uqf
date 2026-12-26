"""The waivers of a write into an attachment's HDB, through the write (#3065).

`uqs data check --apply` and `uqs data alter` take `--override ID --reason TEXT` (and data
check `--skip-eod-fence`) for the guardrails attach/hdb_write_policy.py marks waivable,
read by safety.given as every command's are. This is what hdb_scope does with them: refuse
them where nothing checks what they lift (`--hdb`, this runtime's HDB, a target), say each
one when it is given and each finding it lifts, run the writer checks with them, record them
in the destination's override log before the write - an unrecorded waiver writes nothing -
and the result's `overrides`, in an attached backfill's words.
"""

from __future__ import annotations

from datetime import UTC, datetime
from typing import TYPE_CHECKING, Any

from uqs.attach import backfill_audit, hdb_where, service
from uqs.attach import hdb_write_policy as policy
from uqs.attach.backfill import state_dir_of
from uqs.attach.backfill_policy import override_lines
from uqs.cli.common.shared import _paths
from uqs.logger import get_logger
from uqs.paths import UqsError
from uqs.stack.hdb_alter import Request

if TYPE_CHECKING:
    from uqs.cli.data.hdb_scope import Handle

log = get_logger()


def names(waived: dict[str, str]) -> str:
    """The waivers given, as `--override` spells them."""
    return ", ".join(f"--override {code}" for code in sorted(waived))


def refuse_without_attachment(waived: dict[str, str]) -> None:
    """A waiver names a check only a write through --attachment makes: elsewhere there is
    nothing it could lift, so it is refused rather than ignored."""
    raise UqsError(
        f"{names(waived)}: only a write into an attachment's HDB (--attachment) runs the checks "
        "a waiver lifts - --hdb DIR and this runtime's own HDB check no writer at all"
    )


def announce(handle: Handle, *, writes: bool) -> None:
    """Warn once that waivers were given, and about each finding resolving lifted."""
    if not handle.waived:
        return
    reasons = "; ".join(sorted(set(handle.waived.values())))
    if not writes:
        log.warning(
            "{}: `uqs {}` without --apply writes nothing and checks nothing a waiver lifts - "
            "reason: {}", names(handle.waived), handle.command, reasons,
        )  # fmt: skip
        return
    log.warning(
        "{}: accepted for this `uqs {}` into attachment {}; every other check still refuses - "
        "reason: {}", names(handle.waived), handle.command,
        handle.where.att.name if handle.where else "?", reasons,
    )  # fmt: skip
    _warn_lifted(handle, handle.accepted)


def _warn_lifted(handle: Handle, accepted: list) -> None:
    for f in accepted:
        effect = policy.EFFECTS[f.code]
        log.warning("ACCEPTED RISK ({}, waived): {} - {}", f.code, f.message, effect)


def writers(handle: Handle) -> None:
    """The writer checks, with the waivers: what they lift is kept, beside what resolving
    lifted, and said - the check before the question and the one under the lock alike."""
    assert handle.where is not None
    lifted = hdb_where.refuse_running_writers(
        handle.where,
        service.ipc_for(handle.where.att),
        waived=handle.waived,
        command=handle.command,
        paths=_paths(),
    )
    new = [f for f in lifted if f.message not in {a.message for a in handle.accepted}]
    _warn_lifted(handle, new)
    handle.accepted = [*handle.where.accepted, *lifted]


def overrides(handle: Handle) -> list[dict[str, Any]]:
    """The result's `overrides`: one per waiver given, needed or not."""
    return policy.overrides_of(handle.waived, handle.accepted)


def json_fields(handle: Handle) -> dict[str, Any]:
    """What a --json document adds: the waivers, and where the write recorded them."""
    return {
        "overrides": overrides(handle),
        "overrides_log": str(handle.overrides_log) if handle.overrides_log else None,
    }


def lines(handle: Handle) -> list[str]:
    """Each waiver and what it lifted, as a person reads it - accepted, never passing."""
    out = override_lines({"overrides": overrides(handle)})
    if handle.overrides_log:
        out.append(f"  recorded in   {handle.overrides_log}")
    return out


def record(handle: Handle, req: Request) -> str:
    """Record the waivers before the write, in the destination's override log: the run's
    id, '' with none to record. A record that cannot be written refuses the write."""
    if not handle.waived:
        return ""
    assert handle.where is not None
    run = f"{handle.command.replace(' ', '-')}-{datetime.now(UTC):%Y%m%dT%H%M%S%fZ}"
    entries = backfill_audit.hdb_write_entries(
        run=run,
        command=handle.command,
        attachment=handle.where.att.name,
        hdb=handle.hdb,
        table=req.table,
        operation=req.operation,
        overrides=overrides(handle),
    )
    handle.overrides_log = backfill_audit.record(
        state_dir_of(handle.paths, handle.where.att.name), entries
    )
    return run


def outcome(handle: Handle, run: str, result: dict[str, Any]) -> None:
    """Append what the write came to, after its override entries."""
    if run:
        error = {"error": result["error"]} if result.get("error") else {}
        backfill_audit.outcome(
            handle.overrides_log, run, outcome=result.get("status") or "failed",
            partitions=result.get("partitions_touched") or [], **error,
        )  # fmt: skip
