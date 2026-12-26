"""uqs deploy rollback (#865): a server put back on an earlier release, on
purpose - in the order a push restarts, verified before `current` moves, and
left where it began when the target will not verify. ssh is a fake that
records every script, as in test_deploy.py.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import polars as pl
import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.deploy import previous as previous_release
from uqs.deploy import rollback, verify
from uqs.deploy.config import DeployError, make_config
from uqs.deploy.remote import StepTimedOut

NEW = "20261008T120000Z-0123456789ab"
OLD = "20261007T120000Z-ba9876543210"


def _done(stdout: str = "", rc: int = 0) -> subprocess.CompletedProcess:
    return subprocess.CompletedProcess([], rc, stdout=stdout, stderr="")


def _report(profile: str, processes: list[str], previous: str | None = None, extra=()) -> str:
    return json.dumps(
        {
            "profile": profile,
            "processes": [{"process": p} for p in processes],
            "extra_processes": list(extra),
            "previous_release": previous,
            "status": "deployed",
        }
    )


def _verified(passed: bool) -> subprocess.CompletedProcess:
    body = {"passed": passed, "reason": "" if passed else "no answer from rdb1", "processes": []}
    marker = verify.OK_MARKER if passed else verify.FAILED_MARKER
    return _done(json.dumps(body) + "\n" + marker + "\n", rc=0 if passed else 1)


class FakeRemote:
    def __init__(self, rules: dict[str, subprocess.CompletedProcess]):
        self.rules = rules
        self.scripts: list[tuple[str, str]] = []
        #: process -> port still in use once current's processes are stopped
        self.busy: dict[str, int] = {}

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        if "--ports-free" in script:  # apart: it is spelled as the verifier is
            marker = verify.FAILED_MARKER if self.busy else verify.OK_MARKER
            said = json.dumps({"ok": not self.busy, "busy": self.busy})
            self.port_check = (len(self.scripts), script)
            return _done(f"{said}\n{marker}\n", rc=1 if self.busy else 0)
        self.scripts.append((stage, script))
        for marker, result in self.rules.items():
            if marker in script:
                return result
        return _done()

    def put(self, local: Path, remote_path: str, timeout: int, stage: str) -> None:
        raise AssertionError("a rollback copies nothing to the server")

    def index(self, *parts: str) -> int:
        """The first script holding every one of `parts`."""
        return next(i for i, (_, s) in enumerate(self.scripts) if all(p in s for p in parts))

    def ran(self, *parts: str) -> bool:
        return any(all(p in s for p in parts) for _, s in self.scripts)


def _server(target_verifies: bool = True, current: str = NEW, previous: str | None = OLD):
    return FakeRemote(
        {
            "readlink": _done(f"{current}\n" if current else ""),
            f"releases/{NEW}/deploy-report.json": _done(
                _report("essential", ["rdb1", "hdb1"], previous)
            ),
            f"releases/{OLD}/deploy-report.json": _done(
                _report("fx", ["rdb1"], None, extra=["piggy1"])
            ),
            "uqs deploy verify --profile fx": _verified(target_verifies),
            "uqs deploy verify --profile essential": _verified(True),
        }
    )


def _cfg():
    return make_config(artifact="", ssh="uqf-server", dest="/opt/uqf", profile="rollback")


def _roll(remote, **kw):
    return rollback.rollback(_cfg(), remote, **kw)


def test_it_returns_to_the_release_current_replaced_in_the_order_a_push_restarts():
    remote = _server()
    code, result = _roll(remote)
    assert code == 0 and result["rollback"] == "done" and result["current"] == OLD
    stop = remote.index(f"cd /opt/uqf/releases/{NEW}\n", ".venv/bin/uqs stop rdb1 hdb1")
    start = remote.index(f"cd /opt/uqf/releases/{OLD}\n", ".venv/bin/uqs start --profile fx piggy1")
    check = remote.index("uqs deploy verify --profile fx")
    move = remote.index(f"ln -sfn releases/{OLD}")
    assert stop < start < check < move, "stop current, start the target, verify it, then move"
    assert remote.ran("rm -rf /opt/uqf/deploy.lock"), "the lock is released"


def test_a_process_current_did_not_start_is_named_and_the_rollback_undone():
    """One started by hand from the release being left is not in its report, so its stop left
    it up - and the target's start took it, on the new code, for its own: rollback done, exit 0."""
    remote = _server()
    remote.busy = {"piggy1": 7098}
    with pytest.raises(DeployError, match=r"already in use: piggy1 \(7098\).*started by hand"):
        _roll(remote)
    at, asked = remote.port_check
    assert f"cd /opt/uqf/releases/{OLD}\n" in asked, "asked of the target"
    assert "--profile fx --ports-free --proc piggy1" in asked
    assert remote.index(".venv/bin/uqs stop rdb1 hdb1") < at, "once current is stopped"
    assert not remote.ran(".venv/bin/uqs start --profile fx"), "the target is never started"
    assert remote.ran("uqs deploy verify --profile essential"), "current is up again, verified"
    assert not remote.ran(".current.new"), "and current never moves"


def test_the_target_links_the_shared_configuration_before_it_starts():
    """A target pushed before shared/config held process_overrides.csv kept a plain copy:
    it ran without the edits made since, and the next push dropped one made after it."""
    remote = _server()
    _roll(remote)
    shared = "/opt/uqf/shared/config/python/uqs/process_overrides.csv"
    link = remote.index(f"cd /opt/uqf/releases/{OLD}\n", f"ln -sfn {shared} python/uqs/")
    start = remote.index(".venv/bin/uqs start --profile fx")
    assert link < start


def test_to_names_another_release():
    remote = _server(previous=None)
    code, result = _roll(remote, to=OLD)
    assert code == 0 and result["to"] == OLD


def test_a_target_that_does_not_verify_leaves_the_server_where_it_began():
    remote = _server(target_verifies=False)
    code, result = _roll(remote)
    assert code == 1 and result["rollback"] == "failed" and result["current"] == NEW
    assert result["restore"] == "restored"
    assert not remote.ran(".current.new"), "current never moves"
    restart = remote.index(
        f"cd /opt/uqf/releases/{NEW}\n", ".venv/bin/uqs start --profile essential"
    )
    assert restart > remote.index("uqs deploy verify --profile fx")
    assert remote.ran("uqs deploy verify --profile essential"), "and the restore is verified"


def test_a_target_that_does_not_start_leaves_the_server_where_it_began():
    """A failed `uqs start` used to escape before the restore: current's
    processes stopped, the target's half-started, nothing restarted (#1541)."""
    remote = _server()
    remote.rules[".venv/bin/uqs start --profile fx"] = _done(rc=1)
    code, result = _roll(remote)
    assert code == 1 and result["rollback"] == "failed" and result["current"] == NEW
    assert result["restore"] == "restored"
    assert not remote.ran(".current.new"), "current never moves"
    assert not remote.ran("uqs deploy verify --profile fx"), "a target that did not start"
    stop = remote.index(f"cd /opt/uqf/releases/{OLD}\n", ".venv/bin/uqs stop rdb1 piggy1")
    restart = remote.index(
        f"cd /opt/uqf/releases/{NEW}\n", ".venv/bin/uqs start --profile essential"
    )
    assert stop < restart, "what the target part-started is stopped, then current restarts"
    assert remote.ran("uqs deploy verify --profile essential"), "and the restore is verified"


def test_a_target_that_will_not_stop_still_restores_current():
    remote = _server(target_verifies=False)
    remote.rules[".venv/bin/uqs stop rdb1 piggy1"] = _done(rc=1)
    code, result = _roll(remote)
    assert code == 1 and result["restore"] == "restored"
    assert remote.ran(f"cd /opt/uqf/releases/{NEW}\n", ".venv/bin/uqs start --profile essential")


def test_a_current_that_will_not_stop_is_restarted_and_nothing_else_runs():
    remote = _server()
    remote.rules[".venv/bin/uqs stop rdb1 hdb1"] = _done(rc=1)
    with pytest.raises(DeployError):
        rollback.rollback(_cfg(), remote)
    stop = remote.index(".venv/bin/uqs stop rdb1 hdb1")
    restart = remote.index(
        f"cd /opt/uqf/releases/{NEW}\n", ".venv/bin/uqs start --profile essential"
    )
    assert stop < restart and remote.ran("uqs deploy verify --profile essential")
    assert not remote.ran(".venv/bin/uqs start --profile fx"), "the target is never started"
    assert not remote.ran(".current.new"), "current never moves"
    assert remote.ran("rm -rf /opt/uqf/deploy.lock"), "the lock is released"


def _interrupt_at(remote: FakeRemote, *markers: str) -> None:
    """Ctrl-C the first time a script holding each of `markers` runs."""
    base = remote.run
    pending = list(markers)

    def run(script, timeout, stage, as_login=False):
        hit = next((m for m in pending if m in script and "--ports-free" not in script), None)
        if hit is not None:
            pending.remove(hit)
            remote.scripts.append((stage, script))
            raise KeyboardInterrupt
        return base(script, timeout, stage, as_login)

    setattr(remote, "run", run)  # noqa: B010 - an instance's own run, as a fake


def test_an_interrupted_rollback_restores_current_and_goes_on(log_text):
    """A Ctrl-C after current's stop used to go straight to releasing the
    lock: both releases down, and nothing said (#2175). As a push does
    (#1664), what the target started is stopped, current is started and
    verified again, and the interruption goes on to the caller - when the
    step interrupted starts or stops nothing, here the target's verify wait."""
    marker = "uqs deploy verify --profile fx"
    remote = _server()
    _interrupt_at(remote, marker)
    with pytest.raises(KeyboardInterrupt):
        rollback.rollback(_cfg(), remote)
    at = remote.index(marker)
    stop_target = f"cd /opt/uqf/releases/{OLD}\n", ".venv/bin/uqs stop rdb1 piggy1"
    restart = remote.index(
        f"cd /opt/uqf/releases/{NEW}\n", ".venv/bin/uqs start --profile essential"
    )
    assert at < restart < remote.index("uqs deploy verify --profile essential")
    assert remote.index(*stop_target) < restart, "the target is stopped first"
    assert not remote.ran(".current.new"), "current never moves"
    # the verify may still be running on the server: the lock is kept (#2979)
    assert not remote.ran("rm -rf /opt/uqf/deploy.lock"), "the lock is kept"
    said = log_text()
    assert "INTERRUPTED" in said and f"release {NEW} restored" in said
    assert f"current still names {NEW}" in said
    assert "deploy.lock is kept: the rollback step was interrupted (Ctrl-C)" in said


@pytest.mark.parametrize(
    "marker",
    [".venv/bin/uqs stop rdb1 hdb1", ".venv/bin/uqs start --profile fx"],  # current's / target's
)
def test_an_interrupted_stop_or_start_is_not_restored_over(log_text, marker):
    """Ctrl-C ends the local ssh, not the stop or start on the server: a
    restore would stop and start the same processes beside it. So none runs,
    the lock is kept, and the log says when the step ends and how to check
    (#2979)."""
    remote = _server()
    _interrupt_at(remote, marker)
    with pytest.raises(KeyboardInterrupt):
        rollback.rollback(_cfg(), remote)
    after = remote.scripts[remote.index(marker) + 1 :]
    assert not any("uqs start" in s or "uqs stop" in s for _, s in after), "nothing restored"
    assert not remote.ran(".current.new")
    assert not remote.ran("rm -rf /opt/uqf/deploy.lock"), "the lock is kept"
    said = log_text()
    assert "rollback NOT restored: not rolled back: the rollback step was interrupted" in said
    assert "pgrep -af 'timeout -k [1]0 '" in said and "rm -r /opt/uqf/deploy.lock" in said


def test_an_interrupted_rollback_whose_restore_fails_says_nothing_runs(log_text):
    remote = _server()
    remote.rules["uqs deploy verify --profile essential"] = _verified(False)
    _interrupt_at(remote, "uqs deploy verify --profile fx")
    with pytest.raises(KeyboardInterrupt):
        rollback.rollback(_cfg(), remote)
    assert remote.ran(f"cd /opt/uqf/releases/{OLD}\n", ".venv/bin/uqs stop rdb1 piggy1")
    assert not remote.ran(".current.new")
    said = log_text()
    assert f"release {NEW} NOT restored" in said and "neither release may be running" in said
    assert f"current still names {NEW}" in said


def test_a_second_interrupt_while_current_is_restored_says_nothing_may_run(log_text):
    remote = _server()
    _interrupt_at(remote, "uqs deploy verify --profile fx", "uqs deploy verify --profile essential")
    with pytest.raises(KeyboardInterrupt):
        rollback.rollback(_cfg(), remote)
    assert not remote.ran(".current.new") and not remote.ran("rm -rf /opt/uqf/deploy.lock")
    said = log_text()
    assert "interrupted again while restoring" in said
    assert f"current still names {NEW}, but neither release may be running" in said


def test_an_interrupt_while_current_moves_leaves_the_verified_target_running(log_text):
    """The target is up and verified: undoing it there would trade a running
    release for a guess. What `current` names is read back and said."""
    remote = _server()
    _interrupt_at(remote, f"ln -sfn releases/{OLD}")
    with pytest.raises(KeyboardInterrupt):
        rollback.rollback(_cfg(), remote)
    assert not remote.ran(".venv/bin/uqs stop rdb1 piggy1"), "the target keeps running"
    assert not remote.ran(".venv/bin/uqs start --profile essential")
    assert not remote.ran("rm -rf /opt/uqf/deploy.lock"), "the move may still be running"
    said = log_text()
    assert f"release {OLD}'s processes are running and verified" in said
    assert f"current names {NEW}" in said, "the fake's readlink still answers NEW"


def test_a_target_that_does_not_verify_is_stopped_by_name_never_by_all():
    """`stop all` would leave the target's startwithall=0 processes and its
    extra ones running beside the restored release (#1040)."""
    remote = _server(target_verifies=False)
    _roll(remote)
    assert not remote.ran(".venv/bin/uqs stop all")
    assert remote.ran(f"cd /opt/uqf/releases/{OLD}\n", ".venv/bin/uqs stop rdb1 piggy1")


def test_a_report_naming_no_processes_stops_its_profile_and_extras():
    remote = _server()
    remote.rules[f"releases/{NEW}/deploy-report.json"] = _done(
        _report("arbitrage", [], OLD, extra=["piggy1"])
    )
    code, _ = _roll(remote)
    assert code == 0 and not remote.ran(".venv/bin/uqs stop all")
    stop = next(s for _, s in remote.scripts if ".venv/bin/uqs stop" in s)
    named = stop.split("uqs stop", 1)[1].split()
    assert {"arbitrage1", "crossarb1", "superbook1", "piggy1"} <= set(named)


def test_a_dry_run_stops_and_starts_nothing():
    remote = _server()
    code, result = _roll(remote, dry_run=True)
    assert code == 0 and result["rollback"] == "planned"
    assert result["stop"] == ["rdb1", "hdb1"]
    assert result["start"] == {"profile": "fx", "extra_processes": ["piggy1"]}
    assert not remote.ran(".venv/bin/uqs stop") and not remote.ran(".venv/bin/uqs start")
    assert not remote.ran(".current.new")


def test_a_dry_run_reads_the_lock_and_takes_nothing():
    """#1902: taking the lock writes on the server, and a dry run promises not to."""
    remote = _server()
    _roll(remote, dry_run=True)
    assert [stage for stage, _ in remote.scripts].count("lock") == 1
    assert not remote.ran("mkdir") and not remote.ran("rm -rf")


def test_a_dry_run_under_a_held_lock_plans_and_warns(log_text):
    remote = _server()
    remote.rules["deploy.lock/owner"] = _done("command=push\nuser=ops\nhost=h\npid=1\nage=5\n")
    code, result = _roll(remote, dry_run=True)
    assert code == 0 and result["rollback"] == "planned"
    assert "another deployment holds" in log_text() and "push" in log_text()


def test_the_command_ends_a_dry_run_with_the_note_on_stderr_after_the_json(monkeypatch):
    from rich.text import Text

    from uqs.cli.common.safety import dry_run_note
    from uqs.cli.deploy import deploy_server

    monkeypatch.setattr(deploy_server, "Remote", lambda *a, **k: _server())
    argv = ["deploy", "rollback", "--ssh", "h", "--dest", "/opt/uqf", "--dry-run"]
    note = Text.from_markup(dry_run_note()).plain
    r = CliRunner().invoke(cli.app, [*argv, "--json"])
    assert r.exit_code == 0, r.output
    doc = json.loads(r.stdout)  # #2125: the one document, the note beside it on stderr
    assert (doc["ok"], doc["rollback"], doc["from"], doc["to"]) == (True, "planned", NEW, OLD)
    assert r.stderr.strip().splitlines()[-1] == note
    text = CliRunner().invoke(cli.app, argv)
    assert text.stdout.startswith(f"would roll back from {NEW} to {OLD}: stop ")
    assert text.stdout.strip().splitlines()[-1] == note


def test_without_a_recorded_predecessor_it_asks_for_to():
    remote = _server(previous=None)
    with pytest.raises(DeployError, match="pass --release RELEASE"):
        _roll(remote)
    assert remote.ran("rm -rf /opt/uqf/deploy.lock"), "a refusal releases the lock"


def test_with_no_current_release_there_is_nothing_to_roll_back():
    with pytest.raises(DeployError, match="no current release"):
        _roll(_server(current=""))


def test_rolling_back_to_the_current_release_is_refused():
    with pytest.raises(DeployError, match="already current"):
        _roll(_server(), to=NEW)


def test_the_cli_refuses_a_to_that_is_not_a_release_id():
    result = CliRunner().invoke(
        cli.app,
        ["deploy", "rollback", "--ssh", "h", "--dest", "/opt/uqf", "--release", "../etc;rm -rf /"],
    )
    assert result.exit_code == 2


BEAT = "date +%s > /opt/uqf/deploy.lock/heartbeat; fi"


def test_a_rollback_and_its_restore_beat_between_steps():
    """#2741: stop, start, verify and restore each run up to their timeouts,
    and the lock's stale_after is one step's worth - so a rollback silent
    across them looked dead, and invited a break-lock mid-run."""
    remote = _server(target_verifies=False)
    assert _roll(remote)[0] == 1
    steps = [
        remote.index(f"cd /opt/uqf/releases/{NEW}\n", ".venv/bin/uqs stop"),
        remote.index(f"cd /opt/uqf/releases/{OLD}\n", ".venv/bin/uqs start --profile fx"),
        remote.index("uqs deploy verify --profile fx"),
        remote.index(f"cd /opt/uqf/releases/{OLD}\n", ".venv/bin/uqs stop"),
        remote.index(f"cd /opt/uqf/releases/{NEW}\n", ".venv/bin/uqs start --profile essential"),
        remote.index("uqs deploy verify --profile essential"),
    ]
    assert steps == sorted(steps)
    for a, b in zip(steps, steps[1:], strict=False):
        assert any(BEAT in s for _, s in remote.scripts[a + 1 : b]), remote.scripts[a][1]


def _accepted(token: str = "t0k") -> dict:
    """An exception a push records when it started its release under
    --override accept-converted-release."""
    return {"override": "accept-converted-release", "reason": "old q", "applied": True,
            "requirement": "kdb+ 4.0", "observed": "unknown",
            "record": {"attempt": token, "release": OLD}}  # fmt: skip


def test_a_release_accepted_under_the_converted_override_is_started_with_its_token():
    """`uqs start` honours the override only for the attempt whose token it is
    given: a rollback to a release a push started under it passes that token, or
    the start is refused (#3179)."""
    from uqs.stack.converted import ATTEMPT_VAR

    remote = _server()
    old = json.loads(_report("fx", ["rdb1"], None, extra=["piggy1"]))
    remote.rules[f"releases/{OLD}/deploy-report.json"] = _done(
        json.dumps({**old, "exceptions": [_accepted()]})
    )
    code, result = _roll(remote)
    assert code == 0, result
    old_start = (f"cd /opt/uqf/releases/{OLD}\n", f"{ATTEMPT_VAR}=t0k ", "uqs start --profile fx")
    assert remote.ran(*old_start)
    assert not remote.ran(f"cd /opt/uqf/releases/{NEW}\n", ATTEMPT_VAR), "only that release's"


def test_push_reads_the_previous_release_as_a_rollback_does():
    """push's stop of the previous release: a report naming no verified
    processes stops its profile resolved, never a bare `uqs stop` - which stops
    everything; its extra processes are stopped too; and its start env carries
    the converted override's token (#3179)."""
    from uqs.deploy.selection import started_by
    from uqs.deploy.stages import Deployment
    from uqs.stack.converted import ATTEMPT_VAR

    report = json.loads(_report("essential", [], None, extra=["piggy1"]))
    report["exceptions"] = [_accepted()]
    remote = FakeRemote({f"releases/{OLD}/deploy-report.json": _done(json.dumps(report))})
    dep = Deployment(make_config(artifact="a", ssh="h", dest="/opt/uqf", profile="essential",
                                 restart=True), remote)  # fmt: skip
    profile, procs, extra, env = previous_release.processes(dep, OLD)
    assert profile == "essential" and extra == ["piggy1"]
    assert procs == [*started_by("essential", []), "piggy1"]
    assert env == {ATTEMPT_VAR: "t0k"}


def test_an_unknown_profile_is_a_failed_stage_not_an_interruption():
    """started_by's refusal is a DeployError: a push files it as the stage that
    failed, and a rollback's stop records it rather than escaping (#3179)."""
    from uqs.deploy.selection import Selection, smoke_args, started_by

    with pytest.raises(DeployError, match="no profile 'nosuch'") as err:
        started_by("nosuch", [])
    assert err.value.stage == "profile"
    with pytest.raises(DeployError, match="no profile 'nosuch'"):
        smoke_args("nosuch", Selection())


def test_the_command_records_a_done_rollback_in_this_machines_history(tmp_path, monkeypatch):
    """#3251 (DEPLOY2-13): a rollback recorded nothing here, so `uqs deploy
    history`, the server's default and `uqs target list` still named the
    release it left."""
    from uqs.cli.deploy import deploy_server
    from uqs.deploy import history, targets

    monkeypatch.setenv(targets.DECLARATION_ENV, str(tmp_path / "deploy_targets.toml"))
    monkeypatch.setenv(history.HISTORY_ENV, str(tmp_path / "deploy_history.json"))
    monkeypatch.setattr(deploy_server, "Remote", lambda *a, **k: _server())
    r = CliRunner().invoke(
        cli.app, ["deploy", "rollback", "--ssh", "h", "--dest", "/opt/uqf", "--yes"]
    )
    assert r.exit_code == 0, r.output
    (entry,) = history.read(tmp_path)
    assert (entry["status"], entry["release"], entry["rolled_back_from"]) == (
        history.ROLLED_BACK, OLD, NEW,
    )  # fmt: skip
    assert history.latest(tmp_path, "h") == entry


@pytest.mark.parametrize(
    ("status", "stage", "said"),
    [("failed", "smoke", "status failed at smoke"), ("running", "start", "status running"),
     (None, None, "status unrecorded")],
)  # fmt: skip
def test_a_release_whose_own_push_did_not_deploy_it_is_not_rolled_back_to(status, stage, said):
    """#3392 (DEPLOY3-5): a release whose push failed its smoke test or HDB
    check, or never finished, was started and made current, skipping the
    gates that push refused it on."""
    remote = _server(previous=None)
    body = {"profile": "fx", "processes": [], "extra_processes": [], "previous_release": None,
            "status": status, "stage": stage}  # fmt: skip
    remote.rules[f"releases/{OLD}/deploy-report.json"] = _done(json.dumps(body))
    with pytest.raises(DeployError, match=f"release {OLD} was never deployed \\({said}"):
        _roll(remote, to=OLD)
    assert not remote.ran(f"ln -sfn releases/{OLD}") and not remote.ran("uqs stop")


class TimesOutAt(FakeRemote):
    """Raises StepTimedOut the first time a script holding `marker` runs."""

    def __init__(self, rules, marker: str):
        super().__init__(rules)
        self.marker = marker

    def run(self, script, timeout, stage, as_login=False):
        if self.marker and self.marker in script:
            self.scripts.append((stage, script))
            self.marker = ""
            raise StepTimedOut(stage, "did not finish")
        return super().run(script, timeout, stage, as_login)


def test_a_start_that_timed_out_is_not_restored_over(log_text):
    """W6: the start may still run on the server, so nothing stops or starts beside it."""
    server = _server()
    remote = TimesOutAt(server.rules, ".venv/bin/uqs start --profile fx")
    with pytest.raises(StepTimedOut):
        _roll(remote)
    assert not remote.ran("uqs start --profile essential"), "no restore over the start"
    assert not remote.ran("rm -rf /opt/uqf/deploy.lock"), "the lock is kept"


def test_a_read_that_timed_out_does_not_keep_the_lock():
    """W15: reading what current names changes nothing, so nothing is in doubt."""
    server = _server()
    remote = TimesOutAt(server.rules, "readlink")
    with pytest.raises(StepTimedOut):
        _roll(remote)
    assert remote.ran("rm -rf /opt/uqf/deploy.lock"), "the lock is released"


def test_rollback_asks_first_and_a_no_stops_nothing(monkeypatch, terminal):
    from uqs.cli.deploy import deploy_server

    remote = _server()
    monkeypatch.setattr(deploy_server, "Remote", lambda *a, **k: remote)
    r = CliRunner().invoke(
        cli.app, ["deploy", "rollback", "--ssh", "h", "--dest", "/opt/uqf"], input="n\n"
    )
    assert r.exit_code == 1, r.output
    assert not [s for _, s in remote.scripts if "uqs stop" in s]


def test_rollback_json_without_yes_is_refused_before_the_server_is_reached(monkeypatch):
    from uqs.cli.deploy import deploy_server

    monkeypatch.setattr(deploy_server, "Remote", lambda *a, **k: _server())
    monkeypatch.setattr("sys.argv", ["uqs", "--json"])  # json_requested reads it
    r = CliRunner().invoke(
        cli.app, ["deploy", "rollback", "--ssh", "h", "--dest", "/opt/uqf", "--json"]
    )
    doc = json.loads(r.stdout)
    assert r.exit_code == 1 and doc["ok"] is False
    assert "--json cannot ask for confirmation: add --yes to roll back" in doc["error"]


def test_a_process_running_another_releases_code_fails_the_verifier(tmp_path):
    """It answers to the right name on the right port: every release shares both."""
    new, old = tmp_path / "releases" / "new", tmp_path / "releases" / "old"

    def says(root):
        def query(expr, _port):
            return {verify.IDENTITY_EXPR: "rdb1", verify.ROOT_EXPR: root}.get(expr, float("nan"))

        return verify.verify({"rdb1": 1}, set(), query, 5, root=new)

    ok, _results, why = says(str(old))
    assert not ok and f"rdb1: runs from {old}, not {new}" in why
    (tmp_path / "current").symlink_to(new)
    assert says(str(new))[0] and says(str(tmp_path / "current"))[0], "its own, however spelled"
    assert says("")[0], "a process that does not know is not judged"
    assert says(pl.Series([], dtype=pl.String))[0], "nor is q's empty string, as kola decodes it"
    new.mkdir(parents=True)
    if (shouted := tmp_path / "Releases" / "NEW").exists():  # a disk that ignores letter case
        assert says(str(shouted))[0], "one directory, in other letters"
