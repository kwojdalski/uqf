"""uqs-mcp's tool calls as a client makes them (#3352): every parameter says
what it does, a DURATION takes a JSON number, a multi-line refusal arrives
whole, and a call the client gives up on, or that outruns its limit, stops its
child. The child is `sleep` standing in for a `uqs` command that hangs: no
stack is started."""

from __future__ import annotations

import asyncio
import contextlib
import os
import signal
import subprocess
import sys
import time
from types import SimpleNamespace
from typing import Any

import pytest
from fastmcp import Client
from mcp_support import call, refused, tools

from uqs import mcp, mcp_child, mcp_server
from uqs.paths import UqsError

TOOLS = {t.name: t for t in tools()}


# -------------------------------------------------- what a parameter says


def test_every_parameter_carries_a_description():
    """None of the 748 did: a client guessed what `fixture` or `slice` meant."""
    bare = {
        (name, param)
        for name, t in TOOLS.items()
        for param, schema in t.input_schema["properties"].items()
        if not schema.get("description", "").strip()
    }
    assert not bare, f"(tool, parameter with no description): {sorted(bare)[:20]}"


def test_a_parameters_description_is_its_cli_options_help():
    path = mcp.MIRRORS["uqs_deploy_push"]
    option = mcp.parameters(path, mcp.cli_command(path))["fixture"]
    schema = TOOLS["uqs_deploy_push"].input_schema["properties"]["fixture"]
    assert schema["description"] == option.help.strip()
    runtime = TOOLS["uqs_status"].input_schema["properties"]["runtime"]["description"]
    assert runtime.startswith("Which stack to build and run")


# ----------------------------------------------------- a DURATION's number


@pytest.fixture
def ran(monkeypatch):
    """Record the command line each call runs, and answer with `{}`."""
    seen: list[list[str]] = []

    def run(argv):
        seen.append(argv)
        return mcp_server.Ran(0, "{}", "")

    monkeypatch.setattr(mcp_server, "RUN", run)
    return seen


@pytest.mark.parametrize(
    ("last", "sent"),
    [(3600, "3600"), (1.5, "1.5"), ("5m", "5m"), (1e-7, "0.0000001"), (1e17, "100000000000000000")],
)
def test_a_duration_takes_a_json_number_or_its_text(ran, last, sent):
    """`last=3600` was refused as not a string, though a bare number is the
    grammar's own form (UQSMISC-16 fixed only the float types)."""
    assert not call("uqs_activity_list", last=last).is_error
    assert ran[0][ran[0].index("--last") + 1] == sent
    schema = TOOLS["uqs_status"].input_schema["properties"]["timeout"]
    assert {"integer", "number"} <= {s.get("type") for s in schema["anyOf"]}


def test_a_case_insensitive_choice_takes_the_clis_spellings(ran):
    """`logs --level info` runs; the tool refused level="info"."""
    assert not call("uqs_logs", level="info").is_error
    assert ran[0][ran[0].index("--level") + 1] == "info"


def test_an_option_an_environment_variable_fills_is_not_required(ran):
    """--odbc-home is required but read from $UQS_ODBC_HOME: the CLI runs without it."""
    assert not call("uqs_setup_odbc_status").is_error
    assert "--odbc-home" not in ran[0]


def test_an_outcome_exit_without_json_is_an_answer(monkeypatch, tmp_path):
    """A `job run --once` preset with no work (6) was an error through uqs_cron_run."""
    from uqs.cron import entries

    monkeypatch.setenv("UQS_DATA_ROOT", str(tmp_path))
    monkeypatch.delenv("UQS_ATTACH_DIR", raising=False)
    entries.save({"e1": entries.entry("e1", "0 6 * * *", "job list")})
    monkeypatch.setattr(mcp_server, "RUN", lambda _a: mcp_server.Ran(6, "nothing to do\n", ""))
    result = call("uqs_cron_run", entry="e1")
    assert not result.is_error
    assert result.structured_content == {"output": "nothing to do", "exit_code": 6}


def test_the_server_leaves_the_env_files_to_each_child(monkeypatch, tmp_path):
    """Loaded once at start, an edited .env never reached a tool until a restart."""
    (tmp_path / ".env").write_text("UQS_TEST_FROM_DOTENV=1\n")
    monkeypatch.setattr("uqs.stack.envfiles.repo_root", lambda: tmp_path)
    monkeypatch.setattr(mcp.mcp, "run", lambda: None)
    monkeypatch.delenv("UQS_TEST_FROM_DOTENV", raising=False)
    mcp.main()
    assert "UQS_TEST_FROM_DOTENV" not in os.environ


# --------------------------------------------------- a multi-line refusal


def test_a_multi_line_refusal_arrives_whole(monkeypatch):
    """Only the ERROR line's first line came back: the list it introduced, and
    the advice after it, were dropped."""
    said = (
        "INFO     | building\n"
        "ERROR    | these files would ship as tree content:\n"
        "  src/a.q: bundle x\n"
        "  src/b.q: bundle y\n"
        "Build from a checkout without them.\n"
        "INFO     | done\n"
    )
    monkeypatch.setattr(mcp_server, "RUN", lambda _a: mcp_server.Ran(1, "", said))
    assert refused(call("uqs_deploy_build")) == (
        "these files would ship as tree content:\n"
        "  src/a.q: bundle x\n"
        "  src/b.q: bundle y\n"
        "Build from a checkout without them."
    )


def test_a_one_line_refusal_is_unchanged(monkeypatch):
    monkeypatch.setattr(
        mcp_server, "RUN", lambda _a: mcp_server.Ran(1, "", "WARNING  | hm\nERROR    | it broke\n")
    )
    assert refused(call("uqs_deploy_build")) == "it broke"


# ---------------------------------------------- a call the client abandons


@pytest.fixture
def hung(monkeypatch) -> list[Any]:
    """The server's own runner, with `sleep 30` for the child: every child it starts."""
    started: list[Any] = []
    spawn = asyncio.create_subprocess_exec

    async def recorded(*_argv: str, **kwargs: Any) -> Any:
        child = await spawn("sleep", "30", **kwargs)
        started.append(child)
        return child

    monkeypatch.setattr(mcp_server, "RUN", mcp_server.run_child)
    monkeypatch.setattr(mcp_child.asyncio, "create_subprocess_exec", recorded)
    return started


def test_a_cancelled_call_stops_its_child(hung):
    """The child ran on after the client gave up, and the session could not
    close until it finished."""

    async def give_up() -> float:
        async with Client(mcp.mcp) as client:
            with pytest.raises(TimeoutError):
                await asyncio.wait_for(client.call_tool("uqs_runtime_list", {}), 1.0)
            for _ in range(50):
                if hung and hung[0].returncode is not None:
                    break
                await asyncio.sleep(0.1)
            opened = time.monotonic()
        return time.monotonic() - opened

    closed_in = asyncio.run(give_up())
    assert len(hung) == 1
    assert hung[0].returncode is not None, "the child outlived the call"
    assert closed_in < 5


def test_a_call_that_outruns_its_limit_is_refused_and_its_child_stopped(hung, monkeypatch):
    monkeypatch.setenv(mcp_child.TIMEOUT_ENV, "0.5")
    error = refused(call("uqs_runtime_list"))
    assert "did not finish within 0.5 s and was stopped" in error
    assert mcp_child.TIMEOUT_ENV in error
    assert hung[0].returncode is not None


@pytest.fixture
def child(monkeypatch):
    """run_child of a Python script for the child, with a 1000-byte cap and a 1 s grace."""
    monkeypatch.setattr(mcp_child, "MAX_OUTPUT", 1000)
    monkeypatch.setattr(mcp_child, "GRACE", 1.0)

    def run(code: str) -> tuple[Any, float]:
        argv = [sys.executable, "-c", code]
        monkeypatch.setattr(mcp_child, "child_argv", lambda _argv: argv)
        started = time.monotonic()
        try:
            return asyncio.run(mcp_child.run_child(["logs", "--lines", "9"])), started
        except UqsError as exc:
            return exc, started

    return run


LOUD = "import sys, time; sys.stdout.write('x' * 5000); sys.stdout.flush(); "


@pytest.mark.parametrize(
    "then",
    [
        "time.sleep(30)",
        # rolls back on SIGTERM past the grace, as uqs does: killed, and still answered
        "import signal; signal.signal(signal.SIGTERM, lambda *a: time.sleep(8)); time.sleep(30)",
    ],
)
def test_a_call_that_prints_past_the_cap_is_refused_promptly(child, then):
    """The cap raised with stdout undrained: wait() then held out for the pipes, the whole
    grace and, past it, for ever."""
    error, started = child(LOUD + then)
    assert isinstance(error, UqsError)
    assert "`uqs logs --lines 9` printed more than 1,000 bytes" in str(error)
    assert "ask for less" in str(error)
    assert time.monotonic() - started < 4


def test_a_long_log_on_stderr_keeps_its_tail_and_stops_nothing(child):
    ran, _ = child("import sys; sys.stderr.write('e' * 5000 + 'END'); print('ok')")
    assert ran.exit_code == 0 and ran.stdout == "ok\n"
    assert len(ran.stderr) == 1000 and ran.stderr.endswith("END")


@pytest.mark.parametrize("value", ["soon", "0", "-5", "inf", "nan"])
def test_a_limit_that_is_no_number_of_seconds_is_refused(hung, monkeypatch, value):
    monkeypatch.setenv(mcp_child.TIMEOUT_ENV, value)
    assert refused(call("uqs_runtime_list")) == (
        f"$UQS_MCP_TIMEOUT_SECONDS: {value!r} is not a number of seconds above zero"
    )
    assert not hung, "a child was started under a limit that is none"


def _alive(pid: int) -> bool:
    stat = subprocess.run(
        ["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True, check=False
    ).stdout.strip()
    return bool(stat) and not stat.startswith("Z")  # killed, its parent not yet told


@pytest.mark.parametrize("how", ["cancelled", "timeout"])
def test_stopping_a_call_leaves_the_stack_processes_the_child_started_and_stops_its_helpers(
    tmp_path, monkeypatch, how
):
    """torq.sh starts a stack's q processes in the child's process group. A cancelled
    `uqs_job_backfill` or `uqs_start` must not take them down ("Ctrl-C stops waiting, not the run"),
    while a helper the child started (an ssh, a q probe) is still stopped."""
    # the stack process runs a command of its own, as a q's `system` does
    stack_cmd = (
        "import subprocess, sys, time\n"
        "own = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
        f"open({str(tmp_path / 'own')!r}, 'w').write(f'{{own.pid}} ')\n"
        "time.sleep(60)\n"
    )
    stack_ident = ["-stackid", "26050", "-proctype", "q", "-procname", "demo_backfill"]
    script = (
        "import subprocess, sys, time\n"
        f"helper = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
        f"stack = subprocess.Popen([sys.executable, '-c', {stack_cmd!r}, *{stack_ident!r}])\n"
        f"open({str(tmp_path / 'pids')!r}, 'w').write(f'{{helper.pid}} {{stack.pid}}')\n"
        "time.sleep(60)\n"
    )
    monkeypatch.setattr(mcp_child, "child_argv", lambda _argv: [sys.executable, "-c", script])
    monkeypatch.setattr(mcp_child, "GRACE", 2.0)
    if how == "timeout":
        monkeypatch.setenv(mcp_child.TIMEOUT_ENV, "2")

    seen = ("pids", "own")

    async def go() -> None:
        task = asyncio.ensure_future(mcp_child.run_child(["job", "backfill", "w", "--wait"]))
        for _ in range(100):
            if all((tmp_path / n).exists() and " " in (tmp_path / n).read_text() for n in seen):
                break
            await asyncio.sleep(0.1)
        if how == "cancelled":
            await asyncio.sleep(0.5)
            task.cancel()
        try:
            await task
        except asyncio.CancelledError, UqsError:
            pass

    asyncio.run(go())
    helper, stack = (int(x) for x in (tmp_path / "pids").read_text().split())
    own = int((tmp_path / "own").read_text())
    try:
        time.sleep(0.3)
        assert not _alive(helper), "the helper outlived the call"
        assert _alive(stack), "the stack process was stopped with the call"
        assert _alive(own), "what the stack process runs itself was stopped"
    finally:
        for pid in (helper, stack, own):
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGKILL)


def test_a_process_of_another_user_in_the_group_does_not_end_the_stop(monkeypatch):
    """A site launcher through sudo puts one there: the stop raised and left the rest running."""
    signalled = []

    def kill(pid, sig):
        signalled.append(pid)
        if pid == 11:
            raise PermissionError

    monkeypatch.setattr(mcp_child, "_group", lambda _pgid: [(p, 1, "ssh") for p in (10, 11, 12)])
    monkeypatch.setattr(mcp_child.os, "kill", kill)
    mcp_child._signal_group(SimpleNamespace(pid=10), signal.SIGTERM)  # ty: ignore[invalid-argument-type]
    assert sorted(signalled) == [10, 11, 12]
