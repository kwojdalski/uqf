"""Finding out what the stack IS, from the stack, using only the configuration.

Discovery is asked first - at the discovery address the attachment recorded,
never one computed from a default - for the processes it knows. The
tickerplant and every consumer are then asked directly what they are, which
stack they belong to (`-stackid`), which TorQ they run and how they are
configured. Nothing here changes anything: every call is the read-only `probe`.

Every process is asked at the address discovery lists for it (`hpup`), not at
--host (#1651): that is the address the stack's own processes use, so a
process reachable only through --host (a tunnel, an alias) is reported, not
passed. A loopback name in `hpup` means the stack's own machine, so it is
asked at --host; a name that does not resolve here is reported as that.

A process counts as THIS stack's only if it says so itself. That is the check
that turns "discovery answered on 6051" into a refusal: 6051 is a perfectly
good discovery, of the wrong stack.
"""

from __future__ import annotations

import posixpath
from dataclasses import dataclass, field
from typing import Any

from uqs.attach.config import Attachment, Stack
from uqs.attach.findings import Finding
from uqs.attach.remote import Endpoint, Ipc, IpcError
from uqs.stack.hosts import loopback

TICKERPLANT = "segmentedtickerplant"
CHAINED = "segmentedchainedtickerplant"
CONSUMERS = ("rdb", "wdb")


@dataclass(frozen=True)
class Proc:
    procname: str
    proctype: str
    endpoint: Endpoint
    #: the decoded `probe` answer, None when it could not be asked
    probe: dict[str, Any] | None = None
    error: str = ""
    #: it answered, and refused the attachment's credential (#1651)
    refused: bool = False

    @property
    def up(self) -> bool:
        return self.probe is not None

    @property
    def addressable(self) -> bool:
        """Does discovery list it at a port? One listed without (`unaddressable`) is down."""
        return self.endpoint.port > 0


@dataclass
class Observation:
    discovery: Proc
    #: every service discovery lists: {"procname", "proctype", "hpup"}
    services: list[dict[str, str]] = field(default_factory=list)
    tickerplant: Proc | None = None
    consumers: list[Proc] = field(default_factory=list)
    #: running rdb/wdb processes the attachment does NOT manage
    unmanaged: list[Proc] = field(default_factory=list)
    #: rdb/wdb processes discovery lists, the attachment does not manage, that are down:
    #: a down wdb cannot say it is not writing the HDB (ATTACH2-1)
    unmanaged_down: list[Proc] = field(default_factory=list)
    chained: list[Proc] = field(default_factory=list)
    #: proctypes and names of everything else discovery lists (hdb, sort, gateway ...)
    others: list[dict[str, str]] = field(default_factory=list)

    def procs(self) -> list[Proc]:
        found = [self.discovery, self.tickerplant, *self.consumers]
        return [p for p in found if p is not None]

    def asked(self) -> list[Proc]:
        """`procs` and the rdbs and wdbs the attachment does not manage (any more): a
        consumer a `--replace --consumer` dropped still holds what was attached there."""
        return [*self.procs(), *self.unmanaged, *self.unmanaged_down]

    def hdb_wdbs(self) -> list[Proc]:
        """The wdbs whose directories decide where the attachment's HDB is: every
        up wdb of the stack, its own consumers and those it does not manage (#2767).

        One set for every judge of the HDB: pinning (service.observed_storage),
        preflight's STORAGE_MISMATCH (preflight_components.storage), an attached
        backfill's writers (backfill_admission) and `uqs data --attachment`
        (hdb_where). An attachment made with `--consumer rdb1` learns its HDB from
        a wdb it does not manage, so that wdb moving must be noticed too."""
        return [p for p in [*self.consumers, *self.unmanaged] if p.up and p.proctype == "wdb"]

    def hdb_writers(self) -> list[Proc]:
        """`hdb_wdbs` and every up rdb, which writes the HDB at end of day too: the
        processes an end-of-day fence must ask."""
        rdbs = [p for p in [*self.consumers, *self.unmanaged] if p.up and p.proctype == "rdb"]
        return [*self.hdb_wdbs(), *rdbs]


def sorts_at_end_of_day(p: Proc) -> bool:
    """Does `p` sort the tables it saves with its sort.csv at end of day? A wdb does, and so
    does an rdb that saves: TorQ's rdb.q `savetable` runs `.sort.sorttab` on every table
    before writing it, when `.rdb.savetables` is set (TorQ's default). An rdb that does not
    report the flag is taken to save, as TorQ's default does (#3373 ATTACH3-17)."""
    if p.proctype == "wdb":
        return True
    return p.proctype == "rdb" and (p.probe or {}).get("savetables", True) is not False


def probe_dir(probe: dict[str, Any], key: str) -> str:
    """A directory a process reports (a wdb's `savedir`/`hdbdir`, a tickerplant's
    `tplogdir`/`schemafile`) as a path on its host: hsym's colon dropped, and a
    relative one - TorQ's default `:hdb` - joined to the process's working
    directory, as q resolves it. Read as written it named a path relative to
    wherever uqs ran (#3177, #3249). The one cwd-joining rule: pinning, preflight,
    the backfill admission and `uqs data --attachment` all read a reported
    directory through it."""
    path = str(probe.get(key, "")).lstrip(":")
    cwd = str(probe.get("cwd", ""))
    if path and cwd:
        return posixpath.normpath(posixpath.join(cwd, path))
    return path.rstrip("/") or path


def port_of(hpup: str) -> int | None:
    """The port in discovery's `:host:port`."""
    tail = hpup.rsplit(":", 1)[-1]
    return int(tail) if tail.isdigit() else None


def unaddressable(svc: dict[str, str], stack: Stack) -> Proc:
    """A process discovery lists at an `hpup` that names no port: returned down, with an
    error saying so, so the blockers for a down process fire - never dropped, which left it
    unreloaded, unverified and unmentioned (#3405 ATTACH3-13)."""
    name, hpup = svc["procname"], svc["hpup"]
    return Proc(
        name,
        svc["proctype"],
        Endpoint(name, host_of(hpup, stack), 0),
        None,
        f"discovery lists it at {hpup!r}, which names no port: it cannot be asked anything",
    )


def host_of(hpup: str, stack: Stack) -> str:
    """The host to reach a listed process at: the one discovery lists, except
    that the stack's loopback (or no host) is the stack's machine."""
    parts = hpup.split(":")
    named = parts[1] if len(parts) >= 3 else ""
    if not named or loopback(named):  # the one loopback rule (ATTACH-20)
        return stack.host
    return named


def ask(
    ipc: Ipc,
    host: str,
    procname: str,
    proctype: str,
    port: int,
    tables: list[str],
    resolve: str = "",
) -> Proc:
    endpoint = Endpoint(procname, host, port)
    request: dict[str, Any] = {"tables": tables}
    if resolve:
        request["resolve"] = resolve
    try:
        answer = ipc.call(endpoint, "probe", request)
        return Proc(answer.get("procname") or procname, proctype, endpoint, answer)
    except IpcError as exc:
        return Proc(procname, proctype, endpoint, None, exc.reason, exc.refused)


def refused(att: Attachment, p: Proc) -> Finding:
    """A process that answered and refused the attachment's credential (kola's
    authentication failure): said as that, not as a process that is down (#1651)."""
    st = att.stack
    secret = f"${st.password_env}" if st.password_env else "TorQ's demo password"
    return Finding(
        "blocker",
        "STACK_REFUSES_ATTACH_CREDENTIALS",
        p.procname,
        f"{p.endpoint.label} refuses the attachment's credential (user {st.user}, password "
        f"from {secret}): {p.error}",
        "give the user and --password-env the stack's access list accepts; the process is up",
        {"user": st.user},
    )


def tickerplant(
    stack: Stack, services: list[dict[str, str]], ipc: Ipc, tables: list[str]
) -> tuple[Proc | None, list[Finding]]:
    """The attachment's tickerplant among the `services` discovery lists, asked
    about `tables` - or None and the finding that says why there is not one."""
    tps = [s for s in services if s["proctype"] == TICKERPLANT]
    if stack.tickerplant:
        # a name of another kind of process is named as such, not taken as one (ATTACH-6)
        named = [s for s in services if s["procname"] == stack.tickerplant]
        if named and not any(s["proctype"] == TICKERPLANT for s in named):
            kinds = ", ".join(sorted({s["proctype"] for s in named}))
            return None, [
                Finding(
                    "blocker",
                    "NOT_A_TICKERPLANT",
                    stack.tickerplant,
                    f"--tickerplant {stack.tickerplant} is a {kinds} process, not a {TICKERPLANT}",
                    "name the stack's tickerplant with --tickerplant",
                )
            ]
        tps = [s for s in named if s["proctype"] == TICKERPLANT]
    if len(tps) != 1:
        return None, [
            Finding(
                "blocker",
                "NO_TICKERPLANT" if not tps else "AMBIGUOUS_TICKERPLANT",
                "tickerplant",
                f"discovery lists {len(tps)} {TICKERPLANT} process(es) "
                f"({', '.join(s['procname'] for s in tps) or 'none'}); "
                "an attachment needs exactly one",
                "name it with --tickerplant",
            )
        ]
    port = port_of(tps[0]["hpup"])
    if port is None:
        return None, [
            Finding(
                "blocker",
                "TICKERPLANT_UNADDRESSABLE",
                tps[0]["procname"],
                f"discovery lists {TICKERPLANT} {tps[0]['procname']} at "
                f"{tps[0]['hpup']!r}, which names no port: it cannot be asked anything",
                "check the tickerplant's registration with discovery (its `hpup`)",
            )
        ]  # one tickerplant listed and unreachable is not "none listed" (#3177)
    host = host_of(tps[0]["hpup"], stack)
    return ask(ipc, host, tps[0]["procname"], TICKERPLANT, port, tables), []


def observe(att: Attachment, ipc: Ipc) -> tuple[Observation, list[Finding]]:
    """Ask discovery, then the tickerplant and the consumers.

    Returns what was seen and the findings that stopped it seeing more: an
    unreachable discovery ends it, a missing tickerplant leaves the rest.
    """
    stack, names = att.stack, [t.name for t in att.tables]
    found: list[Finding] = []
    disc = ask(
        ipc, stack.discovery_host, "discovery", "discovery", stack.discovery_port, names,
        resolve=att.publisher.advertised_host,
    )  # fmt: skip
    obs = Observation(disc)
    if not disc.up:
        found.append(
            refused(att, disc)
            if disc.refused
            else Finding(
                "blocker",
                "DISCOVERY_UNREACHABLE",
                "discovery",
                f"discovery at {stack.discovery_host}:{stack.discovery_port} does not answer: "
                f"{disc.error}",
                "check the stack id and --discovery; they are recorded in the attachment and "
                "never defaulted",
            )
        )
        return obs, found
    obs.services = list((disc.probe or {}).get("services", []))
    by_type: dict[str, list[dict[str, str]]] = {}
    for svc in obs.services:
        by_type.setdefault(svc["proctype"], []).append(svc)

    obs.tickerplant, missing = tickerplant(stack, obs.services, ipc, names)
    found.extend(missing)

    want = set(stack.consumers)
    for kind in CONSUMERS:
        for svc in by_type.get(kind, []):
            port = port_of(svc["hpup"])
            proc = (
                unaddressable(svc, stack)
                if port is None
                else ask(ipc, host_of(svc["hpup"], stack), svc["procname"], kind, port, names)
            )
            if not want or svc["procname"] in want:
                obs.consumers.append(proc)
            else:
                (obs.unmanaged if proc.up else obs.unmanaged_down).append(proc)
    for name in want - {p.procname for p in obs.consumers}:
        found.append(
            Finding(
                "blocker",
                "UNKNOWN_CONSUMER",
                name,
                f"{name} is named as a consumer but discovery lists no rdb or wdb of that name",
                "fix --consumer, or start the process",
            )
        )
    for svc in by_type.get(CHAINED, []):
        port = port_of(svc["hpup"])
        # one listed without a port is kept, down, as a consumer is: its warning still fires
        obs.chained.append(
            unaddressable(svc, stack)
            if port is None
            else ask(ipc, host_of(svc["hpup"], stack), svc["procname"], CHAINED, port, names)
        )
    skip = {"discovery", TICKERPLANT, CHAINED, *CONSUMERS}
    obs.others = [s for s in obs.services if s["proctype"] not in skip]
    return obs, found
