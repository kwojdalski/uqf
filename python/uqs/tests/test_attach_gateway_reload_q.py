"""gateway_reload.q, the lambda `uqs` sends a stack's gateways around an HDB reload (#3315).

Run in one q with TorQ's gateway entry points stubbed: reloadstart and reloadend are
recorded rather than run, so no gateway and no stack is involved.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

from uqs.attach.remote import source

_PRELUDE = """told:();
reloadstart:{told,:`reloadstart};
reloadend:{told,:`reloadend};
op:value "\\n" sv read0 hsym `$getenv`UQS_GATEWAY_RELOAD_Q;
out:{-1 "OUT ",x};
"""


def run_q(q_binary, tmp_path: Path, body: str) -> list[str]:
    q, env = q_binary
    (tmp_path / "gw.q").write_text(source("gateway_reload") + "\n")
    script = tmp_path / "run.q"
    script.write_text(_PRELUDE + body + "\nexit 0\n")
    run = subprocess.run(
        [q, str(script), "-q"],
        env={**env, "UQS_GATEWAY_RELOAD_Q": str(tmp_path / "gw.q")},
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    lines = [line[4:] for line in run.stdout.splitlines() if line.startswith("OUT ")]
    assert lines, f"q printed nothing:\n{run.stdout}\n{run.stderr}"
    return lines


def test_each_message_runs_torqs_own_handler(q_binary, tmp_path):
    a, b, told = run_q(
        q_binary,
        tmp_path,
        'out op "{\\"message\\":\\"reloadstart\\"}";'
        'out op "{\\"message\\":\\"reloadend\\"}";out .j.j string told;',
    )
    assert json.loads(a)["status"] == json.loads(b)["status"] == "done"
    assert json.loads(told) == ["reloadstart", "reloadend"]


@pytest.mark.parametrize(
    ("prelude", "message", "answer"),
    [
        ("", "exit", {"status": "refused", "detail": "not a reload message: exit"}),
        (
            "delete reloadend from `.;",
            "reloadend",
            {"status": "failed", "detail": "not a TorQ gateway: it defines no reloadend"},
        ),
    ],
)
def test_anything_else_is_refused_and_a_process_without_the_handler_fails(
    q_binary, tmp_path, prelude, message, answer
):
    (said,) = run_q(q_binary, tmp_path, prelude + f'out op "{{\\"message\\":\\"{message}\\"}}";')
    assert json.loads(said) == answer
