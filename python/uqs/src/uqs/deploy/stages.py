"""The stages that change the server: transfer, prepare, smoke, start,
verify, activate - and writing the report (deploy/report.py) a deployment
leaves in its release."""

from __future__ import annotations

import json
import time
from pathlib import Path

from uqs.deploy import kafka, python_runtime
from uqs.deploy.artifact import Artifact
from uqs.deploy.config import (
    REPLACE_PY,
    REPORT,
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
from uqs.deploy.remote import diagnostic, q, script
from uqs.deploy.report import Report
from uqs.deploy.selection import Selection, smoke_args, verify_command
from uqs.deploy.server import Server
from uqs.logger import get_logger

log = get_logger()

#: Run from the release with its deploy.env, after a soak that began at
#: argv[1] (epoch seconds, the server's clock): a verdict for each streaming
#: process among argv[2] (comma-separated), from the release's own
#: stream_health reader and pipeline registry. .z.p, which each record's `at`
#: is, is UTC; .j.j writes it `2026-11-09T11:35:54.823627317` on KDB-X and
#: with a `D` for the `T` on PeachQ, and fromisoformat takes either (#2392).
#: `failing` is only "a batch failed since the previous beat", so a job is
#: also failing when its `last_failure_at` (`string .z.p`, dotted:
#: `2026.11.09D14:57:46.381332562`) falls inside the soak (#2474).
SOAK_PY = r"""
import json, sys
from datetime import UTC, datetime
from uqs.model.pipeline import PipelineKind
from uqs.model.registry import PIPELINES
from uqs.paths import default_paths
from uqs.stack import stream_health
since = float(sys.argv[1])
started = {p for p in sys.argv[2].split(",") if p}
streaming = {p.procname for p in PIPELINES if p.kind is not PipelineKind.BACKFILL}
records = stream_health.read(default_paths())
out = {}
def epoch(text):
    day, clock = text[:10].replace(".", "-"), text[11:]
    stamp, _, fraction = clock.partition(".")
    at = datetime.fromisoformat(f"{day}T{stamp}.{(fraction or '0')[:6].ljust(6, '0')}")
    return at.replace(tzinfo=UTC).timestamp()
def verdict(r):
    if r is None:
        return "no beat", "it wrote no stream_health record"
    if epoch(str(r.get("at", ""))) < since:
        return "no beat", f"its last record is from {r['at']}, before the soak"
    failed_at = str(r.get("last_failure_at") or "")
    if r.get("failing") or (failed_at and epoch(failed_at) >= since):
        return "failing", f"{r.get('failed')} batch(es) failed, last: {r.get('last_error')}"
    return "ok", f"{r.get('ok')} batch(es), none failed during the soak"
for proc in sorted(started & streaming):
    v, detail = verdict(records.get(proc))
    out[proc] = {"verdict": v, "detail": detail}
print(json.dumps(out))
"""


class Deployment(Server):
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
        upload = (
            self.run_as_login(
                "transfer",
                "creating a private upload directory",
                "mktemp -d /tmp/uqf-upload.XXXXXX",
            )
            .strip()
            .splitlines()[-1]
        )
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
            f"mkdir -p {q(staging)} {q(self.releases)}",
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
            f"test ! -e {q(release)} || {{ echo 'release {rid} already exists' >&2; exit 1; }}",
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
        lines = [
            f"cd {q(release)}",
            "cat > deploy.env <<'DEPLOYENV'",
            *self.env_lines(),
            # the native Kafka client the release carries (#1515): its own
            # copy for every process, ahead of the server's libraries
            *(kafka.env_lines(release) if pkg.manifest.get("kafka") else []),
            f"if [ -f {q(secrets)} ]; then set -a; . {q(secrets)}; set +a; fi",
            # the private ODBC setup: its overlay QHOME, driver registry and
            # libraries, for every process the release starts
            *([f". {q(c.odbc_home)}/current/env.sh"] if c.odbc_home else []),
            "DEPLOYENV",
            # -L: a symlinked file is judged by its target's mode, never the link's 0777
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
            self.members = [str(p) for p in json.loads(out)["processes"]]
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

    def soak(self, release: str, processes: list[str]) -> dict:
        """Let data flow for --soak seconds, then judge every started
        streaming job by its own stream_health record (#832), read by the
        release's own code (SOAK_PY). A job that is failing, or wrote no record
        since the soak began - on the server's clock - fails it."""
        seconds = self.cfg.soak or 0
        since = self.run("soak", "reading the server's clock", "date +%s").strip()
        time.sleep(seconds)
        out = self.run(
            "soak",
            "reading the streaming jobs' health",
            *self.in_release(
                release,
                f".venv/bin/python -c {q(SOAK_PY)} {q(since.splitlines()[-1])} "
                f"{q(','.join(processes))}",
            ),
        )
        try:
            jobs = json.loads(out.strip().splitlines()[-1])
        except UNPARSED:
            raise DeployError("soak", "the soak check printed no result") from None
        bad = {p: j for p, j in jobs.items() if j["verdict"] != "ok"}
        result = {"seconds": seconds, "passed": not bad, "jobs": jobs}
        if bad:
            why = "; ".join(f"{p}: {j['verdict']} - {j['detail']}" for p, j in sorted(bad.items()))
            result["reason"] = why
        return result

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
        raise DeployError("ports", f"ports the profile needs are already in use: {what}")

    def activate(self, rid: str) -> None:
        self.run(
            "activate",
            "moving current to the new release",
            f"ln -sfn releases/{q(rid)} {q(self.cfg.dest)}/.current.new",
            f"python3 -c {q(REPLACE_PY)} {q(self.cfg.dest)}/.current.new {q(self.current)}",
            fenced=True,
        )

    def write_report(self, release: str | None, report: Report, *, required: bool = False) -> None:
        """The report into the release. `required` before activation: the next
        upgrade reads it to know which processes to stop, so a release without
        one must never become `current`. Afterwards a failed write is logged."""
        if release is None:
            return
        body = json.dumps(report.as_dict(), indent=2)
        try:
            self.run(
                "report" if required else (report.stage or "report"),
                "writing the report",
                f"cat > {q(release)}/{REPORT}.new <<'DEPLOYREPORT'",
                body,
                "DEPLOYREPORT",
                f"python3 -c {q(REPLACE_PY)} {q(release)}/{REPORT}.new {q(release)}/{REPORT}",
            )
        except DeployError as exc:
            if required:
                raise DeployError("report", f"could not record the deployment: {exc}") from None
            log.warning("could not write the report on the server: {}", redact(str(exc)))
