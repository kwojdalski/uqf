"""stack/live_schema.py's plan: the byte estimate, the end-of-day window setting and the
live/declared compare, against a stood-in plant."""

from __future__ import annotations

import pytest

from uqs.stack import live_schema as ls


class Plant:
    def __init__(self, types=("p", "s"), roll=36000):
        self.types, self.roll = list(types), roll

    def has_change_function(self):
        return True

    def survey(self, table):
        cols = ["time", "sym", "note"][: len(self.types)]
        return {"columns": cols, "types": self.types, "subscribers": [], "roll_s": self.roll}

    def check(self, table, names, types, declared):
        return ""

    def add_column(self, table, names, types, declared, deadline=None):
        return []

    def holder_stats(self, table):
        return [{"process": "rdb1", "rows": 1000, "free": 10**9}]


DECL = [("time", "p"), ("sym", "s")]


def _plan(declared, plant=None, env=None):
    return ls.plan(
        "quote", declared, plant or Plant(), experimental=True, on_target=False, env=env or {}
    )


def test_column_bytes_counts_the_vector_header_and_the_exported_nested_letter():
    assert ls.column_bytes(1 << 20, "j") == 1 << 24  # 8 MiB of data plus 16 bytes -> next power
    assert ls.column_bytes(1000, " ") == 1 << 16  # 64 * 1000 + 16


def test_a_nested_column_exported_as_blank_is_planned():
    p = _plan(DECL + [("note", " ")])
    assert p.refusals == [] and p.memory[0]["bytes"] == ls.column_bytes(1000, " ")


@pytest.mark.parametrize("raw", ["", "15m", "-5"])
def test_a_bad_window_setting_is_refused_not_a_traceback(raw):
    p = _plan(DECL + [("v", "s")], env={ls.EOD_WINDOW_ENV: raw})
    assert len(p.refusals) == 1 and ls.EOD_WINDOW_ENV in p.refusals[0]


def test_a_string_column_is_the_same_as_blank_or_c():
    live = Plant(types=("p", "s", "C"))
    p = _plan(DECL + [("note", " "), ("venue", "s")], live)
    assert p.refusals == [] and p.added == [("venue", "s")]


def test_a_nested_column_the_plant_holds_rows_for_is_the_blank_the_declaration_exports():
    live = Plant(types=("p", "s", "J"))
    p = _plan(DECL + [("note", " "), ("venue", "s")], live)
    assert p.refusals == [] and p.added == [("venue", "s")]


def test_a_nested_column_is_declared_with_its_element_type():
    """plant_tables.q exports a nested column as " " and its element type in `nested`; sent as " "
    every padder fills the earlier rows with strings, not float lists. One with no element type
    declared stays " "."""
    found = {
        "tables": [
            {
                "name": "book",
                "columns": [
                    {"name": "time", "type": "p"},
                    {"name": "bids", "type": " "},
                    {"name": "note", "type": " "},
                ],
                "nested": {"bids": "F"},
            }
        ]
    }
    assert ls.declared_columns(found, "book") == [("time", "p"), ("bids", "F"), ("note", " ")]
