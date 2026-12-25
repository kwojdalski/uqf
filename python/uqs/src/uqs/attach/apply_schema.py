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
it. Its blocks then say what is no longer true, so `blocks` replaces each of its OWN
blocks that lists other tables than it should; another attachment's block is never
read as its own (the marker names it).
"""

from __future__ import annotations

from dataclasses import asdict
from pathlib import Path

from uqs.attach import block_swap, config, persist, schema_files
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
    RETAINED,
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
    prior = m.find(kind, "schema-file", name)
    if prior is not None and prior.status in (DONE, RETAINED) and prior.ownership:
        # judged by the hash of what was written, never by writing it again: an older uqs
        # worded the block another way. Only the rest of the file may have changed.
        try:
            record = _intact(ipc, att, m.token, prior, {tp.procname: tp})
        except AttachmentError:
            record = None  # edited, or not readable: the write below says which
        if record is not None:
            if prior.status != DONE or asdict(record) != prior.post:
                m.finish(prior, DONE, ownership, asdict(record))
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


def _where(att: Attachment, ipc: Ipc, tp: Proc) -> schema_files.File:
    """The schema file this attachment's blocks go into now."""
    path = probe_dir(tp.probe or {}, "schemafile")
    if att.persist == "remote-schema-file":
        return schema_files.RemoteFile(ipc, tp.endpoint, path)
    return schema_files.LocalFile(str(Path(path).resolve()))


def _same_file(op: Op, att: Attachment, tp: Proc) -> bool:
    """Whether the block `op` records is in the schema file the tickerplant reads now."""
    path, process = str(op.post.get("path", "")), op.post.get("process", "")
    now = probe_dir(tp.probe or {}, "schemafile")
    remote = att.persist == "remote-schema-file" and process == tp.procname
    return remote or path in (now, str(Path(now).resolve()))


def stale(m: Manifest | None, want: dict[str, str]) -> list[Op]:
    """The blocks in place, or of unknown outcome, for other tables than `want` names."""
    if m is None:
        return []
    return [
        o for o in m.operations
        if o.op in BLOCKS and o.status != REVERTED and o.table != want[o.op]
    ]  # fmt: skip


def blocks(
    m: Manifest, ipc: Ipc, att: Attachment, tp: Proc,
    made: list[TableSpec], used: list[TableSpec], deps: list[int],
) -> list[tuple[str, ...]]:  # fmt: skip
    """Make the schema file hold this attachment's blocks for the tables it creates
    (`made`) and shares (`used`) now.

    A block for other tables is REPLACED in one write (block_swap.swap): cut first, a
    refused or lost append would leave a published table that a restart then drops. A
    block no longer wanted is cut last, once the ones that are wanted are in. Every block
    to replace or cut is checked before anything is written, and only one exactly as this
    attachment wrote it is touched."""
    wanted = {"schema_block": made, "schema_uses": used}
    want = {kind: ",".join(s.name for s in specs) for kind, specs in wanted.items()}
    procs = {tp.procname: tp}
    block_swap.adopt(att, m, ipc, procs, save=True)
    old = stale(m, want)
    if any(not o.ownership for o in old):
        found = unresolved_blocks(att, m, ipc, procs, save=True)
        if any(o.status == PENDING and not o.ownership for o in old):
            raise AttachmentError("; ".join(f"{why}: {action}" for _, why, action in found))
    old = [o for o in old if o.ownership and o.status != REVERTED]
    swaps = {
        kind: ops
        for kind in BLOCKS
        if want[kind] and (ops := [o for o in old if o.op == kind and _same_file(o, att, tp)])
    }
    cuts = [o for o in old if not any(o in ops for ops in swaps.values())]
    for kind, ops in swaps.items():
        _swap(m, ipc, att, tp, ops, wanted[kind], check=True)
    for op in cuts:
        _intact(ipc, att, m.token, op, procs)
    steps: list[tuple[str, ...]] = []
    for kind, ops in swaps.items():
        # said before the write, for block_swap.adopt to know a block the journal misses
        for op in ops:
            op.pre = {**op.pre, "swap_to": want[kind]}
        m.save()
        steps += _swap(m, ipc, att, tp, ops, wanted[kind])
    for kind, specs in wanted.items():
        if specs and not any(s[0] == kind for s in steps):
            steps.append(block(m, ipc, att, tp, specs, deps, uses=kind == "schema_uses"))
    for op in cuts:
        fresh = _intact(ipc, att, m.token, op, procs)
        if fresh is None:
            m.finish(op, REVERTED, note="the block was gone from the file")
            continue
        op.post = asdict(fresh)
        steps.append(unblock(m, ipc, att, tp, op, "the tables it creates or shares changed"))
    return steps


def _intact(
    ipc: Ipc, att: Attachment, token: str, op: Op, procs: dict
) -> persist.BlockRecord | None:
    record = persist.BlockRecord(**op.post)
    try:
        file = schema_files.file_of(record.path, record.process, ipc, procs)
        return block_swap.intact(record, att, token, file)
    except (OSError, AttachmentError) as exc:
        raise AttachmentError(f"the schema file {record.path}: {exc}") from None


def _swap(
    m: Manifest, ipc: Ipc, att: Attachment, tp: Proc, ops: list[Op], specs: list[TableSpec],
    check: bool = False,
) -> list[tuple[str, ...]]:  # fmt: skip
    """Replace the block `ops` record by the one for `specs`. The journal follows the
    write in one save: stopped before it, the file holds the new block, which the next
    apply finds as written (block_swap.swap) and records. [] when there is no block to
    replace, for `block` to append one."""
    kind, uses, file = ops[0].op, ops[0].op == "schema_uses", _where(att, ipc, tp)
    records = [persist.BlockRecord(**o.post) for o in ops]
    try:
        record = block_swap.swap(att, m.token, records, tuple(specs), file, uses, check)
    except (OSError, AttachmentError) as exc:
        raise AttachmentError(f"the schema file {file.path}: {exc}") from None
    if check:
        return []
    if record is not None:
        name = ",".join(s.name for s in specs)
        pre = {"path": record.path, "by": _writer(att, tp)}
        new = m.begin(kind, "schema-file", name, pre, ops[0].depends_on)
    for op in ops:
        op.status, op.note = REVERTED, "the tables it creates or shares changed"
    if record is None:
        m.save()
        return []
    m.finish(new, DONE, SHARED if uses else CREATED, asdict(record))
    was = ", ".join(o.table for o in ops)
    return [(kind, record.path, name, "created", f"replaced the block for {was} in one write")]


def planned(m: Manifest | None, att: Attachment, tp: Proc, want: dict[str, str]) -> list[dict]:
    """What `blocks` will do to the blocks in the file, as rows of Plan.changes: [] when
    they are to be appended, or are as they should be."""
    old = [o for o in stale(m, want) if o.ownership]
    if m is None or not old:
        return []
    by = tp.procname if att.persist == "remote-schema-file" else "uqs"
    path = probe_dir(tp.probe or {}, "schemafile")
    rows, swapped = [], set()
    for op in old:
        label = f"this attachment's {'+uses ' * (op.op == 'schema_uses')}block"
        tables = want[op.op].replace(",", ", ")
        if tables and _same_file(op, att, tp):
            action = f"{by} replaces {label} for {op.table.replace(',', ', ')} in {path} by one "
            action += f"for {tables}, in one write"
            swapped.add(op.op)
        else:
            tables = op.table.replace(",", ", ")
            action = f"{by} removes {label} from {op.post.get('path', '')}, after the others are in"
        rows.append((action, tables, op.op in swapped))
    for kind, names in want.items():
        if names and kind not in swapped and m.done(kind, "schema-file", names) is None:
            label = f"a marked {'+uses ' * (kind == 'schema_uses')}block"
            rows.insert(0, (f"{by} appends {label} to {path}", names.replace(",", ", "), True))
    return [
        {
            "process": "schema file",
            "action": action,
            "table": tables,
            "creates": writes,
            "reversible_before": "remove the block (hash checked)" if writes else "n/a (a removal)",
            "reversible_after": "retained (restart and replay need it)"
            if writes
            else "n/a (a removal)",
            "needs_restart": False,
        }
        for action, tables, writes in rows
    ]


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
        if not (resumed and persist.is_gone(record, att, m.token, file)):
            persist.remove(record, att, m.token, specs, file)
    except (OSError, AttachmentError) as exc:
        raise AttachmentError(f"the schema file {record.path}: {exc}") from None
    m.finish(op, REVERTED, note=f"removed: {why}")
    return (op.op, record.path, op.table, "removed", f"block removed from {record.path}")
