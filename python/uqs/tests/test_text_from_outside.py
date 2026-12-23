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


# ---- values and files from outside that are empty, unreadable or the wrong shape


def test_job_attachment_add_refuses_an_empty_option_value(tmp_path):
    from typer.testing import CliRunner

    from uqs import cli

    base = ["job", "attachment", "add", "a1", "crypto_book_1s", "--base-port", "19000", "--dry-run"]
    for flag in ("--host", "--discovery", "--tickerplant", "--user", "--ssh", "--consumer"):
        result = CliRunner().invoke(cli.app, [*base, flag, ""])
        assert result.exit_code == 2, flag
        assert "is empty" in result.output, flag


def test_an_empty_source_version_is_a_usage_error_not_the_workers_default():
    import pytest

    from uqs.paths import UqsUsageError
    from uqs.stack import backfill

    with pytest.raises(UqsUsageError, match="--source-version is empty"):
        backfill.resolve_version("demo_events_backfill", "")


def test_an_unreadable_dotenv_is_skipped_with_a_warning_not_a_traceback(tmp_path, monkeypatch):
    from uqs.stack import envfiles

    (tmp_path / ".env").write_text("A=1\n")
    real = type(tmp_path).read_bytes

    def denied(self):
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr(type(tmp_path), "read_bytes", denied)
    try:
        assert envfiles._readable_text(tmp_path / ".env") == ""
    finally:
        monkeypatch.setattr(type(tmp_path), "read_bytes", real)


def test_a_bundle_ledger_that_is_not_an_object_is_refused_by_name(tmp_path, monkeypatch):
    import pytest

    from uqs.model import runtime_members
    from uqs.paths import UqsError

    (tmp_path / "src" / "etl").mkdir(parents=True)
    (tmp_path / "src" / "etl" / "installed_bundles.json").write_text("[]")
    monkeypatch.setattr(runtime_members, "repo_root", lambda: tmp_path)
    with pytest.raises(UqsError, match="installed_bundles.json is not an object of bundles"):
        runtime_members._ledger()


def test_an_outcome_file_with_a_non_utf8_error_byte_is_still_the_recorded_outcome(tmp_path):
    """q writes a failure's error text raw: the unreadable file was read as "no outcome yet", and
    a recorded failure was reported abandoned."""
    from datetime import UTC, datetime

    from uqs.stack import once

    path = tmp_path / "outcome.json"
    path.write_bytes(
        b'{"started_at":"2026-12-23T10:00:00.000000000","outcome":"failed","code":%d,'
        b'"reason":"bad symbol: caf\xe9"}' % once.CODES["failed"]
    )
    got = once.read(path, datetime(2026, 12, 23, tzinfo=UTC))
    assert got is not None and got.outcome == "failed" and "caf" in got.reason
