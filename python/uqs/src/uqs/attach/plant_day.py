"""Where the plant's day began: asked of the tickerplant that rolls it (#3516).

A day is the plant's, cut where its tickerplant rolls - 17:00 New York is 21:00 or 22:00
UTC, and the HDB's partition for the day that just ended is written then, not at UTC
midnight. Nothing in Python knows that roll: `.eodtime` in the tickerplant does, and
`writer_state` (attach/q/writer_state.q) reads it out - rolltimeoffset, the roll zone and
the next roll. This module asks, and works out the instant today began with the same
calendar the attach fences use (`attach.writer_calendar`); it restates no roll. A
tickerplant that cannot be asked is a refusal naming it, never UTC midnight: a guess
there once told an operator the day that had just ended was "not refillable yet".
"""

from __future__ import annotations

from datetime import UTC, datetime
from typing import Any

from uqs.attach import writer_calendar, writer_clock
from uqs.attach.remote import LOCAL_PASSWORD, LOCAL_USER, Endpoint, Ipc, IpcError, KolaIpc
from uqs.paths import UqsError, UqsPaths
from uqs.stack.listing import _list_processes

#: The process whose clock the plant's day is: the tickerplant the jobs read.
PROCESS = "stp1"


def day_start_of(state: dict[str, Any]) -> datetime:
    """The earliest instant the plant's current day can have begun, from a `writer_state`.

    The roll closes today, so today began one day before it - the same day in the roll zone,
    which is 23 or 25 hours on a day its clock changes, and TorQ rolls by the offset of the
    roll BEFORE, so the true start is within that change of it. The earliest is taken: a
    clip there leaves rows of the first hour of today to the live path, never writes them.
    """
    who = state.get("procname") or PROCESS
    cal = writer_calendar.of(state)
    if cal is None:
        raise UqsError(
            f"{who} reports a roll calendar that cannot be read (rolltimeoffset "
            f"{state.get('rolltimeoffset')!r}, roll zone {state.get('rolltimezone')!r}): "
            "where the plant's day begins cannot be told"
            + (f" - {why}" if (why := writer_calendar.probe_refusal(state)) else "")
        )
    try:
        roll = writer_clock.moment(str(state.get("next_roll") or ""))
    except UqsError:
        roll = None
    if roll is None:
        raise UqsError(
            f"{who} did not say when it rolls next: where the plant's day begins cannot be told"
        )
    return writer_calendar.earliest_day_start(state, roll.replace(tzinfo=UTC))


def current_start(
    paths: UqsPaths, *, base_port: int | None = None, ipc: Ipc | None = None
) -> datetime:
    """The instant the plant's day began, asked of this runtime's tickerplant.

    Raises UqsError, naming what is missing, when the runtime declares no tickerplant or it does
    not answer: the roll is unknown then, and a clock rule is not a stand-in for it."""
    port = next(
        (int(r["port"]) for r in _list_processes(paths, base_port) if r["procname"] == PROCESS),
        None,
    )
    if port is None:
        raise UqsError(
            f"this runtime declares no {PROCESS}: the plant's roll, and so where its day "
            "begins, is not known"
        )
    asking = ipc or KolaIpc(LOCAL_USER, LOCAL_PASSWORD)
    try:
        state = asking.call(Endpoint(PROCESS, "localhost", port, local=True), "writer_state", {})
    except IpcError as exc:
        raise UqsError(
            f"{PROCESS} (port {port}) does not answer ({exc.reason}): the plant's roll, and so "
            "where its day begins, cannot be told - start the stack, or run this once it is up"
        ) from None
    return day_start_of(state)
