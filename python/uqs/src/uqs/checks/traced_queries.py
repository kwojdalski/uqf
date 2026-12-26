"""Queries `--trace` cannot see: a polling feed's or a backfill source's.

`uqs job preview --trace`, `uqs job backfill --trace` and the running jobs log
every query sent through the traced paths - `.qetl.source.ipc_call` (a
cursor's query), `.qetl.source.ipc` (a window's), `.qetl.source.local` and
`.qetl.io.odbc.run_sql`/`window_query` - before it goes and again when it
returns or fails. A file that applies the handle itself, `h(...)`, `h@...`,
`h[...]`, `h . args`, `.[h;args]`, `neg[h]`, a raw string `h"select ..."`,
juxtaposed `h q`, `h each qs`, `h peach qs`, an adverb (`h'`, `h/:`, each-left) or
`value(h;q)`, under any name it holds a handle by, still works and is invisible to that
switch: the trace is missing exactly the query someone turned it on to see,
and nothing fails.

A REQUIREMENT, not advice: `uqs job install` refuses a sidecar file with
such a line, and the test suite holds the tree's own feeds and sources to
it. A line that must stay direct says why, with `/ untraced: <reason>` on
that line. Read as text, so it needs no q - but read the way q reads it
(model/q_source.py): a block comment is not code, and a ` /` inside a string
does not start a comment.
"""

from __future__ import annotations

import re
from collections.abc import Iterable
from pathlib import Path

from uqs.model.q_source import code_lines, q_lines

#: q's infix keywords: `h from t` is a column `h`, not a handle applied to `from`.
_INFIX = (
    "from|by|where|and|or|in|within|like|except|inter|union|cross|mod|div|xbar|xexp|"
    "xlog|xasc|xdesc|xcol|xcols|xkey|xgroup|xprev|xrank|bin|binr|ss|sv|vs|lj|ij|uj|pj|"
    "ljf|ijf|ujf|aj|aj0|asof|set|upsert|insert|fby|over|scan|prior|each|peach|wsum|wavg|"
    "cor|cov|scov|sublist|rotate|rsave|dsave|setm|msum|mavg|mmax|mmin|mdev|"
    "mcount|ema|differ"
)


def direct(names: frozenset[str] = frozenset({"h"})) -> re.Pattern[str]:
    """A handle under one of `names` applied directly: `h(`, `h@`, `h[`, `h"`,
    `h . args`, `.[h;` or `@[h;`, sent async with `neg h`, juxtaposed with
    its argument (`h q`, `h each qs`, `h peach qs`), with an adverb (`h'`,
    `h/:`, `h\\:`), as `value(h;q)` or negated for an async send, `(-h)` -
    as a word, so not `.qetl.source.ipc[h;`. Bracket application was missed
    (#2522), the rest with any name but `h` (UQSREST-5), juxtaposition, adverbs
    and `value` (#3254), and `(-h)` (UQSMISC3-6). A name followed by an infix
    keyword (`h from t`) is not a call, nor is one `_` follows: no q name starts
    with it, so `h _ rows` drops `h` rows."""
    h = "(?:" + "|".join(map(re.escape, sorted(names))) + ")"
    word = rf"(?<![\w.`]){h}(?![\w.])"
    return re.compile(
        rf"\(\s*-?\s*{h}\s*\)\s*[(@\"\[]"
        rf"|\(\s*-\s*{h}\s*\)"
        rf"|{word}\s*[(@\"\[`]|{word}\s+\.\s|{word}\s+(?:each|peach)\b"
        rf"|{word}\s+(?!(?:{_INFIX})\b)[A-Za-z.`(\"]|{word}(?:'|/:|\\:)"
        rf"|(?<![\w.])neg\s*\[?\s*{h}\b|(?<![\w])[.@]\[\s*{h}\s*;"
        rf"|(?<![\w.])value\s*\(\s*{h}\s*;"
        # a handle opened and applied in one expression: `(hopen p)"q"`, `hopen[p] "q"`
        r"|\(\s*hopen\b[^()]*\)\s*[(@\"\[]|(?<![\w.])hopen\s*\[[^\]]*\]\s*[(@\"]"
    )


#: A handle called `h`, applied directly - the name every source's `query` uses.
DIRECT = direct()

#: A name a handle is held by: one assigned from an expression that calls
#: `hopen` - `h:hopen p`, `h:@[hopen;p;0Ni]`, `h:(hopen p)`, a namespaced
#: `.feed.h:hopen p` (UQSMISC3-6: only the bare `h:hopen` was read), a global
#: amend `conn::hopen p`, a conditional open `h:$[x;hopen p;0Ni]` (a `;` is
#: part of the right side inside its brackets) or `` `h set hopen p`` - or a
#: source query's first parameter.
_HANDLE_NAMES = re.compile(
    r"(?<![\w.])(\.?[A-Za-z_][\w.]*)\s*::?(?:[^;\n:{}\[]|\[[^\n{}\]]*)*?(?<![\w.])hopen\b"
    r"|\bquery\s*:\s*\{\s*\[\s*(\w+)"
    r"|`(\.?[A-Za-z_][\w.]*)\s+set\s+[^;\n{}]*?(?<![\w.])hopen\b"
)

#: A handle held in a lambda parameter - `{[c;q] ...}[hopen p;x]`, shortcut: one
#: unnested lambda, naive `;` split - or in a dict slot (`d[`c]:hopen p`,
#: `` `c`n!(hopen p;1) ``), shortcut: the slot is matched by its key name only.
_LAMBDA_ARGS = re.compile(r"\{\[([^\]]*)\][^{}]*\}\[([^\]]*)\]")
_SLOTS = re.compile(
    r"\[\s*`(\w+)\s*\]\s*::?\s*\(?\s*hopen\b|`([\w`]+)!\(([^()\n]*\bhopen\b[^()\n]*)\)"
)


def _slot_names(text: str) -> tuple[set[str], set[str]]:
    """(lambda parameter names, dict slot keys) that hold a handle."""
    params = set()
    for names, args in _LAMBDA_ARGS.findall(text):
        for name, arg in zip(names.split(";"), args.split(";"), strict=False):
            if "hopen" in arg:
                params.add(name.strip())
    keys = set()
    for key, ks, vals in _SLOTS.findall(text):
        if key:
            keys.add(key)
        for k, v in zip(ks.split("`"), vals.split(";"), strict=False):
            if "hopen" in v:
                keys.add(k)
    return params - {""}, keys


def _strings_blanked(codes: list[tuple[int, str]]) -> list[tuple[int, str]]:
    """`code_lines` with each string literal's text blanked, its quotes kept - so
    `h"q"` is still a call and an `h` in a message is not - reading a string on
    across lines, as q does."""
    out = []
    in_string = escaped = False
    for number, code in codes:
        chars = []
        for c in code:
            if not in_string:
                in_string = c == '"'
                chars.append(c)
            elif escaped:
                escaped = False
                chars.append(" ")
            elif c == "\\":
                escaped = True
                chars.append(" ")
            elif c == '"':
                in_string = False
                chars.append(c)
            else:
                chars.append(" ")
        out.append((number, "".join(chars)))
    return out


#: The marker that keeps one line direct, on purpose.
EXEMPT = "/ untraced:"

#: A file sends queries when it declares a polling feed (names the steps poll
#: is made of) or a bounded worker's source.
_QUERIES = re.compile(r"`fetch`normalize|`fetch`next_cursor|`poll\b|\.qetl\.source\.define\[")


def untraced_lines(text: str) -> list[tuple[int, str]]:
    """(line number, line) for each direct handle call in a polling feed's
    or a source's code - empty for a file that declares neither. Comment lines
    and block comments are skipped, as q skips them; a line carrying the
    EXEMPT marker is allowed."""
    if not _QUERIES.search(text):
        return []
    names = {"h"} | {a or b or c for a, b, c in _HANDLE_NAMES.findall(text)}
    params, keys = _slot_names(text)
    pattern = direct(frozenset(names | params))
    slot = (
        re.compile(r"[\w.]+(?:\s*\[\s*`(?:%s)\s*\]|`(?:%s)\b)\s*[(@\"]" % (("|".join(keys),) * 2))
        if keys
        else None
    )
    lines = q_lines(text)
    found = []
    for number, code in _strings_blanked(code_lines(text)):
        line = lines[number - 1]
        if EXEMPT not in line and (pattern.search(code) or (slot and slot.search(code))):
            found.append((number, line.strip()))
    return found


def untraced_in(sources: Iterable[Path]) -> list[str]:
    """`file:line  text` for each direct handle call in the .q files among `sources`: what
    `uqs job install` refuses, and scripts/dev/bundle_suite.py --load with it."""
    return [
        f"{source.name}:{number}  {line}"
        for source in sources
        if source.suffix == ".q"
        for number, line in untraced_lines(source.read_text(errors="replace"))
    ]
