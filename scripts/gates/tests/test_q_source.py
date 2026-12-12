"""`scripts/gates/q_source.py`: the one q comment model the policy rules share (#3187, GATES-16)."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
_SPEC = importlib.util.spec_from_file_location(
    "q_source", REPO / "scripts" / "gates" / "q_source.py"
)
assert _SPEC and _SPEC.loader
qs = importlib.util.module_from_spec(_SPEC)
sys.modules["q_source"] = qs
_SPEC.loader.exec_module(qs)


@pytest.mark.parametrize(
    ("text", "code"),
    [
        ("a:1 / one\n", ["a:1"]),
        ("/ a whole line\n  / indented\n", ["", ""]),
        ("/\nf:{x}\n\\\ng:1\n", ["", "", "", "g:1"]),
        ("a:1\n\\\nf:{x}\n/\nmore\n", ["a:1", "", "", "", ""]),
        ('s:"a / b" / c\n', ['s:"a / b"']),
        ('s:"q\\" / x" / c\n', ['s:"q\\" / x"']),
        ("x:1 2 3/sum\n", ["x:1 2 3/sum"]),
        ("\\cd /tmp\n\\l a.q / note\n", ["\\cd /tmp", "\\l a.q / note"]),
    ],
    ids=[
        "trailing",
        "whole-line",
        "block",
        "end-of-file",
        "slash-in-string",
        "escaped-quote",
        "adverb-is-code",
        "system-command",
    ],
)
def test_comments_are_blanked_line_for_line(text, code):
    assert qs.code_lines(text) == code


def test_strings_can_be_blanked_too():
    assert qs.code_lines('m:"call .gw.x" / not .gw.y\n', blank_strings=True) == ['m:"          "']
    assert qs.code("a\n/\nb\n\\\nc\n") == "a\n\n\n\nc"


def test_a_string_spanning_lines_hides_no_code_after_its_closing_quote():
    # W04: the closing quote on the second line is not an opening one
    text = '.x.read:{[t]\n    note:"reading every row\n at once"; ?[t;();0b;()]}\n'
    out = qs.code_lines(text, blank_strings=True)
    assert "?[t;();0b;()]" in out[2], out
    # a continuation line of the string that starts with `/` is prose, not a comment
    text = '.x.f:{[t]\n    n:"a\n / b"; 1+1}\n'
    assert "1+1" in qs.code_lines(text, blank_strings=True)[2]
    # a quote never closed does not swallow a statement at column 0
    text = 'a:"open\n.x.g:{1}\n'
    assert qs.code_lines(text) == ['a:"open', ".x.g:{1}"]
