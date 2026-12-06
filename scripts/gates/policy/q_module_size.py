"""Hold every q module under src/ to a line budget (#970, #3307).

Python has this in python/uqs/tests/test_module_split.py (400 lines); q had
nothing, so `source_contract.q` grew to 1,640 lines and eleven concerns with no
prompt to split it. A q module also cannot be reviewed in one read past a few
hundred lines, and a namespace may span files (`.qetl.source` now does), so
there is usually somewhere to split to.

The budget is an alarm, not a wall (scripts/gates/line_budget.py has the rule
the three module-size gates share): a file over LIMIT fails unless EXEMPT
records it with a cap, the reason it is one responsibility, and the issue or
PR; an exempt file may not pass its cap, a cap more than SLACK lines above
its file must be lowered, and an entry for a file now within LIMIT (or gone)
must be removed. Split along a concern first; record an exemption only where
a split would cut one responsibility in two.

Generated files are not held to it: they are rewritten, never edited.

    python3 scripts/gates/check.py q-module-size
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path


def _load_line_budget():
    """scripts/gates/line_budget.py: the rule the module-size gates share (#3307)."""
    path = Path(__file__).resolve().parents[1] / "line_budget.py"
    loaded = sys.modules.get("line_budget")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("line_budget", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["line_budget"] = module
    spec.loader.exec_module(module)
    return module


line_budget = _load_line_budget()
Exemption = line_budget.Exemption

#: Lines a q module may have without an entry in EXEMPT.
LIMIT = 800

#: path (from the repo root) -> the q modules allowed past LIMIT, each with
#: its cap, why it is one piece, and the issue or PR that recorded it.
EXEMPT: dict[str, Exemption] = {
    "src/etl/core/bounded_worker.q": Exemption(
        1524,
        "the bounded-worker lifecycle (define, plan, run, retry, cleanup) in one namespace; "
        "the next split after source_contract.q, not yet done",
        "#970",
    ),
}

#: Directories whose files are written by a generator, not edited.
GENERATED = ("src/etl/generated/",)


def line_count(path: Path) -> int:
    return len(path.read_text().splitlines())


def problems(root: Path) -> list[str]:
    """Every breach of the budget under `root`/src, one message each."""
    sizes = {
        path.relative_to(root).as_posix(): line_count(path)
        for path in sorted((root / "src").rglob("*.q"))
        if not path.relative_to(root).as_posix().startswith(GENERATED)
    }
    return line_budget.problems(
        sizes, LIMIT, EXEMPT, "EXEMPT in scripts/gates/policy/q_module_size.py"
    )
