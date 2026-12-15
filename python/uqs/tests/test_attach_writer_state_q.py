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

_SCRIPT = """zone:getenv`UQS_ZONE;
if[count zone;
  / a stack rolling at 17:00 in a zone with clock changes: TorQ's tzinfo and timezone.q
  .proc.getconfigfile:{enlist `:lib/torq/config/tzinfo};
  system "l lib/torq/code/common/timezone.q";
  .eodtime.rolltimezone:`$zone;
  .eodtime.rolltimeoffset:-0D07];
if[not count zone;
  .tz.t:([] timezoneID:`GMT`GMT; gmtDateTime:1970.01.01D 2099.01.01D; adjustment:0D 0D);
  / GMT only: no adjustment, so TorQ 6's local-time getroll needs no timezone.q
  .tz.lg:{[tz;z] z};.tz.gl:{[tz;z] z}];
system "l ",getenv`UQS_EODTIME_Q;
/ a TorQ 5 stack: eodtime.q's getroll as it was before 6.0, which asks adjtime (at .z.p)
if[`5=`$getenv`UQS_FAKE_ROLL_MODEL;
  .eodtime.getroll:{[p]
    z:.eodtime.rolltimeoffset-.eodtime.adjtime[p];
    z:`timespan$(mod) . "j"$z, 1D;
    ("d"$p) + $[z <= p;z+1D;z]}];
/ a getroll that fits neither
if[`neither=`$getenv`UQS_FAKE_ROLL_MODEL; .eodtime.getroll:{[p] p+0D03}];
.proc.procname:`wdb1;.proc.proctype:`wdb;
/ a wdb started three days ago: TorQ's stored roll is the one after its start
.eodtime.nextroll:.eodtime.getroll .z.p-3D;
ws:value "\\n" sv read0 hsym `$getenv`UQS_WRITER_STATE_Q;
snap:{k:key `.eodtime; k!get each ` sv/: `.eodtime,/:k};
before:snap[];
out:ws "{}";
-1 "SNAP ",string before~snap[];
-1 "OUT ",out;
exit 0
"""


def _iso(text: str) -> datetime:
    """A q timestamp string as a datetime (to the second)."""
    return datetime.strptime(text[:19], "%Y.%m.%dD%H:%M:%S")


def _run(q_binary, tmp_path: Path, roll_model: str = "6", zone: str = "") -> tuple[dict, bool]:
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
            "UQS_ZONE": zone,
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
    snap = [line for line in run.stdout.splitlines() if line.startswith("SNAP ")]
    return json.loads(lines[0]), snap == ["SNAP 1"]


def _state(q_binary, tmp_path: Path, roll_model: str = "6", zone: str = "") -> dict:
    return _run(q_binary, tmp_path, roll_model, zone)[0]


def test_next_roll_is_the_live_roll_not_the_one_from_process_start(q_binary, tmp_path: Path):
    state = _state(q_binary, tmp_path)
    now, roll = _iso(state["now"]), _iso(state["next_roll"])
    assert now < roll <= now + timedelta(days=1), (
        "the next roll is ahead of the clock, within a day - not the stale roll the "
        f"wdb loaded with: {state}"
    )


def _model(q_binary, tmp_path: Path, fake: str, zone: str = "America/New_York"):
    from uqs.attach import writer_calendar

    state = _state(q_binary, tmp_path, fake, zone)
    return state, writer_calendar.of(state)


def test_the_roll_model_is_worked_out_from_the_stacks_own_getroll_answers(q_binary, tmp_path: Path):
    """#3551: dependency.csv says 5.2.12 on TorQ 5 and 6 alike. The writer only calls getroll
    just before its zone's clock changes; the model whose answers match is the stack's."""
    six_state, six = _model(q_binary, tmp_path / "a", "6")
    assert six_state["roll_probe_at"] and six is not None and six.roll_model == 6
    _, five = _model(q_binary, tmp_path / "b", "5")
    assert five is not None and five.roll_model == 5


def test_a_stack_without_clock_changes_is_recorded_as_torq_5(q_binary, tmp_path: Path):
    state, cal = _model(q_binary, tmp_path, "6", "")
    assert state["roll_probe_at"] == [] and cal is not None and cal.roll_model == 5


def test_a_stack_whose_getroll_fits_neither_model_is_refused(q_binary, tmp_path: Path):
    from uqs.attach import writer_calendar

    state, cal = _model(q_binary, tmp_path, "neither")
    assert cal is None
    assert "neither TorQ 5's nor TorQ 6's" in writer_calendar.probe_refusal(state)


def test_the_probe_assigns_nothing_on_the_stack(q_binary, tmp_path: Path):
    """The stack is someone else's: adjtime and every other .eodtime global is as it was after
    the report, for either kind of stack."""
    for fake in ("6", "5", "neither"):
        _, unchanged = _run(q_binary, tmp_path / fake, fake, "America/New_York")
        assert unchanged, f"writer_state changed a .eodtime global on a fake TorQ {fake} stack"
