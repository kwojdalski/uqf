"""Where an HDB root's write lock, claim register and sym mutex are, as Python must name them.

`.qetl.io.hdb_lock` (src/etl/core/io_hdb.q) is the one definition: the root made absolute, then
normalized lexically - empty and `.` parts dropped, each `..` taking off the part before it,
symlinks kept - and `.write.lock` appended. Python needs the same paths to look at a lock a q
writer took (`--quiesced`'s pre-check, a plan's list of what sits beside the root), and a Path
that keeps a `..` looks at a lock no writer holds (#3106). So this is the same rule, in one
place, and tests/test_hdb_lock_path.py runs q over a set of spellings and holds the two equal.

Paths that go on to q are not computed here: hdb_migrate asks q to take the lock and names the
path it got back.
"""

from __future__ import annotations

import os
from pathlib import Path


def normalized(root: Path | str) -> str:
    """The root as the coordinator names a lock after it: absolute, `.`, `..` and `//` folded."""
    text = os.fspath(root)
    if not text.startswith("/"):
        text = f"{os.getcwd()}/{text}"
    kept: list[str] = []
    for part in text.split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            if kept:
                kept.pop()
            continue
        kept.append(part)
    return "/" + "/".join(kept)


def beside(root: Path | str, suffix: str) -> Path:
    """`<root>.<suffix>` as the coordinator names it: `write.lock`, `write.claims`, `write.sym`."""
    return Path(f"{normalized(root)}.{suffix}")


#: The size of the root's sym file as last recorded (`.qetl.io.domain_record`, io_hdb_claims.q).
SIZE_RECORD = "write.size"


def write_lock(root: Path | str) -> Path:
    """The root's write lock directory (`.qetl.io.hdb_lock`)."""
    return beside(root, "write.lock")


def claims_register(root: Path | str) -> Path:
    """The root's claim register (`.qetl.io.hdb_claims`)."""
    return beside(root, "write.claims")
