"""Where the plant's day began, read from its tickerplant's `writer_state` (#3516)."""

from __future__ import annotations

from datetime import UTC, datetime
from pathlib import Path

import pytest

from uqs.attach import plant_day
from uqs.attach.remote import IpcError
from uqs.paths import UqsError, paths_for_root

UQF_ROOT = Path(__file__).resolve().parents[3]


def _state(**over):
    base = {
        "procname": "stp1",
        "now": "2026.12.11D22:03:00.000000000",
        "next_roll": "2026.12.12D22:00:00.000000000",
        "rolltimeoffset": str(-2 * 3600 * 10**9),
        "rolltz_adj": "0",
        "datatz_adj": "0",
        "rolltimezone": "GMT",
        "datatimezone": "GMT",
        "native_day": "2026.12.12",
    }
    return {**base, **over}


def test_a_plant_rolling_at_2200_utc_began_its_day_at_the_last_roll():
    assert plant_day.day_start_of(_state()) == datetime(2026, 12, 11, 22, 0, tzinfo=UTC)


def test_a_new_york_plant_began_its_day_no_later_than_a_day_before_the_roll():
    """17:00 New York is 22:00 UTC in December: the day began at the roll a day before it,
    and on a day the clocks change the earliest it can have is taken."""
    state = _state(
        rolltimezone="America/New_York",
        rolltz_adj=str(-5 * 3600 * 10**9),
        rolltimeoffset=str(-7 * 3600 * 10**9),
        next_roll="2026.12.12D22:00:00.000000000",
    )
    assert plant_day.day_start_of(state) == datetime(2026, 12, 11, 22, 0, tzinfo=UTC)
    spring = _state(
        rolltimezone="America/New_York",
        rolltz_adj=str(-4 * 3600 * 10**9),
        rolltimeoffset=str(-7 * 3600 * 10**9),
        next_roll="2026.03.09D21:00:00.000000000",
    )
    assert plant_day.day_start_of(spring) <= datetime(2026, 3, 8, 21, 0, tzinfo=UTC)


def test_a_tickerplant_that_does_not_say_its_next_roll_is_refused_not_read_as_utc_midnight():
    with pytest.raises(UqsError, match="stp1 did not say when it rolls next"):
        plant_day.day_start_of(_state(next_roll=""))


def test_a_roll_calendar_that_cannot_be_read_is_refused():
    with pytest.raises(UqsError, match="reports a roll calendar that cannot be read"):
        plant_day.day_start_of(_state(rolltimezone="Nowhere/Atlantis"))


class _Down:
    def call(self, endpoint, op, request):
        raise IpcError(endpoint, op, "cannot connect: refused")


class _Says:
    def __init__(self, state):
        self.state, self.asked = state, []

    def call(self, endpoint, op, request):
        self.asked.append((endpoint.procname, endpoint.port, op))
        return self.state


def test_a_stack_that_is_down_is_named_and_not_guessed_at():
    paths = paths_for_root(UQF_ROOT)
    with pytest.raises(UqsError, match=r"stp1 \(port \d+\) does not answer .*cannot be told"):
        plant_day.current_start(paths, ipc=_Down())


def test_the_tickerplant_is_asked_writer_state_and_nothing_is_changed():
    paths = paths_for_root(UQF_ROOT)
    ipc = _Says(_state())
    assert plant_day.current_start(paths, ipc=ipc) == datetime(2026, 12, 11, 22, 0, tzinfo=UTC)
    assert [(p, op) for p, _, op in ipc.asked] == [("stp1", "writer_state")]
