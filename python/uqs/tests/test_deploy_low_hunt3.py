"""Regression tests for the low-severity deploy findings of the third bug hunt (#3403).

Each test is named for its finding and failed before the fix. No test reaches a
server or starts a process: the transport is a fake, or local bash over a
temporary directory.
"""

from __future__ import annotations

import http.client
import json
import os
import subprocess
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest
from test_build_release import _tools, _tree
from test_deploy import SERVER, _done, _run

from uqs.deploy import (
    build_checks,
    control,
    fetch,
    inspection,
    launch,
    lock,
    payload,
    portal_http,
    rollback_report,
    target_changes,
    targets,
)
from uqs.deploy.artifact import ReleaseError
from uqs.deploy.config import Config, DeployError, make_config
from uqs.deploy.lock_scripts import RELEASE
from uqs.deploy.remote import StepTimedOut, q, script
from uqs.deploy.stages import Deployment
from uqs.paths import UqsError


def _cfg(dest: str = "/srv/uqf", ssh: str = "h", **kw: Any) -> Config:
    return make_config(artifact="", ssh=ssh, dest=dest, profile="essential", **kw)


def done(rc: int = 0, out: str = "", err: str = "") -> subprocess.CompletedProcess:
    return subprocess.CompletedProcess([], rc, out, err)


class Answers:
    """A transport answering every script with one result, recording each."""

    connect_timeout = 0

    def __init__(self, result: subprocess.CompletedProcess | BaseException) -> None:
        self.result, self.scripts = result, []

    def run(self, script, timeout, stage, as_login=False):
        self.scripts.append((stage, script))
        if isinstance(self.result, BaseException):
            raise self.result
        return self.result

    def put(self, local, remote_path, timeout, stage) -> None:
        raise AssertionError("nothing is copied")


# ------------------------------------------------ DEPLOY4-7: the release's own check failing


@pytest.mark.parametrize(
    "err", ["DEPLOY_VERIFY_FAILED: no port for tap1", "uqs: no profile 'essentail'"]
)
def test_deploy4_7_a_failed_port_check_is_not_called_busy_ports(err):
    dep = Deployment(_cfg(), Answers(done(1, "", err)))
    with pytest.raises(DeployError, match=r"port check failed \(exit 1\)") as caught:
        dep.ports_free("/srv/uqf/releases/x")
    assert "already in use" not in str(caught.value)


def test_deploy4_7_busy_ports_are_still_named():
    out = json.dumps({"busy": {"rdb1": 15001}}) + "\nDEPLOY_VERIFY_FAILED\n"
    dep = Deployment(_cfg(), Answers(done(1, out)))
    with pytest.raises(DeployError, match=r"already in use: rdb1 \(15001\)"):
        dep.ports_free("/srv/uqf/releases/x")


def test_deploy4_7_a_live_check_usage_error_is_not_a_failed_source():
    cfg = _cfg(live_check="src1")
    dep = Deployment(cfg, Answers(done(2, "", "No such option: --timeout")))
    with pytest.raises(DeployError, match=r"live check failed \(exit 2\)") as caught:
        dep.live_check("/srv/uqf/releases/x")
    assert "a source failed" not in str(caught.value)


# --------------------------------------------- DEPLOY4-8 and DEPLOY3-13: a step in doubt


def test_deploy4_8_a_timed_out_hdb_fill_is_not_a_destructive_doubt():
    remote = Answers(StepTimedOut("hdb", "the remote step did not finish"))
    dep = Deployment(_cfg(), remote)
    dep.locker.owner = "me"  # holding the lock, so the fill is fenced
    guard = dep.locker.guard()
    with pytest.raises(StepTimedOut):
        dep.remote.run(script(*guard, "uqs data check --apply"), 900, "hdb")
    assert dep.locker.in_doubt is not None
    assert dep.locker.in_doubt.destructive is False
    with pytest.raises(StepTimedOut):
        dep.remote.run(script(*guard, "uqs stop"), 900, "restart")
    assert dep.locker.in_doubt.destructive is True


def test_deploy3_13_ends_by_counts_the_connection_time():
    remote = Answers(StepTimedOut("smoke", "timed out"))
    remote.connect_timeout = 60
    dep = Deployment(_cfg(), remote)
    before = time.time()
    with pytest.raises(StepTimedOut):
        dep.remote.run(script("true"), 900, "smoke")
    assert dep.locker.in_doubt is not None
    assert dep.locker.in_doubt.ends_by >= before + 60 + 900


# ------------------------------------------------ DEPLOY4-10: an empty --launcher-env value


@pytest.mark.parametrize("item", ["SITE_PROXY=", "TORQDATAHOME="])
def test_deploy4_10_an_empty_launcher_variable_is_refused(item):
    with pytest.raises(DeployError, match="has no value"):
        _cfg(launcher_env=[item])


# ---------------------------------------------- DEPLOY4-11: dirty only by shipped files


def _repo(tmp_path: Path) -> Callable[..., None]:
    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    return git


def test_deploy4_11_a_changed_file_the_release_never_ships_is_not_dirty(tmp_path):
    git = _repo(tmp_path)
    users = tmp_path / "scripts/torqconfig/permissions/gateway_users.csv"
    users.parent.mkdir(parents=True)
    users.write_text("user,pass\n")
    (tmp_path / "src").mkdir()
    (tmp_path / "src/init.q").write_text("a:1\n")
    git("add", ".")
    git("commit", "-qm", "c")
    users.write_text("user,changed\n")
    assert payload.revision(tmp_path)[1] is False
    (tmp_path / "src/init.q").write_text("a:2\n")
    assert payload.revision(tmp_path)[1] is True


# --------------------------------------------- DEPLOY4-12: a failed release in the way


def test_deploy4_12_an_existing_release_names_prune(tmp_path):
    facts = _done(SERVER + "data=present\nrelease_exists=yes\n")
    with pytest.raises(DeployError, match="uqs deploy prune --keep 0"):
        _run(tmp_path, {"uv python find": facts})


# ------------------------------------------- DEPLOY4-14 and DEPLOY3-8: HTTP answers


@pytest.mark.parametrize(
    "body",
    [
        b"<html>captive portal</html>",
        b"[]",
        json.dumps({"assets": [{"name": "uqf-1T-0123456789ab.tar.gz"}]}).encode(),
    ],
)
def test_deploy4_14_an_answer_that_is_not_a_release_is_refused(tmp_path, body):
    with pytest.raises(DeployError, match="not a release"):
        fetch.resolve("v1.4.0", repo="o/r", opener=lambda url: body, cache=tmp_path)


class _DropsMidBody:
    status = 200

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def read(self):
        raise http.client.IncompleteRead(b"abc", 100)


def test_deploy3_8_a_connection_dropped_mid_body_is_lost(monkeypatch):
    monkeypatch.setattr(portal_http._OPENER, "open", lambda *a, **k: _DropsMidBody())
    with pytest.raises(portal_http.Lost, match="IncompleteRead"):
        portal_http.urllib_send("PUT", "http://api/x", {}, b"x", 5.0)


def test_deploy3_8_a_download_dropped_mid_body_is_a_deploy_error(monkeypatch):
    monkeypatch.setattr(fetch._OPENER, "open", lambda *a, **k: _DropsMidBody())
    with pytest.raises(DeployError, match="could not download"):
        fetch.http_get("https://example.invalid/uqf.tar.gz")


# ------------------------------------------------ DEPLOY4-15: a NAME=VALUE site file


def test_deploy4_15_source_mode_exports_the_env_file(tmp_path):
    site = tmp_path / "site.env"
    site.write_text("SITE_QHOME_X=/opt/kx\n")
    text = launch.preflight("/srv/uqf", launch.SOURCE, "/usr/bin/python3", str(site))
    load = text[text.index("cd ") :].split(" && export PYTHONPATH")[0]
    load = load.replace("cd '/srv/uqf/current'", "cd /").replace("cd /srv/uqf/current", "cd /")
    r = subprocess.run(
        [
            "bash",
            "-c",
            f"{load} && python3 -c 'import os; print(os.environ.get(\"SITE_QHOME_X\"))'",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert r.stdout.strip() == "/opt/kx", r.stderr


# ---------------------------------------------------- DEPLOY4-16: a tracked symlink


def test_deploy4_16_a_tracked_symlink_is_refused_at_build(tmp_path):
    root = tmp_path / "tree"
    files = _tree(root)
    os.symlink("init.q", root / "src/link.q")
    runner, _ = _tools([*files, "src/link.q"])
    with pytest.raises(ReleaseError, match=r"tracked symlink\(s\) src/link.q"):
        build_checks.checked(root, "uqf", runner=runner)


# ------------------------------------------------ DEPLOY3-9: a non-UTF-8 targets file


def test_deploy3_9_a_change_to_a_non_utf8_file_is_refused_not_a_traceback(tmp_path, monkeypatch):
    path = tmp_path / "deploy_targets.toml"
    monkeypatch.setenv("UQS_DEPLOY_TARGETS", str(path))
    monkeypatch.setenv("UQS_DEPLOY_HISTORY", str(tmp_path / "h.json"))
    monkeypatch.setenv("UQS_TUNNEL_CHECKS", str(tmp_path / "t.json"))
    text = '# caf\xe9\n[targets.prod]\nssh = "prod"\ndest = "/srv/uqf"\nprofile = "essential"\n'
    path.write_bytes(text.encode("latin-1"))
    with pytest.raises(DeployError, match="not UTF-8"):
        targets.read(tmp_path)
    with pytest.raises(DeployError, match="not UTF-8"):
        target_changes.set_keys(tmp_path, "prod", {"keep": 3}, "uqs target set prod keep=3")


# ----------------------------------------------- DEPLOY3-10: a trailing slash in --dest


@pytest.mark.parametrize("given", ["/srv/uqf/", "/srv//uqf", "/srv/./uqf"])
def test_deploy3_10_one_dest_in_its_one_spelling(given):
    assert _cfg(given).dest == "/srv/uqf"


@pytest.mark.parametrize("given", ["/srv/../etc", "srv/uqf", "/srv/u q"])
def test_deploy3_10_a_dest_that_is_not_a_plain_absolute_path_is_still_refused(given):
    with pytest.raises(DeployError, match="must be an absolute path"):
        _cfg(given)


# --------------------------------------- DEPLOY3-11 and DEPLOY3-12: control's exit codes


REMOTE = control.Remote("prod", "deploy@prod", "/srv/uqf")


@pytest.mark.parametrize("code", [255, 64])
def test_deploy3_11_the_shells_own_exit_status_is_passed_through(code):
    def runner(argv, **_):
        return subprocess.CompletedProcess(argv, code)

    shell = control.shell_command(REMOTE)
    assert control.run(REMOTE, [], tty=True, runner=runner, command=shell) == code
    with pytest.raises(UqsError):
        control.run(REMOTE, ["status"], tty=False, runner=runner)


def test_deploy3_12_a_login_banner_is_not_the_release():
    def banner(argv, **_):
        out = "[prod] production - be careful\n20261201T120000Z-0123456789ab\n"
        return subprocess.CompletedProcess(argv, 0, out, "")

    assert control.current_release(REMOTE, banner) == "20261201T120000Z-0123456789ab"


# -------------------------------------- DEPLOY3-14: a rollback keeps its report's time


class LocalBash:
    def run(self, script, timeout, stage, as_login=False):
        return subprocess.run(["bash", "-s"], input=script, capture_output=True, text=True)

    def put(self, local, remote_path, timeout, stage) -> None:
        raise AssertionError("nothing is copied")


def test_deploy3_14_recording_a_rollback_keeps_the_reports_push_time(tmp_path):
    rid = "20261001T000000Z-aaaaaaaaaaaa"
    report = tmp_path / "releases" / rid / "deploy-report.json"
    report.parent.mkdir(parents=True)
    report.write_text("{}")
    os.utime(report, (1_000_000, 1_000_000))
    dep = Deployment(_cfg(str(tmp_path)), LocalBash())
    body = rollback_report.begun({"status": "deployed"}, "20261002T000000Z-bbbbbbbbbbbb")
    assert rollback_report.write(dep, rid, body)
    assert json.loads(report.read_text())["rolled_back_from"].endswith("bbbb")
    assert int(report.stat().st_mtime) == 1_000_000


# ----------------------------------------- DEPLOY3-15 and DEPLOY3-16: the lock's edges


def test_deploy3_15_an_interrupted_take_releases_what_it_may_have_made():
    class CtrlC(Answers):
        def run(self, script, timeout, stage, as_login=False):
            self.scripts.append((stage, script))
            if "mkdir " in script and "/owner" in script:
                raise KeyboardInterrupt
            return done()

    remote = CtrlC(done())
    lk = lock.Lock(_cfg(), remote, "/srv/uqf/deploy.lock")
    with pytest.raises(KeyboardInterrupt):
        lk.take("push", "r1")
    owner = lock.owner_record(_cfg(), "push", "r1")
    released = [s for _, s in remote.scripts if "rm -rf" in s]
    assert len(released) == 1
    expected = RELEASE.format(lock=q("/srv/uqf/deploy.lock"), owner=q(owner))
    first = expected.strip().splitlines()[0].split("owner 2>/dev/null")[0]
    assert first in released[0]
    assert lk.owner is None


def test_deploy3_16_a_beat_in_flight_at_release_records_no_loss(monkeypatch):
    monkeypatch.setattr(lock, "BEAT_EVERY", 1)
    released = __import__("threading").Event()

    class Slow:
        def run(self, script, timeout, stage, as_login=False):
            if lock.LOST_MARKER in script and "heartbeat" in script and "mkdir" not in script:
                released.wait(3)
                return done(0, f"{lock.LOST_MARKER} none\n")
            if "rm -rf" in script:
                released.set()
            return done()

        def put(self, local, remote_path, timeout, stage) -> None:
            raise AssertionError("nothing is copied")

    class QuickJoin(lock.Lock):
        def _stop_beater(self):
            self._stop.set()
            if self._beater is not None:
                self._beater.join(timeout=0.1)

    lk = QuickJoin(_cfg(), Slow(), "/srv/uqf/deploy.lock")
    lk.take("push", "r1")
    time.sleep(1.3)  # the first beat is in flight
    beater = lk._beater
    assert beater is not None
    lk.release()
    beater.join(timeout=5)
    assert lk.taken_by is None


# --------------------------------------------- DEPLOY3-17: one server, two spellings


def test_deploy3_17_two_targets_at_one_server_are_refused_before_any_push(tmp_path):
    a = _cfg(ssh="prod")
    b = _cfg(ssh="deploy@prod")
    a.target, b.target = "one", "two"
    with pytest.raises(DeployError, match="targets one and two both deploy"):
        inspection.refuse_push(tmp_path, [a, b], dry_run=True)
