"""Writing a listing or a query's result to a file: what `--export` does.

Split from stack/runtime.py, which drives torq.sh and queries processes; this
only writes rows that a command already has.
"""

from __future__ import annotations

import os
import re
from pathlib import Path
from typing import Any

from uqs import qjson
from uqs.cells import cell
from uqs.paths import UqsError, UqsUsageError

#: The formats --export writes, by the file's extension.
SUFFIXES = (".csv", ".parquet")


def check_path(path: Path) -> None:
    """Refuse an export path that cannot be written, before the command runs:
    a refusal after the rows were printed is a second document on a --json
    stdout (#2607)."""
    suffix = path.suffix.lower()
    if suffix not in SUFFIXES:
        raise UqsUsageError(f"unsupported export extension {suffix!r} - use .csv or .parquet")
    if not path.parent.is_dir():
        raise UqsUsageError(f"cannot write {path}: {path.parent} is not a directory")
    if path.is_dir():  # found after the command ran, a query's side effects with it
        raise UqsUsageError(f"cannot write {path}: it is a directory")
    if path.is_symlink() and not path.exists():  # a dangling link: open() would create its target
        raise UqsUsageError(f"cannot write {path}: it is a link to nothing")
    if not os.access(path if path.exists() else path.parent, os.W_OK):
        raise UqsUsageError(f"cannot write {path}: no permission to write there")


def export_table(rows: Any, path: Path) -> None:
    """Write *rows* to *path* as CSV or Parquet, format inferred from the
    file extension. *rows* is either a list[dict] (list_items/config show's
    own shape) or a polars.DataFrame (what kola's query() returns for a
    table-shaped q result - kola is a Polars interface to q, so this is
    already the native return type for `select ... from t`, no conversion
    needed). Anything else (a q scalar/atom from query(), e.g. `count t`)
    isn't rows, so it's rejected rather than silently wrapped into a bogus
    one-cell table.

    CSV holds no nested value, so a list or struct column is written as the
    text its table cell shows (#2517); Parquet keeps it nested.
    """
    import polars as pl

    if isinstance(rows, pl.DataFrame):
        df = rows
    elif isinstance(rows, list):
        # every row decides the columns and their types, not the first 100: a
        # key or a value that first appears later is kept, and a column whose
        # rows disagree on type is a refusal, never polars' traceback
        try:
            df = pl.DataFrame(rows, infer_schema_length=None)
        except (pl.exceptions.PolarsError, TypeError, ValueError) as exc:
            raise UqsError(f"cannot export these rows to {path}: {exc}") from None
    else:
        raise UqsError(
            f"can't export a {type(rows).__name__} result to a table - --export needs "
            "tabular output (a process/config list, or a query returning a table)"
        )

    df = _without_sentinel(df)
    suffix = path.suffix.lower()
    if suffix not in SUFFIXES:
        raise UqsError(f"unsupported export extension {suffix!r} - use .csv or .parquet")
    # a missing or unwritable directory is a refusal, not polars' traceback (#2606)
    try:
        if suffix == ".csv":
            _csv_values(df).write_csv(path)
        else:
            df.write_parquet(path)
    except (OSError, pl.exceptions.PolarsError) as exc:
        raise UqsError(f"cannot write {path}: {exc}") from None


def _without_sentinel(df: Any) -> Any:
    """`df` with qjson.NULL, which qjson.carried spells a null inside a list cell, as null."""
    import polars as pl

    lists = [
        c
        for c, t in df.schema.items()
        if isinstance(t, pl.List) and t.inner in (pl.String, pl.Categorical)
    ]
    return df.with_columns(
        pl.col(c).list.eval(pl.element().cast(pl.String).replace(qjson.NULL, None)) for c in lists
    )


def _numeric_list(dtype: Any) -> bool:
    """Whether `dtype` is a list, of any depth, of numbers: its text is never a formula."""
    while (inner := getattr(dtype, "inner", None)) is not None:
        dtype = inner
    return dtype.is_numeric()


def _csv_values(df: Any) -> Any:
    """`df` with the values `uqs query --json` writes (qjson.temporal_text):
    a timestamp as UTC text to the nanosecond, 0Wp and 0Wn as inf, never a
    date in 2262. A float infinity is written inf by polars itself, and an
    integral one reaches here as that float (qjson.carried). Empty is only a
    null (#2874)."""
    import polars as pl

    df, special = qjson.temporal_text(df)
    for name, named in special.items():
        if any(named):
            text = [
                n if n is not None else (None if v is None else str(v))
                for v, n in zip(df[name].to_list(), named, strict=True)
            ]
            df = df.with_columns(pl.Series(name, text, dtype=pl.String))
    # a list or struct is text before the guard sees it, and a symbol (Categorical) is text
    nested = [c for c, t in df.schema.items() if t.is_nested()]
    numbers = {c for c in nested if _numeric_list(df.schema[c])}
    df = df.with_columns(
        pl.Series(c, [cell(v) for v in df[c].to_list()], dtype=pl.String) for c in nested
    ).with_columns(pl.col(c).cast(pl.String) for c, t in df.schema.items() if t == pl.Categorical)
    # a text cell a spreadsheet would run as a formula gets a leading ' (OWASP CSV injection);
    # a signed number spelled as text (a long past 2^53, -inf) is data, not a formula,
    # and so is a list of numbers (`-1.0, 2.0`)
    df = df.with_columns(
        pl.when(
            pl.col(c).str.contains(r"^[=+\-@\t\r]")
            & ~pl.col(c).str.contains(r"^[+-]?(\d+(\.\d*)?([eE][+-]?\d+)?|inf|nan)$")
        )
        .then(pl.lit("'") + pl.col(c))
        .otherwise(pl.col(c))
        .alias(c)
        for c in df.columns
        if df.schema[c] == pl.String and c not in numbers
    )
    # the header row is read by the same spreadsheet; `mapping=` tells test_state_gate
    # this is polars' column rename, not a Path.rename of a file
    return df.rename(mapping={c: "'" + c for c in df.columns if re.match(r"[=+\-@\t\r]", c)})
