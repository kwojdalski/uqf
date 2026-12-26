"""Regressions from the 2026-12-20 hunt of the uqs CLI under --runtime and --target
(cliout#n / runtimes#n in each test's docstring)."""

from __future__ import annotations

import json

import pytest
from typer.testing import CliRunner

from uqs.cli import app
from uqs.runtimes import RUNTIME_ENV


def _json(args: list[str], runtime: str, monkeypatch: pytest.MonkeyPatch) -> tuple[int, dict]:
    monkeypatch.setenv(RUNTIME_ENV, runtime)
    cut = args.index("--") if "--" in args else len(args)  # after --, the saved command's
    argv = [*args[:cut], "--json", *args[cut:]]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads argv
    done = CliRunner().invoke(app, argv)
    return done.exit_code, json.loads(done.stdout)


def test_profile_show_refuses_what_start_refuses(monkeypatch):
    """cliout#5: `--runtime torq profile show fx` listed 23 processes torq does not have."""
    code, doc = _json(["profile", "show", "fx"], "torq", monkeypatch)
    assert code == 1
    assert "no profile 'fx' in the torq runtime - `uqs --runtime torq profile list`" in doc["error"]
    code, doc = _json(["profile", "show", "essential"], "torq", monkeypatch)
    assert code == 0 and "fxfeed1" not in doc["processes"]


def test_a_dry_run_of_a_job_the_runtime_lacks_is_refused(monkeypatch):
    """cliout#9: `--runtime fx job run alert_sink --once --dry-run` was ok with nothing to run."""
    code, doc = _json(["job", "run", "alert_sink", "--once", "--dry-run"], "fx", monkeypatch)
    assert code == 1 and "no process 'alert_sink1'" in doc["error"], doc


def test_job_list_lists_only_the_runtime_s_jobs(monkeypatch):
    """cliout#6: `--runtime torq job list` listed all of uqf's jobs; under fx, ones fx lacks."""
    code, doc = _json(["job", "list"], "torq", monkeypatch)
    assert code == 1 and "the torq runtime has none of them" in doc["error"]
    code, doc = _json(["job", "list"], "fx", monkeypatch)
    assert code == 0 and "alert_sink" not in {j["job"] for j in doc["jobs"]}
    assert "fx_feed" in {j["job"] for j in doc["jobs"]}


def test_an_override_is_judged_against_every_runtime_that_applies_it():
    """cliout#7: under torq, `config set rdb1 port=<uqf's hdb1 port>` passed, and uqf's
    rdb1 and hdb1 then shared a port: process_overrides.csv is every runtime's."""
    from uqs.paths import UqsError, paths_for_root, repo_root
    from uqs.stack import procs

    uqf, torq = paths_for_root(repo_root(), "uqf"), paths_for_root(repo_root(), "torq")
    taken = procs.get_process_config(uqf, "hdb1", resolve=True)["port"]
    assert taken != procs.get_process_config(torq, "hdb1", resolve=True)["port"]
    with pytest.raises(UqsError, match="in the uqf runtime, which applies the same override") as e:
        procs.set_process_configs(torq, "rdb1", [("port", taken)], dry_run=True)
    assert "`uqs --runtime uqf process list` shows each one's" in str(e.value)  # review


def test_a_connector_is_held_to_the_runtime_s_plant():
    """runtimes#1: under fx, the kafka connector passed the plant check for kafka_message,
    a table fx's plant does not hold, so the tickerplant would drop every row."""
    from uqs.external import feeds
    from uqs.model.runtime_members import plant_tables
    from uqs.paths import paths_for_root, repo_root
    from uqs.runtimes import RUNTIMES

    kafka = feeds.discover()["kafka"]
    assert "kafka_message" not in (plant_tables(RUNTIMES["fx"]) or {"kafka_message"})
    assert "kafka_message" in feeds.unplanted(kafka, paths_for_root(repo_root(), "fx"))
    assert feeds.unplanted(kafka, paths_for_root(repo_root(), "uqf")) == []


@pytest.fixture
def data_root(tmp_path, monkeypatch):
    """Cron entries and presets in the test's own directories."""
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path / "data"))
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "data" / "attachments"))
    return tmp_path


def test_a_saved_command_s_own_runtime_is_recorded_and_listed(data_root, monkeypatch):
    """runtimes#2, #10: `preset add -- --runtime fx ...` recorded uqf, and `cron list`
    never showed an entry's runtime."""
    _, doc = _json(["preset", "add", "p7", "--dry-run", "--", "--runtime", "fx", "status"],
                   "uqf", monkeypatch)  # fmt: skip
    assert doc["runtime"] == "fx"
    add = ["cron", "add", "c9", "--cron", "0 1 * * *", "--", "--runtime", "fx"]
    code, doc = _json([*add, "job", "run", "fx_feed", "--once"], "uqf", monkeypatch)
    assert code == 0 and doc["runtime"] == "fx", doc
    _, doc = _json(["cron", "list"], "uqf", monkeypatch)
    assert [e["runtime"] for e in doc["entries"]] == ["fx"]


def test_a_gate_refusal_inside_the_check_parse_is_said_once(data_root, monkeypatch):
    """runtimes#3: the needs_pipelines gate refused, then parse_run refused again
    ("does not parse: ") - two JSON documents on stdout."""
    code, doc = _json(["preset", "add", "p8", "--dry-run", "--", "graph", "--offline"],
                      "torq", monkeypatch)  # fmt: skip
    assert code == 1 and "the torq runtime has none of this tree's pipelines" in doc["error"]


def test_a_crontab_line_carries_what_located_its_entry():
    """runtimes#11: cron runs a line with a bare environment, so an entry under
    UQS_DATA_ROOT was never found."""
    import shlex
    from datetime import UTC, datetime
    from pathlib import Path

    from uqs.cron import crontab, entries
    from uqs.cron.crontab_env import Shell

    e = entries.entry("c1", "0 * * * *", "job run fx_feed --once")
    env = (("UQS_DATA_ROOT", "/srv/my data"),)
    ctx = crontab.Context(Path("/r"), "/r/uqs", Path("/d/cron.toml"), Path("/d"), "UTC",
                          datetime(2026, 12, 1, tzinfo=UTC), Shell(dict(env)))  # fmt: skip
    words = shlex.split(crontab.entry_lines(e, ctx)[-1].split(None, 5)[5])
    assert words[3:6] == ["UQS_CRON_ENTRY=c1", "UQS_DATA_ROOT=/srv/my data", "/r/uqs"]


def test_a_replay_refusal_s_remedy_names_the_runtime(monkeypatch):
    """runtimes#7: a hand-written "`uqs status`" pointed at the default runtime's fleet."""
    from uqs.paths import UqsError
    from uqs.stack import replay

    monkeypatch.setenv(RUNTIME_ENV, "fx")
    monkeypatch.setattr(replay, "running_plants", lambda timeout=None: [])
    with pytest.raises(UqsError, match="`uqs --runtime fx status` shows the fleet"):
        replay.resolve_plant("nosuch")


def test_the_known_workers_are_the_runtime_s(monkeypatch):
    """runtimes#6: under fx the refusal listed all 30 tree workers, most of which fx lacks."""
    from uqs.paths import UqsError
    from uqs.stack import backfill

    monkeypatch.setenv(RUNTIME_ENV, "fx")
    with pytest.raises(UqsError) as refused:
        backfill.procname_for("nosuch")
    said = str(refused.value)
    assert "in the fx runtime" in said and "hdb_market_data_rebuild_backfill" in said
    assert "demo_deals_backfill" not in said


def test_runtime_diff_s_commands_are_what_the_gate_allows(monkeypatch):
    """runtimes#4: peachq-etl declares pipelines but runs none: `runtime diff uqf peachq-etl`
    reported no command difference while `--runtime peachq-etl graph` refused."""
    code, doc = _json(["runtime", "diff", "uqf", "peachq-etl"], "uqf", monkeypatch)
    assert code == 0 and "graph" in doc["commands"]["only_a"]
    code, doc = _json(["graph", "--offline"], "peachq-etl", monkeypatch)
    assert code == 1 and "the peachq-etl runtime has none" in doc["error"]


def test_a_stub_under_one_runtime_never_hides_another_s_sources():
    """runtimes#9: under torq (no service layer) the stub created the shared application
    file holding only itself, and uqf then read that instead of scripts/torqconfig's."""
    from uqs.paths import UqsError, paths_for_root, repo_root
    from uqs.stack import source_settings

    torq, uqf = paths_for_root(repo_root(), "torq"), paths_for_root(repo_root(), "uqf")
    if source_settings.layers(torq)[0].is_file():
        pytest.skip("this checkout has an application-layer sources.csv already")
    assert source_settings.selected(uqf) is not None
    with pytest.raises(UqsError, match="which another runtime reads"):
        source_settings.add_stub(torq, "demo_deals", "ipc", ("ipc",), dry_run=True)
    said = source_settings.add_stub(uqf, "demo_deals", "ipc", ("ipc",), dry_run=True)
    assert "starting from a copy of" in said or "already has a row" in said


def test_a_generated_qtree_copy_does_not_refuse_the_first_stub(tmp_path, monkeypatch):
    """runtimes#9 review: peachq-etl reads a converted copy of scripts/torqconfig's file
    under its data directory; it is remade from the tree's file, so the first stub under
    uqf, which starts from that file, must be allowed."""
    from uqs.paths import paths_for_root, repo_root
    from uqs.runtimes import RUNTIMES
    from uqs.stack import source_settings

    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path))
    uqf = paths_for_root(repo_root(), "uqf")
    etl = paths_for_root(repo_root(), "peachq-etl")
    if "peachq-etl" not in RUNTIMES or source_settings.layers(uqf)[0].is_file():
        pytest.skip("no peachq-etl runtime, or an application-layer file already")
    copy = source_settings.layers(etl)[1]
    assert etl.torqdata in copy.parents, copy
    copy.parent.mkdir(parents=True)
    tree = source_settings.selected(uqf)
    assert tree is not None
    copy.write_text(tree.read_text())
    assert source_settings.selected(etl) == copy
    said = source_settings.add_stub(uqf, "nosuch_source", "ipc", ("ipc",), dry_run=True)
    assert said.startswith("would add"), said


def test_a_crontab_line_never_freezes_a_value_from_the_env_files(monkeypatch):
    """runtimes#11 review: .env/.envrc are loaded again by the run, so a value they gave
    install must not be frozen onto the line, where later edits never reach it."""
    from uqs.stack import envfiles

    monkeypatch.setenv("UQS_DATA_ROOT", "/from/env")
    monkeypatch.setenv("QCMD", "/from/dotenv/q")
    monkeypatch.setattr(envfiles, "LOADED", envfiles.Loaded(set_from_dotenv=["QCMD"]))
    assert envfiles.set_outside_files(("UQS_DATA_ROOT", "QCMD"), envrc=True) == (
        ("UQS_DATA_ROOT", "/from/env"),
    )


def test_status_flags_a_line_whose_carried_value_changed():
    """runtimes#11 review: a line installed with one UQS_DATA_ROOT, read against another."""
    from dataclasses import replace
    from datetime import UTC, datetime
    from pathlib import Path

    from uqs.cron import crontab, entries
    from uqs.cron.crontab_env import Shell

    e = entries.entry("c1", "0 * * * *", "job run fx_feed --once")
    when = datetime(2026, 12, 1, tzinfo=UTC)
    then = crontab.Context(Path("/r"), "/r/uqs", Path("/d/cron.toml"), Path("/d"), "UTC",
                           when, Shell({"UQS_DATA_ROOT": "/a"}))  # fmt: skip
    text = crontab.plan("", {"c1": e}, then).after
    assert crontab.findings(text, {"c1": e}, then) == []
    now = replace(then, shell=Shell({"UQS_DATA_ROOT": "/b"}))
    [found] = crontab.findings(text, {"c1": e}, now)
    assert found.kind == "environment"
    assert "UQS_DATA_ROOT is /b here and /a on the line" in found.message
