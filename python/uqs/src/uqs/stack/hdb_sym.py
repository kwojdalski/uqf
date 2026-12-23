"""Running scripts/hdb/sym.q, behind `uqs data sym check` and `uqs data sym compact` (#3494).

Every decision about the domains is the script's; this runs it on this machine with
this runtime's q and reads the one JSON document it prints.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path
from typing import Any

from uqs.interpreter import q_command, q_interpreter
from uqs.paths import UqsError, UqsPaths
from uqs.stack.env import with_interpreter

SCRIPT = Path("hdb") / "sym.q"
#: Seconds a run may take: a compaction rewrites every enumerated column of every partition.
TIMEOUT_S = 6 * 3600


def args(
    hdb: str,
    *,
    compact: bool,
    apply: bool,
    wdb: str | None = None,
    no_wdb: bool = False,
    planned: str | None = None,
) -> list[str]:
    """The script's command line after its path; -json always, the document this reads.

    `wdb` names the WDB save directory the compaction must find empty, `no_wdb` says
    there is none; neither and the script refuses to compact, for it cannot see what a
    running WDB holds (sym.q, THE WDB). `planned` is the plan the caller confirmed."""
    return [
        "-hdb",
        hdb,
        *(["-wdb", wdb] if wdb else []),
        *(["-no_wdb"] if no_wdb else []),
        *(["-compact"] if compact else []),
        *(["-apply"] if apply else []),
        *(["-planned", planned] if planned else []),
        "-json",
        "-q",
    ]


def planned_spec(plan: dict[str, Any]) -> str:
    """A plan as sym.q's -planned reads it: `interrupted`, or each step as
    domain:entries:after:columns - the plan the operator was shown and confirmed."""
    if plan.get("status") == "interrupted":
        return "interrupted"
    steps = plan.get("steps") or []
    if not steps:
        return "nothing"
    return ",".join(
        f"{s['domain']}:{int(s['entries'])}:{int(s['after'])}:{int(s['columns'])}" for s in steps
    )


def parse(result: subprocess.CompletedProcess[str]) -> dict[str, Any]:
    """The script's JSON document, with its exit code as `exit_code` and `ok` (as every --json
    document has it) - or a refusal saying what it printed instead."""
    lines = [line for line in (result.stdout or "").splitlines() if line.startswith("{")]
    if not lines:
        said = " | ".join(((result.stderr or "") + (result.stdout or "")).strip().splitlines()[-5:])
        raise UqsError(
            f"hdb/sym.q printed no report (exit {result.returncode}): {said or 'nothing'}"
        )
    try:
        doc = json.loads(lines[-1])
    except ValueError:
        raise UqsError("hdb/sym.q printed something other than JSON") from None
    ok = result.returncode == 0
    out = {"ok": ok, **doc, "exit_code": result.returncode}
    if not ok:
        said = doc.get("refused") or doc.get("failed") or "; ".join(doc.get("problems") or [])
        out["error"] = said or f"hdb/sym.q exited {result.returncode}"
    return out


def run(
    paths: UqsPaths,
    hdb: str,
    *,
    compact: bool,
    apply: bool,
    wdb: str | None = None,
    no_wdb: bool = False,
    planned: str | None = None,
) -> dict[str, Any]:
    """Run the script over `hdb` on this machine: a check, a plan, or the compaction."""
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError(f"no q interpreter ({q_command(env)!r} is not runnable) - set QCMD")
    try:
        result = subprocess.run(
            [
                str(q),
                str(paths.scripts_dir / SCRIPT),
                *args(hdb, compact=compact, apply=apply, wdb=wdb, no_wdb=no_wdb, planned=planned),
            ],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",
            check=False,
            cwd=paths.repo_root,
            env=env,
            timeout=TIMEOUT_S,
        )
    except subprocess.TimeoutExpired:
        raise UqsError(f"hdb/sym.q did not finish within {TIMEOUT_S}s") from None
    return parse(result)
