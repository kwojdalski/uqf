"""The persistence checks: can the attachment's schema-file block be added, and
what a runtime-only registration costs. Split from preflight_components.py,
whose per-component checks preflight.py runs beside these."""

from __future__ import annotations

from pathlib import Path

from uqs.attach import block_text, durability
from uqs.attach.config import Attachment, unreplaceable
from uqs.attach.facts import Facts
from uqs.attach.findings import Finding
from uqs.attach.manifest import EXISTING, SHARED
from uqs.attach.topology import Observation, Proc, probe_dir


def runtime_only(att: Attachment, facts: Facts) -> str:
    """What a runtime-only registration costs, said in the plan and in verify's
    output alike. The recovery is the same wherever the stack is: stop the
    publisher, then re-apply - a re-apply with it still running is refused
    (workflow.refuse_running_unregistered, #2765). With the stack elsewhere
    (#1651) nothing on this machine sees its tickerplant restart, so noticing
    it is the operator's too."""
    proc = att.publisher.procname
    said = (
        "runtime-only: restarting the tickerplant DROPS the registration, and rows the "
        "publisher sends after it are dropped; the attachment then reports registration-lost "
        f"and must be re-applied: stop {proc} (`uqs stop {proc} --base-port {att.stack.id}`), "
        f"then re-apply (`uqs job attachment add {att.name}`) - the attach re-verifies before "
        "it starts the publisher, a bare `uqs start` does not"
    )
    if facts.host.is_local(att.stack.host):
        return said
    return said + (
        f". The stack is on {att.stack.host}, and nothing on this machine is told when its "
        "tickerplant restarts"
    )


def persistence(att: Attachment, obs: Observation, facts: Facts) -> list[Finding]:
    """Can the block be added? A path on another machine is never looked for
    here: only `remote-schema-file`, where the tickerplant reads and appends to
    its own file, persists to a stack elsewhere (#1651)."""
    tp = obs.tickerplant
    if att.persist == "runtime-only":
        return [Finding("warning", "RUNTIME_ONLY", "schema", runtime_only(att, facts))]
    path = probe_dir((tp.probe or {}) if tp else {}, "schemafile")
    if not path:
        return _unavailable("the tickerplant was not started with -schemafile")
    if att.persist == "remote-schema-file":
        by, read = tp.procname if tp else "the tickerplant", facts.schema
        if read is None or read.error:
            return _unavailable(f"{by} could not read it: {read.error if read else 'not asked'}")
        if read.text is None:
            return _unavailable(f"{read.path} does not exist on {att.stack.host}")
        if not read.writable:
            return _unavailable(
                f"{read.path} is not writable by {by}'s user, or the directory holding it is not "
                "(a change writes a backup and a copy beside it)"
            )
        return _judge(
            att, tp, facts, read.path, read.text, f"{by} will append a marked block to it"
        )
    at = _tickerplant_host(att, obs, facts)
    if not facts.host.is_local(at):
        return _unavailable(
            f"the schema file is on {at}; this machine cannot edit it",
            f"give --schema-writer tickerplant to have {tp.procname if tp else 'the tickerplant'} "
            "append the block to its own file, or --transient to accept losing the "
            "registration on a restart, or run uqs on the stack's machine",
        )
    if not Path(path).is_file():
        return _unavailable(f"{path} does not exist on this machine")
    if why := unreplaceable(Path(path).resolve()):  # persist writes the link's target
        return _unavailable(why)
    text = Path(path).read_text(errors="replace")
    return _judge(att, tp, facts, path, text, "a marked block will be added")


def _tickerplant_host(att: Attachment, obs: Observation, facts: Facts) -> str:
    """The machine the tickerplant's schema file is on: where discovery lists it, not the
    stack's host - it may run on a second machine.
    shortcut: one listed at the stack's host, or where a consumer is, is taken to be on the
    stack's machine; judge every name by address if a stack spells one machine twice."""
    tp = obs.tickerplant
    if tp is None:
        return att.stack.host
    at, beside = tp.endpoint.host, (p.endpoint.host for p in obs.consumers)
    if any(facts.host.known_same(at, n) for n in (att.stack.host, *beside)):
        return att.stack.host
    return at


def _judge(
    att: Attachment, tp: Proc | None, facts: Facts, path: str, text: str, will: str
) -> list[Finding]:
    """The file can be written: is the block there already, or is it a file uqf
    rebuilds? And would a restart restore each table (durability.py)? A table this
    attachment would only share, with a creator whose registration no block in
    the file defines, is runtime-only whatever block this one writes (#2759). One
    it would adopt gets no block at all: the stack's own definition restores it
    (STACK_DEFINES), or nothing does (#2763)."""
    if half := block_text.unclosed(text):  # apply refuses it: so does the plan (ATTACH-12)
        return _unavailable(
            f"{path} has a BEGIN marker for {half} and no END, so apply would write nothing",
            "restore the block's END marker (or take the half block out), then plan again",
        )
    if "GENERATED" in text[:400] and block_text.locate(text, att.name) is None:
        return _unavailable(
            f"{path} is generated (uqf rebuilds it from plant_tables.q on every start); "
            "persist through `uqs job install` / `runtime prepare` instead"
        )
    verdicts = durability.from_plan(att, (tp.probe or {}) if tp else {}, facts.token, text)
    out = [
        Finding("warning", RUNTIME_ONLY_CODES[v.ownership], "schema", v.why, "",
                {"table": v.table})
        for v in verdicts
        if not v.restored
    ]  # fmt: skip
    out += [
        Finding("info", "STACK_DEFINES", "schema", f"{path} defines {v.table} outside any "
                "uqs-attach block, so a restart restores it; no block is added for it",
                "", {"table": v.table})
        for v in verdicts
        if v.restored and not v.blocked
    ]  # fmt: skip
    kept = [v.table for v in verdicts if v.restored and v.blocked]
    if block_text.locate(text, att.name) is not None:
        out.append(
            Finding(
                "info",
                "ALREADY_PERSISTED",
                "schema",
                f"{path} already holds this attachment's block",
            )
        )
    elif kept and len(kept) < len(verdicts):
        out.append(
            Finding("info", "WILL_PERSIST", "schema", f"{path}: {will}, which keeps "
                    f"{', '.join(kept)} across a restart")
        )  # fmt: skip
    elif kept:
        out.append(Finding("info", "WILL_PERSIST", "schema", f"{path}: {will}"))
    return out


#: The warning for a table a restart would drop, by what apply records of it.
RUNTIME_ONLY_CODES = {SHARED: "SHARED_RUNTIME_ONLY", EXISTING: "ADOPTED_RUNTIME_ONLY"}


def _unavailable(
    why: str, action: str = "choose --transient to accept losing it on restart, or fix the above"
) -> list[Finding]:
    return [
        Finding(
            "blocker",
            "PERSIST_UNAVAILABLE",
            "schema",
            f"cannot persist the table across a tickerplant restart: {why}",
            action,
        )
    ]
