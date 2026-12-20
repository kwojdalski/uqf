"""`uqs job backfill --mode plan` reports how the worker's process ended, not only that it
started (C27): the documented `uqs cron add ... job backfill ... --last 3d` saved an entry the
worker refused every night, because the plan check read torq.sh's status."""

from __future__ import annotations

import subprocess

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.paths import UqsError, paths_for_root
from uqs.stack import backfill, rehearsal_outcome

WORKER = "demo_deals_backfill"
PROC = "deals_backfill1"
REASON = "init: demo_deals_backfill builds 1D bars - --from and --to must be multiples of it"


def _line(message: str, level: str = "INFO") -> str:
    return f"2026.12.12D06:10:00.000000000|h|backfill|{PROC}|{level}|lifecycle|{message}"


FAILED = [
    _line("backfill process starting worker=`demo_deals_backfill"),
    _line(f'backfill process failed error="{REASON}"', "ERROR"),
    _line("backtrace trace=...", "ERROR"),
    _line("exiting state=`failed code=1i", "ERROR"),
]
PLANNED = [_line("planned - nothing written"), _line("exiting state=`planned code=0i")]


def test_the_exit_line_and_the_workers_reason_are_read():
    assert rehearsal_outcome.read(FAILED) == (1, REASON)
    assert rehearsal_outcome.read(PLANNED) == (0, "")
    assert rehearsal_outcome.read(PLANNED[:1]) is None  # still going
    assert rehearsal_outcome.read([]) is None


def test_a_tree_that_would_not_load_is_a_failure():
    line = "2026.12.12D06:10:00.0 | torq_backfill: could not load the uqf tree: boom - exiting 1"
    assert rehearsal_outcome.read([line]) == (1, "boom - exiting 1")


@pytest.fixture
def logs(tmp_path):
    paths = paths_for_root(tmp_path)
    out = paths.torq_log(PROC, "out")
    out.parent.mkdir(parents=True, exist_ok=True)
    return paths, out


def _wait(paths, before, **kw):
    return rehearsal_outcome.wait(
        paths, PROC, before, sleep=lambda _s: None, is_up=lambda: False, **kw
    )


def test_only_what_the_launch_wrote_is_read(logs):
    """A previous run's failed log is not this plan's outcome."""
    paths, out = logs
    out.write_text("\n".join(FAILED) + "\n")
    before = rehearsal_outcome.marks(paths, PROC)
    with out.open("a") as handle:
        handle.write("\n".join(PLANNED) + "\n")
    assert _wait(paths, before, timeout=0) == (0, "")
    assert _wait(paths, rehearsal_outcome.marks(paths, PROC), timeout=0) is None


def test_a_log_that_is_a_new_file_is_read_whole(logs):
    paths, out = logs
    out.write_text("x" * 5000)
    before = rehearsal_outcome.marks(paths, PROC)
    out.unlink()
    out.write_text("\n".join(FAILED) + "\n")
    assert _wait(paths, before, timeout=0) == (1, REASON)


def test_a_log_rewritten_in_place_shorter_is_read_whole(logs):
    """The same inode, as a filesystem that hands a deleted file's inode back gives it."""
    paths, out = logs
    out.write_text("x" * 5000)
    before = rehearsal_outcome.marks(paths, PROC)
    with out.open("w") as handle:  # truncated in place: the inode stays
        handle.write("\n".join(FAILED) + "\n")
    assert _wait(paths, before, timeout=0) == (1, REASON)


def test_a_refused_plan_is_a_refusal_with_the_workers_reason(logs):
    paths, out = logs
    out.write_text("\n".join(FAILED) + "\n")
    with pytest.raises(UqsError, match=r"--mode plan was refused by the worker \(exit 1\): init:"):
        rehearsal_outcome.require_ok(paths, PROC, "plan", {}, base_port=None)
    out.write_text("\n".join(PLANNED) + "\n")
    rehearsal_outcome.require_ok(paths, PROC, "plan", {}, base_port=None)


def test_a_plan_that_never_reports_its_end_is_refused_by_name(logs, monkeypatch):
    paths, out = logs
    out.write_text("\n".join(PLANNED[:1]) + "\n")  # started, never said how it ended
    monkeypatch.setattr(rehearsal_outcome, "wait", lambda *a, **k: None)
    with pytest.raises(UqsError, match=r"--mode plan started, but the worker did not report"):
        rehearsal_outcome.require_ok(paths, PROC, "plan", {}, base_port=None)


def test_the_command_exits_non_zero_when_the_worker_refused_the_plan(monkeypatch, log_text):
    monkeypatch.setattr(
        backfill, "start", lambda *a, **k: subprocess.CompletedProcess([], 0, "", "")
    )

    def refused(*_a, **_k):
        raise UqsError(f"--mode plan was refused by the worker (exit 1): {REASON}")

    monkeypatch.setattr(rehearsal_outcome, "require_ok", refused)
    argv = ["job", "backfill", WORKER, "--source-version", "v1", "--last", "3d", "--mode", "plan"]
    result = CliRunner().invoke(cli.app, argv)
    assert result.exit_code == 1, result.output
    assert "must be multiples of it" in log_text() + result.output


def test_a_wait_names_a_refusal_logged_before_any_status(logs, monkeypatch):
    """A refusal raised before the worker began (a flag, a setting) writes no status file:
    `--wait` said "abandoned ... exited without recording an outcome" after 30s, never why."""
    from datetime import UTC, datetime

    from uqs.stack import backfill_wait

    paths, out = logs
    monkeypatch.setenv("UQF_STATUS_DIR", str(out.parent / "status"))
    out.write_text("\n".join(PLANNED) + "\n")  # an earlier run's log is not this one's
    before = rehearsal_outcome.marks(paths, PROC)
    with out.open("a") as handle:
        handle.write("\n".join(FAILED) + "\n")
    at = datetime(2026, 12, 12, tzinfo=UTC)
    got = backfill_wait.wait_for_outcome(
        paths, PROC, "v1", at, at, at, sleep=lambda _s: None, now=lambda: at,
        is_up=lambda: True, log_marks=before,
    )  # fmt: skip
    assert got == ("failed", 1, REASON)
