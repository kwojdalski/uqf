"""The live half of an attached backfill's admission (#1454): what the stack says
about the destination before anything is planned.

uqs.attach.backfill resolves the destination offline. This asks the stack -
are the attached tables still registered (#2761), which processes write that
directory, which HDB readers serve it - and refuses a stack that does not
answer, whose processes disagree about the HDB, or whose HDB readers cannot
be asked. Read-only throughout: every call to the stack is `probe` or
`hdb_reader`. The plan built on the admission is backfill_plan.py's.
"""

from __future__ import annotations

import posixpath
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from uqs.attach import backfill_coordination, config, live
from uqs.attach.backfill import Destination, canonical
from uqs.attach.config import Attachment
from uqs.attach.manifest import Manifest
from uqs.attach.remote import Endpoint, Ipc, IpcError
from uqs.attach.topology import Observation, host_of, observe, port_of, probe_dir
from uqs.paths import UqsError


@dataclass(frozen=True)
class Reader:
    """One HDB process, and whether it serves the destination."""

    procname: str
    #: where it is reached: the host discovery lists it on (topology.host_of),
    #: which is not the stack's for a reader on a second machine (#2907)
    host: str
    port: int
    serves: bool
    detail: str = ""
    #: why it could not be asked, when `readers_of(..., lenient=True)` kept it
    #: instead of refusing: whether it serves the destination is unknown
    unanswered: str = ""


@dataclass
class Admission:
    """What the live stack says about a destination."""

    writers: list[str] = field(default_factory=list)
    readers: list[Reader] = field(default_factory=list)
    #: what the stack showed, kept for the coordination checks that follow
    observation: Observation | None = None
    #: the gateways discovery lists, told `reloadstart`/`reloadend` around a reload (#3315)
    gateways: list[Endpoint] = field(default_factory=list)

    @property
    def reload_targets(self) -> list[Reader]:
        return [r for r in self.readers if r.serves]


def _same_dir(reported: str, where: Path, *, remote: bool = False) -> bool:
    """Is `reported` (a path on the process's host, already cwd-joined) the
    directory `where`? Resolved through links on this machine; as written for a
    directory on another one - realpath would follow THIS machine's links (`/var`
    is `/private/var` on macOS), so a remote reader never matched (#3249)."""
    reported = reported.lstrip(":")
    if not reported:
        return False
    if remote:
        return Path(posixpath.normpath(reported)) == Path(posixpath.normpath(str(where)))
    return canonical(reported) == where


def _serves(answer: dict[str, Any], hdb_dir: Path, remote: bool) -> bool:
    """Does the reader that gave `answer` map `hdb_dir`? A remote reader says so itself when
    asked (`serves`): it resolves the pin and its own directory through ITS links, which this
    machine cannot - its working directory is the physical path, the pin is as written (a
    symlinked HDB). Otherwise, or on this machine, the directory it reports is compared."""
    if remote and isinstance(answer.get("serves"), bool):
        return answer["serves"]
    return _same_dir(str(answer.get("hdbdir", "")), hdb_dir, remote=remote)


def _is_remote(hdb_dir: Path) -> bool:
    """A destination on another machine: destination_dir keeps a pin that is not
    a directory here as written, and canonicalizes one that is."""
    return not hdb_dir.is_dir()


def _writers(att: Attachment, obs: Observation, dest: Destination) -> list[str]:
    """The wdb/rdb processes whose HDB directory is the destination: the wdbs
    that decide the HDB pin (Observation.hdb_wdbs, #2767), and every up rdb,
    which writes it at end of day too. A process's `hdbdir` is read as q resolves
    it - joined to its working directory (topology.probe_dir) - as the pin was:
    TorQ's default `:hdb` is relative (#3249)."""
    rdbs = [p for p in [*obs.consumers, *obs.unmanaged] if p.up and p.proctype == "rdb"]
    reporting = [*obs.hdb_wdbs(), *rdbs]
    remote = _is_remote(dest.hdb_dir)

    def _dir(p: Any) -> str:
        return probe_dir(p.probe or {}, "hdbdir")

    disagree = sorted(
        p.procname
        for p in reporting
        if _dir(p) and not _same_dir(_dir(p), dest.hdb_dir, remote=remote)
    )
    if disagree:
        raise UqsError(
            f"{', '.join(disagree)} report another HDB directory than attachment {att.name}'s "
            f"{dest.hdb_dir}: the destination is ambiguous, so nothing is planned. If the "
            f"stack moved its HDB, re-pin it: {config.repin(att.name)}"
        )
    writers = [p.procname for p in reporting if _same_dir(_dir(p), dest.hdb_dir, remote=remote)]
    if not any(p.proctype == "wdb" for p in reporting if p.procname in writers):
        raise UqsError(
            f"no wdb on stack {att.stack.id} reports {dest.hdb_dir} as its HDB: the process that "
            "writes the destination cannot be identified, so it cannot be coordinated with"
        )
    return sorted(writers)


def readers_of(
    att: Attachment,
    obs: Observation,
    hdb_dir: Path,
    ipc: Ipc,
    *,
    lenient: bool = False,
    remote: bool = False,
) -> list[Reader]:
    """Every HDB process discovery lists, and whether it serves `hdb_dir`: the
    reload targets of an attached backfill, and of `uqs data alter --attachment`.

    A reader that is up and cannot be asked - it does not answer, or refuses the
    stack's credential - refuses, since whether it serves `hdb_dir` is unknown;
    with `lenient` (after a write, when every other reader must still reload) it
    is kept with `unanswered` saying why (#3177). Only a connection refused - no
    process listening - is a reader that is not running. `remote`: `hdb_dir` is a
    directory on another machine, compared as written (#3249)."""
    out: list[Reader] = []
    for svc in obs.others:
        if svc["proctype"] != "hdb":
            continue
        port = port_of(svc["hpup"])
        who, host = svc["procname"], host_of(svc["hpup"], att.stack)
        if port is None:  # listed, and cannot be asked: never dropped (#3405 ATTACH3-13)
            why = f"discovery lists it at {svc['hpup']!r}, which names no port"
            if lenient:
                out.append(Reader(who, host, 0, False, f"cannot be asked: {why}", why))
                continue
            raise UqsError(
                f"HDB reader {who} cannot be asked: {why} - whether it serves the destination "
                "cannot be established, so it cannot be left out of a reload"
            )
        try:
            # a remote reader is asked about the pin itself: it compares on its own host,
            # where the links resolve
            asked = {"dir": str(hdb_dir)} if remote else {}
            answer = ipc.call(Endpoint(who, host, port), "hdb_reader", asked)
        except IpcError as exc:
            if _not_listening(exc):
                # Nothing listens: it serves nothing now and maps the partitions when it starts, as
                # discovery's stale entries for processes never started do. Not a reload target.
                out.append(Reader(who, host, port, False, "not running (connection refused)"))
                continue
            said = "refuses the stack's credential" if exc.refused else "does not answer"
            if lenient:
                out.append(Reader(who, host, port, False, f"{said}: {exc.reason}", exc.reason))
                continue
            raise UqsError(
                f"HDB reader {who} (port {port}) {said}: {exc.reason} - whether it "
                "serves the destination cannot be established, so it cannot be left out of a reload"
            ) from None
        if answer.get("stackid") not in ("", str(att.stack.id)):
            detail = f"stack {answer.get('stackid')}, not {att.stack.id}"
            out.append(Reader(who, host, port, False, detail))
        elif not _serves(answer, hdb_dir, remote):
            detail = f"serves {answer.get('hdbdir') or 'an unknown directory'}"
            out.append(Reader(who, host, port, False, detail))
        else:
            detail = f"{answer.get('partitions', '?')} partition(s) mapped"
            out.append(Reader(who, host, port, True, detail))
    return sorted(out, key=lambda r: r.procname)


def gateways_of(att: Attachment, obs: Observation) -> list[Endpoint]:
    """Every gateway discovery lists. A native end of day tells each one `reloadstart`
    before its readers reload and `reloadend` after (TorQ wdb.q informgateway): on
    `reloadend` a gateway re-reads every server's attributes - the dates and tables it
    routes by - so a date or table a write added is unroutable until it is told (#3315)."""
    out = []
    for svc in obs.others:
        port = port_of(svc["hpup"]) if svc["proctype"] == "gateway" else None
        if port is not None:
            out.append(Endpoint(svc["procname"], host_of(svc["hpup"], att.stack), port))
    return sorted(out, key=lambda e: e.procname)


def _not_listening(exc: IpcError) -> bool:
    """Did the connection find no process at all? A refused credential says
    "refused" too, from a process that is up (AD2-4, #3177)."""
    if exc.refused or exc.unresponsive:
        return False
    return "connection refused" in exc.reason.lower()


def admit(
    att: Attachment, dest: Destination, ipc: Ipc, attach_root: Path | None = None
) -> Admission:
    """The live checks: are the attached tables still registered, who writes the
    destination, and who serves it.

    Read-only: every call is `probe` or `hdb_reader`. Refuses a stack that does
    not answer, whose processes disagree about the HDB, or whose HDB readers
    cannot be asked.
    """
    obs, structural = observe(att, ipc)
    if structural:
        raise UqsError("; ".join(f"{f.component}: {f.message}" for f in structural))
    _still_registered(att, obs, attach_root)
    readers = readers_of(att, obs, dest.hdb_dir, ipc, remote=_is_remote(dest.hdb_dir))
    return Admission(_writers(att, obs, dest), readers, obs, gateways_of(att, obs))


def _still_registered(att: Attachment, obs: Observation, attach_root: Path | None) -> None:
    """The start gate's live check (live.py), applied to a backfill (#2761).

    The manifest's `verified` survives a tickerplant restart that dropped a
    runtime-only registration; a backfill admitted on it alone writes partitions
    for a table no process holds, and that no end of day will write. So when the
    start gate would ask - a stack on another machine, or a table a restart does
    not restore - the tickerplant `observe` already asked must still register
    every attached table, and list it among the users of each one it shares
    (#2764). When it would not ask, neither does this.
    """
    m = Manifest.load(att.name, attach_root)
    if not live.needed(att, m, backfill_coordination.HOST):
        return
    tp = obs.tickerplant
    if tp is None or not tp.up:
        where = f"{tp.endpoint.label} ({tp.error})" if tp else "the tickerplant"
        raise UqsError(
            f"whether attachment {att.name}'s tables are still registered on stack "
            f"{att.stack.id} at {att.stack.host} cannot be told: {where} does not answer, "
            "and a backfill is refused until it does."
        )
    probe, where = tp.probe or {}, tp.endpoint.label
    gone = live.unregistered(att, probe)
    if gone:
        raise UqsError(
            f"attachment {att.name} cannot be backfilled: "
            f"{live.lost(att, gone, where)} A backfill would write partitions for "
            "a table no process holds, and no end of day writes."
        )
    left = live.forgotten(att, m, probe)
    if left:
        raise UqsError(
            f"attachment {att.name} cannot be backfilled: {live.forgot(att, left, where)}"
        )
