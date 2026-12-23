"""The plan an attached backfill prints (#1454), built on the live admission.

uqs.attach.backfill resolves the destination offline, and backfill_admission
asks the stack who writes and serves it. This runs the worker's plan in q
against the destination's own ledgers and assembles the report. Read-only
throughout: the q it runs is given no HDB root, no IO manager and no lock.
"""

from __future__ import annotations

import json
import os
import subprocess
from collections.abc import Mapping
from datetime import UTC, date, datetime
from pathlib import Path
from typing import Any

from uqs import timerange
from uqs.attach import config, writer_calendar
from uqs.attach.backfill import PLAN_SCRIPT, Destination, resolve
from uqs.attach.backfill_admission import Admission, admit
from uqs.attach.backfill_coordination import assess
from uqs.attach.backfill_policy import coordination_line, override_lines, overrides_of
from uqs.attach.config import Attachment
from uqs.attach.remote import Ipc
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack import backfill as stack_backfill
from uqs.stack import no_lock as no_lock_run
from uqs.stack.hdb_lock_path import write_lock


def partitions_on_disk(dest: Destination, dates: list[date]) -> list[dict[str, Any]]:
    """For each date a run would touch: does its partition exist, and does it
    already hold the dataset. Looks; creates nothing."""
    out = []
    for day in dates:
        part = dest.hdb_dir / day.strftime("%Y.%m.%d")
        out.append(
            {
                "date": day.isoformat(),
                "exists": part.is_dir(),
                "has_dataset": (part / dest.dataset).is_dir(),
            }
        )
    return out


def _native_days(
    calendar: str, spans: list[tuple[datetime, datetime]], dates: list[date]
) -> list[date]:
    """The partitions a run writes: its fetch windows' instants as the stack's calendar files
    them (writer_calendar.Calendar.days_of), not their UTC dates - a stack rolling at 17:00 New
    York files 22:00 UTC under the next day (#3249). Without windows, the dates as given."""
    if not spans:
        return dates
    cal = writer_calendar.of_runner_text(calendar)
    return sorted({d for a, b in spans for d in cal.days_of(a, b)})


def evaluate(
    paths: UqsPaths,
    dest: Destination,
    worker: str,
    version: str,
    range_from: datetime,
    range_to: datetime,
    on_conflict: str | None,
) -> dict[str, Any]:
    """Run scripts/jobs/attached_plan.q against the destination's state directory.

    A short-lived q that loads the worker and asks `plan_only` what a run would
    fetch. It is given the status directory (to read coverage and the
    checkpoint) and no HDB root, no IO manager and no lock: it has nothing to
    write to. The directory need not exist and is not created.
    """
    q = q_interpreter(os.environ)
    if q is None:
        raise UqsError("no q interpreter - set $QCMD, or put q on PATH; the plan is evaluated by q")
    flags = stack_backfill.backfill_flags(
        worker, version, range_from, range_to, on_conflict=on_conflict, mode="plan"
    )
    try:
        result = subprocess.run(
            [str(q), str(paths.repo_root / PLAN_SCRIPT), *flags, "-q"],
            cwd=paths.repo_root,
            env={**os.environ, "UQF_STATUS_DIR": str(dest.state_dir)},
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=120,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        raise UqsError(f"the plan could not be evaluated: q ran past {exc.timeout:g}s") from None
    lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
    if not lines:
        raise UqsError(
            f"the plan could not be evaluated:\n{(result.stdout + result.stderr).strip()[-1500:]}"
        )
    facts = json.loads(lines[-1])
    if "error" in facts:
        raise UqsError(f"{worker} cannot be planned over that range: {facts['error']}")
    return facts


def _utc(text: str) -> str:
    return timerange.parse_bound("window", text).isoformat()


def build_plan(
    paths: UqsPaths,
    att: Attachment,
    dest: Destination,
    admission: Admission,
    facts: dict[str, Any],
    ipc: Ipc,
    *,
    worker: str,
    version: str,
    range_from: datetime,
    range_to: datetime,
    waived: Mapping[str, str] | None = None,
) -> dict[str, Any]:
    """The admission plan, or a refusal when the facts say a run must not start.

    `waived` ({finding id: reason}, from `--skip-eod-fence`/`--override eod-fence`) lifts
    those coordination findings only (backfill_coordination.assess); the plan's `overrides`
    says, for each, that it was requested, whether it was needed, and what it lifted."""
    if facts["custom_io"]:
        raise UqsError(
            f"{worker} declares its own IO manager, which would write where it likes: an attached "
            "backfill writes only through the destination it was given"
        )
    if not facts["live"]:
        raise UqsError(
            f"{worker}'s source {facts['source']} has no credential configured: without one "
            "the run would write the source's FIXTURE into a native HDB. Configure the "
            "source, or backfill a stack of your own"
        )
    windows = [
        {
            "range_from": _utc(w["range_from"]),
            "range_to": _utc(w["range_to"]),
            "decision": w["decision"],
        }
        for w in facts["windows"]
    ]
    dates = [date.fromisoformat(d.replace(".", "-")) for d in facts["dates"]]
    # the exact windows a run would fetch, so a date the active native partition starts inside
    # is fenced from that start rather than whole (#2974); the fence checks they cover `dates`
    spans = [
        (datetime.fromisoformat(w["range_from"]), datetime.fromisoformat(w["range_to"]))
        for w in windows
        if w["decision"] == "fetch"
    ]
    assert admission.observation is not None
    coordination = assess(
        att, dest, admission.observation, admission.writers, ipc, dates, waived=waived, spans=spans
    )
    return {
        "mode": "plan",
        "job": worker,
        "attachment": att.name,
        "destination": dest.as_dict(),
        "source": {"name": facts["source"], "live": facts["live"]},
        "dataset": facts["dataset"],
        "source_version": version,
        # half-open, [range_from, range_to): spelt as every window and ledger row is (#2122)
        "range_from": range_from.astimezone(UTC).isoformat(),
        "range_to": range_to.astimezone(UTC).isoformat(),
        "conflict_policy": facts["on_conflict"],
        "reload_owed": facts["reload_owed"],
        "windows": windows,
        "coverage": {
            k: sum(1 for w in windows if w["decision"] == k)
            for k in ("fetch", "covered", "deferred")
        },
        "native_partitions": partitions_on_disk(
            dest, _native_days(coordination.calendar, spans, dates)
        ),
        "writers": admission.writers,
        "coordination": coordination.as_dict(),
        "overrides": overrides_of(waived, coordination),
        "beside_the_root": {
            "staging": f"{dest.hdb_dir}.staging",
            "write_lock": str(write_lock(dest.hdb_dir)),
        },
        "reload_targets": [
            {"process": r.procname, "host": r.host, "port": r.port}
            for r in admission.reload_targets
        ],
        "gateway_targets": [
            {"process": g.procname, "host": g.host, "port": g.port} for g in admission.gateways
        ],
        "readers_not_serving": [
            {"process": r.procname, "detail": r.detail} for r in admission.readers if not r.serves
        ],
        "mutates": False,
    }


def render(plan: dict[str, Any]) -> str:
    """The plan as an operator reads it."""
    d, cov = plan["destination"], plan["coverage"]
    head = f"admission plan: {plan['job']} -> attachment {plan['attachment']}"
    lines = [
        f"{head} (nothing was written)",
        f"  destination   {d['hdb_dir']}",
        f"                stack {d['base_port']} on {d['host']}, id {d['identity']}",
        f"  state         {d['state_dir']}",
        f"  source        {plan['source']['name']} -> {plan['dataset']}",
        f"  version       {plan['source_version']}",
        f"  range         {plan['range_from']} to {plan['range_to']}  [from, to)",
        f"  conflict      {plan['conflict_policy']}",
        f"  windows       {len(plan['windows'])}: fetch {cov['fetch']}, already covered "
        f"{cov['covered']}, deferred {cov['deferred']}",
    ]
    for w in plan["windows"]:
        lines.append(f"    {w['decision']:<8} {w['range_from']} .. {w['range_to']}")
    lines.append("  native partitions a run would touch:")
    for p in plan["native_partitions"]:
        state = (
            "holds the dataset"
            if p["has_dataset"]
            else "exists"
            if p["exists"]
            # the runner refuses rows for it while the HDB lists other tables (#3315)
            else "no native partition: refused unless the HDB holds no other table"
        )
        lines.append(f"    {p['date']}  {state}")
    lines.append(f"  writes it     {', '.join(plan['writers'])}")
    if plan["reload_owed"]:
        lines.append(
            "  reload owed   an earlier run's rows are written and covered but not yet queryable; "
            "a run asks the readers again without rewriting them"
        )
    co = plan["coordination"]
    lines.append(coordination_line(co))
    lines.extend(override_lines(plan))
    lines.extend(no_lock_run.plan_line(plan))
    lines.extend(f"    warning     {w}" for w in co["warnings"])
    lines.append(
        f"  beside root   {plan['beside_the_root']['staging']} (staging), "
        f"{plan['beside_the_root']['write_lock']} (write lock)"
    )
    targets = ", ".join(f"{t['process']}:{t['port']}" for t in plan["reload_targets"]) or "none"
    lines.append(f"  reload        {targets}")
    gateways = ", ".join(f"{g['process']}:{g['port']}" for g in plan["gateway_targets"]) or "none"
    lines.append(f"  tell gateways {gateways} (reloadstart, reloadend)")
    for r in plan["readers_not_serving"]:
        lines.append(f"    not reloaded  {r['process']} ({r['detail']})")
    return "\n".join(lines)


def plan_attached(
    paths: UqsPaths,
    attachment: str,
    worker: str,
    version: str,
    range_from: datetime,
    range_to: datetime,
    *,
    ipc: Ipc,
    port: int | None = None,
    fixture: bool = False,
    on_conflict: str | None = None,
    attach_root: Path | None = None,
    waived: Mapping[str, str] | None = None,
    no_lock: no_lock_run.NoLock | None = None,
) -> dict[str, Any]:
    """Resolve, admit and plan: everything `--attachment --mode plan` does. `waived` is
    build_plan's: the coordination findings an operator waived, with the reason. `no_lock`
    marks the plan `locks` lifted, which `render` says (stack/no_lock.py).

    Changes nothing - no directory, no ledger, no checkpoint, no symbol file, no
    stack state - and launches no worker.
    """
    dest = resolve(paths, attachment, worker, port=port, fixture=fixture, attach_root=attach_root)
    att = config.load(attachment, attach_root)
    admission = admit(att, dest, ipc, attach_root)
    facts = evaluate(paths, dest, worker, version, range_from, range_to, on_conflict)
    plan = build_plan(
        paths, att, dest, admission, facts, ipc,
        worker=worker, version=version, range_from=range_from, range_to=range_to, waived=waived,
    )  # fmt: skip
    return no_lock_run.annotate(plan, no_lock)
