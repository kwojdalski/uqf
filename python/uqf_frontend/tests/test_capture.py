"""Usage capture.

The ordering property here is the one that cannot be fixed after the fact: if
a write fails and the watermark advances anyway, those rows are pruned from q
and gone. So the retry behaviour gets explicit tests.
"""

from __future__ import annotations

import datetime as dt
import json
import time
from typing import Any

from uqf_frontend import ops
from uqf_frontend.capture import (
    CaptureResult,
    CaptureScheduler,
    JsonlSink,
    MemorySink,
    UsageCapture,
)
from uqf_frontend.fleet import FakeFleet, ProcessResult

#: q's epoch. A q timestamp cast with "j"$ is nanoseconds since this instant.
Q_EPOCH = dt.datetime(2000, 1, 1, tzinfo=dt.UTC)


def q_ns(when: dt.datetime, tail_ns: int = 0) -> int:
    """`when` as the long q's ``"j"$`` makes of it, plus a sub-microsecond tail
    that a Python datetime cannot carry - the precision #1316 is about."""
    if when.tzinfo is None:
        when = when.replace(tzinfo=dt.UTC)
    return (when - Q_EPOCH) // dt.timedelta(microseconds=1) * 1000 + tail_ns


def row(hour: int, status: str = "b", tail_ns: int = 0) -> dict:
    """A usage row as kola hands it back: ``time`` a datetime (microseconds
    at best) and ``time_ns`` the exact long USAGE_SINCE adds to every row."""
    when = dt.datetime(2026, 9, 15, hour)
    return {"time": when, "time_ns": q_ns(when, tail_ns), "status": status, "id": hour}


def test_first_pass_captures_everything_in_memory():
    fleet = FakeFleet({"rdb1": [row(10), row(11)]})
    sink = MemorySink()
    result = UsageCapture(fleet, sink).capture_once()
    assert result.captured == {"rdb1": 2}
    assert len(sink.rows["rdb1"]) == 2


def test_watermark_advances_to_the_newest_row_captured():
    fleet = FakeFleet({"rdb1": [row(10), row(12)]})
    cap = UsageCapture(fleet, MemorySink())
    cap.capture_once()
    assert cap.watermark("rdb1") == q_ns(dt.datetime(2026, 9, 15, 12))


def test_the_watermark_is_passed_to_q_so_filtering_happens_there():
    """Filtering in q rather than in Python is what keeps the fetch bounded."""
    fleet = FakeFleet({"rdb1": [row(10)]})
    cap = UsageCapture(fleet, MemorySink())
    cap.capture_once()
    process, program, args = fleet.calls[-1]
    assert program == ops.USAGE_SINCE
    assert args[0] == UsageCapture.EPOCH
    cap.capture_once()
    assert fleet.calls[-1][2][0] == q_ns(dt.datetime(2026, 9, 15, 10)) - 1


def test_the_watermark_is_a_q_long_never_a_datetime():
    """#1316. The epoch and every watermark are the long q compares against,
    taken from the row's ``time_ns`` - not from ``time``, which kola returns
    as a datetime that has already lost the nanoseconds."""
    assert isinstance(UsageCapture.EPOCH, int)
    assert UsageCapture.EPOCH == q_ns(dt.datetime(1970, 1, 1)), "1970 as ns since 2000"
    fleet = FakeFleet({"rdb1": [row(10, tail_ns=789)]})
    cap = UsageCapture(fleet, MemorySink())
    cap.capture_once()
    assert isinstance(cap.watermark("rdb1"), int)
    assert cap.watermark("rdb1") == q_ns(dt.datetime(2026, 9, 15, 10)) + 789, (
        "the watermark keeps the nanosecond tail the datetime dropped"
    )
    cap.capture_once()
    assert fleet.calls[-1][2][0] == cap.watermark("rdb1") - 1


def test_a_row_with_a_nanosecond_tail_is_not_re_archived_by_the_next_sweep():
    """#1316, the failure as it presented. The fleet filters exactly as
    USAGE_SINCE does - on the long - so this is only correct when the
    watermark the capture sends back is the long it was handed."""
    newest = row(10, tail_ns=789)
    fleet = FakeFleet({"rdb1": lambda since, lim: [r for r in [newest] if r["time_ns"] > since]})
    sink = MemorySink()
    cap = UsageCapture(fleet, sink)
    assert cap.capture_once().captured == {"rdb1": 1}
    assert cap.capture_once().captured == {"rdb1": 0}, "nothing new, nothing captured"
    assert len(sink.rows["rdb1"]) == 1, "the newest row is in the sink exactly once"


def test_a_second_pass_with_no_new_rows_captures_nothing():
    fleet = FakeFleet({"rdb1": lambda since, lim: [] if since > UsageCapture.EPOCH else [row(10)]})
    cap = UsageCapture(fleet, MemorySink())
    assert cap.capture_once().captured == {"rdb1": 1}
    assert cap.capture_once().captured == {"rdb1": 0}


def test_a_failed_sink_write_does_not_advance_the_watermark():
    """The property that makes capture retry-safe rather than lossy. If the
    watermark advanced on a failed write, those rows would be pruned from q
    before the next pass and lost permanently.
    """
    fleet = FakeFleet({"rdb1": [row(10)]})
    sink = MemorySink()
    sink.fail_on = {"rdb1"}
    cap = UsageCapture(fleet, sink)
    result = cap.capture_once()
    assert "rdb1" in result.failed
    assert cap.watermark("rdb1") == UsageCapture.EPOCH, "watermark must not advance"


def test_the_retry_after_a_failed_write_succeeds():
    fleet = FakeFleet({"rdb1": [row(10)]})
    sink = MemorySink()
    sink.fail_on = {"rdb1"}
    cap = UsageCapture(fleet, sink)
    cap.capture_once()
    sink.fail_on = set()
    assert cap.capture_once().captured == {"rdb1": 1}
    assert len(sink.rows["rdb1"]) == 1, "the row is captured exactly once across both passes"


def test_an_unreachable_process_is_reported_and_others_still_captured():
    fleet = FakeFleet({"rdb1": [row(10)], "hdb1": ConnectionError("refused")})
    result = UsageCapture(fleet, MemorySink()).capture_once()
    assert result.captured == {"rdb1": 1}
    assert "hdb1" in result.failed


def test_watermarks_are_independent_per_process():
    fleet = FakeFleet({"a": [row(10)], "b": [row(20)]})
    cap = UsageCapture(fleet, MemorySink())
    cap.capture_once()
    assert cap.watermark("a") != cap.watermark("b")


def test_batch_size_is_passed_to_q_as_a_bound():
    fleet = FakeFleet({"rdb1": []})
    UsageCapture(fleet, MemorySink(), batch=123).capture_once()
    assert fleet.calls[-1][2][1] == 123


def test_jsonl_sink_appends_one_line_per_row(tmp_path):
    sink = JsonlSink(tmp_path)
    sink.append("rdb1", [row(10), row(11)])
    sink.append("rdb1", [row(12)])
    lines = (tmp_path / "usage-rdb1.jsonl").read_text().strip().split("\n")
    assert len(lines) == 3
    assert json.loads(lines[0])["id"] == 10


def test_jsonl_sink_serialises_timestamps_rather_than_failing():
    """A datetime is not JSON-serialisable by default; the sink must not throw
    on the one column every row has.
    """
    import tempfile
    from pathlib import Path

    with tempfile.TemporaryDirectory() as d:
        JsonlSink(Path(d)).append("p", [row(10)])
        content = (Path(d) / "usage-p.jsonl").read_text()
        assert "2026-09-15" in content


def test_jsonl_sink_ignores_an_empty_batch(tmp_path):
    JsonlSink(tmp_path).append("rdb1", [])
    assert not list(tmp_path.glob("*.jsonl"))


def test_capture_result_totals_across_processes():
    fleet = FakeFleet({"a": [row(10)], "b": [row(11), row(12)]})
    assert UsageCapture(fleet, MemorySink()).capture_once().total == 3


# --- the scheduler: B2's gate ------------------------------------------
#
# "Usage rows are captured into durable storage before flushtime prunes
# them, verified by advancing a fake clock past the window." The clock is
# fake in both directions here: the scheduler's sleep is injected, and the
# q side is a FakeFleet that PRUNES, so a sweep that runs too late finds
# nothing - which is exactly how the real failure presents.


class PruningFleet:
    """A fleet whose rows vanish once they are older than the flush window.

    Stands in for `.usage.usage`, which drops rows from memory at
    `.usage.flushtime`. The point is that a capture which runs late does not
    error - it succeeds and captures nothing, and the history is simply
    gone. A test against a fleet that never prunes cannot tell a working
    capture from an absent one.
    """

    def __init__(self, rows: list[dict], flush_window: dt.timedelta) -> None:
        self._rows = rows
        self._window = flush_window
        self.now = dt.datetime(2026, 9, 15, 12, tzinfo=dt.UTC)

    @property
    def processes(self) -> tuple[str, ...]:
        return ("rdb1",)

    def one(self, process: str, program: str, *args: Any) -> ProcessResult:
        since, limit = args
        live = [
            r
            for r in self._rows
            if self.now - r["time"].replace(tzinfo=dt.UTC) <= self._window and r["time_ns"] > since
        ]
        return ProcessResult(process=process, ok=True, value=live[:limit], error=None)

    def per_process(self, program: str, *args: Any) -> list[ProcessResult]:
        return [self.one(name, program, *args) for name in self.processes]

    def probe(self, host: str, port: int, program: str, *args: Any) -> ProcessResult:
        raise NotImplementedError("capture never probes an arbitrary address")


def test_capture_runs_before_the_flush_window_prunes():
    """The gate. One sweep per interval, an interval well inside the window,
    and the rows survive in the sink after the clock has moved past the
    point where q would have dropped them.
    """
    window = dt.timedelta(hours=3)
    rows = [row(9), row(10), row(11)]
    fleet = PruningFleet(rows, window)
    sink = MemorySink()
    scheduler = CaptureScheduler(
        UsageCapture(fleet, sink), interval_seconds=1800, sleep=lambda _: None
    )

    # A sweep at 12:00 takes everything still in memory (09:00 onwards).
    scheduler.run_once()
    captured_early = len(sink.rows["rdb1"])
    assert captured_early == 3

    # Now advance well past the window. q has pruned all three.
    fleet.now = dt.datetime(2026, 9, 15, 18, tzinfo=dt.UTC)
    assert fleet.one("rdb1", ops.USAGE_SINCE, UsageCapture.EPOCH, 10).value == []

    # A later sweep adds nothing, and - the point - loses nothing either.
    scheduler.run_once()
    assert len(sink.rows["rdb1"]) == captured_early, (
        "rows captured before the window closed must still be in the sink"
    )


def test_without_a_scheduler_the_history_is_gone():
    """The negative of the gate, so it is testing something.

    The same fleet and the same clock, with no sweep until after the window:
    the capture succeeds and captures nothing. This is what the frontend did
    before the scheduler existed.
    """
    fleet = PruningFleet([row(9), row(10), row(11)], dt.timedelta(hours=3))
    sink = MemorySink()
    fleet.now = dt.datetime(2026, 9, 15, 18, tzinfo=dt.UTC)
    result = UsageCapture(fleet, sink).capture_once()
    assert result.captured == {"rdb1": 0}
    assert sink.rows == {}


def test_a_sweep_that_throws_does_not_kill_the_loop():
    """A capture that stopped silently is the failure this class exists to
    prevent, so a throwing sweep is reported and the next one still runs.
    """

    class Exploding(UsageCapture):
        def __init__(self) -> None:
            super().__init__(FakeFleet({}), MemorySink())
            self.calls = 0

        def capture_once(self) -> CaptureResult:
            self.calls += 1
            raise RuntimeError("gateway went away")

    capture = Exploding()
    scheduler = CaptureScheduler(capture, interval_seconds=1, sleep=lambda _: None)
    first = scheduler.run_once()
    second = scheduler.run_once()
    assert capture.calls == 2
    assert "gateway went away" in first.failed["*"]
    assert "gateway went away" in second.failed["*"]


def test_the_scheduler_sweeps_on_a_timer_and_stops():
    seen: list[int] = []
    fleet = FakeFleet({"rdb1": [row(10)]})
    scheduler = CaptureScheduler(
        UsageCapture(fleet, MemorySink()),
        interval_seconds=0.01,
        on_result=lambda r: seen.append(r.total),
    )
    scheduler.start()
    deadline = time.monotonic() + 5
    while len(seen) < 2 and time.monotonic() < deadline:
        time.sleep(0.01)
    scheduler.stop()
    assert not scheduler.running
    assert len(seen) >= 2, "the scheduler swept more than once"


def test_a_non_positive_interval_is_refused():
    """An interval of zero is a busy loop against the whole fleet."""
    import pytest

    with pytest.raises(ValueError, match="positive"):
        CaptureScheduler(UsageCapture(FakeFleet({}), MemorySink()), interval_seconds=0)


def test_a_restart_over_the_same_jsonl_sink_does_not_capture_rows_again(tmp_path):
    """#2413: the watermark is recovered from the sink, so a new UsageCapture -
    the API restarted - picks up where the last append left off."""
    rows = [row(10), row(11), row(12, tail_ns=7)]

    def usage_since(since, lim):
        return [r for r in rows if r["time_ns"] > since]

    sink = JsonlSink(tmp_path)
    UsageCapture(FakeFleet({"rdb1": usage_since}), sink).capture_once()
    again = UsageCapture(FakeFleet({"rdb1": usage_since}), JsonlSink(tmp_path))
    assert again.watermark("rdb1") == rows[-1]["time_ns"]
    again.capture_once()
    lines = (tmp_path / "usage-rdb1.jsonl").read_text().splitlines()
    assert len(lines) == len(rows)


def test_a_torn_last_line_is_skipped_when_recovering_the_watermark(tmp_path):
    sink = JsonlSink(tmp_path)
    sink.append("rdb1", [row(10), row(11)])
    with (tmp_path / "usage-rdb1.jsonl").open("a") as fh:
        fh.write('{"time_ns": 99')
    assert sink.last_watermark("rdb1") == row(11)["time_ns"]
    assert sink.last_watermark("never") is None


def test_a_row_fetched_again_after_a_torn_line_is_captured_whole(tmp_path):
    """#2584: the re-fetched row was appended onto the partial line, so it
    became part of an unparseable line and was never captured."""
    rows = [row(1), row(2), row(3), row(4)]
    sink = JsonlSink(tmp_path)
    sink.append("rdb1", rows[:2])
    path = tmp_path / "usage-rdb1.jsonl"
    with path.open("a") as fh:
        fh.write('{"time_ns": 3, "cm')

    def usage_since(since, lim):
        return [r for r in rows if r["time_ns"] > since]

    UsageCapture(FakeFleet({"rdb1": usage_since}), JsonlSink(tmp_path)).capture_once()
    parsed = []
    for line in path.read_text().splitlines():
        try:
            parsed.append(json.loads(line)["time_ns"])
        except ValueError:
            continue
    assert parsed == [r["time_ns"] for r in rows]


def test_rows_sharing_an_instant_cut_off_by_a_kill_are_captured_on_restart(tmp_path):
    """A capture killed mid-append left the archive ending inside a group of
    rows sharing one time_ns, and the restart resumed strictly after it: the
    rest of the group was lost (RACES-5). It resumes AT that instant, and
    leaves out only the rows the archive already holds."""
    same = row(12, tail_ns=5)
    rows = [row(10), same | {"id": 1}, same | {"id": 2}, same | {"id": 3}, row(13)]

    def usage_since(since, lim):
        return [r for r in rows if r["time_ns"] > since]

    sink = JsonlSink(tmp_path)
    sink.append("rdb1", rows[:2])  # killed after the first row of the group
    UsageCapture(FakeFleet({"rdb1": usage_since}), JsonlSink(tmp_path)).capture_once()
    lines = (tmp_path / "usage-rdb1.jsonl").read_text().splitlines()
    assert [json.loads(line)["id"] for line in lines] == [10, 1, 2, 3, 13]


def test_the_archive_keeps_each_rows_instant_to_the_nanosecond_in_utc(tmp_path):
    """Archived raw, kola's datetime was written naive and to the microsecond,
    so two rows 400 ns apart read as one instant with no zone (FRONT3-2). The
    archive holds what a route sends: UTC text to the nanosecond."""
    import polars as pl

    base = q_ns(dt.datetime(2026, 9, 15, 12))
    epoch_2000_ns = (
        (Q_EPOCH - dt.datetime(1970, 1, 1, tzinfo=dt.UTC)) // dt.timedelta(microseconds=1) * 1000
    )
    stamps = [base + 100, base + 500]
    frame = pl.DataFrame(
        {
            "time": pl.Series([epoch_2000_ns + t for t in stamps]).cast(pl.Datetime("ns", "UTC")),
            "time_ns": stamps,
            "status": ["c", "c"],
        }
    )
    UsageCapture(FakeFleet({"rdb1": lambda since, lim: frame}), JsonlSink(tmp_path)).capture_once()
    times = [
        json.loads(line)["time"]
        for line in (tmp_path / "usage-rdb1.jsonl").read_text().splitlines()
    ]
    assert times == ["2026-09-15T12:00:00.000000100Z", "2026-09-15T12:00:00.000000500Z"]


def _age(path, day: dt.date) -> None:
    """Make `path` look last written on `day` (UTC noon)."""
    import os

    when = dt.datetime(day.year, day.month, day.day, 12, tzinfo=dt.UTC).timestamp()
    os.utime(path, (when, when))


def test_the_archive_is_rotated_daily_and_old_days_removed(tmp_path):
    """GROWTH3-12: an archive kept whole grew with uptime. The active file is
    renamed to its last day when a later day's first row arrives, and a day
    older than the retention is removed."""
    sink = JsonlSink(tmp_path, retention_days=2)
    today = dt.datetime.now(dt.UTC).date()
    stale = tmp_path / f"usage-rdb1.{today - dt.timedelta(days=5):%Y%m%d}.jsonl"
    stale.write_text(json.dumps(row(1), default=str) + "\n")
    sink.append("rdb1", [row(10)])
    active = tmp_path / "usage-rdb1.jsonl"
    _age(active, today - dt.timedelta(days=1))
    sink.append("rdb1", [row(11)])
    yesterday = tmp_path / f"usage-rdb1.{today - dt.timedelta(days=1):%Y%m%d}.jsonl"
    assert [json.loads(line)["id"] for line in yesterday.read_text().splitlines()] == [10]
    assert [json.loads(line)["id"] for line in active.read_text().splitlines()] == [11]
    assert not stale.exists(), "a day past the retention is removed"
    assert sorted(p.name for p in tmp_path.iterdir()) == sorted([active.name, yesterday.name])


def test_a_rotation_never_touches_another_process_whose_name_starts_the_same(tmp_path):
    sink = JsonlSink(tmp_path, retention_days=1)
    other = tmp_path / "usage-rdb1.x.20000101.jsonl"
    other.write_text("{}\n")
    sink.append("rdb1", [row(10)])
    assert other.exists()


def test_the_watermark_and_the_instant_resume_across_a_rotation(tmp_path):
    """The resume path reads the previous day when the active file holds no
    complete row, or every row it holds shares the instant asked about."""
    same = row(12, tail_ns=5)
    sink = JsonlSink(tmp_path)
    sink.append("rdb1", [row(10), same | {"id": 1}])
    active = tmp_path / "usage-rdb1.jsonl"
    _age(active, dt.datetime.now(dt.UTC).date() - dt.timedelta(days=1))
    sink.rotate("rdb1")
    assert not active.exists()
    assert sink.last_watermark("rdb1") == same["time_ns"]
    sink.append("rdb1", [same | {"id": 2}])
    assert [r["id"] for r in sink.rows_at("rdb1", same["time_ns"])] == [2, 1]
    assert sink.last_watermark("rdb1") == same["time_ns"]


def test_a_failed_first_append_after_a_restart_does_not_archive_the_resumed_rows_twice(tmp_path):
    """E11: the resume count was spent before the append; a write that failed kept the
    watermark, the next pass fetched the instant again with the count already gone,
    and the rows the archive held there were appended a second time."""
    rows = [row(10), row(11), row(12)]

    def usage_since(since, lim):
        return [r for r in rows if r["time_ns"] > since]

    UsageCapture(FakeFleet({"rdb1": usage_since}), JsonlSink(tmp_path)).capture_once()

    class FlakySink(JsonlSink):
        fail = True

        def append(self, process, rows):
            if FlakySink.fail:
                FlakySink.fail = False
                raise OSError("No space left on device")
            super().append(process, rows)

    again = UsageCapture(FakeFleet({"rdb1": usage_since}), FlakySink(tmp_path))
    rows.append(row(13))
    assert again.capture_once().failed, "the first append fails"
    assert again.capture_once().failed == {}
    ids = [
        json.loads(line)["id"] for line in (tmp_path / "usage-rdb1.jsonl").read_text().splitlines()
    ]
    assert ids == [10, 11, 12, 13], ids


def test_late_ties_survive_retries_and_leave_room_for_newer_rows():
    same = row(10, tail_ns=789)
    log = [same]
    fleet = FakeFleet({"rdb1": lambda since, lim: [r for r in log if r["time_ns"] > since][:lim]})
    sink = MemorySink()
    cap = UsageCapture(fleet, sink, batch=1, clock_changed=lambda: False)
    assert cap.capture_once().total == 1
    log.extend([same.copy(), row(11)])
    sink.fail_on.add("rdb1")
    assert cap.capture_once().failed
    sink.fail_on.clear()
    assert cap.capture_once().total == 1
    assert cap.capture_once().total == 1
    assert cap.capture_once().total == 0
    assert sink.rows["rdb1"] == log


def test_empty_resume_poll_keeps_archived_tie_counts():
    sink = MemorySink()
    sink.append("rdb1", [row(10)])
    log = []
    cap = UsageCapture(
        FakeFleet({"rdb1": lambda since, lim: log}), sink, clock_changed=lambda: False
    )
    assert cap.capture_once().total == 0
    log.extend([row(10), row(10, status="c")])
    assert cap.capture_once().total == 1
    assert sink.rows["rdb1"] == log


def test_a_fractional_watermark_does_not_replace_an_archived_instant(tmp_path):
    sink = JsonlSink(tmp_path)
    sink.append("rdb1", [{"time_ns": 2}, {"time_ns": 3.9}])
    assert sink.last_watermark("rdb1") == 2
