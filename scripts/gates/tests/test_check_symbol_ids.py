"""Tests for the symbol-ids rule, `scripts/gates/policy/symbol_ids.py` (#3010)."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "symbol_ids", REPO / "scripts" / "gates" / "policy" / "symbol_ids.py"
)
assert _SPEC and _SPEC.loader
gate = importlib.util.module_from_spec(_SPEC)
sys.modules["symbol_ids"] = gate
_SPEC.loader.exec_module(gate)


def _tree(root: Path, body: str) -> Path:
    path = root / gate.DECLARATIONS
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body)
    return root


@pytest.fixture
def no_exemptions(monkeypatch):
    monkeypatch.setattr(gate, "ALLOWED", {})


def test_the_real_tree_is_clean():
    assert gate.problems(REPO) == []


def test_the_real_tree_declares_no_symbol_id_beyond_the_allowlist():
    found = gate.symbol_ids((REPO / gate.DECLARATIONS).read_text())
    assert {(t, c) for t, _, c in found} == set(gate.ALLOWED)


@pytest.mark.parametrize(
    "name",
    [
        "id", "fill_id", "exchange_fill_id", "request_id", "fillID", "fillId", "orderid", "ID",
        # GATES3-8: the most common unique-per-row names were missed
        "uuid", "guid", "txid", "uid", "order_uuid", "trade_ids", "orderUuid", "orderids",
        "order_uuids", "trade_guids", "tradeUUIDs", "tradeIDs", "row_uids",
    ],
)  # fmt: skip
def test_names_spelt_like_an_id(name):
    assert gate.is_id_name(name)


@pytest.mark.parametrize(
    "name",
    [
        "bid",
        "mid",
        "rid",
        "paid",
        "valid",
        "predicted_mid",
        "predictedMid",
        "sym",
        "side",
        "idx",
        "said",
        "grid",
        "acid",
        "bids",
        "mids",
        "amid",
        "lid",
    ],
)
def test_words_and_other_names_that_merely_end_in_id_are_not_ids(name):
    assert not gate.is_id_name(name)


def test_a_symbol_id_column_fails_naming_table_column_and_line(tmp_path, no_exemptions):
    root = _tree(
        tmp_path,
        "/ a comment\n"
        ".qetl.plant.fills:([]time:`timestamp$(); sym:`g#`symbol$(); "
        "fill_id:`symbol$(); size:`float$())\n",
    )
    [found] = gate.problems(root)
    assert found.startswith(
        "src/etl/plant_tables.q:2: fills.fill_id is a symbol column named like an id"
    )
    assert "declare it a string" in found


def test_the_attribute_forms_of_a_symbol_are_symbols_too(tmp_path, no_exemptions):
    root = _tree(
        tmp_path,
        ".qetl.plant.q:([]quote_id:`g#`symbol$(); tick_id:`p#`symbol$(); seq_id:`long$())\n",
    )
    assert {m.split(" is ")[0].rsplit(": ", 1)[1] for m in gate.problems(root)} == {
        "q.quote_id",
        "q.tick_id",
    }


def test_a_string_or_numeric_id_passes(tmp_path, no_exemptions):
    root = _tree(
        tmp_path,
        ".qetl.plant.f:([]time:`timestamp$(); fill_id:(); deal_id:`long$(); trade_id:`guid$())\n",
    )
    assert gate.problems(root) == []


def test_a_symbol_column_that_is_not_an_id_passes(tmp_path, no_exemptions):
    root = _tree(
        tmp_path,
        ".qetl.plant.m:([]time:`timestamp$(); venue:`symbol$(); bid:`symbol$(); "
        "mid:`symbol$(); rid:`symbol$())\n",
    )
    assert gate.problems(root) == []


def test_a_nested_declaration_with_semicolons_in_brackets_is_read_by_column(
    tmp_path, no_exemptions
):
    root = _tree(
        tmp_path,
        ".qetl.plant.n:([]time:`timestamp$(); legs:(`a;`b); request_id:`symbol$())\n",
    )
    [found] = gate.problems(root)
    assert "n.request_id" in found


def test_an_allowlisted_symbol_id_passes_and_is_found_by_its_table(tmp_path, monkeypatch):
    monkeypatch.setattr(gate, "ALLOWED", {("c", "config_id"): "one per configuration"})
    root = _tree(tmp_path, ".qetl.plant.c:([]time:`timestamp$(); config_id:`symbol$())\n")
    assert gate.problems(root) == []
    other = _tree(tmp_path, ".qetl.plant.d:([]time:`timestamp$(); config_id:`symbol$())\n")
    assert len(gate.problems(other)) == 2, "another table's config_id is not allowed by c's entry"


def test_an_allowlist_entry_that_is_no_longer_a_symbol_id_fails(tmp_path, monkeypatch):
    monkeypatch.setattr(gate, "ALLOWED", {("c", "config_id"): "one per configuration"})
    root = _tree(tmp_path, ".qetl.plant.c:([]time:`timestamp$(); config_id:())\n")
    [found] = gate.problems(root)
    assert "ALLOWED names c.config_id" in found and "remove the entry" in found


def test_the_check_runs_through_the_command(capsys):
    check = _load_check()
    rc = check.main(["symbol-ids"])
    assert rc == 0
    assert capsys.readouterr().out.startswith("symbol-ids: ")


def _load_check():
    spec = importlib.util.spec_from_file_location(
        "gates_check_ids", REPO / "scripts" / "gates" / "check.py"
    )
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["gates_check_ids"] = module
    spec.loader.exec_module(module)
    return module


def test_the_short_symbol_cast_and_a_keyed_table_s_key_are_read():
    """`` `$() `` is an empty symbol column too, and a keyed table's key columns
    sit inside its brackets; neither was read (#3187, GATES-14)."""
    text = (
        ".qetl.plant.alpha:([] time:`timestamp$(); fill_id:`$())\n"
        ".qetl.plant.beta:([order_id:`symbol$()] px:`float$(); request_id:`g#`symbol$())\n"
        "/ .qetl.plant.gamma:([] fill_id:`$())\n"
    )
    assert gate.symbol_ids(text) == [
        ("alpha", 1, "fill_id"),
        ("beta", 2, "order_id"),
        ("beta", 2, "request_id"),
    ]


def test_the_take_and_char_cast_spellings_of_an_empty_symbol_are_read(tmp_path, no_exemptions):
    """`0#`` and `"s"$()` declare an empty symbol column too (GATES-9)."""
    root = _tree(
        tmp_path,
        '.qetl.plant.q:([]quote_id:0#`; tick_id:"s"$(); seq_id:0#0; venue:0#`)\n',
    )
    assert {m.split(" is ")[0].rsplit(": ", 1)[1] for m in gate.problems(root)} == {
        "q.quote_id",
        "q.tick_id",
    }


def test_a_declaration_over_several_lines_is_read_whole(tmp_path, no_exemptions):
    """Only a declaration's first line was read (GATES-10)."""
    root = _tree(
        tmp_path,
        ".qetl.plant.fills:([]time:`timestamp$();\n    fill_id:`symbol$();\n    size:`float$())\n",
    )
    [found] = gate.problems(root)
    assert found.startswith("src/etl/plant_tables.q:1: fills.fill_id is a symbol column")


def test_a_declaration_that_never_closes_fails(tmp_path, no_exemptions):
    root = _tree(tmp_path, ".qetl.plant.fills:([]time:`timestamp$();\n    fill_id:(\n")
    [found] = gate.problems(root)
    assert "never closes its parenthesis" in found


@pytest.mark.parametrize("decl", ['"S"$()', "0#`x", "0#``", "0#`a`b"])
def test_every_spelling_of_an_empty_symbol_list_fails(tmp_path, no_exemptions, decl):
    """`"S"$()`, ``0#`x`` and ``0#``` are 11h too and passed (GATES3-7)."""
    root = _tree(tmp_path, f".qetl.plant.probe_tbl:([] time:`timestamp$(); fill_id:{decl})\n")
    out = gate.problems(root)
    assert len(out) == 1 and "probe_tbl.fill_id is a symbol column named like an id" in out[0]


def test_the_schema_s_type_is_read_whatever_the_spelling(tmp_path, no_exemptions):
    """A column the exported schema types `s` is a symbol, however the q spells it."""
    root = _tree(tmp_path, ".qetl.plant.probe_tbl:([] time:`timestamp$(); fill_id:mk[])\n")
    assert gate.problems(root) == []
    schema = root / gate.SCHEMA
    schema.parent.mkdir(parents=True, exist_ok=True)
    schema.write_text(
        '{"tables": {"probe_tbl": {"columns": ['
        '{"name": "time", "type": "p"}, {"name": "fill_id", "type": "s"}]}}}'
    )
    out = gate.problems(root)
    assert len(out) == 1 and "probe_tbl.fill_id" in out[0], out


def test_a_table_not_declared_as_a_literal_is_judged_by_the_schema_alone(tmp_path, no_exemptions):
    """D20: a `flip` of casts is no `([...` literal, so the text parser found no column and
    the schema - the authority - was never asked."""
    root = _tree(tmp_path, '.qetl.plant.zz_ids:flip `time`sym`order_id!"pss"$\\:()\n')
    assert gate.problems(root) == []
    schema = root / gate.SCHEMA
    schema.parent.mkdir(parents=True, exist_ok=True)
    schema.write_text(
        '{"tables": {"zz_ids": {"columns": [{"name": "time", "type": "p"}, '
        '{"name": "sym", "type": "s"}, {"name": "order_id", "type": "s"}]}}}'
    )
    out = gate.problems(root)
    assert len(out) == 1 and "zz_ids.order_id" in out[0] and ":1:" in out[0], out


@pytest.mark.parametrize("name", ["order_id2", "legId1", "id_1", "orderid3"])
def test_a_numeric_suffix_does_not_hide_an_id(name):
    """GATEMUT G7."""
    assert gate.is_id_name(name)


def test_a_bundle_s_plant_tables_are_read_too(tmp_path, no_exemptions):
    """GATEMUT G8: sidecars/*/tables.q are installed into plant_tables.q later."""
    _tree(tmp_path, ".qetl.plant.a:([]time:`timestamp$())\n")
    side = tmp_path / "sidecars" / "b" / "tables.q"
    side.parent.mkdir(parents=True)
    side.write_text(".qetl.plant.wide:([]time:`timestamp$(); fill_id:`symbol$())\n")
    found = gate.problems(tmp_path)
    assert len(found) == 1 and found[0].startswith("sidecars/b/tables.q:1: wide.fill_id")
