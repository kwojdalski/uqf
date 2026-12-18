"""--export findings of the 2026-12-18 hunt: the CSV formula guard sees every text cell."""

from __future__ import annotations

import polars as pl
import pytest

from uqs.paths import UqsUsageError
from uqs.stack import table_export


def test_a_nested_cell_that_flattens_to_a_formula_is_guarded(tmp_path):
    out = tmp_path / "x.csv"
    table_export.export_table([{"a": "=1+1", "b": ['=HYPERLINK("http://e")', "y"]}], out)
    body = out.read_text()
    assert "'=1+1" in body and "'=HYPERLINK" in body


def test_a_symbol_column_is_guarded(tmp_path):
    out = tmp_path / "x.csv"
    df = pl.DataFrame({"s": ["a", "=1+1"]}, schema={"s": pl.Categorical})
    table_export.export_table(df, out)
    assert out.read_text().splitlines() == ["s", "a", "'=1+1"]


def test_an_export_path_that_is_a_directory_is_refused_up_front(tmp_path):
    (tmp_path / "d.csv").mkdir()
    with pytest.raises(UqsUsageError, match="is a directory"):
        table_export.check_path(tmp_path / "d.csv")
