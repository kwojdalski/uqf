"""Presets (#3491): `uqs preset add PRESET -- COMMAND`, `uqs preset run PRESET [OPTIONS]`,
list, show, remove, two layers, and a cron entry that runs one
(`uqs cron add E --cron X -- preset run P`)."""

from __future__ import annotations

import json
import re
import subprocess
from pathlib import Path

import pytest
from plain_cli import PlainRunner

from uqs import cli
from uqs.cron import entries
from uqs.paths import UqsError
from uqs.preset import execute, store

runner = PlainRunner()


@pytest.fixture
def places(tmp_path, monkeypatch):
    """A machine directory and a repository of the test's own; every child uqs captured."""
    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path / "data"))
    monkeypatch.delenv("UQS_ATTACH_DIR", raising=False)
    repo = tmp_path / "repo"
    repo.mkdir()
    monkeypatch.setattr(store, "repo_root", lambda: repo)
    ran: list[dict] = []

    class Done:
        returncode = 3

    def fake_run(argv, cwd=None, env=None):
        ran.append({"argv": argv, "cwd": cwd, "env": env})
        return Done()

    monkeypatch.setattr(execute.child, "run", fake_run)
    return {"repo": repo, "machine": tmp_path / "data" / "runs", "ran": ran}


def _uqs(*argv: str):
    return runner.invoke(cli.app, list(argv), env={"COLUMNS": "200"})


def _said(result, log_text=None) -> str:
    text = result.output + (log_text() if log_text else "")
    return " ".join(re.sub("[│╭╮╰╯─┃━┏┓┗┛┡┩└┘┌┐├┤┼]", " ", text).split())


BACKFILL = ["job", "backfill", "demo_deals_backfill", "--last", "3d", "--source-version", "v1"]


# --- the store ------------------------------------------------------------------------------------


def test_a_machine_run_overrides_a_shared_one_whole(places):
    (places["repo"] / "runs.toml").write_text(
        '[a]\nrun = "job list"\nnote = "shared"\n[b]\nrun = "status"\n'
    )
    places["machine"].mkdir(parents=True)
    (places["machine"] / "runs.toml").write_text('[a]\nrun = "job list --json"\n')
    runs = store.load()
    assert (runs["a"].run, runs["a"].layer, runs["a"].note) == ("job list --json", "machine", "")
    assert (runs["b"].layer, runs["b"].runtime) == ("shared", "uqf")
    assert store.overridden() == {"a"}


@pytest.mark.parametrize(
    ("text", "complaint"),
    [
        (
            '[a]\nrun = "x"\ncron = "* * * * *"\n',
            "takes `run`, and optionally `runtime` and `note`",
        ),
        ("[a]\nrun = 3\n", "`run` must be a string"),
        ('[a]\nrun = ""\n', "`run` is empty"),
        ('[a]\nrun = "x"\nruntime = "nope"\n', "is not a runtime"),
        ('["Bad Name"]\nrun = "x"\n', "is not a preset name"),
        ('[run]\nrun = "x"\n', "one of `uqs preset`'s own commands"),
    ],
)
def test_a_malformed_file_is_refused_naming_what_is_wrong(places, text, complaint):
    (places["repo"] / "runs.toml").write_text(text)
    with pytest.raises(UqsError, match=re.escape(complaint)):
        store.load()


def test_an_outcome_is_recorded_and_the_last_one_read_back(places):
    assert store.last_outcome("a") is None
    store.record("a", {"exit_code": 1, "started": "s1", "ended": "e1"})
    store.record("a", {"exit_code": 0, "started": "s2", "ended": "e2"})
    assert store.last_outcome("a") == {"exit_code": 0, "started": "s2", "ended": "e2"}


def _record_many(name, k):
    for i in range(400):
        store.record(name, {"w": k, "i": i, "pad": "x" * 60})


def test_runs_recording_at_once_never_rotate_a_fresh_file_over_the_kept_generation(
    places, monkeypatch
):
    """The size check, rotation and append are one locked step: two runs that both saw the file
    over its limit renamed the second one's fresh file over the generation the first had kept."""
    import multiprocessing as mp
    import time

    limit = 10_000
    monkeypatch.setenv("UQS_CRON_LOG_MAX_BYTES", str(limit))
    file = store.outcomes_path("p")
    kept = file.with_name(file.name + ".1")
    procs = [mp.get_context("fork").Process(target=_record_many, args=("p", k)) for k in range(5)]
    for proc in procs:
        proc.start()
    deadline = time.monotonic() + 90
    short = []
    while any(proc.is_alive() for proc in procs) and time.monotonic() < deadline:
        try:
            size = kept.stat().st_size
        except FileNotFoundError:
            continue
        if size < limit:
            short.append(size)
    for proc in procs:
        proc.join(timeout=5)
        assert proc.exitcode == 0
    assert not short, (
        f"a generation below the {limit}-byte limit was kept: {sorted(set(short))[:5]}"
    )


def test_a_repeated_option_clashes_and_a_repeatable_one_does_not():
    class P:
        def __init__(self, *opts, multiple=False, secondary=()):
            self.opts, self.multiple, self.secondary_opts, self.count = (
                list(opts),
                multiple,
                list(secondary),
                False,
            )

    params = [
        P("--from"),
        P("--date", multiple=True),
        P("--lock", secondary=("--no-lock",)),
        P("job"),
    ]
    assert execute.clashes(params, ["--from", "x"], ["--from=y"]) == ["--from"]
    assert execute.clashes(params, ["--date", "a"], ["--date", "b"]) == []
    assert execute.clashes(params, ["--lock"], ["--no-lock"]) == ["--lock/--no-lock"]
    assert execute.clashes(params, ["job"], ["job"]) == [], "an argument's name is not an option"


def test_an_option_saved_in_clicks_attached_short_form_clashes_too():
    class P:
        opts, secondary_opts, multiple, count = ["--lines", "-l"], [], False, False

    for saved, extra in [
        (["-l5"], ["--lines", "7"]),
        (["--lines", "5"], ["-l7"]),
        (["-l", "5"], ["-l7"]),
    ]:
        assert execute.clashes([P], saved, extra) == ["--lines/-l"], (saved, extra)
    assert execute.clashes([P], ["-l5"], ["--other", "-x7"]) == []
    assert execute.clashes([P], ["-3"], ["-l7"]) == [], "a negative number is not an option"


# --- the command ----------------------------------------------------------------------------------


def test_a_run_is_saved_checked_and_run_by_name(places):
    result = _uqs("preset", "add", "catchup", "--note", "three days", "--", *BACKFILL)
    assert result.exit_code == 0, result.output
    saved = store.get("catchup")
    assert (saved.args, saved.note, saved.layer) == (BACKFILL, "three days", "machine")
    result = _uqs("preset", "run", "catchup", "--", "--dry-run")
    assert result.exit_code == 3, "the command's own exit code"
    call = places["ran"][-1]
    assert call["argv"][-len(BACKFILL) - 1 :] == [*BACKFILL, "--dry-run"], "the options appended"
    assert (call["env"]["UQS_RUNTIME"], call["env"][execute.ENV]) == ("uqf", "catchup")
    last = store.last_outcome("catchup")
    assert last is not None
    assert (last["exit_code"], last["command"]) == (3, ["uqs", *BACKFILL, "--dry-run"])


def test_an_option_the_run_already_gives_is_refused_and_a_repeatable_one_appended(places, log_text):
    day = [
        "job",
        "backfill",
        "demo_deals_backfill",
        "--date",
        "2026-10-19",
        "--source-version",
        "v1",
    ]
    _uqs("preset", "add", "day", "--", *day)
    result = _uqs("preset", "run", "day", "--source-version", "v2")
    assert result.exit_code != 0
    assert "preset day already gives --source-version" in _said(result, log_text)
    assert not places["ran"], "nothing ran"
    result = _uqs("preset", "run", "day", "--date", "2026-10-21")
    assert result.exit_code == 3, result.output
    assert places["ran"][-1]["argv"][-2:] == ["--date", "2026-10-21"]


@pytest.mark.parametrize(
    ("argv", "complaint"),
    [
        (["preset", "add", "a", "--", "job", "no-such-command"], "does not parse"),
        (["preset", "add", "a", "--", "job"], "names a group, not a command"),
        (["preset", "add", "a", "--", "job", "list", "--help"], "asks for help"),
        (["preset", "add", "Bad", "--", "job", "list"], "is not a preset name"),
        (["preset", "add", "list", "--", "job", "list"], "one of `uqs preset`'s own commands"),
        (
            ["preset", "add", "b", "--", "preset", "run", "a"],
            "runs a preset - save the command itself",
        ),
        (["preset", "run", "nosuch"], "nosuch is not a preset"),
    ],
)
def test_what_add_and_run_refuse(places, argv, complaint, log_text):
    store.save("machine", {"a": store.run("a", "job list")})
    result = _uqs(*argv)
    assert result.exit_code != 0
    assert complaint in _said(result, log_text)


def test_a_shared_run_is_saved_in_the_repository_and_a_machine_one_overrides_it(places):
    assert _uqs("preset", "add", "jobs", "--shared", "--", "job", "list").exit_code == 0
    assert "jobs" in store.load_layer("shared")
    result = _uqs("preset", "add", "jobs", "--", "job", "list", "--json")
    assert "overrides the shared preset jobs" in _said(result)
    rows = json.loads(_uqs("preset", "list", "--json").output)["presets"]
    assert [(r["run"], r["layer"]) for r in rows] == [("jobs", "machine (over shared)")]


def test_show_and_remove(places, log_text):
    _uqs("preset", "add", "jobs", "--shared", "--", "job", "list")
    doc = json.loads(_uqs("preset", "show", "jobs", "--json").output)
    assert (doc["command"], doc["layer"], doc["last"]) == ("uqs job list", "shared", None)
    result = _uqs("preset", "remove", "jobs")
    assert "is in the shared presets (with --shared)" in _said(result, log_text)
    assert _uqs("preset", "remove", "jobs", "--shared", "--yes").exit_code == 0
    assert store.load() == {}


def test_a_presets_command_is_one_string_in_list_and_show(places):
    _uqs("preset", "add", "p1", "--shared", "--", "status", "--json")
    listed = json.loads(_uqs("preset", "list", "--json").output)
    shown = json.loads(_uqs("preset", "show", "p1", "--json").output)
    assert (
        [r["command"] for r in next(iter(listed.values()))]
        == [shown["command"]]
        == ["uqs status --json"]
    )


def test_a_dry_run_add_saves_nothing(places):
    result = _uqs("preset", "add", "jobs", "--dry-run", "--", "job", "list")
    assert result.exit_code == 0
    assert "would save jobs" in _said(result)
    assert store.load() == {}


# --- cron ---------------------------------------------------------------------------------------


def test_a_cron_entry_runs_the_saved_run_as_it_is_saved_then(places):
    from uqs.cli.cron.cron import resolved

    store.save("machine", {"catchup": store.run("catchup", " ".join(BACKFILL), "uqf")})
    e = entries.entry("daily", "10 6 * * 1-5", "preset run catchup --date 2026-10-19")
    runs_as, parsed = resolved(e)
    assert parsed.path == ("job", "backfill")
    assert runs_as.args == [*BACKFILL, "--date", "2026-10-19"]
    assert runs_as.name == "daily", "its outcomes stay the entry's"
    store.save(
        "machine", {"catchup": store.run("catchup", " ".join(BACKFILL[:-1] + ["v2"]), "uqf")}
    )
    assert resolved(e)[0].args[-3:] == ["v2", "--date", "2026-10-19"], (
        "an edit to the run reaches the entry"
    )


@pytest.mark.parametrize("before", ["--debug", "--runtime fx"])
def test_a_cron_entry_with_a_global_option_before_the_preset_runs_that_preset(places, before):
    """The preset name is the one the command parsed, not the third word (#3519)."""
    from uqs.cli.cron.cron import resolved

    store.save("machine", {"catchup": store.run("catchup", " ".join(BACKFILL), "uqf")})
    e = entries.entry("daily", "10 6 * * 1-5", f"{before} preset run catchup --date 2026-10-19")
    runs_as, parsed = resolved(e)
    assert parsed.path == ("job", "backfill")
    assert runs_as.args == [*BACKFILL, "--date", "2026-10-19"]


def test_cron_refuses_a_saved_run_that_is_not_schedulable(places, monkeypatch, log_text):
    monkeypatch.setattr("uqs.cron.entries.directory", lambda: places["machine"].parent / "cron")
    store.save("machine", {"jobs": store.run("jobs", "job list")})
    result = _uqs("cron", "add", "nightly", "--cron", "0 1 * * *", "--", "preset", "run", "jobs")
    assert result.exit_code != 0
    assert "job list" in _said(result, log_text) or "schedul" in _said(result, log_text)


def test_cron_refuses_at_the_firing_a_preset_replaced_by_one_it_cannot_run(
    places, monkeypatch, log_text
):
    """`cron add` checked the preset as it was; a replaced one is checked again when it fires."""
    monkeypatch.setattr("uqs.cron.entries.directory", lambda: places["machine"].parent / "cron")
    store.save("machine", {"p": store.run("p", " ".join(BACKFILL), "uqf")})
    entries.save({"c1": entries.entry("c1", "0 1 * * *", "preset run p")})
    store.save("machine", {"p": store.run("p", "--target prod --yes stop all", "uqf")})
    result = _uqs("cron", "run", "c1", "--dry-run")
    assert result.exit_code != 0
    assert "cannot be scheduled" in _said(result, log_text)


def test_the_tree_ships_a_shared_runs_file_that_loads():
    repo = Path(__file__).resolve().parents[3]
    shared = store.load_layer("shared", repo=repo)
    assert shared, "runs.toml at the repository root names the shared runs"


def test_remove_asks_first_and_a_no_removes_nothing(places, terminal):
    _uqs("preset", "add", "p1", "--", "job", "list")
    assert runner.invoke(cli.app, ["preset", "remove", "p1"], input="n\n").exit_code == 1
    assert "p1" in store.names("machine")
    assert _uqs("preset", "remove", "p1", "--yes").exit_code == 0


def test_remove_json_without_yes_is_refused_and_removes_nothing(places, monkeypatch):
    monkeypatch.setattr("sys.argv", ["uqs", "--json"])  # json_requested reads it
    _uqs("preset", "add", "p1", "--", "job", "list")
    r = runner.invoke(cli.app, ["preset", "remove", "p1", "--json"], input="y\n")
    doc = json.loads(r.stdout)
    assert r.exit_code == 1 and doc["ok"] is False
    assert "--json cannot ask for confirmation: add --yes to remove the preset" in doc["error"]
    assert "p1" in store.names("machine")


def test_run_dry_run_names_the_command_and_runs_nothing(places):
    _uqs("preset", "add", "p1", "--", "job", "list")
    r = _uqs("preset", "run", "p1", "--dry-run")
    assert r.exit_code == 0, r.output
    assert "would run p1: uqs job list" in _said(r) and not places["ran"]


# --- the 2026-12-18 hunt -------------------------------------------------------------------------


@pytest.mark.parametrize("words", [["--version"], ["--install-completion", "zsh"]])
def test_an_eager_root_option_is_refused_not_acted_on(
    places, words, log_text, monkeypatch, tmp_path
):
    """`--install-completion` in a saved command wrote the shell's rc and exited 0 with
    nothing saved; `--version` printed before the refusal document."""
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    result = _uqs("preset", "add", "pe", "--", *words)
    assert result.exit_code == 1
    assert "does not parse" in _said(result, log_text) and "acts as soon as" in _said(
        result, log_text
    )
    assert "uqs 0" not in result.output and not (tmp_path / "home").exists()
    assert store.load() == {}


def test_an_invalid_run_does_not_stop_another_from_running(places):
    places["machine"].mkdir(parents=True)
    (places["machine"] / "runs.toml").write_text(
        '[good]\nrun = "job list"\n[bad]\nrun = "job list"\nruntime = "nosuch"\n'
    )
    assert store.get("good").run == "job list"
    with pytest.raises(UqsError, match="nosuch"):
        store.get("bad")


def test_an_invalid_cron_entry_does_not_stop_a_good_one_and_can_be_removed(
    places, monkeypatch, tmp_path
):
    cron = tmp_path / "cron"
    cron.mkdir()
    monkeypatch.setattr("uqs.cron.entries.directory", lambda: cron)
    (cron / "cron.toml").write_text(
        '[e1]\ncron = "10 6 * * 1"\nrun = "job list"\n[bad]\ncron = "10 6 * * 1"\n'
        'run = "job list"\ntz = "Mars/Base"\n'
    )
    assert set(entries.load(only="e1")) == {"e1"}
    with pytest.raises(UqsError, match="Mars/Base"):
        entries.load()
    assert _uqs("cron", "remove", "bad", "--yes").exit_code == 0
    assert set(entries.load()) == {"e1"}


def test_add_and_remove_keep_every_other_preset_as_written(places):
    """hunt1220 configedit #2/#6: `add` rewrote every hand-written preset not in normalized
    form (no runtime, an unjoined run), dropping its comments; `remove` took the comment
    above the next preset's header."""
    file = store.path("machine")
    file.parent.mkdir(parents=True)
    hand = (
        '[p2]\nrun = "status"   # quick look\nnote = "hand"\n\n'
        "# p1: the morning check\n"
        '[p1]\nrun = "process   list"\n'
    )
    file.write_text(hand)
    current = store.load_layer("machine")
    store.save("machine", {**current, "p3": store.run("p3", "status")})
    assert file.read_text().startswith(hand) and "[p3]" in file.read_text()
    store.drop("machine", "p2")
    assert file.read_text().startswith('# p1: the morning check\n[p1]\nrun = "process   list"\n')


@pytest.mark.parametrize("layer", ["machine", "shared"])
@pytest.mark.parametrize("again", [None, ("job", "list", "--json"), ("job", "list")])
def test_a_preset_removed_during_its_run_gets_no_outcome_back(places, monkeypatch, layer, again):
    """The run's end wrote the outcomes file `remove` had deleted, so a preset saved later under
    the name read "last exit 0" though it never ran. One that is still there is recorded."""
    shared = ["--shared"] if layer == "shared" else []
    assert _uqs("preset", "add", "x", *shared, "--", "job", "list").exit_code == 0
    kept = again == ("job", "list")

    def meanwhile(argv, cwd=None, env=None):
        if not kept:
            assert _uqs("preset", "remove", "x", *shared, "--yes").exit_code == 0
            if again:
                assert _uqs("preset", "add", "x", *shared, "--", *again).exit_code == 0
        return subprocess.CompletedProcess(argv, 7)

    monkeypatch.setattr(execute.child, "run", meanwhile)
    r = store.get("x")
    assert execute.execute(r, r.args) == 7
    assert (store.last_outcome("x", layer) is not None) == kept


def test_a_preset_whose_file_is_held_keeps_the_commands_exit_code(places, monkeypatch, capsys):
    assert _uqs("preset", "add", "x", "--", "job", "list").exit_code == 0
    monkeypatch.setattr(store, "LOCK_WAIT_SECONDS", 0.05)
    with store.locked("machine"):
        assert execute.execute(store.get("x"), ["job", "list"]) == 3
    assert "its outcome could not be recorded" in capsys.readouterr().err


def test_a_preset_s_outcomes_are_its_layer_s(places):
    """A machine preset overriding a shared one of its name was shown with the shared one's last
    run, though it never ran, and removing it deleted that run's record."""
    assert _uqs("preset", "add", "x", "--shared", "--", "job", "list").exit_code == 0
    assert _uqs("preset", "run", "x").exit_code == 3
    assert _uqs("preset", "add", "x", "--", "status").exit_code == 0

    def last() -> tuple[object, object]:
        shown = json.loads(_uqs("preset", "show", "x", "--json").stdout)["last"]
        (row,) = json.loads(_uqs("preset", "list", "--json").stdout)["presets"]
        return shown and shown["layer"], row["last_exit_code"]

    assert last() == (None, None), "the machine one never ran"
    _uqs("preset", "run", "x")
    assert last() == ("machine", 3)
    assert _uqs("preset", "remove", "x", "--yes").exit_code == 0
    assert last() == ("shared", 3), "and the shared one's record is still there"
