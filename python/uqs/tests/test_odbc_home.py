"""uqs.stack.odbc_home (#840): a deployment-owned, versioned ODBC setup -
installed only when approved, checked file by file, loaded through an overlay
that leaves the managed QHOME untouched, and rolled back by one rename.

The package here is a fake with the real layout: no driver is loaded, so
nothing needs unixODBC or KX's client.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import subprocess
import tarfile
import threading
from pathlib import Path

import pytest

from uqs import state
from uqs.paths import UqsError
from uqs.stack import odbc_home

FILES = {
    "q/l64/odbc.so": b"\x7fELF client",
    "lib/libodbc.so.2": b"\x7fELF driver manager",
    "lib/libtestodbc.so": b"\x7fELF driver",
}


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _package(
    tmp_path: Path,
    version: str = "1.0",
    *,
    files: dict[str, bytes] | None = None,
    listed: dict[str, str] | None = None,
    platform: str | None = None,
    extra_member: str | None = None,
) -> Path:
    files = FILES if files is None else files
    manifest = {
        "name": "testodbc",
        "version": version,
        "platform": platform or odbc_home.host_platform(),
        "files": listed if listed is not None else {k: _sha(v) for k, v in files.items()},
        "drivers": {"Test ODBC Driver": "lib/libtestodbc.so"},
    }
    path = tmp_path / f"testodbc-{version}.tar.gz"
    with tarfile.open(path, "w:gz") as tar:
        for name, data in {**files, odbc_home.MANIFEST: json.dumps(manifest).encode()}.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
        if extra_member:
            info = tarfile.TarInfo(extra_member)
            info.size = 1
            tar.addfile(info, io.BytesIO(b"x"))
    return path


def _approve(home: Path, *packages: Path, platform: str | None = None) -> None:
    home.mkdir(exist_ok=True)
    lines = ["name,version,platform,sha256"]
    for p in packages:
        version = p.name.removeprefix("testodbc-").removesuffix(".tar.gz")
        sha = hashlib.sha256(p.read_bytes()).hexdigest()
        lines.append(f"testodbc,{version},{platform or odbc_home.host_platform()},{sha}")
    (home / odbc_home.APPROVED).write_text("\n".join(lines) + "\n")


@pytest.fixture
def qhome(tmp_path) -> Path:
    """A managed QHOME: a licence, a q.k and the arch directory with q in it."""
    q = tmp_path / "managed_qhome"
    (q / "l64").mkdir(parents=True)
    (q / "q.k").write_text("k")
    (q / "kc.lic").write_text("licence")
    (q / "l64" / "q").write_text("binary")
    return q


def test_an_approved_package_installs_and_becomes_current(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path)
    _approve(home, pkg)
    version = odbc_home.install(home, pkg, qhome)
    assert version == home / "versions" / "testodbc-1.0"
    assert odbc_home.current(home) == version.resolve()
    ini = (version / "etc" / "odbcinst.ini").read_text()
    assert f"[Test ODBC Driver]\nDriver={version / 'lib/libtestodbc.so'}" in ini


def test_the_overlay_adds_the_client_and_links_everything_else(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path)
    _approve(home, pkg)
    overlay = odbc_home.install(home, pkg, qhome) / "qhome"
    assert (overlay / "kc.lic").resolve() == (qhome / "kc.lic").resolve()
    assert (overlay / "l64" / "q").resolve() == (qhome / "l64" / "q").resolve()
    assert not (overlay / "odbc.k").exists(), "the package needs no odbc.k: the tree ships odbc.q"
    assert (overlay / "l64" / "odbc.so").read_bytes() == FILES["q/l64/odbc.so"]
    assert sorted(p.name for p in qhome.rglob("*")) == ["kc.lic", "l64", "q", "q.k"], (
        "the managed QHOME is never written to"
    )


def test_env_sh_loads_this_version_and_keeps_the_callers_library_path(tmp_path, qhome):
    # A $ and a backtick in the home's path stay text when sourced (#3244):
    # double-quoted, they expanded.
    home = tmp_path / "o$HOME`false`dbc"
    pkg = _package(tmp_path)
    _approve(home, pkg)
    version = odbc_home.install(home, pkg, qhome)
    env_sh = home / "current" / odbc_home.ENV_FILE
    script = '. "$1"; printf "%s\\n" "$QHOME" "$ODBCSYSINI" "$ODBCINSTINI" "$LD_LIBRARY_PATH"'
    out = subprocess.run(
        ["sh", "-c", script, "sh", str(env_sh)],
        env={"PATH": os.environ["PATH"], "LD_LIBRARY_PATH": "/caller/lib"},
        capture_output=True,
        text=True,
        check=True,
    ).stdout.splitlines()
    assert out == [
        str(version / "qhome"),
        str(version / "etc"),
        "odbcinst.ini",
        f"{version / 'lib'}:/caller/lib",
    ]


def test_an_approved_name_that_is_not_a_plain_directory_name_is_refused(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path)
    home.mkdir()
    sha = hashlib.sha256(pkg.read_bytes()).hexdigest()
    (home / odbc_home.APPROVED).write_text(
        f"name,version,platform,sha256\n../x,1.0,{odbc_home.host_platform()},{sha}\n"
    )
    with pytest.raises(UqsError, match="name '../x' must be letters, digits"):
        odbc_home.install(home, pkg, qhome)


def test_a_package_not_in_the_approved_list_is_refused_before_it_is_opened(tmp_path, qhome):
    home = tmp_path / "odbc"
    _approve(home, _package(tmp_path, "1.0"))
    other = _package(tmp_path, "2.0")
    with pytest.raises(UqsError, match="is not in .*approved_packages.csv"):
        odbc_home.install(home, other, qhome)
    assert not (home / "versions").exists() or not list((home / "versions").iterdir())


def test_no_approved_list_is_a_refusal_naming_it(tmp_path, qhome):
    with pytest.raises(UqsError, match="no approved_packages.csv"):
        odbc_home.install(tmp_path / "odbc", _package(tmp_path), qhome)


def test_a_file_that_does_not_match_its_manifest_is_refused(tmp_path, qhome):
    home = tmp_path / "odbc"
    listed = {k: _sha(v) for k, v in FILES.items()}
    listed["lib/libtestodbc.so"] = _sha(b"what was approved")
    pkg = _package(tmp_path, listed=listed)
    _approve(home, pkg)
    with pytest.raises(UqsError, match="libtestodbc.so does not match its manifest checksum"):
        odbc_home.install(home, pkg, qhome)
    assert odbc_home.current(home) is None
    assert [p.name for p in (home / "versions").iterdir()] == [], "the staging dir is gone"


def test_a_file_the_manifest_does_not_list_is_refused(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path, extra_member="lib/unlisted.so")
    _approve(home, pkg)
    with pytest.raises(UqsError, match="holds lib/unlisted.so, which its manifest does not list"):
        odbc_home.install(home, pkg, qhome)


def test_a_member_outside_the_package_is_refused(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path, extra_member="../escape")
    _approve(home, pkg)
    with pytest.raises(UqsError, match="is not a relative path"):
        odbc_home.install(home, pkg, qhome)
    assert not (home / "escape").exists()


def test_a_package_for_another_platform_is_refused(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path, platform="windows-x86_64")
    _approve(home, pkg, platform="windows-x86_64")
    with pytest.raises(UqsError, match="approved for windows-x86_64"):
        odbc_home.install(home, pkg, qhome)


def test_a_manifest_that_disagrees_with_its_approval_is_refused(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path, "1.0")
    _approve(home, pkg)
    rows = (home / odbc_home.APPROVED).read_text().replace("testodbc,1.0", "testodbc,9.9")
    (home / odbc_home.APPROVED).write_text(rows)
    with pytest.raises(UqsError, match="the approved list says"):
        odbc_home.install(home, pkg, qhome)


def test_an_upgrade_keeps_the_old_version_and_a_rollback_returns_to_it(tmp_path, qhome):
    home = tmp_path / "odbc"
    old, new = _package(tmp_path, "1.0"), _package(tmp_path, "2.0")
    _approve(home, old, new)
    odbc_home.install(home, old, qhome)
    odbc_home.install(home, new, qhome)
    assert odbc_home.status(home) == {
        "home": str(home),
        "current": "testodbc-2.0",
        "previous": "testodbc-1.0",
        "versions": ["testodbc-1.0", "testodbc-2.0"],
    }
    assert odbc_home.rollback(home).name == "testodbc-1.0"
    assert odbc_home.status(home)["current"] == "testodbc-1.0"
    assert odbc_home.status(home)["previous"] == "testodbc-2.0", "and rolling back again undoes it"


def test_a_rollback_stopped_between_its_two_renames_is_finished(tmp_path, qhome, monkeypatch):
    """#3244: an interrupt after `previous` moved but before `current` did left
    both naming one version, the other reachable by no link."""
    home = tmp_path / "odbc"
    old, new = _package(tmp_path, "1.0"), _package(tmp_path, "2.0")
    _approve(home, old, new)
    odbc_home.install(home, old, qhome)
    odbc_home.install(home, new, qhome)
    point, calls = odbc_home._point, []

    def interrupted(home_, name, target):
        calls.append(name)
        if len(calls) == 2:
            raise KeyboardInterrupt
        point(home_, name, target)

    monkeypatch.setattr(odbc_home, "_point", interrupted)
    with pytest.raises(KeyboardInterrupt):
        odbc_home.rollback(home)
    monkeypatch.setattr(odbc_home, "_point", point)
    found = odbc_home.status(home)
    assert (found["current"], found["previous"]) == ("testodbc-1.0", "testodbc-2.0")


@pytest.mark.parametrize("given", ["symlink", "relative"])
def test_an_upgrade_and_rollback_work_through_a_symlinked_or_relative_home(
    tmp_path, qhome, monkeypatch, given
):
    """STACK-12 (#3175): `current` is resolved, so with a home given through a
    symlink (/tmp on macOS) or relative, the second install and the rollback
    raised ValueError after the new version was already in place."""
    real = tmp_path / "real"
    real.mkdir()
    if given == "symlink":
        home = tmp_path / "link"
        home.symlink_to(real)
    else:
        monkeypatch.chdir(tmp_path)
        home = Path("real")
    old, new = _package(tmp_path, "1.0"), _package(tmp_path, "2.0")
    _approve(home, old, new)
    odbc_home.install(home, old, qhome)
    odbc_home.install(home, new, qhome)
    assert odbc_home.status(home)["previous"] == "testodbc-1.0"
    assert odbc_home.rollback(home).name == "testodbc-1.0"
    assert odbc_home.status(home)["current"] == "testodbc-1.0"


def test_status_of_a_home_with_nothing_installed_is_empty(tmp_path):
    """STACK-13 (#3175): it listed versions/ before asking whether it exists."""
    home = tmp_path / "odbc"
    home.mkdir()
    assert odbc_home.status(home) == {
        "home": str(home),
        "current": None,
        "previous": None,
        "versions": [],
    }
    with pytest.raises(FileNotFoundError, match="no such ODBC home"):
        odbc_home.status(tmp_path / "missing")


def test_reinstalling_a_version_is_refused(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path)
    _approve(home, pkg)
    odbc_home.install(home, pkg, qhome)
    with pytest.raises(UqsError, match="already installed"):
        odbc_home.install(home, pkg, qhome)


def test_a_rollback_with_nothing_before_is_refused(tmp_path, qhome):
    home = tmp_path / "odbc"
    pkg = _package(tmp_path)
    _approve(home, pkg)
    odbc_home.install(home, pkg, qhome)
    with pytest.raises(UqsError, match="no previous version"):
        odbc_home.rollback(home)


# ------------------------------------------------- `uqs setup odbc` (#1417)


def test_the_cli_runs_the_whole_lifecycle_under_setup_odbc(tmp_path, qhome):
    """Install, status, env and rollback, as the CLI moved under `setup`
    prints them: the same calls, the same words, the same refusals."""
    from typer.testing import CliRunner

    from uqs import cli

    runner = CliRunner()
    home = tmp_path / "odbc"
    v1, v2 = _package(tmp_path, "1.0"), _package(tmp_path, "2.0")
    _approve(home, v1, v2)

    def uqs(*args: str):
        return runner.invoke(cli.app, ["setup", "odbc", *args, "--odbc-home", str(home)])

    empty = uqs("env")
    assert empty.exit_code == 1
    for pkg in (v1, v2):
        installed = uqs("install", str(pkg), "--q-home", str(qhome))
        assert installed.exit_code == 0, installed.output
        # Unwrapped: rich wraps at the terminal's width, which a test does not set.
        said = installed.output.replace("\n", "")
        assert f"load it with: . {home}/current/{odbc_home.ENV_FILE}" in said
    status = json.loads(uqs("status", "--json").stdout)
    assert (status["current"], status["previous"]) == ("testodbc-2.0", "testodbc-1.0")
    env = uqs("env")
    assert env.exit_code == 0
    assert env.stdout == (home / "current" / odbc_home.ENV_FILE).read_text()
    rolled = uqs("rollback")
    assert rolled.exit_code == 0
    assert "current is testodbc-1.0 again" in " ".join(rolled.output.split())
    assert json.loads(uqs("status", "--json").stdout)["current"] == "testodbc-1.0"
    shown = uqs("status").stdout.splitlines()  # without --json, a table
    assert any("testodbc-1.0" in line and "current" in line for line in shown)
    assert any("testodbc-2.0" in line and "previous" in line for line in shown)


def test_setup_odbc_env_without_a_version_names_the_new_install_command(tmp_path, monkeypatch):
    from typer.testing import CliRunner

    from uqs import cli

    said: list[str] = []

    def die(exc):
        said.append(str(exc))
        raise SystemExit(1)

    monkeypatch.setattr("uqs.cli.connector.odbc._die", die)
    (tmp_path / "odbc").mkdir()
    result = CliRunner().invoke(
        cli.app, ["setup", "odbc", "env", "--odbc-home", str(tmp_path / "odbc")]
    )
    assert result.exit_code == 1
    assert said == [f"{tmp_path / 'odbc'} has no current version - `uqs setup odbc install` first"]


def test_setup_odbc_env_of_a_version_without_its_env_sh_is_refused_naming_the_way_out(
    tmp_path, monkeypatch
):
    """A current version with no env.sh was a traceback (#3246): a refusal now,
    naming the install and rollback that repair it."""
    from typer.testing import CliRunner

    from uqs import cli

    said: list[str] = []

    def die(exc):
        said.append(str(exc))
        raise SystemExit(1)

    monkeypatch.setattr("uqs.cli.connector.odbc._die", die)
    home = tmp_path / "odbc"
    (home / "v1").mkdir(parents=True)
    (home / "current").symlink_to("v1")
    result = CliRunner().invoke(cli.app, ["setup", "odbc", "env", "--odbc-home", str(home)])
    assert result.exit_code == 1 and not isinstance(result.exception, OSError)
    (message,) = said
    assert message.startswith(f"{home}'s current version v1 has no readable env.sh")
    assert "`uqs setup odbc install`" in message and "`uqs setup odbc rollback`" in message


def test_an_empty_odbc_home_is_refused_not_read_as_the_working_directory():
    """`--odbc-home ""` was Path("."): the working directory read as the home (#3246)."""
    from plain_cli import PlainRunner

    from uqs import cli

    result = PlainRunner().invoke(cli.app, ["setup", "odbc", "status", "--odbc-home", ""])
    assert result.exit_code == 2
    assert "is empty" in " ".join(result.output.replace("│", " ").split())


def test_dry_runs_check_and_change_nothing(tmp_path, qhome):
    """`uqs setup odbc install/rollback --dry-run` (#1732)."""
    home = tmp_path / "odbc"
    old, new = _package(tmp_path, "1.0"), _package(tmp_path, "2.0")
    _approve(home, old, new)
    planned = odbc_home.install(home, old, qhome, dry_run=True)
    assert planned.name == "testodbc-1.0" and not planned.exists()
    odbc_home.install(home, old, qhome)
    odbc_home.install(home, new, qhome)
    assert odbc_home.rollback(home, dry_run=True).name == "testodbc-1.0"
    assert odbc_home.status(home)["current"] == "testodbc-2.0"


def test_an_install_stopped_before_it_is_made_current_is_adopted_by_a_retry(
    tmp_path, qhome, monkeypatch
):
    """#3390: an interrupt between moving the version in and recording it left
    it installed, not current, and every retry refused as already installed."""
    home = tmp_path / "odbc"
    pkg = _package(tmp_path)
    _approve(home, pkg)
    real = odbc_home._set_pair

    def interrupted(*_args):
        raise KeyboardInterrupt

    monkeypatch.setattr(odbc_home, "_set_pair", interrupted)
    with pytest.raises(KeyboardInterrupt):
        odbc_home.install(home, pkg, qhome)
    monkeypatch.setattr(odbc_home, "_set_pair", real)
    assert odbc_home.status(home)["current"] is None
    assert odbc_home.install(home, pkg, qhome).name == "testodbc-1.0"
    assert odbc_home.status(home)["current"] == "testodbc-1.0"


def test_an_approved_list_with_a_bom_is_read(tmp_path, qhome):
    """The list is hand-written: an editor's BOM glued to the first column made
    the visibly correct header read as missing `name` (#3398)."""
    home = tmp_path / "odbc"
    pkg = _package(tmp_path)
    _approve(home, pkg)
    listed = home / odbc_home.APPROVED
    listed.write_bytes(b"\xef\xbb\xbf" + listed.read_bytes())
    assert odbc_home.install(home, pkg, qhome).name == "testodbc-1.0"


def test_a_pair_change_waits_for_one_in_progress(tmp_path, qhome):
    """Two installs, or an install and a rollback, each read `current` and then
    wrote the pair under one fixed temp name: one crashed after installing and a
    version dropped out of the pair. The read and the write now hold one lock
    (#3398)."""
    home = tmp_path / "odbc"
    old, new = _package(tmp_path, "1.0"), _package(tmp_path, "2.0")
    _approve(home, old, new)
    odbc_home.install(home, old, qhome)
    with state.locked(home / odbc_home.PAIR_FILE, wait=0):
        failed: list[BaseException] = []

        def other() -> None:
            try:
                odbc_home.install(home, new, qhome)
            except BaseException as exc:  # noqa: BLE001 - reported below
                failed.append(exc)

        worker = threading.Thread(target=other)
        worker.start()
        worker.join(0.5)
        assert worker.is_alive(), "the install changed the pair while another held it"
        assert odbc_home.status(home)["current"] == "testodbc-1.0"
    worker.join(10)
    assert not failed
    assert odbc_home.status(home) | {"home": ""} == {
        "home": "",
        "current": "testodbc-2.0",
        "previous": "testodbc-1.0",
        "versions": ["testodbc-1.0", "testodbc-2.0"],
    }


def test_relative_paths_install_what_loads_from_any_directory(tmp_path, qhome, monkeypatch):
    """The overlay's links dangled and env.sh held for one directory only (hunt 1225)."""
    pkg = _package(tmp_path)
    _approve(tmp_path / "odbc", pkg)
    monkeypatch.chdir(tmp_path)
    version = odbc_home.install(Path("odbc"), pkg, Path(qhome.name))
    monkeypatch.chdir("/")
    assert (version / "qhome" / "q.k").read_text() == "k"
    assert (version / "qhome" / "l64" / "q").read_text() == "binary"
    assert f"export QHOME={tmp_path / 'odbc'}/" in (version / odbc_home.ENV_FILE).read_text()
    assert f"Driver={version}/" in (version / "etc" / "odbcinst.ini").read_text()
