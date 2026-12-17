"""`uqs data`, `config` and `connector` edges from the third bug hunt (#3396 CLIA3-*):
an option of the wrong mode refused rather than ignored, a filter that matched
nothing told apart from an empty store, a recovery command quoted for the shell,
--help answered on any runtime, a hint that names the HDB acted on, one rule for a
secret's variable, and a --last example a log replay takes.

Nothing here reads an HDB or starts a process, so nothing needs q.
"""

from __future__ import annotations

import shlex
from pathlib import Path

import pytest
from plain_cli import PlainRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.cli.common import q_login
from uqs.cli.common.shared import app
from uqs.cli.connector import external
from uqs.cli.data import compress_offline_show, migrate, snapshot
from uqs.paths import UqsError
from uqs.timerange import resolve


def run(*argv: str, env: dict[str, str] | None = None):
    return PlainRunner().invoke(app, list(argv), env={"COLUMNS": "300", **(env or {})})


@pytest.mark.parametrize(
    ("argv", "said"),
    [
        (("--additive",), "--additive is for --apply on the whole runtime"),
        (("--hdb", "h", "--table", "t", "--apply", "--additive"),
         "--additive is for --apply on the whole runtime"),
        (("--base-port", "7000"), "--base-port is for --table, --attachment or --hdb"),
    ],
)  # fmt: skip
def test_data_check_refuses_an_option_its_mode_ignores(argv, said, log_text):
    """--additive without --apply or on the scoped path, and --base-port on the whole
    runtime, were accepted and ignored (CLIA3-5)."""
    result = run("data", "check", *argv)
    assert result.exit_code == 2, result.output
    assert said in log_text()


def test_a_dataset_filter_that_matches_nothing_is_not_an_empty_store(monkeypatch, capsys):
    """`snapshot list --dataset TYPO` said nothing was recorded (CLIA3-9)."""
    stored = [{"snapshot_id": "markout_a", "datasets": ["fx_markout"]}]
    monkeypatch.setattr(snapshot, "_paths", lambda: None)
    monkeypatch.setattr(
        snapshot.snapshots, "listing",
        lambda _paths, dataset: [r for r in stored if dataset in (None, *r["datasets"])],
    )  # fmt: skip
    monkeypatch.setattr(snapshot, "console", type("C", (), {"print": staticmethod(print)})())
    snapshot._print_list([], [], False, "fx_markot")
    assert "no snapshot configures fx_markot (1 recorded)" in capsys.readouterr().out
    snapshot._print_list([], [], False)
    assert "no configuration snapshot is recorded here yet" in capsys.readouterr().out


def test_the_recovery_mv_is_quoted_for_the_shell():
    """A path with a space made `mv` take four arguments (CLIA3-11)."""
    line = compress_offline_show.mv(
        {"backup": "/tmp sp/b/px", "live": "/hdb sp/2026.11.02/px", "backup_present": True}
    )
    assert shlex.split(line) == ["mv", "/tmp sp/b/px", "/hdb sp/2026.11.02/px"]


@pytest.mark.parametrize(
    "argv", [("connector", "start", "--help"), ("data", "snapshot", "list", "-h")]
)
def test_help_is_answered_on_a_runtime_without_pipelines(argv):
    """The torq runtime's refusal ran before Click's --help (CLIA3-12)."""
    result = run("--runtime", "torq", *argv)
    assert result.exit_code == 0, result.output
    assert "Usage" in result.output and "none of this tree's pipelines" not in result.output


def test_a_runtime_without_pipelines_still_refuses_the_command(log_text):
    result = run("--runtime", "torq", "data", "snapshot", "list")
    assert result.exit_code != 0
    assert "none of this tree's pipelines" in log_text()


def test_migrate_of_a_foreign_hdb_does_not_name_hdb1(monkeypatch, tmp_path: Path):
    """`--hdb DIR --apply` said "restart hdb1" for a directory hdb1 does not serve
    (CLIA3-13)."""
    monkeypatch.setattr(migrate, "_paths", lambda: None)
    monkeypatch.setattr(migrate.hdb_migrate, "migrate", lambda *a, **kw: "migrated")
    result = run("data", "migrate", "t", "--hdb", str(tmp_path), "--date", "2026-11-02",
                 "--cast", "port", "--apply", "--yes")  # fmt: skip
    assert result.exit_code == 0, result.output
    said = " ".join(result.output.split())
    assert f"reload each HDB process serving {tmp_path}" in said and "hdb1" not in said


def test_one_rule_for_a_secrets_variable(monkeypatch):
    """q_password took a variable set to "", and the connector called it "not set"
    (CLIA3-15): both refuse it now, saying it is empty."""
    monkeypatch.setenv("QPW", "")
    with pytest.raises(UqsError, match=r"--password-env QPW: \$QPW is empty"):
        q_login.q_password("QPW")
    with pytest.raises(UqsError, match=r"--tp-credential-env QPW: \$QPW is empty"):
        external._secrets_from_env({"tp_credential_env": "QPW"})
    monkeypatch.delenv("QPW")
    with pytest.raises(UqsError, match=r"\$QPW is not set"):
        q_login.q_password("QPW")


def test_a_log_replay_is_shown_the_last_it_takes():
    """--help gave `--last 3d`, which a log replay refuses, and the refusal did not
    name `--last 1d` (CLIA3-16)."""
    result = run("data", "replay", "--help")
    help_text = " ".join(result.output.split())
    assert "--last 1d is yesterday" in help_text and "--last 3d" not in help_text
    with pytest.raises(UqsError, match=r"--last 1d \(yesterday\)"):
        resolve(None, None, None, 3 * 86400.0).day("data replay replays")
