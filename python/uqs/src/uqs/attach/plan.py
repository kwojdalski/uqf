"""Plan: identify the stack, the job, the tables and every affected component,
and say what applying would change. Makes no mutation - the stack is only ever
asked `probe`.

A plan is a value: `as_dict()` is what `--json` prints and what tests assert
on, and the CLI renders the same thing for a person. It carries the findings
of the preflight, so "can I apply this" is `plan.ok`, not a second question.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

from uqs.attach import (
    apply_schema,
    block_swap,
    durability,
    native,
    overrides,
    preflight,
    schema_files,
    sort_plan,
)
from uqs.attach.config import DURABLE, Attachment
from uqs.attach.findings import Finding, blockers
from uqs.attach.manifest import CREATED, DONE, EXISTING, RETAINED, SHARED, Manifest, Op
from uqs.attach.preflight_persistence import RUNTIME_ONLY_CODES
from uqs.attach.remote import Ipc
from uqs.attach.topology import Observation, Proc, observe, probe_dir


@dataclass
class Plan:
    attachment: Attachment
    observation: Observation
    findings: list[Finding]
    publisher_port: preflight.PublisherPort
    #: the manifest's token, "" before the first apply
    token: str = ""
    #: problems with the attachment's own overrides: stale, not allowed, no longer needed
    override_problems: list[overrides.Problem] = field(default_factory=list)
    #: what attaching does to the stack's sort.csv for tables that declare a sort rule (#1517)
    sort_changes: list[sort_plan.Change] = field(default_factory=list)
    #: every file attaching writes, the publisher's identity and its startup policy
    native: dict = field(default_factory=dict)
    #: the blocks apply removes: a durable attachment replaced as --transient (#2762)
    unblocks: list[Op] = field(default_factory=list)
    #: what apply does to this attachment's own blocks that list other tables than they
    #: should now (apply_schema.planned), as rows of `changes`
    restated: list[dict] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return not blockers(self.findings)

    @property
    def accepted(self) -> list[Finding]:
        return [f for f in self.findings if f.level == "accepted"]

    def _state(self, proc: Proc | None, table: str) -> str:
        if proc is None or not proc.up:
            return "unknown"
        return "present" if (proc.probe or {}).get("schemas", {}).get(table) else "absent"

    def changes(self) -> list[dict]:
        """The ordered changes applying would make, with what each can be
        undone as. `reversible_before` / `reversible_after` are about
        publication: before it, newly created empty state can be removed; after
        it, nothing is deleted (rows, logs and history are kept)."""
        att, obs, steps = self.attachment, self.observation, []
        # sort rows first: rows for a table no process holds yet are inert, and they are
        # live before any process holds it (apply.py)
        steps += [s for c in self.sort_changes if (s := c.step()) is not None]
        for spec in att.tables:
            tp = obs.tickerplant
            created = self._state(tp, spec.name) == "absent"
            ledger = ((tp.probe or {}).get("owned", {}) if tp else {}).get(spec.name)
            mine = bool(ledger and self.token and ledger.get("token") == self.token)
            steps.append(
                {
                    "process": att.stack.tickerplant or (tp.procname if tp else "?"),
                    "action": "register table"
                    if created
                    else "already registered by this attachment"
                    if mine
                    else "adopt existing table",
                    "table": spec.name,
                    "creates": created,
                    "reversible_before": "remove" if created else "n/a (pre-existing)",
                    "reversible_after": "retained" if created else "n/a (pre-existing)",
                    "needs_restart": False,
                }
            )
            for c in obs.consumers:
                made = self._state(c, spec.name) == "absent"
                # a table the consumer holds unsubscribed gets a subscription detach takes
                # back - through a tickerplant table that is ours (apply.py, #1459, #1527)
                undone = (created or mine) and spec.name not in (c.probe or {}).get(
                    "subscribed", []
                )
                before, after = (
                    ("unsubscribe, drop empty table", "retained")
                    if made
                    else ("unsubscribe", "unsubscribe (the table and its rows stay)")
                    if undone
                    else ("n/a", "n/a (pre-existing)")
                )
                steps.append(
                    {
                        "process": c.procname,
                        "action": "subscribe" + (" and create table" if made else ""),
                        "table": spec.name,
                        "creates": made,
                        "reversible_before": before,
                        "reversible_after": after,
                        "needs_restart": False,
                    }
                )
        tp = obs.tickerplant
        probe = (tp.probe or {}) if tp else {}
        # apply writes a block for the tables it creates or shares, never one it adopts
        # (durability.py, #2763): with only adopted tables there is no schema-file change
        ownership = durability.ownership_now(att, probe, self.token)
        blocked = [t.name for t in att.tables if ownership[t.name] != EXISTING]
        if self.restated:
            steps += self.restated
        elif att.persist in DURABLE and blocked:
            path = probe_dir(probe, "schemafile")
            by = f"{tp.procname if tp else 'the tickerplant'} appends" * (
                att.persist == "remote-schema-file"
            )
            # the tables a restart would restore, as preflight judged them (durability.py):
            # a shared table whose creator is runtime-only is not one of them (#2759)
            lost = {f.facts["table"] for f in self.findings if f.code == "SHARED_RUNTIME_ONLY"}
            kept = [t for t in blocked if t not in lost]
            steps.append(
                {
                    "process": "schema file",
                    "action": f"{by or 'append'} a marked block to {path}"
                    + (f" ({', '.join(sorted(lost))} stays runtime-only)" if lost else ""),
                    "table": ", ".join(kept) or "(none restored by a restart)",
                    "creates": True,
                    "reversible_before": "remove the block (hash checked)",
                    "reversible_after": "retained (restart and replay need it)",
                    "needs_restart": False,
                }
            )
        steps += [
            {
                "process": "schema file",
                "action": f"remove this attachment's {'+uses ' * (o.op == 'schema_uses')}"
                f"block from {o.post.get('path', '')} (--transient keeps none)",
                "table": o.table.replace(",", ", "),
                "creates": False,
                "reversible_before": "n/a (a removal)",
                "reversible_after": "n/a (a removal)",
                "needs_restart": False,
            }
            for o in self.unblocks
        ]
        return steps

    def components(self) -> list[dict]:
        obs = self.observation
        rows: list[tuple[str, Proc | None, str]] = [("discovery", obs.discovery, "read")]
        rows.append(("tickerplant", obs.tickerplant, "registers the table, logs it"))
        rows += [(c.proctype, c, "subscribes, persists") for c in obs.consumers]
        rows += [
            ("not managed", p, "unchanged until restarted") for p in obs.unmanaged + obs.chained
        ]
        out: list[dict] = [
            {
                "role": role,
                "procname": p.procname,
                "proctype": p.proctype,
                "endpoint": p.endpoint.label,
                "up": p.up,
                "effect": effect,
            }
            for role, p, effect in rows
            if p is not None
        ]
        out += [
            {
                "role": "other",
                "procname": s["procname"],
                "proctype": s["proctype"],
                "endpoint": s["hpup"],
                "up": None,
                "effect": "none until end of day",
            }
            for s in obs.others
        ]
        return out

    def health(self, m: Manifest) -> list[str]:
        """Where the stack no longer matches what the manifest says was applied -
        a restart without a persisted schema being the usual cause.

        Only an applied attachment is told to apply again. A detached one kept its
        registrations only as long as the tickerplant does (detach.py, #2766): one
        a restart dropped is reported as that, with nothing to repair. A rolled-back
        one has nothing left to check - every step is reverted."""
        procs = {p.procname: p for p in self.observation.procs()}
        blocked = {
            t
            for o in m.operations
            if o.op == "schema_block" and o.status in (DONE, RETAINED)
            for t in o.table.split(",")
        }
        said = []
        for op in self._registered(m):
            proc = procs.get(op.process)
            if proc is None or not proc.up:
                said.append(f"{op.process} is not reachable: {op.table} cannot be checked")
            elif not (proc.probe or {}).get("schemas", {}).get(op.table):
                if m.state == "detached":
                    said.append(_detached_lost(m, op.process, op.table, op.table in blocked))
                    continue
                said.append(
                    f"registration-lost: {op.process} no longer holds {op.table} "
                    "(restarted without the persisted schema?) - apply it again"
                )
        return said

    def lost(self, m: Manifest) -> list[tuple[str, str]]:
        """(process, table) for each registration the manifest records as applied
        that a process the plan reached no longer holds - what `health` reports
        as registration-lost. An unreachable process is not counted: nothing
        says what it holds."""
        procs = {p.procname: p for p in self.observation.procs()}
        return [
            (op.process, op.table)
            for op in self._registered(m)
            if (proc := procs.get(op.process)) is not None
            and proc.up
            and not (proc.probe or {}).get("schemas", {}).get(op.table)
        ]

    @staticmethod
    def _registered(m: Manifest) -> list:
        return [
            op
            for op in m.operations
            if op.op in ("stp_register", "consumer_attach") and op.status in (DONE, RETAINED)
        ]

    def as_dict(self, m: Manifest | None = None) -> dict:
        att = self.attachment
        extra: dict = {}
        if m is not None:
            extra = {
                "manifest": {
                    "state": m.state,
                    "operations": [
                        {
                            k: getattr(o, k)
                            for k in ("id", "op", "process", "table", "status", "ownership", "note")
                        }
                        for o in m.operations
                    ],
                },
                "health": self.health(m),
            }
        return extra | {
            "attachment": att.name,
            "ok": self.ok,
            "stack": {
                "base_port": att.stack.id,
                "host": att.stack.host,
                "discovery": f"{att.stack.discovery_host}:{att.stack.discovery_port}",
                "tickerplant": att.stack.tickerplant,
                "user": att.stack.user,
                "password_env": att.stack.password_env or "(TorQ default credential)",
            },
            "job": {"name": att.publisher.job, "process": att.publisher.procname, **att.origin},
            "publisher_port": self.publisher_port.port,
            "tables": [
                {"name": t.name, "columns": t.as_pairs(), "sort": t.sort_pairs()}
                for t in att.tables
            ],
            "sorting": [c.as_dict() for c in self.sort_changes],
            "persist": att.persist,
            "schema_writer": att.schema_writer,
            "native": self.native,
            "storage": att.storage.__dict__,
            "components": self.components(),
            "changes": self.changes(),
            "findings": [f.as_dict() for f in self.findings],
            "accepted_risks": [f.as_dict() for f in self.accepted],
            "override_problems": self.override_problems,
        }


def _detached_lost(m: Manifest, process: str, table: str, blocked: bool) -> str:
    """A registration a detached attachment kept that is gone: expected after a
    restart for a table no block defines, odd for one a block does."""
    if blocked:
        return (
            f"detached: {process} no longer holds {table} although {m.attachment}'s block "
            "defines it - check that the tickerplant reads that schema file at start; "
            f"{m.attachment} is detached, so there is nothing to apply"
        )
    return (
        f"detached: {process} no longer holds {table} - no block defines it, so a "
        f"restart dropped it, as detach said; {m.attachment} is detached, so there is "
        "nothing to apply"
    )


def own_publisher_running(att: Attachment, f: Finding) -> bool:
    """`f` says the attachment's OWN publisher is running. Apply must not run
    under it (rows published mid-registration may be lost), but it is what a
    started attachment looks like - so a re-run of a running attachment
    (workflow.already_running) and verify (#1444) both pass over it, and over
    no other blocker."""
    return f.code == "PUBLISHER_RUNNING" and f.component == att.publisher.procname


def publisher_port(att: Attachment, root: Path) -> preflight.PublisherPort:
    """stack id + the job's locked offset; provisional when the job is not in
    process_ports.csv yet (installing it appends the next free one)."""
    from uqs.model.registry import allocate_offsets, read_port_lock

    locked = read_port_lock(root)
    offsets = allocate_offsets([att.publisher.procname], locked)
    return preflight.PublisherPort(
        att.stack.id + offsets[att.publisher.procname], att.publisher.procname not in locked
    )


def restart_loses(att: Attachment, findings: list[Finding]) -> list[str]:
    """The tables a tickerplant restart would not restore, as preflight judged them
    (durability.py): each one a runtime-only warning names, and every table of a
    runtime-only attachment."""
    if att.persist not in DURABLE:
        return [t.name for t in att.tables]
    codes = set(RUNTIME_ONLY_CODES.values())
    return sorted({f.facts["table"] for f in findings if f.code in codes})


def build(att: Attachment, ipc: Ipc, root: Path, facts: preflight.Facts | None = None) -> Plan:
    """Observe the stack and check it. Read-only."""
    obs, structural = observe(att, ipc)
    port = publisher_port(att, root)
    facts = facts or preflight.Facts()
    facts.publisher = port
    if att.persist == "remote-schema-file" and obs.tickerplant and obs.tickerplant.up:
        facts.schema = schema_files.inspect(ipc, obs.tickerplant)
    changes, sort_findings = sort_plan.assess(att, obs, ipc, facts, root)
    found = structural + preflight.check(att, obs, facts) + sort_findings
    registry, preview = native.assess(
        att, obs, port, root, facts.state_dir, restart_loses(att, found)
    )
    found += registry
    # a durable attachment replaced as --transient: its blocks go, unless published (#2762)
    held = facts.token and Manifest.exists(att.name, facts.state_dir)
    m = Manifest.load(att.name, facts.state_dir) if held else None
    if m is not None:
        # as apply will find them, in this copy only: the plan writes nothing
        block_swap.adopt(att, m, ipc, {p.procname: p for p in obs.procs()}, save=False)
    unblocks = apply_schema.unwanted(m, att)
    if refused := apply_schema.after_publication(att, unblocks, obs, ipc, facts.host):
        found, unblocks = found + refused, []
    restated: list[dict] = []
    if att.persist in DURABLE and m is not None and obs.tickerplant and obs.tickerplant.up:
        owns = durability.ownership_now(att, obs.tickerplant.probe or {}, facts.token)
        want = {
            op: ",".join(t.name for t in att.tables if owns[t.name] == kind)
            for op, kind in (("schema_block", CREATED), ("schema_uses", SHARED))
        }
        restated = apply_schema.planned(m, att, obs.tickerplant, want)
    found, problems = overrides.evaluate(att.overrides, found)
    return Plan(att, obs, found, port, facts.token, problems, changes, preview, unblocks, restated)
