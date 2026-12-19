"""`uqs data replay` holds the HDB root exclusively for the run (#3106 item 2)."""

from __future__ import annotations

import contextlib
import dataclasses
import os
import subprocess
from pathlib import Path

import pytest

from uqs import paths as stack_paths
from uqs.paths import UqsError
from uqs.stack import alive, hdb_migrate, replay, replay_hold, runtime

HDB = Path("/data/hdb")


def _plan() -> replay.ReplayPlan:
    return replay.ReplayPlan(
        log_dir=Path("/data/tplogs"),
        hdb_dir=HDB,
        schema_file=Path("/data/schema.q"),
        base_port=6050,
        tables=(),
        plant=None,
    )


@pytest.fixture
def steps(monkeypatch):
    """Every lock action, torq.sh start and wait, in order."""
    seen: list[tuple] = []
    monkeypatch.setattr(replay_hold, "q_interpreter", lambda env=None: Path("q"))
    monkeypatch.setattr(replay_hold, "with_interpreter", lambda paths: {})

    def lock(paths, q, env, action, hdb=None, **kw):
        seen.append((action, hdb, kw.get("op")))
        return "lock"

    monkeypatch.setattr(hdb_migrate, "_write_lock", lock)
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(alive, "instances", lambda paths, base_port=None: {"tpreplay1": [4242]})
    monkeypatch.setattr(
        replay_hold, "wait_until_gone", lambda paths, name, port: seen.append(("wait", name, port))
    )
    monkeypatch.setattr(replay_hold, "confirm_finished", lambda paths, name, mark, hdb=None: None)

    def started(paths, args, **kw):
        seen.append(("start", args[1], None))
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setattr(runtime, "run_torq_sh", started)
    return seen


def test_the_root_is_held_from_before_the_start_until_the_replay_is_gone(steps):
    replay.start(stack_paths.default_paths(), _plan())
    assert steps == [
        ("acquire", HDB, "uqs data replay"),
        ("start", "tpreplay1", None),
        ("handover", HDB, None),
        ("wait", "tpreplay1", 6050),
        ("release", HDB, None),
    ]


def test_a_root_another_writer_holds_refuses_the_replay_before_it_starts(steps, monkeypatch):
    def held(paths, q, env, action, hdb=None, **kw):
        if action == "acquire":
            raise UqsError("HDB write lock already held; stop writers first: held by pid 7")
        steps.append((action,))

    monkeypatch.setattr(hdb_migrate, "_write_lock", held)
    with pytest.raises(
        UqsError, match=r"not replaying into /data/hdb: HDB write lock already held"
    ):
        replay.start(stack_paths.default_paths(), _plan())
    assert steps == []


def test_the_hold_is_given_up_when_the_start_throws(steps, monkeypatch):
    def boom(paths, args, **kw):
        raise UqsError("launcher refused")

    monkeypatch.setattr(runtime, "run_torq_sh", boom)
    with pytest.raises(UqsError, match="launcher refused"):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "release"]


def test_a_start_that_failed_is_not_waited_for(steps, monkeypatch):
    monkeypatch.setattr(
        runtime, "run_torq_sh", lambda paths, args, **kw: subprocess.CompletedProcess(args, 3)
    )
    done = replay.start(stack_paths.default_paths(), _plan())
    assert done.returncode == 3
    assert [s[0] for s in steps] == ["acquire", "release"]


def test_a_ctrl_c_does_not_give_up_the_hold_while_the_replay_still_writes(monkeypatch, log_text):
    """#3172: an interrupt while tpreplay1 still runs keeps waiting for it, so
    the root is not released under a writer; the interrupt is raised once the
    replay has gone, and only then is the hold given up."""
    seen: list[str] = []
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(replay_hold, "q_interpreter", lambda env=None: Path("q"))
    monkeypatch.setattr(replay_hold, "with_interpreter", lambda paths: {})

    def lock(paths, q, env, action, hdb=None, **kw):
        seen.append(action)

    monkeypatch.setattr(hdb_migrate, "_write_lock", lock)
    monkeypatch.setattr(
        runtime, "run_torq_sh", lambda paths, args, **kw: subprocess.CompletedProcess(args, 0)
    )
    running = iter([[4242], [4242], [4242], []])  # the first look is the hand-over's

    def instances(paths, base_port):
        pids = next(running)
        seen.append(f"running {bool(pids)}")
        return {"tpreplay1": pids}

    def ctrl_c(_seconds):
        raise KeyboardInterrupt

    monkeypatch.setattr(alive, "instances", instances)
    monkeypatch.setattr(replay_hold.time, "sleep", ctrl_c)
    monkeypatch.setattr(replay_hold, "confirm_finished", lambda paths, name, mark, hdb=None: None)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert seen == [
        "acquire", "running True", "handover",
        "running True", "running True", "running False", "release",
    ]  # fmt: skip
    assert "tpreplay1 is still writing the HDB" in log_text()


def test_a_replay_already_running_refuses_rather_than_reporting_success(steps, monkeypatch):
    """STACKB-15: torq.sh's start of a running tpreplay1 echoes "already running"
    and exits 0, so the day asked for was reported replayed and never was."""
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: {"tpreplay1"})
    with pytest.raises(UqsError, match="tpreplay1 is already running under base port 6050"):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "release"]


def test_a_ctrl_c_while_processes_are_listed_keeps_the_hold(monkeypatch, log_text):
    """STACKB-4: an interrupt that lands in the `ps` listing, not the sleep,
    escaped and released the root under a tpreplay1 still writing."""
    calls = iter([KeyboardInterrupt, [4242], []])

    def instances(paths, base_port):
        found = next(calls)
        if found is KeyboardInterrupt:
            raise KeyboardInterrupt
        return {"tpreplay1": found}

    monkeypatch.setattr(alive, "instances", instances)
    monkeypatch.setattr(replay_hold, "POLL_S", 0)
    with pytest.raises(KeyboardInterrupt):
        replay_hold.wait_until_gone(stack_paths.default_paths(), "tpreplay1", 6050)
    assert next(calls, "done") == "done"
    assert "tpreplay1 is still writing the HDB" in log_text()


def test_a_ctrl_c_during_the_launch_waits_for_the_replay_before_releasing(steps, monkeypatch):
    """STACKB-4: torq.sh may have launched tpreplay1 by the time the interrupt
    lands, so the hold is kept until it has gone, then the interrupt raised."""

    def interrupted(paths, args, **kw):
        steps.append(("start", args[1], None))
        raise KeyboardInterrupt

    monkeypatch.setattr(runtime, "run_torq_sh", interrupted)
    with pytest.raises(KeyboardInterrupt):
        replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "start", "handover", "wait", "release"]


def _replay_logs(tmp_path):
    """A data directory whose tpreplay1 out_ log alias the test repoints, as TorQ does."""
    paths = dataclasses.replace(stack_paths.default_paths(), torqdata=tmp_path / "data")
    paths.log_dir.mkdir(parents=True)
    return paths, paths.torq_log("tpreplay1", "out")


def _log_run(alias: Path, name: str, text: str) -> None:
    dated = alias.with_name(name)
    dated.write_text(text)
    alias.unlink(missing_ok=True)
    alias.symlink_to(dated.name)


def test_a_replay_that_died_while_loading_is_refused_not_reported_done(monkeypatch, tmp_path):
    """STACKB3-9 (#3346): success was torq.sh's fork status, so a tpreplay1 that
    died at startup reported `ok: true`. Its log must say the replay completed."""
    paths, alias = _replay_logs(tmp_path)
    _log_run(alias, "out_tpreplay1_1.log", "INFO replay complete\n")  # an earlier run's
    monkeypatch.setattr(replay_hold, "held", lambda paths, hdb: contextlib.nullcontext())
    monkeypatch.setattr(alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(alive, "instances", lambda paths, base_port=None: {})

    def died(paths, args, **kw):
        _log_run(alias, "out_tpreplay1_2.log", "INFO loading schema file\nERROR schema: type\n")
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setattr(runtime, "run_torq_sh", died)
    with pytest.raises(
        UqsError,
        match=r"tpreplay1 exited without finishing.*ERROR schema: type.*`uqs data check --apply "
        r"--hdb /data/hdb`, and run the replay again",
    ):
        replay.start(paths, _plan())

    def finished(paths, args, **kw):
        _log_run(alias, "out_tpreplay1_3.log", "INFO replaying\nINFO replay complete\n")
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setattr(runtime, "run_torq_sh", finished)
    assert replay.start(paths, _plan()).returncode == 0


def test_the_stacks_hdb_readers_are_reloaded_under_the_hold_after_the_replay(steps, monkeypatch):
    """#3508: tpreplay1 rewrites partitions under a running hdb1, which kept its old
    map (`count i` 159, `select` 203 for one day). They are reloaded before the
    hold is released, once the replay has gone."""
    monkeypatch.setattr(replay, "running_hdb_dir", lambda base_port: HDB)
    monkeypatch.setattr(
        replay.hdb_alter,
        "reload_own_readers",
        lambda paths, base_port: (
            steps.append(("reload", base_port, None))
            or [replay.hdb_alter.reader_row("hdb1", "reloaded", "reloaded")]
        ),
    )
    replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "start", "handover", "wait", "reload", "release"]
    assert ("reload", 6050, None) in steps


def test_a_reader_serving_another_directory_is_left_alone(steps, monkeypatch):
    monkeypatch.setattr(replay, "running_hdb_dir", lambda base_port: Path("/elsewhere/hdb"))
    monkeypatch.setattr(replay.hdb_alter, "reload_own_readers", _no_reload)
    replay.start(stack_paths.default_paths(), _plan())
    assert [s[0] for s in steps] == ["acquire", "start", "handover", "wait", "release"]


def _no_reload(*a, **k):
    raise AssertionError("a reader of another database was reloaded")


def test_a_reader_that_would_not_reload_is_reported(steps, monkeypatch, log_text):
    monkeypatch.setattr(replay, "running_hdb_dir", lambda base_port: HDB)
    monkeypatch.setattr(
        replay.hdb_alter,
        "reload_own_readers",
        lambda paths, base_port: [replay.hdb_alter.reader_row("hdb1", "failed", "'os")],
    )
    assert replay.start(stack_paths.default_paths(), _plan()).returncode == 0
    assert "hdb1 was not reloaded ('os)" in log_text()
    assert "`uqs restart hdb1`" in log_text()


def test_the_hold_is_handed_to_the_replay_that_writes_and_released_as_its(steps, monkeypatch):
    """#3106: tpreplay1 outlives a killed uqs, so the hold is recorded as its pid once it runs -
    a hold left in the dead uqs's name would be broken under a replay still writing."""
    calls: list[tuple] = []

    def lock(paths, q, env, action, hdb=None, **kw):
        calls.append((action, kw.get("holder"), kw.get("new_holder")))
        return "lock"

    monkeypatch.setattr(hdb_migrate, "_write_lock", lock)
    replay.start(stack_paths.default_paths(), _plan())
    me = os.getpid()
    assert calls == [
        ("acquire", None, None),
        ("handover", me, 4242),
        ("release", 4242, None),
    ]


def test_a_replay_that_has_already_gone_has_nothing_to_hand_the_hold_to(steps, monkeypatch):
    calls: list[tuple] = []
    monkeypatch.setattr(alive, "instances", lambda paths, base_port=None: {})
    monkeypatch.setattr(
        hdb_migrate, "_write_lock", lambda p, q, e, action, hdb=None, **kw: calls.append(action)
    )
    replay.start(stack_paths.default_paths(), _plan())
    assert calls == ["acquire", "release"]
