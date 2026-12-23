"""Text from outside - ssh, q - that is only shown is decoded with errors="replace": a byte
that is not UTF-8 (a latin-1 hostname in a banner, q's error text) must not turn a command into
a traceback."""

from __future__ import annotations

import subprocess

from uqs.deploy import adopt, control
from uqs.deploy.remote import Remote

BAD = r"caf\351"  # printf's escape for a lone latin-1 byte


def _runner(argv, **kwargs):
    """The real subprocess.run, with ssh swapped for a command that writes BAD to both streams."""
    return subprocess.run(["sh", "-c", f"printf '{BAD}'; printf '{BAD}' >&2"], **kwargs)


def test_remote_run_replaces_a_byte_that_is_not_utf8():
    done = Remote("h", 5, runner=_runner).run("true", 30, "stage")
    assert done.stdout == "caf�" and done.stderr == "caf�"


def test_adopt_ssh_replaces_a_byte_that_is_not_utf8():
    r = control.Remote("t", "h", "/srv/uqf")
    assert adopt._ssh(r, "true", _runner).stdout == "caf�"


def _declare(tmp_path, monkeypatch, data: bytes):
    path = tmp_path / "deploy_targets.toml"
    path.write_bytes(data)
    monkeypatch.setenv("UQS_DEPLOY_TARGETS", str(path))
    return path


def test_target_adopt_refuses_a_malformed_declaration_as_a_json_document(tmp_path, monkeypatch):
    import json

    from typer.testing import CliRunner

    from uqs import cli

    _declare(tmp_path, monkeypatch, b"x = [\n")
    argv = ["target", "adopt", "n", "--ssh", "h", "--dest", "/srv/n", "--dry-run", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # read by json_requested
    result = CliRunner().invoke(cli.app, argv)
    assert result.exit_code == 1 and "Traceback" not in result.output
    assert "not TOML" in json.loads(result.stdout)["error"]


def test_target_edit_refuses_a_latin1_declaration_without_a_traceback(tmp_path, monkeypatch):
    from typer.testing import CliRunner

    from uqs import cli

    _declare(tmp_path, monkeypatch, b'[targets.s]\nssh = "h.\xe9"\n')
    result = CliRunner().invoke(cli.app, ["target", "edit"])
    assert result.exit_code == 1 and not isinstance(result.exception, UnicodeDecodeError)
