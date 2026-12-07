"""Tests for the declaration-reference rule, `scripts/gates/policy/declaration_reference.py`
(#1331).

The gate held only five of the page's eight kind sections to their q files:
the Horizon, Bars and Rolling-window sections were never read, so a required
key could lose its row there, or a row could name a key the kind never took,
and the gate still passed. Each case below edits one of those sections of the
real page and must fail; the last holds BLOCKS itself to the declaring files,
so the next kind cannot be left out the same way.
"""

from __future__ import annotations

import importlib.util
import re
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

_SPEC = importlib.util.spec_from_file_location(
    "declaration_reference", REPO / "scripts" / "gates" / "policy" / "declaration_reference.py"
)
assert _SPEC and _SPEC.loader
gate = importlib.util.module_from_spec(_SPEC)
sys.modules["declaration_reference"] = gate
_SPEC.loader.exec_module(gate)

PAGE = (REPO / gate.PAGE).read_text()
CORE = REPO / gate.CORE

#: section heading -> a key its q file REQUIRES
KINDS = {
    "## Horizon job": "horizon",
    "## Bars job": "width",
    "## Rolling-window job": "windows",
}


def _section_edit(heading: str, edit) -> str:
    """The page with `edit` applied to the lines of one section only."""
    start = PAGE.index(heading)
    end = PAGE.index("\n## ", start + len(heading))
    return PAGE[:start] + edit(PAGE[start:end]) + PAGE[end:]


def test_the_real_page_agrees_with_the_tree():
    assert gate.check(PAGE, CORE) == []


@pytest.mark.parametrize("heading", sorted(KINDS))
def test_a_required_key_without_a_row_fails(heading):
    key = KINDS[heading]
    page = _section_edit(heading, lambda s: re.sub(rf"(?m)^\s*\| `{key}` .*\n", "", s))
    assert any(f"declares `{key}` but the page has no row" in p for p in gate.check(page, CORE))


@pytest.mark.parametrize("heading", sorted(KINDS))
def test_a_row_for_a_key_the_kind_never_takes_fails(heading):
    page = _section_edit(
        heading,
        lambda s: s.replace(
            "  | `procname` ", "  | `no_such_key` | no | x | y | z |\n  | `procname` ", 1
        ),
    )
    assert any("describes `no_such_key`" in p for p in gate.check(page, CORE))


def test_an_optional_key_on_a_continuation_line_is_read():
    # horizon.q's optional_keys runs onto a second, indented line.
    page = _section_edit("## Horizon job", lambda s: re.sub(r"(?m)^\s*\| `lookback` .*\n", "", s))
    assert any("declares `lookback`" in p for p in gate.check(page, CORE))


def test_every_key_list_in_core_belongs_to_a_block():
    covered = {
        (path.name, name)
        for file, lists, _ in gate.BLOCKS.values()
        for path in CORE.glob(file)
        for name in lists
    }
    found = {
        (path.name, name)
        for path in sorted(CORE.glob("*.q"))
        for name in gate.DECLARATION_LIST.findall(path.read_text())
    }
    assert found, "no key lists found - has the declaring code moved?"
    assert found <= covered, f"key lists no BLOCKS entry checks: {sorted(found - covered)}"


def test_a_key_named_only_in_a_comment_does_not_keep_its_row(tmp_path):
    """A row stayed while the key lived on in prose alone (#3187, GATES-17)."""
    import shutil

    core = tmp_path / "core"
    shutil.copytree(CORE, core)
    with (core / "horizon.q").open("a") as fh:
        fh.write("/ `no_such_key was removed\n/\n.x:`no_such_key\n\\\n")
    page = _section_edit(
        "## Horizon job",
        lambda s: s.replace(
            "  | `procname` ", "  | `no_such_key` | no | x | y | z |\n  | `procname` ", 1
        ),
    )
    assert any("describes `no_such_key`" in p for p in gate.check(page, core))
    with (core / "horizon.q").open("a") as fh:
        fh.write(".qetl.job.horizon.example:([] no_such_key:`symbol$())\n")
    assert not any("no_such_key" in p for p in gate.check(page, core)), "a column is a mention"


def test_a_key_named_only_in_a_string_does_not_keep_its_row(tmp_path):
    """#3402: a removed key quoted in its refusal message, the usual way to retire
    one, still counted as mentioned, and its row stayed (GATES-17 incomplete)."""
    import shutil

    core = tmp_path / "core"
    shutil.copytree(CORE, core)
    with (core / "horizon.q").open("a") as fh:
        fh.write('.qetl.job.horizon.retired:"`no_such_key was removed - declare output"\n')
    page = _section_edit(
        "## Horizon job",
        lambda s: s.replace(
            "  | `procname` ", "  | `no_such_key` | no | x | y | z |\n  | `procname` ", 1
        ),
    )
    assert any("describes `no_such_key`" in p for p in gate.check(page, core))
