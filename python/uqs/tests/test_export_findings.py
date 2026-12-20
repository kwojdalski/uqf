"""--export findings of the 2026-12-18 hunt: the CSV formula guard sees every text cell."""

from __future__ import annotations

import polars as pl
import pytest
from test_json_reports import _through_kola, needs_q

from uqs import qjson
from uqs.cli.common import json_out
from uqs.paths import UqsUsageError
from uqs.stack import table_export


def test_a_nested_cell_that_flattens_to_a_formula_is_guarded(tmp_path):
    out = tmp_path / "x.csv"
    table_export.export_table([{"a": "=1+1", "b": ['=HYPERLINK("http://e")', "y"]}], out)
    body = out.read_text()
    assert "'=1+1" in body and "'=HYPERLINK" in body


def test_a_column_name_that_would_run_as_a_formula_is_guarded(tmp_path):
    out = tmp_path / "x.csv"
    table_export.export_table(pl.DataFrame({'=HYPERLINK("http://e")': [1, 2]}), out)
    assert out.read_text().splitlines()[0] == '"\'=HYPERLINK(""http://e"")"'


def test_a_symbol_column_is_guarded(tmp_path):
    out = tmp_path / "x.csv"
    df = pl.DataFrame({"s": ["a", "=1+1"]}, schema={"s": pl.Categorical})
    table_export.export_table(df, out)
    assert out.read_text().splitlines() == ["s", "a", "'=1+1"]


def test_an_export_path_that_is_a_directory_is_refused_up_front(tmp_path):
    (tmp_path / "d.csv").mkdir()
    with pytest.raises(UqsUsageError, match="is a directory"):
        table_export.check_path(tmp_path / "d.csv")


@needs_q
def test_a_time_minute_second_column_keeps_its_infinities_and_its_range(tmp_path):
    """kola clamps a Time to one day: 0Wt, 25:00 and -00:00:01 came out as 23:59:59.999999."""
    out = lambda e: json_out.plain(  # noqa: E731
        json_out.Verbatim(_through_kola(tmp_path, qjson.carried(e)))
    )
    assert [r["u"] for r in out("([] u:(09:30;0Wu;0Nu))")] == [34200 * 10**9, "inf", None]
    assert [r["t"] for r in out("([] t:(25:00:00.000;09:00:00.000))")] == [
        90000 * 10**9,
        32400 * 10**9,
    ]
    assert [r["t"] for r in out("([] t:(-00:00:01.000;0Wt))")] == [-(10**9), "inf"]
    assert [r["t"] for r in out("([] t:09:00:00.000 10:00:00.000)")] == ["09:00:00", "10:00:00"]


@needs_q
def test_a_month_column_keeps_its_null_and_its_infinities(tmp_path):
    frame = _through_kola(tmp_path, qjson.carried("([] m:(2026.01m;0Wm;0Nm;-0Wm))"))
    rows = json_out.plain(json_out.Verbatim(frame))
    assert [r["m"] for r in rows] == ["2026.01", "inf", None, "-inf"]


def test_a_nested_null_carried_as_a_token_is_written_as_null_not_as_the_token(tmp_path):
    from uqs import qjson

    df = pl.DataFrame({"p": [["2026-01-01", qjson.NULL]], "n": [1]})
    csv, parquet = tmp_path / "x.csv", tmp_path / "x.parquet"
    table_export.export_table(df, csv)
    table_export.export_table(df, parquet)
    assert qjson.NULL not in csv.read_text()
    assert pl.read_parquet(parquet)["p"].to_list() == [["2026-01-01", None]]


def test_an_unwritable_directory_or_a_dangling_link_is_refused_up_front(tmp_path):
    ro = tmp_path / "ro"
    ro.mkdir()
    ro.chmod(0o555)
    try:
        with pytest.raises(UqsUsageError, match="no permission"):
            table_export.check_path(ro / "q.csv")
    finally:
        ro.chmod(0o755)
    (tmp_path / "dangling.csv").symlink_to(tmp_path / "nowhere.csv")
    with pytest.raises(UqsUsageError, match="link to nothing"):
        table_export.check_path(tmp_path / "dangling.csv")


@needs_q
def test_a_datetime_column_s_negative_infinity_is_one(tmp_path):
    """kola hands -0Wz as int64's smallest but one, unshifted: it read as 1677-09-21."""
    frame = _through_kola(tmp_path, qjson.carried("([] z:(2026.01.01T12:00:00.123;-0Wz;0Wz;0Nz))"))
    rows = json_out.plain(json_out.Verbatim(frame))
    assert [r["z"] for r in rows][1:] == ["-inf", "inf", None]
