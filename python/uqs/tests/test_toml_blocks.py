"""toml_blocks (#1756): a header is found only where TOML has one, and a splice that
would change another entry is refused."""

from __future__ import annotations

import tomllib

import pytest

from uqs import toml_blocks
from uqs.paths import UqsError


def test_a_quoted_name_holding_a_hash_is_one_table():
    text = '[a]\nrun = "x"\n\n["nightly #2"]\nrun = "y"\n'
    assert toml_blocks.remove(text, ("a",)) == '["nightly #2"]\nrun = "y"\n'
    assert toml_blocks.remove(text, ("nightly #2",)) == '[a]\nrun = "x"\n'


def test_a_header_looking_line_in_a_multi_line_string_is_text():
    text = '[a]\nnote = """\n[prod]\nsecond\n"""\n\n[b]\nrun = "y"\n'
    out = toml_blocks.remove(text, ("a",))
    assert out == '[b]\nrun = "y"\n'
    assert (
        tomllib.loads(toml_blocks.replace(text, ("b",), '[b]\nrun = "z"\n'))["a"]["note"]
        == "[prod]\nsecond\n"
    )


def test_a_splice_that_changes_another_entry_is_refused(monkeypatch):
    text = '[a]\nrun = "x"\n\n[b]\nrun = "y"\n'
    monkeypatch.setattr(toml_blocks, "block", lambda t, k: toml_blocks.Block(0, 5))
    with pytest.raises(UqsError, match="would change another entry"):
        toml_blocks.remove(text, ("a",))
