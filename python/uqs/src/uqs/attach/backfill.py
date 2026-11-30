"""Backfilling into an ATTACHED native TorQ stack's HDB (#1454): which stack, which
directory, and what a run there would do - decided before anything runs.

`uqs job backfill` writes into the HDB of the uqf runtime it belongs to
(`KDBHDB`); `--base-port` changes which stack it registers with, not where the rows
go. A backfill for a dataset an attachment publishes must therefore name its
destination out loud, and take it from the saved attachment - the stack id, the
storage the stack reported and that `verify` has since checked - never from a
default. This module is that resolution plus the read-only admission plan; it
starts no worker and writes nothing, so a plan can be run against any stack,
any number of times, and leave it as it found it.

Two stages, the second in uqs.attach.backfill_admission because it needs a live stack:

  resolve   (here) the saved attachment and the worker, offline: refuse a detached or
            unverified attachment, an unpinned or missing HDB, a dataset the
            attachment does not publish, a table whose shape differs from the
            worker's, a worker with a custom IO manager, a fixture run, and an
            override that names another stack
  admit     the live stack: the processes that write the destination (their
            HDB directory is the attachment's), and the HDB readers that serve
            it - the ones a backfill would have to tell to reload

The coverage ledger, checkpoint and run lock are not shared with anything else:
they live in a directory named for the attachment and the destination's
identity (`Destination.state_dir`), so coverage recorded for one HDB can never
suppress a run into another.

EXECUTION is uqs.attach.backfill_run's: it admits afresh, with the coordination checks of
uqs.attach.backfill_coordination, immediately before anything starts.
"""

from __future__ import annotations

import hashlib
import os
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from uqs.attach import config
from uqs.attach.config import Attachment, AttachmentError
from uqs.attach.manifest import Manifest
from uqs.attach.schema import (
    SchemaError,
    TableSpec,
    differences,
    parse_definition,
    parse_nested,
    spec_of,
)
from uqs.model import plant_metadata
from uqs.model.declarations import Declaration, read_declarations
from uqs.paths import TABLES_FILE, UqsError, UqsPaths
from uqs.stack import backfill as stack_backfill
from uqs.stack import backfill_status, runs
from uqs.stack.attach_state import VERIFIED

#: The q script that evaluates a plan, and the subdirectory (of the status
#: directory) attached runs keep their state in.
PLAN_SCRIPT = Path("scripts") / "jobs" / "attached_plan.q"
STATE_SUBDIR = backfill_status.STATE_SUBDIR
#: How an unpinned HDB gets pinned, said wherever its absence refuses a run.
_PIN = (
    " - re-run `uqs job attachment add {name}` while a wdb of the stack is up: it pins the HDB "
    "directory that wdb reports"
)
_TABLE_LINE = re.compile(r"^(?:\.qetl\.plant\.)?([a-z_][a-z0-9_]*):\(\[\]")


@dataclass(frozen=True)
class Destination:
    """Where an attached backfill writes, fully resolved: no field is a default."""

    attachment: str
    stack_id: int
    host: str
    #: the canonical path of the native HDB (symlinks resolved)
    hdb_dir: Path
    dataset: str
    #: 12 hex digits naming (host, stack id, canonical HDB): the key coverage,
    #: the checkpoint and the run lock are filed under
    identity: str
    #: where this destination's coverage ledger, checkpoint, lock and run
    #: ledger live - nothing else writes there
    state_dir: Path

    def as_dict(self) -> dict[str, Any]:
        return {
            "attachment": self.attachment,
            "base_port": self.stack_id,
            "host": self.host,
            "hdb_dir": str(self.hdb_dir),
            "dataset": self.dataset,
            "identity": self.identity,
            "state_dir": str(self.state_dir),
        }


def identity_of(host: str, stack_id: int, hdb_dir: Path) -> str:
    """The destination's identity: a stable digest of where the rows go.

    Host and stack id are in it as well as the path because two stacks (or two
    machines) can name the same relative layout; the path is canonical so a
    symlink and its target are one destination.
    """
    text = f"{host}\0{stack_id}\0{hdb_dir}"
    return hashlib.sha256(text.encode()).hexdigest()[:12]


def state_dir_for(paths: UqsPaths, attachment: str, identity: str) -> Path:
    """The directory an attached run's ledgers live in."""
    return runs.status_dir(paths) / STATE_SUBDIR / f"{attachment}-{identity}"


def state_dir_of(paths: UqsPaths, attachment: str, attach_root: Path | None = None) -> Path:
    """The state directory of `attachment`'s destination - where its attached backfills keep
    coverage, checkpoints and the run ledger - without needing a worker: the identity is the
    attachment's host, stack and pinned HDB alone."""
    att = config.load(attachment, attach_root)
    if not att.storage.hdb_dir:
        raise UqsError(
            f"attachment {att.name} pins no HDB directory: it has no destination"
            + _PIN.format(name=att.name)
        )
    ident = identity_of(att.stack.host, att.stack.id, destination_dir(att.storage.hdb_dir))
    return state_dir_for(paths, att.name, ident)


def declaration(paths: UqsPaths, worker: str) -> Declaration:
    stack_backfill.procname_for(worker)  # the refusal that names the known workers
    found = [d for d in read_declarations(paths.repo_root) if d.worker == worker]
    if not found or not found[0].dataset:
        raise UqsError(f"{worker} declares no dataset, so there is nothing to attach it to")
    return found[0]


def _table_in(path: Path, table: str) -> TableSpec | None:
    """The table's definition in `path`, with the element types its `nested[...]`
    lines declare: an untyped `()` column is refused without them (#1451)."""
    if not path.is_file():
        return None
    lines = path.read_text().splitlines()
    try:
        nested: dict[str, str] = {}
        for line in lines:
            found = parse_nested(line)
            if found and found[0] == table:
                nested.update(found[1])
        for line in lines:
            match = _TABLE_LINE.match(line)
            if match and match.group(1) == table:
                return parse_definition(line, nested)
    except SchemaError as exc:
        raise AttachmentError(f"{path}: table {table}: {exc}") from None
    return None


def worker_table(paths: UqsPaths, att: Attachment, dataset: str) -> TableSpec | None:
    """The table definition the worker's dataset has: the attachment's bundle
    first (its own `tables.q`, read as text: it is not installed here), else
    this tree's, as q evaluated `plant_tables.q` (#1781)."""
    folder = att.origin.get("folder")
    if folder:
        found = _table_in(Path(folder) / "tables.q", dataset)
        if found is not None:
            return found
    try:
        own = plant_metadata.load(paths.repo_root).own()
        return spec_of(own[dataset]) if dataset in own else None
    except (plant_metadata.SchemaMetadataError, SchemaError) as exc:
        raise AttachmentError(f"{TABLES_FILE}: table {dataset}: {exc}") from None


def canonical(path: str) -> Path:
    return Path(os.path.realpath(path))


def destination_dir(hdb: str) -> Path:
    """A pinned HDB directory as its destination's identity takes it: canonical when it is a
    directory on this machine, so a symlink and its target are one destination, and as pinned
    when it is not - realpath would resolve its prefix through THIS machine's links (`/tmp`,
    `/var` on macOS), not the writer's. One rule for a run and for the readers of its ledgers
    (`resolve`, `state_dir_of`), so a `--writer` run's state is where they look (#2950)."""
    return canonical(hdb) if Path(hdb).is_dir() else Path(hdb)


def manifest_state(attachment: str, attach_root: Path | None = None) -> str:
    """The attachment's state as its manifest says it now: `planned` with no manifest."""
    if not Manifest.exists(attachment, attach_root):
        return "planned"
    return Manifest.load(attachment, attach_root).state


def require_verified(
    attachment: str, attach_root: Path | None = None, *, needs: str = "a backfill"
) -> None:
    """Refuse unless the attachment's manifest, read now, says `verified`. Admission
    calls it, and launch again under the attachment's lock (#1526): a detach can land
    between the two. `needs` names what asked: `uqs data check --apply` / `data alter
    --attachment` hold a write to the HDB to the same rule (hdb_where, #2769)."""
    folder = config.directory(attachment, attach_root)
    state = manifest_state(attachment, attach_root)
    if state != VERIFIED:
        raise UqsError(
            f"attachment {attachment} is {state}, not {VERIFIED}: {needs} needs the "
            f"attachment's identity and storage checked "
            f"(`uqs job attachment add {attachment} --no-start`)"
            + (
                " - a detached attachment's stack is not ours to write"
                if state == "detached"
                else ""
            )
            + f" [{folder}]"
        )


def resolve(
    paths: UqsPaths,
    attachment: str,
    worker: str,
    *,
    port: int | None = None,
    fixture: bool = False,
    attach_root: Path | None = None,
    on_this_machine: bool = True,
) -> Destination:
    """The destination `worker` would write for `attachment`, or a refusal.

    Offline: reads the saved attachment, its manifest and the tree's
    declarations, and looks at the HDB directory on disk. Nothing is created.
    `on_this_machine=False` is the extraction side of a remote writer (#1650):
    the HDB is the stack's, on another machine, so it is named as the
    attachment pinned it and not looked for here.
    """
    att = config.load(attachment, attach_root)
    if fixture:
        raise UqsError(
            "--fixture is refused with --attachment: an attached backfill writes the "
            "stack's real HDB, and a fixture there would be indistinguishable from data"
        )
    if port is not None and port != att.stack.id:
        raise UqsError(
            f"--base-port {port} conflicts with attachment {att.name}, which is stack "
            f"{att.stack.id}: --attachment takes the stack from the attachment, so drop "
            f"--base-port or pass --base-port {att.stack.id}"
        )
    require_verified(att.name, attach_root)
    decl = declaration(paths, worker)
    published(att, decl.dataset, worker)
    wanted = worker_table(paths, att, decl.dataset)
    if wanted is None:
        raise UqsError(
            f"no table definition for {decl.dataset} in the attachment's bundle or this tree: "
            "its shape cannot be compared with the attachment's"
        )
    return destination(
        paths, att, decl.dataset, wanted.as_pairs(),
        writer=worker, shape_of="the worker's definition", on_this_machine=on_this_machine,
    )  # fmt: skip


def published(att: Attachment, dataset: str, writer: str) -> TableSpec:
    """The attachment's table `dataset`, or a refusal naming `writer`, which would write it."""
    try:
        return att.table(dataset)
    except AttachmentError:
        raise UqsError(
            f"{writer} writes {dataset}, which attachment {att.name} does not publish "
            f"(it has {', '.join(t.name for t in att.tables) or 'no tables'}): "
            "a backfill only fills a dataset the attachment owns"
        ) from None


def destination(
    paths: UqsPaths,
    att: Attachment,
    dataset: str,
    columns: list[list[str]],
    *,
    writer: str,
    shape_of: str,
    on_this_machine: bool = True,
) -> Destination:
    """Where `dataset`, in the shape `columns` ([name, char] pairs), would be written
    for the verified attachment `att`, or a refusal: the attachment must publish the
    dataset in that shape and pin an HDB (present here when `on_this_machine`).

    Shared by a worker's resolution (`resolve`) and a receiver contract's
    (uqs.attach.receiver_contract), which has no worker to read the shape from:
    `writer` and `shape_of` name, in a refusal, what asked and where its shape came from.
    """
    drift = differences(published(att, dataset, writer), columns)
    if drift:
        raise UqsError(
            f"{dataset} differs between attachment {att.name} and {shape_of}: {'; '.join(drift)}"
        )
    hdb = att.storage.hdb_dir
    if not hdb:
        raise UqsError(
            f"attachment {att.name} pins no HDB directory (storage.hdb_dir is empty): an attached "
            f"backfill never falls back to uqf's own HDB{_PIN.format(name=att.name)}"
        )
    if on_this_machine and not Path(hdb).is_dir():
        raise UqsError(
            f"attachment {att.name}'s HDB directory {hdb} is not a directory on this machine: "
            "it is not created, and nothing falls back to another HDB"
        )
    real = destination_dir(hdb)
    ident = identity_of(att.stack.host, att.stack.id, real)
    return Destination(
        att.name,
        att.stack.id,
        att.stack.host,
        real,
        dataset,
        ident,
        state_dir_for(paths, att.name, ident),
    )
