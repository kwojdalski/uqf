"""`uqs target config history|show|diff|restore`: a target's config push
history (#2002).

The server is a temporary deployment and `ssh` a stand-in on PATH that runs
the remote command here (as in test_target_adopt.py), so the quoting, the
release's Python and the helper the frontend sends all run for real. Pushes
are made with the helper itself, in process, as an upload through the
frontend would leave them.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import sys
from pathlib import Path
from typing import Any

import pytest
from typer.testing import CliRunner

from uqf_frontend import remote_files, remote_helper
from uqs.cli import app
from uqs.deploy import history, targets

FAKE_SSH = """#!/bin/bash
exec bash -c "${@: -1}"
"""
RELEASE = "20261101T090000Z-abc1234"


@pytest.fixture
def server(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "ssh").write_text(FAKE_SSH)
    (bin_dir / "ssh").chmod(0o755)
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ['PATH']}")
    dest = tmp_path / "srv" / "uqf"
    rel = dest / "releases" / RELEASE
    (rel / ".venv" / "bin").mkdir(parents=True)
    (rel / ".venv" / "bin" / "python").symlink_to(sys.executable)
    (dest / "current").symlink_to(f"releases/{RELEASE}")
    (dest / "shared" / "config").mkdir(parents=True)
    (dest / "shared" / "config" / "app.env").write_bytes(b"a=1\n")
    declared = tmp_path / "deploy_targets.toml"
    declared.write_text(f'[targets.box]\nssh = "ops@box"\ndest = "{dest}"\n')
    monkeypatch.setenv(targets.DECLARATION_ENV, str(declared))
    monkeypatch.delenv(history.HISTORY_ENV, raising=False)
    return dest


def _push(dest: Path, files: dict[str, bytes], overwrite: bool = True) -> str:
    push_id = remote_files.new_push_id()
    opened = remote_helper.handle({"protocol": 1, "op": "push_open", "root": str(dest),
                                   "push_id": push_id, "config_dir": "shared/config",
                                   "user": "kw", "via": "frontend"})  # fmt: skip
    assert opened["ok"], opened
    for path, data in files.items():
        answer = remote_helper.handle(
            {"protocol": 1, "op": "upload", "root": str(dest), "path": path, "size": len(data),
             "sha256": hashlib.sha256(data).hexdigest(), "overwrite": overwrite,
             "push_id": push_id},
            io.BytesIO(data),
        )  # fmt: skip
        assert answer["ok"], answer
    # closed as the browser closes it: a restore refuses a push still open
    closed = remote_helper.handle({"protocol": 1, "op": "push_close", "root": str(dest),
                                   "push_id": push_id})  # fmt: skip
    assert closed["ok"], closed
    return push_id


@pytest.fixture
def logged():
    from loguru import logger

    lines: list[str] = []
    sink = logger.add(lambda m: lines.append(str(m)), level="WARNING", format="{message}")
    yield lines
    logger.remove(sink)


def _uqs(*argv: str):
    return CliRunner().invoke(app, ["target", "config", *argv])


def test_history_lists_the_pushes_newest_first(server):
    first = _push(server, {"shared/config/app.env": b"a=2\n"})
    second = _push(server, {"shared/config/new.csv": b"x\n"}, overwrite=False)
    done = _uqs("history", "box", "--json")
    assert done.exit_code == 0, done.output
    doc = json.loads(done.stdout)
    assert [p["push_id"] for p in doc["pushes"]] == [second, first]
    assert doc["target"] == "box" and doc["pushes"][0]["user"] == "kw"
    table = _uqs("history", "box")
    assert (
        table.exit_code == 0 and second in table.output and "push to shared/config" in table.output
    )


def test_show_says_each_file_and_what_it_is_now(server):
    push = _push(server, {"shared/config/app.env": b"a=2\n"})
    doc = json.loads(_uqs("show", "box", push, "--json").stdout)
    (entry,) = doc["push"]["files"]
    assert entry["action"] == "replace" and entry["now"] == "after"
    assert entry["previous_sha256"] == hashlib.sha256(b"a=1\n").hexdigest()


def test_diff_prints_a_unified_diff_and_hashes_for_binary(server):
    push = _push(server, {"shared/config/app.env": b"a=2\n", "shared/config/b.bin": b"\x00\x01"})
    done = _uqs("diff", "box", push)
    assert done.exit_code == 0, done.output
    assert "-a=1\n+a=2\n" in done.stdout
    assert "binary: 'shared/config/b.bin'" in done.stdout
    one = json.loads(_uqs("diff", "box", push, "shared/config/b.bin", "--json").stdout)
    assert [f["kind"] for f in one["files"]] == ["binary"]


def test_restore_asks_and_a_dry_run_writes_nothing(server, logged):
    push = _push(server, {"shared/config/app.env": b"a=2\n"})
    dry = _uqs("restore", "box", push, "--dry-run")
    assert dry.exit_code == 0, dry.output
    assert "write" in dry.output and "nothing was changed" in dry.output
    unasked = _uqs("restore", "box", push)  # no terminal to ask on, and no --yes
    assert unasked.exit_code != 0 and "--yes" in "".join(logged)
    assert (server / "shared/config/app.env").read_bytes() == b"a=2\n"


def test_restore_round_trip_from_the_cli(server):
    push = _push(server, {"shared/config/app.env": b"a=2\n", "shared/config/n/new": b"n"})
    done = _uqs("restore", "box", push, "--yes")
    assert done.exit_code == 0, done.output
    assert (server / "shared/config/app.env").read_bytes() == b"a=1\n"
    assert not (server / "shared/config/n").exists()
    newest = json.loads(_uqs("history", "box", "--json").stdout)["pushes"][0]
    assert newest["kind"] == "restore" and newest["restores"] == push
    assert newest["via"] == "cli"


def test_a_conflict_or_a_pruned_push_is_refused_writing_nothing(server, monkeypatch, logged):
    push = _push(server, {"shared/config/app.env": b"a=2\n"})  # closed, so prune may take it (E01)
    (server / "shared/config/app.env").write_bytes(b"edited\n")
    refused = _uqs("restore", "box", push, "--yes")
    assert refused.exit_code != 0 and "changed since push" in "".join(logged)
    assert (server / "shared/config/app.env").read_bytes() == b"edited\n"
    monkeypatch.setenv("UQF_FRONTEND_CONFIG_HISTORY_MAX_KEPT", "1")
    remote_helper.handle({"protocol": 1, "op": "push_open", "root": str(server), "max_kept": 1,
                          "push_id": remote_files.new_push_id(),
                          "config_dir": "shared/config"})  # fmt: skip
    gone = _uqs("restore", "box", push, "--yes")
    assert gone.exit_code != 0 and "was pruned" in "".join(logged)


def test_an_unknown_target_is_refused(server, logged):
    done = _uqs("history", "nosuch")
    assert done.exit_code != 0 and "no target 'nosuch' - " in "".join(logged)


def test_show_and_history_print_markup_in_server_held_text_literally(server):
    """A config_dir, user, via or reported path holding `[...]` is shown as
    written - never read as rich markup, which crashes on an unbalanced
    closing tag (#2025)."""
    (server / "shared/config/conf[/x]").mkdir(parents=True)
    push_id = remote_files.new_push_id()
    opened = remote_helper.handle({"protocol": 1, "op": "push_open", "root": str(server),
                                   "push_id": push_id, "config_dir": "shared/config/conf[/x]",
                                   "user": "k[/w]", "via": "web[/v]"})  # fmt: skip
    assert opened["ok"], opened
    data = b"a=1\n"
    answer = remote_helper.handle(
        {"protocol": 1, "op": "upload", "root": str(server), "path": "shared/config/conf[/x]/a",
         "size": len(data), "sha256": hashlib.sha256(data).hexdigest(), "overwrite": False,
         "push_id": push_id},
        io.BytesIO(data),
    )  # fmt: skip
    assert answer["ok"], answer
    reported = [{"path": "x[/b]", "outcome": "cancelled"}]
    closed = remote_helper.handle({"protocol": 1, "op": "push_close", "root": str(server),
                                   "push_id": push_id, "reported": reported})  # fmt: skip
    assert closed["ok"], closed
    shown = _uqs("show", "box", push_id)
    assert shown.exit_code == 0, shown.output
    said = " ".join(shown.stdout.split())  # the header may wrap
    for literal in ("to shared/config/conf[/x] by k[/w] via web[/v]", "'x[/b]' (cancelled)"):
        assert literal in said, shown.stdout
    listed = _uqs("history", "box")
    assert listed.exit_code == 0, listed.output
    assert "k[/w]" in listed.stdout and "web[/v]" in " ".join(listed.stdout.split())


def test_a_manifest_stored_before_2108_reads_in_the_current_words(server):
    """Manifests already on servers say `uncertain` for a file the browser
    could not confirm; it is shown as `unknown`, the one word every per-file
    result now uses, and the summary counts the reported files as
    `reported_count`, leaving `reported` the list (#2108)."""
    push_id = remote_files.new_push_id()
    remote_helper.handle({"protocol": 1, "op": "push_open", "root": str(server),
                          "push_id": push_id, "config_dir": "shared/config"})  # fmt: skip
    reported = [{"path": "shared/config/x", "outcome": "unknown"}]
    closed = remote_helper.handle({"protocol": 1, "op": "push_close", "root": str(server),
                                   "push_id": push_id, "reported": reported})  # fmt: skip
    assert closed["ok"], closed
    stored = server / "shared/config/.uqf-history" / push_id / "manifest.json"
    stored.write_text(stored.read_text().replace('"unknown"', '"uncertain"'))
    shown = _uqs("show", "box", push_id)
    assert shown.exit_code == 0, shown.output
    assert "'shared/config/x' (unknown)" in shown.stdout
    doc = json.loads(_uqs("show", "box", push_id, "--json").stdout)
    assert doc["push"]["reported"] == [{"path": "shared/config/x", "outcome": "unknown"}]
    assert doc["summary"]["reported_count"] == 1 and "reported" not in doc["summary"]
    (listed,) = json.loads(_uqs("history", "box", "--json").stdout)["pushes"]
    assert listed["reported_count"] == 1 and "reported" not in listed


def test_restore_prunes_to_the_retention_set_in_the_settings_view(server, monkeypatch, tmp_path):
    """#2072: retention changed through PUT /settings/runtime is the bound a
    CLI restore passes - not the environment's defaults, which would prune
    away the pushes the Settings view promised to keep."""
    from fastapi.testclient import TestClient

    from uqf_frontend.app import create_app
    from uqf_frontend.config import Settings
    from uqf_frontend.fleet import FakeFleet
    from uqf_frontend.gateway import FakeGateway

    monkeypatch.delenv("UQF_FRONTEND_CONFIG_HISTORY_MAX_KEPT", raising=False)
    monkeypatch.delenv("UQF_FRONTEND_CONFIG_HISTORY_RETENTION_DAYS", raising=False)
    kept = tmp_path / "settings.json"
    token = "k" * 64
    api = TestClient(
        create_app(
            gateway=FakeGateway({}),
            fleet=FakeFleet(),
            settings=Settings(
                enable_writes=True, write_token=token, allowed_hosts=("testserver",),
                settings_file=kept, activity_db=tmp_path / "a.sqlite3",
            ),
        )
    )  # fmt: skip
    seen = api.get("/settings").json()
    changed = api.put(
        "/settings/runtime",
        json={
            "version": seen["runtime_version"],
            "settings": {
                **seen["runtime"],
                "config_history_max_kept": 500,
                "config_history_retention_days": 3000,
            },
        },
        headers={"authorization": f"Bearer {token}"},
    )
    assert changed.status_code == 200, changed.text

    monkeypatch.setenv("UQF_FRONTEND_SETTINGS_FILE", str(kept))
    bounds: list[tuple[Any, Any]] = []
    real: Any = remote_files.restore

    def spy(*args: Any, **kw: Any) -> Any:
        bounds.append((kw["max_kept"], kw["retention_days"]))
        return real(*args, **kw)

    monkeypatch.setattr(remote_files, "restore", spy)
    push = _push(server, {"shared/config/app.env": b"a=2\n"})
    done = _uqs("restore", "box", push, "--dry-run")
    assert done.exit_code == 0, done.output
    assert bounds == [(500, 3000)]


@pytest.mark.parametrize(
    ("old", "new"),
    [
        ("UQF_FRONTEND_CONFIG_HISTORY_KEEP", "UQF_FRONTEND_CONFIG_HISTORY_MAX_KEPT"),
        ("UQF_FRONTEND_CONFIG_HISTORY_DAYS", "UQF_FRONTEND_CONFIG_HISTORY_RETENTION_DAYS"),
    ],
)
def test_restore_refuses_a_history_bound_variable_renamed_by_2111(
    server, monkeypatch, logged, old, new
):
    """The pre-#2111 name is refused by name, never ignored: ignored, the
    restore would prune to the default bound while the operator believed
    their own was in force."""
    push = _push(server, {"shared/config/app.env": b"a=2\n"})
    monkeypatch.setenv(old, "1")
    refused = _uqs("restore", "box", push, "--yes")
    said = "".join(logged)
    assert refused.exit_code != 0
    assert f"{old} is no longer read - set {new}" in said, said


def test_restore_refuses_a_settings_file_written_before_2111(server, monkeypatch, logged, tmp_path):
    """A settings file holding a pre-#2111 key names the key it is now."""
    kept = tmp_path / "settings.json"
    kept.write_text(json.dumps({"config_history_keep": 5}), encoding="utf-8")
    monkeypatch.setenv("UQF_FRONTEND_SETTINGS_FILE", str(kept))
    push = _push(server, {"shared/config/app.env": b"a=2\n"})
    refused = _uqs("restore", "box", push, "--yes")
    said = "".join(logged)
    assert refused.exit_code != 0
    assert "`config_history_keep` is now `config_history_max_kept`" in said, said


def test_restore_json_without_yes_is_refused_and_writes_nothing(server, monkeypatch, terminal):
    monkeypatch.setattr("sys.argv", ["uqs", "--json"])  # json_requested reads it
    push = _push(server, {"shared/config/app.env": b"a=2\n"})
    refused = CliRunner().invoke(
        app, ["target", "config", "restore", "box", push, "--json"], input="y\n"
    )
    doc = json.loads(refused.stdout)
    assert refused.exit_code == 1 and doc["ok"] is False
    assert "--json cannot ask for confirmation: add --yes to restore the files" in doc["error"]
    assert (server / "shared/config/app.env").read_bytes() == b"a=2\n"


def test_restore_json_is_the_plan_then_what_was_restored(server):
    push = _push(server, {"shared/config/app.env": b"a=2\n"})
    plan = json.loads(_uqs("restore", "box", push, "--dry-run", "--json").stdout)
    assert plan["dry_run"] is True and plan["results"] is None and plan["plan"]
    done = json.loads(_uqs("restore", "box", push, "--yes", "--json").stdout)
    assert done["ok"] is True and done["dry_run"] is False and done["restored_as"]
    assert (server / "shared/config/app.env").read_bytes() == b"a=1\n"
