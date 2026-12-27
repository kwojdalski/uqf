"""The processes that subscribed to a tickerplant before it was restarted.

A TorQ subscriber (rdb, wdb, the chained plant, metrics) subscribes once, when
it starts. When its tickerplant restarts it stays up, heartbeats `ok` and answers
queries; TorQ subscribes it again within five minutes (`.sub.AUTORECONNECT`) but
without a replay, so what was published in between misses the RDB and the HDB
(#3516) until it is restarted. The tickerplant's
own restart is what strands it, so the two places that can say so are `uqs
status`, which sees the two start times, and `uqs start`/`restart`, which knows
the plant is the one being started. uqf's own jobs are not named here: they
resubscribe themselves (`.qtorq.sub_resubscribe`, #2201).
"""

from __future__ import annotations

import json
from collections.abc import Callable, Iterable, Mapping, Sequence
from datetime import datetime

from uqs.liveness import process_started
from uqs.logger import get_logger
from uqs.model.pipeline_edges import VENDORED_PLANT_CLIENTS

log = get_logger()

#: The process types that publish to the subscribers above.
TICKERPLANT_PROCTYPES: frozenset[str] = frozenset({"segmentedtickerplant", "tickerplant"})


def plants_of(process_rows: Iterable[Mapping[str, str]]) -> list[str]:
    """The tickerplants of a process list (`effective_process_rows`)."""
    return [r["procname"] for r in process_rows if r.get("proctype") in TICKERPLANT_PROCTYPES]


#: Whether the plant's timer runs, and whether its next hourly or daily roll is a minute overdue:
#: TorQ publishes and rolls from that timer, and switches it off when a roll fails.
_DELIVERS_Q = '.j.j (0<system"t";.z.p<=0D00:01+@[value;`.stplg.nextendUTC;0Wp-0D01])'


def not_delivering(
    rows: Sequence[Mapping[str, str]],
    plants: Iterable[str],
    ask: Callable[[str, int], object] | None = None,
) -> list[str]:
    """The up tickerplants that accept rows and publish none: their timer is off, or a roll of
    theirs is overdue. Up, answering, and nothing reaches the RDB or the HDB. One that does not
    answer names nothing here: `Responds` shows that."""

    def over_ipc(expr: str, port: int) -> object:
        from uqs.stack.runtime import query  # noqa: PLC0415 - runtime imports the process model

        return query(expr, port, timeout=5)

    ask = ask or over_ipc
    port = {r["Process"]: r["Port"] for r in rows if r["Status"] == "up" and r["Port"].isdigit()}
    out = []
    for plant in (p for p in plants if p in port):
        try:
            said = ask(_DELIVERS_Q, int(port[plant]))
            timer, on_time = json.loads(said if isinstance(said, bytes | str) else str(said))
        except Exception as exc:  # noqa: BLE001 - kola raises its own, untyped, errors
            log.debug("could not ask {} whether it delivers: {}", plant, exc)
            continue
        if not (timer and on_time):
            out.append(plant)
    return out


def stranded(
    rows: Sequence[Mapping[str, str]],
    plants: Iterable[str],
    started: Callable[[int], datetime | None] | None = None,
) -> dict[str, list[str]]:
    """{tickerplant: the up subscribers that started before it did}.

    `rows` are `status` rows (Process, Status, PID). A subscriber older than
    the plant it listens to subscribed to the plant's previous incarnation, so
    it is the one to restart. A start time that cannot be read (another host, no
    `ps`) names nothing: an unknown is not a finding.
    """
    started = started or process_started
    pid = {r["Process"]: int(r["PID"]) for r in rows if r["Status"] == "up" and r["PID"].isdigit()}
    out: dict[str, list[str]] = {}
    for plant in plants:
        if plant not in pid or (born := started(pid[plant])) is None:
            continue
        old = [
            name
            for name in sorted(VENDORED_PLANT_CLIENTS)
            if name in pid and name != plant and (t := started(pid[name])) is not None and t < born
        ]
        if old:
            out[plant] = old
    return out


def to_restart(
    names_started: Iterable[str],
    plants: Iterable[str],
    up: Iterable[str],
    up_before: Iterable[str] | None,
    verb: str,
) -> dict[str, list[str]]:
    """{tickerplant a start or restart brought up: the running subscribers it
    left behind}.

    A `start` of a plant that was already up changed nothing; a `restart`
    always did. A subscriber started in the same command is new, so is not
    named. `up_before` None (not known) counts a `start` as a fresh plant."""
    started, now = set(names_started), set(up)
    before = set(up_before or ())
    fresh = [p for p in plants if p in started and (verb == "restart" or p not in before)]
    old = [c for c in sorted(VENDORED_PLANT_CLIENTS) if c in now and c not in started]
    return {p: old for p in fresh if old}
