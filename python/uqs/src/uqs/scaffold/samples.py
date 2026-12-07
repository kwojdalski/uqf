"""The values a scaffolded fixture or example row holds, per column.

Split from scaffold/columns.py and scaffold/transform.py, which each wrote
rows of their own. A typed column's value is its `ColumnType.sample`; a list
column's depends on what it HOLDS, which the column's literal `()` does not
say - `.qetl.plant.nested` does, beside the table. A fixture that wrote
`1 2 3f` into a column declared "C" was withheld whole by the plant's contract
at publish, so the passthrough `uqs job new --help` shows scaffolded a job
whose own test failed (MODSCAF-1). Every row here therefore takes `nested`,
{list column: element type character}, and samples each list column from it.
"""

from __future__ import annotations

from collections.abc import Mapping

from uqs.paths import UqsError
from uqs.scaffold.columns import TYPES, type_char, type_of

#: {list column: the element type character `.qetl.plant.nested` declares}.
Nested = Mapping[str, str]

_BY_CHAR = {t.char: t for t in TYPES if t.char != " "}

#: Two distinct values per column type, by `meta` character, none of them an
#: identity (no 0, no 1): a derive example on one row of 1s cannot tell
#: `price*size` from `price`, `price%size` or a constant (#2891).
_TWO_VALUES = {
    "p": "2026.01.01D00:00:01.000000000 2026.01.01D00:00:02.000000000",
    "s": "`SCAFFOLD_A`SCAFFOLD_B",
    "f": "2.0 3.0",
    "j": "5 7j",
    "i": "5 7i",
    "h": "5 7h",
    "b": "01b",
    "c": '"ab"',
    "d": "2026.01.02 2026.01.03",
    "t": "00:00:02.000 00:00:03.000",
    "n": "0D00:00:02 0D00:00:03",
}

#: What a list column holds when nothing declares its elements, or it is
#: declared " " (any value, as config_change's old and new are): floats.
_UNDECLARED = "F"


def _element(column: str, element: str) -> str:
    """The `meta` character of one element of a list column declared `element`."""
    char = element.lower()
    if char not in _BY_CHAR:
        raise UqsError(
            f"list column {column!r} holds {element!r} elements, and a scaffold has no sample "
            f"for them - one of {', '.join(sorted(c.upper() for c in _BY_CHAR))}, or ' '"
        )
    return char


def _declared(column: str, nested: Nested | None) -> str:
    element = (nested or {}).get(column, _UNDECLARED)
    return _element(column, _UNDECLARED if element == " " else element)


def sample_value(column: str, literal: str, nested: Nested | None = None) -> str:
    """One fixture value for `column`: a typed column's sample, or for a list
    column a vector of what `nested` says it holds (floats when undeclared)."""
    found = type_of(literal)
    if found.char != " ":
        return found.sample
    return _TWO_VALUES[_declared(column, nested)]


def sample_row(cols: list[tuple[str, str]], nested: Nested | None = None) -> str:
    """One deterministic row of `cols`, as a q table literal."""
    return "([] " + "; ".join(f"{c}:enlist {sample_value(c, lit, nested)}" for c, lit in cols) + ")"


def _two(column: str, literal: str, nested: Nested | None) -> str:
    char = type_char(literal)
    if char != " ":
        return _TWO_VALUES[char]
    values = _TWO_VALUES[_declared(column, nested)]
    return f"({values};reverse {values})"


def sample_rows(cols: list[tuple[str, str]], nested: Nested | None = None) -> str:
    """Two rows of `cols` whose every column differs, as a q table literal."""
    return "([] " + "; ".join(f"{c}:{_two(c, lit, nested)}" for c, lit in cols) + ")"


def fixture_values(char: str) -> frozenset[str]:
    """Every value `sample_value` writes for a column of `meta` character
    `char`: its type's sample, or for a list column (" ") any element type's."""
    if char in _BY_CHAR:
        return frozenset({_BY_CHAR[char].sample})
    return frozenset(_TWO_VALUES.values()) if char == " " else frozenset()
