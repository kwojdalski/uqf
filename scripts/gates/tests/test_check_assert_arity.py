"""Tests for the assert-arity rule, `scripts/gates/policy/assert_arity.py` (#3193)."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "assert_arity", REPO / "scripts" / "gates" / "policy" / "assert_arity.py"
)
assert _SPEC and _SPEC.loader
gate = importlib.util.module_from_spec(_SPEC)
sys.modules["assert_arity"] = gate
_SPEC.loader.exec_module(gate)


def test_the_real_tree_is_clean():
    assert gate.problems(REPO) == []


def test_a_forgotten_message_is_a_projection_named_by_file_and_line():
    found = gate.file_problems("t.q", "x:1\n    .qunit.assertEquals[count p;12];\n")
    assert found == [
        "t.q:2: .qunit.assertEquals given 2 argument(s), takes 3 - a projection that never runs"
    ]


def test_a_forgotten_argument_to_assert_throws_is_found():
    src = '.qunit.assertThrows[{f x};"boom*";"refused"]'
    assert len(gate.file_problems("t.q", src)) == 1


def test_too_many_arguments_are_refused_too():
    found = gate.file_problems("t.q", '.qunit.assertTrue[1b;"a";"b"]')
    assert found and "'rank" in found[0]


@pytest.mark.parametrize(
    "src",
    [
        '.qunit.assertEquals[f[a;b];(1;2;3);"nested brackets and a list"]',
        '.qunit.assertEquals[x;";";"a semicolon in a string"]',
        '.qunit.assertTrue[{[a;b] a<b}[1;2];"a lambda with two parameters"]',
        '.qunit.assertEquals[x;\n    y;\n    "over lines"]',
        '.qunit.assertEquals[x; / a comment; with semicolons\n    y;"msg"]',
        '.qt.support.assertApprox[a;b;1e-9;"close"]',
        ".qunit.assertEquals . (1;2)",
    ],
)
def test_fully_applied_or_not_bracket_applied_calls_pass(src):
    assert gate.file_problems("t.q", src) == []


def test_a_name_that_merely_ends_like_an_assertion_is_not_one():
    assert gate.file_problems("t.q", ".my.qunit.assertTrue[1b]") == []
