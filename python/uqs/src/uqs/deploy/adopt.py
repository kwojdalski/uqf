"""`uqs target adopt`: drive a release copied onto a server by hand (#1756).

A release scp'd or rsync'd onto a server is not one `uqs --target` can run:
it expects `<dest>/current` to link to a release under `<dest>/releases/`,
and - unless that release has the .venv and deploy.env a push installs - a
target that runs it from source (`launch_mode = "source"`, deploy/launch.py)
with an interpreter that imports uqf's dependencies and an environment file.

adopt works that out by asking the server, in one read-only round trip:

  - does `<dest>/current` link to a release already; if not, which directory
    would become one (`--release-dir`, default `<dest>` itself), moved to
    `<dest>/releases/adopted-<UTC time>` with `current` linked to it - or,
    when it is already `<dest>/releases/<name>`, only linked; a pushed
    release is never moved, since its .venv names its own path (#2581);
  - can that release launch uqs as pushed (.venv/bin/uqs and deploy.env), or
    must it run from source;
  - for source, the environment file (--launch-env-file, else the release's
    deploy.env, else its output/uqs/setenv.sh) and a Python that imports
    uqf's dependencies with that file loaded (--launch-python, else the
    release's .venv/bin/python, else python3), each candidate probed and
    reported.

A dry run stops there, having written nothing on either side. With --apply,
it makes the server changes (after asking), saves the target through the
same transaction as `uqs target add --reach` (deploy/target_changes.py), and
records the release as "adopted" in this machine's deployment history, so
`uqs deploy history` shows it and `uqs --target NAME` reaches it. A release
named adopted-* is not a release id, so `uqs deploy prune` never removes it.

--apply holds `<dest>/deploy.lock` while it changes the server (#2980), as a
push, rollback or prune does, and is refused while another holds it: moving
`<dest>`'s contents would otherwise carry a push in flight's lock and staging
away with them. The move itself never takes deploy.lock or staging/ either.
The survey before it only reads, so it takes no lock; what it found that
matters - whether `current` exists - is checked again under the lock.
"""

from __future__ import annotations

import re
import shlex
import subprocess
from dataclasses import dataclass, field
from datetime import UTC, datetime

from uqs.deploy import launch
from uqs.deploy.control import Remote, Runner, refuse_unreached
from uqs.deploy.lock import record
from uqs.deploy.lock_scripts import RELEASE
from uqs.deploy.remote import diagnostic
from uqs.paths import UqsError

#: Where a uqf checkout's own environment file is, as `uqs` writes it.
SETENV = "output/uqs/setenv.sh"
DEPLOY_ENV = "deploy.env"
VENV_PYTHON = ".venv/bin/python"
#: What a Python must import to run the release's uqs.
IMPORT = "import uqs.cli"
#: A shell assignment in an environment file: `NAME=...` or `export NAME=...`.
ASSIGNMENT = re.compile(r"\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)")


@dataclass
class Probe:
    """One candidate interpreter and what trying it said."""

    source: str  # where the candidate came from: --launch-python, the release, PATH
    given: str  # as given or found
    path: str | None  # resolved on the server; None when there is none
    ok: bool
    said: str


@dataclass
class Survey:
    """What the server said about adopting `release_dir` under `dest`."""

    dest: str
    current: str | None  # what <dest>/current links to, when it is a link
    release_dir: str  # the release, resolved: current's target, or what would become it
    dest_real: str  # dest, resolved: the release is dest's own contents when they are equal
    exists: bool
    is_uqf: bool  # holds python/uqs/src/uqs
    pushed: bool  # .venv/bin/uqs and deploy.env: launches as a push installs it
    env_file: str | None  # the environment file found, as a path in the release or absolute
    env_source: str | None
    probes: list[Probe] = field(default_factory=list)
    release_name: str | None = None  # releases/<name> it would be linked as; None: already one
    #: --release-dir, resolved on the server, when it was given; None otherwise
    requested: str | None = None
    #: the names the environment file sets to a path inside the tree adopt would move
    env_moved: list[str] = field(default_factory=list)

    @property
    def in_place(self) -> bool:
        """Already at <dest>/releases/<name>: only current is to be linked,
        never the directory moved (#2581)."""
        return self.current is None and self.release_dir.rstrip("/").rpartition("/")[0] == (
            f"{self.dest_real}/releases"
        )

    @property
    def mode(self) -> str:
        return launch.RELEASE if self.pushed else launch.SOURCE

    @property
    def python(self) -> Probe | None:
        return next((p for p in self.probes if p.ok), None)


def _shell(r: Remote, inner: str) -> str:
    """`inner` as the target's account runs a step: its login shell."""
    if r.remote_user:
        return f"sudo -n -iu {shlex.quote(r.remote_user)} bash -c {shlex.quote(inner)}"
    return f"bash -lc {shlex.quote(inner)}"


def _ssh(r: Remote, inner: str, runner: Runner) -> subprocess.CompletedProcess:
    opts = ["-o", "BatchMode=yes", "-o", f"ConnectTimeout={r.connect_timeout}"]
    try:
        done = runner(
            ["ssh", *opts, r.host, _shell(r, inner)], capture_output=True, text=True, check=False
        )
    except OSError as exc:
        raise UqsError(f"could not run ssh: {exc}") from None
    refuse_unreached(r, done.returncode)
    return done


def survey_script(dest: str, release: str, python: str | None, env_file: str | None) -> str:
    """The read-only shell text that reports, one key=value per line, what
    adopting `release` under `dest` would find."""
    q = shlex.quote
    return f"""
dest={q(dest.rstrip("/"))}; rel={q(release.rstrip("/") or "/")}
py_flag={q(python or "")}; env_flag={q(env_file or "")}
if [ -L "$dest/current" ]; then
  echo "current=$(readlink "$dest/current")"
  R=$(cd "$dest/current" 2>/dev/null && pwd -P) || R="$dest/current"
else
  # the real directory: a symlinked --release-dir would be moved as a link
  echo "current="; R=$(cd "$rel" 2>/dev/null && pwd -P) || R=$rel
fi
echo "release_dir=$R"
echo "dest_real=$(cd "$dest" 2>/dev/null && pwd -P || printf %s "$dest")"
echo "requested=$(cd "$rel" 2>/dev/null && pwd -P || printf %s "$rel")"
[ -d "$R" ] && echo exists=1 || echo exists=0
[ -f "$R/{launch.SOURCE_DIR}/uqs/__main__.py" ] && echo is_uqf=1 || echo is_uqf=0
[ -x "$R/.venv/bin/uqs" ] && [ -r "$R/{DEPLOY_ENV}" ] && echo pushed=1 || echo pushed=0
env=
if [ -n "$env_flag" ]; then
  # resolved, so a spelling through a symlink is judged by where it lands
  if [ -r "$env_flag" ]; then
    env=$(cd "$(dirname "$env_flag")" && pwd -P)/$(basename "$env_flag") || env=$env_flag
  fi; echo "env_source=--launch-env-file"
elif [ -r "$R/{DEPLOY_ENV}" ]; then env="$R/{DEPLOY_ENV}"; echo "env_source={DEPLOY_ENV}"
elif [ -r "$R/{SETENV}" ]; then env="$R/{SETENV}"; echo "env_source={SETENV}"
else echo env_source=
fi
echo "env_file=$env"
[ -n "$env" ] && grep -F -e "$R" -e "$rel" -e "$dest" "$env" 2>/dev/null |
  head -n 100 | sed 's/^/env_line=/'
probe() {{
  ( cd "$R" 2>/dev/null || exit 0
    if [ -n "$env" ]; then set -a; . "$env" >/dev/null 2>&1 </dev/null; set +a; fi
    p=$2
    case $p in /*) ;; *) p=$(command -v "$p" 2>/dev/null) ;; esac
    if [ -z "$p" ] || [ ! -x "$p" ]; then echo "probe=$1|$2||missing|not an executable"; exit 0; fi
    out=$(PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$R/{launch.SOURCE_DIR}" \\
      "$p" -B -c {q(IMPORT)} 2>&1 </dev/null)
    if [ $? -eq 0 ]; then echo "probe=$1|$2|$p|ok|"
    else echo "probe=$1|$2|$p|fails|$(printf %s "$out" | tail -n 1)"; fi )
}}
[ -n "$py_flag" ] && probe --launch-python "$py_flag"
[ -e "$R/{VENV_PYTHON}" ] && probe release "$R/{VENV_PYTHON}"
probe PATH python3
"""


def survey(
    r: Remote,
    release: str | None,
    python: str | None,
    env_file: str | None,
    runner: Runner = subprocess.run,
    now: datetime | None = None,
) -> Survey:
    """Ask the server what adopting would find; change nothing."""
    for flag, value in (("--release-dir", release), ("--launch-python", python),
                        ("--launch-env-file", env_file)):  # fmt: skip
        if value is not None and not value.startswith("/"):
            raise UqsError(f"{flag} {value!r} must be an absolute path on the server")
    done = _ssh(r, survey_script(r.dest, release or r.dest, python, env_file), runner)
    if done.returncode:
        said = diagnostic(done) or "nothing"
        raise UqsError(f"target {r.name}: the survey failed (exit {done.returncode}): {said}")
    facts: dict[str, str] = {}
    probes: list[Probe] = []
    env_lines: list[str] = []
    for line in done.stdout.splitlines():
        key, _, value = line.partition("=")
        if key == "env_line":
            env_lines.append(value)
        elif key == "probe":
            source, given, path, verdict, said = (value.split("|", 4) + [""] * 5)[:5]
            probes.append(Probe(source, given, path or None, verdict == "ok", said))
        elif key:
            facts[key] = value
    current = facts.get("current") or None
    stamp = (now or datetime.now(UTC)).strftime("%Y%m%dT%H%M%SZ")
    survey = Survey(
        dest=r.dest.rstrip("/"),
        current=current,
        release_dir=facts.get("release_dir", ""),
        dest_real=facts.get("dest_real") or r.dest.rstrip("/"),
        exists=facts.get("exists") == "1",
        is_uqf=facts.get("is_uqf") == "1",
        pushed=facts.get("pushed") == "1",
        env_file=facts.get("env_file") or None,
        env_source=facts.get("env_source") or None,
        probes=probes,
        release_name=None if current else f"adopted-{stamp}",
        requested=(facts.get("requested") or release) if release is not None else None,
    )
    if survey.in_place:
        survey.release_name = survey.release_dir.rstrip("/").rpartition("/")[2]
    spellings = {survey.release_dir.rstrip("/"), (release or r.dest).rstrip("/")}
    if survey.release_dir.rstrip("/") == survey.dest_real:
        spellings.add(survey.dest)  # the release is dest's own contents: either spelling
    survey.env_moved = _moved_names(env_lines, spellings, survey)
    return survey


def _moved_names(lines: list[str], spellings: set[str], s: Survey) -> list[str]:
    """The names `lines` (NAME=VALUE, perhaps `export`ed) set to a path inside the
    release adopt would move: not current, releases/ or shared/, which stay."""
    spellings = {p for p in spellings if p}
    if s.current is not None or s.in_place or not spellings:
        return []
    inside = re.compile(
        "(?:" + "|".join(map(re.escape, sorted(spellings))) + ")"
        + r"(?=$|[/\s\"':;])(?!/(?:current|releases|shared)\b)"
    )  # fmt: skip
    names: list[str] = []
    for line in lines:
        # only a real assignment: never a comment, an echo or a test that names the path
        m = ASSIGNMENT.match(line)
        if m and inside.search(m.group(2)) and m.group(1) not in names:
            names.append(m.group(1))
    return names


def _in_current(s: Survey, path: str) -> str:
    """`path`, inside the release, as it is reached through <dest>/current
    once adopted - so the target follows current, not today's directory."""
    prefix = s.release_dir.rstrip("/") + "/"
    if path.startswith(prefix):
        return f"{s.dest}/current/{path[len(prefix) :]}"
    return path


def problems(s: Survey) -> list[str]:
    """Why the release cannot be adopted as it stands; none when it can."""
    if s.current is not None and s.requested not in (None, s.release_dir):
        # current already names the release: a --release-dir elsewhere would
        # be silently ignored, and the target adopted would not be the one asked
        return [
            f"--release-dir {s.requested} was given, but {s.dest}/current already links to "
            f"{s.release_dir} - adopt that without --release-dir, or remove {s.dest}/current"
        ]
    if not s.exists:
        return [f"{s.release_dir} does not exist on the server"]
    out = []
    if s.pushed and s.current is None and not s.in_place:
        # its .venv's console scripts name their interpreter by absolute path:
        # moved, every one of them fails with "bad interpreter" (#2581)
        out.append(
            f"{s.release_dir} is a pushed release, whose .venv would break if moved or "
            f"copied - link {s.dest}/current to it where it is, or push the release to "
            f"{s.dest} again"
        )
    if s.mode == launch.SOURCE:
        if not s.is_uqf:
            out.append(
                f"{s.release_dir} has neither the .venv/bin/uqs and {DEPLOY_ENV} a push "
                f"installs nor {launch.SOURCE_DIR}/uqs to run from source - is it a uqf release?"
            )
        if s.env_file is None:
            out.append(
                f"no environment file: neither {DEPLOY_ENV} nor {SETENV} in the release, "
                "and no readable --launch-env-file"
            )
        elif s.env_moved:
            # sourced after the move, each would name a directory that is gone
            out.append(
                f"the environment file {s.env_file} sets {', '.join(s.env_moved)} to paths "
                f"inside {s.release_dir}, which adopt moves to {s.dest}/releases/"
                f"{s.release_name} - give a --launch-env-file whose paths go through "
                f"{s.dest}/current"
            )
        if s.python is None:
            tried = "; ".join(
                f"{p.source} {p.path or p.given}: {p.said or 'missing'}" for p in s.probes
            )
            out.append(f"no Python on the server imports uqf's dependencies ({IMPORT}) - {tried}")
    return out


def block(s: Survey, r: Remote) -> dict:
    """The target's settings adopting would save."""
    entry: dict = {"ssh": r.host, "dest": r.dest, "remote_user": r.remote_user}
    if s.mode == launch.SOURCE and s.python is not None and s.env_file is not None:
        entry["launch_mode"] = launch.SOURCE
        entry["launch_python"] = _in_current(s, str(s.python.path))
        entry["launch_env_file"] = _in_current(s, s.env_file)
    return {k: v for k, v in entry.items() if v}


def server_changes(s: Survey) -> list[str]:
    """What --apply does on the server, in words; none when current is
    already a release."""
    if s.current is not None:
        return []
    new = f"{s.dest}/releases/{s.release_name}"
    link = f"link {s.dest}/current -> releases/{s.release_name}"
    if s.in_place:
        return [link]
    if s.release_dir.rstrip("/") == s.dest_real:
        moved = f"move what {s.dest} holds (but releases/, current and shared/) into {new}"
    else:
        moved = f"move {s.release_dir} to {new}"
    return [moved, link]


#: How long adopt's own hold of deploy.lock may go unbeaten: its one short
#: script, with room to spare.
ADOPT_STALE_AFTER = 300


def locked(dest: str, owner: str, body: str) -> str:
    """`body` under `dest`/deploy.lock, taken here and removed when the
    script ends however it ends - refused, changing nothing, while another
    run holds it (#2980)."""
    q = shlex.quote
    lock = f"{dest}/deploy.lock"
    return (
        f"mkdir -p {q(dest)} || exit 1; mkdir {q(lock)} 2>/dev/null || "
        f"{{ echo uqs: another deployment holds {q(lock)}: "
        f'"$(head -n 1 {q(lock)}/owner 2>/dev/null || echo unknown)" >&2; exit 3; }}; '
        f"{{ printf '%s\n' {q(owner)} > {q(lock)}/owner && date +%s > {q(lock)}/heartbeat; }} || "
        f"{{ rm -rf {q(lock)}; exit 1; }}; "
        # only while the lock is still this run's: a break may have given it away
        f"trap {q(RELEASE.format(lock=q(lock), owner=q(owner)))} EXIT; "
        f"{body}"
    )


def apply_script(s: Survey) -> str:
    """The shell text that makes server_changes() under deploy.lock - refused,
    changing nothing, when the lock is held, the release's place is taken or
    current appeared since."""
    q = shlex.quote
    dest, name = s.dest, str(s.release_name)
    new = f"{dest}/releases/{name}"
    owner = record("adopt", name, ADOPT_STALE_AFTER)
    appeared = (
        f"if [ -e {q(dest)}/current ] || [ -L {q(dest)}/current ]; then "
        f"echo uqs: {q(dest)}/current appeared since the survey >&2; exit 3; fi; "
    )
    if s.in_place:
        return locked(dest, owner, f"{appeared}ln -s releases/{q(name)} {q(dest)}/current")
    if s.release_dir.rstrip("/") == s.dest_real:
        move = (
            f"mkdir {q(new)} && for f in {q(dest)}/* {q(dest)}/.[!.]* {q(dest)}/..?*; do "
            '[ -e "$f" ] || [ -L "$f" ] || continue; '
            # a push's lock and staging are its own (#2980); the lock is ours now
            'case "${f##*/}" in releases|current|shared|deploy.lock|staging) continue ;; esac; '
            # one item that will not move puts back every one that did: never half adopted
            f'mv "$f" {q(new)}/ || {{ for g in {q(new)}/* {q(new)}/.[!.]* {q(new)}/..?*; do '
            '[ -e "$g" ] || [ -L "$g" ] || continue; '
            f'mv "$g" {q(dest)}/; done; rmdir {q(new)}; rmdir {q(dest)}/releases 2>/dev/null; '
            f'echo "uqs: could not move $f - put back what had moved; {dest} is unchanged" >&2; '
            "exit 1; }; done"
        )
    else:
        move = f"mv {q(s.release_dir)} {q(new)}"
    return locked(
        dest,
        owner,
        f"{appeared}"
        f"if [ -e {q(new)} ]; then echo uqs: {q(new)} already exists >&2; exit 3; fi; "
        f"mkdir -p {q(dest)}/releases && {move} && ln -s releases/{q(name)} {q(dest)}/current",
    )


def apply(r: Remote, s: Survey, runner: Runner = subprocess.run) -> None:
    """Make the server changes; raise, saying what the server said, if not."""
    if s.current is not None:
        return
    done = _ssh(r, apply_script(s), runner)
    if done.returncode:
        said = diagnostic(done) or "nothing"
        raise UqsError(
            f"target {r.name}: the server was not changed as planned "
            f"(exit {done.returncode}): {said}"
        )
