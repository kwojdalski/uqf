"""A cron entry's log and outcomes are rotated at a size limit, not kept forever (UQSREST-17)."""

from __future__ import annotations

import subprocess

import pytest

from uqs.cron import check, entries, retention, runs
from uqs.paths import UqsError


@pytest.fixture
def cron_dir(tmp_path, monkeypatch):
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    monkeypatch.setattr(runs.child, "run", lambda argv, **kw: subprocess.CompletedProcess(argv, 0))
    return tmp_path / "cron"


def test_a_run_rotates_a_full_log_and_outcomes_file_and_keeps_one_generation(
    cron_dir, tmp_path, monkeypatch
):
    monkeypatch.setenv(retention.MAX_BYTES_ENV, "400")
    e = entries.entry("d", "0 6 * * *", "job run x --once")
    entries.save({"d": e})
    for _ in range(20):
        assert runs.run(e, check.RUN, tmp_path) == 0
    log, outcomes = entries.log_path("d"), entries.outcomes_path("d")
    for f in (log, outcomes):
        assert retention.rotated(f).exists()
        assert not retention.rotated(retention.rotated(f)).exists()
        # the active file holds at most the limit plus one run's lines
        assert f.stat().st_size < 400 + 300
    record = runs.last_outcome("d")  # the newest is always in the active file
    assert record is not None and record["exit_code"] == 0


def test_files_under_the_limit_are_left_alone(cron_dir, tmp_path):
    e = entries.entry("d", "0 6 * * *", "job run x --once")
    entries.save({"d": e})
    for _ in range(3):
        runs.run(e, check.RUN, tmp_path)
    assert not retention.rotated(entries.log_path("d")).exists()
    assert len(entries.outcomes_path("d").read_text().splitlines()) == 3


@pytest.mark.parametrize("raw", ["0", "-5", "ten"])
def test_a_limit_that_is_not_a_positive_whole_number_is_refused_by_name(monkeypatch, raw):
    monkeypatch.setenv(retention.MAX_BYTES_ENV, raw)
    with pytest.raises(UqsError, match="UQS_CRON_LOG_MAX_BYTES is .* 1 or more"):
        retention.max_bytes()
