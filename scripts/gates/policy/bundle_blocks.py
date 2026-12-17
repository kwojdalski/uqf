"""Refuse a commit that would make an operator's bundle part of the tree (#881).

`uqs runtime prepare` installs a bundle by writing a `/ BEGIN bundle <name>`
block into tracked q files (src/etl/plant_tables.q,
scripts/processes/uqs_catalog.q). The bundle's declaration,
runtime_bundles.json, is gitignored as the operator's and never this tree's,
but nothing stopped its effects being committed: after a commit they are
tree content for everyone, in every runtime's schema.

This reads what would be committed - the index, through `git grep --cached` -
so a block present only in the working tree, where prepare is allowed to
put it, does not fail a commit of other files.

The blocks are one of the three things an install writes (#926). It also
copies the bundle's job files under src/etl/, and its Python connectors under
src/etl/connectors/<bundle>/ (#1776), and records both in the ledger,
src/etl/installed_bundles.json. Neither carries a marker, so the ledger in the
working tree is what says which files are a bundle's: a commit staging the
ledger, or any file it lists, is refused too. The process overrides file is
host state and may also hold bundle rows; staging any of it is refused.

An install also regenerates derived files - src/etl/generated/plant_schema.json,
scripts/torqconfig/sort.csv - and those then describe the bundle's tables
too. They carry no marker and the ledger does not list them, so a staged line
that ADDS one of a bundle's tables is refused, in whatever file (#3188). A
bundle's tables are the ones its ledger entry records, and the ones its block
in the working tree's src/etl/plant_tables.q defines - the block is written
before the entry is finished, so an install stopped part-way is covered too.

A ledger that cannot be read is refused rather than read as empty: an empty
ledger owns nothing, and every bundle file would then pass (#3187).

Run through the pre-commit hook, or directly (`--root` names whose index):

    python3 scripts/gates/check.py bundle-blocks
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path


def staged_blocks(root: Path) -> list[str]:
    """`path:line: text` for each bundle marker in the index's q files."""
    r = subprocess.run(
        ["git", "grep", "--cached", "-n", "-E", r"^/ (BEGIN|END) bundle ", "--", "*.q"],
        cwd=root,
        capture_output=True,
        text=True,
        check=False,
    )
    # 0 = found, 1 = none; anything else is git failing, never a clean pass
    if r.returncode not in (0, 1):
        raise SystemExit(f"bundle-blocks: git grep failed: {r.stderr.strip()}")
    return [line for line in r.stdout.splitlines() if line.strip()]


#: Where an install records what it put in the tree (uqs.paths.BUNDLE_LEDGER).
LEDGER = "src/etl/installed_bundles.json"
OVERRIDES = "python/uqs/process_overrides.csv"
BUNDLE_OVERRIDES = "python/uqs/bundle_overrides.csv"


def staged_bundle_files(root: Path) -> list[str]:
    """Staged bundle files, ledger or host overrides: additions or changes."""
    r = subprocess.run(
        ["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR"],
        cwd=root,
        capture_output=True,
        text=True,
        check=False,
    )
    if r.returncode:
        raise SystemExit(f"bundle-blocks: git diff failed: {r.stderr.strip()}")
    staged = set(r.stdout.split())
    found = [f"{OVERRIDES} (host and bundle overrides)"] if OVERRIDES in staged else []
    if BUNDLE_OVERRIDES in staged:
        found.append(f"{BUNDLE_OVERRIDES} (installed bundle overrides)")
    ledger_path = root / LEDGER
    if not ledger_path.is_file():
        if LEDGER in staged:
            found.append(f"{LEDGER} (the bundle ledger)")
        return found
    ledger = _ledger(ledger_path)
    # A bundle's job files, and its connectors' copies (#1776), are both the
    # bundle's: neither may become repository content.
    owners = {
        f: name
        for name, entry in ledger.items()
        for f in [*entry.get("files", {}), *entry.get("connectors", [])]
    }
    found += [f"{f} (bundle {owners[f]})" for f in sorted(staged) if f in owners]
    found += _staged_bundle_tables(root, ledger, staged - set(owners) - {LEDGER})
    if LEDGER in staged:
        found.append(f"{LEDGER} (the bundle ledger)")
    return found


def _ledger(path: Path) -> dict[str, dict]:
    """The ledger as {bundle: entry}, or SystemExit naming why it cannot be read."""
    try:
        ledger = json.loads(path.read_text())
    except (OSError, ValueError) as exc:
        raise SystemExit(
            f"bundle-blocks: {LEDGER} cannot be read ({exc}) - fix or remove it: until "
            "then nothing tells a bundle's files apart from the tree's"
        ) from None
    if not isinstance(ledger, dict) or not all(isinstance(e, dict) for e in ledger.values()):
        raise SystemExit(
            f"bundle-blocks: {LEDGER} is not a {{bundle: entry}} object - fix or remove it"
        )
    return ledger


#: The q file whose bundle blocks define a bundle's tables (uqs.stack.bundles.TABLES_FILE).
TABLES_FILE = "src/etl/plant_tables.q"
_BLOCK = re.compile(r"^/ BEGIN bundle (\S+)\s*$(.*?)^/ END bundle \1\s*$", re.M | re.S)
#: A name a block defines, bare or as `.qetl.plant.<name>` - the form plant_tables.q
#: declares its tables in, which the bare-only pattern never read (GATES-12).
_DEFINED = re.compile(r"^(?:\.qetl\.plant\.)?([A-Za-z]\w*)\s*:", re.M)


def _block_tables(root: Path) -> dict[str, str]:
    """{table: bundle} for each name a bundle block in the working tree's
    TABLES_FILE defines."""
    path = root / TABLES_FILE
    text = path.read_text() if path.is_file() else ""
    return {t: m.group(1) for m in _BLOCK.finditer(text) for t in _DEFINED.findall(m.group(2))}


def _staged_bundle_tables(root: Path, ledger: dict[str, dict], staged: set[str]) -> list[str]:
    """`path:line (bundle b's table t)` for each staged line that adds a table
    the ledger records for a bundle - a derived file regenerated with the
    bundle installed."""
    tables = {t: name for name, entry in ledger.items() for t in entry.get("tables", [])}
    tables |= _block_tables(root)
    if not tables or not staged:
        return []
    r = subprocess.run(
        [
            "git",
            "diff",
            "--cached",
            "-U0",
            "--no-color",
            "--src-prefix=a/",
            "--dst-prefix=b/",
            "--",
            *sorted(staged),
        ],
        cwd=root,
        capture_output=True,
        text=True,
        check=False,
    )
    if r.returncode:
        raise SystemExit(f"bundle-blocks: git diff failed: {r.stderr.strip()}")
    word = re.compile(r"(?<![\w.])(" + "|".join(map(re.escape, sorted(tables))) + r")(?![\w])")
    found: list[str] = []
    path, line = "", 0
    for text in r.stdout.splitlines():
        if text.startswith("+++ "):
            path = text[6:] if text.startswith("+++ b/") else ""
        elif hunk := re.match(r"@@ -\S+ \+(\d+)", text):
            line = int(hunk.group(1))
        elif text.startswith("+") and path:
            for t in dict.fromkeys(word.findall(text[1:])):
                found.append(f"{path}:{line} (bundle {tables[t]}'s table {t})")
            line += 1
    return found


def run(root: Path) -> int:
    """Refuse what `root`'s index would commit; the exit status. Each kind of
    finding carries its own advice, so the rule reports them itself: on
    stderr, with the one-line pass on stdout."""
    found = staged_blocks(root)
    files = staged_bundle_files(root)
    if not found and not files:
        print("bundle-blocks: no bundle blocks or bundle files staged")
        return 0
    if files:
        print(
            "bundle-blocks: staged files contain host or installed bundle state "
            "that must not become repository content:\n",
            file=sys.stderr,
        )
        for line in files:
            print(f"  {line}", file=sys.stderr)
        print(
            "\nUnstage them (git restore --staged <path>), or remove the bundle first "
            "(uqs job remove).\n",
            file=sys.stderr,
        )
    if not found:
        return 1
    print(
        "bundle-blocks: tracked q files carry bundle blocks - an operator's\n"
        "installed bundle, which `uqs runtime prepare` writes into the working tree\n"
        "and which must not become tree content:\n",
        file=sys.stderr,
    )
    for line in found:
        print(f"  {line}", file=sys.stderr)
    print(
        "\nUnstage those hunks (the blocks stay in your working tree), or restore the\n"
        "file from git (`git restore <file>`): there is no command that uninstalls a bundle.",
        file=sys.stderr,
    )
    return 1
