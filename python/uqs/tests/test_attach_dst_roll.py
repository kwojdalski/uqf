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


NOW = _at("2026-12-15T10:00")
#: the instants a writer probes: a second before its zone's last clock changes
PROBES = [_at("2026-03-08T06:59:59"), _at("2026-11-01T05:59:59")]


def _q(when: datetime) -> str:
    return when.strftime("%Y.%m.%dD%H:%M:%S.000000000")


def _reported(answers: list[datetime], at: list[datetime] = PROBES) -> dict:
    return {
        **AHEAD,
        "now": _q(NOW),
        "roll_probe_at": [_q(t) for t in at],
        "roll_probe_got": [_q(t) for t in answers],
    }


def test_the_probe_answers_of_each_model_are_told_apart():
    """#3551: the writer only calls getroll; TorQ 5's answers read the zone's offset now (EST in
    December), TorQ 6's the offset at the roll."""
    five = [NEW_YORK_17._getroll(t, clock=NOW) for t in PROBES]
    six = [NEW_YORK_17_ROLL6._getroll(t) for t in PROBES]
    assert five != six
    a, b = writer_calendar.of(_reported(five)), writer_calendar.of(_reported(six))
    assert a is not None and a.roll_model == 5
    assert b is not None and b.roll_model == 6


def test_a_writer_with_nothing_to_probe_is_torq_5_because_the_models_agree():
    """A zone without clock changes (UTC) sends no instants: both models answer alike everywhere,
    so the default is recorded."""
    utc = {"rolltimeoffset": "0", "rolltz_adj": "0", "datatz_adj": "0", "rolltimezone": "GMT"}
    cal = writer_calendar.of({**utc, "roll_probe_at": [], "roll_probe_got": []})
    assert cal is not None and cal.roll_model == 5
    cal = writer_calendar.of(AHEAD)
    assert cal is not None and cal.roll_model == 5


def test_a_getroll_that_fits_neither_model_is_refused_naming_the_instants():
    wrong = [t + timedelta(hours=3) for t in PROBES]
    state = _reported(wrong)
    assert writer_calendar.of(state) is None
    why = writer_calendar.probe_refusal(state)
    assert "2026.03.08D06:59:59" in why and "neither TorQ 5's nor TorQ 6's" in why
    short = {**_reported(wrong), "roll_probe_got": []}
    assert writer_calendar.of(short) is None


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


H = 3600 * 10**9
# the cases the hunter's q diff (`.qdev.calendar.day` over TorQ 6's own getroll/gl) disagreed on
_MODEL6 = [
    # (roll offset, zone, instant, the date q files it under)
    (-23 * H, "America/New_York", "2026-11-01T05:00", date(2026, 11, 1)),  # repeated hour (W1)
    (2 * H, "Australia/Sydney", "2026-04-04T15:00", date(2026, 4, 4)),
    (2 * H, "Pacific/Auckland", "2026-04-04T13:00", date(2026, 4, 4)),
]


@pytest.mark.parametrize(("offset", "zone", "when", "day"), _MODEL6)
def test_model_6_files_a_row_by_the_roll_that_opened_its_period_as_q_does(offset, zone, when, day):
    """W1, W2: a repeated hour rolls at its second occurrence (`.tz.gl`); day_of walks the rolls."""
    cal = writer_calendar.Calendar(offset, 0, 0, zone, "", 6)
    assert cal.day_of(_at(when)) == day


def test_model_6_roll_in_a_gap_is_the_instant_q_gives_it_and_the_day_before_starts_there(
    monkeypatch,
):
    """W3: a roll at 02:00 New York on 2026-03-08 (a gap) is 07:00Z; the day it closes began at
    the roll before it, 07:00Z the day before - not the wall-clock hour a day earlier."""
    cal = writer_calendar.Calendar(2 * H, 0, 0, "America/New_York", "", 6)
    monkeypatch.setattr(writer_calendar, "of", lambda _state: cal)
    assert cal._getroll(_at("2026-03-07T12:00")) == _at("2026-03-08T07:00")
    start = writer_calendar.earliest_day_start({}, _at("2026-03-08T07:00"))
    assert start == _at("2026-03-07T07:00")
