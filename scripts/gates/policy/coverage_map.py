"""Every public q function is in the coverage map, the baseline or the list of known gaps (#3155).

tests/q/coverage_map.txt says which suite files enter each function, and the
push-time coverage hook reads it to pick, for each function a change reaches,
a suite that enters it (scripts/dev/q_test_impact.py, #1719). A function the
map does not list gets no such suite: a subset run that happens not to enter it
hands its verdict to a whole run, and nothing says the map was the reason. On
2026-12-04 the map left out 715 of the 2284 functions of the contract surface,
sixteen core files entirely, and nothing reported it.

The surface is docs/reference/surfaces/current/functions.csv, which
`scripts/generate/contract_surface.py export` writes and its own gate holds
current. A `projection` row (a handler bound to a shared function, kind
104h) is not judged here: it has no body of its own for the coverage run to
enter, and the function it projects is a surface row of its own. Each of its
functions must be:

* in the coverage map, as `module<TAB>function<TAB>suite files` - a whole
  run with `q tests/q/run_coverage.q -map tests/q/coverage_map.txt` writes
  it; for one new function, the line can be written by hand naming the suite
  file that enters it; or
* in tests/q/coverage_baseline.txt, which lists the functions the suite never
  enters on purpose; or
* in GAPS_FILE, the functions unmapped when this gate arrived. It only
  shrinks: a listed function that is now mapped, baselined or gone fails
  until its line is removed, so the list cannot outlive the gap; and the list
  may hold no more than GAPS_CEILING functions, which must come down with it.
  The stale-line checks alone let a NEW function be added to the list and
  pass (#3188): the ceiling is what makes adding one fail.

    python3 scripts/gates/check.py coverage-map
"""

from __future__ import annotations

import csv
from pathlib import Path

SURFACE = "docs/reference/surfaces/current/functions.csv"
MAP_FILE = "tests/q/coverage_map.txt"
BASELINE_FILE = "tests/q/coverage_baseline.txt"
GAPS_FILE = "tests/q/coverage_map_gaps.txt"

#: How many functions GAPS_FILE may list: the count today. Only ratchets down -
#: a shorter list must lower it, so the room a fix frees cannot take a new gap.
GAPS_CEILING = 715


def surface_functions(root: Path) -> set[str]:
    """Every function of the contract surface, fully qualified."""
    with (root / SURFACE).open(newline="") as fh:
        return {
            f".{r['namespace']}.{r['name']}" for r in csv.DictReader(fh) if r["kind"] == "function"
        }


def _names(path: Path, column: int = 0, sep: str | None = None) -> set[str]:
    """One name per line from `path`, skipping blanks and `#` comments; empty when absent."""
    if not path.exists():
        return set()
    out = set()
    for line in path.read_text().splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split(sep)
        if len(parts) > column:
            out.add(parts[column].strip())
    return out


def mapped(root: Path) -> set[str]:
    """The functions tests/q/coverage_map.txt lists."""
    return _names(root / MAP_FILE, column=1, sep="\t")


def baselined(root: Path) -> set[str]:
    """The functions tests/q/coverage_baseline.txt lists."""
    return _names(root / BASELINE_FILE)


def gaps(root: Path) -> set[str]:
    """The functions GAPS_FILE lists."""
    return _names(root / GAPS_FILE)


def problems(root: Path, ceiling: int = GAPS_CEILING) -> list[str]:
    """Every surface function nowhere, every stale gap, and a gap list off its
    ceiling, one message each."""
    surface = surface_functions(root)
    known = mapped(root) | baselined(root)
    listed = gaps(root)
    out = [
        f"{fn}: a public q function the coverage map does not list - add "
        f"`<module>\\t{fn}\\t<suite files that enter it>` to {MAP_FILE}, or rewrite the map "
        f"with `q tests/q/run_coverage.q -map {MAP_FILE}`"
        for fn in sorted(surface - known - listed)
    ]
    for fn in sorted(listed & known):
        out.append(
            f"{GAPS_FILE}: {fn} is in the coverage map or the baseline now - remove its line"
        )
    for fn in sorted(listed - surface):
        out.append(f"{GAPS_FILE}: {fn} is no longer a public function - remove its line")
    if len(listed) > ceiling:
        out.append(
            f"{GAPS_FILE}: lists {len(listed)} functions, over GAPS_CEILING={ceiling} - it only "
            "shrinks; map a new function instead of listing it"
        )
    elif len(listed) < ceiling:
        out.append(
            f"{GAPS_FILE}: lists {len(listed)} functions, under GAPS_CEILING={ceiling} - lower "
            f"GAPS_CEILING in scripts/gates/policy/coverage_map.py to {len(listed)}"
        )
    return out
