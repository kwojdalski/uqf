"""scripts/dev/make_fx_deals_duckdb.py's arguments (#3268): DuckDB itself is
the script's own PEP 723 dependency, so a stand-in is enough to read them."""

from __future__ import annotations

import importlib.util
import sys
import types
from datetime import UTC, datetime
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]


@pytest.fixture
def script(monkeypatch):
    monkeypatch.setitem(sys.modules, "duckdb", types.ModuleType("duckdb"))
    spec = importlib.util.spec_from_file_location(
        "make_fx_deals_duckdb", REPO / "scripts" / "dev" / "make_fx_deals_duckdb.py"
    )
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_start_is_a_day_at_utc_midnight(script):
    assert script.parse_args(["--start", "2026-09-14"]).start == datetime(2026, 9, 14, tzinfo=UTC)
    assert script.parse_args([]).start == datetime(2026, 9, 11, tzinfo=UTC)


@pytest.mark.parametrize("text", ["2026-09-14T09:00:00", "2026-09-14T00:00:00+05:00", "Monday"])
def test_a_time_or_an_offset_is_refused_rather_than_dropped(script, text, capsys):
    with pytest.raises(SystemExit):
        script.parse_args(["--start", text])
    assert "not a date (YYYY-MM-DD)" in capsys.readouterr().err
