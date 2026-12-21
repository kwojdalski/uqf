"""The persisted configuration of one attachment, and where attachments live.

Attaching a job to a stack that already exists went wrong in one specific way:
the process was started under uqf's own defaults, so its discovery lookup was
`{KDBBASEPORT}+1` of the RUNTIME's base port (6051) while the fleet's
discovery was at 6001. Everything that makes the answer to "which stack?" is
therefore written down here, once, by `plan`, and every later command reads it
back instead of recomputing it:

  stack id        the `-stackid` / KDBBASEPORT of the fleet. No default.
  discovery       host and port, explicit (derived from the stack id exactly
                  once, at plan time, and then stored - never re-derived).
  tickerplant     which process publishers write to, and the consumers that
                  must persist the table.
  storage         where the stack keeps tickerplant logs, its schema file and
                  the wdb/hdb data, as OBSERVED at plan time or pinned by the
                  operator; a later run that sees something else refuses.
  credentials     the user and the NAME of the environment variable holding
                  the password. The secret itself is never written.
  native start    the site's process registry the publisher is registered in,
                  and whether its `start all` starts it (native.py, #1845).

The file spells the stack id `stack.base_port` and the publisher's process
`publisher.process`, as every --json document does (#2122). A file without a
field this uqs always writes - one written before #1845 or #2122 - is refused
with the command that plans it again, never read (#2723).

A directory per attachment holds `attachment.json` (this) and `manifest.json`
(manifest.py). The directory is `$UQS_ATTACH_DIR`, else `$UQS_DATA_ROOT` or the
checkout's `output/`, plus `attachments/`.
"""

from __future__ import annotations

import fcntl
import json
import os
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import asdict, dataclass, field
from pathlib import Path

from uqs import state
from uqs.attach.overrides import Override
from uqs.attach.schema import TableSpec
from uqs.paths import UqsError, no_such
from uqs.stack import attach_config_check, attach_state
from uqs.stack.attach_state import ATTACH_DIR_ENV as ATTACH_DIR_ENV  # re-exported
from uqs.stack.attach_state import CONFIG_FILE

SCHEMA_VERSION = attach_config_check.CONFIG_SCHEMA
#: schema-file: a marked block appended to the tickerplant's schema file from this
#: machine (`--schema-writer cli`); remote-schema-file: the same block, appended by
#: the tickerplant itself (`--schema-writer tickerplant`, schema_files.RemoteFile,
#: #1651); runtime-only: no block, lost on a restart. The stored names are the ones
#: attachments saved before `--remote-schema-file` became `--schema-writer
#: tickerplant` (#1845), so every saved attachment loads as it was.
PERSIST_MODES = ("schema-file", "remote-schema-file", "runtime-only")
#: The modes that write a block, so a tickerplant restart keeps the registration.
DURABLE = ("schema-file", "remote-schema-file")
#: `--schema-writer` -> the persist mode it chooses, and back.
SCHEMA_WRITERS = {"cli": "schema-file", "tickerplant": "remote-schema-file"}
#: The writer when neither --schema-writer nor a saved attachment chooses one.
DEFAULT_SCHEMA_WRITER = "cli"
#: Who each writer is, for `--schema-writer`'s help.
SCHEMA_WRITER_NOTES = {
    "cli": "uqs, on this machine, which must be the stack's",
    "tickerplant": "the tickerplant, to its own file, for a stack on another machine",
}
#: The credential TorQ's starter pack ships (accesslist.txt). Used when no
#: password variable is configured, and said so in every plan.
DEFAULT_USER = "admin"
DEFAULT_PASSWORD = "admin"


class AttachmentError(UqsError):
    """An attachment cannot be read, written or used as asked."""


@dataclass(frozen=True)
class Storage:
    """Where the stack keeps what an attachment depends on. Empty = not pinned."""

    tplogdir: str = ""
    schema_file: str = ""
    wdb_savedir: str = ""
    hdb_dir: str = ""


def repin(name: str) -> str:
    """The one command that re-pins an attachment's storage to what the stack
    reports now (#2767): every refusal of a pin the stack no longer agrees with
    names it. A pin is never followed silently - a backfill's state and the
    coverage ledgers are keyed on the destination it names."""
    return f"`uqs job attachment add {name} --replace --repin-storage`"


@dataclass(frozen=True)
class Stack:
    """Which stack, by identity, and how to reach it."""

    id: int
    host: str
    discovery_host: str
    discovery_port: int
    tickerplant: str = ""
    consumers: tuple[str, ...] = ()
    user: str = DEFAULT_USER
    password_env: str = ""
    #: where `uqs data check/alter --attachment` ssh to, to reach the HDB's files
    #: ("" = `host`, as the current user; this machine when `host` is it)
    ssh: str = ""

    def password(self) -> str:
        if not self.password_env:
            return DEFAULT_PASSWORD
        value = os.environ.get(self.password_env)
        if value is None:
            raise AttachmentError(
                f"the password variable {self.password_env} is not set - it names the "
                "environment variable the stack's password comes from"
            )
        return value


@dataclass(frozen=True)
class Publisher:
    """The uqf process that publishes the tables - held stopped until verified.

    It runs on the machine `uqs` runs on, whatever the stack's host: start,
    stop and its port checks are this machine's (#1651). `advertised_host` is
    the name TorQ registers it under with discovery (the process's `.z.h`,
    this machine's host name), recorded at plan time: the stack must be able
    to resolve it, because discovery connects back to a process it lists.
    """

    job: str
    procname: str
    runtime: str = ""
    advertised_host: str = ""


@dataclass(frozen=True)
class Native:
    """The publisher's row in the stack's own TorQ process registry (#1845).

    `process_file` empty: not registered, the publisher starts only through
    uqs. Set, it is the absolute path of a file on THIS machine, given by
    `--process-file`: the one thing that authorises writing to it.
    `start_with_all` is the row's startwithall - whether a native `start all`
    starts the publisher; a new registration is on demand (False)."""

    process_file: str = ""
    start_with_all: bool = False


@dataclass(frozen=True)
class Attachment:
    name: str
    stack: Stack
    publisher: Publisher
    tables: tuple[TableSpec, ...]
    storage: Storage = field(default_factory=Storage)
    persist: str = "schema-file"
    #: where the job came from: {"bundle": name, "version": v, "folder": path} or {}
    origin: dict = field(default_factory=dict)
    #: blockers an operator accepted, with who/when/why and the facts accepted against
    overrides: tuple[Override, ...] = ()
    #: the publisher's registration in the stack's own process.csv, if any
    native: Native = field(default_factory=Native)
    #: tables the job publishes that its source does not define: not ours to create,
    #: so the plan requires the tickerplant to publish them already (#3343)
    external: tuple[str, ...] = ()
    #: explicit opt-in to `uqs table apply --experimental` against this attachment (#3674): the
    #: attached plant and every subscriber of the table are probed first. Off unless set by hand.
    live_schema: bool = False

    @property
    def schema_writer(self) -> str:
        """Who writes the schema block: `cli` (uqs, here), `tickerplant`, or ""
        for a runtime-only attachment, which writes none."""
        return next((w for w, mode in SCHEMA_WRITERS.items() if mode == self.persist), "")

    def table(self, name: str) -> TableSpec:
        for spec in self.tables:
            if spec.name == name:
                return spec
        raise AttachmentError(f"{self.name} has no table {name}")


def state_root() -> Path:
    return attach_state.state_root()


def directory(name: str, root: Path | None = None) -> Path:
    try:
        return attach_state.directory(name, root)
    except UqsError as exc:
        raise AttachmentError(str(exc)) from None


def names(root: Path | None = None) -> list[str]:
    base = root or state_root()
    if not base.is_dir():
        return []
    # a folder whose name no attachment can have (a copy, `b.bak`) is no attachment
    # (#3508): its name is refused wherever it is read back
    return sorted(
        p.name
        for p in base.iterdir()
        if attach_state.NAME.fullmatch(p.name) and (p / CONFIG_FILE).is_file()
    )


def to_json(att: Attachment) -> dict:
    data = asdict(att)
    data["schema"] = SCHEMA_VERSION
    data["stack"]["base_port"] = data["stack"].pop("id")
    data["publisher"]["process"] = data["publisher"].pop("procname")
    data["tables"] = [
        {"name": t.name, "columns": t.as_pairs(), "sort": t.sort_pairs()} for t in att.tables
    ]
    data["stack"]["consumers"] = list(att.stack.consumers)
    data["external"] = list(att.external)
    data["overrides"] = [o.as_dict() for o in att.overrides]
    return data


def from_json(data: dict) -> Attachment:
    if problem := attach_config_check.config_problem(data):
        name = data.get("name") if isinstance(data, dict) else None
        raise AttachmentError(
            f"attachment {name} cannot be read: {problem}. {attach_config_check.replan(str(name))}"
        )
    stack = dict(data["stack"])
    stack["id"] = int(stack.pop("base_port"))
    stack["consumers"] = tuple(stack.get("consumers", ()))
    publisher = dict(data["publisher"])
    publisher["procname"] = publisher.pop("process")
    if data.get("persist") not in PERSIST_MODES:
        raise AttachmentError(f"persist must be one of {PERSIST_MODES}")
    tables = tuple(
        TableSpec(
            t["name"],
            tuple((n, c) for n, c in t["columns"]),
            tuple((n, a) for n, a in t.get("sort", [])),
        )
        for t in data["tables"]
    )
    return Attachment(
        name=data["name"],
        stack=Stack(**stack),
        publisher=Publisher(**publisher),
        tables=tables,
        storage=Storage(**data.get("storage", {})),
        persist=data["persist"],
        origin=data.get("origin", {}),
        overrides=tuple(Override(**o) for o in data.get("overrides", [])),
        native=Native(**data["native"]),
        external=tuple(data["external"]),
        live_schema=bool(data.get("live_schema", False)),
    )


def unreplaceable(path: Path) -> str:
    """Why state.write_atomic cannot replace the file at `path` for this user, "" when it
    can. The preflight asks it, so a plan never approves a write apply cannot make
    (#2910): the new file is written beside the old one and renamed over it, so
    the directory must take a new file, not only the file be writable."""
    if not os.access(path, os.W_OK):
        return f"{path} is not writable by this user"
    if not os.access(path.parent, os.W_OK | os.X_OK):
        return (
            f"{path.parent} is not writable by this user, and {path} is replaced by "
            "writing a new file there and renaming it over the old one"
        )
    return _hard_linked(path)


def _hard_linked(path: Path) -> str:
    """Why a file with other hard links is not replaced, "" for one without: the
    rename gives the path a new inode, and every other name for the old one
    would go on holding the old text, unseen (ATTACH3-14)."""
    links = os.stat(state.real(path)).st_nlink
    if links <= 1:
        return ""
    return (
        f"{path} has {links} hard links, and replacing it would leave the others "
        "holding the old text - make the other names symlinks to it, then run it again"
    )


def replace_shared(path: Path, data: bytes, mode: int | None = None) -> None:
    """Replace a file a stack shares (its schema file, sort.csv, process.csv)
    whole or not at all - the one way all three are replaced (ATTACH3-14). Its
    mode is kept, and its owner where this user may set it (#3392); `mode` is
    for a file that does not exist yet. The rename is kept over writing in
    place, which would keep the inode: a crash mid-write would leave a file the
    stack cannot load. So a file with other hard links is refused, never split
    from them."""
    if os.path.exists(path) and (why := _hard_linked(path)):
        raise AttachmentError(why)
    state.write_atomic(path, data, mode=mode, keep_owner=True)


@contextmanager
def file_locked(path: Path) -> Iterator[None]:
    """Hold the file at `path` against every other uqs that changes it, across
    processes and attachments (#2909): a stack's schema file and sort.csv are
    shared by every attachment on it, and `locked` is one per attachment.

    The lock is flock on the file itself, so it needs nothing beside it. A
    replace (state.write_atomic) puts a new file at the path, so a holder that got the
    lock on the one replaced under it lets go and takes it again on the new one.
    Released by the kernel if the holder dies. Raises OSError (FileNotFoundError)
    for a file that is not there.
    """
    while True:
        fd = os.open(path, os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                now = os.stat(path)
            except FileNotFoundError:
                continue
            held = os.fstat(fd)
            if (now.st_dev, now.st_ino) != (held.st_dev, held.st_ino):
                continue
            yield
            return
        finally:
            os.close(fd)  # closing the descriptor releases its flock


def save(att: Attachment, root: Path | None = None) -> Path:
    path = directory(att.name, root) / CONFIG_FILE
    state.write_atomic(path, json.dumps(to_json(att), indent=2, sort_keys=True) + "\n")
    return path


def load(name: str, root: Path | None = None) -> Attachment:
    path = directory(name, root) / CONFIG_FILE
    if not path.is_file():
        raise AttachmentError(
            no_such(
                "attachment",
                name,
                "`uqs job attachment list` names them; "
                f"`uqs job attachment add {name} JOB --base-port PORT` creates one",
                f"(looked in {path.parent})",
            )  # fmt: skip
        )
    try:
        data = json.loads(path.read_text())
        try:
            attach_config_check.refuse_old_config(data, path)
        except UqsError as exc:
            raise AttachmentError(str(exc)) from None
        att = from_json(data)
    except (ValueError, KeyError, TypeError) as exc:
        raise AttachmentError(f"{path} is not a readable attachment config ({exc})") from None
    if att.name != name:
        # read as `name`, it would lock, detach and save the other attachment (hunt1220 #12)
        raise AttachmentError(
            f"{path} names the attachment {att.name!r}, not {name!r}, its folder: "
            f'set "name" to {name!r}, or move the folder to {att.name}'
        )
    return att


@contextmanager
def locked(name: str, root: Path | None = None) -> Iterator[None]:
    """One operation at a time per attachment, across processes.

    A second `apply` or `detach` started while another runs would interleave
    two journals over the same remote state; flock refuses it, and the lock is
    released by the kernel if the holder dies.
    """
    folder = directory(name, root)
    lock = folder / ".lock"
    busy = (
        f"another uqs operation on attachment {name} is running (lock held on "
        f"{lock}) - wait for it, or check `ps` if it is stale"
    )
    with state.locked(folder / CONFIG_FILE, 0, lock=lock, busy=busy, refuse=AttachmentError):
        yield
