"""uqs.timefmt stays a leaf: importing it loads no other uqs module (#1326).

uqf_frontend's read path imports it on every timestamp filter. If it ever
imported a sibling, the frontend would load that module - and every
import-time failure in it - onto a read-only `/query`.
"""

from __future__ import annotations

import subprocess
import sys

import pytest

from uqs.timefmt import finer_than_a_microsecond, timestamp


def test_importing_timefmt_loads_no_other_uqs_module():
    # A fresh interpreter: this process has already imported half of uqs.
    probe = (
        "import sys, uqs.timefmt; "
        "print(sorted(m for m in sys.modules if m.startswith('uqs.') and m != 'uqs.timefmt'))"
    )
    out = subprocess.run(
        [sys.executable, "-c", probe], capture_output=True, text=True, check=True
    ).stdout.strip()
    assert out == "[]"


@pytest.mark.parametrize(
    ("text", "finer"),
    [
        ("2026-09-13T00:00:00.000000001Z", True),
        ("2026.09.13D00:00:00.000000001", True),
        ("2026-09-13 00:00:00,1234567", True),
        ("2026-09-13T00:00:00.123456000Z", False),
        ("2026-09-13T00:00:00.123456Z", False),
        ("2026-09-13T00:00:00Z", False),
    ],
)
def test_finer_than_a_microsecond(text, finer):
    assert finer_than_a_microsecond(text) is finer


@pytest.mark.parametrize(
    "text", ["25:00:00", "2026-13-01T10:00:00", "2026.02.30D10:00:00", "2026-13-01T10:00:00Z"]
)
def test_an_impossible_time_is_not_a_time_and_comes_back_unchanged(text):
    """#3204 UQS3-9: a clock of 25:00:00 or a zone-less month 13 raised
    ValueError, and month 13 with a zone came back as if it were ISO-8601."""
    assert timestamp(text) == text


def test_a_possible_time_is_still_stamped():
    assert timestamp("2026-02-28T10:00:00Z") == "2026-02-28T10:00:00+00:00"


@pytest.mark.parametrize("text", ["20260913T000000.0000001Z", "20260913T000000,1234567"])
def test_a_basic_format_fraction_finer_than_a_microsecond_is_finer(text):
    """#3254: only the extended HH:MM:SS form was matched; uqf_frontend.instants
    matches both."""
    assert finer_than_a_microsecond(text) is True


@pytest.fixture
def london(monkeypatch):
    """This process's local zone set to Europe/London, whatever the machine's."""
    import time

    if not hasattr(time, "tzset"):
        pytest.skip("no time.tzset on this platform")
    monkeypatch.setenv("TZ", "Europe/London")
    time.tzset()
    yield
    monkeypatch.undo()
    time.tzset()


def test_a_time_of_day_takes_the_offset_in_force_at_that_time(london, monkeypatch):
    """#3254: a time of day got NOW's offset - on the spring-forward day, 00:30
    (GMT, before the 01:00 change) was stamped +01:00 at noon."""
    from datetime import datetime

    import uqs.timefmt as timefmt

    class Noon(datetime):
        @classmethod
        def now(cls, tz=None):
            base = datetime(2026, 3, 29, 12, 0, 0)  # local noon, BST
            return base if tz is None else base.astimezone(tz)

    monkeypatch.setattr(timefmt, "datetime", Noon)
    assert timefmt.timestamp("00:30:00") == "2026-03-29T00:30:00+00:00"
    assert timefmt.timestamp("12:00:00") == "2026-03-29T12:00:00+01:00"


def test_a_time_of_day_later_than_now_is_yesterdays(monkeypatch):
    """#3402: a row stamped 23:59:59 and read at 00:00:01 was dated today - a day ahead."""
    from datetime import datetime

    import uqs.timefmt as timefmt

    class JustAfterMidnight(datetime):
        @classmethod
        def now(cls, tz=None):
            base = datetime(2026, 12, 7, 0, 0, 1)
            return base if tz is None else base.replace(tzinfo=tz)

    monkeypatch.setattr(timefmt, "datetime", JustAfterMidnight)
    assert timefmt.timestamp("23:59:59", naive="utc") == "2026-12-06T23:59:59+00:00"
    assert timefmt.timestamp("00:00:01", naive="utc") == "2026-12-07T00:00:01+00:00"


@pytest.mark.parametrize("zone", ["+2530", "-01:60"])
def test_invalid_zone_is_left_unformatted(zone):
    raw = "2026.01.01D00:00:00" + zone
    assert timestamp(raw) == raw
