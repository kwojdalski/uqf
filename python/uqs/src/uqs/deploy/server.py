"""The server side of a deployment before anything changes: who the steps
run as, what preflight finds, what the destination holds, and the lock."""

from __future__ import annotations

import json
import time

from uqs.deploy import preflight as checks
from uqs.deploy import report as deploy_report
from uqs.deploy.artifact import compatible
from uqs.deploy.config import (
    REPORT,
    UNREADABLE_REPORT,
    Config,
    DeployError,
    redact,
)
from uqs.deploy.lock import LOST_MARKER, Lock, describe, lost
from uqs.deploy.python_runtime import PythonRuntime
from uqs.deploy.q_runtime import QRuntime
from uqs.deploy.remote import Doubt, StepTimedOut, Transport, _checked, diagnostic, q, script
from uqs.deploy.selection import Selection
from uqs.deploy.torq_runtime import Runtime
from uqs.interpreter import PEACHQ
from uqs.logger import get_logger
from uqs.runtimes import DEFAULT_RUNTIME
from uqs.stack import site_fields
from uqs.stack.odbc_home import ODBC_HOME_ENV

log = get_logger()


class _Watched:
    """`remote`, telling the server's lock of a step this side stopped
    waiting for - timed out, or interrupted by Ctrl-C - so the lock is kept
    when the run ends, and a rollback does not race it (#2979). Anything
    else is `remote`'s own."""

    def __init__(self, remote: Transport, server: Server) -> None:
        self._remote, self._server = remote, server

    def __getattr__(self, name: str):
        return getattr(self._remote, name)

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        # the server's step starts once ssh connects, up to connect_timeout from
        # now, and is KILLed by the end of its budget after that (Remote.server_limit)
        ends_by = time.time() + getattr(self._remote, "connect_timeout", 0) + timeout
        try:
            return self._remote.run(script, timeout, stage, as_login=as_login)
        except (StepTimedOut, KeyboardInterrupt) as exc:
            # the lock's own scripts only read and write the lock, and cleanup
            # only removes staging and upload directories no one else uses:
            # none of them can leave work behind that a rollback would race
            if stage not in ("lock", "cleanup"):
                why = (
                    "timed out on this side"
                    if isinstance(exc, StepTimedOut)
                    else "was interrupted (Ctrl-C) on this side"
                )
                # a fenced step is one that starts or stops processes or
                # moves `current` (Lock.guard): what a rollback would race -
                # but the HDB fill, fenced for the shared data it writes, runs
                # before anything is stopped: there is nothing for it to race
                destructive = LOST_MARKER in script and stage != "hdb"
                self._server.locker.in_doubt = Doubt(stage, why, destructive, ends_by)
            raise

    def put(self, local, remote_path: str, timeout: int, stage: str) -> None:
        # an scp left running only writes into staging/, which no one else uses
        self._remote.put(local, remote_path, timeout, stage)


class Server:
    def __init__(
        self,
        cfg: Config,
        remote: Transport,
        target: dict | None = None,
        release: str = "",
    ) -> None:
        self.cfg = cfg
        self.remote: Transport = _Watched(remote, self)
        #: what the artifact was built for: os, arch, python
        self.target = target or {"os": "linux", "arch": "x86_64", "python": "3.14"}
        #: the release id being deployed, to refuse one already on the server
        self.release = release
        #: QCMD and QHOME as preflight resolved and checked them on the server
        self.q_env: dict[str, str] = {}
        #: TORQHOME and TORQAPPHOME as preflight resolved them, for torq_mode existing
        self.torq_env: dict[str, str] = {}
        #: what --jobs resolved to against the artifact's bundles
        self.selection = Selection()
        #: the runtime the artifact was built for (#852): its bundles are in it.
        #: The driver sets it from the manifest (artifact.release_runtime).
        self.runtime = DEFAULT_RUNTIME
        #: torq_mode bundled's runtime (deploy/torq_runtime.py), which
        #: deploy.env then names in place of an existing TorQ
        self.torq_runtime: Runtime | None = None
        #: q_mode bundled's PeachQ (deploy/q_runtime.py): deploy.env's QCMD and QHOME
        self.q_runtime: QRuntime | None = None
        #: python_mode bundled's CPython (deploy/python_runtime.py): .venv's interpreter
        self.python_runtime: PythonRuntime | None = None
        d = cfg.dest
        self.releases = f"{d}/releases"
        self.current = f"{d}/current"
        self.lock = f"{d}/deploy.lock"
        self.locker = Lock(cfg, self.remote, self.lock)
        self.shared_config = f"{d}/shared/config"

    # ------- remote helpers

    def run(
        self, stage: str, what: str, *lines: str, timeout: int | None = None, fenced: bool = False
    ) -> str:
        """`lines` on the server. `fenced`, a destructive step: it starts by
        checking this run still holds deploy.lock, and changes nothing, but
        raises LockLost, when it does not (uqs.deploy.lock, #2978)."""
        guard = self.locker.guard() if fenced else []
        r = self.remote.run(script(*guard, *lines), timeout or self.cfg.command_timeout, stage)
        if guard and (holder := lost(r)) is not None:
            raise self.locker.lost(holder)
        return _checked(r, stage, what)

    def run_as_login(self, stage: str, what: str, *lines: str) -> str:
        """A step that must run as the ssh login user, not the service user."""
        r = self.remote.run(script(*lines), self.cfg.command_timeout, stage, as_login=True)
        return _checked(r, stage, what)

    def check_sudo(self) -> None:
        """--remote-user only: sudo -n works for that account, and lands in it.

        Read-only, and first: a missing sudo rule fails here, naming the rule
        an administrator would add, rather than half-way through a deployment.
        """
        user = self.cfg.remote_user
        if not user:
            return
        r = self.remote.run(
            script(f"sudo -n -iu {q(user)} id -un"),
            self.cfg.command_timeout,
            "preflight",
            as_login=True,
        )
        if r.returncode:
            raise DeployError(
                "preflight",
                f"the login user on {self.cfg.ssh} cannot run commands as {user} through "
                f"`sudo -n -iu {user}` without a password: " + diagnostic(r),
            )
        got = (r.stdout or "").strip().splitlines()[-1:] or [""]
        if got[0] != user:
            raise DeployError(
                "preflight", f"`sudo -n -iu {user}` runs as {got[0] or 'nobody'}, not {user}"
            )

    def env_lines(self) -> list[str]:
        """deploy.env: the TorQ and the q - external, or the bundled runtimes'
        - a bundled Python's runtime, and the stable data directory."""
        c = self.cfg
        torq_home = self.torq_env.get("TORQHOME", c.torq_home)
        torq_app_home = self.torq_env.get("TORQAPPHOME", c.torq_app_home)
        if self.torq_runtime is not None:
            torq_home, torq_app_home = self.torq_runtime.homes(c.dest)
        q_env = [(k, self.q_env.get(k, v)) for k, v in (("QCMD", c.q_cmd), ("QHOME", c.q_home))]
        if self.q_runtime is not None:
            q_env = self.q_runtime.env(c.dest)
        python_env = self.python_runtime.env(c.dest) if self.python_runtime else []
        pairs = [
            ("TORQHOME", torq_home),
            ("TORQAPPHOME", torq_app_home),
            *q_env,
            *python_env,
            ("UQS_DATA_ROOT", c.data_root),
            ("UQS_RUNTIME", self.runtime),
            # a source with no credential is refused, never read as its fixture
            ("UQF_LIVE_SOURCES_REQUIRED", "1" if c.live else None),
            # the private ODBC setup deploy.env loads, for `uqs config sources check`
            (ODBC_HOME_ENV, c.odbc_home),
            # the site launcher's own process.csv columns, empty unless set
            (site_fields.PROCESS_FIELDS_ENV, ",".join(c.process_fields)),
            # the release installs from its own wheels; nothing after that
            # may reach for an index either
            ("UV_OFFLINE", "1"),
        ]
        if c.torq_launcher:
            # the site launcher's own data variable is the deployment's, so it
            # cannot fall back to shared site data from whoever's shell
            launcher = {"TORQDATAHOME": c.data_root, **c.launcher_env}
            pairs += [("UQS_TORQ_LAUNCHER", c.torq_launcher), *launcher.items()]
        else:
            pairs += list(c.launcher_env.items())
        return [f"export {k}={q(v)}" for k, v in pairs if v]

    def in_release(self, release_dir: str, *lines: str) -> list[str]:
        return [f"cd {q(release_dir)}", "source ./deploy.env", *lines]

    # ------- stages

    def preflight_script(self) -> str:
        """PREFLIGHT, after the values it checks - each one quoted."""
        c = self.cfg
        values = {
            "dest": c.dest,
            "qcmd_flag": c.q_cmd or "",
            "qhome_flag": c.q_home or "",
            "torq_home": c.torq_home or "",
            "torq_app_home": c.torq_app_home or "",
            "torq_launcher": c.torq_launcher or "",
            "torq_bundled": "1" if self.torq_runtime is not None else "",
            "odbc_home": c.odbc_home or "",
            "data": c.data_root,
            "current": self.current,
            "lock": self.lock,
            "probe_timeout": str(c.smoke_timeout),
            "python": self.target["python"],
            "release_dir": f"{self.releases}/{self.release}" if self.release else "",
            "expected_user": c.remote_user or "",
        }
        # A bundled q or Python is installed under the lock, and run there
        # (runtime_install): none is looked for on the server.
        body = checks.body(self.q_runtime is not None, self.python_runtime is not None)
        return script(*(f"{k}={q(v)}" for k, v in values.items())) + body

    def preflight(self) -> dict[str, str]:
        r = self.remote.run(self.preflight_script(), self.cfg.command_timeout, "preflight")
        out = _checked(r, "preflight", "the preflight checks")
        facts = dict(line.split("=", 1) for line in out.splitlines() if "=" in line)
        rt = self.q_runtime
        if rt is not None:  # the version it reported building; it is run once installed
            home = rt.directory(self.cfg.dest)
            facts.update(qhome=home, qcmd=f"{home}/q", qversion=rt.version, qimpl=PEACHQ)
            facts.update(qhome_from="bundled", qcmd_from="bundled")
        if self.python_runtime is not None:  # fitted to the release; run once installed
            facts["python"] = self.python_runtime.minor
        if self.cfg.remote_user and facts.get("user") != self.cfg.remote_user:
            raise DeployError(
                "preflight",
                f"the deployment steps run as {facts.get('user') or 'an unknown user'}, "
                f"not {self.cfg.remote_user}",
            )
        accept = self.cfg.accept_converted_release is not None
        if accept and not self.target.get("q"):
            raise DeployError(
                "preflight",
                "--override accept-converted-release is for a release converted at build time "
                "(--q-version), and this one ships its q as written",
            )
        problems = compatible(self.target, facts, accept_converted=accept)
        if self.python_runtime is not None:
            problems += self.python_runtime.host_problems(facts)
        if problems:
            raise DeployError(
                "preflight", "the artifact cannot run on this server: " + "; ".join(problems)
            )
        if not facts.get("qcmd") or not facts.get("qhome"):
            raise DeployError("preflight", "preflight did not report the q it resolved")
        self.q_env = {"QCMD": facts["qcmd"], "QHOME": facts["qhome"]}
        # pinned as q's are, so a rollback runs the TorQ that was checked (#3392)
        torq = {"TORQHOME": facts.get("torqhome"), "TORQAPPHOME": facts.get("torqapphome")}
        self.torq_env = {k: v for k, v in torq.items() if v}
        if facts.get("data") == "absent" and not self.cfg.init_data:
            raise DeployError(
                "preflight",
                f"the runtime data directory {self.cfg.data_root} does not exist - pass "
                "--init-data to create it (it is never created implicitly)",
            )
        if facts.get("release_exists"):
            there = f"release {self.release} is already on {self.cfg.ssh} under {self.releases}"
            prune = (
                "`uqs deploy prune --keep 0` removes every release but current, its rollback "
                "target and any still in use (--dry-run lists them)"
            )
            if facts.get("release_status") == "failed" and facts.get("current") != self.release:
                # a rebuild is a new release, and cannot meet an expected_sha256 pin (DEPLOY4-12)
                at = facts.get("release_stage") or "an unknown stage"
                raise DeployError(
                    "preflight",
                    f"{there}, left by an earlier push of it that failed at {at} and never made "
                    f"it current - remove it, then push it again: {prune}",
                )
            raise DeployError(
                "preflight",
                f"{there} - an artifact is deployed to a destination once; build a new one to "
                "redeploy, or, when an earlier push of it failed and it never became current, "
                f"remove it first: {prune}",
            )
        if facts.get("current") and not self.cfg.restart:
            raise DeployError(
                "preflight",
                f"{self.cfg.dest} already runs release {facts['current']} - pass --restart to "
                "stop its processes and replace it",
            )
        if facts.get("locked") and not self.cfg.break_lock:
            raise DeployError(
                "preflight",
                f"another deployment holds {self.lock} ({facts['locked']}). If it died, "
                "--override break-lock --reason REASON removes it - refused while its holder "
                "still beats",
            )
        if facts.get("locked"):
            log.warning(
                "{} is held ({}); --override break-lock will try it", self.lock, facts["locked"]
            )
        return facts

    def previous_processes(self, previous: str) -> tuple[str, list[str], list[str], dict[str, str]]:
        """(profile, what its start ran, its extra processes, the env its start
        needs), from the previous release's report - what to stop, as a rollback
        reads it too (report.started), and what to start it again with (#3179)."""
        out = self.run(
            "restart",
            "reading the previous deployment's report",
            f"cat {q(self.releases)}/{q(previous)}/{REPORT}",
        )
        try:
            prev = deploy_report.read(json.loads(out))
            extra = list(prev.get("extra_processes", []))
            env = deploy_report.start_env(prev)
            return prev["profile"], deploy_report.started(prev), extra, env
        except UNREADABLE_REPORT:
            raise DeployError(
                "restart", f"release {previous} has no readable {REPORT} to say what it runs"
            ) from None

    def locked_state(self) -> dict[str, str]:
        """What the destination holds NOW, read under the lock.

        Preflight's reading is from before the lock: another deployment could
        have activated between the two, and acting on the stale `current`
        would stop and roll back the wrong release. So the decisions that
        depend on it are taken again from this.
        """
        out = self.run(
            "lock",
            "reading the destination under the lock",
            f"if [ -L {q(self.current)} ]; then "
            f'echo "current=$(basename "$(readlink {q(self.current)})")"; fi',
            f"if [ -e {q(self.releases)}/{q(self.release)} ]; then echo release_exists=yes; fi",
        )
        state = dict(line.split("=", 1) for line in out.splitlines() if "=" in line)
        if state.get("release_exists"):
            raise DeployError(
                "lock", f"release {self.release} appeared on the server before the lock was taken"
            )
        if state.get("current") and not self.cfg.restart:
            raise DeployError(
                "lock",
                f"{self.cfg.dest} now runs release {state['current']} - "
                "pass --restart to replace it",
            )
        return state

    def take_lock(self, command: str = "push") -> bool:
        """Hold deploy.lock, recording who holds it (uqs.deploy.lock); with
        --override break-lock, first remove one whose holder has stopped
        beating. True when it broke one."""
        return self.locker.take(command, self.release)

    def read_lock(self, command: str) -> None:
        """A dry run's stand-in for take_lock (#1902): read the lock, take
        nothing. A prune or rollback dry run promises to change nothing, and
        taking the lock writes on the server - `mkdir -p` of dest itself, the
        lock, its owner and heartbeat - and would refuse a real push that
        started meanwhile. Its plan is advisory: the real run decides again,
        under the lock. So a held lock only warns that the plan may be
        overtaken by the deployment holding it; the race the lock prevents
        is between two runs that ACT, and a dry run does not."""
        if held := self.locker.info():
            log.warning(
                "{} --dry-run: another deployment holds {} ({}) - this plan reads the "
                "server as it is now, and may not survive it",
                command,
                self.lock,
                describe(held),
            )

    def beat(self) -> None:
        """Tell a later reader the lock's holder is alive: between stages."""
        self.locker.beat()

    def discard_staging(self, rid: str) -> None:
        """The staging directory goes whatever happened; the release stays."""
        try:
            self.remote.run(
                script(f"rm -rf {q(self.cfg.dest)}/staging/{q(rid)}"),
                self.cfg.command_timeout,
                "cleanup",
            )
        except DeployError as exc:
            log.warning("could not remove the staging directory: {}", redact(str(exc)))

    def release_lock(self) -> None:
        """Remove deploy.lock if this run still holds it (uqs.deploy.lock)."""
        try:
            self.locker.release()
        except DeployError as exc:
            log.warning("could not release {}: {}", self.lock, redact(str(exc)))
