"""Deployments whose answer was lost, or whose advice did not work (deploy2 #1, #3-#6)."""

from __future__ import annotations

import json
import os
import re
import subprocess
from hashlib import sha256
from pathlib import Path

import pytest
import test_deploy as T
import test_deploy_in_doubt as D
import test_deploy_rollback as R
from typer.testing import CliRunner

from uqs import cli
from uqs.deploy import history, left_running, rollback, site_edits, status
from uqs.deploy import report as deploy_report
from uqs.deploy.artifact import MANIFEST
from uqs.deploy.config import REPORT, DeployError, make_config
from uqs.deploy.remote import SEE_STATUS, STEP_PATTERN, Doubt
from uqs.deploy.stages import Deployment

SOURCES = "scripts/torqconfig/sources.csv"


class Local:
    """The server is this machine: each script runs in bash, under dest's own paths."""

    def __init__(self):
        self.scripts: list[tuple[str, str]] = []

    def run(self, script, timeout, stage, as_login=False):
        self.scripts.append((stage, script))
        return subprocess.run(["bash", "-s"], input=script, capture_output=True, text=True,
                              check=False)  # fmt: skip

    def put(self, local, remote_path, timeout, stage):
        raise AssertionError("nothing is copied")


def _dep(dest: Path, release: str = "") -> Deployment:
    cfg = make_config(artifact="", ssh="uqf-server", dest=str(dest), profile="essential")
    return Deployment(cfg, Local(), None, release)


def _write(path: Path, body) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body if isinstance(body, str) else json.dumps(body, indent=2))
    return path


def _command(pattern: str, said: str) -> str:
    """The command a message prints, to be run as an operator would paste it."""
    found = re.search(pattern, said)
    assert found, said
    return found.group(1)


# ------------------------------------------------- 1: a site edit kept in shared/config


@pytest.fixture
def edited(tmp_path) -> Path:
    release = tmp_path / "releases/r1"
    _write(release / SOURCES, "source,conn\na,EDITED\n")
    _write(release / MANIFEST, {"files": {SOURCES: sha256(b"source,conn\na,b\n").hexdigest()}})
    return tmp_path


def test_running_the_refusal_s_command_lets_the_push_go_on(edited):
    with pytest.raises(DeployError, match="would drop the edit") as err:
        site_edits.refuse_lost_edits(_dep(edited), "r1")
    keep = _command(r"shipped one\): (.*?)\. To drop it", str(err.value))
    subprocess.run(["bash", "-c", keep], check=True)
    assert (edited / "shared/config" / SOURCES).read_text() == "source,conn\na,EDITED\n"
    site_edits.refuse_lost_edits(_dep(edited), "r1")


def test_an_edit_shared_config_does_not_hold_is_still_refused(edited):
    """And the command would replace shared/config's own: the refusal says so."""
    _write(edited / "shared/config" / SOURCES, "source,conn\nc,OTHER\n")
    with pytest.raises(DeployError, match="shared/config already holds a different") as err:
        site_edits.refuse_lost_edits(_dep(edited), "r1")
    keep_shared = _command(r"instead run (cp -p \S+ \S+)\. To drop", str(err.value))
    subprocess.run(["bash", "-c", keep_shared], check=True)
    site_edits.refuse_lost_edits(_dep(edited), "r1")


# ------------------------------------------------------------- 3: the lock check's advice


def test_the_check_before_removing_a_lock_reaches_pgrep_whole(tmp_path):
    """ssh joins its words with spaces, and the server's shell splits them again."""
    for name, body in {
        "ssh": '#!/bin/bash\nshift\nexec bash -c "$*"\n',
        "pgrep": "#!/bin/bash\nprintf '%s\\n' \"$@\"\n",
    }.items():
        _write(tmp_path / name, body).chmod(0o755)
    said = Doubt("start", "timed out", True, 0.0).kept("h", "/d/deploy.lock")
    check = _command(r"Check with `([^`]+)`", said)
    env = {**os.environ, "PATH": f"{tmp_path}:{os.environ['PATH']}"}
    done = subprocess.run(["bash", "-c", check], env=env, stdout=subprocess.PIPE, text=True,
                          check=True)  # fmt: skip
    assert done.stdout.splitlines() == ["-af", STEP_PATTERN]
    assert re.search(STEP_PATTERN, "timeout -k 10 885 bash -l -s"), "it finds a step"
    assert not re.search(STEP_PATTERN, f"bash -c {check}"), "and not the shell running the check"


# ------------------------------------------ 4: a rollback whose answer was lost


class AnswerLost(R.FakeRemote):
    """`current` moves, the answer does not come back; `reads` is whether a read-back does."""

    def __init__(self, reads: bool = True, exc: BaseException | None = None):
        super().__init__(R._server().rules)
        self.reads, self.exc, self.moved = reads, exc, False

    def run(self, script, timeout, stage, as_login=False):
        if stage == "activate":
            self.scripts.append((stage, script))
            self.moved = True
            if self.exc:
                raise self.exc
            return subprocess.CompletedProcess([], 255, "", "client_loop: Broken pipe")
        if self.moved and stage == "inspect" and "readlink" in script:
            self.scripts.append((stage, script))
            return R._done(R.OLD) if self.reads else R._done(rc=255)
        return super().run(script, timeout, stage, as_login)


def test_a_rollback_whose_connection_dropped_after_the_move_is_done(log_text):
    remote, told = AnswerLost(), []
    code, doc = R._roll(remote, on_done=told.append)
    assert code == 0 and doc["rollback"] == "done" and doc["current"] == R.OLD
    assert told == [doc], "the history is told"
    assert "/opt/uqf/deploy.lock is kept" in log_text()
    assert not remote.ran("rm -rf /opt/uqf/deploy.lock")


def test_an_interrupted_rollback_that_moved_current_is_recorded(log_text):
    told = []
    with pytest.raises(KeyboardInterrupt):
        R._roll(AnswerLost(exc=KeyboardInterrupt()), on_done=told.append)
    assert [d["current"] for d in told] == [R.OLD]
    assert "the rollback is done" in log_text()


def _record_written(remote) -> dict:
    """The last report a script wrote into the target's release."""
    text = [s for _, s in remote.scripts if "<<'DEPLOYREPORT'" in s][-1]
    return json.loads(text.split("<<'DEPLOYREPORT'\n")[1].split("\nDEPLOYREPORT")[0])


def test_the_same_rollback_again_never_rolls_forward():
    """The move landed and could not be read back: the operator runs it again."""
    lost, told = AnswerLost(reads=False), []
    with pytest.raises(DeployError):
        R._roll(lost, on_done=told.append)
    assert told == []
    left = _record_written(lost)
    assert left[rollback.UNCONFIRMED] is True and left["previous_release"] == R.NEW

    again = R._server(current=R.OLD)
    again.rules[f"releases/{R.OLD}/deploy-report.json"] = R._done(json.dumps(left))
    for to in (None, R.OLD):
        code, doc = R._roll(again, to=to, on_done=told.append)
        assert code == 0 and (doc["from"], doc["current"]) == (R.NEW, R.OLD)
    assert len(told) == 2
    assert not again.ran("uqs stop") and not again.ran("uqs start") and not again.ran("ln -sfn rel")
    # said once, the next one is a new rollback, as documented
    seen = _record_written(again)
    assert rollback.UNCONFIRMED not in seen
    again.rules[f"releases/{R.OLD}/deploy-report.json"] = R._done(json.dumps(seen))
    assert R._roll(again)[1]["to"] == R.NEW


def test_a_repeated_rollback_is_one_line_of_history(tmp_path):
    doc = {"to": R.OLD, "from": R.NEW}
    for _ in range(2):
        history.record_rolled_back(tmp_path, R._cfg(), doc)
    assert [e["release"] for e in history.read(tmp_path)] == [R.OLD]


def test_the_command_records_a_rollback_whose_answer_was_lost(monkeypatch):
    seen = []
    monkeypatch.setattr("uqs.cli.deploy.deploy_server.Remote", lambda *a, **k: AnswerLost())
    monkeypatch.setattr(history, "record_rolled_back", lambda _r, _c, doc: seen.append(doc["to"]))
    result = CliRunner().invoke(
        cli.app, ["deploy", "rollback", "--ssh", "uqf-server", "--dest", "/opt/uqf", "--yes"]
    )
    assert result.exit_code == 0, result.output
    assert seen == [R.OLD]


# --------------------------------------- 5: `deployed` is said once `current` has moved


def _reports(scripts) -> list[tuple[str, dict]]:
    return [
        (stage, json.loads(s.split("<<'DEPLOYREPORT'\n")[1].split("\nDEPLOYREPORT")[0]))
        for stage, s in scripts
        if "<<'DEPLOYREPORT'" in s
    ]


def test_no_report_says_deployed_before_current_moves(tmp_path):
    remote = T.FakeRemote(D.UPGRADE)
    code, _, _ = D._push(tmp_path, remote)
    assert code == 0
    stages = [stage for stage, _ in remote.scripts]
    move = stages.index("activate")
    before = [r["status"] for _, r in _reports(remote.scripts[:move])]
    assert before and set(before) == {"running"}
    assert _reports(remote.scripts[:move])[-1][1]["stage"] == "activate"
    (stage, moved), *_ = _reports(remote.scripts[move:])
    assert stage == "activate" and moved["status"] == "deployed" and moved["activated_at"]


def test_the_move_and_its_report_land_together(tmp_path):
    """The real script: when `current` cannot move, the report still says running."""
    release = tmp_path / "releases/r2"
    report = _write(release / REPORT, {"status": "running", "stage": "activate"})
    (tmp_path / "current").mkdir()
    with pytest.raises(DeployError, match="moving current"):
        _dep(tmp_path).activate("r2", {"status": "deployed"})
    assert json.loads(report.read_text())["status"] == "running"
    (tmp_path / "current").rmdir()
    _dep(tmp_path).activate("r2", {"status": "deployed"})
    assert os.readlink(tmp_path / "current") == "releases/r2"
    assert json.loads(report.read_text())["status"] == "deployed"


OLD_REPORT = {"status": "deployed", "stage": "done", "profile": "fx", "processes": []}


def test_status_does_not_take_an_older_report_s_word_for_a_move_that_never_came(tmp_path):
    """Reports already on servers: `deployed` was written just before the move."""
    _write(tmp_path / "releases" / R.OLD / REPORT, {**OLD_REPORT, "previous_release": None})
    _write(tmp_path / "releases" / R.NEW / REPORT, {**OLD_REPORT, "previous_release": R.OLD})
    last = status._last(_dep(tmp_path), R.NEW, R.OLD)
    assert (last["status"], last["stage"]) == ("running", "activate")
    assert status._last(_dep(tmp_path), R.NEW, R.NEW)["status"] == "deployed", "it is current"
    # rolled back from since: the report of the release that replaced it names it
    rolled = {**OLD_REPORT, "previous_release": R.NEW, "rolled_back_from": R.NEW}
    _write(tmp_path / "releases" / R.OLD / REPORT, rolled)
    assert status._last(_dep(tmp_path), R.NEW, R.OLD)["status"] == "deployed"


@pytest.mark.parametrize("status", ["running", "failed"])
def test_a_release_the_push_never_saw_move_is_deployed(status):
    moved = {"status": status, "stage": "activate"}
    assert deploy_report.settled(moved, current=True, replaced=False)["status"] == "deployed"
    assert deploy_report.settled(moved, current=False, replaced=False) == moved
    starting = {"status": "running", "stage": ""}
    assert deploy_report.settled(starting, current=True, replaced=False) == starting


def test_a_release_that_never_became_current_is_not_rolled_back_to():
    remote = R._server()
    body = json.loads(R._report("fx", ["rdb1"]))
    killed = {**body, "status": "running", "stage": "activate"}
    remote.rules[f"releases/{R.OLD}/deploy-report.json"] = R._done(json.dumps(killed))
    assert R._roll(remote)[0] == 0, "current's own report says it replaced this one"
    remote.rules[f"releases/{R.NEW}/deploy-report.json"] = R._done(R._report("essential", ["rdb1"]))
    with pytest.raises(DeployError, match="was never deployed .status running at activate"):
        R._roll(remote, to=R.OLD)


# ------------------------------------ 6: a first push that lost its start step

FIRST = {k: v for k, v in D.UPGRADE.items() if k != "readlink"} | {
    "uv python find": T._done(T.SERVER + "data=present\n")
}


def test_a_first_push_that_lost_its_start_names_the_release_and_its_stop(tmp_path, log_text):
    remote = D.SshDrops("start", "uqs start --profile essential", "client_loop: drop", FIRST)
    code, report, _ = D._push(tmp_path, remote)
    assert code == 1
    said = report["rollback"]
    path = f"/opt/uqf/releases/{report['release']}"
    assert said.startswith("not rolled back: the start step lost its ssh connection")
    names = " ".join(report["profile_processes"])
    assert names and f"`(cd {path} && . ./deploy.env && .venv/bin/uqs stop {names})`" in said
    assert "unless `uqs deploy status` shows the release as current" in said
    assert "on uqf-server" in said and SEE_STATUS not in said
    assert said in log_text()


def test_a_refusal_for_ports_in_use_names_the_release_and_the_command_that_stops_it(tmp_path):
    """The command is run as printed: it stops that release's processes, by name."""
    left = tmp_path / "releases" / R.OLD
    _write(left / REPORT, {"status": "failed", "profile": "fx", "processes": [],
                           "profile_processes": ["rdb1"], "extra_processes": ["piggy1"],
                           "rollback": "not rolled back: the start step"})  # fmt: skip
    _write(left / "deploy.env", "export FROM_ENV=yes\n")
    _write(left / ".venv/bin/uqs", '#!/bin/bash\necho "$FROM_ENV $*" > stopped\n').chmod(0o755)
    _write(tmp_path / "releases/adopted-x/keep", "")  # not a push's: no report, never named
    said = left_running.holding(_dep(tmp_path, R.NEW))
    assert f"Release {R.OLD}, left by an earlier push" in said and "adopted" not in said
    subprocess.run(["bash", "-c", _command(r"`([^`]+)`", said)], check=True)
    assert (left / "stopped").read_text() == "yes stop rdb1 piggy1\n"


def test_the_push_says_so_when_its_ports_are_taken(tmp_path, monkeypatch):
    monkeypatch.setattr(left_running, "holding", lambda _dep: ". Release r0 may hold them")
    busy = T._done('{"busy": {"rdb1": 6051}}\nDEPLOY_VERIFY_FAILED\n', rc=1)
    remote = T.FakeRemote({**FIRST, "--ports-free": busy})
    # the rule list is read in order: the port check before the verifier's own
    remote.rules = {"--ports-free": busy, **remote.rules}
    code, report, _ = D._push(tmp_path, remote)
    assert code == 1 and "already in use: rdb1 (6051). Release r0" in report["error"]


def test_the_stop_command_names_the_service_account():
    cfg = make_config(artifact="", ssh="h", dest="/d", profile="fx", remote_user="svc")
    said = left_running.stop_command(Deployment(cfg, Local()), "/d/releases/r", ["rdb1"])
    assert said.startswith("on h as svc (`sudo -iu svc`), ")
