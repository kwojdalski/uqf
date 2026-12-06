"""Reading a twin pair's shared case table (tests/lib/*_cases.tsv, #3305).

A rule written in both q and Python - or twice in Python - is held to ONE
table of cases that each side's test reads; tests/lib/twins.tsv lists the
pairs and test_twin_cases.py fails when a pair's table is missing, empty or
not read by both sides. The q reader is `.qt.support.cases`
(tests/lib/support.q), which reads a table the same way.

THE FORMAT. Tab-separated, a header row, one case per line, every field
text. Inside a field `\\t`, `\\n` and `\\r` stand for a tab, a newline and a
carriage return, so a case can hold a whole file. The last column is never
empty: the whitespace hook strips a trailing tab, and the row would lose its
field.
"""

from __future__ import annotations

from pathlib import Path

#: Where the tables live: tests/lib at the repository's root.
CASES_DIR = Path(__file__).resolve().parents[3] / "tests" / "lib"

_ESCAPES = (("\\t", "\t"), ("\\n", "\n"), ("\\r", "\r"))


def unescape(field: str) -> str:
    """A field as the case means it: `\\t`, `\\n`, `\\r` as the characters."""
    for written, meant in _ESCAPES:
        field = field.replace(written, meant)
    return field


def cases(name: str) -> list[dict[str, str]]:
    """Every row of tests/lib/`name` as column -> text, refused when a row's
    field count is not the header's."""
    head, *rows = (CASES_DIR / name).read_text(encoding="utf-8").rstrip("\n").split("\n")
    names = head.split("\t")
    out = []
    for n, row in enumerate(rows, start=2):
        fields = row.split("\t")
        if len(fields) != len(names):
            raise ValueError(f"{name}: line {n} has {len(fields)} fields, the header {len(names)}")
        out.append(dict(zip(names, map(unescape, fields), strict=True)))
    return out
