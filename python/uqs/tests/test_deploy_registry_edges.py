"""Deploy history, targets, locks and prune at their edges (#3251): the
lock beside a symlinked registry, an interrupted rename, one identity for a
server in the history, a target file's value types, and prune's names and
sizes. Each test fails on the code before #3251. Nothing reaches a server:
the registry is under tmp_path, and the one server-side program run here,
prune's listing, runs locally against a temp tree.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import state
from uqs.cli import app
from uqs.deploy import (
    control,
    history,
    prune,
    target_changes,
    target_file,
    targets,
    tunnel_record,
)
from uqs.deploy.config import DeployError, make_config
from uqs.deploy.remote import Doubt
from uqs.deploy.target_file import UNSET
from uqs.paths import UqsUsageError

RID = "20261201T000000Z-abcdefabcdef"
OLD = "20261101T000000Z-111111111111"
SHA = "a" * 64


@pytest.fixture
def root(tmp_path, monkeypatch):
    monkeypatch.setenv(targets.DECLARATION_ENV, str(tmp_path / "deploy_targets.toml"))
    monkeypatch.delenv(history.HISTORY_ENV, raising=False)
    monkeypatch.delenv(tunnel_record.CHECKS_ENV, raising=False)
    return tmp_path


def _declare(root: Path, text: str) -> None:
    targets.declaration_path(root).write_text(text)


class _Deployed:
    def as_dict(self) -> dict:
        return {"status": "deployed", "release": RID}


def _cfg(ssh: str = "deploy@prod", dest: str = "/srv/uqf", **kw):
    return make_config(artifact="x", ssh=ssh, dest=dest, profile="core", **kw)


def _entry(**kw) -> dict:
    return {"at": "2026-12-01T00:00:00+00:00", "status": "deployed", "release": RID, **kw}


# ------------------------------------------------------------ push options


def test_a_command_timeout_that_leaves_a_step_no_time_is_refused():
    """DEPLOY-1: the server ends a step KILL_AFTER + SLACK (15s) inside the
    budget, so 15 gave every step one second."""
    with pytest.raises(DeployError, match=r"--command-timeout must be more than 15s"):
        _cfg(command_timeout=15)
    assert _cfg(command_timeout=16).command_timeout == 16


def test_a_launcher_variable_the_release_would_refuse_is_refused_here():
    """DEPLOY2-18: UQF_Q_IMPL went in #1753; the release's own uqs refuses it."""
    with pytest.raises(DeployError, match=r"--launcher-env UQF_Q_IMPL: the release's uqs"):
        _cfg(launcher_env=["UQF_Q_IMPL=kdbx"])


def test_a_dest_is_held_in_one_spelling():
    """DEPLOY-9: `/srv/./uqf` and `/srv/uqf` are one --dest."""
    assert _cfg(dest="/srv/./uqf").dest == "/srv/uqf"


def test_an_empty_target_flag_is_refused_as_given(root):
    """DEPLOY2-2: `--target=` read as no name said "no deployment recorded"."""
    with pytest.raises(UqsUsageError, match="--target names nothing"):
        control.settings_for("", root)


def test_the_kept_lock_is_removed_as_the_account_that_owns_it():
    """DEPLOY-17: with --remote-user the lock is the service user's."""
    doubt = Doubt("start", "timed out", True, 0.0)
    assert "`ssh h sudo -n -u svc rm -r /d/deploy.lock`" in doubt.kept("h", "/d/deploy.lock", "svc")
    assert "`ssh h rm -r /d/deploy.lock`" in doubt.kept("h", "/d/deploy.lock")


# ------------------------------------------------------------ the target file

BASE = '[targets.prod]\nssh = "deploy@prod"\ndest = "/srv/uqf"\nprofile = "core"\n'


@pytest.mark.parametrize(
    ("line", "said"),
    [
        ('runtime = "crpyto"', "runtime 'crpyto' is not a runtime - one of: "),  # DEPLOY-2
        ("runtime = 5", "runtime 5 is not a runtime"),
        ('live = "false"', "live must be true or false, got 'false'"),  # DEPLOY-15
        ('restart = "no"', "restart must be true or false"),
        ('init_data = "no"', "init_data must be true or false"),
        ("keep = true", "keep must be a whole number, got True"),
        # DEPLOY2-15: was read a character at a time, then refused naming `S`
        ('launcher_env = "SITE_REGION=ldn"', 'launcher_env must be a list of "NAME=VALUE"'),
        ('launcher_env = { SITE_REGION = "ldn" }', 'launcher_env = ["SITE_REGION=ldn"]'),
    ],
)
def test_a_value_of_the_wrong_type_is_refused_naming_its_line(line, said):
    path = Path("deploy_targets.toml")
    with pytest.raises(DeployError) as caught:
        targets.validate(BASE + line + "\n", path)
    assert f"{path}, line 5: target prod: " in str(caught.value)
    assert said in str(caught.value)


def test_values_of_the_right_type_still_pass():
    text = BASE + 'runtime = "crypto"\nlive = true\nkeep = 2\nlauncher_env = ["SITE_REGION=ldn"]\n'
    got = targets.validate(text, Path("deploy_targets.toml"))["prod"]
    assert (got["live"], got["keep"], got["launcher_env"]) == (True, 2, ["SITE_REGION=ldn"])


def test_a_refusal_of_a_change_names_the_change_not_the_file_on_disk(root):
    """ERRMSG-10: the line is the changed text's, which is not on disk."""
    _declare(root, BASE)
    path = targets.declaration_path(root)
    with pytest.raises(DeployError) as caught:
        target_changes.set_keys(root, "prod", {"live": "false"}, "uqs target set prod live=false")
    assert str(caught.value).startswith(f"{path} as this change would write it, line ")
    assert path.read_text() == BASE


def test_unsetting_a_key_under_a_table_the_target_lacks_is_refused(root):
    """DEPLOY-18: `uqs target unset prod lables.tier` succeeded, changing nothing."""
    _declare(root, BASE + 'labels = { region = "ldn" }\n')
    with pytest.raises(DeployError, match="target prod sets no lables, so no lables.tier"):
        target_changes.set_keys(root, "prod", {"lables.tier": UNSET}, "uqs target unset")


@pytest.mark.parametrize(
    ("given", "kept"), [("+5", "+5"), ("-0", "-0"), ("5", 5), ("-5", -5), ("0x1F", "0x1F")]
)
def test_a_value_toml_would_spell_otherwise_stays_text(given, kept):
    """DEPLOY2-17: `+5` and `-0` came back `5` and `0`."""
    assert target_file.parse_value(given) == kept


# ------------------------------------------------------------ locks and renames


def test_worktrees_sharing_one_registry_through_symlinks_take_one_lock(tmp_path, monkeypatch):
    """RACES-1: the lock was beside each link, so two worktrees held two."""
    monkeypatch.delenv(targets.DECLARATION_ENV, raising=False)
    shared = tmp_path / "shared" / "deploy_targets.toml"
    shared.parent.mkdir()
    shared.write_text(BASE)
    a, b = tmp_path / "a", tmp_path / "b"
    for wt in (a, b):
        wt.mkdir()
        (wt / "deploy_targets.toml").symlink_to(shared)
    with target_changes.locked(a):
        with pytest.raises(DeployError, match="is being changed by another uqs"):
            with target_changes.locked(b, wait=0):
                pass
    links = (a / history.HISTORY, b / history.HISTORY)
    for link in links:
        link.symlink_to(shared.with_name(history.HISTORY))
    assert state.lock_beside(links[0]) == state.lock_beside(links[1])


@pytest.mark.parametrize("where", ["history", "file"])
def test_an_interrupted_rename_can_be_run_again_to_finish(root, monkeypatch, where):
    """RACES-6: the file was renamed before the history, so an interruption
    between left the history on the old name and the rename unrepeatable.
    Interrupted at either write, running it again finishes it."""
    _declare(root, BASE)
    history.record_adopted(root, "prod", "deploy@prod", "/srv/uqf", None, RID)

    def interrupted(*_args):
        raise KeyboardInterrupt

    with monkeypatch.context() as m:
        if where == "history":
            m.setattr(history, "rename_target", interrupted)
        else:
            real_write = state.write_atomic

            def file_interrupted(path, *args, **kw):
                if Path(path).name == targets.DECLARATION:
                    raise KeyboardInterrupt
                return real_write(path, *args, **kw)

            m.setattr(state, "write_atomic", file_interrupted)
        with pytest.raises(KeyboardInterrupt):
            target_changes.rename(root, "prod", "production", "uqs target rename")
    assert "prod" in targets.read(root), "the file is renamed last"
    target_changes.rename(root, "prod", "production", "uqs target rename")
    assert list(targets.read(root)) == ["production"]
    assert [e["target"] for e in history.read(root)] == ["production"]


def _checked(root: Path, target: str) -> None:
    rec = {"at": "2026-12-01T00:00:00+00:00", "reported_process": "rdb1", "ssh": "deploy@prod"}
    tunnel_record.record_checks(root, target, {"rdb1": rec})


def test_a_tunnel_check_follows_its_target_renamed_and_goes_with_it_removed(root):
    """DEPLOY-16: a rename left the record under the old name; a removed
    target's record waited for the next target given that name."""
    _declare(root, BASE + '\n[targets.uat]\nssh = "deploy@uat"\ndest = "/srv/uqf"\n')
    _checked(root, "prod")
    target_changes.rename(root, "prod", "production", "uqs target rename")
    assert list(tunnel_record.read_checks(root)) == ["production"]
    target_changes.remove(root, "production", "uqs target remove")
    assert tunnel_record.read_checks(root) == {}


# ------------------------------------------------------------ the history


def test_a_push_to_a_server_spelled_another_way_is_its_targets_last_deployment(root):
    """DEPLOY-3: registration took `prod` for `deploy@prod`; `uqs target
    list` and the defaults compared spellings, so showed nothing."""
    _declare(root, '[targets.prod]\nssh = "prod"\ndest = "/srv/uqf"\n')
    history.record(root, _cfg(), _Deployed(), say=lambda _: None)
    history.record(root, _cfg(ssh="prod"), _Deployed(), say=lambda _: None)
    assert [e["target"] for e in history.read(root)] == ["prod", "prod"]
    (row,) = history.target_rows(root)
    assert row["last_deployed"] is not None
    assert history.defaults(root) == {1}, "one server, one default"


def test_a_bare_host_target_is_not_last_deployed_to_a_release_at_another_fqdn(root):
    """FE2-2: `db1` showed a release that went only to `db1.other.example`."""
    _declare(root, '[targets.db1]\nssh = "db1"\ndest = "/srv/uqf"\n')
    history.history_path(root).write_text(
        json.dumps(
            {"deployments": [_entry(target="x", ssh="deploy@db1.other.example", dest="/srv/uqf")]}
        )
    )
    (row,) = history.target_rows(root)
    assert row["last_deployed"] is None


def test_a_failed_push_is_recorded_under_the_declared_target_and_registers_none(root):
    """A failed --ssh/--dest push was recorded with target null, so `uqs deploy history
    prod` hid exactly the failures an operator looks for."""

    class _Failed:
        def as_dict(self) -> dict:
            return {"release": RID, "status": "failed", "stage": "smoke"}

    _declare(root, '[targets.prod]\nssh = "prod"\ndest = "/srv/uqf"\n')
    history.record(root, _cfg(), _Failed(), say=lambda _: None)
    history.record(root, _cfg(dest="/srv/new"), _Failed(), say=lambda _: None)
    assert [e["target"] for e in history.read(root)] == ["prod", None]
    assert set(targets.read(root)) == {"prod"}, "a failure registers no target"


def test_a_push_to_a_new_dest_registers_a_target_of_its_own(root):
    """DEPLOY-7: a target with no dest matched every dest on its host."""
    _declare(root, '[targets.box]\nssh = "deploy@prod"\n')
    history.record(root, _cfg(dest="/srv/new"), _Deployed(), say=lambda _: None)
    assert targets.read(root)["prod-new"]["dest"] == "/srv/new"
    assert history.read(root)[-1]["target"] == "prod-new"


def test_target_resolves_a_server_by_the_name_its_history_lists(root):
    """DEPLOY2-19: `uqs deploy history uat-a` lists it; `--target uat-a` refused."""
    _declare(root, '[targets.other]\nssh = "x"\ndest = "/srv/x"\n')
    history.history_path(root).write_text(
        json.dumps({"deployments": [_entry(target="uat-a", ssh="deploy@uat1", dest="/srv/uqf")]})
    )
    found = history.latest(root, "uat-a")
    assert found is not None and found["ssh"] == "deploy@uat1"
    r = control.remote_for("uat-a", root)
    assert (r.name, r.host, r.dest) == ("uat-a", "deploy@uat1", "/srv/uqf")


def test_a_rollback_is_the_servers_latest_installation(root):
    """DEPLOY2-13: a rollback recorded nothing here."""
    _declare(root, BASE)
    history.record(root, _cfg(), _Deployed(), say=lambda _: None)
    history.record_rolled_back(root, _cfg(), {"rollback": "done", "from": RID, "to": OLD})
    last = history.latest(root, "prod")
    assert last is not None
    assert (last["release"], last["rolled_back_from"], last["status"]) == (
        OLD, RID, history.ROLLED_BACK,
    )  # fmt: skip
    assert last["target"] == "prod"
    assert history.defaults(root) == {1}


# ------------------------------------------------------------ prune


def _release(name: str, size: int = 1, **kw) -> dict:
    return {"release": name, "bytes": size, "status": "deployed", "previous_release": None,
            "runtimes": [], **kw}  # fmt: skip


def test_an_extraction_left_half_done_is_pruned():
    """DEPLOY-10: `.<rid>.partial` was kept as "not named like a release"."""
    partial = f".{OLD}.partial"
    listing = {"current": RID, "releases": [_release(RID), _release(partial, 700)]}
    got = prune.decide(listing, keep=0)
    assert got["removed"] == [partial] and got["freed_bytes"] == 700


def test_the_bytes_freed_count_the_runtimes_removed():
    """DEPLOY2-11: removed runtimes were never sized."""
    listing = {
        "current": RID,
        "releases": [_release(RID, 1)],
        "runtimes": [f"python/{SHA}"],
        "runtime_bytes": {f"python/{SHA}": 5000},
    }
    got = prune.decide(listing, keep=1)
    assert got["runtimes"]["removed"] == [f"python/{SHA}"] and got["freed_bytes"] == 5000
    text = prune.render({"prune": "done", **got})
    assert text.startswith("removed 0 release(s) and 1 runtime(s), 5000 bytes")


@pytest.mark.parametrize("spelling", ["dot", "link"])
def test_a_runtime_current_names_is_kept_however_its_dest_was_spelled(tmp_path, spelling):
    """DEPLOY-9: the listing matched deploy.env against the literal --dest,
    so a release pushed as `/x/./uqf`, or through a symlink, named no runtime
    and prune removed the runtime current runs on."""
    d = tmp_path / "uqf"
    (d / "releases" / RID).mkdir(parents=True)
    (d / "shared/runtimes/torq" / SHA).mkdir(parents=True)
    (d / "shared/runtimes/torq" / SHA / "q.k").write_text("x" * 10)
    os.symlink(f"releases/{RID}", d / "current")
    if spelling == "link":
        os.symlink(d, tmp_path / "via")
        pushed = tmp_path / "via"
    else:
        pushed = f"{tmp_path}/./uqf"
    env = f"export TORQHOME={pushed}/shared/runtimes/torq/{SHA}/torq\n"
    (d / "releases" / RID / "deploy.env").write_text(env)
    argv = [f"{d}/releases", f"{d}/current", f"{d}/shared/runtimes", "q", "torq", "python"]
    out = subprocess.run(
        [sys.executable, "-c", prune.LIST_PY, *argv], capture_output=True, text=True, check=True
    ).stdout
    listing = json.loads(out)
    assert listing["releases"][0]["runtimes"] == [f"torq/{SHA}"]
    assert listing["runtime_bytes"] == {f"torq/{SHA}": 10}
    assert prune.decide(listing, keep=1)["runtimes"]["removed"] == []


def test_a_push_to_another_qualified_host_does_not_take_the_bare_hosts_target(root):
    """DP1: `deploy@db1.eu` is not the declared `db1`; it is registered as itself."""
    _declare(root, '[targets.db1]\nssh = "db1"\ndest = "/srv/uqf"\n')
    history.record(
        root, _cfg(ssh="deploy@db1.eu", dest="/srv/uqf"), _Deployed(), say=lambda _: None
    )
    assert history.read(root)[-1]["target"] != "db1"
    assert history.latest(root, "db1") is None


def test_a_server_is_found_in_history_whatever_its_login_or_case(root):
    """DP5: host names are case-insensitive (#726); the login is not part of the machine."""
    history.record_adopted(root, "prod", "prod.example", "/srv/uqf", None, "adopted-1")
    for server in ("prod.example", "deploy@prod.example", "PROD.example"):
        found = history.latest(root, server)
        assert found is not None and found["release"] == "adopted-1", server


def test_two_servers_behind_one_host_on_different_ports_are_two(root):
    """Host and port: `localhost:2223` is not the newer `localhost:2222`."""
    history.record_adopted(root, "b", "ssh://deploy@localhost:2223", "/srv/b", None, "r1")
    history.record_adopted(root, "a", "ssh://deploy@localhost:2222", "/srv/a", None, "r2")
    found = history.latest(root, "ssh://deploy@localhost:2223")
    assert found is not None and found["dest"] == "/srv/b"
    other = history.latest(root, "localhost")  # port 22: neither
    assert other is None


def test_a_history_limit_past_the_deployments_shows_every_one(root):
    """It showed the newest limit-N of N, silently (hunt 1225)."""
    for n in range(3):
        history.record_adopted(root, f"t{n}", "deploy@prod", "/srv/uqf", None, RID)
    r = CliRunner().invoke(app, ["deploy", "history", "--json", "--limit", "4"])
    assert [d["target"] for d in json.loads(r.stdout)["deployments"]] == ["t2", "t1", "t0"]
