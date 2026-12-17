"""A timestamp typed to fewer than nine fractional digits names an interval (#3588)."""

from __future__ import annotations

import pytest

from uqf_frontend import instants, queries
from uqf_frontend.catalog import QType, Table

TABLE = Table(name="t", description="", columns={"time": QType.TIMESTAMP})

#: a row at each end of 12:00:00.123 and just outside it, in ns since 1970
BASE = instants.nanoseconds("2026-09-17T12:00:00Z")
MS = BASE + 123_000_000
ROWS = {
    "before": MS - 1,
    "first": MS,
    "inside": MS + 456_789,
    "last": MS + 999_999,
    "after": MS + 1_000_000,
}


def ns(series) -> int:
    return series.dt.epoch("ns")[0]


def matches(text: str, op: str) -> set[str]:
    """The rows the filter `time <op> text` keeps, as q would apply what build_filters sends."""
    _, ops, (value,) = queries.build_filters(TABLE, [("time", op, text)])
    sent = ops[0]
    keep = {
        "within": lambda r: ns(value[0]) <= r <= ns(value[1]),
        "notwithin": lambda r: not ns(value[0]) <= r <= ns(value[1]),
        "lt": lambda r: r < ns(value),
        "le": lambda r: r <= ns(value),
        "gt": lambda r: r > ns(value),
        "ge": lambda r: r >= ns(value),
        "eq": lambda r: r == ns(value),
        "ne": lambda r: r != ns(value),
    }[sent]
    return {name for name, r in ROWS.items() if keep(r)}


MS_TEXT = "2026-09-17T12:00:00.123Z"


@pytest.mark.parametrize(
    ("op", "expected"),
    [
        ("eq", {"first", "inside", "last"}),
        ("ne", {"before", "after"}),
        ("lt", {"before"}),
        ("ge", {"first", "inside", "last", "after"}),
        ("le", {"before", "first", "inside", "last"}),
        ("gt", {"after"}),
    ],
)
def test_each_operator_at_millisecond_precision(op, expected):
    assert matches(MS_TEXT, op) == expected


def test_the_operators_partition_the_rows_the_way_eq_does():
    eq, lt, gt = (matches(MS_TEXT, o) for o in ("eq", "lt", "gt"))
    assert eq | lt | gt == set(ROWS) and not (eq & lt or eq & gt or lt & gt)
    assert matches(MS_TEXT, "ne") == set(ROWS) - eq


def test_at_second_precision_the_whole_second_matches():
    sec = {"2026-09-17T12:00:00Z": 10**9}
    _, ops, (value,) = queries.build_filters(TABLE, [("time", "eq", "2026-09-17T12:00:00Z")])
    assert ops == ["within"]
    assert (ns(value[0]), ns(value[1])) == (BASE, BASE + sec["2026-09-17T12:00:00Z"] - 1)
    _, ops, (value,) = queries.build_filters(TABLE, [("time", "gt", "2026-09-17T12:00:00Z")])
    assert ops == ["ge"] and ns(value) == BASE + 10**9


def test_a_full_nanosecond_value_keeps_the_exact_match():
    text = "2026-09-17T12:00:00.123000000Z"
    for op in ("eq", "ne", "lt", "le", "gt", "ge"):
        _, ops, (value,) = queries.build_filters(TABLE, [("time", op, text)])
        assert ops == [op] and ns(value) == MS


def test_the_cell_text_typed_back_matches_its_row():
    row = MS + 456_789  # q carries nanoseconds; the cell shows the first three digits
    shown = instants.text(row)[:23] + "Z"
    assert shown == MS_TEXT
    assert "inside" in matches(shown, "eq")


def test_an_in_list_stays_exact():
    _, ops, _ = queries.build_filters(TABLE, [("time", "in", [MS_TEXT])])
    assert ops == ["in"]


def test_a_minute_or_hour_typed_names_that_minute_or_hour():
    """F3: `12:00Z` was cut to the first second; it names the minute (and `12Z` the hour)."""
    minute = instants.nanoseconds("2026-09-17T12:00Z")
    _, ops, (value,) = queries.build_filters(TABLE, [("time", "eq", "2026-09-17T12:00Z")])
    assert ops[0] == "within" and ns(value[1]) == minute + 60 * 10**9 - 1
    _, ops, (value,) = queries.build_filters(TABLE, [("time", "eq", "2026-09-17T12Z")])
    assert ns(value[1]) == minute + 3600 * 10**9 - 1
