"""No test reaches the stack a developer has running.

A test that runs `uqs status`, `uqs query` or any other command without a `--base-port` asks
the default one, so on a machine with a stack up it logged in to it and ran q there. Patching
kola.Q would miss a child, and a test's own environment would miss a q: so the test process
gives up, for itself and everything it starts, the right to connect to the ports a runtime's
stack takes by default (uqs.runtimes). macOS's sandbox does it, and cannot be undone.

shortcut: macOS only, where this repository's stacks and test runs share a machine; elsewhere
nothing is denied - use landlock or a network namespace if they come to share a Linux one.
A connection denied here fails with EPERM, where one to a port nobody listens on, as in CI,
fails with ECONNREFUSED: either way there is no connection.
"""

from __future__ import annotations

import ctypes
import os
import sys

from uqs.model.registry import PORT_SPAN
from uqs.runtimes import RUNTIMES

#: Setuid programs, which a sandboxed process may not run: they are let out of it.
SETUID = ("/bin/ps", "/usr/bin/crontab")


def ports() -> list[int]:
    """Every port a runtime's stack takes at its own base port."""
    bases = [runtime.base_port for runtime in RUNTIMES.values()]
    return [port for base in sorted(bases) for port in range(base, base + PORT_SPAN)]


def profile() -> str:
    out = " ".join(f'(literal "{p}")' for p in SETUID)
    lines = ["(version 1)", "(allow default)", f"(allow process-exec (with no-sandbox) {out})"]
    for port in ports():
        lines.append(f'(deny network-outbound (remote ip "*:{port}"))')
        # q's own socket file, for a connection to unix://
        lines.append(
            f'(deny network-outbound (remote unix-socket (path-literal "/private/tmp/kx.{port}")))'
        )
    return "\n".join(lines)


def install() -> None:
    """Deny the connections from here on. Not in a process already sandboxed - an xdist worker,
    whose controller did this, or a run in someone's own sandbox: the system takes only one."""
    if sys.platform != "darwin":
        return
    lib = ctypes.CDLL(None)
    if not lib.sandbox_check(os.getpid(), None, 0):
        error = ctypes.c_char_p()
        if lib.sandbox_init(profile().encode(), ctypes.c_uint64(0), ctypes.byref(error)):
            why = (error.value or b"no reason given").decode(errors="replace")
            raise RuntimeError(f"cannot keep the tests off a running stack: {why}")
