"""Is the HDB rectangular (#348).

A partitioned kdb+ database needs every table in every partition, and one
missing directory fails the whole query rather than returning an empty
result — so the error names whichever table sorts first, not the partition
that is actually short. These hold the check that names the cause.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from uqs.paths import UqsError
from uqs.stack import hdb_shape

#: What a runtime declares, for the gap logic: the declared set is data here.
DECLARED = {"quote", "trades", "arbitrage"}


def _hdb(root: Path, layout: dict[str, list[str]]) -> Path:
    for part, tables in layout.items():
        for table in tables:
            (root / part / table).mkdir(parents=True)
    (root / "sym").write_bytes(b"")
    return root


def test_declared_tables_are_the_runtimes_schema_as_q_evaluated_it():
    """The runtime's database.q - the starter pack's tables and this tree's -
    because it is what the tickerplant loads and therefore what every
    process expects the HDB to hold. Read from q's metadata (#1781)."""
    from uqs.model import plant_metadata
    from uqs.paths import paths_for_root, repo_root

    declared = hdb_shape.declared_tables(paths_for_root(repo_root(), "uqf"))
    meta = plant_metadata.load()
    assert {"quote", "trade"} <= declared
    assert set(meta.own()) <= declared


def test_partitions_are_dated_directories_and_nothing_else(tmp_path):
    """`sym` is the enumeration domain every symbol column points into, not
    a partition; counting it would report it short of every table."""
    root = _hdb(tmp_path, {"2015.01.07": ["quote"], "2026.09.20": ["quote"]})
    (root / "notes").write_text("not a partition\n")
    (root / "2026.09.21.bak").mkdir()
    assert hdb_shape.partitions(root) == ["2015.01.07", "2026.09.20"]


def test_a_segmented_root_is_refused_not_listed(tmp_path):
    """par.txt puts the partitions in the segments it names. The root alone
    is not the database, so listing it would report a segmented HDB whole
    without reading any of it (#1783): stack/hdb_layout.py asks q instead."""
    root = _hdb(tmp_path, {})
    (root / "par.txt").write_text("/some/where\n")
    with pytest.raises(UqsError, match="segmented HDB"):
        hdb_shape.partitions(root)
    with pytest.raises(UqsError, match="segmented HDB"):
        hdb_shape.listing(root)


def test_partitions_are_oldest_first(tmp_path):
    """The report reads as a history: the oldest partition is short by the
    most, and that ordering is most of the diagnosis."""
    root = _hdb(tmp_path, {"2026.09.20": ["quote"], "2015.01.07": ["quote"]})
    assert hdb_shape.partitions(root) == ["2015.01.07", "2026.09.20"]


def test_a_rectangular_database_has_no_gaps(tmp_path):
    root = _hdb(
        tmp_path,
        {
            "2015.01.07": ["quote", "trades", "arbitrage"],
            "2026.09.20": ["quote", "trades", "arbitrage"],
        },
    )
    assert hdb_shape.gaps(root, DECLARED) == {}


def test_the_partition_that_is_short_is_named_with_what_it_lacks(tmp_path):
    """The whole point: the kdb+ error names a table, this names the
    partition. "2015.01.07 is missing 2 tables" explains the failure;
    "arbitrage is missing" does not."""
    root = _hdb(
        tmp_path,
        {"2015.01.07": ["quote"], "2026.09.20": ["quote", "trades", "arbitrage"]},
    )
    short = hdb_shape.gaps(root, DECLARED)
    assert short == {"2015.01.07": {"trades", "arbitrage"}}


def test_a_table_nobody_declares_any_more_is_not_reported(tmp_path):
    """An old table someone stopped publishing is history. Deleting history
    is not this check's business, and reporting it would train the reader
    to ignore the output."""
    root = _hdb(
        tmp_path,
        {"2015.01.07": ["quote", "trades", "arbitrage", "retired_table"]},
    )
    assert hdb_shape.gaps(root, DECLARED) == {}


def test_a_missing_hdb_is_not_a_gap(tmp_path):
    """A stack that has never run has no HDB, which is not a fault."""
    assert hdb_shape.partitions(tmp_path / "nothing") == []
    assert hdb_shape.gaps(tmp_path / "nothing", {"quote"}) == {}


def test_the_report_names_the_partition_and_counts_the_gap():
    report = hdb_shape.describe({"2015.01.07": {"a", "b"}})
    assert "2015.01.07" in report
    assert "2 missing" in report


def test_a_long_gap_is_summarised_rather_than_dumped():
    """Twenty-two missing tables on each of seven partitions is a wall of
    text nobody reads; the count is the number that matters."""
    report = hdb_shape.describe({"2015.01.07": {f"t{i}" for i in range(22)}})
    assert "+16 more" in report
    assert "22 missing" in report


def test_a_rectangular_report_says_so_plainly():
    assert hdb_shape.describe({}) == "every partition holds every declared table"


def test_the_smoke_lane_reports_an_unrectangular_hdb_as_its_own_kind():
    """Not an empty table and not a process error: a partition short of a
    table fails every cross-table query at once, and calling it one of the
    other two would point the reader at the wrong thing."""
    from uqs.checks import stack_smoke

    finding = stack_smoke.SmokeFinding(
        stack_smoke.FindingKind.HDB_NOT_RECTANGULAR,
        "1 partition(s)",
        "2015.01.07: 2 missing",
    )
    assert "hdb-not-rectangular" in str(finding)


# --- columns: the same fault one level down ------------------------------


def _splay(table_dir: Path, columns: list[str], nested: tuple[str, ...] = ()) -> Path:
    """A splayed table on disk: one file per column, plus `.d`.

    `nested` names the columns to write the way kdb+ writes a list of
    lists — two files, `c` and `c#` — because that shape is the reason
    `table_columns` cannot be a plain directory listing.
    """
    table_dir.mkdir(parents=True)
    for column in columns:
        (table_dir / column).write_bytes(b"")
        if column in nested:
            (table_dir / f"{column}#").write_bytes(b"")
    (table_dir / ".d").write_bytes(b"")
    return table_dir


def test_declared_columns_are_read_in_order_with_attributes_and_nested_columns():
    """`` sym:`g#`symbol$() `` declares a column named sym, and a nested `()`
    column is one column - in the order q holds them."""
    from uqs.paths import paths_for_root, repo_root

    declared = hdb_shape.declared_columns(paths_for_root(repo_root(), "uqf"))
    assert declared["mkt_orderbook"] == ["time", "sym", "bid_prices", "ask_prices"]
    assert declared["quote"][:2] == ["time", "sym"]


def test_a_nested_column_is_one_column_not_two(tmp_path):
    """kdb+ writes `bid_prices` and `bid_prices#` for a list of lists. No
    schema declares the second, so a bare listing would report a column
    missing that is present and demand one that cannot exist."""
    table = _splay(tmp_path / "book", ["time", "bid_prices"], nested=("bid_prices",))
    assert hdb_shape.table_columns(table) == {"time", "bid_prices"}


def test_the_dot_d_file_is_not_a_column(tmp_path):
    table = _splay(tmp_path / "book", ["time", "px"])
    assert ".d" not in hdb_shape.table_columns(table)


def test_a_partition_short_of_a_column_is_named_with_the_column(tmp_path):
    """The gap this whole change exists for: every table present, and the
    query still fails on `./2026.01.01/book/venue`."""
    _splay(tmp_path / "2026.01.01" / "book", ["time", "sym", "px"])
    _splay(tmp_path / "2026.01.02" / "book", ["time", "sym", "px", "venue"])
    thin = hdb_shape.column_gaps(tmp_path, {"book": ["time", "sym", "px", "venue"]})
    assert thin == {"2026.01.01": {"book": {"venue"}}}


def test_a_table_the_partition_lacks_entirely_is_not_a_column_gap(tmp_path):
    """That is `gaps`' finding. Reporting it here as well would make a fresh
    checkout print every fault twice, and every column of every table."""
    _splay(tmp_path / "2026.01.01" / "quote", ["time", "sym"])
    thin = hdb_shape.column_gaps(tmp_path, {"quote": ["time", "sym"], "book": ["time", "venue"]})
    assert thin == {}


def test_a_column_nobody_declares_any_more_is_not_reported(tmp_path):
    """Same rule as an undeclared table: it is history, and deleting history
    is not this check's business."""
    _splay(tmp_path / "2026.01.01" / "book", ["time", "sym", "old_venue"])
    thin = hdb_shape.column_gaps(tmp_path, {"book": ["time", "sym"]})
    assert thin == {}


def test_the_column_report_names_partition_and_table_together(tmp_path):
    """That pair is what the fix acts on and what the kdb+ error names."""
    report = hdb_shape.describe_columns({"2026.01.01": {"book": {"venue", "fee"}}})
    assert "2026.01.01/book" in report
    assert "fee, venue" in report


def test_a_complete_database_says_so_plainly():
    assert hdb_shape.describe_columns({}) == "every table holds every declared column"


# --- .d against the files: one rule for the check and the fill (#3339) ----


def _q_symbols(names: list[str]) -> bytes:
    """A `.d` as q's `set` writes one: ff 01, type 11, attribute, four bytes q
    leaves 0, then each name ending in a NUL (checked against KDB-X and PeachQ)."""
    return b"\xff\x01\x0b\x00\x00\x00\x00\x00" + b"".join(n.encode() + b"\0" for n in names)


def test_a_column_file_its_d_does_not_name_is_a_mismatch_not_a_column(tmp_path):
    """fill.q and dbmaint's add1col go by `.d`; the check went by files, so it
    called this table whole while the fill wrote nulls over `px`."""
    table = _splay(tmp_path / "2026.09.15" / "t", ["time", "px"])
    (table / ".d").write_bytes(_q_symbols(["time"]))
    listing, odd = hdb_shape.listing_and_mismatches(tmp_path)
    assert listing == {"2026.09.15": {"t": ["time"]}}
    assert odd == {"2026.09.15": {"t": {"no_file": [], "not_in_d": ["px"]}}}
    assert "file(s) .d does not name: px" in hdb_shape.describe_mismatches(odd)


def test_a_name_in_d_without_its_file_is_a_mismatch_not_a_column(tmp_path):
    """The query fails on it (`./2026.09.16/t/px`); the check said a gap and the
    fill saw nothing to add - now both read the same rule."""
    table = _splay(tmp_path / "2026.09.16" / "t", ["time"], nested=())
    (table / ".d").write_bytes(_q_symbols(["time", "px"]))
    listing, odd = hdb_shape.listing_and_mismatches(tmp_path)
    assert listing == {"2026.09.16": {"t": ["time"]}}
    assert odd == {"2026.09.16": {"t": {"no_file": ["px"], "not_in_d": []}}}


def test_a_d_that_agrees_with_its_files_is_no_finding(tmp_path):
    table = _splay(tmp_path / "2026.09.16" / "t", ["time", "bids"], nested=("bids",))
    (table / ".d").write_bytes(_q_symbols(["time", "bids"]))
    assert hdb_shape.listing_and_mismatches(tmp_path) == (
        {"2026.09.16": {"t": ["bids", "time"]}},
        {},
    )


def test_an_unreadable_d_leaves_the_files_to_say(tmp_path):
    """A compressed `.d` (kxzipped) is not parsed here: the files alone say, as before."""
    table = _splay(tmp_path / "2026.09.16" / "t", ["time", "px"])
    (table / ".d").write_bytes(b"kxzipped....")
    assert hdb_shape.listed_columns(table) is None
    assert hdb_shape.table_columns(table) == {"time", "px"}


def test_a_table_directory_with_column_files_but_no_dot_d_holds_no_column(tmp_path):
    """q reads a table by its `.d`: files beside none are no table, so the check says so
    instead of calling the table whole."""
    table_dir = _splay(tmp_path / "2026.01.05" / "t", ["a", "b"])
    (table_dir / ".d").unlink()
    assert hdb_shape.table_columns(table_dir) == set()
    found, odd = hdb_shape.listing_and_mismatches(tmp_path)
    assert found["2026.01.05"]["t"] == []
    assert odd["2026.01.05"]["t"]["not_in_d"] == ["a", "b"]
    assert hdb_shape.shape_gaps(found, {"t": ["a", "b"]})[1] == {"2026.01.05": {"t": {"a", "b"}}}
