"""The attach workflow as functions - what the CLI calls, and what tests call.

The CLI is a thin renderer over these. Each takes the `Ipc` it should talk
through, so tests pass a scripted one and failure injection wraps the real one.
"""

from __future__ import annotations

import csv
import getpass
import socket
from dataclasses import replace
from pathlib import Path

from uqs.attach import config, jobs, overrides, plan
from uqs.attach.config import Attachment, AttachmentError, Publisher, Stack, Storage
from uqs.attach.facts import Facts, Host
from uqs.attach.manifest import Manifest
from uqs.attach.remote import Bounded, Ipc, KolaIpc
from uqs.attach.topology import Observation, probe_dir
from uqs.paths import paths_for_root

#: How long a call may wait for its answer. kola's timeout bounds the connect
#: only: a process that accepts and never answers - one still in its startup
#: script, or wedged - held attach, detach, backfill and HDB scoping forever.
ANSWER_S = 30.0

#: The operations that may take longer: a reload reads a whole database.
SLOW_S = {"hdb_reload": 600.0, "sort_reload": 600.0}


def ipc_for(att: Attachment) -> Ipc:
    """The real connection, with the credential the attachment names, every
    call ending within ANSWER_S (SLOW_S for a reload), answered or not."""
    return Bounded(KolaIpc(att.stack.user, att.stack.password()), ANSWER_S, SLOW_S)


#: The starter pack's process registry, under the starter pack: where TorQ's
#: rule for discovery's port - `{KDBBASEPORT}+N` - is written.
STARTER_PROCESS_CSV = Path("appconfig") / "process.csv"


def discovery_offset(root: Path) -> int:
    """discovery's port, less the stack id: the `+N` of the starter pack's
    process.csv row for it (#1893), read rather than restated as `+1`."""
    path = paths_for_root(root).torqapphome / STARTER_PROCESS_CSV
    try:
        rows = list(csv.DictReader(path.read_text().splitlines()))
    except OSError as exc:
        raise AttachmentError(f"cannot read discovery's port from {path}: {exc}") from None
    for row in rows:
        if row.get("proctype") == "discovery":
            base, plus, offset = (row.get("port") or "").partition("+")
            if base.strip() == "{KDBBASEPORT}" and plus and offset.strip().isdigit():
                return int(offset)
            raise AttachmentError(f"{path}: discovery's port {row.get('port')!r} is not "
                                  "{KDBBASEPORT}+N")  # fmt: skip
    raise AttachmentError(f"{path} declares no discovery process")


#: The ports a TCP listener can have.
PORTS = range(1, 65536)


def parse_discovery(text: str) -> tuple[str, int]:
    host, sep, port = text.rpartition(":")
    if not sep or not (port.isascii() and port.isdigit()) or not host:
        raise AttachmentError(f"--discovery must be HOST:PORT, not {text!r}")
    if int(port) not in PORTS:
        raise AttachmentError(f"--discovery port {port} is not a TCP port (1-65535)")
    return host, int(port)


def same_machine(host: str, discovery_host: str) -> bool:
    """Whether `--discovery`'s HOST is the `--host` machine: the same name, one
    the other without its domain, both this machine, or names sharing an
    address (facts.Host.known_same, ATTACH-13)."""
    return Host().known_same(host, discovery_host)


def create(
    name: str,
    job: str,
    bundle: Path | None,
    stack_id: int,
    root: Path,
    *,
    host: str = "localhost",
    discovery: str | None = None,
    tickerplant: str = "",
    consumers: tuple[str, ...] = (),
    user: str = config.DEFAULT_USER,
    password_env: str = "",
    runtime_only: bool = False,
    schema_writer: str | None = None,
    storage: Storage | None = None,
    runtime: str = "",
    ssh: str = "",
) -> Attachment:
    """An attachment from explicit identity. `stack_id` has no default: it is
    the answer to "which stack", and the incident that produced this workflow
    was a default answering it wrongly.

    The discovery address defaults to `stack_id + N` - TorQ's own rule, read
    from the starter pack's process.csv (`discovery_offset`) - but only HERE,
    once; the result is stored and never re-derived.
    """
    if stack_id < 1024:
        raise AttachmentError(f"--base-port {stack_id} is below 1024: no stack's base port")
    if stack_id not in PORTS:
        raise AttachmentError(f"--base-port {stack_id} is not a TCP port (1-65535)")
    spec = jobs.resolve(job, bundle.resolve() if bundle else None, root)
    d_host, d_port = (
        parse_discovery(discovery) if discovery else (host, stack_id + discovery_offset(root))
    )
    if d_port not in PORTS:
        raise AttachmentError(
            f"discovery's port {d_port} (--base-port {stack_id} + its offset) is not a TCP "
            "port (1-65535): give a lower --base-port"
        )
    if not same_machine(host, d_host):
        # one stack, one machine: the processes are reached at the host:port
        # discovery lists with --host's machine, and the publisher, started under
        # stack_id, registers with the discovery its process.csv puts on that host
        raise AttachmentError(
            f"--discovery {d_host}:{d_port} is not on the --host machine ({host}): an "
            "attachment reaches discovery and every process of the stack on one host. "
            f"Give --host {d_host} if the stack runs there (#1440)"
        )
    return Attachment(
        name=name,
        stack=Stack(
            stack_id, host, d_host, d_port, tickerplant, tuple(consumers), user, password_env, ssh
        ),
        publisher=Publisher(spec.job, spec.procname, runtime, socket.gethostname().lower()),
        tables=spec.tables,
        storage=storage or Storage(),
        persist=persist_mode(runtime_only, schema_writer),
        origin=spec.origin,
        external=spec.external,
    )


def persist_mode(runtime_only: bool, schema_writer: str | None = None) -> str:
    """The persistence the options choose: `--transient` writes no block, and
    `--schema-writer` says who writes it - `cli` (uqs, here; the default) or
    `tickerplant` (#1651, #1845). Each is recorded in the attachment, and the two
    exclude each other."""
    if schema_writer is not None and schema_writer not in config.SCHEMA_WRITERS:
        raise AttachmentError(
            f"--schema-writer {schema_writer!r}: one of {', '.join(config.SCHEMA_WRITERS)}"
        )
    if runtime_only and schema_writer is not None:
        raise AttachmentError(
            f"--transient and --schema-writer {schema_writer} exclude each other: one keeps "
            "no schema block, the other says who writes it"
        )
    if runtime_only:
        return "runtime-only"
    return config.SCHEMA_WRITERS[schema_writer or config.DEFAULT_SCHEMA_WRITER]


def observed_storage(att: Attachment, obs: Observation) -> Storage:
    """`att.storage` with every location it left unpinned filled from the
    stack as it is now.

    The wdb directories are those every wdb that decides the HDB reports
    (Observation.hdb_wdbs: its own and those it does not manage), as long as
    they all report the same - the same set preflight checks a pin against and
    the backfill admission counts as the destination's writers, so an
    attachment made with `--consumer rdb1` still learns where its HDB is, and
    hears when it moves. Each directory is decided by itself, as preflight
    checks each: wdbs that disagree on one leave only that one unpinned, so sharded
    wdbs with their own save directories still pin the HDB they share (#3392).
    """
    tp = (obs.tickerplant.probe or {}) if obs.tickerplant else {}
    probes = [p.probe or {} for p in obs.hdb_wdbs()]

    def agreed(key: str) -> str:
        dirs = {probe_dir(w, key) for w in probes}
        return next(iter(dirs)) if len(dirs) == 1 else ""

    savedir, hdbdir = agreed("savedir"), agreed("hdbdir")
    seen = {
        "tplogdir": probe_dir(tp, "tplogdir"),
        "schema_file": probe_dir(tp, "schemafile"),
        "wdb_savedir": savedir,
        "hdb_dir": hdbdir,
    }
    return Storage(**{k: getattr(att.storage, k) or v for k, v in seen.items()})


def accept(
    att: Attachment,
    ipc: Ipc,
    root: Path,
    specs: list[str],
    reason: str,
    operator: str | None = None,
) -> Attachment:
    """`att` with the blockers `specs` (`CODE:COMPONENT`) accepted, each against what
    the stack shows RIGHT NOW. The one place an acceptance is made: the CLI and any
    other entry point call this, so the policy (overrides.POLICY) cannot be skipped.

    Raises OverrideError for a missing reason, an unknown or non-overridable code,
    or a finding the stack does not show."""
    if not specs:
        return att
    bare = plan.build(replace(att, overrides=()), ipc, root)
    made = overrides.create(specs, reason, bare.findings, operator or getpass.getuser())
    return replace(att, overrides=overrides.merge(att.overrides, made))


def make_plan(att: Attachment, ipc: Ipc, root: Path) -> plan.Plan:
    """The plan, read with the manifest's token when there is one, so a table
    this attachment already registered reads as its own."""
    facts = Facts()
    if Manifest.exists(att.name):
        facts.token = Manifest.load(att.name).token
    return plan.build(att, ipc, root, facts)


def manifest_of(name: str, state_dir: Path | None = None) -> Manifest | None:
    return Manifest.load(name, state_dir) if Manifest.exists(name, state_dir) else None


def save_planned(att: Attachment, p: plan.Plan, state_dir: Path | None = None) -> Path:
    """Write the config, with the storage the plan saw pinned into it."""
    pinned = replace(att, storage=observed_storage(att, p.observation))
    return config.save(pinned, state_dir)


def newly_pinned(att: Attachment, p: plan.Plan) -> list[str]:
    """The storage locations `att` left empty that the plan's stack now reports:
    what saving would pin. Never one that is already pinned."""
    seen = observed_storage(att, p.observation)
    return [k for k, v in att.storage.__dict__.items() if not v and getattr(seen, k)]
