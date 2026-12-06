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
* a depth column. A markout prices from the flat top of book (`bid`, `ask`); a ladder
  (`bid_prices`, `ask_prices`, `bid_sizes`, `ask_sizes`) is a nested column the select would
  copy, and `.qf.mkt.top_sides` is what read it. The depth reader (`depth_at`, in
  mapped_depth.q) is deliberately off this path, and nothing on it may call it.

WHAT IS SCANNED is the single list PATH below: the markout core and its reference, the
three domains' transforms, the bounded sources and their workers, and the live jobs, the
crypto trade markout's included.
Comments are not code and are not scanned. Add a file to the list to bring it under the
rule; a file named for the markout (MARKOUT_GLOBS) that is not on it fails until it is.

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
    "src/etl/transforms/*markout*.q",
    "src/etl/sources/*markout*.q",
    "src/etl/workers/*markout*.q",
    "src/etl/streaming/*markout*.q",
)

#: Names a markout-path file may not use.
FORBIDDEN = ("bid_prices", "ask_prices", "bid_sizes", "ask_sizes", "top_sides", "depth_at")

_TOKEN = re.compile(r"\b(" + "|".join(FORBIDDEN) + r")\b")
#: `from market_data` / ``from `market_data`` / `from `.x.market_data`.
_FROM = re.compile(r"\bfrom\s+`?(?:\.?\w+\.)*market_data\b(?![\w.])")
#: A functional select: ``?[`market_data;...`` - or ``?[market_data;...``, the table by
#: value, which copies no less.
_FUNCTIONAL = re.compile(r"[?!]\[\s*`?(?:\.?\w+\.)*market_data\b(?![\w.])")
#: A constraint that keeps the select mapped: the date equal to one value, and nothing joined
#: to it - by `&`/`|` or by their names, `and`/`or`.
_DATE_ONLY = re.compile(r"^`?date\s*=\s*(?![^\"]*?(?:[&|]|\band\b|\bor\b))\S.*$")
#: ``date within`` / ``date in``: allowed only to list the dates a table holds.
_DATE_RANGE = re.compile(r"^`?date\s+(?:within|in)\b")
#: The select list of a statement that only reads the partition dates.
_LISTS_DATES = re.compile(r"select\s+(?:distinct\s+)?date\s+from\b")
#: market_data held in a variable (the select through it names no table the gate can see), and the
#: copying row indexer.
_HELD = re.compile(r"\w+\s*:\s*`?(?:\.?\w+\.)*market_data\b(?![\w.])\s*(?:[;}\n)]|$)")
_IND = re.compile(r"\.Q\.ind\s*\[\s*`?(?:\.?\w+\.)*market_data\b")
_CLOSERS = {"(": ")", "[": "]", "{": "}"}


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
    j = index + 1
    while j < len(lines) and lines[j][1][:1] in (" ", "\t") and lines[j][1].strip():
        parts.append(lines[j][1])
        j += 1
    return " ".join(parts)


def _lone_date_constraint(call: str) -> bool:
    """Is the where argument of the functional select that starts `call` exactly
    ``enlist (=;`date;<value>)``? The second argument is cut at its top-level `;`, so a
    list of constraints, an `in` or a `within` is not it."""
    m = re.match(r"[?!]\[\s*`?(?:\.?\w+\.)*market_data\s*;", call)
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


def unlisted(root: Path, path: tuple[str, ...] = PATH) -> list[str]:
    """The files MARKOUT_GLOBS finds under `root` that `path` does not list."""
    listed = set(path)
    return sorted(
        rel
        for pattern in MARKOUT_GLOBS
        for rel in (str(p.relative_to(root)) for p in root.glob(pattern))
        if rel not in listed
    )


def problems(root: Path, path: tuple[str, ...] | None = None) -> list[str]:
    """Every finding over `path` - PATH when not given, and then also every markout file
    PATH does not list."""
    found: list[str] = []
    if path is None:
        path = PATH
        found += [
            f"{rel}: a markout file not in PATH - add it to PATH in "
            "scripts/gates/policy/markout_mapped.py so its market_data reads are judged"
            for rel in unlisted(root, path)
        ]
    for rel in path:
        f = root / rel
        if not f.is_file():
            found.append(f"{rel}: listed in PATH but not there - remove it or restore it")
            continue
        text = f.read_text(encoding="utf-8", errors="replace")
        lines = code(text)
        #: the same lines with every string's inside blanked: a `from market_data` in prose
        #: (a note, a message) is no select, so its missing `where` is no finding
        bare = q_source.code_lines(text, blank_strings=True)
        for n, line in lines:
            for token in _TOKEN.findall(line):
                found.append(
                    f"{rel}:{n}: `{token}` on a markout's path - a markout prices from the flat "
                    "top of book (bid, ask) and never reads a ladder or calls the depth reader"
                )
        for i, (n, line) in enumerate(lines):
            for m in _FROM.finditer(line):
                items = _where_items(_statement(lines, i, m.end()))
                lists_dates = bool(_LISTS_DATES.search(line[: m.end()]))
                if items is None:
                    in_string = bare[i][m.start() : m.end()] != line[m.start() : m.end()]
                    if not lists_dates and not in_string:
                        found.append(
                            f"{rel}:{n}: market_data selected with no `where` - every partition "
                            "and every column it names is read into the heap: select one date, "
                            "`where date=d`"
                        )
                    continue
                for item in items:
                    if lists_dates and _DATE_RANGE.match(item):
                        continue
                    if not _DATE_ONLY.match(item):
                        found.append(
                            f"{rel}:{n}: market_data selected with `where {item}` - only the date "
                            "may constrain it: any other where clause copies every column it names "
                            "into the heap (select the date's columns and let the as-of search do "
                            "the rest, mapped_books.q)"
                        )
                        break
            for m in _FUNCTIONAL.finditer(line):
                rest = _statement(lines, i, m.start())
                if not _lone_date_constraint(rest):
                    found.append(
                        f"{rel}:{n}: a functional select of market_data whose constraint is not a "
                        "lone `date=` one - the date, equal to one value, is the only constraint "
                        "that keeps it mapped"
                    )
            if _HELD.search(line) or _IND.search(line):
                found.append(
                    f"{rel}:{n}: market_data held in a variable, or indexed with .Q.ind - a select "
                    "through either hides its where from this gate and may copy the table: select "
                    "it by name, `where date=d`"
                )
    return found
