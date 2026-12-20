"""A site's own process.csv columns, declared, never invented (#1191).

A site launcher may read a column TorQ's process.csv does not have: one
customised torq.sh reads `taskset_no`, the CPU affinity its q wrapper takes
(`3`, or `3:5`). Its lookup finds the column by its header, and with no such
header it builds `{if(NR == 2) print $}` - an awk syntax error for every
process it starts.

`UQS_PROCESS_FIELDS` declares those columns, comma- or space-separated, and
`uqs deploy push --process-fields` writes it into a target's deploy.env. Each
declared column is appended to the generated header, after `qcmd`, and every
row carries it: empty unless the site's own process.csv or
process_overrides.csv gives that process a value
(`uqs config set tp1 taskset_no=3`). A column the site's file has and the
variable does not declare is refused by name. A value is never derived or guessed. With
nothing declared, process.csv's columns are TorQ's own, exactly as before.
"""

from __future__ import annotations

import os
import re
from collections.abc import Iterable

from uqs.model.pipelines import PROCESS_CSV_FIELDS
from uqs.paths import UqsError, UqsUsageError

#: The variable that declares a site's extra process.csv columns.
PROCESS_FIELDS_ENV = "UQS_PROCESS_FIELDS"

#: A column torq.sh's `awk -F,` header match can find: no comma, quote or space.
_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def parse(value: str, source: str = PROCESS_FIELDS_ENV) -> tuple[str, ...]:
    """The column names in `value`, in order and once each - refused, naming
    `source`, when one is not a plain name or is already TorQ's own."""
    names = tuple(dict.fromkeys(n for n in re.split(r"[\s,]+", value.strip()) if n))
    for name in names:
        if not _NAME.fullmatch(name):
            raise UqsError(
                f"{source}: {name!r} is not a column name - letters, digits and _ only, "
                "and not starting with a digit"
            )
        if name in PROCESS_CSV_FIELDS:
            raise UqsError(f"{source}: {name!r} is already one of process.csv's own columns")
    return names


def declared() -> tuple[str, ...]:
    """The site columns UQS_PROCESS_FIELDS declares; () when it is unset."""
    return parse(os.environ.get(PROCESS_FIELDS_ENV, ""))


def process_csv_fields() -> tuple[str, ...]:
    """The generated process.csv's columns: TorQ's own, then the site's."""
    return PROCESS_CSV_FIELDS + declared()


def refuse_undeclared_columns(path: object, fieldnames: Iterable[str]) -> None:
    """Refuse a process.csv at `path` whose header has a column the generated
    one would not carry - by name, with the variable that declares it, not the
    csv module's ValueError on writing it (#3390). A site file's own
    `taskset_no` is exactly such a column until UQS_PROCESS_FIELDS names it."""
    fields = process_csv_fields()
    extra = [name for name in fieldnames if name not in fields]
    if extra:
        raise UqsError(
            f"{path} has column(s) {extra} that are not process.csv's columns - "
            f"declare a site's own column in {PROCESS_FIELDS_ENV} "
            f"(e.g. {PROCESS_FIELDS_ENV}={extra[0]})"
        )


def refuse_unknown_field(field: str, context: str, *, usage: bool = False) -> None:
    """Refuse `field` unless it is a column of the generated process.csv -
    naming where a site's own column is declared, since that is what a
    `taskset_no` refused here is missing."""
    fields = process_csv_fields()
    if field not in fields:
        raise (UqsUsageError if usage else UqsError)(
            f"{context}: {field!r} is not one of process.csv's columns {list(fields)} - "
            f"a site's own column, such as taskset_no, is declared in {PROCESS_FIELDS_ENV}"
        )


def field_value(row: dict[str, str], field: str) -> str:
    """`field` of a process.csv row, refused when the row has no such column
    - not "", which `$(uqs config show rdb1 prot)` would take for a value
    (#2608)."""
    if field not in row:
        raise UqsUsageError(f"unknown process.csv field: {field!r} - the row has {list(row)}")
    return row[field]
