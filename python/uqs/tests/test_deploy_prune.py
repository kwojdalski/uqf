"""uqs deploy prune (#866): old releases removed, under the lock, and never
the release current names, the one a rollback returns to, or one whose push is
still running - whatever --keep is.

The remote here is no fake: each script runs with bash against a destination
under tmp_path, so the listing program and the removals are the server's own.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
from pathlib import Path

import pytest
from loguru import logger
from rich.text import Text
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.common.safety import dry_run_note
from uqs.deploy import prune, scheduled
from uqs.deploy.config import DeployError, make_config
from uqs.deploy.lock import LOST_MARKER, LockLost

NOTE = Text.from_markup(dry_run_note()).plain
R1, R2, R3, R4, R5 = (f"2026100{d}T120000Z-0123456789a{d}" for d in range(1, 6))


class LocalRemote:
    """Runs each script with bash on this machine; records them in order."""

    def __init__(self) -> None:
        self.scripts: list[tuple[str, str]] = []

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        self.scripts.append((stage, script))
        return subprocess.run(
            ["bash", "-c", script], capture_output=True, text=True, timeout=timeout, check=False
        )

    def put(self, local: Path, remote_path: str, timeout: int, stage: str) -> None:
        raise AssertionError("pruning copies nothing to the server")


def _release(dest: Path, rid: str, size: int, **report) -> None:
    root = dest / "releases" / rid
    (root / ".venv").mkdir(parents=True)
    (root / ".venv" / "wheel").write_bytes(b"x" * size)
    if report:
        (root / "deploy-report.json").write_text(json.dumps(report))


@pytest.fixture
def dest(tmp_path: Path) -> Path:
    """R4 is current and replaced R2; R1's push never finished; R3 is plain
    history; R5 is a newer push that failed and never became current."""
    d = tmp_path / "uqf"
    _release(d, R1, 100, status="running")
    _release(d, R2, 200, status="deployed")
    _release(d, R3, 300, status="deployed", previous_release=R1)
    _release(d, R4, 400, status="deployed", previous_release=R2)
    _release(d, R5, 500, status="failed", previous_release=R4)
    (d / "current").symlink_to(f"releases/{R4}")
    return d


def _prune(dest: Path, keep: int, dry_run: bool = False):
    remote = LocalRemote()
    cfg = make_config(artifact="", ssh="uqf-server", dest=str(dest), profile="prune")
    code, result = prune.prune(cfg, remote, keep=keep, dry_run=dry_run)
    return code, result, remote


def _left(dest: Path) -> list[str]:
    return sorted(p.name for p in (dest / "releases").iterdir())


@pytest.mark.parametrize("keep", [0, 1, 2])
def test_current_its_rollback_target_and_a_running_push_survive_any_keep(dest, keep):
    code, result, _ = _prune(dest, keep)
    assert code == 0 and result["prune"] == "done"
    assert {R1, R2, R4} <= set(_left(dest)), "running, the rollback target and current"
    kept = {k["release"]: k["why"] for k in result["kept"]}
    assert kept[R4] == "current" and kept[R2] == "a rollback would return to it"
    assert kept[R1] == "its report says a push is still running"


def test_a_current_link_with_a_trailing_slash_still_protects_current(dest):
    """#2445: `ln -sfn /srv/uqf/releases/<id>/ current` names <id>, as the
    shell's basename (every other reader) says."""
    (dest / "current").unlink()
    (dest / "current").symlink_to(f"{dest / 'releases' / R4}/")
    code, result, _ = _prune(dest, 0)
    assert code == 0
    kept = {k["release"]: k["why"] for k in result["kept"]}
    assert kept[R4] == "current" and kept[R2] == "a rollback would return to it"
    assert R4 not in result["removed"] and R2 not in result["removed"]


def test_the_oldest_beyond_keep_go_and_the_space_they_held_is_counted(dest):
    _, result, _ = _prune(dest, 1)
    assert result["removed"] == [R3] and _left(dest) == [R1, R2, R4, R5]
    assert result["freed_bytes"] == 300 + len(json.dumps({"status": "deployed",
                                                          "previous_release": R1}))  # fmt: skip
    _, result, _ = _prune(dest, 0)
    assert result["removed"] == [R5] and _left(dest) == [R1, R2, R4]


def test_a_killed_push_s_staged_archive_is_removed(dest):
    """An archive a push killed after its upload left in staging/<rid> was removed by
    nothing: later pushes clean only their own rid, and prune never looked there."""
    left = dest / "staging" / R5
    left.mkdir(parents=True)
    (left / "uqf.tar.gz").write_bytes(b"x" * 10)
    _prune(dest, 2, dry_run=True)
    assert left.exists(), "a dry run removes nothing"
    _, _, remote = _prune(dest, 2)
    assert list((dest / "staging").iterdir()) == []
    (script,) = [s for _, s in remote.scripts if "/staging/*" in s]
    assert script.index(LOST_MARKER) < script.index("rm -rf"), (
        "a broken lock wipes no one's staging"
    )


def test_a_dry_run_lists_the_removals_and_removes_nothing(dest):
    before = _left(dest)
    _, result, remote = _prune(dest, 0, dry_run=True)
    assert result["prune"] == "planned" and result["removed"] == [R3, R5]
    assert _left(dest) == before
    assert not any("rm -rf" in s and "/releases/" in s for _, s in remote.scripts)


def test_a_dry_run_takes_no_lock_and_writes_nothing_on_the_server(dest):
    """#1902: taking the lock is a write - the lock, its owner and heartbeat -
    and a dry run promises none. It reads the lock instead."""
    _, _, remote = _prune(dest, 0, dry_run=True)
    assert not any("mkdir" in s or "> " in s for _, s in remote.scripts)
    assert not (dest / "deploy.lock").exists()


def test_a_dry_run_under_a_held_lock_plans_and_says_the_lock_is_held(dest, log_text):
    (dest / "deploy.lock").mkdir()
    (dest / "deploy.lock" / "owner").write_text("head\ncommand=push\nuser=ops\nhost=h\npid=1\n")
    _, result, _ = _prune(dest, 0, dry_run=True)
    assert result["prune"] == "planned" and result["removed"] == [R3, R5]
    assert (dest / "deploy.lock" / "owner").is_file(), "left as it was"
    assert "another deployment holds" in log_text() and "push" in log_text()


def test_the_command_ends_a_dry_run_with_the_note_on_stderr_after_the_json(dest, monkeypatch):
    """#1902, #2125: under --json stdout is the one document a program parses,
    and the note goes to stderr; without it, the text and then the note."""
    from uqs.cli.deploy import deploy_server

    monkeypatch.setattr(deploy_server, "Remote", lambda *a, **k: LocalRemote())
    argv = ["deploy", "prune", "--ssh", "h", "--dest", str(dest), "--keep", "0", "--dry-run"]
    r = CliRunner().invoke(cli.app, [*argv, "--json"])
    assert r.exit_code == 0, r.output
    doc = json.loads(r.stdout)
    assert doc["ok"] is True and doc["prune"] == "planned" and doc["removed"] == [R3, R5]
    assert r.stderr.strip().splitlines()[-1] == NOTE
    text = CliRunner().invoke(cli.app, argv)
    assert text.exit_code == 0, text.output
    assert text.stdout.startswith("would remove 2 release(s)")
    assert text.stdout.strip().splitlines()[-1] == NOTE


def test_the_lock_is_held_from_before_the_listing_until_after_the_removal(dest):
    _, _, remote = _prune(dest, 0)
    stages = [stage for stage, _ in remote.scripts]
    assert stages[0] == "lock" and stages[-1] == "lock"
    assert all(stage == "prune" for stage in stages[1:-1])
    assert not (dest / "deploy.lock").exists(), "and released"


def test_the_lock_names_prune_as_its_holder(dest):
    _, _, remote = _prune(dest, 0)
    assert "command=prune" in remote.scripts[0][1]


def test_a_held_lock_refuses_and_removes_nothing(dest):
    (dest / "deploy.lock").mkdir()
    before = _left(dest)
    with pytest.raises(DeployError, match="another deployment holds"):
        _prune(dest, 0)
    assert _left(dest) == before and (dest / "deploy.lock").is_dir()


def test_only_a_name_shaped_like_a_release_is_ever_removed(dest):
    (dest / "releases" / "notes").mkdir()
    (dest / "releases" / "keep-me").symlink_to("..")
    _, result, _ = _prune(dest, 0)
    assert (dest / "releases" / "notes").is_dir() and (dest / "releases" / "keep-me").is_symlink()
    kept = {k["release"]: k["why"] for k in result["kept"]}
    assert kept["notes"] == "not named like a release, so never removed"
    assert "keep-me" not in kept, "a link is not a release, and is not even listed"


def test_a_server_with_no_releases_has_nothing_to_prune(tmp_path):
    _, result, _ = _prune(tmp_path / "empty", 0)
    assert result == {"ok": True, "prune": "done", "kept": [], "removed": [], "freed_bytes": 0}


def test_decide_keeps_the_newest_by_name_which_is_by_time():
    listing = {
        "current": "",
        "releases": [{"release": r, "bytes": 1, "status": "deployed"} for r in (R1, R2, R3)],
    }
    assert prune.decide(listing, 2)["removed"] == [R1]


def test_the_command_refuses_a_negative_keep():
    r = CliRunner().invoke(
        cli.app, ["deploy", "prune", "--ssh", "h", "--dest", "/d", "--keep", "-1"]
    )
    plain = re.sub(r"\x1b\[[0-9;]*m", "", r.output)  # CI renders usage errors in colour
    assert r.exit_code != 0 and "--keep" in plain


@pytest.mark.parametrize("answer", [False, True])
def test_prune_asks_with_what_would_go_and_removes_nothing_unless_told_yes(dest, answer):
    """#1854: a removed release cannot be brought back, so `deploy prune` asks
    (`--yes` does not): the question is decided under the same lock as the removal."""
    asked: list[dict] = []
    remote = LocalRemote()
    cfg = make_config(artifact="", ssh="uqf-server", dest=str(dest), profile="prune")
    before = _left(dest)
    code, result = prune.prune(
        cfg, remote, keep=0, confirm=lambda planned: asked.append(planned) or answer
    )
    assert [a["removed"] for a in asked] == [[R3, R5]]
    assert result["ok"] is bool(answer)
    if answer:
        assert code == 0 and result["prune"] == "done" and _left(dest) == [R1, R2, R4]
    else:
        assert code == 1 and result["prune"] == "declined" and _left(dest) == before


def test_prune_removes_only_what_the_operator_confirmed(dest, monkeypatch):
    """The set is decided again after the answer, so a release that was in use
    when asked and has stopped since is not removed: it was never shown (#3179)."""
    real = prune.listing
    seen = {"n": 0}

    def listing(dep):
        found = real(dep)
        seen["n"] += 1
        if seen["n"] == 1:  # when asked, R5 still had a process running from it
            for r in found["releases"]:
                r["in_use"] = r["in_use"] or r["release"] == R5
        return found

    monkeypatch.setattr(prune, "listing", listing)
    cfg = make_config(artifact="", ssh="uqf-server", dest=str(dest), profile="prune")
    asked: list[list[str]] = []
    code, result = prune.prune(
        cfg, LocalRemote(), keep=0, confirm=lambda p: asked.append(p["removed"]) or True
    )
    assert asked == [[R3]] and result["removed"] == [R3], result
    assert _left(dest) == [R1, R2, R4, R5]
    assert {"release": R5, "why": "not in the set the operator confirmed"} in result["kept"]


def test_json_without_yes_is_refused_before_the_server_is_reached(dest, monkeypatch, terminal):
    """#2229: `deploy prune --json` asked on the terminal, in the middle of a
    --json run; it is refused, exit 1, as every --json command without --yes."""
    from uqs.cli.deploy import deploy_server

    def never(*_a, **_k):
        raise AssertionError("the server was reached")

    monkeypatch.setattr(deploy_server, "Remote", lambda *a, **k: LocalRemote())
    monkeypatch.setattr(prune, "prune", never)
    argv = ["deploy", "prune", "--ssh", "h", "--dest", str(dest), "--keep", "0", "--json"]
    before = _left(dest)
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    r = CliRunner().invoke(cli.app, argv, input="y\n")
    assert r.exit_code == 1, r.output
    doc = json.loads(r.stdout)
    assert doc["ok"] is False
    assert "--json cannot ask for confirmation: add --yes to remove releases" in doc["error"]
    assert _left(dest) == before


# ------------------------------------------- a release still in use (#2980)


def test_a_release_whose_rollback_failed_to_stop_its_processes_is_kept(dest):
    """R5's push failed, and its rollback could not stop what it started: it
    is `failed`, not `running`, yet its processes run from it."""
    report = json.loads((dest / "releases" / R5 / "deploy-report.json").read_text())
    report["rollback"] = "FAILED to stop the new release's processes: exit 1"
    (dest / "releases" / R5 / "deploy-report.json").write_text(json.dumps(report))
    _, result, _ = _prune(dest, 0)
    assert R5 not in result["removed"] and R5 in _left(dest)
    kept = {k["release"]: k["why"] for k in result["kept"]}
    assert kept[R5] == "its rollback failed to stop its processes"


def test_decide_keeps_a_release_a_process_runs_from():
    listing = {
        "current": "",
        "releases": [
            {"release": R1, "bytes": 1, "status": "failed", "in_use": True},
            {"release": R2, "bytes": 1, "status": "deployed"},
        ],
    }
    result = prune.decide(listing, 0)
    assert result["removed"] == [R2]
    assert result["kept"] == [{"release": R1, "why": "a process on the server still runs from it"}]


@pytest.mark.skipif(not Path("/proc/self/cwd").exists(), reason="the server's /proc: Linux only")
def test_the_listing_sees_a_process_whose_working_directory_is_in_a_release(dest):
    proc = subprocess.Popen(["sleep", "30"], cwd=dest / "releases" / R5 / ".venv")
    try:
        _, result, _ = _prune(dest, 0)
    finally:
        proc.kill()
        proc.wait()
    assert R5 in _left(dest), "its process runs from it"
    assert {"release": R5, "why": "a process on the server still runs from it"} in result["kept"]


def test_a_prune_whose_lock_was_broken_while_it_asked_removes_nothing(dest):
    """#2978: the answer came after another run broke the lock and took it."""

    def broken_then_yes(_planned) -> bool:
        subprocess.run(["rm", "-rf", str(dest / "deploy.lock")], check=True)
        (dest / "deploy.lock").mkdir()
        (dest / "deploy.lock" / "owner").write_text("2026-10-08 push NEW by ops@h pid 9\n")
        return True

    before = _left(dest)
    cfg = make_config(artifact="", ssh="uqf-server", dest=str(dest), profile="prune")
    with pytest.raises(LockLost, match="push NEW"):
        prune.prune(cfg, LocalRemote(), keep=0, confirm=broken_then_yes)
    assert _left(dest) == before
    assert (dest / "deploy.lock" / "owner").read_text().startswith("2026-10-08 push NEW")


# ------------------------------------- `deploy push --keep` asks (#3088 item 4)


def _push_keep(monkeypatch, *extra: str, answer: str = ""):
    """`deploy push ... --keep 1` with the deploy itself replaced: what it would deploy is
    recorded, so a refusal can be seen to reach no server."""
    from uqs.cli.deploy import deploy

    pushed: list[object] = []
    monkeypatch.setattr(deploy.inspection, "refuse_push", lambda *a, **k: None)
    monkeypatch.setattr(deploy.driver, "deploy", lambda cfg, *a, **k: pushed.append(cfg) or 0)
    argv = ["deploy", "push", "dist/uqf-x.tar.gz", "--ssh", "h", "--dest", "/opt/uqf",
            "--profile", "essential", "--keep", "1", *extra]  # fmt: skip
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    return CliRunner().invoke(cli.app, argv, input=answer), pushed


def test_push_keep_without_a_terminal_is_refused_naming_yes(monkeypatch):
    r, pushed = _push_keep(monkeypatch)
    assert r.exit_code == 1 and pushed == [], r.output


@pytest.mark.parametrize(("answer", "code", "deployed"), [("y\n", 0, 1), ("n\n", 1, 0)])
def test_push_keep_asks_before_any_server_is_reached(monkeypatch, terminal, answer, code, deployed):
    r, pushed = _push_keep(monkeypatch, answer=answer)
    assert "remove all but the newest releases on h:/opt/uqf (keep 1)" in r.output
    assert r.exit_code == code and len(pushed) == deployed, r.output


def test_push_keep_json_without_yes_is_refused_and_yes_does_not_ask(monkeypatch, terminal):
    r, pushed = _push_keep(monkeypatch, "--json", answer="y\n")
    doc = json.loads(r.stdout)
    assert r.exit_code == 1 and doc["ok"] is False and pushed == [], r.output
    assert "--json cannot ask for confirmation: add --yes" in doc["error"]
    r, pushed = _push_keep(monkeypatch, "--yes")
    assert r.exit_code == 0 and len(pushed) == 1 and "remove all" not in r.output, r.output


def test_a_push_dry_run_with_keep_does_not_ask(monkeypatch):
    r, pushed = _push_keep(monkeypatch, "--dry-run")
    assert r.exit_code == 0 and len(pushed) == 1, r.output


def _crontab(bin_: Path, text: str, monkeypatch) -> None:
    """The server's `crontab -l` prints `text`."""
    bin_.mkdir()
    (bin_ / "tab").write_text(text)
    (bin_ / "crontab").write_text(f"#!/bin/sh\ncat '{bin_}/tab'\n")
    (bin_ / "crontab").chmod(0o755)
    monkeypatch.setenv("PATH", f"{bin_}{os.pathsep}{os.environ['PATH']}")


def test_a_release_a_crontab_line_runs_from_is_kept(dest, tmp_path, monkeypatch):
    """Removed, the line would fail at its `cd` and never run again, with nothing said."""
    tab = f"# {dest}/releases/{R5}/note\n10 6 * * * cd {dest}/releases/{R3} && uqs cron run d\n"
    _crontab(tmp_path / "bin", tab, monkeypatch)
    _code, result, _remote = _prune(dest, 0)
    assert R3 in _left(dest) and result["removed"] == [R5]
    why = {k["release"]: k["why"] for k in result["kept"]}[R3]
    assert "crontab" in why and "uqs cron install" in why


def test_a_push_or_rollback_names_the_releases_the_crontab_still_runs(dest, tmp_path, monkeypatch):
    said: list[str] = []
    sink = logger.add(lambda m: said.append(m), level="WARNING", format="{message}")
    cfg = make_config(artifact="", ssh="uqf-server", dest=str(dest), profile="prune")
    dep = prune.Deployment(cfg, LocalRemote())
    try:
        scheduled.warn(dep)
        assert not said  # no crontab at all
        _crontab(tmp_path / "bin", f"* * * * * cd {dest}/current && uqs cron run d\n", monkeypatch)
        scheduled.warn(dep)
        assert not said  # every line follows current
        (tmp_path / "bin/tab").write_text(f"* * * * * cd '{dest}/releases/{R3}' && x\n")
        scheduled.warn(dep)
    finally:
        logger.remove(sink)
    assert len(said) == 1 and R3 in said[0] and "uqs cron install" in said[0]
