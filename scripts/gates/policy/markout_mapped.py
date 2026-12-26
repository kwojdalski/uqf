"""Refuse a markout that copies market data into its heap, or reads its depth (#2288).

Market data can run to tens of terabytes. A markout's as-of join runs against the
memory-mapped HDB partitions (src/etl/core/mapped_books.q) and its memory must grow with
its executions, never with the market. Two things break that, and both are visible in the
text of the code on the markout's path:

* a `select` of `market_data` with a `where` beyond the date. `select ... from market_data
  where date=d` keeps every column memory-mapped; any other constraint (`sym in`, a time
  range, a source) materialises a copy of every column it names. The `where` of a
  markout-path query may constrain `date` and nothing else.
* `date within`, `date in` or `date=d&...` over columns: more than one partition, or a mask
  built from the date, is read into the heap (a multi-date select allocated 16.8 MB where
  `date=` allocated 2.6 KB). `date within` is for listing the partitions that exist
  (`select date from market_data where date within ...`) and nothing else.
* a select of `market_data` with no `where` at all: every partition is read. Only a
  select that lists the dates (`select date from market_data`) may leave it out.
* a whole-window read of a book: `.qetl.source.local_read`, `hdb_read` or `local` (every row of the
  window, decoded into the heap) or an `aj` whose right-hand table was built by `raze` across
  partitions. The mapped search runs on HDB files too - `.qetl.source.hdb_call` locally, the HDB
  over IPC (#3488) - so the fallback has no excuse.
* a depth column. A markout prices from the flat top of book (`bid`, `ask`); a ladder
  (`bid_prices`, `ask_prices`, `bid_sizes`, `ask_sizes`) is a nested column the select would
  copy, and `.qf.mkt.top_sides` is what read it. The depth reader (`depth_at`, in
  mapped_depth.q) is deliberately off this path, and nothing on it may call it.

WHAT IS SCANNED is the single list PATH below: the markout core and its reference, the
three domains' transforms, the bounded sources and their workers, and the live jobs, the
crypto trade markout's included.
Comments are not code and are not scanned. Add a file to the list to bring it under the
rule; a file named for the markout (MARKOUT_GLOBS) that is not on it fails until it is.

A SIDECAR'S BOOK MARKOUT (BOOK_PATH, HDB-11): the wide_markout bundle reads `crypto_book`,
whose ladders are exactly what it widens, so the depth names are its own to read. The
mapped-memory rule still holds for it: every select of `crypto_book` on BOOK_PATH keeps to the
same `where date=d` alone, with no other constraint, no held table and no `.Q.ind`. A sidecar
file named for a markout (BOOK_GLOBS) must be on PATH or BOOK_PATH.

    python3 scripts/gates/check.py markout-mapped
"""

from __future__ import annotations

import importlib.util
import re
import sys
from pathlib import Path


def _load_q_source():
    """scripts/gates/q_source.py: the q comment model every rule shares (#3187)."""
    path = Path(__file__).resolve().parents[1] / "q_source.py"
    loaded = sys.modules.get("q_source")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("q_source", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["q_source"] = module
    spec.loader.exec_module(module)
    return module


q_source = _load_q_source()

#: The markout's path: every file that reads market_data for a markout, or scores it.
PATH = (
    "src/etl/core/mapped_books.q",
    "src/etl/core/mapped_windows.q",
    "src/etl/core/refprice.q",
    "src/etl/sources/hdb_reference_price.q",
    "src/etl/workers/hdb_reference_price_backfill.q",
    "src/etl/streaming/reference_price.q",
    "src/etl/core/reference_variant.q",
    "src/etl/core/reference_policy.q",
    "src/etl/transforms/markout_core.q",
    "src/etl/transforms/markout_job.q",
    "src/etl/transforms/markout_layouts.q",
    "src/etl/transforms/markout_rates.q",
    "src/etl/transforms/markout_routes.q",
    "src/etl/transforms/markout_measures.q",
    "src/etl/transforms/config_markout.q",
    "src/etl/transforms/markout_variants.q",
    "src/etl/transforms/fx_markout.q",
    "src/etl/transforms/fx_markout_outputs.q",
    "src/etl/transforms/fx_domain.q",
    "src/etl/transforms/crypto_markout.q",
    "src/etl/transforms/crypto_markout_outputs.q",
    "src/etl/transforms/eq_domain.q",
    "src/etl/transforms/eq_markout_outputs.q",
    "src/etl/sources/hdb_fx_markouts.q",
    "src/etl/sources/hdb_crypto_markouts.q",
    "src/etl/sources/hdb_eq_markouts.q",
    "src/etl/workers/hdb_fx_markouts_backfill.q",
    "src/etl/workers/hdb_fx_markout_wide_backfill.q",
    "src/etl/workers/hdb_crypto_markout_backfill.q",
    "src/etl/workers/hdb_eq_markout_backfill.q",
    "src/etl/streaming/fx_markout.q",
    "src/etl/streaming/fx_markout_wide.q",
    "src/etl/streaming/crypto_markout.q",
    "src/etl/streaming/eq_markout.q",
    "src/etl/sources/hdb_crypto_trade_markouts.q",
    "src/etl/workers/hdb_crypto_trade_markout_backfill.q",
    "src/etl/transforms/crypto_trade_markout_outputs.q",
    "src/etl/streaming/crypto_trade_markout.q",
)

#: Where a file named for the markout lives: each must be on PATH. The four files split out of
#: the markout core (its job, layouts, rates and routes) were not, and a depth read written in
#: one of them was never judged (GATES3-6).
MARKOUT_GLOBS = (
    "src/etl/transforms/**/*markout*.q",
    "src/etl/sources/**/*markout*.q",
    "src/etl/workers/**/*markout*.q",
    "src/etl/streaming/**/*markout*.q",
    "src/etl/reactions/**/*markout*.q",
)

#: The sidecar files that read crypto_book for a markout: judged by the date-only select rule on
#: crypto_book, not the depth names (HDB-11).
BOOK_PATH = (
    "sidecars/wide_markout/hdb_wide_book.q",
    "sidecars/wide_markout/wide_markout_backfill.q",
    "sidecars/wide_markout/nested_markout_backfill.q",
    "sidecars/wide_markout/book_marks_by_fill_backfill.q",
)

#: Where a sidecar's markout file lives: each must be on PATH or BOOK_PATH (its tests aside).
BOOK_GLOBS = ("sidecars/*/*markout*.q",)

#: Names a markout-path file may not use.
FORBIDDEN = ("bid_prices", "ask_prices", "bid_sizes", "ask_sizes", "top_sides", "depth_at")

_TOKEN = re.compile(r"\b(" + "|".join(FORBIDDEN) + r")\b")


#: The patterns of one table's selects, as (from, functional, held, indexed):
#: `from T` / ``from `T`` / `from `.x.T`; a functional ``?[`T;...`` or ``?[T;...`` (the table by
#: value, which copies no less); T held in a variable (a select through it names no table the
#: gate can see); and the copying row indexer.
#: How a functional select opens: `?[`, the parenthesised verb `(?)[`, the applied verb `.[?;(`.
_HEAD = r"(?:[?!]\[|\(\s*[?!]\s*\)\s*\[|\.\s*\[\s*[?!]\s*;\s*\()\s*"


def _patterns(table: str) -> tuple[re.Pattern[str], ...]:
    t = r"`?(?:\.?\w+\.)*" + table + r"\b(?![\w.])"
    # the table by name, or by value: `value `T`, ``value[`T]``
    src = rf"(?:(?:value|get)\s*\[\s*{t}\s*\]|(?:(?:value|get)(?:\s+|(?=`)))?{t})"
    return (
        re.compile(r"\bfrom\s+\(*\s*" + src),
        re.compile(_HEAD + t),
        re.compile(r"\w+\s*:\s*" + src + r"\s*(?:[;}\n)]|$)"),
        re.compile(r"\.Q\.ind\s*\[\s*`?(?:\.?\w+\.)*" + table + r"\b"),
    )


_FROM, _FUNCTIONAL, _HELD, _IND = _patterns("market_data")
#: A constraint that keeps the select mapped: the date equal to one value, and nothing joined
#: to it - by `&`/`|` or by their names, `and`/`or`.
_DATE_ONLY = re.compile(r"^`?date\s*=\s*(?![^\"]*?(?:[&|]|\band\b|\bor\b))\S.*$")
#: ``date within`` / ``date in``: allowed only to list the dates a table holds.
_DATE_RANGE = re.compile(r"^`?date\s+(?:within|in)\b")
#: The select list of a statement that only reads the partition dates.
#: Matched against the text just before this select's own `from`, so a listing earlier on the
#: line is not borrowed by a later select (D06).
_LISTS_DATES = re.compile(r"select\s+(?:distinct\s+)?date\s+$")
_CLOSERS = {"(": ")", "[": "]", "{": "}"}
#: A definition at the start of a line, and its lambda's parameters.
_DEFINES = re.compile(r"^\S+?\s*:\s*\{\[([^\]]*)\]")


def code(text: str) -> list[tuple[int, str]]:
    """The (line number, text) pairs of a q file with its comments removed, by
    q_source's model: block comments and the text after a lone `\\` too."""
    return list(enumerate(q_source.code_lines(text), 1))


def _own_statement(rest: str) -> str:
    """`rest` cut at the end of its own statement: the first `;` at its own depth, or the
    closer of the bracket it sits in. So a `where` of the NEXT statement is not borrowed."""
    depth = 0
    for i, ch in enumerate(rest):
        if ch in _CLOSERS:
            depth += 1
        elif ch in _CLOSERS.values():
            if depth == 0:
                return rest[:i]
            depth -= 1
        elif ch == ";" and depth == 0:
            return rest[:i]
    return rest


def _where_items(rest: str) -> list[str] | None:
    """The comma-separated constraints of the `where` clause of the statement that starts
    `rest`; None when that statement holds no `where`."""
    rest = _own_statement(rest)
    m = re.search(r"\bwhere\b", rest)
    if m is None:
        return None
    body = rest[m.end() :]
    depth, item, items = 0, [], []
    for ch in body:
        if ch in _CLOSERS:
            depth += 1
        elif ch in _CLOSERS.values():
            if depth == 0:
                break
            depth -= 1
        elif ch == ";" and depth == 0:
            break
        if ch == "," and depth == 0:
            items.append("".join(item).strip())
            item = []
        else:
            item.append(ch)
    items.append("".join(item).strip())
    return [i for i in items if i]


def _statement(lines: list[tuple[int, str]], index: int, start: int) -> str:
    """The text of the statement that begins at column `start` of line `index`, joined
    over the continuation lines (a q statement continues on lines that begin with space)."""
    parts = [lines[index][1][start:]]
    j = index
    while (j := _continuation(lines, j)) is not None:
        parts.append(lines[j][1])
    return " ".join(parts)


def _continuation(lines: list[tuple[int, str]], index: int) -> int | None:
    """The next line that continues line `index`'s statement, or None. A blank line does not
    end a statement, and a comment line is blank here."""
    for j in range(index + 1, len(lines)):
        if lines[j][1].strip():
            return j if lines[j][1][:1] in (" ", "\t") else None
    return None


def _lone_date_constraint(call: str, table: str = "market_data") -> bool:
    """Is the where argument of the functional select of `table` that starts `call` exactly
    ``enlist (=;`date;<value>)``? The second argument is cut at its top-level `;`, so a
    list of constraints, an `in` or a `within` is not it."""
    m = re.match(_HEAD + r"`?(?:\.?\w+\.)*" + table + r"\s*;", call)
    if m is None:
        return False
    depth, arg = 0, []
    for ch in call[m.end() :]:
        if ch in _CLOSERS:
            depth += 1
        elif ch in _CLOSERS.values():
            depth -= 1
            if depth < 0:
                break
        elif ch == ";" and depth == 0:
            break
        arg.append(ch)
    body = "".join(arg).strip()
    g = re.match(r"enlist\s*\((.*)\)$", body, re.S)
    if g is None:
        return False
    parts, depth, cur = [], 0, []
    for ch in g.group(1):
        if ch in _CLOSERS:
            depth += 1
        elif ch in _CLOSERS.values():
            depth -= 1
        if ch == ";" and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    parts.append("".join(cur).strip())
    return len(parts) == 3 and parts[0] == "=" and parts[1] == "`date"


def unlisted(
    root: Path, path: tuple[str, ...] = PATH, globs: tuple[str, ...] = MARKOUT_GLOBS
) -> list[str]:
    """The files `globs` finds under `root` that `path` does not list."""
    listed = set(path)
    return sorted(
        rel
        for pattern in globs
        for rel in (str(p.relative_to(root)) for p in root.glob(pattern))
        if rel not in listed
    )


def _selects(rel: str, text: str, table: str) -> list[str]:
    """The findings of one file's selects of `table`: a `where` beyond `date=d`, none at
    all, a functional select not constrained by the date alone, a held table or .Q.ind."""
    found: list[str] = []
    lines = code(text)
    #: the same lines with every string's inside blanked: a `from market_data` in prose
    #: (a note, a message) is no select, so its missing `where` is no finding
    bare = q_source.code_lines(text, blank_strings=True)
    from_, functional, held, ind = _patterns(table)
    params: list[str] = []
    for i, (n, line) in enumerate(lines):
        if line[:1] not in ("", " ", "\t"):
            d = _DEFINES.match(line)
            params = [p.strip() for p in d.group(1).split(";")] if d else []
        hits = [(m, _statement(lines, i, m.end())) for m in from_.finditer(line)]
        # `select ... from` with the table on the continuation line: q joins the two (D8)
        after = _continuation(lines, i) if line.strip() else None
        if after is not None:
            nxt = lines[after][1]
            head = line.rstrip()
            lead = len(nxt) - len(nxt.lstrip())
            for m in from_.finditer(head + " " + nxt.lstrip()):
                if m.start() < len(head) < m.end():
                    hits.append((m, _statement(lines, after, m.end() - len(head) - 1 + lead)))
        for m, stmt in hits:
            for _ in range(
                m.group(0).count("(")
            ):  # `from (value`T) where`: past the table's own `)`
                stmt = re.sub(r"^\s*\)", "", stmt)
            if table in params and m.group(0).split()[-1] == table:
                continue  # the function's own argument of that name: a table in memory
            items = _where_items(stmt)
            lists_dates = bool(_LISTS_DATES.search(line[: m.start()]))
            if items is None:
                in_string = bare[i][m.start() : m.end()] != line[m.start() : m.end()]
                if not lists_dates and not in_string:
                    found.append(
                        f"{rel}:{n}: {table} selected with no `where` - every partition "
                        "and every column it names is read into the heap: select one date, "
                        "`where date=d`"
                    )
                continue
            for item in items:
                if lists_dates and _DATE_RANGE.match(item):
                    continue
                if not _DATE_ONLY.match(item):
                    found.append(
                        f"{rel}:{n}: {table} selected with `where {item}` - only the date "
                        "may constrain it: any other where clause copies every column it names "
                        "into the heap (select the date's columns and let the as-of search do "
                        "the rest, mapped_books.q)"
                    )
                    break
        for m in functional.finditer(line):
            if not _lone_date_constraint(_statement(lines, i, m.start()), table):
                found.append(
                    f"{rel}:{n}: a functional select of {table} whose constraint is not a "
                    "lone `date=` one - the date, equal to one value, is the only constraint "
                    "that keeps it mapped"
                )
        if held.search(line) or ind.search(line):
            found.append(
                f"{rel}:{n}: {table} held in a variable, or indexed with .Q.ind - a select "
                "through either hides its where from this gate and may copy the table: select "
                f"it by name, `where date=d`"
            )
    return found


# hdb_read and source.local are local_read by another road; hdb_call is not one
_WINDOW_READ = re.compile(r"\b(?:local_read|hdb_read|source\.local)\b")
# the table such a read names: the first of its spec, or its only argument
_READ_OF = re.compile(r"!\s*\(\s*`(\w+)|\bread\[`(\w+);")
# a name assigned a raze anywhere in a line, and an as-of join (aj, aj0, ajf, ajf0) whose last
# argument is a bare name or a raze itself (D9)
_RAZED = re.compile(r"\b(\w+)\s*:\s*\(?\s*(?:raze\b|,/)")
_LAST = r"\s*(?:(\w+)\s*[\]\)]|(raze\b|,/|\(\s*raze\b))"
_AJ = re.compile(r"\baj(?:f?0?)\s*\[[^\]]*;" + _LAST)
_AJ_DOT = re.compile(r"\baj(?:f?0?)\s*\.\s*\([^;]*;[^;]*;" + _LAST)
_REMEDY = (
    "run the .qetl.mapped search where the partitions are mapped: through "
    ".qetl.source.hdb_call locally, or on the HDB over IPC"
)


def _whole_window(rel: str, text: str) -> list[str]:
    """A book read that puts the whole window in the heap: local_read, hdb_read or source.local
    (but for one that names another table), or `aj` over a table `raze`d across partitions
    (#3553)."""
    found: list[str] = []
    lines = code(text)
    razed = {m.group(1) for _, ln in lines for m in _RAZED.finditer(ln)}
    for i, (n, line) in enumerate(lines):
        read = _WINDOW_READ.search(line)
        of = _READ_OF.search(_statement(lines, i, read.end())) if read else None
        if read and (of is None or (of[1] or of[2]) in ("market_data", "crypto_book")):
            found.append(
                f"{rel}:{n}: {read.group()} is a whole-window read: every row of the window is "
                f"decoded into the heap - {_REMEDY}"
            )
        for m in [*_AJ.finditer(line), *_AJ_DOT.finditer(line)]:
            if m.group(2) or m.group(1) in razed:
                found.append(
                    f"{rel}:{n}: aj over `{m.group(1) or 'raze ...'}`, built by raze across "
                    "partitions - "
                    f"the candidates are copied into the heap: {_REMEDY}"
                )
    return found


def _read(root: Path, rel: str, found: list[str]) -> str | None:
    """A listed file's text, or None with a finding when it is not there."""
    f = root / rel
    if not f.is_file():
        found.append(f"{rel}: listed in PATH but not there - remove it or restore it")
        return None
    return f.read_text(encoding="utf-8", errors="replace")


def problems(
    root: Path, path: tuple[str, ...] | None = None, book_path: tuple[str, ...] | None = None
) -> list[str]:
    """Every finding over `path` and `book_path` - PATH and BOOK_PATH when not given, and
    then also every markout file neither lists."""
    found: list[str] = []
    if path is None:
        path = PATH
        found += [
            f"{rel}: a markout file not in PATH - add it to PATH in "
            "scripts/gates/policy/markout_mapped.py so its market_data reads are judged"
            for rel in unlisted(root, path)
        ]
        if book_path is None:
            book_path = BOOK_PATH
            found += [
                f"{rel}: a sidecar markout file not in PATH or BOOK_PATH - add it to BOOK_PATH in "
                "scripts/gates/policy/markout_mapped.py so its crypto_book reads are judged"
                for rel in unlisted(root, PATH + BOOK_PATH, BOOK_GLOBS)
                if not Path(rel).name.startswith("test_")
            ]
    for rel in path:
        text = _read(root, rel, found)
        if text is None:
            continue
        for n, line in code(text):
            for token in _TOKEN.findall(line):
                found.append(
                    f"{rel}:{n}: `{token}` on a markout's path - a markout prices from the flat "
                    "top of book (bid, ask) and never reads a ladder or calls the depth reader"
                )
        found += _selects(rel, text, "market_data")
        found += _whole_window(rel, text)
    for rel in book_path or ():
        text = _read(root, rel, found)
        if text is not None:
            found += _selects(rel, text, "crypto_book")
            found += _whole_window(rel, text)
    return found
