"""What a write into an attachment's HDB refuses, and what may be waived (#3065).

`uqs data check --apply --attachment` and `uqs data alter --attachment` write an attached
stack's HDB, and hdb_where checks the attachment and its writers first: the attachment
verified and pinning its HDB, no attached backfill owning it, every wdb writing the HDB
answering with its clock, no end-of-day reload open, and its clock outside the end-of-day
fence. Each refusal is a guardrail here, with an id, a `POLICY` row saying whether it may ever
be waived and why, and - for the two that may - the same `--override ID --reason TEXT` an
attached backfill takes (cli/common/safety.given), warned about and recorded in the
destination's override log (backfill_audit.hdb_write_entries).

Waivable:

  * `eod-fence` - backfill_policy's own guardrail, the same finding fence() raises, waived by
    `data check` as by `job backfill`, with the same `--skip-eod-fence`. A fill only adds a
    table or a column a partition lacks; an end of day during it may reload readers part way
    or merge into a partition being filled - a risk, not a certainty. Never by `data alter`:
    a change of shape racing an end of day leaves partitions of two shapes, which q cannot
    load whole.
  * `unverified-attachment` - the attachment is planned, applied or rolled back, not
    verified. The write still goes only to the directory the attachment pins, and every
    writer check still runs; what is lifted is verification's word that the stack is the one
    named. `--hdb DIR` names a directory with no checks at all, so this is the narrower step.

Absolute - writing outside the named HDB, into one q cannot load whole, or on missing
evidence: a detached attachment, no pinned HDB, a pin a live wdb contradicts, a running
attached backfill, a stack or writer that does not answer, a clock that is not reported, an
end-of-day reload in progress.
"""

from __future__ import annotations

import dataclasses
from collections.abc import Mapping
from typing import Any

from uqs.attach import backfill_policy as backfill
from uqs.attach.config import AttachmentError
from uqs.attach.findings import Finding
from uqs.attach.overrides import Policy
from uqs.guardrails import Guardrail

#: The commands that write an attachment's HDB through hdb_where.
COMMANDS = ("data check", "data alter")
EOD_FENCE = backfill.EOD_FENCE
UNVERIFIED = "unverified-attachment"
DETACHED = "attachment-detached"
UNPINNED = "hdb-unpinned"
PIN_CONTRADICTED = "hdb-pin-contradicted"
BACKFILL_RUNNING = "backfill-running"
STACK_UNANSWERED = "stack-unanswered"
WRITER_UNREACHABLE = "writer-unreachable"
CLOCK_UNKNOWN = "clock-unknown"
RELOAD_IN_PROGRESS = "reload-in-progress"
#: `uqs table apply --experimental --attachment`: the column is added to the attached HDB's
#: earlier partitions under uqf's write lock, which the attached stack's own writers do not take.
NO_COORDINATOR = "no-hdb-coordinator"
LIVE_SCHEMA_COMMAND = "table apply"

_OUTSIDE = "the write would go to a directory nothing has named as this attachment's HDB"

#: Waivable by `table apply` alone: nothing says the attached stack's writers honor uqf's HDB
#: write lock (a TorQ wdb, its sort and compression jobs and its end of day do not), so the
#: fill is fenced only by the end-of-day check made just before it.
COORDINATOR_GUARDRAIL = Guardrail(
    NO_COORDINATOR,
    (LIVE_SCHEMA_COMMAND,),
    "add the column to an attached HDB's earlier partitions with no HDB coordinator: the stack's "
    "own writers take no part in uqf's write lock",
    risk="the attached stack's wdb, sort or compression jobs, or its end of day, may rewrite or "
    "reload a partition while the column is being added to it; queries spanning dates can fail "
    "until the run ends",
    action="run it away from the end of day, with the stack's sort and compression idle, and "
    "check the result with `uqs data check --attachment NAME`",
)

#: Every refusal a write into an attachment's HDB makes, and whether it may ever be waived.
#: The shared rows are backfill_policy's own: the same finding, the same rule.
POLICY: dict[str, Policy] = {
    EOD_FENCE: backfill.POLICY[EOD_FENCE],
    UNVERIFIED: Policy(
        True,
        "the stack behind the attachment is not known to be the one named: verification did "
        "not check its identity and storage, so the pinned directory may no longer be its HDB",
        "check the pinned storage.hdb_dir is the stack's HDB, then verify the attachment "
        "(`uqs job attachment add NAME --no-start`) when it can be",
        waives="write into an attachment's pinned HDB though the attachment is not verified "
        "(planned, applied or rolled back - never detached); the pin and every writer check "
        "still refuse",
    ),
    DETACHED: Policy(
        False,
        "a detached attachment's stack is not ours to write; name the directory with "
        "--hdb DIR if it is meant",
    ),
    UNPINNED: Policy(False, _OUTSIDE + ": a write never falls back to a live wdb's .wdb.hdbdir"),
    PIN_CONTRADICTED: Policy(
        False, _OUTSIDE + ": the pin and a live wdb disagree on which directory is the HDB"
    ),
    BACKFILL_RUNNING: Policy(
        False,
        "an attached backfill's batches write partitions in the shape it started with and "
        "claim coverage of them: a change between its batches can leave partitions of two "
        "shapes, which q cannot load whole, behind a ledger that says they are done",
    ),
    STACK_UNANSWERED: Policy(False, backfill.POLICY["writer-unreachable"].risk),
    WRITER_UNREACHABLE: backfill.POLICY[WRITER_UNREACHABLE],
    CLOCK_UNKNOWN: backfill.POLICY[CLOCK_UNKNOWN],
    RELOAD_IN_PROGRESS: backfill.POLICY[RELOAD_IN_PROGRESS],
    NO_COORDINATOR: Policy(
        True,
        COORDINATOR_GUARDRAIL.risk,
        COORDINATOR_GUARDRAIL.action,
        waives=COORDINATOR_GUARDRAIL.description,
    ),
}

#: POLICY as guardrails, but `eod-fence`: that one is backfill_policy's, which names
#: `data check` too - one id, declared once. None has a --skip flag: a backfill has none for
#: them, and `--skip-eod-fence` comes with the shared guardrail.
GUARDRAILS = tuple(
    Guardrail(
        code,
        COMMANDS,
        policy.waives or policy.risk,
        risk=policy.risk,
        action=policy.action,
        overridable=policy.overridable,
    )
    for code, policy in POLICY.items()
    if code not in (EOD_FENCE, NO_COORDINATOR)
) + (COORDINATOR_GUARDRAIL,)

_BY_ID = {g.id: g for g in (*backfill.GUARDRAILS, *GUARDRAILS, COORDINATOR_GUARDRAIL)}

#: What each waiver does to the write, in the words the plan, the result and the record use.
EFFECTS = {
    EOD_FENCE: "EOD fence bypassed: written though a wdb's clock is within its end-of-day fence",
    UNVERIFIED: "written into the pinned HDB of an attachment that is not verified",
    NO_COORDINATOR: "column added to an attached HDB with no HDB coordinator: its own writers "
    "do not honor uqf's write lock",
}


def waivable(code: str, command: str) -> bool:
    """Whether `command` (`data check`) may waive `code`."""
    g = _BY_ID.get(code)
    return g is not None and g.overridable and command in g.commands


def _how(code: str, command: str) -> str:
    if not waivable(code, command):
        return f" [{code}: never waived by `uqs {command}` - `uqs override list` names what is]"
    skip = " (or --skip-eod-fence)" if code == EOD_FENCE else ""
    return f" [{code}: waived by --override {code}{skip} --reason TEXT, at a recorded risk]"


class HdbWriteRefused(AttachmentError):
    """A write into an attachment's HDB refused by one guardrail, named in the message."""

    def __init__(
        self, code: str, message: str, command: str, accepted: list[Finding] | None = None
    ) -> None:
        super().__init__(message + _how(code, command))
        self.code = code
        self.command = command
        self.accepted = list(accepted or [])

    def json_details(self) -> dict[str, Any]:
        """Beside the message: the guardrail, whether this command may waive it, and the
        findings a waiver lifted before it refused."""
        return {
            "guardrail": self.code,
            "overridable": waivable(self.code, self.command),
            "accepted": [f.as_dict() for f in self.accepted],
        }


def check_waivers(waived: Mapping[str, str] | None, command: str) -> dict[str, str]:
    """`waived` as {id: reason}, refusing one `command` may not waive or an empty reason:
    safety.given checked the CLI's, and this holds a library caller to the same."""
    out = dict(waived or {})
    for code, reason in out.items():
        if not waivable(code, command):
            raise AttachmentError(f"`uqs {command}` never waives {code!r}")
        if not str(reason).strip():
            raise AttachmentError(f"waiving {code} needs a reason")
    return out


def judge(
    code: str,
    component: str,
    message: str,
    waived: Mapping[str, str],
    command: str,
    accepted: list[Finding],
    **facts: object,
) -> None:
    """A guardrail that fired: appended to `accepted` when `waived` names it (level
    `accepted`, with its reason - never passing), else refused, naming it."""
    if code not in waived:
        raise HdbWriteRefused(code, message, command, accepted)
    finding = Finding(
        "accepted",
        code,
        component,
        message,
        action=POLICY[code].action,
        facts={k: "" if v is None else str(v) for k, v in facts.items()},
    )
    accepted.append(dataclasses.replace(finding, reason=waived[code]))


def overrides_of(waived: Mapping[str, str], accepted: list[Finding]) -> list[dict[str, Any]]:
    """One entry per waiver given, in backfill_policy.overrides_of's shape: its reason,
    whether a finding of it fired (`needed`), the findings it lifted, and what it did."""
    out = []
    for code, reason in sorted(waived.items()):
        lifted = [f for f in accepted if f.code == code]
        out.append(
            {
                "override": code,
                "reason": reason,
                "requested": True,
                "needed": bool(lifted),
                "accepted": [f.as_dict() for f in lifted],
                "effect": EFFECTS[code] if lifted else "",
            }
        )
    return out
