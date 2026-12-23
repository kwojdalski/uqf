"""uqs deploy status (#868): what a server runs, read from what its pushes
recorded - and read-only: it never takes the lock or changes a file. ssh is a
fake that records every script, as in test_deploy.py.
"""

from __future__ import annotations

import hashlib
import json
import re
import subprocess

from typer.testing import CliRunner

from uqs import cli
from uqs.deploy import status, verify
from uqs.deploy.config import make_config

NEW = "20261008T120000Z-0123456789ab"
OLD = "20261007T120000Z-ba9876543210"
OLDEST = "20261006T120000Z-cccccccccccc"
FAILED = "20261008T130000Z-dddddddddddd"


def _done(stdout: str = "", rc: int = 0) -> subprocess.CompletedProcess:
    return subprocess.CompletedProcess([], rc, stdout=stdout, stderr="")


def _facts(current: str | None, releases: list[str], lock_owner: str | None = None) -> str:
    lines = [f"current={current}"] if current else []
    lines += [f"release={r}" for r in releases]
    if lock_owner is not None:
        lines += ["lock=held", f"lock_owner={lock_owner}"]
    return "\n".join(lines) + "\n"


def _report(status_: str = "deployed", previous: str | None = OLD, **kw) -> str:
    return json.dumps(
        {
            "release": NEW,
            "profile": "essential",
            "processes": [{"process": "rdb1"}],
            "extra_processes": ["piggy1"],
            "previous_release": previous,
            "status": status_,
            "stage": kw.get("stage", ""),
            "error": kw.get("error", ""),
            "rollback": kw.get("rollback", "not needed"),
            "live": False,
        }
    )


def _manifest(rev: str, **kw) -> str:
    return json.dumps(
        {
            "release": "x",
            "revision": rev,
            "dirty": kw.get("dirty", False),
            "created_at": "2026-10-08T12:00:00+00:00",
            "target": {"os": "linux", "q": kw.get("q")},
            "runtime": "uqf",
            "bundles": {"fx": {"version": "1"}},
        }
    )


def _verified(passed: bool) -> subprocess.CompletedProcess:
    procs = [{"process": "rdb1", "ok": True}, {"process": "piggy1", "ok": passed}]
    body = {
        "passed": passed,
        "reason": "" if passed else "piggy1 did not answer",
        "processes": procs,
    }
    marker = verify.OK_MARKER if passed else verify.FAILED_MARKER
    return _done(json.dumps(body) + "\n" + marker + "\n", rc=0 if passed else 1)


class FakeRemote:
    """Answers each script by the first rule whose marker it contains."""

    def __init__(self, rules: dict[str, subprocess.CompletedProcess]):
        self.rules = rules
        self.scripts: list[str] = []

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        self.scripts.append(script)
        for marker, result in self.rules.items():
            if marker in script:
                return result
        return _done()

    def put(self, *a, **kw) -> None:
        raise AssertionError("status copies nothing to the server")


def _server(*, facts: str | None = None, health=True, failing="{}", **extra):
    rules = {
        "lock_owner=": _done(facts or _facts(NEW, [OLDEST, OLD, NEW])),
        f"releases/{NEW}/deploy-report.json": _done(_report()),
        f"releases/{OLD}/deploy-report.json": _done(_report(previous=None)),
        f"releases/{NEW}/RELEASE_MANIFEST.json": _done(_manifest("a" * 40, q="4.0")),
        f"releases/{OLD}/RELEASE_MANIFEST.json": _done(_manifest("b" * 40, dirty=True)),
        "uqs deploy verify --profile essential": _verified(health),
        "stream_health.read": _done(failing + "\n"),
    }
    return FakeRemote({**extra, **rules})


def _cfg():
    return make_config(artifact="", ssh="uqf-server", dest="/opt/uqf", profile="unused")


def test_it_reports_current_previous_and_how_many_others_are_kept():
    s = status.status(_cfg(), _server())
    assert s["format"] == status.FORMAT
    cur, prev = s["current"], s["previous"]
    assert (cur["release"], cur["revision"], cur["dirty"], cur["q"]) == (
        NEW,
        "a" * 40,
        False,
        "4.0",
    )
    assert cur["bundles"] == {"fx": {"version": "1"}} and cur["runtime"] == "uqf"
    assert (prev["release"], prev["dirty"]) == (OLD, True)
    assert s["releases"] == {"kept": 3, "others": 1, "names": [OLDEST, OLD, NEW]}
    assert s["lock"] == {"held": False, "owner": None}


def test_the_json_keys_are_the_documented_ones():
    """--json is for scripts: a renamed or removed key must bump FORMAT."""
    s = status.status(_cfg(), _server())
    assert set(s) == {
        "format", "ssh", "dest", "current", "previous", "releases",
        "last_deployment", "health", "lock",
    }  # fmt: skip
    assert set(s["health"]) == {"checked", "ok", "passed", "reason", "processes", "failing_jobs"}
    json.dumps(s)  # and all of it serialises


def test_it_never_takes_the_lock_or_changes_anything():
    remote = _server()
    status.status(_cfg(), remote)
    for script in remote.scripts:
        for writes in ("mkdir", "rm ", "ln -s", " > ", "mv ", "uqs start", "uqs stop"):
            assert writes not in script, f"status ran {writes!r}:\n{script}"


def test_health_runs_currents_own_verifier_with_its_extra_processes():
    remote = _server(health=False)
    s = status.status(_cfg(), remote)
    h = s["health"]
    assert h["checked"] and not h["passed"] and h["reason"] == "piggy1 did not answer"
    check = next(sc for sc in remote.scripts if "uqs deploy verify" in sc)
    assert f"cd /opt/uqf/releases/{NEW}\n" in check and "piggy1" in check
    assert "--verify-timeout 180" in check, "the verifier gets the configured deadline"
    assert "--deadline 180" in check, "as an older release spells it"


def test_the_health_timeout_is_the_verifiers_deadline():
    """`--health-timeout` reaches the verifier, so a dead process costs
    seconds, not a push's three-minute readiness wait."""
    remote = _server()
    cfg = make_config(
        artifact="", ssh="uqf-server", dest="/opt/uqf", profile="unused", verify_timeout=7
    )
    status.status(cfg, remote)
    check = next(sc for sc in remote.scripts if "uqs deploy verify" in sc)
    assert "--verify-timeout 7" in check and "--deadline 7" in check


def test_failing_streaming_jobs_are_named():
    failing = json.dumps(
        {
            "fx_positions": {"process": "fx_positions", "failing": True, "failed": 3},
            "vectorize": {"process": "vectorize", "failing": False},
        }
    )
    s = status.status(_cfg(), _server(failing=failing))
    assert s["health"]["failing_jobs"] == ["fx_positions"]
    assert "batches failing: fx_positions" in status.render(s)


def test_a_release_from_before_stream_health_says_it_cannot_tell():
    s = status.status(_cfg(), _server(failing="null"))
    assert s["health"]["failing_jobs"] is None
    assert "cannot report them" in status.render(s)


def test_the_last_deployment_is_the_newest_release_even_when_it_failed():
    """A failed push keeps its release directory and never becomes current."""
    remote = _server(
        facts=_facts(NEW, [OLD, NEW, FAILED]),
        **{
            f"releases/{FAILED}/deploy-report.json": _done(
                _report(
                    "failed",
                    stage="verify",
                    error="rdb1 never answered",
                    rollback="restarted and verified release " + OLD,
                )  # fmt: skip
            )
        },
    )
    s = status.status(_cfg(), remote)
    assert s["current"]["release"] == NEW
    last = s["last_deployment"]
    assert (last["release"], last["status"], last["stage"]) == (FAILED, "failed", "verify")
    text = status.render(s)
    assert f"{FAILED}: failed at verify" in text and "rdb1 never answered" in text


def test_a_push_that_failed_before_writing_its_report():
    remote = _server(facts=_facts(NEW, [NEW, FAILED]))
    s = status.status(_cfg(), remote)
    assert s["last_deployment"] == {"release": FAILED, "report": False}


def test_a_held_lock_and_its_owner_are_reported():
    owner = "2026-10-08T13:00:00+00:00 release-pending"
    s = status.status(_cfg(), _server(facts=_facts(NEW, [OLD, NEW], lock_owner=owner)))
    assert s["lock"] == {"held": True, "owner": owner}
    assert status.render(s).splitlines()[1] == f"  LOCK      held: {owner}"


def test_a_server_with_nothing_deployed():
    s = status.status(_cfg(), _server(facts=_facts(None, [])))
    assert s["current"] is None and s["last_deployment"] is None
    assert s["health"] == {"checked": False, "reason": "no current release"}
    assert "current   none" in status.render(s)


def test_no_health_skips_the_verifier():
    remote = _server()
    s = status.status(_cfg(), remote, health=False)
    assert s["health"]["checked"] is False
    assert not any("uqs deploy verify" in sc for sc in remote.scripts)


def test_the_cli_is_registered():
    result = CliRunner().invoke(cli.app, ["deploy", "status", "--help"])
    plain = re.sub(r"\x1b\[[0-9;]*m", "", result.output)  # CI renders help in colour
    assert result.exit_code == 0 and "--json" in plain


def test_the_cli_prints_json_and_exits_1_only_when_health_fails(monkeypatch):
    """The exit code is for scripts: 0 healthy (or not checked), 1 failing."""
    from uqs.cli.deploy import deploy_server

    args = ["deploy", "status", "--ssh", "uqf-server", "--dest", "/opt/uqf", "--json"]
    for healthy, code in ((True, 0), (False, 1)):
        monkeypatch.setattr(deploy_server, "Remote", lambda *a, h=healthy, **kw: _server(health=h))
        result = CliRunner().invoke(cli.app, args)
        assert result.exit_code == code, result.output
        assert json.loads(result.output)["health"]["passed"] is healthy
    result = CliRunner().invoke(cli.app, [*args[:-1], "--no-health"])
    assert result.exit_code == 0 and "health    not checked: --no-health" in result.output


def test_a_release_file_edited_in_place_is_listed_and_in_the_json(tmp_path):
    """The files are hashed on the server against the manifest (#3129): this runs
    the real script over a real release directory."""
    release = tmp_path / "releases" / NEW
    release.mkdir(parents=True)
    texts = {"src/a.q": "a:1\n", "src/b.q": "b:2\n", "deploy.env": "X=1\n"}
    for name, text in texts.items():
        (release / name).parent.mkdir(parents=True, exist_ok=True)
        (release / name).write_text(text)
    manifest = json.loads(_manifest("a" * 40))
    manifest["files"] = {n: hashlib.sha256(t.encode()).hexdigest() for n, t in texts.items()}
    (release / "src" / "b.q").write_text("b:3 / hand edit\n")

    class Local(FakeRemote):
        def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
            if "UQS_MANIFEST_EOF" in script:
                self.scripts.append(script)
                return subprocess.run(
                    ["bash", "-c", script], capture_output=True, text=True, check=False
                )
            return super().run(script, timeout, stage, as_login)

    cfg = make_config(artifact="", ssh="uqf-server", dest=str(tmp_path), profile="unused")
    remote = Local(
        {
            "lock_owner=": _done(_facts(NEW, [NEW])),
            f"releases/{NEW}/deploy-report.json": _done(_report(previous=None)),
            f"releases/{NEW}/RELEASE_MANIFEST.json": _done(json.dumps(manifest)),
            "uqs deploy verify --profile essential": _verified(True),
            "stream_health.read": _done("{}\n"),
        }
    )
    s = status.status(cfg, remote)
    assert s["current"]["modified_files"] == ["src/b.q"]
    assert "EDITED    1 file(s) of current differ from its manifest:" in status.render(s)
    assert "src/b.q" in status.render(s)
    json.dumps(s)
    clean = json.loads(_manifest("a" * 40))
    clean["files"] = {"deploy.env": manifest["files"]["deploy.env"]}
    remote.rules[f"releases/{NEW}/RELEASE_MANIFEST.json"] = _done(json.dumps(clean))
    assert status.status(cfg, remote)["current"]["modified_files"] == []


def test_a_shared_config_file_prepare_linked_is_not_an_edit(tmp_path):
    """prepare replaces a SHARED_CONFIG file with a link to shared/config/: the
    site's own file, never an edit of the release (#3179). The same file edited in
    place, not linked, still is."""
    from uqs.deploy.config import SHARED_CONFIG

    release = tmp_path / "releases" / NEW
    name = SHARED_CONFIG[1]
    shipped = release / name
    shipped.parent.mkdir(parents=True)
    shipped.write_text("source,transport\nshipped,odbc\n")
    files = {name: hashlib.sha256(shipped.read_bytes()).hexdigest()}
    site = tmp_path / "shared" / "config" / name
    site.parent.mkdir(parents=True)
    site.write_text("source,transport\nsite_own,odbc\n")
    shipped.unlink()
    shipped.symlink_to(site)

    class Local:
        def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
            return subprocess.run(["bash", "-c", script], capture_output=True, text=True)

        def put(self, local, remote_path: str, timeout: int, stage: str) -> None:
            raise AssertionError("status copies nothing")

    from uqs.deploy.stages import Deployment

    cfg = make_config(artifact="", ssh="uqf-server", dest=str(tmp_path), profile="unused")
    dep = Deployment(cfg, Local())
    assert status.modified_files(dep, NEW, files) == []
    shipped.unlink()
    shipped.write_text("source,transport\nhand_edit,odbc\n")
    assert status.modified_files(dep, NEW, files) == [name]


def test_a_current_that_names_a_missing_release_is_unverifiable_and_exits_1(monkeypatch):
    """#3322: `current` dangling (its release removed by hand) used to read
    `ok` and exit 0, blaming a missing report for a missing release."""
    from uqs.cli.deploy import deploy_server

    facts = _facts(FAILED, [OLD, NEW])
    s = status.status(_cfg(), _server(facts=facts))
    assert s["health"] == {
        "checked": False,
        "ok": False,
        "reason": f"current names release {FAILED}, which is not on the server",
    }
    assert f"health    UNVERIFIABLE: current names release {FAILED}" in status.render(s)
    monkeypatch.setattr(deploy_server, "Remote", lambda *a, **kw: _server(facts=facts))
    args = ["deploy", "status", "--ssh", "uqf-server", "--dest", "/opt/uqf", "--json"]
    result = CliRunner().invoke(cli.app, args)
    assert result.exit_code == 1, result.output
    assert json.loads(result.output)["ok"] is False


def test_a_current_with_no_readable_report_is_unverifiable_and_exits_1(monkeypatch):
    """#3322: an adopted release, or one whose report is gone or corrupt,
    cannot be verified, which is not the same as healthy."""
    from uqs.cli.deploy import deploy_server

    def server():
        remote = _server()
        remote.rules[f"releases/{NEW}/deploy-report.json"] = _done("{not json")
        return remote

    s = status.status(_cfg(), server())
    assert s["health"]["ok"] is False and not s["health"]["checked"]
    assert "no readable report naming its profile" in s["health"]["reason"]
    monkeypatch.setattr(deploy_server, "Remote", lambda *a, **kw: server())
    args = ["deploy", "status", "--ssh", "uqf-server", "--dest", "/opt/uqf"]
    result = CliRunner().invoke(cli.app, args)
    assert result.exit_code == 1 and "UNVERIFIABLE" in result.output


def test_a_stream_health_record_whose_pid_is_not_running_is_not_failing(tmp_path):
    """#3322: the real reader script, run here: a record from a pid no process
    has (an earlier run, or a job this release dropped) is not "failing"; one
    from a running pid is."""
    import os
    import sys

    stale = {"process": "oldjob1", "pid": 2**22 + 12345, "failing": True, "failed": 7}
    live = {"process": "newjob1", "pid": os.getpid(), "failing": True, "failed": 1}
    for record in (stale, live):
        (tmp_path / f"stream_health_{record['process']}.txt").write_text(json.dumps(record))
    out = subprocess.run(
        [sys.executable, "-c", status._STREAM_HEALTH],
        capture_output=True,
        text=True,
        check=True,
        env={**os.environ, "UQF_STATUS_DIR": str(tmp_path)},
    ).stdout
    assert set(json.loads(out.strip().splitlines()[-1])) == {"newjob1"}


def test_a_stream_health_record_its_writer_stopped_renewing_is_not_failing(tmp_path):
    """A pid the machine reused (or a writer no longer beating) keeps running, so the pid
    alone cannot clear a record: its age does, as the Batches column of `uqs status` judges it."""
    import os
    import sys

    old = {"process": "oldjob1", "pid": os.getpid(), "failing": True, "failed": 3}
    old["at"] = "2026-01-01T00:00:00.000000000"
    (tmp_path / "stream_health_oldjob.txt").write_text(json.dumps(old))
    out = subprocess.run(
        [sys.executable, "-c", status._STREAM_HEALTH],
        capture_output=True,
        text=True,
        check=True,
        env={**os.environ, "UQF_STATUS_DIR": str(tmp_path)},
    ).stdout
    assert json.loads(out.strip().splitlines()[-1]) == {}


def test_the_health_script_needs_nothing_the_server_release_may_lack(tmp_path):
    """It runs with the SERVER release's code: one from before this rule moved here must
    give the same answer, so the rule is in the script, not borrowed from the module."""
    import os
    import sys

    old = {"process": "oldjob1", "pid": os.getpid(), "failing": True, "at": "2026-01-01T00:00:00"}
    live = {"process": "newjob1", "pid": os.getpid(), "failing": True}
    for record in (old, live):
        (tmp_path / f"stream_health_{record['process']}.txt").write_text(json.dumps(record))
    prelude = (
        "import uqs.stack.stream_health as m\n"
        "for name in ('current',):\n"
        "    if hasattr(m, name): delattr(m, name)\n"
    )
    out = subprocess.run(
        [sys.executable, "-c", prelude + status._STREAM_HEALTH],
        capture_output=True,
        text=True,
        check=True,
        env={**os.environ, "UQF_STATUS_DIR": str(tmp_path)},
    ).stdout
    assert set(json.loads(out.strip().splitlines()[-1])) == {"newjob1"}
