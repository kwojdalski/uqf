"""The shapes `uqs deploy push`'s option values are held to (deploy/config.py's
make_config): every one ends up inside a script the server's shell runs.

Each check raises ValueError with the refusal's words; make_config turns it
into the DeployError its caller expects, at its `arguments` stage."""

from __future__ import annotations

import posixpath
import re
from collections.abc import Mapping, Sequence

from uqs import interpreter
from uqs.paths import UqsError
from uqs.stack import site_fields

DEST = re.compile(r"/[A-Za-z0-9._/-]*[A-Za-z0-9._-]")
HOST = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._@-]*")
#: A POSIX-portable account name, as useradd accepts by default.
USER = re.compile(r"[a-z_][a-z0-9_-]{0,31}")
PROFILE = re.compile(r"[a-z][a-z0-9_]*(,[a-z][a-z0-9_]*)*")  # one, or a comma list
JOB = re.compile(r"[a-z][a-z0-9_]*")
ENV_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
#: What deploy.env sets itself, so --launcher-env may not: TorQ's own core
#: and generated configuration, q, uqs's variables, and every other name
#: server.env_lines or kafka.env_lines exports - but TORQDATAHOME, which a
#: site launcher may point at its own data directory.
DEPLOY_OWNED = frozenset({
    "TORQHOME", "TORQAPPHOME", "SETENV", "TORQPROCESSES", "QCMD", "QHOME",
    "UV_OFFLINE", "UQF_LIVE_SOURCES_REQUIRED", "UQF_PYTHON_RUNTIME", "UQF_KFK_HOME",
})  # fmt: skip


def absolute(name: str, value: str | None) -> str | None:
    """An absolute path of plain characters, in its one spelling: `/./`, `//` and a
    trailing `/` gone, so `/srv/./uqf` and `/srv/uqf` are one --dest - prune
    and a release's deploy.env compare paths under it (#3251)."""
    if value is None:
        return None
    value = re.sub("/+", "/", value).rstrip("/")
    if not DEST.fullmatch(value) or "/../" in f"{value}/" or posixpath.normpath(value) == "/":
        raise ValueError(
            f"{name} {value!r} must be an absolute path of letters, digits and . _ - /"
        )
    return posixpath.normpath(value)


def q_path(name: str, value: str | None) -> str | None:
    """An explicit --q-cmd/--q-home: absolute, and spaces allowed - it is quoted
    everywhere it goes. No `..`, and no control characters."""
    if value is None:
        return None
    parts = value.split("/")
    if not value.startswith("/") or ".." in parts or any(ord(ch) < 32 for ch in value):
        raise ValueError(f"{name} {value!r} must be an absolute path")
    return value.rstrip("/") or "/"


def launcher_env(values: Sequence[str]) -> dict[str, str]:
    """--launcher-env NAME=VALUE, for a site launcher's own variables. A name
    deploy.env already sets, or one uqs reads, is refused rather than allowed
    to quietly win or lose - and so is one the release's own uqs refuses at
    its first command, a variable #1753 removed (#3251)."""
    env: dict[str, str] = {}
    for item in values:
        name, sep, value = item.partition("=")
        if not sep or not ENV_NAME.fullmatch(name):
            raise ValueError(f"--launcher-env {item!r} must be NAME=VALUE")
        if name in DEPLOY_OWNED or name.startswith("UQS_"):
            raise ValueError(f"--launcher-env {name} is set by the deployment itself")
        if problem := interpreter.removed_variables_problem({name: value}):
            raise ValueError(
                f"--launcher-env {name}: the release's uqs would refuse it - {problem}"
            )
        if not value:
            raise ValueError(f"--launcher-env {name}= has no value: give one, or leave it out")
        if any(ord(ch) < 32 for ch in value):
            raise ValueError(f"--launcher-env {name} has a control character")
        env[name] = value
    return env


def process_fields(value: str) -> tuple[str, ...]:
    """--process-fields: the site columns, each a plain name TorQ lacks."""
    try:
        return site_fields.parse(value, "--process-fields")
    except UqsError as exc:
        raise ValueError(str(exc)) from None


def timeouts(given: Mapping[str, int]) -> None:
    """Each --NAME-timeout positive, and --command-timeout long enough to leave
    a step any time on the server: the server kills a step KILL_AFTER plus
    SLACK seconds before this side gives up (remote.Remote.server_limit), so a
    budget no longer than that left every step one second (#3251)."""
    from uqs.deploy.remote import KILL_AFTER, SLACK  # remote imports config

    for name, value in given.items():
        if value <= 0:
            raise ValueError(f"--{name} must be positive")
    floor = KILL_AFTER + SLACK
    if given.get("command-timeout", floor + 1) <= floor:
        raise ValueError(
            f"--command-timeout must be more than {floor}s: the server ends each step "
            f"{floor}s inside it, so {given['command-timeout']}s leaves a step no time"
        )
