"""The end-of-day fence, asked of q, for `uqs data replay` (#2196).

See stack/replay.py: only a day end of day has handed over may be replayed. The
rule is the ETL's (`.qetl.io.require_handed_over`, src/etl/core/io_hdb_eod.q),
run in a q of its own so there is one implementation of it.
"""

from __future__ import annotations

import subprocess
import tempfile
from collections.abc import Mapping
from pathlib import Path

from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, repo_root

#: The environment the fence's q is found on and run with: the runtime's, from
#: stack/env.with_interpreter; None is this process's own.
Env = Mapping[str, str] | None

#: Seconds the fence's own q is given to answer.
FENCE_TIMEOUT_S = 60

#: The q that asks the ETL's own HDB fence (src/etl/core/io_hdb_eod.q), the one
#: rule backfills write under, rather than restating it. Inputs come as
#: command-line words (.z.x: mode, hdb, wdb or `none`, dates), never in the
#: script text, so a path cannot become q. The fence is loaded by its path
#: relative to the repository root, the q's working directory: `\l` splits at
#: a space, so an absolute path in a checkout such as "my checkout" was not
#: loaded at all (STACKB-17, #3063). io_hdb_scoped.q first: the fence's day is the
#: plant's, which a scoped root's calendar decides (#3516).
_FENCE_Q = r"""
\l src/etl/core/io_hdb_scoped.q
\l src/etl/core/io_hdb_eod.q
r:hsym `$.z.x 1;
w:.z.x 2;
if[not w~"none"; .qetl.io.watch_eod[r;hsym `$w]];
d:"D"$" " vs .z.x 3;
/ a day whose end the WDB did not see: no end of day will move it, and the replay is what writes it
left:.qetl.io.left_over[r;d]; d:d except left;
if[(.z.x 0)~"require"; if[0=count d; -1 "OK "; exit 0];
  -1 .[{.qetl.io.require_handed_over[x;`replay;y];"OK "};(r;d);{"ERR ",x}]; exit 0];
-1 "OK ",{" " sv string x} left,.qetl.io.handed_over[r;d];
exit 0
"""


def _ask_fence(
    mode: str, dates: list[str], hdb_dir: Path, wdb_dir: Path | None, env: Env = None
) -> str:
    """Run the fence in a q of its own - the runtime's (`env`, stack/env.with_interpreter),
    not the shell's (STACK2-10) - and return the text after its `OK `, or a refusal."""
    q = q_interpreter(env)
    if q is None:
        raise UqsError("no q interpreter to ask the end-of-day fence - set QCMD")
    with tempfile.TemporaryDirectory() as tmp:
        script = Path(tmp) / "fence.q"
        script.write_text(_FENCE_Q)
        try:
            done = subprocess.run(
                [
                    str(q),
                    str(script),
                    "-q",
                    mode,
                    f":{hdb_dir}",
                    str(wdb_dir or "none"),
                    " ".join(dates),
                ],
                cwd=repo_root(),
                capture_output=True,
                text=True,
                errors="replace",  # q may print bytes that are not UTF-8
                stdin=subprocess.DEVNULL,
                timeout=FENCE_TIMEOUT_S,
                env=None if env is None else dict(env),
            )
        except subprocess.TimeoutExpired:
            # a slow q is a refusal by name, not a traceback (STACKB-19)
            raise UqsError(
                f"the end-of-day fence did not answer within {FENCE_TIMEOUT_S}s - "
                "nothing was replayed; run it again once the machine is less busy"
            ) from None
    lines = [ln for ln in done.stdout.splitlines() if ln.startswith(("OK ", "ERR "))]
    if not lines:
        raise UqsError(
            f"the end-of-day fence did not answer: {(done.stdout + done.stderr).strip()}"
        )
    return lines[-1]


def replayable_days(
    dates: list[str], hdb_dir: Path, wdb_dir: Path | None, env: Env = None
) -> frozenset[str]:
    """Which of these `YYYY.MM.DD` days end of day has handed over to the HDB."""
    if not dates:
        return frozenset()
    answer = _ask_fence("handed", dates, hdb_dir, wdb_dir, env)
    if not answer.startswith("OK "):
        raise UqsError(f"the end-of-day fence failed: {answer}")
    return frozenset(answer[3:].split())


def require_handed_over(date: str, hdb_dir: Path, wdb_dir: Path | None, env: Env = None) -> None:
    """Refuse a day end of day has not handed over, with the fence's own error.

    @throws UqsError naming the day, as `.qetl.io.require_handed_over` does
    """
    answer = _ask_fence("require", [date], hdb_dir, wdb_dir, env)
    if answer.startswith("ERR "):
        raise UqsError(answer[4:])
