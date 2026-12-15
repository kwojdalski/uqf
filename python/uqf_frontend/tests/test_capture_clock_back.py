"""A local clock that goes back must not lose the repeated hour (#3516).

`.usage.usage.time` is the process's own clock, so after daylight saving ends
the rows of 01:00-02:00 are written a second time, each older than the
watermark. The fake fleet filters as USAGE_SINCE does: strictly newer than what
it is sent, on the long.
"""

from __future__ import annotations

import datetime as dt

import pytest

from uqf_frontend.capture import JsonlSink, MemorySink, UsageCapture, clock_changed_lately
from uqf_frontend.fleet import FakeFleet

EPOCH = dt.datetime(2000, 1, 1)


def at(hour: int, minute: int = 0, second: int = 0) -> int:
    """2026.10.25 as the process's clock reads it, as q's long."""
    when = dt.datetime(2026, 10, 25, hour, minute, second)
    return int((when - EPOCH).total_seconds()) * 1_000_000_000


def usage(stamp: int, ident: int) -> dict:
    return {"time": f"t{stamp}", "time_ns": stamp, "id": ident, "status": "b"}


def q(log: list[dict]):
    """The process: rows in the order they were written, filtered like q."""
    return lambda since, lim: sorted(
        (r for r in log if r["time_ns"] > since), key=lambda r: r["time_ns"]
    )[:lim]


@pytest.mark.parametrize("kind", ["memory", "jsonl"])
def test_the_repeated_hour_is_captured_on_a_day_the_clock_changes(tmp_path, kind):
    sink = MemorySink() if kind == "memory" else JsonlSink(tmp_path)
    log = [usage(at(1, 59, 59), 1)]
    cap = UsageCapture(FakeFleet({"rdb1": q(log)}), sink, clock_changed=lambda: True)
    assert cap.capture_once().captured == {"rdb1": 1}
    log += [usage(at(1, 10), 2), usage(at(1, 50), 3)]  # the clock fell back to 01:00
    assert cap.capture_once().captured == {"rdb1": 2}
    assert cap.capture_once().captured == {"rdb1": 0}, "read again, held already: nothing twice"
    log.append(usage(at(2, 0, 1), 4))
    assert cap.capture_once().captured == {"rdb1": 1}
    rows = sink.rows_since("rdb1", at(0))
    assert sorted(r["id"] for r in rows) == [1, 2, 3, 4]


def test_without_a_clock_change_the_filter_is_the_plain_one():
    log = [usage(at(1, 59, 59), 1)]
    sink = MemorySink()
    cap = UsageCapture(FakeFleet({"rdb1": q(log)}), sink, clock_changed=lambda: False)
    cap.capture_once()
    log.append(usage(at(1, 10), 2))
    assert cap.capture_once().captured == {"rdb1": 0}, "the plain capture is unchanged"


def test_identical_rows_in_the_overlap_are_each_held_once(tmp_path):
    same = [usage(at(1, 30), 7), usage(at(1, 30), 7)]
    log = [*same, usage(at(1, 59, 59), 1)]
    sink = MemorySink()
    cap = UsageCapture(FakeFleet({"rdb1": q(log)}), sink, clock_changed=lambda: True)
    cap.capture_once()
    log.append(usage(at(1, 30), 7))  # a third like them, written in the repeated hour
    assert cap.capture_once().captured == {"rdb1": 1}


def test_a_resumed_capture_reads_the_repeated_hour_back_too(tmp_path):
    sink = JsonlSink(tmp_path)
    log = [usage(at(1, 59, 59), 1)]
    UsageCapture(FakeFleet({"rdb1": q(log)}), sink, clock_changed=lambda: True).capture_once()
    log.append(usage(at(1, 10), 2))
    again = UsageCapture(FakeFleet({"rdb1": q(log)}), sink, clock_changed=lambda: True)
    assert again.capture_once().captured == {"rdb1": 1}


def test_the_host_clock_check_sees_a_change_within_a_day(monkeypatch):
    import time

    monkeypatch.setenv("TZ", "Europe/London")
    time.tzset()
    try:
        stamp = dt.datetime(2026, 10, 25, 12, tzinfo=dt.UTC).timestamp()
        assert clock_changed_lately(stamp)
        assert not clock_changed_lately(stamp + 3 * 86400)
    finally:
        monkeypatch.undo()
        time.tzset()


def test_recomputed_display_time_is_not_a_new_row():
    log = [usage(at(1, 30), 1)]
    cap = UsageCapture(FakeFleet({"rdb1": q(log)}), MemorySink(), clock_changed=lambda: True)
    assert cap.capture_once().total == 1
    log[0] = log[0] | {"time": "2026-10-25T01:30:00Z"}
    assert cap.capture_once().total == 0


def test_two_hour_rollback_keeps_early_rows():
    log = [usage(at(2, 59), 1)]
    cap = UsageCapture(FakeFleet({"rdb1": q(log)}), MemorySink(), clock_changed=lambda: True)
    assert cap.capture_once().total == 1
    log.append(usage(at(1, 5), 2))
    assert cap.capture_once().total == 1
    assert cap.capture_once().total == 0


def test_a_capture_restarted_after_a_clock_back_day_does_not_append_rows_twice(tmp_path):
    """FE-4: the archive's last line is the repeated hour's, older than the
    newest row; resuming from it re-fetched and re-appended what was held."""
    sink = JsonlSink(tmp_path)
    log = [usage(at(1, 59, 59), 1)]
    UsageCapture(FakeFleet({"rdb1": q(log)}), sink, clock_changed=lambda: True).capture_once()
    log += [usage(at(1, 10), 2), usage(at(1, 50), 3)]
    UsageCapture(FakeFleet({"rdb1": q(log)}), sink, clock_changed=lambda: True).capture_once()
    assert sink.last_watermark("rdb1") == at(1, 59, 59)
    later = UsageCapture(FakeFleet({"rdb1": q(log)}), sink, clock_changed=lambda: False)
    assert later.capture_once().captured == {"rdb1": 0}
    assert sorted(r["id"] for r in sink.rows_since("rdb1", at(0))) == [1, 2, 3]
