"""scripts/dev/no_stack_connections.py: a test cannot connect to a developer's own stack."""

from __future__ import annotations

import socket
import subprocess
import sys

import pytest

from uqs.runtimes import DEFAULT_RUNTIME, RUNTIMES

BASE = RUNTIMES[DEFAULT_RUNTIME].base_port

pytestmark = pytest.mark.skipif(
    sys.platform != "darwin", reason="the guard is macOS's sandbox: elsewhere nothing is denied"
)


def test_a_test_cannot_connect_to_the_default_stack():
    """Denied, not refused: with a stack up it would have connected."""
    with pytest.raises(PermissionError):
        socket.create_connection(("127.0.0.1", BASE), timeout=5)


def test_what_a_test_starts_cannot_either():
    code = f"import socket; socket.create_connection(('127.0.0.1', {BASE + 2}), timeout=5)"
    ended = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True)
    assert "PermissionError" in ended.stderr


def test_every_other_port_and_ps_still_work():
    with socket.create_server(("127.0.0.1", 0)) as server:
        socket.create_connection(server.getsockname(), timeout=5).close()
    assert subprocess.run(["ps", "-p", "1"], capture_output=True).returncode == 0
