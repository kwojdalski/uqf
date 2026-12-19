"""Deploy lock findings of the deploy-flow hunt: a failed take cleans up after itself,
adopt's exit leaves a lock another run took, and a break moves the lock aside."""

from __future__ import annotations

import shlex
import subprocess
import time
from pathlib import Path

import pytest
from test_deploy_lock import LocalRemote, _held, _server

from uqs.deploy import adopt
from uqs.deploy.config import DeployError
from uqs.deploy.lock_scripts import BREAK, HEARTBEAT


class FullDisk(LocalRemote):
    """Every write of a byte fails once the lock is made (EFBIG, as a full disk)."""

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        return super().run("ulimit -f 0; trap '' XFSZ\n" + script, timeout, stage, as_login)


def test_a_take_whose_owner_write_fails_removes_the_lock_it_made(tmp_path):
    dest = tmp_path / "uqf"
    s = _server(dest)
    s.remote = s.locker.remote = FullDisk()
    with pytest.raises(DeployError, match="taking the deployment lock"):
        s.take_lock()
    assert not (dest / "deploy.lock").exists()
    _server(dest).take_lock()  # the next push is not refused


def test_adopts_exit_leaves_a_lock_another_run_took(tmp_path):
    dest = tmp_path / "uqf"
    lock = dest / "deploy.lock"
    p = subprocess.Popen(["sh", "-c", adopt.locked(str(dest), "adopt-owner", "sleep 1")])
    for _ in range(50):
        if (lock / "owner").exists():
            break
        time.sleep(0.05)
    subprocess.run(["rm", "-rf", str(lock)], check=True)
    lock.mkdir()
    (lock / "owner").write_text("push-owner\n")
    p.wait()
    assert (lock / "owner").read_text() == "push-owner\n"


def test_adopts_exit_removes_its_own_lock(tmp_path):
    dest = tmp_path / "uqf"
    subprocess.run(["sh", "-c", adopt.locked(str(dest), "adopt-owner", "true")], check=True)
    assert not (dest / "deploy.lock").exists()


def _break(lock: Path, judged: str, limit: int = 300) -> str:
    sh = BREAK.format(
        lock=shlex.quote(str(lock)), heartbeat=HEARTBEAT.format(lock='"$1"'),  # as Lock.take
        judged=shlex.quote(judged), limit=limit,
    )  # fmt: skip
    return subprocess.run(["bash", "-c", sh], capture_output=True, text=True, check=True).stdout


def _sum(lock: Path) -> str:
    out = subprocess.run(
        ["bash", "-c", f"cksum < {shlex.quote(str(lock))}/owner"], capture_output=True, text=True
    )
    return out.stdout.strip()


def test_a_break_judging_a_lock_since_replaced_leaves_it_whole_and_nothing_beside_it(tmp_path):
    old = tmp_path / "a" / "deploy.lock"
    _held(old.parent, age=5000)
    judged = _sum(old)
    (old / "owner").write_text("a live newcomer\n")  # taken again after the judgement
    (old / "heartbeat").write_text(f"{int(time.time())}\n")
    assert _break(old, judged).startswith("kept=it changed hands")
    assert (old / "owner").read_text() == "a live newcomer\n"
    assert [p.name for p in old.parent.iterdir()] == ["deploy.lock"]


def test_a_break_of_the_lock_it_judged_removes_it_and_leaves_nothing_beside_it(tmp_path):
    lock = tmp_path / "a" / "deploy.lock"
    _held(lock.parent, age=5000)
    assert _break(lock, _sum(lock)) == ""
    assert list(lock.parent.iterdir()) == []
