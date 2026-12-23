"""The HDB partitions that are not in their declared sort order (#2288).

`uqs data check` reports what is missing from the partitions q finds
(stack/hdb_layout.py) and which columns are stored as another type
(stack/hdb_types.py). A table that declares a sort rule - market_data is stored
sorted by sym, venue, source_time with p# on sym, so a markout's as-of join
binary-searches the memory-mapped columns instead of copying them - has a third
way to be wrong: its rows are in another order, or lack the attribute, or its
row numbers (`rid`) do not hold each row's position. Only q can read the
columns, so scripts/hdb/sort_order.q does that part, in exactly those
partitions, against the plant's own declarations.

Dry: it reads and reports. The migration that fixes what it finds is
scripts/hdb/fill.q's, run by `uqs data check --apply`, after
asking.
"""

from __future__ import annotations

import subprocess
import tempfile
from collections.abc import Mapping
from pathlib import Path

from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack.env import with_interpreter

SORT_SCRIPT = Path("hdb") / "sort_order.q"
DONE = "DONE"
PREFIX = "unsorted|"
STAMP_PREFIX = "stamp|"


def unsorted(
    paths: UqsPaths, hdb_root: Path, partitions: Mapping[str, Path]
) -> list[dict[str, str]] | None:
    """Every table directory of `partitions` ({name: its directory}, as
    hdb_layout.inspect found them) that is not in the order its table declares:
    {"partition", "table", "why"}. None when there is no q to ask. Refused when
    the check does not finish."""
    found = sort_findings(paths, hdb_root, partitions)
    return None if found is None else found[0]


def sort_findings(
    paths: UqsPaths, hdb_root: Path, partitions: Mapping[str, Path]
) -> tuple[list[dict[str, str]], list[dict[str, str | int]]] | None:
    """One pass of the q check: (unsorted, stamp_order). `unsorted` is as
    `unsorted` returns it. `stamp_order` is a REPORT, never a finding (#3006):
    for each partition of a table sorted sym, venue, time (crypto_book), how its
    source_time runs within each (sym, venue) - {"partition", "table", "checked",
    "backwards", "null_pairs"}, the pairs judged, the ones that go backwards, and
    the ones with a null source_time (Binance's, never judged). None when there is
    no q to ask. Refused when the check does not finish."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        return None
    name_of = {str(d): name for name, d in partitions.items()}
    with tempfile.TemporaryDirectory() as tmp:
        listed = Path(tmp) / "partitions.txt"
        listed.write_text("".join(f"{d}\n" for d in name_of))
        try:
            r = subprocess.run(
                [str(q), str(paths.scripts_dir / SORT_SCRIPT), str(hdb_root), str(listed)],
                capture_output=True,
                text=True,
                errors="replace",
                check=False,
                cwd=paths.repo_root,
                env=env,
                stdin=subprocess.DEVNULL,
                timeout=3600,
            )
        except subprocess.TimeoutExpired:
            # A refusal naming the check, not a traceback (#3398).
            raise UqsError(f"{SORT_SCRIPT} did not finish within 3600s") from None
    lines = r.stdout.splitlines()
    if DONE not in lines:
        said = (r.stderr or r.stdout).strip().splitlines()[-3:]
        raise UqsError(f"the HDB sort-order check did not finish: {' '.join(said)}")
    found = []
    stamps: list[dict[str, str | int]] = []
    for line in lines:
        if line.startswith(PREFIX):
            # from the right: a directory may hold a `|`, a q name and the reason never do
            d, table, why = line.removeprefix(PREFIX).rsplit("|", 2)
            found.append({"partition": name_of.get(d, d), "table": table, "why": why})
        elif line.startswith(STAMP_PREFIX):
            d, table, checked, backwards, null_pairs = line.removeprefix(STAMP_PREFIX).rsplit(
                "|", 4
            )
            stamps.append({
                "partition": name_of.get(d, d),
                "table": table,
                "checked": int(checked),
                "backwards": int(backwards),
                "null_pairs": int(null_pairs),
            })  # fmt: skip
    return found, stamps
