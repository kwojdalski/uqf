"""The schema-file step of apply: the block that makes a registration survive a
tickerplant restart, appended from this machine or - with `remote-schema-file` -
by the tickerplant to its own file (#1651). Split from apply.py; the step is
returned as the fields of apply.Step, as sorting.apply_all returns its own.

A durable attachment replaced as `--transient` (#2762) wants no block, and the
one it wrote is taken out by the same step, on detach's terms (detach.py):
before any publication its own block is removed, hash checked; after it the
block stays - replay and a restart need the registration - so the replacement
is refused (`after_publication`). The `+uses` block only says the attachment
depends on a shared table, and goes either way, as detach's `_retain` takes it.

Whose a table is can change under a durable attachment: a --transient creator's
table is gone after a tickerplant restart, and the user that applies next creates
it. Its blocks then say what is no longer true, so `recompute` takes out each of
its OWN blocks that lists other tables than it should, before `block` writes the
right one; another attachment's block is never read as its own (the marker names it).
"""

from __future__ import annotations

from dataclasses import asdict

from uqs.attach import config, live, persist, schema_files
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.evidence import evidence
from uqs.attach.facts import Host
from uqs.attach.findings import Finding
from uqs.attach.manifest import (
    CREATED,
    DONE,
    FAILED,
    PENDING,
    REMOVING,
    REVERTED,
    SHARED,
    Manifest,
    Op,
)
from uqs.attach.outcome import BLOCKS, unresolved_blocks
from uqs.attach.remote import Ipc, IpcError
from uqs.attach.schema import TableSpec
from uqs.attach.topology import Observation, Proc, probe_dir


def block(
    m: Manifest, ipc: Ipc, att: Attachment, tp: Proc, specs: list[TableSpec], deps: list[int],
    uses: bool = False,
) -> tuple[str, str, str, str, str]:  # fmt: skip
    """The schema-file block for the tables this attachment created - or, with
    `uses`, the `+uses` block for the ones it shares, so the dependency is back
    after a restart too (#1446). With `remote-schema-file` the tickerplant
    appends it to its own file (schema_files.RemoteFile, #1651)."""
    kind, ownership = ("schema_uses", SHARED) if uses else ("schema_block", CREATED)
    marker = persist.uses_name(att.name) if uses else att.name
    path = probe_dir(tp.probe or {}, "schemafile")
    name = ",".join(s.name for s in specs)
    prior = m.done(kind, "schema-file", name)
    if prior is not None:
        record = persist.BlockRecord(**prior.post)
        try:
            found = persist.problems(
                record, att, m.token, tuple(specs),
                schema_files.file_of(record.path, record.process, ipc, {tp.procname: tp}),
            )  # fmt: skip
        except AttachmentError as exc:
            found = [str(exc)]
        if not found:
            return (kind, path, name, "already", "")
    op = m.begin(kind, "schema-file", name, {"path": path, "by": _writer(att, tp)}, deps)
    where: str | schema_files.File = path
    if att.persist == "remote-schema-file":
        where = schema_files.RemoteFile(ipc, tp.endpoint, path)
    try:
        present = persist.present(where, marker)
        if not present and op.ownership:
            op.ownership, op.post = "", {}  # an earlier write's block is gone from the file
            m.save()
        if uses:
            record = persist.write_uses(att, m.token, tuple(s.name for s in specs), where)
        else:
            record = persist.write(att, m.token, tuple(specs), where)
    except IpcError as exc:
        # The tickerplant may have appended the block and its answer been lost: unknown,
        # as apply's other remote steps journal it, and never `failed`, which a detach
        # reads as nothing to take back (#2905). outcome.unresolved_blocks settles it.
        m.finish(op, PENDING, note=f"outcome unknown: {exc.reason}")
        raise AttachmentError(f"the schema file {path}: {exc}") from None
    except (OSError, AttachmentError) as exc:
        m.finish(op, FAILED, note=str(exc))
        raise AttachmentError(f"the schema file {path}: {exc}") from None
    m.finish(op, DONE, ownership, asdict(record))
    if present:
        return (kind, path, name, "already", "the block was already there")
    return (kind, path, name, "created", f"block added to {path} by {_writer(att, tp)}")


def _writer(att: Attachment, tp: Proc) -> str:
    """Who appends the block: this machine, or the tickerplant to its own file."""
    return tp.procname if att.persist == "remote-schema-file" else "uqs"


def recompute(
    m: Manifest, ipc: Ipc, att: Attachment, tp: Proc, made: list[TableSpec], used: list[TableSpec]
) -> list[tuple[str, ...]]:
    """Take out this attachment's blocks that do not list the tables it creates (`made`)
    and shares (`used`) now, for `block` to write the ones that do. Only a block exactly
    as this attachment's token writes it is cut; an edited one is refused. A cut and the
    append after it are two changes: stopped in between, the manifest says the block is
    out, the attachment is not verified, and the next apply writes the new one."""
    want = {"schema_block": ",".join(s.name for s in made),
            "schema_uses": ",".join(s.name for s in used)}  # fmt: skip
    stale = [
        o for o in m.operations
        if o.op in BLOCKS and o.status != REVERTED and o.table != want[o.op]
    ]  # fmt: skip
    procs = {tp.procname: tp}
    if any(not o.ownership for o in stale):
        found = unresolved_blocks(att, m, ipc, procs, save=True)
        if any(o.status == PENDING and not o.ownership for o in stale):
            raise AttachmentError("; ".join(f"{why}: {action}" for _, why, action in found))
    steps = []
    for op in [o for o in stale if o.ownership and o.status != REVERTED]:
        for table in set(op.table.split(",")) & {s.name for s in made}:
            # a restart that read the old +uses block made it a user of its own table
            if op.op == "schema_uses" and live.listed_user(tp.probe or {}, table, att.name):
                ipc.call(tp.endpoint, "ledger_leave", {"table": table, "attachment": att.name})
        specs = tuple(s for s in att.tables if s.name in op.table.split(","))
        record = persist.BlockRecord(**op.post)
        try:
            file = schema_files.file_of(record.path, record.process, ipc, procs)
            if persist.problems(record, att, m.token, specs, file):
                # changed outside the block is no reason to keep it: read it again, as `block` does
                fresh = persist.left(att, m.token, specs, file, op.op == "schema_uses")
                if fresh is None:
                    m.finish(op, REVERTED, note="the block was gone from the file")
                    continue
                op.post = asdict(fresh)
        except (OSError, AttachmentError) as exc:
            raise AttachmentError(f"the schema file {record.path}: {exc}") from None
        steps.append(unblock(m, ipc, att, tp, op, "the tables it creates or shares changed"))
    return steps


#: The blocker for a block a `--transient` replacement cannot take back (#2762).
AFTER_PUBLICATION = "BLOCK_AFTER_PUBLICATION"


def unwanted(m: Manifest | None, att: Attachment) -> list[Op]:
    """The blocks this attachment wrote that its persist mode no longer wants:
    every one in place, when a replacement made it runtime-only."""
    if m is None or att.persist in config.DURABLE:
        return []
    return [o for o in m.operations if o.op in BLOCKS and o.status == DONE]


def after_publication(
    att: Attachment, blocks: list[Op], obs: Observation, ipc: Ipc, host: Host
) -> list[Finding]:
    """A blocker when the tables were published and one of `blocks` is the
    attachment's own: a restart and the log's replay need that registration, so
    it stays, as a detach after publication keeps it. Publication is read off
    the stack (evidence.py), and what cannot be read counts as publication."""
    if not any(o.op == "schema_block" for o in blocks):
        return []
    ev = evidence(att, obs, host, ipc)
    if not ev.published:
        return []
    own = next(o for o in blocks if o.op == "schema_block")
    # A finished step's post is the BlockRecord, which names the tickerplant that
    # changed its own file in `process` ("" for a file here); `by` is only in `pre`.
    path = own.post.get("path", "")
    writer = "tickerplant" if own.post.get("process") else "cli"
    return [
        Finding(
            "blocker", AFTER_PUBLICATION, "schema",
            f"--transient would leave {att.name}'s block in {path or 'the schema file'} "
            "without the configuration that wrote it, and the block cannot be removed: "
            f"its tables were published ({'; '.join(ev.reasons + ev.unknown)}), so a "
            "tickerplant restart and the log's replay need the registration it restores. "
            "A block is kept after publication, as `uqs job attachment remove` keeps it",
            f"keep it durable: `uqs job attachment add {att.name} --replace "
            f"--schema-writer {writer}`, the writer that appended the block",
        )
    ]  # fmt: skip


def unblock(
    m: Manifest, ipc: Ipc, att: Attachment, tp: Proc, op: Op,
    why: str = "the attachment was replaced as --transient",
) -> tuple[str, ...]:  # fmt: skip
    """Take `op`'s block out of the file it is in - only as it was written (the
    hash checks of persist.remove) - and journal it reverted."""
    specs = tuple(s for s in att.tables if s.name in op.table.split(","))
    record = persist.BlockRecord(**op.post)
    try:
        file = schema_files.file_of(record.path, record.process, ipc, {tp.procname: tp})
        # journaled first, as retain.unblock does: a retry after a kill between the cut and the
        # journal finds the block gone by its own hand, not an operator's, and finishes
        resumed = op.note == REMOVING
        if not resumed:
            op.note = REMOVING
            m.save()
        if not (resumed and persist.is_gone(record, att, file)):
            persist.remove(record, att, m.token, specs, file)
    except (OSError, AttachmentError) as exc:
        raise AttachmentError(f"the schema file {record.path}: {exc}") from None
    m.finish(op, REVERTED, note=f"removed: {why}")
    return (op.op, record.path, op.table, "removed", f"block removed from {record.path}")
