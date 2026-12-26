"""Fixes from the CLI hunt (#3501): a wrapper that is transparent to signals, presets that do
not widen an MCP client, a crontab that round-trips byte for byte, and smaller edges."""

from __future__ import annotations

import os
import signal
import subprocess
import sys
import textwrap
import threading
import time
import tomllib
from datetime import UTC, datetime
from pathlib import Path

import pytest
from plain_cli import PlainRunner

from uqs import cli, mcp, mcp_preset, remedy
from uqs.cron import child, crontab, entries, guard, runs, schedule
from uqs.preset import execute, store
from uqs.stack import backfill_wait
from uqs.stack import rerun as stack_rerun
from uqs.stack.redact import redact

runner = PlainRunner()
REPO = Path(__file__).resolve().parents[3]


@pytest.fixture
def places(tmp_path, monkeypatch):
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path / "data"))
    monkeypatch.delenv("UQS_ATTACH_DIR", raising=False)
    repo = tmp_path / "repo"
    repo.mkdir()
    monkeypatch.setattr(store, "repo_root", lambda: repo)
    return {"repo": repo, "machine": tmp_path / "data" / "runs"}


def _uqs(*argv: str):
    return runner.invoke(cli.app, list(argv), env={"COLUMNS": "200"})


# --- C07, C08: the child gets the signals and is waited for ------------------------------------


def _script(tmp_path: Path, body: str) -> list[str]:
    path = tmp_path / "child.py"
    path.write_text(textwrap.dedent(body))
    return [sys.executable, str(path)]


def test_an_interrupt_of_the_wrapper_waits_for_the_child_to_finish(tmp_path):
    marker = tmp_path / "done"
    argv = _script(
        tmp_path,
        f"""
        import time, pathlib
        pathlib.Path({str(marker)!r} + ".up").write_text("up")
        time.sleep(1.0)
        pathlib.Path({str(marker)!r}).write_text("DONE")
        raise SystemExit(3)
        """,
    )
    # the wrapper runs in a process of its own: a SIGINT to the test's own process reached
    # pytest's worker, where another test's thread could reap the child first (code 0)
    wrapper = subprocess.Popen(
        [
            sys.executable,
            "-c",
            "import sys; from uqs.cron import child; sys.exit(child.run(sys.argv[1:]).returncode)",
            *argv,
        ]
    )
    up = Path(str(marker) + ".up")
    deadline = time.monotonic() + 30
    while not up.exists() and time.monotonic() < deadline and wrapper.poll() is None:
        time.sleep(0.05)
    assert up.exists(), "the child never started"
    wrapper.send_signal(signal.SIGINT)
    assert wrapper.wait(timeout=30) == 3, "the child's own code, not 130"
    assert marker.read_text() == "DONE", "its cleanup was not cut off"


def test_a_sigterm_to_the_wrapper_reaches_the_child_and_it_is_waited_for(tmp_path):
    marker = tmp_path / "term"
    argv = _script(
        tmp_path,
        f"""
        import signal, sys, time, pathlib
        def stop(*_):
            pathlib.Path({str(marker)!r}).write_text("TERM")
            sys.exit(7)
        signal.signal(signal.SIGTERM, stop)
        pathlib.Path({str(marker)!r} + ".up").write_text("up")
        time.sleep(20)
        """,
    )
    up = Path(str(marker) + ".up")

    def term():
        deadline = time.monotonic() + 10
        while not up.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        os.kill(os.getpid(), signal.SIGTERM)

    threading.Thread(target=term).start()
    started, before = time.monotonic(), signal.getsignal(signal.SIGTERM)
    assert child.run(argv).returncode == 7
    assert marker.read_text() == "TERM" and time.monotonic() - started < 15
    assert signal.getsignal(signal.SIGTERM) is before, "the wrapper's own handler is back"


def _refusal(name: str) -> str | None:
    call = {"preset": name, "commands": []}
    return mcp_preset.preset_refusal(call, mcp.EXCLUDED, mcp.confirms, mcp.terminal_flags)


# --- C09: a preset does not widen what a client may do -----------------------------------------


@pytest.mark.parametrize(
    ("command", "complaint"),
    [
        ("exec summary", "not a tool"),
        ("clean --yes", "preview unless confirm=true"),
        ("--target foo status", "on a target"),
        ("deploy rollback", "preview unless confirm=true"),
        ("cron run e1", "e1 is not an entry"),  # failing closed
        ("cron add e1 --cron '0 6 * * *' -- --target foo --yes job run fxfeed1 --once", "a target"),
    ],
)
def test_a_preset_the_client_could_not_run_directly_is_refused(places, command, complaint):
    store.save("machine", {"p": store.run("p", command)})
    why = _refusal("p")
    assert why is None if complaint is None else (why is not None and complaint in why)


@pytest.mark.parametrize(
    ("command", "flag"),
    [
        ("logs stp1 --follow", "--follow"),
        ("logs stp1 -f", "-f"),
        ("logs stp1 -fl50", "--follow"),  # clustered short flags, as the CLI parses them
        ("logs stp1 --subscribe", "--subscribe"),
        ("status -i", "-i"),
        ("status --every 5", "--every"),
    ],
)
def test_a_preset_with_a_terminal_only_flag_is_refused_naming_it(places, command, flag):
    """I05: a tool never offers these, and the call would be held to the hour-long timeout."""
    store.save("machine", {"p": store.run("p", command)})
    why = _refusal("p")
    assert why is not None and flag in why and "only a terminal can use" in why


def test_a_preset_of_an_ordinary_command_is_allowed_and_an_unknown_one_refused(places):
    store.save("machine", {"p": store.run("p", "job list")})
    assert _refusal("p") is None
    assert "nosuch is not a preset" in str(_refusal("nosuch"))


def test_a_presets_global_options_are_read_as_the_child_reads_them(monkeypatch):
    """Cut at the first word equal to the command's, `--runtime status --target T --yes
    status` hid --target and --yes behind --runtime's value."""
    from uqs.cli.cron.cron import parse_run
    from uqs.cli.preset import preset

    words = ["--runtime", "status", "--target", "foo", "--yes", "status"]
    monkeypatch.setattr(preset, "compose", lambda *_a: (None, words, parse_run(["status"])))
    assert "on a target" in str(_refusal("p"))


@pytest.mark.parametrize(
    ("saved", "complaint"),
    [
        ("--target foo --yes job run fxfeed1 --once", "on a target"),
        ("preset run remote", "on a target"),  # the preset it runs, as saved now
        ("job run fxfeed1 --once", None),
    ],
)
def test_a_cron_tool_refuses_a_command_run_on_a_target_as_preset_run_does(
    places, monkeypatch, saved, complaint
):
    """uqs_cron_add saved, and uqs_cron_run ran, what uqs_preset_run refuses: a command
    answering for itself on a target, unattended."""
    store.save("machine", {"remote": store.run("remote", "--target foo --yes status")})
    monkeypatch.setattr(entries, "path", lambda root=None: places["repo"] / "schedules.toml")
    entries.save({"e1": entries.entry("e1", "0 6 * * *", saved)})
    for path, call in (("cron add", {"commands": saved.split()}), ("cron run", {"entry": "e1"})):
        why = mcp_preset.cron_refusal(path, call)
        assert why is None if complaint is None else complaint in str(why)


@pytest.fixture
def dotenv_data(places, monkeypatch, tmp_path):
    """The data root set only in the repository's .env, as uqs-mcp's server never loads it."""
    data = tmp_path / "dotenv-data"
    (places["repo"] / ".env").write_text(f"UQS_DATA_ROOT={data}\n")
    monkeypatch.setattr("uqs.stack.envfiles.repo_root", lambda: places["repo"])
    monkeypatch.setenv("UQS_DATA_ROOT", str(data))  # to save into it, then gone
    yield
    assert "UQS_DATA_ROOT" not in os.environ, "the lookup left the file's value behind"


def _call_refusal(path: str, arguments: dict) -> str | None:
    return mcp_preset.call_refusal(path, arguments, mcp.EXCLUDED, mcp.confirms, mcp.terminal_flags)


def test_a_tools_lookup_reads_the_data_root_the_env_file_sets(dotenv_data, monkeypatch):
    """Without the server loading .env, a preset or cron entry kept where only .env points
    was not found (preset refused) or let through (cron failed open)."""
    store.save("machine", {"jl": store.run("jl", "job list")})
    entries.save({"e1": entries.entry("e1", "0 6 * * *", "--target foo --yes job list")})
    monkeypatch.delenv("UQS_DATA_ROOT")
    assert _call_refusal("preset run", {"preset": "jl"}) is None
    assert "on a target" in str(_call_refusal("cron run", {"entry": "e1"}))


def test_a_cron_entry_that_is_not_there_is_refused(places):
    """Failing closed: a missing entry was let through to the child."""
    assert _call_refusal("cron run", {"entry": "nope"}) == (
        "nope is not an entry (`uqs cron list` names them)"
    )


# --- C10..C16, C18: the preset commands --------------------------------------------------------


def test_run_prints_its_header_on_stderr_and_markup_is_data(places, monkeypatch):
    monkeypatch.setattr(
        execute.child, "run", lambda argv, **kw: subprocess.CompletedProcess(argv, 0)
    )
    store.save("machine", {"br": store.run("br", "query rdb1 'select [/x] from t'")})
    result = _uqs("preset", "run", "br")
    assert result.exit_code == 0, result.output
    assert "[/x]" in result.stderr and "br:" not in result.stdout


def test_a_preset_runs_where_it_is_typed_not_in_the_repository(places, monkeypatch):
    seen = {}
    monkeypatch.setattr(
        execute.child, "run",
        lambda argv, **kw: seen.update(kw) or subprocess.CompletedProcess(argv, 0),
    )  # fmt: skip
    store.save("machine", {"jl": store.run("jl", "job list")})
    assert _uqs("preset", "run", "jl").exit_code == 0
    assert seen["cwd"] is None


def test_a_removed_preset_leaves_no_outcome_for_the_next_of_its_name(places):
    store.save("machine", {"bad": store.run("bad", "logs nosuchproc")})
    store.record("bad", {"exit_code": 1, "started": "x", "ended": "y"})
    assert _uqs("preset", "remove", "bad", "--yes").exit_code == 0
    _uqs("preset", "add", "bad", "--", "job", "list")
    assert store.last_outcome("bad") is None


def test_a_dry_run_add_of_a_taken_name_is_refused_as_the_real_one_is(places, log_text):
    store.save("machine", {"vv": store.run("vv", "job list")})
    result = _uqs("preset", "add", "vv", "--dry-run", "--", "job", "list")
    assert result.exit_code != 0 and "vv is saved already" in log_text()


def test_a_shared_preset_hidden_by_a_machine_one_says_so(places):
    store.save("machine", {"jl": store.run("jl", "job list")})
    result = _uqs("preset", "add", "--shared", "jl", "--", "status")
    assert result.exit_code == 0
    assert "this machine's own preset jl overrides it" in " ".join(result.output.split())


def test_saving_a_preset_keeps_the_files_comments(places):
    shared = places["repo"] / "runs.toml"
    shared.write_text('# the header\n#\n# more\n\n[a]\nrun = "job list"\nruntime = "uqf"\n')
    assert _uqs("preset", "add", "--shared", "jl", "--", "status").exit_code == 0
    assert _uqs("preset", "remove", "jl", "--shared", "--yes").exit_code == 0
    text = shared.read_text()
    assert text.startswith("# the header\n#\n# more\n") and "[a]" in text and "jl" not in text


def test_an_outcome_that_cannot_be_recorded_does_not_lose_the_commands_code(places, monkeypatch):
    monkeypatch.setattr(
        execute.child, "run", lambda argv, **kw: subprocess.CompletedProcess(argv, 0)
    )

    def refuse(*a, **k):
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr(execute.store, "record", refuse)
    store.save("machine", {"jl": store.run("jl", "job list")})
    result = _uqs("preset", "run", "jl")
    assert result.exit_code == 0
    assert "could not be recorded" in result.stderr


def test_the_shared_presets_are_held_to_the_jobs_own_rules():
    """A backfill of the demo worker builds 1D bars: its range must be whole days, so never
    --last (which is [now-N, now)) and no bound off a midnight."""
    from uqs.cli.cron.cron import parse_run

    shared = tomllib.loads((REPO / "runs.toml").read_text())
    assert shared
    for name, fields in shared.items():
        words = store.run(name, fields["run"]).args
        parsed = parse_run(words)  # the real command tree: the command parses
        if parsed.path != ("job", "backfill"):
            continue
        assert "--last" not in words, f"{name}: --last is never day-aligned"
        for flag in ("--from", "--to"):
            if flag in words:
                value = words[words.index(flag) + 1]
                assert "T" not in value and ":" not in value, f"{name}: {flag} {value}"


# --- C21, C22, C29: the crontab is the user's --------------------------------------------------


def _fake(tmp_path, monkeypatch, content: bytes):
    store_file = tmp_path / "crontab.bin"
    store_file.write_bytes(content)
    script = tmp_path / "fake_crontab.py"
    script.write_text(
        textwrap.dedent(f"""\
        import pathlib, sys
        store = pathlib.Path({str(store_file)!r})
        if sys.argv[1] == "-l":
            sys.stdout.buffer.write(store.read_bytes())
        else:
            store.write_bytes(sys.stdin.buffer.read())
        """)
    )
    monkeypatch.setattr(crontab, "COMMAND", (sys.executable, str(script)))
    return store_file


def _ctx():
    root = Path("/repo-a")
    now = datetime(2026, 12, 1, tzinfo=UTC)
    return crontab.Context(root, "/repo-a/bin/uqs", root / "cron.toml", root / "cron", "UTC", now)


def test_a_crontab_that_is_not_utf8_round_trips_byte_for_byte(tmp_path, monkeypatch):
    mine = b"# caf\xe9\r\n0 1 * * * /usr/bin/backup\r\n"
    stored = _fake(tmp_path, monkeypatch, mine)
    text = crontab.read()
    entry = entries.entry("d", "10 6 * * *", "job backfill syn_backfill --last 1d")
    planned = crontab.plan(text, {"d": entry}, _ctx())
    planned.diff().encode("utf-8")  # printable: no lone surrogate
    crontab.write_over(text, planned.after)
    assert stored.read_bytes().startswith(mine)
    again = crontab.plan(crontab.read(), {}, _ctx())
    crontab.write_over(crontab.read(), again.after)
    assert stored.read_bytes() == mine, "removing ours restores theirs"


@pytest.mark.parametrize("char", ["\x0c", "\x85", " ", "\x1c"])
def test_a_line_holding_a_character_splitlines_breaks_at_is_one_line(char):
    mine = f"0 1 * * * mail -s 'a{char}b' x\n"
    entry = entries.entry("d", "10 6 * * *", "job backfill syn_backfill --last 1d")
    after = crontab.plan(mine, {"d": entry}, _ctx()).after
    assert after.startswith(mine)


def test_a_cron_tz_line_above_the_block_is_reported():
    entry = entries.entry("d", "10 6 * * *", "job backfill syn_backfill --last 1d")
    text = "CRON_TZ=America/New_York\n0 9 * * * /x\n"
    after = crontab.plan(text, {"d": entry}, _ctx()).after
    zone = [f for f in crontab.findings(after, {"d": entry}, _ctx()) if f.kind == "zone"]
    assert zone and "CRON_TZ" in zone[0].message
    assert not [f for f in crontab.findings("0 9 * * * /x\n", {}, _ctx()) if f.kind == "zone"]


# --- C28: what cron refuses or reads differently -----------------------------------------------


@pytest.mark.parametrize("text", ["*/ * * * *", "5/15 * * * *", "1-5/ * * * *"])
def test_an_empty_step_and_a_step_on_a_number_are_refused(text):
    with pytest.raises(schedule.CronError, match="step"):
        schedule.parse(text)


def test_a_step_after_a_star_or_a_range_still_parses():
    assert schedule.parse("*/15 * * * *").minutes == {0, 15, 30, 45}
    assert schedule.parse("5-20/5 * * * *").minutes == {5, 10, 15, 20}


# --- C20: a firing that cannot start is a failed run -------------------------------------------


def test_a_firing_whose_preset_is_gone_is_a_failed_outcome(tmp_path, monkeypatch):
    monkeypatch.setenv("UQS_ATTACH_DIR", str(tmp_path / "attachments"))
    e = entries.entry("p1", "10 6 * * *", "preset run gone")
    entries.save({"p1": e})
    assert runs.refused(e, "gone is not a preset") == 1
    last = runs.last_outcome("p1")
    assert last is not None and last["exit_code"] == 1
    assert runs.status(e, datetime.now(UTC))["state"] == "failing"
    assert "gone is not a preset" in entries.log_path("p1").read_text()


# --- C30: the early check does not read a file `.env` would move away --------------------------


def test_the_early_check_says_nothing_when_a_dotenv_may_move_the_entries(tmp_path, monkeypatch):
    repo = tmp_path / "tree"
    repo.mkdir()
    (repo / ".env").write_text("UQS_DATA_ROOT=/elsewhere\n")
    monkeypatch.setattr("uqs.paths.repo_root", lambda: repo)
    assert guard._env_may_move_entries({})
    assert not guard._env_may_move_entries({"UQS_DATA_ROOT": "/elsewhere"})
    (repo / ".env").unlink()
    assert not guard._env_may_move_entries({})


# --- C24: the printed rerun command is scoped like every remedy --------------------------------


def test_the_rerun_command_names_the_runtime_and_the_target(monkeypatch):
    row = {"worker": "w", "range_from": "2026-12-01T00:00:00.000000000",
           "range_to": "2026-12-02T00:00:00.000000000", "source_version": "v1"}  # fmt: skip
    monkeypatch.delenv(remedy.VIA_TARGET_ENV, raising=False)
    monkeypatch.setenv("UQS_RUNTIME", "crypto")
    assert (stack_rerun.rerun_command(row, facts=[]) or "").startswith(
        "uqs --runtime crypto job backfill w"
    )
    monkeypatch.setenv(remedy.VIA_TARGET_ENV, "uat")
    assert (stack_rerun.rerun_command(row, facts=[]) or "").startswith(
        "uqs --target uat job backfill w"
    )


# --- C25: redaction leaves times and error locations alone -------------------------------------


@pytest.mark.parametrize("text", ["started 2026-12-11T15:58:10+00:00 failed", "lib.q:12:34:oops"])
def test_redaction_leaves_a_time_and_a_file_line_column_alone(text):
    assert redact(text) == text


@pytest.mark.parametrize(
    "address", ["h:5010:user", "h:5010:1svc", "10.0.0.1:5010:007", ":h:5010:u"]
)
def test_redaction_still_masks_an_ipc_password(address):
    assert redact(f"{address}:pw rest") == f"{address}:<redacted> rest"


# --- C26: a --last run clipped at today's midnight did all there was to do ---------------------


@pytest.mark.parametrize(("clipped", "code"), [("2026-12-10", 0), ("2026-12-09", 1)])
def test_a_last_run_that_ends_after_midnight_is_judged_by_its_launch_day(
    tmp_path, monkeypatch, clipped, code
):
    """The plan is clipped when the run starts, however long it then takes."""
    import json

    from uqs import paths as stack_paths

    launched = datetime(2026, 12, 10, 23, 50, tzinfo=UTC)
    start = datetime(2026, 12, 8, 23, 50, tzinfo=UTC)
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    (tmp_path / "airflow_status_w1.txt").write_text(json.dumps({
        "state": "completed", "source_version": "v1", "error": "",
        "range_from": "2026-12-08T23:50:00.000000000",
        "range_to": "2026-12-10T23:50:00.000000000",
        "clipped_to": f"{clipped}T00:00:00.000000000",
        "updated_at": "2026-12-11T00:20:00.000000000",
    }))  # fmt: skip
    ended = backfill_wait.wait_for_outcome(
        stack_paths.default_paths(), "w1", "v1", start, launched, launched,
        sleep=lambda _: None, is_up=lambda: True,
        now=lambda: datetime(2026, 12, 11, 0, 20, tzinfo=UTC),
    )  # fmt: skip
    assert ended[:2] == ("completed", code)


def test_a_clip_at_the_live_days_midnight_is_no_gap():
    status = {"clipped_to": "2026-12-11T00:00:00.000000000",
              "range_to": "2026-12-11T16:03:46.970000000",
              "updated_at": "2026-12-11T16:04:10.000000000"}  # fmt: skip
    assert backfill_wait.uncovered_tail(status) == ""
    earlier = {**status, "clipped_to": "2026-12-09T00:00:00.000000000"}
    assert backfill_wait.uncovered_tail(earlier), "a real gap still is one"
    later = {**status, "updated_at": "2026-12-14T00:00:00.000000000"}
    assert backfill_wait.uncovered_tail(later), (
        "a historical range clipped at its day's start is one"
    )


# --- C31: a base port out of range is a usage error --------------------------------------------


@pytest.mark.parametrize("argv", [["schema", "rdb1"], ["query", "rdb1", "1+1"]])
def test_a_base_port_out_of_range_is_a_usage_error(argv):
    result = _uqs(*argv, "--base-port", "70000")
    assert result.exit_code == 2, result.output


# --- C32, C26: what a backfill's document says ran, and what --wait is told ---------------------


def _backfill_json(monkeypatch, *args: str) -> tuple[dict, dict]:
    import json
    from types import SimpleNamespace

    from typer.testing import CliRunner

    from uqs.stack import backfill as stack_backfill

    seen: dict = {}
    monkeypatch.setattr(
        stack_backfill, "start", lambda *a, **k: SimpleNamespace(returncode=0, stdout="")
    )

    def wait(*a, **k):
        seen.update(k)
        return ("completed", 0, "")

    monkeypatch.setattr(backfill_wait, "wait_for_outcome", wait)
    argv = ["job", "backfill", "demo_deals_backfill", "--source-version", "v1", "--wait", "--json"]
    result = CliRunner().invoke(cli.app, [*argv, *args])
    assert result.exit_code == 0, result.output
    return json.loads(result.stdout), seen


def test_a_backfill_of_separate_days_names_the_days_in_its_document(monkeypatch):
    doc, _ = _backfill_json(monkeypatch, "--date", "2026-12-01", "--date", "2026-12-03")
    assert doc["dates"] == ["2026-12-01", "2026-12-03"]
    one, _ = _backfill_json(monkeypatch, "--date", "2026-12-01")
    assert "dates" not in one


def test_w18_a_preset_with_a_name_the_rules_refuse_can_still_be_removed(places):
    store.path("machine").parent.mkdir(parents=True, exist_ok=True)
    store.path("machine").write_text('["Bad Name"]\nrun = "job list"\n')
    assert _uqs("preset", "remove", "Bad Name", "--yes").exit_code == 0
    assert store.names("machine") == []
