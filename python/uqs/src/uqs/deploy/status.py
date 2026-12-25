"""`uqs deploy status`: what a server is running, read without ssh-ing in (#868).

Read-only, and it never takes the deploy lock - it reports whether one is
held instead, so it is safe to run while a push is in flight. Everything it
says comes from what the server itself recorded:

  releases     `current` and the release its report says it replaced, each
               with its manifest's revision, build time, dirty flag, runtime
               and bundles; and how many other releases are kept;
  last         the deploy-report.json of the release pushed last (by the
               report's time, not the build time in its id). A failed push keeps
               its release directory, so the newest is not always `current`:
               this is where a failed stage and its rollback show up;
  health       `current`'s own verifier, with a short deadline: which
               processes answer. Plus the streaming jobs whose batches are
               failing (stream_health, #832), read by the release's own code;
  edited       the files of `current` whose sha256 no longer matches its
               manifest's: someone edited the release in place (#3129);
  lock         held or not, and the owner line the push wrote.

Release ids begin with their UTC build time, so their names sort in the order
they were built. --json prints the dict `status` returns; its "format" key
changes when a key is renamed or removed, not when one is added.
"""

from __future__ import annotations

import json

from uqs.deploy import previous as previous_release
from uqs.deploy import report as deploy_report
from uqs.deploy.artifact import MANIFEST
from uqs.deploy.config import REPORT, SHARED_CONFIG, Config, DeployError
from uqs.deploy.prune import RELEASE_ID
from uqs.deploy.remote import Transport, document, q
from uqs.deploy.selection import Selection
from uqs.deploy.stages import Deployment
from uqs.deploy.verify import UNREACHED

#: Bumped when a key of status()'s result is renamed or removed.
FORMAT = 1

#: The server's facts, one `key=value` per line; read-only.
_FACTS = """\
if [ -L {current} ]; then echo "current=$(basename "$(readlink {current})")"; fi
if [ -d {releases} ]; then
  for r in {releases}/*/; do
    [ -d "$r" ] || continue
    echo "release=$(basename "$r")"
    # when it was last pushed: its report's time, else the directory's
    f="$r"{report}; [ -e "$f" ] || f="$r"
    echo "pushed=$(basename "$r") $(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null)"
  done
fi
if [ -d {lock} ]; then
  echo "lock=held"
  echo "lock_owner=$(head -n 1 {lock}/owner 2>/dev/null || true)"
fi
"""

#: Run from a release with its deploy.env: every streaming job's latest
#: stream_health record, by the release's own reader. A release from before
#: #832 has no reader, and says so rather than failing the whole status.
#: A record is kept only while it is current - the Batches column's rule (stream_health.cell),
#: written out here because this runs with the SERVER release's code, which may not have it:
#: its writer's pid runs and it was renewed within STALE_AFTER, so a file left by an earlier run,
#: a reused pid or a job this release no longer has never names a job as failing (#3322).
_STREAM_HEALTH = (
    "import json, os\n"
    "from datetime import UTC, datetime, timedelta\n"
    "def current(record):\n"
    "    try:\n"
    "        pid = int(record.get('pid'))\n"
    "    except (TypeError, ValueError):\n"
    "        return False\n"
    "    if pid <= 0:\n"
    "        return False\n"
    "    try:\n"
    "        os.kill(pid, 0)\n"
    "    except PermissionError:\n"
    "        pass\n"
    "    except OSError:\n"
    "        return False\n"
    "    try:\n"
    "        at = str(record['at'])\n"
    "        head, _, frac = at.partition('.')\n"
    "        at = datetime.fromisoformat(head + '.' + (frac or '0')[:6].ljust(6, '0'))\n"
    "        at = at.replace(tzinfo=UTC) if at.tzinfo is None else at\n"
    "    except (KeyError, TypeError, ValueError):\n"
    "        return True\n"
    "    return datetime.now(UTC) - at <= timedelta(minutes=3)\n"
    "try:\n"
    "    from uqs.paths import default_paths\n"
    "    from uqs.stack import stream_health\n"
    "except ImportError:\n"
    "    print(json.dumps(None))\n"
    "else:\n"
    "    records = stream_health.read(default_paths())\n"
    "    print(json.dumps({p: r for p, r in records.items() if current(r)}))\n"
)


def release_json(dep: Deployment, release: str, name: str) -> dict | None:
    """A release's JSON file, or None when it is missing or unreadable."""
    out = dep.run(
        "status",
        f"reading release {release}'s {name}",
        f"cat {q(dep.releases)}/{q(release)}/{q(name)} 2>/dev/null || true",
    )
    try:
        found = document(out)
    except ValueError:
        return None
    return found if isinstance(found, dict) else None


#: Checks a release's files against its manifest, listing those that differ:
#: `sha256sum -c` (or `shasum -a 256 -c` where there is none) reads `<hash>  <name>`
#: lines from stdin, and says `<name>: FAILED` for a file whose hash differs.
#: A file that is gone says `FAILED open or read` and is not an edit. A
#: SHARED_CONFIG file prepare replaced by a link to shared/config/ is the
#: site's own and not the release's (#3179): its line is dropped before the check.
_HASH_CHECK = """\
cd {release} || exit 0
check="shasum -a 256 -c -"
if command -v sha256sum >/dev/null 2>&1; then check="sha256sum -c -"; fi
for f in {linked}; do [ -L "$f" ] && echo "LINKED $f"; done
$check 2>&1 <<'{eof}' | sed -n 's/: FAILED$//p' || true
{lines}
{eof}
"""


def modified_files(dep: Deployment, release: str, files: dict) -> list[str]:
    """The files of `release` whose text differs from the sha256 its manifest
    recorded at build time, sorted; [] when the manifest lists none (#3129)."""
    if not files:
        return []
    eof = "UQS_MANIFEST_EOF"
    lines = "\n".join(f"{digest}  {name}" for name, digest in sorted(files.items()))
    out = dep.run(
        "status",
        f"hashing release {release}'s files against its manifest",
        _HASH_CHECK.format(
            release=f"{q(dep.releases)}/{q(release)}",
            eof=eof,
            lines=lines,
            linked=" ".join(q(name) for name in SHARED_CONFIG),
        ),
    )
    found = out.splitlines()
    linked = {line.removeprefix("LINKED ") for line in found if line.startswith("LINKED ")}
    return sorted(line for line in found if line in files and line not in linked)


def _release(
    dep: Deployment, release: str | None, kept: list[str], hash_files: bool = False
) -> dict | None:
    """What a release's manifest says it is, or None for no release. With
    `hash_files`, also `modified_files`: the files hashed against that manifest."""
    if not release:
        return None
    if release not in kept:
        return {"release": release, "kept": False}
    m = release_json(dep, release, MANIFEST) or {}
    return {
        "release": release,
        "kept": True,
        "revision": m.get("revision"),
        "dirty": m.get("dirty"),
        "built_at": m.get("created_at"),
        "runtime": m.get("runtime"),
        "q": (m.get("target") or {}).get("q"),
        "bundles": m.get("bundles") or {},
        **(
            {"modified_files": modified_files(dep, release, m.get("files") or {})}
            if hash_files
            else {}
        ),
    }


def _last(dep: Deployment, newest: str, current: str | None, now: dict | None) -> dict:
    report = release_json(dep, newest, REPORT)
    if report is None:
        # a push that failed before it could write the report
        return {"release": newest, "report": False}
    was = newest == current or previous_release.replaced(dep, newest)
    never = not was and deploy_report.never_current(report, current, now)
    report = deploy_report.settled(report, was_current=was, never=never)
    keys = ("status", "stage", "error", "rollback", "profile", "previous_release", "live")
    return {"release": newest, "report": True, **{k: report.get(k) for k in keys}}


def _unverifiable(reason: str) -> dict:
    """Health that could not be checked although there is a `current` to check:
    not ok, so `deploy status` exits 1 and names why (#3322)."""
    return {"checked": False, "ok": False, "reason": reason}


def _health(dep: Deployment, current: str, report: dict | None, kept: bool = True) -> dict:
    if not kept:
        return _unverifiable(f"current names release {current}, which is not on the server")
    if not report or not report.get("profile"):
        return _unverifiable(
            f"release {current} has no readable report naming its profile, "
            "so its processes cannot be verified"
        )
    release = f"{dep.releases}/{current}"
    sel = Selection(processes=list(report.get("extra_processes", [])))
    try:
        result = dep.verify(release, report["profile"], "status", sel)
    except DeployError as exc:
        result = {"passed": False, "reason": str(exc), "processes": []}
    try:
        out = dep.run(
            "status",
            "reading the streaming jobs' health",
            *dep.in_release(release, f".venv/bin/python -c {q(_STREAM_HEALTH)}"),
        )
        records = json.loads(out.strip().splitlines()[-1]) if out.strip() else None
    except DeployError, ValueError:
        records = None
    failing = (
        None
        if records is None
        else sorted(p for p, r in records.items() if isinstance(r, dict) and r.get("failing"))
    )
    return {
        "checked": True,
        # `ok` is every --json document's success flag (#2122); `passed` stays for a
        # deploying uqs of another version, as in `deploy check` (#1882)
        "ok": bool(result.get("passed")),
        "passed": bool(result.get("passed")),
        "reason": result.get("reason") or "",
        "processes": result.get("processes", []),
        # None: this release cannot say (from before #832, or unreadable)
        "failing_jobs": failing,
    }


def status(cfg: Config, remote: Transport, *, health: bool = True) -> dict:
    """What cfg.ssh:cfg.dest runs. Takes no lock and changes nothing."""
    dep = Deployment(cfg, remote)
    dep.check_sudo()
    out = dep.run(
        "status",
        "reading the destination",
        _FACTS.format(
            current=q(dep.current), releases=q(dep.releases), lock=q(dep.lock), report=q(REPORT)
        ),
    )
    facts = [line.split("=", 1) for line in out.splitlines() if "=" in line]
    one = {k: v for k, v in facts if k not in ("release", "pushed")}
    kept = sorted(v for k, v in facts if k == "release")
    stamps = dict(v.rpartition(" ")[::2] for k, v in facts if k == "pushed")
    # the newest RELEASE pushed - by its report's time, not its id, which is when it
    # was BUILT (#3252); only release ids: another directory under releases/ would
    # be shown as the last deployment, hiding a failed push (#1655)
    ids = sorted(
        (r for r in kept if RELEASE_ID.fullmatch(r)),
        key=lambda r: (int(t) if (t := stamps.get(r, "")).isdigit() else 0, r),
    )
    current = one.get("current")
    report = release_json(dep, current, REPORT) if current in kept else None
    previous = (report or {}).get("previous_release")
    named = {current, previous} - {None}
    result = {
        "format": FORMAT,
        "ssh": cfg.ssh,
        "dest": cfg.dest,
        "current": _release(dep, current, kept, hash_files=True),
        "previous": _release(dep, previous, kept),
        "releases": {"kept": len(kept), "others": len(set(kept) - named), "names": kept},
        "last_deployment": _last(dep, ids[-1], current, report) if ids else None,
        "health": (
            {"checked": False, "reason": "--no-health"}
            if not health
            else _health(dep, current, report, kept=current in kept)
            if current
            else {"checked": False, "reason": "no current release"}
        ),
        "lock": {"held": one.get("lock") == "held", "owner": one.get("lock_owner") or None},
    }
    return result


def render(s: dict) -> str:
    """The status for a terminal: one fact per line, worst news first."""
    lines = [f"{s['ssh']}:{s['dest']}"]
    if s["lock"]["held"]:
        lines.append(f"  LOCK      held: {s['lock']['owner'] or 'owner unknown'}")
    cur = s["current"]
    if cur is None:
        lines.append("  current   none")
    else:
        lines.append(f"  current   {_describe(cur)}")
    if cur and cur.get("modified_files"):
        names = cur["modified_files"]
        lines.append(f"  EDITED    {len(names)} file(s) of current differ from its manifest:")
        lines += [f"            {n}" for n in names]
    if s["previous"]:
        lines.append(f"  previous  {_describe(s['previous'])}")
    r = s["releases"]
    lines.append(f"  releases  {r['kept']} kept, {r['others']} besides current and previous")
    last = s["last_deployment"]
    if last:
        if not last["report"]:
            lines.append(f"  last      {last['release']}: no report (failed before writing one)")
        else:
            where = f" at {last['stage']}" if last.get("stage") else ""
            lines.append(f"  last      {last['release']}: {last['status']}{where}")
            if last.get("status") != "deployed":
                if last.get("error"):
                    lines.append(f"            error: {last['error']}")
                lines.append(f"            rollback: {last.get('rollback')}")
    h = s["health"]
    if not h["checked"] and h.get("ok") is False:
        lines.append(f"  health    UNVERIFIABLE: {h['reason']}")
    elif not h["checked"]:
        lines.append(f"  health    not checked: {h['reason']}")
    else:
        verdict = "ok" if h["passed"] else f"FAILING: {h['reason'] or 'verification failed'}"
        lines.append(f"  health    {verdict}")
        # one that answered and failed a check is named with why, never "not answering";
        # nor is one the deadline ran out before it was asked (#3322)
        down = [p for p in h["processes"] if not p.get("ok")]
        unreached = [p for p in down if p.get("error") == UNREACHED]
        silent = [p for p in down if str(p.get("error", "")).startswith("no answer")]
        if silent:
            lines.append(
                f"            not answering: {', '.join(str(p.get('process')) for p in silent)}"
            )
        if unreached:
            lines.append(
                "            not checked (deadline spent): "
                + ", ".join(str(p.get("process")) for p in unreached)
            )
        lines += [f"            failing: {p.get('process')}: {p.get('error') or 'a check failed'}"
                  for p in down if p not in silent and p not in unreached]  # fmt: skip
        if h["failing_jobs"]:
            lines.append(f"            batches failing: {', '.join(h['failing_jobs'])}")
        elif h["failing_jobs"] is None:
            lines.append("            streaming jobs: this release cannot report them")
    return "\n".join(lines)


def _describe(rel: dict) -> str:
    if not rel.get("kept"):
        return f"{rel['release']} (no longer on the server)"
    bits = [rel["release"]]
    if rel.get("revision"):
        bits.append(f"rev {rel['revision'][:12]}" + (" (dirty)" if rel.get("dirty") else ""))
    if rel.get("runtime"):
        bits.append(f"runtime {rel['runtime']}")
    if rel.get("q"):
        bits.append(f"for kdb+ {rel['q']}")
    if rel.get("bundles"):
        bits.append("bundles " + ", ".join(sorted(rel["bundles"])))
    return ", ".join(bits)
