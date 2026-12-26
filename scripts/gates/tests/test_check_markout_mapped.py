"""The markout-mapped rule, `scripts/gates/policy/markout_mapped.py`: a markout's path
selects market_data by its date alone and reads no depth (#2288)."""

from __future__ import annotations

import importlib.util
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "markout_mapped", REPO / "scripts" / "gates" / "policy" / "markout_mapped.py"
)
assert _SPEC and _SPEC.loader
mm = importlib.util.module_from_spec(_SPEC)
sys.modules["markout_mapped"] = mm
_SPEC.loader.exec_module(mm)

FILE = "src/etl/sources/hdb_x_markouts.q"


def _problems(tmp_path: Path, text: str) -> list[str]:
    f = tmp_path / FILE
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(text)
    return mm.problems(tmp_path, (FILE,))


def test_the_real_tree_is_clean():
    assert mm.problems(REPO) == []


def test_the_command_runs_and_passes():
    r = subprocess.run(
        [sys.executable, "scripts/gates/check.py", "markout-mapped"],
        cwd=REPO,
        capture_output=True,
        text=True,
        check=False,
    )
    assert r.returncode == 0, r.stderr
    assert "select market_data by date alone" in r.stdout


def test_the_path_names_the_core_the_sources_the_workers_and_the_live_jobs():
    listed = set(mm.PATH)
    assert "src/etl/core/mapped_books.q" in listed
    assert "src/etl/transforms/markout_core.q" in listed
    assert {f"src/etl/sources/hdb_{d}_markouts.q" for d in ("fx", "crypto", "eq")} <= listed
    # the crypto trade markout reads the same books
    assert {
        "src/etl/sources/hdb_crypto_trade_markouts.q",
        "src/etl/workers/hdb_crypto_trade_markout_backfill.q",
        "src/etl/transforms/crypto_trade_markout_outputs.q",
        "src/etl/streaming/crypto_trade_markout.q",
    } <= listed
    assert "src/etl/streaming/fx_markout_wide.q" in listed
    # the depth reader is deliberately NOT on the path
    assert "src/etl/core/mapped_depth.q" not in listed


def test_a_date_only_select_passes(tmp_path):
    q = (
        "a:select sym, venue, source_time, bid, ask from market_data where date=d;\n"
        "b:select date from `market_data where date within (lo;hi);\n"
        "c:exec max date from select distinct date from market_data;\n"
        "d:select sym from market_data where date=max date;\n"
    )
    assert _problems(tmp_path, q) == []


def test_the_old_book_query_fails_on_its_where_clause_and_its_ladders(tmp_path):
    # the shape every markout source used before: a sym filter and a time range, depth included
    q = (
        "cand:`source_time xasc select source_time, sym, venue, bid_prices, bid_sizes,\n"
        "        ask_prices, ask_sizes, clock\n"
        "    from `market_data where date within (neg[skew],skew)+`date$(read_from;from_ts),\n"
        "        source_time>=read_from, sym in syms;\n"
    )
    out = _problems(tmp_path, q)
    assert any("where date within" in m for m in out), out
    assert sum("bid_prices" in m or "ask_sizes" in m for m in out) >= 1, out


def test_each_non_date_constraint_fails_even_after_a_date_one(tmp_path):
    for clause in ("sym in syms", "venue in ven", "market=`crypto", "source_time>=t"):
        out = _problems(tmp_path, f"x:select sym from market_data where date=d, {clause};\n")
        assert len(out) == 1 and clause in out[0], (clause, out)


def test_a_where_that_continues_on_the_next_line_is_read(tmp_path):
    q = "x:select sym\n    from market_data\n    where date=d,\n        sym=`EURUSD;\n"
    out = _problems(tmp_path, q)
    assert len(out) == 1 and "sym=`EURUSD" in out[0], out


def test_a_functional_select_needs_a_lone_date_constraint(tmp_path):
    ok = "x:?[`market_data;enlist (=;`date;d);0b;()!()];\n"
    assert _problems(tmp_path, ok) == []
    bad = "x:?[`market_data;((=;`date;d);(in;`sym;syms));0b;()!()];\n"
    assert len(_problems(tmp_path, bad)) == 1


def test_a_comment_is_not_code(tmp_path):
    q = (
        "/ the old query read bid_prices and select ... from market_data where sym in syms\n"
        "x:1; / top_sides is what read them\n"
    )
    assert _problems(tmp_path, q) == []


def test_the_depth_reader_and_top_sides_are_refused_on_the_path(tmp_path):
    out = _problems(tmp_path, "x:.qetl.mapped.depth_at arg;\ny:.qf.mkt.top_sides md;\n")
    assert len(out) == 2, out


def test_a_listed_file_that_is_gone_is_named(tmp_path):
    out = mm.problems(tmp_path, (FILE,))
    assert len(out) == 1 and "listed in PATH but not there" in out[0], out


def test_a_functional_select_with_extra_constraints_fails(tmp_path):
    for where in (
        "(enlist (=;`date;d)),enlist (in;`sym;s)",
        "((=;`date;d);(in;`sym;s))",
        "enlist (within;`date;(a;b))",
        "enlist (&;(=;`date;d);(in;`sym;s))",
    ):
        out = _problems(tmp_path, f"x:?[`market_data;{where};0b;()!()];\n")
        assert len(out) == 1 and "lone `date=`" in out[0], (where, out)


def test_a_date_with_more_joined_to_it_fails(tmp_path):
    out = _problems(tmp_path, "x:select bid from market_data where date=d&sym=s;\n")
    assert len(out) == 1 and "date=d&sym=s" in out[0], out
    out = _problems(tmp_path, "x:select bid from market_data where date=d|sym=s;\n")
    assert len(out) == 1, out


def test_a_multi_date_select_of_columns_fails_but_listing_the_dates_passes(tmp_path):
    out = _problems(tmp_path, "x:select bid, ask from market_data where date within (a;b);\n")
    assert len(out) == 1 and "date within (a;b)" in out[0], out
    out = _problems(tmp_path, "x:select bid from market_data where date in (a;b);\n")
    assert len(out) == 1, out
    listing = (
        "x:asc exec distinct date from select date from `market_data where date within (lo;hi);\n"
    )
    assert _problems(tmp_path, listing) == []
    # a date list taken with another column beside it is a select of columns
    out = _problems(tmp_path, "x:select date, bid from market_data where date within (a;b);\n")
    assert len(out) == 1, out


def test_market_data_held_in_a_variable_or_row_indexed_fails(tmp_path):
    out = _problems(tmp_path, "f:{[d;s] t:`market_data; ?[t;((=;`date;d);(in;`sym;s));0b;()]};\n")
    assert len(out) == 1 and "held in a variable" in out[0], out
    out = _problems(tmp_path, "f:{[d;i] .Q.ind[market_data;i]};\n")
    assert len(out) == 1 and "held in a variable" in out[0], out
    # naming it in a select, or passing its name to a function, is not holding it
    assert (
        _problems(
            tmp_path,
            "x:select bid from market_data where date=d;\ny:.qetl.mapped.newest `market_data;\n",
        )
        == []
    )


def test_the_crypto_trade_markout_files_are_clean():
    trade = (
        "src/etl/sources/hdb_crypto_trade_markouts.q",
        "src/etl/workers/hdb_crypto_trade_markout_backfill.q",
        "src/etl/transforms/crypto_trade_markout_outputs.q",
        "src/etl/streaming/crypto_trade_markout.q",
    )
    assert mm.problems(REPO, trade) == []


@pytest.mark.parametrize(
    "q",
    [
        ".x.a:{[d] select from market_data where date=d and sym=`EURUSD};\n",
        ".x.e:{[d] select from market_data where date=d or sym=`X};\n",
        ".x.e:{[d] select from market_data where date=d|sym=`X};\n",
    ],
)
def test_a_date_joined_to_another_constraint_by_name_is_refused(tmp_path, q):
    out = _problems(tmp_path, q)
    assert len(out) == 1 and "only the date may constrain it" in out[0], out


def test_a_select_whose_table_is_on_the_continuation_line_is_judged(tmp_path):
    """D8: q joins `select bid,ask from` and the next line, so the table is still selected."""
    text = ".x.f:{[d;s]\n    select bid,ask from\n        market_data where date=d, sym in s}\n"
    out = _problems(tmp_path, text)
    assert len(out) == 1 and "only the date may constrain it" in out[0], out


def test_a_select_with_no_where_is_refused(tmp_path):
    out = _problems(tmp_path, ".x.b:{[] select from market_data};\n")
    assert len(out) == 1 and "no `where`" in out[0], out


def test_the_next_statements_where_is_not_borrowed(tmp_path):
    out = _problems(
        tmp_path, ".x.f:{[d] a:select from market_data; b:select from y where date=d};\n"
    )
    assert len(out) == 1 and "no `where`" in out[0], out


def test_listing_dates_and_prose_need_no_where(tmp_path):
    q = '.x.g:{[] select date from market_data};\n.x.n:"reads from market_data by time regime";\n'
    assert _problems(tmp_path, q) == []


def test_the_table_by_value_is_held_and_functionally_selected_like_by_name(tmp_path):
    out = _problems(
        tmp_path,
        ".x.c:{[s] ?[market_data;enlist(in;`sym;enlist s);0b;()]};\n"
        ".x.d:{[d] t:market_data; select from t where date=d};\n",
    )
    assert len(out) == 2, out
    assert "functional select" in out[0] and "held in a variable" in out[1]


def test_a_functional_select_by_value_with_a_lone_date_passes(tmp_path):
    assert _problems(tmp_path, ".x.c:{[d] ?[market_data;enlist(=;`date;d);0b;()]};\n") == []


def test_the_files_split_out_of_the_core_are_on_the_path():
    """markout_job/layouts/rates/routes were never judged (GATES3-6)."""
    listed = set(mm.PATH)
    for part in ("job", "layouts", "rates", "routes"):
        assert f"src/etl/transforms/markout_{part}.q" in listed


def test_a_depth_read_in_a_split_out_file_is_refused(tmp_path):
    rel = "src/etl/transforms/markout_rates.q"
    f = tmp_path / rel
    f.parent.mkdir(parents=True)
    f.write_text(
        ".qpipe.transform.markout_rates.bad:{[d;s] "
        "select bid_prices, ask_prices from market_data where date=d, sym=s}\n"
    )
    out = mm.problems(tmp_path, (rel,))
    assert len(out) == 3, out
    assert all(o.startswith(rel) for o in out), out


def test_a_markout_file_missing_from_the_path_is_refused(tmp_path, monkeypatch):
    rel = "src/etl/transforms/markout_new_part.q"
    f = tmp_path / rel
    f.parent.mkdir(parents=True)
    f.write_text("x:1;\n")
    monkeypatch.setattr(mm, "PATH", ())
    monkeypatch.setattr(mm, "BOOK_PATH", ())
    out = mm.problems(tmp_path)
    assert out == [
        f"{rel}: a markout file not in PATH - add it to PATH in "
        "scripts/gates/policy/markout_mapped.py so its market_data reads are judged"
    ]


# --- a sidecar's book markout: crypto_book by the date alone (HDB-11) -------------------

BOOK = "sidecars/x_markout/hdb_x_book.q"


def _book_problems(tmp_path: Path, text: str) -> list[str]:
    f = tmp_path / BOOK
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(text)
    return mm.problems(tmp_path, (), (BOOK,))


def test_the_wide_markout_reader_is_on_the_book_path():
    assert "sidecars/wide_markout/hdb_wide_book.q" in mm.BOOK_PATH


def test_a_book_select_by_the_date_alone_with_its_ladders_passes(tmp_path):
    text = "f:{[d] select time, bid_prices, ask_prices from `crypto_book where date=d}\n"
    assert _book_problems(tmp_path, text) == []


def test_a_book_select_constrained_beyond_the_date_is_refused(tmp_path):
    out = _book_problems(tmp_path, "f:{[d;s] select from `crypto_book where date=d, sym=s}\n")
    assert len(out) == 1 and "crypto_book selected with `where sym=s`" in out[0], out


def test_a_book_select_with_no_where_and_a_held_book_are_refused(tmp_path):
    out = _book_problems(tmp_path, "f:{[] select from `crypto_book}\ng:{[] b:crypto_book; b}\n")
    assert len(out) == 2, out


def test_a_function_argument_named_for_the_book_is_a_table_in_memory(tmp_path):
    text = "f:{[top;crypto_book] select sym, venue from crypto_book}\n"
    assert _book_problems(tmp_path, text) == []


def test_a_sidecar_markout_file_off_both_paths_is_refused(tmp_path, monkeypatch):
    rel = "sidecars/y/y_markout_backfill.q"
    (tmp_path / rel).parent.mkdir(parents=True)
    (tmp_path / rel).write_text("x:1;\n")
    (tmp_path / "sidecars/y/test_y_markout.q").write_text("x:1;\n")
    monkeypatch.setattr(mm, "PATH", ())
    monkeypatch.setattr(mm, "BOOK_PATH", ())
    out = mm.problems(tmp_path)
    assert out == [
        f"{rel}: a sidecar markout file not in PATH or BOOK_PATH - add it to BOOK_PATH in "
        "scripts/gates/policy/markout_mapped.py so its crypto_book reads are judged"
    ]


@pytest.mark.parametrize("read", ["value `market_data", "get `market_data", "value market_data"])
def test_market_data_held_through_value_or_get_fails(tmp_path, read):
    out = _problems(tmp_path, f".x.f:{{[d;s] t:{read}; select from t where date=d, sym in s}}\n")
    assert len(out) == 1 and "held in a variable" in out[0], out


_LISTING = "d:select date from {}  where date within r; "
_MULTI = ".x.f:{{[r] {}select bid,ask from market_data where date in r}}"


@pytest.mark.parametrize("listed", ["trades", "market_data"])
def test_an_earlier_date_listing_does_not_clear_a_later_multi_date_select(tmp_path, listed):
    line = _MULTI.format(_LISTING.format(listed))
    out = _problems(tmp_path, line + "\n")
    assert len(out) == 1 and "market_data selected with `where date" in out[0], out


def test_a_whole_window_read_is_refused_and_names_the_mapped_search(tmp_path):
    out = _problems(tmp_path, ".x.f:{[h] .qetl.source.local_read[h;`market_data;a;b]}\n")
    assert len(out) == 1 and "local_read" in out[0] and ".qetl.source.hdb_call" in out[0]
    for by in (
        "hdb_read[h;`table`columns`time!(`market_data;`sym`bid;`time);a;b]",
        "local[h;{[read;a;b] read[`market_data;a;b]};a;b]",
    ):
        out = _problems(tmp_path, f".x.f:{{[h;a;b] .qetl.source.{by}}}\n")
        assert len(out) == 1 and "whole-window read" in out[0], by
    for by in ("hdb_call[h;`f;a]", "hdb_read[h;`table`columns!(`reference_price;`sym);a;b]"):
        assert not _problems(tmp_path, f".x.f:{{[h;a;b] .qetl.source.{by}}}\n"), by


def test_aj_over_a_table_razed_across_partitions_is_refused(tmp_path):
    text = ".x.f:{[p;ds]\n    c:raze {[d] select from t} each ds;\n    aj[`sym`time;p;c]}\n"
    out = _problems(tmp_path, text)
    assert len(out) == 1 and "raze across partitions" in out[0]


@pytest.mark.parametrize(
    "text",
    [
        ".x.f:{[p;ps] aj[`sym`time;p;raze ps]}\n",
        ".x.f:{[p;ps] {b:raze ps; aj[`sym`time;p;b]}[]}\n",
        ".x.f:{[p;ps] b:raze ps; ajf[`sym`time;p;b]}\n",
    ],
)
def test_a_raze_inline_or_a_wider_aj_is_refused_too(tmp_path, text):
    """D9: only `x:raze` at the start of a line, and aj/aj0 with a bare name, were seen."""
    out = _problems(tmp_path, text)
    assert len(out) == 1 and "raze across partitions" in out[0], out


def test_aj_over_a_table_not_razed_is_not_refused(tmp_path):
    assert _problems(tmp_path, ".x.f:{[p;c] aj[`sym`time;p;c]}\n") == []


def test_the_opt_in_fallback_helper_is_allowed(tmp_path):
    text = ".x.f:{[a] .qetl.mapped.window_fallback a}\n"
    assert _problems(tmp_path, text) == []


def test_a_parenthesised_table_is_judged_like_a_bare_one(tmp_path):
    """F7: `from (market_data)` named no table the gate saw, so a sym filter on it passed."""
    out = _problems(
        tmp_path, "r:select source_time from (market_data) where date=d, sym in syms;\n"
    )
    assert len(out) == 1 and "`where sym in syms`" in out[0], out


def test_a_select_through_value_of_the_table_is_judged(tmp_path):
    """GATEMUT G15."""
    q = "m:select from value `market_data where date=.z.d, sym in s;\n"
    out = _problems(tmp_path, q)
    assert len(out) == 1 and "selected with `where sym in s`" in out[0], out


@pytest.mark.parametrize(
    "q",
    [
        "m:.[?;(`market_data;((in;`sym;`s););0b;())];\n",
        "m:(?)[`market_data;((in;`sym;`s););0b;()];\n",
    ],
)
def test_an_applied_verb_functional_select_is_judged(tmp_path, q):
    """GATEMUT G16."""
    out = _problems(tmp_path, q)
    assert len(out) == 1 and "functional select of market_data" in out[0], out


@pytest.mark.parametrize(
    "q",
    [
        "b:,/[ps]; aj[c;t;b]\n",
        "b:(raze ps); aj[c;t;b]\n",
        "r:aj . (c;t;raze ps)\n",
        "r:aj[c;t;,/[ps]]\n",
    ],
)
def test_more_spellings_of_raze_before_an_aj_are_refused(tmp_path, q):
    """GATEMUT G17."""
    out = _problems(tmp_path, q)
    assert len(out) == 1 and "built by raze" in out[0], out


def test_a_markout_file_in_a_subfolder_or_reactions_is_unlisted(tmp_path):
    """GATEMUT G18."""
    for rel in ("src/etl/transforms/fx/fx_markout_extra.q", "src/etl/reactions/markout_refresh.q"):
        f = tmp_path / rel
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text("x:1\n")
    assert mm.unlisted(tmp_path, (), mm.MARKOUT_GLOBS) == [
        "src/etl/reactions/markout_refresh.q",
        "src/etl/transforms/fx/fx_markout_extra.q",
    ]


@pytest.mark.parametrize("between", ["  / only the pairs asked for\n", "\n"])
def test_a_constraint_after_a_comment_or_blank_line_is_judged(tmp_path, between):
    second = f"t:select bid from market_data where date=d,\n{between}  sym in s;\n"
    assert "`where sym in s`" in _problems(tmp_path, second)[0]
    table = f"t:select bid from\n{between}  market_data where date=d,sym in s;\n"
    assert "`where sym in s`" in _problems(tmp_path, table)[0]
    assert _problems(tmp_path, f"t:select bid from market_data\n{between}  where date=d;\n") == []


def test_a_table_read_by_value_in_brackets_is_judged(tmp_path):
    out = _problems(tmp_path, "t:select bid from value[`market_data] where sym=`a;\n")
    assert len(out) == 1 and "`where sym=`a`" in out[0], out
    assert _problems(tmp_path, "t:select bid from value[`market_data] where date=d;\n") == []


def test_a_table_in_parentheses_is_judged_by_the_where_after_them(tmp_path):
    for table in ("(value`market_data)", "(market_data)", "((value[`market_data]))"):
        assert _problems(tmp_path, f"t:select bid from {table} where date=d;\n") == [], table
        out = _problems(tmp_path, f"t:select bid from {table} where date=d,sym=`a;\n")
        assert len(out) == 1 and "`where sym=`a`" in out[0], out
