"""`run_stream.q`'s documented one-process command, run end to end (#927).

`docs/services/fx-positions.md` gives one command that runs the plant, the
orders feed, the executions normalizer and the positions service in a single
q process. When fx_positions moved onto `executions` (#885) that command
stopped producing a book, and nothing noticed: no test ran it. This one does,
with the command's own flags, and the runner now derives the normalizer from
the job graph rather than the command line naming it.

KDB-X only, skipping without it, for the reason test_etl_standalone_load.py
gives.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

from uqs.interpreter import KDBX, identify, q_interpreter

UQF_ROOT = Path(__file__).resolve().parents[3]

#: Twenty forced ticks take well under a second; this only stops a hang.
TIMEOUT_SECONDS = 120


def _kdbx() -> tuple[str, dict[str, str]]:
    env = os.environ.copy()
    q = q_interpreter(env)
    if q is None:
        pytest.skip("no q interpreter - set $QCMD, or put q on PATH")
    env.setdefault("QHOME", str(Path.home() / ".kx"))
    return str(q), env


#: The command docs/services/fx-positions.md gives, minus the script name.
DOCUMENTED = ["-job", "fx_positions", "-feed", "fx_orders_feed"]

#: Loads the runner under the documented flags, which starts everything, then
#: fires every job's timer twenty times rather than waiting on q's clock.
_DRIVER = """\\l scripts/jobs/run_stream.q
system "t 0";
due:{[] .qproc.standalone.timers:{x[3]:0Np; x} each .qproc.standalone.timers};
force:{[] due[]; .qproc.standalone.tick[]};
do[20; force[]];
-1 "BOOK:",string count .qpipe.job.fx_positions.positions;
-1 "UPSTREAM:",", " sv string .qproc.standalone.with_upstream `fx_positions`arbitrage;
exit 0
"""


def _run(tmp_path: Path, *args: str) -> str:
    q, env = _kdbx()
    driver = tmp_path / "driver.q"
    driver.write_text(_DRIVER)
    result = subprocess.run(
        [q, str(driver), "-q", *args, "-logdir", str(tmp_path / "tplog")],
        cwd=UQF_ROOT,
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=TIMEOUT_SECONDS,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    return result.stdout


def _value(out: str, key: str) -> str:
    lines = [line for line in out.splitlines() if line.startswith(f"{key}:")]
    assert lines, out
    return lines[-1].split(":", 1)[1]


def test_the_documented_one_process_command_builds_a_book(tmp_path: Path) -> None:
    out = _run(tmp_path, *DOCUMENTED)
    assert int(_value(out, "BOOK")) > 0, out
    assert "executions" in out.split("run_stream: ")[-1].splitlines()[0]


def test_upstream_is_the_job_graph_and_never_a_feed(tmp_path: Path) -> None:
    upstream = _value(_run(tmp_path, *DOCUMENTED), "UPSTREAM").split(", ")
    # producers first, then the jobs asked for; no feed is ever added
    assert upstream[-2:] == ["fx_positions", "arbitrage"]
    assert {"executions", "market_data", "superbook"} <= set(upstream[:-2])
    assert not any(name.endswith("_feed") for name in upstream)


#: After the documented command has built a book: end the day in-process,
#: then do what a restart on the new day does - replay that day's log into a
#: flat book - and compare it with the book the running process holds (#943).
_DAY_CHANGE = """\\l scripts/jobs/run_stream.q
system "t 0";
due:{[] .qproc.standalone.timers:{x[3]:0Np; x} each .qproc.standalone.timers};
do[20; due[]; .qproc.standalone.tick[]];
.qproc.standalone.end_day .z.D+1;
running:.qpipe.job.fx_positions.positions;
-1 "OPENING_LOG_MESSAGES:",string -11!(-2;.qetl.tick.log_path);
`.qpipe.job.fx_positions.positions set `sym`book`product xkey .qpipe.job.fx_positions.desk_book;
`.qetl.job.stream.replaying set 1b;
f:.qetl.job.stream.handler `fx_positions;
h:{[f;t;x] if[t in `fx_position_open`executions; f[t;x]]}[f];
.qetl.tick.replay[.qetl.tick.log_path;h];
.qetl.job.stream.replayed `fx_positions;
`.qetl.job.stream.replaying set 0b;
-1 "AGREE:",string running~.qpipe.job.fx_positions.positions;
-1 "BOOK:",string count running;
exit 0
"""


def test_a_restart_after_the_day_ends_rebuilds_the_carried_book(tmp_path: Path) -> None:
    q, env = _kdbx()
    driver = tmp_path / "day.q"
    driver.write_text(_DAY_CHANGE)
    result = subprocess.run(
        [q, str(driver), "-q", *DOCUMENTED, "-logdir", str(tmp_path / "tplog")],
        cwd=UQF_ROOT,
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=TIMEOUT_SECONDS,
    )
    out = result.stdout + result.stderr
    assert result.returncode == 0, out
    assert int(_value(out, "BOOK")) > 0, out
    # the new day's log opens with the carried book
    assert int(_value(out, "OPENING_LOG_MESSAGES")) >= 1, out
    assert _value(out, "AGREE") == "1", out


def _free_port() -> int:
    import socket

    with socket.socket() as s:
        s.bind(("localhost", 0))
        port = s.getsockname()[1]
    # a killed PeachQ leaves /tmp/kx.<port>, beside which none listens again
    return _free_port() if Path(f"/tmp/kx.{port}").exists() else port


_PUBLISH = """h:hopen {port};
f:{{[sz] ([] source_time:enlist .z.p; sym:enlist `EURUSD; venue:enlist `v; side:enlist 1;
    size:enlist sz; price:enlist 1.1; fee:enlist 0f; fee_ccy:enlist `USD;
    fill_id:enlist `$string sz; book:enlist `london; product:enlist `spot; clock:enlist `venue)}};
h(`.qetl.tick.publish;`executions;f 1e6);
h(`.qetl.tick.publish;`executions;f 5e5);
exit 0
"""

_READ = """h:@[hopen;{port};{{0N}}];
-1 "BOOK:",$[null h; "unreachable"; .Q.s1 h"exec base_qty from .qpipe.job.fx_positions.positions"];
exit 0
"""


def test_a_job_with_its_plant_in_another_process_replays_the_plants_log(tmp_path: Path) -> None:
    """#1071: with the plant in another process, a replay-dependent job was
    warned and started flat. It now asks the plant to replay its log and
    subscribe it in one call, so the book a restart builds is the log's."""
    import time

    q, env = _kdbx()
    if identify(Path(q), env) != KDBX:
        # three processes talking over ports; CI's PeachQ could not open a
        # handle to the plant ('io), and this module is KDB-X's to run
        pytest.skip("the multi-process run needs KDB-X")
    plant_port, job_port = _free_port(), _free_port()
    publish = tmp_path / "publish.q"
    publish.write_text(_PUBLISH.format(port=plant_port))
    read = tmp_path / "read.q"
    read.write_text(_READ.format(port=job_port))
    script = "scripts/jobs/run_stream.q"

    def start(*args: str) -> subprocess.Popen[bytes]:
        return subprocess.Popen(
            [q, script, "-q", *args],
            cwd=UQF_ROOT,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    def run(path: Path) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [q, str(path), "-q"],
            cwd=UQF_ROOT,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )

    procs = [start("-plant", str(plant_port), "-logdir", str(tmp_path / "tplog"))]
    try:
        for _ in range(50):
            done = run(publish)
            if done.returncode == 0:
                break
            time.sleep(0.2)
        assert done.returncode == 0, done.stdout + done.stderr
        procs.append(start("-job", "fx_positions", "-tp", str(plant_port), "-port", str(job_port)))
        out = ""
        for _ in range(50):
            out = run(read).stdout
            if "unreachable" not in out:
                break
            time.sleep(0.2)
        assert _value(out, "BOOK") == ",1500000f", out
    finally:
        for proc in reversed(procs):
            proc.kill()
            proc.wait(timeout=10)


_READ_TWO_JOBS = """h:@[hopen;{port};{{0N}}];
-1 "BOOK:",$[null h; "unreachable"; .Q.s1 h"exec base_qty from .qpipe.job.fx_positions.positions"];
-1 "PENDING:",$[null h; "unreachable"; string h"count .qpipe.job.exec_bars.pending"];
exit 0
"""


def test_every_job_on_a_remote_plant_gets_its_own_batches_once(tmp_path: Path) -> None:
    """#2491: with -tp, each job's subscribe set root `upd` to its own handler,
    so only the last job named in -job received anything, and a table two jobs
    shared was subscribed (and so delivered) twice - to that last job."""
    import socket
    import time

    q, env = _kdbx()
    if identify(Path(q), env) != KDBX:
        pytest.skip("the multi-process run needs KDB-X")
    plant_port, job_port = _free_port(), _free_port()
    publish = tmp_path / "publish.q"
    publish.write_text(_PUBLISH.format(port=plant_port))
    read = tmp_path / "read.q"
    read.write_text(_READ_TWO_JOBS.format(port=job_port))

    def start(*args: str) -> subprocess.Popen[bytes]:
        return subprocess.Popen(
            [q, "scripts/jobs/run_stream.q", "-q", *args],
            cwd=UQF_ROOT,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    def run(path: Path) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [q, str(path), "-q"],
            cwd=UQF_ROOT,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )

    procs = [start("-plant", str(plant_port), "-logdir", str(tmp_path / "tplog"))]
    try:
        for _ in range(50):
            with socket.socket() as probe:
                if probe.connect_ex(("localhost", plant_port)) == 0:
                    break
            time.sleep(0.2)
        procs.append(
            start(
                "-job",
                "fx_positions,exec_bars,fx_positions",  # a job named twice runs once
                "-feed",
                "fx_positions",  # and so does one named as the feed too
                "-tp",
                str(plant_port),
                "-port",
                str(job_port),
            )
        )
        out = ""
        for _ in range(50):
            out = run(read).stdout
            if "unreachable" not in out and "BOOK:" in out:
                break
            time.sleep(0.2)
        # the job process is subscribed once it answers: publish live, after it
        assert "BOOK:" in out, out
        done = run(publish)
        assert done.returncode == 0, done.stdout + done.stderr
        for _ in range(25):
            out = run(read).stdout
            if _value(out, "BOOK") == ",1500000f" and _value(out, "PENDING") == "2":
                break
            time.sleep(0.2)
        assert _value(out, "BOOK") == ",1500000f", out
        assert _value(out, "PENDING") == "2", out
    finally:
        for proc in reversed(procs):
            proc.kill()
            proc.wait(timeout=10)


# Each phase waits on its condition rather than a fixed time (#3054): under CPU load the
# job takes longer to subscribe, and to see the plant's handle close.
_BEAT_BEFORE = """h:@[hopen;{port};{{0N}}];
if[null h; -1 "BEFORE:unreachable"; exit 0];
f:{{h"(.qetl.stream_health.of `fx_positions)`failed"}};
n:0; while[(0<f[]) and n<150; system "sleep 0.1"; n+:1];
-1 "BEFORE:",string f[];
exit 0
"""

_BEAT_AFTER_PLANT_DIES = """h:@[hopen;{port};{{0N}}];
if[null h; -1 "FAILED:unreachable"; exit 0];
tick:".qproc.standalone.timers:{{x[3]:0Np; x}} each .qproc.standalone.timers;";
tick,:".qproc.standalone.tick[]";
f:{{h tick; h"(.qetl.stream_health.of `fx_positions)`failed"}};
n:0; while[(0=f[]) and n<150; system "sleep 0.1"; n+:1];
-1 "FAILED:",string f[];
exit 0
"""


@pytest.mark.parametrize("flag", ["-tp", "-port", "-plant"])
def test_a_port_that_is_not_a_bare_number_is_refused_not_ignored(tmp_path: Path, flag: str) -> None:
    """`-tp localhost:5010` read as no -tp: the job ran on a private plant, silently."""
    q, env = _kdbx()
    done = subprocess.run(
        [q, "scripts/jobs/run_stream.q", "-q", "-job", "fx_positions", flag, "localhost:5010"]
        + ["-logdir", str(tmp_path / "tplog")],
        cwd=UQF_ROOT,
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=TIMEOUT_SECONDS,
        check=False,
    )
    assert f"-{flag[1:]} localhost:5010 is not a port number" in done.stdout + done.stderr


@pytest.mark.parametrize("flag", ["-tp", "-port", "-plant"])
def test_a_port_flag_with_no_value_is_refused_not_ignored(tmp_path: Path, flag: str) -> None:
    """`-tp $PORT` with PORT unset gives a flag and nothing after it: a private plant, silently."""
    q, env = _kdbx()
    done = subprocess.run(
        [
            q,
            "scripts/jobs/run_stream.q",
            "-q",
            "-job",
            "fx_positions",
            "-logdir",
            str(tmp_path / "t"),
            flag,
        ],
        cwd=UQF_ROOT,
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=TIMEOUT_SECONDS,
        check=False,
    )
    assert f"-{flag[1:]} was given with no port" in done.stdout + done.stderr


def test_a_job_whose_remote_plant_dies_beats_as_not_subscribed(tmp_path: Path) -> None:
    """#2493: the remote transport had no `subscribed` answer and never saw the
    plant's handle close, so a job whose plant had gone kept beating as up and
    subscribed while it received nothing - its outage was not a gap."""
    import socket
    import time

    q, env = _kdbx()
    if identify(Path(q), env) != KDBX:
        pytest.skip("the multi-process run needs KDB-X")
    env = {**env, "UQF_STATUS_DIR": str(tmp_path / "status")}
    plant_port, job_port = _free_port(), _free_port()
    before = tmp_path / "before.q"
    before.write_text(_BEAT_BEFORE.format(port=job_port))
    beat = tmp_path / "beat.q"
    beat.write_text(_BEAT_AFTER_PLANT_DIES.format(port=job_port))

    def ask(script: Path) -> str:
        return subprocess.run(
            [q, str(script), "-q"],
            cwd=UQF_ROOT,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        ).stdout

    def start(*args: str) -> subprocess.Popen[bytes]:
        return subprocess.Popen(
            [q, "scripts/jobs/run_stream.q", "-q", *args],
            cwd=UQF_ROOT,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    plant = start("-plant", str(plant_port), "-logdir", str(tmp_path / "tplog"))
    job = None
    try:
        for _ in range(50):
            with socket.socket() as probe:
                if probe.connect_ex(("localhost", plant_port)) == 0:
                    break
            time.sleep(0.2)
        job = start("-job", "fx_positions", "-tp", str(plant_port), "-port", str(job_port))
        for _ in range(50):
            with socket.socket() as probe:
                if probe.connect_ex(("localhost", job_port)) == 0:
                    break
            time.sleep(0.2)
        # subscribed and healthy while the plant is up, then failed once it has gone
        out = ask(before)
        assert _value(out, "BEFORE") == "0", out
        plant.kill()
        plant.wait(timeout=10)
        out = ask(beat)
        assert _value(out, "FAILED") != "0", out
    finally:
        for proc in (job, plant):
            if proc is not None:
                proc.kill()
                proc.wait(timeout=10)


_PUBLISHER = """\\l scripts/jobs/run_stream.q
tr:.qproc.standalone.remote_transport {port};
tr[`connect][];
pub:tr[`publisher][];
-1 "REFUSED:",@[{{x[`probe;42]; "accepted"}};pub;{{x}}];
-1 "COUNT:",.Q.s1 pub[`probe;([] a:1 2 3)];
exit 0
"""


def test_a_remote_publish_the_plant_refuses_throws_in_the_publisher(tmp_path: Path) -> None:
    """#1085: the remote publisher is synchronous, so the plant's refusal
    reaches the job - which keeps what it buffered - instead of an async send
    returning on enqueue and the rows being lost after it."""
    import time

    q, env = _kdbx()
    if identify(Path(q), env) != KDBX:
        pytest.skip("the multi-process run needs KDB-X")
    port = _free_port()
    client = tmp_path / "publisher.q"
    client.write_text(_PUBLISHER.format(port=port))
    plant = subprocess.Popen(
        # -logdir: without it the plant logs to tplog/ under its working
        # directory, which is the checkout.
        [
            q,
            "scripts/jobs/run_stream.q",
            "-q",
            "-plant",
            str(port),
            "-logdir",
            str(tmp_path / "tplog"),
        ],
        cwd=UQF_ROOT,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        out = ""
        for _ in range(50):
            done = subprocess.run(
                [q, str(client), "-q"],
                cwd=UQF_ROOT,
                env=env,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            )
            out = done.stdout + done.stderr
            if "REFUSED:" in out:
                break
            time.sleep(0.2)
        assert _value(out, "REFUSED") != "accepted", "a malformed batch is refused back here"
        assert _value(out, "COUNT") == "3", "and an accepted one answers with what the plant took"
    finally:
        plant.kill()
        plant.wait(timeout=10)


_ROLL_CHECK = """h:hopen {port};
h"`.qetl.tick.log_date set .z.D-1";
system "sleep 1";
-1 "ROLLED:",string h"(.qetl.tick.log_date=.z.D)";
exit 0
"""


def test_a_bare_plant_rolls_its_log_at_the_date_change(tmp_path: Path) -> None:
    """#1075: the roll lives in run_stream's tick, which only a job's timer
    used to install - so a bare `-plant` process never rolled, and wrote past
    midnight into yesterday's log. Its date is wound back a day here, and its
    own timer must roll it within a tick."""
    import time

    q, env = _kdbx()
    if identify(Path(q), env) != KDBX:
        pytest.skip("the multi-process run needs KDB-X")
    port = _free_port()
    check = tmp_path / "roll.q"
    check.write_text(_ROLL_CHECK.format(port=port))
    plant = subprocess.Popen(
        [
            q,
            "scripts/jobs/run_stream.q",
            "-q",
            "-plant",
            str(port),
            "-logdir",
            str(tmp_path / "tplog"),
        ],
        cwd=UQF_ROOT,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        out = ""
        for _ in range(50):
            done = subprocess.run(
                [q, str(check), "-q"],
                cwd=UQF_ROOT,
                env=env,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            )
            out = done.stdout + done.stderr
            if "ROLLED:" in out:
                break
            time.sleep(0.2)
        assert _value(out, "ROLLED") == "1", out
    finally:
        plant.kill()
        plant.wait(timeout=10)
