"""The report a deployment leaves in its release, deploy-report.json: what
was deployed, how each stage went, and what it ran on. The next upgrade
reads it to know what to stop; this machine's history keeps a copy.

The ssh destination is `ssh`, as the flag, the target file, the history and
`deploy status` name it (#2123). A report written before then names it
`host`, and a release from then may still be on a server: `read` takes both,
and a report is only ever written as `ssh`."""

from __future__ import annotations

import json
from dataclasses import dataclass, field

from uqs.deploy.config import REPLACE_PY, REPORT, redact
from uqs.deploy.remote import q
from uqs.stack.converted import ATTEMPT_VAR


@dataclass
class Report:
    release: str
    revision: str
    #: the artifact deployed: its file name and the sha256 the server checked
    #: its bytes against (#1557), whether or not a pin or an override named it
    artifact: dict[str, str]
    dirty: bool
    ssh: str
    dest: str
    profile: str
    status: str = "running"
    #: the profile's members as this push resolved them when it started the release
    #: (#3239): what a later stop reads, so another uqs never resolves it differently
    profile_processes: list[str] = field(default_factory=list)
    stage: str = ""
    error: str = ""
    previous_release: str | None = None
    processes: list[dict] = field(default_factory=list)
    checks: dict[str, str] = field(default_factory=dict)
    rollback: str = "not needed"
    #: --jobs, the processes they added beside the profile, and the bundles
    jobs: list[str] = field(default_factory=list)
    extra_processes: list[str] = field(default_factory=list)
    bundles: dict[str, dict] = field(default_factory=dict)
    live: bool = False
    #: the shared HDB against this release's schema, and what was filled (#870)
    hdb: dict | None = None

    #: what --keep removed after activation (#866), when it was given
    pruned: dict | None = None

    #: an upgrade's outage (#871): when the previous release's processes began
    #: to stop, when the new ones verified, and the seconds between. None
    #: when nothing was replaced.
    downtime: dict | None = None

    #: --soak's verdict and duration, and each streaming job's, when it ran (#869)
    soak: dict | None = None

    #: the q preflight ran (.z.K), and every policy override asked for
    #: (deploy/overrides.py, #1557) - --override accept-converted-release's included
    qversion: str | None = None
    exceptions: list[dict] = field(default_factory=list)

    #: q, TorQ and Python as preflight found them: each one's mode, path,
    #: observed version and what the server provides (deploy/components.py)
    components: dict[str, dict] = field(default_factory=dict)

    #: when `current` moved to the release: a report from before it was recorded says
    #: `deployed` from just before the move, so without it that word is no proof (`settled`)
    activated_at: str | None = None

    def as_dict(self) -> dict:
        return dict(self.__dict__)


def write_lines(release: str, body: dict, *between: str) -> list[str]:
    """Shell lines writing `body` as `release`'s report, in one rename; `between`
    runs once the text is on disk and before it becomes the report."""
    new = f"{q(release)}/{REPORT}.{'moving' if between else 'new'}"
    return [
        f"cat > {new} <<'DEPLOYREPORT'",
        json.dumps(body, indent=2),
        "DEPLOYREPORT",
        *between,
        f"python3 -c {q(REPLACE_PY)} {new} {q(release)}/{REPORT}",
    ]


def settled(data: dict, *, was_current: bool, never: bool = False) -> dict:
    """A read report whose status agrees with `current` (deploy2 #5).

    Unfinished at `activate`, and the release is or `was_current`: the move landed,
    and the server stopped before the report, or the push could not read it back
    and wrote `failed` - so it is deployed. `deployed` of a release proven `never`
    to have been current is `running` at `activate`, as a push killed there now
    leaves it. With no proof either way, what the report says."""
    status, stage = data.get("status"), data.get("stage")
    if status in ("running", "failed") and stage == "activate" and was_current:
        return {**data, "status": "deployed", "stage": "done", "error": ""}
    if status == "deployed" and never:
        return {**data, "status": "running", "stage": "activate"}
    return data


def never_current(data: dict, current: str | None, now: dict | None) -> bool:
    """Whether the report `data` says `deployed` of a release that never was: an older
    uqs wrote the word before the move, and could be killed there. Proven when it was
    replacing the very release that is still `current`, whose report `now` records no
    rollback to it since."""
    if data.get("status") != "deployed" or data.get("activated_at") or not (current and now):
        return False
    if data.get("previous_release") != current:
        return False
    # seconds, as every uqs writes both: a rollback in the same one proves nothing
    returned = str(now.get("rolled_back_at") or "")[:19]
    replacing = str((data.get("downtime") or {}).get("stopped_at") or "")[:19]
    return not now.get("rolled_back_from") or bool(returned and returned < replacing)


#: The key the ssh destination had before #2123, in reports still on servers.
_OLD_SSH = "host"


def read(data: dict) -> dict:
    """A deploy-report.json as parsed, its ssh destination under `ssh`
    whichever release wrote it."""
    if _OLD_SSH in data and "ssh" not in data:
        data = {("ssh" if k == _OLD_SSH else k): v for k, v in data.items()}
    return data


def started(data: dict) -> list[str]:
    """What a release's start ran, as a read report says: its verified processes -
    or, in a report that names none, the profile's members its push recorded
    (#3239), or, in one from before then, its profile resolved here - and its
    extra processes (#1040). Push's stop of the previous release and a rollback's
    both take it from here (#3179): an empty list would be a bare `uqs stop`,
    which stops everything."""
    from uqs.deploy.selection import started_by

    procs = [p["process"] for p in data.get("processes") or []]
    procs = procs or list(data.get("profile_processes") or []) or started_by(data["profile"], [])
    return list(dict.fromkeys([*procs, *data.get("extra_processes", [])]))


def start_env(data: dict) -> dict[str, str]:
    """The environment a start of the release a read report describes needs: the
    attempt token of the --override accept-converted-release its push started it
    under, so a rollback can start again what that push accepted (#3179); {} for
    a release started without one."""
    from uqs.deploy.overrides import ACCEPT_CONVERTED

    for e in data.get("exceptions") or []:
        record = e.get("record") or {}
        if e.get("override") == ACCEPT_CONVERTED and e.get("applied") and record.get("attempt"):
            return {ATTEMPT_VAR: str(record["attempt"])}
    return {}


def render(r: dict) -> str:
    """A report for a terminal: what went where, and how it ended."""
    where = f"{r['ssh']}:{r['dest']}"
    status = r.get("status")
    if status == "planned":
        return f"would deploy release {r['release']} to {where} (profile {r['profile']})"
    if status == "deployed":
        lines = [f"deployed release {r['release']} to {where} (profile {r['profile']})"]
        checks = ", ".join(f"{k} {v}" for k, v in (r.get("checks") or {}).items())
        if checks:
            lines.append(f"  checks    {checks}")
        if r.get("previous_release"):
            lines.append(f"  replaced  {r['previous_release']}")
        downtime = r.get("downtime") or {}
        if downtime.get("seconds") is not None:
            lines.append(f"  downtime  {downtime['seconds']}s")
        pruned = r.get("pruned")
        if pruned and pruned.get("prune") in ("failed", "interrupted"):
            # deployed all the same: the prune ran after `current` moved (#2174)
            lines[0] += "; prune incomplete"
            keep = "" if pruned.get("keep") is None else f" --keep {pruned['keep']}"
            lines.append(
                f"  pruned    {pruned['prune']}: {redact(str(pruned.get('error')))} - "
                f"`uqs deploy prune{keep}` finishes it"
            )
        elif pruned:
            gone = ", ".join(pruned.get("removed", [])) or "nothing"
            lines.append(f"  pruned    {pruned.get('prune')}: removed {gone}")
        return "\n".join(lines)
    lines = [f"FAILED to deploy release {r['release']} to {where} at {r.get('stage')}: "
             f"{redact(str(r.get('error')))}"]  # fmt: skip
    lines.append(f"  rollback  {redact(str(r.get('rollback')))}")
    return "\n".join(lines)
