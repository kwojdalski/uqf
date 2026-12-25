"""After publication: what a detach keeps, and what a tickerplant restart then
loses of it (#1424, #2766).

The branch of detach (detach.py, whose header is the contract) taken once the
attachment has published: nothing it created is deleted. Only the `+uses`
block goes, and the users ledgers this attachment joined - it no longer
depends on those tables.

What stays lasts only as long as the tickerplant keeps it (#2766). A table a
restart restores (durability.py) keeps its registration, replay and end of
day. One it does not - a runtime-only attachment's - is gone from the
tickerplant and its consumers once the tickerplant restarts, and its rows not
yet written by end of day then exist only in the tickerplant's log, which
nothing replays. So `retain` says so per table (`restart_loss`) instead of
promising a replay that will not happen.

`unblock` and `leave` are the two removals a detach makes either side of
publication: the rollback before it (detach.py) uses them too.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

from uqs.attach import block_swap, durability, persist, schema_files
from uqs.attach.apply import Step
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.manifest import (
    CREATED,
    DONE,
    PENDING,
    REMOVING,
    RETAINED,
    REVERTED,
    SHARED,
    Manifest,
    Op,
)
from uqs.attach.remote import Ipc
from uqs.attach.topology import Observation, Proc

if TYPE_CHECKING:
    from uqs.attach.detach import DetachResult


#: The note on a retained step whose table a tickerplant restart restores.
KEPT = "published: kept for replay and restart"
#: ... and on one whose table it does not (#2766).
KEPT_UNTIL_RESTART = (
    "published: kept until the tickerplant restarts, which drops the table "
    "(no block defines it); rows not written by end of day are then only in its log"
)


def retain(
    att: Attachment,
    ipc: Ipc,
    procs: dict[str, Proc],
    m: Manifest,
    result: DetachResult,
    obs: Observation,
    forget: frozenset[str] = frozenset(),
) -> DetachResult:
    """After publication: keep every registration, row, log and block - except the
    `+uses` block, which only says this attachment still depends on a table - and
    say which of them a tickerplant restart drops (#2766)."""
    result.outcome = "detached"
    unleft: list[str] = []
    lost = restart_loss(att, ipc, procs, m, obs)
    result.restart_loss = list(lost.values())
    for op in m.operations:
        if op.ownership == CREATED and op.status in (DONE, PENDING):
            dropped = any(t in lost for t in op.table.split(","))
            until = " (until the tickerplant restarts)" if dropped else ""
            result.retained.append(f"{op.op} {op.process}: {op.table}{until}")
            if not result.dry_run:
                m.finish(op, RETAINED, note=KEPT_UNTIL_RESTART if dropped else KEPT)
        elif op.ownership == SHARED and op.status in (DONE, PENDING) and not result.dry_run:
            if op.op == "schema_uses":
                # no longer a user, so a restart must not make it one again
                try:
                    result.steps.append(unblock(att, m, op, ipc, procs))
                except (AttachmentError, OSError) as exc:
                    # Left in the file, the block makes this a user again at the next
                    # tickerplant restart: not detached until it goes (ATTACH2-2).
                    unleft.append(f"the +uses block for {op.table} could not be removed: {exc}")
                continue
            try:
                forgot = leave(ipc, procs, m, op, listed(obs), forget)
            except AttachmentError as exc:
                unleft.append(str(exc))  # still a user: left DONE, for a retry
                continue
            m.finish(op, REVERTED, note=FORGOTTEN if forgot else "no longer a user of the table")
            result.steps.append(
                Step(
                    "ledger_leave",
                    op.process,
                    op.table,
                    "forgotten" if forgot else "left",
                    FORGOTTEN if forgot else "left the users",
                )
            )
    if unleft:
        # Recorded as left, the table's creator would see a user the ledger still
        # lists and refuse its own detach for good (AD2-1, #3177), and a +uses block
        # left behind would make it a user again (ATTACH2-2): stop here, so a retry
        # once the cause is fixed finishes it.
        blocks = any("+uses block" in u for u in unleft)
        raise AttachmentError(
            "; ".join(unleft)
            + f". Once the block is as it was written, `uqs job attachment add {att.name} "
            f"--no-start` records the file as it is now ({REOPENS}); then detach again" * blocks
        )
    if not result.dry_run:
        m.set_state("detached", "; ".join(result.evidence.reasons + result.evidence.unknown))
    return result


def restart_loss(
    att: Attachment, ipc: Ipc, procs: dict[str, Proc], m: Manifest, obs: Observation
) -> dict[str, str]:
    """table -> what a tickerplant restart loses of it, for each registered table
    a restart would not restore (durability.from_manifest)."""
    text = durability.read_text(att, m, ipc, procs)
    tp = obs.tickerplant
    plant = tp.procname if tp else "the tickerplant"
    logs = ((tp.probe or {}) if tp else {}).get("logfiles", {})
    out: dict[str, str] = {}
    for v in durability.from_manifest(att, m, text):
        if v.restored or not v.ownership:
            continue
        unread = text is None and v.ownership != CREATED
        why = (
            "the schema file it would be restored from could not be read here"
            if unread
            else f"no block in the schema file {plant} reads at start defines it"
        )
        names = [str(f["name"]) for f in logs.get(v.table, [])]
        log = (
            f"the tickerplant log {', '.join(names)}"
            if names
            else f"the tickerplant's log in {att.storage.tplogdir or 'its log directory'}"
        )
        out[v.table] = (
            f"{v.table}: kept only until {plant} restarts - {why}. A restart drops "
            f"{v.table} from {plant} and its consumers, and end of day then writes no "
            f"partition for it: rows not yet written by end of day exist only in the "
            f"rdb/wdb and in {log}, which nothing replays once {v.table} is gone. To keep "
            f"them, let end of day run before {plant} restarts; otherwise keep {log} "
            f"to replay by hand"
        )
    return out


def unblock(att: Attachment, m: Manifest, op: Op, ipc: Ipc, procs: dict[str, Proc]) -> Step:
    """Take the block out of the file it is in: the tickerplant's own, through
    the tickerplant, when it wrote it (schema_files.file_of)."""
    specs = tuple(s for s in att.tables if s.name in op.table.split(","))
    record = persist.BlockRecord(**op.post)
    file = schema_files.file_of(record.path, record.process, ipc, procs)
    # journaled first: a retry after a kill between the cut and the journal finds the
    # block gone by its own hand, not an operator's, and finishes
    resumed = op.note == REMOVING
    if not resumed:
        op.note = REMOVING
        m.save()
    if not (resumed and persist.is_gone(record, att, m.token, file)):
        persist.remove(record, att, m.token, specs, file)
    m.finish(op, REVERTED, note="block removed")
    return Step(op.op, op.process, op.table, "removed", "block removed")


def listed(obs: Observation | None) -> frozenset[str] | None:
    """The processes the stack's discovery lists, up or not, managed by the attachment or
    not (a `--replace --consumer` drops one that still runs). None when discovery was not
    asked or did not answer: that says nothing of who is gone."""
    if obs is None or not obs.discovery.up:
        return None
    return frozenset({s["procname"] for s in obs.services} | {p.procname for p in obs.procs()})


#: What an `add --no-start` advised to a stopped detach also does.
REOPENS = (
    "it also opens the start gate again and puts the publisher's row back in the process "
    "file, so start nothing before the detach"
)
FORGOTTEN = "consumer removed from the stack for good: its ledger was not edited"


def leave(
    ipc: Ipc,
    procs: dict[str, Proc],
    m: Manifest,
    op: Op,
    known: frozenset[str] | None = None,
    forget: frozenset[str] = frozenset(),
) -> bool:
    """Take this attachment out of `op.table`'s users ledger on `op.process`.
    Raises AttachmentError when the process is not up: its ledger still lists
    the attachment, so the leave is not done (AD2-1, #3177). A process the
    stack's discovery (`known`, when given) no longer lists at all is named apart
    from one that is down: it may have been removed for good, which uqs cannot
    tell from a stop, so it is never forgotten on its own (#3239). Only by name: a
    process in `forget` that discovery does not list is forgotten (True returned, its
    ledger untouched, as it is gone); one that discovery still lists is refused.
    Nothing else is ever forgotten."""
    proc = procs.get(op.process)
    if op.process in forget:
        if known is None or op.process in known:
            raise AttachmentError(
                f"{op.process} is still in the stack's discovery, so it was not removed for "
                "good: start it and detach without --forget-consumer, or remove it from the "
                "stack first"
            )
        return True
    if (proc is None or not proc.up) and known is not None and op.process not in known:
        raise AttachmentError(
            f"{op.process} is not in the stack's discovery, so this attachment cannot leave "
            f"the users of {op.table} there. If it is only stopped, start it and detach again. "
            "If it was removed from the stack for good, uqs cannot tell that from a stop and "
            "does not forget a user on its own: add it back and start it, detach, then remove it"
        )
    if proc is None or not proc.up:
        raise AttachmentError(
            f"{op.process} cannot be reached to leave the users of {op.table}: it still "
            "lists this attachment, and the table's creator cannot detach until it does. "
            "Start it, then detach again"
        )
    ipc.call(
        proc.endpoint,
        "ledger_leave",
        {"table": op.table, "attachment": m.attachment, "tokens": m.tokens}
        | ({"uses": True} if block_swap.own_uses(m, op.table, ipc, procs) else {}),
    )
    return False
