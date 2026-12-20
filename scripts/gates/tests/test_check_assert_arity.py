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


def test_a_space_before_the_bracket_does_not_hide_a_short_call():
    """#3542 SC-4."""
    found = gate.file_problems("t.q", "    .qunit.assertEquals [count p;12];\n")
    assert len(found) == 1 and "given 2 argument(s), takes 3" in found[0]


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


@pytest.mark.parametrize(
    "src",
    [
        ".qunit.assertEquals[1+1;3;]",
        '.qunit.assertEquals[1+1;;"msg"]',
        ".qunit.assertTrue[1b; ]",
    ],
)
def test_an_elided_argument_is_missing_not_given(src):
    found = gate.file_problems("t.q", src)
    assert len(found) == 1 and "projection that never runs" in found[0], found


def test_a_call_quoted_in_a_block_comment_or_after_the_end_is_not_judged():
    src = (
        '.qunit.assertTrue[1b;"ok"];\n'
        "/\n.qunit.assertTrue[1b]\n\\\n"
        "x:1\n\\\n.qunit.assertEquals[1;2]\n"
    )
    assert gate.file_problems("t.q", src) == []


def test_a_message_that_mentions_a_call_is_not_a_call():
    """GATEMUT G6: a false positive."""
    assert gate.file_problems("t.q", '-1 "hint: call .qunit.assertTrue[x] with a message"') == []


def test_a_bundle_test_file_is_in_scope(tmp_path):
    """GATEMUT G5: sidecars/*/test_*.q call the same assertions."""
    path = tmp_path / "sidecars" / "lob" / "test_x.q"
    path.parent.mkdir(parents=True)
    path.write_text(".qt.zz.test_a:{[] .qunit.assertEquals[1;1]}\n")
    found = gate.problems(tmp_path)
    assert len(found) == 1 and "sidecars/lob/test_x.q:1" in found[0]
