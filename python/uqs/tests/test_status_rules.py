"""The rules every reader of a backfill status file applies alike (S8, S9, S10, S16).

`uqs job backfill --wait`, the frontend's status view and the Airflow sensor each judge whether a
success left its range uncovered. The first two share `uqs.status_rules`; the provider, which
depends on nothing, carries a copy, and this holds the three to one answer.
"""

from __future__ import annotations

import json

import pytest

from uqf_airflow_provider import status_reader, translate
from uqf_frontend import status as frontend_status
from uqs import status_rules
from uqs.stack import backfill_wait, once


def q(day_time: str) -> str:
    """`11T16:00:00` of December 2026 as a q status file writes it, to the nanosecond."""
    return f"2026-12-{day_time}.000000000" if day_time else ""


#: (clipped_to, range_to, updated_at, is it a gap?)
CASES = [
    ("", "11T16:00:00", "11T16:05:00", False),
    # the live edge: clipped at the start of the day the range ends in, a run that ended soon after
    ("11T00:00:00", "11T16:00:00", "11T16:05:00", False),
    ("11T00:00:00", "10T23:50:00", "11T00:20:00", False),  # not short at all
    ("10T00:00:00", "10T23:50:00", "11T00:20:00", False),  # a run that crossed midnight
    # a historical range clipped at its own day's start, read days later: a gap
    ("11T00:00:00", "11T16:00:00", "14T00:00:00", True),
    # a calendar stack's day starts at 17:00 UTC: its live clip is no gap
    ("10T17:00:00", "11T10:00:00", "11T10:05:00", False),
    # an explicit range ending in an earlier day, read a day and a half later: a gap
    ("10T00:00:00", "10T12:00:00", "11T20:00:00", True),
    # a clip anywhere earlier is a gap
    ("09T00:00:00", "11T16:00:00", "11T16:05:00", True),
]


@pytest.mark.parametrize(("clipped", "end", "updated", "gap"), CASES)
def test_the_wait_the_sensor_and_the_view_agree_on_a_gap(clipped, end, updated, gap):
    check(q(clipped), q(end), q(updated), gap)


def test_a_clip_400_ns_short_of_range_to_is_a_gap_for_all_three_readers():
    """S16: datetime holds six digits, so the wait and the sensor read these as equal."""
    end = "2026-12-09T12:00:00.000000900"
    late = "2026-12-20T00:00:00.000000000"
    check("2026-12-09T12:00:00.000000500", end, late, True)
    check(end, end, late, False)


def test_a_max_duration_stop_within_a_day_of_range_to_is_a_gap_for_all_readers():
    """A `complete stop between windows is mid-range, not the live edge a day start is."""
    clipped, end, updated = q("11T10:00:00"), q("11T16:00:00"), q("11T16:05:00")
    error = "max_duration 0D00:15:00.000000000 exceeded after 2 of 5 windows; covered through x"
    assert status_rules.uncovered(clipped, end, updated) is False
    assert status_rules.uncovered(clipped, end, updated, error) is True
    assert translate.uncovered(clipped, end, updated, error) is True
    status = {"clipped_to": clipped, "range_to": end, "updated_at": updated, "error": error}
    assert backfill_wait.uncovered_tail(status)


def test_a_once_run_is_a_gap_in_its_own_words_for_all_readers():
    """A --once run's clip read as "the source is not complete, or max_duration", and one within a
    day of range_to as the live edge: covered. Its why leads the error with "once: "."""
    clipped, end, updated = q("11T00:00:00"), q("12T00:00:00"), q("11T16:05:00")
    error = (
        "once: ran 1 of 2 planned windows, and the 1 it left, the earliest from x, stay uncovered"
    )
    assert status_rules.uncovered(clipped, end, updated) is False
    assert status_rules.uncovered(clipped, end, updated, error + "; other") is True
    assert translate.uncovered(clipped, end, updated, error) is True
    status = {"clipped_to": clipped, "range_to": end, "updated_at": updated, "error": error}
    assert backfill_wait.uncovered_tail({**status, "error": error + "; other"}) == error


def check(clipped: str, end: str, updated: str, gap: bool) -> None:
    assert status_rules.uncovered(clipped, end, updated) is gap
    assert translate.uncovered(clipped, end, updated) is gap
    status = {"clipped_to": clipped, "range_to": end, "updated_at": updated}
    assert bool(backfill_wait.uncovered_tail(status)) is gap
    seen = frontend_status.WorkerStatus(
        worker="w", instance_id="i", state="completed", source_version="v", range_from=end,
        range_to=end + "Z", cursor=None, rows_published=0, rows_fetched=0, windows_completed=0,
        reactions_owed=0, error=None, updated_at=updated + "Z", pid=1, host="h", run_id=None,
        clipped_to=(clipped + "Z") if clipped else None,
    )  # fmt: skip
    assert seen.uncovered is gap


def test_the_nanoseconds_of_a_q_stamp_are_the_same_in_the_copy():
    for text in ("2026-12-11T16:00:00.123456789", "2026-12-11T16:00:00", "2026-12-11T16:00:00.5Z"):
        assert status_rules.nanoseconds(text) == translate.nanoseconds(text)


def test_a_status_file_whose_error_is_not_utf8_is_read_by_the_sensor(tmp_path):
    """q writes an error's bytes as they came; the sensor called the whole file malformed."""
    path = tmp_path / "airflow_status_w1.txt"
    record = dict.fromkeys(status_reader.FIELDS, "") | {"state": "failed", "error": "caf@"}
    path.write_bytes(json.dumps(record).encode().replace(b"@", b"\xe9"))
    assert "caf\ufffd" in str(status_reader.read_status_file(path))


def test_an_unreadable_file_is_the_reason_a_wait_ends_not_a_missing_outcome(tmp_path):
    """S9: the same file made the wait say its process exited without an outcome."""
    path = tmp_path / "airflow_status_w1.txt"
    path.write_bytes(b'{"state": "caf\xe9"}')
    assert "UnicodeDecodeError" in status_rules.unreadable(path)
    assert status_rules.unreadable(tmp_path / "absent.txt") == ""
    path.write_text(json.dumps({"state": "completed"}))
    assert status_rules.unreadable(path) == ""
    assert once.status_rules is status_rules


def test_a_wait_names_the_unreadable_file_when_its_process_is_gone(tmp_path, monkeypatch):
    from datetime import UTC, datetime, timedelta

    from uqs import paths as stack_paths

    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    (tmp_path / "airflow_status_w1.txt").write_bytes(b'{"state": "caf\xe9"}')
    launched = datetime(2026, 12, 10, 12, tzinfo=UTC)
    state, code, error = backfill_wait.wait_for_outcome(
        stack_paths.default_paths(), "w1", "v1", launched, launched + timedelta(days=1), launched,
        sleep=lambda _: None, is_up=lambda: False, now=lambda: launched + timedelta(minutes=5),
    )  # fmt: skip
    assert (state, code) == ("abandoned", 1) and "cannot be read (UnicodeDecodeError" in error
