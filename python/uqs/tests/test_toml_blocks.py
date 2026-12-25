"""toml_blocks (#1756): a header is found only where TOML has one, and a splice that
would change another entry is refused."""

from __future__ import annotations

import tomllib

import pytest

from uqs import toml_blocks
from uqs.deploy import target_file, targets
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


def test_a_separator_toml_allows_inside_a_string_or_comment_ends_no_line():
    """U+2028, U+2029 and U+0085 cut a line for str.splitlines and not for TOML: every
    change of a file holding one was refused as having an unclosed string."""
    text = '# by\u0085hand\n[a]\nrun = "x\u2028y\u2029z"\n\n[b]\nrun = "y"\n'
    assert toml_blocks.remove(text, ("a",)) == '[b]\nrun = "y"\n'
    assert toml_blocks.replace(text, ("b",), '[b]\nrun = "z"\n') == text.replace('"y"', '"z"')
    assert toml_blocks.block_text(text, ("a",)) == text.split("\n\n")[0] + "\n\n"
    assert target_file.rename(text, ("b",), ("c",)) == text.replace("[b]", "[c]")
    assert targets.line_of(text, "b") == 5


def test_a_splice_that_changes_another_entry_is_refused(monkeypatch):
    text = '[a]\nrun = "x"\n\n[b]\nrun = "y"\n'
    monkeypatch.setattr(toml_blocks, "block", lambda t, k: toml_blocks.Block(0, 5))
    with pytest.raises(UqsError, match="would change another entry"):
        toml_blocks.remove(text, ("a",))


def test_a_file_holding_nan_a_table_array_a_bare_bracket_line_or_spaced_names_is_not_refused():
    text = (
        '[a]\nx = nan\n\n["a b #c"]\nrun = "y"\n\n[arr_owner]\nlist = [\n  "q",\n  ["x"],\n]\n\n'
        '[[jobs]]\nname = "j1"\n\n[[jobs]]\nname = "j2"\n'
    )
    assert tomllib.loads(toml_blocks.remove(text, ("a",)))["a b #c"] == {"run": "y"}
    out = toml_blocks.remove(text, ("a b #c",))
    assert [j["name"] for j in tomllib.loads(out)["jobs"]] == ["j1", "j2"]
    assert tomllib.loads(toml_blocks.remove(text, ("arr_owner",)))["a"]["x"] != 1
    assert tomllib.loads(toml_blocks.remove(text, ("arr_owner",)))["jobs"][1]["name"] == "j2"


def test_a_header_s_comment_does_not_hold_the_line_s_crlf():
    """`uqs target rename` wrote the comment back with its CR, then the line end: CR CR LF."""
    for header in (toml_blocks.HEADER.match("[a] # hi\r\n"),
                   toml_blocks.ARRAY_HEADER.match("[[a]] # hi\r\n")):  # fmt: skip
        assert header is not None and header.group(2) == "# hi"


def test_removing_from_a_file_with_an_unclosed_string_is_refused():
    text = '[a]\nrun = "x"\n\n[b]\nnote = """\nnever closed\n[c]\nrun = "z"\n'
    with pytest.raises(UqsError, match="unclosed"):
        toml_blocks.remove(text, ("a",))
