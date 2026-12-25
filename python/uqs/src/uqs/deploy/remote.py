"""ssh and scp to the server, and the quoting every remote script relies on.

Killing the local ssh - its timeout, or Ctrl-C - does not end the command on
the server: without a terminal, sshd sends it no hangup. So each script runs
under the server's own `timeout` (which preflight already requires), set to
end it, the KILL grace included, before this side gives up waiting (#2979).
A step this side still times out on raises StepTimedOut; one Ctrl-C
interrupts goes on as KeyboardInterrupt. Either way the step is in doubt
(Doubt): the server may still be running it, so the lock is kept, and a
step that starts or stops processes is not rolled back over.

A server without `timeout` (GNU coreutils) - macOS has none - is refused by
name rather than run unbounded: every step fails there, and says why."""

from __future__ import annotations

import base64
import json
import re
import shlex
import subprocess
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol

from uqs.deploy.config import DeployError, redact

Runner = Callable[..., subprocess.CompletedProcess]

#: Seconds between the server's TERM and its KILL of an overrunning step.
KILL_AFTER = 10
#: What the server's limit leaves of the step's budget, past the KILL grace:
#: sshd starting the shell, sudo -i's login.
SLACK = 5


#: How the operator finds a step still running on the server: every step's argv
#: starts with `timeout -k 10 ` (#2979). The bracket keeps the pattern from
#: matching the login shell ssh runs the check in, which holds these very words.
STEP_PATTERN = f"timeout -k [{str(KILL_AFTER)[0]}]{str(KILL_AFTER)[1:]} "

#: What a server without `timeout` says when ssh_argv's wrapper runs.
NO_TIMEOUT = re.compile(r"timeout: (command )?not found|timeout: No such file")


#: What to do after a step in doubt when a release is `current` to be looked at.
SEE_STATUS = (
    "`uqs deploy status` shows what runs, and what is down is started by hand or by the next push"
)


@dataclass(frozen=True)
class Doubt:
    """A remote step this side stopped waiting for - it timed out here, or
    Ctrl-C interrupted it - so the server may still be running it (#2979).

    `destructive` is a step that starts or stops processes or moves
    `current` (a fenced one, lock.guard): a rollback would race it, so none
    runs. Any other step - a transfer, prepare, smoke, a verify - touches
    neither, so a rollback does not race it and still runs. The lock is
    kept either way: a step that ends later than this run must not overlap
    the next one. `ends_by` is when the server has ended it at the latest:
    its own limit is shorter than this side's wait."""

    stage: str
    why: str
    destructive: bool
    ends_by: float

    def kept(self, host: str, lock: str, remote_user: str | None = None) -> str:
        """What the operator is told when the lock is kept. With a remote
        user, the lock is that account's, so it is removed as that account."""
        rm = f"sudo -n -u {q(remote_user)} rm -r" if remote_user else "rm -r"
        return (
            f"{lock} is kept: the {self.stage} step {self.why}, and the server may still be "
            f"running it - it ends it by {_clock(self.ends_by)} at the latest. Check with "
            # quoted twice: ssh joins its words, and the server's shell splits them again
            f'`ssh {host} "pgrep -af {q(STEP_PATTERN)}"`; once that lists no step, remove the '
            f"lock with `ssh {host} {rm} {q(lock)}` - or, once its holder's stale_after has "
            "passed, pass --override break-lock --reason REASON to the next push or rollback"
        )

    def not_rolled_back(self, then: str = SEE_STATUS) -> str:
        """The report's rollback field, for a destructive step in doubt; `then`
        is what the operator does once it has ended."""
        return (
            f"not rolled back: the {self.stage} step {self.why} and may still be starting or "
            f"stopping processes on the server until {_clock(self.ends_by)}, so a rollback "
            f"would race it - once it has ended, {then}"
        )


def _clock(at: float) -> str:
    return time.strftime("%H:%M:%S", time.localtime(at))


#: ssh's own exit when the connection fails or drops (never the script's: see `dropped`)
SSH_FAILED = 255

#: ssh's own fatal line when it never reached the server's shell: nothing ran there, each with
#: the one line ssh follows it with, if any. Whole lines only, and only as the last message
#: (see `dropped`): the same words in the middle of stderr may be a step's own, a login
#: profile's or a nested ssh's.
_CLOSED = r"Connection (closed|reset) by \S+ port \d+"
NEVER_RAN = (
    (r"ssh: connect to host \S+ port \d+: .+", None),
    (r"ssh: Could not resolve hostname .+", None),
    (r"\S+@\S+: Permission denied \([a-z,-]+\)\.?", None),
    (r"Host key verification failed\.?", None),
    (r"(kex|ssh)_exchange_identification: .+", _CLOSED),
    (r"Connection timed out during banner exchange", r"Connection to \S+ port \d+ timed out"),
    (r"Unable to negotiate with .+", None),
    (
        r"(Received disconnect from \S+ port \d+:\d+: )?Too many authentication failures",
        r"Disconnected from .+",
    ),
    (r"\S+: line \d+: Bad configuration option: .+", None),
)


def dropped(r: subprocess.CompletedProcess) -> bool:
    """ssh lost the connection around a step that may have started: its exit 255, unless its
    last message is its own fatal line from before it connected. The server's shell may still
    be running the script, so the step is in doubt, as a timeout is (#2979); when unsure it
    is. A script's own exit 255 reads the same: the lock is kept, which costs a `rm`, never a
    second release.
    shortcut: a nested ssh's fatal line at the very end of a step's stderr reads as ssh's own,
    so a step that ran looks like one that never did; have the script print a start marker if
    a remote step ever runs ssh."""
    if r.returncode != SSH_FAILED:
        return False
    lines = [ln.strip() for ln in (r.stderr or "").splitlines()]
    lines = [ln for ln in lines if ln and not SSH_NOISE.match(ln)]
    last = lines[-1] if lines else ""
    prior = lines[-2] if len(lines) > 1 else ""
    return not any(
        re.fullmatch(fatal, last)
        or (after and re.fullmatch(after, last) and re.fullmatch(fatal, prior))
        for fatal, after in NEVER_RAN
    )


class StepTimedOut(DeployError):
    """A remote step this side stopped waiting for (#2979). The server bounds
    each step below the client's wait, but this side cannot see that it
    ended, so the lock is kept rather than handed to the next run."""


class Transport(Protocol):
    """What a deployment needs of the server: run a script, copy a file.
    Remote is the real one; a test passes a fake that records each script."""

    def run(
        self, script: str, timeout: int, stage: str, as_login: bool = False
    ) -> subprocess.CompletedProcess: ...

    def put(self, local: Path, remote_path: str, timeout: int, stage: str) -> None: ...


class Remote:
    """ssh and scp to one host, under the operator's own configuration.

    BatchMode makes a missing key or an unknown host key FAIL instead of
    prompting; host-key checking stays whatever ssh_config says. Scripts go
    in on stdin to `bash -s`, so the only text the remote login shell parses
    is fixed - every value is quoted inside the script with shlex.quote.
    """

    def __init__(
        self,
        host: str,
        connect_timeout: int,
        runner: Runner = subprocess.run,
        remote_user: str | None = None,
    ) -> None:
        self.host = host
        self.connect_timeout = connect_timeout
        self.remote_user = remote_user
        self.options = ["-o", "BatchMode=yes", "-o", f"ConnectTimeout={connect_timeout}"]
        self.runner = runner

    def server_limit(self, timeout: int) -> int:
        """How long the server lets a step of budget `timeout` run: KILLed by the
        end of the budget (#2979). The connection's time is never taken from it -
        this side waits the budget plus connect_timeout instead (client_wait), so
        a raised --connect-timeout cannot cut a step below its own inner timeout
        (#3179)."""
        return max(1, timeout - KILL_AFTER - SLACK)

    def client_wait(self, timeout: int) -> int:
        """How long this side waits for a step of budget `timeout`: past the
        server's kill however slow the connection was."""
        return timeout + self.connect_timeout

    def ssh_argv(self, as_login: bool = False, timeout: int | None = None) -> list[str]:
        """ssh's argv: the script as the service user, unless `as_login`, and
        - given the client's `timeout` - under the server's own, shorter one.

        The one string the login shell parses is fixed apart from the account
        name, which parse_args validated and which is quoted anyway. `timeout`
        runs inside sudo, as the service user, so it can end what it started.
        """
        bash = "bash -s" if self.remote_user else "bash -l -s"
        if timeout is not None:
            bash = f"timeout -k {KILL_AFTER} {self.server_limit(timeout)} {bash}"
        if self.remote_user and not as_login:
            command = f"sudo -n -iu {q(self.remote_user)} {bash}"
        else:
            # as_login with a remote user: the upload steps, plain - they read
            # nothing from the environment. Without one, a login shell, like
            # sudo -i: the account's own QHOME, QCMD, PATH
            command = bash
        return ["ssh", *self.options, self.host, command]

    def run(
        self, script: str, timeout: int, stage: str, as_login: bool = False
    ) -> subprocess.CompletedProcess:
        try:
            r = self.runner(
                self.ssh_argv(as_login, timeout),
                input=script,
                capture_output=True,
                text=True,
                errors="replace",
                timeout=self.client_wait(timeout),
                check=False,
            )
        except subprocess.TimeoutExpired:
            raise StepTimedOut(
                stage,
                f"the remote step did not finish within {self.client_wait(timeout)}s (the "
                "server ends it after "
                f"{self.server_limit(timeout)}s, KILLing it {KILL_AFTER}s later)",
            ) from None
        except OSError as exc:
            raise DeployError(stage, f"could not run ssh: {exc}") from None
        if r.returncode == 127 and NO_TIMEOUT.search(r.stderr or ""):
            raise DeployError(
                stage,
                f"{self.host} has no `timeout` (GNU coreutils), which every deploy step runs "
                "under so that it ends on the server before this side stops waiting (#2979) - "
                "install coreutils there; a server without it (macOS) is not supported",
            )
        return r

    def put(self, local: Path, remote_path: str, timeout: int, stage: str) -> None:
        argv = ["scp", "-q", *self.options, str(local), f"{self.host}:{remote_path}"]
        try:
            r = self.runner(
                argv, capture_output=True, text=True, errors="replace", timeout=timeout, check=False
            )
        except subprocess.TimeoutExpired:
            raise DeployError(stage, f"scp did not finish within {timeout}s") from None
        except OSError as exc:
            raise DeployError(stage, f"could not run scp: {exc}") from None
        if r.returncode:
            raise DeployError(stage, f"scp failed: {diagnostic(r)}")


def q(value: str) -> str:
    """One shell word, whatever `value` holds."""
    return shlex.quote(value)


def as_service_user(user: str, inner: str) -> str:
    """The command a login shell runs to have bash run `inner` as `user`, in that
    account's login environment, with stdin and a terminal left to `inner`.

    `sudo -i` hands its command to the account's login shell with every character
    escaped but letters, digits, `_`, `-` and `$`: that shell expands a `$name`, to
    nothing, and drops a newline. So `inner` crosses it as base64, and the words
    around it hold no `$`, no newline and nothing the escaping does not cover. A
    server without `base64` runs nothing, and exits 127."""
    text = base64.b64encode(inner.encode("utf-8", "surrogateescape")).decode("ascii")
    run = f'eval "`printf %s {text} | base64 -d || echo exit 127`"'
    return f"sudo -n -iu {q(user)} bash -c {q(run)}"


def script(*lines: str) -> str:
    return "set -euo pipefail\n" + "\n".join(lines) + "\n"


#: What ssh itself writes to stderr around a command, which is never the
#: command's own failure. Kept out of a diagnostic: a host-key notice or a
#: key-exchange warning used to stand where `uqs start`'s refusal belonged (#936).
SSH_NOISE = re.compile(
    r"^(Warning: Permanently added .*|Connection to \S+ closed\.?"
    r"|Pseudo-terminal will not be allocated.*|\*\* .*"
    r"|WARNING: connection is not using a post-quantum .*"
    r"|.*may be vulnerable to \"store now, decrypt later\".*"
    r"|.*server may need to be upgraded.*)$"
)


def diagnostic(r: subprocess.CompletedProcess, lines: int = 15) -> str:
    """What a failed remote command said: its stdout, then its stderr without
    ssh's own notices - a refusal printed on either survives, where taking
    stderr alone dropped stdout whenever ssh had written a warning. Every
    remote failure message in deploy/ is read through here (#971)."""
    err = [ln for ln in (r.stderr or "").splitlines() if ln.strip() and not SSH_NOISE.match(ln)]
    out = [ln for ln in (r.stdout or "").splitlines() if ln.strip()]
    return redact("\n".join((out + err)[-lines:]))


def _checked(r: subprocess.CompletedProcess, stage: str, what: str) -> str:
    if r.returncode:
        raise DeployError(stage, f"{what} failed (exit {r.returncode}): " + diagnostic(r))
    return r.stdout


def document(out: str) -> Any:
    """The JSON document that fills `out` from the start of one of its lines
    to its end; ValueError when no line starts one."""
    lines = out.splitlines(keepends=True)
    for i, line in enumerate(lines):
        if line.lstrip().startswith(("{", "[")):
            try:
                return json.loads("".join(lines[i:]))
            except ValueError:
                continue
    raise ValueError("no JSON document")
