"""Apply: register the tables, subscribe the consumers, persist - journalled.

The order is the safety argument, as in the bounded worker's publish-before-
claim: tickerplant first (nothing can subscribe to a table it lacks), then each
consumer, then the schema file. An interruption at any point leaves a stack
that is either as it was or holds a table nothing publishes to yet, never one
that claims more than exists - and the schema file, the only step that changes
what a RESTART does, is last, so an interrupted apply restarts back to the
pre-attachment stack.

Each step is journalled `pending` before its call and finished after it
(manifest.py). A step whose call fails with the connection - outcome unknown -
stays `pending`; the next apply asks the process (our token is on what we
created) instead of guessing. A step the process reports as failed is `failed`
and the process undid its own partial work in the same call (stp_register.q).
Nothing here rolls other steps back on a failure: that would be a second
sequence of remote changes with failures of its own, and the issue is explicit
that atomicity across processes is not claimed. The result says exactly what
is done, what is pending and what was not started.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

from uqs.attach import config, live, manifest, plan, sorting
from uqs.attach.apply_schema import block, unblock
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.facts import Facts
from uqs.attach.findings import Finding, blockers
from uqs.attach.manifest import CREATED, DONE, EXISTING, FAILED, SHARED, Manifest
from uqs.attach.outcome import subscription
from uqs.attach.remote import Ipc, IpcError
from uqs.attach.schema import TableSpec
from uqs.attach.topology import Proc, probe_dir


class ApplyRefused(AttachmentError):
    """The preflight found a blocker; nothing was changed and no manifest written."""

    def __init__(self, findings: list[Finding]) -> None:
        self.findings = findings
        super().__init__(
            "refused: "
            + "; ".join(f"{f.code} ({f.component})" for f in findings)
            + " - `uqs job attachment add NAME --dry-run` shows the detail"
        )


class RisksNotConfirmed(AttachmentError):
    """The plan carries accepted risks and nobody confirmed applying with them.

    `--yes` skips the question "change the stack as above?"; it is not an answer to
    "apply with these risks accepted?", which is its own confirmation."""

    def __init__(self, accepted: list[Finding]) -> None:
        self.accepted = accepted
        super().__init__(
            "apply would proceed with accepted risks: "
            + "; ".join(f"{f.code} ({f.component})" for f in accepted)
            + " - confirm them explicitly (--accept-risks, or answer the prompt); "
            "--yes alone does not"
        )


class ApplyFailed(AttachmentError):
    """A step failed after others had been applied. `result` says exactly where."""

    def __init__(self, message: str, result: ApplyResult) -> None:
        super().__init__(message)
        self.result = result


@dataclass
class Step:
    op: str
    process: str
    table: str
    #: created | adopted | subscribed | shared | already | failed | pending | not-started
    outcome: str
    detail: str = ""


@dataclass
class ApplyResult:
    state: str
    steps: list[Step] = field(default_factory=list)
    findings: list[Finding] = field(default_factory=list)

    def mutations(self) -> int:
        return sum(
            1
            for s in self.steps
            if s.outcome in ("created", "adopted", "subscribed", "shared", "reloaded", "removed")
        )


def _columns(spec: TableSpec) -> list[list[str]]:
    return spec.as_pairs()


def _request(m: Manifest, att: Attachment, spec: TableSpec) -> dict:
    return {
        "table": spec.name,
        "columns": _columns(spec),
        "token": m.token,
        "attachment": att.name,
        "join": True,
    }


def refuse_detaching(name: str, state: str) -> None:
    """Refuse to attach over a detach that is in progress or was interrupted (#1443)."""
    if state == "detaching":
        raise AttachmentError(
            f"attachment {name} is detaching: a detach is in progress or was interrupted. "
            "The publisher is stopped and its start gate is closed. Run "
            f"`uqs job attachment remove {name}` to finish it, then attach again."
        )


def _fresh(att: Attachment, state_dir: Path | None) -> Manifest:
    path = Manifest.path_for(att.name, state_dir)
    if not path.is_file():
        return Manifest.new(att, path)
    m = Manifest.load(att.name, state_dir)
    refuse_detaching(att.name, m.state)
    if m.state == "rolled_back":
        # Everything it made was removed: a new run is a new attachment, with a new token
        # (the old one must not match anything left behind), and the history stays.
        fresh = Manifest.new(att, path)
        fresh.history = [*m.history, *fresh.history]
        return fresh
    if set(m.tables) != {t.name for t in att.tables}:
        how = (
            "it is detached and its stack kept them, so attach these under another name"
            if m.state == "detached"  # nothing left to detach (ATTACH-16)
            else "detach it first"
        )
        raise AttachmentError(
            f"attachment {att.name} was applied for tables {sorted(m.tables)}, not "
            f"{sorted(t.name for t in att.tables)}: {how}"
        )
    return m


def _mine(proc: Proc, table: str, token: str) -> bool:
    owned = (proc.probe or {}).get("owned", {})
    return table in owned and owned[table].get("token") == token


def _in_place(proc: Proc, spec: TableSpec, token: str, consumer: bool) -> bool:
    """The step's effect is visible on `proc` right now - what makes skipping its call safe."""
    p = proc.probe or {}
    if not p.get("schemas", {}).get(spec.name):
        return False
    if consumer and spec.name not in p.get("subscribed", []):
        return False
    return True


def _register(m: Manifest, ipc: Ipc, att: Attachment, tp: Proc, spec: TableSpec) -> Step:
    prior = m.done("stp_register", tp.procname, spec.name)
    if prior is not None and _in_place(tp, spec, m.token, False):
        if prior.ownership == SHARED and not live.listed_user(tp.probe or {}, spec.name, att.name):
            pass  # the plant forgot we use it (a restart without our +uses block): join again
        elif prior.ownership != CREATED or _mine(tp, spec.name, m.token):
            return Step("stp_register", tp.procname, spec.name, "already")
    probe = tp.probe or {}
    op = m.begin(
        "stp_register",
        tp.procname,
        spec.name,
        {"table_present": bool(probe.get("schemas", {}).get(spec.name)),
         "multilog": probe.get("multilog"), "tables": probe.get("published", []),
         # where a restart would look for an adopted table's definition (durability.py)
         "schemafile": probe_dir(probe, "schemafile")},
    )  # fmt: skip
    try:
        answer = ipc.call(tp.endpoint, "stp_register", _request(m, att, spec))
    except IpcError as exc:
        m.finish(op, manifest.PENDING, note=f"outcome unknown: {exc.reason}")
        raise
    return _interpret(m, op, answer, tp.procname, spec.name)


def _interpret(
    m: Manifest, op: manifest.Op, answer: dict, process: str, table: str, extra: dict | None = None
) -> Step:
    """Settle `op` from the process's answer; `extra` is journalled in the finish's write."""
    extra = extra or {}
    status = answer.get("status")
    if status in ("owned", "shared") and not answer.get("matches", True):
        # the table is there with another shape: not ours to publish into (ATTACH2-6)
        status = "existing"
    if status in ("created", "owned"):
        post = {k: answer[k] for k in ("logs", "handle", "replayed") if k in answer} | extra
        m.finish(
            op, DONE, CREATED, post, "resumed: our token was already on it" * (status == "owned")
        )
        return Step(op.op, process, table, "created" if status == "created" else "already",
                    "" if status == "created" else "our token was already on it")  # fmt: skip
    if status == "shared":
        m.finish(
            op, DONE, SHARED, {"owner": answer.get("owner"), "users": answer.get("users")} | extra
        )
        return Step(op.op, process, table, "shared", f"created by attachment {answer.get('owner')}")
    if status == "existing" and answer.get("matches", True):
        m.finish(op, DONE, EXISTING, extra, "pre-existing; never removed")
        return Step(op.op, process, table, "adopted", "pre-existing, same shape")
    if status == "subscribed":
        m.finish(op, DONE, EXISTING, extra, "pre-existing table; never removed")
        return Step(op.op, process, table, "subscribed", "pre-existing table, subscription added")
    detail = answer.get("detail") or "the table exists with another shape"
    if left := answer.get("undo_failed"):
        # Part of the registration may still be in place: journalled as of unknown
        # outcome, so detach probes and removes it, never as "failed: nothing
        # happened" (ATTACH-17).
        m.finish(op, manifest.PENDING, note=f"{detail}; undo of step(s) {left} failed")
        raise AttachmentError(
            f"{process}: {table}: {status}: {detail}; undoing it failed at step(s) "
            f"{', '.join(map(str, left))}, so part of the registration may still be on "
            f"{process}: `uqs job attachment remove {m.attachment}` checks and removes it"
        )
    m.finish(op, FAILED, note=str(detail))
    raise AttachmentError(f"{process}: {table}: {status}: {detail}")


def _attach(m, ipc, att, c: Proc, spec: TableSpec, tp: Proc, depends: list[int]) -> Step:
    prior = m.done("consumer_attach", c.procname, spec.name)
    if prior is not None and _in_place(c, spec, m.token, True):
        if prior.ownership != CREATED or _mine(c, spec.name, m.token):
            return Step("consumer_attach", c.procname, spec.name, "already")
    earlier = m.find("consumer_attach", c.procname, spec.name)
    was = earlier.ownership if earlier is not None else ""
    retried = earlier is not None and earlier.status in (manifest.PENDING, FAILED)
    was_post = dict(earlier.post) if earlier is not None else {}
    probe = c.probe or {}
    op = m.begin(
        "consumer_attach", c.procname, spec.name,
        {"table_present": bool(probe.get("schemas", {}).get(spec.name)),
         "subscribers_before": _subscribers(ipc, tp, spec.name),
         # what a lost answer is settled against (outcome.unresolved, AD2-2)
         "subscribed_before": spec.name in probe.get("subscribed", []),
         "subtables_before": spec.name in probe.get("subtables", [])}, depends,
    )  # fmt: skip
    # what was true before the FIRST try: a retry's own read already counts the first one's handle
    before = int(op.pre["subscribers_before"])
    try:
        # the plant the table is registered on: a consumer of several subscribes through it (#3315)
        req = {**_request(m, att, spec), "tickerplant": tp.procname}
        answer = ipc.call(c.endpoint, "consumer_attach", req)
        # one consumer adds at most one handle: a retry also sees another process's
        after = min(_subscribers(ipc, tp, spec.name), before + 1)
    except IpcError as exc:
        m.finish(op, manifest.PENDING, note=f"outcome unknown: {exc.reason}")
        raise
    plant = m.find("stp_register", tp.procname, spec.name)
    ours = plant is not None and plant.ownership == CREATED
    rebuilt = ours and (was == CREATED or not op.pre.get("table_present"))
    # a retry of a lost answer finds the consumer subscribed: the first try's subscription,
    # when it held the table and was not subscribed before it (outcome._subscribed_by's rule)
    added = answer.get("status") == "existing" and retried and op.pre.get("table_present")
    added = added and op.pre.get("subscribed_before") is False
    if (answer.get("status") == "subscribed" or added) and not rebuilt:
        # Saved with the consumer_attach step, in one write, so the subscription is never
        # left unrecorded (#1459) - through a tickerplant table that is not ours too, so
        # detach's drift guard refuses rather than reporting a rollback it did not do (#1527).
        held = spec.name in probe.get("subtables", []) and not op.pre.get("subtables_before")
        subtables = bool(answer.get("subtables")) or (added and held)
        subscription(m, op, c.procname, spec.name, before, after, subtables)
    counts = {"subscribers_before": before, "subscribers_after": after}
    if rebuilt and was == CREATED and "subscribers_after" in was_post:
        # a restart rebuilt the copy we made: the one handle it holds is the one journalled
        counts = {k: was_post[k] for k in counts if k in was_post}
    # one write with the finish: a kill between two saves left the count out
    step = _interpret(m, op, answer, c.procname, spec.name, counts)
    if op.ownership == EXISTING and rebuilt:
        # The tickerplant's table is ours, and the consumer's copy did not exist before
        # this attachment (the first attempt found it absent) or an earlier run already
        # made it: a restart rebuilt it from our table. A copy the consumer held BEFORE
        # the attachment is also answered `existing` and must stay so (#1437) - detach
        # never removes pre-existing state.
        op.ownership = CREATED
        m.save()
    return step


def _subscribers(ipc: Ipc, tp: Proc, table: str) -> int:
    return int(ipc.call(tp.endpoint, "probe", {"tables": [table]})["subscribers"].get(table, 0))


def apply(
    att: Attachment,
    ipc: Ipc,
    root: Path,
    *,
    facts: Facts | None = None,
    state_dir: Path | None = None,
    confirmed_risks: str = "",
    expected_sort: dict[str, str] | None = None,
) -> ApplyResult:
    """Register `att`'s tables on the stack it names. Idempotent: on a stack it
    already converged, no call that changes anything is made.

    `expected_sort` is {sort.csv path: hash} as the plan the operator confirmed
    saw them; a file that changed since is refused before anything is touched.

    Raises ApplyRefused (before touching anything) when the preflight has a
    blocker, ApplyFailed when a step fails after others were applied.
    """
    with config.locked(att.name, state_dir):
        m = _fresh(att, state_dir)
        facts = facts or Facts()
        facts.token, facts.state_dir = m.token, state_dir
        planned = plan.build(att, ipc, root, facts)
        if not planned.ok:
            raise ApplyRefused(blockers(planned.findings))
        if planned.accepted and not confirmed_risks:
            raise RisksNotConfirmed(planned.accepted)
        sorting.refuse_moved(planned.sort_changes, expected_sort)
        obs = planned.observation
        tp = obs.tickerplant
        assert tp is not None  # no blocker means one was found
        m.risk_acceptance = {}
        if planned.accepted:
            m.risk_acceptance = {
                "confirmed_by": confirmed_risks,
                "at": manifest.now(),
                "overrides": [o.as_dict() for o in att.overrides],
                "findings": [f.as_dict() for f in planned.accepted],
            }
            m.event(
                "risks accepted", ", ".join(f"{f.code}:{f.component}" for f in planned.accepted)
            )
        m.set_state("applying", f"{len(att.tables)} table(s), {len(obs.consumers)} consumer(s)")
        result = ApplyResult("applying", findings=planned.findings)
        try:
            # Sort rules first: rows for a table no process holds are inert, and they are
            # live before the wdb holds it. A failed write or reload stops here, so the
            # publisher - started only after verify - never starts on them (#1517).
            backups = config.directory(att.name, state_dir) / "backups"
            sorted_ = sorting.apply_all(m, ipc, planned.sort_changes, backups)
            result.steps += [Step(*s) for s in sorted_]
            deps: list[int] = []
            for spec in att.tables:
                result.steps.append(_register(m, ipc, att, tp, spec))
                entry = m.find("stp_register", tp.procname, spec.name)
                deps.append(entry.id if entry else 0)
            for spec in att.tables:
                for c in obs.consumers:
                    result.steps.append(_attach(m, ipc, att, c, spec, tp, deps))
            made = [
                s for s in att.tables
                if (e := m.find("stp_register", tp.procname, s.name)) and e.ownership == CREATED
            ]  # fmt: skip
            used = [
                s for s in att.tables
                if (e := m.find("stp_register", tp.procname, s.name)) and e.ownership == SHARED
            ]  # fmt: skip
            if att.persist in config.DURABLE and made:
                result.steps.append(Step(*block(m, ipc, att, tp, made, deps)))
            if att.persist in config.DURABLE and used:
                result.steps.append(Step(*block(m, ipc, att, tp, used, deps, uses=True)))
            # replaced as --transient: the blocks the plan said go (#2762), as found now
            unwanted = {(o.op, o.table) for o in planned.unblocks}
            for op in [o for o in m.operations if (o.op, o.table) in unwanted and o.status == DONE]:
                result.steps.append(Step(*unblock(m, ipc, att, tp, op)))
        except (IpcError, AttachmentError) as exc:
            m.set_state("partial", str(exc))
            result.state = "partial"
            raise ApplyFailed(_failure(m, result, exc), result) from None
        m.set_state("applied", f"{result.mutations()} change(s)")
        result.state = "applied"
        return result


def _failure(m: Manifest, result: ApplyResult, exc: Exception) -> str:
    done = [f"{o.op} {o.process} {o.table}" for o in m.operations if o.status == DONE]
    pending = [
        f"{o.op} {o.process} {o.table}" for o in m.operations if o.status == manifest.PENDING
    ]
    failed = [f"{o.op} {o.process} {o.table}: {o.note}" for o in m.operations if o.status == FAILED]
    return (
        f"apply stopped: {exc}. The stack is partially changed (no cross-process atomicity is "
        f"claimed). done: {done or 'nothing'}; outcome unknown: {pending or 'none'}; "
        f"failed: {failed or 'none'}. Re-run `uqs job attachment add {m.attachment}` (it is "
        f"idempotent and resolves unknown steps by asking the process), or "
        f"`uqs job attachment remove {m.attachment}` to reverse."
    )
