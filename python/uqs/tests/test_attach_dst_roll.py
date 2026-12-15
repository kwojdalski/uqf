"""#3373 TIME3-2: a native TorQ stack files rows by the rolls its STP actually made, and the STP
computes each roll with the offset in force at the roll before (eodtime.q's adjtime reads `.z.p`).

A wdb rolling at 17:00 America/New_York: on 2026-03-08 it rolled at 22:00Z (EST's 17:00), not
the zone rule's 21:00Z; on 2026-11-01 it rolled at 21:00Z and again at 22:00Z. Pure functions
over a reported state: nothing is reached or started."""

from __future__ import annotations

import dataclasses
from datetime import UTC, date, datetime, timedelta

import pytest

from uqs.attach import backfill_fence, writer_calendar

NEW_YORK_17 = writer_calendar.Calendar(
    roll_offset_ns=-7 * 3600 * 10**9, roll_adj_ns=-5 * 3600 * 10**9, roll_zone="America/New_York"
)


def _at(text: str) -> datetime:
    return datetime.fromisoformat(text).replace(tzinfo=UTC)


@pytest.mark.parametrize(
    ("when", "day"),
    [
        ("2026-03-08T20:59", date(2026, 3, 8)),
        # the stack had not rolled yet (22:00Z): getday at the instant says the 9th
        ("2026-03-08T21:30", date(2026, 3, 8)),
        ("2026-03-08T22:30", date(2026, 3, 9)),
        ("2026-03-09T20:30", date(2026, 3, 9)),
        ("2026-11-01T20:30", date(2026, 11, 1)),
        # the hour between the double roll is a date of its own: getday says the 1st
        ("2026-11-01T21:30", date(2026, 11, 2)),
        ("2026-11-01T22:30", date(2026, 11, 2)),
        ("2026-07-15T21:30", date(2026, 7, 16)),
        ("2026-01-15T21:30", date(2026, 1, 15)),
    ],
)
def test_a_row_is_named_by_the_roll_the_stack_made_before_it(when, day):
    assert NEW_YORK_17.day_of(_at(when)) == day


def test_the_plan_names_the_partitions_the_stack_filed_a_dst_span_in():
    """The plan reached 03-09 for [20:00, 22:00) on 03-08; the stack filed all of it in 03-08."""
    assert NEW_YORK_17.days_of(_at("2026-03-08T20:00"), _at("2026-03-08T22:00")) == [
        date(2026, 3, 8)
    ]


NEW_YORK_17_ROLL6 = dataclasses.replace(NEW_YORK_17, roll_model=6)


@pytest.mark.parametrize(
    ("when", "day"),
    [
        ("2026-03-08T20:59", date(2026, 3, 8)),
        # TorQ 6 rolls at 17:00 EDT = 21:00Z: 21:30Z is already the next date
        ("2026-03-08T21:30", date(2026, 3, 9)),
        ("2026-03-08T22:30", date(2026, 3, 9)),
        ("2026-11-01T20:30", date(2026, 11, 1)),
        # one roll a day: 21:30Z is 16:30 EST, before the 22:00Z roll
        ("2026-11-01T21:30", date(2026, 11, 1)),
        ("2026-11-01T22:30", date(2026, 11, 2)),
    ],
)
def test_a_torq_6_stack_rolls_in_the_zones_local_time(when, day):
    assert NEW_YORK_17_ROLL6.day_of(_at(when)) == day


def test_the_roll_model_travels_in_the_runner_text_and_no_field_means_torq_5():
    assert NEW_YORK_17_ROLL6.runner_text.endswith(",zone=America/New_York,roll=6")
    assert writer_calendar.of_runner_text(NEW_YORK_17_ROLL6.runner_text) == NEW_YORK_17_ROLL6
    assert "roll=" not in NEW_YORK_17.runner_text
    assert writer_calendar.of_runner_text(NEW_YORK_17.runner_text).roll_model == 5


def test_the_reported_roll_model_is_read_and_a_missing_one_is_torq_5():
    state = {**AHEAD, "roll_model": "6"}
    six, five = writer_calendar.of(state), writer_calendar.of(AHEAD)
    assert six is not None and six.roll_model == 6
    assert five is not None and five.roll_model == 5
    assert writer_calendar.of({**AHEAD, "roll_model": "7"}) is None


def test_torq_6_rolls_are_one_local_day_apart_across_the_clock_change():
    first = NEW_YORK_17_ROLL6._getroll(_at("2026-03-07T23:00"))
    assert first == _at("2026-03-08T21:00")
    assert NEW_YORK_17_ROLL6._getroll(first) == _at("2026-03-09T21:00")
    assert NEW_YORK_17._getroll(_at("2026-03-07T23:00")) == _at("2026-03-08T22:00")


AHEAD = {
    "procname": "wdb1",
    "proctype": "wdb",
    "partition": "2026.11.04",
    "native_day": "2026.11.03",
    "now": "2026.11.03D12:00:00.000000000",
    "next_roll": "2026.11.03D22:00:00.000000000",
    "reloadcomplete": True,
    "rolltimeoffset": str(-7 * 3600 * 10**9),
    "rolltz_adj": str(-5 * 3600 * 10**9),
    "datatz_adj": "0",
    "rolltimezone": "America/New_York",
}


def test_a_stack_filling_a_day_ahead_of_its_calendar_is_refused():
    """After the double roll the STP files a day ahead of getday until it restarts: where the
    stack put a row is then unknown, and no backfill may guess."""
    found: list = []
    backfill_fence.fence(AHEAD, [date(2026, 10, 20)], timedelta(hours=1), found)
    (ahead,) = [f for f in found if f.code == "native-ahead"]
    assert ahead.level == "blocker" and ahead.facts == {
        "partition": "2026-11-04",
        "native_day": "2026-11-03",
    }
    level: list = []
    backfill_fence.fence(AHEAD | {"partition": "2026.11.03"}, [date(2026, 10, 20)],
                         timedelta(hours=1), level)  # fmt: skip
    assert not [f for f in level if f.code == "native-ahead"]
