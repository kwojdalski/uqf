"""A push whose remote step this side stopped waiting for (#2979).

Killing the local ssh - its timeout, or Ctrl-C - does not end the step on
the server. So the lock is kept, the operator is told how to see the step
end and remove the lock, and no rollback stops or starts processes beside a
step that may itself still be stopping or starting them. A step that touches
neither still rolls back, and an ordinary failure rolls back and releases.
"""

from __future__ import annotations

import io
import json
import subprocess

import pytest
from test_deploy import _HEALTHY, SERVER, FakeRemote, _args, _artifact, _done, _verified, parse_args

from uqs.deploy import driver
from uqs.deploy.config import DeployError
from uqs.deploy.remote import Remote, StepTimedOut
from uqs.deploy.server import Server

LOCK_RELEASE = "rm -rf /opt/uqf/deploy.lock"

PREVIOUS = json.dumps({"profile": "fx", "processes": [{"process": "rdb1"}]})

#: A server running release OLD, which --restart replaces.
UPGRADE = {
    **_HEALTHY,
    "uv python find": _done(SERVER + "data=present\ncurrent=OLD\n"),
    "deploy-report.json\n": _done(PREVIOUS),
    "readlink": _done("current=OLD\n"),
    "uqs deploy verify --profile": _verified(True),
}


class StopsWaiting(FakeRemote):
    """Raises `exc` the first time a script holding `marker` runs at `stage`."""

    def __init__(self, stage: str, marker: str, exc: BaseException, rules=UPGRADE):
        super().__init__(dict(rules))
        self.at, self.marker, self.exc = stage, marker, exc

    def run(self, script, timeout, stage, as_login=False):
        if stage == self.at and self.marker in script and self.exc is not None:
            self.scripts.append((stage, script))
            exc, self.exc = self.exc, None
            raise exc
        return super().run(script, timeout, stage, as_login)


def _push(tmp_path, remote) -> tuple[int | None, dict, BaseException | None]:
    seen: list[dict] = []
    cfg = parse_args(_args(_artifact(tmp_path), "--restart"))
    try:
        code = driver.deploy(
            cfg, remote, out=io.StringIO(), on_report=lambda r: seen.append(r.as_dict())
        )
    except BaseException as exc:  # noqa: BLE001 - the test inspects what went on
        return None, seen[0], exc
    return code, seen[0], None


def _says_how_to_free_the_lock(said: str, stage: str, why: str) -> None:
    assert f"/opt/uqf/deploy.lock is kept: the {stage} step {why}" in said
    assert "ssh uqf-server \"pgrep -af 'timeout -k [1]0 '\"" in said, "how to see it end"
    assert "ssh uqf-server rm -r /opt/uqf/deploy.lock" in said, "how to remove the lock"
    assert "--override break-lock" in said


@pytest.mark.parametrize(
    ("exc", "why", "stage"),
    [
        (
            StepTimedOut("start", "the remote step did not finish within 900s"),
            "timed out on this side",
            "start",
        ),
        (KeyboardInterrupt(), "was interrupted (Ctrl-C) on this side", "interrupted"),
    ],
)
def test_a_start_this_side_stopped_waiting_for_keeps_the_lock_and_is_not_rolled_back(
    tmp_path, log_text, exc, why, stage
):
    remote = StopsWaiting("start", "uqs start --profile essential", exc)
    code, report, raised = _push(tmp_path, remote)
    if isinstance(exc, KeyboardInterrupt):
        assert isinstance(raised, KeyboardInterrupt), "the interruption goes on"
    else:
        assert raised is None and code == 1
    assert report["status"] == "failed" and report["stage"] == stage
    # the start may still be running on the server: nothing stops or starts beside it
    assert remote.stage("rollback") == []
    assert report["rollback"].startswith(f"not rolled back: the start step {why}")
    assert "current still names OLD" in report["rollback"]
    assert not remote.ran(".current.new")
    assert not remote.ran(LOCK_RELEASE), "the lock is kept"
    said = log_text()
    _says_how_to_free_the_lock(said, "start", why)
    assert "NOT ROLLED BACK" in said


def test_an_interrupted_verify_still_rolls_back_but_keeps_the_lock(tmp_path, log_text):
    """The verify only reads the processes: a rollback does not race it, so
    the previous release is restored, as before (#1664). It may still be
    running on the server, so the lock is kept all the same."""
    remote = StopsWaiting("verify", "uqs deploy verify --profile essential", KeyboardInterrupt())
    _, report, raised = _push(tmp_path, remote)
    assert isinstance(raised, KeyboardInterrupt)
    assert "restarted and verified release OLD's profile fx" in report["rollback"]
    assert not remote.ran(LOCK_RELEASE), "the lock is kept"
    _says_how_to_free_the_lock(log_text(), "verify", "was interrupted (Ctrl-C) on this side")


class NewReleaseFails(FakeRemote):
    """The new release's verify answers that it failed; nothing times out."""

    def run(self, script, timeout, stage, as_login=False):
        if stage == "verify":
            self.scripts.append((stage, script))
            return _verified(False, "rdb1 silent")
        return super().run(script, timeout, stage, as_login)


def test_an_ordinary_failure_rolls_back_and_releases_the_lock(tmp_path, log_text):
    remote = NewReleaseFails(UPGRADE)
    code, report, raised = _push(tmp_path, remote)
    assert raised is None and code == 1 and report["stage"] == "verify"
    assert "stopped the new release's processes" in report["rollback"]
    assert "restarted and verified release OLD's profile fx" in report["rollback"]
    assert remote.ran(LOCK_RELEASE), "the lock is released"
    assert "is kept" not in log_text()


def test_a_second_interrupt_during_the_rollback_never_reports_it_not_needed(tmp_path, log_text):
    """#3353: verify fails, the rollback stops the previous release's processes,
    and a Ctrl-C while they restart left `rollback: not needed` in the report
    the server and the history keep - with the previous release down."""
    failing = {**UPGRADE, "uqs deploy verify --profile": _verified(False, "rdb1 silent")}
    remote = StopsWaiting("rollback", "uqs start --profile fx", KeyboardInterrupt(), failing)
    _, report, raised = _push(tmp_path, remote)
    assert isinstance(raised, KeyboardInterrupt), "the interruption goes on"
    assert report["status"] == "failed" and report["stage"] == "verify"
    assert report["rollback"].startswith("rollback interrupted - the previous release may be down")
    written = [s for stage, s in remote.scripts if "deploy-report.json" in s and '"failed"' in s]
    assert written and all('"rollback": "not needed"' not in s for s in written)
    assert any("rollback interrupted" in s for s in written), "the server keeps what happened"


def test_a_server_without_timeout_is_refused_by_name_never_run_unbounded():
    def runner(argv, **_kw):
        said = "bash: line 1: timeout: command not found\n"
        return subprocess.CompletedProcess(argv, 127, "", said)

    with pytest.raises(DeployError, match=r"has no `timeout` \(GNU coreutils\).*not supported"):
        Remote("h", 5, runner=runner).run("true", 30, "preflight")


class ActivateAnswerLost(FakeRemote):
    """`current` moves, but the ssh answer is lost (exit 255): current names the new release."""

    moved = ""

    def run(self, script, timeout, stage, as_login=False):
        if stage == "activate":
            self.scripts.append((stage, script))
            self.moved = script.split("ln -sfn releases/")[1].split()[0]
            return _done("", rc=255)
        if stage == "inspect":
            self.scripts.append((stage, script))
            return _done(self.moved)
        return super().run(script, timeout, stage, as_login)


def test_an_activation_whose_answer_was_lost_but_which_moved_current_is_kept(tmp_path):
    """W5: current is read back; the verified release it names is not rolled back."""
    remote = ActivateAnswerLost(UPGRADE)
    code, report, raised = _push(tmp_path, remote)
    assert raised is None and code == 0 and report["status"] == "deployed"
    assert remote.stage("rollback") == [], "the running release was not stopped"


class RollbackStopTimesOut(FakeRemote):
    """The new release fails to verify, and the rollback's stop of it is not answered."""

    def run(self, script, timeout, stage, as_login=False):
        if stage == "verify":
            self.scripts.append((stage, script))
            return _verified(False, "rdb1 silent")
        if stage == "rollback" and "uqs stop" in script:
            self.scripts.append((stage, script))
            raise StepTimedOut(stage, "no answer")
        return super().run(script, timeout, stage, as_login)


def test_a_rollbacks_stop_that_timed_out_is_not_followed_by_a_restart(tmp_path):
    """W7: the stop may still run on the server; a restart would race it."""
    remote = RollbackStopTimesOut(UPGRADE)
    _, report, _ = _push(tmp_path, remote)
    assert not any("uqs start" in s for st, s in remote.scripts if st == "rollback")
    assert "may still be starting or stopping" in report["rollback"]


def test_an_interrupt_while_the_run_writes_its_report_still_frees_the_lock(tmp_path, monkeypatch):
    """W8: Ctrl-C in the closing writes must not keep the lock or lose the history."""
    from uqs.deploy.stages import Deployment

    real = Deployment.write_report

    def interrupted(self, release, report, **kw):
        if report.status == "deployed" and report.stage == "done" and not kw:
            raise KeyboardInterrupt
        return real(self, release, report, **kw)

    monkeypatch.setattr(Deployment, "write_report", interrupted)
    remote = FakeRemote(UPGRADE)
    _, report, raised = _push(tmp_path, remote)
    assert isinstance(raised, KeyboardInterrupt)
    assert remote.ran(LOCK_RELEASE), "the lock is released"
    assert report["status"] == "deployed"


class SshDrops(FakeRemote):
    """The script at `stage` runs, but ssh then answers with `stderr` and exit 255."""

    def __init__(self, stage: str, marker: str, stderr: str, rules=UPGRADE):
        super().__init__(dict(rules))
        self.at, self.marker, self.stderr = stage, marker, stderr

    def run(self, script, timeout, stage, as_login=False):
        if stage == self.at and self.marker in script and self.stderr:
            self.scripts.append((stage, script))
            stderr, self.stderr = self.stderr, ""
            return _done("", rc=255, stderr=stderr)
        return super().run(script, timeout, stage, as_login)


def test_a_start_whose_ssh_dropped_is_in_doubt_as_a_timeout_is(tmp_path, log_text):
    remote = SshDrops("start", "uqs start --profile essential", "client_loop: send disconnect")
    code, report, raised = _push(tmp_path, remote)
    assert raised is None and code == 1
    assert report["rollback"].startswith("not rolled back: the start step lost its ssh connection")
    assert remote.stage("rollback") == [], "nothing starts or stops beside the start it may race"
    assert not remote.ran(LOCK_RELEASE), "the lock is kept"
    _says_how_to_free_the_lock(log_text(), "start", "lost its ssh connection")


@pytest.mark.parametrize(
    ("stderr", "doubt"),
    [
        ("ssh: connect to host uqf-server port 22: Connection refused", False),
        ("user@uqf-server: Permission denied (publickey).", False),
        ("client_loop: send disconnect: Broken pipe", True),
    ],
)
def test_an_ssh_that_never_connected_leaves_nothing_in_doubt(tmp_path, stderr, doubt):
    remote = SshDrops("start", "", stderr)
    server = Server(parse_args(_args(_artifact(tmp_path))), remote)
    server.remote.run("true", 30, "start")
    assert (server.locker.in_doubt is not None) is doubt


class ActivateInterrupted(FakeRemote):
    """`current` moves, and the step is then interrupted or timed out on this side."""

    moved = ""

    def __init__(self, exc, rules=UPGRADE):
        super().__init__(dict(rules))
        self.exc = exc

    def run(self, script, timeout, stage, as_login=False):
        if stage == "activate":
            self.scripts.append((stage, script))
            self.moved = script.split("ln -sfn releases/")[1].split()[0]
            raise self.exc
        if stage == "inspect":
            self.scripts.append((stage, script))
            return _done(self.moved)
        return super().run(script, timeout, stage, as_login)


@pytest.mark.parametrize("exc", [StepTimedOut("activate", "no answer"), KeyboardInterrupt()])
def test_an_interrupted_activation_that_moved_current_is_a_deployed_push(tmp_path, exc):
    remote = ActivateInterrupted(exc)
    _, report, raised = _push(tmp_path, remote)
    assert report["status"] == "deployed" and report["rollback"] == "not needed"
    assert isinstance(raised, KeyboardInterrupt) == isinstance(exc, KeyboardInterrupt)
    assert remote.stage("rollback") == []


_DROP = "client_loop: send disconnect: Broken pipe\n"


@pytest.mark.parametrize(
    ("stderr", "in_doubt"),
    [
        # the step ran: words ssh would use before connecting, in the middle of other output
        ('Load key "/h/.ssh/id_rsa": Permission denied\n' + _DROP, True),
        ("Control socket connect(/run/cm-h): Permission denied\n" + _DROP, True),
        ("ssh: connect to host git.internal port 22: Connection refused\n" + _DROP, True),
        ("@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\n" + _DROP, True),
        ("mkdir: cannot create '/data': Permission denied\n" + _DROP, True),
        ("Connection closed by 10.0.0.5 port 22\n", True),
        # a nested ssh's fatal line, then the session ending the way ssh ends without one
        ("ssh: connect to host box2 port 22: Connection refused\n"
         "Connection reset by 10.0.0.5 port 22", True),
        ("git@github.com: Permission denied (publickey).\n"
         "Connection closed by 10.0.0.5 port 22", True),
        ("note: Too many authentication failures seen", True),
        ("Connection reset by 10.0.0.5 port 22\n", True),
        ("", True),
        # nothing ran: ssh's own fatal line is the last message
        ("ssh: connect to host h port 22: Connection refused", False),
        ("ssh: Could not resolve hostname h: Name or service not known", False),
        ("me@h: Permission denied (publickey).", False),
        ("No ED25519 host key is known for h.\nHost key verification failed.", False),
        ("kex_exchange_identification: Connection closed by remote host\n"
         "Connection closed by 1.2.3.4 port 22", False),
        ("ssh_exchange_identification: Connection closed by remote host", False),
        ("Connection timed out during banner exchange\r\nConnection to 1.2.3.4 port 22 timed out",
         False),
        ("Unable to negotiate with 1.2.3.4 port 22: no matching host key type found.", False),
        ("Received disconnect from 1.2.3.4 port 22:2: Too many authentication failures\n"
         "Disconnected from 1.2.3.4 port 22", False),
        ("/h/.ssh/config: line 3: Bad configuration option: foo", False),
    ],
)  # fmt: skip
def test_only_ssh_s_own_last_fatal_line_says_nothing_ran(stderr, in_doubt):
    from uqs.deploy.remote import dropped

    assert dropped(_done("", rc=255, stderr=stderr)) is in_doubt


class SecondCtrlCInTheReadBack(FakeRemote):
    """Ctrl-C at activate, and again while `current` is read back: the move never ran."""

    def run(self, script, timeout, stage, as_login=False):
        if stage in ("activate", "inspect"):
            self.scripts.append((stage, script))
            raise KeyboardInterrupt
        return super().run(script, timeout, stage, as_login)


def test_a_second_ctrl_c_in_the_read_back_never_records_an_unactivated_release_as_deployed(
    tmp_path,
):
    _, report, raised = _push(tmp_path, SecondCtrlCInTheReadBack(UPGRADE))
    assert isinstance(raised, KeyboardInterrupt)
    assert report["status"] == "failed" and report["stage"] == "interrupted"
    assert report["rollback"].startswith("rollback interrupted")
