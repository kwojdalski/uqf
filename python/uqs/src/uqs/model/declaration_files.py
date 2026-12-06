"""Which files under a declaration directory are declarations, as q's full
load decides (`.qetl.load.dir_files`, src/etl/core/declaration_load.q): one
rule for every Python reader of src/etl's declaration directories (#3324)."""

from __future__ import annotations

from pathlib import Path


def declaration_paths(directory: Path) -> list[Path]:
    """The `.q` files under `directory` that q's full load reads, in filename
    order: `.qetl.load.dir_files`'s rule (src/etl/core/declaration_load.q).
    A name starting with "." or "#" is skipped - an editor's lock (`.#job.q`,
    a dangling link) or a hidden copy - which pathlib's `*.q` matches and q
    never loads: a lock crashed plan generation and a hidden copy made a job
    "declared by both" (#3324). Every Python reader of the declaration
    directories lists them through this, so it reads what q loads."""
    return [p for p in sorted(directory.glob("*.q")) if p.name[0] not in ".#"]
