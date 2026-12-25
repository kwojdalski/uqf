"""--export findings of the 2026-12-18 hunt: the CSV formula guard sees every text cell."""

from __future__ import annotations

import polars as pl
import pytest
from test_json_reports import _through_kola, needs_q, q_interpreter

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


@needs_q
@pytest.mark.parametrize("lite", [False, True])
def test_a_generic_null_in_a_column_is_exported_as_null_not_as_the_token(tmp_path, lite):
    sent = _through_kola(tmp_path, qjson.carried("([] x:(::;`a);y:1 2)", lite=lite))
    df = qjson.uncarried(sent)
    csv, parquet = tmp_path / "x.csv", tmp_path / "x.parquet"
    table_export.export_table(df, csv)
    table_export.export_table(df, parquet)
    assert csv.read_text().splitlines() == ["x,y", ",1", "a,2"]
    assert pl.read_parquet(parquet).to_dicts() == [{"x": None, "y": 1}, {"x": "a", "y": 2}]


def test_the_null_token_never_reaches_a_nested_result():
    frame = pl.DataFrame({"x": [qjson.NULL, "a"]})
    sent = {"a": 1, "b": [qjson.NULL, (qjson.NULL, 2)], "t": frame, qjson.PAD: ""}
    out = qjson.uncarried(sent)
    assert out["t"]["x"].to_list() == [None, "a"]
    assert (out["a"], out["b"], list(out)) == (1, [None, (None, 2)], ["a", "b", "t"])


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


def _carried_text(tmp_path, expr: str) -> str:
    """`-3!` of what q holds after `carried(expr)`: what kola would be asked to decode."""
    import subprocess

    script = tmp_path / "c.q"
    script.write_text(f"-1 .Q.s1 {qjson.carried(expr)};\nexit 0\n")
    done = subprocess.run(
        [str(q_interpreter()), str(script), "-q"], capture_output=True, text=True, timeout=60
    )
    assert done.returncode == 0, done.stdout + done.stderr
    return done.stdout


@needs_q
def test_a_table_in_a_dictionary_or_a_list_and_a_builtin_are_carried_as_kola_reads_them(tmp_path):
    """kola aborts on a month, a function and a char vector with a bad byte at any depth, so a
    table inside a dictionary or a list is carried like one at the top (hunt 1224 #2, #12)."""
    for e in ("`t`n!(([] m:2026.01 2026.02m);1)", "(([k:1 2] m:2026.01 2026.02m);1)"):
        assert "02m" not in _carried_text(tmp_path, e), e
    assert "\\377" not in _carried_text(tmp_path, '`t`n!(([] c:"a\\377");1)')
    assert _carried_text(tmp_path, "`a`b!(sum;1)").count("sum") == 1
    assert _carried_text(tmp_path, "avg") == '"avg"\n'


@needs_q
def test_an_empty_temporal_cell_and_nested_months_are_carried(tmp_path):
    """A list column with an empty timestamp or time cell failed, and a month null or infinity
    inside one came out as text (hunt 1224 #5, #6)."""

    def rows(e):
        return json_out.plain(json_out.Verbatim(_through_kola(tmp_path, qjson.carried(e))))

    assert [r["m"] for r in rows("([] m:enlist 2026.01 0N 0Wm)")][0] == ["2026.01", None, "inf"]
    assert [r["ts"] for r in rows("([] ts:(2026.01.01D 0Np;0#0Np))")][1] == []
    assert [r["t"] for r in rows("([] t:(enlist 10:00:00.000;0#0Nt))")][1] == []
    assert [r["f"] for r in rows("([] f:(sum;avg))")] == ["sum", "avg"]


def _caught(tmp_path, expr: str) -> str:
    """The error text, as bytes, that `carried(expr)` signals when it runs."""
    import subprocess

    script = tmp_path / "e.q"
    script.write_text(f'-1 " " sv string "i"$@[{{{qjson.carried(expr)}}};0;{{x}}];\nexit 0\n')
    done = subprocess.run(
        [str(q_interpreter()), str(script), "-q"], capture_output=True, text=True, timeout=60
    )
    assert done.returncode == 0, done.stdout + done.stderr
    return done.stdout.strip()


@needs_q
def test_an_error_text_with_a_bad_byte_is_valid_utf8_in_a_json_query(tmp_path):
    """`uqs query --json` signalled the raw text, which aborts kola (hunt 1224 #12)."""
    assert _caught(tmp_path, '\'"caf\\351"') == "99 97 102 239 191 189"


@needs_q
def test_a_trailing_comment_line_and_other_whitespace_survive_the_quoting(tmp_path):
    """A raw newline in the quoted literal let q drop the rest of the text from a `/` line on."""
    assert _carried_text(tmp_path, "1+1\n/ my note") == "2\n"
    assert _carried_text(tmp_path, "x:1;\n\ty:2;\r\nx+y\n/ n") == "3\n"


@needs_q
def test_a_generic_null_inside_a_dictionary_or_list_is_a_null_token_not_text(tmp_path):
    for expr in ("`a`b!(::;1)", "(1;::)"):
        text = _carried_text(tmp_path, expr)
        assert qjson.NULL in text and "::" not in text, (expr, text)


def test_a_list_of_numbers_is_no_formula_and_a_list_of_text_still_is(tmp_path):
    """[-1.0, 2.0] exported as "'-1.0, 2.0" and [1.0] as 1.0 (hunt 1225)."""
    out = tmp_path / "x.csv"
    lists = {
        "n": [[-1.0, None, 2.0]],
        "i": [[-3]],
        "j": [["-9007199254740993", "1"]],  # longs past 2^53, which q sends as text
        "t": [["-1+cmd", "2"]],
        "u": [["-1", "=1+1"]],
        "v": [["-1", "2|cmd"]],
    }
    table_export.export_table(pl.DataFrame(lists), out)
    assert out.read_text().splitlines()[1] == (
        '"-1.0, , 2.0",-3,"-9007199254740993, 1","\'-1+cmd, 2","\'-1, =1+1","\'-1, 2|cmd"'
    )
