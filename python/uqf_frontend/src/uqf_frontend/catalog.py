"""The queryable-surface whitelist: which tables a desk may browse, which of
their columns may be filtered, and what q type each column holds.

This module is the security boundary. No client input is ever
interpolated into query text, so the only things a caller can influence are
(a) which table, (b) which columns, (c) which operator, and (d) which values
- and (a) through (c) are checked against this catalog before anything is
sent. Values never enter query text at all; they travel as typed IPC
arguments (see queries.py).

**THE STACK OWNS THE CATALOG.** It is not data in this package. `Catalog`
below asks the running stack two questions and browses the INTERSECTION of
the answers:

    what EXISTS      queries.SCHEMA, routed to a data tier -> `meta`
    what is ALLOWED  queries.CATALOG, called on the gateway -> `.qcat`

Being in one answer is never enough. A table the database holds that nothing
describes is not browsable, so a new table stays invisible until somebody
says what it is for; a table `.qcat` describes that the database does not
hold is not browsable either, so a typo or a stale entry exposes nothing.
The intersection fails closed in both directions.

WHY IT MOVED. Both halves used to be CSVs here - `tables.csv` for the prose
and `columns.csv` for 203 rows of table, column and type. The second was a
COPY of src/etl/plant_tables.q, and `test_catalog_drift.py` existed
solely to keep the copy honest. Asking `meta` deletes the copy instead of
moving it, which is the same argument uqs's own `schema` command already
makes: a catalogue of DECLARATIONS is confidently wrong exactly when it
matters - a tickerplant that failed to load its schema file, an RDB that has
not replayed, a table nobody publishes into. The prose, which cannot be
derived, went to `.qcat` in scripts/processes/uqs_catalog.q, next to the
tables it describes; tests/q/test_catalog.q holds every published table to
being either described there or explicitly hidden with a reason.

It also freed this package: the one thing tying it to the q tree was that
copy and the test that policed it, and both are gone.

`filterable` is DERIVED rather than stored: it is exactly "every column whose
type is not in UNFILTERABLE (LIST, CHAR)", and writing it down would create a second place for it to
disagree with the types beside it. Vector-valued columns
(`fx_orderbook.bid_prices` and friends) are deliberately NOT filterable - a per-row
list of level prices has no sensible scalar comparison, and offering one
would invite confusing results. `meta` reports them with a BLANK type
character, which is how they arrive as LIST.

`decimals` is how many places a value is SHOWN with, resolved column, then
table, then type (see DEFAULT_DECIMALS and Table.decimals_for). It lives
here because this file already says what type each column holds, and a
display width kept anywhere else would be a second copy of that fact. Only
the type-level defaults are populated today: the per-table and per-column
overrides were carried by CSV fields that were never once filled in, so they
are reachable through the dataclass and no longer have a source.
"""

from __future__ import annotations

import dataclasses
import logging
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from enum import StrEnum
from typing import TYPE_CHECKING

from uqs.generated.q_facts import Q_TYPE_NAMES

if TYPE_CHECKING:  # queries imports Table and QType from here at runtime
    from uqf_frontend.gateway import Gateway

log = logging.getLogger(__name__)

#: How many decimal places a value of each type is shown with, when neither
#: the column nor its table says otherwise.
#:
#: A float gets five, which is enough for an FX rate quoted in pips (a JPY
#: pair moves in the second decimal, a EURUSD pair in the fourth, and a
#: fifth carries the fractional pip venues actually quote). A timestamp or
#: timespan gets three - milliseconds - because q carries nanoseconds and a
#: table of nine-digit fractions is unreadable at a glance, while seconds
#: alone hide the ordering within a burst.
#:
#: Everything else is shown as it arrives: a symbol has no decimals, and a
#: long is a count or an id, where a decimal point would be an invention.
DEFAULT_DECIMALS: dict[str, int] = {
    "float": 5,
    "timestamp": 3,
    "timespan": 3,
}


class QType(StrEnum):
    """The q types this layer knows how to coerce a JSON value into.

    THE AUTHORITY for which column types the browser supports (#1364). The
    other homes of the set are held to it by tests: uqs's scaffold
    (`uqs.scaffold.columns.TYPES`) may only accept types listed here,
    `models.ColumnInfo.type` is a Literal of exactly these values, and
    web/src/api/ `ColumnType` offers the same words (test_api_types.py).
    """

    SYMBOL = "symbol"
    TIMESTAMP = "timestamp"
    TIMESPAN = "timespan"
    FLOAT = "float"
    LONG = "long"
    INT = "int"
    SHORT = "short"
    BOOLEAN = "boolean"
    DATE = "date"
    TIME = "time"  # time of day, to the millisecond - q's `time`, not a timestamp
    CHAR = "char"  # shown, never filtered on: kola has no char atom to send (see Table.filterable)
    GUID = "guid"  # run identity: filtered by exact match, never by range
    LIST = "list"  # vector-valued column: returned, never filtered on


#: Operators a caller may name. Each maps to an entry in the q-side operator
#: dictionary, browse_ops in scripts/torqcode/gateway/browse.q - adding one here
#: without adding it there is caught by test_security.py.
OPERATORS = frozenset({"eq", "ne", "lt", "le", "gt", "ge", "in"})

#: Operators that take a list rather than a scalar.
LIST_OPERATORS = frozenset({"in"})

#: The operators a guid column takes: it is matched exactly, never by range
#: (QType.GUID) - an id's byte order is nothing a caller means (FRONTPY-15).
GUID_OPERATORS = frozenset({"eq", "ne", "in"})


def column_operators(qtype: QType, filterable: bool) -> list[str]:
    """The operators a filter on a column of this type takes, sorted: none for
    an unfilterable column, GUID_OPERATORS for a guid, else every operator.
    The rule queries.build_filters enforces, served per column by /catalog so
    the Desk does not offer one the server refuses (FRONTPY3-7)."""
    if not filterable:
        return []
    return sorted(GUID_OPERATORS if qtype is QType.GUID else OPERATORS)


#: Types a column may have and still be shown but not filtered on: a list per
#: row has no scalar comparison, and a char has no atom kola can send (a
#: one-character str is a symbol, and bytes are a char VECTOR that
#: .uqf.browse already reads as a guid).
UNFILTERABLE = frozenset({QType.LIST, QType.CHAR})


@dataclass(frozen=True)
class Table:
    """One queryable table and its columns."""

    name: str
    columns: dict[str, QType]
    description: str
    #: This table's own decimal places, applied to every numeric column it
    #: has no specific answer for. None means "use the type's default".
    decimals: int | None = None
    #: Per-column overrides, for the columns that differ from the rest of
    #: their table - a size in whole units beside a rate in fractional pips.
    column_decimals: dict[str, int] = field(default_factory=dict)
    #: Columns a caller may filter on - everything except vector-valued ones.
    filterable: frozenset[str] = field(init=False)

    def __post_init__(self) -> None:
        object.__setattr__(
            self,
            "filterable",
            frozenset(c for c, t in self.columns.items() if t not in UNFILTERABLE),
        )

    def decimals_for(self, column: str) -> int | None:
        """How many decimal places `column` is shown with, or None to show
        the value exactly as it arrives.

        Column first, then the table, then the type - narrowest answer wins,
        which is what makes a per-table default useful: set it once and name
        only the columns that disagree.
        """
        if column in self.column_decimals:
            return self.column_decimals[column]
        qtype = self.columns.get(column)
        if qtype is None or qtype is QType.LIST:
            return None
        if qtype in (QType.FLOAT, QType.TIMESTAMP, QType.TIMESPAN):
            if self.decimals is not None:
                return self.decimals
            return DEFAULT_DECIMALS[qtype.value]
        return None


#: A `meta` type character to the type this layer coerces into.
#:
#: LOWERCASE ONLY, and that is the whole rule q uses: a lowercase character
#: means a SIMPLE vector - one atom per row - and an UPPERCASE one means a
#: nested column, a list per row. `fx_orderbook.bid_prices` reports `F` once it
#: holds float vectors, and a blank only while the table is still empty.
#:
#: That distinction is load-bearing and was nearly got wrong: an earlier
#: version of this map had the blank and no uppercase, which worked against
#: the empty table declarations and would have raised on the first populated
#: `fx_orderbook` - taking the whole catalog down with it, since one unmappable
#: column makes every table unbuildable. Tested now against a table with rows
#: in it, which is the only version of this test that means anything.
#:
#: q's own character -> name map (uqs.generated.q_facts, #1785) kept to the
#: names QType lists: QType is the explicit subset, so a lowercase character
#: whose type it does not name is refused by name instead of silently
#: becoming something filterable.
_QTYPE_BY_CHAR: dict[str, QType] = {
    char: QType(name) for char, name in Q_TYPE_NAMES.items() if name in {q.value for q in QType}
}


def _qtype(char: str) -> QType | None:
    """One `meta` type character as the type this layer coerces into.

    Nested and empty columns are LIST, which `Table.filterable` excludes -
    a list per row has no scalar comparison. Everything else must be a
    lowercase character this layer knows; None means it does not, and the
    caller refuses it by name rather than guessing.
    """
    if char == "" or char.isspace():
        return QType.LIST
    if char.isupper():
        return QType.LIST
    return _QTYPE_BY_CHAR.get(char)


class Catalog:
    """The queryable surface, as the running stack reports it.

    Two questions, asked of the two processes that can answer them, and
    intersected:

    * `queries.SCHEMA`, routed to a data tier - which tables EXIST, and what
      `meta` says each column's type is.
    * `queries.CATALOG`, called on the gateway - which tables a desk MAY see
      and what each is for, from `.qcat` in
      scripts/processes/uqs_catalog.q.

    **The intersection is the allowlist, and it fails closed.** A table the
    database has that nothing describes is not browsable, so a new table is
    invisible until somebody says what it is for. A table `.qcat` describes
    that the database does not have is not browsable either, so a typo or a
    stale entry exposes nothing. Being in one list is never enough.

    Until this existed both halves were CSVs in this package, including a
    203-row copy of every column and type that needed a drift test to keep it
    honest against the q declarations. Asking `meta` deletes the copy rather
    than moving it - the same argument uqs's own `schema` command makes, that
    a catalogue of declarations is confidently wrong exactly when it matters.

    `meta` is asked of the rdb first and then, for the described tables the
    rdb does not hold, of the HDB (FRONT3-6): a table only a bounded worker
    writes lives in the HDB alone, and asking the rdb only left it
    unbrowsable on every tier. Where both hold a table the rdb's columns
    win - the HDB adds its partition column, which a read of today has not.
    An HDB that cannot answer leaves those tables absent; it never takes
    the rdb's tables down with it.

    Cached after the first COMPLETE answer: every described table found in
    `meta` (or skipped by name). A table added to a running stack needs a
    restart to be browsable, which is the same restart the stack needs to
    publish into it. A partial answer - an rdb asked before it had
    subscribed holds only some of the described tables - is served, with a
    table it lacks kept from the previous answer while it is still described, and
    asked again once PARTIAL_RETRY_SECONDS have passed (#3185): cached, it
    made every table the rdb did not yet hold a 422 until the API restarted.
    Each partial answer in a row doubles that wait, up to
    PARTIAL_RETRY_MAX_SECONDS (FRONT3-6): a described table no tier holds -
    one nothing has published into yet - otherwise rebuilt the whole catalog
    every 30 seconds for as long as the API ran.
    """

    #: How long the first partial answer is served before the stack is asked again.
    PARTIAL_RETRY_SECONDS = 30.0
    #: The longest a partial answer is served: the wait doubles up to here.
    PARTIAL_RETRY_MAX_SECONDS = 960.0
    #: How long a complete answer is served: a column added to a live table (`uqs table apply
    #: --experimental`) shows within this, with no restart of the API.
    COMPLETE_TTL_SECONDS = 900.0

    def __init__(self, gateway: Gateway, clock: Callable[[], float] = time.monotonic) -> None:
        self._gateway = gateway
        self._clock = clock
        self._tables: dict[str, Table] | None = None
        #: When a partial answer was built; None once an answer is complete.
        self._partial_at: float | None = None
        #: When the answer was built, partial or not: a complete one is asked again after its TTL.
        self._built_at: float | None = None
        #: How many partial answers in a row: each doubles the retry wait.
        self._partials = 0
        #: Failed refreshes in a row, and the clock time before which none is tried again.
        self._failures = 0
        self._retry_after = 0.0
        #: `table -> why`, for each described table left out because a
        #: column's type is not one this layer knows. Filled by `tables()`.
        self.skipped: dict[str, str] = {}

    def tables(self) -> dict[str, Table]:
        """Every browsable table, built once and cached.

        Propagates whatever the gateway raises - `GatewayUnavailable` when
        the stack is down. The browse endpoints then fail the way every other
        gateway-backed view already fails, rather than serving an empty
        whitelist, which would read to a caller as "there is no such table".
        """
        stale = (
            self._partial_at is not None
            and self._clock() - self._partial_at >= self.retry_seconds()
        )
        expired = (
            self._built_at is not None
            and self._clock() - self._built_at >= self.COMPLETE_TTL_SECONDS
        )
        if self._tables is not None and self._clock() < self._retry_after:
            return self._tables
        if self._tables is None or stale or expired:
            from uqf_frontend.errors import FrontendError

            held = (self._tables, self._partial_at, self._partials, dict(self.skipped))
            try:
                self._tables = self._build()
            except FrontendError as exc:
                # an answer we already hold beats an error on every request while the gateway is
                # down: ask again after a growing wait. With nothing cached, still raise.
                if held[0] is None:
                    raise
                self._tables, self._partial_at, self._partials = held[0], held[1], held[2]
                self.skipped = held[3]
                self._failures += 1
                wait = min(
                    self.PARTIAL_RETRY_SECONDS * 2 ** (self._failures - 1),
                    self.PARTIAL_RETRY_MAX_SECONDS,
                )
                self._retry_after = self._clock() + wait
                log.warning("catalog refresh failed, serving the cached one for %ss: %s", wait, exc)
                return self._tables
            self._failures, self._retry_after = 0, 0.0
            self._built_at = self._clock()
        return self._tables

    def retry_seconds(self) -> float:
        """How long the current partial answer is served before the stack is
        asked again: PARTIAL_RETRY_SECONDS, doubled for each partial answer
        before it in a row, never more than PARTIAL_RETRY_MAX_SECONDS."""
        wait = self.PARTIAL_RETRY_SECONDS * 2 ** max(self._partials - 1, 0)
        return min(wait, self.PARTIAL_RETRY_MAX_SECONDS)

    def table(self, name: str) -> Table:
        """Look up a table, or refuse it by name."""
        from uqf_frontend.errors import ValidationFailed

        tables = self.tables()
        try:
            return tables[name]
        except KeyError:
            if name in self.skipped:
                raise ValidationFailed(
                    f"table {name!r} is not browsable: {self.skipped[name]}"
                ) from None
            known = ", ".join(sorted(tables))
            raise ValidationFailed(
                f"unknown table {name!r}; queryable tables are: {known}"
            ) from None

    def _build(self) -> dict[str, Table]:
        described = self._described()
        columns, self.skipped = self._columns(set(described))
        for name, why in sorted(self.skipped.items()):
            log.warning("table %s is not browsable: %s", name, why)
        absent = set(described) - set(columns) - set(self.skipped)
        self._partial_at = self._clock() if absent else None
        self._partials = self._partials + 1 if absent else 0
        # a described table the tiers did not answer for (an rdb mid-restart, an HDB down) keeps
        # the answer it had: merely absent is not gone. One no longer described is dropped.
        kept = {
            n: dataclasses.replace(t, description=described[n])
            for n, t in (self._tables or {}).items()
            if n in absent
        }
        built = {
            name: Table(
                name=name,
                columns=columns[name],
                description=described[name],
            )
            for name in sorted(set(described) & set(columns))
        }
        merged = {**kept, **built}
        return {n: merged[n] for n in sorted(merged)}

    def _described(self) -> dict[str, str]:
        """`table -> description`, from .qcat on the gateway."""
        from uqf_frontend import ops, queries

        rows = ops._as_rows(self._gateway.call(queries.CATALOG))
        return {str(r["table"]): _text(r["description"]) for r in rows}

    def _columns(self, described: set[str]) -> tuple[dict[str, dict[str, QType]], dict[str, str]]:
        """`(table -> {column: type}, table -> why it is skipped)`, from
        `meta` on the data tiers - for the DESCRIBED tables only.

        The rdb first, then the HDB for whatever described table the rdb
        does not hold (FRONT3-6). An HDB that refuses or cannot be reached
        is logged and leaves those tables absent - asked again with the rest
        of a partial answer - rather than failing tables the rdb answered.

        `meta` covers every table on the rdb, the vendored `quote`/`trade`
        included; a table .qcat does not describe is never exposed, so its
        columns are never looked at.

        A described table with a column whose `meta` character is not in
        _QTYPE_BY_CHAR is SKIPPED, not fatal (#1364): it was a ValueError
        that took /catalog and every /query down for all the other tables
        too. Skipping fails closed - the table is simply not browsable, and
        `Catalog.table` names the column when someone asks for it - and
        the reason is logged and kept in `Catalog.skipped`.
        """
        from uqf_frontend import ops, queries
        from uqf_frontend.errors import FrontendError

        rows = ops._as_rows(self._gateway.route(queries.SCHEMA, (), ["rdb"]))
        held = {str(r["table"]) for r in rows}
        if described - held:
            try:
                hdb = ops._as_rows(self._gateway.route(queries.SCHEMA, (), ["hdb"]))
            except FrontendError as exc:
                log.warning("the HDB did not answer meta; tables only it holds are absent: %s", exc)
                hdb = []
            rows = rows + [r for r in hdb if str(r["table"]) not in held]

        out: dict[str, dict[str, QType]] = {}
        skipped: dict[str, str] = {}
        for row in rows:
            table = str(row["table"])
            if table not in described:
                continue
            char = _text(row["kind"])
            qtype = _qtype(char)
            if qtype is None:
                skipped.setdefault(
                    table,
                    f"{table}.{row['column']}: meta reports type character {char!r}, "
                    "which this layer cannot coerce - add it to QType "
                    "(and web/src/api/ ColumnType), or the column "
                    "cannot be filtered on safely",
                )
                continue
            out.setdefault(table, {})[str(row["column"])] = qtype
        for table in skipped:
            out.pop(table, None)
        return out, skipped


def _text(value: object) -> str:
    """One q char vector as a Python string.

    kola hands a char column back as bytes on some paths and str on others,
    and a blank `meta` type arrives as either "" or " ". Normalised here so
    the two callers above do not each guess.
    """
    if isinstance(value, bytes):
        return value.decode()
    return "" if value is None else str(value)
