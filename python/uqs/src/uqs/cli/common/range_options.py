"""The time-range options every uqs command that takes a range shares (#1735).

One spelling everywhere - --from/--to, --date or --last - each resolved by
uqs.timerange.resolve. Their own module, not cli/common/shared.py, so shared.py keeps
to its line budget (test_module_split.py).
"""

from __future__ import annotations

from typing import Annotated

import typer

from uqs.cli.common.vocabulary import duration, q_timespan
from uqs.timerange import BOUND_FORMS, DAY_FORMS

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
DayLastOpt = Annotated[
    float | None,
    duration(
        "--last",
        positive=True,
        help="Up to now, a DURATION in whole days - --last 3d is the three days before "
        "today; "
        "today, the live day, is never in it",
    ),
]
