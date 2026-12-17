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
  until its line is removed, so the list cannot outlive the gap; and every
  name on it must be in GAPS_SNAPSHOT, the names it held when the gate
  arrived, which must shrink with it. The stale-line checks alone let a NEW
  function be added to the list and pass (#3188); a ceiling on its LENGTH let
  one be swapped in for a gap a fix removed in the same change (GATES3-4).
  Holding the NAMES is what makes adding one fail.

A map line counts only when it names suites: an empty suite column, or a
suite file that is not under tests/q, maps the function to nothing the
push-time hook can run, so it fails (GATES3-3). So does a line naming a
function no q file under DEFINITION_ROOTS defines at all: the map lists
private helpers on purpose, so being off the surface is no fault, but a
function nothing defines was renamed or removed and its line is stale
(#3376). A definition is a line assigning the whole name, or the short name
under the `\\d` context that completes it, or a backtick name passed to `set`;
a name the surface lists counts too, since the surface is read off the loaded
tree and holds the names a framework installs at load (each job's `now`).

    python3 scripts/gates/check.py coverage-map
"""

from __future__ import annotations

import csv
import importlib.util
import re
import sys
from pathlib import Path


def _load_q_source():
    """scripts/gates/q_source.py: the q comment model every rule shares (#3187)."""
    path = Path(__file__).resolve().parents[1] / "q_source.py"
    loaded = sys.modules.get("q_source")
    if loaded is not None and Path(getattr(loaded, "__file__", "") or "").resolve() == path:
        return loaded
    spec = importlib.util.spec_from_file_location("q_source", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules["q_source"] = module
    spec.loader.exec_module(module)
    return module


q_source = _load_q_source()

SURFACE = "docs/reference/surfaces/current/functions.csv"
MAP_FILE = "tests/q/coverage_map.txt"
BASELINE_FILE = "tests/q/coverage_baseline.txt"
GAPS_FILE = "tests/q/coverage_map_gaps.txt"

#: The names GAPS_FILE may list: the gaps recorded when the gate arrived. Only
#: shrinks - a name off GAPS_FILE must leave it too, so the room a fix frees
#: cannot take a new gap, under the same count or any other.
GAPS_SNAPSHOT = "scripts/gates/policy/coverage_map_gaps_snapshot.txt"

#: Where a map line's suite files live.
SUITES_DIR = "tests/q"

#: The trees whose q files define the functions the map lists.
DEFINITION_ROOTS = ("src", "scripts")

_CONTEXT = re.compile(r"\\d\s+(\S+)")
_ASSIGN = re.compile(r"\s*([.A-Za-z][\w.]*)\s*:")
_SET = re.compile(r"`(\.[\w.]+)\s+set\b")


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


def unrunnable(root: Path) -> list[str]:
    """One message per map line whose suite column names no suite, or a suite
    file that is not under SUITES_DIR (GATES3-3)."""
    path = root / MAP_FILE
    if not path.exists():
        return []
    out = []
    for n, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        fn = parts[1].strip() if len(parts) > 1 else parts[0].strip()
        suites = [s.strip() for s in parts[2].split(",")] if len(parts) > 2 else []
        suites = [s for s in suites if s]
        if not suites:
            out.append(
                f"{MAP_FILE}:{n}: {fn} names no suite file - the push-time hook has nothing "
                "to run for it; name the suite file that enters it"
            )
            continue
        for suite in suites:
            runnable = suite.startswith("test_") and suite.endswith(".q")
            if not (runnable and (root / SUITES_DIR / suite).is_file()):
                out.append(
                    f"{MAP_FILE}:{n}: {fn} names {suite}, which is not a test_*.q file under "
                    f"{SUITES_DIR} - name the suite file that enters it"
                )
    return out


def defined(root: Path) -> set[str]:
    """Every name a q file under DEFINITION_ROOTS assigns, fully qualified: a
    dotted name as written, a bare one under the `\\d` context in force."""
    out: set[str] = set()
    for top in DEFINITION_ROOTS:
        for path in sorted((root / top).rglob("*.q")):
            ctx = ""
            # comments (a block one too) are not code, and a string's inside is not a name (D07)
            text = path.read_text(errors="replace")
            for line in q_source.code_lines(text, blank_strings=True):
                if m := _CONTEXT.match(line):
                    ctx = "" if m.group(1) == "." else m.group(1)
                    continue
                out.update(_SET.findall(line))
                if m := _ASSIGN.match(line):
                    name = m.group(1)
                    if not name.startswith(".") and line[:1] in (" ", "\t"):
                        continue  # an indented bare name is a local of a lambda, no function
                    out.add(name if name.startswith(".") or not ctx else f"{ctx}.{name}")
    return out


def undefined(root: Path) -> list[str]:
    """One message per map line naming a function no q file defines (#3376)."""
    path = root / MAP_FILE
    if not path.exists():
        return []
    known = defined(root) | surface_functions(root)
    out = []
    for n, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        fn = parts[1].strip() if len(parts) > 1 else parts[0].strip()
        if fn not in known:
            out.append(
                f"{MAP_FILE}:{n}: {fn} is defined by no q file under "
                f"{', '.join(DEFINITION_ROOTS)} - it was renamed or removed; remove its line"
            )
    return out


def baselined(root: Path) -> set[str]:
    """The functions tests/q/coverage_baseline.txt lists."""
    return _names(root / BASELINE_FILE)


def gaps(root: Path) -> set[str]:
    """The functions GAPS_FILE lists."""
    return _names(root / GAPS_FILE)


def snapshot(root: Path) -> set[str]:
    """The names GAPS_SNAPSHOT records."""
    return _names(root / GAPS_SNAPSHOT)


def problems(root: Path) -> list[str]:
    """Every surface function nowhere, every map line naming no runnable suite
    or an undefined function, every stale gap, and every gap off its snapshot,
    one message each."""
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
    recorded = snapshot(root)
    for fn in sorted(listed - recorded):
        out.append(
            f"{GAPS_FILE}: {fn} was not a gap when the list was recorded ({GAPS_SNAPSHOT}) - "
            "it only shrinks; map a new function instead of listing it"
        )
    for fn in sorted(recorded - listed):
        out.append(f"{GAPS_SNAPSHOT}: {fn} is off {GAPS_FILE} now - remove its line")
    out.extend(unrunnable(root))
    out.extend(undefined(root))
    return out
