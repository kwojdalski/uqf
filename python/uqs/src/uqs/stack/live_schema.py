"""`uqs table apply --experimental`: bring the RUNNING stack up to the columns plant_tables.q
   declares,
without a restart (experimental; scripts/processes/uqs_live_schema.q is the plant's half).

q stays the authority: the operator adds the column at the END of the table in plant_tables.q
first, and
this only brings the live plant, its subscribers and the HDB's earlier days up to that file early.
Nothing
is decided here that the plant can decide: the plant answers `check` (keyed, Kafka envelope, row
numbers
that must stay last, declaration order, a type clash); this module adds what only the orchestrator
can
see - the switch, `--target`, the memory of the processes that hold
the table,
the plant's day roll - and the order of the work.

The order of `apply` is the requirement. Every step leaves the stack working, and the plant is last:
1. regenerate plant_schema.json and database.q (every uqs path that reads plant metadata refuses
until then);
2. under the HDB's write lock, fill the column into every earlier partition, then ask each hdb to
reload -
   otherwise the first end of day makes every older date of the table unreadable;
3. call the plant: flush, marker in the log, widen, notify every subscriber that takes a notice.
"""

from __future__ import annotations

import math
import os
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from typing import Any, Protocol

from uqs.paths import UqsError

EXPERIMENTAL_ENV = "UQF_EXPERIMENTAL_LIVE_SCHEMA"
#: Refuse a change this close to the plant's day roll (the HDB fill races the end of day's writes).
EOD_WINDOW_ENV = "UQF_LIVE_SCHEMA_EOD_WINDOW_S"
DEFAULT_EOD_WINDOW_S = 900
#: Memory: a new column takes its type's width a row, rounded up to a power of two, in every
#: process holding the table.
WARN_ROWS = 10_000_000
REFUSE_ROWS = 100_000_000
HEADROOM_SHARE = 0.25
#: The processes that always hold a table in memory; the jobs subscribed to it are added from the
#: plant's own subscriber list.
HOLDERS = ("rdb1", "wdb1", "sctp1")
#: Bytes a row of one column takes, by q type letter (lower case: a simple list).
WIDTH = dict(
    zip(
        "gpsbxchijefdtnzmuv",
        (16, 8, 8, 1, 1, 1, 2, 4, 8, 4, 8, 4, 4, 8, 8, 4, 4, 4),
        strict=True,
    )
)
#: A nested column (upper-case letter, e.g. a string "C"): a 8-byte pointer a row plus the value.
#: The new rows are all the empty list, but later rows are not, so this is a conservative guess for
#: the column's life: 8 + 56 bytes (a short string with q's 16-byte header and padding).
NESTED_ROW_BYTES = 64


class Plant(Protocol):
    """What the orchestrator asks of a running stack (stack/live_schema_plant.py is the real
    one)."""

    def has_change_function(self) -> bool:
        """True when the plant answered that it has the function, False when it answered that it has
        not (started without the switch); raises UqsError when it did not answer at all (down or
        frozen: not the same thing)."""
        ...

    def survey(self, table: str) -> dict[str, Any] | None: ...
    def check(self, table: str, names: list[str], types: str, declared: list[str]) -> str: ...
    def holder_stats(self, table: str) -> list[dict[str, Any]]: ...
    def add_column(
        self,
        table: str,
        names: list[str],
        types: str,
        declared: list[str],
        deadline: datetime | None = None,
    ) -> list[dict[str, Any]]:
        """`deadline`: the plant refuses to start the change after this UTC instant."""
        ...


@dataclass
class Plan:
    table: str
    added: list[tuple[str, str]] = field(default_factory=list)  # (name, q type letter)
    declared: list[str] = field(default_factory=list)
    refusals: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    subscribers: list[dict[str, Any]] = field(default_factory=list)
    memory: list[dict[str, Any]] = field(default_factory=list)
    #: publishers whose last batch to the table was old-shape (handle, user, ts, rows)
    stale: list[dict[str, Any]] = field(default_factory=list)
    nothing_to_do: bool = False
    #: the end-of-day window the plan was checked against, again checked by `apply`
    window_s: int = DEFAULT_EOD_WINDOW_S

    @property
    def ok(self) -> bool:
        return not self.refusals and not self.nothing_to_do


def column_bytes(rows: int, types: str) -> int:
    """What new columns of `types` (q type letters) allocate for `rows` rows: each its width a row
    (NESTED_ROW_BYTES for a nested type: upper case, or " " as plant_tables.q exports it) plus q's
    16-byte vector header, rounded up to a power of two (q's allocator)."""
    if rows <= 0:
        return 0
    return sum(
        2
        ** math.ceil(
            math.log2(16 + (NESTED_ROW_BYTES if t.isupper() or t == " " else WIDTH[t]) * rows)
        )
        for t in types
    )


def memory_findings(
    stats: list[dict[str, Any]], types: str
) -> tuple[list[dict], list[str], list[str]]:
    """Per holding process: rows and bytes; the warnings, and the refusals (rows over the cap, or
    bytes over a quarter of the process's own free memory). `free` is that process's room: its -w
    limit less what it uses, else the machine's memory less what every process of the stack uses."""
    rows_out, warnings, refusals = [], [], []
    for s in stats:
        n, free = int(s["rows"]), s.get("free")
        need = column_bytes(n, types)
        rows_out.append({"process": s["process"], "rows": n, "bytes": need, "free": free})
        if n > REFUSE_ROWS:
            refusals.append(
                f"{s['process']} holds {n:,} rows (cap {REFUSE_ROWS:,}): restart the stack instead"
            )
        elif free is not None and need > HEADROOM_SHARE * free:
            refusals.append(
                f"{s['process']} needs {need:,} bytes for the new column(s) and has "
                f"{int(free):,} free "
                f"(over {HEADROOM_SHARE:.0%}): restart the stack instead"
            )
        elif n > WARN_ROWS:
            warnings.append(
                f"{s['process']} holds {n:,} rows: the new column(s) take {need:,} bytes "
                f"and pause it briefly"
            )
    return rows_out, warnings, refusals


def declared_columns(found: dict, table: str) -> list[tuple[str, str]]:
    """The (name, type letter) columns plant_tables.q declares for `table`, from the exporter's
    document. A nested column is " " in an empty table: its element type letter (upper case, "F"
    for a list of floats) is the document's `nested` entry, and what every padder needs - a column
    sent as " " is padded with strings. One the document gives no element type stays " "."""
    for t in found["tables"]:
        if t["name"] == table:
            nested = t.get("nested", {})
            return [
                (c["name"], nested.get(c["name"], c["type"]) if c["type"] == " " else c["type"])
                for c in t["columns"]
            ]
    raise UqsError(f"{table!r} is not a table plant_tables.q declares")


def declared_sorting(found: dict, table: str) -> set[str]:
    """The columns plant_tables.q gives a sort role (a sort.csv row) for `table`."""
    for t in found["tables"]:
        if t["name"] == table:
            return {c for c, _ in t.get("sorting", [])}
    return set()


def plan(
    table: str,
    declared: list[tuple[str, str]],
    plant: Plant,
    *,
    experimental: bool,
    on_target: bool,
    env: dict[str, str] | None = None,
    require_capable: bool = False,
    sorted_columns: set[str] | None = None,
) -> Plan:
    """What an apply would do, and every reason it would not. Reads; changes nothing.

    `require_capable` (an attached stack): every subscriber of the table must be registered as
    taking the notice, a wdb without our overlay included (it would not widen its saved pieces).
    `sorted_columns`: the table's columns with a sort role (declared_sorting); a new one is refused,
    because the running wdb and rdb hold the sort rules they started with and would leave today's
    partition unsorted by it, unlike tomorrow's."""
    env = dict(os.environ if env is None else env)
    p = Plan(table, declared=[n for n, _ in declared])
    raw = env.get(EOD_WINDOW_ENV, str(DEFAULT_EOD_WINDOW_S))
    if raw.strip().isdigit():
        p.window_s = int(raw)
    else:
        p.refusals.append(f"{EOD_WINDOW_ENV} must be a whole number of seconds, not {raw!r}")
    if not experimental:
        p.refusals.append(
            "live schema changes are experimental; pass --experimental, or restart the "
            "stack to pick up "
            "plant_tables.q"
        )
    if on_target:
        p.refusals.append(
            "live schema changes on a target need a release: restart via `uqs deploy "
            "push --restart`"
        )
    if p.refusals:
        return p
    try:
        has_function = plant.has_change_function()
    except UqsError as exc:
        p.refusals.append(f"{exc}: nothing was changed - look at the plant, then retry")
        return p
    if not has_function:
        p.refusals.append(
            f"the plant has no live schema change: it was started without "
            f"{EXPERIMENTAL_ENV}=1 - restart the stack with it set, or restart to pick up "
            "plant_tables.q"
        )
        return p
    live = plant.survey(table)
    if live is None:
        p.refusals.append(f"the plant does not publish {table!r}")
        return p
    have = list(zip(live["columns"], live["types"], strict=True))

    # a string or nested column is " " in an empty table and "C"/"J"/... once it holds rows
    def same(t: str) -> str:
        return " " if t == " " or t.isupper() else t

    if [n for n, _ in declared[: len(have)]] != [n for n, _ in have] or [
        same(t) for _, t in declared[: len(have)]
    ] != [same(t) for _, t in have]:
        p.refusals.append(
            f"plant_tables.q declares {table} as {', '.join(n for n, _ in declared)}; the "
            f"plant has "
            f"{', '.join(n for n, _ in have)} - only columns appended at the end can be "
            f"added live (rename, "
            "retype, drop, reorder, insert: restart the stack instead)"
        )
        return p
    p.added = declared[len(have) :]
    ruled = sorted(n for n, _ in p.added if n in (sorted_columns or ()))
    if ruled:
        p.refusals.append(
            f"{', '.join(ruled)} {'has' if len(ruled) == 1 else 'have'} a sort role in "
            "plant_tables.q: the running wdb and rdb keep the sort rules they started with, so "
            "today's partition would not be sorted by it - restart the stack instead"
        )
    p.subscribers = live["subscribers"]
    p.stale = live.get("stale") or []
    if require_capable:
        p.refusals += [
            f"subscriber {s['who']} of {table} is not registered as taking the schema notice "
            "(it would keep the old shape)"
            for s in p.subscribers
            if not s["capable"]
        ]
    if not p.added:
        p.nothing_to_do = True
        return p
    why = plant.check(table, [n for n, _ in p.added], "".join(t for _, t in p.added), p.declared)
    if why:
        p.refusals.append(why)
    # a table the wdb saved earlier today is no refusal (#3677): the wdb widens its saved pieces on
    # the notice (one that cannot answers "failed" and is sent the old shape)
    window = p.window_s
    roll = live.get("roll_s")
    if roll is None:
        p.warnings.append(
            "the plant did not say when its day rolls: the end-of-day window was not checked"
        )
    elif roll < window:
        p.refusals.append(
            f"the plant's day rolls in {roll}s (inside the {window}s window): wait for "
            f"it, or restart"
        )
    p.memory, warn, refuse = memory_findings(
        plant.holder_stats(table), "".join(t for _, t in p.added)
    )
    p.warnings += warn
    p.refusals += refuse
    return p


@dataclass
class Result:
    plan: Plan
    regenerated: bool = False
    filled: bool = False
    readers: list[dict[str, Any]] = field(default_factory=list)
    outcomes: list[dict[str, Any]] = field(default_factory=list)
    next_steps: list[str] = field(default_factory=list)


def apply(
    p: Plan,
    plant: Plant,
    *,
    regenerate: Callable[[], bool],
    fill: Callable[[], bool],
    reload: Callable[[], list[dict[str, Any]]],
    now: Callable[[], datetime] = lambda: datetime.now(UTC),
) -> Result:
    """Do the work in the order the module says. `fill` runs under the HDB's write lock (the
    caller's closure); a step that throws stops the apply with the plant untouched.

    The fill takes minutes and the prompt before it takes as long as the operator does, so the
    plant's day roll is surveyed again just before the plant is called, and the call carries a
    deadline: the instant the end-of-day window opens."""
    if not p.ok:
        raise UqsError("; ".join(p.refusals) or "nothing to do")
    r = Result(p)
    r.regenerated = regenerate()
    r.filled = fill()
    r.readers = reload()
    live = plant.survey(p.table)
    roll = None if live is None else live.get("roll_s")
    if roll is not None and roll < p.window_s:
        raise UqsError(
            f"the plant's day rolls in {roll}s (inside the {p.window_s}s window) now that the HDB "
            "is filled: nothing was changed in the plant - wait for the roll and run it again, or "
            "restart"
        )
    deadline = None if roll is None else now() + timedelta(seconds=roll - p.window_s)
    names = [n for n, _ in p.added]
    r.outcomes = plant.add_column(
        p.table, names, "".join(t for _, t in p.added), p.declared, deadline
    )
    plain = [o for o in r.outcomes if not o.get("capable")]
    r.next_steps = [
        f"restart the producers of {p.table} when convenient: until then they send the "
        f"old shape and the plant pads it",
        "the change lasts until end of day or a restart; both start again from plant_tables.q",
    ]
    if plain:
        r.next_steps.insert(
            0,
            f"{len(plain)} subscriber(s) take no notice and keep the old shape of "
            f"{p.table}; one that restarts "
            "mid-day and replays the log will fail on the schema marker until it is "
            "restarted with the new code",
        )
    return r
