"""A deployment end to end: the run, and the rollback when a stage fails, or
the push is interrupted, after the previous release was stopped. What
--dry-run shows is plan.py's.

No rollback runs over a step that starts or stops processes, or moves
`current`, while it may still be running on the server: one that timed out
on this side, or that Ctrl-C interrupted (remote.Doubt, #2979). Killing the
local ssh does not end it there, and a rollback would stop and start the
same processes beside it. The report says so, and the lock is kept until
the step has ended. Any other step in doubt still rolls back: a rollback
touches only processes and `current`, which that step does not.

The report is handed to `on_result`, never printed here: the command prints
it, as text or - with --json - in its one document (#2125)."""

from __future__ import annotations

import sys
import time
from collections.abc import Callable
from datetime import UTC, datetime

from uqs.deploy import (
    bundled,
    components,
    converted_override,
    fetch,
    hdb,
    overrides,
    site_edits,
)
from uqs.deploy import previous as previous_release
from uqs.deploy.artifact import Artifact, ReleaseError, release_runtime
from uqs.deploy.config import Config, DeployError, load_artifact, redact
from uqs.deploy.lock import LockLost
from uqs.deploy.plan import no_keep, plan
from uqs.deploy.prune import prune_after
from uqs.deploy.remote import Transport
from uqs.deploy.report import Report
from uqs.deploy.rollback import _current as rollback_current
from uqs.deploy.selection import Selection, select_jobs
from uqs.deploy.stages import Deployment
from uqs.logger import get_logger
from uqs.paths import repo_root
from uqs.stack.converted import ATTEMPT_VAR

log = get_logger()


#: What a caller is handed the push's report through, when it ends.
OnReport = Callable[[Report], None]


def deploy(
    cfg: Config,
    remote: Transport,
    *,
    out=sys.stdout,
    on_report: OnReport | None = None,
    on_result: OnReport | None = None,
) -> int:
    """Push `cfg.artifact` to cfg's server; 0 when it deployed (or, as a dry
    run, was planned). `out` takes a dry run's plan; `on_report` the report
    of a push that ran, for the history; `on_result` the report it ended
    with, a dry run's included - status `planned`."""
    local = fetch.resolve(cfg.artifact, repo=cfg.release_repo, root=repo_root())
    log.info("checking {}", local)
    pkg = load_artifact(local)
    if pkg.manifest["dirty"] and not cfg.allow_dirty:
        raise DeployError(
            "artifact",
            f"{pkg.path.name} was built from uncommitted changes (dirty: true) - deploy one "
            "built from a commit, ideally by CI, or pass --override allow-dirty --reason REASON",
        )
    exceptions = overrides.for_artifact(cfg, pkg) + overrides.for_flags(cfg, pkg.manifest["dirty"])
    rid = pkg.release
    dep = Deployment(cfg, remote, pkg.manifest["target"], rid)
    try:
        dep.runtime = release_runtime(pkg.manifest)
    except ReleaseError as exc:
        raise DeployError(exc.stage, str(exc)) from None
    exceptions += bundled.attach(cfg, dep, pkg)
    if cfg.runtime and cfg.runtime != dep.runtime:
        raise DeployError(
            "artifact",
            f"target {cfg.target} runs the {cfg.runtime} runtime, but {pkg.path.name} was built "
            f"for {dep.runtime} - build it with `uqs --runtime {cfg.runtime} deploy build`",
        )
    dep.selection = select_jobs(pkg.manifest, cfg.jobs)
    report = Report(
        release=rid,
        revision=pkg.manifest["revision"],
        artifact={"name": pkg.path.name, "sha256": pkg.sha256},
        dirty=pkg.manifest["dirty"],
        ssh=cfg.ssh,
        dest=cfg.dest,
        profile=cfg.profile,
        jobs=dep.selection.jobs,
        extra_processes=dep.selection.processes,
        bundles=dep.selection.bundles,
        live=cfg.live,
    )

    log.info("preflight on {}{}", cfg.ssh, f" as {cfg.remote_user}" if cfg.remote_user else "")
    dep.check_sudo()
    facts = dep.preflight()
    report.previous_release = facts.get("current")
    report.qversion = facts.get("qversion") or None
    site_edits.refuse_lost_edits(dep, facts.get("current"))  # DEPLOY4-5
    python = pkg.manifest["target"]["python"]
    shipped = bundled.records(dep)
    report.components = components.observed(cfg, facts, python, f"{dep.releases}/{rid}", shipped)
    exceptions += overrides.for_q(cfg, facts.get("qversion", ""))
    exceptions += overrides.for_job_q(cfg, dep.selection, facts)
    exceptions += overrides.for_disk(cfg, facts, pkg.path.stat().st_size)
    report.exceptions = exceptions
    for e in exceptions:
        if e["applied"]:
            log.warning("--{}: {} found, {} required: {}", e["override"], e["observed"],
                        e["requirement"], e["reason"])  # fmt: skip
    if cfg.keep is None:
        log.warning("{}", no_keep(cfg))
    if cfg.dry_run:
        facts = {**facts, "hdb": hdb.planned(dep, pkg.manifest)}
        print(plan(cfg, pkg, rid, facts, dep, exceptions, report.components), file=out)
        report.status, report.stage = "planned", "dry-run"
        if on_result:
            on_result(report)
        return 0
    try:
        code = _run(dep, cfg, pkg, rid, report, facts, on_report)
    except BaseException:
        # An interruption _run settled - rolled back, or deployed with its
        # prune incomplete (#2174) - is shown before it goes on.
        if on_result and report.status != "running":
            on_result(report)
        raise
    if on_result:
        on_result(report)
    return code


def _run(
    dep: Deployment,
    cfg: Config,
    pkg: Artifact,
    rid: str,
    report: Report,
    facts: dict,
    on_report: OnReport | None = None,
) -> int:
    try:
        broke = dep.take_lock()
    except BaseException as exc:
        # Ctrl-C in the round trip: _mkdir has tried RELEASE; the history says so (DEPLOY3-15)
        if not isinstance(exc, DeployError) and on_report:
            report.status, report.stage, report.error = "failed", "interrupted", _describe(exc)
            report.rollback = "nothing to roll back: interrupted while taking the lock"
            on_report(report)
        raise
    said = "a stale holder's lock broken" if broke else "the lock was free"
    overrides.settle(report.exceptions, overrides.BREAK_LOCK, broke, said)
    release: str | None = None
    try:
        state = previous_release.locked_state(dep)
    except BaseException:
        # Ctrl-C too: nothing is changed yet, so nothing holds the lock (#2978)
        dep.release_lock()
        raise
    previous = state.get("current")
    if previous != facts.get("current"):
        log.warning("current changed since preflight: now {}", previous or "none")
    report.previous_release = previous
    prev_profile: str | None = None
    outage = 0.0
    prev_procs: list[str] = []
    prev_extra: list[str] = []
    prev_env: dict[str, str] = {}
    stopped_previous = False
    started = False
    activated = False
    try:
        bundled.install(dep, rid, report)
        log.info("transferring release {}", rid)
        release = dep.transfer(pkg, rid)
        dep.beat()
        log.info("preparing the release environment")
        dep.prepare(release, pkg)
        dep.beat()
        report.profile_processes = dep.resolve_profile(release)
        dep.beat()
        log.info("checking the shared HDB against the release's schema")
        report.hdb = hdb.check(dep, release)
        filled = report.hdb.get("hdb") == "filled"
        said = "missing tables or columns filled" if filled else "nothing to fill"
        overrides.settle(report.exceptions, overrides.FIX_HDB, filled, said)
        dep.beat()
        log.info("offline smoke test")
        dep.smoke(release)
        dep.beat()
        report.checks["smoke"] = "ok"
        start_env: dict[str, str] = {}
        if cfg.accept_converted_release is not None:
            log.warning(
                "--override accept-converted-release: starting release {} on q {}: {}",
                rid,
                facts.get("qversion") or "of unknown version",
                cfg.accept_converted_release,
            )
            record = converted_override.write(dep, release, facts)
            report.exceptions.append(overrides.converted(record))
            start_env[ATTEMPT_VAR] = record["attempt"]
        # Before anything is stopped or started: a push killed outright from
        # here on leaves a release whose report says `running`, which prune
        # will not remove and status reports as a push in progress (#1664).
        dep.write_report(release, report)
        if previous:
            prev_profile, prev_procs, prev_extra, prev_env = previous_release.processes(
                dep, previous
            )
            log.info("stopping release {}'s processes", previous)
            # Set before the stop, not after: a stop that fails part-way has
            # still taken some of them down, and rollback must start them.
            stopped_previous = True
            # The outage starts here: clients of the old processes lose them
            # as the stop runs, and get the new ones once they verify.
            outage = time.monotonic()
            report.downtime = {"stopped_at": _now(), "verified_at": None, "seconds": None}
            dep.uqs(
                f"{dep.releases}/{previous}",
                "restart",
                "stopping the previous processes",
                "stop",
                *prev_procs,
            )
        dep.beat()
        dep.ports_free(release)
        log.info("starting profile {}", cfg.profile)
        started = True
        dep.uqs(
            release,
            "start",
            "starting the profile",
            "start",
            "--profile",
            cfg.profile,
            *dep.selection.processes,
            env=start_env,
        )
        dep.beat()
        log.info("verifying every process answers (up to {}s)", cfg.verify_timeout)
        result = dep.verify(release)
        dep.beat()
        report.processes = result.get("processes", [])
        if not result.get("passed"):
            raise DeployError("verify", result.get("reason") or "verification failed")
        report.checks["verify"] = "ok"
        if report.downtime is not None:
            report.downtime["verified_at"] = _now()
            report.downtime["seconds"] = round(time.monotonic() - outage, 1)
            log.info("downtime: {}s from stopping {} to {} verified", report.downtime["seconds"],
                     previous, rid)  # fmt: skip
        if cfg.live_check:
            log.info("checking {} live, before activation", ", ".join(cfg.live_check))
            dep.live_check(release)
            dep.beat()
            report.checks["live-check"] = "ok"
        if cfg.soak:
            log.info("soaking for {}s: every streaming job must beat, none failing", cfg.soak)
            report.soak = dep.soak(release, [p["process"] for p in report.processes])
            if not report.soak["passed"]:
                raise DeployError("soak", report.soak["reason"])
            report.checks["soak"] = "ok"
        # Recorded BEFORE activation, and fatal if it cannot be: the next
        # upgrade reads this report to know what to stop.
        report.status = "deployed"
        report.stage = "done"
        dep.write_report(release, report, required=True)
        dep.activate(rid)
        # From here the push has succeeded: the new release is verified and
        # `current`. Nothing after this may roll it back (#2174).
        activated = True
        if cfg.keep is not None:
            prune_after(dep, report, cfg.keep)
    except LockLost as exc:
        # Another run holds the lock now: rolling back would stop or start
        # processes beside it. Stop, and say so (#2978).
        report.status = "failed"
        report.stage = exc.stage
        report.error = str(exc)
        log.error("STOPPED: {}", redact(str(exc)))
        report.rollback = "not rolled back: the lock is another run's now - check by hand"
    except DeployError as exc:
        # never after activation: prune_after catches every DeployError
        report.status = "failed"
        report.stage = exc.stage
        report.error = str(exc)
        log.error("FAILED at {}: {}", exc.stage, redact(str(exc)))
        report.rollback = "rollback interrupted - the previous release may be down: check it"
        names = _read_current(dep) if exc.stage == "activate" and not dep.locker.in_doubt else ""
        if names == rid:  # the answer was lost, not the move: the verified release is current (W5)
            activated = True
            report.status, report.stage, report.error = "deployed", "done", ""
            report.rollback = "not needed"
            log.warning("activation reported a failure but current names {}: kept", rid)
        elif names is None:
            report.rollback = f"not rolled back: could not read what current names ({exc})"
        else:
            report.rollback = _rollback(
                dep, release, started, stopped_previous, previous,
                (prev_profile, prev_extra, prev_env),
            )  # fmt: skip
    except BaseException as exc:
        if activated:
            raise  # deployed; prune_after recorded the prune as interrupted
        # Ctrl-C in the verify wait, or a bug's KeyError: the previous release
        # may already be down, so it is rolled back as a failed stage is, and
        # then the interruption goes on to the caller (#1664).
        report.status = "failed"
        report.stage = "interrupted"
        report.error = _describe(exc)
        log.error("INTERRUPTED: {}", redact(report.error))
        report.rollback = "rollback interrupted - the previous release may be down: check it"
        report.rollback = _rollback(
            dep, release, started, stopped_previous, previous, (prev_profile, prev_extra, prev_env)
        )
        raise
    finally:
        try:
            dep.write_report(release, report)
            dep.discard_staging(rid)
        finally:  # Ctrl-C in the writes must not keep the lock or lose the history (W8)
            try:
                dep.release_lock()
            finally:
                if on_report:  # the workstation's deployment history (#956)
                    on_report(report)
    return 0 if report.status == "deployed" else 1


def _read_current(dep: Deployment) -> str | None:
    """The release `current` names now ("" none), or None when it cannot be read back."""
    try:
        return rollback_current(dep)
    except DeployError:
        return None


def _describe(exc: BaseException) -> str:
    return ": ".join(filter(None, (type(exc).__name__, str(exc))))


def _now() -> str:
    return datetime.now(UTC).isoformat(timespec="seconds")


def _rollback(dep, release, started, stopped_previous, previous, prev) -> str:
    """Stop what the failed release started, and bring the previous one back:
    its profile and the sidecar processes it ran beside it (`prev`). It beats
    between steps, as the push does, so a slow rollback never looks dead - and
    stops where it is if the lock turns out to be another run's (#2978) - and
    does not start over a fenced step still in doubt on the server (#2979)."""
    doubt = dep.locker.in_doubt
    if doubt is not None and doubt.destructive:
        log.error("NOT ROLLED BACK: {}", doubt.not_rolled_back())
        return doubt.not_rolled_back() + (f"; current still names {previous}" if previous else "")
    notes: list[str] = []
    try:
        _rolling_back(dep, release, started, stopped_previous, previous, prev, notes)
    except LockLost as exc:
        notes.append(f"STOPPED rolling back: {exc}")
    return "; ".join(notes) or "nothing to roll back"


def _racing(dep) -> str:
    """Why a rollback must not go on: a step that moves processes may still be running (#2979)."""
    doubt = dep.locker.in_doubt
    return doubt.not_rolled_back() if doubt is not None and doubt.destructive else ""


def _rolling_back(dep, release, started, stopped_previous, previous, prev, notes) -> None:
    prev_profile, prev_extra, prev_env = prev
    if started and release:
        try:
            dep.uqs(release, "rollback", "stopping the new processes", "stop",
                    *dict.fromkeys([*dep.members, *dep.selection.processes]))  # fmt: skip
            notes.append("stopped the new release's processes")
        except LockLost:
            raise
        except DeployError as exc:
            notes.append(f"FAILED to stop the new release's processes: {exc}")
            if _racing(dep):  # that stop may still run: a restart would race it (W7)
                notes.append(_racing(dep))
                return
        dep.beat()
    if stopped_previous and previous and prev_profile:
        prev_release = f"{dep.releases}/{previous}"
        try:
            dep.uqs(
                prev_release,
                "rollback",
                "restarting the previous processes",
                "start",
                "--profile",
                prev_profile,
                *prev_extra,
                env=prev_env,  # the token of an override it was accepted under (#3179)
            )
        except LockLost:
            raise
        except DeployError as exc:
            notes.append(f"FAILED to restart release {previous}: {exc}")
        else:
            dep.beat()
            # A start command that returned is not a recovery: the previous
            # release's own verifier, with its own deploy.env, must pass.
            try:
                sel = Selection(processes=prev_extra)
                result = dep.verify(prev_release, prev_profile, "rollback", sel)
            except DeployError as exc:
                result = {"passed": False, "reason": str(exc)}
            if result.get("passed"):
                notes.append(f"restarted and verified release {previous}'s profile {prev_profile}")
            else:
                notes.append(
                    f"FAILED to verify release {previous} after restarting {prev_profile}: "
                    + str(result.get("reason") or "verification failed")
                )
    if previous:
        notes.append(f"current still names {previous}")
