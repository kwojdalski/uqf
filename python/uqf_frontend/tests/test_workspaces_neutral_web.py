"""The browser's list of neutral routes is workspaces.py's (#3186).

web/src/workspace.ts keeps NEUTRAL and NEUTRAL_PREFIXES so that a workspace
switch neither aborts nor re-asks a route that reads no stack - /compare
above all, which would otherwise run the same comparison again. A route made
neutral here and not there would be re-run; one neutral there and not here
would keep an answer from the wrong stack. So the two lists are held equal.
"""

from __future__ import annotations

import re
from pathlib import Path

from uqf_frontend import workspaces

WORKSPACE_TS = Path(__file__).resolve().parents[3] / "web" / "src" / "workspace.ts"


def _ts_list(name: str) -> set[str]:
    text = WORKSPACE_TS.read_text()
    match = re.search(rf"export const {name}: readonly string\[\] = \[(.*?)\];", text, re.S)
    assert match, f"{name} not found in {WORKSPACE_TS}"
    return set(re.findall(r'"([^"]*)"', match.group(1)))


def test_the_browsers_neutral_routes_are_the_servers():
    assert _ts_list("NEUTRAL") == set(workspaces.NEUTRAL)
    # written there without the leading slash isNeutral adds
    assert {f"/{p}" for p in _ts_list("NEUTRAL_PREFIXES")} == set(workspaces.NEUTRAL_PREFIXES)
