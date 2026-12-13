"""`uqs job gaps`: where a streaming job was down, and how to refill it (#630)."""

from __future__ import annotations

from datetime import UTC, datetime

from rich.table import Table

from uqs import remedy, timerange
from uqs.attach import plant_day
from uqs.cli.common import completion
from uqs.cli.common.concepts import job_arg
from uqs.cli.common.json_out import emit, json_opt, utc_times
from uqs.cli.common.pipelines import needs_pipelines
from uqs.cli.common.range_options import DateOpt, LastOpt, RangeFromOpt, RangeToOpt
from uqs.cli.common.safety import ReadOnly
from uqs.cli.common.shared import (
    JOB_OPERATIONS_PANEL,
    InteractiveOpt,
    _die,
    _paths,
    _show,
    console,
    job_app,
)
from uqs.paths import UqsError
from uqs.stack import backfill as stack_backfill
from uqs.stack import rerun as stack_rerun
from uqs.stack import runs as stack_runs
from uqs.stack import uptime as stack_uptime


def _plant_day_start() -> datetime:
    """When the plant's current day began: its tickerplant's roll, never UTC midnight (#3516)."""
    return plant_day.current_start(_paths())


def _stamp(moment: datetime) -> str:
    """A ledger bound spelled as the backfill takes it."""
    return f"{moment.astimezone(UTC):%Y-%m-%dT%H:%M:%S}.{moment.microsecond:06d}000"


def _utc_now() -> datetime:
    return datetime.now(UTC)


def until_now(bound_from: datetime, bound_to: datetime) -> tuple[datetime, datetime]:
    """The range cut at now: a job cannot have been down in the future, so an end
    past now is clipped, and a range starting after now is refused (#3182)."""
    now = _utc_now()
    if bound_from >= now:
        raise UqsError(
            f"the range starts at {bound_from.isoformat()}, in the future: "
            "no uptime is recorded there yet"
        )
    return bound_from, min(bound_to, now)


def refillable(holes: list[dict], start: datetime) -> tuple[list[dict], bool]:
    """The part of each gap a backfill can refill, and whether any was cut.

    A backfill writes through the HDB writer, which refuses a row dated today
    or later: today belongs to the tickerplant and end of day (#770). Today is
    the PLANT's: it began at `start`, the roll its tickerplant made (#3516), so each
    gap is clipped there and one lying wholly in today is dropped. Each bound is compared as
    the moment it is, never as a string: q
    spells the ledger's timestamps with a `T` on KDB-X and a `D` on PeachQ, and
    `D` sorts before `T`, so today's gap read as before the start there.
    """
    stamp = _stamp(start)

    def past(hole: dict) -> bool:
        return stack_runs.ledger_moment(str(hole["range_to"]), upper=True) > start

    kept = [
        {**hole, "range_to": stamp if past(hole) else hole["range_to"]}
        for hole in holes
        if stack_runs.ledger_moment(str(hole["range_from"])) < start
    ]
    cut = len(kept) < len(holes) or any(past(h) for h in holes)
    return kept, cut


#: 2000.01.01, q's epoch, in Unix nanoseconds: what `"j"$` of a timestamp
#: counts from, and so the origin of every grid a worker's `align` is held to.
Q_EPOCH_NS = 946_684_800 * 1_000_000_000


def widen_to_grain(ledger_value: str, align_ns: int | None, *, upper: bool = False) -> str:
    """A ledger timestamp moved outwards onto a bar grid (#1323).

    A worker that declares `align` refuses a bound that is not a multiple of
    it (#1306), and an uptime edge is a wall-clock instant. So a range's
    start is floored to the grid and its end (`upper`) ceiled - the same
    widening `as_bound` does for the microsecond, safe for the same reason:
    covered windows are skipped. A worker without `align` is left as is.
    """
    if not align_ns:
        return ledger_value
    stamp, _, fraction = ledger_value.partition(".")
    whole = datetime.fromisoformat(stamp).replace(tzinfo=UTC)
    # On q's grid, not the Unix one (#1345): require_aligned tests `"j"$ts`,
    # nanoseconds since 2000.01.01, and the epochs are 946,684,800 s apart -
    # they agree only for an align that divides that, which nothing enforces.
    nanos = int(whole.timestamp()) * 1_000_000_000 + int(fraction.ljust(9, "0")[:9]) - Q_EPOCH_NS
    low = nanos - nanos % align_ns
    if upper and low != nanos:
        low += align_ns
    seconds, sub = divmod(low + Q_EPOCH_NS, 1_000_000_000)
    return f"{datetime.fromtimestamp(seconds, UTC):%Y-%m-%dT%H:%M:%S}.{sub:09d}"


GapsJson = json_opt(
    '{"job", "gaps": [{range_from, range_to}], "sessions", "refillable": bool, '
    '"refills": [{worker, range_from, range_to, source_version, command}], '
    '"today_not_refillable": bool, "refill_refused": null or why the plant\'s roll could not be '
    "told} - source_version is null where the twin declares "
    "no default: its command then omits --source-version, which the operator must add"
)


def refills(holes: list[dict], twins: dict, began: datetime) -> tuple[list[dict], bool]:
    """The backfill that refills each gap, per twin worker, and whether today's part was cut.

    `began` is when the plant's day began: what is before it is the HDB's, what is after
    belongs to the tickerplant until its end of day."""
    advised, cut = refillable(holes, began)
    boundary_stamp = _stamp(began)
    out = []
    for worker, align in twins.items() if advised else ():
        try:
            version: str | None = stack_backfill.resolve_version(worker, None)
        except UqsError:
            # No declared default: the source release is the operator's to
            # name, so it is left out, not guessed or stood in for (#2952). A
            # placeholder is no good either way: `<V>` is a shell redirection,
            # and a word would be taken as the release and file coverage under
            # it. Pasted without one, `uqs job backfill` refuses and says why.
            version = None
        flag = f" --source-version {version}" if version else ""
        for hole in advised:
            start = stack_rerun.as_bound(widen_to_grain(str(hole["range_from"]), align))
            widened = widen_to_grain(str(hole["range_to"]), align, upper=True)
            if stack_runs.ledger_moment(widened, upper=True) > began:
                # An align that does not divide a day ceils the day's start
                # into today, which the writer refuses: floor it onto the grid
                # instead - the start itself is off the grid (#1306, #3458).
                widened = widen_to_grain(boundary_stamp, align)
                cut = True
                if stack_runs.ledger_moment(widened) <= stack_runs.ledger_moment(start):
                    continue
            end = stack_rerun.as_bound(widened, upper=True)
            # scoped as this command ran: its runtime and target, or the paste fills another HDB
            command = remedy.command(f"job backfill {worker} --from {start} --to {end}{flag}")
            command = command.strip("`")
            out.append({
                "worker": worker,
                "range_from": start,
                "range_to": end,
                "source_version": version,
                "command": command,
            })  # fmt: skip
    return out, cut


def _plant_start(needed: bool) -> tuple[datetime | None, str]:
    """(when the plant's day began, "") - or (None, why not): only a refill needs the roll, so
    a job with no twin does not ask, and the gaps are listed whether or not the plant answers."""
    if not needed:
        return None, ""
    try:
        return _plant_day_start(), ""
    except UqsError as exc:
        return None, str(exc)


_JobOpt = job_arg("The streaming job, e.g. markout", completion.streaming_jobs)


@job_app.command(
    "gaps",
    rich_help_panel=JOB_OPERATIONS_PANEL,
    cls=needs_pipelines("reads this tree's streaming jobs' coverage", ReadOnly),
)
def gaps(
    job: _JobOpt,
    range_from: RangeFromOpt = None,
    range_to: RangeToOpt = None,
    day: DateOpt = None,
    last: LastOpt = None,
    interactive: InteractiveOpt = False,
    as_json: GapsJson = False,
) -> None:
    """Find where in [--from, --to) a streaming job was not up and subscribed.

    A restarted job rebuilds its state from the day's log but does not publish
    again what it missed, so these are the holes in its output. Each is
    followed by the backfill that refills it, when a bounded worker fills
    what the job publishes (its "twin"); a job without one cannot be
    refilled from here.

    An end past now is read up to now: the future is not an outage.

    The record is uptime, not output: a job that was up but received nothing
    shows no gap. Each session's end is its last beat, so a gap can be up to
    a minute wider than the real outage - never narrower.
    """
    try:
        bound_from, bound_to = until_now(*timerange.resolve(range_from, range_to, day, last).bounds)
        holes, twins, sessions = stack_uptime.gaps(_paths(), job, bound_from, bound_to)
    except UqsError as exc:
        _die(exc)
    start, refused = _plant_start(bool(twins and holes))
    if as_json:
        found, cut = refills(holes, twins, start) if start else ([], False)
        emit({
            "job": job,
            "gaps": [
                utc_times({"range_from": h["range_from"], "range_to": h["range_to"]})
                for h in holes
            ],
            "sessions": sessions,
            "refillable": bool(twins),
            "refills": [utc_times(r) for r in found],
            "today_not_refillable": cut,
            "refill_refused": refused or None,
        })  # fmt: skip
        return
    if not holes:
        console.print(f"[green]{job} was up throughout[/] - no gaps in the range")
        return
    table = Table(title=f"{job}: not up and subscribed")
    for col in ("range_from", "range_to"):
        table.add_column(col, no_wrap=True)
    for hole in holes:
        table.add_row(str(hole["range_from"]), str(hole["range_to"]))
    _show(table, interactive)
    if sessions == 0:
        console.print(
            f"[yellow]no uptime recorded for {job} at all[/] - it never ran here, or ran "
            "before uptime was recorded, so the whole range reads as down"
        )
    if not twins:
        console.print(
            f"no bounded worker fills what {job} publishes, so these gaps cannot be "
            "refilled from here"
        )
        return
    if start is None:
        console.print(f"[yellow]no refill is advised[/]: {refused}")
        return
    found, cut = refills(holes, twins, start)
    if found:
        console.print("\n[bold]refill[/] - re-running is idempotent: covered windows are skipped")
    for refill in found:
        console.print(f"  {refill['command']}", soft_wrap=True)
    unnamed = sorted({r["worker"] for r in found if r["source_version"] is None})
    if unnamed:
        console.print(
            f"[yellow]add --source-version RELEASE[/] to the refill of {', '.join(unnamed)}: "
            "it declares no default, so which release of its source to record "
            "coverage under is yours to name"
        )
    if cut:
        console.print(
            "[yellow]today's part of these gaps is not refillable yet[/]: a backfill cannot "
            "write rows dated today, which belong to the tickerplant until its end of day "
            "(the plant's day began " + start.isoformat() + "). "
            "Run this same `uqs job gaps` command after end of day for its refill."
        )
