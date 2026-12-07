"""A remedy command, phrased for the scope the command that names it ran under (#3345).

A refusal that tells the operator what to run next is only right when that
command acts on the same thing the refusal was about. Written as a bare
`uqs stop X`, it acts on the default stack's X when the refusal was about the
stack at `--base-port 16000`, on the default runtime when `--runtime` chose
another, and on the workstation's own stack when the operator typed
`uqs --target T` and the words came back from the server's uqs. Each site
patched by hand drifted (ERRMSG3-1, STACKA3-12, ERRMSG3-3), so every remedy
that names a scope renders through `command` here.

The target comes from VIA_TARGET_ENV, which `uqs --target T` exports to the
server's uqs (deploy/control.py). It is not UQS_TARGET: `uqs target shell`
exports that one, and inside that shell a remedy is typed on the server
itself, where `--target` would be wrong.
"""

from __future__ import annotations

import os
import shlex

from uqs.runtimes import DEFAULT_RUNTIME, RUNTIME_ENV, RUNTIMES

#: The target the operator reached this uqs through (`uqs --target T`): set on
#: the server's uqs by deploy/control.remote_command, unset everywhere else.
VIA_TARGET_ENV = "UQS_VIA_TARGET"


def _runtime() -> str:
    name = os.environ.get(RUNTIME_ENV, "").strip()
    return name if name in RUNTIMES else DEFAULT_RUNTIME


def command(words: str, base_port: int | None = None) -> str:
    """`uqs WORDS`, in backticks, scoped as this command ran: `--target T` first
    when it was reached through one, `--runtime NAME` when the runtime is not
    the default (the server's own runtime under a target, so not repeated),
    and `--base-port N` last when `base_port` (the one the refusal was about)
    is not the runtime's own: command("stop rdb1", 16000) is
    "`uqs stop rdb1 --base-port 16000`"."""
    head = ["uqs"]
    via = os.environ.get(VIA_TARGET_ENV, "").strip()
    runtime = _runtime()
    if via:
        head += ["--target", shlex.quote(via)]
    elif runtime != DEFAULT_RUNTIME:
        head += ["--runtime", runtime]
    tail = []
    if base_port is not None and base_port != RUNTIMES[runtime].base_port:
        tail = ["--base-port", str(base_port)]
    return "`" + " ".join([*head, words, *tail]) + "`"
