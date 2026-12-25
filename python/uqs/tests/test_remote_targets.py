"""`uqs --target NAME ...` and `uqs target ...` (#956).

The remote command is run for real: a stand-in `ssh` on PATH executes the
string the real ssh would hand the remote login shell, against a fake
deployment (`<dest>/current` -> a release with a deploy.env and a
`.venv/bin/uqs` that echoes what it was given). So quoting, the deploy.env
load and the release check are all exercised, not just the argv built.
"""

from __future__ import annotations

import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest
import typer
import typer.core
from typer.testing import CliRunner

from uqs.cli import app
from uqs.cli.common import safety, target_confirm
from uqs.cli.common.safety import ChangesState, Effect, ReadOnly
from uqs.cli.target import target as target_cli
from uqs.deploy import control, history, targets
from uqs.paths import UqsError

FAKE_SSH = """#!/bin/bash
cmd="${@: -1}"; host="${@: -2:1}"  # not ${args[-1]}: macOS's bash 3.2 has no negative index
[ "$host" = unreachable ] && { echo "ssh: connect to host unreachable" >&2; exit 255; }
exec bash -c "$cmd"
"""
FAKE_UQS = """#!/bin/bash
echo "release=$FAKE_RELEASE cwd=$(basename "$(pwd -P)")"
for a in "$@"; do echo "[$a]"; done
exit "${FAKE_EXIT:-0}"
"""


@pytest.fixture
def server(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "ssh").write_text(FAKE_SSH)
    (bin_dir / "ssh").chmod(0o755)
    release = tmp_path / "srv" / "releases" / "r7"
    (release / ".venv" / "bin").mkdir(parents=True)
    (release / "deploy.env").write_text("export FAKE_RELEASE=r7\n")
    (release / ".venv" / "bin" / "uqs").write_text(FAKE_UQS)
    (release / ".venv" / "bin" / "uqs").chmod(0o755)
    (tmp_path / "srv" / "current").symlink_to(release)
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ['PATH']}")
    declared = tmp_path / "deploy_targets.toml"
    declared.write_text(
        "# the operator's own comment\n"
        f'[targets.uat]\nssh = "svc@uat.example"\ndest = "{tmp_path / "srv"}"\n\n'
        '[targets.down]\nssh = "unreachable"\ndest = "/opt/uqf"\n\n'
        f'[targets.bare]\nssh = "h"\ndest = "{tmp_path / "none"}"\n'
    )
    monkeypatch.setenv(targets.DECLARATION_ENV, str(declared))
    return tmp_path


def _run(name: str, args: list[str], **kw) -> subprocess.CompletedProcess:
    r = control.remote_for(name, Path("."))
    return subprocess.run(
        control.ssh_argv(r, args, tty=False), capture_output=True, text=True, **kw
    )


@pytest.mark.parametrize(
    ("argv", "expected"),
    [
        (["--target", "uat", "summary"], ("uat", False, ["summary"])),
        (
            ["--debug", "--target=uat", "--yes", "stop", "x"],
            ("uat", True, ["--debug", "stop", "x"]),
        ),
        (
            ["--runtime", "fx", "--target", "uat", "logs"],
            ("uat", False, ["--runtime", "fx", "logs"]),
        ),
        # after the command it is the command's own, and nothing is forwarded
        (["query", "--target", "x"], (None, False, ["query", "--target", "x"])),
        (["summary"], (None, False, ["summary"])),
    ],
)
def test_the_target_is_read_from_the_global_options_only(argv, expected):
    assert control.split_global(argv) == expected


@pytest.mark.parametrize(
    ("args", "changes"),
    [
        (["status"], False),
        (["logs", "rdb1", "-f"], False),
        (["status", "--sort", "Process"], False),
        (["status", "-i"], True),
        (["status", "--interactive"], True),
        (["--runtime", "fx", "status", "-i"], True),
        (["query", "--proc", "rdb1", "1+1"], True),
        (["query", "--proc", "rdb1", "delete from `trade"], True),
        (["query", "--port", "6001", "exit 0"], True),
        (["query", "--raw", 'system"rm -rf /tmp/x"'], True),
        (["query", "select count i from trade"], True),
        (["query", "--help"], False),
        (["job", "runs", "show", "abc"], False),
        (["config", "sources", "check"], False),
        # alone it only reads; a word after it, or a group that does not run alone, still asks
        (["config", "sources"], False),
        (["config", "sources", "nosuch"], True),
        (["config", "sources", "--nosuch"], True),
        (["config"], True),
        (["cron"], True),
        (["--runtime", "fx", "graph"], False),
        (["start", "--help"], False),
        (["start", "piggy1"], True),
        (["stop"], True),
        (["job", "runs", "migrate"], True),
        (["job", "gaps", "crypto_markout", "--from", "2026-09-13"], False),
        (["job", "preview", "vectorize2"], False),
        (["job", "runs", "list"], False),
        (["job", "backfill", "demo_deals_backfill"], True),
        (["job", "new", "x"], True),
        (["connector", "status"], False),
        (["connector", "start", "crypto"], True),
        (["setup", "odbc", "status"], False),
        (["setup", "odbc", "env"], False),
        (["setup", "odbc", "install", "pkg.tar.gz"], True),
        (["setup", "odbc", "rollback"], True),
        (["config", "set", "rdb1", "port=1"], True),
        (["config", "sources", "stub"], True),
        # #2235: a dry run unless --apply, which asks on the server
        (["data", "seed"], False),
        (["data", "seed", "--apply"], False),
        (["data", "replay"], False),
        (["data", "replay", "--apply"], False),
        (["some-command-added-later"], True),
        (["stop", "--dry-run"], False),
        (["config", "set", "rdb1", "port=1", "-n"], False),
        (["job", "backfill", "demo_deals_backfill", "--dry-run"], True),
        # read-only, and missing from the lists until #1780
        (["connector", "logs", "kafka"], False),
        (["connector", "logs", "kafka", "-f"], False),
        (["override", "list"], False),
        (["job", "attachment", "contract", "list"], False),
        (["job", "attachment", "contract", "export", "-o", "c.json"], True),
        (["job", "attachment", "contract", "approve", "x"], True),
        # read-only, and unlisted until each command carried its own mark
        (["deploy", "history"], False),
        # an option's VALUE is no dry run and no help: the server's parser gives
        # it to --reason, and really starts rdb1 (#1780)
        (["start", "rdb1", "--override", "q-version-check", "--reason", "--dry-run"], True),
        (["start", "rdb1", "--override", "q-version-check", "--reason", "-n"], True),
        (["start", "rdb1", "--override", "q-version-check", "--reason", "--help"], True),
        (["start", "rdb1", "--override", "q-version-check", "--reason", "-h"], True),
        (["start", "rdb1", "--override", "q-version-check", "--reason=--dry-run"], True),
        # after `--` every word is positional, as Click reads it
        (["config", "set", "rdb1", "port=1", "--", "--dry-run"], True),
        (["start", "rdb1", "--dry-run"], False),
        (["--help"], False),
        (["job", "--help"], False),
        (["--runtime", "fx", "status"], False),
        (["exec", "rdb1", "1+1"], True),
        # what does not parse here asks: the server may read it otherwise
        (["status", "--no-such-option"], True),
        (["stop", "--no-such-option", "x", "--dry-run"], True),
        (["stop", "--dry-run", "--no-such-option"], True),
        # -h is --help (#1883); an older release that lacks it refuses it, running nothing
        (["start", "-h"], False),
        (["job"], True),  # a group, no command
        (["job", "runs", "show", "abc", "--dry-run"], True),  # show takes no --dry-run
        ([], False),
    ],
)
def test_what_changes_the_server_asks_first(args, changes):
    assert target_confirm.changes_the_server(args) is changes


def test_every_command_is_marked():
    """Each command states whether it may change the server, where it is
    declared (#1780): one that does not would ask under --target forever, and
    nobody would know it was never classified."""
    assert target_confirm.unmarked() == []


def test_an_unmarked_command_is_named():
    probe = typer.Typer()
    probe.command("reads", cls=ReadOnly)(lambda: None)
    probe.command("writes", cls=ChangesState)(lambda: None)
    probe.command("forgotten")(lambda: None)
    assert target_confirm.unmarked(typer.main.get_command(probe)) == ["forgotten"]


def test_the_marks_say_what_each_kind_of_command_does():
    effects = {
        "status": Effect.READ_ONLY,
        "connector logs": Effect.READ_ONLY,
        "data check": Effect.CONFIRMS_ON_SERVER,
        "query": Effect.CHANGES_STATE,
        "exec": Effect.CHANGES_STATE,
        "job attachment contract export": Effect.CHANGES_STATE,
    }
    for path, effect in effects.items():
        assert target_confirm.effect_of(target_confirm.find(path.split())) is effect, path


def test_arguments_reach_the_release_intact_with_its_deploy_env(server):
    expr = 'select [20] from t where sym=`a, x like "it\'s" ; $(rm -rf /)'
    done = _run("uat", ["query", "--proc", "rdb1", expr])
    assert done.returncode == 0, done.stderr
    assert done.stdout.splitlines() == [
        "release=r7 cwd=r7",
        "[query]",
        "[--proc]",
        "[rdb1]",
        f"[{expr}]",
    ]


def test_a_login_profile_s_banner_never_reaches_stdout(server, monkeypatch, tmp_path):
    """cliout#3: what `bash -l` sources printed ahead of a forwarded --json document."""
    (tmp_path / ".bash_profile").write_text('echo "Last login: banner"\n')
    monkeypatch.setenv("HOME", str(tmp_path))
    done = _run("uat", ["summary"])
    assert done.stdout.splitlines() == ["release=r7 cwd=r7", "[summary]"]
    assert "Last login: banner" in done.stderr


@pytest.mark.parametrize("shell", ["sh", "bash", "zsh", "tcsh", "csh"])
def test_any_login_shell_runs_the_remote_command(server, monkeypatch, tmp_path, shell):
    """Review of cliout#3: `bash -lc ... 3>&1 1>&2` was parsed by the account's own login
    shell, and csh refuses it ("Ambiguous output redirect"); only bash parses it now."""
    import shutil

    if shutil.which(shell) is None:
        pytest.skip(f"no {shell} here")
    (tmp_path / ".bash_profile").write_text('echo "Last login: banner"\n')
    monkeypatch.setenv("HOME", str(tmp_path))
    remote = control.remote_command(control.remote_for("uat", Path(".")), ["it's", "a b"])
    done = subprocess.run([shell, "-c", remote], capture_output=True, text=True, check=False)
    assert done.returncode == 0, done.stderr
    assert done.stdout.splitlines() == ["release=r7 cwd=r7", "[it's]", "[a b]"]
    assert "Last login: banner" in done.stderr


def test_a_deploy_env_that_refuses_stops_the_command(server):
    """`export VIA=...;` ended the `&&` chain: the release's uqs ran without its environment."""
    (server / "srv" / "releases" / "r7" / "deploy.env").write_text("return 1\n")
    done = _run("uat", ["start", "--profile", "essential"])
    assert done.returncode != 0
    assert "[start]" not in done.stdout


@pytest.mark.parametrize(
    ("args", "sent"),
    [
        (["status"], ["status"]),
        (["--runtime", "crypto", "status"], ["--runtime", "crypto", "status"]),
    ],
)
def test_only_the_runtime_flag_reaches_the_server(server, monkeypatch, capfd, args, sent):
    """runtimes#5: this machine's UQS_RUNTIME must not override the release's deploy.env
    runtime - every preset and cron child is given one; an explicit --runtime is sent."""
    monkeypatch.setenv("UQS_RUNTIME", "uqf")
    assert target_cli.forward("uat", False, args, interactive=False) == 0
    assert capfd.readouterr().out.splitlines()[1:] == [f"[{a}]" for a in sent]


def test_the_remote_exit_code_is_passed_through(server, monkeypatch):
    monkeypatch.setenv("FAKE_EXIT", "3")
    r = control.remote_for("uat", Path("."))
    assert control.run(r, ["summary"], tty=False) == 3


@pytest.mark.parametrize("code", [64, 66, 255])
def test_a_remote_uqs_exit_code_kept_for_ssh_or_the_checks_is_not_misread(
    server, monkeypatch, capfd, code
):
    """DEPLOY3-11: uqs passes on what torq.sh or q exited with, so a 255 or a 64
    of the remote command's own was reported as an unreachable target or a
    missing release. It is named and passed on as 1 instead."""
    monkeypatch.setenv("FAKE_EXIT", str(code))
    r = control.remote_for("uat", Path("."))
    assert control.run(r, ["summary"], tty=False) == 1
    assert f"the command exited {code}, a code uqs --target keeps" in capfd.readouterr().err


def test_an_unreachable_target_says_ssh_failed(server):
    with pytest.raises(UqsError, match="could not reach target down .* over ssh"):
        control.run(control.remote_for("down", Path(".")), ["summary"], tty=False)


def test_a_target_without_a_release_says_so(server):
    with pytest.raises(UqsError, match="target bare has no deployed release"):
        control.run(control.remote_for("bare", Path(".")), ["summary"], tty=False)
    with pytest.raises(UqsError, match="target bare has no deployed release"):
        control.current_release(control.remote_for("bare", Path(".")))


def test_check_names_the_running_release(server):
    assert control.current_release(control.remote_for("uat", Path("."))) == "r7"


def test_the_release_probe_is_bounded_past_the_connect(server):
    """ConnectTimeout bounds only the connect: a login shell or sudo that hangs
    held the probe, and a frontend tunnel request, for as long as it hung
    (frontend2 #6)."""
    r = control.remote_for("uat", Path("."))

    def hangs(argv, **kwargs):
        raise subprocess.TimeoutExpired(argv, kwargs["timeout"])

    with pytest.raises(UqsError, match=rf"no answer from .* within {r.connect_timeout + 30}s"):
        control.current_release(r, hangs)


def test_an_unknown_target_lists_the_declared_ones(server):
    with pytest.raises(
        UqsError,
        match="no target or deployed server 'nope' - `uqs target list` names them "
        ".*declares: bare, down, uat",
    ):
        control.remote_for("nope", Path("."))


def test_a_service_account_runs_it_as_push_does():
    r = control.Remote("uat", "h", "/srv/uqf", remote_user="svc")
    assert control.remote_command(r, ["summary"]).startswith("sudo -n -iu svc bash -c ")


def test_ssh_never_prompts_and_never_skips_host_key_checks():
    argv = control.ssh_argv(control.Remote("uat", "h", "/srv"), ["summary"], tty=True)
    assert argv[:6] == ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-t"]
    assert not any("StrictHostKeyChecking" in a for a in argv)


def test_a_change_without_a_terminal_needs_yes(server):
    with pytest.raises(UqsError, match="may change uat .* pass --yes"):
        target_cli.forward("uat", False, ["stop", "rdb1"], interactive=False)


def test_an_option_value_does_not_skip_confirmation(server):
    """The reproduction of #1780: `--reason --dry-run` gives --reason a value;
    it is no dry run, so without a terminal it needs --yes."""
    args = ["start", "rdb1", "--override", "q-version-check", "--reason", "--dry-run"]
    with pytest.raises(UqsError, match="may change uat .* pass --yes"):
        target_cli.forward("uat", False, args, interactive=False)


def test_a_dry_run_is_parsed_as_the_server_parses_it():
    """The local parse reads what the server's would: --reason takes the word."""
    args = ["start", "rdb1", "--override", "q-version-check", "--reason", "--dry-run"]
    p = target_confirm.parse(args)
    assert p is not None and p.path == ("start",)
    assert p.given("--reason") == "--dry-run" and p.given("--dry-run") is False


def test_connector_logs_runs_without_a_prompt_or_yes(server, capfd, monkeypatch):
    def no(*_a, **_k):
        raise AssertionError("asked")

    monkeypatch.setattr(target_cli.typer, "confirm", no)
    assert target_cli.forward("uat", False, ["connector", "logs", "kafka"], interactive=False) == 0
    assert "[logs]" in capfd.readouterr().out


def test_a_change_with_yes_runs(server, capfd):
    assert target_cli.forward("uat", True, ["stop", "rdb1"], interactive=False) == 0
    assert "[stop]" in capfd.readouterr().out


def test_a_declined_confirmation_runs_nothing(server, monkeypatch, terminal):
    """A no exits as every declined question does (#1885), running nothing."""
    monkeypatch.setattr(safety.typer, "confirm", lambda *_a, **_k: False)
    monkeypatch.setattr(target_cli.control, "run", lambda *_a, **_k: pytest.fail("ran"))
    assert target_cli.forward("uat", False, ["stop"], interactive=True) == safety.EXIT_DECLINED


def test_target_management_is_never_forwarded(server):
    with pytest.raises(UqsError, match="manages this machine's targets"):
        target_cli.forward("uat", True, ["target", "check", "uat"], interactive=False)


@pytest.mark.parametrize(
    ("args", "said"),
    [
        (["target", "list"], "manages this machine's targets"),
        (["--debug", "target", "list", "--json"], "manages this machine's targets"),
        (["list", "targets"], "lists this machine's targets"),  # the old spelling (#1728)
    ],
)
def test_listing_targets_is_never_forwarded(server, args, said):
    """A list is read-only and so forwarded, but the targets are this
    machine's: a remote's deploy_targets.toml is not what was asked for."""
    with pytest.raises(UqsError, match=f"{said} - run it without --target"):
        target_cli.forward("uat", True, args, interactive=False)


def test_other_kinds_of_list_are_still_forwarded(server, capfd):
    assert target_cli.forward("uat", False, ["process", "list"], interactive=False) == 0
    assert "[process]\n[list]" in capfd.readouterr().out


def test_list_targets_shows_each_target_and_its_last_deployment(server, tmp_path):
    history.record(Path("."), _cfg("svc@uat.example", str(tmp_path / "srv"), "uat"), _report("r7"))
    declared = Path(os.environ[targets.DECLARATION_ENV])
    declared.write_text(
        declared.read_text() + '\n[targets.prod]\nssh = "p"\ndest = "/srv/p"\n'
        'remote_user = "efx"\nlabels = { env = "prod" }\n'
    )
    result = CliRunner().invoke(app, ["target", "list", "--json"])
    assert result.exit_code == 0, result.output
    rows = {r["target"]: r for r in json.loads(result.output)["targets"]}
    assert list(rows) == ["bare", "down", "prod", "uat"]
    assert list(rows["prod"]) == ["target", "ssh", "dest", "remote_user", "labels", "last_deployed"]
    assert rows["prod"]["remote_user"] == "efx" and rows["prod"]["labels"] == {"env": "prod"}
    assert rows["uat"]["last_deployed"]["release"] == "r7"
    assert rows["down"]["last_deployed"] is None
    table = CliRunner().invoke(app, ["target", "list"], env={"COLUMNS": "200"}).output
    assert "last_deployed" in table and "svc@uat.example" in table


def test_list_targets_with_none_declared_says_how_to_add_one(tmp_path, monkeypatch):
    (tmp_path / "deploy_targets.toml").write_text("")
    monkeypatch.setenv(targets.DECLARATION_ENV, str(tmp_path / "deploy_targets.toml"))
    result = CliRunner().invoke(app, ["target", "list"], terminal_width=200)
    said = " ".join(result.output.split())  # rich wraps the long path
    assert result.exit_code == 0 and "add one with `uqs target add`" in said


def test_targets_are_listed_by_their_own_noun(server):
    """`uqs target list` (#1728); `targets` stays a kind for MCP's uqs_list and
    the old `uqs list targets`, for one release."""
    from uqs.stack.listing import LISTABLE_KINDS

    assert "targets" in LISTABLE_KINDS
    assert CliRunner().invoke(app, ["target", "list"]).exit_code == 0
    root = typer.main.get_command(app)
    assert isinstance(root, typer.core.TyperGroup)
    group = root.commands["target"]
    assert isinstance(group, typer.core.TyperGroup)
    assert set(group.commands) == {
        "add", "set", "unset", "rename", "remove", "edit", "log", "revert", "adopt",
        "list", "check", "shell", "config", "tunnel",
    }  # fmt: skip


def test_mcp_lists_targets_too():
    """The kind is registered from deploy/ (stack/ may not import deploy/), so
    the MCP front end must load that registration on its own, as the CLI does."""
    code = "import uqs.mcp, uqs.stack.listing as l; print('targets' in l.LISTABLE_KINDS)"
    env = {**os.environ, "PYTHONPATH": str(Path(control.__file__).parents[2])}
    done = subprocess.run(
        [sys.executable, "-c", code], capture_output=True, text=True, env=env, check=False
    )
    assert done.stdout.strip() == "True", done.stderr


def test_add_appends_and_remove_deletes_only_that_table(server):
    declared = Path(os.environ[targets.DECLARATION_ENV])
    before = declared.read_text()
    runner = CliRunner()
    added = runner.invoke(
        app, ["target", "add", "prod", "--ssh", "svc@prod", "--dest", "/srv/uqf",
              "--remote-user", "efx", "--label", "env=prod"],
    )  # fmt: skip
    assert added.exit_code == 0, added.output
    assert targets.read(Path("."))["prod"] == {
        "ssh": "svc@prod",
        "dest": "/srv/uqf",
        "remote_user": "efx",
        "labels": {"env": "prod"},
    }
    assert runner.invoke(app, ["target", "add", "prod", "--ssh", "x", "--dest", "/x"]).exit_code
    removed = runner.invoke(app, ["target", "remove", "prod", "--yes"])
    assert removed.exit_code == 0, removed.output
    assert declared.read_text().rstrip("\n") == before.rstrip("\n"), "comments and others kept"


def test_add_refuses_a_destination_that_could_reach_a_shell(server):
    declared = Path(os.environ[targets.DECLARATION_ENV])
    before = declared.read_text()
    bad = CliRunner().invoke(
        app, ["target", "add", "x", "--ssh", "-oProxyCommand=sh", "--dest", "/d"]
    )
    assert bad.exit_code and declared.read_text() == before


def test_a_pushed_target_may_carry_labels(server, tmp_path):
    declared = Path(os.environ[targets.DECLARATION_ENV])
    declared.write_text(
        '[targets.prod]\nssh = "h"\ndest = "/srv"\nprofile = "essential"\n'
        'labels = { env = "prod" }\n'
    )
    (cfg,) = targets.configs("prod", str(tmp_path / "a.tar.gz"), {}, True, tmp_path)
    assert cfg.target == "prod"


def test_target_through_the_app_is_refused_rather_than_run_here():
    """Only the entry point forwards; reached any other way, --target must not
    run the command on this machine."""
    result = CliRunner().invoke(app, ["--target", "uat", "summary"])
    assert result.exit_code == 2, "a usage error (#1885)"


def test_the_entry_point_forwards(server):
    env = {**os.environ, "PYTHONPATH": str(Path(control.__file__).parents[2])}
    done = subprocess.run(
        [
            sys.executable,
            "-c",
            "from uqs.cli import main; main()",
            "--target",
            "uat",
            "logs",
            "rdb1",
        ],
        capture_output=True,
        text=True,
        env=env,
        stdin=subprocess.DEVNULL,
        check=False,
        timeout=60,
    )
    assert done.returncode == 0, done.stderr
    assert "[logs]" in done.stdout and "[rdb1]" in done.stdout


# ------------------------------------------------ history and defaults


def _cfg(host: str, dest: str, target: str | None = None, user: str | None = None):
    from types import SimpleNamespace

    return SimpleNamespace(
        ssh=host, dest=dest, remote_user=user, target=target, runtime="uqf", profile="essential"
    )


def _report(release: str, status: str = "deployed"):
    from types import SimpleNamespace

    return SimpleNamespace(
        as_dict=lambda: {
            "release": release, "revision": "abc", "profile": "essential",
            "status": status, "stage": "done" if status == "deployed" else "verify", "error": "",
        }
    )  # fmt: skip


def test_a_push_is_recorded_and_its_server_registered(server):
    root = Path(".")
    history.record(root, _cfg("svc@new.example", "/srv/new", user="efx"), _report("r1"))
    (entry,) = history.read(root)
    assert (entry["target"], entry["release"], entry["status"]) == (
        "new-example-new",
        "r1",
        "deployed",
    )
    assert targets.read(root)["new-example-new"] == {
        "ssh": "svc@new.example",
        "dest": "/srv/new",
        "remote_user": "efx",
    }
    # a second push there reuses that target rather than declaring another
    history.record(root, _cfg("svc@new.example", "/srv/new", user="efx"), _report("r2"))
    assert sorted(targets.read(root)) == ["bare", "down", "new-example-new", "uat"]
    assert [e["target"] for e in history.read(root)] == ["new-example-new", "new-example-new"]


def test_a_failed_push_is_recorded_and_registers_nothing(server):
    root = Path(".")
    history.record(root, _cfg("svc@other", "/srv/o"), _report("r1", status="failed"))
    assert history.read(root)[0]["status"] == "failed"
    assert "other" not in targets.read(root)


def test_a_push_to_a_declared_target_keeps_its_name(server):
    root = Path(".")
    uat = targets.read(root)["uat"]
    history.record(root, _cfg(uat["ssh"], uat["dest"]), _report("r9"))
    assert history.read(root)[0]["target"] == "uat"


def test_a_server_resolves_to_its_latest_successful_deployment(server):
    root = Path(".")
    history.record(root, _cfg("svc@box", "/srv/a"), _report("r1"))
    history.record(root, _cfg("svc@box", "/srv/b"), _report("r2"))
    history.record(root, _cfg("svc@box", "/srv/c"), _report("r3", status="failed"))
    r = control.remote_for("box", root)
    assert (r.host, r.dest) == ("svc@box", "/srv/b"), "the latest that DEPLOYED"
    assert control.remote_for(None, root).dest == "/srv/b", "no name: the latest of all"
    assert history.defaults(root) == {0, 1}, "each host and dest's latest is a default"


def test_with_nothing_deployed_no_name_is_refused(server):
    with pytest.raises(UqsError, match="no deployment recorded"):
        control.remote_for(None, Path("."))


def test_recording_never_fails_the_deployment(server, monkeypatch):
    monkeypatch.setenv(history.HISTORY_ENV, "/proc/no/such/dir/history.json")
    history.record(Path("."), _cfg("svc@x", "/srv/x"), _report("r1"))  # warns, does not raise


def test_deploy_history_marks_each_servers_default(server):
    root = Path(".")
    history.record(root, _cfg("svc@box", "/srv/a"), _report("r1"))
    history.record(root, _cfg("svc@box", "/srv/a"), _report("r2"))
    out = CliRunner().invoke(app, ["deploy", "history"], terminal_width=200).output
    lines = [ln for ln in out.splitlines() if " r1 " in ln or " r2 " in ln]
    assert "*" in lines[0] and "r2" in lines[0], "newest first, and it is the default"
    assert "*" not in lines[1]


def test_deploy_list_is_gone_and_deploy_help_names_history(server):
    """`deploy list` was renamed `deploy history` (#1418) with no alias: the old
    path is refused, and the group's help offers the new one, saying the
    history is this machine's."""
    old = CliRunner().invoke(app, ["deploy", "list"])
    assert old.exit_code != 0 and "No such command" in old.output
    root = typer.main.get_command(app)
    assert isinstance(root, typer.core.TyperGroup)
    deploy = root.commands["deploy"]
    assert isinstance(deploy, typer.core.TyperGroup)
    assert "history" in deploy.commands and "list" not in deploy.commands
    summary = (deploy.commands["history"].help or "").splitlines()[0]
    assert summary == "Show deployment history recorded on this machine, newest first."


def test_shell_opens_in_the_release_with_its_environment(server):
    r = control.remote_for("uat", Path("."))
    script = control.shell_command(r).replace(
        'exec "${SHELL:-bash}" -i', 'echo "$UQS_TARGET $FAKE_RELEASE"; command -v uqs'
    )
    done = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=False)
    assert done.returncode == 0, done.stderr
    assert "uat r7" in done.stdout and "/current/.venv/bin/uqs" in done.stdout


def test_dry_runs_of_add_and_remove_check_and_write_nothing(server):
    """`uqs target add/remove --dry-run` (#1732): an add is checked as a real
    one is - a bad ssh destination is still refused - and the file is unchanged."""
    declared = Path(os.environ[targets.DECLARATION_ENV])
    before = declared.read_text()
    runner = CliRunner()
    added = runner.invoke(
        app, ["target", "add", "prod", "--ssh", "svc@prod", "--dest", "/srv/uqf", "-n"]
    )
    assert added.exit_code == 0, added.output
    assert "dry run: nothing was changed" in added.output
    assert declared.read_text() == before
    bad = runner.invoke(
        app, ["target", "add", "x", "--ssh", "-oProxyCommand=sh", "--dest", "/d", "-n"]
    )
    assert bad.exit_code and declared.read_text() == before
    some = next(iter(targets.read(Path("."))))
    removed = runner.invoke(app, ["target", "remove", some, "--dry-run"])
    assert removed.exit_code == 0, removed.output
    assert declared.read_text() == before


def test_a_label_that_is_not_text_is_listed_as_the_file_spells_it(server):
    """#3182: `labels = { live = true }` was listed as Python's "True"."""
    declared = Path(os.environ[targets.DECLARATION_ENV])
    declared.write_text(
        declared.read_text() + '\n[targets.prod]\nssh = "p"\ndest = "/srv/p"\n'
        "labels = { live = true, tier = 2, cost = 1.5 }\n"
    )
    result = CliRunner().invoke(app, ["target", "list", "--json"])
    rows = {r["target"]: r for r in json.loads(result.output)["targets"]}
    assert rows["prod"]["labels"] == {"live": "true", "tier": "2", "cost": "1.5"}


def test_list_targets_refuses_labels_that_are_not_a_table(server, log_text):
    """#2026: `labels = "prod"` was accepted, then the listing crashed with
    AttributeError. It is refused now, naming the file and its line."""
    declared = Path(os.environ[targets.DECLARATION_ENV])
    declared.write_text(
        declared.read_text() + '\n[targets.prod]\nssh = "p"\ndest = "/srv/p"\nlabels = "prod"\n'
    )
    result = CliRunner().invoke(app, ["target", "list", "--json"])
    assert result.exit_code != 0
    assert not isinstance(result.exception, AttributeError), result.exception
    assert "target prod: labels must be a table" in log_text()


# ------------------------------------------- one --yes, passed on (#2247)


def _asking_leaves() -> list[tuple[str, ...]]:
    """Every visible command that takes --yes, but `target ...`, which
    --target refuses: it manages this machine's targets."""
    found: list[tuple[str, ...]] = []

    def walk(cmd, path: tuple[str, ...]) -> None:
        subs = target_confirm.subcommands(cmd)
        if not subs and path and target_confirm.takes_yes(cmd) and path[0] != "target":
            found.append(path)
        for name, sub in subs.items():
            if not getattr(sub, "hidden", False):
                walk(sub, (*path, name))

    walk(target_confirm.root_command(), ())
    return found


def test_every_command_that_asks_is_found():
    leaves = {" ".join(p) for p in _asking_leaves()}
    assert {"data migrate", "data alter", "job remove", "job attachment add", "clean"} <= leaves


@pytest.mark.parametrize("path", _asking_leaves(), ids=" ".join)
def test_target_yes_reaches_every_command_that_takes_yes(server, monkeypatch, path):
    """`uqs --target T --yes CMD` answered the local question only, unless CMD
    confirmed on the server: `data migrate --apply`, `job remove` and the rest
    asked again there, and without a terminal refused. One --yes answers it."""
    sent: list[list[str]] = []
    monkeypatch.setattr(control, "run", lambda r, args, **_: sent.append(list(args)) or 0)
    assert target_cli.forward("uat", True, [*path], interactive=False) == 0
    assert sent == [[*path, "--yes"]]
    sent.clear()
    assert target_cli.forward("uat", True, [*path, "-y"], interactive=False) == 0
    assert sent == [[*path, "-y"]], "given once, it is not given twice"


def test_target_yes_goes_before_a_double_dash(server, monkeypatch):
    sent: list[list[str]] = []
    monkeypatch.setattr(control, "run", lambda r, args, **_: sent.append(list(args)) or 0)
    argv = ["job", "remove", "--", "fx_rates"]
    target_cli.forward("uat", True, argv, interactive=False)
    assert sent == [["job", "remove", "--yes", "--", "fx_rates"]]


def test_a_server_found_through_a_declared_targets_history_keeps_its_launch_settings(server):
    """DP4: `--target HOST` for an adopted source-mode release was reached as a pushed one."""
    root = Path(".")
    declared = targets.declaration_path(root)
    declared.write_text(
        declared.read_text() + '\n[targets.src]\nssh = "svc@src.example"\ndest = "/opt/src"\n'
        'launch_mode = "source"\nlaunch_python = "/opt/py/bin/python"\n'
        'launch_env_file = "/opt/src/env"\nconnect_timeout = 30\n'
    )
    history.record_adopted(root, "src", "svc@src.example", "/opt/src", None, "adopted-1")
    r = control.remote_for("src.example", root)
    assert (r.name, r.launch_mode, r.launch_python, r.connect_timeout) == (
        "src", "source", "/opt/py/bin/python", 30,
    )  # fmt: skip


@pytest.mark.parametrize(
    "daemon",
    ["nohup sleep 60 >/dev/null 2>&1 &", "(sleep 60; :) >/dev/null 2>&1 &"],
    ids=["a program", "a subshell"],
)
def test_nothing_the_profile_leaves_running_holds_ssh_s_output(server, monkeypatch, daemon):
    """The login shell held ssh's stdout on fd 3, so what its profile started - ssh-agent,
    any daemon - did too, and `uqs --target` printed its answer and never returned."""
    pid = server / "pid"
    profile = f'echo "Last login: banner"\n{daemon}\necho $! > "{pid}"\n'
    (server / ".bash_profile").write_text(profile)
    monkeypatch.setenv("HOME", str(server))
    monkeypatch.setenv("TMPDIR", str(server))
    try:
        done = _run("uat", ["summary"], timeout=20)
    finally:
        os.kill(int(pid.read_text()), signal.SIGTERM)
    assert done.stdout.splitlines() == ["release=r7 cwd=r7", "[summary]"]
    assert "Last login: banner" in done.stderr
    assert not list(server.glob("tmp.*")), "and the pipe's directory is gone"


def test_a_server_with_nowhere_for_the_pipe_still_runs_the_command(server, monkeypatch):
    (server / "bin" / "mktemp").write_text("#!/bin/sh\nexit 1\n")
    (server / "bin" / "mktemp").chmod(0o755)
    monkeypatch.setenv("FAKE_EXIT", "3")
    done = _run("uat", ["summary"], input="")
    assert done.returncode == 3 and "[summary]" in done.stdout
    assert "no temporary directory" in done.stderr, "a --json document may not be alone"


def test_the_command_ends_when_ssh_goes_away(server):
    """Its reader gone, a writer gets SIGPIPE: `logs -f` must not run on for ever."""
    (server / "srv/releases/r7/.venv/bin/uqs").write_text(
        "#!/bin/bash\nwhile :; do echo line; sleep 0.05; done\n"
    )
    remote = control.remote_command(control.remote_for("uat", Path(".")), ["logs", "-f"])
    with subprocess.Popen(["bash", "-c", remote], stdout=subprocess.PIPE) as p:
        assert p.stdout and p.stdout.readline() == b"line\n"
        p.stdout.close()
        p.wait(20)


@pytest.mark.parametrize("signum", [signal.SIGTERM, signal.SIGHUP])
def test_a_command_ended_early_leaves_no_pipe_behind(server, monkeypatch, signum):
    """Ended during the profile, and during the command."""
    monkeypatch.setenv("HOME", str(server))
    monkeypatch.setenv("TMPDIR", str(server / "t"))
    monkeypatch.setenv("PATH", f"/usr/bin:/bin:{os.environ['PATH']}")  # macOS's own mktemp aside
    (server / "t").mkdir()
    (server / "bin/mktemp").write_text('#!/bin/sh\nmkdir "$TMPDIR/d" && echo "$TMPDIR/d"\n')
    (server / "bin/mktemp").chmod(0o755)
    monkeypatch.setenv("PATH", f"{server / 'bin'}:{os.environ['PATH']}")
    ready = server / "ready"
    wait = f'touch "{ready}"; sleep 1\n'
    uqs = server / "srv/releases/r7/.venv/bin/uqs"
    remote = control.remote_command(control.remote_for("uat", Path(".")), ["summary"])
    for profile, command in ((wait, "#!/bin/bash\n"), ("", f"#!/bin/bash\n{wait}")):
        ready.unlink(missing_ok=True)
        (server / ".bash_profile").write_text(profile)
        uqs.write_text(command)
        with subprocess.Popen(["bash", "-c", remote], stdout=subprocess.DEVNULL) as p:
            deadline = time.monotonic() + 15
            while not ready.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            assert ready.exists()
            if command.endswith("sleep 1\n"):
                assert not list((server / "t").iterdir()), "gone as soon as it is open"
            p.send_signal(signum)
            p.wait(15)
        assert not list((server / "t").iterdir())
