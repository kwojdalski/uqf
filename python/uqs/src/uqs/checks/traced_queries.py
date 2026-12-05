"""Queries `--trace` cannot see: a polling feed's or a backfill source's.

`uqs job preview --trace`, `uqs job backfill --trace` and the running jobs log
every query sent through the traced paths - `.qetl.source.ipc_call` (a
cursor's query), `.qetl.source.ipc` (a window's), `.qetl.source.local` and
`.qetl.io.odbc.run_sql`/`window_query` - before it goes and again when it
returns or fails. A file that applies the handle itself, `h(...)`, `h@...`,
`h[...]`, `h . args`, `.[h;args]`, `neg[h]` or a raw string `h"select ..."`,
under any name it holds a handle by, still works and is invisible to that
switch: the trace is missing exactly the query someone turned it on to see,
and nothing fails.

A REQUIREMENT, not advice: `uqs job install` refuses a sidecar file with
such a line, and the test suite holds the tree's own feeds and sources to
it. A line that must stay direct says why, with `/ untraced: <reason>` on
that line. Read as text, so it needs no q.
"""

from __future__ import annotations

import re


def direct(names: frozenset[str] = frozenset({"h"})) -> re.Pattern[str]:
    """A handle under one of `names` applied directly: `h(`, `h@`, `h[`, `h"`,
    `h . args`, `.[h;` or `@[h;`, or sent async with `neg h` - as a word, so
    not `.qetl.source.ipc[h;`. Bracket application was missed (#2522), and the
    rest with any name but `h` (UQSREST-5)."""
    h = "(?:" + "|".join(map(re.escape, sorted(names))) + ")"
    return re.compile(
        rf"(?<![\w.]){h}\s*[(@\"\[]|(?<![\w.]){h}\s+\.\s"
        rf"|(?<![\w.])neg\s*\[?\s*{h}\b|(?<![\w])[.@]\[\s*{h}\s*;"
    )


#: A handle called `h`, applied directly - the name every source's `query` uses.
DIRECT = direct()

#: A name a handle is held by: one assigned from `hopen`, or a source query's
#: first parameter.
_HANDLE_NAMES = re.compile(r"(?<![\w.])(\w+)\s*:\s*hopen\b|\bquery\s*:\s*\{\s*\[\s*(\w+)")

#: The marker that keeps one line direct, on purpose.
EXEMPT = "/ untraced:"

#: A file sends queries when it declares a polling feed (names the steps poll
#: is made of) or a bounded worker's source.
_QUERIES = re.compile(r"`fetch`normalize|`fetch`next_cursor|`poll\b|\.qetl\.source\.define\[")


def untraced_lines(text: str) -> list[tuple[int, str]]:
    """(line number, line) for each direct handle call in a polling feed's
    or a source's code - empty for a file that declares neither. Comment lines
    are skipped; a line carrying the EXEMPT marker is allowed."""
    if not _QUERIES.search(text):
        return []
    names = {"h"} | {a or b for a, b in _HANDLE_NAMES.findall(text)}
    pattern = direct(frozenset(names))
    found = []
    for number, line in enumerate(text.splitlines(), start=1):
        code = line.split(" /", 1)[0]
        if line.lstrip().startswith("/") or EXEMPT in line:
            continue
        if pattern.search(code):
            found.append((number, line.strip()))
    return found
