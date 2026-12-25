"""Apply steps of unknown outcome (#1447) and a stopped detach (#1443).

When the connection is lost after a process made a change but before it
answered, apply journals the step `pending` with no ownership. Detach must not
read that as "pre-existing": it asks the stack whether the table exists and
carries this attachment's token, and acts on the answer. A schema-file block
is asked of the file it was written to, which carries the token too (#2905).
"""

from __future__ import annotations

from dataclasses import asdict

from uqs.attach import block_swap, persist, schema_files
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.manifest import (
    CREATED,
    DONE,
    EXISTING,
    FAILED,
    PENDING,
    RETRY_FAILED,
    REVERTED,
    SHARED,
    Manifest,
    Op,
    now,
)
from uqs.attach.remote import Ipc
from uqs.attach.topology import Proc

#: The q operation that undoes each forward one. `consumer_subscribe` is the
#: subscription consumer_attach added to a table the consumer already held (#1459).
INVERSE = {
    "consumer_attach": "consumer_detach",
    "consumer_subscribe": "consumer_unsubscribe",
    "stp_register": "stp_unregister",
}
#: What a consumer's subscriber handle on the tickerplant can be recorded under.
CONSUMER_OPS = ("consumer_attach", "consumer_subscribe")
#: The schema-file blocks: the created tables' (`created`) and the shared ones' `+uses` (`shared`).
BLOCKS = ("schema_block", "schema_uses")


def unresolved(
    m: Manifest, ours: set[str], procs: dict[str, Proc], *, save: bool
) -> list[tuple[str, str, str]]:
    """Settle every step whose outcome apply never learned (`pending`, no ownership:
    the connection was lost after the process may have acted) by asking the stack
    whether the table exists and carries this attachment's token (#1447).

    A retry of a step that was in place keeps the ownership it had (Manifest.begin):
    the stack's answer replaces it, and without one it stands. A `failed` step is read
    too, and settled only when the stack names this attachment on the table: an older
    uqs left a step in place as `failed`, owned by nobody, when its retry was refused.

    Ours by token -> `created`, so the reversal removes it like any created table.
    Absent -> it never took effect. Present but not ours -> not ours to remove.
    What cannot be told (process unreachable) is a blocker naming the manual
    action; it is never read as "pre-existing". A schema-file block is not a
    process's to answer for: `unresolved_blocks` reads the file."""
    out: list[tuple[str, str, str]] = []
    for op in m.operations:
        kept = op.ownership if op.ownership in (CREATED, SHARED) else ""
        failed = op.status == FAILED
        if op.status not in (PENDING, FAILED) or op.op not in INVERSE:
            continue
        proc = procs.get(op.process)
        if proc is None and (kept or failed):
            continue  # kept: drift, or retain's leave, refuses on it by name
        if proc is None:
            out.append(
                (
                    op.process,
                    f"{op.op} of {op.table} on {op.process} has an unknown outcome and "
                    "cannot be checked",
                    f"check whether {op.table} (and its log or schema block) was made by "
                    f"this attachment and remove it by hand if so; start {op.process} to "
                    "let detach check",
                )
            )
            continue
        p = proc.probe or {}
        present = bool(p.get("schemas", {}).get(op.table))
        ledger = p.get("owned", {}).get(op.table)
        tokened = ledger is not None and ledger.get("token") == m.token
        user = ledger is not None and not tokened and m.attachment in ledger.get("users", [])
        if not (tokened or user) if failed else (kept == CREATED and not user):
            continue
        # a consumer copy carries no ledger: it is this call's only when the consumer did not
        # hold the table before it (apply's own rule, #1437) - a copy it held already stays
        # `existing`, and only the subscription the call added is ours (#3343)
        made = (
            op.op == "consumer_attach"
            and present
            and op.table in ours
            and not op.pre.get("table_present")
        )
        if tokened or made:
            op.ownership, op.note = (
                CREATED,
                (
                    "outcome probed: this attachment's token is on it"
                    if tokened
                    else "outcome probed: the consumer holds the table, which it did not before"
                ),
            )
            if op.op == "consumer_attach":
                # apply never read the subscriber count after the call; a subscription
                # that is live is the one handle this consumer added
                before = int(op.pre.get("subscribers_before", 0))
                live = op.table in p.get("subscribed", [])
                op.post = {
                    **op.post,
                    "subscribers_before": before,
                    "subscribers_after": before + int(live),
                }
        elif user:
            op.ownership, op.note = SHARED, "outcome probed: joined as a user"
        elif kept:
            op.note = "outcome probed: as it was before the retry"
        elif not present:
            op.status, op.note = REVERTED, "outcome probed: it never took effect"
        else:
            op.ownership, op.note = EXISTING, "outcome probed: pre-existing, not ours"
            if _subscribed_by(op, p):
                # the table was the consumer's, the live subscription is this call's (#1459)
                before = int(op.pre.get("subscribers_before", 0))
                held = op.table in p.get("subtables", [])
                subtables = held and not op.pre.get("subtables_before")
                subscription(m, op, op.process, op.table, before, before + 1, subtables)
        if op.ownership and op.status in (PENDING, FAILED):
            op.status = DONE
    if save:
        m.save()
    return out


def _subscribed_by(op: Op, probe: dict) -> bool:
    """Whether a lost consumer_attach is what subscribed the consumer to its table: it
    is subscribed now, and apply journalled that it was not before the call (a manifest
    from before AD2-2 does not say, so it is not counted)."""
    return (
        op.op == "consumer_attach"
        and op.pre.get("subscribed_before") is False
        and op.table in probe.get("subscribed", [])
    )


def subscription(
    m: Manifest, attach: Op, process: str, table: str, before: int, after: int, subtables: bool
) -> None:
    """Record, as this attachment's own, the subscription it added to a table the
    consumer already held (#1459). The table stays `existing` and is never removed;
    the subscription is `created`, so a rollback takes back exactly it
    (consumer_unsubscribe.q) and the tickerplant's unregister counts its handle. Added
    through a tickerplant table this attachment does not own, it cannot be taken back,
    and detach refuses on it (drift.py) instead of claiming a rollback (#1527)."""
    entry = m.find("consumer_subscribe", process, table)
    if entry is None:
        entry = Op(len(m.operations) + 1, "consumer_subscribe", process, table)
        m.operations.append(entry)
    entry.status, entry.ownership, entry.at = DONE, CREATED, now()
    entry.depends_on, entry.pre = [attach.id], {"table_present": True}
    entry.post = {"subscribers_before": before, "subscribers_after": after, "subtables": subtables}
    entry.note = "subscription added to a pre-existing table"


def unresolved_blocks(
    att: Attachment, m: Manifest, ipc: Ipc, procs: dict[str, Proc], *, save: bool
) -> list[tuple[str, str, str]]:
    """Settle every schema-file block whose write apply never saw finish (`pending`,
    no ownership: the tickerplant's answer was lost, or apply was stopped) by
    reading the file the step named - this machine's, or the tickerplant's own
    through the tickerplant - for the block this attachment's token writes (#2905).

    There exactly as written -> `created` (`shared` for `+uses`) with the record a
    finished write journals, so the reversal takes it out, hash checked, like any
    other. No block of that name -> it never took effect. Anything else - a file
    that cannot be read, another block under the name - is a blocker naming the
    manual action.

    A `failed` write is read as well, and counted as made when its block is there:
    a write can fail after the bytes went in, and a manifest from before #2905
    journalled a lost answer so. Otherwise it stays failed, and nothing is refused.
    A lost retry of a block that was in place (Manifest.begin keeps its ownership) has
    its record refreshed; one the file does not show as written is drift's to refuse."""
    block_swap.adopt(att, m, ipc, procs, save=save)
    out: list[tuple[str, str, str]] = []
    for op in m.operations:
        if op.op not in BLOCKS or op.status not in (PENDING, FAILED):
            continue
        uses = op.op == "schema_uses"
        path, by = str(op.pre.get("path", "")), str(op.pre.get("by", "uqs"))
        specs = tuple(s for s in att.tables if s.name in op.table.split(","))
        try:
            where = path if by == "uqs" else schema_files.file_of(path, by, ipc, procs)
            record = persist.left(att, m.token, specs, where, uses)
        except (OSError, AttachmentError) as exc:
            if op.status == PENDING and not op.ownership:
                label = path + ("" if by == "uqs" else f" on {by}")
                out.append(
                    (
                        op.process,
                        f"the schema file block for {op.table} has an unknown outcome "
                        f"and could not be settled: {exc}",
                        f"make {label} readable, or restore the block as it was written; then "
                        f"run `uqs job attachment remove {att.name}` again",
                    )
                )
            continue
        if record is not None:
            op.status, op.ownership, op.post = DONE, SHARED if uses else CREATED, asdict(record)
            op.note = "outcome probed: the block is in the file under this attachment's token"
        elif op.status == PENDING and not op.ownership:
            op.status, op.note = REVERTED, "outcome probed: it never took effect"
    if save:
        m.save()
    return out


def interrupted(att: Attachment, m: Manifest, why: str, dry_run: bool) -> str:
    """The message for a detach that stopped before it finished; keeps the gate closed."""
    if dry_run:
        return f"dry run could not finish: {why}"
    if m.state == "detaching":
        m.set_state("detaching", f"detach interrupted: {why}")
    # a reason that already ends in what to do is not followed by other advice
    then = (
        "" if "detach again" in why else
        f" Make the stack readable, then run `uqs job attachment remove {att.name}` again "
        "(every step is safe to repeat)."
    )  # fmt: skip
    return (
        f"detach stopped: {why}. {att.publisher.procname} is stopped and attachment {att.name} "
        "is not `verified`, so the publisher cannot be started again (the start gate stays "
        f"closed). What was reversed so far is recorded in the manifest.{then}"
    )


def refused_retries(m: Manifest) -> list[Op]:
    """The steps in place whose retry was refused (Manifest.finish)."""
    return [o for o in m.operations if o.note.startswith(RETRY_FAILED)]


def apply_stopped(m: Manifest, exc: Exception) -> str:
    """The message for an apply that stopped part way: what is done, unknown and failed."""
    retried = refused_retries(m)
    done = [
        f"{o.op} {o.process} {o.table}"
        for o in m.operations
        if o.status == DONE and o not in retried
    ]
    pending = [f"{o.op} {o.process} {o.table}" for o in m.operations if o.status == PENDING]
    failed = [
        f"{o.op} {o.process} {o.table}: {o.note}"
        for o in m.operations
        if o.status == FAILED or o in retried
    ]
    return (
        f"apply stopped: {exc}. The stack is partially changed (no cross-process atomicity is "
        f"claimed). done: {done or 'nothing'}; outcome unknown: {pending or 'none'}; "
        f"failed: {failed or 'none'}. Re-run `uqs job attachment add {m.attachment}` (it is "
        f"idempotent and resolves unknown steps by asking the process), or "
        f"`uqs job attachment remove {m.attachment}` to reverse."
    )
