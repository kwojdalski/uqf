"""A DURATION, the one grammar uqs reads a span of time in (#1857, #2121):
`30` is seconds, `1.5m`, `500ms`, `5m`, `2h`, `7d` carry a unit, and the
value is exact to the nanosecond."""

from __future__ import annotations

import pytest

from uqs import duration


@pytest.mark.parametrize(
    ("value", "ns"),
    [
        ("30", 30 * 10**9),
        ("1.5m", 90 * 10**9),
        ("500ms", 5 * 10**8),
        ("0.000000001", 1),
        ("30s", 30 * 10**9),
        ("5m", 300 * 10**9),
        ("2h", 7200 * 10**9),
        ("7d", 7 * 86_400 * 10**9),
        (" 5m ", 300 * 10**9),
        (600, 600 * 10**9),
        (1.5, 15 * 10**8),
        # exactly: 0.1h is 360s, not a float's neighbour of it
        ("0.1h", 360 * 10**9),
    ],
)
def test_it_reads_the_nanoseconds_given(value, ns):
    assert duration.nanoseconds(value) == ns


@pytest.mark.parametrize(
    "value", ["", "m", "5 m", "-5m", "1w", "1D", "5M", "1e3", "٣s", True, float("nan")]
)
def test_anything_else_is_refused_saying_what_a_duration_is(value):
    with pytest.raises(duration.DurationError, match=r"a number of seconds, or a number and"):
        duration.nanoseconds(value)


def test_finer_than_a_nanosecond_is_refused_not_rounded():
    with pytest.raises(duration.DurationError, match="finer than a nanosecond"):
        duration.nanoseconds("0.0000000001")


def test_seconds_and_whole_seconds():
    assert duration.seconds("1.5m") == 90.0
    assert duration.whole_seconds("500ms") == 1
    assert duration.seconds(-1) == -1.0, "a number passes, for the caller's own range check"


@pytest.mark.parametrize("value", [float("inf"), float("-inf"), float("nan")])
def test_a_number_that_is_not_finite_is_no_span_of_seconds(value):
    """#2520: TOML reads inf and nan as numbers; whole_seconds then overflowed."""
    with pytest.raises(duration.DurationError, match=r"a number of seconds, or a number and"):
        duration.whole_seconds(value)


def test_decimal_multiplication_cannot_hide_a_subnanosecond_remainder():
    with pytest.raises(duration.DurationError, match="finer"):
        duration.nanoseconds("1." + "0" * 28 + "1s")


def test_timeout_rounds_up_before_any_float_conversion():
    assert duration.whole_seconds("16777216.000000001s") == 16777217
    assert duration.whole_seconds(9_000_000_001) == 9_000_000_001  # an int is never a float


@pytest.mark.parametrize("value", ["99999999999999d", "106752d", 10**10, 1e10])
def test_a_duration_longer_than_q_s_largest_timespan_is_refused_naming_it(value):
    with pytest.raises(duration.DurationTooLong, match=str(value)[:6]):
        duration.whole_seconds(value) if isinstance(value, int) else duration.seconds(value)
    with pytest.raises(duration.DurationTooLong):
        duration.nanoseconds(value)


def test_a_timeout_option_is_capped_at_what_its_consumers_take():
    """#3637: poll's millisecond int overflowed at 25d with a traceback."""
    import typer

    from uqs.cli.common import vocabulary

    assert vocabulary.whole_seconds("20d") == 20 * 86400
    for parse in (vocabulary.whole_seconds, vocabulary.seconds):
        with pytest.raises(typer.BadParameter, match="longer than the 2000000 seconds"):
            parse("25d")


def test_a_span_of_time_is_not_held_to_the_wait_cap():
    """#3637's cap is for waits: `--last 30d`, `--older-than 90d` and a replay's
    `--start-offset` are spans nothing waits on, so they keep the DURATION limit."""
    import typer

    from uqs.cli.common import vocabulary

    assert vocabulary.span_seconds("30d") == 30 * 86400
    assert vocabulary.any_seconds("90d") == 90 * 86400
    for wait in (True, False):
        info = vocabulary.duration("--x", help="h", wait=wait)
        parse = info.parser
        assert parse is not None
        if wait:
            with pytest.raises(typer.BadParameter, match="longer than the 2000000 seconds"):
                parse("30d")
        else:
            assert parse("30d") == 30 * 86400
