"""What a killed uqf write left in an HDB root's staging area, put right before a command that
would make it undecidable: a replay (stack/replay.py), a migration (stack/hdb_migrate.py)."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

from uqs.logger import get_logger
from uqs.paths import UqsError, UqsPaths
from uqs.qsaid import said as q_said

log = get_logger()

SETTLE_SCRIPT = Path("hdb") / "settle.q"


def settle_staging(paths: UqsPaths, q: Path, env: dict[str, str], hdb: Path) -> None:
    """Put back what a killed write left in `hdb`'s staging area, under the hold this process has
    on the root (scripts/hdb/settle.q says why)."""
    done = subprocess.run(  # noqa: S603 - argv, never a shell
        [str(q), str(paths.scripts_dir / SETTLE_SCRIPT), str(hdb.absolute()), str(os.getpid())],
        cwd=paths.repo_root, env=env, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, errors="replace", check=False,
    )  # fmt: skip
    said = [ln for ln in done.stdout.split("\n") if ln.startswith("SETTLED|")]
    if done.returncode != 0 or not said:
        raise UqsError(
            f"what a killed write left in {hdb}.staging could not be put back, so nothing was "
            f"changed: {q_said(done.stderr or done.stdout)}"
        )
    for line in filter(None, done.stderr.split("\n")):
        log.warning("{}", line)
    if (n := said[-1].split("|", 1)[1]) != "0":
        log.warning(
            "put back {} table(s) a killed write left in {}.staging. A date it had to make again "
            "for one lacks the other tables until `uqs data check --apply`, or the next backfill",
            n, hdb,
        )  # fmt: skip
