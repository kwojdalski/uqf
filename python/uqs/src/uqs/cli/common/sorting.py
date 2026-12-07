"""Sorting a listing by one of its columns: `--sort` and `--reverse`, the same
on every command that prints rows (#1728, #1858).

Split from cli/common/shared.py, which every command module imports for the app and
its refusals; this is the part only the listing commands use.
"""

from __future__ import annotations

import math
from collections.abc import Callable, Iterable, Mapping
from typing import Annotated, Any

import typer

from uqs.cells import cell
from uqs.cli.common.json_out import snake
from uqs.cli.common.shared import _die
from uqs.paths import UqsUsageError

#: The sort and its direction, the same on every listing (#1728, #1858).
SortOpt = Annotated[
    str | None,
    typer.Option("--sort", help="Sort by this column (case-insensitive, numeric-aware)."),
]
ReverseOpt = Annotated[
    bool, typer.Option("--reverse", help="Sort descending. Only meaningful with --sort.")
]


def _finite(text: str) -> float | None:
    """`text` as a finite number, or None - `nan`, `inf` and words are not."""
    try:
        number = float(text)
    except ValueError:
        return None
    return number if math.isfinite(number) else None


def _column_key(values: list[object]):
    """The sort key for a column: numeric when every non-empty cell is a
    finite number, else case-insensitive text for the whole column (#2415) -
    decided once per column, so the order is always a total one.

    An empty cell's key is None: empties group together after every value,
    in either direction (`_sorted_items`), rather than sorting as the empty
    string among real values - a process with no override set is not
    "before aaa", it is absent.
    """
    texts = [cell(v).strip() for v in values]
    numeric = all(_finite(t) is not None for t in texts if t)

    def key(value: object):
        text = cell(value).strip()
        if not text:
            return None
        return _finite(text) if numeric else text.casefold()

    return key


def _sorted_items[Row: dict](
    items: list[Row],
    sort: str | None,
    reverse: bool,
    columns: Iterable[str] = (),
    titles: Mapping[str, str] | None = None,
    keys: Mapping[str, Callable[[object], Any]] | None = None,
) -> list[Row]:
    """`items` ordered by one column, or untouched when none is named.

    The column is matched case-insensitively against the keys the rows
    actually have, because those differ per command and per kind - `list
    processes` has procname/proctype/port/startwithall, `list env` has
    name/value, `status` has Process/Status/PID/... - so there is no fixed
    set to validate against and an unknown name has to name the real ones
    back. Shared by every noun's `list --sort` and `uqs status --sort`.

    Numeric columns sort numerically. `port` is a string like "6051", and
    lexicographically "6100" sorts before "659" - which looks like the sort
    silently did nothing on the one column most worth sorting.

    An empty listing has no row to read its columns from: `columns`, where a
    command's columns are fixed, refuses an unknown --sort there too.

    `titles` maps a column's title as the table prints it to the row key it
    holds, where the two differ (`when` for `at`): a column is sorted by the
    word the reader sees on it, as well as by its key.

    `keys` gives a column whose cells are not plain numbers or words its own key
    (status's Responds: "12ms", "timeout"), returning None for an empty cell.
    Empty cells come last whichever the direction (#3396 CLIB3-10).
    """
    if not sort:
        return items
    names = list(items[0]) if items else list(columns)
    if not names:
        return items
    # a column by its title, or by the key --json prints it under (`process`
    # for procname, #2523); a title wins where the two collide
    known = {snake(column).casefold(): column for column in names}
    known |= {column.casefold(): column for column in names}
    shown = {t: k for t, k in (titles or {}).items() if k in names}
    known |= {title.casefold(): key for title, key in shown.items()}
    column = known.get(sort.strip().casefold())
    if column is None:
        offered = sorted({*names, *shown})
        _die(
            UqsUsageError(
                f"cannot sort by {sort!r}: no such column. Available: {', '.join(offered)}"
            )
        )
    if not items:
        return items
    key = (keys or {}).get(column) or _column_key([item.get(column, "") for item in items])
    keyed = [(key(item.get(column, "")), item) for item in items]
    filled = sorted((pair for pair in keyed if pair[0] is not None),
                    key=lambda pair: pair[0], reverse=reverse)  # fmt: skip
    return [item for _, item in filled] + [item for k, item in keyed if k is None]
