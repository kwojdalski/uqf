"""The plan `uqs deploy push --dry-run` shows: the overrides asked for, the
components the release runs on, the payload, every step and where each
setting came from - split from driver.py, which runs it."""

from __future__ import annotations

from uqs.deploy import components, kafka, overrides
from uqs.deploy.artifact import Artifact
from uqs.deploy.config import Config
from uqs.deploy.selection import Selection, smoke_args, verify_args
from uqs.deploy.stages import Deployment


def _torq_home(cfg: Config, dep: Deployment, facts: dict[str, str]) -> str:
    """The TorQ the release runs: the bundled runtime's, --torq-home, or the
    server account's TORQHOME, which preflight found (a release ships none)."""
    if dep.torq_runtime is not None:
        return f"{dep.torq_runtime.homes(cfg.dest)[0]} (bundled)"
    if cfg.torq_home:
        return cfg.torq_home
    return f"{facts['torqhome']} (the server's TORQHOME)" if facts.get("torqhome") else "?"


def plan(
    cfg: Config,
    pkg: Artifact,
    rid: str,
    facts: dict[str, str],
    dep: Deployment,
    exceptions: list[dict] | None = None,
    found: dict[str, dict] | None = None,
) -> str:
    """What --dry-run shows: the overrides asked for, first, then the
    components found (`found`, components.observed), the payload, the
    commands and the planned restart."""
    previous = facts.get("current")
    restart = (
        f"stop release {previous}'s processes, then start {rid}'s on the same ports"
        if previous
        else "nothing running to replace"
    )
    release = f"{dep.releases}/{rid}"
    sel = dep.selection
    exported = ", ".join(line.split("=", 1)[0].removeprefix("export ") for line in dep.env_lines())
    steps = [
        "identity  "
        + (
            f"ssh/scp as {cfg.ssh}; every step below as {cfg.remote_user} "
            f"(sudo -n -iu {cfg.remote_user})"
            if cfg.remote_user
            else f"ssh/scp and every step as {cfg.ssh}"
        ),
        "q         "
        + f"QHOME={facts.get('qhome', '?')} ({facts.get('qhome_from', '?')}), "
        + f"QCMD={facts.get('qcmd', '?')} ({facts.get('qcmd_from', '?')}) - "
        + (
            "installed under the lock, and run once there"
            if dep.q_runtime is not None
            else "resolved and run once in preflight"
        ),
        "torq      "
        + f"TORQHOME={_torq_home(cfg, dep, facts)}, launcher "
        + (cfg.torq_launcher or "$TORQHOME/torq.sh"),
        "lock      " + f"mkdir {dep.lock}",
        "transfer  "
        + (
            f"scp {pkg.path.name} to a private upload directory, then {cfg.remote_user} "
            f"copies it into {cfg.dest}/staging/{rid}/ (sha256 {pkg.sha256})"
            if cfg.remote_user
            else f"scp {pkg.path.name} {cfg.ssh}:{cfg.dest}/staging/{rid}/ (sha256 {pkg.sha256})"
        ),
        "prepare   "
        + f"{release}: deploy.env ({exported}); offline install of "
        + f"{pkg.manifest['python']['wheels']} wheels{kafka.plan_note(release, pkg.manifest)}"
        + (
            f", into a .venv made from the bundled Python {dep.python_runtime.version} "
            "by -m venv and pip (no uv)"
            if dep.python_runtime is not None
            else ""
        ),
        "hdb       " + facts.get("hdb", "not judged"),
        "smoke     "
        + " ".join(["q scripts/deploy/smoke.q", *smoke_args(cfg.profile, sel)])
        + f" (timeout {cfg.smoke_timeout}s), then uqs start --dry-run",
        "restart   " + restart,
        "ports     "
        + " ".join(
            [
                f"uqs deploy check --profile {cfg.profile} --ports-free",
                *verify_args(Selection(processes=sel.processes), False),
            ]
        ),
        "start     " + " ".join(["uqs start --profile", cfg.profile, *sel.processes]),
        "verify    "
        + " ".join(
            [
                f"uqs deploy check --profile {cfg.profile} --verify-timeout {cfg.verify_timeout}",
                *verify_args(sel, cfg.live),
            ]
        ),
        *(
            [
                "live-chk  uqs config sources check "
                + " ".join(cfg.live_check)
                + f" --timeout {cfg.live_check_timeout}"
                + (f" (ODBC from {cfg.odbc_home})" if cfg.odbc_home else "")
            ]
            if cfg.live_check
            else []
        ),
        *(
            [
                f"soak      {cfg.soak}s of data, then every started streaming job must have "
                "beaten with no batch failing (stream_health)"
            ]
            if cfg.soak
            else []
        ),
        "activate  " + f"{dep.current} -> releases/{rid}",
        *(
            [
                f"prune     all but the newest {cfg.keep} releases - never current, the one "
                "a rollback returns to, or one still running"
            ]
            if cfg.keep is not None
            else [f"prune     nothing - {no_keep(cfg)}"]
        ),
    ]
    size = pkg.path.stat().st_size
    t = pkg.manifest["target"]
    return "\n".join(
        [
            *overrides.plan_lines(cfg, exceptions or []),
            *(components.plan_lines(cfg, found) if found else []),
            f"release {rid}: revision {pkg.manifest['revision']}"
            + (" (with uncommitted changes)" if pkg.manifest["dirty"] else ""),
            f"artifact: {pkg.path.name}, {len(pkg.files)} files, {size} bytes compressed, "
            f"sha256 {pkg.sha256}",
            f"target: {t['os']}/{t['arch']}, Python {t['python']} - "
            f"the server reports {facts.get('os', '?')}/{facts.get('arch', '?')}, "
            f"Python {facts.get('python', '?')}",
            f"data: {cfg.data_root} ({facts.get('data', 'unknown')}"
            + (", created by --init-data" if facts.get("data") == "absent" else "")
            + ")",
            *_selection_lines(sel, cfg.live),
            *_source_lines(cfg),
            "planned:",
            *[f"  {s}" for s in steps],
        ]
    )


def no_keep(cfg: Config) -> str:
    """The warning for a push that sets no keep (#2743): each release keeps
    its own .venv, and none is ever removed."""
    how = (
        f"set `keep = N` in {cfg.target}'s deploy_targets.toml entry, or pass --keep N"
        if cfg.target
        else "pass --keep N"
    )
    return f"no keep is set, so old releases - each with its own .venv - are never pruned; {how}"


def _source_lines(cfg: Config) -> list[str]:
    """Where each setting came from, when a target supplied any (#873): the
    layers lowest first - defaults, environment, target, flags (#1557)."""
    if not cfg.target:
        return []
    by: dict[str, list[str]] = {}
    for key, source in sorted(cfg.sources.items()):
        by.setdefault(source, []).append(key)
    layers = ("defaults", "environment ", "target ", "--")
    order = sorted(
        by, key=lambda s: (next((i for i, p in enumerate(layers) if s.startswith(p)), 4), s)
    )
    return [f"settings: {', '.join(by[source])} from {source}" for source in order]


def _selection_lines(sel: Selection, live: bool) -> list[str]:
    """The bundles, the jobs and the processes they add, for the plan."""
    lines = [
        f"bundle: {name} {b['version']}"
        + (f" ({b['revision']['commit'][:12]})" if b.get("revision") else " (no revision)")
        for name, b in sel.bundles.items()
    ]
    if sel.jobs:
        lines.append(
            f"jobs: {', '.join(sel.jobs)} -> beside the profile: {' '.join(sel.processes)}"
        )
    elif sel.bundles:
        lines.append("jobs: none selected (--jobs) - no sidecar job starts")
    if sel.workers:
        lines.append(f"workers installed, never run: {', '.join(sel.workers)}")
    lines.append(
        "sources: "
        + ("live only - a missing credential is refused (--live)" if live else "a source with "
           "no credential reads its fixture (pass --live to refuse instead)")
    )  # fmt: skip
    return lines
