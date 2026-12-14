"""`uqs job backfill --no-lock [--reason TEXT]`: one run without its locks (stack/no_lock.py).

The q half is tests/q/test_no_lock.q. Here: what the command line carries to the q process, what the
plan and the audit say, and that the attachment's file lock is the one thing skipped in Python.
Attached runs use test_attach_backfill_eod_override's world, whose launch starts no q.
"""

from __future__ import annotations

import json
from datetime import UTC, datetime

import pytest
from attach_backfill_support import WORKER, facts_of, plan_with
from plain_cli import PlainRunner
from test_attach_backfill_eod_override import (  # noqa: F401 - fixtures
    _cli,
    launcher,
    world,
)
from typer.testing import CliRunner

from uqs import cli
from uqs.attach import backfill_audit, backfill_owner, config
from uqs.attach import backfill_plan as planning
from uqs.stack import backfill, no_lock, rehearsal_outcome

FROM = datetime(2026, 9, 13, tzinfo=UTC)
TO = datetime(2026, 9, 15, tzinfo=UTC)
WHY = "re-run beside the end of day"
ARGV = ["job", "backfill", "demo_deals_backfill", "--source-version", "v2",
        "--from", "2026-09-13", "--to", "2026-09-15"]  # fmt: skip


def test_requested_is_none_unless_asked_and_a_blank_reason_is_none():
    assert no_lock.requested(False, WHY) is None
    assert no_lock.requested(True, None) == no_lock.NoLock(None)
    assert no_lock.requested(True, "  ") == no_lock.NoLock(None)
    assert no_lock.requested(True, f" {WHY} ") == no_lock.NoLock(WHY)


def test_the_flags_carry_the_reason_as_hex_a_shell_cannot_split():
    assert no_lock.flags(None) == []
    assert no_lock.flags(no_lock.NoLock(None)) == ["-no_lock"]
    flags = no_lock.flags(no_lock.NoLock("it's $HOME; rm -rf *"))
    assert flags[0] == "-no_lock" and flags[1] == "-lock_reason"
    assert bytes.fromhex(flags[2]).decode() == "it's $HOME; rm -rf *"
    assert flags[2].isalnum()


def test_the_text_names_the_reason_only_when_there_is_one():
    assert no_lock.NoLock(WHY).text == f"locks lifted for this run: {WHY}"
    assert no_lock.NoLock(None).text == "locks lifted for this run"


def test_backfill_flags_add_them_and_a_locked_run_has_none():
    base = (FROM, TO)
    locked = backfill.backfill_flags("demo_deals_backfill", "v2", *base)
    lifted = backfill.backfill_flags(
        "demo_deals_backfill", "v2", *base, no_lock=no_lock.NoLock(WHY)
    )
    assert "-no_lock" not in locked and "-lock_reason" not in locked
    assert lifted[: len(locked)] == locked
    assert lifted[len(locked) :] == no_lock.flags(no_lock.NoLock(WHY))


def test_reason_belongs_to_the_overrides_when_any_is_given():
    request = no_lock.NoLock(WHY)
    assert no_lock.reason_for_overrides(request, None, WHY) is None
    assert no_lock.reason_for_overrides(request, ["eod-fence"], WHY) == WHY
    assert no_lock.reason_for_overrides(None, None, WHY) == WHY


# ------------------------------------------------------------------ a run in a stack


@pytest.fixture
def started(monkeypatch, tmp_path):
    seen = {}

    def fake(paths, worker, version, range_from, range_to, **kw):
        seen.update(kw)
        return type("Completed", (), {"returncode": 0})()

    monkeypatch.setattr(backfill, "start", fake)
    monkeypatch.setattr("uqs.cli.job.backfill._paths", lambda: type("P", (), {
        "torqdata": tmp_path / "torqdata", "runtime": "demo"})())  # fmt: skip
    monkeypatch.setattr("uqs.stack.once.refuse_if_running", lambda *a, **k: None)
    seen["torqdata"] = tmp_path / "torqdata"
    return seen


def test_no_lock_alone_is_accepted_and_reaches_the_start(started):
    result = CliRunner().invoke(cli.app, [*ARGV, "--no-lock"])
    assert result.exit_code == 0, result.output
    assert started["no_lock"] == no_lock.NoLock(None)


def test_no_lock_with_a_reason_reaches_the_start_and_is_recorded(started):
    result = CliRunner().invoke(cli.app, [*ARGV, "--no-lock", "--reason", WHY])
    assert result.exit_code == 0, result.output
    assert started["no_lock"] == no_lock.NoLock(WHY)
    [line] = (started["torqdata"] / "start_overrides.jsonl").read_text().splitlines()
    entry = json.loads(line)
    assert entry["override"] == "--no-lock" and entry["reason"] == WHY
    assert entry["processes"] and entry["risk"]


def test_a_recorded_unlocked_run_without_a_reason_has_a_null_reason(started):
    CliRunner().invoke(cli.app, [*ARGV, "--no-lock"])
    [line] = (started["torqdata"] / "start_overrides.jsonl").read_text().splitlines()
    assert json.loads(line)["reason"] is None


def test_a_locked_run_passes_nothing_and_records_nothing(started):
    result = CliRunner().invoke(cli.app, ARGV)
    assert result.exit_code == 0, result.output
    assert "no_lock" not in started
    assert not (started["torqdata"] / "start_overrides.jsonl").exists()


def test_a_plan_in_a_stack_records_nothing(started, monkeypatch):
    monkeypatch.setattr(rehearsal_outcome, "marks", lambda *a, **k: {})
    monkeypatch.setattr(rehearsal_outcome, "require_ok", lambda *a, **k: None)
    result = CliRunner().invoke(cli.app, [*ARGV, "--mode", "plan", "--no-lock", "--reason", WHY])
    assert result.exit_code == 0, result.output
    assert not (started["torqdata"] / "start_overrides.jsonl").exists()


def test_the_help_states_the_risk_and_carries_no_issue_number():
    run = PlainRunner().invoke(cli.app, ["job", "backfill", "--help"], env={"COLUMNS": "300"})
    flat = " ".join(run.output.split())
    assert "--no-lock" in flat and "corrupt a partition" in flat
    assert "#3123" not in flat


# ------------------------------------------------------------------ an attached run


def test_the_plan_says_the_locks_are_lifted(world, monkeypatch):  # noqa: F811
    monkeypatch.setattr(planning, "evaluate", lambda *a, **k: facts_of())
    result = _cli(monkeypatch, "--mode", "plan", "--no-lock", "--reason", WHY)
    assert result.exit_code == 0, result.output
    assert f"  LOCKS         lifted for this run: {WHY}" in result.output
    bare = _cli(monkeypatch, "--mode", "plan", "--no-lock")
    assert "lifted for this run (no reason given)" in bare.output
    assert "LOCKS" not in _cli(monkeypatch, "--mode", "plan").output
    js = json.loads(_cli(monkeypatch, "--mode", "plan", "--json", "--no-lock").stdout)
    assert js["locks"] == {"lifted": True, "reason": None}
    assert "locks" not in json.loads(_cli(monkeypatch, "--mode", "plan", "--json").stdout)


def test_the_runner_is_told_and_the_audit_carries_the_run(world, launcher):  # noqa: F811
    launch, started = launcher
    run, plan = launch(no_lock=no_lock.NoLock(WHY))
    [argv] = started
    assert argv[argv.index("-lock_reason") + 1] == WHY.encode().hex() and "-no_lock" in argv
    entries = backfill_audit.read(run.audit)
    [entry] = [e for e in entries if e["override"] == "no-lock"]
    assert (entry["event"], entry["reason"], entry["mode"]) == ("override", WHY, "run")
    assert entry["run"] == run.run_id and entry["accepted"] == [] and entry["effect"]
    assert "--no-lock" in entry["command"]
    assert any(
        "OVERRIDE no-lock" in line and WHY in line for line in backfill_audit.lines_of(entries)
    )
    backfill_owner.release("pb-uat", WORKER)


def test_without_a_reason_the_audit_says_it_was_unlocked_with_no_reason(world, launcher):  # noqa: F811
    launch, started = launcher
    run, _ = launch(no_lock=no_lock.NoLock(None))
    assert "-lock_reason" not in started[0] and "-no_lock" in started[0]
    [entry] = backfill_audit.read(run.audit)
    assert entry["override"] == "no-lock" and entry["reason"] is None
    assert "(none given)" in backfill_audit.lines_of([entry])[0]
    backfill_owner.release("pb-uat", WORKER)


def test_the_attachment_file_lock_is_skipped_only_when_lifted(world, launcher, monkeypatch):  # noqa: F811
    launch, _ = launcher
    taken = []
    real = config.locked

    def spy(*a, **k):
        taken.append(a)
        return real(*a, **k)

    monkeypatch.setattr(config, "locked", spy)
    launch(no_lock=no_lock.NoLock(None))
    assert taken == [], "lifted: the lock is not taken"
    backfill_owner.release("pb-uat", WORKER)
    launch()
    assert len(taken) == 1, "default: unchanged"
    backfill_owner.release("pb-uat", WORKER)


def test_a_locked_attached_run_has_no_flags_and_no_audit_file(world, launcher):  # noqa: F811
    launch, started = launcher
    run, _ = launch()
    assert "-no_lock" not in started[0]
    assert run.audit is None
    backfill_owner.release("pb-uat", WORKER)


def test_a_waived_run_and_a_lifted_one_share_one_record_with_the_one_reason(world, launcher):  # noqa: F811
    launch, _ = launcher
    run, _ = launch(waived={"eod-fence": "approved"}, no_lock=no_lock.NoLock(WHY))
    assert sorted(e["override"] for e in backfill_audit.read(run.audit)) == ["eod-fence", "no-lock"]
    backfill_owner.release("pb-uat", WORKER)


def test_no_lock_is_refused_with_writer(world, monkeypatch):  # noqa: F811
    result = _cli(monkeypatch, "--writer", "stackhost:7000", "--no-lock")
    assert result.exit_code != 0
    assert any("--no-lock is not supported with --writer" in m for m in world.errors), world.errors


def test_an_ssh_writer_is_refused_without_wait(world, monkeypatch):  # noqa: F811
    result = _cli(monkeypatch, "--writer", "ssh://me@stackhost:7000")
    assert result.exit_code != 0
    assert any("--writer ssh://... needs --wait" in m for m in world.errors), world.errors


def test_no_lock_is_refused_with_an_ssh_writer(world, monkeypatch):  # noqa: F811
    result = _cli(monkeypatch, "--writer", "ssh://me@stackhost:7000", "--wait", "--no-lock")
    assert result.exit_code != 0
    assert any("--no-lock is not supported with --writer" in m for m in world.errors), world.errors


@pytest.mark.parametrize(
    ("bad", "said"),
    [
        ("ssh://stackhost", "needs a port"),
        ("ssh://me@stackhost:7000/x", "takes no path"),
        ("tcp://stackhost:7000", "scheme tcp:// is not supported"),
    ],
)
def test_a_malformed_ssh_writer_is_refused_by_name(world, monkeypatch, bad, said):  # noqa: F811
    result = _cli(monkeypatch, "--writer", bad, "--wait")
    assert result.exit_code != 0
    assert any(said in m for m in world.errors), world.errors


def test_a_reason_with_nothing_to_explain_is_still_refused(world, monkeypatch):  # noqa: F811
    result = _cli(monkeypatch, "--reason", WHY)
    assert result.exit_code != 0
    assert any("--reason says why an --override" in m for m in world.errors), world.errors


def test_plan_attached_leaves_a_locked_plan_untouched(world, monkeypatch):  # noqa: F811
    assert "locks" not in plan_with(world, facts_of())
