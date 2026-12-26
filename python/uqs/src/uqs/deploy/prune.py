"""`uqs deploy prune`: remove the old releases a server no longer needs (#866).

Every push adds releases/<id>/ with its own offline .venv, typically hundreds
of MB, and nothing else ever removes one. This keeps the newest --keep N and
removes the rest, under the deploy lock, except the kinds it never touches
whatever N is - N=0 included:

  - the release `current` names;
  - the release a rollback would return to: the `previous_release` current's
    own deploy-report.json records (`uqs deploy rollback`'s default target);
  - any release whose report still says `running`: a push that died
    mid-run, whose processes may still be up;
  - any release a process runs from: one whose working directory or
    executable is under it, read from /proc on the server (#2980) - a failed
    push whose rollback could not stop its processes is `failed`, not
    `running`, yet they still run from its tree and its .venv;
  - any release whose report says its rollback FAILED to stop its processes,
    for a server whose /proc does not show them (another user's, say);
  - any release a line of the server's crontab names (deploy/scheduled.py): removed,
    the line would fail at its `cd` and never run again, with no log and no outcome.

What each release holds is read on the server by one python3 program
(LIST_PY): name, size, and its report's status and previous_release. Only a
name shaped like a release id is ever removed, so nothing else under
releases/ can be. --dry-run lists what would go and removes nothing.

BUNDLED RUNTIMES (#1557, deploy/runtime_install.py) - TorQ's and q's - live
beside the releases, under shared/runtimes/<component>/<sha256>/, and many
releases share one. Each is named here as <component>/<sha256>. LIST_PY
reads which runtimes each release's deploy.env names. A runtime any release
left on the server names is kept - so a rollback to it still finds its TorQ
and its q - and one none of them names is removed with them. Only a name
shaped like a sha256, under a component's directory, is ever removed there.
"""

from __future__ import annotations

import json
import re
from collections.abc import Callable

from uqs.deploy import scheduled
from uqs.deploy.artifact import RELEASE_ID
from uqs.deploy.components import COMPONENTS
from uqs.deploy.config import Config, DeployError, redact
from uqs.deploy.remote import Transport, q
from uqs.deploy.report import Report
from uqs.deploy.stages import Deployment
from uqs.logger import get_logger

log = get_logger()

#: What an extraction that never finished left (stages.transfer's
#: `.<rid>.partial`): pushes run only under the lock prune holds (#3251).
RELEASE_PARTIAL = re.compile(rf"\.{RELEASE_ID.pattern}\.partial")

#: Where every component's runtimes live, under --dest.
RUNTIMES_ROOT = "shared/runtimes"
#: A runtime, as prune names it: its component, then the sha256 of the
#: archive it came from.
RUNTIME_ID = re.compile(rf"({'|'.join(COMPONENTS)})/[0-9a-f]{{64}}")
#: What an install that never finished left (runtime_install's `.<sha>.partial`):
#: installs run only under the lock prune holds, so none is in progress.
PARTIAL_ID = re.compile(rf"({'|'.join(COMPONENTS)})/\.[0-9a-f]{{64}}\.partial")

#: Every release under argv[1], with `current` (argv[2]) resolved, and the
#: runtimes under argv[3]'s component directories (argv[4:]): one JSON object.
#: Sizes are what removing each would free - files, not links. A release's
#: `runtimes` are those its deploy.env names, as <component>/<sha256>: matched
#: by the path's last two folders and on, never the --dest it was pushed with,
#: which another spelling of the same directory (`/srv/./uqf`, a symlink)
#: would not match - and a runtime current still uses would go (#3251).
LIST_PY = r"""
import json, os, sys
import re
root, cur, runtimes, kinds = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
# normpath: a link ending in "/" names its release, as `basename "$(readlink)"`
# says everywhere else (#2445)
current = os.path.basename(os.path.normpath(os.readlink(cur))) if os.path.islink(cur) else ""
tail = "/".join(os.path.normpath(runtimes).split("/")[-2:])
named = re.compile("/" + re.escape(tail) + r"/((?:" + "|".join(kinds)
                   + r")/[0-9a-f]{64})(?![0-9a-f])")
out = {"current": current, "releases": [], "runtimes": [], "runtime_bytes": {}}
def size_of(path):
    size = 0
    for d, _, files in os.walk(path):
        for f in files:
            try:
                size += os.lstat(os.path.join(d, f)).st_size
            except OSError:
                pass
    return size
# which releases a process runs from: its cwd or exe under root (#2980). Only
# processes this user may read are seen; a report's FAILED stop covers the rest.
real = os.path.realpath(root) + os.sep
busy = set()
for pid in os.listdir("/proc") if os.path.isdir("/proc") else []:
    if not pid.isdigit():
        continue
    for link in ("cwd", "exe"):
        try:
            target = os.readlink(os.path.join("/proc", pid, link))
        except OSError:
            continue
        if target.startswith(real):
            busy.add(target[len(real):].split(os.sep, 1)[0])
for kind in kinds:
    d = os.path.join(runtimes, kind)
    if os.path.isdir(d):
        for n in sorted(os.listdir(d)):
            if os.path.isdir(os.path.join(d, n)):
                out["runtimes"].append(kind + "/" + n)
                out["runtime_bytes"][kind + "/" + n] = size_of(os.path.join(d, n))
for name in sorted(os.listdir(root)) if os.path.isdir(root) else []:
    path = os.path.join(root, name)
    if os.path.islink(path) or not os.path.isdir(path):
        continue
    size = size_of(path)
    try:
        with open(os.path.join(path, "deploy-report.json")) as fh:
            report = json.load(fh)
    except (OSError, ValueError):
        report = {}
    if not isinstance(report, dict):
        report = {}
    try:
        with open(os.path.join(path, "deploy.env")) as fh:
            uses = sorted(set(named.findall(fh.read())))
    except OSError:
        uses = []
    out["releases"].append({
        "release": name,
        "bytes": size,
        "status": report.get("status", ""),
        "previous_release": report.get("previous_release"),
        "runtimes": uses,
        "in_use": name in busy,
        "stop_failed": "FAILED to stop" in str(report.get("rollback") or ""),
        "in_doubt": str(report.get("rollback") or "").startswith("not rolled back"),
    })
print(json.dumps(out))
"""


def _runtimes_dir(dep: Deployment) -> str:
    return f"{dep.cfg.dest}/{RUNTIMES_ROOT}"


def listing(dep: Deployment) -> dict:
    kinds = " ".join(COMPONENTS)
    out = dep.run(
        "prune",
        "listing the releases",
        f"python3 -c {q(LIST_PY)} {q(dep.releases)} {q(dep.current)} {q(_runtimes_dir(dep))} "
        + kinds,
    )
    try:
        found = json.loads(out.strip().splitlines()[-1])
    except IndexError, ValueError:
        raise DeployError("prune", "the release listing printed no result") from None
    return {**found, "scheduled": scheduled.releases(dep, "prune")}


def decide(listing: dict, keep: int, confirmed: dict | None = None) -> dict:
    """Which releases stay and why, and which go - pure, so it is tested
    without a server. Releases are named by UTC time, so name order is age.
    `confirmed`, the decision an operator said yes to: nothing outside it goes,
    though the listing taken after the answer is still obeyed (#3179)."""
    releases = {r["release"]: r for r in listing["releases"]}
    current = listing.get("current") or ""
    rollback_to = (releases.get(current) or {}).get("previous_release") or ""
    reasons: dict[str, str] = {}
    # Only release ids are ranked (#1655): any other name under releases/ sorts after
    # them, and would take a slot meant for a release the operator asked to keep.
    ids = sorted(n for n in releases if RELEASE_ID.fullmatch(n))
    newest = ids[::-1][:keep] if keep else []
    for name in newest:
        reasons[name] = f"one of the newest {keep}"
    for name, r in releases.items():
        if r.get("status") == "running":
            reasons[name] = "its report says a push is still running"
        elif r.get("in_use"):
            reasons[name] = "a process on the server still runs from it"
        elif r.get("stop_failed"):
            reasons[name] = "its rollback failed to stop its processes"
        elif name in listing.get("scheduled", []):
            reasons[name] = "the crontab runs it: `uqs cron install` there makes it follow current"
    if rollback_to in releases:
        reasons[rollback_to] = "a rollback would return to it"
    if current in releases:
        reasons[current] = "current"
    if confirmed is not None:
        for name in releases:
            unconfirmed = name not in confirmed["removed"] and _removable(name)
            if name not in reasons and unconfirmed:
                reasons[name] = "not in the set the operator confirmed"
    removed = [name for name in sorted(releases) if name not in reasons and _removable(name)]
    odd = sorted(n for n in releases if n not in reasons and not _removable(n))
    for name in odd:
        reasons[name] = "not named like a release, so never removed"
    result = {
        "kept": [{"release": n, "why": reasons[n]} for n in sorted(reasons)],
        "removed": removed,
        "freed_bytes": sum(releases[n]["bytes"] for n in removed),
    }
    if listing.get("runtimes"):
        result["runtimes"] = _runtimes(listing["runtimes"], [releases[n] for n in reasons])
        if confirmed is not None:
            agreed = set((confirmed.get("runtimes") or {}).get("removed", []))
            gone = result["runtimes"]["removed"]
            result["runtimes"]["removed"] = [n for n in gone if n in agreed]
            result["runtimes"]["kept"] += [
                {"runtime": n, "why": "not in the set the operator confirmed"}
                for n in gone
                if n not in agreed
            ]
        # what removing the runtimes frees too, not the releases' alone (#3251)
        sizes = listing.get("runtime_bytes") or {}
        result["freed_bytes"] += sum(sizes.get(n, 0) for n in result["runtimes"]["removed"])
    return result


def _removable(name: str) -> bool:
    """A name prune may remove under releases/: a release, or what an
    extraction of one left half done."""
    return bool(RELEASE_ID.fullmatch(name) or RELEASE_PARTIAL.fullmatch(name))


def _runtimes(found: list[str], left: list[dict]) -> dict:
    """Which runtimes stay - each one a release left on the server names in
    its deploy.env - and which go: every other one named like a runtime."""
    users: dict[str, list[str]] = {}
    for r in left:
        for sha in r.get("runtimes", []):
            users.setdefault(sha, []).append(r["release"])
    kept, removed = [], []
    for name in found:
        if name in users:
            kept.append({"runtime": name, "why": f"named by {', '.join(users[name])}"})
        elif RUNTIME_ID.fullmatch(name) or PARTIAL_ID.fullmatch(name):
            removed.append(name)
        else:
            kept.append({"runtime": name, "why": "not named like a runtime, so never removed"})
    return {"kept": kept, "removed": removed}


def prune_locked(
    dep: Deployment, keep: int, dry_run: bool = False, confirmed: dict | None = None
) -> dict:
    """Prune with the lock already held - by `prune`, or by a push after it
    activated - or, as a dry run that removes nothing, without it (#1902).
    `confirmed` bounds what goes to what the operator said yes to (decide).
    Returns what stayed, what went and the bytes freed."""
    if keep < 0:
        raise DeployError("arguments", "--keep must be 0 or more")
    result = decide(listing(dep), keep, confirmed)
    if result["removed"] and not dry_run:
        dep.run(
            "prune",
            "removing old releases",
            *(f"rm -rf {q(dep.releases)}/{q(name)}" for name in result["removed"]),
            fenced=True,
        )
    for name in result["removed"]:
        log.info("{} release {}", "would remove" if dry_run else "removed", name)
    unused = result.get("runtimes", {}).get("removed", [])
    if unused and not dry_run:
        dep.run(
            "prune",
            "removing runtimes no release names",
            *(f"rm -rf {q(_runtimes_dir(dep))}/{q(name)}" for name in unused),
            fenced=True,
        )
    for name in unused:
        log.info("{} runtime {}", "would remove" if dry_run else "removed", name)
    if not dry_run:
        # a killed push's archive: nothing else removes it, and under the lock no upload is running
        staged = f"rm -rf {q(dep.cfg.dest)}/staging/*"
        dep.run("prune", "removing staged archives", staged, fenced=True)  # as the removals above
    return {"prune": "planned" if dry_run else "done", **result}


def prune_after(dep: Deployment, report: Report, keep: int) -> None:
    """--keep, once the release is current and the lock still held. The
    deployment has succeeded by then, so a prune that fails is reported, not
    rolled back - and one interrupted is reported, then the interruption goes
    on: the push is still `deployed`, its prune incomplete (#2174)."""
    try:
        dep.beat()
        report.pruned = prune_locked(dep, keep)
    except DeployError as exc:
        log.warning("the deployment succeeded, but pruning old releases failed: {}", exc)
        report.pruned = {"prune": "failed", "keep": keep, "error": redact(str(exc))}
    except BaseException as exc:
        error = redact(": ".join(filter(None, (type(exc).__name__, str(exc)))))
        log.error(
            "deployed; prune incomplete: the new release is current and running, but pruning "
            "old releases was interrupted ({}) - `uqs deploy prune --keep {}` finishes it",
            error,
            keep,
        )
        report.pruned = {"prune": "interrupted", "keep": keep, "error": error}
        raise


def prune(
    cfg: Config,
    remote: Transport,
    *,
    keep: int,
    dry_run: bool = False,
    confirm: Callable[[dict], bool] | None = None,
) -> tuple[int, dict]:
    """Remove the server's releases beyond the newest `keep`, under the lock.
    A dry run lists them without taking it (Deployment.read_lock, #1902).

    With `confirm`, what would go is decided first, under the same lock, and
    handed to it; nothing is removed unless it answers yes (#1854) - a removed
    release cannot be brought back. Returns (1 when declined, else 0; what
    stayed and went, as the command's document - its verdict under `prune`:
    planned, declined or done). Printed by the command, never here (#2125)."""
    dep = Deployment(cfg, remote)
    dep.check_sudo()
    if dry_run:  # reads the lock, takes nothing: Deployment.read_lock says why
        dep.read_lock("prune")
        return 0, {"ok": True, **prune_locked(dep, keep, dry_run=True)}
    dep.take_lock("prune")
    try:
        if confirm is not None:
            planned = decide(listing(dep), keep)
            going = planned["removed"] + planned.get("runtimes", {}).get("removed", [])
            if going and not confirm(planned):
                return 1, {"ok": False, "prune": "declined", **planned}
            # the background beater kept the lock alive through the wait;
            # this says whether it is still ours before anything goes (#2978)
            dep.beat()
        result = prune_locked(dep, keep, confirmed=planned if confirm is not None else None)
    finally:
        dep.release_lock()
    return 0, {"ok": True, **result}


def render(doc: dict) -> str:
    """A prune's document for a terminal: what went (or would), what stayed and why."""
    verb = {"planned": "would remove", "declined": "declined to remove"}.get(
        doc["prune"], "removed"
    )
    runtimes = doc.get("runtimes") or {}
    gone = [f"release {n}" for n in doc["removed"]]
    gone += [f"runtime {n}" for n in runtimes.get("removed", [])]
    rts = f" and {len(runtimes['removed'])} runtime(s)" if runtimes.get("removed") else ""
    lines = [f"{verb} {len(doc['removed'])} release(s){rts}, {doc['freed_bytes']} bytes"]
    lines += [f"  - {n}" for n in gone]
    lines += [f"  kept release {k['release']}: {k['why']}" for k in doc["kept"]]
    lines += [f"  kept runtime {k['runtime']}: {k['why']}" for k in runtimes.get("kept", [])]
    return "\n".join(lines)
