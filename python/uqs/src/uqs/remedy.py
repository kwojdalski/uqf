"""A remedy command, phrased for the scope the command that names it ran under (#3345).

A refusal that tells the operator what to run next is only right when that
command acts on the same thing the refusal was about. Written as a bare
`uqs stop X`, it acts on the default stack's X when the refusal was about the
stack at `--base-port 16000`, on the default runtime when `--runtime` chose
another, and on the workstation's own stack when the operator typed
`uqs --target T` and the words came back from the server's uqs. Each site
patched by hand drifted (ERRMSG3-1, STACKA3-12, ERRMSG3-3), so every remedy
that names a scope renders through `command` here.

The many remedies still written by hand as "`uqs ...`" are scoped where they
leave the server's uqs instead: `scoped` adds `--target T` to each one, and
cli/entry.py runs every logged line and every refusal through it (#3376). A
command that manages the workstation itself (`uqs target ...`, `uqs deploy
...`) is left alone: `--target` refuses or misreads it.

The target comes from VIA_TARGET_ENV, which `uqs --target T` exports to the
server's uqs (deploy/control.py). It is not UQS_TARGET: `uqs target shell`
exports that one, and inside that shell a remedy is typed on the server
itself, where `--target` would be wrong.
"""

from __future__ import annotations

import os
import re
import shlex

from uqs.runtimes import DEFAULT_RUNTIME, RUNTIME_ENV, RUNTIMES

#: The target the operator reached this uqs through (`uqs --target T`): set on
#: the server's uqs by deploy/control.remote_command, unset everywhere else.
VIA_TARGET_ENV = "UQS_VIA_TARGET"

#: A hand-written remedy: "`uqs " opening a backticked command that does not
#: already name a target.
_REMEDY = re.compile(r"`uqs (?!--target\b)")

#: The commands of the workstation, never run through `--target`.
_WORKSTATION = ("target ", "target`", "deploy ", "deploy`", "list targets")


def _runtime() -> str:
    name = os.environ.get(RUNTIME_ENV, "").strip()
    return name if name in RUNTIMES else DEFAULT_RUNTIME


def command(words: str, base_port: int | None = None, runtime: str | None = None) -> str:
    """`uqs WORDS`, in backticks, scoped as this command ran: `--target T` first
    when it was reached through one, `--runtime NAME` when the runtime is not
    the default (the server's own runtime under a target, so not repeated),
    and `--base-port N` last when `base_port` (the one the refusal was about)
    is not the runtime's own: command("stop rdb1", 16000) is
    "`uqs stop rdb1 --base-port 16000`". `runtime` names another runtime than this
    command's, which is then always given."""
    head = ["uqs"]
    via = os.environ.get(VIA_TARGET_ENV, "").strip()
    named, runtime = runtime is not None, runtime or _runtime()
    if via:
        head += ["--target", shlex.quote(via)]
    if named or (not via and runtime != DEFAULT_RUNTIME):
        head += ["--runtime", runtime]
    tail = []
    if base_port is not None and base_port != RUNTIMES[runtime].base_port:
        tail = ["--base-port", str(base_port)]
    return "`" + " ".join([*head, words, *tail]) + "`"


def scoped(message: str) -> str:
    """`message` with `--target T` added to each "`uqs ...`" remedy in it when
    this uqs was reached through `uqs --target T`; unchanged otherwise, and for
    a remedy that names a target already or manages the workstation: under
    target uat, "`uqs process list` names them" reads
    "`uqs --target uat process list` names them"."""
    via = os.environ.get(VIA_TARGET_ENV, "").strip()
    if not via:
        return message
    head = f"`uqs --target {shlex.quote(via)} "

    def one(m: re.Match[str]) -> str:
        return m.group(0) if message.startswith(_WORKSTATION, m.end()) else head

    return _REMEDY.sub(one, message)
