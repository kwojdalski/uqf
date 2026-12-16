r"""Server-authored q programs, and the coercion that feeds them.

The whole point of this module: **the q text below is a constant written
here, never assembled from client input.** A caller's table name, column
names and operator are validated against the catalog and then passed as
IPC *arguments*; a caller's values are passed as typed IPC arguments and
never rendered into text at all. That is the security guarantee, and it is
strictly stronger than escaping or quoting a concatenated string.

Three q details this depends on, all verified against a live KDB-X process
rather than assumed:

0. A TorQ backend evaluates a routed query with ``value`` (gateway.q:253), and
   ``value`` applied to a *list* **applies** rather than parses:
   ``value ("{[s] ...}"; `EURUSD)`` runs the lambda on the argument. That is
   what carries parameterisation through the gateway rather than losing it at
   the tier boundary. The lambda must be sent as a **char vector**, which
   means ``bytes`` from Python - kola maps ``str`` to a q *symbol*, and a
   symbol head makes ``value`` try to resolve a variable named the entire
   lambda text.

A naming hazard these programs must respect: **a q builtin cannot be used as
a lambda parameter name.** Doing so raises a bare ``'nyi`` when the lambda is
*called*, not when it is defined, and regardless of whether the body
references the parameter. ``{[ds;sv] 1+1}[\`a;\`b]`` fails because ``sv`` is
scalar-from-vector; ``{[ds;release] ...}`` is fine. ``test_q_programs.py``
checks every parameter in this module against the 182 reserved and ``.q``
names, because this trap has already cost this repository three separate
debugging sessions (``desc`` and ``tables`` in scripts/processes/torq_pipeline.q, and
``sv`` here).

1. A functional select accepts the table *name* as a symbol -
   ``?[`trades; ...; 0b; ()]`` - so there is no ``get`` on a
   caller-influenced symbol anywhere in the path.
2. In a functional where-clause a bare symbol is read as a *column name*.
   A symbol **value** must therefore be enlisted or it silently becomes a
   column reference. Any other type must **not** be enlisted, because a
   1-element list does not broadcast against a column vector and raises
   'length. The ``wrap`` lambda below encodes exactly that rule.
"""

from __future__ import annotations

import datetime as dt
import math
import re
import uuid
from typing import Any

import polars as pl

from uqf_frontend import instants
from uqf_frontend.catalog import GUID_OPERATORS, LIST_OPERATORS, OPERATORS, QType, Table
from uqf_frontend.errors import ValidationFailed
from uqf_frontend.limits import MAX_IN_VALUES, MAX_SYMBOL_CHARS

#: Every table a data tier holds, with each column's `meta` type character.
#:
#: The browsable surface is the INTERSECTION of this and CATALOG below: this
#: says what exists, that says what a desk is allowed to see and what it is
#: for. Neither alone is the allowlist.
#:
#: Routed to a tier rather than run on the gateway, because the gateway holds
#: no data and `meta` there would answer about the gateway's own namespace.
#:
#: `kind` rather than `type`, which is a q keyword. An untyped column - a
#: vector-valued one like `bid_prices` - has a BLANK character here, and that
#: is the LIST type the frontend refuses to filter on.
#: A plain expression, not a niladic lambda: q returns a `{[] ...}` sent with
#: no arguments as the FUNCTION, which kola cannot deserialise. See
#: test_q_programs.py, which has caught this twice.
SCHEMA = """raze {[nm] m:0!meta nm; ([] table:nm; column:m`c; kind:m`t)} each tables[]"""

#: What each browsable table is for, from `.qcat` on the gateway.
#:
#: The prose half of the catalog, and the only half that cannot be derived.
#: It lives in scripts/processes/uqs_catalog.q, which gateway1 loads via
#: VENDORED_LOAD_OVERLAY in uqs/stack/procs.py. A table `.qcat` hides, or
#: never describes, is not in this answer and so is not browsable.
#:
#: `call`, not `route`: this runs on the gateway process itself, which is
#: where .qcat is loaded. Routing it would ask a data tier about a namespace
#: it does not have.
CATALOG = ".qcat.surface[]"

#: Read one browsable table under the caller's query policy (#889).
#:
#: A gateway function, not a lambda: the data login (a non-trusted role) may
#: run it and nothing else. It takes table, filter columns, operator names,
#: values, a row cap and the tiers, turns them into a .dataaccess.getdata
#: request, and getdata holds that to the table's policy - see
#: scripts/torqcode/gateway/browse.q. An unknown operator is refused there
#: too, a second line of defence behind the catalog check.
BROWSE = ".uqf.browse"

#: Coverage intervals for one dataset at one source release, as understood at
#: an instant.
#:
#: Consumers must filter on ``source_version``; doing it inside
#: the program rather than in Python means a caller cannot omit it. Restatement adds
#: the same reasoning one dimension over: a coverage row is true *until
#: superseded*, so a read without an as-of silently reports withdrawn claims
#: as current.
#:
#: The as-of is a REQUIRED parameter for the reason `source_version` is:
#: an optional filter is one a caller forgets, and forgetting this one
#: returns a plausible interval list rather than an error. /coverage passes
#: the API host's clock (routes/query.py `_coverage`), not the gateway's
#: `.z.p`: the claims are stamped by the stack's clock, so an API host whose
#: clock runs behind the stack's does not see a claim recorded within that skew,
#: and still sees one superseded within it (FRONTPY3-6). The as-of is also
#: sent at microsecond precision against nanosecond `recorded_at`.
#:
#: `recorded_at<=at<superseded_at` — current rows carry `0Wp` rather than a
#: null precisely so this comparison needs no special case; see
#: `.qetl.coverage.still_current`.
#:
#: The parameter is `at`, not `asof`: **`asof` is a q builtin**, and a builtin
#: used as a lambda parameter raises a bare ``'nyi`` when the lambda is
#: CALLED - not when it is defined, and whether or not the body references it.
#: `test_q_programs.py` caught this before it shipped, which is the fourth
#: name this repository has lost to that trap.
#: The coverage slice is required for the same reason again, one dimension
#: further out (#185). A coverage read that names a dataset but not a slice
#: aggregates across every slice, so a range published for EURUSD alone
#: reports as covered for every symbol - the exact failure the column was
#: added to prevent, rebuilt on the HTTP side. The API calls it `slice`; the
#: ledger's q column and this function's argument are still `partition`
#: (#2261). The empty string maps to the q null symbol `, which is
#: .qetl.coverage's "this dataset has no slice dimension" sentinel and
#: matches only rows recorded under it.
#: Since #1081 a NAME on the gateway, not a lambda routed to the tiers: the
#: ledger is a file the workers persist (.qetl.coverage.ledger_path), not a
#: table any RDB or HDB holds, and gateway1 loads the reader. The same
#: arguments and the same answer as before - the claims current at the as-of.
COVERAGE = ".qetl.coverage.claims"

#: The claims a reader can query NOW - recorded at or before the dataset's
#: readiness watermark (#1094). COVERAGE means written: a backfill stages it
#: as it appends, before the HDB has finished and reloaded the date. /query's
#: require_coverage composes these too, so a short result is refused rather
#: than returned under a completeness guarantee.
READY_CLAIMS = ".qetl.coverage.ready_claims"

#: Every run of a worker - or of every worker, for the empty name - from the run
#: ledger (`etl_runs`), the gateway's `.uqf.worker_runs`
#: (scripts/torqcode/gateway/runs.q, #3516). A status file is one per process and
#: each run overwrites it; the ledger keeps them all. A NAME on the gateway, read
#: only, so a role is granted it as it is granted `.uqf.browse`.
WORKER_RUNS = ".uqf.worker_runs"

#: The coverage ledger's own interval arithmetic, run on the GATEWAY
#: (`Gateway.call`, not `route`): COVERAGE's rows come back razed from both
#: tiers, and only the gateway holds both halves, so that is where they are
#: composed. gateway1 loads src/etl/core/intervals.q for this. Names, not
#: lambdas - the arithmetic is the one copy a backfill also trusts, never a
#: second one here. `range_to>range_from` in COVERAGE drops a damaged row (the
#: ledger refuses one at write) rather than letting it fail the whole read.
#: GAPS is the one lambda: its bounds come from `coerce` as one-item
#: timestamp vectors, the only form kola carries a nanosecond in (#1371), and
#: it unwraps them for .qetl.coverage.gaps, which compares atoms.
COMPOSE = ".qetl.coverage.compose"
GAPS = "{[s;e;c] .qetl.coverage.gaps[first s;first e;c]}"


def coerce(value: Any, qtype: QType, column: str, *, as_list: bool) -> Any:
    """Turn one JSON value into the Python type kola maps to *qtype*.

    Verified kola conversions: ``str`` becomes a symbol atom, ``list[str]`` a
    symbol vector, ``float`` a float atom, ``int`` a long atom, ``bool`` a
    boolean atom, a polars ``Datetime("ns", "UTC")`` series a timestamp
    vector (`_utc`), a polars ``Duration("ns")`` series a timespan vector
    (`_nanoseconds`), and a polars ``Int16`` series a short vector (an `in`
    list for a short column, #1391).

    A timestamp must carry its timezone: this function requires UTC
    explicitly. That is not a workaround - it
    is the everything-is-UTC-internally rule enforced at the boundary
    where a browser's local time would otherwise leak in.
    """
    if as_list:
        if not isinstance(value, list) or not value:
            raise ValidationFailed(
                f"operator on column {column!r} needs a non-empty list of values"
            )
        if len(value) > MAX_IN_VALUES:
            raise ValidationFailed(
                f"operator on column {column!r} lists {len(value)} values; "
                f"at most {MAX_IN_VALUES} may be given"
            )
        values = [coerce(v, qtype, column, as_list=False) for v in value]
        if qtype is QType.SHORT:
            # A list of ints goes to q as a LONG vector, and KDB-X's `in`
            # refuses a short column against one with 'type (`1 2h in 1 2j`)
            # where `=` and an int column compare by value (#1391). The
            # gateway does not hold the table, so the column's type is known
            # here, from the catalog, and nowhere on the way: send the
            # column's own width. kola sends an Int16 series as a short
            # vector, which .uqf.browse passes through (browse_value).
            return pl.Series(column, values, dtype=pl.Int16)
        return values

    match qtype:
        case QType.SYMBOL:
            if not isinstance(value, str):
                raise ValidationFailed(f"column {column!r} is a symbol; expected a string")
            if len(value) > MAX_SYMBOL_CHARS:
                # q interns a symbol for good: an unbounded one grows the
                # gateway's and every tier's pool (#3344).
                raise ValidationFailed(
                    f"column {column!r} is a symbol; a value is at most "
                    f"{MAX_SYMBOL_CHARS} characters"
                )
            if "\x00" in value:
                raise ValidationFailed(f"column {column!r} is a symbol; a value holds no NUL")
            try:
                value.encode()
            except UnicodeEncodeError:  # a lone surrogate (FE-7)
                raise ValidationFailed(
                    f"column {column!r} is a symbol; a value holds a character that is not text"
                ) from None
            return value
        case QType.FLOAT:
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                raise ValidationFailed(f"column {column!r} is a float; expected a number")
            # JSON's NaN / Infinity, and 1e400, would reach q as 0n / 0w: a
            # filter on the null or infinite rows nobody asked for (#2526)
            try:
                number = float(value)
            except OverflowError:
                number = math.inf
            if not math.isfinite(number):
                raise ValidationFailed(f"column {column!r} is a float; expected a finite number")
            return number
        case QType.LONG:
            return _bounded_integer(value, column, "long", _LONG_LIMIT)
        case QType.INT:
            return _bounded_integer(value, column, "int", _INT_LIMIT)
        case QType.SHORT:
            return _bounded_integer(value, column, "short", _SHORT_LIMIT)
        case QType.DATE:
            return _date(value, column)
        case QType.TIME:
            return _time_of_day(value, column)
        case QType.BOOLEAN:
            if not isinstance(value, bool):
                raise ValidationFailed(f"column {column!r} is a boolean; expected true or false")
            return value
        case QType.TIMESTAMP:
            return _utc(value, column)
        case QType.TIMESPAN:
            return _nanoseconds(value, column)
        case QType.GUID:
            # Validated here rather than passed through, so a malformed id is
            # a 422 naming the column instead of a q-side type error the
            # caller cannot act on. Returned as bytes, which kola sends as a
            # q char vector that .uqf.browse parses with "G"$ (#1042): kola
            # refuses a uuid.UUID outright, and a str would arrive as a
            # symbol, which a guid column rejects with 'type.
            if not isinstance(value, str):
                raise ValidationFailed(f"column {column!r} is a guid; expected a string")
            try:
                return str(uuid.UUID(value)).encode()
            except ValueError as exc:
                raise ValidationFailed(
                    f"column {column!r} is a guid; {value!r} is not one"
                ) from exc
        case QType.LIST | QType.CHAR:  # pragma: no cover - blocked by Table.filterable
            raise ValidationFailed(f"column {column!r} is a {qtype} column and cannot be filtered")

    raise ValidationFailed(f"column {column!r} has unsupported type {qtype}")  # pragma: no cover


#: The widest finite long, int and short q holds. q reserves the null at the
#: bottom (0Ni is -2^31) and the infinities next to it at each end (0Wi is
#: 2^31-1, -0Wi is -(2^31-1)): a filter value there would match a sentinel,
#: so the finite range stops one short of each infinity (#2414, #2475). A
#: long past it would not reach q at all: kola fails converting it.
_LONG_LIMIT = 2**63 - 2
_INT_LIMIT = 2**31 - 2
_SHORT_LIMIT = 2**15 - 2


def _bounded_integer(value: Any, column: str, name: str, limit: int) -> int:
    """A JSON integer for a long, int or short column. Sent as a long, which q
    compares with the column by value (`5i=5j`, `5h<6j`, `1 2i in 1 2j`), so
    no cast is needed - only the range check, because a value q's int cannot
    hold would otherwise match nothing and say nothing. The exception is an
    `in` list for a short column, which `coerce` sends as a short vector:
    KDB-X refuses `1 2h in 1 2j` with 'type (#1391)."""
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValidationFailed(f"column {column!r} is a {name}; expected an integer")
    if not -limit <= value <= limit:
        raise ValidationFailed(
            f"column {column!r} is a {name}; {value!r} is outside -{limit} to {limit}"
        )
    return value


_DATE = re.compile(r"^\d{4}-\d{2}-\d{2}$", re.ASCII)
_TIME = re.compile(r"^(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?$", re.ASCII)


def _date(value: Any, column: str) -> dt.date:
    """`YYYY-MM-DD` as the date kola sends as a q date."""
    if not isinstance(value, str) or not _DATE.match(value):
        raise ValidationFailed(f"column {column!r} is a date; expected YYYY-MM-DD")
    try:
        return dt.date.fromisoformat(value)
    except ValueError as exc:
        raise ValidationFailed(f"column {column!r} is a date; {value!r} is not one") from exc


def _time_of_day(value: Any, column: str) -> dt.time:
    """`HH:MM:SS[.fff]` as the time kola sends as a q time.

    q's `time` is milliseconds: kola truncates a finer fraction without a word
    (4005 us arrives as 4 ms), so more than three digits are refused here
    rather than moved.
    """
    m = _TIME.match(value) if isinstance(value, str) else None
    if m is None:
        raise ValidationFailed(
            f"column {column!r} is a time; expected HH:MM:SS or HH:MM:SS.fff (milliseconds)"
        )
    hh, mm, ss, frac = m.groups()
    try:
        return dt.time(int(hh), int(mm), int(ss), int((frac or "").ljust(3, "0")) * 1000)
    except ValueError as exc:
        raise ValidationFailed(f"column {column!r} is a time; {value!r} is not one") from exc


#: The widest finite timespan q holds, in nanoseconds: one short of 0Wn
#: (2^63-1), which a filter value would otherwise match; one further is 0Nn
#: (#2475).
_SPAN_LIMIT = 2**63 - 2


def _nanoseconds(value: Any, column: str) -> pl.Series:
    """A whole number of nanoseconds as the one-item timespan vector kola
    sends as a q timespan, exact.

    Not a `timedelta`: that stops at the microsecond, so 1234 ns went to q as
    1 us and `skew eq 1234` matched nothing (#1329). kola has no Python atom
    that carries a nanosecond, but it sends a polars `Duration("ns")` series
    as a q timespan vector, and .uqf.browse unwraps a one-item one
    (browse_value). A fraction of a nanosecond is refused rather than
    rounded, and so is a count q has no timespan for.
    """
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValidationFailed(f"column {column!r} is a timespan; expected nanoseconds as a number")
    if isinstance(value, float):
        if not value.is_integer():
            raise ValidationFailed(
                f"column {column!r} is a timespan; {value!r} is not a whole number of nanoseconds"
            )
        value = int(value)
    if not -_SPAN_LIMIT <= value <= _SPAN_LIMIT:
        raise ValidationFailed(
            f"column {column!r} is a timespan; {value!r} nanoseconds is past what q can hold"
        )
    return pl.Series([value], dtype=pl.Int64).cast(pl.Duration("ns"))


#: The span a q timestamp covers, as nanoseconds since 1970, both ends
#: exclusive: -0Wp and 0Wp. q counts from 2000, so its range is shifted by
#: this; kola holds 0Wp at the widest a polars datetime goes.
_Q_EPOCH = 946_684_800 * 10**9
_STAMP_LIMITS = (-(2**63 - 1) + _Q_EPOCH, 2**63 - 1)


def bound(name: str, raw: str) -> pl.Series:
    """A route's own instant parameter as `_utc` reads a timestamp filter -
    exact to the nanosecond, refused past what q can hold - with a refusal
    that names the parameter, not a "column" the request never named (#3185).
    """
    return _utc(raw, name, said=f"{name}: ")


def _utc(value: Any, column: str, said: str | None = None) -> pl.Series:
    """An ISO-8601 string (or an aware datetime) as the one-item timestamp
    vector kola sends as a q timestamp, exact to the nanosecond.

    Not a `datetime`: that stops at the microsecond, so a `.z.p`-stamped row
    could not be asked for by the time the Desk shows for it - since #1317
    the value was refused rather than truncated (#1371). The text is read by
    the API's one instant parser (instants.nanoseconds, #2105): up to nine
    digits, an explicit offset required. An instant q has no timestamp for is
    refused too. .uqf.browse unwraps the vector (browse_value), as it does a
    timespan's.
    """
    said = said or f"column {column!r} is a timestamp; "
    if isinstance(value, dt.datetime):
        if value.tzinfo is None:
            raise ValidationFailed(f"{said}{value!r} needs an explicit timezone offset")
        value = value.isoformat()
    if not isinstance(value, str):
        raise ValidationFailed(f"{said}expected an ISO-8601 string")
    try:
        total = instants.nanoseconds(value)
    except instants.InstantRefused as exc:
        raise ValidationFailed(f"{said}{exc}") from None
    low, high = _STAMP_LIMITS
    if not low < total < high:
        raise ValidationFailed(f"{said}{value!r} is past what q can hold")
    return _stamp(total)


def _stamp(total: int) -> pl.Series:
    """Nanoseconds since 1970 as the one-item timestamp vector kola sends."""
    return pl.Series([total], dtype=pl.Int64).cast(pl.Datetime("ns", "UTC"))


def _cut_stamp(
    operator: str, value: str, column: str
) -> tuple[str, pl.Series | list[pl.Series]] | None:
    """A timestamp typed to fewer than nine fractional digits names the interval
    at that precision, not its first nanosecond (#3588): a cell shown to the
    millisecond, typed back, matches its row. THE one place the rule is written;
    the browser sends the text as typed. With t the typed instant and `unit` one
    of its last digit (a second when none is typed):

      eq  [t, t+unit)       sent as `within` its inclusive bounds
      ne  its complement    `notwithin`
      lt  below t           unchanged       ge  from t        unchanged
      le  below t+unit      as `lt` t+unit  gt  from t+unit   as `ge` t+unit

    so the four order operators agree with `eq` on every row. A nine-digit value,
    a non-text one and an `in` list keep today's exact comparison. Returns the
    operator and value to send, or None to send them as they are.
    """
    if not isinstance(value, str) or operator not in ("eq", "ne", "le", "gt"):
        return None
    digits = instants.fraction_digits(value)
    if digits >= 9:
        return None
    total = instants.nanoseconds(value)
    unit = 10 ** (9 - digits)
    if not total + unit < _STAMP_LIMITS[1]:
        raise ValidationFailed(
            f"column {column!r} is a timestamp; {value!r} is past what q can hold"
        )
    if operator in ("eq", "ne"):
        bounds = [_stamp(total), _stamp(total + unit - 1)]
        return ("within" if operator == "eq" else "notwithin"), bounds
    return ("lt" if operator == "le" else "ge"), _stamp(total + unit)


def build_filters(
    tbl: Table, filters: list[tuple[str, str, Any]]
) -> tuple[list[str], list[str], list[Any]]:
    """Validate filters against the catalog and split them into the three
    parallel argument lists ``BROWSE`` expects.

    Every rejection here happens before any IPC call.
    """
    columns: list[str] = []
    operators: list[str] = []
    values: list[Any] = []

    for column, operator, value in filters:
        if column not in tbl.columns:
            known = ", ".join(sorted(tbl.filterable))
            raise ValidationFailed(
                f"unknown column {column!r} on table {tbl.name!r}; filterable columns are: {known}"
            )
        if column not in tbl.filterable:
            raise ValidationFailed(
                f"column {column!r} holds a vector per row and cannot be filtered on"
            )
        if operator not in OPERATORS:
            known = ", ".join(sorted(OPERATORS))
            raise ValidationFailed(f"unknown operator {operator!r}; supported: {known}")
        if tbl.columns[column] is QType.GUID and operator not in GUID_OPERATORS:
            # An id has no order a caller means (FRONTPY-15): `run_id < x`
            # compares the bytes, and answered rows that look like a range.
            known = ", ".join(sorted(GUID_OPERATORS))
            raise ValidationFailed(
                f"column {column!r} is a guid, matched exactly; operator {operator!r} is "
                f"refused - use one of: {known}"
            )

        columns.append(column)
        coerced = coerce(value, tbl.columns[column], column, as_list=operator in LIST_OPERATORS)
        if tbl.columns[column] is QType.TIMESTAMP and (cut := _cut_stamp(operator, value, column)):
            operator, coerced = cut
        operators.append(operator)
        values.append(coerced)

    return columns, operators, values
