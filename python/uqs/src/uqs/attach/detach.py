"""Detach: stop the publisher and reverse what this attachment created - when,
and only when, that is provably safe.

The contract (issue #1424), as code:

  * A pre-existing table, subscription, process or log configuration is never
    removed or modified. Reversal acts on operations the manifest records as
    `created`, and on nothing else.
  * BEFORE ANY PUBLICATION, newly created empty state may be removed where
    verified safe: each q operation re-verifies, inside the process, that what
    it is about to remove is empty and ours.
  * AFTER PUBLICATION nothing is deleted. The publisher is stopped and every
    registration, log, row and schema-file block stays - removing a
    registration would break replay of the log and lose the rows in the
    consumers. Detachment is not data deletion.
  * What stays lasts only as long as the tickerplant keeps it (#2766): a table a
    restart does not restore is gone with its unwritten rows once the
    tickerplant restarts, and detach says so per table instead of promising a
    replay that will not happen. What is kept, and that, are retain.py's.
  * "Published" is decided from evidence read off the stack, never from a flag
    this tool set; evidence that cannot be read counts as publication.
  * Drift or unknown ownership REFUSES the reversal and lists what a person has
    to do. A refused detach changes nothing but the publisher, which is stopped
    first and stays stopped.
  * Once the publisher is stopped the manifest is no longer `verified`, so a detach
    that stops part way (stack unreadable, an IPC error) leaves the start gate
    closed until a retry finishes (#1443). A step apply never heard back from is
    probed on the stack, never assumed pre-existing (#1447) - a schema-file block
    in the file it was written to (#2905).
  * A failure part way is reported as exactly that; no atomicity across
    processes is claimed, and every step is safe to repeat.
"""

from __future__ import annotations

from contextlib import nullcontext
from dataclasses import dataclass, field
from pathlib import Path

from uqs.attach import backfill_owner, config, native, retain, sort_pending, sorting
from uqs.attach.apply import Step
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.drift import Blocker, drift, forgotten_users, not_gone, own_use, plant_ours
from uqs.attach.evidence import EMPTY_LOG, Evidence, evidence
from uqs.attach.facts import Host
from uqs.attach.manifest import (
    CREATED,
    DONE,
    FAILED,
    PENDING,
    REVERTED,
    SHARED,
    Manifest,
    Op,
)
from uqs.attach.outcome import (
    BLOCKS,
    CONSUMER_OPS,
    INVERSE,
    interrupted,
    unresolved,
    unresolved_blocks,
)
from uqs.attach.publisher import Publisher, stop_publisher
from uqs.attach.remote import Ipc, IpcError
from uqs.attach.topology import Observation, Proc, observe


@dataclass
class DetachResult:
    #: rolled_back | detached | refused | already
    outcome: str
    steps: list[Step] = field(default_factory=list)
    evidence: Evidence = field(default_factory=Evidence)
    blockers: list[Blocker] = field(default_factory=list)
    #: what stays, and why (after publication), or notes
    retained: list[str] = field(default_factory=list)
    #: after publication, per table a tickerplant restart would drop: what that loses
    restart_loss: list[str] = field(default_factory=list)
    publisher_stopped: bool = False
    dry_run: bool = False
    #: set while the reversal is in progress: an error then leaves the gate closed
    interrupted: bool = False


# ------------------------------------------------------------------ steps


def _subscribers_added(m: Manifest, table: str, procs: dict[str, Proc], resumed: bool) -> int:
    """The consumers still listed by the tickerplant for `table`, as stp_unregister.q counts
    them (#1471, #1459): one handle for each process with a created consumer step that either
    holds the subscription in the probe taken before the reversal, or already had it reversed
    - the tickerplant lists a reverted one until the table is unregistered, last. A consumer
    that lost its subscription (a restart) is not counted: its handle is gone, and counting
    it would let a stranger's subscriber stand in for it. Resuming a rollback that stopped,
    a lost answer cannot be told from a restart, so every created consumer counts."""
    return len(
        {
            o.process
            for o in m.operations
            if o.op in CONSUMER_OPS
            and o.table == table
            and o.ownership == CREATED
            and o.status != FAILED
            and o.process in procs
            and (
                resumed
                or o.status == REVERTED
                or table in (procs[o.process].probe or {}).get("subscribed", [])
            )
        }
    )


def _request(
    m: Manifest, op: Op, dry_run: bool, ours: set[str], expect: dict[str, int], own: frozenset[str]
) -> dict:
    req: dict = {"table": op.table, "token": m.token, "dry_run": dry_run}
    if op.op == "consumer_attach" and op.table in ours:
        req["follows_plant"] = True
    if op.op in CONSUMER_OPS:
        req["tickerplant"] = next((o.process for o in m.operations if o.op == "stp_register"), "")
    if op.op == "consumer_subscribe":
        req["subtables"] = bool(op.post.get("subtables"))
    if op.op == "stp_register":
        req |= {
            "empty_size": EMPTY_LOG,
            "expect_subscribers": expect.get(op.table, 0),
        }
        if op.table in own:
            req |= {"own_user": True, "tokens": m.tokens}
    return req


def _removable(m: Manifest, procs: dict[str, Proc]) -> list[Op]:
    """What a rollback removes, newest first: created, not yet reverted, on a process we reach."""
    return [
        o
        for o in reversed(m.operations)
        if o.ownership == CREATED
        and o.status in (DONE, PENDING)
        and o.op in INVERSE
        and o.process in procs
    ]


def _dry_runs(
    ipc: Ipc, m: Manifest, procs: dict[str, Proc], ours: set[str], expect: dict[str, int],
    own: frozenset[str],
) -> list[Blocker]:  # fmt: skip
    """Ask each process to run its own removal checks, changing nothing."""
    out: list[Blocker] = []
    for op in _removable(m, procs):
        answer = ipc.call(
            procs[op.process].endpoint, INVERSE[op.op], _request(m, op, True, ours, expect, own)
        )
        out += [
            Blocker(op.process, problem, "nothing was removed; resolve it, then detach again")
            for problem in answer.get("problems", [])
        ]
    return out


def detach(
    att: Attachment,
    ipc: Ipc,
    publisher: Publisher,
    *,
    host: Host | None = None,
    state_dir: Path | None = None,
    dry_run: bool = False,
    forget: frozenset[str] = frozenset(),
) -> DetachResult:
    """Stop the publisher and reverse what is safe to reverse.

    `forget` names consumers removed from the stack for good: their users ledger is not left
    (they are gone), and only when discovery no longer lists them (retain.leave).

    `dry_run` runs each process's own removal checks and changes nothing, not even the publisher.
    """
    host = host or Host()
    # A dry run writes nothing - not even the lock file - and needs no lock: it
    # only reads, and the manifest is replaced whole, never seen half-written.
    with nullcontext() if dry_run else config.locked(att.name, state_dir):
        # Under the lock, which launch holds while it claims (#1454, #1526): checked
        # before it, a run could start between the check and the reversal.
        backfill_owner.refuse_while_active(att.name, state_dir)
        if not Manifest.exists(att.name, state_dir):
            raise AttachmentError(f"attachment {att.name} has not been applied: nothing to detach")
        m = Manifest.load(att.name, state_dir)
        if m.state in ("rolled_back", "detached"):
            return DetachResult("already", retained=[f"{att.name} is already {m.state}"])
        shared = {o.process for o in m.operations if o.ownership == SHARED and o.op in CONSUMER_OPS}
        unused = forget - shared
        if unused:
            raise AttachmentError(
                f"--forget-consumer {', '.join(sorted(unused))}: {att.name} is not a user of a "
                "table on that process, so there is nothing to forget"
            )
        result = DetachResult("refused", dry_run=dry_run)
        if not dry_run:
            result.publisher_stopped = stop_publisher(att, publisher)
        previous = m.state
        if not dry_run and previous == "verified":
            # The publisher is stopped, so the gate must not stay open on a manifest
            # that still says `verified` whatever the rest of this detach does (#1443).
            m.set_state("detaching", "detach started: the publisher is stopped")
        try:
            # Checked here, removed only once the detach is known to go ahead (#2911).
            if not _unregister(m, result, previous, dry_run, check=True):
                return result
            return _reverse(att, ipc, m, result, host, previous, dry_run, state_dir, forget)
        except IpcError as exc:
            raise AttachmentError(interrupted(att, m, str(exc), dry_run)) from None
        except AttachmentError as exc:
            if result.interrupted:
                raise AttachmentError(interrupted(att, m, str(exc), dry_run)) from None
            raise


def _unregister(
    m: Manifest, result: DetachResult, previous: str, dry_run: bool, check: bool = False
) -> bool:
    """The publisher's row in the stack's process file, and its launcher, go
    first - after the stop, before anything on the stack - so no native start
    can bring the publisher back while the rest is reversed (#1845). Only as
    this attachment wrote them: a changed row refuses the whole detach.

    They go only once every check has said the detach goes ahead: a refused
    detach changes nothing but the stopped publisher, and a site's native
    start still starts it (#2911). So detach first calls this with `check`,
    which only reads, and `_reverse` calls it again just before it changes
    anything."""
    try:
        removed, result.blockers = native.unregister(m, dry_run=dry_run or check)
    except OSError as exc:
        raise AttachmentError(f"the process file could not be written: {exc}") from None
    result.steps += [Step("unregister", "process file", "", "removed", s) for s in removed]
    if result.blockers and not dry_run:
        state = "applied" if previous in ("verified", "detaching") else previous
        m.set_state(state, "detach refused: " + "; ".join(b.reason for b in result.blockers))
    return not result.blockers


def _reverse(
    att: Attachment,
    ipc: Ipc,
    m: Manifest,
    result: DetachResult,
    host: Host,
    previous: str,
    dry_run: bool,
    state_dir: Path | None = None,
    forget: frozenset[str] = frozenset(),
) -> DetachResult:
    result.interrupted = True
    obs, structural = observe(att, ipc)
    if obs.tickerplant is None or not obs.tickerplant.up:
        raise AttachmentError(
            "the stack cannot be read, so nothing can be verified or reversed: "
            + "; ".join(f.message for f in structural)
        )
    procs = {p.procname: p for p in obs.asked() if p.up}
    if still := not_gone(m, obs, forget):
        # before any step, not as the rollback or the retain reaches that consumer (retain.leave)
        return _refuse(m, result, still, previous, dry_run)
    settled = unresolved(m, plant_ours(obs, m), procs, save=not dry_run)
    unknown = [Blocker(*found) for found in settled if found[0] not in forget]
    unknown += [Blocker(*found) for found in sort_pending.resolve_pending(m, save=not dry_run)]
    unknown += [
        Blocker(*found) for found in unresolved_blocks(att, m, ipc, procs, save=not dry_run)
    ]
    result.evidence = evidence(att, obs, host, ipc)
    if result.evidence.published and unknown:
        # A step whose outcome is unknown may still have this attachment in a
        # consumer's users ledger: marked detached, nothing would ever leave it
        # (ATTACH-14). Refuse, as before publication, until it can be read.
        return _refuse(m, result, unknown, previous, dry_run)
    if result.evidence.published:
        if not (dry_run or _unregister(m, result, previous, dry_run)):
            result.interrupted = False
            return result
        return retain.retain(att, ipc, procs, m, result, obs, forget)
    ours, own = plant_ours(obs, m), own_use(att, obs, m, ipc)
    # counted once, from the probe taken before anything is reversed: one handle for each consumer
    # still subscribed, which the tickerplant keeps listing until the table is unregistered
    resumed = previous in ("rollback_partial", "detaching")
    expect = {t: _subscribers_added(m, t, procs, resumed) for t in {o.table for o in m.operations}}
    result.blockers = (
        unknown
        + drift(att, obs, m, ipc, forget, own)
        + forgotten_users(att, obs, m, state_dir, host)
        + [Blocker(*b) for b in sorting.blockers(att, obs, ipc, m, state_dir, host)]
        + _dry_runs(ipc, m, procs, ours, expect, own)
    )
    if result.blockers:
        return _refuse(m, result, result.blockers, previous, dry_run)
    result.outcome = "rolled_back"
    if dry_run:
        result.retained = ["dry run: nothing was changed"]
        result.interrupted = False
        return result
    if not _unregister(m, result, previous, dry_run):
        result.outcome, result.interrupted = "refused", False
        return result
    result.interrupted = False  # _rollback reports its own failures, and sets its own state
    backups = config.directory(att.name, state_dir) / "backups"
    return _rollback(
        att, ipc, procs, m, result, ours, expect, own, obs, backups, forget, host, state_dir
    )


def _refuse(
    m: Manifest, result: DetachResult, blockers: list[Blocker], previous: str, dry_run: bool
) -> DetachResult:
    """Refuse the detach for `blockers`, changing nothing but the manifest's note."""
    result.blockers = blockers
    if not dry_run:
        why = "; ".join(b.reason for b in blockers)
        m.set_state(
            "applied" if previous in ("verified", "detaching") else previous,
            f"detach refused: {why}",
        )
    result.interrupted = False
    return result


def _rollback(
    att: Attachment,
    ipc: Ipc,
    procs: dict[str, Proc],
    m: Manifest,
    result: DetachResult,
    ours: set[str],
    expect: dict[str, int],
    own: frozenset[str],
    obs: Observation | None = None,
    backups: Path | None = None,
    forget: frozenset[str] = frozenset(),
    host: Host | None = None,
    state_dir: Path | None = None,
) -> DetachResult:
    m.set_state("detaching", "pre-publication rollback")
    try:
        for op in [o for o in reversed(m.operations) if o.status in (DONE, PENDING)]:
            if op.op in sorting.SORT_OPS and op.ownership == CREATED:
                assert obs is not None and backups is not None
                steps = sorting.revert(att, obs, ipc, m, op, backups, host, state_dir)
                result.steps += [Step(*s) for s in steps]
            elif op.op in BLOCKS and op.ownership in (CREATED, SHARED):
                result.steps.append(retain.unblock(att, m, op, ipc, procs))
            elif op.ownership == SHARED or (op.ownership == CREATED and op.process in forget):
                forgot = retain.leave(ipc, procs, m, op, retain.listed(obs), forget)
                m.finish(
                    op,
                    REVERTED,
                    note=retain.FORGOTTEN if forgot else "no longer a user of the table",
                )
                result.steps.append(
                    Step(
                        "ledger_leave", op.process, op.table, "forgotten" if forgot else "left", ""
                    )
                )
            elif op.ownership == CREATED:
                if op.process not in procs:
                    raise AttachmentError(f"{op.process} cannot be reached to remove {op.table}")
                answer = ipc.call(
                    procs[op.process].endpoint,
                    INVERSE[op.op],
                    _request(m, op, False, ours, expect, own),
                )
                if answer.get("status") not in ("removed", "absent"):
                    m.finish(op, PENDING, note=f"{answer.get('status')}: {answer.get('problems')}")
                    raise AttachmentError(
                        f"{op.process}: {INVERSE[op.op]}: {answer.get('status')}: "
                        f"{answer.get('problems')}"
                    )
                m.finish(op, REVERTED, note=answer["status"])
                result.steps.append(
                    Step(INVERSE[op.op], op.process, op.table, answer["status"], "")
                )
            else:
                m.finish(op, REVERTED, note="pre-existing: left as it was")
    except (IpcError, AttachmentError, OSError) as exc:
        m.set_state("rollback_partial", str(exc))
        left = [
            f"{o.op} {o.process}: {o.table}" for o in m.operations if o.status in (DONE, PENDING)
        ]
        raise AttachmentError(
            f"rollback stopped: {exc}. "
            f"Done: {[s.op + ' ' + s.process for s in result.steps] or 'nothing'}; "
            f"still in place: {left or 'nothing'}. Cross-process atomicity is not claimed: run "
            f"`uqs job attachment remove {att.name}` again (every step is safe to repeat), or "
            "remove the rest by hand."
        ) from None
    m.set_state("rolled_back", f"{len(result.steps)} step(s)")
    return result
