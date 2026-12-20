"""Hold every place src/etl runs a query to the one road that logs it (#3001).

`.qetl.log.queries` (and `-trace`) shows what the framework actually ran, as
qSQL, one line per query - but only for a query that goes through
`.qetl.query.run` (or `.qetl.query.local`, `.qetl.source.ipc`/`ipc_call`, which
do). A site that runs its query some other way is invisible to the switch, and
nothing fails. This is what fails.

A QUERY SITE, here, is one of:

* a functional select/update/delete with FOUR arguments, `?[t;c;b;a]` or
  `![t;c;b;a]`. The vector conditional `?[cond;a;b]` has three and is not one.
* a request to the gateway or the data-access layer: a name under `.gw.` or
  `.dataaccess.` in code.

A site is allowed when it sits inside the arguments of a `.qetl.query.` call
(it is wired), or its line says why it is not a query that needs logging -
`/ not a query: <reason>`, such as dropping a column from a table already in
hand. A call on the road elsewhere in the same definition
does not wire it: one logged query beside one run directly passed, and
`.qetl.log.queries` missed the second (#3402). Handles applied directly are
`python/uqs/.../checks/traced_queries.py`'s; qSQL in select syntax over the
markout's partitions is `markout_mapped.py`'s.

Comments and strings are not code and are not scanned.

    python3 scripts/gates/check.py query-sites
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

#: The marker that keeps one site off the road, on purpose, with its reason.
EXEMPT = "/ not a query:"

#: Files not yet on the road, with why. Only shrinks: a file listed here that no
#: longer exists, or that is clean, is reported.
UNWIRED: dict[str, str] = {}

#: What a wired definition calls.
ROAD = ".qetl.query."

#: The gateway and the data-access layer, by name.
_REMOTE = re.compile(r"(?<![\w.])\.(?:gw|dataaccess)\.\w+")
#: A call on the road, up to the bracket that opens its arguments. Only the helpers that RUN the
#: query: `rows`, `say` and the rest evaluate or print what they are handed, unlogged (D6).
_ROAD_CALL = re.compile(r"(?<![\w.])\.qetl\.query\.(?:run|local)[ \t]*\[")
#: The head of a functional query: `?[` or `![` not preceded by an operand.
#: A space before the bracket is the same call (#3542 SC-6), and so is the verb
#: in parentheses, `(?)[t;c;b;a]` (T15), or applied, `.[?;(t;c;b;a)]` / `@[?;...]`.
_FUNCTIONAL = re.compile(
    r"(?<![\w.)\]}\"`])[?!][ \t]*\[|\([ \t]*[?!][ \t]*\)[ \t]*\["
    r"|(?<![\w.])[.@][ \t]*\[[ \t]*[?!][ \t]*;"
    # `(?) . (t;c;b;a)` and the select heading a list for eval, `(?;t;c;b;a)`. Only `?`:
    # `(!) . x` builds a dictionary and `(?;!)` lists the two verbs.
    # shortcut: a delete spelt that way is missed.
    r"|\([ \t]*\?[ \t]*\)[ \t]*\.|\([ \t]*\?[ \t]*;(?![ \t]*!)"
)


def code(text: str) -> list[str]:
    """The lines of a q file with comments removed and strings blanked, so the
    line numbers still match - q_source's model: a block comment, the text after
    a lone `\\`, a line starting `/` and a trailing ` /` are all comments."""
    return q_source.code_lines(text, blank_strings=True)


def _top_level_semicolons(text: str, open_at: int) -> int:
    """How many `;` sit directly inside the bracket opened at `open_at`."""
    depth, count = 0, 0
    for ch in text[open_at:]:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
            if depth == 0:
                return count
        elif ch == ";" and depth == 1:
            count += 1
    return count


def _closing(text: str, open_at: int) -> int:
    """The index of the bracket that closes the one opened at `open_at`."""
    depth = 0
    for i in range(open_at, len(text)):
        if text[i] in "([{":
            depth += 1
        elif text[i] in ")]}":
            depth -= 1
            if depth == 0:
                return i
    return len(text)


def road_spans(lines: list[str]) -> list[tuple[int, int]]:
    """(open, close) offsets in the joined code of each `.qetl.query.*[...]` call's
    arguments: a site between them is on the road."""
    joined = "\n".join(lines)
    spans = []
    for m in _ROAD_CALL.finditer(joined):
        lo, hi = m.end() - 1, _closing(joined, m.end() - 1)
        if m.group(0).split("[")[0].rstrip().endswith(".local"):
            # local[channel;f;args]: q evaluates `args` before local runs, so only the
            # channel and f are inside the road
            hi = _nth_semicolon(joined, lo, 2) or hi
        spans.append((lo, hi))
    return spans


def _nth_semicolon(text: str, open_at: int, n: int) -> int | None:
    """The offset of the n-th `;` directly inside the bracket opened at `open_at`."""
    depth = 0
    for i in range(open_at, len(text)):
        ch = text[i]
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
            if depth == 0:
                return None
        elif ch == ";" and depth == 1:
            n -= 1
            if n == 0:
                return i
    return None


def sites(lines: list[str]) -> list[tuple[int, str]]:
    """(0-based line, what) of each query site in a file's code."""
    joined = "\n".join(lines)
    found = []
    for m in _FUNCTIONAL.finditer(joined):
        # rank 4 (`?[t;c;b;a]`, `![t;c;b;a]`), and the rank-5/6 selects that take a row
        # count and a sort (`?[t;c;b;a;n]`, `?[t;c;b;a;n;(g;cn)]`) - GATES-11
        # an applied verb `.[?;(t;c;b;a)]` is a site at once: its arguments are one list
        # `(?;t;c;b;a)` is a select (4+ `;`); `(?;c;a;b)` is the vector conditional (3), not a query
        head = m.group(0).startswith("(") and m.group(0)[-1] == ";"
        if head:
            hit = 4 <= _top_level_semicolons(joined, m.start()) <= 6
        else:
            hit = m.group(0)[-1] in ";." or 3 <= _top_level_semicolons(joined, m.end() - 1) <= 5
        if hit:
            found.append((m.start(), f"functional `{m.group(0)}`"))
    for m in _REMOTE.finditer(joined):
        found.append((m.start(), f"request `{m.group(0)}`"))
    road = road_spans(lines)
    return sorted(
        (joined.count("\n", 0, at), what)
        for at, what in found
        if not any(lo < at < hi for lo, hi in road)
    )


def problems(root: Path, tree: str = "src/etl", unwired: dict[str, str] | None = None) -> list[str]:
    unwired = UNWIRED if unwired is None else unwired
    found: list[str] = []
    for rel in unwired:
        if not (root / rel).is_file():
            found.append(f"{rel}: listed in UNWIRED but not there - remove it")
    for f in sorted((root / tree).rglob("*.q")):
        rel = f.relative_to(root).as_posix()
        if rel in unwired:
            continue
        text = f.read_text(encoding="utf-8", errors="replace")
        raw, lines = text.splitlines(), code(text)
        # the marker counts in the comment only, never in a string literal (D7)
        kept = q_source.code_lines(text, blank_strings=False)
        for n, what in sites(lines):
            if EXEMPT in raw[n][len(kept[n]) :]:
                continue
            found.append(
                f"{rel}:{n + 1}: {what} runs a query outside the road - go through "
                f"{ROAD}run / {ROAD}local so `.qetl.log.queries` shows it, or say why it is "
                f"not a query with `{EXEMPT} <reason>`"
            )
    return found
