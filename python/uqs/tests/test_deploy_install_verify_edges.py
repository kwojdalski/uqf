"""Deploy install, plan, verify, rollback, status and tunnels at their edges
(#3252): a TorQ nobody named, a verifier that cannot log in or overruns its
deadline, a refused HDB check read as "no HDB", a status that blames every
process alike.

No server is reached: each remote script runs here under bash, every runner
is a stand-in, and every file lives under tmp_path.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path
from typing import Any, cast

import pytest

from uqs.deploy import plan as planmod
from uqs.deploy.artifact import Artifact
from uqs.deploy.config import make_config
from uqs.deploy.preflight import PREFLIGHT
from uqs.deploy.stages import Deployment

TARGET = {"os": "linux", "arch": "x86_64", "python": "3.14"}


# --- DEPLOY-6: torq_mode existing with no TorQ named -----------------------------


def _torq_required(env: dict[str, str], **values: str) -> subprocess.CompletedProcess:
    """PREFLIGHT's "which TorQ" step alone, run here with `env` as the
    server account's environment."""
    start = PREFLIGHT.index("# A release ships no TorQ")
    body = PREFLIGHT[start : PREFLIGHT.index('if [ -n "$torq_launcher" ]')]
    head = "".join(f"{k}={v!r}\n" for k, v in values.items())
    script = head + 'fail() { echo "$*" >&2; exit 1; }\n' + body + "echo ok\n"
    return subprocess.run(
        ["bash", "-c", script], capture_output=True, text=True, check=False,
        env={"PATH": "/usr/bin:/bin", **env},
    )  # fmt: skip


def test_preflight_refuses_an_existing_torq_nobody_named():
    """A release ships no TorQ: with no --torq-home and no TORQHOME on the
    server, the push used to plan "(vendored)" and fail only at start, after
    the old release was stopped."""
    r = _torq_required({}, torq_home="", torq_app_home="", torq_bundled="")
    assert r.returncode == 1
    assert "torq_mode existing names no TorQ: pass --torq-home" in r.stderr


def test_preflight_refuses_an_existing_torq_with_no_starter_pack():
    r = _torq_required({"TORQHOME": "/opt/torq"}, torq_home="", torq_app_home="", torq_bundled="")
    assert r.returncode == 1 and "names no starter pack: pass --torq-app-home" in r.stderr


def test_preflight_takes_the_server_accounts_torqhome():
    env = {"TORQHOME": "/opt/torq", "TORQAPPHOME": "/opt/tfsp"}
    r = _torq_required(env, torq_home="", torq_app_home="", torq_bundled="")
    said = "torqhome=/opt/torq\ntorqapphome=/opt/tfsp\nok\n"
    assert (r.returncode, r.stdout) == (0, said), r.stderr


def test_preflight_looks_for_no_torq_when_it_is_bundled():
    r = _torq_required({}, torq_home="", torq_app_home="", torq_bundled="1")
    assert (r.returncode, r.stdout) == (0, "ok\n"), r.stderr


def test_the_preflight_script_says_whether_torq_is_bundled(tmp_path):
    art = tmp_path / "uqf-x.tar.gz"
    art.write_bytes(b"x")
    cfg = make_config(artifact=str(art), ssh="h", dest="/srv/uqf", profile="essential")
    dep = Deployment(cfg, cast(Any, None), TARGET, "R")
    assert "torq_bundled=''\n" in dep.preflight_script()
    dep.torq_runtime = cast(Any, object())
    assert "torq_bundled=1\n" in dep.preflight_script()


def test_a_dry_run_names_the_servers_torqhome_not_a_vendored_copy(tmp_path):
    art = tmp_path / "uqf-x.tar.gz"
    art.write_bytes(b"x")
    cfg = make_config(artifact=str(art), ssh="h", dest="/srv/uqf", profile="essential")
    dep = Deployment(cfg, cast(Any, None), TARGET, "R")
    dep.q_env = {"QCMD": "/opt/kx/q", "QHOME": "/opt/kx"}
    pkg = Artifact(art, "0" * 64, {"release": "R", "revision": "r", "dirty": False, "files": {},
                                   "target": TARGET, "python": {"wheels": 3}})  # fmt: skip
    text = planmod.plan(cfg, pkg, "R", {"torqhome": "/opt/torq"}, dep)
    assert "TORQHOME=/opt/torq (the server's TORQHOME)" in text
    assert "(vendored)" not in text


# --- DEPLOY-5: the preflight's heartbeat reader is the lock's ---------------------


class LocalRemote:
    """Runs each script with bash here."""

    def __init__(self) -> None:
        self.scripts: list[tuple[str, str]] = []

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        self.scripts.append((stage, script))
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=False)


def _held(dest: Path, heartbeat: str) -> Path:
    d = dest / "deploy.lock"
    d.mkdir(parents=True)
    owner = "2026-10-08T00:00:00+00:00 push OLD by ops@elsewhere pid 1\n"
    (d / "owner").write_text(owner + "command=push\nrelease=OLD\nuser=ops\nhost=elsewhere\npid=1\n")
    (d / "heartbeat").write_text(heartbeat)
    return d


def test_preflight_reads_a_truncated_heartbeat_as_its_files_time(tmp_path):
    """A beat's `date +%s >` caught half-written left an empty heartbeat, which
    preflight read as "last beat unknowns ago"; the lock reads its file's time."""
    lock = _held(tmp_path, "")
    body = PREFLIGHT[PREFLIGHT.index('if [ -d "$lock" ]; then') :]
    out = subprocess.run(
        ["bash", "-c", f"lock={lock}\n" + body], capture_output=True, text=True, check=True
    ).stdout
    assert ", last beat " in out and "s ago" in out and "unknown" not in out


def test_a_lock_whose_age_cannot_be_read_says_so_in_words():
    from uqs.deploy.lock import describe

    said = describe({"command": "push", "release": "OLD", "user": "ops", "host": "h",
                     "pid": "1", "age": "unknown"})  # fmt: skip
    assert said.endswith("last beat at an unknown time") and "unknowns" not in said
    assert describe({"age": "42"}).endswith("last beat 42s ago")


# --- DEPLOY-8: fix-hdb and break-lock record what they did -------------------------


def _server(dest: Path, **overrides: Any):
    from uqs.deploy.server import Server

    cfg = make_config(artifact="", ssh="uqf-server", dest=str(dest), profile="essential",
                      **overrides)  # fmt: skip
    return Server(cfg, cast(Any, LocalRemote()), release="20261008T120000Z-0123456789ab")


def test_take_lock_says_whether_it_broke_one(tmp_path):
    assert _server(tmp_path / "free", break_lock="r").take_lock() is False
    dest = tmp_path / "stale"
    lock = _held(dest, "1\n")  # last beat in 1970
    assert lock.is_dir()
    assert _server(dest, break_lock="the holder died").take_lock() is True


def test_an_override_that_did_nothing_is_recorded_as_not_applied():
    from uqs.deploy import overrides

    cfg = make_config(artifact="", ssh="h", dest="/srv/uqf", profile="essential",
                      fix_hdb="r", break_lock="r")  # fmt: skip
    exceptions = overrides.for_flags(cfg, dirty=False)
    overrides.settle(exceptions, overrides.BREAK_LOCK, False, "the lock was free")
    overrides.settle(exceptions, overrides.FIX_HDB, True, "missing tables or columns filled")
    by = {e["override"]: e for e in exceptions}
    assert (by["break-lock"]["applied"], by["break-lock"]["observed"]) == (
        False, "the lock was free")  # fmt: skip
    assert by["fix-hdb"]["applied"] is True


# --- DEPLOY2-5 / DEPLOY-20: the release's data check ------------------------------


class CheckRemote:
    """Answers `uqs data check` with `stdout` and `rc`; records every script."""

    def __init__(self, stdout: str, rc: int = 0) -> None:
        self.stdout, self.rc = stdout, rc
        self.scripts: list[str] = []

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        self.scripts.append(script)
        return subprocess.CompletedProcess([], self.rc, stdout=self.stdout, stderr="ERROR ...\n")


def test_a_refused_data_check_is_not_read_as_no_hdb():
    from uqs.deploy import hdb
    from uqs.deploy.config import DeployError

    said = '{"ok": false, "error": "hdb layout: 2026.11.30/quote cannot be loaded whole"}\n'
    dep = Deployment(make_config(artifact="", ssh="h", dest="/srv/uqf", profile="essential"),
                     cast(Any, CheckRemote(said, rc=1)))  # fmt: skip
    with pytest.raises(DeployError, match=r"data check refused \(exit 1\): hdb layout: "):
        hdb.check(dep, "/srv/uqf/releases/r")


def test_the_fix_hdb_fill_is_fenced_by_the_lock():
    """#2978: every write a push makes beside the running stack starts by
    checking this run still holds deploy.lock - the HDB fill too."""
    from uqs.deploy import hdb
    from uqs.deploy.lock import LOST_MARKER, LockLost

    remote = CheckRemote(f"{LOST_MARKER} 2026-10-08 push OTHER by ops@h pid 2\n", rc=75)
    cfg = make_config(artifact="", ssh="h", dest="/srv/uqf", profile="essential", fix_hdb="r")
    dep = Deployment(cfg, cast(Any, remote))
    dep.locker.owner = "this run"
    with pytest.raises(LockLost, match="held by 2026-10-08 push OTHER"):
        hdb._check(dep, "/srv/uqf/releases/r", fix=True)
    assert "deploy.lock/owner" in remote.scripts[0]
    remote.stdout, remote.rc = '{"ok": true, "present": false}\n', 0  # a read needs no fence
    hdb._check(dep, "/srv/uqf/releases/r", fix=False)
    assert "deploy.lock/owner" not in remote.scripts[-1]


# --- DEPLOY-21: a timed-out cleanup keeps no lock ---------------------------------


def test_a_cleanup_that_timed_out_after_a_push_leaves_nothing_in_doubt():
    from uqs.deploy.remote import StepTimedOut

    class Slow:
        def run(self, script, timeout, stage, as_login=False):
            if stage == "cleanup":
                raise StepTimedOut(stage, "rm -rf staging/R was slow")
            return subprocess.CompletedProcess([], 0, "", "")

    dep = Deployment(make_config(artifact="", ssh="h", dest="/srv/uqf", profile="essential"),
                     cast(Any, Slow()), None, "R")  # fmt: skip
    dep.locker.owner = "this run"
    dep.discard_staging("R")
    assert dep.locker.in_doubt is None


# --- DEPLOY2-7 / DEPLOY2-10: verify's deadline and a refused login ---------------


def test_verify_stops_at_its_deadline_not_a_whole_pass_after_it():
    """Each hung process costs its query timeout; checked only between passes,
    30 of them overran a 180s deadline by minutes, past the server's kill."""
    from uqs.deploy import verify

    now = [0.0]

    def query(expr: str, port: int) -> object:
        now[0] += 5.0  # accepted TCP, never answered: kola's timeout
        raise TimeoutError("timed out")

    procs = {f"p{i}": 15000 + i for i in range(30)}
    ok, results, why = verify.verify(procs, set(), query, 180, clock=lambda: now[0],
                                     sleep=lambda s: now.__setitem__(0, now[0] + s))  # fmt: skip
    assert not ok and why.startswith("no answer within 180s")
    assert now[0] <= 180 + 5, f"returned after {now[0]:.0f}s"


def test_a_process_refusing_the_login_fails_at_once_by_name():
    from uqs.deploy import verify

    class KolaAuthError(Exception):
        """kola's own, by its name."""

    now = [0.0]

    def query(expr: str, port: int) -> object:
        now[0] += 0.01
        raise KolaAuthError("access")

    ok, results, why = verify.verify({"rdb1": 15002}, {"rdb1"}, query, 180, clock=lambda: now[0],
                                     sleep=lambda s: now.__setitem__(0, now[0] + s))  # fmt: skip
    assert not ok and now[0] < 1, "never waited out"
    assert why == f"checks failed on rdb1: {verify.AUTH_REFUSED}"


# --- DEPLOY-11: a comma list of profiles ------------------------------------------


def test_push_takes_a_comma_list_of_profiles_as_start_and_check_do():
    from uqs.deploy.config import DeployError

    cfg = make_config(artifact="", ssh="h", dest="/srv/uqf", profile="essential,feed")
    assert cfg.profile == "essential,feed"
    for bad in ("essential,", ",feed", "essential,,feed", "Essential"):
        with pytest.raises(DeployError, match="is not a profile name"):
            make_config(artifact="", ssh="h", dest="/srv/uqf", profile=bad)


# --- DEPLOY-14: a symlinked secrets.env --------------------------------------------


def _secrets_check(tmp_path: Path) -> str:
    """prepare's secrets.env permission check, as its script spells it."""
    dep = Deployment(make_config(artifact="", ssh="h", dest=str(tmp_path), profile="essential"),
                     cast(Any, None))  # fmt: skip
    python = {"wheel_dir": "w", "requirements": "r.txt", "app_wheel": "a.whl"}
    pkg = cast(Any, type("P", (), {"manifest": {"python": python}})())
    captured: list[str] = []
    setattr(dep, "run", lambda stage, what, *lines, **kw: captured.extend(lines) or "")  # noqa: B010
    dep.prepare(str(tmp_path / "r"), pkg)
    start = next(i for i, ln in enumerate(captured) if "-perm /077" in ln)
    return "\n".join(captured[start : start + 3])


def test_the_secrets_check_follows_a_symlink_to_its_file(tmp_path):
    check = _secrets_check(tmp_path)
    assert "find -L " in check
    gnu = subprocess.run(["find", "/", "-maxdepth", "0", "-perm", "/077"],
                         capture_output=True, check=False).returncode == 0  # fmt: skip
    if not gnu:
        pytest.skip("this find has no -perm /MODE (GNU findutils' form, as the server's)")
    secrets = tmp_path / "shared" / "config" / "secrets.env"
    secrets.parent.mkdir(parents=True)
    target = tmp_path / "vault.env"
    target.write_text("export K=v\n")
    target.chmod(0o600)
    secrets.symlink_to(target)
    r = subprocess.run(["bash", "-c", check + "\necho ok"], capture_output=True, text=True,
                       check=False)  # fmt: skip
    assert (r.returncode, r.stdout) == (0, "ok\n"), r.stderr


# --- DEPLOY2-20: a verifier that crashed says why ----------------------------------


def test_a_verifier_that_printed_no_result_says_what_it_printed():
    class Crashed:
        def run(self, script, timeout, stage, as_login=False):
            said = "Traceback ...\nModuleNotFoundError: No module named 'kola'\n"
            return subprocess.CompletedProcess([], 1, stdout="", stderr=said)

    dep = Deployment(make_config(artifact="", ssh="h", dest="/srv/uqf", profile="essential"),
                     cast(Any, Crashed()))  # fmt: skip
    result = dep.verify("/srv/uqf/releases/r")
    assert result["passed"] is False
    assert result["reason"].startswith("the verifier printed no result: ")
    assert "No module named 'kola'" in result["reason"]


# --- DEPLOY2-4 / DEPLOY2-16: deploy status -----------------------------------------


def _status(health: dict) -> dict:
    return {"ssh": "prod", "dest": "/srv/uqf", "lock": {"held": False, "owner": None},
            "current": None, "previous": None, "releases": {"kept": 1, "others": 0},
            "last_deployment": None, "health": health}  # fmt: skip


def test_status_names_a_process_that_answered_and_failed_with_why():
    from uqs.deploy import status

    processes = [
        {"process": "rdb1", "ok": False, "error": "pipeline process: ETL check not ok"},
        {"process": "hdb1", "ok": False, "error": "no answer: TimeoutError"},
        {"process": "gw1", "ok": True, "error": ""},
    ]
    text = status.render(_status({"checked": True, "passed": False, "reason": "x",
                                  "processes": processes, "failing_jobs": []}))  # fmt: skip
    assert "not answering: hdb1\n" in text
    assert "failing: rdb1: pipeline process: ETL check not ok" in text
    assert "not answering: rdb1" not in text and "gw1" not in text


def test_status_shows_the_release_pushed_last_not_the_one_built_last():
    """A later-built artifact whose push failed, then a successful push of an
    earlier-built one: the release ids sort the failure last."""
    import json

    from uqs.deploy import status

    a = "20261201T100000Z-aaaaaaaaaaaa"  # built first, pushed second: deployed
    b = "20261201T100500Z-bbbbbbbbbbbb"  # built second, pushed first: failed
    reports = {
        a: {"status": "deployed", "stage": "done", "profile": "essential"},
        b: {"status": "failed", "stage": "smoke", "error": "boom", "profile": "essential"},
    }

    class Fake:
        def run(self, script, timeout, stage, as_login=False):
            out = ""
            if "pushed=" in script:
                out = f"current={a}\nrelease={a}\npushed={a} 2000\nrelease={b}\npushed={b} 1000\n"
            elif "deploy-report.json" in script and "cat " in script:
                out = json.dumps(reports[a if a in script else b])
            return subprocess.CompletedProcess([], 0, out, "")

    cfg = make_config(artifact="", ssh="prod", dest="/srv/uqf", profile="essential")
    got = status.status(cfg, cast(Any, Fake()), health=False)
    assert got["last_deployment"]["release"] == a
    assert got["last_deployment"]["status"] == "deployed"


def test_the_status_facts_script_stamps_each_release_by_its_report(tmp_path):
    from uqs.deploy import status
    from uqs.deploy.config import REPORT

    releases = tmp_path / "releases"
    for name in ("r1", "r2"):
        (releases / name).mkdir(parents=True)
    (releases / "r1" / REPORT).write_text("{}")
    os.utime(releases / "r1" / REPORT, (5000, 5000))
    os.utime(releases / "r2", (4000, 4000))
    script = status._FACTS.format(current=tmp_path / "current", releases=releases,
                                  lock=tmp_path / "deploy.lock", report=REPORT)  # fmt: skip
    out = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True).stdout
    assert "pushed=r1 5000\n" in out and "pushed=r2 4000\n" in out


# --- DEPLOY2-1 / DEPLOY2-6 / DEPLOY2-9 / DEPLOY2-14: refusals that say the right thing


def test_a_bundled_python_refusal_names_the_key_a_target_spells(tmp_path):
    from uqs.deploy import bundled
    from uqs.deploy.config import DeployError
    from uqs.deploy.target_keys import RENAMED

    art = tmp_path / "uqf-x.tar.gz"
    art.write_bytes(b"")
    pkg = Artifact(art, "0" * 64, {"python": {}, "target": {}})
    with pytest.raises(DeployError, match="needs python_component: ") as caught:
        bundled._carried(pkg)
    assert "python_runtime" not in str(caught.value)
    assert RENAMED.get("python_runtime") == "python_component"


def test_a_usage_refusal_from_a_current_release_is_not_called_too_old():
    from uqs.deploy import control, tunnel
    from uqs.paths import UqsError

    said = "ERROR --runtime 'nosuch' is not a runtime - choose one of: uqf, crypto\n"

    def runner(argv, **_kw):
        return subprocess.CompletedProcess(argv, tunnel.USAGE_ERROR, "", said)

    r = control.Remote("prod", "deploy@prod", "/srv/uqf")
    with pytest.raises(UqsError, match="could not list its processes .*is not a runtime") as caught:
        tunnel.remote_processes(r, "nosuch", None, runner)
    assert "before #1882" not in str(caught.value)


def test_a_tracked_file_deleted_from_the_tree_is_refused_before_any_wheel(tmp_path):
    from uqs.deploy import build_checks
    from uqs.deploy.artifact import ReleaseError

    root = tmp_path / "repo"
    (root / "src").mkdir(parents=True)
    (root / "src" / "a.q").write_text("a:1\n")
    # --python is checked against requires-python's floor first (#3396 CLIB3-8)
    (root / "python" / "uqs").mkdir(parents=True)
    (root / "python" / "uqs" / "pyproject.toml").write_text('requires-python = ">=3.14"\n')

    def runner(argv, **_kw):
        out = {"status": " D src/b.q\n", "rev-parse": "0" * 40 + "\n",
               "ls-files": "src/a.q\0src/b.q\0"}  # fmt: skip
        key = next((k for k in out if k in argv), None)
        return subprocess.CompletedProcess(argv, 0, out.get(key or "", ""), "")

    with pytest.raises(ReleaseError, match=r"deleted from the working tree: src/b.q - commit"):
        build_checks.checked(root, "uqf", (), allow_dirty=True, python="3.14", runner=runner)


def test_adopting_a_pushed_release_elsewhere_never_suggests_a_copy():
    from uqs.deploy import adopt

    s = adopt.Survey(dest="/srv/uqf", current=None, release_dir="/home/ops/uqf-rel", exists=True,
                     dest_real="/srv/uqf",
                     is_uqf=True, pushed=True, env_file="/home/ops/uqf-rel/deploy.env",
                     env_source="deploy.env")  # fmt: skip
    said = " ".join(adopt.problems(s))
    assert "would break if moved or copied" in said and "copy it" not in said


# --- DEPLOY-16 / DEPLOY2-12 / RACES-14: the tunnel check record --------------------


def _rec(at: str, release: str, ssh: str = "deploy@prod-ldn") -> dict:
    return {"rdb1": {"at": at, "reported_process": "rdb1", "remote_port": 6011,
                     "local_port": 16011, "release": release, "ssh": ssh}}  # fmt: skip


def test_the_check_record_keeps_the_newest_check_not_the_last_to_finish(tmp_path, monkeypatch):
    from uqs.deploy import tunnel_record

    monkeypatch.setenv(tunnel_record.CHECKS_ENV, str(tmp_path / "tunnel_checks.json"))
    tunnel_record.record_checks(tmp_path, "prod", _rec("2026-12-06T10:00:30+00:00", "r-new"))
    tunnel_record.record_checks(
        tmp_path, "prod", _rec("2026-12-06T10:00:00+00:00", "r-old")
    )  # ends later
    assert tunnel_record.read_checks(tmp_path)["prod"]["rdb1"]["release"] == "r-new"
    tunnel_record.record_checks(tmp_path, "prod", _rec("2026-12-06T11:00:00+00:00", "r-next"))
    assert tunnel_record.read_checks(tmp_path)["prod"]["rdb1"]["release"] == "r-next"


def test_a_target_name_reused_for_another_server_inherits_no_verified_check():
    from datetime import UTC, datetime

    from uqs.deploy import tunnel_plan as tp

    now = datetime.now(UTC)
    declared = [tp.Declared("rdb1", "rdb", 6011)]
    p = tp.plan("prod", "deploy@prod-nyc", 10, declared, offset=10000)
    checks = _rec(now.isoformat(), "r1", ssh="deploy@prod-ldn")
    doc = tp.annotate(p, checks, listening=lambda _: False, now=now)
    assert (doc["mappings"][0]["state"], doc["mappings"][0]["last_success"]) == ("unverified", None)
    same = tp.plan("prod", "deploy@prod-ldn", 10, declared, offset=10000)
    doc = tp.annotate(same, checks, listening=lambda _: False, now=now)
    assert doc["mappings"][0]["state"] == "verified"


def test_inspection_mode_is_judged_by_the_server_not_only_the_name(tmp_path, monkeypatch):
    from uqs.deploy import control, tunnel_plan

    monkeypatch.delenv("UQS_DEPLOY_HISTORY", raising=False)
    decl = tmp_path / "deploy_targets.toml"
    decl.write_text(
        '[targets.prod]\nssh = "deploy@srvhost"\ndest = "/srv/uqf"\ninspection = true\n'
    )
    monkeypatch.setenv("UQS_DEPLOY_TARGETS", str(decl))
    other = control.Remote("srvhost-by-history", "deploy@srvhost", "/srv/uqf")
    assert tunnel_plan.is_inspection(other, tmp_path) is True
    elsewhere = control.Remote("lab", "deploy@labhost", "/srv/uqf")
    assert tunnel_plan.is_inspection(elsewhere, tmp_path) is False


# --- DEPLOY2-8 / DEPLOY2-13: rollback -----------------------------------------------


def test_a_rollback_records_the_release_it_left_in_the_targets_report():
    """It recorded nothing: status still named the target's own predecessor as
    previous, prune could delete the release rolled back from, and a second
    rollback went further back instead of returning to it."""
    import json

    from test_deploy_rollback import NEW, OLD, _roll, _server

    remote = _server()
    code, result = _roll(remote)
    assert code == 0 and result["current"] == OLD
    i = remote.index(f"/opt/uqf/releases/{OLD}/deploy-report.json.new <<'DEPLOYREPORT'")
    assert i < remote.index(f"ln -sfn releases/{OLD}"), "before current moves (#3 of the flow hunt)"
    script = remote.scripts[i][1]
    body = json.loads(script.split("<<'DEPLOYREPORT'\n", 1)[1].split("\nDEPLOYREPORT", 1)[0])
    assert body["previous_release"] == NEW and body["rolled_back_from"] == NEW
    assert body["profile"] == "fx" and body["processes"] == [{"process": "rdb1"}]
    assert "start_env" not in body


def test_rollback_reads_what_a_start_ran_as_a_push_does():
    from uqs.deploy import report as deploy_report
    from uqs.deploy import rollback

    for data in (
        {"profile": "essential", "processes": [{"process": "rdb1"}], "extra_processes": ["p1"]},
        {"profile": "essential", "processes": [], "extra_processes": []},
    ):
        assert rollback._started(data) == deploy_report.started(data)


def test_a_process_the_deadline_never_reached_is_not_called_silent():
    """#3322: two hung processes spend a 10s deadline; the two after them were
    never asked, and are named as not checked, not as "no answer"."""
    from uqs.deploy import status, verify

    now = [0.0]
    asked = []

    def query(expr: str, port: int) -> object:
        name = {1: "a_hung", 2: "b_hung", 3: "c_ok", 4: "d_ok"}[port]
        asked.append(name)
        now[0] += 5.0
        raise TimeoutError("timed out")

    procs = {"a_hung": 1, "b_hung": 2, "c_ok": 3, "d_ok": 4}
    ok, results, why = verify.verify(procs, set(), query, 10, clock=lambda: now[0],
                                     sleep=lambda s: now.__setitem__(0, now[0] + s))  # fmt: skip
    assert not ok and sorted(set(asked)) == ["a_hung", "b_hung"]
    assert why == (
        "no answer within 10s from a_hung, b_hung; "
        "not checked, the deadline ran out first (spent on a_hung, b_hung): c_ok, d_ok"
    )
    assert [r.error for r in results][2:] == [verify.UNREACHED] * 2
    health = {"checked": True, "passed": False, "reason": why, "failing_jobs": [],
              "processes": [{"process": r.process, "ok": r.ok, "error": r.error}
                            for r in results]}  # fmt: skip
    text = status.render({"ssh": "h", "dest": "/d", "lock": {"held": False}, "current": None,
                          "previous": None, "releases": {"kept": 0, "others": 0},
                          "last_deployment": None, "health": health})  # fmt: skip
    assert "not answering: a_hung, b_hung" in text
    assert "not checked (deadline spent): c_ok, d_ok" in text


@pytest.mark.parametrize("printed", ["[1]\nOK_MARKER_X\n", "5\nx\n"])
def test_a_verifier_that_printed_json_that_is_not_an_object_fails_cleanly(printed):
    """W14: `[1]` or `5` is no result: not an AttributeError."""

    class Odd:
        def run(self, script, timeout, stage, as_login=False):
            return subprocess.CompletedProcess([], 0, stdout=printed, stderr="")

    dep = Deployment(make_config(artifact="", ssh="h", dest="/srv/uqf", profile="essential"),
                     cast(Any, Odd()))  # fmt: skip
    result = dep.verify("/srv/uqf/releases/r")
    assert result["passed"] is False
    assert result["reason"].startswith("the verifier printed no result: ")
