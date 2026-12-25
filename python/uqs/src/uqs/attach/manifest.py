"""The operation manifest: what an attachment did to the stack, and what it
may therefore undo.

Reversal is only ever as safe as the record it works from, so the record has
three properties the rest of the workflow leans on:

  * WRITE AHEAD. An operation is journalled `pending` BEFORE its remote call
    and finished AFTER it. A crash or a lost connection between the two leaves
    `pending` - "outcome unknown" - never a done step that was not done, and
    never a change nobody wrote down.
  * OWNERSHIP, per operation. `created` (this attachment made it, and may
    remove it), `existing` (it was there; never removed), `shared` (another
    attachment made it and this one depends on it). Detach removes `created`
    and nothing else.
  * ONE TOKEN. The manifest's token is also written INTO the processes it
    changes (`.uqfattach.owned`), so a `pending` step can be resolved by asking
    the process whether our token is on the object.

Written whole by atomic replace, so a reader sees the old file or the new one.
"""

from __future__ import annotations

import json
import secrets
from dataclasses import asdict, dataclass, field, fields
from datetime import UTC, datetime
from pathlib import Path

from uqs import state
from uqs.attach import config
from uqs.attach.config import Attachment, AttachmentError
from uqs.stack.attach_state import MANIFEST_FILE

SCHEMA_VERSION = 1
#: What an operation can be in.
PENDING, DONE, FAILED, REVERTED, RETAINED = "pending", "done", "failed", "reverted", "retained"
OP_STATUSES = (PENDING, DONE, FAILED, REVERTED, RETAINED)
CREATED, EXISTING, SHARED = "created", "existing", "shared"
#: The note an unblock journals before it cuts a block, so a retry after a kill can finish.
REMOVING = "removing the block"
#: What the note of a done step starts with when a retry of it was refused: it is as it was.
RETRY_FAILED = "still as it was; retry failed: "
#: The attachment's state. `verified` opens the publisher's start gate.
STATES = (
    "applying",
    "applied",
    "verified",
    "partial",
    "detaching",
    "detached",
    "rolled_back",
    "rollback_partial",
)


def now() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


@dataclass
class Op:
    id: int
    op: str
    process: str
    table: str
    status: str = PENDING
    ownership: str = ""
    pre: dict = field(default_factory=dict)
    post: dict = field(default_factory=dict)
    depends_on: list[int] = field(default_factory=list)
    at: str = ""
    note: str = ""


def _older(path: Path, name: str, missing: list[str], data: dict) -> str:
    """The refusal for a manifest an older uqs wrote, which is never read as one
    (#2723). Planning again starts a manifest under a new token, and what the old
    one applied carries the old token: an `add` would join it as another user,
    and a `remove` then leave it on the stack for good (#2912). So while the file
    records anything still in place, the refusal names it and the token, and
    says it must go first."""
    head = (
        f"{path} was written by an older uqs (no {', '.join(missing)}), which this one "
        "does not read"
    )
    again = f"move that file aside, then `uqs job attachment add {name}`"
    try:
        held = [
            f"{o['op']} {o['process']}: {o['table']}"
            for o in data.get("operations", [])
            if o.get("ownership") in (CREATED, SHARED)
            and o.get("status") in (PENDING, DONE, RETAINED)
        ]
    except TypeError, KeyError, AttributeError:
        held = ["(its operations cannot be read)"]
    if not held:
        return f"{head}. Plan the attachment again - {again}"
    return (
        f"{head}. It applied, under the token {data.get('token')!r}, what is still on the "
        f"stack: {'; '.join(held)}. Planned again, the attachment has a new token: it would "
        "join that as another user, and `uqs job attachment remove` would leave it in place "
        f"for good. Remove the attachment first with the uqs that applied it (`uqs job "
        f"attachment remove {name}`), or remove those by hand. After that, {again}"
    )


@dataclass
class Manifest:
    attachment: str
    token: str
    state: str = "applying"
    tables: dict[str, dict] = field(default_factory=dict)
    operations: list[Op] = field(default_factory=list)
    history: list[dict] = field(default_factory=list)
    #: set once rows were seen anywhere downstream; evidence, not a flag to trust
    publication: dict = field(default_factory=lambda: {"observed": False})
    #: accepted risks apply was confirmed against: who confirmed, when, and the overrides
    #: (with the facts they were accepted against) in force at that moment
    risk_acceptance: dict = field(default_factory=dict)
    #: what this attachment wrote into files a TorQ start reads (native.py, #1845):
    #: {"process_row" | "launcher": {path, host, procname, status, text | sha,
    #: previous, at}}. A record, not a marker in the file: `text` is the exact row
    #: it wrote, so an edit by anyone else is seen.
    registrations: dict[str, dict] = field(default_factory=dict)
    #: the tokens this attachment had before a rollback gave it a new one. A use recorded
    #: under one can still be in a ledger (a forgotten consumer that ran), and leaves with it.
    #: Saved only when there is one, so a file without it reads as it always did.
    earlier_tokens: list[str] = field(default_factory=list)
    path: Path = field(default_factory=Path, repr=False, compare=False)

    @property
    def tokens(self) -> list[str]:
        return [self.token, *self.earlier_tokens]

    # ----------------------------------------------------------- creation

    @classmethod
    def new(cls, att: Attachment, path: Path) -> Manifest:
        m = cls(
            att.name,
            secrets.token_hex(12),
            tables={t.name: {"columns": t.as_pairs(), "sha": t.sha} for t in att.tables},
            path=path,
        )
        m.event("created", f"{len(att.tables)} table(s) for stack {att.stack.id}")
        return m

    @classmethod
    def path_for(cls, name: str, root: Path | None = None) -> Path:
        return config.directory(name, root) / MANIFEST_FILE

    @classmethod
    def exists(cls, name: str, root: Path | None = None) -> bool:
        return cls.path_for(name, root).is_file()

    @classmethod
    def load(cls, name: str, root: Path | None = None) -> Manifest:
        path = cls.path_for(name, root)
        if not path.is_file():
            raise AttachmentError(f"attachment {name} has no manifest - nothing was applied")
        try:
            data = json.loads(path.read_text())
            if data["schema"] != SCHEMA_VERSION:
                raise AttachmentError(
                    f"{path}: manifest schema {data['schema']!r} is not {SCHEMA_VERSION}"
                )
            if missing := sorted(
                {f.name for f in fields(cls)} - {"path", "earlier_tokens"} - data.keys()
            ):
                # a field a later uqs added (registrations, #1845): an older file is not read
                raise AttachmentError(_older(path, name, missing, data))
            ops = [Op(**o) for o in data.pop("operations")]
            data.pop("schema")
            return cls(**data, operations=ops, path=path)
        except (ValueError, KeyError, TypeError) as exc:
            raise AttachmentError(f"{path} is not a readable manifest ({exc})") from None

    # ------------------------------------------------------------ writing

    def save(self) -> None:
        data = asdict(self)
        data.pop("path")
        if not self.earlier_tokens:
            data.pop("earlier_tokens")
        data["schema"] = SCHEMA_VERSION
        state.write_atomic(self.path, json.dumps(data, indent=2, sort_keys=True) + "\n")

    def event(self, what: str, detail: str = "") -> None:
        self.history.append({"at": now(), "event": what, "detail": detail})

    def set_state(self, state: str, detail: str = "") -> None:
        if state not in STATES:
            raise ValueError(f"unknown attachment state {state!r}")
        self.state = state
        self.event(state, detail)
        self.save()

    # --------------------------------------------------------- operations

    def find(self, op: str, process: str, table: str) -> Op | None:
        return next(
            (o for o in self.operations if (o.op, o.process, o.table) == (op, process, table)), None
        )

    def begin(
        self, op: str, process: str, table: str, pre: dict, depends_on: list[int] | None = None
    ) -> Op:
        """Journal `op` as pending - and return it - BEFORE the remote call.
        A retry reuses the operation's record rather than adding a second.

        Reopening one that is IN PLACE (done, retained) keeps its ownership and post
        until the retry replaces them: what it made is still on the stack, and a
        refused retry (`finish`) or a lost one (outcome.unresolved) changes that only
        on evidence. A REVERTED one is gone, so both are cleared with it (#3343): a lost
        write must read as pending with no ownership, which every resolver settles from
        the stack, and never as the earlier attempt's `created` with its `removed` post,
        which a revert skips."""
        entry = self.find(op, process, table)
        if entry is None:
            entry = Op(len(self.operations) + 1, op, process, table)
            self.operations.append(entry)
        elif entry.status in (PENDING, FAILED):
            # A retry of an attempt whose outcome we never learned: what was true
            # before the FIRST try is the record. The second sees what the first made.
            pre = entry.pre
        elif entry.status == REVERTED:
            entry.ownership, entry.post = "", {}
        entry.status, entry.pre, entry.at = PENDING, pre, now()
        entry.depends_on = depends_on or []
        entry.note = ""
        self.save()
        return entry

    def finish(self, entry: Op, status: str, ownership: str = "", post: dict | None = None,
               note: str = "") -> None:  # fmt: skip
        """Settle `entry`. A retry that FAILED changed nothing, so a step that was in place
        before it (`begin` kept its ownership) is done as it was, never a failed step
        nobody owns: a detach would skip it and leave it on the stack."""
        if status not in OP_STATUSES:
            raise ValueError(f"unknown operation status {status!r}")
        if status == FAILED and entry.ownership and not ownership:
            status, note = DONE, RETRY_FAILED + note
        entry.status, entry.at = status, now()
        if ownership:
            entry.ownership = ownership
        if post is not None:
            entry.post = post
        entry.note = note
        self.save()

    def done(self, op: str, process: str, table: str) -> Op | None:
        entry = self.find(op, process, table)
        return entry if entry is not None and entry.status == DONE else None

    def created(self) -> list[Op]:
        """What this attachment made and may therefore remove, newest first."""
        return [
            o
            for o in reversed(self.operations)
            if o.ownership == CREATED and o.status in (DONE, PENDING)
        ]
