"""writer_state.q against TorQ's own eodtime.q (#3315).

The lambda is the exact text `uqs` sends (remote.source), run in one q that loads
the vendored lib/torq/code/common/eodtime.q over a stubbed timezone table, the way
a wdb or rdb loads it. No stack and no process of the stack: one q, run and gone.

TorQ sets `.eodtime.nextroll` once, when eodtime.q loads, and only tickerplants
advance it. A wdb or rdb that has run through an end of day still holds the roll
from its start: reporting that made every attached write read as overdue.
"""

from __future__ import annotations

import json
import subprocess
from datetime import datetime, timedelta
from pathlib import Path

from uqs.attach.remote import source
from uqs.paths import repo_root

EODTIME_Q = repo_root() / "lib" / "torq" / "code" / "common" / "eodtime.q"

_SCRIPT = """.tz.t:([] timezoneID:`GMT`GMT; gmtDateTime:1970.01.01D 2099.01.01D; adjustment:0D 0D);
/ GMT only: no adjustment, so TorQ 6's local-time getroll needs no timezone.q
.tz.lg:{[tz;z] z};.tz.gl:{[tz;z] z};
system "l ",getenv`UQS_EODTIME_Q;
/ a TorQ 5 stack: eodtime.q's getroll as it was before 6.0, which asks adjtime and has no .tz.lg
if[`5=`$getenv`UQS_FAKE_ROLL_MODEL;
  .eodtime.getroll:{[p]
    z:.eodtime.rolltimeoffset-.eodtime.adjtime[p];
    z:`timespan$(mod) . "j"$z, 1D;
    ("d"$p) + $[z <= p;z+1D;z]}];
.proc.procname:`wdb1;.proc.proctype:`wdb;
/ a wdb started three days ago: TorQ's stored roll is the one after its start
.eodtime.nextroll:.eodtime.getroll .z.p-3D;
ws:value "\\n" sv read0 hsym `$getenv`UQS_WRITER_STATE_Q;
-1 "OUT ",ws "{}";
exit 0
"""


def _iso(text: str) -> datetime:
    """A q timestamp string as a datetime (to the second)."""
    return datetime.strptime(text[:19], "%Y.%m.%dD%H:%M:%S")


def _state(q_binary, tmp_path: Path, roll_model: str = "6") -> dict:
    q, env = q_binary
    tmp_path.mkdir(exist_ok=True)
    (tmp_path / "writer_state.q").write_text(source("writer_state") + "\n")
    script = tmp_path / "run.q"
    script.write_text(_SCRIPT)
    run = subprocess.run(
        [q, str(script), "-q"],
        env={
            **env,
            "UQS_EODTIME_Q": str(EODTIME_Q),
            "UQS_FAKE_ROLL_MODEL": roll_model,
            "UQS_WRITER_STATE_Q": str(tmp_path / "writer_state.q"),
        },
        cwd=repo_root(),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    lines = [line[4:] for line in run.stdout.splitlines() if line.startswith("OUT ")]
    assert lines, f"q printed nothing:\n{run.stdout}\n{run.stderr}"
    return json.loads(lines[0])


def test_next_roll_is_the_live_roll_not_the_one_from_process_start(q_binary, tmp_path: Path):
    state = _state(q_binary, tmp_path)
    now, roll = _iso(state["now"]), _iso(state["next_roll"])
    assert now < roll <= now + timedelta(days=1), (
        "the next roll is ahead of the clock, within a day - not the stale roll the "
        f"wdb loaded with: {state}"
    )


def test_the_roll_model_is_read_from_the_stacks_own_getroll(q_binary, tmp_path: Path):
    """#3551: dependency.csv says 5.2.12 on TorQ 5 and 6 alike, so the stack's getroll is asked:
    the vendored one (TorQ 6, local time through .tz.lg) answers 6, TorQ 5's text answers 5."""
    assert _state(q_binary, tmp_path / "a", "6")["roll_model"] == "6"
    assert _state(q_binary, tmp_path / "b", "5")["roll_model"] == "5"
