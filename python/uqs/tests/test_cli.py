"""Tests for the `uqs` command surface (cli/entry.py).

WHY THIS FILE EXISTS. `scripts/test.py coverage` reported cli/entry.py at 0% of
275 statements - the entire user-facing CLI, executed by nothing. The one
test that named it, test_module_split.py, reads it as TEXT to scan for
facade references. (Naming that pattern literally here would make this
file fail that scan - it cannot tell an example from a call, which is why
it excludes itself.) So every command's wiring was unverified: a
dropped `--port`, a swallowed exit code, an argument passed in the wrong
order would all have shipped green.

WHAT IS AND IS NOT TESTED HERE. `core` is separately and thoroughly tested,
so re-testing its behaviour through the CLI would only make those tests
slower and more brittle. What is untested without this file is the WIRING:

  * does each command call the core function it claims to,
  * with the options the user typed actually reaching it,
  * does a failure become a non-zero exit rather than a traceback,
  * and does a subprocess's exit code survive to the caller.

That last one is the reason to care. `start`, `stop`, `restart`, `print` and
`summary` all end in `raise typer.Exit(code=result.returncode)`. If any of
them returned 0 while torq.sh failed, CI would go green on a stack that
never came up, and nothing else in this repository would notice.

Every test monkeypatches `core`, so nothing here starts a process,
opens a socket or touches output/.
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass, field
from pathlib import Path
from types import ModuleType
from typing import Any, cast

import pytest

# The CLI is a package of command families now (see cli/entry.py): the `cli`
# package itself still exposes the assembled `app` and `main`, and each
# command's own helpers live in the family module that registers it.
import typer
from plain_cli import PlainRunner
from typer.testing import CliRunner
from which_support import fake_which

from uqs import cli, runtimes, timefmt
from uqs import paths as stack_paths
from uqs.attach import backfill_remote
from uqs.checks import schema_view
from uqs.cli.common import json_out, pipelines, safety, shared, sorting, table_browser
from uqs.cli.fleet import lifecycle, start_warnings
from uqs.cli.fleet import query as query_cli
from uqs.cli.job import create_backfill
from uqs.cli.summary import summary, summary_columns, summary_graph, summary_table
from uqs.external import connection, crypto, kafka_feed
from uqs.external.crypto import (
    CRYPTO_FILLS_RECORDER_TABLE,
    CRYPTO_REAL_FILLS_RECORDER_TABLE,
    CRYPTO_RECORDER_DEFAULT_VENUES,
)
from uqs.model import profiles
from uqs.model.pipeline_edges import LICENCE_CONNECTION_LIMIT
from uqs.paths import UqsError, UqsPaths, UqsUsageError
from uqs.stack import (
    alive,
    coverage_loss,
    deployment,
    listing,
    log_follow,
    probe,
    runtime,
    start_extras,
    stream_health,
    table_export,
)
from uqs.stack import channel as stack_channel
from uqs.stack import clean as stack_clean
from uqs.stack import gateway as stack_gateway
from uqs.stack import logs as stack_logs
from uqs.stack import multitail as stack_multitail
from uqs.stack import procs as stack_procs
from uqs.stack import render as stack_render
from uqs.stack.listing import SUMMARY_COLUMNS, SUMMARY_GRAPH_COLUMNS

runner = CliRunner()

#: Grabbed at import so `_known_procs` can restore it after the autouse
#: fixture stubs the name out.
_real_assert_known_procnames = stack_procs.assert_known_procnames


@dataclass
class Completed:
    """Stands in for subprocess.CompletedProcess, which is all the streaming
    commands use of it."""

    returncode: int = 0
    stdout: str = ""


@dataclass
class Recorder:
    """Records one call so a test can assert on the arguments, not just that
    something was called."""

    calls: list[tuple[tuple[Any, ...], dict[str, Any]]] = field(default_factory=list)
    result: Any = None
    raises: Exception | None = None

    def __call__(self, *args: Any, **kwargs: Any) -> Any:
        self.calls.append((args, kwargs))
        if self.raises is not None:
            raise self.raises
        return self.result

    @property
    def kwargs(self) -> dict[str, Any]:
        return self.calls[-1][1]

    @property
    def args(self) -> tuple[Any, ...]:
        return self.calls[-1][0]


@dataclass
class _Paths:
    """Stands in for UqsPaths. No test here cares what it points at, but
    it has to have the attributes the commands read - a bare sentinel string
    made `summary`'s debug line an AttributeError in tests only."""

    torqdata: str = "TORQDATA"
    runtime: str = "uqf"
    log_dir: Path = Path("TORQDATA/logs")
    orchestrator_dir: Path = Path("TORQDATA/orchestrator")
    #: Never written here, so deployment.members() finds no set (#1318).
    generated_deployment: Path = Path("TORQDATA/deployment.txt")
    #: The real tree: `connector start` reads its plant tables and Kafka
    #: topics before a start (#1786).
    repo_root: Path = Path(__file__).resolve().parents[3]

    @property
    def runtime_declaration(self) -> runtimes.Runtime:
        return runtimes.RUNTIMES[self.runtime]


@pytest.fixture(autouse=True)
def _no_real_paths(monkeypatch):
    """`_paths()` reads the filesystem and the vendored tree. Every command
    calls it, and no test here cares what it returns.

    The lifecycle guard is stubbed out for the same reason. It reads the real
    process table, which `_Paths` cannot stand in for, and most tests here
    drive commands with invented names (`p0`, `p1`, ... for the cap
    arithmetic) that no registry would know. Tests that are ABOUT the guard
    take the `_known_procs` fixture, which puts the real one back against a
    small stub registry.

    The port map is stubbed empty too - no word names a process - since
    `_Paths` cannot be read for one either. A test about process names
    patches its own (`_conn`); `_known_procs` no longer turns the error
    reading `_Paths` into an empty set (#1759).
    """
    monkeypatch.setattr(stack_paths, "default_paths", _Paths)
    monkeypatch.setattr(listing, "configured_ports", lambda _paths, _base_port=None: {})
    monkeypatch.setattr(stack_procs, "assert_known_procnames", lambda _paths, _procs: None)


def _patch(monkeypatch, module: ModuleType, name: str, **kw) -> Recorder:
    """Replace `module.name` with a recorder. Patched on the module that
    DEFINES it, which is where every caller looks it up."""
    rec = Recorder(**kw)
    monkeypatch.setattr(module, name, rec)
    return rec


# ------------------------------------------------- the streaming commands


@pytest.mark.parametrize(
    ("command", "fn"), [("start", "start"), ("stop", "stop"), ("restart", "restart")]
)
def test_a_lifecycle_command_calls_its_core_function(monkeypatch, command, fn):
    rec = _patch(monkeypatch, runtime, fn, result=Completed())
    result = runner.invoke(cli.app, [command])
    assert result.exit_code == 0
    assert rec.args[1] == "all", "the default process selector is 'all'"


def test_a_bare_stop_says_it_stops_every_running_process_started_by_name_too():
    """`stop` with no names stops the startwithall=1 rows and every other
    process of the stack that is up (#3033); its help said startwithall=1
    alone when that was all it stopped (#1040), and must say both now."""
    shown = " ".join(runner.invoke(cli.app, ["stop", "--help"]).output.replace("│", " ").split())
    assert "every running process of the stack" in shown
    assert "startwithall=1" in shown and "started by name since" in shown


@pytest.fixture
def _known_procs(monkeypatch):
    """Put the real guard back, against a two-row stub registry.

    Undoes the autouse stub above. `_Paths` cannot satisfy the real process
    table reader, so `list_process_names` is what gets faked - the guard's
    decision is what is under test, not the table's contents.
    """
    monkeypatch.setattr(stack_procs, "assert_known_procnames", _real_assert_known_procnames)
    monkeypatch.setattr(stack_procs, "list_process_names", lambda _paths: ["rdb1", "stp1"])


@pytest.mark.parametrize(
    "command", ["start", "stop", "restart", "start --dry-run", "start -f", "restart -f"]
)
def test_an_unknown_process_is_refused_before_anything_runs(monkeypatch, _known_procs, command):
    """A typo must not reach torq.sh.

    It used to: `uqs start xyz` printed a licence-cap warning whose count
    included the nonexistent process, then the vendored script's own
    `hostname: illegal option` noise, then `xyz failed - unavailable
    processname` - and exited **0**. The exit code is the part that mattered,
    because it made a typo indistinguishable from a successful start to
    anything scripting this.

    The exit code is asserted here; the wording of the refusal is asserted in
    test_the_refusal_names_the_typo_and_the_alternatives, against the error
    itself. `_die` reports through loguru, whose handler holds the stderr it
    was built with, so neither capsys nor capfd sees it through CliRunner's
    stream swap - asserting on the raise is both simpler and more direct.
    """
    for fn in ("start", "stop", "restart", "print_procs"):
        _patch(monkeypatch, runtime, fn, result=Completed())
    result = runner.invoke(cli.app, [*command.split(), "definitely_not_a_process"])
    assert result.exit_code == 1, "a typo must be a failure, not a silent success"


def test_the_refusal_names_the_typo_and_the_alternatives(_known_procs):
    """The message has to be actionable: what was wrong, and what was valid."""
    with pytest.raises(UqsError) as excinfo:
        # cast: `_known_procs` stubs the only thing that reads `paths`, so the
        # stub never has to satisfy UqsPaths at runtime.
        stack_procs.assert_known_procnames(cast("UqsPaths", _Paths()), "rdb1 xyz")
    message = str(excinfo.value)
    assert "xyz" in message and "rdb1" not in message, "only the name that is unknown"
    assert "`uqs process list` names them" in message, "where the real names are"
    assert "Nothing was started or stopped" in message


def test_the_refusal_never_dumps_every_name(monkeypatch, _known_procs):
    """It printed all 65 names as a Python list (#1885): one message, the
    unknown name and where to look, whatever the command."""
    monkeypatch.setattr(stack_procs, "list_process_names", lambda _paths: ["stp1", "hdb1", "rdb1"])
    with pytest.raises(UqsError) as excinfo:
        stack_procs.assert_known_procnames(cast("UqsPaths", _Paths()), "xyz")
    assert "[" not in str(excinfo.value)
    assert str(excinfo.value).startswith(str(stack_procs.unknown_processes("xyz")))


@pytest.mark.parametrize("selector", ["all", " all ", "rdb1", "rdb1 stp1"])
def test_valid_selectors_raise_nothing(_known_procs, selector):
    """`all` is torq.sh's own word for the startwithall rows, not a process,
    so it must pass the guard without being looked up."""
    stack_procs.assert_known_procnames(cast("UqsPaths", _Paths()), selector)


@pytest.mark.parametrize("command", ["start", "stop", "restart"])
def test_the_guard_does_not_reach_the_stack(monkeypatch, _known_procs, command):
    """Refusal happens before the vendored script is invoked at all."""
    rec = _patch(monkeypatch, runtime, command, result=Completed())
    runner.invoke(cli.app, [command, "definitely_not_a_process"])
    assert rec.calls == [], "nothing should have been handed to torq.sh"


@pytest.mark.parametrize("selector", ["all", "rdb1"])
def test_known_selectors_still_pass_through(monkeypatch, _known_procs, selector):
    """`all` is torq.sh's own word and must reach it unexpanded."""
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", selector])
    assert result.exit_code == 0
    assert rec.args[1] == selector


def _up(
    monkeypatch,
    args: list[str],
    already: set[str] | Exception,
    rows=(),
    command: tuple[str, ...] = ("start", "--follow", "--stop-on-exit"),
):
    """Run `uqs start --follow --stop-on-exit` with the stack faked: the follow starts, then
    returns as a Ctrl-C would. Returns the launch and stop recorders and the
    follow call. `command` is `restart --follow`."""
    start = _patch(monkeypatch, runtime, command[0], result=Completed())
    stop = _patch(monkeypatch, runtime, "stop", result=Completed())
    monkeypatch.setattr(stack_logs, "resolve_procnames", lambda paths, names: names.split())
    monkeypatch.setattr(listing, "list_items", lambda *a, **kw: list(rows))

    def running(port):
        if isinstance(already, Exception):
            raise already
        return already

    monkeypatch.setattr(lifecycle, "_running", running)
    follow: dict[str, Any] = {}

    def fake_follow(paths, procnames, start_fn, min_level=None):
        follow.update(procnames=procnames, min_level=min_level)
        start_fn()

    monkeypatch.setattr(log_follow, "follow_during", fake_follow)
    result = runner.invoke(cli.app, [*command, *args])
    return result, start, stop, follow


def test_up_starts_follows_and_on_ctrl_c_stops_only_what_it_started(monkeypatch):
    result, start, stop, follow = _up(monkeypatch, ["rdb1", "fxpositions1"], already={"rdb1"})
    assert result.exit_code == 0, result.output
    assert start.args[1] == "rdb1 fxpositions1"
    assert follow["procnames"] == ["rdb1", "fxpositions1"], "follows everything it starts"
    assert stop.args[1] == "fxpositions1", "rdb1 was already running, so it is left up"


def test_up_stops_everything_it_was_asked_for_when_it_cannot_tell_what_ran(monkeypatch):
    result, _, stop, _ = _up(monkeypatch, ["rdb1", "fxpositions1"], already=UqsError("no stack"))
    assert result.exit_code == 0, result.output
    assert stop.args[1] == "rdb1 fxpositions1"


def test_up_leaves_a_fleet_that_was_already_running_alone(monkeypatch):
    result, _, stop, _ = _up(monkeypatch, ["rdb1"], already={"rdb1"})
    assert result.exit_code == 0, result.output
    assert stop.calls == []


def test_up_all_follows_the_startwithall_processes(monkeypatch):
    rows = [
        {"procname": "rdb1", "startwithall": True},
        {"procname": "tap1", "startwithall": False},
        {"procname": "fxfeed1", "startwithall": True},
    ]
    result, start, stop, follow = _up(monkeypatch, [], already=set(), rows=rows)
    assert result.exit_code == 0, result.output
    assert start.args[1] == "all"
    assert follow["procnames"] == ["rdb1", "fxfeed1"]
    assert stop.args[1] == "rdb1 fxfeed1", (
        "never a bare `stop all`: that stops what it did not start"
    )


def test_a_failed_start_still_stops_what_it_started_and_keeps_its_exit_code(monkeypatch):
    """_run_streaming always exits the command, so `up` must not start through
    it - the first version did, and never streamed or stopped anything."""
    start = _patch(monkeypatch, runtime, "start", result=Completed(returncode=3))
    stop = _patch(monkeypatch, runtime, "stop", result=Completed())
    monkeypatch.setattr(stack_logs, "resolve_procnames", lambda paths, names: names.split())
    monkeypatch.setattr(lifecycle, "_running", lambda port: set())
    monkeypatch.setattr(
        log_follow, "follow_during", lambda paths, procnames, start_fn, min_level=None: start_fn()
    )
    result = runner.invoke(cli.app, ["start", "rdb1", "-f", "--stop-on-exit"])
    assert start.calls, "it started"
    assert result.exit_code == 3, "the start's own failure is what the command reports"
    assert stop.args[1] == "rdb1"


def test_up_passes_the_level_filter_to_the_stream(monkeypatch):
    result, _, _, follow = _up(monkeypatch, ["rdb1", "--level", "WARNING"], already=set())
    assert result.exit_code == 0, result.output
    assert follow["min_level"] == "WARNING"


def test_restart_follow_stop_on_exit_stops_every_process_it_restarted(monkeypatch):
    """`restart -f --stop-on-exit` stops what it restarted (#3345 CLIB3-1): a
    process that was up before a restart is one the restart launched, so it is
    not "already running" the way it is for a start."""
    result, restart, stop, follow = _up(
        monkeypatch,
        ["rdb1", "fxpositions1"],
        already={"rdb1"},
        command=("restart", "-f", "--stop-on-exit"),
    )
    assert result.exit_code == 0, result.output
    assert restart.args[1] == "rdb1 fxpositions1"
    assert follow["procnames"] == ["rdb1", "fxpositions1"]
    assert stop.args[1] == "rdb1 fxpositions1"


@pytest.mark.parametrize(
    ("command", "left"),
    [(("start", "-f"), "fxpositions1"), (("restart", "--follow"), "rdb1 fxpositions1")],
)
def test_ctrl_c_on_follow_ends_the_stream_and_leaves_the_processes_running(
    monkeypatch, command, left
):
    """#1854: --follow's Ctrl-C means what it means on `logs --follow`; stopping is
    --stop-on-exit, asked for by name."""
    result, _, stop, follow = _up(
        monkeypatch, ["rdb1", "fxpositions1"], already={"rdb1"}, command=command
    )
    assert result.exit_code == 0, result.output
    assert follow["procnames"] == ["rdb1", "fxpositions1"]
    assert stop.calls == []
    assert f"left running: {left} -" in result.output


def test_follow_left_running_names_the_stop_for_its_base_port(monkeypatch):
    """#3345 ERRMSG3-1: `uqs stop X` stops the default base port's X."""
    result, _, _, _ = _up(
        monkeypatch, ["rdb1", "--base-port", "16000"], already=set(), command=("start", "-f")
    )
    assert result.exit_code == 0, result.output
    assert "left running: rdb1 - `uqs stop rdb1 --base-port 16000` stops them" in result.output


@pytest.mark.parametrize(
    ("args", "refusal"),
    [
        (["start", "--level", "ERROR"], "--level needs --follow"),
        (["restart", "--level", "ERROR"], "--level needs --follow"),
        (["start", "-f", "--dry-run"], "--dry-run does not apply with --follow"),
        (
            ["start", "--stop-on-exit"],
            "--stop-on-exit needs --follow: it stops what the stream started",
        ),
    ],
)
def test_a_follow_only_option_without_follow_is_refused(monkeypatch, args, refusal):
    said = _refusals(monkeypatch, lifecycle)
    rec = _patch(monkeypatch, runtime, args[0], result=Completed())
    assert runner.invoke(cli.app, args).exit_code == 1
    assert said == [refusal]
    assert rec.calls == []


def _command(*path: str) -> Any:
    """The registered command at `path`, off the Typer object."""
    command: Any = typer.main.get_command(cli.app)
    for name in path:
        command = command.commands[name]
    return command


def _options(path: str) -> set[str]:
    return {p.name for p in _command(path).params}


def test_start_and_restart_take_one_option_set_and_stop_its_selection():
    """#1734: `restart` lacked `--profile` and the budget check `start` had."""
    assert _options("start") == _options("restart")
    selection = {"procs", "port", "profile"}
    assert selection <= _options("stop") and selection <= _options("start")
    assert _options("stop") - selection == {"kill", "dry_run", "as_json"}


def test_restart_with_a_profile_hands_torq_its_set(monkeypatch):
    rec = _patch(monkeypatch, runtime, "restart", result=Completed())
    monkeypatch.setattr(
        lifecycle.start_policy, "resolve_profiles", lambda *a, **kw: (("rdb1", "stp1"), "fx")
    )
    assert runner.invoke(cli.app, ["restart", "--profile", "fx"]).exit_code == 0
    assert rec.args[1] == "rdb1 stp1"
    assert rec.kwargs["selected"] == ["rdb1", "stp1"]


@pytest.mark.parametrize("verb", ["start", "restart"])
def test_trace_reaches_the_launch_and_is_off_by_default(monkeypatch, verb):
    """#2675: `--trace` is handed to runtime, which puts `-extras -trace` on
    torq.sh's command line; without it nothing extra is asked for."""
    rec = _patch(monkeypatch, runtime, verb, result=Completed())
    monkeypatch.setattr(lifecycle, "_running", lambda port: set())
    monkeypatch.setattr(stack_logs, "resolve_procnames", lambda paths, names: names.split())
    assert runner.invoke(cli.app, [verb, "rdb1", "--trace"]).exit_code == 0
    assert rec.kwargs["trace"] is True
    assert runner.invoke(cli.app, [verb, "rdb1"]).exit_code == 0
    assert rec.kwargs["trace"] is False


def test_trace_does_not_need_follow_but_follow_carries_it(monkeypatch):
    result, start, _, _ = _up(monkeypatch, ["rdb1", "--trace"], already=set(),
                              command=("start", "-f"))  # fmt: skip
    assert result.exit_code == 0, result.output
    assert start.kwargs["trace"] is True


def test_dry_run_with_trace_composes_its_lines_with_it(monkeypatch):
    rec = _patch(monkeypatch, runtime, "print_procs", result=Completed(stdout="line\n"))
    assert runner.invoke(cli.app, ["start", "rdb1", "--dry-run", "--trace"]).exit_code == 0
    assert rec.kwargs["trace"] is True


@pytest.mark.parametrize("follow", [[], ["-f"]])
def test_start_trace_names_what_was_already_running_and_how_to_trace_it(monkeypatch, follow):
    """torq.sh skips a process that is up, so --trace never reaches it: the
    start names those and the two ways to switch tracing on in them."""
    result, start, _, _ = _up(monkeypatch, ["rdb1", "fxfeed1", "--trace"], already={"fxfeed1"},
                              command=("start", *follow))  # fmt: skip
    assert result.exit_code == 0, result.output
    out = " ".join(result.output.split())
    assert "already running, so --trace did not reach: fxfeed1." in out
    assert "`uqs restart fxfeed1 --trace`" in out
    assert '`uqs query fxfeed1 ".qetl.log.trace 1b"`' in out


def test_restart_trace_and_a_start_without_trace_say_nothing_about_it(monkeypatch):
    """restart restarts every process it names, so none is skipped; a start
    with no --trace has nothing to report."""
    result, _, _, _ = _up(monkeypatch, ["fxfeed1", "--trace"], already={"fxfeed1"},
                          command=("restart",))  # fmt: skip
    assert "did not reach" not in result.output
    result, _, _, _ = _up(monkeypatch, ["fxfeed1"], already={"fxfeed1"}, command=("start",))
    assert "did not reach" not in result.output


def _start_json(monkeypatch, argv, already=frozenset(), failed=(), command="start"):
    """`uqs start --json` (#2687) with the stack faked: `already` is what `status`
    reports up, `failed` what the grace check finds. Returns the result, the
    parsed document and the launch recorder."""
    import subprocess

    from uqs.stack import start_check

    done = subprocess.CompletedProcess([command], 0, "torq says hi\n", "")
    rec = _patch(monkeypatch, runtime, command, result=done)
    monkeypatch.setattr(lifecycle, "_running", lambda port: set(already))
    monkeypatch.setattr(stack_logs, "resolve_procnames", lambda paths, names: names.split())
    monkeypatch.setattr(start_check, "snapshot", lambda paths, port: {})
    monkeypatch.setattr(start_check, "confirm", lambda *a, **kw: list(failed))
    result = runner.invoke(cli.app, [command, *argv, "--json"])
    return result, json.loads(result.stdout), rec


def test_start_json_lists_what_it_started_and_what_was_already_running(monkeypatch):
    result, doc, rec = _start_json(monkeypatch, ["rdb1", "fxfeed1"], already={"fxfeed1"})
    assert result.exit_code == 0, result.output
    assert doc["started"] == ["rdb1"] and doc["already_running"] == ["fxfeed1"]
    assert doc["untraced"] == [] and doc["ok"] is True and doc["dry_run"] is False
    assert doc["output"] == ["torq says hi"], "torq.sh's output is in the document, not on stdout"
    assert rec.kwargs["capture"] is True and rec.kwargs["trace"] is False


def test_start_json_with_trace_names_what_trace_did_not_reach(monkeypatch):
    result, doc, rec = _start_json(monkeypatch, ["rdb1", "fxfeed1", "--trace"], already={"fxfeed1"})
    assert result.exit_code == 0, result.output
    assert doc["untraced"] == ["fxfeed1"] and rec.kwargs["trace"] is True
    assert "did not reach" not in result.stdout.split("{", 1)[0], "stdout is the document alone"


def test_restart_json_restarts_everything_it_names(monkeypatch):
    result, doc, _ = _start_json(monkeypatch, ["rdb1", "fxfeed1"], already={"fxfeed1"},
                                 command="restart")  # fmt: skip
    assert result.exit_code == 0, result.output
    assert doc["started"] == ["rdb1", "fxfeed1"] and doc["already_running"] == []


def test_start_json_carries_the_warnings_a_start_prints(monkeypatch):
    monkeypatch.setattr(
        start_warnings,
        "unfed_inputs",
        lambda procs, port, profile=None: shared.console.print("warning x"),
    )
    result, doc, _ = _start_json(monkeypatch, ["rdb1"])
    assert result.exit_code == 0, result.output
    assert doc["warnings"] == ["warning x"]


def test_start_json_reports_a_process_that_did_not_come_up(monkeypatch):
    from uqs.stack.start_check import Failure

    failed = [Failure("rdb1", "it exited", None)]
    result, doc, _ = _start_json(monkeypatch, ["rdb1"], failed=failed)
    assert result.exit_code == shared.EXIT_REFUSED, result.output
    assert doc["ok"] is False and "rdb1: it exited" in doc["error"]


@pytest.mark.parametrize("verb", ["start", "restart"])
def test_start_json_is_refused_with_follow(monkeypatch, verb):
    said = _refusals(monkeypatch, lifecycle)
    rec = _patch(monkeypatch, runtime, verb, result=Completed())
    assert runner.invoke(cli.app, [verb, "rdb1", "-f", "--json"]).exit_code == 1
    assert said == ["--follow does not apply with --json: use --json alone"]
    assert rec.calls == []


def test_start_dry_run_json_lists_the_start_lines(monkeypatch):
    from uqs.stack import start_lines

    seen: dict[str, Any] = {}

    def plan(paths, procs, base_port=None, selected=None, extras=()):
        seen.update(procs=procs, extras=extras)
        return [start_lines.StartLine("rdb1", "q torq.q -procname rdb1 -trace ", "rdb1.txt")]

    monkeypatch.setattr(start_lines, "plan", plan)
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "rdb1", "--dry-run", "--trace", "--json"])
    assert result.exit_code == 0, result.output
    doc = json.loads(result.stdout)
    assert doc["dry_run"] is True and doc["would_stop"] == []
    assert doc["start_lines"] == [
        {"process": "rdb1", "line": "q torq.q -procname rdb1 -trace ", "log": "rdb1.txt"}
    ]
    assert seen == {"procs": "rdb1", "extras": start_extras.TRACE_EXTRAS}
    assert rec.calls == [], "a dry run starts nothing"


def test_stop_with_a_profile_stops_its_set_whatever_its_budget(monkeypatch):
    """A set too big to start must still be stoppable: stop resolves the
    profile without the budget check `start` refuses on."""
    rec = _patch(monkeypatch, runtime, "stop", result=Completed())
    monkeypatch.setattr(
        lifecycle.start_policy, "profile_members", lambda *a, **kw: (("rdb1", "stp1"), "fx")
    )
    assert runner.invoke(cli.app, ["stop", "--profile", "fx"]).exit_code == 0
    assert rec.args[1] == "rdb1 stp1"


@pytest.mark.parametrize("command", ["start", "stop", "restart"])
def test_a_lifecycle_command_passes_the_process_names_through(monkeypatch, command):
    rec = _patch(monkeypatch, runtime, command, result=Completed())
    runner.invoke(cli.app, [command, "rdb1 hdb1"])
    assert rec.args[1] == "rdb1 hdb1"


@pytest.mark.parametrize("command", ["start", "stop", "restart", "start --dry-run"])
def test_the_port_option_reaches_core(monkeypatch, command):
    """A dropped --port silently drives the DEFAULT stack.

    That is the worst shape of wiring bug available here: every command
    succeeds, against the wrong fleet.
    """
    fn = "print_procs" if command == "start --dry-run" else command
    rec = _patch(monkeypatch, runtime, fn, result=Completed())
    runner.invoke(cli.app, [*command.split(), "--base-port", "7000"])
    assert rec.kwargs["base_port"] == 7000


@pytest.mark.parametrize("command", ["start", "stop", "restart", "start --dry-run"])
def test_a_failing_subprocess_exit_code_survives(monkeypatch, command):
    """The property CI depends on. A non-zero torq.sh must not become a
    zero `uqs`."""
    fn = "print_procs" if command == "start --dry-run" else command
    _patch(monkeypatch, runtime, fn, result=Completed(returncode=3))
    result = runner.invoke(cli.app, command.split())
    assert result.exit_code == 3


@pytest.mark.parametrize("command", ["start", "stop", "restart", "start --dry-run"])
def test_a_refusal_exits_one_rather_than_raising(monkeypatch, command):
    fn = "print_procs" if command == "start --dry-run" else command
    _patch(monkeypatch, runtime, fn, raises=UqsError("no such process"))
    result = runner.invoke(cli.app, command.split())
    assert result.exit_code == 1
    assert not isinstance(result.exception, UqsError), "the error is handled, not raised"


# ---------------------------------------------------------------- summary


@pytest.fixture(autouse=True)
def _no_stream_health(monkeypatch):
    """summary's Batches column reads stream_health files from the status
    directory; no test here has one unless it says so (_summary_ok's health)."""
    monkeypatch.setattr(stream_health, "read", lambda paths: {})


def _summary_ok(monkeypatch, *, rows=None, returncode=0, health=None):
    _patch(monkeypatch, runtime, "summary", result=Completed(returncode=returncode, stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    _patch(monkeypatch, listing, "heartbeat_states", result={})
    # The Responds probe opens a real socket to every up row's port.
    _patch(monkeypatch, probe, "probe_all", result={})
    if health:
        _patch(monkeypatch, stream_health, "read", result=health)
    rows = rows if rows is not None else []
    _patch(monkeypatch, listing, "summary_rows", result=rows)


def test_summary_renders_and_propagates_the_exit_code(monkeypatch):
    _summary_ok(monkeypatch, returncode=2)
    result = runner.invoke(cli.app, ["status"])
    assert result.exit_code == 2


def test_summary_survives_a_port_map_it_cannot_build(monkeypatch):
    """Documented behaviour: a summary that still prints beats one that dies
    because the port map failed - the reported ports are unaffected."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", raises=UqsError("no process.csv"))
    _patch(monkeypatch, listing, "heartbeat_states", result={})
    rec = _patch(monkeypatch, listing, "summary_rows", result=[])
    result = runner.invoke(cli.app, ["status"])
    assert result.exit_code == 0
    assert rec.args[1] == {}, "an unbuildable port map becomes empty, not fatal"


def test_summary_distinguishes_unreachable_monitoring_from_a_healthy_fleet(monkeypatch):
    """`None` heartbeats means monitor1 could not be reached - a gap in
    MONITORING, not a verdict on the fleet. The distinction is the whole
    point of the message, so it is pinned."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    _patch(monkeypatch, listing, "heartbeat_states", raises=UqsError("monitor1 down"))
    rec = _patch(monkeypatch, listing, "summary_rows", result=[])
    result = runner.invoke(cli.app, ["status"])
    assert rec.args[2] is None, "unreachable monitoring is None, not an empty dict"
    assert "could not be reached" in result.stdout


def _heartbeat_fails(monkeypatch, why: str | None) -> None:
    """heartbeat_states returning None and saying why, as the real one does."""

    def states(paths, base_port=None, timeout=0, failure=None):
        if failure is not None and why:
            failure.append(why)

    monkeypatch.setattr(listing, "heartbeat_states", states)


def test_an_unreachable_but_running_monitor_is_not_called_stopped(monkeypatch):
    """The message used to assert "monitor1 is not running", which is one
    cause and not the common one. A monitor at its connection cap is running
    perfectly and still collecting heartbeats - it just has no slot left to
    answer on. Telling the reader to restart it sends them to fix a process
    with nothing wrong with it."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    _heartbeat_fails(monkeypatch, "reset")
    _patch(monkeypatch, listing, "summary_rows", result=[_row(Process="monitor1", Status="up")])
    result = runner.invoke(cli.app, ["status"])
    assert "connection cap" in result.stdout
    assert "is not running" not in result.stdout
    assert "uqs start monitor1" not in result.stdout, "it is already running"


@pytest.mark.parametrize(
    ("why", "said"),
    [
        ("timeout", "did not answer within the --timeout budget"),
        ("access", "refused the status login"),
    ],
)
def test_a_monitor_that_did_not_reset_is_not_blamed_on_the_connection_cap(monkeypatch, why, said):
    """Y03: a monitor that is busy or still loading holds no handle at any cap."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    _heartbeat_fails(monkeypatch, why)
    _patch(monkeypatch, listing, "summary_rows", result=[_row(Process="monitor1", Status="up")])
    flat = " ".join(runner.invoke(cli.app, ["status"]).stdout.split())
    assert said in flat
    # the licence's cap, not the interpreter line's "no connection cap" under PeachQ
    assert "licence connection cap" not in flat
    assert "reset the connection" not in flat


def test_a_monitor_this_runtime_does_not_start_is_not_called_dead(monkeypatch):
    """Y01: torq and PeachQ ship monitor1 startwithall=0; it did not die or get stopped."""
    from uqs.cli.summary import summary_notes

    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    _heartbeat_fails(monkeypatch, None)
    monkeypatch.setattr(summary_notes, "monitor_started", lambda paths: False)
    _patch(monkeypatch, listing, "summary_rows", result=[_row(Process="monitor1", Status="down")])
    flat = " ".join(runner.invoke(cli.app, ["status"]).stdout.split())
    assert "not started on this runtime (startwithall=0)" in flat
    assert "died or was stopped" not in flat and "uqs start monitor1" not in flat


def test_a_genuinely_stopped_monitor_still_says_to_start_it(monkeypatch):
    """The other half: when monitor1 really is down, the advice that was
    always given is the right advice, and must not be lost to the new one."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    _patch(monkeypatch, listing, "heartbeat_states", result=None)
    _patch(monkeypatch, listing, "summary_rows", result=[_row(Process="monitor1", Status="down")])
    result = runner.invoke(cli.app, ["status"])
    # Rich hard-wraps the panel text, so a phrase can straddle a newline.
    flat = " ".join(result.stdout.split())
    assert "is not running" in flat
    assert "uqs start monitor1" in flat


# ------------------------------------------------- the graph columns


def test_summary_shows_the_graph_by_default(monkeypatch):
    """These were opt-in first, because the full set does not fit an
    eighty-column terminal. That was the wrong trade: a column nobody knows
    about answers nothing, and a reader on a narrow terminal can say
    `--columns status` while one who never learns they exist cannot."""
    monkeypatch.setenv("COLUMNS", "220")
    _summary_ok(monkeypatch, rows=[_row()])
    result = runner.invoke(cli.app, ["status"])
    flat = " ".join(result.stdout.split())
    for column in SUMMARY_GRAPH_COLUMNS:
        assert column in flat


def test_a_job_dropping_batches_is_failing_though_up_and_heartbeat_ok(monkeypatch):
    """The transport traps a throwing batch handler, so Status and Heartbeat
    both look healthy; Batches and the note under the table say otherwise
    (#832)."""
    monkeypatch.setenv("COLUMNS", "220")
    record = {
        "job": "cross",
        "process": "cross1",
        "pid": 42,
        "failing": True,
        "failed": 7,
        "last_error": "stale shape",
        "last_failure_at": "2026.10.08D10:00:00",
    }
    _summary_ok(monkeypatch, rows=[_row(Process="cross1")], health={"cross1": record})
    result = runner.invoke(cli.app, ["status"])
    flat = " ".join(result.stdout.split())
    assert "failing (7)" in flat
    assert "1 streaming job(s) failed a batch since their last beat" in flat
    assert (
        "cross (cross1), last at 2026.10.08D10:00:00: stale shape - "
        "`uqs job gaps cross` shows the span it dropped" in flat
    )


def test_a_process_that_does_not_answer_is_shown_and_named(monkeypatch):
    """Up by PID but silent when asked - the case Status cannot show."""
    monkeypatch.setenv("COLUMNS", "220")
    _summary_ok(monkeypatch, rows=[_row(), _row(Process="hdb1", Port="6053")])
    _patch(
        monkeypatch,
        probe,
        "probe_all",
        result={"rdb1": probe.ProbeResult("ok", 4.0), "hdb1": probe.ProbeResult("timeout")},
    )
    result = runner.invoke(cli.app, ["status", "--columns", "status"])
    assert result.exit_code == 0, result.output
    assert "Responds" in result.output
    assert "4ms" in result.output
    assert "did not answer within 0.5s" in result.output and "hdb1" in result.output


def test_probe_timeout_zero_skips_the_probe(monkeypatch):
    _summary_ok(monkeypatch, rows=[_row()])
    rec = _patch(monkeypatch, probe, "probe_all", result={})
    result = runner.invoke(cli.app, ["status", "--columns", "status", "--probe-timeout", "0"])
    assert result.exit_code == 0, result.output
    assert rec.calls == []


def test_status_json_asks_every_column_whatever_columns_names(monkeypatch):
    """#3345 CLIB3-2: `--json --columns Process,Status` skipped the probe and
    reported `silent: []`, an all-clear for a process never asked."""
    _summary_ok(monkeypatch, rows=[_row()])
    _patch(monkeypatch, probe, "probe_all", result={"rdb1": probe.ProbeResult("timeout")})
    result = runner.invoke(cli.app, ["status", "--json", "--columns", "Process,Status"])
    doc = json.loads(result.stdout)
    assert doc["silent"] == ["rdb1"]
    assert {"responds", "batches", "depends_on", "inputs", "outputs"} <= set(doc["processes"][0])


def test_status_export_writes_only_the_columns_shown(monkeypatch, tmp_path):
    """#3345 CLIB3-2: --export said "the columns the table shows" and wrote every one."""
    monkeypatch.setenv("COLUMNS", "220")
    _summary_ok(monkeypatch, rows=[_row()])
    out = tmp_path / "s.csv"
    result = runner.invoke(cli.app, ["status", "--columns", "Process,Status", "--export", str(out)])
    assert result.exit_code == 0, result.output
    assert out.read_text().splitlines()[0] == "Process,Status"


def test_columns_status_gives_back_the_narrow_table(monkeypatch):
    """The escape hatch for an 80-column terminal, and the reason showing the
    graph by default is safe."""
    narrow = [*SUMMARY_COLUMNS, "Responds", "Batches"]
    assert summary_columns.resolve_columns("status") == narrow
    assert summary_columns.resolve_columns("STATUS") == narrow


def test_columns_all_adds_the_graph(monkeypatch):
    # Nine columns do not fit the 80-column default the runner reports, and
    # Rich elides the headers rather than the data - so the width is set here
    # to assert on the columns rather than on Rich's truncation of them.
    monkeypatch.setenv("COLUMNS", "220")
    _summary_ok(monkeypatch, rows=[_row()])
    result = runner.invoke(cli.app, ["status", "--columns", "all"])
    flat = " ".join(result.stdout.split())
    for column in SUMMARY_GRAPH_COLUMNS:
        assert column in flat


def test_columns_are_matched_case_insensitively_and_kept_in_order(monkeypatch):
    """The names have a space and a capital in them ("Depends on"), so an
    exact-match-only option would be unusable from a shell."""
    assert summary_columns.resolve_columns("outputs,process") == ["Outputs", "Process"]
    assert summary_columns.resolve_columns("PROCESS") == ["Process"]


def test_a_repeated_column_is_not_rendered_twice(monkeypatch):
    assert summary_columns.resolve_columns("Process,process,Process") == ["Process"]


def test_an_unknown_column_is_refused_with_the_available_ones(monkeypatch, log_text):
    """A typo in a column name must not silently render a narrower table -
    the reader would conclude the data is missing, not the column name wrong."""
    _summary_ok(monkeypatch, rows=[_row()])
    result = runner.invoke(cli.app, ["status", "--columns", "Process,Bogus"])
    assert result.exit_code == 2  # a command line wrong as given, as --sort is (V6)
    said = log_text()
    assert "Bogus" in said, said
    for available in summary_columns.SUMMARY_PRESETS["all"]:
        assert available in said, f"{available} not offered: {said}"


def test_a_graph_cell_breaks_between_entries_not_inside_a_name(monkeypatch):
    """Rich would wrap these itself, on whitespace and at whatever width is
    left over - which splits `fx_limit_breach` across two lines. A reader
    scans these cells by counting entries, so the break belongs at the
    commas."""
    cell = summary_graph.graph_cell(["a_table", "b_table", "c_table"])
    lines = cell.split("\n")
    assert lines == ["a_table, b_table,", "c_table"]
    assert all("_" not in line[-1:] for line in lines), "no name split mid-word"


def test_a_short_graph_cell_does_not_wrap(monkeypatch):
    assert "\n" not in summary_graph.graph_cell(["one", "two"])


def test_an_empty_graph_cell_is_a_dash_not_a_blank(monkeypatch):
    """ "declares no inputs" and "this column has nothing to say" look
    identical as a blank, and the first is a real fact about a feed."""
    assert "-" in summary_graph.graph_cell([])


def test_the_graph_columns_come_from_the_declared_pipelines(monkeypatch):
    """Derived from the same Pipeline declarations verify_pipeline_edges
    checks, so a row here cannot claim an edge the build would reject."""
    rows = [_row(Process="posbook1"), _row(Process="executions1")]
    summary_graph.attach_graph_columns(rows)
    assert "executions" in rows[0]["Inputs"]
    assert "position" in rows[0]["Outputs"]
    assert "executions1" in rows[0]["Depends on"]


def test_the_graph_columns_name_no_producer_the_runtime_does_not_run():
    """Under crypto fxfeed1 is no process; status must not list it among what
    marketdata1 depends on (#3519). The rows are the runtime's whole fleet."""
    rows = [_row(Process="marketdata1"), _row(Process="cryptomock1")]
    summary_graph.attach_graph_columns(rows)
    assert "cryptomock1" in rows[0]["Depends on"]
    assert "fxfeed1" not in rows[0]["Depends on"]


def test_a_backfill_row_shows_its_workers_source_and_dataset(monkeypatch):
    """A backfill has no tickerplant edge, so its row used to be all dashes."""
    rows = [_row(Process="upstream_backfill1")]
    summary_graph.attach_graph_columns(rows)
    assert rows[0]["Inputs"] == "upstream_trades (source)"
    assert rows[0]["Outputs"] == "imported_trades"
    assert rows[0]["Depends on"] == "(upstream_trades: external)"


def test_a_process_with_no_declared_edges_gets_dashes(monkeypatch):
    """A vendored TorQ process has no Pipeline entry and so no declared
    edges. It must render, not raise."""
    rows = [_row(Process="hdb1")]
    summary_graph.attach_graph_columns(rows)
    assert all(rows[0][c] == "[dim]-[/]" for c in SUMMARY_GRAPH_COLUMNS)


# -------------------------------------------------------- the timeout


def test_summary_passes_a_default_timeout_to_both_blocking_calls(monkeypatch):
    """`summary` is the command you run when something is already wrong, which
    makes it the worst thing to hang. Both of its blocking steps could: the
    torq.sh subprocess had no timeout at all, and the heartbeat query talks to
    a process that at its connection cap accepts and then goes quiet."""
    rec_summary = _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    rec_hb = _patch(monkeypatch, listing, "heartbeat_states", result={})
    _patch(monkeypatch, listing, "summary_rows", result=[])
    assert runner.invoke(cli.app, ["status"]).exit_code == 0
    assert rec_summary.kwargs["timeout"] is not None
    assert rec_summary.kwargs["timeout"] <= summary.SUMMARY_TIMEOUT_SECONDS
    assert 0 < rec_hb.kwargs["timeout"] <= summary.SUMMARY_TIMEOUT_SECONDS


def test_the_timeout_is_one_budget_not_one_per_call(monkeypatch):
    """Two calls given ten seconds each is a twenty-second hang, which is not
    what anyone means by a ten-second timeout. The second call gets what the
    first left behind."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    rec_hb = _patch(monkeypatch, listing, "heartbeat_states", result={})
    _patch(monkeypatch, listing, "summary_rows", result=[])
    # A monotonic clock that jumps 4s per reading, so the budget visibly
    # drains between the two calls without the test sleeping.
    ticks = iter([0.0, 4.0, 8.0, 12.0, 16.0, 20.0])
    monkeypatch.setattr(summary_table.time, "monotonic", lambda: next(ticks))
    runner.invoke(cli.app, ["status", "--timeout", "10"])
    assert rec_hb.kwargs["timeout"] < 10, "the heartbeat query gets the remainder"


def test_a_zero_timeout_waits_forever(monkeypatch):
    """The documented escape hatch, and it has to reach BOTH calls as their
    own 'no limit' spelling - None for subprocess, 0 for kola."""
    rec_summary = _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    rec_hb = _patch(monkeypatch, listing, "heartbeat_states", result={})
    _patch(monkeypatch, listing, "summary_rows", result=[])
    runner.invoke(cli.app, ["status", "--timeout", "0"])
    assert rec_summary.kwargs["timeout"] is None
    assert rec_hb.kwargs["timeout"] == 0


def test_an_exhausted_budget_never_hands_out_zero(monkeypatch):
    """kola refuses a zero duration outright and subprocess reads <=0 as
    already-expired, so a spent budget would raise something less legible
    than the timeout it actually is."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    rec_hb = _patch(monkeypatch, listing, "heartbeat_states", result={})
    _patch(monkeypatch, listing, "summary_rows", result=[])
    ticks = iter([0.0, 99.0, 99.0, 99.0, 99.0, 99.0])
    monkeypatch.setattr(summary_table.time, "monotonic", lambda: next(ticks))
    runner.invoke(cli.app, ["status", "--timeout", "10"])
    assert rec_hb.kwargs["timeout"] >= 1


def test_a_timed_out_summary_exits_one_rather_than_hanging(monkeypatch):
    _patch(monkeypatch, runtime, "summary", raises=UqsError("did not finish within 10s"))
    assert runner.invoke(cli.app, ["status"]).exit_code == 1


# --------------------------------------------------- the connection cap


def test_a_start_past_the_licence_cap_warns(monkeypatch):
    """Past the cap the licence, not the configuration, decides what runs -
    and it does so silently: the extra handle is reset, the process wedges in
    its retry loop, and `summary` still reports it `up` because that is a PID
    check."""
    monkeypatch.setattr("uqs.model.profiles.q_impl", lambda env=None: "kdbx")
    over = {f"p{i}" for i in range(LICENCE_CONNECTION_LIMIT + 1)}
    _patch(monkeypatch, alive, "running", result=over)
    _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "rdb1"])
    assert result.exit_code == 0
    assert "past the" in result.stdout
    assert str(LICENCE_CONNECTION_LIMIT) in result.stdout


def test_a_start_inside_the_cap_is_silent(monkeypatch):
    """A warning on every start would be noise, and noise is how a real one
    gets missed."""
    _patch(monkeypatch, alive, "running", result={"rdb1"})
    _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "rdb1"])
    assert "concurrent connections" not in result.stdout


def test_start_names_what_monitor1_cannot_watch(monkeypatch):
    """#620: a dropped proctype's processes get no heartbeat subscription, and
    heartbeat.q cannot report what it never subscribed to - so the start says."""
    _patch(monkeypatch, alive, "running", result={"rdb1"})
    _patch(monkeypatch, runtime, "start", result=Completed())
    _patch(monkeypatch, stack_procs, "monitor_dropped_proctypes", result=["sortworker", "feed"])
    result = runner.invoke(cli.app, ["start", "rdb1"])
    assert result.exit_code == 0
    assert "monitor1 cannot watch sortworker, feed" in result.stdout


def test_start_says_nothing_when_monitor1_watches_everything(monkeypatch):
    _patch(monkeypatch, alive, "running", result={"rdb1"})
    _patch(monkeypatch, runtime, "start", result=Completed())
    _patch(monkeypatch, stack_procs, "monitor_dropped_proctypes", result=[])
    assert "monitor1 cannot watch" not in runner.invoke(cli.app, ["start", "rdb1"]).stdout


def test_the_monitor_note_never_blocks_a_start(monkeypatch):
    _patch(monkeypatch, alive, "running", result={"rdb1"})
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    _patch(monkeypatch, stack_procs, "monitor_dropped_proctypes", raises=UqsError("no settings"))
    assert runner.invoke(cli.app, ["start", "rdb1"]).exit_code == 0
    assert rec.calls, "started anyway"


def test_a_profile_start_plans_the_monitor_note_for_its_own_set(monkeypatch):
    """#1318: the note is about the fleet THIS start brings up, so a profile
    start hands its resolved set to the plan - not the startwithall=1 rows,
    whose gap it does not have."""
    _patch(monkeypatch, alive, "running", result=set())
    _patch(monkeypatch, runtime, "start", result=Completed())
    rec = _patch(monkeypatch, stack_procs, "monitor_dropped_proctypes", result=[])
    assert runner.invoke(cli.app, ["start", "--profile", "crypto"]).exit_code == 0
    assert set(rec.args[1]) == set(profiles.resolve(["crypto"]))


def test_a_positional_start_plans_the_monitor_note_without_a_set(monkeypatch):
    """No profile and nothing recorded: the startwithall=1 fleet, as before."""
    _patch(monkeypatch, alive, "running", result=set())
    _patch(monkeypatch, runtime, "start", result=Completed())
    rec = _patch(monkeypatch, stack_procs, "monitor_dropped_proctypes", result=[])
    assert runner.invoke(cli.app, ["start", "rdb1"]).exit_code == 0
    assert rec.args[1] is None


def test_summary_plans_the_monitor_note_for_the_recorded_deployment(monkeypatch):
    """The running monitor1 was planned for the set the last profile start
    recorded, so that is the fleet `summary` explains its `-` cells with."""
    _summary_ok(monkeypatch)
    _patch(monkeypatch, deployment, "members", result=("stp1", "monitor1", "cryptomock1"))
    rec = _patch(monkeypatch, stack_procs, "monitor_dropped_proctypes", result=[])
    assert runner.invoke(cli.app, ["status"]).exit_code == 0
    assert rec.args[1] == ("stp1", "monitor1", "cryptomock1")


def test_summary_names_what_monitor1_cannot_watch(monkeypatch):
    _summary_ok(monkeypatch)
    _patch(monkeypatch, stack_procs, "monitor_dropped_proctypes", result=["reporter"])
    result = runner.invoke(cli.app, ["status"])
    assert "monitor1 cannot watch reporter" in result.stdout


def test_the_cap_warning_never_blocks_a_start(monkeypatch):
    """Advisory only. A warning that cannot be produced - the fleet is
    unreachable, the registry cannot be read - must not stop a start."""
    _patch(monkeypatch, alive, "running", raises=RuntimeError("fleet unreachable"))
    _patch(monkeypatch, runtime, "start", result=Completed())
    assert runner.invoke(cli.app, ["start", "rdb1"]).exit_code == 0


def test_summary_refusal_exits_one(monkeypatch):
    _patch(monkeypatch, runtime, "summary", raises=UqsError("no stack"))
    assert runner.invoke(cli.app, ["status"]).exit_code == 1


def _row(**kw):
    base = {
        "Time": "10:00",
        "Process": "rdb1",
        "Status": "up",
        "PID": "42",
        "Port": "6052",
        "PortSource": "reported",
        "Heartbeat": "ok",
    }
    return {**base, **kw}


def test_a_configured_port_is_marked_as_a_different_claim(monkeypatch):
    """ "will listen here" is not "is listening here". The dim markup is the
    only thing carrying that distinction to the reader, and a table that
    printed both identically would be quietly misleading."""
    _summary_ok(monkeypatch, rows=[_row(Status="down", PID="-", PortSource="configured")])
    result = runner.invoke(cli.app, ["status"])
    assert "come from process.csv" in result.stdout


def test_a_running_process_with_no_heartbeat_is_explained_not_left_blank(monkeypatch):
    """A "-" on an `up` process is neither an all-clear nor a fault: on the
    community edition monitor1's connection count is licence-capped, so it
    simply never subscribed. Saying so beats a dash the reader has to guess
    at."""
    _summary_ok(monkeypatch, rows=[_row(Heartbeat="-"), _row(Process="hdb1", Heartbeat="ok")])
    result = runner.invoke(cli.app, ["status"])
    assert "No heartbeat collected for 1 running" in result.stdout
    assert "rdb1" in result.stdout


def test_a_down_process_with_no_heartbeat_is_not_reported_as_unheard(monkeypatch):
    """The message is about processes that ARE running and unheard. Counting
    a stopped one would send the reader looking for a monitoring fault that
    is really just a stopped process."""
    _summary_ok(monkeypatch, rows=[_row(Status="down", Heartbeat="-")])
    result = runner.invoke(cli.app, ["status"])
    assert "No heartbeat collected" not in result.stdout


@pytest.mark.parametrize("state", ["ok", "warning", "error", "not collected"])
def test_every_heartbeat_state_renders(monkeypatch, state):
    _summary_ok(monkeypatch, rows=[_row(Heartbeat=state)])
    result = runner.invoke(cli.app, ["status"])
    assert result.exit_code == 0, result.output
    rdb1 = [line for line in result.stdout.splitlines() if "rdb1" in line]
    assert rdb1 and state in rdb1[0], f"heartbeat {state!r} not shown: {result.stdout}"


# ----------------------------------------------------------------- export


def test_export_names_the_file_as_written_not_as_rich_markup(monkeypatch, tmp_path):
    _patch(monkeypatch, listing, "list_items", result=[{"procname": "rdb1"}])
    _patch(monkeypatch, table_export, "export_table")
    target = tmp_path / "procs[final].csv"
    result = runner.invoke(cli.app, ["process", "list", "--export", str(target)])
    assert result.exit_code == 0
    assert "procs[final].csv" in result.stdout.replace("\n", "")


def test_export_writes_when_a_path_is_given(monkeypatch, tmp_path):
    _patch(monkeypatch, listing, "list_items", result=[{"procname": "rdb1"}])
    rec = _patch(monkeypatch, table_export, "export_table")
    target = tmp_path / "out.csv"
    result = runner.invoke(cli.app, ["process", "list", "--export", str(target)])
    assert result.exit_code == 0
    assert rec.args[1] == target
    assert "exported to" in result.stdout


def test_nothing_is_exported_without_the_option(monkeypatch):
    _patch(monkeypatch, listing, "list_items", result=[{"procname": "rdb1"}])
    rec = _patch(monkeypatch, table_export, "export_table")
    runner.invoke(cli.app, ["process", "list"])
    assert rec.calls == []


def test_a_failed_export_reports_rather_than_losing_the_output(monkeypatch, tmp_path):
    """The rows were already printed by the time the export runs. An
    unwritable path must say so, not take the whole command down with a
    traceback."""
    _patch(monkeypatch, listing, "list_items", result=[{"procname": "rdb1"}])
    _patch(monkeypatch, table_export, "export_table", raises=UqsError("cannot write"))
    result = runner.invoke(cli.app, ["process", "list", "--export", str(tmp_path / "x.csv")])
    assert result.exit_code == 1


@pytest.mark.parametrize("name", ["x.docx", "missing/x.csv"])
def test_an_export_path_that_cannot_be_written_is_refused_before_any_output(
    monkeypatch, tmp_path, name
):
    """#2607, #2606: refused after the listing, it was a second --json
    document - or, for a missing directory, a polars traceback."""
    rec = _patch(monkeypatch, listing, "list_items", result=[{"procname": "rdb1"}])
    argv = ["process", "list", "--json", "--export", str(tmp_path / name)]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 2 and result.stdout == "", result.output
    assert rec.calls == []


def test_a_failed_export_is_the_only_json_document(monkeypatch, tmp_path):
    from uqs.cli.common import shared

    monkeypatch.setattr(shared, "json_requested", lambda: True)  # as main() configures it
    _patch(monkeypatch, listing, "list_items", result=[{"procname": "rdb1"}])
    _patch(monkeypatch, table_export, "export_table", raises=UqsError("cannot write"))
    result = runner.invoke(
        cli.app, ["process", "list", "--json", "--export", str(tmp_path / "x.csv")]
    )
    assert result.exit_code == 1
    assert json.loads(result.stdout)["ok"] is False


# ------------------------------------------------------------------ query


def test_query_passes_the_expression_and_connection_through(monkeypatch):
    rec = _patch(monkeypatch, runtime, "query", result="RESULT")
    monkeypatch.setenv("UQS_TEST_Q_PW", "p")
    result = runner.invoke(
        cli.app,
        ["query", "select from t", "--port", "6052", "--user", "u",
         "--password-env", "UQS_TEST_Q_PW"],
    )  # fmt: skip
    assert result.exit_code == 0
    assert rec.args[:2] == ("select from t", 6052)
    assert rec.kwargs["user"] == "u"
    assert rec.kwargs["passwd"] == "p"


def test_query_password_is_never_an_argument(monkeypatch):
    """#1853: --password-env names the variable; with none it is TorQ's demo
    password, and an unset variable is refused by name before anything connects."""
    rec = _patch(monkeypatch, runtime, "query", result="RESULT")
    assert runner.invoke(cli.app, ["query", "1", "--port", "6052"]).exit_code == 0
    assert (rec.kwargs["user"], rec.kwargs["passwd"]) == ("admin", "admin")
    monkeypatch.delenv("UQS_TEST_Q_PW", raising=False)
    errors = _error_log(monkeypatch)
    argv = ["query", "1", "--port", "6052", "--password-env", "UQS_TEST_Q_PW"]
    assert runner.invoke(cli.app, argv).exit_code == 1
    assert any("$UQS_TEST_Q_PW is not set" in m for m in errors.messages), errors.messages


def test_query_turns_a_driver_error_into_an_exit_code(monkeypatch):
    """kola raises its own exception types, which are NOT UqsError. The
    command catches Exception for that reason, and this pins it: a connect
    failure must be an exit code, not a traceback in the user's face."""
    _patch(monkeypatch, runtime, "query", raises=RuntimeError("connection refused"))
    result = runner.invoke(cli.app, ["query", "1+1", "--port", "6052"])
    assert result.exit_code == 1


# ----------------------------------------------------------------- schema


def test_schema_resolves_a_named_process_to_a_port(monkeypatch):
    resolve = _patch(monkeypatch, schema_view, "resolve_port", result=6052)
    overview = _patch(monkeypatch, schema_view, "overview", result=[])
    monkeypatch.setattr(shared, "_known_procs", lambda: {"rdb1", "hdb1"})
    runner.invoke(cli.app, ["schema", "hdb1"])
    assert resolve.args[1] == "hdb1"
    assert overview.args[0] == 6052, "the resolved port is what gets queried"


def test_an_explicit_port_skips_resolution_entirely(monkeypatch):
    """--port is documented as reading that port DIRECTLY instead of
    resolving PROC, so resolution must not happen at all."""
    resolve = _patch(monkeypatch, schema_view, "resolve_port", result=9999)
    overview = _patch(monkeypatch, schema_view, "overview", result=[])
    runner.invoke(cli.app, ["schema", "--port", "1234"])
    assert resolve.calls == []
    assert overview.args[0] == 1234


def test_schema_with_a_table_describes_its_columns(monkeypatch):
    _patch(monkeypatch, schema_view, "resolve_port", result=6052)
    _patch(monkeypatch, schema_view, "match_tables", result=["quotes"])
    cols = _patch(
        monkeypatch,
        schema_view,
        "columns",
        result=[{"column": "sym", "type": "symbol", "q": "s", "attribute": "grouped"}],
    )
    result = runner.invoke(cli.app, ["schema", "quotes"])
    assert result.exit_code == 0
    assert cols.args[0] == "quotes"
    assert "sym" in result.stdout


def test_a_pattern_matching_nothing_exits_one_and_names_what_exists(monkeypatch, log_text):
    _patch(monkeypatch, schema_view, "resolve_port", result=6052)
    _patch(monkeypatch, schema_view, "match_tables", result=[])
    _patch(monkeypatch, schema_view, "table_names", result=["quotes", "trades"])
    result = runner.invoke(cli.app, ["schema", "nope*"])
    assert result.exit_code == 1
    said = log_text()
    assert "'nope*'" in said and "it has: quotes, trades" in said, said


def test_an_unknown_process_exits_one(monkeypatch):
    _patch(monkeypatch, schema_view, "resolve_port", raises=UqsError("rbd1 is not declared"))
    assert runner.invoke(cli.app, ["schema", "rbd1", "trade"]).exit_code == 1


def _browsed(monkeypatch) -> list[dict]:
    """Stand in for the browser: record what each `show` was handed."""
    shown: list[dict] = []

    def show(table, interactive, console, actions, refresh, every):
        shown.append({"interactive": interactive, "refresh": refresh, "every": every})

    monkeypatch.setattr(table_browser, "show", show)
    return shown


def test_schema_interactive_re_reads_the_process_every_two_seconds(monkeypatch):
    """-i hands the browser a refresh that asks the process AGAIN - replaying
    the rows already read would make the timer show nothing changing."""
    _patch(monkeypatch, schema_view, "resolve_port", result=6052)
    overview = _patch(
        monkeypatch, schema_view, "overview", result=[{"table": "quotes", "rows": 0, "columns": 4}]
    )
    shown = _browsed(monkeypatch)
    assert runner.invoke(cli.app, ["schema", "-i"]).exit_code == 0
    (browsed,) = shown
    assert browsed["interactive"] and browsed["every"] == 2.0
    reads = len(overview.calls)
    browsed["refresh"]()
    assert len(overview.calls) == reads + 1


def test_schema_every_zero_turns_the_timer_off(monkeypatch):
    _patch(monkeypatch, schema_view, "resolve_port", result=6052)
    _patch(monkeypatch, schema_view, "match_tables", result=["quotes"])
    _patch(monkeypatch, schema_view, "columns", result=[])
    shown = _browsed(monkeypatch)
    assert runner.invoke(cli.app, ["schema", "quotes", "-i", "--every", "0"]).exit_code == 0
    assert [b["every"] for b in shown] == [None]


def test_schema_turns_a_driver_error_into_an_exit_code(monkeypatch):
    _patch(monkeypatch, schema_view, "resolve_port", result=6052)
    _patch(monkeypatch, schema_view, "overview", raises=RuntimeError("connection refused"))
    assert runner.invoke(cli.app, ["schema"]).exit_code == 1


# ---------------------------------------------------------------- config


def test_config_get_prints_one_field_when_asked(monkeypatch):
    _patch(
        monkeypatch, stack_procs, "get_process_config", result={"procname": "rdb1", "port": "6052"}
    )
    result = runner.invoke(cli.app, ["config", "show", "rdb1", "port"])
    assert result.exit_code == 0
    assert "6052" in result.stdout


def test_config_show_refuses_a_field_the_row_does_not_have(monkeypatch):
    """#2608: it printed "" and exited 0, which `$(uqs config show ...)` takes as a value."""
    row = {"procname": "rdb1", "port": "6052"}
    _patch(monkeypatch, stack_procs, "get_process_config", result=row)
    for argv in (["config", "show", "rdb1", "prot"], ["config", "show", "rdb1", "prot", "--json"]):
        result = runner.invoke(cli.app, argv)
        assert result.exit_code == 2 and result.stdout == "", result.output
    from mcp_support import call, refused

    assert "unknown process.csv field: 'prot'" in refused(
        call("uqs_config_show", proc="rdb1", field="prot")
    )


def test_config_get_resolves_placeholders_unless_raw_is_given(monkeypatch):
    """--raw is the difference between "will listen on 6052" and
    "{KDBBASEPORT}+2". Wiring it backwards would show the wrong one with no
    other symptom."""
    rec = _patch(monkeypatch, stack_procs, "get_process_config", result={})
    runner.invoke(cli.app, ["config", "show", "rdb1"])
    assert rec.kwargs["resolve"] is True
    runner.invoke(cli.app, ["config", "show", "rdb1", "--unresolved"])
    assert rec.kwargs["resolve"] is False


def test_config_set_reports_what_it_wrote(monkeypatch):
    rec = _patch(monkeypatch, stack_procs, "set_process_configs")
    result = runner.invoke(cli.app, ["config", "set", "rdb1", "startwithall=1"])
    assert result.exit_code == 0
    assert rec.args[1:] == ("rdb1", [("startwithall", "1")], False)


def test_config_set_refuses_a_comma_before_writing(monkeypatch):
    """#777: refused by the real setter, so nothing reaches the overrides file."""
    monkeypatch.setattr(stack_procs, "list_process_names", lambda _p: ["fxfeed1"])
    write = _patch(monkeypatch, stack_procs, "_write_overrides")
    result = runner.invoke(cli.app, ["config", "set", "fxfeed1", "extras=-pairs EURUSD,USDJPY"])
    assert result.exit_code == 1
    assert write.calls == []


@pytest.mark.parametrize("ch", "#*?[]~{}!")
def test_config_set_refuses_a_character_torq_sh_s_eval_acts_on(monkeypatch, ch):
    """#1252: refused by the real setter, naming the character, so `-note #x`
    never reaches the overrides file and torq.sh's eval."""
    monkeypatch.setattr(stack_procs, "list_process_names", lambda _p: ["fxfeed1"])
    write = _patch(monkeypatch, stack_procs, "_write_overrides")
    errors = _error_log(monkeypatch)
    result = runner.invoke(cli.app, ["config", "set", "fxfeed1", f"extras=-note a{ch}b"])
    assert result.exit_code == 1
    assert any(f"shell metacharacters {ch!r}" in m for m in errors.messages), errors.messages
    assert write.calls == []


def test_config_set_refusal_exits_one(monkeypatch):
    _patch(monkeypatch, stack_procs, "set_process_configs", raises=UqsError("unknown field"))
    assert runner.invoke(cli.app, ["config", "set", "rdb1", "nope=1"]).exit_code == 1


def test_list_renders_the_items_of_a_kind(monkeypatch):
    _patch(monkeypatch, listing, "list_items", result=[{"procname": "rdb1", "port": "6052"}])
    result = runner.invoke(cli.app, ["process", "list"])
    assert result.exit_code == 0
    assert "rdb1" in result.stdout


# -------------------------------------------------------- list --sort


def _procs() -> list[dict[str, str]]:
    return [
        {"procname": "sortworker2", "port": "6067"},
        {"procname": "stp1", "port": "659"},
        {"procname": "Arbitrage1", "port": "6100"},
    ]


def test_a_numeric_column_sorts_numerically_not_lexicographically():
    """`port` is a string like "6051". Sorted as text, "6100" comes before
    "659" - which looks like the sort silently did nothing on the one column
    most worth sorting."""
    order = [i["port"] for i in sorting._sorted_items(_procs(), "port", reverse=False)]
    assert order == ["659", "6067", "6100"]


def test_a_text_column_sorts_case_insensitively():
    """ "Arbitrage1" must not sort before every lowercase name just for its
    capital - the reader is looking up a name, not an ordinal."""
    order = [i["procname"] for i in sorting._sorted_items(_procs(), "procname", reverse=False)]
    assert order == ["Arbitrage1", "sortworker2", "stp1"]


def test_reverse_flips_the_order():
    order = [i["port"] for i in sorting._sorted_items(_procs(), "port", reverse=True)]
    assert order == ["6100", "6067", "659"]


def test_the_column_name_is_matched_case_insensitively():
    assert sorting._sorted_items(_procs(), "PORT", reverse=False)[0]["port"] == "659"


def test_a_column_is_matched_by_the_key_json_prints_it_under():
    """#2523: --json says `process` for procname, and --sort refused it."""
    order = [i["procname"] for i in sorting._sorted_items(_procs(), "process", reverse=False)]
    assert order == ["Arbitrage1", "sortworker2", "stp1"]


def test_empty_cells_group_at_one_end_rather_than_sorting_as_empty_string():
    """A process with no override set is not "before aaa", it is absent -
    and a blank interleaved among real values reads as data."""
    items = [{"v": "b"}, {"v": ""}, {"v": "a"}]
    assert [i["v"] for i in sorting._sorted_items(items, "v", reverse=False)] == ["a", "b", ""]


def _by(values: list[str]) -> list[str]:
    return [i["v"] for i in sorting._sorted_items([{"v": v} for v in values], "v", False)]


def test_a_mixed_column_sorts_as_text_not_with_text_as_zero():
    """#2415: numeric order only when every non-empty cell is a finite number."""
    assert _by(["beta", "10", "alpha", "-5", "2"]) == ["-5", "10", "2", "alpha", "beta"]
    assert _by(["rdb1", "infinity", "hdb1", "nan"]) == ["hdb1", "infinity", "nan", "rdb1"]
    assert _by(["3", "", "-1.5", "10"]) == ["-1.5", "3", "10", ""]


def test_a_nan_cell_still_gives_one_total_order():
    rows = ["3", "nan", "1", "2", "0"]
    once = _by(rows)
    assert once == _by(list(reversed(rows))) == sorted(rows, key=str.casefold)


def test_sorting_is_a_no_op_without_the_option():
    items = _procs()
    assert sorting._sorted_items(items, None, reverse=False) == items


def test_sorting_an_empty_listing_does_not_look_up_columns():
    """There is no first row to read column names from, and a kind with no
    items is a legitimate result - `overrides` is empty until something is
    set."""
    assert sorting._sorted_items([], "anything", reverse=False) == []


def test_an_unsortable_column_names_the_real_ones(monkeypatch, log_text):
    """The columns differ per kind, so there is no fixed set to check
    against - a typo has to be answered with the columns this listing
    actually produced."""
    _patch(monkeypatch, listing, "list_items", result=_procs())
    result = runner.invoke(cli.app, ["process", "list", "--sort", "bogus"])
    assert result.exit_code == 2, "a command line wrong as given (#1885, #2523)"
    said = log_text()
    assert "'bogus'" in said and "Available: port, procname" in said, said


def test_the_sorted_order_reaches_the_export(monkeypatch):
    """An exported CSV that disagreed with what was on screen would be the
    worst of both."""
    _patch(monkeypatch, listing, "list_items", result=_procs())
    rec = _patch(monkeypatch, table_export, "export_table", result=None)
    result = runner.invoke(cli.app, ["process", "list", "--sort", "port", "--export", "/tmp/x.csv"])
    assert result.exit_code == 0
    assert [i["port"] for i in rec.args[0]] == ["659", "6067", "6100"]


# ------------------------------------------------------------------- logs


def test_logs_defaults_to_a_bounded_tail_not_a_follow(monkeypatch):
    """`follow` blocks until Ctrl-C. Defaulting to it would hang any script
    that ran `uqs logs`."""
    recent = _patch(monkeypatch, stack_logs, "print_recent_logs")
    follow = _patch(monkeypatch, log_follow, "follow_logs")
    result = runner.invoke(cli.app, ["logs"])
    assert result.exit_code == 0
    assert follow.calls == []
    assert recent.kwargs["lines"] == 20


def test_follow_selects_the_streaming_path(monkeypatch):
    recent = _patch(monkeypatch, stack_logs, "print_recent_logs")
    follow = _patch(monkeypatch, log_follow, "follow_logs")
    runner.invoke(cli.app, ["logs", "--follow"])
    assert recent.calls == []
    assert len(follow.calls) == 1


def test_follow_opens_on_the_same_history_logs_shows(monkeypatch):
    """`logs -f` used to open empty, starting at the end of every file."""
    follow = _patch(monkeypatch, log_follow, "follow_logs")
    runner.invoke(cli.app, ["logs", "-f", "--lines", "7"])
    assert follow.kwargs["lines"] == 7


def test_the_level_filter_reaches_core(monkeypatch):
    rec = _patch(monkeypatch, stack_logs, "print_recent_logs")
    runner.invoke(cli.app, ["logs", "--level", "WARNING", "--lines", "5"])
    assert rec.kwargs["min_level"] == "WARNING"
    assert rec.kwargs["lines"] == 5


# ------------------------------------------------------- logs --multitail


def test_multitail_passes_its_options_to_core_and_execs(monkeypatch):
    build = _patch(monkeypatch, stack_multitail, "multitail_command", result=["multitail", "x"])
    run = _patch(monkeypatch, stack_multitail, "run_multitail")
    result = runner.invoke(
        cli.app,
        ["logs", "rdb1 stp1", "--multitail", "--stream", "err", "--pane-columns", "2", "-l", "7"],
    )
    assert result.exit_code == 0
    assert build.args[1] == "rdb1 stp1"
    assert build.kwargs == {"stream": "err", "columns": 2, "lines": 7}
    assert run.args == (["multitail", "x"],)


@pytest.mark.parametrize("n", ["0", "-1"])
def test_multitail_refuses_fewer_than_one_pane_column(monkeypatch, n):
    """#3182: --pane-columns 0 silently became 1."""
    build = _patch(monkeypatch, stack_multitail, "multitail_command", result=["multitail"])
    _patch(monkeypatch, stack_multitail, "run_multitail")
    result = runner.invoke(cli.app, ["logs", "rdb1", "--multitail", "--pane-columns", n])
    assert result.exit_code == 2 and not build.calls


def test_multitail_print_shows_the_command_and_runs_nothing(monkeypatch):
    _patch(monkeypatch, stack_multitail, "multitail_command", result=["multitail", "-t", "a b"])
    run = _patch(monkeypatch, stack_multitail, "run_multitail")
    result = runner.invoke(cli.app, ["logs", "--multitail", "--show-command"])
    assert result.exit_code == 0
    assert "multitail -t 'a b'" in result.stdout
    assert run.calls == []


def test_a_multitail_refusal_exits_one(monkeypatch):
    _patch(monkeypatch, stack_multitail, "multitail_command", raises=UqsError("no such process"))
    assert runner.invoke(cli.app, ["logs", "nope", "--multitail"]).exit_code == 1


# ------------------------------------------------------------------- exec


def test_exec_passes_every_extra_argument_through_verbatim(monkeypatch):
    """`exec` exists to reach torq.sh verbs this CLI does not model. Dropping
    or reordering the arguments would make it useless in a way no other
    command's failure resembles."""
    rec = _patch(monkeypatch, runtime, "run_torq_sh", result=Completed())
    runner.invoke(cli.app, ["exec", "--", "qcon", "gateway1", "admin:admin"])
    assert rec.args[1] == ["qcon", "gateway1", "admin:admin"]


def test_exec_propagates_the_exit_code(monkeypatch):
    _patch(monkeypatch, runtime, "run_torq_sh", result=Completed(returncode=7))
    assert runner.invoke(cli.app, ["exec", "--", "debug", "rdb1"]).exit_code == 7


# ------------------------------------------------------------------ clean


def test_remove_output_delegates(monkeypatch):
    _patch(monkeypatch, stack_clean, "refuse_while_running", result=None)
    rec = _patch(monkeypatch, stack_clean, "clean", result=[])
    assert runner.invoke(cli.app, ["clean", "--yes"]).exit_code == 0
    assert [kw["dry_run"] for _args, kw in rec.calls] == [True, False], "the plan, then the clean"


@pytest.mark.parametrize(
    ("argv", "expected"),
    [
        (["--yes"], {"match": None, "dry_run": False}),
        (["--dry-run"], {"match": None, "dry_run": True}),
        (["-n"], {"match": None, "dry_run": True}),
        (["--match", "^logs$", "-y"], {"match": "^logs$", "dry_run": False}),
        (["--match", "^logs$", "-n"], {"match": "^logs$", "dry_run": True}),
    ],
)
def test_remove_output_passes_its_flags_through(monkeypatch, argv, expected):
    """The flags have to arrive as given - a dropped --dry-run deletes."""
    _patch(monkeypatch, stack_clean, "refuse_while_running", result=None)
    rec = _patch(monkeypatch, stack_clean, "clean", result=[])
    assert runner.invoke(cli.app, ["clean", *argv]).exit_code == 0
    assert rec.calls[-1][1] == {**expected, "lost": [], "writer_of": backfill_remote.writer_of}


@pytest.fixture
def data_dir(tmp_path, monkeypatch):
    """A data directory holding an HDB, which `uqs clean` would remove."""
    from types import SimpleNamespace

    from uqs.cli.fleet import cleanup

    root = tmp_path / "torqdata"
    (root / "hdb" / "2026.09.01").mkdir(parents=True)
    (root / "hdb" / "2026.09.01" / "trade").write_bytes(b"x" * 900)
    (root / "logs").mkdir()
    paths = SimpleNamespace(
        torqdata=root, hdb_dir=root / "hdb", generated_setenv=root / "setenv.sh"
    )
    monkeypatch.setattr(cleanup, "_paths", lambda: paths)
    _stack_running(monkeypatch)
    return root


def _stack_running(monkeypatch, **pids: list[int]) -> None:
    """alive.stoppable answering with these of the stack's processes up: none by
    default - and none started from this tree's process file under another port."""
    monkeypatch.setattr(alive, "stoppable", lambda *_a, **_k: (dict(pids), {}))
    monkeypatch.setattr(alive, "from_process_file", lambda *_a, **_k: {})


def test_clean_while_the_stack_runs_is_refused_before_it_asks(
    data_dir, terminal, log_text, monkeypatch
):
    """#2742: refused before the question - a yes must not be asked for and then ignored."""
    _stack_running(monkeypatch, tp1=[4242])
    result = runner.invoke(cli.app, ["clean", "--match", "^hdb$"], input="y\n")
    assert result.exit_code == 1
    assert "the stack is running (tp1)" in log_text()
    assert "Stop it first (`uqs stop`)" in log_text()
    assert "This cannot be undone" not in result.output
    assert (data_dir / "hdb" / "2026.09.01" / "trade").exists()


def test_clean_without_a_terminal_refuses_naming_yes(data_dir, log_text):
    """#2233: the HDB is in the data directory - nothing goes without asking."""
    result = runner.invoke(cli.app, ["clean"])
    assert result.exit_code == 1
    assert "This cannot be undone? - there is no terminal to ask on: add --yes" in log_text()
    assert (data_dir / "hdb" / "2026.09.01" / "trade").exists()


def test_clean_lists_what_goes_and_a_no_removes_nothing(data_dir, terminal, log_text):
    result = runner.invoke(cli.app, ["clean", "--match", "hdb"], input="n\n")
    assert result.exit_code == safety.EXIT_DECLINED
    assert "would remove 1 entry" in result.output
    assert "Remove the HDB's data among it: 1 entry (900B)? This cannot be undone" in result.output
    assert (data_dir / "hdb").exists()


def test_clean_dry_run_with_nothing_to_remove_says_there_is_nothing_to_do(data_dir):
    result = runner.invoke(cli.app, ["clean", "--dry-run", "--match", "^nomatch$"])
    assert result.exit_code == 0, result.output
    assert "and there is nothing to do." in " ".join(result.output.split())


def test_clean_a_yes_removes(data_dir, terminal):
    result = runner.invoke(cli.app, ["clean", "--match", "^hdb$"], input="y\n")
    assert result.exit_code == 0, result.output
    assert "removed 1 entry" in result.output
    assert not (data_dir / "hdb").exists() and (data_dir / "logs").exists()


def test_clean_json_without_yes_is_refused_and_removes_nothing(data_dir, terminal, monkeypatch):
    """--json is one document and never asks (#2229): without --yes it is the
    one refusal, even with a terminal ready to answer y (#2988)."""
    monkeypatch.setattr("sys.argv", ["uqs", "clean", "--json"])  # read by json_requested
    result = runner.invoke(cli.app, ["clean", "--match", "^hdb$", "--json"], input="y\n")
    assert result.exit_code == 1, result.output
    document = json.loads(result.stdout)
    assert document["ok"] is False and "add --yes" in document["error"]
    assert (data_dir / "hdb").exists()


def test_clean_json_is_what_went(data_dir):
    """`clean --json`: each entry and its bytes, with --dry-run what would go (#2988)."""
    dry = json.loads(
        runner.invoke(cli.app, ["clean", "--match", "^hdb$", "--dry-run", "--json"]).stdout
    )
    assert dry["dry_run"] is True and [e["path"] for e in dry["entries"]] == [str(data_dir / "hdb")]
    assert dry["bytes"] == sum(e["bytes"] for e in dry["entries"]) and (data_dir / "hdb").exists()
    done = json.loads(
        runner.invoke(cli.app, ["clean", "--match", "^hdb$", "--yes", "--json"]).stdout
    )
    assert done == {**dry, "dry_run": False}
    assert not (data_dir / "hdb").exists()


def test_remove_output_reports_what_it_removed(monkeypatch):
    rec_result = [(Path("/data/logs"), 800), (Path("/data/tplogs"), 200)]
    _patch(monkeypatch, stack_clean, "clean", result=rec_result)
    monkeypatch.setattr(coverage_loss, "of_removed", lambda *_a, **_k: [])
    result = runner.invoke(cli.app, ["clean", "--dry-run"])
    assert result.exit_code == 0
    assert "would remove 2 entries" in result.output
    assert "logs" in result.output


# ------------------------------------------------------------------- feed


def test_crypto_start_splits_the_comma_separated_lists(monkeypatch):
    """The CLI takes comma-separated strings and core takes tuples, so the
    split happens here - the one piece of real logic in this file."""
    rec = _patch(monkeypatch, crypto, "start_crypto_recorder", result=4242)
    result = runner.invoke(
        cli.app, ["connector", "start", "crypto", "--venues", "a, b ,c", "--symbols", "X,Y"]
    )
    assert result.exit_code == 0
    assert rec.kwargs["venues"] == ("a", "b", "c"), "whitespace around a name is trimmed"
    assert rec.kwargs["symbols"] == ("X", "Y")
    assert "4242" in result.stdout


def test_crypto_start_drops_empty_entries_rather_than_passing_blanks(monkeypatch):
    """A trailing comma is an ordinary typo, and a blank venue name reaches
    the recorder as a connection attempt to nothing."""
    rec = _patch(monkeypatch, crypto, "start_crypto_recorder", result=1)
    runner.invoke(cli.app, ["connector", "start", "crypto", "--venues", "a,,b,"])
    assert rec.kwargs["venues"] == ("a", "b")


def test_crypto_stop_and_status_render(monkeypatch):
    _patch(monkeypatch, crypto, "stop_crypto_recorder")
    assert runner.invoke(cli.app, ["connector", "stop", "crypto"]).exit_code == 0
    _patch(monkeypatch, crypto, "crypto_recorder_status", result={"running": "yes", "pid": "42"})
    result = runner.invoke(cli.app, ["connector", "status", "crypto"])
    assert result.exit_code == 0
    assert "42" in result.stdout


def test_a_crypto_refusal_exits_one(monkeypatch):
    _patch(monkeypatch, crypto, "start_crypto_recorder", raises=UqsError("no checkout"))
    assert runner.invoke(cli.app, ["connector", "start", "crypto"]).exit_code == 1


def test_crypto_fills_start_passes_the_oms_socket_and_poll_interval(monkeypatch):
    rec = _patch(monkeypatch, crypto, "start_crypto_fills_recorder", result=99)
    result = runner.invoke(
        cli.app,
        [
            "connector",
            "start",
            "crypto-fills",
            "--oms-socket-path",
            "/tmp/x.sock",
            "--interval",
            "250ms",
        ],
    )
    assert result.exit_code == 0
    assert rec.kwargs["oms_socket_path"] == "/tmp/x.sock"
    assert rec.kwargs["poll_interval_ms"] == 250


def test_crypto_fills_start_names_which_table_is_simulated(monkeypatch):
    """The two tables this recorder writes mean different things - one is
    paper, one is confirmed exchange executions - and confusing them is a
    trading-decision error, not a cosmetic one. The message says which is
    which, so it is asserted."""
    _patch(monkeypatch, crypto, "start_crypto_fills_recorder", result=1)
    result = runner.invoke(cli.app, ["connector", "start", "crypto-fills"])
    assert CRYPTO_FILLS_RECORDER_TABLE in result.stdout
    assert CRYPTO_REAL_FILLS_RECORDER_TABLE in result.stdout
    assert "SIMULATED" in result.stdout


def test_crypto_fills_stop_and_status_render(monkeypatch):
    _patch(monkeypatch, crypto, "stop_crypto_fills_recorder")
    assert runner.invoke(cli.app, ["connector", "stop", "crypto-fills"]).exit_code == 0
    _patch(monkeypatch, crypto, "crypto_fills_recorder_status", result={"running": "no"})
    result = runner.invoke(cli.app, ["connector", "status", "crypto-fills"])
    assert result.exit_code == 0
    assert "running" in result.stdout


def _crypto_running(monkeypatch, running: bool, log: Path | None = None) -> None:
    fields = {"running": str(running), "pid": "42" if running else ""}
    if log is not None:
        fields["log"] = str(log)
    _patch(monkeypatch, crypto, "crypto_recorder_status", result=fields)


@pytest.mark.parametrize("running", [True, False])
def test_connector_restart_stops_a_running_feed_then_starts_it_with_the_options(
    monkeypatch, running
):
    """#1734: the connector lifecycle has restart, taking exactly start's options."""
    _crypto_running(monkeypatch, running)
    stop = _patch(monkeypatch, crypto, "stop_crypto_recorder")
    start = _patch(monkeypatch, crypto, "start_crypto_recorder", result=7)
    result = runner.invoke(
        cli.app, ["connector", "restart", "crypto", "--venues", "a,b", "--base-port", "7000"]
    )
    assert result.exit_code == 0, result.output
    assert len(stop.calls) == (1 if running else 0), "a stopped feed is only started"
    assert start.kwargs["venues"] == ("a", "b") and start.kwargs["base_port"] == 7000


@pytest.mark.parametrize(
    ("args", "code"),
    [
        (["--topics", "t"], 2),
        (["--tp-credential-env", "NO_SUCH_VAR_X"], 1),
        # #3345 CLIA3-4: refused only by the start, after the stop - a traceback
        (["--base-port", "0"], 2),
        (["--base-port", "99999"], 2),
        (["--book-depth", "-5"], 2),
        (["--interval", "-1"], 2),
    ],
)
def test_connector_restart_refuses_a_bad_option_before_stopping(monkeypatch, args, code):
    """#3176: refused after the stop, the connector was left down."""
    monkeypatch.delenv("NO_SUCH_VAR_X", raising=False)
    _crypto_running(monkeypatch, True)
    start = _patch(monkeypatch, crypto, "start_crypto_recorder", result=7)
    stop = _patch(monkeypatch, crypto, "stop_crypto_recorder")
    assert runner.invoke(cli.app, ["connector", "restart", "crypto", *args]).exit_code == code
    assert stop.calls == [] and start.calls == []


def test_a_feed_option_out_of_its_bounds_is_refused_before_a_start():
    """#3345 CLIA3-4: the bounds hold off the command line too (a caller of
    check_bindings), naming the option and the range."""
    from uqs.external import connection, crypto_feed

    with pytest.raises(UqsError, match=r"--base-port 0 is out of range - give 1\.\.65535"):
        connection.BASE_PORT.check_bounds(0, "--base-port")
    fills = next(f for f in crypto_feed.FEEDS if f.name == "crypto-fills")
    with pytest.raises(UqsError, match="--interval 0.0 is out of range - give at least 0.001"):
        fills.check_bindings(UqsPaths.__new__(UqsPaths), {"interval": 0.0})


def test_connector_restart_and_start_take_one_option_set():
    names = {c: {p.name for p in _command("connector", c).params} for c in ("start", "restart")}
    assert names["start"] == names["restart"]


def test_connector_logs_shows_the_tail_of_the_log_its_status_names(monkeypatch, tmp_path):
    log = tmp_path / "crypto.log"
    log.write_text("".join(f"line {i}\n" for i in range(30)))
    _crypto_running(monkeypatch, True, log)
    result = runner.invoke(cli.app, ["connector", "logs", "crypto", "-l", "3"])
    assert result.exit_code == 0, result.output
    assert result.stdout == "line 27\nline 28\nline 29\n"
    as_json = runner.invoke(cli.app, ["connector", "logs", "crypto", "--lines", "2", "--json"])
    assert json.loads(as_json.stdout) == {
        "name": "crypto",
        "log": str(log),
        "lines": [{"time": None, "level": None, "message": f"line {i}"} for i in (28, 29)],
    }


@pytest.mark.parametrize(
    ("line", "record"),
    [
        (
            "2026-10-20T09:00:00.5Z  WARN cryptorust::feed: reconnecting",
            {"time": "2026-10-20T09:00:00.5+00:00", "level": "WARNING",
             "message": "cryptorust::feed: reconnecting"},
        ),
        (
            "2026-10-20 09:00:00+00:00 | ERROR    | kafka_feed:run:12 - broker down",
            {"time": "2026-10-20T09:00:00+00:00", "level": "ERROR",
             "message": "kafka_feed:run:12 - broker down"},
        ),
        (
            "2026.10.20D09:00:00.000000000|h|feed|kafka1|INF|id|a|b",
            {"time": timefmt.timestamp("2026.10.20D09:00:00.000000000"), "level": "INFO",
             "message": "a|b"},
        ),
        ("started, pid 42", {"time": None, "level": None, "message": "started, pid 42"}),
        # a bracketed level leaves no ] in the message (#2636)
        (
            "[2026-11-09 10:00:00] [warn] lag",
            {"time": "2026-11-09T10:00:00+00:00", "level": "WARNING", "message": "lag"},
        ),
    ],
)  # fmt: skip
def test_connector_logs_json_lines_are_records_as_logs_prints_them(
    monkeypatch, tmp_path, line, record
):
    """#2241: `connector logs --json` printed bare strings under the `lines` key `logs`
    fills with records; a line is one record, `{time, level, message}`, whatever wrote it."""
    log = tmp_path / "crypto.log"
    log.write_text(line + "\n")
    _crypto_running(monkeypatch, True, log)
    result = runner.invoke(cli.app, ["connector", "logs", "crypto", "--json"])
    assert result.exit_code == 0, result.output
    (got,) = json.loads(result.stdout)["lines"]
    assert got == record
    assert tuple(got) == json_out.LINE_KEYS


def test_connector_logs_follow_reads_the_same_file(monkeypatch, tmp_path):
    from uqs.stack import follow as log_follow

    log = tmp_path / "crypto.log"
    log.write_text("x\n")
    _crypto_running(monkeypatch, True, log)
    rec = _patch(monkeypatch, log_follow, "follow")
    assert runner.invoke(cli.app, ["connector", "logs", "crypto", "-f", "-l", "5"]).exit_code == 0
    assert rec.args[:2] == (log, 5)


def test_connector_logs_before_a_first_start_says_so(monkeypatch, tmp_path):
    """Nothing written yet is an empty result, exit 0 (#3088 item 35); following a log
    that is not there is refused, naming why."""
    from uqs.cli.connector import connector_logs

    _crypto_running(monkeypatch, False, tmp_path / "never.log")
    said = _refusals(monkeypatch, connector_logs)
    assert runner.invoke(cli.app, ["connector", "logs", "crypto"]).exit_code == 0
    assert runner.invoke(cli.app, ["connector", "logs", "crypto", "-f"]).exit_code == 1
    assert "has it been started?" in said[0]


def test_a_crypto_fills_refusal_exits_one(monkeypatch):
    _patch(monkeypatch, crypto, "start_crypto_fills_recorder", raises=UqsError("no socket"))
    assert runner.invoke(cli.app, ["connector", "start", "crypto-fills"]).exit_code == 1
    _patch(monkeypatch, crypto, "stop_crypto_fills_recorder", raises=UqsError("not running"))
    assert runner.invoke(cli.app, ["connector", "stop", "crypto-fills"]).exit_code == 1


def test_a_crypto_stop_refusal_exits_one(monkeypatch):
    _patch(monkeypatch, crypto, "stop_crypto_recorder", raises=UqsError("not running"))
    assert runner.invoke(cli.app, ["connector", "stop", "crypto"]).exit_code == 1


def test_kafka_starts_with_its_own_defaults(monkeypatch):
    """Every feed's options are optional at the CLI, so each feed's defaults
    are filled in by the feed, not left as None for it to trip over."""
    for name in ("UQF_KAFKA_BROKERS", "UQF_KAFKA_TOPICS", "UQF_TP_CREDENTIAL"):
        monkeypatch.delenv(name, raising=False)
    kafka = _patch(monkeypatch, kafka_feed, "start_kafka_feed", result=7)
    argv = ["connector", "start", "kafka", "--topics", "uqf.client.flow"]
    assert runner.invoke(cli.app, argv).exit_code == 0
    assert kafka.kwargs == {
        "brokers": kafka_feed.DEFAULT_BROKERS,
        "topic": "uqf.client.flow",
        "group": kafka_feed.DEFAULT_GROUP,
        "credential": connection.DEMO_TP_CREDENTIAL,
        "base_port": None,
    }


def test_a_zero_feed_option_reaches_the_feed_as_typed(monkeypatch):
    """Defaults fill in what was NOT given. `--interval 0` was given, and
    used to become 1000 without a word (#505). An empty `--symbols ""` is not
    defaulted either: it is refused (#2633, test_core.py). A book depth of 0
    is out of its range, refused (#3345)."""
    rec = _patch(monkeypatch, crypto, "start_crypto_recorder", result=1)
    argv = ["connector", "start", "crypto", "--interval", "0"]
    assert runner.invoke(cli.app, argv).exit_code == 0
    assert rec.kwargs["interval_ms"] == 0
    assert rec.kwargs["venues"] == CRYPTO_RECORDER_DEFAULT_VENUES, "an option not given defaults"


def test_connector_start_crypto_takes_a_trades_table(monkeypatch):
    """`--trades-table` turns public trade publishing on and names the table (#3013)."""
    rec = _patch(monkeypatch, crypto, "start_crypto_recorder", result=1)
    argv = ["connector", "start", "crypto", "--trades-table", "crypto_public_trades"]
    assert runner.invoke(cli.app, argv).exit_code == 0
    assert rec.kwargs["trades_table"] == "crypto_public_trades"


def test_connector_start_crypto_publishes_no_trades_by_default(monkeypatch):
    rec = _patch(monkeypatch, crypto, "start_crypto_recorder", result=1)
    assert runner.invoke(cli.app, ["connector", "start", "crypto"]).exit_code == 0
    assert rec.kwargs["trades_table"] is None


def test_connector_start_crypto_refuses_a_trades_table_the_plant_does_not_define(monkeypatch):
    errors = _error_log(monkeypatch)
    rec = _patch(monkeypatch, crypto, "start_crypto_recorder", result=1)
    argv = ["connector", "start", "crypto", "--trades-table", "no_such_table"]
    assert runner.invoke(cli.app, argv).exit_code != 0
    assert any("does not define it" in m for m in errors.messages), errors.messages
    assert rec.calls == [], "nothing was started"


def test_a_trades_table_must_be_in_the_runtime_s_plant_and_shaped_as_the_trades(monkeypatch):
    """The runtime's subset (as feeds.unplanted reads it) and the columns the trade rows fill."""
    from uqs.external import crypto_feed

    paths = stack_paths.paths_for_root(stack_paths.repo_root())
    full = crypto_feed.planted(paths)
    check = crypto_feed._check_trades_table
    check(paths, {"trades_table": "crypto_public_trades"})
    monkeypatch.setattr(
        crypto_feed,
        "planted",
        lambda _: {k: v for k, v in full.items() if k != "crypto_public_trades"},
    )
    with pytest.raises(UqsError, match="does not define it"):
        check(paths, {"trades_table": "crypto_public_trades"})
    monkeypatch.setattr(crypto_feed, "planted", lambda _: full)
    with pytest.raises(UqsError, match="are not crypto_public_trades's"):
        check(paths, {"trades_table": "market_data"})


def test_connector_start_crypto_refuses_a_blank_trades_table(monkeypatch):
    errors = _error_log(monkeypatch)
    rec = _patch(monkeypatch, crypto, "start_crypto_recorder", result=1)
    argv = ["connector", "start", "crypto", "--trades-table", " "]
    assert runner.invoke(cli.app, argv).exit_code != 0
    assert any("is blank" in m for m in errors.messages), errors.messages
    assert rec.calls == []


@pytest.mark.parametrize(
    ("argv", "message", "code"),
    [
        (["kafka", "--venues", "x"], "--venues does not apply to connector kafka", 2),
        (
            ["crypto", "--oms-socket-path", "/s"],
            "--oms-socket-path does not apply to connector crypto",
            2,
        ),
        (["nope"], "no connector 'nope'", 1),
    ],
)
def test_a_feed_refuses_an_option_or_name_it_does_not_have(monkeypatch, argv, message, code):
    errors = _error_log(monkeypatch)
    monkeypatch.setattr(kafka_feed, "start_kafka_feed", lambda *a, **k: pytest.fail("started"))
    monkeypatch.setattr(crypto, "start_crypto_recorder", lambda *a, **k: pytest.fail("started"))
    assert runner.invoke(cli.app, ["connector", "start", *argv]).exit_code == code
    assert any(message in m for m in errors.messages), errors.messages


def test_feed_status_with_no_name_shows_every_feed(monkeypatch):
    for module, fn in (
        (kafka_feed, "kafka_feed_status"),
        (crypto, "crypto_recorder_status"),
        (crypto, "crypto_fills_recorder_status"),
    ):
        _patch(monkeypatch, module, fn, result={"running": fn})
    result = runner.invoke(cli.app, ["connector", "status"])
    assert result.exit_code == 0
    for title in ("kafka connector", "crypto recorder", "crypto fills recorder"):
        assert title in result.stdout


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (["--stream", "err"], "--stream needs --multitail"),
        (["--show-command"], "--show-command needs --multitail"),
        (["--multitail", "-f"], "--follow does not apply with --multitail"),
        (["--multitail", "--level", "ERROR"], "--level does not apply with --multitail"),
    ],
)
def test_logs_refuses_options_for_the_other_viewer(monkeypatch, argv, message):
    errors = _error_log(monkeypatch)
    _patch(monkeypatch, stack_multitail, "run_multitail")
    _patch(monkeypatch, stack_logs, "print_recent_logs")
    assert runner.invoke(cli.app, ["logs", *argv]).exit_code == 2, "a usage error (#3248)"
    assert any(message in m for m in errors.messages), errors.messages


def test_subscribe_reads_the_published_lines_with_its_channels_and_level(monkeypatch):
    """#1067, renamed #2274: --subscribe reads what the processes publish, not their files."""
    recent = _patch(monkeypatch, stack_logs, "print_recent_logs")
    chan = _patch(monkeypatch, stack_channel, "follow_channel")
    result = runner.invoke(
        cli.app,
        [
            "logs",
            "rdb1",
            "--subscribe",
            "--channel",
            "source",
            "--channel",
            "ipc",
            "--level",
            "ERROR",
        ],
    )
    assert result.exit_code == 0, result.output
    assert recent.calls == []
    assert chan.args[1] == "rdb1"
    assert list(chan.kwargs["channels"]) == ["source", "ipc"]
    assert chan.kwargs["min_level"] == "ERROR"


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (["--subscribe", "-f"], "--follow does not apply with --subscribe"),
        (["--subscribe", "--multitail"], "--multitail does not apply with --subscribe"),
    ],
)
def test_logs_refuses_subscribe_options_out_of_place(monkeypatch, argv, message):
    errors = _error_log(monkeypatch)
    chan = _patch(monkeypatch, stack_channel, "follow_channel")
    _patch(monkeypatch, stack_logs, "print_recent_logs")
    assert runner.invoke(cli.app, ["logs", *argv]).exit_code == 2, "a usage error (#1885)"
    assert chan.calls == []
    assert any(message in m for m in errors.messages), errors.messages


def test_multitail_reads_files_itself_so_a_channel_does_not_apply(monkeypatch):
    errors = _error_log(monkeypatch)
    result = runner.invoke(cli.app, ["logs", "--multitail", "--channel", "source"])
    assert result.exit_code == 2
    assert any("--channel does not apply with --multitail" in m for m in errors.messages)


def test_channels_filter_the_recent_lines_with_the_level_and_the_process(monkeypatch):
    """#2274: --channel is the subsystem filter; it repeats, and combines with the rest."""
    recent = _patch(monkeypatch, stack_logs, "print_recent_logs")
    result = runner.invoke(
        cli.app,
        ["logs", "rdb1", "--channel", "source", "--channel", "storage", "--level", "WARNING"],
    )
    assert result.exit_code == 0, result.output
    assert recent.args[1] == "rdb1"
    assert recent.kwargs["min_level"] == "WARNING"
    assert list(recent.kwargs["channels"]) == ["source", "storage"]


def test_channels_filter_a_followed_log_too(monkeypatch):
    follow = _patch(monkeypatch, log_follow, "follow_logs")
    result = runner.invoke(cli.app, ["logs", "rdb1", "-f", "--channel", "ipc", "--level", "DEBUG"])
    assert result.exit_code == 0, result.output
    assert list(follow.kwargs["channels"]) == ["ipc"] and follow.kwargs["min_level"] == "DEBUG"


@pytest.mark.parametrize(
    ("argv", "said"),
    [
        (["--id", "fx_positions"], "`--id` was renamed `--channel`"),
        (["--id=fx_positions", "--subscribe"], "`--id` was renamed `--channel`"),
        # the old flag took no value: it swallows the next option, or finds none
        (
            ["--channel", "--level", "ERROR"],
            "subscribing to the published lines was renamed `--subscribe`",
        ),
        (["--channel"], "subscribing to the published lines was renamed `--subscribe`"),
        (["--channel", "fx_positions"], "--channel 'fx_positions' is not a channel"),
    ],
)
def test_logs_refuses_the_old_id_and_the_old_channel(monkeypatch, argv, said):
    errors = _error_log(monkeypatch)
    chan = _patch(monkeypatch, stack_channel, "follow_channel")
    recent = _patch(monkeypatch, stack_logs, "print_recent_logs")
    result = PlainRunner().invoke(
        cli.app, ["logs", "rdb1", *argv]
    )  # CI renders usage errors in colour
    assert result.exit_code == 2
    box = re.sub("[│╭╰╮╯─]", " ", result.output)
    assert " ".join(said.split()) in " ".join(" ".join([box, *errors.messages]).split())
    assert chan.calls == [] and recent.calls == []


def test_a_logs_refusal_exits_one(monkeypatch):
    _patch(monkeypatch, stack_logs, "print_recent_logs", raises=UqsError("no such process"))
    assert runner.invoke(cli.app, ["logs", "nope"]).exit_code == 1


def test_a_config_get_refusal_exits_one(monkeypatch):
    _patch(monkeypatch, stack_procs, "get_process_config", raises=UqsError("no such process"))
    assert runner.invoke(cli.app, ["config", "show", "nope"]).exit_code == 1


# ------------------------------------------------------------------- app


def test_every_command_is_reachable_and_documented():
    """A command with no help text is one nobody can discover. `--help` also
    exercises every command's signature, so a malformed Annotated default
    fails here rather than the first time someone runs it."""
    result = runner.invoke(cli.app, ["--help"])
    assert result.exit_code == 0
    for command in (
        "start",
        "stop",
        "restart",
        "status",
        "query",
        "schema",
        "logs",
        "exec",
        "config",
        "data",
        "job",
        "connector",
        "setup",
    ):
        assert command in result.stdout


def test_main_configures_logging_before_running(monkeypatch):
    """Ordering, not decoration: a command that logged before logging was
    configured would write through a default handler nobody sees.

    The env files load between two configurations: after the first, so a
    warning about them has somewhere to go, and before the second, because
    they may set LOG_LEVEL. And before the app, so every process a command
    starts inherits them."""
    order: list[str] = []
    monkeypatch.setattr(cli.entry, "configure_logging", lambda **kw: order.append("configure"))
    monkeypatch.setattr(cli.entry, "load_repo_env_files", lambda: order.append("env files"))
    monkeypatch.setattr(cli.entry, "app", lambda **kw: order.append("app"))
    cli.main()
    assert order == ["configure", "env files", "configure", "app"]


# ------------------------------------------------------------ debug mode


@pytest.mark.parametrize(
    ("value", "expected"),
    [
        ("DEBUG", "DEBUG"),
        ("debug", "DEBUG"),
        ("  Warning  ", "WARNING"),
        ("", "INFO"),
        ("bananas", "INFO"),
        ("11", "INFO"),
    ],
)
def test_log_level_comes_from_the_environment(monkeypatch, value, expected):
    """LOG_LEVEL is listed in .env.example as a developer knob and in
    docs/reference/environment.md as a variable this package reads. It has
    to actually move the level, and an unrecognised value has to fall back
    rather than abort - a typo in a log level must never stop someone
    inspecting the fleet."""
    monkeypatch.setenv("LOG_LEVEL", value)
    assert shared._env_log_level() == expected


def test_an_unset_log_level_is_the_default(monkeypatch):
    monkeypatch.delenv("LOG_LEVEL", raising=False)
    assert shared._env_log_level() == shared.DEFAULT_LOG_LEVEL


def test_main_passes_the_environment_level_to_the_logger(monkeypatch):
    """The wiring this whole knob depends on: main() used to call
    configure_logging with a hardcoded INFO, so LOG_LEVEL=DEBUG changed
    nothing and the absence of debug output read as 'nothing to see'."""
    monkeypatch.setenv("LOG_LEVEL", "DEBUG")
    seen: dict[str, Any] = {}
    monkeypatch.setattr(cli.entry, "configure_logging", lambda **kw: seen.update(kw))
    monkeypatch.setattr(cli.entry, "app", lambda **kw: None)
    cli.main()
    assert seen["level"] == "DEBUG"


def test_the_debug_flag_wins_over_the_environment(monkeypatch):
    """`--debug` is the more deliberate of the two, so it has to override an
    environment that says otherwise - otherwise a LOG_LEVEL exported once in
    a shell profile silently disables the flag."""
    monkeypatch.setenv("LOG_LEVEL", "WARNING")
    levels: list[Any] = []
    monkeypatch.setattr(shared, "configure_logging", lambda **kw: levels.append(kw.get("level")))
    _summary_ok(monkeypatch)
    assert runner.invoke(cli.app, ["--debug", "status"]).exit_code == 0
    assert levels == ["DEBUG"], "the callback reconfigures to DEBUG"


def test_no_debug_flag_leaves_the_level_alone(monkeypatch):
    """Without the flag the callback must not reconfigure: doing so would
    overwrite whatever main() already set from LOG_LEVEL."""
    levels: list[Any] = []
    monkeypatch.setattr(shared, "configure_logging", lambda **kw: levels.append(kw.get("level")))
    _summary_ok(monkeypatch)
    assert runner.invoke(cli.app, ["status"]).exit_code == 0
    assert levels == []


class _DebugLog:
    """Captures the debug lines a command emits, without going through a
    loguru sink - the assertion is about what the code decided to say."""

    def __init__(self) -> None:
        self.messages: list[str] = []

    def debug(self, message: str, *args: Any) -> None:
        self.messages.append(message.format(*args))

    def __getattr__(self, _name: str):
        return lambda *a, **kw: None


def _debug_log(monkeypatch, module=summary) -> _DebugLog:
    """Capture the debug lines `module` emits.

    The module matters: each command module holds its own `log`, so patching
    summary's would leave a lifecycle warning writing to the real logger
    and the assertion looking at an empty list.
    """
    captured = _DebugLog()
    monkeypatch.setattr(module, "log", captured)
    return captured


def test_summary_says_at_debug_why_the_port_map_is_missing(monkeypatch):
    """The failure is swallowed so the table still prints - which means the
    only symptom is every `down` row losing its port, with nothing on screen
    saying why. The reason has to survive somewhere, and DEBUG is where."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", raises=UqsError("no process.csv"))
    _patch(monkeypatch, listing, "heartbeat_states", result={})
    _patch(monkeypatch, listing, "summary_rows", result=[])
    captured = _debug_log(monkeypatch, summary_table)
    assert runner.invoke(cli.app, ["status"]).exit_code == 0
    assert any("no process.csv" in m for m in captured.messages)


def test_summary_says_at_debug_why_heartbeats_are_missing(monkeypatch):
    """Two different faults print the same sentence at INFO - monitor1 absent
    from the registry, and monitor1 declared but unreachable. Only the debug
    line distinguishes them, which is the difference between restarting a
    process and chasing a connection."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    _patch(monkeypatch, listing, "heartbeat_states", raises=UqsError("monitor1 is not declared"))
    _patch(monkeypatch, listing, "summary_rows", result=[])
    captured = _debug_log(monkeypatch, summary_table)
    assert runner.invoke(cli.app, ["status"]).exit_code == 0
    assert any("monitor1 is not declared" in m for m in captured.messages)


def test_summary_distinguishes_unreachable_from_undeclared_at_debug(monkeypatch):
    """A None return is monitor1 declared but not answering - a different
    fault from the raise above, and it must not be reported as that one."""
    _patch(monkeypatch, runtime, "summary", result=Completed(stdout="raw"))
    _patch(monkeypatch, listing, "configured_ports", result={})
    _patch(monkeypatch, listing, "heartbeat_states", result=None)
    _patch(monkeypatch, listing, "summary_rows", result=[])
    captured = _debug_log(monkeypatch, summary_table)
    assert runner.invoke(cli.app, ["status"]).exit_code == 0
    assert any("monitor1 not reached" in m for m in captured.messages)


def test_summary_counts_the_rows_it_parsed_at_debug(monkeypatch):
    """`torq.sh summary` emitting rows the parser then drops is silent
    otherwise: the table just looks short."""
    _summary_ok(monkeypatch, rows=[_row(), _row(Process="hdb1", Status="down")])
    captured = _debug_log(monkeypatch, summary_table)
    assert runner.invoke(cli.app, ["status"]).exit_code == 0
    assert any("1 up, 1 down" in m for m in captured.messages)


def test_a_skipped_dependency_warning_keeps_its_reason(monkeypatch):
    """loguru formats with str.format, so the `%s` this line used to carry
    printed literally and dropped the exception - the one line explaining
    why the warning was skipped explained nothing."""
    _patch(monkeypatch, alive, "running", raises=RuntimeError("fleet unreachable"))
    _patch(monkeypatch, runtime, "start", result=Completed())
    captured = _debug_log(monkeypatch, start_warnings)
    assert runner.invoke(cli.app, ["start", "rdb1"]).exit_code == 0
    assert any("fleet unreachable" in m for m in captured.messages)
    assert not any("%s" in m for m in captured.messages)


# ------------------------------------------- uqs job new: a dataset already filled


def _worker_tree(tmp_path, body: str):
    workers = tmp_path / "src" / "etl" / "workers"
    workers.mkdir(parents=True)
    (workers / "w.q").write_text(body)
    return tmp_path


def test_a_dataset_an_unpartitioned_worker_fills_is_found(tmp_path):
    """.qetl.job.bounded.define refuses two workers on one dataset and partition, and a
    scaffolded worker declares no partition - so uqs job new must refuse first,
    rather than write a tree that no longer loads."""
    root = _worker_tree(
        tmp_path,
        "/ .qetl.job.bounded.define[`commented;`source`outputs!(`s;enlist `fx)];\n"
        ".qetl.job.bounded.define[`w;\n    `source`outputs`width`transform!\n"
        "    (`s;enlist `fx;1D;`s_passthrough)];\n",
    )
    assert create_backfill.workers_filling(root, "fx") == ["w"]
    assert create_backfill.workers_filling(root, "other") == []


def test_a_partitioned_worker_leaves_room_for_another(tmp_path):
    root = _worker_tree(
        tmp_path,
        ".qetl.job.bounded.define[`w;`source`outputs`width`transform`partition!"
        "(`s;enlist `fx;1D;`s_passthrough;`EURUSD)];\n",
    )
    assert create_backfill.workers_filling(root, "fx") == []


def test_every_real_worker_is_read():
    """Against the tree itself: each worker file's dataset is found, so the
    parser has not silently stopped matching the shape the files use."""
    root = Path(__file__).resolve().parents[3]
    for dataset, worker in {
        "demo_deals": "demo_deals_backfill",
        "event_tape": "demo_events_backfill",
        "imported_trades": "upstream_trades_backfill",
        "duckdb_deals": "duckdb_deals_backfill",
    }.items():
        assert create_backfill.workers_filling(root, dataset) == [worker]


# ------------------------------------------- query with no expression (qcon)


def test_qcon_takes_one_colon_joined_target_not_four_arguments():
    """The mistake this encodes: `qcon host port user pass` does not fail as a
    usage error. qcon reads the first argument as the whole target and the
    rest as files, so the symptom is a connection refusal that reads exactly
    like the process being down."""
    assert runtime.qcon_command("localhost", 6053, "admin", "admin", rlwrap=False) == [
        "qcon",
        "localhost:6053:admin:admin",
    ]


def test_rlwrap_wraps_qcon_when_it_is_available():
    """Line editing and history, and optional - qcon runs without it, which is
    why the caller decides rather than this failing when rlwrap is absent."""
    assert runtime.qcon_command("h", 1, "u", "p", rlwrap=True) == ["rlwrap", "qcon", "h:1:u:p"]


class _ErrorLog:
    """The messages `_die` decided to emit.

    `_die` logs through loguru rather than writing to stdout, so CliRunner's
    `result.output` is empty for every refusal in this file - asserting on it
    passes vacuously in one direction and fails confusingly in the other. Same
    reasoning as _DebugLog above, for the error level.
    """

    def __init__(self) -> None:
        self.messages: list[str] = []

    def error(self, message: str, *args: Any) -> None:
        self.messages.append(str(message).format(*args))

    def __getattr__(self, _name: str):
        return lambda *a, **kw: None


def _error_log(monkeypatch) -> _ErrorLog:
    """`_die` lives in `shared`, so that is whose `log` has to be replaced -
    patching query_cli's would leave the message going to the real sink."""
    captured = _ErrorLog()
    monkeypatch.setattr(shared, "log", captured)
    return captured


def test_query_with_no_expression_execs_qcon_on_the_same_connection(monkeypatch):
    """No expression means a session: the same four options pointed at a
    different transport, so it must land on the process a query would hit."""
    seen: dict[str, Any] = {}
    fake_which(monkeypatch, {"rlwrap": "/usr/bin/rlwrap", "qcon": "/usr/bin/qcon"})
    monkeypatch.setattr(query_cli.os, "execvp", lambda f, a: seen.update(file=f, argv=a))
    result = runner.invoke(cli.app, ["query", "--port", "6099", "--host", "h2", "--user", "u"])
    assert result.exit_code == 0, result.output
    assert seen["argv"] == ["rlwrap", "qcon", "h2:6099:u:admin"]


def test_a_session_with_a_real_password_never_puts_it_on_qcons_command_line(monkeypatch):
    """#1853: qcon takes `host:port:user:password` as its argument, where ps
    shows it, so a password from --password-env gets uqs's own session -
    each line sent as typed, not routed through the gateway."""
    fake_which(monkeypatch, {"qcon": "/usr/bin/qcon"})
    monkeypatch.setattr(query_cli.os, "execvp", lambda f, a: pytest.fail(f"exec'd {a}"))
    seen: dict[str, Any] = {}
    monkeypatch.setattr(
        query_cli.stack_gateway,
        "query_session",
        lambda host, port, user, passwd, **k: seen.update(k, port=port, passwd=passwd) or 0,
    )
    monkeypatch.setenv("UQS_TEST_Q_PW", "s3cret")
    argv = ["query", "--port", "6099", "--password-env", "UQS_TEST_Q_PW"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert (seen["port"], seen["passwd"], seen["routed"]) == (6099, "s3cret", False)
    assert "s3cret" not in result.output


def test_a_session_without_qcon_installed_says_what_still_works(monkeypatch):
    """qcon ships with kdb+, not with this repository, so its absence is an
    ordinary state rather than a broken install - and the message has to leave
    the reader with a way to run their query."""
    errors = _error_log(monkeypatch)
    fake_which(monkeypatch)
    assert runner.invoke(cli.app, ["query", "--port", "6099"]).exit_code == 1
    assert any("not on PATH" in m and "still works over IPC" in m for m in errors.messages), (
        errors.messages
    )


def test_an_expression_runs_it_and_never_opens_a_session(monkeypatch):
    rec = _patch(monkeypatch, runtime, "query", result="RESULT")
    monkeypatch.setattr(query_cli.os, "execvp", lambda f, a: pytest.fail("should not exec"))
    assert runner.invoke(cli.app, ["query", "--port", "6099", "select 1"]).exit_code == 0
    assert rec.args[0] == "select 1"


def test_export_without_an_expression_is_refused(monkeypatch):
    """A session has no single result to write, so --export would be silently
    ignored - refused instead, before qcon takes the terminal."""
    errors = _error_log(monkeypatch)
    monkeypatch.setattr(query_cli.os, "execvp", lambda f, a: pytest.fail("should not exec"))
    result = runner.invoke(cli.app, ["query", "--port", "6099", "--export", "out.csv"])
    assert result.exit_code == 1
    assert any("--export needs an expression" in m for m in errors.messages), errors.messages


# ------------------------------------------------- query PROC (by name)


def _conn(monkeypatch, *, running=("rdb1",), ports=None):
    """Patch what query PROC reads - the port map and the up/down check - and
    capture the exec instead of replacing the test process."""
    seen: dict[str, Any] = {}
    ports = ports if ports is not None else {"rdb1": "6052", "hdb1": "6053"}
    monkeypatch.setattr(
        query_cli.listing,
        "configured_ports",
        lambda paths, base_port: seen.update(base=base_port) or ports,
    )
    if isinstance(running, Exception):

        def refuse(paths, base_port):
            raise running

        monkeypatch.setattr(query_cli.alive, "running", refuse)
    else:
        monkeypatch.setattr(query_cli.alive, "running", lambda paths, base_port: set(running))
    fake_which(monkeypatch, {"rlwrap": "/usr/bin/rlwrap", "qcon": "/usr/bin/qcon"})
    monkeypatch.setattr(query_cli.os, "execvp", lambda f, a: seen.update(argv=a))
    return seen


def test_query_proc_opens_qcon_on_the_named_process_port(monkeypatch):
    seen = _conn(monkeypatch)
    result = runner.invoke(cli.app, ["query", "rdb1"])
    assert result.exit_code == 0, result.output
    assert seen["argv"] == ["rlwrap", "qcon", "localhost:6052:admin:admin"]


def test_query_proc_resolves_the_port_at_the_stacks_base_port(monkeypatch):
    seen = _conn(monkeypatch)
    runner.invoke(cli.app, ["query", "rdb1", "--base-port", "7000", "--user", "u"])
    assert seen["base"] == 7000
    assert seen["argv"][-1] == "localhost:6052:u:admin"


def test_query_proc_refuses_an_unknown_process_by_name(monkeypatch):
    errors = _error_log(monkeypatch)
    seen = _conn(monkeypatch)
    assert runner.invoke(cli.app, ["query", "nope1", "1+1"]).exit_code == 1
    assert "argv" not in seen
    assert any("no process 'nope1' in this runtime" in m for m in errors.messages), errors.messages


def test_query_proc_refuses_a_stopped_process_and_says_how_to_start_it(monkeypatch):
    """qcon's own refusal reads the same as a wrong port; this names the cause."""
    errors = _error_log(monkeypatch)
    seen = _conn(monkeypatch, running=())
    assert runner.invoke(cli.app, ["query", "hdb1"]).exit_code == 1
    assert "argv" not in seen
    assert any("uqs start hdb1" in m for m in errors.messages), errors.messages


def test_query_proc_still_connects_when_it_cannot_tell_what_is_running(monkeypatch):
    """The up/down check is advisory; qcon says for itself if nothing listens."""
    seen = _conn(monkeypatch, running=UqsError("ps failed (1): no such process"))
    assert runner.invoke(cli.app, ["query", "rdb1"]).exit_code == 0
    assert seen["argv"][-1] == "localhost:6052:admin:admin"


def _ports_raise(monkeypatch, exc: Exception) -> None:
    def refuse(paths, base_port=None):
        raise exc

    monkeypatch.setattr(listing, "configured_ports", refuse)


def test_a_missing_registry_means_no_word_names_a_process(monkeypatch):
    """No vendored process.csv: the word is an expression for the gateway."""
    _ports_raise(
        monkeypatch, FileNotFoundError("lib/torq-finance-starter-pack/appconfig/process.csv")
    )
    assert shared._known_procs() == set()


def test_an_unexpected_error_reading_the_registry_propagates(monkeypatch):
    """A bug is not "no registry": swallowed, it turned `uqs query WORD` into a
    gateway query for the q expression WORD instead of an error (#1759)."""
    _ports_raise(monkeypatch, TypeError("q_impl() got an unexpected keyword argument"))
    with pytest.raises(TypeError, match="unexpected keyword"):
        shared._known_procs()
    result = runner.invoke(cli.app, ["query", "rdb1"])
    assert isinstance(result.exception, TypeError), result.output


def test_a_refused_registry_is_refused_not_read_as_empty(monkeypatch):
    errors = _error_log(monkeypatch)
    _ports_raise(monkeypatch, UqsError("process_overrides.csv sets rdb1.nope"))
    assert runner.invoke(cli.app, ["query", "rdb1"]).exit_code == 1
    assert any("rdb1.nope" in m for m in errors.messages), errors.messages


def test_query_proc_without_qcon_installed_says_what_still_works(monkeypatch):
    errors = _error_log(monkeypatch)
    _conn(monkeypatch)
    fake_which(monkeypatch)
    assert runner.invoke(cli.app, ["query", "rdb1"]).exit_code == 1
    assert any("not on PATH" in m for m in errors.messages), errors.messages


def test_query_refuses_both_proc_and_port(monkeypatch):
    """Both at once is ambiguous: which one did they mean?"""
    errors = _error_log(monkeypatch)
    monkeypatch.setattr(runtime, "query", lambda *a, **k: pytest.fail("should not query"))
    argv = ["query", "rdb1", "select 1", "--port", "6052"]
    assert runner.invoke(cli.app, argv).exit_code == 2
    assert any("PROC or --port N" in m for m in errors.messages), errors.messages


def test_query_with_neither_asks_the_gateway_through_syncexec(monkeypatch):
    seen = _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    rec = _patch(monkeypatch, runtime, "query", result="42")
    result = runner.invoke(cli.app, ["query", "1+1", "--render", "kola"])
    assert result.exit_code == 0, result.output
    # --render kola reads the data, so the join also carries what kola cannot decode
    routed = stack_gateway.expression("1+1", carry=True, lite=True)
    assert routed.startswith('.gw.syncexecj["1+1";`rdb`hdb;')
    assert rec.args[:2] == (routed, 6057)
    assert "base" in seen, "the port came from the stack's own map"


def test_a_select_on_the_gateway_is_routed_to_rdb_and_hdb(monkeypatch):
    _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    rec = _patch(monkeypatch, runtime, "query", result="42")
    result = runner.invoke(cli.app, ["query", "select count i by sym from trade"])
    assert result.exit_code == 0, result.output
    assert rec.args[0].startswith('.gw.syncexecj["select count i by sym from trade";`rdb`hdb;')


def test_servers_names_where_the_gateway_routes(monkeypatch):
    _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    rec = _patch(monkeypatch, runtime, "query", result="42")
    argv = ["query", "exec max px from quote", "--servers", "hdb"]
    assert runner.invoke(cli.app, argv).exit_code == 0
    assert rec.args[0].startswith('.gw.syncexecj["exec max px from quote";`hdb;')


def test_a_routed_query_is_laid_out_by_the_gateway_not_wrapped_again(monkeypatch):
    """`.gw.syncexec` replies with -30!, which skips anything wrapped around
    the call - so wrapping it in .Q.s printed kola's Python objects. The
    layout rides in the join function, and runtime.query must not wrap too."""
    monkeypatch.delenv(stack_render.RENDER_ENV, raising=False)
    monkeypatch.setattr(stack_render, "console_size", lambda: (40, 120))
    _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    rec = _patch(monkeypatch, runtime, "query", result=b"`s#`quote`trade\n")
    result = runner.invoke(cli.app, ["query", "tables[]"])
    assert result.exit_code == 0, result.output
    assert rec.kwargs["render"] is None
    assert 'system"c 40 120"' in rec.args[0] and f".Q.s {stack_gateway.JOIN} x" in rec.args[0]
    assert result.output == "`s#`quote`trade\n"


def test_raw_sends_to_the_gateway_as_typed(monkeypatch):
    _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    rec = _patch(monkeypatch, runtime, "query", result="42")
    assert runner.invoke(cli.app, ["query", "tables[]", "--no-gateway"]).exit_code == 0
    assert rec.args[0] == "tables[]"


def test_a_select_on_another_process_is_sent_as_typed(monkeypatch):
    _conn(monkeypatch)
    rec = _patch(monkeypatch, runtime, "query", result="42")
    assert runner.invoke(cli.app, ["query", "rdb1", "select from trade"]).exit_code == 0
    assert rec.args[0] == "select from trade"


@pytest.mark.parametrize("argv", [["--servers", "rdb;exit 0"], []])
def test_a_refused_expression_never_reaches_the_gateway(monkeypatch, argv):
    """Bad --servers, or an in-place delete that would change live data."""
    _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    monkeypatch.setattr(runtime, "query", lambda *a, **k: pytest.fail("should not query"))
    expr = "select from trade" if argv else "delete from `trade"
    assert runner.invoke(cli.app, ["query", expr, *argv]).exit_code == 1


def test_query_with_nothing_at_all_opens_the_routing_session_on_the_gateway(monkeypatch):
    _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    seen = {}

    def session(host, port, user, passwd, *, show, fail, servers, render, **_k):
        seen.update(port=port, servers=servers)
        return 0

    monkeypatch.setattr(query_cli.stack_gateway, "query_session", session)
    assert runner.invoke(cli.app, ["query"]).exit_code == 0
    assert seen == {"port": 6057, "servers": "rdb hdb"}


# ------------------------------------------------ query --render (q or kola)


def test_by_default_q_prints_the_result_and_it_is_shown_verbatim(monkeypatch):
    monkeypatch.delenv(stack_render.RENDER_ENV, raising=False)
    monkeypatch.setattr(stack_render, "console_size", lambda: (40, 120))
    rec = _patch(monkeypatch, runtime, "query", result="sym  | x\n-----| -\n[EUR]| 1\n")
    result = runner.invoke(cli.app, ["query", "select from t", "--port", "6052"])
    assert result.exit_code == 0, result.output
    assert rec.kwargs["render"] == (40, 120)
    assert result.output == "sym  | x\n-----| -\n[EUR]| 1\n", "no markup, no extra line"


@pytest.mark.parametrize(
    ("argv", "env"),
    [(["--render", "kola"], {}), ([], {"UQS_QUERY_RENDER": "kola"}), (["--export", "x.csv"], {})],
)
def test_kola_or_an_export_gets_the_python_objects(monkeypatch, argv, env):
    """--export needs the data itself, whichever renderer was chosen."""
    for name, value in env.items():
        monkeypatch.setenv(name, value)
    monkeypatch.setattr(query_cli, "_export", lambda result, path: None)
    rec = _patch(monkeypatch, runtime, "query", result=42)
    result = runner.invoke(cli.app, ["query", "1+1", "--port", "6052", *argv])
    assert result.exit_code == 0, result.output
    assert rec.kwargs["render"] is None


def test_an_unknown_renderer_is_refused_before_anything_connects(monkeypatch):
    monkeypatch.setattr(runtime, "query", lambda *a, **k: pytest.fail("should not query"))
    argv = ["query", "1+1", "--port", "6052", "--render", "python"]
    assert runner.invoke(cli.app, argv).exit_code == 2  # a usage error: --render is a choice


@pytest.mark.parametrize(("argv", "rendered"), [([], True), (["--render", "kola"], False)])
def test_the_gateway_session_renders_as_chosen(monkeypatch, argv, rendered):
    monkeypatch.delenv(stack_render.RENDER_ENV, raising=False)
    _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    seen = {}
    monkeypatch.setattr(
        query_cli.stack_gateway, "query_session", lambda *a, **k: seen.update(k) or 0
    )
    assert runner.invoke(cli.app, ["query", *argv]).exit_code == 0
    assert (seen["render"] is stack_render.console_size) is rendered


def test_the_kola_session_prints_answers_as_sent(monkeypatch):
    """A string answer is not Rich markup: "[red]" stays, "a[/b]" does not
    fail the line, as on the one-shot path."""
    monkeypatch.delenv(stack_render.RENDER_ENV, raising=False)
    _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    seen = {}
    monkeypatch.setattr(
        query_cli.stack_gateway, "query_session", lambda *a, **k: seen.update(k) or 0
    )
    assert runner.invoke(cli.app, ["query", "--render", "kola"]).exit_code == 0
    with query_cli.console.capture() as out:
        seen["show"]("order [red] filled, path a[/b]")
    assert out.get().strip() == "order [red] filled, path a[/b]"


def test_raw_with_nothing_opens_plain_qcon_on_the_gateway(monkeypatch):
    seen = _conn(monkeypatch, running=("gateway1",), ports={"gateway1": "6057"})
    monkeypatch.setattr(
        query_cli.stack_gateway, "query_session", lambda *a, **k: pytest.fail("not the session")
    )
    assert runner.invoke(cli.app, ["query", "--no-gateway"]).exit_code == 0
    assert any("6057" in part for part in seen["argv"])


@pytest.mark.parametrize("expr", [[], ["count trade"]])
def test_query_proc_refuses_another_host(monkeypatch, expr):
    """PROC reads THIS machine's registry and process list. Pointed at
    another host it refused a process that was up there, or queried it on a
    port and up/down state read here (#504)."""
    errors = _error_log(monkeypatch)
    seen = _conn(monkeypatch)
    monkeypatch.setattr(runtime, "query", lambda *a, **k: pytest.fail("should not query"))
    argv = ["query", "rdb1", *expr, "--host", "box2"]
    assert runner.invoke(cli.app, argv).exit_code == 1
    assert "argv" not in seen
    assert any("give --port for another host" in m for m in errors.messages), errors.messages


def test_query_port_still_reaches_another_host(monkeypatch):
    rec = _patch(monkeypatch, runtime, "query", result="42")
    result = runner.invoke(cli.app, ["query", "1+1", "--port", "6052", "--host", "box2"])
    assert result.exit_code == 0, result.output
    assert rec.kwargs["host"] == "box2"


def test_query_proc_runs_an_expression_on_the_named_process(monkeypatch):
    _conn(monkeypatch)
    rec = _patch(monkeypatch, runtime, "query", result="42")
    result = runner.invoke(cli.app, ["query", "rdb1", "count trade"])
    assert result.exit_code == 0, result.output
    assert rec.args[:2] == ("count trade", 6052)


# ------------------------------------------------------------ start --profile


def test_a_profile_expands_to_its_resolved_process_list(monkeypatch):
    """torq.sh is handed process NAMES, so a profile needs no process.csv
    change and no startwithall edit - it resolves in the CLI."""
    from uqs.model import profiles

    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "--profile", "arbitrage"])
    assert result.exit_code == 0
    passed = rec.args[1].split()
    assert set(passed) == set(profiles.resolve(["arbitrage"]))
    assert "stp1" in passed, "the plant must be started with the jobs"
    assert "crossarb1" in passed and "superbook1" in passed, "the chain is resolved"


def test_a_profile_over_the_cap_is_refused_rather_than_warned(monkeypatch):
    """The asymmetry with a positional start: a profile is a set this tree
    named, so one that cannot run is reported here rather than discovered when
    the plant resets a handle and the process wedges while reporting `up`."""
    monkeypatch.setattr("uqs.model.profiles.q_impl", lambda env=None: "kdbx")
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "--profile", "fx,arbitrage"])
    assert result.exit_code != 0
    assert not rec.calls, "nothing may be started when the set cannot run"


def test_an_unknown_profile_starts_nothing(monkeypatch):
    """That the refusal NAMES the known profiles is asserted where the message
    is built, in test_profiles.py - `_die` logs through loguru, which the CLI
    runner does not capture."""
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "--profile", "nope"])
    assert result.exit_code != 0
    assert not rec.calls


def test_names_given_with_a_profile_are_added_to_it(monkeypatch):
    """`--profile essential vectorize1`: the profile's members, infrastructure
    first, then the names - one of which the profile already starts, so it is
    not started twice."""
    from uqs.model import profiles

    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(
        cli.app, ["start", "--profile", "essential", "vectorize1", "rdb1", "vectorize1"]
    )
    assert result.exit_code == 0, result.output
    passed = rec.args[1].split()
    assert passed == [*profiles.resolve(["essential"]), "vectorize1"]


def test_an_unknown_name_beside_a_profile_starts_nothing(monkeypatch, _known_procs):
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "--profile", "essential", "no_such_proc1"])
    assert result.exit_code != 0
    assert not rec.calls


def test_all_beside_a_profile_is_refused(monkeypatch):
    """`all` is torq.sh's selector for every startwithall=1 row, not a process
    a profile can be widened by."""
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "--profile", "essential", "all"])
    assert result.exit_code != 0
    assert not rec.calls


def test_a_profile_that_fits_plus_names_that_do_not_is_refused(monkeypatch):
    """The budget is the combined set's: fx fits on its own, and the arbitrage
    chain's subscribers named beside it take it past the cap."""
    from uqs.model import profiles

    monkeypatch.setattr("uqs.model.profiles.q_impl", lambda env=None: "kdbx")
    assert profiles.over_budget(["fx"]) is None, "the premise: fx alone fits"
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(
        cli.app, ["start", "--profile", "fx", "superbook1", "arbitrage1", "crossarb1"]
    )
    assert result.exit_code != 0
    assert not rec.calls, "nothing may be started when the combined set cannot run"


def test_up_takes_a_profile_and_names_too(monkeypatch):
    from uqs.model import profiles

    result, start, _, follow = _up(
        monkeypatch, ["--profile", "essential", "vectorize1"], already=set()
    )
    assert result.exit_code == 0, result.output
    wanted = [*profiles.resolve(["essential"]), "vectorize1"]
    assert start.args[1].split() == wanted
    assert follow["procnames"] == wanted, "it follows the names it added as well"


def test_a_positional_start_over_the_cap_still_only_warns(monkeypatch):
    """Unchanged on purpose: an operator naming processes is making their own
    call, and several orderings that exceed the cap briefly are legitimate."""
    rec = _patch(monkeypatch, runtime, "start", result=Completed())
    names = " ".join(f"p{i}" for i in range(LICENCE_CONNECTION_LIMIT + 3))
    result = runner.invoke(cli.app, ["start", names])
    assert result.exit_code == 0, "a positional start is never blocked"
    assert rec.calls, "it was started"


def test_on_peachq_a_big_start_does_not_warn_and_profiles_have_no_cap(monkeypatch):
    """PeachQ has no connection licence: past sixteen is what it is for."""
    monkeypatch.setattr("uqs.model.profiles.q_impl", lambda env=None: "peachq")
    over = {f"p{i}" for i in range(LICENCE_CONNECTION_LIMIT + 5)}
    _patch(monkeypatch, alive, "running", result=over)
    _patch(monkeypatch, runtime, "start", result=Completed())
    result = runner.invoke(cli.app, ["start", "rdb1"])
    assert result.exit_code == 0
    assert "past the" not in result.stdout
    assert "no cap" in runner.invoke(cli.app, ["profile", "list"]).output


def test_list_profiles_shows_the_slot_count(monkeypatch):
    monkeypatch.setattr("uqs.model.profiles.q_impl", lambda env=None: "kdbx")
    result = runner.invoke(cli.app, ["profile", "list"])
    assert result.exit_code == 0
    assert "arbitrage" in result.output
    assert "allowance" in result.output and "14" in result.output, (
        "the budget is the column that matters"
    )


# ---------------------------------------------------------------- runtimes


def _refusals(monkeypatch, module: ModuleType) -> list[str]:
    """Record what `module`'s _die is handed, and exit as it would."""
    said: list[str] = []

    def die(exc):
        said.append(str(exc))
        raise typer.Exit(code=1)

    monkeypatch.setattr(module, "_die", die)
    return said


@pytest.mark.parametrize("command", sorted(pipelines.pipelines_only()))
def test_the_torq_runtime_refuses_the_commands_only_uqf_has(monkeypatch, command):
    monkeypatch.setenv("UQS_RUNTIME", "uqf")  # restored afterwards: --runtime sets it
    said = _refusals(monkeypatch, shared)
    result = runner.invoke(cli.app, ["--runtime", "torq", *command.split()])
    assert result.exit_code == 1
    assert said[0].startswith(f"`uqs {command}` ") and said[0].endswith("Use --runtime uqf")


def test_runtime_is_set_for_everything_the_command_then_builds(monkeypatch):
    monkeypatch.setenv("UQS_RUNTIME", "uqf")
    runner.invoke(cli.app, ["--runtime", "torq", "config", "field", "list"])
    assert os.environ["UQS_RUNTIME"] == "torq"


def test_an_unknown_runtime_is_refused(monkeypatch):
    monkeypatch.setenv("UQS_RUNTIME", "uqf")
    said = _refusals(monkeypatch, shared)
    assert runner.invoke(cli.app, ["--runtime", "pure", "config", "field", "list"]).exit_code == 1
    from uqs.runtimes import RUNTIMES

    names = ", ".join(RUNTIMES)
    assert said == [f"--runtime 'pure' is not a runtime - choose one of: {names}"]


def _on_torq(monkeypatch) -> list[str]:
    @dataclass
    class _TorqPaths(_Paths):
        runtime: str = "torq"

    monkeypatch.setattr(lifecycle, "_paths", _TorqPaths)
    monkeypatch.setattr(
        lifecycle.procs_model,
        "list_process_names",
        lambda _p: list(profiles.resolve(["essential"])),
    )
    return _refusals(monkeypatch, lifecycle)


def test_a_profile_the_torq_runtime_does_not_declare_is_refused_naming_its_own(monkeypatch):
    said = _on_torq(monkeypatch)
    assert runner.invoke(cli.app, ["start", "--profile", "fx"]).exit_code == 1
    assert said == [
        "no profile 'fx' in the torq runtime - `uqs profile list` names them "
        "(essential, feed, full), or --runtime uqf"
    ]


def test_a_name_beside_a_profile_that_the_runtime_lacks_is_refused(monkeypatch):
    said = _on_torq(monkeypatch)
    assert runner.invoke(cli.app, ["start", "--profile", "essential", "fxfeed1"]).exit_code == 1
    assert "needs fxfeed1, which the torq runtime does not have" in said[0]


def test_the_removal_commands_are_noun_first():
    """`uqs clean` and `uqs job checkpoint remove` (#1727): `uqs remove` was a
    verb with nouns under it, one level from `uqs job remove`."""
    assert runner.invoke(cli.app, ["clean", "--help"]).exit_code == 0
    assert runner.invoke(cli.app, ["job", "checkpoint", "remove", "--help"]).exit_code == 0
    assert runner.invoke(cli.app, ["clear-checkpoint"]).exit_code != 0
    assert " remove " not in runner.invoke(cli.app, ["--help"]).output


# ---------------------------------------------- which q the fleet runs (#518)


def _stand_in_q(tmp_path, answer: str):
    """An executable answering the identity probe as `answer`, as in
    test_interpreter.py, beside a manifest saying it is the pinned build -
    so a PeachQ one draws no warning."""
    q = tmp_path / f"q_{answer}"
    q.write_text(f"#!/bin/sh\necho '{answer}'\n")
    q.chmod(0o755)
    pin = json.loads((stack_paths.repo_root() / "scripts" / "peachq" / "pin.json").read_text())
    (tmp_path / "manifest.json").write_text(json.dumps({"commit": pin["commit"]}))
    return q


@pytest.mark.parametrize(
    ("answer", "budget"), [("kdbx", "16 connections"), ("peachq", "no connection cap")]
)
def test_summary_says_which_q_runs_the_fleet(monkeypatch, tmp_path, answer, budget):
    """Which q that is, the binary says: QCMD alone (#1753)."""
    _summary_ok(monkeypatch)
    q = _stand_in_q(tmp_path, answer)
    monkeypatch.setenv("QCMD", str(q))
    monkeypatch.delenv("UQS_LICENCE_CONNECTIONS", raising=False)
    result = runner.invoke(cli.app, ["status"])
    assert result.exit_code == 0, result.output
    # Rich wraps the long temporary path mid-word, so compare with every
    # whitespace character removed.
    flat = "".join(result.output.split())
    assert "".join(f"interpreter: {answer} ({q}) - {budget}".split()) in flat
    assert "warning:" not in result.output


def test_summary_warns_on_a_q_that_will_not_say_and_still_prints(monkeypatch, tmp_path):
    _summary_ok(monkeypatch)
    q = _stand_in_q(tmp_path, "banner")
    monkeypatch.setenv("QCMD", str(q))
    result = runner.invoke(cli.app, ["status"])
    assert result.exit_code == 0, "a reading command reports a problem, it does not refuse"
    flat = "".join(result.output.split())
    assert "".join(f"warning: could not ask {q}: could not tell which q".split()) in flat


def test_summary_with_no_q_reports_not_runnable(monkeypatch, tmp_path):
    _summary_ok(monkeypatch)
    monkeypatch.setenv("QCMD", str(tmp_path / "no-such-q"))
    result = runner.invoke(cli.app, ["status"])
    assert result.exit_code == 0, result.output
    assert "not runnable" in result.output


def test_list_env_shows_what_the_binary_says_it_is(monkeypatch, tmp_path):
    q = _stand_in_q(tmp_path, "peachq")
    monkeypatch.setenv("QCMD", str(q))
    rows = {
        r["name"]: r["value"]
        for r in listing._list_env(stack_paths.paths_for_root(stack_paths.repo_root()), 6050)
    }
    assert rows["q_impl (binary)"] == "peachq"


def test_list_env_says_not_runnable_without_a_q(monkeypatch, tmp_path):
    monkeypatch.setenv("QCMD", str(tmp_path / "no-such-q"))
    rows = {
        r["name"]: r["value"]
        for r in listing._list_env(stack_paths.paths_for_root(stack_paths.repo_root()), 6050)
    }
    assert rows["q_impl (binary)"] == "not runnable"


def test_list_env_reports_a_peachq_it_cannot_get_instead_of_dying(monkeypatch, tmp_path):
    """`config env` only reads: no PeachQ to be had is a problem, not a refusal (hunt 1223)."""
    from uqs.paths import UqsError
    from uqs.stack import env as stack_env

    def refuse(*args, **kwargs):
        raise UqsError("no PeachQ: PeachQ is not cached")

    monkeypatch.setattr(stack_env, "peachq_binary", refuse)
    monkeypatch.delenv("QCMD", raising=False)
    root = stack_paths.repo_root()
    rows = {
        r["name"]: r["value"]
        for r in listing._list_env(stack_paths.paths_for_root(root, "peachq"), 6050)
    }
    assert rows["q_impl (binary)"] == "not runnable"


# ------------------------------------------------------------ summary --sort


def _order(output: str, names: list[str]) -> list[str]:
    """`names` in the order they appear in `output`."""
    return sorted(names, key=output.index)


_SORTABLE = [
    _row(Process="tap1", Port="6100", Status="down"),
    _row(Process="rdb1", Port="659", Status="up"),
    _row(Process="hdb1", Port="6052", Status="up"),
]


def test_summary_sorts_a_numeric_column_numerically(monkeypatch):
    # As text "6100" < "659"; numerically 659 < 6052 < 6100.
    _summary_ok(monkeypatch, rows=[dict(r) for r in _SORTABLE])
    result = runner.invoke(cli.app, ["status", "--columns", "Process,Port", "--sort", "port"])
    assert result.exit_code == 0, result.output
    assert _order(result.output, ["tap1", "rdb1", "hdb1"]) == ["rdb1", "hdb1", "tap1"]


def test_summary_reverse_sorts_descending(monkeypatch):
    _summary_ok(monkeypatch, rows=[dict(r) for r in _SORTABLE])
    argv = ["status", "--columns", "Process,Port", "--sort", "Port", "--reverse"]
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 0, result.output
    assert _order(result.output, ["tap1", "rdb1", "hdb1"]) == ["tap1", "hdb1", "rdb1"]


def test_summary_without_sort_keeps_the_listing_order(monkeypatch):
    _summary_ok(monkeypatch, rows=[dict(r) for r in _SORTABLE])
    result = runner.invoke(cli.app, ["status", "--columns", "Process,Port"])
    assert _order(result.output, ["tap1", "rdb1", "hdb1"]) == ["tap1", "rdb1", "hdb1"]


def test_summary_sorts_by_a_column_it_does_not_show(monkeypatch):
    """`--sort Inputs` with Inputs left out of --columns: the graph is still
    gathered, or every row would sort on a missing cell."""
    _summary_ok(monkeypatch, rows=[dict(r) for r in _SORTABLE])
    inputs = {"tap1": "trades", "rdb1": "quotes", "hdb1": "fills"}

    def attach(rows):
        for row in rows:
            row["Inputs"] = inputs[row["Process"]]

    monkeypatch.setattr(summary_table, "attach_graph_columns", attach)
    result = runner.invoke(cli.app, ["status", "--columns", "Process,Port", "--sort", "inputs"])
    assert result.exit_code == 0, result.output
    assert _order(result.output, ["tap1", "rdb1", "hdb1"]) == ["hdb1", "rdb1", "tap1"]
    assert "Inputs" not in result.output, "sorted on, not displayed"


@pytest.mark.parametrize(
    ("argv", "every"), [([], 2.0), (["--every", "5"], 5.0), (["--every", "0"], None)]
)
def test_summary_interactive_re_reads_the_fleet_on_a_timer(monkeypatch, argv, every):
    """-i re-reads every 2s by default; --every changes it and 0 turns it off."""
    _summary_ok(monkeypatch, rows=[dict(r) for r in _SORTABLE])
    shown = _browsed(monkeypatch)
    result = runner.invoke(cli.app, ["status", "-i", *argv])
    assert result.exit_code == 0, result.output
    (browsed,) = shown
    assert browsed["every"] == every
    assert "Process" in [str(c.header) for c in browsed["refresh"]().columns]


def test_summary_refuses_an_unknown_sort_column_before_doing_any_work(monkeypatch):
    _patch(monkeypatch, runtime, "summary", raises=AssertionError("must not run"))
    said = []

    def die(exc):
        # _die logs through loguru, not to the runner's output - record it.
        said.append(exc)
        raise typer.Exit(code=1)

    monkeypatch.setattr(summary_columns, "_die", die)
    result = runner.invoke(cli.app, ["status", "--sort", "nope"])
    assert result.exit_code == 1
    assert len(said) == 1 and str(said[0]).startswith("cannot sort by 'nope'")
    assert isinstance(said[0], UqsUsageError), "a command line wrong as given (#2523)"
    assert "Process" in str(said[0]), "the error names the columns that exist"


# ------------------------------------------- #3248: launch flags and dry runs


def test_start_profile_json_prints_one_document(monkeypatch):
    """#3248 CLIB-5: the profile's summary line went to stdout ahead of the JSON."""
    from uqs.stack import start_lines

    monkeypatch.setattr(
        lifecycle.start_policy, "resolve_profiles", lambda *a, **kw: (("rdb1",), "profile fx")
    )
    monkeypatch.setattr(start_lines, "plan", lambda *a, **kw: [])
    result = runner.invoke(cli.app, ["start", "--profile", "fx", "--dry-run", "--json"])
    assert result.exit_code == 0, result.output
    assert json.loads(result.stdout)["dry_run"] is True
    assert "plant slots" not in result.stdout


@pytest.mark.parametrize("verb", ["start", "restart"])
def test_grace_is_refused_with_follow_rather_than_ignored(monkeypatch, log_text, verb):
    """#3248 CLIB-19: --follow never waited on --grace, and took it without a word."""
    rec = _patch(monkeypatch, runtime, verb, result=Completed())
    result = runner.invoke(cli.app, [verb, "rdb1", "-f", "--grace", "5"])
    assert result.exit_code == 2, result.output
    assert "--grace does not apply with --follow" in log_text()
    assert rec.calls == []


def test_a_stop_dry_run_with_nothing_running_does_not_say_run_it_again(monkeypatch):
    """ERRMSG3-6: "would stop: " with nothing after it, then "Run it again"."""
    _stack_running(monkeypatch, rdb1=[])
    result = runner.invoke(cli.app, ["stop", "rdb1", "--dry-run"])
    assert result.exit_code == 0, result.output
    assert "would stop: nothing - none of it is running" in result.output
    assert "Run it again" not in result.output


def test_restart_dry_run_names_only_what_is_running(monkeypatch):
    """#3248 CLIB-16: what a restart would stop listed a process that is down."""
    _stack_running(monkeypatch, rdb1=[4242], stp1=[])
    _patch(monkeypatch, runtime, "print_procs", result=Completed(stdout="line\n"))
    result = runner.invoke(cli.app, ["restart", "rdb1", "stp1", "--dry-run"])
    assert result.exit_code == 0, result.output
    assert "would stop: rdb1\n" in result.output


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (["schema", "--tunnel", "uat", "--host", "h2"], "give --tunnel or --host, not both"),
        (
            ["job", "backfill", "demo_deals_backfill", "--dry-run", "--mode", "plan"],
            "--dry-run is a mode of its own",
        ),
    ],
)
def test_a_usage_refusal_exits_two(monkeypatch, log_text, argv, message):
    """#3248 CLIB-14: these refused the command line with 1, where every other does 2."""
    for verb in ("start", "restart"):
        _patch(monkeypatch, runtime, verb, result=Completed())
    result = runner.invoke(cli.app, argv)
    assert result.exit_code == 2, result.output
    assert message in log_text()


def test_crypto_fills_start_with_two_symbols_is_a_usage_error(monkeypatch):
    _patch(monkeypatch, crypto, "start_crypto_fills_recorder", result=1)
    argv = ["connector", "start", "crypto-fills", "--symbols", "ETH-USDT,BTC-USDT"]
    assert runner.invoke(cli.app, argv).exit_code == 2


@pytest.mark.parametrize(
    ("flag", "said"), [("--symbols", "names 0 symbols"), ("--oms-socket-path", "is blank")]
)
def test_crypto_fills_start_refuses_a_blank_symbol_or_socket(monkeypatch, log_text, flag, said):
    _patch(monkeypatch, crypto, "start_crypto_fills_recorder", result=1)
    result = runner.invoke(cli.app, ["connector", "start", "crypto-fills", flag, " "])  # U9
    assert result.exit_code != 0
    assert said in log_text()


def test_clean_refuses_a_pattern_that_matches_every_path_and_says_when_it_takes_the_hdb(
    data_dir, terminal, log_text
):
    """A hunt: `--match ''` matched every path and deleted the HDB with the rest; so does `|`,
    which is `--match "$A|$B"` with both unset."""
    for every in ("", "  ", "|", "^", "x*", "(?:)", "2026|", "^(?!hdb)"):
        result = runner.invoke(cli.app, ["clean", "--match", every, "--yes"])
        assert result.exit_code == 1, every
        assert "matches the empty path" in log_text(), every
        assert (data_dir / "hdb" / "2026.09.01" / "trade").exists()
    result = runner.invoke(cli.app, ["clean", "--match", "."], input="n\n")
    assert "EVERYTHING in the data directory, the HDB included" in result.output
    result = runner.invoke(cli.app, ["clean", "--match", "^hdb$"], input="n\n")
    assert "the HDB's data among it" in result.output
    assert (data_dir / "hdb").exists()
    for gone in (data_dir / "hdb" / "2026.09.01" / "trade", data_dir / "hdb" / "2026.09.01"):
        gone.unlink() if gone.is_file() else gone.rmdir()
    (data_dir / "hdb").rmdir()
    result = runner.invoke(cli.app, ["clean"], input="n\n")
    assert "EVERYTHING in the data directory" in result.output
    assert "HDB" not in result.output, "a data directory with no HDB does not mention one"
