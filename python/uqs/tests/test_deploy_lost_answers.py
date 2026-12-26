"""Deployments whose answer was lost, or whose advice did not work (deploy2 #1, #3-#6)."""

from __future__ import annotations

import json
import os
import re
import subprocess
from hashlib import sha256
from pathlib import Path
from typing import Any

import pytest
import test_deploy as T
import test_deploy_in_doubt as D
import test_deploy_rollback as R
from typer.testing import CliRunner

from uqs import cli
from uqs.deploy import history, left_running, rollback, rollback_report, site_edits, status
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
    code, doc = R._roll(remote, on_done=lambda *a: told.append(a))
    assert code == 0 and doc["rollback"] == "done" and doc["current"] == R.OLD
    assert told == [(doc, False), (doc, True)], "the history is told, and again as it returns"
    assert "/opt/uqf/deploy.lock is kept" in log_text()
    assert not remote.ran("rm -rf /opt/uqf/deploy.lock")


def test_an_interrupted_rollback_that_moved_current_is_recorded(log_text):
    told = []
    with pytest.raises(KeyboardInterrupt):
        R._roll(AnswerLost(exc=KeyboardInterrupt()), on_done=lambda *a: told.append(a))
    assert [(doc["current"], given) for doc, given in told] == [(R.OLD, False)]
    assert "the rollback is done" in log_text()


#: A release's uqs over one shared process table, as real releases share theirs: a file
#: per process, holding the release it runs from, or nothing. `stop` goes by name alone.
STUB_UQS = """#!/bin/bash
rel=$(basename "$(pwd -P)"); procs=../../procs
case "$1 $2" in
  "deploy check") if [ "$3" = --help ]; then echo "  --table NAME"; exit; fi
    if [[ " $* " == *" --ports-free "* ]]; then
      [ -s $procs/rdb1 ] || { echo '{"busy": {}}'; echo DEPLOY_VERIFY_OK; exit; }
      echo '{"busy": {"rdb1": 1}}'; echo DEPLOY_VERIFY_FAILED; exit 1
    fi
    if [ "$(cat $procs/rdb1)" = "$rel" ]
    then echo '{"passed": true, "processes": []}'; echo DEPLOY_VERIFY_OK
    else echo '{"passed": false, "reason": "no answer from rdb1"}'
      echo DEPLOY_VERIFY_FAILED; exit 1
    fi;;
  start*) echo "$rel" > $procs/rdb1;;
  stop*) shift; for p in "$@"; do : > "$procs/$p"; done;;
esac
"""


class Faulty(Local):
    """Local, with a fault at the first script holding each marker: `drop` runs it and
    loses the answer, `fail` does not run it, `ctrl-c` runs it and interrupts."""

    def __init__(self, **faults: str):
        super().__init__()
        marks = {"move": ".current.new", "unread": "readlink", "confirm": "DEPLOYREPORT"}
        self.faults = [(marks[k], how, k) for k, how in faults.items()]
        self.moved = False

    def run(self, script, timeout, stage, as_login=False):
        for f in self.faults:
            mark, how, name = f
            if mark in script and (name == "move" or self.moved):
                self.faults.remove(f)
                self.moved = self.moved or name == "move"
                if how != "fail":
                    super().run(script, timeout, stage)
                if how == "ctrl-c":
                    raise KeyboardInterrupt
                return subprocess.CompletedProcess([], 1 if how == "fail" else 255, "", "lost")
        self.moved = self.moved or ".current.new" in script
        return super().run(script, timeout, stage)


class World:
    """A server with OLD and NEW deployed, NEW current, and this machine's history."""

    def __init__(self, dest: Path):
        self.dest, self.root, self.rolls = dest, dest / "workstation", 0
        self.root.mkdir()
        for release, previous in ((R.OLD, None), (R.NEW, R.OLD)):
            path = dest / "releases" / release
            _write(path / REPORT, json.loads(R._report("fx", ["rdb1"], previous)))
            _write(path / "deploy.env", "")
            _write(path / ".venv/bin/uqs", STUB_UQS).chmod(0o755)
        (dest / "current").symlink_to(f"releases/{R.NEW}")
        self.rdb1 = _write(dest / "procs/rdb1", f"{R.NEW}\n")
        self.cfg = make_config(artifact="", ssh="h", dest=str(dest), profile="rollback")

    def roll(self, remote=None, to=None, history_too=True):
        """As the command does; a kept lock is moved away, as its message says to."""
        calls: dict[str, Any] = {
            "told": lambda at: history.rollback_told(self.root, self.cfg, at),
            "on_done": lambda d, told: history.record_rolled_back(self.root, self.cfg, d, told),
        }
        self.rolls += 1
        try:
            return rollback.rollback(
                self.cfg, remote or Local(), to=to, **(calls if history_too else {})
            )
        finally:
            lock = self.dest / "deploy.lock"
            if lock.exists():
                lock.rename(self.dest / f"old-lock-{self.rolls}")

    def state(self) -> tuple[str, str]:
        """(what `current` names, the release rdb1 runs from, "" when it is down)."""
        return os.readlink(self.dest / "current").rpartition("/")[2], self.rdb1.read_text().strip()


@pytest.fixture
def world(tmp_path) -> World:
    return World(tmp_path)


#: How a rollback can end with the operator told it is done, and whether its report was.
TOLD = [
    ({}, True),
    ({"move": "drop"}, True),
    ({"confirm": "fail"}, False),
    ({"confirm": "drop"}, False),
    ({"move": "drop", "confirm": "fail"}, False),
]


@pytest.mark.parametrize(("faults", "confirmed"), TOLD, ids=str)
def test_a_rollback_after_one_that_said_done_is_a_new_one(world, faults, confirmed):
    """The next day OLD is down, and the operator rolls back: that is NEW, up."""
    code, doc = world.roll(Faulty(**faults))
    assert (code, doc["rollback"], world.state()) == (0, "done", (R.OLD, R.OLD))
    assert doc["confirmed"] is confirmed
    assert ("could not be marked" in rollback_report.render(doc)) is not confirmed
    world.rdb1.write_text("")
    code, doc = world.roll()
    assert (code, doc["moves"], world.state()) == (0, True, (R.NEW, R.NEW))
    assert [e["release"] for e in history.read(world.root)] == [R.OLD, R.NEW]


@pytest.mark.parametrize("to", [None, R.OLD])
@pytest.mark.parametrize(
    "faults",
    [{"move": "ctrl-c"}, {"confirm": "ctrl-c"}, {"move": "drop", "unread": "drop"}],
    ids=str,
)
def test_the_same_rollback_after_one_that_told_nobody_never_rolls_forward(world, faults, to):
    with pytest.raises((KeyboardInterrupt, DeployError)):
        world.roll(Faulty(**faults))
    assert world.state() == (R.OLD, R.OLD)
    code, doc = world.roll(to=to)
    assert (code, doc["moves"], doc["current"]) == (0, False, R.OLD)
    assert world.state() == (R.OLD, R.OLD)
    assert "nothing moved" in rollback_report.render(doc)
    assert [(e["release"], e["told"]) for e in history.read(world.root)] == [(R.OLD, True)]
    # and now that he was told, the next one is a new rollback
    assert world.roll()[1]["moves"] and world.state() == (R.NEW, R.NEW)


class Killed(BaseException):
    """SIGKILL: nothing after it runs on this side."""


def test_a_rollback_killed_before_it_said_anything_never_rolls_forward(world, monkeypatch):
    """Even once its report was confirmed: this machine's history knows nobody was told."""
    from uqs.deploy.lock import Lock

    def killed(_self):
        monkeypatch.setattr(history, "record_rolled_back", lambda *_a: None)
        raise Killed

    with monkeypatch.context() as m:
        m.setattr(Lock, "release", killed)
        with pytest.raises(Killed):
            world.roll()
    monkeypatch.undo()
    assert world.state() == (R.OLD, R.OLD)
    assert world.roll()[1]["moves"] is False and world.state() == (R.OLD, R.OLD)


def test_a_finished_rollback_is_not_called_done_when_its_processes_are_down(world):
    with pytest.raises(KeyboardInterrupt):
        world.roll(Faulty(move="ctrl-c"))
    world.rdb1.write_text("")
    code, doc = world.roll()
    assert (code, doc["ok"], doc["rollback"], world.state()) == (1, False, "failed", (R.OLD, ""))
    said = rollback_report.render(doc)
    assert "no answer from rdb1" in said
    back = _command(r"--release (\S+)`", said)
    assert world.roll(to=back)[0] == 0 and world.state() == (R.NEW, R.NEW)


def test_a_marker_an_older_uqs_carried_along_says_nothing(world):
    """It copies keys it does not know, and gives each rollback its own time."""
    with pytest.raises(KeyboardInterrupt):
        world.roll(Faulty(move="ctrl-c"), history_too=False)
    path = world.dest / "releases" / R.OLD / REPORT
    old = json.loads(path.read_text())
    assert old[rollback_report.UNCONFIRMED] == old["rolled_back_at"]
    _write(path, {**old, "rolled_back_at": "2026-12-25T03:00:00+00:00"})
    assert world.roll(history_too=False)[1]["moves"]


def test_a_dry_run_says_what_the_repeated_rollback_would_do(world):
    with pytest.raises(KeyboardInterrupt):
        world.roll(Faulty(move="ctrl-c"), history_too=False)
    code, doc = rollback.rollback(world.cfg, Local(), dry_run=True)
    assert (code, doc["rollback"], doc["moves"]) == (0, "planned", False)
    assert "move nothing" in rollback_report.render(doc)


def test_each_rollback_is_its_own_line_of_history(tmp_path):
    """Another machine rolled forward in between: the same move again is a new one."""
    doc = {"to": R.OLD, "from": R.NEW}
    for at in ("2026-12-25T03:00:00.000+00:00", "2026-12-25T04:00:00.000+00:00"):
        history.record_rolled_back(tmp_path, R._cfg(), {**doc, "rolled_back_at": at}, False)
        history.record_rolled_back(tmp_path, R._cfg(), {**doc, "rolled_back_at": at}, True)
        assert history.rollback_told(tmp_path, R._cfg(), at) is True
    assert [e["rolled_back_at"][11:13] for e in history.read(tmp_path)] == ["03", "04"]


def test_an_unreadable_history_does_not_stop_a_rollback(world):
    history.history_path(world.root).write_text("not json")
    assert world.roll()[0] == 0 and world.state() == (R.OLD, R.OLD)
    assert world.roll()[0] == 0 and world.state() == (R.NEW, R.NEW)


def test_the_command_records_a_rollback_whose_answer_was_lost(monkeypatch):
    seen = []
    monkeypatch.setattr("uqs.cli.deploy.deploy_server.Remote", lambda *a, **k: AnswerLost())
    monkeypatch.setattr(
        history, "record_rolled_back", lambda _r, _c, doc, told: seen.append((doc["to"], told))
    )
    result = CliRunner().invoke(
        cli.app, ["deploy", "rollback", "--ssh", "uqf-server", "--dest", "/opt/uqf", "--yes"]
    )
    assert result.exit_code == 0, result.output
    assert seen == [(R.OLD, False), (R.OLD, True)]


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
    """Reports already on servers: `deployed` was written just before the move. NEW was
    replacing the release that is still current, and nobody rolled back to it since."""
    now = {**OLD_REPORT, "previous_release": None}
    killed = {**OLD_REPORT, "previous_release": R.OLD,
              "downtime": {"stopped_at": "2026-12-20T10:00:00+00:00"}}  # fmt: skip
    _write(tmp_path / "releases" / R.NEW / REPORT, killed)

    def last(now: dict, current: str = R.OLD) -> str:
        _write(tmp_path / "releases" / R.OLD / REPORT, now)
        return status._last(_dep(tmp_path), R.NEW, current, now)["status"]

    assert last(now) == "running"
    assert last(now, current=R.NEW) == "deployed", "it is current"
    # an earlier rollback to the current release proves the same
    before = {**now, "rolled_back_from": "x", "rolled_back_at": "2026-12-19T10:00:00+00:00"}
    assert last(before) == "running"
    # rolled back to since, from a release that replaced NEW: no proof, so the report's word
    since = {**before, "rolled_back_at": "2026-12-21T10:00:00.123+00:00"}
    assert last(since) == "deployed"
    assert last({**since, "rolled_back_from": R.NEW}) == "deployed"


@pytest.mark.parametrize("status", ["running", "failed"])
def test_a_release_the_push_never_saw_move_is_deployed(status):
    moved = {"status": status, "stage": "activate"}
    assert deploy_report.settled(moved, was_current=True)["status"] == "deployed"
    assert deploy_report.settled(moved, was_current=False) == moved
    starting = {"status": "running", "stage": ""}
    assert deploy_report.settled(starting, was_current=True) == starting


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
    assert names and f"`(cd {path} && if [ -L /opt/uqf/current ]; then " in said
    assert f"else . ./deploy.env && .venv/bin/uqs stop {names}; fi)`" in said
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
    command = _command(r"`([^`]+)`", said)
    subprocess.run(["bash", "-c", command], check=True)
    assert (left / "stopped").read_text() == "yes stop rdb1 piggy1\n"

    # pasted again once a later push is current: its processes have the same names
    (left / "stopped").write_text("")
    (tmp_path / "current").symlink_to("releases/later")
    done = subprocess.run(["bash", "-c", command], stdout=subprocess.PIPE, text=True, check=True)
    assert (left / "stopped").read_text() == "" and "nothing stopped" in done.stdout


def test_no_stop_is_printed_beside_a_running_release(world):
    """OLD's report still says its first push was in doubt, long after NEW went current:
    its `uqs stop` would take NEW's processes down."""
    path = world.dest / "releases" / R.OLD / REPORT
    for left in ({"status": "running"}, {"status": "failed", "rollback": "not rolled back: x"}):
        _write(path, {**json.loads(path.read_text()), **left})
        said = left_running.holding(_dep(world.dest, "R3"))
        for command in re.findall(r"`([^`]+)`", said):
            subprocess.run(["bash", "-c", command], check=True)
        assert world.state() == (R.NEW, R.NEW) and said == ""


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
