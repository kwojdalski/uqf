"""The one time-range parser every `uqs` command shares (#1735): the bounds,
--date, --last, and how a mix or a gap is refused. Each command's own tests
hold only that it hands its options here."""

from __future__ import annotations

import re
from datetime import UTC, date, datetime, timedelta

import pytest

from uqs import duration, timerange
from uqs.paths import UqsError, UqsUsageError

FROM = datetime(2026, 9, 13, tzinfo=UTC)
NOW = datetime(2026, 9, 20, 12, 30, tzinfo=UTC)


# --- one bound ---------------------------------------------------------------


def test_a_bound_without_an_offset_is_utc_and_one_with_is_converted():
    assert timerange.parse_bound("--from", "2026-09-13") == FROM
    assert timerange.parse_bound("--from", "2026-09-13T02:00+02:00") == FROM


@pytest.mark.parametrize(
    "text",
    [
        "2026-09-13T00:00",
        "2026-09-13T00:00:00Z",
        "2026.09.13",
        "2026.09.13D00:00",
        "2026.09.13D00:00:00.000000000",
    ],
)
def test_iso_with_a_t_and_q_literals_are_both_accepted(text):
    """The `T` form is one shell word, so it needs no quoting; the q form is
    what someone working in q types."""
    assert timerange.parse_bound("--from", text) == FROM


def test_a_q_literal_finer_than_a_microsecond_is_refused_not_truncated():
    """datetime stops at the microsecond. A bound silently moved is a
    different range."""
    with pytest.raises(UqsError, match="finer than a microsecond"):
        timerange.parse_bound("--from", "2026.09.13D00:00:00.000000001")


@pytest.mark.parametrize(
    "text",
    [
        "2026-09-13T00:00:00.000000001",
        "2026-09-13T00:00:00.0000001Z",
        "2026-09-13T00:00:00.9999999+02:00",
        "2026-09-13 00:00:00,1234567",
    ],
)
def test_an_iso_bound_finer_than_a_microsecond_is_refused_like_the_q_literal(text):
    """One rule for both spellings (#1317). `datetime.fromisoformat` keeps the
    first six digits of a longer fraction without a word, so before this the
    same instant was refused as a q literal and silently narrowed as ISO -
    `--to ...123456789` ran the worker 789 ns short of what was typed."""
    with pytest.raises(UqsError, match=re.escape(f"--to {text!r} is finer than a microsecond")):
        timerange.parse_bound("--to", text)


@pytest.mark.parametrize(
    "text", ["2026-09-13T00:00:00.123456000Z", "2026.09.13D00:00:00.123456000"]
)
def test_trailing_zeros_past_the_microsecond_are_not_finer(text):
    assert timerange.parse_bound("--from", text) == FROM.replace(microsecond=123456)


def test_a_q_literal_that_is_not_a_real_date_is_refused():
    with pytest.raises(UqsError, match="not a real date"):
        timerange.parse_bound("--from", "2026.02.30")


def test_a_bound_that_is_not_iso_is_refused_by_name():
    with pytest.raises(UqsError, match="--to must be a date or a timestamp"):
        timerange.parse_bound("--to", "13/09/2026")


# --- --date and --last -----------------------------------------------------


@pytest.mark.parametrize("text", ["2026-09-13", "2026.09.13"])
def test_date_is_from_that_day_to_the_next(text):
    r = timerange.resolve(None, None, day=text)
    assert (r.start, r.end) == (FROM, FROM + timedelta(days=1))


@pytest.mark.parametrize("text", ["2026-09-13T06:00", "13/09/2026", "2026.09.13D00:00"])
def test_date_takes_a_day_alone(text):
    with pytest.raises(UqsError, match="--date must be a day"):
        timerange.resolve(None, None, day=text)


@pytest.mark.parametrize(
    ("text", "span"),
    [
        ("500ms", timedelta(milliseconds=500)),
        ("30s", timedelta(seconds=30)),
        ("5m", timedelta(minutes=5)),
        ("2h", timedelta(hours=2)),
        ("7d", timedelta(days=7)),
        # #2121: a DURATION as every other option takes one - bare is seconds
        ("300", timedelta(seconds=300)),
        ("1.5m", timedelta(seconds=90)),
        (300.0, timedelta(seconds=300)),
    ],
)
def test_last_is_the_duration_up_to_now(text, span):
    r = timerange.resolve(None, None, last=text, now=NOW)
    assert (r.start, r.end, r.last) == (NOW - span, NOW, span)


@pytest.mark.parametrize("text", ["m", "-1h", "1w", "1D", "5 m"])
def test_last_is_a_duration(text):
    with pytest.raises(
        UqsError, match=re.escape(f"--last {text!r}: a duration is {duration.FORMS}")
    ):
        timerange.resolve(None, None, last=text)


@pytest.mark.parametrize("text", ["1.0000015", "90.0000005s", 1.0000015])
def test_last_finer_than_a_microsecond_is_refused_not_rounded(text):
    """#3254: a bound that fine is refused; --last was rounded silently."""
    with pytest.raises(UqsError, match=re.escape(f"--last {text!r} is finer than a microsecond")):
        timerange.resolve(None, None, last=text, now=NOW)


def test_last_to_the_microsecond_is_kept_exactly():
    r = timerange.resolve(None, None, last="1.000001", now=NOW)
    assert r.last == timedelta(seconds=1, microseconds=1)


@pytest.mark.parametrize("text", ["0s", "0", 0.0])
def test_last_must_cover_time(text):
    with pytest.raises(UqsError, match=re.escape(f"--last {text!r}: the range must be longer")):
        timerange.resolve(None, None, last=text)


@pytest.mark.parametrize(
    ("given", "name"),
    [
        ({"range_from": "0001-01-01T00:00+01:00", "range_to": "2026-01-01"}, "--from"),
        ({"range_from": "2026-01-01", "range_to": "9999-12-31T23:00-02:00"}, "--to"),
        ({"last": "999999999d"}, "--last"),
        ({"last": "9999999999d"}, "--last"),
        ({"day": "9999-12-31"}, "--date"),
        # #2951: within datetime's years but not q's, where `"P"$` is a null
        ({"range_from": "0206-09-11", "range_to": "0206-09-12"}, "--from"),
        ({"range_from": "1600.01.01", "range_to": "2026.01.01"}, "--from"),
        ({"range_from": "1708-12-31T23:59:59.999999", "range_to": "2026-01-01"}, "--from"),
        ({"range_from": "2026-01-01", "range_to": "3000-01-01"}, "--to"),
        ({"range_from": "2026-01-01", "range_to": "2291-01-01"}, "--to"),
        ({"day": "1700-01-01"}, "--date"),
        ({"last": "200000d"}, "--last"),
    ],
)
def test_a_bound_past_what_a_timestamp_holds_is_a_usage_error(given, name):
    """#2519: an OverflowError traceback, exit 1, from every range-taking command."""
    given = {"range_from": None, "range_to": None} | given
    with pytest.raises(UqsUsageError, match=f"{name} .* is outside the range a timestamp"):
        timerange.resolve(**given, now=NOW)


def test_the_first_and_last_bounds_q_parses_are_taken():
    """The edges of `"P"$`, checked on KDB-X: 1709.01.01 and 2290.12.31D23:59:59.999999."""
    held = timerange.resolve("1709-01-01", "2290-12-31T23:59:59.999999")
    assert held.bounds == (
        datetime(1709, 1, 1, tzinfo=UTC),
        datetime(2290, 12, 31, 23, 59, 59, 999999, tzinfo=UTC),
    )


# --- the three ways, one at a time ----------------------------------------------


def test_from_to_is_half_open():
    r = timerange.resolve("2026-09-13", "2026-09-14T06:00")
    assert (r.start, r.end, r.last) == (FROM, datetime(2026, 9, 14, 6, tzinfo=UTC), None)


@pytest.mark.parametrize(
    "given",
    [
        ("2026-09-13", None, "2026-09-13", None),
        (None, "2026-09-14", None, "1h"),
        (None, None, "2026-09-13", "1h"),
    ],
)
def test_two_ways_at_once_are_refused_with_the_usage(given):
    lo, hi, day, last = given
    with pytest.raises(UqsError, match="cannot be given together") as exc:
        timerange.resolve(lo, hi, day, last)
    assert timerange.USAGE in str(exc.value)


@pytest.mark.parametrize(
    ("lo", "hi", "missing"), [(None, None, "--from"), ("2026-09-13", None, "--to")]
)
def test_a_range_a_command_needs_whole_says_which_bound_is_missing(lo, hi, missing):
    with pytest.raises(UqsError, match=f"no {missing} - {re.escape(timerange.USAGE)}"):
        timerange.resolve(lo, hi)


def test_an_open_ended_command_takes_either_bound_or_neither():
    assert timerange.resolve(None, None, open_ended=True) == timerange.TimeRange(None, None)
    r = timerange.resolve("2026-09-13", None, open_ended=True)
    assert (r.start, r.end) == (FROM, None)


@pytest.mark.parametrize(("lo", "hi"), [("2026-09-13", "2026-09-13"), ("2026-09-14", "2026-09-13")])
def test_an_empty_range_is_refused(lo, hi):
    with pytest.raises(UqsError, match="the range is empty"):
        timerange.resolve(lo, hi)


# --- what a coarser command asks of a range ----------------------------------------


def test_a_whole_day_is_one_day():
    assert timerange.resolve("2026-09-13", "2026-09-14").day("replay takes") == date(2026, 9, 13)
    assert timerange.resolve(None, None, day="2026-09-13").day("x") == date(2026, 9, 13)


@pytest.mark.parametrize(
    ("lo", "hi"), [("2026-09-13", "2026-09-15"), ("2026-09-13T06:00", "2026-09-14T06:00")]
)
def test_anything_but_one_whole_day_is_refused_by_what_needs_one(lo, hi):
    with pytest.raises(UqsError, match="replay takes one whole day"):
        timerange.resolve(lo, hi).day("replay takes")


@pytest.mark.parametrize(
    ("lo", "hi", "dates"),
    [
        ("2026-09-13", "2026-09-15", (date(2026, 9, 13), date(2026, 9, 14))),
        ("2026.09.13D00:00", "2026-09-15T00:00", (date(2026, 9, 13), date(2026, 9, 14))),
        (None, "2026-09-15", (None, date(2026, 9, 14))),
        ("2026-09-13", None, (date(2026, 9, 13), None)),
    ],
)
def test_the_partition_dates_are_the_whole_days_of_the_range(lo, hi, dates):
    assert timerange.resolve(lo, hi, open_ended=True).partition_dates("x copies") == dates


# --- whole partitions are refused, never rounded (#2245) -----------------------


@pytest.mark.parametrize(
    ("lo", "hi", "said"),
    [
        (
            "2026-09-13T06:00",
            "2026-09-15",
            "--from 2026-09-13T06:00:00 is not a day boundary; give --from 2026-09-13 or "
            "2026-09-14",
        ),
        # the partial LAST day was taken whole, past --to
        (
            "2026-09-13",
            "2026-09-15T06:00",
            "--to 2026-09-15T06:00:00 is not a day boundary; give --to 2026-09-15 or 2026-09-16",
        ),
        (None, "2026.09.15D00:00:00.000001", "--to 2026-09-15T00:00:00.000001 is not a day"),
        ("2026-09-13T00:00+02:00", None, "--from 2026-09-12T22:00:00 is not a day boundary"),
    ],
)
def test_a_bound_off_a_midnight_is_refused_naming_the_days_either_side(lo, hi, said):
    rng = timerange.resolve(lo, hi, open_ended=True)
    whole = f"`data seed` copies whole partitions: {said}"
    with pytest.raises(UqsUsageError, match=re.escape(whole)):
        rng.partition_dates("`data seed` copies")


NOW = datetime(2026, 11, 6, 10, 0, tzinfo=UTC)


@pytest.mark.parametrize(
    ("last", "dates"),
    [
        ("1d", (date(2026, 11, 5), date(2026, 11, 5))),  # yesterday - not today, the live day
        ("3d", (date(2026, 11, 3), date(2026, 11, 5))),
    ],
)
def test_last_on_a_partition_command_is_the_whole_days_before_today(last, dates):
    rng = timerange.resolve(None, None, None, last, open_ended=True, now=NOW)
    assert rng.partition_dates("x copies") == dates


@pytest.mark.parametrize(
    ("last", "said"), [("36h", "give --last 1d or 2d"), ("6h", "give --last 1d$")]
)
def test_last_that_is_not_whole_days_is_refused(last, said):
    rng = timerange.resolve(None, None, None, last, open_ended=True, now=NOW)
    with pytest.raises(UqsUsageError, match=f"--last {last} is not a whole number of days; {said}"):
        rng.partition_dates("x copies")


def test_last_one_day_is_yesterday_for_what_needs_one_day():
    rng = timerange.resolve(None, None, None, "1d", now=NOW)
    assert rng.day("replay takes") == date(2026, 11, 5)


# --- the half-open contract (#2055) ---------------------------------------------


@pytest.mark.parametrize(
    "hi", ["2026.09.15D00:00:00.000000", "2026-09-15T00:00:00.000000", "2026-09-15"]
)
def test_the_last_partition_is_the_one_before_an_end_at_midnight_at_any_precision(hi):
    """An end exactly at midnight owns none of that day, however it is written;
    one tick after it is refused, not rounded up to the whole day (#2245)."""
    assert timerange.resolve("2026-09-13", hi).partition_dates("x")[1] == date(2026, 9, 14)


def test_adjacent_ranges_share_their_boundary_exactly_once():
    """[a, b) and [b, c) tile [a, c): no instant lies in both, none between."""
    a, b, c = (
        timerange.resolve(x, None, open_ended=True).start
        for x in ("2026-09-13", "2026-09-14", "2026-09-15")
    )
    left, right, whole = (
        timerange.resolve("2026-09-13", "2026-09-14"),
        timerange.resolve("2026-09-14", "2026-09-15"),
        timerange.resolve("2026-09-13", "2026-09-15"),
    )
    assert (left.start, left.end, right.start, right.end) == (a, b, b, c)
    assert (whole.start, whole.end) == (a, c)
    assert left.end == right.start
    days = left.partition_dates("x") + right.partition_dates("x")
    assert days == (date(2026, 9, 13), date(2026, 9, 13), date(2026, 9, 14), date(2026, 9, 14))
    assert whole.partition_dates("x") == (date(2026, 9, 13), date(2026, 9, 14))


def test_a_reversed_range_is_refused_like_an_empty_one():
    with pytest.raises(UqsError, match="the range is empty"):
        timerange.resolve("2026-09-14", "2026-09-13")


def test_the_last_day_refused_names_its_end_not_its_year():
    """#3402: --date 2290-12-31 was "outside ... years 1709 to 2290" - a 2290 date. Its
    exclusive end, 2291-01-01, is what q's timestamp cannot hold."""
    with pytest.raises(UqsUsageError, match=re.escape(
        "--date '2290-12-31' ends at 2291-01-01, which a q timestamp cannot hold - "
        "the last --date is 2290-12-30"
    )):  # fmt: skip
        timerange.resolve(None, None, day="2290-12-31")
    assert timerange.resolve(None, None, day="2290-12-30").bounds[1] == datetime(
        2290, 12, 31, tzinfo=UTC
    )
    with pytest.raises(UqsUsageError, match="not including, 2291-01-01"):
        timerange.resolve("2290-12-31", "2291-01-01")


@pytest.mark.parametrize(("last", "said"), [(1728001, "1728001s"), (1234567.5, "1234567.5s")])
def test_the_whole_days_refusal_keeps_every_digit_of_last(last, said):
    """#3402: `%g` printed --last 1728001 as 1.728e+06s, which reads as exactly 20 days."""
    rng = timerange.resolve(None, None, None, last, open_ended=True, now=NOW)
    with pytest.raises(UqsUsageError, match=re.escape(f"--last {said} is not a whole number")):
        rng.partition_dates("x copies")


def test_a_last_finer_than_a_microsecond_is_refused_as_typed():
    """#3402: the option had already turned the text to float seconds, so the refusal
    quoted 1e-07, not what was typed (ERRMSG-18 fixed this for zero only)."""
    import typer

    from uqs.cli.common import vocabulary

    with pytest.raises(
        typer.BadParameter, match=re.escape("'0.0000001' is finer than a microsecond")
    ):
        vocabulary.span_seconds("0.0000001")
    assert vocabulary.span_seconds("0.000001") == 0.000001


def test_last_requires_a_representable_end_too():
    with pytest.raises(UqsUsageError, match="outside"):
        timerange.resolve(None, None, last="1d", now=timerange.Q_END)


def test_a_whole_partition_commands_refusal_names_days_not_last():
    """data sample/migrate/replay/seed/compress refuse --last: their hint must not offer it."""
    with pytest.raises(UqsUsageError, match=r"no --to - .*or --days N \(the N days") as e:
        timerange.resolve("2026-11-18", None, last_flag="--days")
    assert "--last" not in str(e.value)
    with pytest.raises(UqsUsageError, match="or --last DURATION"):
        timerange.resolve("2026-11-18", None)
