"""`uqs --target NAME ...`: run a command on a deployed release, over ssh (#956).

The target is one already declared for `uqs deploy push ARTIFACT TARGET`, in
deploy_targets.toml (deploy/targets.py), so a server is described once and
both pushed to and driven from that one entry. Only three of its keys matter
here: `ssh` (the ssh destination), `dest` (where push installed) and
`remote_user` (the service account push runs every step as), with
`connect_timeout` if it sets one. Nothing else about the stack is read on
this side. The command runs the release's own `<dest>/current/.venv/bin/uqs`
with that release's deploy.env loaded, exactly as the deployment runs it, so
processes, ports, jobs and configuration are the SERVER's - a workstation
whose checkout has moved on still drives what is actually deployed.

A release installed by something other than `uqs deploy push` may be source
only: `current` holds the tree, but no .venv and no deploy.env (#1642). Such a
target says so, `launch_mode = "source"`, and names the interpreter its
operator provisioned with uqf's dependencies (`launch_python`) and the
environment file that sets q, TorQ and the runtime's data (`launch_env_file`).
The command then runs the release's own source, `python -m uqs` from
`current/python/uqs/src`, never an installed uqs. Nothing falls back: a
prepared target whose .venv is missing is refused, not run from source.

ssh runs as the deploy transport runs it (deploy/remote.py): BatchMode, so a
missing key or an unknown host key fails instead of prompting, host-key
checking left to the operator's ssh_config, and no credential on this side.

Three failures are told apart, because each needs a different fix:

  - ssh could not connect (its exit 255): the network, the key, the host key;
  - the target has no deployed release under its dest (NO_RELEASE), or one
    that cannot launch uqs: no CLI, no environment file, no interpreter, no
    source, or an interpreter missing uqf's dependencies (UNLAUNCHABLE);
  - the remote uqs failed: its own exit code and its own words, passed through -
    but a code of its own among the two above is named and passed on as 1, so it
    is never read as one of them (DEPLOY3-11).

A command that may change the server asks first, naming the target, or takes
`--yes`. Each command's own mark says whether it may (cli/common/target_confirm.py,
#1780); an unmarked or unknown one asks, so a new command is safe before
anyone classifies it.
"""

from __future__ import annotations

import re
import shlex
import subprocess
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path

from uqs import remedy
from uqs.deploy import history, target_keys, targets
from uqs.deploy.config import DEFAULT_CONNECT_TIMEOUT, DeployError
from uqs.deploy.launch import (
    NO_RELEASE,
    RELEASE,
    SOURCE,
    UNLAUNCHABLE,
    preflight,
    settings,
    uqs_command,
)
from uqs.deploy.remote import as_service_user, diagnostic
from uqs.paths import UqsError, UqsUsageError

#: What ssh exits with when it, rather than the remote command, failed.
SSH_FAILED = 255


@dataclass(frozen=True)
class Remote:
    """What running a command on a target needs, from its declaration."""

    name: str
    host: str
    dest: str
    remote_user: str | None = None
    connect_timeout: int = DEFAULT_CONNECT_TIMEOUT
    launch_mode: str = RELEASE
    launch_python: str | None = None
    launch_env_file: str | None = None

    def describe(self) -> str:
        who = f", as {self.remote_user}" if self.remote_user else ""
        how = f", from source with {self.launch_python}" if self.launch_mode == SOURCE else ""
        return f"{self.host}:{self.dest}{who}{how}"


def remote_for(name: str | None, root: Path) -> Remote:
    """What `--target name` means: a declared target; else a server, as its
    most recent successful deployment (deploy/history.py); with no name, the
    most recent deployment of all. A refusal names what is known."""
    return remote_from(*settings_for(name, root))


def settings_for(name: str | None, root: Path) -> tuple[str, dict]:
    """remote_for's (label, settings): a declared target's merged settings,
    or the history entry of the server `name` was last deployed to. An empty
    name - `--target=` - is refused as given, not read as no name (#3251)."""
    if name is not None and not name.strip():
        raise UqsUsageError("--target names nothing: give a target, or a server deployed to")
    try:
        declared = targets.read(root) if targets.declaration_path(root).is_file() else {}
        last = history.latest(root, name) if name not in declared else None
    except DeployError as exc:
        raise UqsError(str(exc)) from None
    if name in declared:
        t, label = declared[name], name
    elif last is not None:
        # a history entry holds the target's keys: `ssh`, `dest`, `remote_user`
        owner = last.get("target")
        if owner in declared:  # its target's launch and connect settings apply to this server too
            seen = {k: last[k] for k in ("ssh", "dest", "remote_user") if last.get(k)}
            t, label = {**declared[owner], **seen}, str(owner)
        else:
            t, label = last, str(owner or history.server_of(str(last["ssh"])))
    elif name:
        raise target_keys.unknown_target(
            name, declared, targets.declaration_path(root), deployed=True
        )
    else:
        known = ", ".join(sorted(declared)) or "none"
        raise UqsError(
            f"no deployment recorded - {targets.declaration_path(root)} declares: {known}; "
            "`uqs deploy history` shows the deployments"
        )
    return label, t


def remote_from(label: str, t: dict) -> Remote:
    """A Remote from a target's merged settings `t`, which name ssh and
    dest: a declared target, or one `uqs target add --reach` is about to save."""
    absent = [k for k in ("ssh", "dest") if not t.get(k)]
    if absent:
        raise UqsError(f"target {label} sets no {', '.join(absent)}")
    # The same shapes make_config holds a push to: both reach a remote shell.
    targets.remote_shape(label, t)
    host, dest, user = str(t["ssh"]), str(t["dest"]), t.get("remote_user")
    mode, python, env_file = settings(label, t)
    return Remote(
        label, host, dest, str(user) if user else None,
        int(t.get("connect_timeout", DEFAULT_CONNECT_TIMEOUT)),
        mode, python, env_file,
    )  # fmt: skip


def split_global(argv: Sequence[str]) -> tuple[str | None, bool, list[str]]:
    """(--target's value, whether --yes was given, argv without either), read
    from the global options before the command - `uqs --debug --target uat
    summary`. Options after the command are the command's, left alone."""
    rest: list[str] = []
    target: str | None = None
    yes = False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--target" and i + 1 < len(argv):
            target, i = argv[i + 1], i + 2
        elif a.startswith("--target="):
            target, i = a.split("=", 1)[1], i + 1
        elif a in ("--yes", "-y"):
            yes, i = True, i + 1
        elif a == "--runtime" and i + 1 < len(argv):
            rest += argv[i : i + 2]
            i += 2
        elif a.startswith("-"):
            rest.append(a)
            i += 1
        else:
            rest += argv[i:]
            break
    return target, yes, rest


def command_words(args: Sequence[str]) -> tuple[str, ...]:
    """Up to four command words: the leading non-option words of `args`,
    past the global options and --runtime's value."""
    words: list[str] = []
    skip = False
    for a in args:
        if skip:
            skip = False
        elif a == "--runtime":
            skip = True
        elif a.startswith("-"):
            if words:
                break
        else:
            words.append(a)
            if len(words) == 4:
                break
    return tuple(words)


def remote_command(r: Remote, args: Sequence[str]) -> str:
    """The one string the remote login shell runs: check there is a release
    that can launch uqs, then the release's own uqs with its environment.
    Every value is quoted. The server's uqs is told it was reached through
    `--target` (remedy.VIA_TARGET_ENV), so each remedy it prints names it -
    copied at the workstation, a bare one acts on the local stack (#3345)."""
    # `&&`, not `;`: a deploy.env that refuses (its secrets, an ODBC setup) must stop the command
    via = f"export {remedy.VIA_TARGET_ENV}={shlex.quote(r.name)} && "
    run_uqs = f"{via}{uqs_command(r.launch_mode, r.launch_python)} " + " ".join(
        shlex.quote(a) for a in args
    )
    return _in_release(r, run_uqs.rstrip() + "; " + _pass_on_exit())


def _pass_on_exit() -> str:
    """Shell text exiting with the remote uqs's code, `rc`, unless it is one
    run() reads as ssh failing or the preflight refusing: uqs passes on what
    torq.sh or q exited with, so a 255 or a 64 of its own would be reported
    as an unreachable target or a missing release (DEPLOY3-11). Such a code is
    named on stderr and passed on as 1."""
    kept = "|".join(str(c) for c in sorted({SSH_FAILED, NO_RELEASE, *UNLAUNCHABLE}))
    said = (
        "uqs: the command exited $rc, a code uqs --target keeps for ssh and its checks "
        "- passed on as 1"
    )
    return f'rc=$?; case $rc in {kept}) echo "{said}" >&2; exit 1;; esac; exit $rc'


def shell_command(r: Remote) -> str:
    """`uqs target shell`: an interactive shell in the release, as `poetry
    shell` is one in a project - deploy.env loaded, the release's uqs first
    on PATH, UQS_TARGET naming where it is."""
    if r.launch_mode == SOURCE:
        # No uqs script to put on PATH: the interpreter's directory instead,
        # with the source on PYTHONPATH, so `python -m uqs` is the release's.
        bindir = shlex.quote(str(Path(str(r.launch_python)).parent))
        path = f'PATH={bindir}:"$PATH"'
        # the hint sits inside the echo's double quotes: close them around the quoted name
        hint = f'; run "{shlex.quote(Path(str(r.launch_python)).name)}" -m uqs'
    else:
        path, hint = 'PATH="$PWD/.venv/bin:$PATH"', ""
    return _in_release(
        r,
        f"export UQS_TARGET={shlex.quote(r.name)} {path} && "
        f'echo "uqs: {r.name} - $(basename "$(pwd -P)") in $PWD (exit to leave{hint})" && '
        'exec "${SHELL:-bash}" -i',
    )


#: Run $1 in a login shell, like sudo -i: the account's own QHOME, QCMD and PATH. What
#: its profile prints goes to stderr, so a `--json` document is all stdout carries
#: (cliout#3). ssh waits until nothing holds its stdout, so the login shell never gets
#: it: a daemon the profile leaves running would keep it, on whatever descriptor. $1
#: opens a pipe by name instead, once the profile is done, and `cat` copies it across.
#: The command removes the pipe as it opens it; the traps are for one ended before that.
#: On a terminal the shell keeps stdout as it is, and with nowhere to make the pipe too,
#: saying so.
#: The pipe is opened for both ways only while its ends are, so neither open waits; `cat`
#: is left its only reader, so a writer still ends when ssh goes away.
#: One line, and only bash parses it: the account's login shell may be csh, which reads
#: `3>&1` as an ambiguous redirect (review of cliout#3).
LOGIN_SHELL = (
    'if [ -t 1 ]; then exec bash -lc "$1"; fi; '
    'if ! d=$(mktemp -d 2>/dev/null) || ! mkfifo "$d/out" 2>/dev/null; then '
    '[ -z "$d" ] || rmdir "$d"; '
    "echo uqs: the server has no temporary directory to write to, so anything its login "
    'profile prints is in this output too >&2; exec bash -lc "$1"; fi; '
    'gone() { rm -f "$d/out"; rmdir "$d" 2>/dev/null; }; '
    "trap 'gone; exit 143' TERM; trap 'gone; exit 129' HUP; "
    'exec 7<>"$d/out" 8<"$d/out" 9>"$d/out" 7>&-; '
    "cat <&8 8<&- 9>&- & exec 8<&-; "
    'p=$(printf %q "$d"); '
    'bash -lc "exec 1>$p/out; rm -f $p/out; rmdir $p; $1" 1>&2 9>&-; rc=$?; '
    "exec 9>&-; wait $!; gone; exit $rc"
)


def _in_release(r: Remote, then: str) -> str:
    """Run `then` in r's current release with its environment, as its
    account, after checking each thing it needs - each missing one exits
    with its own code (UNLAUNCHABLE), never falling back to another way."""
    inner = preflight(r.dest, r.launch_mode, r.launch_python, r.launch_env_file) + then
    if r.remote_user:
        # as `uqs deploy push` runs every step: the service account's login
        return as_service_user(r.remote_user, inner)
    # shortcut: sudo starts the login shell itself, so what a remote_user's profile
    # prints still reaches stdout; upgrade if a server prints one there.
    return f"bash -c {shlex.quote(LOGIN_SHELL)} _ {shlex.quote(inner)}"


def ssh_argv(r: Remote, args: Sequence[str], tty: bool, command: str | None = None) -> list[str]:
    opts = ["-o", "BatchMode=yes", "-o", f"ConnectTimeout={r.connect_timeout}"]
    # A terminal when there is one, so an interactive `query`, `logs -f` and
    # Ctrl-C behave as they do locally.
    remote = command if command is not None else remote_command(r, args)
    return ["ssh", *opts, *(["-t"] if tty else []), r.host, remote]


Runner = Callable[..., subprocess.CompletedProcess]


def run(
    r: Remote,
    args: Sequence[str],
    *,
    tty: bool,
    runner: Runner = subprocess.run,
    command: str | None = None,
) -> int:
    """Run `args` (or a whole remote `command`) on `r` with its output
    streaming through; the remote exit code, after saying which side failed
    when it was not the command. A whole `command` - the interactive shell -
    exits with its user's last status, which may be any code: it is passed
    through, the remote preflight and ssh having said on stderr what failed."""
    try:
        done = runner(ssh_argv(r, args, tty, command), check=False)
    except OSError as exc:
        raise UqsError(f"could not run ssh: {exc}") from None
    if command is None:
        refuse_unreached(r, done.returncode)
    return done.returncode


def utf8_lines(text: str, who: str) -> list[str]:
    """The lines of ssh output read with errors="surrogateescape" - exact bytes, so a decision
    is made on what the server holds - refused by name when one is not UTF-8: a surrogate
    cannot be printed, written to the history file or sent as JSON."""
    for line in text.splitlines():
        if re.search("[\udc80-\udcff]", line):
            shown = line.encode("utf-8", "surrogateescape").decode("utf-8", "replace")
            raise UqsError(f"target {who}: the server reports a path that is not UTF-8 ({shown})")
    return text.splitlines()


def refuse_unreached(r: Remote, code: int) -> None:
    """Raise when `code` says the command never ran: ssh could not connect,
    or there is no release to run it in."""
    if code == SSH_FAILED:
        raise UqsError(
            f"could not reach target {r.name} ({r.host}) over ssh - check that "
            f"`ssh -o BatchMode=yes {r.host} true` works: a key loaded, the host key "
            "known, the host up"
        )
    if code == NO_RELEASE:
        raise UqsError(
            f"target {r.name} has no deployed release under {r.dest} - "
            "deploy one with `uqs deploy push`, or correct the target's dest"
        )
    if code in UNLAUNCHABLE:
        raise UqsError(f"target {r.name} has a release but cannot launch uqs: {UNLAUNCHABLE[code]}")


def current_release(r: Remote, runner: Runner = subprocess.run) -> str:
    """The release `r` runs - proving ssh, the account and the release in one
    round trip - or the refusal run() would give."""
    current = shlex.quote(f"{r.dest.rstrip('/')}/current")
    inner = f'if [ ! -L {current} ]; then exit {NO_RELEASE}; fi; basename "$(readlink {current})"'
    shell = (
        as_service_user(r.remote_user, inner) if r.remote_user else f"bash -lc {shlex.quote(inner)}"
    )
    opts = ["-o", "BatchMode=yes", "-o", f"ConnectTimeout={r.connect_timeout}"]
    # ConnectTimeout bounds only the connect: a hung login shell or sudo would not end
    wait = r.connect_timeout + 30
    try:
        done = runner(["ssh", *opts, r.host, shell], capture_output=True, text=True,
                      errors="replace", check=False, timeout=wait)  # fmt: skip
    except subprocess.TimeoutExpired:
        raise UqsError(f"target {r.name}: no answer from {r.host} within {wait}s") from None
    except OSError as exc:
        raise UqsError(f"could not run ssh: {exc}") from None
    refuse_unreached(r, done.returncode)
    if done.returncode:
        said = diagnostic(done) or "nothing"
        raise UqsError(f"target {r.name}: the check failed (exit {done.returncode}): {said}")
    # the last line: a login banner before it - `[prod]` included - is not the release
    lines = (done.stdout or "").strip().splitlines()
    return lines[-1].strip() if lines else ""
