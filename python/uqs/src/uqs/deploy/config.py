"""What a deployment is asked to do (`uqs deploy push`'s options, checked),
and the names and limits every stage shares."""

from __future__ import annotations

import re
import shlex
from collections.abc import Sequence
from dataclasses import dataclass, field
from pathlib import Path

from uqs.deploy import components, pins
from uqs.deploy import config_values as values
from uqs.deploy.artifact import Artifact, ReleaseError, read_artifact
from uqs.stack import redact as stack_redact

#: Files an operator keeps on the server and every release links in, by their
#: path in the repository. Absent ones are simply not linked.
SHARED_CONFIG = (
    "scripts/torqconfig/permissions/gateway_users.csv",
    # which source connects to what; a row names a secret's variable, never
    # the secret (#718)
    "scripts/torqconfig/sources.csv",
    # this server's own process.csv values - a site column's, such as
    # taskset_no's CPU affinity (#1191) - kept across releases, and written
    # through by `uqs --target NAME config set`
    "python/uqs/process_overrides.csv",
    # sctp1's outside real-time subscribers (#984), never shipped like gateway_users.csv
    "scripts/torqconfig/permissions/subscriber_users.csv",
)


def shared_config_lines(shared: str, current: str) -> list[str]:
    """prepare's shell, run inside the new release, linking each SHARED_CONFIG
    file kept in `shared`. One the new release does not ship, kept only as a
    plain file in the `current` release - what `uqs --target NAME config set`
    writes before shared/config holds it - is first seeded into `shared`, so
    the push does not drop it (#3353). A shipped file is never seeded: that
    would pin its shipped rows over every later release's."""
    lines = []
    for rel in SHARED_CONFIG:
        src, old = f"{shared}/{rel}", f"{current}/{rel}"
        qsrc, qrel, qold = shlex.quote(src), shlex.quote(rel), shlex.quote(old)
        lines += [
            f"if [ ! -e {qsrc} ] && [ ! -e {qrel} ] && [ -f {qold} ]; then "
            f"mkdir -p {shlex.quote(str(Path(src).parent))} && cp -p {qold} {qsrc}; fi",
            f"if [ -f {qsrc} ]; then mkdir -p {shlex.quote(str(Path(rel).parent))}; "
            f"ln -sfn {qsrc} {qrel}; fi",
        ]
    return lines


#: The server's credentials, as NAME=VALUE lines, in shared/config/. Never in
#: an artifact: deploy.env sources it, so every process uqs starts inherits the
#: variables a sources.csv row names, and nothing prints them. Refused when
#: anyone but its owner may read it.
SECRETS = "secrets.env"

#: ssh/scp's connect, each remote step, and the release's check, in seconds:
#: each default's one home (#1892), which `deploy check --deadline` shares.
DEFAULT_CONNECT_TIMEOUT = 10
DEFAULT_COMMAND_TIMEOUT = 900
DEFAULT_VERIFY_TIMEOUT = 180

#: The shortest --soak, in seconds. A job's stream_health record is written on
#: each uptime beat, every `.qetl.uptime.period` (60s, src/etl/core/uptime.q),
#: and a soak passes only a job that beat inside it: a shorter one rolled back
#: every healthy push (#3322). One period, and half again for a late timer.
SOAK_MIN = 90

#: One-liners run with the server's python3: a file's sha256, and an atomic
#: rename (os.replace) - portable where `mv -T` and `sha256sum` are not.
SHA256_PY = "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())"
REPLACE_PY = "import os,sys; os.replace(sys.argv[1], sys.argv[2])"
#: stdin into a file that must not exist yet ("xb"), as whoever runs it: the
#: one thing the service user does with the login user's upload.
WRITE_NEW_PY = "import shutil,sys; shutil.copyfileobj(sys.stdin.buffer, open(sys.argv[1], 'xb'))"

REPORT = "deploy-report.json"
SMOKE_MARKER = "DEPLOY_SMOKE_OK"
VERIFY_MARKER = "DEPLOY_VERIFY_OK"

#: What a report or the verifier's output can fail to parse with, as named
#: tuples so each `except` says what it expects.
UNREADABLE_REPORT = (ValueError, KeyError, TypeError)
UNPARSED = (IndexError, ValueError)
UNPARSED_BUSY = (IndexError, ValueError, KeyError, TypeError, AttributeError)


class DeployError(Exception):
    """A deployment that cannot go on; `stage` says where it stopped."""

    def __init__(self, stage: str, message: str) -> None:
        super().__init__(message)
        self.stage = stage


def load_artifact(path: str) -> Artifact:
    """The artifact, checked whole (uqs.deploy.artifact.read_artifact), or why not."""
    try:
        return read_artifact(Path(path))
    except ReleaseError as exc:
        raise DeployError(exc.stage, str(exc)) from None


def redact(text: str) -> str:
    """`text` with anything shaped like a secret assignment masked."""
    return stack_redact.redact(text)


@dataclass
class Config:
    ssh: str
    dest: str
    profile: str
    artifact: str = ""
    remote_user: str | None = None
    torq_home: str | None = None
    torq_app_home: str | None = None
    torq_launcher: str | None = None
    launcher_env: dict[str, str] = field(default_factory=dict)
    #: a site launcher's own process.csv columns, UQS_PROCESS_FIELDS (#1191)
    process_fields: tuple[str, ...] = ()
    q_cmd: str | None = None
    q_home: str | None = None
    data_dir: str | None = None
    dry_run: bool = False
    restart: bool = False
    init_data: bool = False
    jobs: tuple[str, ...] = ()
    live: bool = False
    #: a private ODBC setup on the server (uqs setup odbc install), loaded by deploy.env
    odbc_home: str | None = None
    #: sources checked live after verify, before activation (#840)
    live_check: tuple[str, ...] = ()
    live_check_timeout: int = 120
    connect_timeout: int = DEFAULT_CONNECT_TIMEOUT
    command_timeout: int = DEFAULT_COMMAND_TIMEOUT
    smoke_timeout: int = 120
    verify_timeout: int = DEFAULT_VERIFY_TIMEOUT
    #: the deploy_targets.toml target this came from (#873), and where each
    #: setting came from - the target or a flag - for the plan
    target: str | None = None
    sources: dict[str, str] = field(default_factory=dict)
    #: the runtime the target expects the artifact to run; None: the artifact's
    runtime: str | None = None

    #: --override allow-dirty's reason: deploy a dirty artifact (#872, #1852)
    allow_dirty: str | None = None
    #: --override accept-converted-release's reason: start a converted release on a q
    #: its version check cannot confirm, after smoke passes there (#936)
    accept_converted_release: str | None = None
    #: owner/name whose releases a tag ARTIFACT names; default: origin's
    release_repo: str | None = None

    #: the artifact's sha256, and the server's q version, this target requires
    #: (#1557): `>=4.1` a minimum, `4.1` exactly. None requires nothing.
    expected_sha256: str | None = None
    q_version: str | None = None
    #: the named overrides that relax them, each its reason; command-line only
    #: (targets.PER_RUN). None: not overridden
    accept_digest: str | None = None
    accept_q_version: str | None = None
    allow_unpinned: str | None = None

    #: each component's mode (deploy/components.py, #1557)
    q_mode: str = components.EXISTING
    torq_mode: str = components.EXISTING
    python_mode: str = components.EXISTING
    #: torq_mode bundled's: the TorQ runtime artifact (`uqs deploy component build
    #: torq`), a local path, and the sha256 a target pins it to
    torq_component: str | None = None
    torq_component_sha256: str | None = None
    #: q_mode bundled's: the q runtime artifact (`uqs deploy component build q`,
    #: PeachQ only), a local path, and the sha256 a target pins it to
    q_component: str | None = None
    q_component_sha256: str | None = None
    #: python_mode bundled's: the Python runtime artifact (`uqs deploy
    #: component build python`), a local path, and the sha256 a target pins it to
    python_component: str | None = None
    python_component_sha256: str | None = None

    #: --override fix-hdb's reason: fill the HDB's missing tables, columns (#870)
    fix_hdb: str | None = None

    #: after activation, keep the newest this many releases (#866); None keeps all
    keep: int | None = None

    #: seconds to let data flow after verify, then require every started
    #: streaming job to have beaten and none to be failing (#869); None skips it
    soak: int | None = None
    #: --override break-lock's reason: remove a lock whose holder died (#867)
    break_lock: str | None = None
    #: --override allow-low-disk's reason: push onto a filesystem with less free
    #: than preflight.DISK_FACTOR times the artifact plus DISK_MARGIN (#2743)
    allow_low_disk: str | None = None
    #: --override accept-job-q's reason: a --jobs job on a q its `q` key does not name (#2747)
    accept_job_q: str | None = None
    #: --override accept-demo-logins's reason: a bundled TorQ on the starter pack's logins (#2739)
    accept_demo_logins: str | None = None

    @property
    def data_root(self) -> str:
        return self.data_dir or f"{self.dest}/shared/data"


def make_config(
    *,
    artifact: str,
    ssh: str,
    dest: str,
    profile: str,
    remote_user: str | None = None,
    torq_home: str | None = None,
    torq_app_home: str | None = None,
    torq_launcher: str | None = None,
    launcher_env: Sequence[str] | None = None,
    process_fields: str = "",
    q_cmd: str | None = None,
    q_home: str | None = None,
    data_dir: str | None = None,
    dry_run: bool = False,
    restart: bool = False,
    init_data: bool = False,
    jobs: str = "",
    live: bool = False,
    odbc_home: str | None = None,
    live_check: str = "",
    live_check_timeout: int = 120,
    connect_timeout: int = DEFAULT_CONNECT_TIMEOUT,
    command_timeout: int = DEFAULT_COMMAND_TIMEOUT,
    smoke_timeout: int = 120,
    verify_timeout: int = DEFAULT_VERIFY_TIMEOUT,
    allow_dirty: str | None = None,
    accept_converted_release: str | None = None,
    release_repo: str | None = None,
    expected_sha256: str | None = None,
    q_version: str | None = None,
    accept_digest: str | None = None,
    accept_q_version: str | None = None,
    allow_unpinned: str | None = None,
    q_mode: str = components.EXISTING,
    torq_mode: str = components.EXISTING,
    python_mode: str = components.EXISTING,
    torq_component: str | None = None,
    torq_component_sha256: str | None = None,
    q_component: str | None = None,
    q_component_sha256: str | None = None,
    python_component: str | None = None,
    python_component_sha256: str | None = None,
    fix_hdb: str | None = None,
    keep: int | None = None,
    soak: int | None = None,
    break_lock: str | None = None,
    allow_low_disk: str | None = None,
    accept_job_q: str | None = None,
    accept_demo_logins: str | None = None,
) -> Config:
    """A Config from `uqs deploy push`'s options - each value checked, since
    every one of them ends up inside a script the server's shell runs."""
    try:
        if not isinstance(dest, str):  # a hand-edited targets file: dest = 5 or a TOML date
            raise ValueError(f"--dest {dest!r} is not a path")
        if not values.HOST.fullmatch(ssh):
            raise ValueError(f"--ssh {ssh!r} is not an ssh destination")
        if remote_user is not None and not values.USER.fullmatch(remote_user):
            raise ValueError(f"--remote-user {remote_user!r} is not an account name")
        if not values.PROFILE.fullmatch(profile):
            raise ValueError(f"--profile {profile!r} is not a profile name")
        timeouts = {
            "connect-timeout": connect_timeout,
            "command-timeout": command_timeout,
            "smoke-timeout": smoke_timeout,
            "verify-timeout": verify_timeout,
            "live-check-timeout": live_check_timeout,
        }
        values.timeouts(timeouts)
        names = tuple(dict.fromkeys(j.strip() for j in jobs.split(",") if j.strip()))
        for job in names:
            if not values.JOB.fullmatch(job):
                raise ValueError(f"--jobs {job!r} is not a job name")
        checked = tuple(dict.fromkeys(s.strip() for s in live_check.split(",") if s.strip()))
        for source in checked:
            if not values.JOB.fullmatch(source):
                raise ValueError(f"--live-check {source!r} is not a source name")
        if release_repo is not None and not re.fullmatch(
            r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", release_repo
        ):
            raise ValueError(f"--release-repo {release_repo!r} is not OWNER/NAME")
        if keep is not None and keep < 0:
            raise ValueError("--keep must be 0 or more")
        if soak is not None and soak < SOAK_MIN:
            raise ValueError(
                f"--soak must be at least {SOAK_MIN}s: a streaming job beats once a minute, "
                "and a soak no job beat inside fails every push"
            )
        modes = {"q": q_mode, "torq": torq_mode, "python": python_mode}
        pinned = pins.checked(
            expected_sha256=expected_sha256,
            torq_component_sha256=torq_component_sha256,
            q_component_sha256=q_component_sha256,
            python_component_sha256=python_component_sha256,
            q_version_=q_version,
            accept_digest=accept_digest,
            accept_q_version=accept_q_version,
            allow_unpinned=allow_unpinned,
            torq_component=torq_component,
            q_component=q_component,
            python_component=python_component,
        )
        components.check(modes, locals())
        accepted = pins.reason("--override accept-converted-release", accept_converted_release)
        if dest.startswith("/") and not dest.strip("/."):  # `/`, `/.`, `//`: all the root
            raise ValueError("--dest must not be /")
        path = values.absolute("--dest", dest)
        assert path is not None  # absolute returns None only for None
        return Config(
            ssh=ssh,
            dest=path,
            artifact=artifact,
            remote_user=remote_user,
            profile=profile,
            torq_home=values.absolute("--torq-home", torq_home),
            torq_app_home=values.absolute("--torq-app-home", torq_app_home),
            torq_launcher=values.absolute("--torq-launcher", torq_launcher),
            launcher_env=values.launcher_env(launcher_env or ()),
            process_fields=values.process_fields(process_fields),
            q_cmd=values.q_path("--q-cmd", q_cmd),
            q_home=values.q_path("--q-home", q_home),
            data_dir=values.absolute("--data-dir", data_dir),
            dry_run=dry_run,
            restart=restart,
            init_data=init_data,
            jobs=names,
            live=live,
            odbc_home=values.absolute("--odbc-home", odbc_home),
            live_check=checked,
            live_check_timeout=live_check_timeout,
            connect_timeout=connect_timeout,
            command_timeout=command_timeout,
            smoke_timeout=smoke_timeout,
            verify_timeout=verify_timeout,
            allow_dirty=allow_dirty,
            accept_converted_release=accepted,
            release_repo=release_repo,
            expected_sha256=pinned.expected_sha256,
            q_version=pinned.q_version,
            accept_digest=pinned.accept_digest,
            accept_q_version=pinned.accept_q_version,
            allow_unpinned=pinned.allow_unpinned,
            q_mode=q_mode,
            torq_mode=torq_mode,
            torq_component=torq_component,
            torq_component_sha256=pinned.torq_component_sha256,
            q_component=q_component,
            q_component_sha256=pinned.q_component_sha256,
            python_mode=python_mode,
            python_component=python_component,
            python_component_sha256=pinned.python_component_sha256,
            fix_hdb=fix_hdb,
            keep=keep,
            soak=soak,
            break_lock=break_lock,
            allow_low_disk=allow_low_disk,
            accept_job_q=accept_job_q,
            accept_demo_logins=accept_demo_logins,
        )
    except ValueError as exc:
        raise DeployError("arguments", str(exc)) from None
