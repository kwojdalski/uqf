"""The stages that change the server: transfer, prepare, smoke, start,
verify, activate - and writing the report (deploy/report.py) a deployment
leaves in its release."""

from __future__ import annotations

import json
from pathlib import Path

from uqs.deploy import kafka, left_running, python_runtime
from uqs.deploy.artifact import Artifact
from uqs.deploy.config import (
    REPLACE_PY,
    SECRETS,
    SHA256_PY,
    SMOKE_MARKER,
    UNPARSED,
    UNPARSED_BUSY,
    VERIFY_MARKER,
    WRITE_NEW_PY,
    DeployError,
    redact,
    shared_config_lines,
)
from uqs.deploy.remote import diagnostic, document, q, script
from uqs.deploy.report import Report, write_lines
from uqs.deploy.selection import Selection, smoke_args, verify_command
from uqs.deploy.soak import Soaking
from uqs.logger import get_logger

log = get_logger()

#: secrets.env read as data, never run as shell: prints an `export NAME='value'` line
#: per assignment for deploy.env to eval, or names the line it cannot read and exits 1.
#: The dotenv shape people write: blank lines and `#` comments skipped, leading
#: whitespace and `export ` dropped, one pair of surrounding quotes taken off, an
#: unquoted value's trailing whitespace and ` # comment` dropped; `$` and backticks kept
#: as written. A refusal names the line and variable, never the value. Python 3.8+.
SECRETS_PY = r"""
import re, shlex, sys
path = sys.argv[1]
assign = re.compile(r"(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)")
out = []
with open(path, encoding="utf-8") as fh:
    for n, raw in enumerate(fh, 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = assign.fullmatch(line)
        if m is None:
            sys.exit("%s line %d: not a NAME=VALUE line" % (path, n))
        name, value = m.groups()
        if value[:1] in ("'", '"'):
            end = value.find(value[0], 1)
            rest = value[end + 1:].strip() if end > 0 else ""
            if end < 0 or (rest and not rest.startswith("#")):
                sys.exit("%s line %d: the quote that opens %s's value is not closed where "
                         "the value ends" % (path, n, name))
            value = value[1:end]
        else:
            value = re.sub(r"\s+#.*$", "", value).rstrip()
        out.append("export %s=%s" % (name, shlex.quote(value)))
print("\n".join(out))
"""


class Deployment(Soaking):
    """Every stage, on top of what Server reads and locks."""

    def upload(self, local: Path, staging: str) -> str:
        """The archive into `staging`, as the service user; its path there.

        Without --remote-user, scp writes it straight in. With one, scp can
        only write as the login user: into a private directory of its own
        (mktemp -d is mode 0700), from which svc copies it with a single
        sudo call that creates a NEW file and reads the bytes from stdin -
        no chmod, no chown, nothing anyone else can read. The upload
        directory goes in `finally`, whatever happened.
        """
        remote_archive = f"{staging}/{local.name}"
        user = self.cfg.remote_user
        if not user:
            self.remote.put(local, remote_archive, self.cfg.command_timeout, "transfer")
            return remote_archive
        made = self.run_as_login(
            "transfer", "creating a private upload directory", "mktemp -d /tmp/uqf-upload.XXXXXX"
        )
        upload = (made.strip().splitlines() or [""])[-1]  # no output is refused below (W13)
        if not upload.startswith("/tmp/uqf-upload."):
            raise DeployError("transfer", f"mktemp returned {upload!r}, not an upload directory")
        try:
            uploaded = f"{upload}/{local.name}"
            self.remote.put(local, uploaded, self.cfg.command_timeout, "transfer")
            self.run_as_login(
                "transfer",
                f"handing the archive to {user}",
                f"sudo -n -u {q(user)} -- python3 -c {q(WRITE_NEW_PY)} {q(remote_archive)} "
                f"< {q(uploaded)}",
            )
        finally:
            try:
                self.run_as_login("cleanup", "removing the upload directory", f"rm -rf {q(upload)}")
            except DeployError as exc:
                log.warning(
                    "could not remove the upload directory {}: {}", upload, redact(str(exc))
                )
        return remote_archive

    def transfer(self, pkg: Artifact, rid: str) -> str:
        """Upload the archive, check it and extract it into releases/<rid>.

        Whole or not at all, as runtime_install does for a runtime (#2442):
        tar writes into a hidden releases/.<rid>.partial - cleared first, in
        case an interrupted attempt left one, and removed by a trap if this
        one fails - and only a complete tree is renamed into place. A failed
        extraction so leaves no releases/<rid>, and the push can be retried; a push
        that fails after this leaves releases/<rid>, which preflight then names.
        """
        staging = f"{self.cfg.dest}/staging/{rid}"
        release = f"{self.releases}/{rid}"
        partial = f"{self.releases}/.{rid}.partial"
        self.run(
            "transfer",
            "creating the staging directory",
            # emptied first: a killed push of this artifact left its archive, which the
            # --remote-user upload's create-only write refuses
            f"rm -rf {q(staging)} && mkdir -p {q(staging)} {q(self.releases)}",
        )
        remote_archive = self.upload(pkg.path, staging)
        self.run(
            "transfer",
            "checking the archive and extracting it",
            f"got=$(python3 -c {q(SHA256_PY)} {q(remote_archive)})",
            f'if [ "$got" != {q(pkg.sha256)} ]; then',
            '  echo "checksum mismatch: the archive arrived as $got" >&2',
            f"  rm -rf {q(staging)}; exit 1",
            "fi",
            f"test ! -e {q(release)} || "
            f"{{ echo {q(f'release {rid} already exists')} >&2; exit 1; }}",
            f"rm -rf {q(partial)}",
            f"trap {q(f'rm -rf {q(partial)}')} EXIT",
            f"mkdir {q(partial)}",
            f"tar -xzf {q(remote_archive)} -C {q(partial)}",
            f"mv {q(partial)} {q(release)}",
            f"rm -rf {q(staging)}",
        )
        return release

    def prepare(self, release: str, pkg: Artifact) -> None:
        c = self.cfg
        py = pkg.manifest["python"]
        secrets = f"{self.shared_config}/{SECRETS}"
        # the frontend reads its stack - the web/dist it serves at /ui, the gateway - from here
        web = bool(pkg.manifest.get("frontend"))
        front = [f"export UQF_FRONTEND_STACK_ROOT={q(release)}"] if web else []
        lines = [
            f"cd {q(release)}",
            "cat > deploy.env <<'DEPLOYENV'",
            *self.env_lines(),
            # the native Kafka client the release carries (#1515): its own
            # copy for every process, ahead of the server's libraries
            *(kafka.env_lines(release) if pkg.manifest.get("kafka") else []),
            *front,
            # read as data, never run as shell (SECRETS_PY): a `$`, a backtick or a
            # space in a password reaches the processes as written
            f"if [ -f {q(secrets)} ]; then _uqf_env=$(python3 -c {q(SECRETS_PY)} {q(secrets)})"
            ' || { return 1 2>/dev/null || exit 1; }; eval "$_uqf_env"; unset _uqf_env; fi',
            # the private ODBC setup: its overlay QHOME, driver registry and
            # libraries, for every process the release starts
            *([f". {q(c.odbc_home)}/current/env.sh"] if c.odbc_home else []),
            "DEPLOYENV",
            # -L: a symlinked file is judged by its target's mode, never the link's 0777
            # a line it cannot read is refused here, by number, not by a later step
            f"if [ -f {q(secrets)} ]; then python3 -c {q(SECRETS_PY)} {q(secrets)} >/dev/null"
            " || exit 1; fi",
            f'if [ -f {q(secrets)} ] && [ -n "$(find -L {q(secrets)} -perm /077)" ]; then',
            f"  echo {q(f'{secrets} may be read by others - make it owner-only')} >&2; exit 1",
            "fi",
        ]
        if c.init_data:
            lines.append(f"mkdir -p {q(c.data_root)}")
        missing = q(f"no runtime data directory {c.data_root}")
        lines.append(f"test -d {q(c.data_root)} || {{ echo {missing} >&2; exit 1; }}")
        lines += shared_config_lines(self.shared_config, self.current)
        # OFFLINE, from the artifact's wheels: the dependencies with their
        # locked hashes required, then uqs itself, which the lock does not pin.
        # A bundled Python makes .venv itself, with -m venv and pip: no uv.
        lines.append("export UV_OFFLINE=1")
        rt = self.python_runtime
        if rt is not None:
            interpreter = rt.interpreter(rt.directory(c.dest))
            lines += python_runtime.venv_lines(interpreter, py)
            self.run("prepare", "installing the release's Python environment offline", *lines)
            return self.kafka_ready(release, pkg)
        offline = ["--quiet", "--offline", "--no-index", "--python", ".venv/bin/python"]
        lines += [
            f"uv venv --quiet --python {q(self.target['python'])} .venv",
            " ".join(
                [
                    "uv pip install",
                    *offline,
                    "--find-links",
                    q(py["wheel_dir"]),
                    "--require-hashes",
                    "-r",
                    q(py["requirements"]),
                ]
            ),
            " ".join(["uv pip install", *offline, "--no-deps", q(py["app_wheel"])]),
            # what --frontend adds (uqs.deploy.frontend), its dependencies locked above
            *(
                " ".join(["uv pip install", *offline, "--no-deps", q(w)])
                for w in py.get("extra_wheels", [])
            ),
        ]
        self.run("prepare", "installing the release's Python environment offline", *lines)
        self.kafka_ready(release, pkg)

    def kafka_ready(self, release: str, pkg: Artifact) -> None:
        if pkg.manifest.get("kafka"):  # before anything starts, or reads the HDB
            log.info("{}", self.kafka_check(release))

    def kafka_check(self, release: str) -> str:
        """Load the release's kfk in the server's q, with no broker (#1515):
        the library and every library it needs resolve, before any process
        starts. Returns the line naming librdkafka's version."""
        out = self.run(
            "kafka",
            "loading the release's native Kafka client",
            *self.in_release(release, *kafka.load_check_lines(self.cfg.smoke_timeout)),
            timeout=self.cfg.smoke_timeout + 30,
        )
        if kafka.LOAD_MARKER not in out:
            raise DeployError("kafka", f"the kfk load check printed no {kafka.LOAD_MARKER}")
        return out.strip().splitlines()[-1]

    #: the profile's members as the release's own uqs resolved them (#3578)
    members: list[str] | None = None

    def resolve_profile(self, release: str) -> list[str]:
        """The members of the deployment's profile, from the release's own uqs, so
        what the push records and starts is the release's answer, not this machine's."""
        out = self.uqs(
            release, "profile", "resolving the profile's members",
            "profile", "show", self.cfg.profile, "--json",
        )  # fmt: skip
        try:
            self.members = [str(p) for p in document(out)["processes"]]
        except ValueError, KeyError, TypeError:
            raise DeployError(
                "profile",
                f"the release's `uqs profile show` printed no process list: {out[:200]!r}",
            ) from None
        return self.members

    def smoke(self, release: str) -> None:
        args = (
            smoke_args(self.cfg.profile, self.selection)
            if self.members is None
            else ["-procs", *dict.fromkeys([*self.members, *self.selection.processes])]
        )
        out = self.run(
            "smoke",
            "the offline smoke test",
            *self.in_release(
                release,
                f'timeout {self.cfg.smoke_timeout} "$QCMD" scripts/deploy/smoke.q -q '
                + " ".join(q(a) for a in args),
            ),
            timeout=self.cfg.smoke_timeout + 30,
        )
        if SMOKE_MARKER not in out:
            raise DeployError("smoke", f"the smoke test exited 0 without printing {SMOKE_MARKER}")

    def uqs(
        self,
        release: str,
        stage: str,
        what: str,
        *args: str,
        timeout: int | None = None,
        env: dict[str, str] | None = None,
    ) -> str:
        argv = " ".join(q(a) for a in args)
        prefix = "".join(f"{k}={q(v)} " for k, v in (env or {}).items())
        # every caller starts or stops processes: fenced (#2978)
        return self.run(
            stage,
            what,
            *self.in_release(release, f"{prefix}.venv/bin/uqs {argv}"),
            timeout=timeout,
            fenced=True,
        )

    def verify(
        self,
        release: str,
        profile: str | None = None,
        stage: str = "verify",
        sel: Selection | None = None,
    ) -> dict:
        """Run the release's own verifier, from its own environment. `sel` is
        what it checks beyond the profile: this deployment's own selection,
        with --live when asked, unless another is given - a rollback's."""
        live = self.cfg.live if sel is None else False
        command = verify_command(
            profile or self.cfg.profile,
            self.selection if sel is None else sel,
            live,
            timeout=self.cfg.verify_timeout,
        )
        r = self.remote.run(
            script(*self.in_release(release, command)), self.cfg.verify_timeout + 60, stage
        )
        lines = [ln for ln in (r.stdout or "").splitlines() if ln.strip()]
        try:
            result = json.loads(lines[-2])
            if not isinstance(result, dict):  # `[]` or `5` is no result either (W14)
                raise ValueError(result)
        except UNPARSED:
            said = f"the verifier printed no result: {diagnostic(r)}"
            result = {"passed": False, "reason": said, "processes": []}
        if r.returncode or not lines or lines[-1] != VERIFY_MARKER or not result.get("passed"):
            result["passed"] = False
        return result

    def live_check(self, release: str) -> None:
        """Check the named sources live, from the release, with the stack up:
        a check that needs the running gateway can only run now."""
        c = self.cfg
        names = " ".join(q(s) for s in c.live_check)
        r = self.remote.run(
            script(
                *self.in_release(
                    release,
                    f".venv/bin/uqs config sources check {names} --timeout {c.live_check_timeout}",
                )
            ),
            c.live_check_timeout + 60,
            "live-check",
        )
        if r.returncode:  # 1 is a source's own failure; any other, the check's (#3403)
            why = "a source failed" if r.returncode == 1 else f"exit {r.returncode}"
            raise DeployError("live-check", f"the live check failed ({why}):\n" + diagnostic(r, 20))

    def ports_free(self, release: str) -> None:
        sel = Selection(processes=self.selection.processes)
        command = verify_command(self.cfg.profile, sel, False, "--ports-free")
        r = self.remote.run(
            script(*self.in_release(release, command)), self.cfg.command_timeout, "ports"
        )
        lines = [ln for ln in (r.stdout or "").splitlines() if ln.strip()]
        if r.returncode == 0 and lines and lines[-1] == VERIFY_MARKER:
            return
        try:
            busy = json.loads(lines[-2])["busy"]
            what = ", ".join(f"{name} ({port})" for name, port in busy.items())
        except UNPARSED_BUSY:
            said = diagnostic(r) or "no output"
            raise DeployError(
                "ports", f"the release's port check failed (exit {r.returncode}): {said}"
            ) from None
        raise DeployError(
            "ports",
            f"ports the profile needs are already in use: {what}{left_running.holding(self)}",
        )

    def activate(self, rid: str, deployed: dict | None = None) -> None:
        """Move `current` to `rid`. `deployed`, a push's report, becomes the release's
        in the same step, after the move: a push killed here never leaves one that
        says deployed while `current` names another release."""
        move = [
            f"ln -sfn releases/{q(rid)} {q(self.cfg.dest)}/.current.new",
            f"python3 -c {q(REPLACE_PY)} {q(self.cfg.dest)}/.current.new {q(self.current)}",
        ]
        if deployed is not None:
            move = write_lines(f"{self.releases}/{rid}", deployed, *move)
        self.run("activate", "moving current to the new release", *move, fenced=True)

    def write_report(self, release: str | None, report: Report, *, required: bool = False) -> None:
        """The report into the release. `required` before activation: the next
        upgrade reads it to know which processes to stop, so a release without
        one must never become `current`. Afterwards a failed write is logged."""
        if release is None:
            return
        try:
            self.run(
                "report" if required else (report.stage or "report"),
                "writing the report",
                *write_lines(release, report.as_dict()),
            )
        except DeployError as exc:
            if required:
                raise DeployError("report", f"could not record the deployment: {exc}") from None
            log.warning("could not write the report on the server: {}", redact(str(exc)))
