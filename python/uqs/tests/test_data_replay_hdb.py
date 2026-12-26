"""`uqs data replay --into-tickerplant`, end to end on a real q: KDB-X and PeachQ.

Each case builds a small synthetic HDB (two days of `crypto_book` and
`crypto_public_trades`, with ties between the tables and books that have no
source_time) and a TARGET tickerplant double: a q process whose `.u.upd` appends
what it is sent to a log, in the column order of the plant's own tables. The
replay engine (scripts/hdb/replay_hdb.q) runs through stack/replay_hdb.py as it
does for the command; a verifier q then builds what the log SHOULD hold from the
HDB by a different route (every row of every table, sorted by event time, table
rank and row) and compares it with what the double was sent, `~` on every value.

The double listens on a port the test took from the OS, never one of a TorQ stack.
"""

from __future__ import annotations

import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pytest
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.cli.common import shared
from uqs.cli.common.shared import app
from uqs.cli.data import replay_hdb as cli_replay
from uqs.paths import UqsError, UqsPaths
from uqs.stack import alive
from uqs.stack import replay_hdb as engine

ROOT = Path(__file__).resolve().parents[3]
DAY1, DAY2 = datetime(2026, 11, 17, tzinfo=UTC), datetime(2026, 11, 18, tzinfo=UTC)
#: The real one, taken at import: conftest stubs alive.listeners for every test, and this
#: module's refusal of a target reads who listens on its port.
REAL_LISTENERS = alive.listeners
BOOK, TRADES, TICKS = "crypto_book", "crypto_public_trades", "demo_ticks"

#: The plant's column order for each table, `time` apart: what `.u.upd` takes. The
#: HDB's own order differs (sym first), so a replay must reorder to publish.
PLANT = {
    BOOK: "source_time venue sym bid_prices bid_sizes ask_prices ask_sizes".split(),
    TRADES: "source_time venue sym side price size trade_id".split(),
    TICKS: "sym qty".split(),
}

BUILD = r"""
r:hsym `$getenv`HDB;
mk:{[r;d]
    n:12;
    st:(`timestamp$d)+1000000000*til n;
    b:([] time:st+5; source_time:st; venue:n#`BNC`KRK; sym:n#`AAA`BBB`CCC;
        bid_prices:{(x+1;x)*1.5} each til n; bid_sizes:{(x;x)*1e0} each til n;
        ask_prices:{(x+2;x+3)*1.5} each til n; ask_sizes:{(x;x)*2e0} each til n);
    b:update source_time:0Np from b where 0=i mod 4;
    `crypto_book set `sym xasc b;
    .Q.dpft[r;d;`sym;`crypto_book];
    / every third trade has the SAME source_time as a book: the tie goes to the table named first
    t:([] time:st+7; source_time:st+500000000*0<>(til n) mod 3; venue:n#`BNC`KRK;
        sym:n#`AAA`BBB`CCC;
        side:n#1 -1 0; price:100e0+til n; size:1e0*til n; trade_id:string til n);
    `crypto_public_trades set `sym xasc t;
    .Q.dpft[r;d;`sym;`crypto_public_trades];
    / a table with no source_time: ordered by time
    `demo_ticks set `sym xasc ([] time:st+2; sym:n#`AAA`BBB; qty:`float$reverse til n);
    .Q.dpft[r;d;`sym;`demo_ticks]};
mk[r] each 2026.11.17 2026.11.18;
exit 0
"""

#: The target tickerplant: the plant's tables, empty, and a `.u.upd` that logs.
DOUBLE = r"""
crypto_book:([] time:`timestamp$(); source_time:`timestamp$(); venue:`symbol$(); sym:`symbol$();
    bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:());
crypto_public_trades:([] time:`timestamp$(); source_time:`timestamp$(); venue:`symbol$();
    sym:`symbol$(); side:`long$(); price:`float$(); size:`float$(); trade_id:());
demo_ticks:([] time:`timestamp$(); sym:`symbol$(); qty:`float$());
lg:hsym `$getenv`TPLOG;
lg set ();
lh:hopen lg;
reject:`$getenv`REJECT;
shape:getenv`SHAPE;
if[shape~"omit"; delete demo_ticks from `.];
if[shape~"retype"; demo_ticks:([] time:`timestamp$(); sym:`symbol$(); qty:`long$())];
if[shape~"narrow"; demo_ticks:([] time:`timestamp$(); sym:`symbol$())];
.u.upd:{[t;x] if[t=reject; '"refused by the double"]; lh enlist (`upd;t;x);};
"""

#: Builds the expected sequence from the HDB, and compares it with the double's log.
VERIFY = r"""
system "l ",getenv`HDB;
tabs:`$"," vs getenv`TABLES;
plant:`crypto_book`crypto_public_trades`demo_ticks!(
    `source_time`venue`sym`bid_prices`bid_sizes`ask_prices`ask_sizes;
    `source_time`venue`sym`side`price`size`trade_id; `sym`qty);
lo:"P"$getenv`FROM; hi:"P"$getenv`TO;
norm:{[d] {[d;k] $[-20h=type d k; @[d;k;{`$string x}]; d]}/[(asc key d)#d;key d]};
carried:{[t] (cols t) except `date`time};
part:{[r;t;d]
    x:value "select from ",string[t]," where date=",string d;
    x:$[`source_time in cols x;
        update ek:?[null source_time;time;source_time] from x;
        update ek:time from x];
    ([] ek:x`ek; rk:count[x]#r; rn:til count x; tn:count[x]#t; row:norm each (carried t)#x)};
k:string key hsym `$getenv`HDB;
dates:asc "D"$k where k like "2*";
all_:raze {[tabs;d] raze part[;;d]'[til count tabs;tabs]}[tabs] each dates;
all_:select from all_ where ek>=lo, ek<hi;
s:`ek`rk`rn xasc all_;
want:flip (s`tn;s`row);
l:();
upd:{[t;x] l,:enlist (t;x)};
-11!hsym `$getenv`TPLOG;
rcv:raze {[m] t:m 0; tb:flip (plant t)!m 1; {[t;r] (t;norm r)}[t] each tb} each l;
fd:$[count[want]=count rcv; first where not want~'rcv; -1];
-1 .j.j `ok`expected`received`batches`first_diff!(want~rcv;count want;count rcv;count l;fd);
exit 0
"""


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def activity_db(tmp_path, monkeypatch):
    monkeypatch.setenv("UQF_FRONTEND_ACTIVITY_DB", str(tmp_path / "activity.sqlite3"))


@pytest.fixture(autouse=True)
def own_activity_db(tmp_path, monkeypatch):
    activity_db(tmp_path, monkeypatch)


@pytest.fixture(params=["kdbx", "peachq"])
def q(request, monkeypatch) -> tuple[str, Path]:
    """The interpreter this case runs on, and put where uqs finds it (QCMD)."""
    binary = Path(request.getfixturevalue(request.param))
    monkeypatch.setenv("QCMD", str(binary))
    if request.param == "kdbx":
        monkeypatch.setenv("QHOME", str(Path.home() / ".kx"))
    return request.param, binary


def run_q(binary: Path, script: Path, env: dict[str, str]) -> str:
    out = subprocess.run(
        [str(binary), str(script), "-q"], capture_output=True, text=True, timeout=120,
        stdin=subprocess.DEVNULL, check=False, env=env, cwd=ROOT,
    )  # fmt: skip
    assert out.returncode == 0, out.stdout + out.stderr
    return out.stdout


@pytest.fixture
def hdb(q, tmp_path) -> Path:
    root = tmp_path / "hdb"
    script = tmp_path / "build.q"
    script.write_text(BUILD)
    run_q(q[1], script, {**os.environ, "HDB": str(root)})
    return root


class Double:
    """A target tickerplant in a q process of its own."""

    def __init__(self, binary: Path, tmp: Path, reject: str = "", shape: str = ""):
        self.port = free_port()
        # PeachQ also listens on /tmp/kx.<port> and never unlinks it, so a dead process's file
        # refuses the port ("cannot listen on uds ... Address already in use"): free just now.
        self.uds = Path(f"/tmp/kx.{self.port}")
        self.uds.unlink(missing_ok=True)
        self.log = tmp / "tp.log"
        script = tmp / "double.q"
        script.write_text(DOUBLE)
        self.env = {**os.environ, "TPLOG": str(self.log), "REJECT": reject, "SHAPE": shape}
        self.proc = subprocess.Popen(  # noqa: S603
            [str(binary), str(script), "-p", str(self.port), "-q"], stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=self.env, cwd=ROOT,
        )  # fmt: skip
        for _ in range(300):
            try:
                socket.create_connection(("127.0.0.1", self.port), timeout=0.2).close()
                if self.log.exists():  # q listens before it runs the script, which makes the log
                    return
            except OSError:
                pass
            time.sleep(0.1)
        self.proc.kill()
        raise AssertionError("the tickerplant double did not start")

    def stop(self) -> None:
        self.proc.kill()
        self.proc.wait()
        self.uds.unlink(missing_ok=True)


@pytest.fixture
def target(q, tmp_path):
    t = Double(q[1], tmp_path)
    yield t
    t.stop()


def received(q, hdb: Path, target: Double, tmp: Path) -> int:
    """How many rows the double has been sent."""
    return verify(q, hdb, target, tmp, BOOK)["received"]


def verify(q, hdb: Path, target: Double, tmp: Path, *tables: str, lo="0Np", hi="0Wp") -> dict:
    """What the double was sent against what the HDB says it should have been."""
    script = tmp / "verify.q"
    script.write_text(VERIFY.replace('"P"$getenv`FROM', lo).replace('"P"$getenv`TO', hi))
    env = {**os.environ, "HDB": str(hdb), "TPLOG": str(target.log), "TABLES": ",".join(tables)}
    out = run_q(q[1], script, env)
    return json.loads(next(ln for ln in out.splitlines() if ln.startswith("{")))


def _paths(tmp: Path) -> UqsPaths:
    return UqsPaths(
        repo_root=ROOT, torqhome=ROOT / "lib" / "torq",
        torqapphome=ROOT / "lib" / "torq-finance-starter-pack", torqdata=tmp / "output",
        scripts_dir=ROOT / "scripts", orchestrator_dir=ROOT / "python" / "uqs", runtime="uqf",
    )  # fmt: skip


def req_for(root: Path, target: Double | None, **kw: Any) -> engine.Request:
    base: dict[str, Any] = {
        "root": root, "tables": (BOOK, TRADES), "start": DAY1, "end": DAY2 + timedelta(days=1),
        "speed": 0.0, "host": "localhost", "port": target.port if target else None,
        "progress_every": 0.0,
    }  # fmt: skip
    return engine.Request(**{**base, **kw})


# --------------------------------------------------------------------- reproduction


def test_a_relative_hdb_root_finds_its_partitions(q, hdb, tmp_path):
    """#3405 OPSSCR3-14: `.qrph.open` cds into the root; a relative root kept as given
    then named a directory under itself, so the engine found no partition."""
    rel = os.path.relpath(hdb, ROOT)
    script = tmp_path / "open.q"
    script.write_text(
        'system "l scripts/hdb/replay_hdb.q";\n'
        f'.qrph.open "{rel}";\n'
        '-1 "parts=",string count .qrph.partitions[0Nd;0Nd];\n'
        "exit 0\n"
    )
    out = run_q(q[1], script, dict(os.environ))
    assert "parts=0" not in out and "parts=" in out, out


def test_a_progress_interval_past_q_s_last_instant_is_never_due(q, tmp_path):
    """`--progress-every 100000d` set the next report at .z.p plus 8.64e18 ns, which wrapped
    to 1716: a PROGRESS line after every step instead of never."""
    script = tmp_path / "after.q"
    script.write_text(
        'system "l scripts/hdb/replay_hdb.q";\n'
        '-1 "far=",string .qrph.after 8640000000f;\n'
        '-1 "near=",string .z.p<.qrph.after 60f;\n'
        "exit 0\n"
    )
    out = run_q(q[1], script, dict(os.environ))
    assert "far=0W" in out and "near=1\n" in out, out


def test_a_replay_reproduces_every_row_in_event_order_across_two_tables(q, hdb, target, tmp_path):
    res = engine.apply(_paths(tmp_path), req_for(hdb, target, max_rows=5))
    assert res["state"] == "completed" and res["drops"] == {}
    assert res["rows"] == {BOOK: 24, TRADES: 24}
    assert res["resume_from"] == "" and res["max_lag_ms"] == 0
    got = verify(q, hdb, target, tmp_path, BOOK, TRADES)
    assert got["ok"] is True and got["expected"] == got["received"] == 48
    assert got["batches"] == res["batches"] and res["batches"] > 12, "batches of 5 rows at most"


def test_a_tie_between_tables_goes_to_the_table_named_first(q, hdb, tmp_path):
    for order in ((BOOK, TRADES), (TRADES, BOOK)):
        here = tmp_path / order[0]
        here.mkdir()
        target = Double(q[1], here)
        try:
            engine.apply(_paths(tmp_path), req_for(hdb, target, tables=order))
            assert verify(q, hdb, target, tmp_path, *order)["ok"] is True, order
        finally:
            target.stop()


def test_a_table_without_source_time_is_ordered_by_time_and_any_table_is_replayed(
    q, hdb, target, tmp_path
):
    res = engine.apply(_paths(tmp_path), req_for(hdb, target, tables=(TICKS, BOOK)))
    assert res["rows"] == {TICKS: 24, BOOK: 24}
    assert verify(q, hdb, target, tmp_path, TICKS, BOOK)["ok"] is True


def test_the_range_cuts_by_event_time_and_the_offset_skips_into_it(q, hdb, target, tmp_path):
    start, end = DAY1 + timedelta(seconds=3), DAY1 + timedelta(seconds=8)
    res = engine.apply(_paths(tmp_path), req_for(hdb, target, start=start, end=end, offset=1.0))
    got = verify(q, hdb, target, tmp_path, BOOK, TRADES, lo='2026.11.17D00:00:04',
                 hi='2026.11.17D00:00:08')  # fmt: skip
    assert got["ok"] is True and got["received"] == sum(res["rows"].values())
    assert res["first_event"] >= "2026.11.17D00:00:04", "3s into the range plus the 1s offset"


def test_an_offset_reaching_past_the_first_partition_skips_rows_of_the_later_ones(
    q, hdb, target, tmp_path
):
    """The start offset is seconds of event time from the range's start, so one that reaches
    into the second day cuts that day too (it cut only the first partition)."""
    offset = (DAY2 - DAY1).total_seconds() + 3.0
    end = DAY2 + timedelta(days=1)
    res = engine.apply(_paths(tmp_path), req_for(hdb, target, start=DAY1, end=end, offset=offset))
    got = verify(q, hdb, target, tmp_path, BOOK, TRADES, lo="2026.11.18D00:00:03")
    assert got["ok"] is True and got["received"] == sum(res["rows"].values())
    assert res["first_event"] >= "2026.11.18D00:00:03", res["first_event"]


# ------------------------------------------------------------------------- pacing


def test_speed_n_replays_the_recorded_span_in_a_nth_of_the_time(q, hdb, target, tmp_path):
    span = 5.5  # book 0s .. trade 5.5s of the first day
    end = DAY1 + timedelta(seconds=6)
    for speed in (2.0, 4.0):
        t0 = time.monotonic()
        res = engine.apply(_paths(tmp_path), req_for(hdb, target, end=end, speed=speed))
        took = time.monotonic() - t0
        assert res["state"] == "completed"
        assert res["wall_seconds"] == pytest.approx(span / speed, abs=0.5), speed
        assert took < span / speed + 3, "q startup and the HDB open, not the schedule"
        assert 0 <= res["max_lag_ms"] < 150, res["max_lag_ms"]


def test_speed_zero_does_not_wait_and_reports_no_lag(q, hdb, target, tmp_path):
    res = engine.apply(_paths(tmp_path), req_for(hdb, target, speed=0.0))
    assert res["wall_seconds"] < 2 and res["max_lag_ms"] == 0


def test_progress_lines_arrive_while_the_run_goes(q, hdb, target, tmp_path):
    seen: list[dict] = []
    engine.apply(
        _paths(tmp_path),
        req_for(hdb, target, end=DAY1 + timedelta(seconds=6), speed=4.0, progress_every=0.4),
        seen.append,
    )
    assert seen and set(seen[0]) == {"event_time", "rows", "drops", "max_lag_ms"}
    assert [sum(s["rows"].values()) for s in seen] == sorted(sum(s["rows"].values()) for s in seen)


# ----------------------------------------------------------------- stop and resume


def test_a_stop_file_stops_between_batches_and_the_named_from_sends_exactly_the_rest(
    q, hdb, target, tmp_path
):
    stop = tmp_path / "stop-now"
    end = DAY1 + timedelta(seconds=12)
    threading.Timer(0.8, stop.touch).start()
    first = engine.apply(_paths(tmp_path), req_for(hdb, target, end=end, speed=2.0, stop_file=stop))
    assert first["state"] == "stopped" and "stop file" in first["reason"]
    sent = sum(first["rows"].values())
    assert 0 < sent < 24 and first["resume_from"]
    stop.unlink()
    resume = datetime.strptime(first["resume_from"][:26], "%Y.%m.%dD%H:%M:%S.%f")
    resume = resume.replace(tzinfo=UTC)
    rest = engine.apply(_paths(tmp_path), req_for(hdb, target, start=resume, end=end))
    assert rest["state"] == "completed" and sent + sum(rest["rows"].values()) == 24
    got = verify(q, hdb, target, tmp_path, BOOK, TRADES, lo='2026.11.17D00:00:00',
                 hi='2026.11.17D00:00:12')  # fmt: skip
    assert got["ok"] is True and got["received"] == 24, "nothing twice and nothing missed"


def test_a_q_behind_a_wrapper_is_not_taken_for_orphaned(q, hdb, target, tmp_path, monkeypatch):
    """QCMD may be a script that does not exec: the q's parent is then the script, and a run
    that looked for uqs there stopped at once, "ok", having done nothing."""
    wrapper = tmp_path / "q-wrapper.sh"
    wrapper.write_text(f'#!/bin/sh\n"{q[1]}" "$@"\n')
    wrapper.chmod(0o755)
    monkeypatch.setenv("QCMD", str(wrapper))
    res = engine.apply(_paths(tmp_path), req_for(hdb, target, end=DAY1 + timedelta(seconds=12)))
    assert (res["state"], sum(res["rows"].values())) == ("completed", 24), res


@pytest.mark.parametrize(
    ("sig", "group"),
    [(signal.SIGTERM, False), (signal.SIGHUP, False), (signal.SIGINT, True)],
)
def test_a_signalled_uqs_stops_its_q_and_names_what_sends_the_rest(
    q, hdb, target, tmp_path, sig, group
):
    """A SIGTERM to the uqs pid ended uqs and left the q publishing history into the
    plant, to the end when no progress line was asked for."""
    argv = ["data", "replay", "--into-tickerplant", "--hdb", str(hdb), "--from", "2026-11-17",
            "--to", "2026-11-17T00:00:12Z", "--port", str(target.port), "--progress-every", "0",
            "--apply", "--yes", "--json"]  # fmt: skip
    run = subprocess.Popen(  # noqa: S603
        [sys.executable, "-c", "from uqs.launch import main; main()", *argv, "--speed", "2"],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        cwd=ROOT, start_new_session=True,
    )  # fmt: skip
    sent, deadline = target.log.stat().st_size, time.monotonic() + 60
    while target.log.stat().st_size == sent:
        assert run.poll() is None and time.monotonic() < deadline, run.communicate()
        time.sleep(0.05)
    os.killpg(run.pid, sig) if group else os.kill(run.pid, sig)
    out, err = run.communicate(timeout=60)
    assert run.returncode == 130, out + err
    doc = json.loads(out)
    assert (doc["state"], doc["reason"]) == ("stopped", "interrupted by a signal")
    assert received(q, hdb, target, tmp_path) == doc["total_rows"] < 24, "the q sent no more"
    resume = datetime.strptime(doc["resume_from"][:26], "%Y.%m.%dD%H:%M:%S.%f")
    end = DAY1 + timedelta(seconds=12)
    engine.apply(_paths(tmp_path), req_for(hdb, target, start=resume.replace(tzinfo=UTC), end=end))
    got = verify(q, hdb, target, tmp_path, BOOK, TRADES, lo='2026.11.17D00:00:00',
                 hi='2026.11.17D00:00:12')  # fmt: skip
    assert got["ok"] is True and got["received"] == 24, "nothing twice and nothing missed"


def test_a_stop_time_that_has_passed_stops_before_the_first_row(q, hdb, target, tmp_path):
    res = engine.apply(
        _paths(tmp_path), req_for(hdb, target, stop_at=datetime(2020, 1, 1, tzinfo=UTC))
    )
    assert res["state"] == "stopped" and res["reason"] == "the stop time has passed"
    assert res["rows"] == {} and res["resume_from"] == "2026.11.17D00:00:00.000000000"
    assert received(q, hdb, target, tmp_path) == 0


# ------------------------------------------------------------------------ dry run


def test_the_plan_reads_the_hdb_and_the_target_and_publishes_nothing(q, hdb, target, tmp_path):
    before = {str(p): p.stat().st_mtime_ns for p in hdb.rglob("*")}
    plan = engine.plan(_paths(tmp_path), req_for(hdb, target))
    assert plan["total_rows"] == 48 and plan["partitions"] == ["2026.11.17", "2026.11.18"]
    assert {r["table"] for r in plan["rows"]} == {BOOK, TRADES}
    book = next(r for r in plan["rows"] if r["table"] == BOOK)
    assert book["rows"] == 12 and book["first"] == "2026.11.17D00:00:00.000000005"
    assert plan["target"] == {"reachable": True, "findings": []}
    assert received(q, hdb, target, tmp_path) == 0, "nothing was published"
    assert {str(p): p.stat().st_mtime_ns for p in hdb.rglob("*")} == before


@pytest.fixture
def said(monkeypatch) -> list[str]:
    """What the command refused with, as the log would carry it."""
    messages: list[str] = []

    class Log:
        def error(self, message, *args):
            messages.append(str(message).format(*args))

        def __getattr__(self, _name):
            return lambda *a, **k: None

    monkeypatch.setattr(shared, "log", Log())
    return messages


def cli(*argv: str, **env: str):
    return CliRunner().invoke(app, ["data", "replay", *argv], env={"COLUMNS": "300", **env})


def test_the_command_is_a_dry_run_until_apply_and_prints_the_plan(q, hdb, target, tmp_path):
    r = cli("--into-tickerplant", "--hdb", str(hdb), "--from", "2026-11-17", "--to", "2026-11-19",
            "--port", str(target.port), "--json")  # fmt: skip
    assert r.exit_code == 0, r.output
    doc = json.loads(r.stdout)
    assert doc["mode"] == "preview" and doc["ok"] and doc["published"] == 0
    assert doc["total_rows"] == 48 and doc["target"]["reachable"]
    text = cli(
        "--into-tickerplant", "--hdb", str(hdb), "--date", "2026-11-17", "--port", str(target.port)
    )
    assert "dry run" in text.output and "24 rows would be published" in text.output.replace(",", "")
    assert received(q, hdb, target, tmp_path) == 0


def test_apply_publishes_and_prints_the_summary_with_its_lag_and_drops(q, hdb, target, tmp_path):
    r = cli("--into-tickerplant", "--hdb", str(hdb), "--date", "2026-11-17",
            "--port", str(target.port), "--table", BOOK, "--speed", "0", "--apply", "--yes",
            "--json")  # fmt: skip
    assert r.exit_code == 0, r.output
    doc = json.loads(r.stdout)
    assert doc["state"] == "completed" and doc["rows"] == {BOOK: 12} and doc["drops"] == {}
    assert doc["resume"] is None and doc["max_lag_ms"] == 0
    assert verify(q, hdb, target, tmp_path, BOOK, lo="2026.11.17D00:00:00",
                  hi="2026.11.18D00:00:00")["ok"]  # fmt: skip
    text = cli("--into-tickerplant", "--hdb", str(hdb), "--date", "2026-11-18",
               "--port", str(target.port), "--table", BOOK, "--apply", "--yes",
               "--speed", "0")  # fmt: skip
    assert text.exit_code == 0 and "completed" in text.output and "0 dropped" in text.output


def test_a_stopped_run_prints_the_command_that_resumes_it(q, hdb, target, tmp_path):
    r = cli("--into-tickerplant", "--hdb", str(hdb), "--date", "2026-11-17",
            "--port", str(target.port), "--stop-at", "2020-01-01T00:00:00Z", "--apply", "--yes",
            "--json")  # fmt: skip
    doc = json.loads(r.stdout)
    assert r.exit_code == 0 and doc["state"] == "stopped" and doc["ok"]
    assert doc["resume"].startswith("uqs data replay --into-tickerplant --hdb ")
    assert "--from 2026.11.17D00:00:00.000000000" in doc["resume"] and "--apply" in doc["resume"]


# ------------------------------------------------------------------------ refusals


def test_a_target_that_is_not_named_is_refused_and_nothing_starts(q, hdb, tmp_path, said):
    with pytest.raises(UqsError, match="name the tickerplant to publish into: --port PORT"):
        engine.apply(_paths(tmp_path), req_for(hdb, None))
    r = cli("--into-tickerplant", "--hdb", str(hdb), "--date", "2026-11-17", "--apply", "--yes")
    assert r.exit_code != 0 and any("--port PORT" in m for m in said)


def test_the_stack_whose_hdb_is_read_is_refused_as_a_target_by_its_declared_ports(tmp_path):
    paths = _paths(tmp_path)
    paths.hdb_dir.mkdir(parents=True)
    base = paths.runtime_declaration.resolve_base_port(None)
    stp = next(r for r in alive._process_rows(paths, base) if r["procname"] == "stp1")  # noqa: SLF001
    req = req_for(paths.hdb_dir, None, port=int(stp["port"]))
    said_port = rf"--port {stp['port']} is stp1, a process of the stack whose HDB"
    with pytest.raises(UqsError, match=said_port):
        engine.refuse_own_stack(paths, req)
    engine.refuse_own_stack(paths, req_for(paths.hdb_dir, None, port=free_port()))
    far = req_for(paths.hdb_dir, None, port=int(stp["port"]), host="elsewhere.example")
    engine.refuse_own_stack(paths, far)


@pytest.mark.parametrize("host", ["0.0.0.0", "localhost.", "LocalHost", "127.0.0.2", "::"])
def test_the_own_stack_is_refused_by_any_name_for_this_machine(tmp_path, host):
    """#3172: the wildcard, a trailing-dot name, another loopback address - each
    reaches this machine's tickerplant, and none may skip the refusal."""
    paths = _paths(tmp_path)
    paths.hdb_dir.mkdir(parents=True)
    base = paths.runtime_declaration.resolve_base_port(None)
    stp = next(r for r in alive._process_rows(paths, base) if r["procname"] == "stp1")  # noqa: SLF001
    req = req_for(paths.hdb_dir, None, port=int(stp["port"]), host=host)
    with pytest.raises(UqsError, match=rf"--port {stp['port']} is stp1, a process of the stack"):
        engine.refuse_own_stack(paths, req)


def test_an_address_of_this_machine_s_own_interface_is_local(monkeypatch):
    """#3172: a LAN address of this machine is not in torq.sh's names, but a
    socket binds to it - another machine's address it does not."""
    monkeypatch.setattr(alive, "_local_hosts", lambda: {"localhost", "127.0.0.1"})
    bound: list[str] = []

    class Probe:
        def __init__(self, family, kind):
            pass

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def bind(self, addr):
            bound.append(addr[0])
            if addr[0] != "192.0.2.10":
                raise OSError(49, "Can't assign requested address")

    monkeypatch.setattr(engine.socket, "socket", Probe)
    assert engine._local("192.0.2.10")  # noqa: SLF001
    assert not engine._local("192.0.2.99")  # noqa: SLF001
    assert bound == ["192.0.2.10", "192.0.2.99"]


def test_whatever_listens_in_a_stack_that_holds_the_hdb_is_refused(tmp_path, monkeypatch):
    monkeypatch.setattr(alive, "listeners", REAL_LISTENERS)
    root = tmp_path / "other-hdb"
    root.mkdir()
    port = free_port()
    stack = "31000"
    holder = subprocess.Popen(  # noqa: S603 - stands for an hdb process: its start line is what is read
        [sys.executable, "-c", "import time; time.sleep(60)", "-proctype", "hdb", "-stackid", stack,
         "-load", str(root)],
        stdin=subprocess.DEVNULL,
    )  # fmt: skip
    listener = subprocess.Popen(  # noqa: S603
        [sys.executable, "-c",
         "import socket,sys,time; s=socket.socket(); s.bind(('127.0.0.1',int(sys.argv[1]))); "
         "s.listen(); time.sleep(60)", str(port), "-stackid", stack],
        stdin=subprocess.DEVNULL,
    )  # fmt: skip
    try:
        for _ in range(100):
            if alive.listeners([port], 10).get(port):
                break
            time.sleep(0.1)
        else:
            raise AssertionError(f"nothing listens on {port}: lsof cannot see the stand-in")
        assert engine.stacks_reading(_paths(tmp_path), root) == {int(stack)}
        with pytest.raises(UqsError, match=rf"--port {port} is held by process {listener.pid}"):
            engine.refuse_own_stack(_paths(tmp_path), req_for(root, None, port=port))
        elsewhere = tmp_path / "scratch-hdb"
        elsewhere.mkdir()
        engine.refuse_own_stack(_paths(tmp_path), req_for(elsewhere, None, port=port))
    finally:
        for p in (holder, listener):
            p.kill()
            p.wait()


def test_this_tree_s_own_stack_on_another_base_port_is_refused(tmp_path, monkeypatch):
    """STACK4-2 (#3346): a stack started with `--base-port 7000` and its hdb down
    was not "reading" the root, so the replay went into its own stp1. A listener
    started from the process file of the root's data directory is refused."""
    paths = _paths(tmp_path)
    paths.hdb_dir.mkdir(parents=True)
    procfile = paths.generated_procs
    line = (
        f"q torq.q -stackid 7000 -proctype segmentedtickerplant -procname stp1 -procfile {procfile}"
    )
    monkeypatch.setattr(alive, "_command_lines", lambda timeout: [(4242, line)])
    monkeypatch.setattr(alive, "listeners", lambda ports, timeout=None: {7001: [4242]})
    with pytest.raises(UqsError, match=r"--port 7001 is held by process 4242"):
        engine.refuse_own_stack(paths, req_for(paths.hdb_dir, None, port=7001))
    elsewhere = tmp_path / "scratch-hdb"
    elsewhere.mkdir()
    engine.refuse_own_stack(paths, req_for(elsewhere, None, port=7001))


@pytest.mark.parametrize("rows", ["0"])  # "-3" is read by q as an option, and refused there
def test_the_engine_refuses_a_batch_size_below_one_itself(q, rows):
    """#3542 SC-9: the Python side refuses it, but the script is run by hand too, and at
    a batch size of 0 the replay looped for ever."""
    args = ["plan", "/nonexistent", "t", "none", "none", "2026.01.01D00:00:00", "none", "0", "0",
            "localhost", "1", rows, "none", "none", "1", "none", "none"]  # fmt: skip
    out = subprocess.run(
        [str(q[1]), "scripts/hdb/replay_hdb_main.q", *args, "-q"], capture_output=True,
        text=True, timeout=60, stdin=subprocess.DEVNULL, check=False, cwd=ROOT,
    )  # fmt: skip
    assert out.returncode == 1 and "the batch size must be at least 1" in out.stderr + out.stdout


def test_the_hdb_lacking_a_table_is_refused_by_name(q, hdb, target, tmp_path):
    with pytest.raises(UqsError, match="the HDB has no table demo_gone"):
        engine.plan(_paths(tmp_path), req_for(hdb, target, tables=(BOOK, "demo_gone")))


def test_a_partition_that_lacks_a_table_is_skipped_and_named_when_it_is_in_the_range(
    q, hdb, target, tmp_path
):
    """KDB-X counts `i` over every partition, so one lacking the table - a table added later -
    killed the plan and the run, in the range or out of it; PeachQ skipped it unsaid."""
    shutil.rmtree(hdb / "2026.11.17" / TRADES)
    outside = req_for(hdb, target, start=DAY2)
    plan = engine.plan(_paths(tmp_path), outside)
    assert (plan["absent"], plan["total_rows"]) == ([], 24)
    assert engine.apply(_paths(tmp_path), outside)["rows"] == {BOOK: 12, TRADES: 12}
    r = cli("--into-tickerplant", "--hdb", str(hdb), "--port", str(target.port),
            "--from", "2026-11-17", "--to", "2026-11-19", "--json")  # fmt: skip
    doc = json.loads(r.stdout)
    assert doc["absent"] == [{"partition": "2026.11.17", "table": TRADES}]
    assert doc["total_rows"] == 36
    r = cli("--into-tickerplant", "--hdb", str(hdb), "--port", str(target.port),
            "--date", "2026-11-17", "--apply", "--yes", "--speed", "0")  # fmt: skip
    assert r.exit_code == 0, r.output
    assert f"2026.11.17  {TRADES}: not in this partition" in r.stdout


def test_a_q_error_is_told_with_the_line_that_names_what_failed(q, hdb, target, tmp_path):
    """Only the last lines of the backtrace were shown, never the message above it."""
    (hdb / "2026.11.17" / TRADES / "time").unlink()
    with pytest.raises(UqsError) as told:
        engine.plan(_paths(tmp_path), req_for(hdb, target))
    assert f"2026.11.17/{TRADES}" in str(told.value) and "replay_hdb_main.q" in str(told.value)


@pytest.mark.parametrize(
    ("shape", "finding"),
    [
        ("omit", "the tickerplant defines no table demo_ticks"),
        ("narrow", "demo_ticks: columns differ"),
        ("retype", "demo_ticks: column types differ at qty"),
    ],
)
def test_a_target_that_cannot_take_a_table_is_a_finding_and_nothing_is_sent(
    q, hdb, tmp_path, shape, finding
):
    target = Double(q[1], tmp_path, shape=shape)
    try:
        req = req_for(hdb, target, tables=(BOOK, TICKS))
        assert finding in engine.plan(_paths(tmp_path), req)["target"]["findings"][0]
        with pytest.raises(UqsError, match=finding):
            engine.apply(_paths(tmp_path), req)
        assert received(q, hdb, target, tmp_path) == 0
    finally:
        target.stop()


def test_a_target_that_is_down_is_a_finding_in_the_plan_and_a_refusal_to_apply(q, hdb, tmp_path):
    req = req_for(hdb, None, port=free_port())
    plan = engine.plan(_paths(tmp_path), req)
    assert plan["target"]["reachable"] is False
    assert "cannot be reached" in plan["target"]["findings"][0]
    with pytest.raises(UqsError, match="cannot be reached"):
        engine.apply(_paths(tmp_path), req)


def test_a_dry_run_against_a_target_that_is_down_exits_1_without_the_rerun_hint(
    q, hdb, tmp_path, said
):
    """ERRMSG3-6: it exited 0 with "Run it again with --apply", which was then refused."""
    port = str(free_port())
    r = cli("--into-tickerplant", "--hdb", str(hdb), "--date", "2026-11-17", "--port", port)
    assert r.exit_code == 1, r.output
    assert "Run it again" not in r.output
    assert any("the target will not take this replay" in m for m in said)
    j = cli(
        "--into-tickerplant", "--hdb", str(hdb), "--date", "2026-11-17", "--port", port, "--json"
    )
    assert j.exit_code == 1 and json.loads(j.stdout)["ok"] is False


def test_a_partition_with_no_row_in_range_has_no_first_and_last(q, hdb, target, tmp_path):
    """min and max of no event were planned as "0W .. -0W"."""
    late = DAY1 + timedelta(hours=20)
    req = req_for(hdb, target, start=late, end=late + timedelta(hours=1))
    rows = engine.plan(_paths(tmp_path), req)["rows"]
    assert [(r["rows"], r["first"], r["last"]) for r in rows] == [(0, "", "")] * 2
    r = cli("--into-tickerplant", "--hdb", str(hdb), "--port", str(target.port),
            "--from", late.isoformat(), "--to", req.end.isoformat())  # fmt: skip
    assert "crypto_book: 0 rows\n" in r.stdout, r.output


def test_a_range_that_holds_no_row_plans_none(q, hdb, tmp_path):
    """OPSSCR-5: a range with no partition in it had no plan rows, and their sum was q's 'type."""
    later = DAY2 + timedelta(days=30)
    req = req_for(hdb, None, port=free_port(), start=later, end=later + timedelta(days=1))
    plan = engine.plan(_paths(tmp_path), req)
    assert plan["total_rows"] == 0 and plan["rows"] == [] and plan["partitions"] == []


def test_an_hdb_under_a_directory_with_a_space_is_read(q, hdb, tmp_path):
    """OPSSCR-3: q's \\l refuses a path holding a space ('nyi on KDB-X)."""
    spaced = tmp_path / "with space" / "hdb"
    spaced.parent.mkdir()
    hdb.rename(spaced)
    plan = engine.plan(_paths(tmp_path), req_for(spaced, None, port=free_port()))
    assert plan["total_rows"] == 48


def test_the_options_of_the_other_mode_are_refused(q, hdb, said):
    for argv, why in (
        (
            ("--into-tickerplant", "--tplogdir", "/x", "--date", "2026-11-17", "--port", "9"),
            "log replay",
        ),
        (("--speed", "2", "--date", "2026-11-17"), "--speed is for --into-tickerplant"),
        (("--into-tickerplant", "--port", "9"), "name the range to replay"),
        (
            (
                "--into-tickerplant",
                "--hdb",
                str(hdb),
                "--date",
                "2026-11-17",
                "--port",
                "9",
                "--speed",
                "-1",
            ),
            "",
        ),
    ):
        r = cli(*argv)
        assert r.exit_code != 0, argv
        assert why in "\n".join(said) + r.output, argv


def test_a_refused_batch_is_a_drop_and_the_run_goes_on(q, hdb, tmp_path):
    target = Double(q[1], tmp_path, reject=TRADES)
    try:
        res = engine.apply(_paths(tmp_path), req_for(hdb, target, end=DAY1 + timedelta(days=1)))
        assert res["state"] == "completed" and res["rows"] == {BOOK: 12}
        assert res["drops"] == {TRADES: 12}
        doc = cli_replay.result_doc(req_for(hdb, target), res)
        assert doc["ok"] is False and doc["drops"] == {TRADES: 12}
        cli_replay.print_result(doc)
    finally:
        target.stop()


def test_a_connection_lost_mid_run_fails_it_with_the_point_to_resume_from(q, hdb, tmp_path):
    target = Double(q[1], tmp_path)
    threading.Timer(0.7, target.stop).start()
    res = engine.apply(
        _paths(tmp_path), req_for(hdb, target, end=DAY1 + timedelta(seconds=12), speed=2.0)
    )
    assert res["state"] == "failed" and "connection to the tickerplant was lost" in res["reason"]
    assert res["resume_from"] > "2026.11.17D00:00:00"
    doc = cli_replay.result_doc(req_for(hdb, target), res)
    assert doc["ok"] is False and "--from " + res["resume_from"] in doc["resume"]


def test_a_symbol_past_the_sym_file_fails_the_run_and_is_not_published_blank(
    q, hdb, target, tmp_path
):
    """A position past the end of sym was published, and stored by the target, as the blank
    symbol, and the run said completed."""
    f = tmp_path / "cut.q"
    f.write_text('f:hsym `$getenv[`HDB],"/sym"; f set 1#get f; exit 0\n')
    run_q(q[1], f, {"HDB": str(hdb)})
    res = engine.apply(_paths(tmp_path), req_for(hdb, target))
    assert res["state"] == "failed", res
    assert "a batch could not be read: " in res["reason"] and "entries of `sym" in res["reason"]


def test_a_progress_line_names_the_event_time_rows_and_lag(monkeypatch):
    lines: list[str] = []
    monkeypatch.setattr(cli_replay, "say", lines.append)
    row = {"event_time": "2026.11.17D00:00:02", "rows": {BOOK: 3, TRADES: 2}, "max_lag_ms": 7.25}
    cli_replay.progress(row)
    cli_replay.progress({**row, "rows": {}})
    assert lines == [
        f"  at 2026.11.17D00:00:02: {BOOK} 3, {TRADES} 2; max lag 7.2 ms",
        "  at 2026.11.17D00:00:02: none yet; max lag 7.2 ms",
    ]


def test_the_script_takes_exactly_the_seventeen_arguments_its_header_lists(q, hdb, tmp_path):
    """OPSSCR-5: the header lists seventeen arguments; one fewer (the password
    variable dropped) or one more is refused by name, never run."""
    full = engine._argv(req_for(hdb, None, port=free_port()), "plan")
    assert len(full) == 17
    for argv in (full[:-1], [*full, "extra"]):
        out = subprocess.run(
            [str(q[1]), str(ROOT / "scripts" / engine.SCRIPT), *argv, "-q"],
            capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL,
            check=False, cwd=ROOT,
        )  # fmt: skip
        assert out.returncode == 1, (len(argv), out.stdout + out.stderr)
        assert "needs 17 arguments" in out.stderr, out.stderr


_MIDNIGHT = """
r:hsym `$"{root}";
(` sv .Q.par[r;2026.01.01;`t],`) set ([] time:2026.01.01D23:59:59.0 2026.01.01D23:59:59.99;
    source_time:2026.01.01D23:59:59.0 2026.01.02D00:00:00.5; x:1 2);
(` sv .Q.par[r;2026.01.02;`t],`) set ([] time:2026.01.02D00:00:01 2026.01.02D00:00:02;
    source_time:2026.01.02D00:00:01 2026.01.02D00:00:02; x:3 4);
system "l scripts/hdb/replay_hdb.q";
.qrph.open "{root}";
.qrph.check_ns:0;
sent:(); arm:1b; stopf:"{stop}";
.qrph.send:{{[c;d;ti;rws] r:.qrph.fetch[`t;d;rws;`source_time`x]; `sent set sent,r`x;
    if[arm and 1=count sent; (hsym `$stopf) 0: enlist "stop"]; 1b}};
base:`tabs`first`last`lo`hi`thr`speed`maxrows`stopfile`stopat`every!(enlist `t;2026.01.01;
    2026.01.02;2026.01.01D00:00;0Wp;2026.01.01D00:00;0f;1;stopf;0Np;0f);
o1:.qrph.apply base;
arm:0b; hdel hsym `$stopf; s1:sent; sent:();
res:"P"$o1`resume_from;
o2:.qrph.apply base,`first`lo`thr!(`date$res;res;res);
-1 "first=",(" " sv string s1),"|rest=",(" " sv string sent),"|state=",string o1`state;
exit 0
"""


def test_a_stop_is_never_taken_where_the_named_from_would_lose_a_row(q, tmp_path):
    """GH2-7: a row filed the day before its source_time (just past midnight)
    is not where a --from reads from, so a stop asked for there is taken at
    the next event filed on its own date: the resumed run sends exactly the rest."""
    script = tmp_path / "midnight.q"
    script.write_text(_MIDNIGHT.format(root=tmp_path / "hdb", stop=tmp_path / "stop"))
    out = run_q(q[1], script, dict(os.environ))
    line = next(ln for ln in out.splitlines() if ln.startswith("first="))
    assert line == "first=1 2|rest=3 4|state=stopped", out


_EARLIER_NEXT = """
r:hsym `$"{root}";
mk:{{[st;v] ([] time:st; source_time:st; x:v)}};
(` sv .Q.par[r;2026.09.16;`t],`) set mk[2026.09.16D23:59:59.000 2026.09.16D23:59:59.995;1 3];
(` sv .Q.par[r;2026.09.17;`t],`) set mk[2026.09.16D23:59:59.990 2026.09.17D00:00:01;2 4];
system "l scripts/hdb/replay_hdb.q";
.qrph.open "{root}";
.qrph.check_ns:0;
sent:(); stopping:1b;
.qrph.send:{{[c;d;ti;rws] r:.qrph.fetch[`t;d;rws;`source_time`x]; `sent set sent,r`x; 1b}};
.qrph.stop_reason:{{[c] $[stopping and 1<=count sent; "stop"; ""]}};
base:`tabs`first`last`lo`hi`thr`speed`maxrows`stopfile`stopat`every!(enlist `t;2026.09.16;
    2026.09.17;2026.09.16D00:00;0Wp;2026.09.16D00:00;0f;1;"";0Np;0f);
o1:.qrph.apply base;
stopping:0b; s1:sent; sent:();
res:"P"$o1`resume_from;
o2:.qrph.apply base,`first`lo`thr!(`date$res;res;res);
-1 "first=",(" " sv string s1),"|rest=",(" " sv string sent);
exit 0
"""


def test_a_stop_is_never_taken_where_a_later_partition_holds_an_earlier_event(q, tmp_path):
    """Q2: the next partition holds an event (…59.990) earlier than the one a stop would resume
    from (…59.995); the resumed run cuts every partition at its --from and would skip it."""
    script = tmp_path / "earlier_next.q"
    script.write_text(_EARLIER_NEXT.format(root=tmp_path / "hdb"))
    out = run_q(q[1], script, dict(os.environ))
    line = next(ln for ln in out.splitlines() if ln.startswith("first="))
    sent = set(line.removeprefix("first=").replace("|rest=", " ").split())
    assert sent == {"1", "2", "3", "4"}, out


_SENT_LATER_BEFORE = """
r:hsym `$"{root}";
(` sv .Q.par[r;2026.01.01;`t],`) set ([] time:enlist 2026.01.01D23:59:59;
    source_time:enlist 2026.01.02D00:00:05; x:enlist 1);
ts:2026.01.02D00:00:01 2026.01.02D00:00:02 2026.01.02D00:00:10;
(` sv .Q.par[r;2026.01.02;`t],`) set ([] time:ts; source_time:ts; x:2 3 4);
system "l scripts/hdb/replay_hdb.q";
.qrph.open "{root}";
.qrph.check_ns:0;
sent:();
.qrph.send:{{[c;d;ti;rws] r:.qrph.fetch[`t;d;rws;`source_time`x]; `sent set sent,r`x; 1b}};
.qrph.stop_reason:{{[c] $[2<=count sent; "stop"; ""]}};
base:`tabs`first`last`lo`hi`thr`speed`maxrows`stopfile`stopat`every!(enlist `t;2026.01.01;
    2026.01.02;2026.01.01D00:00;0Wp;2026.01.01D00:00;0f;1;"";0Np;0f);
o1:.qrph.apply base;
s1:sent; sent:(); .qrph.stop_reason:{{[c] ""}};
res:"P"$o1`resume_from;
o2:.qrph.apply base,`first`lo`thr!(`date$res;res;res);
-1 "first=",(" " sv string s1),"|rest=",(" " sv string sent);
exit 0
"""


def test_a_stop_is_never_taken_below_an_event_an_earlier_partition_sent(q, tmp_path):
    """A row filed the day before with a source_time past midnight (…00:05) is sent before the
    next day's 00:01 and 00:02: a stop at 00:02 resumes by re-reading the day before, and sent
    it again. The stop is judged against the latest event sent, not the last."""
    script = tmp_path / "sent_later.q"
    script.write_text(_SENT_LATER_BEFORE.format(root=tmp_path / "hdb"))
    out = run_q(q[1], script, dict(os.environ))
    line = next(ln for ln in out.splitlines() if ln.startswith("first="))
    first, rest = (x.split() for x in line.removeprefix("first=").split("|rest="))
    assert sorted(first + rest) == ["1", "2", "3", "4"], out


_FAILED_SEND = """
r:hsym `$"{root}";
(` sv .Q.par[r;2026.01.02;`t],`) set ([] time:{t2}; source_time:{s2}; x:{x2});
(` sv .Q.par[r;2026.01.03;`t],`) set ([] time:2026.01.03D00:00:01 2026.01.03D00:00:02;
    source_time:2026.01.02D00:00:05 2026.01.03D00:00:02; x:8 9);
system "l scripts/hdb/replay_hdb.q";
.qrph.open "{root}";
calls:0;
.qrph.send:{{[c;d;ti;rws] `calls set calls+1;
    if[calls=2; .qrph.reason:"the connection to the tickerplant was lost"; :0b]; 1b}};
o:.qrph.apply `tabs`first`last`lo`hi`thr`speed`maxrows`stopfile`stopat`every!(enlist `t;
    2026.01.02;2026.01.03;2026.01.02D00:00;0Wp;2026.01.02D00:00;0f;1;"";0Np;0f);
-1 "state=",string[o`state],"|resume=",(o`resume_from),"|reason=",o`reason;
exit 0
"""


@pytest.mark.parametrize(
    ("day", "why"),
    [
        # a later partition holds an event (…00:05) before the failed batch's (…00:10)
        (("2026.01.02D00:00:01 2026.01.02D00:00:10", "1 2"), "a partition still to come"),
        # the failed batch is in the microsecond of a batch already confirmed
        (("2026.01.02D00:00:01 2026.01.02D00:00:01", "1 2"), "already sent"),
    ],
)
def test_a_failed_send_names_no_resume_point_where_a_stop_would_not_be_taken(q, tmp_path, day, why):
    """A resume point from a failed send obeys the stop's rules: from …00:10 the resumed run
    lost the later partition's …00:05; from a tie it sent the confirmed batch again."""
    times, xs = day
    script = tmp_path / "failed.q"
    script.write_text(_FAILED_SEND.format(root=tmp_path / "hdb", t2=times, s2=times, x2=xs))
    out = run_q(q[1], script, dict(os.environ))
    line = next(ln for ln in out.splitlines() if ln.startswith("state="))
    assert line.startswith("state=failed|resume=|reason="), out
    assert "no --from resumes it exactly" in line and why in line, out


_PACED_STOP = """
r:hsym `$"{root}";
(` sv .Q.par[r;2026.01.02;`t],`) set ([] time:2026.01.02D00:00:01 2026.01.02D00:00:10;
    source_time:2026.01.02D00:00:01 2026.01.02D00:00:10; x:1 2);
(` sv .Q.par[r;2026.01.03;`t],`) set ([] time:2026.01.03D00:00:01 2026.01.03D00:00:02;
    source_time:2026.01.02D00:00:05 2026.01.03D00:00:02; x:8 9);
system "l scripts/hdb/replay_hdb.q";
.qrph.open "{root}";
sent:();
.qrph.send:{{[c;d;ti;rws] r:.qrph.fetch[`t;d;rws;`source_time`x]; `sent set sent,r`x; 1b}};
/ paced at 10x, a stop time passing while the run waits out the 0.9 s before x=2
base:`tabs`first`last`lo`hi`thr`speed`maxrows`stopfile`stopat`every!(enlist `t;2026.01.02;
    2026.01.03;2026.01.02D00:00;0Wp;2026.01.02D00:00;10f;1;"";.z.p+0D00:00:00.3;0f);
f:"{root}.stop"; setenv[`UQF_STOP_FILE;f];
{signal}
o1:.qrph.apply base;
if[not ()~key hsym `$f; hdel hsym `$f];
s1:sent; sent:();
res:"P"$o1`resume_from;
o2:.qrph.apply base,`first`lo`thr`stopat`speed!(`date$res;res;res;0Np;0f);
-1 "first=",(" " sv string s1),"|rest=",(" " sv string sent);
exit 0
"""


@pytest.mark.parametrize(
    "signal",
    ["", 'base[`stopat]:0Np; system "(sleep 0.3; touch ",f,") > /dev/null 2>&1 &";'],
    ids=["a stop time", "a signalled uqs"],
)
def test_a_paced_stop_is_never_taken_where_a_later_partition_holds_an_earlier_event(
    q, tmp_path, signal
):
    """Q2 for the paced wait: a stop taken while waiting for …00:10 resumed from it, and the
    next partition's …00:05 (x=8) was never sent."""
    script = tmp_path / "paced.q"
    script.write_text(_PACED_STOP.format(root=tmp_path / "hdb", signal=signal))
    out = run_q(q[1], script, dict(os.environ))
    line = next(ln for ln in out.splitlines() if ln.startswith("first="))
    first, rest = (x.split() for x in line.removeprefix("first=").split("|rest="))
    assert sorted(first + rest) == ["1", "2", "8", "9"], out


#: An HDB a stack rolling at 21:00 UTC (17:00 New York) wrote: each partition is the plant's
#: day, so the evening before its date is in it. One trade at 22:00 and one at 10:00 UTC on
#: each of the 9th and the 10th.
ROLLED = r"""
r:hsym `$getenv`HDB;
w:{[r;d;ts]
    n:count ts;
    t:([] time:ts; source_time:ts; venue:n#`BNC; sym:n#`AAA; side:n#1j;
        price:100e0+til n; size:n#1e0; trade_id:string til n);
    `crypto_public_trades set `sym xasc t;
    .Q.dpft[r;d;`sym;`crypto_public_trades]};
w[r;2026.12.10;2026.12.09D22:00:00 2026.12.10D10:00:00];
w[r;2026.12.11;2026.12.10D22:00:00 2026.12.11D10:00:00];
exit 0
"""


def test_a_range_is_replayed_whole_from_an_hdb_rolling_before_utc_midnight(q, tmp_path):
    """X04 (#3516): the partitions read were the UTC dates of the range's ends, so the 22:00 of
    the 10th, filed in partition 2026.12.11 by a plant rolling at 21:00 UTC, was never read."""
    root, script = tmp_path / "rolled", tmp_path / "rolled.q"
    script.write_text(ROLLED)
    run_q(q[1], script, {**os.environ, "HDB": str(root)})
    start, end = datetime(2026, 12, 10, tzinfo=UTC), datetime(2026, 12, 11, tzinfo=UTC)
    target = Double(q[1], tmp_path)
    try:
        req = req_for(root, target, tables=(TRADES,), start=start, end=end)
        plan = engine.plan(_paths(tmp_path), req)
        res = engine.apply(_paths(tmp_path), req)
        assert plan["total_rows"] == 2
        assert [(p["partition"], p["rows"]) for p in plan["rows"]] == [
            ("2026.12.10", 1),
            ("2026.12.11", 1),
        ], "the partitions read only for reach, holding nothing in range, are no plan rows"
        assert res["rows"] == {TRADES: 2}
        assert res["first_event"] == "2026.12.10D10:00:00.000000000"
        assert res["last_event"] == "2026.12.10D22:00:00.000000000"
    finally:
        target.stop()


@pytest.mark.parametrize("speed", [float("inf"), float("nan")])
def test_a_speed_that_is_not_finite_is_refused(tmp_path, speed):
    """`--speed inf` passed min=0, and q's JSON printed its 0w as a bare `inf`: a traceback."""
    (tmp_path / "hdb").mkdir()
    req = req_for(tmp_path / "hdb", None, speed=speed, port=1)
    with pytest.raises(UqsError, match=r"^--speed must be a finite number"):
        engine.validate(req)


@pytest.mark.parametrize("given", [["trade, quote"], ["trade", " quote "], ["trade,,quote,"]])
def test_a_table_list_is_stripped_of_its_spaces(given):
    """#3182: `--table "trade, quote"` named " quote", which no HDB holds."""
    from uqs.cli.data.hdb_scope import tables_given

    assert tables_given(given) == ["trade", "quote"]
    assert cli_replay._local_tables(given) == ("trade", "quote")
