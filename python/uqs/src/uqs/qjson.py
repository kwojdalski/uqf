"""A q child's `.j.j` answer, read back as what q held.

Several commands start a short-lived q, let it print one `.j.j` line and read
that line here - the run ledger (stack/runs.py) and a feed's preview
(stack/stream_preview.py). What crosses is text, so both ends go through this
module: the child runs PRECISION before it prints, and Python reads the line
with `loads`.

PRECISION is `\\P 0`: q prints a float at `\\P`'s precision, 7 significant
digits by default, so 12345678.9 left the child as 12345680 and two rates
3e-8 apart as one, and Python showed either as exact. At 0 q prints every
digit a double has (17 significant), so the text reads back as the same
double: 0.1 is printed 0.10000000000000001, which json reads as 0.1.

`loads` is json.loads that also reads the bare token `.j.j` writes for a
float infinity - `inf` for 0w, `-inf` for -0w, on KDB-X and PeachQ alike.
That is not JSON, and json.loads refused the whole answer over one infinite
value (#2876); here it is Python's infinity, and a null is still None, so
the two stay apart. Only a token is read so: text that spells inf inside a
JSON string is left as it is.

The other road out of q is kola, which `uqs query` and MCP `query` take.
kola keeps a float's 0w, but makes an integral 0W, -0W and 0N alike null, so
a document said "no value" for "no limit" (#2874). `carried` asks q for an
expression's result with each integral column that holds an infinity in a form
kola keeps - scripts/torqcode/gateway/browse.q's
`browse_infinity`, which does the same for the Desk (#1330), sent with the
expression because the process asked need not have it loaded.
"""

from __future__ import annotations

import json
import re
from typing import Any

#: The q line a child runs before it prints `.j.j`: floats at full precision.
PRECISION = "\\P 0"


#: A q lambda of one string: each byte that is not UTF-8 as U+FFFD (EF BF BD), valid UTF-8 kept.
#: kola aborts the whole process on such a byte, in a result or in an error text (render.printer).
UTF8 = (
    '{[x] if[not any 127<"i"$x; :x]; b:"i"$x; n:count b; i:0; o:"";'
    "  while[i<n; c:b i; l:$[c<128;1;c<194;0;c<224;2;c<240;3;c<245;4;0]; ok:(l>0)&(i+l)<=n;"
    "   if[ok&l>1; t:b i+1+til l-1; ok:all t within 128 191;"
    "    if[ok; $[c=224;ok:160<=t 0;c=237;ok:160>t 0;c=240;ok:144<=t 0;c=244;ok:144>t 0;::]]];"
    '   $[ok;[o,:x i+til l;i+:l];[o,:"\\357\\277\\275";i+:1]]]; o}'
)

#: A JSON string, which is passed over whole, or `.j.j`'s bare infinity token.
_INFINITY = re.compile(r'"(?:[^"\\]|\\.)*"|(-?)\binf\b')


def loads(text: str) -> Any:
    """`text`, one `.j.j` answer, as Python: a float infinity as math.inf."""
    return json.loads(
        _INFINITY.sub(lambda m: m[0] if m[0].startswith('"') else f"{m[1]}Infinity", text)
    )


#: A temporal vector `v`, atom by atom as q carries each, as symbols: a null is NULL, an
#: infinity `inf or `-inf (a symbol cannot be either).
_SYMBOLS = (
    "{$[-11h=type x;x;10h=type x;`$x;-9h=type x;"
    '$[x=0w;`inf;x=-0w;`$"-inf";`$"__uqs_null__"];`$string x]} each z[l;s;] each v'
)


#: The column `CARRY_LITE` adds to a table whose columns keep their type and so lose a value.
LOST = "__uqs_lost__"

#: What `CARRY_LITE` returns: the carried result, and on a table a last column LOST holding
#: `.j.j` of column!count for the values kola cannot hold in the column's type, at any depth: an
#: infinity (0W becomes null, 0Wp a date in 2262), and a time of day outside one day.
_LOST = (
    "n:{[x] t:abs type x; $[0h=t;sum 0,.z.s each x;"
    "t in 5 6 7 12 14 15 16h;sum ((),x) in (5 6 7 12 14 15 16h!"
    "(-0W 0Wh;-0W 0Wi;-0W 0W;-0W 0Wp;-0W 0Wd;-0W 0Wz;-0W 0Wn)) t;"
    't in 17 18 19h;sum (not null (),x)&(j<0)|(17 18 19h!1440 86400 86400000)[t]<=j:"i"$(),x;0]};'
    " t:$[98h=type r;flip r;99h<>type r;()!();(98h=type key r)&98h=type value r;"
    "(flip key r),flip value r;()!()];"
    " y:f[l;s;r]; c:n each t; if[not any 0<c; :y];"
    ' m:flip (enlist `$"__uqs_lost__")!enlist count[r]#`$.j.j (where 0<c)#c;'
    " $[98h=type y;y,'m;(key y)!(value y),'m]"
)


#: A q lambda of one result: each integral column (or vector, or atom) that
#: holds 0W or -0W as floats, with those as 0w and -0w - `"f"$0W` is
#: 9.2e18, not 0w - and anything else as it was. A table, a keyed table's
#: two sides, and a dictionary's values are read column by column.
#: A long beyond the exact integer range of doubles must keep all 64 bits.
#: An integral or temporal atom comes as its null (0n) or infinity (0w), a timestamp as
#: UTC text to the nanosecond, a date as its yyyy-mm-dd text and a timespan as its
#: nanoseconds - the spelling a column gets in temporal_text - since kola would show
#: them as 1970, 2262 or minint, cut a timestamp at the microsecond and read a date
#: before 1848 a day early. A time, second or minute atom is left to kola unless it
#: is outside a day, when it is its nanoseconds, as its column is. A month, which kola
#: aborts on, and a guid column, which it reads as bytes, go as symbols.
#:
#: What kola cannot decode is carried in both forms (`_carry`): a char vector with a byte
#: that is not UTF-8, a month, a dictionary of chars or with a null in a vector, a general
#: list whose first item is a symbol vector (at any depth: a table column, a list in a
#: list), a dictionary with string keys. `lite` is that alone, for a reader that wants the
#: column's own type - Parquet, `--render kola` (#2874).
def _carry(lite: bool) -> str:
    return (
        "{[r]"
        f" l:{'1b' if lite else '0b'};"
        # A char vector with a byte that is not UTF-8 makes kola abort the process: such bytes
        # become U+FFFD (EF BF BD); valid UTF-8 is kept.
        f" s:{UTF8};"
        " f:{[l;s;x] t:type x; z:.z.s;"
        " if[10h=t; :s x];"
        # a generic null, at any depth, goes as a token (kola reads it as an empty list)
        ' if[(::)~x; :`$"__uqs_null__"];'
        # a function (a bare builtin too) panics kola on some: its text goes
        " if[t>99h; :-3!x];"
        # a table (a column of chars becomes "?" where one is not ASCII, a general column goes
        # through `m`) or a keyed table, as a dictionary value or a list item as well as a result
        " g:z[l;s;];"
        # a column of long vectors and float vectors cannot be a list column: the longs go as
        # floats, unless one is past 2^53, which a float would round
        " m:{[x] $[0h<>type x;x;not all (type each x) in 7 9h;x;not any 9h=type each x;x;"
        '{$[7h=type x;$[any 9007199254740992<abs x;x;"f"$x];x]} each x]};'
        # a char column holds one byte per row, so each non-ASCII one becomes "?"
        ' h:{[g;m;x] $[10h=type x;?[127<"i"$x;"?";x];m g x]}[g;m;];'
        " if[98h=t; :flip h each flip x];"
        " if[99h=t; if[98h=type key x; :(flip h each flip key x)!flip h each flip value x]];"
        # a general list: each item carried. Outside `lite`, a temporal vector inside it goes
        # as one a list column of mixed items can hold: a timespan vector as its nanoseconds
        # (a null stays null), a time, second or minute as the text a time vector gets, any
        # other as symbols, a null spelled NULL, an infinity inf and -inf
        ' if[0h=t; if[all 10h=type each x; :$[any 127<"i"$raze x; s each x; x]];'
        "  x:{[z;l;s;x] $[(not l)&(type x) in 12 15 16 17 18 19h;"
        "{[z;l;s;x] v:z[l;s;x];"
        "$[(0=count v)&16h<>type v;`symbol$();16h=type v;$[any (v=0Wn)|v=-0Wn;"
        f"{_SYMBOLS};"
        '"j"$v];'
        "(type v) in 17 18 19h;"
        '{$[null x;`$"__uqs_null__";`$$[-19h=type x;'
        '$[0=("j"$x) mod 1000;8#string x;(string x),"000"];'
        '-17h=type x;(string x),":00";string x]]} each v;'
        f"{_SYMBOLS}]}}[z;l;s;x];"
        "z[l;s;x]]}[z;l;s;] each x;"
        # kola reads a list whose first item is a symbol vector as one list of symbol lists and
        # decodes the items after it as symbols, so those items go as strings (the same JSON)
        "  :$[(11h=type first x)&not all 11h=type each x;"
        "{$[11h=type x;string each x;-11h=type x;string x;x]} each x;x]];"
        # a dictionary: its keys as symbols (a string key as the symbol it spells), its values
        # carried one by one, and a last entry of an empty string, which keeps kola from reading
        # values that are all one type as a vector - it reads a null in one as an empty list, and
        # a char vector aborts it; `uncarried` drops it, at any depth
        " if[99h=t; k:key x; v:value x;"
        "  k:$[11h=type k;k;{$[10h=type x;`$x;`$string x]} each k];"
        "  v:$[0h=type v;z[l;s;v];z[l;s;] each v];"
        '  :(k,`$"__uqs_pad__")!v,enlist ""];'
        # a month atom as its null or infinity; a column as symbols, null and infinity spelled 0Nm
        # 0Wm -0Wm (qjson.MONTHS), since a symbol cannot be null and `string 0Wm` is "0W"
        " if[-13h=t; :$[null x;0n;x=0Wm;0w;x=-0Wm;-0w;`$string x]];"
        ' if[13h=t; :{`$$[null x;"0Nm";x=0Wm;"0Wm";x=-0Wm;"-0Wm";string x]} each x];'
        " if[l; :x];"
        # PeachQ's string of a null guid is empty, so spell it out
        ' if[2=abs t; :{`$$[null x;"00000000-0000-0000-0000-000000000000";string x]} each x];'
        # a datetime atom is read by kola as an instant: carried as its timestamp
        ' if[-15h=t; :$[null x;0n;x=0Wz;0w;x=-0Wz;-0w;.z.s[l;s;"p"$x]]];'
        " k:abs t;"
        " d:5 6 7 12 14 16 17 18 19h!(0Wh;0Wi;0W;0W;0Wi;0W;0Wi;0Wi;0Wi);"
        " if[not k in key d; :x]; w:d k;"
        # an atom: kola reads its null and infinity as the integer or date they are stored as; a
        # date of years 1-9999 as its text, since kola reads one before about 1848 a day early
        # (q cannot spell one outside them); a time, second or minute only if it is outside a
        # day, as its nanoseconds, as a column does
        ' if[0>t; j:"j"$x; :$[null x;0n;w=abs j;$[j>0;0w;-0w];12h=k;'
        '(ssr[string `date$x;".";"-"]),"T",(2_string `timespan$j mod 86400000000000),"+00:00";'
        '14h=k;$[x within 0001.01.01 9999.12.31;ssr[string x;".";"-"];x];16h=k;j;'
        'k in 17 18 19h;$[(("n"$x)<0)|("n"$x)>=1D;"j"$"n"$x;x];x]];'
        # a time, second or minute column kola reads as a Time within one day: 0W, 25:00 and
        # -00:00:01 would all be clamped, so such a column goes as timespans
        # an infinity is set by hand: PeachQ's `timespan$0Wu overflows where KDB-X's gives 0Wn
        ' if[k in 17 18 19h; j:"i"$x; n:"n"$x; n[where j=w]:0Wn; n[where j=neg w]:-0Wn;'
        " :$[any (not null n)&(n<0)|n>=1D;n;x]];"
        " if[not k in 5 6 7h; :x]; if[not any w=abs x; :x];"
        ' if[7h=type x; if[any (w>abs x) and 9007199254740992<abs x; :"n"$x]];'
        ' ?[x=neg w;-0w;?[x=w;0w;"f"$x]]};' + (f" {_LOST}}}" if lite else " f[l;s;r]}")
    )


CARRY_INFINITIES = _carry(False)
#: `CARRY_INFINITIES` without what changes a column's type, for Parquet and `--render kola`.
CARRY_LITE = _carry(True)

#: The key `CARRY_INFINITIES` adds to a dictionary result, which `uncarried` takes off.
PAD = "__uqs_pad__"
#: What `CARRY_INFINITIES` sends for a result of `(::)`: an assignment, which shows nothing.
NULL = "__uqs_null__"


def uncarried(result: Any) -> Any:
    """`result`, what kola returned for `carried` text, as q held it: a dictionary
    without the entry that carried it, and each NULL as None, at any depth and in
    a table's columns."""
    import polars as pl

    if isinstance(result, str):
        return None if result == NULL else result
    if isinstance(result, dict):
        return {k: uncarried(v) for k, v in result.items() if k != PAD}
    if isinstance(result, list | tuple):
        return type(result)(uncarried(v) for v in result)
    if isinstance(result, pl.DataFrame):
        result = result.drop(LOST, strict=False)
        text = [n for n, k in result.schema.items() if k in (pl.String, pl.Categorical)]
        named = [n for n in text if (result[n].cast(pl.String) == NULL).any()]
        return result.with_columns(pl.col(n).cast(pl.String).replace(NULL, None) for n in named)
    return result


def lost(result: Any) -> dict[str, int]:
    """How many values of each column of `result`, what kola returned for `carried` text,
    changed because the column keeps its type: what CARRY_LITE counted, or, in a frame
    CARRY_INFINITIES carried, the infinities still held as a date, an instant or a span."""
    import polars as pl

    if not isinstance(result, pl.DataFrame):
        return {}
    if LOST in result.columns:
        return dict(json.loads(str(result[LOST][0])))
    dated = [n for n, k in result.schema.items() if k.is_temporal()]
    _, special = temporal_text(result.select(dated))
    return {n: len(at) for n, texts in special.items() if (at := [t for t in texts if t])}


def lost_text(changed: dict[str, int]) -> str:
    """`lost`'s counts as one warning."""
    named = ", ".join(f"{column} ({n})" for column, n in changed.items())
    return (
        f"values changed to fit their column's type, by column: {named} - an infinity of an "
        "integer is null (in a list, the largest integer), one of a time a far date, and a time "
        "of day outside 24 hours the nearest inside; --export x.csv and --json spell them out"
    )


#: How `carried` spells a month column's null and infinities (INFINITY's spelling after
#: temporal_text): None for a null.
MONTHS = {"0Nm": None, "0Wm": "inf", "-0Wm": "-inf"}


def carried(expr: str, *, lite: bool = False) -> str:
    """`expr` as q text whose result carries its integral infinities through
    kola. `value` on the string, as stack/render.py's wrap does, so an
    expression with its own `;` means what it would typed at a q prompt.
    The quoting is render.quoted's, written here so that every layer can
    import this module, which imports none. With `lite`, only what kola cannot decode is
    carried (CARRY_LITE)."""
    # a raw newline in the literal lets q read a `/` line after it as a comment to the end
    quoted = (
        expr.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )
    # an error text with a byte that is not UTF-8 would abort kola, so it is made valid
    return f'{CARRY_LITE if lite else CARRY_INFINITIES} @[value;"{quoted}";{{\'{UTF8} x}}]'


#: An infinity as a document or an export spells it, by its sign: q's
#: 0w/0W/0Wp/0Wn, kept apart from a null - the Desk's spelling
#: (uqf_frontend routes/common.py).
INFINITY = {1: "inf", -1: "-inf"}

#: kola's 0Wp and -0Wp, as nanoseconds since 1970: 0Wp is int64's largest, and
#: -0Wp is -0Wp's q value moved by the 30 years between q's epoch and Unix's. A
#: datetime column's -0Wz comes as int64's smallest but one, unmoved: 1677, before
#: any instant q holds.
_STAMP_INFINITY = {2**63 - 1: 1, -(2**63 - 1) + 946_684_800 * 10**9: -1, -(2**63 - 1): -1}
#: kola's 0Wn, in nanoseconds; -0Wn is its negation.
_SPAN_INFINITY = 2**63 - 1
#: Python's date range as days since 1970 (0001-01-01 and 9999-12-31): kola clamps 0Wd and
#: -0Wd to values far outside it, which polars panics on at `to_dicts`.
_DATE_DAYS = (-719_162, 2_932_896)


def temporal_text(frame: Any) -> tuple[Any, dict[str, list[str | None]]]:
    """A kola frame with what Python's own types would lose kept, and, per
    column, the INFINITY text each row's value stands for (None where it is
    an ordinary value or a null).

    A timestamp becomes UTC text to the nanosecond: as a Python datetime it
    stopped at the microsecond, so rows 100 ns apart printed one time. A
    timespan becomes a whole number of nanoseconds. 0Wp/-0Wp and 0Wn/-0Wn are
    named as infinities rather than as the dates in 2262 and 1677 their bits
    spell (#2874). `uqs query --json` and `--export x.csv` both write this.
    """
    import polars as pl

    special: dict[str, list[str | None]] = {}
    columns = []
    for name, kind in frame.schema.items():
        if isinstance(kind, pl.Datetime):
            column = pl.col(name)
            if kind.time_zone is not None:
                column = column.dt.convert_time_zone("UTC").dt.replace_time_zone(None)
            column = column.dt.cast_time_unit("ns")
            nanos = frame.select(column.cast(pl.Int64)).to_series().to_list()
            special[name] = [_named(_STAMP_INFINITY.get(n)) for n in nanos]
            columns.append(column.dt.to_string("%Y-%m-%dT%H:%M:%S.%9f+00:00").alias(name))
        elif isinstance(kind, pl.Date):
            days = pl.col(name).cast(pl.Int32)
            seen = frame.select(days).to_series().to_list()
            special[name] = [
                _named(None if n is None else (n > _DATE_DAYS[1]) - (n < _DATE_DAYS[0]) or None)
                for n in seen
            ]
            inside = days.is_between(*_DATE_DAYS)
            columns.append(pl.when(inside).then(days.cast(pl.Date)).otherwise(None).alias(name))
        elif isinstance(kind, pl.Duration):
            nanos = frame.select(pl.col(name).dt.total_nanoseconds()).to_series().to_list()
            special[name] = [
                _named(None if n is None or abs(n) != _SPAN_INFINITY else (n > 0) - (n < 0))
                for n in nanos
            ]
            columns.append(pl.col(name).dt.total_nanoseconds())
        elif kind in (pl.String, pl.Categorical):
            text = frame[name].cast(pl.String).to_list()
            if any(v in MONTHS for v in text):  # a month column, as `carried` sent it
                special[name] = [MONTHS.get(v) for v in text]
                columns.append(pl.col(name).cast(pl.String).replace("0Nm", None).alias(name))
        elif isinstance(kind, pl.List) and kind.inner in (pl.String, pl.Categorical):
            texts = pl.col(name).cast(pl.List(pl.String))
            if frame.select(
                texts.list.eval(pl.element().is_in(list(MONTHS))).list.any().any()
            ).item():
                # a month vector inside a list column, spelled as `carried` sent it
                special[name] = [None] * frame.height
                columns.append(
                    texts.list.eval(
                        pl.element().replace_strict(MONTHS, default=pl.element())
                    ).alias(name)
                )
    return (frame.with_columns(columns) if columns else frame), special


def printable(result: Any) -> Any:
    """`result` as a console can print it: a kola frame holding an infinity or a
    date past Python's range with each temporal column as temporal_text's text
    ("inf" for an infinity) - polars panics printing a date kola clamped, so
    `uqs query` died before it wrote its --export. Anything else as it was."""
    import polars as pl

    if not isinstance(result, pl.DataFrame):
        return result
    frame, special = temporal_text(result)
    named = [n for n, texts in special.items() if any(texts)]
    if not named:
        return result
    return frame.with_columns(
        pl.Series(
            n,
            [
                t or (None if v is None else str(v))
                for t, v in zip(special[n], frame[n], strict=True)
            ],
        )
        for n in special
    )


def _named(sign: int | None) -> str | None:
    return None if sign is None else INFINITY[sign]
