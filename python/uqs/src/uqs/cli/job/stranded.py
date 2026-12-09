"""`uqs job stranded`: fills received later than a markout source's date_skew (#3471)."""

from __future__ import annotations

from datetime import timedelta

from rich.table import Table

from uqs import timerange
from uqs.cli.common import completion
from uqs.cli.common.concepts import job_arg
from uqs.cli.common.json_out import emit, json_opt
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
from uqs.stack import stranded as stack_stranded

StrandedJson = json_opt(
    '{"range_from", "range_to", "workers": [name], "stranded": [{worker, source, skew, '
    "arrival, source_date, lag, n, min_time, max_time}], "
    '"refills": [{worker, range_from, range_to, date_skew, source_version, command}]} - '
    "source_version is null where the worker declares no default: its command then omits "
    "--source-version, which the operator must add"
)

_JobOpt = job_arg(
    "A markout backfill worker, e.g. hdb_fx_markouts_backfill. Left out: every one",
    completion.backfill_workers,
    required=False,
)


@job_app.command(
    "stranded",
    rich_help_panel=JOB_OPERATIONS_PANEL,
    cls=needs_pipelines("reads this tree's workers and the HDB's partitions", ReadOnly),
)
def stranded(
    job: _JobOpt = None,
    range_from: RangeFromOpt = None,
    range_to: RangeToOpt = None,
    day: DateOpt = None,
    last: LastOpt = None,
    interactive: InteractiveOpt = False,
    as_json: StrandedJson = False,
) -> None:
    """List the fills no markout window reads, and print the backfill that refills them.

    A markout worker reads its source's executions where the partition date is within
    its declared date_skew days of the window. A fill the plant received later than
    that (a Friday fill redelivered on Monday) sits in a partition no window of its
    day reads: never scored, never counted. The range names the ARRIVAL partitions to
    read - only each one's source_time column is read - and each row says which day the
    fills were stamped on, how late they were and how many there are.

    Each run of days is followed by the `uqs job backfill ... --date-skew N` that
    reaches it: the declared skew stays as it is, so ordinary runs pay nothing. Coverage
    is per source release, and the windows were covered at the declared one, so the refill
    names a release of its own (`<default>.skew<N>`).

    Rows of venues a source leaves to another worker are counted too, so a count may be
    higher than what that worker would score.
    """
    try:
        bounds = timerange.resolve(range_from, range_to, day, last).bounds
        first = bounds[0].date()
        final = (bounds[1] - timedelta(microseconds=1)).date()
        names = stack_stranded.workers_for(_paths(), job)
        found = stack_stranded.find(_paths(), names, first, final)
    except UqsError as exc:
        _die(exc)
    advised = stack_stranded.refills(found)
    if as_json:
        emit({
            "range_from": first.isoformat(),
            "range_to": final.isoformat(),
            "workers": names,
            "stranded": [
                {
                    **r,
                    "arrival": r["arrival"].isoformat(),
                    "source_date": r["source_date"].isoformat(),
                }
                for r in found
            ],
            "refills": advised,
        })  # fmt: skip
        return
    if not found:
        console.print(
            f"[green]no stranded fills[/] in the partitions {first} to {final} for "
            f"{', '.join(names)}"
        )
        return
    table = Table(title=f"stranded fills, partitions {first} to {final}")
    for col in ("worker", "skew", "arrival", "source_date", "lag", "n", "min_time", "max_time"):
        table.add_column(col, no_wrap=True)
    for r in found:
        table.add_row(
            str(r["worker"]), str(r["skew"]), str(r["arrival"]), str(r["source_date"]),
            f"{r['lag']}d", str(r["n"]), str(r["min_time"]), str(r["max_time"]),
        )  # fmt: skip
    _show(table, interactive)
    console.print(
        "\n[bold]refill[/] - reads further back than the declared date_skew, under a release "
        "of its own so the windows already covered are planned again; a window replaces its "
        "rows, so a re-run is idempotent"
    )
    for refill in advised:
        console.print(f"  {refill['command']}", soft_wrap=True)
    unnamed = sorted({r["worker"] for r in advised if r["source_version"] is None})
    if unnamed:
        console.print(
            f"[yellow]add --source-version RELEASE[/] to the refill of {', '.join(unnamed)}: "
            "it declares no default, and a release not yet used is what makes the run plan "
            "the windows already covered again"
        )
