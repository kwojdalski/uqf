"""`uqs target adopt`: a release copied onto a server by hand (#1756).

The "server" is a temporary directory and `ssh` a stand-in that runs the
remote command here (as in test_remote_targets.py), so the survey's and the
move's shell text run for real. The copied tree is a uqf-shaped source tree
with no .venv and no deploy.env - what scp of a checkout leaves - whose
`python -m uqs` echoes what it was asked, and whose `uqs.cli` imports or not
as each test needs.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs.cli import app
from uqs.deploy import control, history, target_changelog, targets

FAKE_SSH = """#!/bin/bash
cmd="${@: -1}"; host="${@: -2:1}"
[ "$host" = unreachable ] && { echo "ssh: connect to host unreachable" >&2; exit 255; }
exec bash -c "$cmd"
"""
MAIN = 'import sys\nprint("copied uqs ran:", " ".join(sys.argv[1:]))\n'
DECLARED = "# this workstation's targets\n"


@pytest.fixture
def server(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """<tmp>/srv: a uqf tree copied by hand, and the workstation's files."""
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "ssh").write_text(FAKE_SSH)
    (bin_dir / "ssh").chmod(0o755)
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ['PATH']}")
    srv = tmp_path / "srv"
    pkg = srv / "python" / "uqs" / "src" / "uqs"
    pkg.mkdir(parents=True)
    (pkg / "__init__.py").write_text("")
    (pkg / "__main__.py").write_text(MAIN)
    (pkg / "cli.py").write_text("")
    (srv / "output" / "uqs").mkdir(parents=True)
    (srv / "output" / "uqs" / "setenv.sh").write_text("export COPIED=1\n")
    (srv / "src").mkdir()
    (srv / ".hidden").write_text("dotfiles move too\n")
    declared = tmp_path / "deploy_targets.toml"
    declared.write_text(DECLARED)
    monkeypatch.setenv(targets.DECLARATION_ENV, str(declared))
    monkeypatch.delenv(history.HISTORY_ENV, raising=False)
    return srv


@pytest.fixture
def logged():
    from loguru import logger

    lines: list[str] = []
    sink = logger.add(lambda m: lines.append(str(m)), level="WARNING", format="{message}")
    yield lines
    logger.remove(sink)


def _tree(root: Path) -> list[str]:
    return sorted(str(p.relative_to(root)) for p in root.rglob("*"))


def _adopt(srv: Path, *extra: str, input: str | None = None):
    argv = ["target", "adopt", "lvc", "--ssh", "svc@lvc", "--dest", str(srv)]
    return CliRunner().invoke(app, [*argv, *extra], input=input, terminal_width=200)


def _flat(text: str) -> str:
    """Without whitespace: rich wraps long paths wherever the console ends."""
    return "".join(text.split())


def _has(said: str, *parts: str) -> bool:
    return all(_flat(p) in _flat(said) for p in parts)


def test_a_dry_run_reports_source_mode_and_writes_nothing(server, tmp_path):
    before = _tree(tmp_path)
    r = _adopt(server, "--launch-python", sys.executable, "--dry-run")
    assert r.exit_code == 0, r.output
    assert _has(
        r.output,
        "launches from source: no .venv/bin/uqs",
        f"environment {server}/output/uqs/setenv.sh (from output/uqs/setenv.sh)",
        f"--launch-python: {sys.executable} - imports uqf",
        "would move what",
        f"link {server}/current -> releases/adopted-",
        'launch_mode = "source"',
        f'launch_env_file = "{server}/current/output/uqs/setenv.sh"',
        "dry run: nothing was changed. Run it again without --dry-run",
    )
    assert _tree(tmp_path) == before, "nothing written on the server or here"
    assert (tmp_path / "deploy_targets.toml").read_text() == DECLARED


def test_apply_links_the_release_saves_the_target_and_it_then_runs(server, tmp_path):
    r = _adopt(server, "--launch-python", sys.executable, "--yes")
    assert r.exit_code == 0, r.output
    (release,) = (server / "releases").iterdir()
    assert release.name.startswith("adopted-")
    assert (server / "current").readlink() == Path("releases") / release.name
    assert sorted(p.name for p in server.iterdir()) == ["current", "releases"]
    assert (release / ".hidden").is_file() and (release / "python" / "uqs").is_dir()
    saved = targets.read(Path("."))["lvc"]
    assert saved == {
        "ssh": "svc@lvc",
        "dest": str(server),
        "launch_mode": "source",
        "launch_python": sys.executable,
        "launch_env_file": f"{server}/current/output/uqs/setenv.sh",
    }
    assert (tmp_path / "deploy_targets.toml").read_text().startswith(DECLARED)
    assert target_changelog.read_log(Path("."))[-1]["kind"] == target_changelog.ADOPTED
    (entry,) = history.read(Path("."))
    assert (entry["target"], entry["status"], entry["release"]) == (
        "lvc", "adopted", release.name,
    )  # fmt: skip
    assert history.latest(Path("."), "lvc") == entry, "it is the server's default"
    shown = CliRunner().invoke(app, ["deploy", "history", "--json"])
    assert json.loads(shown.output)["deployments"][0]["status"] == "adopted"
    # `uqs --target lvc ...` now reaches it, from source, through the entry point
    env = {**os.environ, "PYTHONPATH": str(Path(control.__file__).parents[2])}
    done = subprocess.run(
        [sys.executable, "-c", "from uqs.cli import main; main()", "--target", "lvc", "status"],
        capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL, check=False,
        timeout=60,
    )  # fmt: skip
    assert done.returncode == 0, done.stderr
    assert "copied uqs ran: status" in done.stdout


def test_it_refuses_when_no_python_imports_uqfs_dependencies(server, tmp_path, logged):
    pkg = server / "python" / "uqs" / "src" / "uqs"
    (pkg / "cli.py").write_text("import a_dependency_nobody_installed\n")
    before = _tree(tmp_path)
    r = _adopt(server, "--launch-python", sys.executable, "--yes")
    said = r.output + "".join(logged)
    assert r.exit_code == 1
    assert _has(
        said,
        "no Python on the server imports uqf's dependencies (import uqs.cli)",
        f"--launch-python {sys.executable}: ModuleNotFoundError",
        "PATH ",  # every probe is named
    ), said
    assert _tree(tmp_path) == before


def test_a_pushed_release_already_linked_is_saved_as_is(server, tmp_path):
    release = server / "releases" / "20260101T000000Z-abcdefabcdef"
    (release / ".venv" / "bin").mkdir(parents=True)
    (release / ".venv" / "bin" / "uqs").write_text("#!/bin/bash\n")
    (release / ".venv" / "bin" / "uqs").chmod(0o755)
    (release / "deploy.env").write_text("")
    (server / "current").symlink_to(Path("releases") / release.name)
    r = _adopt(server)
    assert r.exit_code == 0, r.output
    assert _has(r.output, "launches as pushed")
    assert targets.read(Path("."))["lvc"] == {"ssh": "svc@lvc", "dest": str(server)}
    assert history.read(Path("."))[0]["release"] == release.name


def _pushed(release: Path) -> Path:
    (release / ".venv" / "bin").mkdir(parents=True)
    (release / ".venv" / "bin" / "uqs").write_text("#!/bin/bash\n")
    (release / ".venv" / "bin" / "uqs").chmod(0o755)
    (release / "deploy.env").write_text("")
    return release


def test_a_pushed_release_under_releases_without_current_is_linked_not_moved(server, tmp_path):
    """#2581: moving it broke its .venv's absolute shebangs."""
    release = _pushed(server / "releases" / "20261001T000000Z-abcdefabcdef")
    r = _adopt(server, "--release-dir", str(release), "--yes")
    assert r.exit_code == 0, r.output
    assert sorted(p.name for p in (server / "releases").iterdir()) == [release.name]
    assert (server / "current").readlink() == Path("releases") / release.name
    assert history.read(Path("."))[0]["release"] == release.name


def test_a_pushed_release_elsewhere_is_refused_rather_than_moved(server, tmp_path, logged):
    release = _pushed(tmp_path / "elsewhere")
    before = _tree(tmp_path)
    r = _adopt(server, "--release-dir", str(release), "--yes")
    assert r.exit_code == 1
    assert _has(r.output + "".join(logged), "is a pushed release, whose .venv would break")
    assert _tree(tmp_path) == before


def test_without_yes_it_asks_and_a_no_changes_nothing(server, tmp_path, logged, terminal):
    before = _tree(tmp_path)
    r = _adopt(server, "--launch-python", sys.executable, input="n\n")
    assert r.exit_code == 1 and _has(r.output + "".join(logged), "nothing was changed")
    assert _tree(tmp_path) == before


def test_a_declared_name_is_refused(server, logged):
    (Path(os.environ[targets.DECLARATION_ENV])).write_text(
        f'[targets.lvc]\nssh = "x"\ndest = "{server}"\n'
    )
    r = _adopt(server)
    assert r.exit_code == 1 and "target lvc is already declared" in "".join(logged)


def test_a_declaration_path_that_does_not_exist_is_refused(server, tmp_path, logged, monkeypatch):
    typo = tmp_path / "deploy_targts.toml"
    monkeypatch.setenv(targets.DECLARATION_ENV, str(typo))
    r = _adopt(server, "--launch-python", sys.executable, "--yes")
    assert r.exit_code == 1 and _has("".join(logged), f"{typo} does not exist")
    assert not typo.exists() and not (server.parent / "current").exists()


def test_a_relative_path_is_refused(server, logged):
    r = _adopt(server, "--launch-python", "bin/python3")
    assert r.exit_code == 1 and "must be an absolute path on the server" in "".join(logged)


def test_apply_onto_an_inspection_servers_ssh_and_dest_is_refused(
    server, tmp_path, logged, monkeypatch
):
    """#2231: adopting under a NEW name is still the inspection-only server -
    it is matched by its ssh and dest - and --yes does not get past it."""
    from uqs.deploy import adopt

    Path(os.environ[targets.DECLARATION_ENV]).write_text(
        f'[targets.prd]\nssh = "deploy@lvc"\ndest = "{server}"\ninspection = true\n'
    )

    def never(*_a, **_k):
        raise AssertionError("an inspection-only server was changed")

    monkeypatch.setattr(adopt, "apply", never)
    before = _tree(tmp_path)
    r = _adopt(server, "--launch-python", sys.executable, "--yes")
    assert r.exit_code == 1, r.output
    said = "".join(logged)
    assert "target prd is in inspection mode" in said
    assert "`uqs target adopt` is refused" in said
    assert _tree(tmp_path) == before
    # the dry run still reports what the server holds
    assert _adopt(server, "--launch-python", sys.executable, "--dry-run").exit_code == 0


def test_apply_is_refused_while_a_deployment_holds_the_lock(server, tmp_path, logged):
    """#2980: moving <dest>'s contents would carry a push in flight's lock away."""
    (server / "deploy.lock").mkdir()
    (server / "deploy.lock" / "owner").write_text("2026-10-08 push R by ops@h pid 9\n")
    before = _tree(server)
    r = _adopt(server, "--launch-python", sys.executable, "--yes")
    assert r.exit_code != 0
    assert _has("\n".join(logged) + r.output, "another deployment holds")
    assert _tree(server) == before, "nothing moved, and the lock is the push's still"


def test_apply_leaves_a_pushs_staging_where_it_is_and_releases_its_own_lock(server):
    (server / "staging").mkdir()
    r = _adopt(server, "--launch-python", sys.executable, "--yes")
    assert r.exit_code == 0, r.output
    assert sorted(p.name for p in server.iterdir()) == ["current", "releases", "staging"]


def test_an_env_file_naming_paths_in_the_tree_it_moves_is_refused(server, tmp_path, logged):
    """setenv.sh names the tree's own absolute paths: after the move every one was gone,
    and `uqs --target` refused - though the survey said nothing was wrong."""
    (server / "output" / "uqs" / "setenv.sh").write_text(
        f"export TORQHOME={server}/lib/torq\nexport UQF_ROOT='{server}'\n"
        f"export TORQDATA={server}/shared/data\nexport LOGS={server}/current/logs\n"
        f"# OLD={server}/old\necho moving {server}/x\n"
    )
    before = _tree(tmp_path)
    r = _adopt(server, "--launch-python", sys.executable, "--yes")
    said = r.output + "".join(logged)
    assert r.exit_code == 1, said
    assert _has(said, "sets TORQHOME, UQF_ROOT to paths inside", "--launch-env-file"), said
    assert "OLD" not in said, "a comment or an echo is not an assignment"
    assert _tree(tmp_path) == before, "nothing moved"


def test_a_move_that_fails_part_way_puts_everything_back(server, tmp_path, logged):
    """One item that would not move left the tree half in releases/adopted-*, no
    current, a message saying current was linked, and a re-run that could not mend it."""
    stuck = server / "zzz_site"
    stuck.mkdir()
    stuck.chmod(0o555)  # a directory with no write access cannot be renamed into another
    try:
        before = _tree(server)
        r = _adopt(server, "--launch-python", sys.executable, "--yes")
        said = r.output + "".join(logged)
        assert r.exit_code == 1, said
        assert _has(said, "could not move", "is unchanged") and "WAS changed" not in said
        assert _tree(server) == before
    finally:
        stuck.chmod(0o755)
    assert _adopt(server, "--launch-python", sys.executable, "--yes").exit_code == 0


# ------------------------------------------------------------ --json (#3088 item 41)


def test_json_without_yes_is_refused_before_the_server_is_reached(server, monkeypatch, terminal):
    monkeypatch.setattr("sys.argv", ["uqs", "--json"])  # json_requested reads it
    before = _tree(server)
    r = _adopt(server, "--launch-python", sys.executable, "--json", input="y\n")
    doc = json.loads(r.stdout)
    assert r.exit_code == 1 and doc["ok"] is False, r.output
    assert "--json cannot ask for confirmation: add --yes to adopt it" in doc["error"]
    assert _tree(server) == before and "lvc" not in targets.read(Path("."))


def test_json_is_the_plan_then_what_was_adopted(server):
    planned = _adopt(server, "--launch-python", sys.executable, "--dry-run", "--json")
    doc = json.loads(planned.stdout)
    assert planned.exit_code == 0 and doc["dry_run"] is True and doc["adopted"] is None
    assert doc["mode"] == "source" and doc["entry"]["ssh"] == "svc@lvc"
    done = _adopt(server, "--launch-python", sys.executable, "--yes", "--json")
    doc = json.loads(done.stdout)
    assert done.exit_code == 0 and doc["dry_run"] is False and doc["ok"] is True, done.output
    (release,) = (server / "releases").iterdir()
    assert doc["adopted"] == release.name


@pytest.mark.parametrize("name", ["v;x", "a b", "it's", "a$(touch pwned)b", "a&b|c", "x*[?]"])
def test_the_lock_is_removed_however_the_dest_is_spelled(tmp_path, name):
    """The EXIT trap quoted its own quotes: a `;` ran as a command and the lock stayed."""
    from uqs.deploy import adopt

    dest = tmp_path / name
    script = adopt.locked(str(dest), "me", "echo body-ran")
    done = subprocess.run(["bash", "-c", script], capture_output=True, text=True, cwd=tmp_path)
    assert (done.returncode, done.stdout.strip(), done.stderr) == (0, "body-ran", "")
    assert dest.is_dir() and not (dest / "deploy.lock").exists()
    assert not (tmp_path / "pwned").exists() and not (tmp_path / "x").exists()


def test_a_symlinked_release_dir_is_moved_as_the_directory_it_names(server, tmp_path):
    """The link itself was moved, and a relative one dangled from its new place."""
    real = tmp_path / "uqf-1.2"
    server.rename(real)
    (tmp_path / "uqf").symlink_to("uqf-1.2")
    dest = tmp_path / "dest"
    dest.mkdir()
    r = _adopt(dest, "--release-dir", str(tmp_path / "uqf"), "--launch-python", sys.executable,
               "--yes")  # fmt: skip
    assert r.exit_code == 0, r.output
    (release,) = (dest / "releases").iterdir()
    assert not release.is_symlink() and (release / ".hidden").is_file()
    assert (dest / "current" / "python" / "uqs" / "src" / "uqs" / "__main__.py").is_file(), (
        "current resolves"
    )


def test_a_dest_symlink_and_an_env_file_naming_its_real_path_are_refused(server, tmp_path, logged):
    link = tmp_path / "link"
    link.symlink_to(server)
    (server / "output" / "uqs" / "setenv.sh").write_text(f"export X={server.resolve()}/data\n")
    before = _tree(tmp_path)
    r = _adopt(link, "--launch-python", sys.executable, "--yes")
    said = r.output + "".join(logged)
    assert r.exit_code == 1 and _has(said, "sets X to paths inside"), said
    assert _tree(tmp_path) == before


def test_a_launch_env_file_inside_the_moved_tree_by_another_spelling_follows_current(
    server, tmp_path
):
    other = tmp_path / "other"
    other.mkdir()
    (tmp_path / "alias").symlink_to(server)
    (server / "launch.env").write_text("export X=1\n")
    r = _adopt(other, "--release-dir", str(server), "--launch-env-file",
               str(tmp_path / "alias" / "launch.env"), "--launch-python", sys.executable,
               "--yes")  # fmt: skip
    assert r.exit_code == 0, r.output
    saved = targets.read(Path("."))["lvc"]
    assert saved["launch_env_file"] == f"{other}/current/launch.env"
    assert Path(saved["launch_env_file"]).is_file(), "it is not left naming the moved tree"


def _linked_releases(server: Path, tmp_path: Path, pushed: bool) -> tuple[Path, str]:
    """<dest>/releases is a link to a bigger disk holding the release r1."""
    big = tmp_path / "big"
    big.mkdir()
    r1 = _pushed(big / "r1") if pushed else big / "r1"
    if not pushed:
        server.rename(r1)
        server.mkdir()
    dest = tmp_path / "d"
    dest.mkdir()
    (dest / "releases").symlink_to(big)
    return dest, str(dest / "releases" / "r1")


@pytest.mark.parametrize("pushed", [False, True])
@pytest.mark.parametrize("by_link", [True, False])
def test_a_release_under_a_linked_releases_dir_is_linked_not_moved(
    server, tmp_path, pushed, by_link
):
    dest, given = _linked_releases(server, tmp_path, pushed)
    extra = () if pushed else ("--launch-python", sys.executable)
    spelled = given if by_link else str(tmp_path / "big" / "r1")
    r = _adopt(dest, "--release-dir", spelled, *extra, "--yes")
    assert r.exit_code == 0, r.output
    assert (dest / "current").readlink() == Path("releases") / "r1"
    assert (tmp_path / "big" / "r1").is_dir() and not list((tmp_path / "big").glob("adopted-*"))


def test_a_release_that_is_itself_a_link_under_releases_is_linked_not_moved(server, tmp_path):
    big5 = tmp_path / "big5"
    server.rename(big5)
    dest = tmp_path / "d"
    (dest / "releases").mkdir(parents=True)
    (dest / "releases" / "r1").symlink_to(big5)
    r = _adopt(dest, "--release-dir", str(dest / "releases" / "r1"), "--launch-python",
               sys.executable, "--yes")  # fmt: skip
    assert r.exit_code == 0, r.output
    assert (dest / "current").readlink() == Path("releases") / "r1"
    assert (dest / "releases" / "r1").is_symlink() and big5.is_dir()


def test_a_launch_python_through_a_dest_link_is_saved_through_current(server, tmp_path):
    (server / "py").write_text("#!/bin/sh\nexit 0\n")
    (server / "py").chmod(0o755)
    link = tmp_path / "srv2"
    link.symlink_to(server)
    r = _adopt(link, "--launch-python", f"{link}/py", "--yes")
    assert r.exit_code == 0, r.output
    saved = targets.read(Path("."))["lvc"]
    assert saved["launch_python"] == f"{link}/current/py"
    assert Path(saved["launch_python"]).is_file(), "the move did not remove what it names"


def test_a_launch_python_that_is_itself_a_link_is_not_followed(server, tmp_path):
    (server / "py3").write_text("#!/bin/sh\nexit 0\n")
    (server / "py3").chmod(0o755)
    (server / "py").symlink_to("py3")
    r = _adopt(server, "--launch-python", f"{server}/py", "--yes")
    assert r.exit_code == 0, r.output
    assert targets.read(Path("."))["lvc"]["launch_python"] == f"{server}/current/py"


def test_an_env_file_outside_the_release_is_saved_as_given(server, tmp_path):
    (tmp_path / "v3").mkdir()
    (tmp_path / "v3" / "live.env").write_text("export A=1\n")
    (tmp_path / "conf").symlink_to(tmp_path / "v3")
    given = str(tmp_path / "conf" / "live.env")
    r = _adopt(server, "--launch-env-file", given, "--launch-python", sys.executable, "--yes")
    assert r.exit_code == 0, r.output
    assert targets.read(Path("."))["lvc"]["launch_env_file"] == given


def test_a_linked_release_dir_says_the_link_will_no_longer_resolve(server, tmp_path):
    real = tmp_path / "real"
    server.rename(real)
    (tmp_path / "lnk").symlink_to(real)
    dest = tmp_path / "dest"
    dest.mkdir()
    r = _adopt(dest, "--release-dir", str(tmp_path / "lnk"), "--launch-python", sys.executable,
               "--dry-run")  # fmt: skip
    assert r.exit_code == 0, r.output
    assert _has(r.output, f"{tmp_path}/lnk will no longer resolve; re-point it to {dest}/current")


def _release_for(
    server: Path, tmp_path: Path, separate: bool
) -> tuple[Path, Path, tuple[str, ...]]:
    """(dest, release, adopt args): dest is the release itself, or a release elsewhere."""
    if not separate:
        return server, server, ()
    release = tmp_path / "rel"
    server.rename(release)
    dest = tmp_path / "dest"
    dest.mkdir()
    return dest, release, ("--release-dir", str(release))


def _link_dir(release: Path, name: str, elsewhere: Path) -> None:
    """release/<name> becomes a link to `elsewhere`, holding what it held."""
    if (release / name).exists():
        (release / name).rename(elsewhere)
    else:
        elsewhere.mkdir(parents=True)
    (release / name).symlink_to(elsewhere)


@pytest.mark.parametrize("separate", [False, True])
def test_a_linked_venv_inside_the_release_is_saved_through_current(server, tmp_path, separate):
    dest, release, args = _release_for(server, tmp_path, separate)
    _link_dir(release, ".venv", tmp_path / "venvs" / "u")
    (tmp_path / "venvs" / "u" / "bin").mkdir(parents=True)
    (tmp_path / "venvs" / "u" / "bin" / "python").write_text("#!/bin/sh\nexit 0\n")
    (tmp_path / "venvs" / "u" / "bin" / "python").chmod(0o755)
    r = _adopt(dest, *args, "--yes")
    assert r.exit_code == 0, r.output
    saved = targets.read(Path("."))["lvc"]
    assert saved["launch_python"] == f"{dest}/current/.venv/bin/python"
    assert Path(saved["launch_python"]).is_file()


@pytest.mark.parametrize("separate", [False, True])
def test_a_linked_output_dir_inside_the_release_keeps_its_setenv_through_current(
    server, tmp_path, separate
):
    dest, release, args = _release_for(server, tmp_path, separate)
    _link_dir(release, "output", tmp_path / "out")
    r = _adopt(dest, *args, "--launch-python", sys.executable, "--yes")
    assert r.exit_code == 0, r.output
    saved = targets.read(Path("."))["lvc"]
    assert saved["launch_env_file"] == f"{dest}/current/output/uqs/setenv.sh"
    assert Path(saved["launch_env_file"]).is_file()


@pytest.mark.parametrize("separate", [False, True])
def test_an_env_file_under_a_linked_conf_inside_the_release_goes_through_current(
    server, tmp_path, separate
):
    dest, release, args = _release_for(server, tmp_path, separate)
    _link_dir(release, "conf", tmp_path / "confreal")
    (tmp_path / "confreal" / "live.env").write_text("export A=1\n")
    given = f"{release}/conf/live.env"
    r = _adopt(dest, *args, "--launch-env-file", given, "--launch-python", sys.executable, "--yes")
    assert r.exit_code == 0, r.output
    saved = targets.read(Path("."))["lvc"]
    assert saved["launch_env_file"] == f"{dest}/current/conf/live.env"


def test_a_file_under_dest_shared_is_saved_as_given_since_the_move_leaves_it(server, tmp_path):
    (server / "shared").mkdir()
    (server / "shared" / "live.env").write_text("export A=1\n")
    given = f"{server}/shared/live.env"
    r = _adopt(server, "--launch-env-file", given, "--launch-python", sys.executable, "--yes")
    assert r.exit_code == 0, r.output
    assert targets.read(Path("."))["lvc"]["launch_env_file"] == given
    assert Path(given).is_file()


def test_a_release_dir_below_a_linked_parent_is_not_told_to_repoint_a_link(server, tmp_path):
    (tmp_path / "up").symlink_to(tmp_path)
    dest = tmp_path / "dest"
    dest.mkdir()
    r = _adopt(dest, "--release-dir", f"{tmp_path}/up/srv", "--launch-python", sys.executable,
               "--dry-run")  # fmt: skip
    assert r.exit_code == 0, r.output
    assert _has(r.output, "will no longer resolve") and "re-point" not in r.output


def test_an_unreadable_history_is_a_warning_once_the_server_was_adopted(server, tmp_path, logged):
    (tmp_path / "deploy_history.json").write_text('{"deployments": [\n  {"at": "2026-12-0')
    result = _adopt(server, "--launch-python", sys.executable, "--yes")
    assert result.exit_code == 0, result.output
    assert result.exception is None
    assert any("not recorded in this machine's history" in line for line in logged)


def test_a_release_dir_that_contains_dest_is_refused_in_a_dry_run_and_changes_nothing(
    server, logged
):
    dest = server / "deploy"
    argv = ["target", "adopt", "lvc", "--ssh", "svc@lvc", "--dest", str(dest)]
    argv += ["--release-dir", str(server), "--launch-python", sys.executable]
    before = _tree(server)
    for extra in (["--dry-run"], ["--yes"]):
        result = CliRunner().invoke(app, [*argv, *extra], terminal_width=200)
        assert result.exit_code != 0
        assert _has(result.output + " ".join(logged), "contains", "move it into itself")
    assert _tree(server) == before
