"""q's stale-lock rule and Python's process_gone, over one table (#2652).

q decides whether a lock's holder is gone in
`.qetl.job.bounded.state.lock_is_stale`; Python's readers decide whether a
status file's writer is gone in `uqs.liveness.process_gone`. They had
diverged: #2497 taught q that a holder naming a live pid, recorded before
that live process started, is a dead predecessor whose number was recycled -
the usual case after a container restart, where the worker is pid 1 again -
and Python went on reading that predecessor as alive.

The two rules look from different places. q's live process is the one
asking, so it compares the record with its own start (`loaded_at`); a Python
reader is never the recorded process, so it compares the record with the
start of whatever process now has the number (`ps -o lstart`). q reads that
too when the live pid is another process's (#2692): a sibling or a shell
given a dead holder's number. The table below makes them meet: q writes
each lock owner and judges it, and while that q is still running - so "this
pid, alive" is true for both - Python reads the same owner files and judges
them too.

The pid space beside the host (#2986) is a dimension too: an owner recording
none (an older version, or macOS) is judged by host alone, one recording this
machine's like any other, and one recording another's by its time alone -
gone when written before this pid space's pid 1 began (a reboot, a container
restart), live otherwise. Both
sides are given the same fixed pid space for this machine, so the table reads
the same on macOS, which has no /proc to read a real one from.

So is the start the owner recorded of its own process (`proc_start`), and the
whole table is put to both rules in two worlds. `linux` has a /proc and a clock
stepped forward an hour, so its ps gives every process a start that is later than
it was: only the recorded start may say a live pid is another process. `macos`
has none, and ps's start is a stored one, so a record without a start is judged
by the times.

Not compared: a `started` between the q process's real start and the moment
it loaded backfill_state.q, where q's `loaded_at` and `ps`'s second-truncated
start disagree by design. No real record falls there: q writes `started`
after it has loaded the file.
"""

from __future__ import annotations

import itertools
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

import pytest

from uqs import liveness
from uqs.interpreter import q_interpreter

UQF_ROOT = Path(__file__).resolve().parents[3]

HOSTS = ("same", "other")
PIDS = ("dead", "self", "other")
STARTED = ("before", "after", "missing", "ancient")
SPACES = ("missing", "same", "other")
#: The pid space both rules are told this machine has, and another machine's.
HERE, ELSEWHERE = "boot-a/pid:[1]", "boot-b/pid:[2]"


#: `own` is the live process's own start, `newer` and `older` another's of this same
#: boot, after and before our pid 1's (tick 5).
STARTS = ("missing", "own", "newer", "older")
WORLDS = ("linux", "macos")


def _verdict(world: str, host: str, pid: str, started: str, space: str, start: str) -> bool | None:
    """The verdict both rules must reach. In this pid space (or with none recorded):
    gone on this host when the pid is dead, or when it is alive and not the process
    recorded - its start is another. A record without a start is judged by its time
    in the macOS world, and in the Linux one is live while its pid is, except this q's
    own number, which this q knows it did not write. In another pid space on this host:
    live when its holder began after our pid 1, else only the record's time can say:
    `ancient` (2000) is before this pid space's pid 1 began, so this machine before a
    reboot or a container before its restart - gone (#2497); `after` (now) is another
    machine's live holder, unless ps's pid 1 is a clock step ahead, and `missing`
    cannot be judged - live (#2986). None: q and Python need only agree, or - q's own
    pid on Linux without a start - they answer apart, as only q can know."""
    if host != "same":
        return False
    if pid == "dead" and start == "own":
        start = "missing"  # a dead process has none to read
    if space == "other":
        if world == "linux" and start in ("own", "newer"):
            return False
        if world == "linux" and started == "after":
            return True
        return None if started == "before" else started == "ancient"
    if pid == "dead":
        return True
    if start != "missing":
        return start != "own"
    if world == "linux":
        return None if pid == "self" else False
    return started in ("before", "ancient")


CASES = list(itertools.product(HOSTS, PIDS, STARTED, SPACES, STARTS))

#: q writes each owner as write_owner_as would, but with the case's host,
#: pid (`other` a process started before q was) and `started` - `before` an
#: hour before this process loaded the rule, `after` now - judges every one,
#: and then stays alive for Python.
_SCRIPT = """
\\l src/init.q
\\l src/etl/core/backfill_state.q
.qetl.job.bounded.state.pid_space:"{here}";
.qetl.job.bounded.state.proc_dir:"{proc}";
dir:"{dir}";
dead:{dead};
other:{other};
stat:{{[pid;ticks] system "mkdir -p {proc}/",string pid;
    (hsym `$"{proc}/",string[pid],"/stat") 0: enlist
        string[pid]," (a) b) S ",(" " sv 18#enlist enlist "0")," ",string[ticks]," 0 0"}};
if["{world}"~"linux"; stat'[(1;.z.i;other);5 900 800]];
own:{{[name;host;pid;started;space;start]
    p:dir,"/",name,".lock";
    system "mkdir -p ",p;
    num:$[pid~`self;.z.i;pid~`other;other;dead];
    d:`pid`host!("j"$num;$[host~`same;string .z.h;"elsewhere.example"]);
    at:`before`after`ancient!(.qetl.job.bounded.state.loaded_at-0D01;.z.p;2000.01.01D);
    if[not started~`missing; d[`started]:at started];
    if[not space~`missing; d[`pid_space]:$[space~`same;"{here}";"{elsewhere}"]];
    if[not start~`missing; d[`proc_start]:$[
        start~`own;.qetl.job.bounded.state.read_proc_start num;
        start~`newer;"boot-a/7";"boot-a/3"]];
    (hsym `$.qetl.job.bounded.state.owner_file p) 0: enlist .j.j d;
    p}};
cases:{cases};
paths:own .' cases;
verdicts:(`$first each cases)!.qetl.job.bounded.state.lock_is_stale each paths;
(hsym `$dir,"/verdicts.json") 0: enlist .j.j verdicts;
(hsym `$dir,"/ready") 0: enlist "ready";
system "sleep 300";
exit 0
"""


#: Linux's ps an hour after the clock was stepped forward: every lstart is later than it was.
_STEPPED_PS = """#!/bin/sh
case "$*" in *lstart*)
  LC_ALL=C date -d '+1 hour' '+%a %b %e %T %Y' 2>/dev/null || LC_ALL=C date -v+1H '+%a %b %e %T %Y'
  exit;; esac
PATH=/bin:/usr/bin exec ps "$@"
"""


def _name(case: tuple[str, ...]) -> str:
    return "_".join(case)


def _dead_pid() -> int:
    proc = subprocess.Popen(["true"])
    proc.wait()
    return proc.pid


def _q_cases() -> str:
    rows = [f'("{_name(c)}";`{c[0]};`{c[1]};`{c[2]};`{c[3]};`{c[4]})' for c in CASES]
    return "(" + ";".join(rows) + ")"


@pytest.mark.parametrize("world", WORLDS)
def test_q_and_python_judge_one_table_of_owners_alike(monkeypatch, tmp_path, world):
    q = q_interpreter(os.environ)
    if q is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    proc_dir = tmp_path / "proc"
    if world == "linux":
        boot_id = proc_dir / "sys" / "kernel" / "random" / "boot_id"
        boot_id.parent.mkdir(parents=True)
        boot_id.write_text("boot-a\n")
        ps = tmp_path / "bin" / "ps"
        ps.parent.mkdir()
        ps.write_text(_STEPPED_PS)
        ps.chmod(0o755)
        monkeypatch.setenv("PATH", f"{ps.parent}:{os.environ['PATH']}")
    monkeypatch.setattr(liveness, "BOOT_ID", str(proc_dir / "sys/kernel/random/boot_id"))
    monkeypatch.setattr(liveness, "PROC", str(proc_dir))
    monkeypatch.setattr(liveness, "local_pid_space", lambda: HERE)
    env = {**os.environ, "QHOME": os.environ.get("QHOME", str(Path.home() / ".kx"))}
    other = subprocess.Popen(["sleep", "300"])
    with tempfile.TemporaryDirectory() as tmp:
        script = Path(tmp) / "parity.q"
        script.write_text(
            _SCRIPT.format(
                dir=tmp,
                dead=_dead_pid(),
                other=other.pid,
                cases=_q_cases(),
                here=HERE,
                elsewhere=ELSEWHERE,
                proc=proc_dir,
                world=world,
            )
        )
        proc = subprocess.Popen(
            [str(q), str(script), "-q"],
            cwd=UQF_ROOT,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            env=env,
        )
        try:
            deadline = time.monotonic() + 120
            while not (Path(tmp) / "ready").exists():
                if proc.poll() is not None or time.monotonic() > deadline:
                    proc.kill()
                    out = proc.communicate()[0]
                    pytest.fail(f"q never judged the owners:\n{out[-2000:]}")
                time.sleep(0.1)
            q_verdicts = json.loads((Path(tmp) / "verdicts.json").read_text())
            python_verdicts = {}
            for case in CASES:
                lock = Path(tmp) / f"{_name(case)}.lock" / "owner"
                owner = json.loads(lock.read_text())
                python_verdicts[_name(case)] = liveness.process_gone(
                    owner["host"],
                    int(owner["pid"]),
                    owner.get("started"),
                    owner.get("pid_space"),
                    owner.get("proc_start"),
                )
        finally:
            proc.kill()
            proc.wait()
            other.kill()
            other.wait()
    expected = {_name(c): gone for c in CASES if (gone := _verdict(world, *c)) is not None}
    assert {k: python_verdicts[k] for k in expected} == expected, (
        "Python's rule is not this table's"
    )
    assert {k: q_verdicts[k] for k in expected} == expected, (
        "q's rule is not the one this table states"
    )
    # apart only on q's own number without a recorded start: q knows it did not write it
    apart = {k for k in q_verdicts if q_verdicts[k] != python_verdicts[k]}
    known = {
        _name(c)
        for c in CASES
        if world == "linux" and c[0] == "same" and c[1] == "self" and c[3] != "other"
        and c[4] == "missing" and c[2] in ("before", "ancient")
    }  # fmt: skip
    assert apart == known, "q and Python judge the same owners differently"
