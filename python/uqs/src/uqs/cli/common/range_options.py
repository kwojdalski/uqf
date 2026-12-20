"""The time-range options every uqs command that takes a range shares (#1735).

One spelling everywhere - --from/--to, --date or --last - each resolved by
uqs.timerange.resolve. Their own module, not cli/common/shared.py, so shared.py keeps
to its line budget (test_module_split.py).
"""

from __future__ import annotations

from datetime import UTC, datetime
from typing import Annotated

import typer

from uqs.cli.common.choices import ChoiceOpt
from uqs.cli.common.vocabulary import duration, q_timespan
from uqs.generated import q_facts
from uqs.timerange import BOUND_FORMS, DAY_FORMS, Q_EARLIEST

#: A time range, the one way every command takes it (#1735): --from/--to,
#: --date or --last, resolved by uqs.timerange.resolve.
RangeFromOpt = Annotated[
    str | None,
    typer.Option(
        "--from", help=f"Start of the time range, included. A date or a timestamp: {BOUND_FORMS}"
    ),
]
RangeToOpt = Annotated[
    str | None,
    typer.Option("--to", help="End of the time range, exclusive. A date or a timestamp, as --from"),
]
DateOpt = Annotated[
    str | None,
    typer.Option(
        "--date",
        help=f"One day, {DAY_FORMS}: the same as --from D --to D+1",
    ),
]
#: `uqs job backfill`'s own --date: repeatable, one run over those days and none between
#: (#3481). Every other command takes DateOpt, and refuses a second one (single_date.py).
DatesOpt = Annotated[
    list[str] | None,
    typer.Option(
        "--date",
        metavar="DAY",
        help=f"A day, {DAY_FORMS}: the same as --from D --to D+1. Repeat it to run those days "
        "and none between, in one run: a covered day is skipped, and a failed one stops the run "
        "- run the same command again for the rest. Not with --from, --to or --last",
        show_default=False,
    ),
]
LastOpt = Annotated[
    float | None,
    duration(
        "--last",
        positive=True,
        help="Up to now, a DURATION - the same as --from now-DURATION --to now",
    ),
]

#: A cap on what one window of a bounded run reads: the window, the source's
#: reference lookback and the horizon reach together. A window over it is
#: refused, never clipped.
MaxReadSpanOpt = Annotated[
    str | None,
    q_timespan(
        "--max-read-span",
        help="Refuse the run when its widest window would read more than this DURATION: the "
        "window plus the source's reference lookback and horizon reach. Never clips the "
        "window - narrow the range or raise the cap. For a smoke run's size",
    ),
]

#: How long one bounded run may take (#3601): q looks between windows, never inside one, and
#: past the limit the run ends failed, or completed with clipped_to set when the worker
#: declares on_max_duration complete (src/etl/core/bounded_stop.q).
MaxDurationOpt = Annotated[
    str | None,
    q_timespan(
        "--max-duration",
        help="For this run: end it at the first window boundary past this DURATION, over the "
        "worker's declared max_duration. The run ends failed - or completed with clipped_to set, "
        "for a worker that declares on_max_duration complete - and a re-run plans what is left. "
        "A window already running is never cut; the status file's deadline says when a run that "
        "hangs is late",
    ),
]

#: How many days either side of a window a markout run reads, over its source's declared
#: date_skew (#3471): the way to reach a fill the plant received later than that.
DateSkewOpt = Annotated[
    int | None,
    typer.Option(
        "--date-skew",
        min=0,
        help="Read DAYS either side of each window, over the source's declared date_skew, to "
        "reach a fill the plant received later than that (`uqs job stranded` lists them and "
        "prints this). Only widens: a value under the declaration is refused by the run",
        show_default=False,
    ),
]

#: A setting for this run's process only (#3480): KEY=VALUE, repeatable. Python checks the
#: shape; q decides the keys.
SetOpt = Annotated[
    list[str] | None,
    typer.Option(
        "--set",
        metavar="KEY=VALUE",
        help="A process setting for this run only, repeatable: q options T (client timeout) "
        "and g (gc mode), and retry_max_attempts, retry_base_delay_ms, "
        "retry_max_delay_ms, webhook_timeout_ms, hdb_lock_wait_seconds (each a whole "
        "number; docs/guides/uqs.md has the units). Over the worker's declared settings; q "
        "refuses an unknown key or a malformed value, naming the known ones. Writes nothing "
        "to process_overrides.csv",
        show_default=False,
    ),
]

#: What a bounded run's write does with a row whose key is already there, for this run only:
#: q's strategies (.qetl.io.strategies), over the worker's declared one.
OnConflictOpt = ChoiceOpt(
    q_facts.IO_STRATEGIES,
    "--on-conflict",
    "For this run: what a write does with a row whose row_key is already there - "
    "{values}. Default: the worker's own "
    f"({q_facts.DEFAULT_IO_STRATEGY} unless it declares otherwise)",
)
#: Which gaps make an on_conflict fill patch a stored row, for this run only (#3486): q decides
#: the columns and refuses either option under any other strategy (src/etl/core/bounded_conflict.q).
FillWhenOpt = ChoiceOpt(
    q_facts.FILL_WHENS,
    "--fill-when",
    "With --on-conflict fill (or a worker that declares it): patch a stored row on a gap in "
    "{values} of the columns checked. Default: the worker's fill_when (any unless it declares "
    "otherwise)",
    notes={
        "any": "a null in one of them",
        "all": "only a row null in every one of them",
    },
)
FillColumnsOpt = Annotated[
    list[str] | None,
    typer.Option(
        "--fill-columns",
        metavar="COLUMN,...",
        help="With --on-conflict fill (or a worker that declares it): the output columns whose "
        "gaps count, comma-separated or repeated. Default: the worker's fill_columns (every "
        "column but the key and time unless it declares some). A patched row is still replaced "
        "whole, and never by a row that is null where the stored row holds a value",
        show_default=False,
    ),
]

#: The order a bounded run works through its range in (#3456), q's own values
#: spelled with hyphens.
WindowOrderOpt = ChoiceOpt(
    tuple(o.replace("_", "-") for o in q_facts.WINDOW_ORDERS),
    "--window-order",
    "The order to run the range's windows in - {values}. Either completes the same range",
    notes={
        "oldest-first": "the default",
        "newest-first": "the latest hours are queryable first; a day is sorted again after "
        "each of its windows",
    },
)

#: The same range on a command that acts on whole HDB partitions (`data
#: replay`, `data seed`, `data compress`), which takes whole days only and
#: refuses, never rounds, anything else (#2245, TimeRange.whole_days).
DayFromOpt = Annotated[
    str | None,
    typer.Option(
        "--from",
        help="Start of the time range, included - whole days only: a date, "
        f"{DAY_FORMS}, or a midnight",
    ),
]
DayToOpt = Annotated[
    str | None,
    typer.Option(
        "--to",
        help="End of the time range, exclusive - whole days only, as --from",
    ),
]


def _days_to_seconds(days: int | None) -> float | None:
    """--days N as the span in seconds `timerange.resolve` takes as its `last`."""
    return None if days is None else float(days * 86400)


#: More days back than q's timestamps reach (from 1709-01-01), refused naming the number typed
#: (#3637). Fixed at start, so a run across midnight is a day short of the bound, never past it.
MAX_DAYS = (datetime.now(UTC).date() - Q_EARLIEST.date()).days


def days_opt(help: str):  # noqa: A002
    """`--days N` on a whole-partition command (`data seed`, `sample`, `migrate`, `compress`,
    `replay`): the N whole days before today. Not `--last`, which is the exact duration up
    to now everywhere else. The callback hands the command seconds, as `--last` would."""
    return Annotated[
        int | None,
        typer.Option(
            "--days", min=1, max=MAX_DAYS, metavar="N", callback=_days_to_seconds, help=help
        ),
    ]


DaysOpt = days_opt(
    "The N whole days before today - --days 3 is the three days before today; "
    "today, the live day, is never in it"
)
#: The flag `timerange.resolve` names in a refusal for a range given as `--days`.
DAYS_FLAG = "--days"
