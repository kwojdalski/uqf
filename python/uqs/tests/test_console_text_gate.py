"""A login that a q gate restricts may not get round it with console text.

q reads a line of text sent after the login, as its qcon client sends it, through
.z.pq and .z.pi rather than .z.pg - so both gates are tried over a real socket.
PeachQ never evaluates such text; KDB-X does.
"""

from __future__ import annotations

import socket

import pytest

RECEIVER = r"""
\l src/init.q
.qetl.load.only:`symbol$()
\l src/etl/init.q
\l scripts/jobs/attached_lib.q
.qdev.receiver.gate[]
"""

# TorQ's own handlers; only its logger, its handler setter and the access list are stubbed.
SUBSCRIBERS = r"""
.dotz.getcommand:{x}
.dotz.set:{x set y}
.lg.o:.lg.w:{[a;b]}
\l lib/torq/code/handlers/dotz.q
\d .
.proc.proctype:`segmentedchainedtickerplant
.pm.accesslogins:{[path] enlist enlist`admin}
\l scripts/torqcode/handlers/subscribers.q
"""


def console(port: int, login: str) -> bytes:
    """What q answers to the text `6*7` sent after `login`, b"" when it closes or says nothing."""
    with socket.create_connection(("localhost", port), timeout=5) as s:
        s.settimeout(3)
        s.sendall(f"{login}:secret\0".encode() + b"6*7\n")
        try:
            return s.recv(500)
        except OSError:
            return b""


@pytest.mark.parametrize("script", [RECEIVER, SUBSCRIBERS], ids=["receiver", "subscribers"])
def test_a_restricted_login_runs_no_console_text(start_q, tmp_path, script):
    (tmp_path / "gate.q").write_text(script)
    (tmp_path / "users").write_text("writer:secret\nadmin:secret\n")
    with start_q(str(tmp_path / "gate.q"), "-U", str(tmp_path / "users")) as port:
        assert b"42" not in console(port, "writer")
