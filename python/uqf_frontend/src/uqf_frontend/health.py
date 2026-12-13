"""Fleet health: what process.csv declares, against what actually answers.

Before this, fleet health existed only as the ``uqs status`` CLI, which
shells out to ``torq.sh`` and inspects **local OS processes**; exposing it
over HTTP needed backend work of its own.

The design choice worth stating: liveness is determined by an **IPC probe**,
not by OS process inspection. Two reasons, and the second is the interesting
one:

1. It does not shell out per request, which is the actual objection to
   wrapping the CLI.
2. It works whether or not the process is on this machine. OS inspection only
   ever works locally, so it would tie fleet health to one deployment shape
   (local demo versus production-shaped). Probing over IPC largely
   removes that tie: the same mechanism answers both deployments, and a
   process that answers IPC is up in the only sense a frontend cares about.

What a probe cannot tell you is whether a *declared* process was never
started versus started and crashed - both simply do not answer. That
distinction needs OS or supervisor knowledge, and is called out as unknown
rather than guessed at.
"""

from __future__ import annotations

from dataclasses import dataclass

from uqf_frontend import ops
from uqf_frontend.fleet import Fleet, concurrently
from uqf_frontend.procfile import DeclaredProcess


@dataclass(frozen=True)
class ProcessHealth:
    """One declared process, and what probing it found."""

    process: str
    proctype: str
    host: str
    declared_port: int | None
    start_with_all: bool
    #: True when the process answered an IPC probe.
    up: bool
    pid: int | None = None
    reported_port: int | None = None
    reported_process: str | None = None
    error: str | None = None
    #: Set when the process that answered is not the one declared on that
    #: port - a stale process squatting a port, which looks healthy to any
    #: check that only asks "is something listening?".
    identity_mismatch: str | None = None
    #: True when a port placeholder in process.csv could not be resolved, so
    #: liveness is undetermined rather than down.
    port_unresolved: bool = False


def check(fleet: Fleet, declared: list[DeclaredProcess]) -> list[ProcessHealth]:
    """Probe every declared process and report health for each.

    Never raises: a probe failure is that process's ``error``, so one
    unreachable or misbehaving process cannot blank the fleet view - the same
    rule the usage fan-out follows.
    """
    # Every process at once (fleet.concurrently): one after another, two
    # hung processes at the probe timeout outlasted the browser's wait (#3185).
    return concurrently(lambda proc: _check_one(fleet, proc), declared)


def _check_one(fleet: Fleet, proc: DeclaredProcess) -> ProcessHealth:
    """One declared process probed; never raises."""
    if proc.port is None:
        return ProcessHealth(
            process=proc.procname,
            proctype=proc.proctype,
            host=proc.host,
            declared_port=None,
            start_with_all=proc.start_with_all,
            up=False,
            port_unresolved=True,
            error="port placeholder in process.csv could not be resolved",
        )

    result = fleet.probe(proc.host, proc.port, ops.IDENTITY)
    if not result.ok:
        return ProcessHealth(
            process=proc.procname,
            proctype=proc.proctype,
            host=proc.host,
            declared_port=proc.port,
            start_with_all=proc.start_with_all,
            up=False,
            error=result.error,
        )

    row = _first_row(result.value)
    reported = str(row.get("procname")) if row.get("procname") is not None else None
    mismatch = None
    if reported and reported not in ("unknown", proc.procname):
        mismatch = (
            f"port {proc.port} is answering as {reported!r}, "
            f"but process.csv declares {proc.procname!r} there"
        )

    return ProcessHealth(
        process=proc.procname,
        proctype=proc.proctype,
        host=proc.host,
        declared_port=proc.port,
        start_with_all=proc.start_with_all,
        up=True,
        pid=_int(row.get("pid")),
        reported_port=_int(row.get("port")),
        reported_process=reported,
        identity_mismatch=mismatch,
    )


def summarise(health: list[ProcessHealth]) -> dict[str, int]:
    """Counts an ops dashboard leads with.

    ``down_unexpected`` excludes processes with ``startwithall=0``, because
    those being down is the configured behaviour rather than a fault - tap1
    in this repo is exactly that case, and counting it as a failure would
    make the headline number permanently wrong.

    A port answering as another process is not the declared process running
    (the squatter of the module's README section), so it is not counted
    ``up``; it counts ``down`` and, when startwithall, ``down_unexpected``,
    and also ``identity_mismatches``. up + down + undetermined = declared.
    """

    def running(h: ProcessHealth) -> bool:
        return h.up and not h.identity_mismatch

    return {
        "declared": len(health),
        "up": sum(1 for h in health if running(h)),
        "down": sum(1 for h in health if not running(h) and not h.port_unresolved),
        "down_unexpected": sum(
            1 for h in health if not running(h) and not h.port_unresolved and h.start_with_all
        ),
        "undetermined": sum(1 for h in health if h.port_unresolved),
        "identity_mismatches": sum(1 for h in health if h.identity_mismatch),
    }


def _first_row(value: object) -> dict:
    # `getattr` then `callable`, not `hasattr` then `value.to_dicts()`: after
    # a hasattr check the static type is still `object`, so the call is
    # unverifiable. Binding the attribute first gives something a checker can
    # see is callable - and it is also what actually guards the call, since
    # hasattr passing does not mean the attribute is a method.
    to_dicts = getattr(value, "to_dicts", None)
    if callable(to_dicts):
        rows = to_dicts()
        return rows[0] if rows else {}
    if isinstance(value, list) and value and isinstance(value[0], dict):
        return value[0]
    return {}


def _int(value: object) -> int | None:
    # Narrow explicitly rather than calling int() on `object` behind an
    # ignore comment. int() accepts str/bytes/SupportsInt/SupportsIndex, so
    # `object` really is wrong - the ignore was hiding a genuine gap rather
    # than a checker quirk, and a value of some other type reached the
    # except clause instead of being rejected here.
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, int | float | str):
        try:
            return int(value)
        except ValueError:
            return None
    return None
