"""Regressions from the 2026-12-17 bug hunt of python/uqs (ledger IDs in each test name)."""

from __future__ import annotations

import pytest
import typer

from uqs.cli.summary import summary_columns
from uqs.paths import UqsError, UqsUsageError
from uqs.stack import compress, hdb_migrate, snapshots


def test_v6_v9_a_bad_or_blank_columns_value_is_a_usage_error_like_a_bad_sort(log_text):
    for bad in ("bogus", " , "):
        with pytest.raises(typer.Exit) as exc:
            summary_columns.resolve_columns(bad)
        assert exc.value.exit_code == 2, bad


def test_v13_a_table_whose_partitions_are_all_at_target_has_no_row():
    part = {"table": "t", "status": "act", "partition": "2026.01.01", "compress": [],
            "decompress": [], "compressed": ["a"], "bytes_now": 1, "bytes_after": 1}  # fmt: skip
    assert compress.by_table([part]) == []


def test_v14_a_table_or_column_name_may_have_capitals():
    assert hdb_migrate._name("lastPx") == "lastPx"
    with pytest.raises(UqsError):
        hdb_migrate._name("1x")


def test_v17_a_snapshot_id_with_a_trailing_newline_is_not_an_id():
    with pytest.raises(UqsUsageError):
        snapshots.show(None, "markout_5cefbe2bdcc61b7f\n")  # ty: ignore[invalid-argument-type]
