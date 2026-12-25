"""What `uqs --target` and `uqs target adopt` send through `sudo -i` reaches the
service account byte for byte (deploy2 #2). `sudo` is a stub that escapes its
command as sudo(8) says of -i, and hands it to the account's login shell."""

from __future__ import annotations

import os
import pty
import subprocess
import sys

import pytest

from uqs.deploy import adopt, control
from uqs.deploy.remote import as_service_user

#: sudo(8), -i: the words are joined by spaces "after escaping each character
#: (including white space) with a backslash except for alphanumerics, underscores,
#: hyphens, and dollar signs", and passed to the login shell with -c.
SUDO = f"""#!{sys.executable}
import os, sys
assert sys.argv[1:4] == ["-n", "-iu", "svc"], sys.argv
safe = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-$"
words = [b"".join(bytes([c]) if c in safe else b"\\\\" + bytes([c]) for c in os.fsencode(w))
         for w in sys.argv[4:]]
os.environ["HOME"] = os.environ["SVC_HOME"]
os.chdir(os.environ["HOME"])
# sudo names it `-bash`; --login reads the profile whatever this machine's bash makes of that
os.execv("/bin/bash", [b"-bash", b"--login", b"-c", b" ".join(words)])
"""

HOSTILE = [
    "$HOME", "`$string til 3", "$(touch PWNED)", "`touch PWNED`", "it's", 'a "b" c', "two\nlines\n",
    "-rf", "--", "back\\slash", "a;touch PWNED", "*", "~", "", "$$", "${HOME}", "!!", "zaż",
    "\udcff\udc80",
]  # fmt: skip


@pytest.fixture
def account(tmp_path, monkeypatch):
    """A `sudo` first on PATH, and a release whose uqs prints its words NUL-separated."""
    bindir, home = tmp_path / "bin", tmp_path / "svc"
    release = tmp_path / "srv/releases/r1"
    for d in (bindir, home, release / ".venv/bin"):
        d.mkdir(parents=True)
    uqs = release / ".venv/bin/uqs"
    uqs.write_text("#!/bin/bash\nprintf '%s\\0' \"$@\"\nexit ${FAKE_RC:-0}\n")
    (bindir / "sudo").write_text(SUDO)
    for f in (uqs, bindir / "sudo"):
        f.chmod(0o755)
    (release / "deploy.env").write_text("export FROM_ENV=yes\n")
    (tmp_path / "srv/current").symlink_to("releases/r1")
    (home / ".bash_profile").write_text("export FROM_PROFILE=yes\n")
    monkeypatch.setenv("PATH", f"{bindir}:{os.environ['PATH']}")
    monkeypatch.setenv("SVC_HOME", str(home))
    monkeypatch.chdir(tmp_path)
    return control.Remote("uat", "h", str(tmp_path / "srv"), "svc")


def _run(command: str, **kw) -> subprocess.CompletedProcess:
    """What sshd does: the account's shell runs the one string ssh sent."""
    return subprocess.run(["bash", "-c", command], capture_output=True, check=False, **kw)


def _server(argv, **_kw) -> subprocess.CompletedProcess:
    return subprocess.run(["bash", "-c", argv[-1]], capture_output=True, text=True, check=False,
                          errors="surrogateescape")  # fmt: skip


@pytest.mark.parametrize("user", ["svc", None])
def test_every_argument_arrives_byte_for_byte_and_none_runs(account, tmp_path, user):
    r = control.Remote("uat", "h", account.dest, user)
    done = _run(control.remote_command(r, HOSTILE))
    assert done.returncode == 0, done.stderr
    assert done.stdout.split(b"\0")[:-1] == [os.fsencode(a) for a in HOSTILE]
    assert not list(tmp_path.rglob("PWNED"))


def test_exit_codes_stdin_and_the_login_environment_cross(account, tmp_path):
    done = _run(control.remote_command(account, []), env={**os.environ, "FAKE_RC": "7"})
    assert done.returncode == 7
    seen = 'cat; echo "$HOME $FROM_PROFILE"; exit 9'
    done = _run(as_service_user("svc", seen), input=b"on stdin\n")
    assert done.returncode == 9
    assert done.stdout.decode().splitlines() == ["on stdin", f"{tmp_path / 'svc'} yes"]


def test_a_terminal_reaches_the_command(account):
    ours, theirs = pty.openpty()
    try:
        command = as_service_user("svc", "test -t 0 && test -t 1 && exit 42")
        done = subprocess.run(["bash", "-c", command], stdin=theirs, stdout=theirs, check=False)
    finally:
        os.close(ours)
        os.close(theirs)
    assert done.returncode == 42


def test_the_target_shell_puts_the_release_first_on_path(account):
    shell = control._in_release(
        account, 'PATH="$PWD/.venv/bin:$PATH" && command -v uqs && echo "$FROM_ENV"'
    )
    done = _run(shell)
    assert done.stdout.decode().splitlines() == [f"{account.dest}/current/.venv/bin/uqs", "yes"]


def test_the_release_probe_and_the_adopt_survey_cross_too(account):
    assert control.current_release(account, _server) == "r1"
    found = adopt.survey(account, None, None, None, runner=_server)
    assert found.current == "releases/r1" and found.exists and found.pushed


def test_a_server_without_base64_runs_nothing_and_says_so(account, tmp_path):
    only_bash = tmp_path / "only-bash"
    only_bash.mkdir()
    (only_bash / "bash").symlink_to("/bin/bash")
    (tmp_path / "svc/.bash_profile").write_text(f"PATH={only_bash}\n")
    done = _run(as_service_user("svc", "echo ran"))
    assert done.returncode == 127 and done.stdout == b"" and b"base64" in done.stderr
