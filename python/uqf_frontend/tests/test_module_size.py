"""The per-area modules stay within their line budget (#2168).

models.py, app.py and web/src/api.ts were split one module per area because
nearly every frontend change touched them, and two PRs in different areas
collided in one file. An area module that grows past the budget is on its
way back to being that file: split it again, by sub-area, rather than
raising the number. 400 is the uqs package's budget (test_module_split.py).

The budget is an alarm, not a wall (#3307; scripts/gates/line_budget.py has
the rule the three module-size gates share): a module that is one sub-area
may pass it with an entry in EXEMPT - a cap, the reason, the issue or PR -
whose cap ratchets down and may not be passed silently. Unrecorded growth,
a stale entry and a cap with more than SLACK lines of headroom all fail.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
PKG = REPO / "python" / "uqf_frontend" / "src" / "uqf_frontend"

#: Each directory of area modules, and the files in it held to the budget.
AREAS = {
    "models": (PKG / "models", "*.py"),
    "routes": (PKG / "routes", "*.py"),
    "api": (REPO / "web" / "src" / "api", "*.ts"),
}


def _line_budget():
    """scripts/gates/line_budget.py: the rule the three module-size gates share (#3307)."""
    path = REPO / "scripts" / "gates" / "line_budget.py"
    loaded = sys.modules.get("line_budget")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("line_budget", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["line_budget"] = module
    spec.loader.exec_module(module)
    return module


line_budget = _line_budget()
Exemption = line_budget.Exemption

#: Lines an area module may have without an entry in EXEMPT.
BUDGET = 400

#: path (from the repo root) -> the area modules allowed past BUDGET, each with
#: its cap, why it is one sub-area, and the issue or PR that recorded it.
EXEMPT: dict[str, Exemption] = {}


def _sizes() -> dict[str, int]:
    """Every area module, by its path from the repo root, and its line count."""
    sizes: dict[str, int] = {}
    for area, (directory, pattern) in sorted(AREAS.items()):
        found = sorted(directory.glob(pattern))
        assert len(found) > 3, f"{directory} ({area}) holds too few modules to mean anything"
        for p in found:
            sizes[p.relative_to(REPO).as_posix()] = len(p.read_text().splitlines())
    return sizes


def test_every_area_module_is_within_the_budget():
    found = line_budget.problems(_sizes(), BUDGET, EXEMPT, "EXEMPT in test_module_size.py")
    assert not found, "\n".join(found)


@pytest.mark.parametrize(
    "gone",
    [
        PKG / "models.py",
        REPO / "web" / "src" / "api.ts",
    ],
)
def test_the_single_file_is_not_back(gone):
    """A file beside the package of the same name would shadow it (models.py
    beside models/) or be a second home for the API's types (api.ts beside
    api/)."""
    assert not gone.exists(), f"{gone.relative_to(REPO)} is back; its area modules replaced it"
