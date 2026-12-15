"""UQS2-8: on the autumn double-roll day the roll before 22:00Z is 21:00Z, not a day back."""

from __future__ import annotations

from datetime import UTC, datetime

from uqs.attach import writer_calendar as w

NY = {
    "rolltimeoffset": 17 * 3600 * 10**9,
    "rolltz_adj": -5 * 3600 * 10**9,
    "datatz_adj": 0,
    "rolltimezone": "America/New_York",
    "datatimezone": "UTC",
}


def test_the_second_roll_of_the_autumn_day_follows_the_first_by_an_hour():
    roll = datetime(2026, 11, 1, 22, tzinfo=UTC)
    assert w.previous_roll(NY, roll) == datetime(2026, 11, 1, 21, tzinfo=UTC)


def test_an_ordinary_day_is_a_day_back():
    roll = datetime(2026, 10, 30, 21, tzinfo=UTC)
    assert w.previous_roll(NY, roll) == datetime(2026, 10, 29, 21, tzinfo=UTC)
