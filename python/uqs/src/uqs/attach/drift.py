"""Drift: what makes reversing an attachment unsafe or unprovable right now -
a table no longer the shape it was created with, an ownership record that is
missing or another's, a user still depending on it - on the tickerplant's
ledger, or in another saved attachment the ledger forgot (#2764) - a
schema-file block edited since. Split from detach.py, which acts on what this finds."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

from uqs.attach import block_swap, config, live, persist, retain, schema_files, sorting
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.facts import Host
from uqs.attach.manifest import CREATED, DONE, PENDING, SHARED, Manifest, Op
from uqs.attach.outcome import BLOCKS, CONSUMER_OPS
from uqs.attach.remote import Ipc
from uqs.attach.schema import differences
from uqs.attach.topology import Observation, Proc


@dataclass(frozen=True)
class Blocker:
    component: str
    reason: str
    action: str


def plant_ours(obs: Observation, m: Manifest) -> set[str]:
    """The tables whose tickerplant record carries this attachment's token. A
    consumer's copy of such a table is ours too, even with no record of its own:
    a consumer that restarted rebuilt it from the tickerplant."""
    tp = (obs.tickerplant.probe or {}) if obs.tickerplant else {}
    return {t for t, led in tp.get("owned", {}).items() if led.get("token") == m.token}


def own_use(att: Attachment, obs: Observation, m: Manifest, ipc: Ipc) -> frozenset[str]:
    """The tables whose tickerplant record may list this attachment among the users of its
    OWN table: a restart read the `+uses` block it wrote before the table became its own.

    The record names users, and another machine may have an attachment of the same name. So
    only a table a +uses step of this manifest lists counts, and not when that name was
    also put there by another token: one that joined (`joined`, live.same_name), or one
    whose +uses block is in the schema file. A file that cannot be read says nothing."""
    tp = obs.tickerplant
    owned = ((tp.probe or {}) if tp else {}).get("owned", {})
    procs = {tp.procname: tp} if tp else {}
    return frozenset(
        t
        for t, record in owned.items()
        if att.name in record.get("users", [])
        and record.get("created") == live.RESTORED  # only a restart reads a block
        and not live.same_name(record, att.name, m.tokens)
        and block_swap.own_uses(m, t, ipc, procs)
    )


def drift(
    att: Attachment,
    obs: Observation,
    m: Manifest,
    ipc: Ipc,
    forget: frozenset[str] = frozenset(),
    own: frozenset[str] = frozenset(),
) -> list[Blocker]:
    """Everything that makes a reversal unsafe or unprovable right now. The processes in
    `forget` are gone for good - detach refused any that discovery still lists - so
    nothing on them is left to verify."""
    found: list[Blocker] = []
    procs = {p.procname: p for p in obs.asked()}
    listed = retain.listed(obs)
    for op in m.operations:
        if op.status not in (DONE, PENDING) or op.ownership not in (CREATED, SHARED):
            continue
        if op.process in forget:
            continue
        if op.op in sorting.SORT_OPS:
            continue  # a file, not a process: sorting.blockers judges it
        if op.op in BLOCKS:
            found += _block(att, m, op, ipc, procs)
        elif (proc := procs.get(op.process)) is None or not proc.up:
            gone = op.ownership == SHARED and listed is not None and op.process not in listed
            found.append(
                Blocker(
                    op.process,
                    "not reachable, so what this attachment created there cannot be verified",
                    f"start {op.process}, or remove {op.table} by hand once it is safe"
                    + f"; if {op.process} was removed from the stack for good, detach with "
                    f"--forget-consumer {op.process}" * gone,
                )
            )
        elif op.ownership == CREATED and op.op != "consumer_subscribe":  # the table is not ours
            found += _table_state(att, m, op, proc, plant_ours(obs, m), own)
    plant = {o.table: o.ownership for o in m.operations if o.op == "stp_register"}  # #1472
    for op in m.operations:
        if op.process in forget:
            continue
        if op.op in CONSUMER_OPS and op.ownership == CREATED and op.status in (DONE, PENDING):
            if plant.get(op.table) != CREATED:  # the consumer's own table, not the first
                found.append(
                    Blocker(
                        op.process,
                        f"{op.table} was attached here through a tickerplant table this "
                        "attachment does not own",
                        "removing that subscription needs a tickerplant-side change this "
                        "workflow does not make; unsubscribe by hand",
                    )
                )
    return found


def not_gone(m: Manifest, obs: Observation, forget: frozenset[str]) -> list[Blocker]:
    """Why a process in `forget` may not be gone for good: discovery still lists it, or the
    tickerplant still sends one of its tables to more processes than the ones that answer
    here as subscribed - a consumer that runs while discovery lost it holds such a handle."""
    listed = retain.listed(obs) or frozenset()
    out = [
        Blocker(
            process,
            f"--forget-consumer {process}: it is still in the stack's discovery, so it was not "
            "removed for good - nothing was changed",
            "start it and detach without --forget-consumer, or remove it from the stack first",
        )
        for process in sorted(forget & listed)
    ]
    tp = obs.tickerplant
    handles = ((tp.probe or {}) if tp else {}).get("subscribers", {})
    for process in sorted(forget - listed):
        tables = {o.table for o in m.operations if o.process == process and o.op in CONSUMER_OPS}
        for table in sorted(tables):
            known = [
                p.procname for p in obs.asked() if table in (p.probe or {}).get("subscribed", [])
            ]
            # a chained tickerplant that holds the table takes it from this one. A filtered
            # subscription is not among `subscribers`, and which process holds it is not
            # known: so many of the known ones explain no handle
            known += [p.procname for p in obs.chained if table in (p.probe or {}).get("tables", [])]
            filtered = int(((tp.probe or {}) if tp else {}).get("filtered", {}).get(table, 0))
            explained = max(0, len(known) - filtered)
            if (found := int(handles.get(table, 0))) > explained:
                out.append(
                    Blocker(
                        process,
                        f"--forget-consumer {process}: the tickerplant sends {table} to {found} "
                        f"subscriber(s), and {explained} are accounted for "
                        f"({', '.join(known) or 'none'}"
                        + f"; {filtered} of them may be filtered"
                        * bool(filtered)
                        + f"), so {process} may still be running "
                        "although discovery does not list it - nothing was changed",
                        f"if {process} runs, get it back into discovery (restart it) and detach "
                        "without --forget-consumer; if another process holds that subscription, "
                        "stop it first",
                    )
                )
    return out


def _block(att: Attachment, m: Manifest, op: Op, ipc: Ipc, procs: dict[str, Proc]) -> list[Blocker]:
    specs = tuple(s for s in att.tables if s.name in op.table.split(","))
    record = persist.BlockRecord(**op.post)
    try:
        file = schema_files.file_of(record.path, record.process, ipc, procs)
        # a block an earlier unblock cut, then was killed before it journaled it: not drift
        resumed = op.note == retain.REMOVING and persist.is_gone(record, att, m.token, file)
        problems = [] if resumed else persist.problems(record, att, m.token, specs, file)
    except AttachmentError as exc:  # the tickerplant that holds it cannot be asked
        problems = [str(exc)]
    where = record.path + (f" on {record.process}" if record.process else "")
    again = (
        f"run `uqs job attachment add {att.name} --no-start`, which records {where} as it is "
        f"now ({retain.REOPENS}), then detach again"
    )
    return [
        Blocker(
            "schema file",
            p,
            # nothing is published here (after publication detach keeps the block), so taking
            # an edited one out is safe; add writes it back and records the file as it is
            f"restore the block in {where} as it was written, or take all of it out; then {again}"
            if "was edited" in p
            else "leave that block; remove the attachment on that machine first (`uqs job "
            f"attachment remove {att.name}` there), then {again}"
            if "another machine's" in p
            else again,
        )
        for p in problems
    ]


def _table_state(att: Attachment, m: Manifest, op: Op, proc: Proc, ours: set[str],
                 own: frozenset[str] = frozenset()) -> list[Blocker]:  # fmt: skip
    p, t = proc.probe or {}, op.table
    seen = p.get("schemas", {}).get(t, [])
    if not seen:
        return []  # already gone: a retry after a partial rollback; the q operation says "absent"
    out: list[Blocker] = []
    if differences(att.table(t), seen):
        out.append(
            Blocker(
                proc.procname,
                f"{t} no longer has the shape this attachment created",
                "it was altered by someone else; leave it, or drop it by hand",
            )  # fmt: skip
        )
    ledger = p.get("owned", {}).get(t)
    follows = op.op == "consumer_attach" and op.table in ours
    if (ledger is None and not follows) or (ledger is not None and ledger.get("token") != m.token):
        out.append(
            Blocker(
                proc.procname,
                f"{t} carries no ownership record of this attachment",
                "ownership cannot be established; leave it. If a restart dropped the table and "
                f"another attachment made it since, `uqs job attachment add {att.name} --no-start` "
                f"records that ({retain.REOPENS}), then detach again",
            )  # fmt: skip
        )
    # its own name, when only its own +uses block put it there (own_use; the plant's record only)
    elif ledger is not None and (
        users := [
            u + " (of another machine)" * (u == att.name)
            for u in ledger.get("users", [])
            if u != att.name or op.op != "stp_register" or t not in own
        ]
    ):
        out.append(
            Blocker(
                proc.procname,
                f"{t} is used by attachment(s) {', '.join(users)}",
                "detach those first, or keep the table. If one's manifest was lost, or it is "
                f"gone with its machine: a restart of {proc.procname} forgets a use it only "
                "holds in memory; on the tickerplant, first take that attachment's `+uses` block "
                "out of the schema file if it left one, which defines no table",
            )  # fmt: skip
        )
    return out


def forgotten_users(
    att: Attachment,
    obs: Observation,
    m: Manifest,
    state_dir: Path | None,
    host: Host | None = None,
) -> list[Blocker]:
    """Other attachments saved beside this one, on the same stack, that still use a
    table this one created - a done SHARED `stp_register` of it (or one retried, its answer
    lost) on the same tickerplant - while the tickerplant's ledger record no longer lists
    them (#2764).

    stp_unregister.q refuses to remove a table whose record names a user, but the
    record is all it can see: a tickerplant restart rebuilds it from the creator's
    block, and only a user's `+uses` block puts the user back - which a --transient
    user does not write. So this machine's own manifests are asked as well, and a
    rollback that would drop the table under such a user is refused. Scoped to the
    stack - its id on the same machine (`Host.same_machine`, #3177): another stack's
    table of the same name is another table, and so is one on another host's stack
    6000. A user on
    another machine, or saved under another attach directory, is not seen here; its
    start gate refuses it once its use is forgotten (live.forgotten)."""
    tp = obs.tickerplant
    if tp is None:
        return []  # the caller refuses an unreadable stack before asking
    mine = {
        o.table
        for o in m.operations
        if o.op == "stp_register" and o.ownership == CREATED and o.status in (DONE, PENDING)
        and o.process == tp.procname
    }  # fmt: skip
    if not mine:
        return []
    probe, found, here = tp.probe or {}, [], host or Host()
    for other in config.names(state_dir):
        if other == att.name or not Manifest.exists(other, state_dir):
            continue
        try:
            theirs = config.load(other, state_dir).stack
            if theirs.id != att.stack.id or not here.same_machine(theirs.host, att.stack.host):
                continue
            om = Manifest.load(other, state_dir)
        except AttachmentError as exc:  # unreadable: whether it uses the table is unknown
            found.append(
                Blocker(
                    other,
                    f"attachment {other} cannot be read ({exc}), so whether it still uses "
                    f"{', '.join(sorted(mine))} cannot be told",
                    f"repair or remove attachment {other}, then detach {att.name} again",
                )
            )
            continue
        for op in om.operations:
            if (
                op.op == "stp_register" and op.ownership == SHARED and op.status in (DONE, PENDING)
                and op.process == tp.procname and op.table in mine
                and not live.listed_user(probe, op.table, other, om.token)
            ):  # fmt: skip
                found.append(
                    Blocker(
                        tp.procname,
                        f"attachment {other} ({om.state}) uses {op.table}, but the tickerplant "
                        "no longer lists it among the table's users: a restart forgot its use",
                        f"detach {other} first, or let it re-apply (`uqs job attachment add "
                        f"{other}`), which joins the table again",
                    )
                )
    return found
