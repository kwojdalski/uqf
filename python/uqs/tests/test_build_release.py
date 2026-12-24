"""`uqs deploy build` (#778, #835): the artifact `uqs deploy push` puts on servers.

uv, pip and git are replaced by fakes, so what is packaged, what the manifest
promises and what read_artifact refuses are tested without a network.
"""

from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import tarfile
from pathlib import Path

import pytest
from typer.main import get_group

from uqs.cli.deploy.deploy import deploy_app
from uqs.deploy import artifact, build_checks, payload
from uqs.deploy import build as release_build

ROOT = Path(__file__).resolve().parents[3]


_CLI = get_group(deploy_app)


def _built(argv: list[str], **kwargs):
    """`uqs deploy build` on `argv`: parsed by the command's own options."""
    p = _CLI.commands["build"].make_context("build", list(argv)).params
    return release_build.build(
        p["output"],
        arch=p["arch"],
        python=p["python"],
        allow_dirty="allow-dirty" in (p["override"] or []),
        bundles=p["bundle"] or (),
        **kwargs,
    )


REV = "0123456789abcdef0123456789abcdef01234567"
#: What the faked `uqs.stack.hdb_shape declared` step prints.
SHAPE = {"quote": ["time", "sym"]}


def _done(stdout: str = "", rc: int = 0, stderr: str = "") -> subprocess.CompletedProcess:
    return subprocess.CompletedProcess([], rc, stdout=stdout, stderr=stderr)


def _tools(files: list[str], dirty: str = "", fail: str | None = None):
    """git, uv and pip, answering as a healthy checkout would."""
    calls: list[list[str]] = []

    def runner(argv, **_):
        calls.append(list(argv))
        if fail and fail in argv:
            return _done(rc=2, stderr=f"{fail} broke")
        if "uqs.stack.hdb_shape" in argv:
            return _done(json.dumps(SHAPE))
        if "ls-files" in argv:
            return _done("\0".join(files) + "\0")
        if "rev-parse" in argv:
            return _done(REV + "\n")
        if "status" in argv:
            return _done(dirty)
        if "export" in argv:
            Path(argv[argv.index("-o") + 1]).write_text("rich==15.0.0 --hash=sha256:00\n")
            return _done()
        if "build" in argv:
            out = Path(argv[argv.index("--out-dir") + 1])
            (out / "uqs-0.1.0-py3-none-any.whl").write_bytes(b"uqs")
            return _done()
        if "download" in argv:
            out = Path(argv[argv.index("--dest") + 1])
            (out / "rich-15.0.0-py3-none-any.whl").write_bytes(b"rich")
            return _done()
        raise AssertionError(argv)

    return runner, calls


def _tree(root: Path) -> list[str]:
    files = ["pyproject.toml", "src/init.q", "python/uqs/pyproject.toml"]
    for f in files:
        (root / f).parent.mkdir(parents=True, exist_ok=True)
        (root / f).write_text(f"content of {f}\n")
    (root / "python/uqs/pyproject.toml").write_text('requires-python = ">=3.14"\n')
    return files


def _build(tmp_path: Path, *extra: str, dirty: str = "", fail: str | None = None):
    root = tmp_path / "tree"
    files = _tree(root)
    tools, calls = _tools(files, dirty=dirty, fail=fail)
    art = _built(["--output", str(tmp_path / "dist"), *extra], root=root, runner=tools)
    return art, calls


# --- what is packaged ---------------------------------------------------------


@pytest.mark.parametrize(
    "path",
    [
        ".envrc",
        "python/uqs/.env",
        "python/uqs/.venv/bin/python",
        "lib/torq/torq.q",
        "lib/ml/ml/mlops/init.q",
        "lib/ml/ml/clust/dbscan.q",
        "lib/ml/README.md",
        "lib/ml/ml/clust/tests/clt.t",
        "lib/kx-dbmaint-extras/other.q",
        "output/uqs/hdb/sym",
        "scripts/torqconfig/permissions/gateway_users.csv",
        "scripts/torqconfig/permissions/subscriber_users.csv",
        "python/uqs/tests/test_x.py",
        "src/x.log",
        "keys/id_ed25519",
        "k4.lic",
        "kc.lic",
        "python/uqs/dist/uqs-0.1.0.tar.gz",
        ".release/wheels/x.whl",
        "python/uqs/.process_overrides.lock",  # a --bundle build's staged install took it
    ],
)
def test_secrets_licences_data_and_external_trees_are_never_packaged(path):
    assert payload.is_excluded(path)


@pytest.mark.parametrize(
    "path",
    [
        "src/init.q",
        "uv.lock",
        "scripts/deploy/smoke.q",
        "python/uqs/pyproject.toml",
        ".env.example",
    ],
)
def test_source_and_configuration_are_packaged(path):
    assert not payload.is_excluded(path)


@pytest.mark.parametrize(
    "path",
    [
        "lib/kx-dbmaint/dbmaint.q",
        "lib/kx-dbmaint/reference.md",
        "lib/kx-dbmaint/LICENSE-kx-kdb",
        "lib/kx-dbmaint/NOTICE.md",
    ],
)
def test_the_vendored_dbmaint_and_its_licence_are_packaged_though_lib_is_not(path):
    """Apache 2.0 asks that the licence travel with the copy (#1423)."""
    assert not payload.is_excluded(path)


@pytest.mark.parametrize("path", payload.VENDORED_LIB_FILES)
def test_the_lib_files_the_tree_declares_it_needs_are_packaged(path):
    """k-means and its silhouette are lib/ml's (#3014): a release without them could not
    segment flow. segment_ml.q declares them, with LICENSE-ml and NOTICE.md, and the payload
    reads that declaration (#3042) rather than restating it."""
    assert not payload.is_excluded(path)
    assert payload.is_vendored_in_release(path)
    assert (ROOT / path).is_file(), f"{path} is declared shipped, and is not in lib/"


def test_every_vendored_tree_a_release_carries_from_carries_its_licence():
    """Apache 2.0 asks that the licence and notice travel with the copy: whatever the tree
    declares it loads from lib/<tree>/, that tree's LICENSE and NOTICE.md go too."""
    for tree in {f.split("/")[1] for f in payload.VENDORED_LIB_FILES}:
        shipped = {f for f in payload.VENDORED_LIB_FILES if f.startswith(f"lib/{tree}/")}
        assert f"lib/{tree}/NOTICE.md" in shipped, tree
        assert any(f.startswith(f"lib/{tree}/LICENSE") for f in shipped), tree
    assert not [f for f in payload.VENDORED_LIB_FILES if "/tests/" in f], (
        "what the tree loads travels, never a vendored tree's own tests"
    )


def test_the_artifact_carries_dbmaint_with_its_licence_and_notice(tmp_path):
    kept = [
        "lib/kx-dbmaint/dbmaint.q",
        "lib/kx-dbmaint/LICENSE-kx-kdb",
        "lib/kx-dbmaint/NOTICE.md",
    ]
    root = tmp_path / "tree"
    files = _tree(root)
    for f in [*kept, "lib/torq/torq.q"]:
        (root / f).parent.mkdir(parents=True, exist_ok=True)
        (root / f).write_text(f"content of {f}\n")
    tools, _ = _tools([*files, *kept, "lib/torq/torq.q"])
    art = _built(["--output", str(tmp_path / "dist")], root=root, runner=tools)
    with tarfile.open(art.path) as tar:
        names = set(tar.getnames())
    assert set(kept) <= names
    assert not any(n.startswith("lib/torq") for n in names), "the rest of lib/ still stays out"


def test_the_real_checkout_ships_its_vendored_dbmaint():
    """Against git itself: what a release of THIS checkout lists."""
    files = payload.tracked_files(ROOT)
    for f in ("dbmaint.q", "reference.md", "LICENSE-kx-kdb", "NOTICE.md"):
        assert f"lib/kx-dbmaint/{f}" in files
    assert "scripts/hdb/fill.q" in files
    assert "scripts/hdb/alter.q" in files, "`--target` runs `data alter` from the release"
    assert not any(f.startswith("lib/torq") for f in files)
    assert set(payload.VENDORED_LIB_FILES) <= set(files), "what the tree declares it loads (#3042)"
    assert not [
        f
        for f in files
        if f.startswith("lib/")
        and not f.startswith("lib/kx-dbmaint/")
        and f not in payload.VENDORED_LIB_FILES
    ], "of the rest of lib/, only the declared files, with their licences, travel"


def test_only_tracked_files_under_the_allowlist_are_listed():
    files = payload.tracked_files(ROOT, _tools(["src/init.q", ".envrc", "lib/torq/torq.q"])[0])
    assert files == ["src/init.q"]


def test_uncommitted_changes_are_refused_unless_allowed(tmp_path):
    with pytest.raises(artifact.ReleaseError, match="uncommitted"):
        _build(tmp_path, dirty=" M src/init.q")
    art, _ = _build(
        tmp_path, "--override", "allow-dirty", "--reason", "a test", dirty=" M src/init.q"
    )
    assert art.manifest["dirty"] is True


def test_a_dry_run_makes_the_builds_refusals_and_writes_nothing(tmp_path):
    """#3182: `deploy build --dry-run` named the composition and checked none of
    what the build refuses - a dirty tree, a malformed --python."""
    root = tmp_path / "tree"
    files = _tree(root)
    dirty, _ = _tools(files, dirty=" M src/init.q")
    with pytest.raises(artifact.ReleaseError, match="uncommitted"):
        build_checks.checked(root, "uqf", runner=dirty)
    clean, calls = _tools(files)
    with pytest.raises(artifact.ReleaseError, match="must be major.minor"):
        build_checks.checked(root, "uqf", python="3", runner=clean)
    assert "src/init.q" in build_checks.checked(root, "uqf", runner=clean).files
    assert not [c for c in calls if "download" in c or "build" in c]


def test_the_dry_run_command_goes_through_the_build_and_its_refusals(monkeypatch):
    from typer.testing import CliRunner

    from uqs import cli

    def refuse(*a, **k):
        raise artifact.ReleaseError("package", "the tree has uncommitted changes")

    monkeypatch.setattr(build_checks, "checked", refuse)
    monkeypatch.setattr(release_build, "build", lambda *a, **k: pytest.fail("built"))
    assert CliRunner().invoke(cli.app, ["deploy", "build", "--dry-run"]).exit_code == 1


def test_q_exclude_without_q_version_is_refused_as_a_usage_error(tmp_path, monkeypatch):
    """#3182: --q-exclude without --q-version was accepted and ignored."""
    from typer.testing import CliRunner

    from uqs import cli

    monkeypatch.setattr(release_build, "build", lambda *a, **k: pytest.fail("built"))
    r = CliRunner().invoke(cli.app, ["deploy", "build", "--q-exclude", "src/x.q"])
    assert r.exit_code == 2


def test_a_dry_run_refuses_a_q_version_and_a_python_the_build_cannot_use(tmp_path):
    """#3396: --q-version was checked only after the bundles were staged (CLIB3-6),
    and a --python below requires-python passed (CLIB3-8)."""
    root = tmp_path / "tree"
    clean, _ = _tools(_tree(root))
    with pytest.raises(artifact.ReleaseError, match="--q-version '3.9' must be one of 4.0"):
        build_checks.checked(root, "uqf", q_target="3.9", runner=clean)
    with pytest.raises(artifact.ReleaseError, match="--python 3.13 is older than .*>=3.14"):
        build_checks.checked(root, "uqf", python="3.13", runner=clean)
    assert build_checks.checked(root, "uqf", python="3.14", q_target="4.0", runner=clean)


def test_the_computed_names_waiver_without_q_version_is_refused(monkeypatch):
    """#3396 CLIB3-7: the waiver only affects a conversion; without one it was warned
    about as a bypass and did nothing."""
    from typer.testing import CliRunner

    from uqs import cli

    monkeypatch.setattr(release_build, "build", lambda *a, **k: pytest.fail("built"))
    argv = ["deploy", "build", "--dry-run", "--override", "allow-computed-names", "--reason", "x"]
    assert CliRunner().invoke(cli.app, argv).exit_code == 2


def test_a_component_python_below_requires_python_is_refused():
    from typer.testing import CliRunner

    from uqs import cli

    argv = ["deploy", "component", "build", "python", "--python", "3.9", "-n"]
    assert CliRunner().invoke(cli.app, argv).exit_code == 2


# --- the artifact ------------------------------------------------------------


def test_the_artifact_keeps_the_repository_layout_and_ships_its_wheels(tmp_path):
    art, _ = _build(tmp_path)
    with tarfile.open(art.path) as tar:
        names = set(tar.getnames())
    assert {"src/init.q", "pyproject.toml", "python/uqs/pyproject.toml"} <= names
    assert {
        ".release/requirements.txt",
        ".release/wheels/uqs-0.1.0-py3-none-any.whl",
        ".release/wheels/rich-15.0.0-py3-none-any.whl",
        artifact.MANIFEST,
    } <= names


def test_the_manifest_records_revision_target_and_every_checksum(tmp_path):
    art, _ = _build(tmp_path, "--arch", "aarch64")
    m = art.manifest
    assert m["revision"] == REV and m["release"].endswith("-" + REV[:12])
    assert m["target"]["os"] == "linux" and m["target"]["arch"] == "aarch64"
    assert m["target"]["python"] == "3.14" and "manylinux_2_28_aarch64" in m["target"]["platforms"]
    assert m["python"]["app_wheel"] == ".release/wheels/uqs-0.1.0-py3-none-any.whl"
    assert all(len(h) == 64 for h in m["files"].values()) and len(m["files"]) == 6
    assert m["hdb_shape"] == SHAPE
    # #1646: what it is, and what installs it on a server without uqs deploy push
    assert m["packaging"] == {"mode": "offline", "installer": "scripts/deploy/install_release.py"}
    beside = json.loads((tmp_path / "dist" / f"uqf-{m['release']}.manifest.json").read_text())
    assert beside == m


def test_the_checksum_file_is_sha256sum_format(tmp_path):
    art, _ = _build(tmp_path)
    digest, name = Path(f"{art.path}.sha256").read_text().split()
    assert digest == art.sha256 and name == art.path.name


def test_dependency_wheels_are_binary_only_for_the_target_from_the_frozen_lock(tmp_path):
    _, calls = _build(tmp_path, "--python", "3.14")
    export = next(c for c in calls if "export" in c)
    download = next(c for c in calls if "download" in c)
    assert "--frozen" in export and "--no-dev" in export and "--no-emit-workspace" in export
    assert "--only-binary=:all:" in download and "--python-version" in download
    assert download[download.index("--python-version") + 1] == "3.14"
    assert "manylinux_2_28_x86_64" in download


def test_a_failed_wheel_download_fails_the_build_naming_the_step(tmp_path):
    with pytest.raises(artifact.ReleaseError, match="fetching the dependency wheels") as err:
        _build(tmp_path, fail="download")
    assert err.value.stage == "python"
    assert not (tmp_path / "dist").exists() or not list((tmp_path / "dist").glob("*.tar.gz"))


#: An export as uv writes it: every platform's markers kept, hashes continued.
MARKED_EXPORT = """\
# This file was autogenerated by uv
jeepney==0.9.0 ; sys_platform == 'linux' \\
    --hash=sha256:aa \\
    --hash=sha256:bb
    # via secretstorage
colorama==0.4.6 ; sys_platform == 'win32' \\
    --hash=sha256:cc
cffi==2.1.1 ; platform_python_implementation != 'PyPy' \\
    --hash=sha256:dd
numpy==2.4.0 ; platform_machine == 'aarch64' \\
    --hash=sha256:ee
rich==15.0.0 \\
    --hash=sha256:ff
"""


def _marked_tools(wheels: tuple[str, ...]):
    """git, uv and pip, the export carrying markers; download writes `wheels`."""
    runner, calls = _tools(["pyproject.toml", "src/init.q", "python/uqs/pyproject.toml"])

    def marked(argv, **kw):
        if "export" in argv:
            calls.append(list(argv))
            Path(argv[argv.index("-o") + 1]).write_text(MARKED_EXPORT)
            return _done()
        if "download" in argv:
            calls.append(list(argv))
            calls.append(["requirements:", Path(argv[argv.index("--requirement") + 1]).read_text()])
            out = Path(argv[argv.index("--dest") + 1])
            for w in wheels:
                (out / w).write_bytes(b"w")
            return _done()
        return runner(argv, **kw)

    return marked, calls


ALL_WHEELS = (
    "jeepney-0.9.0-py3-none-any.whl",
    "cffi-2.1.1-cp314-cp314-manylinux_2_17_x86_64.whl",
    "rich-15.0.0-py3-none-any.whl",
)


def _marked_build(tmp_path: Path, wheels: tuple[str, ...] = ALL_WHEELS, *extra: str):
    root = tmp_path / "tree"
    _tree(root)
    tools, calls = _marked_tools(wheels)
    art = _built(["--output", str(tmp_path / "dist"), *extra], root=root, runner=tools)
    return art, calls


def test_markers_are_evaluated_for_the_target_not_the_build_host(tmp_path, monkeypatch):
    """#1713: on a Mac, pip skipped `jeepney ; sys_platform == 'linux'` while
    requirements.txt still pinned it, and the Linux install failed. The pins
    are now chosen for the target, so the host's platform cannot matter."""
    monkeypatch.setattr("sys.platform", "darwin")
    art, calls = _marked_build(tmp_path)
    download = next(c for c in calls if "download" in c)
    sent = next(c[1] for c in calls if c[0] == "requirements:")
    assert "--no-deps" in download
    # the Linux-only pin is fetched, marker stripped so pip cannot skip it
    assert "jeepney==0.9.0 \\\n    --hash=sha256:aa \\\n    --hash=sha256:bb" in sent
    assert "cffi==2.1.1" in sent and "rich==15.0.0" in sent
    # pins that do not hold on linux/x86_64 are not shipped
    assert "colorama" not in sent and "numpy" not in sent and ";" not in sent
    with tarfile.open(art.path) as tar:
        member = tar.extractfile(".release/requirements.txt")
        assert member is not None
        shipped = member.read().decode()
    assert shipped == sent


def test_the_target_architecture_selects_its_own_pins(tmp_path):
    _, calls = _marked_build(
        tmp_path, (*ALL_WHEELS, "numpy-2.4.0-cp314-cp314-manylinux_2_28_aarch64.whl"),
        "--arch", "aarch64",
    )  # fmt: skip
    sent = next(c[1] for c in calls if c[0] == "requirements:")
    assert "numpy==2.4.0" in sent and "jeepney==0.9.0" in sent


def test_a_pin_the_target_has_no_wheel_for_refuses_the_build(tmp_path):
    """A source-only (or skipped) dependency is refused at build time, by name,
    never left for the server's offline install to find."""
    wheels = tuple(w for w in ALL_WHEELS if not w.startswith("jeepney"))
    with pytest.raises(artifact.ReleaseError, match=r"jeepney==0\.9\.0") as err:
        _marked_build(tmp_path, wheels)
    assert err.value.stage == "python"
    assert "source distribution" in str(err.value)
    assert not list((tmp_path / "dist").glob("*.tar.gz"))


def test_a_wheel_of_another_version_does_not_count(tmp_path):
    wheels = (*[w for w in ALL_WHEELS if not w.startswith("rich")], "rich-14.0.0-py3-none-any.whl")
    with pytest.raises(artifact.ReleaseError, match=r"rich==15\.0\.0"):
        _marked_build(tmp_path, wheels)


def test_the_target_environment_is_linux_cpython_of_the_target():
    env = payload.target_environment(artifact.Target(os="linux", arch="aarch64", python="3.14"))
    assert env["sys_platform"] == "linux" and env["platform_system"] == "Linux"
    assert env["platform_machine"] == "aarch64" and env["python_version"] == "3.14"
    assert env["implementation_name"] == "cpython"


def test_a_malformed_python_version_is_refused():
    with pytest.raises(artifact.ReleaseError, match="major.minor"):
        _built(["--output", "dist", "--python", "3"])


def test_the_builder_needs_no_ssh(tmp_path):
    _, calls = _build(tmp_path)
    assert not any(c[0] in ("ssh", "scp") for c in calls)


# --- reading it back ------------------------------------------------------------


def test_a_built_artifact_reads_back_whole(tmp_path):
    art, _ = _build(tmp_path)
    back = artifact.read_artifact(art.path)
    assert back.sha256 == art.sha256 and back.manifest == art.manifest


def test_an_archive_that_does_not_match_its_checksum_file_is_refused(tmp_path):
    art, _ = _build(tmp_path)
    with art.path.open("ab") as f:
        f.write(b"x")
    with pytest.raises(artifact.ReleaseError, match="does not match"):
        artifact.read_artifact(art.path)


def _rewrite(
    art,
    *,
    drop: str | None = None,
    add: tuple[str, bytes] | None = None,
    change: tuple[str, bytes] | None = None,
    symlink: str | None = None,
) -> Path:
    """The artifact repacked with one thing wrong, and no checksum file."""
    out = art.path.with_name("bad.tar.gz")
    with tarfile.open(art.path) as src, tarfile.open(out, "w:gz") as dst:
        for m in src:
            if m.name == drop:
                continue
            f = src.extractfile(m)
            data = f.read() if f else b""
            if change and m.name == change[0]:
                data = change[1]
            info = tarfile.TarInfo(m.name)
            info.size = len(data)
            dst.addfile(info, io.BytesIO(data))
        for name, data in [add] if add else []:
            info = tarfile.TarInfo(name)
            info.size = len(data)
            dst.addfile(info, io.BytesIO(data))
        if symlink:
            info = tarfile.TarInfo(symlink)
            info.type = tarfile.SYMTYPE
            info.linkname = "/etc/passwd"
            dst.addfile(info)
    return out


@pytest.mark.parametrize(
    ("kwargs", "said"),
    [
        ({"drop": "src/init.q"}, "in the manifest but not the archive"),
        ({"add": ("src/extra.q", b"x")}, "in the archive but not the manifest"),
        ({"change": ("src/init.q", b"tampered")}, "does not match its manifest checksum"),
        ({"add": ("../escape", b"x")}, "not a relative path"),
        ({"symlink": "src/link"}, "not a regular file"),
        ({"drop": artifact.MANIFEST}, "carries no"),
    ],
)
def test_an_artifact_that_differs_from_its_manifest_is_refused(tmp_path, kwargs, said):
    art, _ = _build(tmp_path)
    with pytest.raises(artifact.ReleaseError, match=said):
        artifact.read_artifact(_rewrite(art, **kwargs))


def test_a_truncated_or_corrupt_archive_is_a_named_refusal_not_an_abort(tmp_path):
    """D15: the EOFError read from a cut-short archive escaped, and click reads an
    EOFError as the user's Ctrl-D: the push said only 'Aborted.'"""
    art, _ = _build(tmp_path)
    raw = art.path.read_bytes()
    cut = tmp_path / "trunc.tar.gz"
    cut.write_bytes(raw[: len(raw) // 2])
    with pytest.raises(artifact.ReleaseError, match="trunc.tar.gz is not a readable tar.gz"):
        artifact.read_artifact(cut)
    flipped = tmp_path / "flip.tar.gz"
    mid = len(raw) // 2
    flipped.write_bytes(raw[:mid] + bytes(b ^ 0xFF for b in raw[mid : mid + 50]) + raw[mid + 50 :])
    with pytest.raises(
        artifact.ReleaseError, match="readable tar.gz|is not JSON|carries no|does not match"
    ):
        artifact.read_artifact(flipped)


@pytest.mark.parametrize(
    ("key", "value", "said"),
    [
        ("dirty", None, "'dirty' is missing"),
        ("files", ["a"], "not a name -> checksum table"),
        ("python", ["x"], "'python' is not a dict"),
        ("target", "linux", "'target' is not a dict"),
    ],
)
def test_a_malformed_manifest_is_refused_by_name_not_a_traceback(tmp_path, key, value, said):
    art, _ = _build(tmp_path)
    manifest = {**art.manifest}
    if value is None:
        del manifest[key]
    else:
        manifest[key] = value
    bad = _rewrite(art, change=(artifact.MANIFEST, json.dumps(manifest).encode()))
    with pytest.raises(artifact.ReleaseError, match=said):
        artifact.read_artifact(bad)


def test_an_expected_checksum_is_enforced(tmp_path):
    art, _ = _build(tmp_path)
    with pytest.raises(artifact.ReleaseError, match="not 00"):
        artifact.read_artifact(art.path, expected_sha256="00")


def test_the_artifact_goes_to_dist_at_the_repository_root_by_default(tmp_path):
    """dist/ is gitignored at the root and excluded from every release, so a
    build never packages an earlier build's output."""
    root = tmp_path / "tree"
    tools, _ = _tools(_tree(root))
    art = _built([], root=root, runner=tools)
    assert art.path.parent == root / "dist"
    assert payload.is_excluded("dist/" + art.path.name)


# --- a release runs uqs from its own files (#2199) ----------------------------


def _extracted_release(tmp_path: Path) -> Path:
    """This checkout's real release files, packed by build_artifact as `uqs
    deploy build` packs them and unpacked into a directory with nothing else
    of the checkout beside it. No wheels: the commands run on this test's
    environment, with uqs imported from the release."""
    py = tmp_path / "py"
    (py / "wheels").mkdir(parents=True)
    (py / "requirements.txt").write_text("")
    art = release_build.build_artifact(
        ROOT, tmp_path / "dist", rid="20261106T000000Z-0123456789ab", rev=REV, dirty=True,
        files=payload.tracked_files(ROOT), python_dir=py,
        target=artifact.Target(os="linux", arch="x86_64", python="3.14"),
    )  # fmt: skip
    release = tmp_path / "release"
    with tarfile.open(art.path) as tar:
        tar.extractall(release, filter="data")
    return release


def _uqs_env(release: Path, home: Path) -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith(("UQF_", "UQS_", "PYTHON"))}
    return env | {"PYTHONPATH": str(release / "python" / "uqs" / "src"), "HOME": str(home)}


def _uqs_from(release: Path, cwd: Path, *argv: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-m", "uqs", *argv],
        cwd=cwd, env=_uqs_env(release, cwd),
        capture_output=True, text=True, check=False, timeout=120,
    )  # fmt: skip


def test_an_extracted_release_runs_uqs_config_sources_from_its_own_files(tmp_path):
    """transports.py reads the contract surface's transports.csv: a release
    that did not ship it could not run `uqs config sources` or `stub`."""
    release = _extracted_release(tmp_path)
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    # the uqs that runs is the release's, so its repo_root() is the release
    where = _uqs_from(release, elsewhere, "--version")
    assert where.returncode == 0, where.stdout + where.stderr
    probe = subprocess.run(
        [sys.executable, "-c", "import uqs.paths as p; print(p.repo_root())"],
        cwd=elsewhere, env=_uqs_env(release, elsewhere), capture_output=True, text=True,
        check=True,
    )  # fmt: skip
    assert Path(probe.stdout.strip()).resolve() == release.resolve()
    shown = _uqs_from(release, elsewhere, "config", "sources")
    assert shown.returncode == 0, shown.stdout + shown.stderr
    assert "transports.csv" not in shown.stdout + shown.stderr


def test_a_directory_given_as_the_artifact_is_named_as_one(tmp_path):
    """ERRMSG3-14: a folder that exists was told "no artifact at"."""
    with pytest.raises(artifact.ReleaseError, match="is a directory, not an archive"):
        artifact.checked_archive(tmp_path, artifact.MANIFEST)
    with pytest.raises(artifact.ReleaseError, match="no artifact at"):
        artifact.checked_archive(tmp_path / "nosuch.tar.gz", artifact.MANIFEST)


_JOB = (Path(__file__).parents[3] / "tests/remote/bundle/remote_trades.q").read_text()


def test_a_bundle_folder_edit_makes_the_build_dirty(tmp_path):
    """D01: sidecars/ is packaged but outside payload.ALLOWLIST, so an edit to a
    bundle's file was shipped as dirty: false and push took it with no override."""
    import subprocess

    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    (tmp_path / "sidecars/lob").mkdir(parents=True)
    (tmp_path / "sidecars/lob/a.q").write_text("a:1\n")
    git("add", ".")
    git("commit", "-qm", "c")
    folder = tmp_path / "sidecars/lob"
    assert payload.dirty_under(folder) is False
    (folder / "a.q.swp").write_text("swap\n")
    assert payload.dirty_under(folder) is False, "a swap file is not shipped"
    (folder / "lob_new.q").write_text(_JOB)
    assert payload.dirty_under(folder) is True, "an untracked job file is installed (D09)"
    (folder / "lob_new.q").unlink()
    (folder / "lob new.q").write_text(_JOB)
    assert payload.dirty_under(folder) is True, "git quotes this path (W12)"
    (folder / "lob new.q").unlink()
    (folder / "test_lob.py").write_text("x = 1\n")
    assert payload.dirty_under(folder) is False, "a bundle's test is not shipped"
    (folder / "scratch_streamer.py").write_text("x = 1\n")
    assert payload.dirty_under(folder) is True, "an untracked connector is installed"
    (folder / "scratch_streamer.py").unlink()
    (folder / "a.q").write_text("a:2\n")
    assert payload.dirty_under(folder) is True
    assert payload.dirty_under(tmp_path / "nowhere") is False


def test_an_untracked_connector_counts_in_a_bundle_folder_that_is_its_own_repository(tmp_path):
    """git names its files bare there, so the folder/name match missed them."""
    import subprocess

    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    (tmp_path / "a.q").write_text("a:1\n")
    git("add", ".")
    git("commit", "-qm", "c")
    assert payload.dirty_under(tmp_path) is False
    (tmp_path / "scratch_streamer.py").write_text("x = 1\n")
    assert payload.dirty_under(tmp_path) is True


def test_an_untracked_file_in_a_wheels_sources_makes_the_build_dirty(tmp_path):
    """J01: the wheel is built from the working tree, so an untracked module or a
    scratch .env under python/uqs/src shipped in it as dirty: false."""
    import subprocess

    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    src = tmp_path / "python/uqs/src/uqs"
    src.mkdir(parents=True)
    (src / "a.py").write_text("a = 1\n")
    git("add", ".")
    git("commit", "-qm", "c")
    assert payload.untracked_in_wheels(tmp_path) == []
    (src / "scratch.env").write_text("TOKEN=x\n")
    assert payload.untracked_in_wheels(tmp_path) == ["python/uqs/src/uqs/scratch.env"]
    (src / ".env").write_text("API_KEY=x\n")
    (src / "__pycache__").mkdir()
    (src / "__pycache__" / "a.cpython-314.pyc").write_bytes(b"")
    (tmp_path / ".gitignore").write_text(".env\n__pycache__/\n.DS_Store\n")
    (src.parent / ".DS_Store").write_bytes(b"")  # outside the package: never packed
    assert payload.untracked_in_wheels(tmp_path) == [
        "python/uqs/src/uqs/.env",
        "python/uqs/src/uqs/scratch.env",
    ], "a gitignored .env ships in the wheel too; uv_build leaves out __pycache__"
    assert payload.revision(tmp_path)[1] is False, "revision looks at tracked files only"
    with pytest.raises(artifact.ReleaseError, match="would ship in the Python wheels: .*/.env"):
        build_checks.checked(tmp_path, "uqf")


def test_checked_refuses_a_dirty_bundle_the_tree_check_cannot_see(tmp_path, monkeypatch):
    from types import SimpleNamespace

    root = tmp_path / "tree"
    files = _tree(root)
    folder = root / "sidecars/lob"
    member = SimpleNamespace(bundle=SimpleNamespace(root=folder, name="lob"))
    monkeypatch.setattr(build_checks, "composition_members", lambda *a, **k: [member])
    monkeypatch.setattr(build_checks.foreign_blocks, "refuse", lambda *a, **k: None)
    tools, _ = _tools(files)

    def runner(argv, **kw):  # the bundle's folder alone has an edit
        if "status" in argv and str(folder) in argv:
            return _done(" M sidecars/lob/a.q\n")
        return tools(argv, **kw)

    with pytest.raises(artifact.ReleaseError, match="uncommitted"):
        build_checks.checked(root, "uqf", bundles=["sidecars/lob"], runner=runner)
    assert build_checks.checked(root, "uqf", bundles=["sidecars/lob"], runner=tools).dirty is False
    assert (
        build_checks.checked(
            root, "uqf", bundles=["sidecars/lob"], allow_dirty=True, runner=runner
        ).dirty
        is True
    )


def test_an_output_dir_that_cannot_be_made_is_refused_before_anything_is_built(tmp_path):
    """D16: --output naming a file, or under one, or under a directory with no
    write access, ended in a traceback - after every wheel was fetched, for a build."""
    afile = tmp_path / "afile"
    afile.write_text("x")
    with pytest.raises(artifact.ReleaseError, match="is a file, not a directory"):
        payload.check_output_dir(afile)
    with pytest.raises(artifact.ReleaseError, match="cannot be made: .*afile is a file"):
        payload.check_output_dir(afile / "sub" / "dist")
    locked = tmp_path / "locked"
    locked.mkdir()
    locked.chmod(0o555)
    try:
        with pytest.raises(artifact.ReleaseError, match="cannot be written"):
            payload.check_output_dir(locked / "dist")
    finally:
        locked.chmod(0o755)
    payload.check_output_dir(tmp_path / "new" / "deeper")  # nothing to refuse, nothing made
    assert not (tmp_path / "new").exists()
    root = tmp_path / "tree"
    files = _tree(root)
    tools, calls = _tools(files)
    with pytest.raises(artifact.ReleaseError, match="is a file"):
        build_checks.checked(root, "uqf", output_dir=afile, runner=tools)
    assert not [c for c in calls if "download" in c or "build" in c]


def test_a_staged_rename_into_an_excluded_path_still_counts_as_a_change(tmp_path):
    """`R  old -> new` was judged by `new` alone: moving a shipped file under tests/ read clean."""
    import subprocess

    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    (tmp_path / "sidecars/lob").mkdir(parents=True)
    (tmp_path / "sidecars/lob/tests").mkdir()
    (tmp_path / "sidecars/lob/a.q").write_text("a:1\n")
    git("add", ".")
    git("commit", "-qm", "c")
    git("mv", "sidecars/lob/a.q", "sidecars/lob/tests/a.q")
    assert payload.dirty_under(tmp_path / "sidecars/lob") is True
    # revision() reads the same status over ALLOWLIST: a file it names moving into tests/
    (tmp_path / "python/uqs").mkdir(parents=True)
    (tmp_path / "python/uqs/tests").mkdir()
    (tmp_path / "python/uqs/m.py").write_text("x = 1\n")
    git("add", ".")
    git("commit", "-qm", "d")
    git("mv", "python/uqs/m.py", "python/uqs/tests/m.py")
    assert payload.revision(tmp_path)[1] is True


def test_a_bundle_under_a_folder_the_release_leaves_out_or_an_ignored_file_makes_it_dirty(tmp_path):
    """A bundle's folder is packaged whole wherever it sits: lib/, tests/ and the like exclude
    other files from the release, not a bundle's own, and an ignored `*.q` or connector is
    installed all the same."""
    import subprocess

    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    (tmp_path / ".gitignore").write_text("local_*.q\n*_scratch.py\n")
    for where in ("lib/pb", "dist/pb", "tests/pb", "output/pb"):
        (tmp_path / where).mkdir(parents=True)
        (tmp_path / where / "job.q").write_text("a:1\n")
    git("add", ".")
    git("commit", "-qm", "c")
    for where in ("lib/pb", "dist/pb", "tests/pb", "output/pb"):
        folder = tmp_path / where
        assert payload.dirty_under(folder) is False, where
        (folder / "job.q").write_text("a:2\n")
        assert payload.dirty_under(folder) is True, f"an edit under {where} is shipped"
        (folder / "job.q").write_text("a:1\n")
        (folder / "local_x.q").write_text(_JOB)
        assert payload.dirty_under(folder) is True, "an ignored job file is installed"
        (folder / "local_x.q").unlink()
        (folder / "feed_scratch.py").write_text("x = 1\n")
        assert payload.dirty_under(folder) is True, "an ignored connector is installed"
        (folder / "feed_scratch.py").unlink()


def test_dirty_under_follows_the_installers_rule_for_a_bundles_own_subfolders(tmp_path):
    """Every `*.q` under the bundle but a test file is installed, whatever folder it is in."""
    import subprocess

    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    folder = tmp_path / "sidecars/pb"
    for sub in ("lib", "output", "dist", "tests", "jobs"):
        (folder / sub).mkdir(parents=True)
        (folder / sub / "job.q").write_text("a:1\n")
        (folder / sub / "test_job.q").write_text("t:1\n")
    git("add", ".")
    git("commit", "-qm", "c")
    assert payload.dirty_under(folder) is False
    for sub in ("lib", "output", "dist", "tests", "jobs"):
        (folder / sub / "test_job.q").write_text("t:2\n")
        assert payload.dirty_under(folder) is False, f"{sub}: a q test is not installed"
        (folder / sub / "job.q").write_text("a:2\n")
        assert payload.dirty_under(folder) is True, f"{sub}/job.q is installed"
        (folder / sub / "job.q").write_text("a:1\n")


def test_an_ignored_file_counts_only_when_the_installer_would_take_it(tmp_path):
    """A library's `*.q` in an ignored .venv ships nothing; an ignored job file does."""
    import subprocess

    from uqs.paths import repo_root

    def git(*a):
        subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)

    git("init", "-q")
    git("config", "user.email", "x@example.com")
    git("config", "user.name", "x")
    folder = tmp_path / "sidecars/pb"
    (folder / ".venv/lib").mkdir(parents=True)
    (tmp_path / ".gitignore").write_text(".venv/\nlocal_*.q\n")
    (folder / "bundle.json").write_text("{}")
    git("add", ".")
    git("commit", "-qm", "c")
    (folder / ".venv/lib/lib.q").write_text("a:1\n")
    assert payload.dirty_under(folder) is False, "nothing in an ignored .venv is installed"
    job = (repo_root() / "tests/remote/bundle/remote_trades.q").read_text()
    (folder / "local_job.q").write_text(job)
    assert payload.dirty_under(folder) is True, "an ignored job file is installed"
