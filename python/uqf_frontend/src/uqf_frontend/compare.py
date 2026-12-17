"""The Compare view's one call: a table on two endpoints, as `uqs data diff`
compares it (#2033).

NOTHING HERE COMPARES. Reaching each side - this stack's gateway, or a
target's through an ssh tunnel - is uqs's (`uqs.deploy.diff_endpoints.run`, the
function the command calls), and every rule that decides the result is q's
(src/etl/core/compare.q): how a filter's text is typed, the row key, what
differs, the five outcomes and the label a truncated sample carries. This
module checks that a target side is one the registry declares (as browsing
does), turns the request into uqs's arguments, and a refusal into the API's
error. The browser only shows what comes back.

uqs is imported inside the function, as tunnels.py imports it: the read path
for /query and /catalog loads nothing of the orchestrator.
"""

from __future__ import annotations

import re
from collections.abc import Mapping, Sequence
from typing import Any

import polars as pl

from uqf_frontend import control, instants, remote_files
from uqf_frontend.catalog import QType
from uqf_frontend.config import Settings
from uqf_frontend.errors import FrontendError, ValidationFailed


class CompareRefused(FrontendError):
    """uqs or q refused the comparison as asked: a filter on a column the
    table lacks, a value its column's type refuses, an empty window. 422, a refusal
    of what the caller sent (#2225) - as /query's ValidationFailed is."""

    status_code = 422


class CompareFailed(FrontendError):
    """The comparison never ran: no q interpreter on the server, or its q run
    failed. A fault of the server, not of the request (#2529)."""

    status_code = 502


class CompareTimedOut(FrontendError):
    """The comparison's q ran past the request's budget and was killed (#2529)."""

    status_code = 504
    transient = True


#: The side that is this frontend's own stack, as uqs spells it.
LOCAL = "local"

#: models.Filter.op as the COLUMN OP VALUE text `uqs data diff --filter` takes
#: (.qetl.compare.ops in src/etl/core/compare.q): `in` is `=` with a comma
#: list. The API speaks /query's words (#2223); this is the one place the text
#: grammar is written, and q types each value by its column, as it did.
TEXT_OPS = {"eq": "=", "ne": "!=", "lt": "<", "le": "<=", "gt": ">", "ge": ">=", "in": "="}

_COLUMN = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def _value_text(column: str, value: Any) -> str:
    """One value as q's parse_filter reads it: no comma, which would make it
    a list, no leading `=`, which q would read as part of the operator (`<`
    and `=1.5` is `<=1.5`, #2479), and nothing that is not a string, a number
    or a boolean."""
    if isinstance(value, bool):
        return "1" if value else "0"
    if not isinstance(value, str | int | float):
        raise ValidationFailed(f"filter on {column}: a value is a string, a number or a boolean")
    text = str(value)
    if not text or "," in text:
        raise ValidationFailed(
            f"filter on {column}: a value is not empty and holds no comma - "
            "give several values with the `in` operator"
        )
    if text[0] in "=<>!":
        raise ValidationFailed(
            f"filter on {column}: a value does not start with `{text[0]}`, which would be "
            "read as part of the operator"
        )
    return text


#: A whole number and a decimal as the Compare view's text spells them -
#: digits, not whatever float() reads (`nan`, `inf`, `0x1F` is not one).
_INTEGER = re.compile(r"-?\d+", re.ASCII)
_DECIMAL = re.compile(r"-?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?", re.ASCII)
# q reads a boolean from true/false and from 1/0 (FE-10)
_BOOLEANS = {"true": True, "false": False, "1": True, "0": False}
#: A q timespan literal as the Desk shows and filters by one (web/src/api/query.ts
#: qTimespan): 0D00:00:01, up to nine fractional digits.
_TIMESPAN = re.compile(r"(-)?(\d+)D(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?", re.ASCII)


def _timespan_ns(text: str) -> int | None:
    """A q timespan literal as nanoseconds, or None for any other text (an hour
    past 23, a minute or second past 59 is one q refuses, so it is not read)."""
    parts = _TIMESPAN.fullmatch(text)
    if not parts:
        return None
    sign, days, hours, minutes, seconds, fraction = parts.groups()
    if int(hours) > 23 or int(minutes) > 59 or int(seconds) > 59:
        return None
    whole = ((int(days) * 24 + int(hours)) * 60 + int(minutes)) * 60 + int(seconds)
    total = whole * 1_000_000_000 + int((fraction or "").ljust(9, "0"))
    return -total if sign else total


def typed_value(value: Any, qtype: QType | None) -> Any:
    """A filter value typed by its column, where it came as text.

    The Compare view sends every value as the text the operator typed, since
    a side may be a target this stack's catalog does not describe; /query's
    coercion, which the route holds each filter to (TWINS-11), wants a JSON
    number for a numeric or timespan column and a JSON boolean for a boolean
    one, so `size gt 100` could never be sent (#3344). Text that spells such
    a value becomes it; anything else is left as it came, for the coercion
    to refuse naming the column. An `in` list is typed item by item.
    """
    if isinstance(value, list):
        return [typed_value(v, qtype) for v in value]
    if not isinstance(value, str):
        return value
    text = value.strip()
    if qtype is QType.TIMESPAN and (span := _timespan_ns(text)) is not None:
        return span
    if qtype in (QType.LONG, QType.INT, QType.SHORT, QType.TIMESPAN):
        return int(text) if _INTEGER.fullmatch(text) else value
    if qtype is QType.FLOAT:
        return float(text) if _DECIMAL.fullmatch(text) else value
    if qtype is QType.BOOLEAN:
        return _BOOLEANS.get(text.lower(), value)
    return value


def _canonical(value: Any, qtype: QType | None, column: str) -> Any:
    """A value as the one text q and /query read alike, rendered from what
    /query's coercion made of it. /query's parser has already accepted it
    (the route ran queries.build_filters first), and q's own parse reads some
    spellings it accepts differently (TWINS-11, #3344):

      timestamp  UTC to the nanosecond - an offset with seconds was null in q
      timespan   whole nanoseconds - 1234.0 is 1234 ns to /query, and q read
                 the text "1234.0" as 12:34:00; 1e18 rendered "1e+18", which
                 q refused
      guid       the canonical dashed form - q refuses `urn:uuid:` and the
                 32 digits with no dashes, both of which /query accepts
    """
    if qtype not in (QType.TIMESTAMP, QType.TIMESPAN, QType.GUID):
        return value
    from uqf_frontend import queries

    coerced = queries.coerce(typed_value(value, qtype), qtype, column, as_list=False)
    if qtype is QType.TIMESTAMP:
        return coerced.dt.to_string("%Y-%m-%dT%H:%M:%S.%9fZ")[0]
    if qtype is QType.TIMESPAN:
        return str(coerced.cast(pl.Int64)[0])
    return coerced.decode()


def _cut_texts(f: Any, qtype: QType | None) -> list[str]:
    """A timestamp typed to less than the nanosecond names the interval at that precision, as
    /query reads it (queries._cut_stamp, #3588): eq is [t, t+unit), le is below t+unit, gt from
    t+unit. [] for anything else. `ne` is the interval's complement, which the text grammar
    cannot say with one filter, so it is refused rather than compared by the first nanosecond."""
    if qtype is not QType.TIMESTAMP or f.op not in ("eq", "ne", "le", "gt"):
        return []
    if not isinstance(f.value, str) or (unit := instants.unit_ns(f.value.strip())) == 1:
        return []
    total = instants.nanoseconds(f.value.strip())
    at = instants.text
    c = f.column
    if f.op == "ne":
        raise ValidationFailed(
            f"filter on {c}: `ne` on a timestamp typed to less than the nanosecond is the "
            "complement of an interval; type all nine fractional digits, or use lt/ge"
        )
    if f.op == "le":
        return [f"{c}<{at(total + unit)}"]
    if f.op == "gt":
        return [f"{c}>={at(total + unit)}"]
    return [f"{c}>={at(total)}", f"{c}<{at(total + unit)}"]


def filter_texts(filters: Sequence[Any], types: Mapping[str, QType] | None = None) -> list[str]:
    """Each models.Filter as the COLUMN OP VALUE text uqs takes; a value of
    a column `types` says is a timestamp, timespan or guid in the canonical
    text _canonical gives it."""
    types = types or {}
    texts = []
    for f in filters:
        if not _COLUMN.fullmatch(f.column):
            raise ValidationFailed(f"filter column {f.column!r} is not a column name")
        if f.op == "in":
            if not isinstance(f.value, list) or not f.value:
                raise ValidationFailed(f"filter on {f.column}: `in` takes a non-empty list")
            values = ",".join(
                _value_text(f.column, _canonical(v, types.get(f.column), f.column)) for v in f.value
            )
        elif isinstance(f.value, list):
            raise ValidationFailed(f"filter on {f.column}: only `in` takes a list")
        elif cut := _cut_texts(f, types.get(f.column)):
            texts += cut
            continue
        else:
            values = _value_text(f.column, _canonical(f.value, types.get(f.column), f.column))
        texts.append(f"{f.column}{TEXT_OPS[f.op]}{values}")
    return texts


def sides(left: str, right: str) -> list[str]:
    """The target sides of a request - every side that is not `local`."""
    return [s for s in (left, right) if s != LOCAL]


#: `uqs data diff`'s flags, as the request's fields name them: uqs words its
#: refusals for its command line, and a browser told to fix `--left` has no
#: such box to fix (#3185).
_FLAG_FIELDS = {
    "left": "left",
    "right": "right",
    "source-version": "source_version",
    "slice": "slice",
    "limit": "limit",
    "table": "tables",
    "from": "range_from",
    "to": "range_to",
}
_FLAG = re.compile(r"--(" + "|".join(_FLAG_FIELDS) + r")\b")


def api_words(message: str) -> str:
    """*message* from uqs with each `uqs data diff` flag named as the
    request's field: `--left` as `left`, `--source-version` as `source_version`.
    """
    from uqs import timerange

    # the command line's ways to give a range, which a request has no use for
    message = message.replace(f" - {timerange.USAGE}", "")
    return _FLAG.sub(lambda m: _FLAG_FIELDS[m.group(1)], message)


def run(settings: Settings, req: Any, types: Mapping[str, QType] | None = None) -> dict[str, Any]:
    """`uqs data diff --json`'s document for `req` (a models.CompareRequest).
    `types` is each filter column's type, from the catalog the route checked
    the filters against, so a timestamp reaches q in its canonical text."""
    from uqs import timerange
    from uqs.deploy import diff_endpoints
    from uqs.paths import UqsError, UqsUsageError
    from uqs.stack.data_diff import DiffNotRun, DiffTimedOut

    # Exact or refused, before anything is reached: uqs's range is a datetime,
    # and `uqs data diff` refuses a bound finer than a microsecond rather than
    # compare a window up to 999 ns short of it - so does this (#2105).
    start = instants.bound("range_from", req.range_from)
    end = instants.bound("range_to", req.range_to)
    filters = filter_texts(req.filters, types)
    for name in sides(req.left, req.right):
        remote_files.target(settings, name)  # a registered target, or 404/409
    if not end > start:
        # Refused here, in the request's words: uqs's own refusal named
        # `--from`/`--to` and ended with its command line's range forms (WEB-2).
        raise ValidationFailed(
            f"the window is empty: range_from {req.range_from} is not before range_to "
            f"{req.range_to} - range_to is excluded, so it must be later than range_from"
        )
    try:
        window = timerange.resolve(start.isoformat(), end.isoformat(), None, None)
    except UqsError as exc:
        raise ValidationFailed(api_words(str(exc))) from None
    try:
        doc = diff_endpoints.run(
            control._paths(settings), req.left, req.right, list(req.tables), window,
            # each side capped as /query's read is (#2524)
            filters=filters, limit=min(req.limit, settings.max_rows),
            source_version=req.source_version,
            partition=req.slice, **settings.uqs_login,
            # the stack the frontend serves, wherever it was started (V01)
            base_port=settings.facts().base_port if settings.stack_root else None,
            # killed inside the browser's own wait, so it sees a 504, not an
            # anonymous timeout while q runs on (#2529)
            timeout=settings.lifecycle_timeout,
        )  # fmt: skip
    except UqsUsageError as exc:
        raise ValidationFailed(api_words(str(exc))) from None
    except DiffTimedOut as exc:
        raise CompareTimedOut(str(exc)) from None
    except DiffNotRun as exc:
        raise CompareFailed(str(exc)) from None
    except UqsError as exc:
        raise CompareRefused(api_words(str(exc))) from None
    # The ledger's q column is `partition`; the API's word for it is `slice`,
    # mapped here at the boundary rather than renamed on disk (#2261).
    doc = {k: v for k, v in doc.items() if k != "partition"} | {"slice": doc.get("partition")}
    # q answers a slice it did not check as "" (the null symbol); the API says
    # null, as it was asked, so "" means only the no-slice-dimension slice (#2221).
    if req.source_version is None:
        doc = {**doc, "source_version": None, "slice": None}
    # Each side is capped as /query's read is; said, rather than a limit of
    # 100000 coming back as 10000 with nothing to tell why (FRONTPY-7).
    limited_by = "max_rows" if req.limit > settings.max_rows else "limit"
    # The filters as they were sent, not the text they were rendered to.
    return {**doc, "limited_by": limited_by, "filters": [f.model_dump() for f in req.filters]}
