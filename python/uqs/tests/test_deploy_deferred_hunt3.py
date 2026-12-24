"""Regression tests for the deploy findings the third bug hunt's fixes deferred (#3434).

Each test is named for its finding and failed before the fix. No test reaches a
server or starts a process: the transport is a fake.
"""

from __future__ import annotations

import io
import json
import subprocess
from pathlib import Path

import pytest
import test_deploy as T

from uqs.deploy import driver
from uqs.deploy import preflight as checks
from uqs.deploy.config import REPORT, DeployError


def test_deploy3_15_an_interrupted_take_is_recorded_in_the_history(tmp_path: Path):
    """A Ctrl-C during the lock's round trip left no history entry: take_lock
    ran before the try that records the report."""

    class CtrlCWhileLocking(T.FakeRemote):
        def run(self, script, timeout, stage, as_login=False):
            if stage == "lock" and "mkdir " in script and "/owner" in script:
                self.scripts.append((stage, script))
                raise KeyboardInterrupt
            return super().run(script, timeout, stage, as_login)

    remote = CtrlCWhileLocking({**T._HEALTHY, "uqs deploy verify --profile": T._verified(True)})
    cfg = T.parse_args(T._args(T._artifact(tmp_path)))
    seen: list = []
    with pytest.raises(KeyboardInterrupt):
        driver.deploy(cfg, remote, out=io.StringIO(), on_report=seen.append)
    assert [(r.status, r.stage) for r in seen] == [("failed", "interrupted")]
    assert "KeyboardInterrupt" in seen[0].error
    assert "interrupted while taking the lock" in seen[0].rollback
    assert any("rm -rf" in s for _, s in remote.scripts), "the release was attempted"


# --------------------------------------------- DEPLOY4-12: a failed release in the way


def _release_facts(release: Path) -> dict[str, str]:
    """What preflight's release block says of `release`, run in bash."""
    text = checks.PREFLIGHT
    block = text[text.index("# A release already there") : text.index('if [ -d "$lock" ]')]
    done = subprocess.run(
        ["bash", "-c", f'set -euo pipefail\nrelease_dir="$1"\n{block}', "-", str(release)],
        capture_output=True, text=True, check=True,
    )  # fmt: skip
    return dict(line.split("=", 1) for line in done.stdout.splitlines())


def test_deploy4_12_preflight_reads_the_existing_release_s_report(tmp_path: Path):
    release = tmp_path / "r1"
    release.mkdir()
    report = {"release": "r1", "processes": [{"status": "up"}], "status": "failed",
              "stage": "smoke", "checks": {"stage": "x"}}  # fmt: skip
    (release / REPORT).write_text(json.dumps(report, indent=2))
    facts = _release_facts(release)
    assert facts == {"release_exists": "yes", "release_status": "failed", "release_stage": "smoke"}
    (release / REPORT).unlink()
    assert _release_facts(release)["release_status"] == "", "no report: nothing claimed"


def test_deploy4_12_a_failed_release_names_its_removal_not_a_rebuild(tmp_path: Path):
    """A failed push's release blocked the retry with "build a new one", which
    a target pinned with expected_sha256 cannot do."""
    facts = T._done(
        T.SERVER + "data=present\nrelease_exists=yes\nrelease_status=failed\nrelease_stage=smoke\n"
    )
    remote = T.FakeRemote({**T._HEALTHY, "uv python find": facts})
    cfg = T.parse_args(T._args(T._artifact(tmp_path)))
    with pytest.raises(DeployError) as err:
        driver.deploy(cfg, remote, out=io.StringIO())
    said = str(err.value)
    assert "failed at smoke and never made it current" in said
    assert "uqs deploy prune --keep 0" in said and "build a new one" not in said


def test_a_killed_push_s_running_release_names_a_remedy_that_works(tmp_path: Path):
    """A push killed outright leaves its release `running`; the refusal named
    `deploy prune`, which keeps exactly that release - nothing in uqs removed it."""
    facts = T._done(
        T.SERVER
        + "data=present\nrelease_exists=yes\nrelease_status=running\nrelease_stage=restart\n"
    )
    remote = T.FakeRemote({**T._HEALTHY, "uv python find": facts})
    cfg = T.parse_args(T._args(T._artifact(tmp_path)))
    with pytest.raises(DeployError) as err:
        driver.deploy(cfg, remote, out=io.StringIO())
    said = str(err.value)
    assert "killed at restart" in said and "`uqs deploy prune` keeps it" in said
    assert "pgrep -af " in said and "rm -rf " in said and "--keep 0" not in said


def test_a_current_that_is_no_symlink_is_refused_before_anything_is_sent(tmp_path: Path):
    """A real directory at `current` passed preflight as "no current": the push transferred,
    started the profile, and died at activation on IsADirectoryError."""
    text = checks.PREFLIGHT
    line = next(ln for ln in text.splitlines() if ln.startswith('if [ -L "$current" ]'))
    block = text[text.index(line) : text.index("fi", text.index(line)) + 2]
    (tmp_path / "current").mkdir()
    said = subprocess.run(
        ["bash", "-c", f'current="$1"\n{block}', "-", str(tmp_path / "current")],
        capture_output=True, text=True, check=True,
    ).stdout  # fmt: skip
    assert said == "current_not_link=yes\n"
    facts = T._done(T.SERVER + "data=present\ncurrent_not_link=yes\n")
    remote = T.FakeRemote({**T._HEALTHY, "uv python find": facts})
    cfg = T.parse_args(T._args(T._artifact(tmp_path)))
    with pytest.raises(DeployError, match="exists and is not a symlink"):
        driver.deploy(cfg, remote, out=io.StringIO())


def test_deploy4_12_a_deployed_release_still_says_build_a_new_one(tmp_path: Path):
    facts = T._done(T.SERVER + "data=present\nrelease_exists=yes\nrelease_status=deployed\n")
    remote = T.FakeRemote({**T._HEALTHY, "uv python find": facts})
    cfg = T.parse_args(T._args(T._artifact(tmp_path)))
    with pytest.raises(DeployError, match="build a new one to redeploy"):
        driver.deploy(cfg, remote, out=io.StringIO())


# ------------------------------------- DEPLOY4-5: a site edit to a shipped file


SOURCES = "scripts/torqconfig/sources.csv"


def _edited_push(tmp_path: Path, hashed: str) -> T.FakeRemote:
    """A dry run over current release r0, whose manifest ships SOURCES and whose
    hash check prints `hashed`."""
    manifest = json.dumps({"files": {SOURCES: "0" * 64, "src/init.q": "1" * 64}})
    rules = {
        **T._HEALTHY,
        "uv python find": T._done(T.SERVER + "data=present\ncurrent=r0\n"),
        "RELEASE_MANIFEST.json": T._done(manifest),
        "UQS_MANIFEST_EOF": T._done(hashed),
    }
    remote = T.FakeRemote(rules)
    cfg = T.parse_args(T._args(T._artifact(tmp_path), "--dry-run", "--restart"))
    driver.deploy(cfg, remote, out=io.StringIO())
    return remote


def test_deploy4_5_a_push_that_would_drop_a_site_edit_is_refused(tmp_path: Path):
    """An edit to the current release's shipped sources.csv was replaced by the
    new release's copy, unsaid. The push now refuses, naming both ways on."""
    with pytest.raises(DeployError) as err:
        _edited_push(tmp_path, f"{SOURCES}\n")
    said = str(err.value)
    assert f"release r0's {SOURCES} differs from what it shipped" in said
    assert f"cp -p /opt/uqf/releases/r0/{SOURCES} /opt/uqf/shared/config/{SOURCES}" in said
    assert "put the shipped copy back" in said


def test_deploy4_5_a_file_kept_in_shared_config_or_unedited_passes(tmp_path: Path):
    remote = _edited_push(tmp_path, f"LINKED {SOURCES}\n{SOURCES}\n")
    assert remote.ran("RELEASE_MANIFEST.json"), "the check ran"
    _edited_push(tmp_path / "plain", "")
