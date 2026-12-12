"""Deploy targets and tunnels at their edges (#3180): a symlinked declaration,
a tunnel's ssh that never stops talking, the same server spelled another
way, a heartbeat left empty, a runtime install cut short.

No server is reached: each remote script runs here under bash, ssh is a
stand-in, and every file lives under tmp_path.
"""

from __future__ import annotations

import hashlib
import io
import os
import subprocess
import sys
import tarfile
import time
import tomllib
from pathlib import Path
from typing import Any, cast

import pytest

from uqs.deploy import (
    adopt,
    control,
    history,
    inspection,
    lock,
    lock_scripts,
    payload,
    prune,
    runtime_install,
    target_changes,
    target_file,
    targets,
    tunnel,
    tunnel_check,
    tunnel_plan,
)
from uqs.deploy import plan as planmod
from uqs.deploy.artifact import Artifact
from uqs.deploy.config import DeployError, make_config
from uqs.deploy.python_runtime import PythonRuntime
from uqs.deploy.remote import q, script
from uqs.deploy.stages import Deployment
from uqs.paths import UqsError

DECLARED = '[targets.prod]\nssh = "deploy@prod"\ndest = "/srv/uqf"\nprofile = "essential"\n'


@pytest.fixture
def declared(tmp_path, monkeypatch) -> Path:
    path = tmp_path / "deploy_targets.toml"
    path.write_text(DECLARED)
    monkeypatch.setenv(targets.DECLARATION_ENV, str(path))
    return path


def _bash(*lines: str) -> str:
    return subprocess.run(["bash", "-c", script(*lines)], capture_output=True, text=True).stdout


# ------------------------------------------------------------ the tunnel's ssh


def test_a_tunnels_ssh_can_go_on_writing_to_stderr_for_its_whole_life(tmp_path):
    """AD2-3: an undrained stderr pipe blocked ssh at 64KiB of notices,
    freezing every forward of a long-lived workspace tunnel."""
    progress = tmp_path / "progress"
    child = (
        "import sys\n"
        "sys.stderr.write('debug1: Local forwarding listening on 127.0.0.1 port 1.\\n')\n"
        "for i in range(3000):\n"
        "    sys.stderr.write(f'channel {i}: open failed: connect failed: refused\\n')\n"
        "    sys.stderr.flush()\n"
        f"    open({str(progress)!r}, 'w').write(str(i))\n"
    )

    def popen(argv, **kw):
        return subprocess.Popen([sys.executable, "-c", child], **kw)

    r = control.Remote("demo", "demo-host", "/srv/demo", None, 5)
    with tunnel.forwarded(r, [(1, 2)], popen=popen, ready=lambda _p: True):
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            if progress.exists() and progress.read_text() == "2999":
                break
            time.sleep(0.05)
        assert progress.read_text() == "2999"


def test_a_tunnel_that_dies_still_says_what_ssh_said(tmp_path):
    def popen(argv, **kw):
        said = "bind [127.0.0.1]: Address already in use"
        code = f"import sys; sys.stderr.write({said!r} + chr(10)); sys.exit(255)"
        return subprocess.Popen([sys.executable, "-c", code], **kw)

    r = control.Remote("demo", "demo-host", "/srv/demo", None, 5)
    with pytest.raises(UqsError, match="Address already in use"):
        with tunnel.forwarded(r, [(1, 2)], popen=popen, ready=lambda _p: False):
            pass


def test_a_port_another_listener_took_before_ssh_bound_it_is_not_ready():
    """RACES3-6: ssh binds its -L only after authenticating; a listener that
    took the port free_port() handed out in that window accepted, and the
    tunnel was reported ready to it. Ready now needs ssh's own word."""

    def popen(argv, **kw):
        said = "bind [127.0.0.1]:1: Address already in use"
        code = f"import sys, time; time.sleep(0.5); print({said!r}, file=sys.stderr); sys.exit(9)"
        return subprocess.Popen([sys.executable, "-c", code], **kw)

    r = control.Remote("uat", "uat-host", "/srv/uat", None, 5)
    with pytest.raises(UqsError, match="Address already in use"):
        with tunnel.forwarded(r, [(1, 2)], popen=popen, ready=lambda _p: True):
            pytest.fail("reported ready on a port another listener holds")


def test_a_tunnels_ssh_runs_verbose_and_without_a_control_master():
    seen = []

    def popen(argv, **kw):
        seen.append(argv)
        line = "debug1: Local forwarding listening on 127.0.0.1 port 1."
        code = f"import sys, time; print({line!r}, file=sys.stderr, flush=True); time.sleep(30)"
        return subprocess.Popen([sys.executable, "-c", code], **kw)

    r = control.Remote("uat", "uat-host", "/srv/uat", None, 5)
    with tunnel.forwarded(r, [(1, 2)], popen=popen, ready=lambda _p: True) as running:
        assert running()
    assert seen[0][-4:] == ["-v", "-o", "ControlPath=none", "uat-host"]


def test_a_login_banner_before_the_process_list_is_skipped():
    """AD2-16: a banner holding `[` was taken for the document's start."""
    r = control.Remote("prod", "prod-host", "/srv/uqf")
    row = '{"process": "rdb1", "proctype": "rdb", "port": 6011}'
    out = f'[prod] authorized use only\n{{"processes": [{row}]}}\n'
    assert tunnel._parse_rows(r, out)[0]["process"] == "rdb1"


# ------------------------------------------------------------ the declaration


def test_a_change_to_a_symlinked_declaration_writes_the_file_it_points_at(tmp_path, monkeypatch):
    """AD2-6: a worktree's deploy_targets.toml links to a shared one; the
    rename used to replace the link with a plain file."""
    monkeypatch.delenv(targets.DECLARATION_ENV, raising=False)
    shared = tmp_path / "shared" / "deploy_targets.toml"
    shared.parent.mkdir()
    shared.write_text(DECLARED)
    wt = tmp_path / "wt"
    wt.mkdir()
    (wt / "deploy_targets.toml").symlink_to(shared)
    target_changes.set_keys(wt, "prod", {"dest": "/srv/uqf2"}, "uqs target set prod dest=/srv/uqf2")
    assert (wt / "deploy_targets.toml").is_symlink()
    assert tomllib.loads(shared.read_text())["targets"]["prod"]["dest"] == "/srv/uqf2"


@pytest.mark.parametrize("given", ["1.10", "2026-12-05", "1e3", "0x1F", "nan", "07:30:00"])
def test_a_value_toml_would_respell_stays_the_text_given(given):
    """DEPLOY-10: `labels.version=1.10` was saved as 1.1, a date refused."""
    assert target_file.parse_value(given) == given


def test_a_label_keeps_its_spelling_through_target_set(declared, tmp_path):
    value = target_file.parse_value("1.10")
    target_changes.set_keys(tmp_path, "prod", {"labels.version": value}, "uqs target set")
    assert tomllib.loads(declared.read_text())["targets"]["prod"]["labels"] == {"version": "1.10"}


def test_a_push_to_a_declared_server_spelled_without_its_login_registers_nothing(
    declared, tmp_path
):
    """DEPLOY-11: `--ssh prod` for the target at `deploy@prod` made a twin."""
    cfg = make_config(artifact="a", ssh="prod", dest="/srv/uqf", profile="essential")
    assert history._target_for(tmp_path, cfg, True, lambda _s: None) == "prod"
    assert set(tomllib.loads(declared.read_text())["targets"]) == {"prod"}


# ------------------------------------------------------------ inspection


@pytest.mark.parametrize(
    ("a", "b"),
    [("deploy@[0:0:0:0:0:0:0:1]", "::1"), ("2001:DB8:0::1", "u@[2001:db8::1]:22"),
     ("::ffff:10.0.0.1", "10.0.0.1")],
)  # fmt: skip
def test_an_ip_literal_spelled_another_way_is_the_same_server(a, b):
    """AD2-12: `0:0::1` reached an inspection target declared at `::1`."""
    assert inspection.same_server(a, "/srv/uqf", b, "/srv/uqf")


def test_an_inspection_targets_plan_offers_the_read_it_allows(declared, tmp_path, monkeypatch):
    """AD2-11: the plan printed `uqs query --tunnel`, which is refused there."""
    declared.write_text(DECLARED + "inspection = true\n")
    monkeypatch.setattr(tunnel_plan, "discover", lambda r, runtime=None, runner=None: [
        tunnel_plan.Declared("rdb1", "rdb", 6011)])  # fmt: skip
    monkeypatch.setattr(tunnel_plan.control, "current_release", lambda r, runner=None: "r7")
    p = tunnel_plan.for_target("prod", tmp_path)
    assert p.mappings[0].query_command == "uqs schema --tunnel prod rdb1"
    plain = tunnel_plan.plan("prod", "deploy@prod", 10, [tunnel_plan.Declared("rdb1", "rdb", 1)])
    assert plain.mappings[0].query_command == "uqs query --tunnel prod rdb1"


def test_a_plan_made_under_a_runtime_queries_under_it(declared, tmp_path, monkeypatch):
    """J02: the plan's processes are the runtime's, and its query_command named
    them without it: run, it discovered the default runtime's ports (J02)."""
    seen: list = []

    def discover(r, runtime=None, runner=None):
        seen.append(runtime)
        return [tunnel_plan.Declared("gateway1", "gateway", 7007)]

    monkeypatch.setattr(tunnel_plan, "discover", discover)
    monkeypatch.setattr(tunnel_plan.control, "current_release", lambda r, runner=None: "r7")
    p = tunnel_plan.for_target("prod", tmp_path, runtime="crypto")
    assert seen == ["crypto"]
    assert p.mappings[0].query_command == "uqs --runtime crypto query --tunnel prod gateway1"
    plain = tunnel_plan.for_target("prod", tmp_path)
    assert plain.mappings[0].query_command == "uqs query --tunnel prod gateway1"


def test_a_tunnel_plan_names_the_release_it_read(declared, tmp_path, monkeypatch):
    """DEPLOY-18: `tunnel plan --json` always said `release: null`."""
    monkeypatch.setattr(tunnel_plan, "discover", lambda r, runtime=None, runner=None: [
        tunnel_plan.Declared("rdb1", "rdb", 6011)])  # fmt: skip
    monkeypatch.setattr(tunnel_plan.control, "current_release", lambda r, runner=None: "r7")
    assert tunnel_plan.for_target("prod", tmp_path).release == "r7"


# ------------------------------------------------------------ the tunnel check


def test_a_local_port_held_by_another_targets_same_process_is_not_connected():
    """DEPLOY-12: prod's rdb1 and uat's rdb1 plan one local port; uat's
    tunnel answering `rdb1` there was reported as prod's, connected."""
    own, local = 40001, 25102
    answers = {own: ("rdb1", "prod-host:100"), local: ("rdb1", "uat-host:200")}

    def query(expr, port):
        return answers[port][1 if expr == tunnel_check.FINGERPRINT_EXPR else 0]

    e = tunnel_check.EndpointCheck("rdb1", "rdb", "prod:15102", f"127.0.0.1:{local}", 15102, local)
    seen: dict[str, str] = {}
    tunnel_check._probe(e, own, query, lambda s: s, seen)
    tunnel_check._local(e, lambda _p: True, query, seen)
    assert not e.connected and e.category == "local_bind"
    answers[local] = answers[own]
    e = tunnel_check.EndpointCheck("rdb1", "rdb", "prod:15102", f"127.0.0.1:{local}", 15102, local)
    seen: dict[str, str] = {}
    tunnel_check._probe(e, own, query, lambda s: s, seen)
    tunnel_check._local(e, lambda _p: True, query, seen)
    assert e.connected and e.category is None


# ------------------------------------------------------------ the server's files


def test_a_runtime_install_cut_short_leaves_no_partial_and_prune_takes_an_old_one(tmp_path):
    """DEPLOY-13: a failed extraction left .<sha>.partial, which prune kept."""
    dest = tmp_path / "dest"
    dest.mkdir()
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as t:
        data = b"x" * 200000
        info = tarfile.TarInfo("torq/big")
        info.size = len(data)
        t.addfile(info, io.BytesIO(data))
    archive = tmp_path / "torq-runtime.tar.gz"
    archive.write_bytes(buf.getvalue()[: len(buf.getvalue()) // 2])
    sha = hashlib.sha256(archive.read_bytes()).hexdigest()

    class Runtime:
        label, runtimes_dir, path, sha256, manifest_sha256 = (
            "TorQ", "shared/runtimes/torq", archive, sha, "0" * 64,
        )  # fmt: skip

        def directory(self, d):
            return f"{d}/{self.runtimes_dir}/{self.sha256}"

    class Dep:
        cfg = make_config(artifact="a", ssh="h", dest=str(dest), profile="essential")

        def run(self, stage, what, *lines, **kw):
            done = subprocess.run(["bash", "-c", script(*lines)], capture_output=True, text=True)
            if done.returncode:
                raise DeployError(stage, f"{what}: exit {done.returncode}")
            return done.stdout

        def upload(self, local, staging):
            (Path(staging) / local.name).write_bytes(local.read_bytes())
            return f"{staging}/{local.name}"

    with pytest.raises(DeployError):
        runtime_install.install(Dep(), cast(Any, Runtime()), "R")
    assert list((dest / "shared/runtimes/torq").iterdir()) == []
    left = f"torq/.{'a' * 64}.partial"
    assert prune._runtimes([left], [])["removed"] == [left]


def test_an_empty_heartbeat_reads_as_its_files_time_so_the_lock_can_be_broken(tmp_path):
    """DEPLOY-14: a beat that truncated the heartbeat, then failed, left age
    `unknown` - and a lock no --override break-lock could ever remove."""
    path = tmp_path / "deploy.lock"
    path.mkdir()
    (path / "owner").write_text(lock.record("push", "R", 1000) + "\n")
    (path / "heartbeat").write_text("")
    os.utime(path / "heartbeat", (time.time() - 5000, time.time() - 5000))
    body = lock_scripts.INFO.format(
        lock=q(str(path)), heartbeat=lock_scripts.HEARTBEAT.format(lock=q(str(path)))
    )
    info = dict(line.split("=", 1) for line in _bash(body).splitlines() if "=" in line)
    assert int(info["age"]) >= 5000
    assert lock.verdict({**info, "host": "elsewhere"}, "here", lambda _p: False, 1000)[0]


def test_an_untracked_file_does_not_make_the_build_dirty(tmp_path):
    """DEPLOY-15: an editor's swap file, never shipped, marked the release dirty."""

    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    (tmp_path / "src").mkdir()
    (tmp_path / "src/a.q").write_text("a:1\n")
    git("add", ".")
    git("commit", "-qm", "c")
    (tmp_path / "src/a.q.swp").write_text("swap\n")
    assert payload.revision(tmp_path)[1] is False
    (tmp_path / "src/a.q").write_text("a:2\n")
    assert payload.revision(tmp_path)[1] is True


# ------------------------------------------------------------ push's options


@pytest.mark.parametrize("name", ["UV_OFFLINE", "UQF_LIVE_SOURCES_REQUIRED"])
def test_a_launcher_variable_may_not_override_what_deploy_env_sets(name):
    """DEPLOY-16: `--launcher-env UV_OFFLINE=0` quietly undid the offline install."""
    with pytest.raises(DeployError, match=f"--launcher-env {name} is set by the deployment"):
        make_config(artifact="a", ssh="h", dest="/srv/uqf", profile="essential",
                    torq_launcher="/opt/site/torq.sh", launcher_env=[f"{name}=0"])  # fmt: skip


@pytest.mark.parametrize("dest", ["/", "/.", "/./"])
def test_the_root_is_refused_as_dest_however_spelled(dest):
    """DEPLOY-19: `/.` passed as a destination, and the `/` guard never ran."""
    with pytest.raises(DeployError, match="--dest must not be /"):
        make_config(artifact="a", ssh="h", dest=dest, profile="essential")


def test_a_dry_run_names_the_bundled_torq_deploy_env_points_at(tmp_path):
    """DEPLOY-17: the plan said TORQHOME=(vendored) for a bundled TorQ."""
    art = tmp_path / "uqf-x.tar.gz"
    art.write_bytes(b"x")
    cfg = make_config(artifact=str(art), ssh="h", dest="/srv/uqf", profile="essential",
                      torq_mode="bundled", torq_component="/tmp/torq-runtime.tar.gz")  # fmt: skip

    class Runtime:
        def homes(self, dest):
            return f"{dest}/shared/runtimes/torq/abc/torq", f"{dest}/shared/runtimes/torq/abc/tfsp"

    target = {"os": "linux", "arch": "x86_64", "python": "3.14"}
    dep = Deployment(cfg, cast(Any, None), target, "R")
    dep.torq_runtime = cast(Any, Runtime())
    dep.q_env = {"QCMD": "/opt/kx/q", "QHOME": "/opt/kx"}
    pkg = Artifact(art, "0" * 64, {"release": "R", "revision": "r", "dirty": False, "files": {},
                                   "target": target, "python": {"wheels": 3}})  # fmt: skip
    text = planmod.plan(cfg, pkg, "R", {}, dep)
    assert "TORQHOME=/srv/uqf/shared/runtimes/torq/abc/torq (bundled)" in text


def test_a_bundled_python_is_refused_on_a_glibc_older_than_it_was_built_against():
    """AD2-17: the runtime's own glibc floor was recorded, never checked."""

    class Runtime:
        version, manifest = "3.14.1", {"glibc": "2.28"}

    runtime = cast(Any, Runtime())

    assert PythonRuntime.host_problems(runtime, {"glibc": "2.31"}) == []
    said = PythonRuntime.host_problems(runtime, {"glibc": "2.17"})
    assert said and "needs glibc 2.28 or later" in said[0]
    assert PythonRuntime.host_problems(runtime, {}) != []


# ------------------------------------------------------------ adopt


def test_adopt_refuses_a_release_dir_it_would_ignore(tmp_path):
    """AD2-10: with current already a link, --release-dir was silently dropped."""
    srv, copied = tmp_path / "srv", tmp_path / "copied"
    (srv / "releases" / "r1").mkdir(parents=True)
    (srv / "current").symlink_to("releases/r1")
    copied.mkdir()

    def surveyed(release: Path) -> adopt.Survey:
        def runner(argv, **kw):  # the survey's shell text, here instead of over ssh
            body = adopt.survey_script(str(srv), str(release), None, None)
            return subprocess.run(["bash", "-c", body], **kw)

        r = control.Remote("demo", "demo-host", str(srv), None)
        return adopt.survey(r, str(release), None, None, runner=runner)

    assert any("--release-dir" in p for p in adopt.problems(surveyed(copied)))
    same = surveyed(srv / "releases" / "r1")
    assert not any("--release-dir" in p for p in adopt.problems(same))
