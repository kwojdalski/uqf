"""Running scripts/hdb/locks.q, behind `uqs data locks`.

The staleness rule and the race-safe removal are the coordinator's, in q
(.qetl.job.bounded.state); this runs the script on this machine with this
runtime's q and reads the one JSON document it prints.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path
from typing import Any

from uqs.interpreter import q_command, q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack.env import with_interpreter

SCRIPT = Path("hdb") / "locks.q"


def run(paths: UqsPaths, hdb: str, *, free: bool) -> dict[str, Any]:
    """The root's lock register as one document; `free` also removes the stale entries.

    The document's `exit_code` is the script's: 1 when entries remain after a free."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError(f"no q interpreter ({q_command(env)!r} is not runnable) - set QCMD")
    result = subprocess.run(
        [str(q), str(paths.scripts_dir / SCRIPT), "-hdb", hdb, *(["-break"] if free else []), "-q"],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        errors="replace",
        check=False,
        cwd=paths.repo_root,
        env=env,
        timeout=300,
    )
    lines = [line for line in (result.stdout or "").splitlines() if line.startswith("{")]
    if not lines:
        said = " | ".join(((result.stderr or "") + (result.stdout or "")).strip().splitlines()[-5:])
        raise UqsError(
            f"hdb/locks.q printed no report (exit {result.returncode}): {said or 'nothing'}"
        )
    doc = json.loads(lines[-1])
    if doc.get("ok") is False:
        raise UqsError(doc.get("error") or "hdb/locks.q refused")
    return {**doc, "exit_code": result.returncode}
