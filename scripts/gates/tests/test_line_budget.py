"""Tests for the line-budget rule the module-size gates share (#3307),
`scripts/gates/line_budget.py`.

The budget is an alarm with recorded exemptions: each case below is one way a
file or an entry can break it, and each must fail on its own."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location("line_budget", REPO / "scripts/gates/line_budget.py")
assert _SPEC and _SPEC.loader
budget = importlib.util.module_from_spec(_SPEC)
sys.modules.setdefault("line_budget", budget)
_SPEC.loader.exec_module(budget)

E = budget.Exemption


def _check(sizes, exempt=None):
    return budget.problems(sizes, 100, exempt or {}, "EXEMPT")


def test_files_within_the_default_need_no_entry():
    assert _check({"a": 100, "b": 1}) == []


def test_unrecorded_growth_past_the_default_fails():
    found = _check({"a": 101})
    assert len(found) == 1 and found[0].startswith("a: 101 lines is over the default budget")


def test_a_recorded_file_up_to_its_cap_passes():
    assert _check({"a": 150}, {"a": E(150, "one responsibility", "#1")}) == []


def test_a_recorded_file_past_its_cap_fails():
    found = _check({"a": 151}, {"a": E(150, "one responsibility", "#1")})
    assert len(found) == 1 and "over its recorded cap of 150" in found[0]


def test_headroom_within_the_slack_passes_and_beyond_it_fails():
    cap = 150
    entry = {"a": E(cap, "one responsibility", "#1")}
    assert _check({"a": cap - budget.SLACK}, entry) == []
    found = _check({"a": cap - budget.SLACK - 1}, entry)
    assert len(found) == 1 and f"lower the cap to {cap - budget.SLACK - 1}" in found[0]


def test_an_entry_needs_a_reason_and_a_reference():
    found = _check({"a": 150}, {"a": E(150, "  ", "")})
    assert any("gives no reason" in f for f in found)
    assert any("names no issue or PR" in f for f in found)
    assert len(found) == 2


def test_a_reference_must_be_an_issue_number():
    found = _check({"a": 150}, {"a": E(150, "one responsibility", "see the PR")})
    assert len(found) == 1 and "names no issue or PR" in found[0]


def test_an_entry_for_a_file_back_within_the_default_must_go():
    found = _check({"a": 100}, {"a": E(150, "one responsibility", "#1")})
    assert len(found) == 1 and "remove its EXEMPT entry" in found[0]


def test_an_entry_for_a_missing_file_must_go():
    found = _check({}, {"gone": E(150, "one responsibility", "#1")})
    assert found == ["EXEMPT lists gone, which does not exist - remove it"]
