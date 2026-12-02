"""`uqs data replay` holds the HDB root exclusively for the run (#3106 item 2)."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

from uqs import paths as stack_paths
from uqs.paths import UqsError
from uqs.stack import hdb_migrate, replay, replay_hold, runtime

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
    monkeypatch.setattr(
        replay_hold, "wait_until_gone", lambda paths, name, port: seen.append(("wait", name, port))
    )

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
