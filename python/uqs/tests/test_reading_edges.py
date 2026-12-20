"""Reading logs, q output and status files at their edges (hunt 1219).

One test per bug. Files are written by hand under tmp dirs; no stack, no port, no q.
"""

from __future__ import annotations

import asyncio
import io
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest
from attach_backfill_support import UQF_ROOT
from rich.console import Console
from typer.testing import CliRunner

from uqs import cli, mcp_child, mcp_server
from uqs.cli.connector import connector_logs
from uqs.cli.fleet.logs import lines_document
from uqs.cli.job import runs as cli_runs
from uqs.cli.target import target_tunnel
from uqs.paths import UqsError, default_paths, paths_for_root
from uqs.stack import attached_logs, backfill_status, follow, log_follow, logs, runs, stream_health
from uqs.stack.heartbeat_failure import heartbeat_failure

ERROR_LINE = "2026.09.01D10:00:00.000000000|h|rdb|rdb1|ERROR|main|boom"


def _until(cond, timeout: float = 5.0) -> None:
    deadline = time.monotonic() + timeout
    while not cond():
        assert time.monotonic() < deadline, "timed out"
        time.sleep(0.01)


def _follow_thread(path: Path, out: io.StringIO, stop: threading.Event) -> threading.Thread:
    thread = threading.Thread(
        target=follow.follow,
        args=(path, 10, out),
        kwargs={"stop": stop.is_set, "poll": 0.01},
        daemon=True,
    )
    thread.start()
    return thread


# 1: a backtrace line with six bars is no record
def test_a_q_backtrace_line_with_bars_is_kept_after_the_error_it_follows(tmp_path):
    backtrace = "  [1]  /x/f.q:12: f:{a|b|c|d|e|f|g}"
    assert logs.parse_log_line(backtrace) is None
    (tmp_path / "out_rdb1.log").write_text(f"{ERROR_LINE}\n{backtrace}\n^\n")
    records = logs._recent_records([tmp_path / "out_rdb1.log"], 10, None)
    assert [r["message"] for r in records] == ["boom", backtrace, "^"]
    assert records[1]["unleveled"] and records[1]["time"] == records[0]["time"]


# 2 and 8: a bare "\r" does not end a line
def test_a_followed_line_holding_a_bare_cr_stays_whole(tmp_path):
    path = tmp_path / "out_p.log"
    path.write_bytes(b"first\n")
    out, stop = io.StringIO(), threading.Event()
    thread = _follow_thread(path, out, stop)
    _until(lambda: "first\n" in out.getvalue())
    with path.open("ab") as f:
        f.write(b"row a\rb\r\nnext\n")
    _until(lambda: out.getvalue().endswith("next\n"))
    stop.set()
    thread.join(timeout=5)
    assert out.getvalue() == "first\nrow a\rb\r\nnext\n"


def test_connector_logs_keeps_a_cr_progress_line_whole(tmp_path, monkeypatch):
    path = tmp_path / "feed.log"
    path.write_bytes(b"progress 10%\r20%\r30%\ndone\n")
    monkeypatch.setattr(connector_logs, "_log_path", lambda name: path)
    shown = []
    monkeypatch.setattr(connector_logs, "emit", shown.append)
    connector_logs.logs("feed", follow=False, lines=5, as_json=True)
    assert [x["message"] for x in shown[0]["lines"]] == ["progress 10%\r20%\r30%", "done"]


# 3: attached --follow prints one record, not one per \x1c
def test_an_attached_stream_does_not_split_a_record_at_x1c(tmp_path, monkeypatch):
    path = tmp_path / "w-20261219T100000000000.log"
    path.write_text("cell a\x1cb c\n", newline="")
    shown = []
    monkeypatch.setattr(logs, "log_sink", lambda: None)
    monkeypatch.setattr(logs, "emit", lambda sink, rec, level: shown.append(rec["message"]))
    attached_logs.stream(path, "w", until=lambda: True, poll=0.01)
    assert shown == ["cell a\x1cb c"]


# 4: a stream_health record of an odd shape shows a dash
@pytest.mark.parametrize(
    ("record", "cell"),
    [
        ({"pid": None}, "-"),
        ({"pid": "12a"}, "-"),
        ({"pid": 123, "failing": True}, "failing (?)"),
        ({"pid": 123, "failing": True, "failed": None}, "failing (?)"),
    ],
)
def test_a_stream_health_cell_survives_an_odd_record(record, cell):
    assert stream_health.cell(record, "123") == cell


# 5 and 9: a followed continuation line is the process's, and a late log is awaited
def test_a_log_that_appears_late_is_followed_and_its_q_error_names_the_process(
    tmp_path, monkeypatch
):
    late = tmp_path / "out_wdb1.log"
    monkeypatch.setattr(logs, "log_sink", lambda: None)
    shown = []

    def emit(sink, rec, level):
        shown.append((rec["procname"], rec["message"]))
        if len(shown) == 3:
            raise KeyboardInterrupt

    monkeypatch.setattr(logs, "emit", emit)
    threading.Timer(
        0.8,
        late.write_bytes,
        args=(f"{ERROR_LINE.replace('rdb1', 'wdb1')}\n'type\na\rb\n".encode(),),
    ).start()
    log_follow.follow_files([], None, awaited=[late], await_seconds=None)
    assert shown == [("wdb1", "boom"), ("wdb1", "'type"), ("wdb1", "a\rb")]


def test_follow_logs_waits_for_a_missing_log_without_a_cap(tmp_path, monkeypatch):
    present, missing = tmp_path / "out_a.log", tmp_path / "err_a.log"
    present.write_text("")
    seen = {}
    monkeypatch.setattr(logs, "resolve_procnames", lambda paths, procs: ["a"])
    monkeypatch.setattr(logs, "_expected_log_files", lambda paths, names: [present, missing])
    monkeypatch.setattr(log_follow, "follow_files", lambda *a, **kw: seen.update(kw))
    log_follow.follow_logs(default_paths(), "a")
    assert seen["awaited"] == [missing] and seen["await_seconds"] is None


# 7: of two files for one process, the live writer's wins whatever the names sort to
def test_a_stale_stream_health_file_does_not_replace_the_live_writer(tmp_path, monkeypatch):
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path))
    live = {"process": "fx1", "pid": os.getpid(), "failing": True, "failed": 3, "at": "a"}
    stale = {"process": "fx1", "pid": 2**22 + 1, "failing": False, "failed": 0, "at": "b"}
    for name, record in (("fx_feed", live), ("old_fx_feed", stale)):
        (tmp_path / f"stream_health_{name}.txt").write_text(__import__("json").dumps(record))
    (record,) = stream_health.read(default_paths()).values()
    assert record["pid"] == os.getpid()
    assert stream_health.cell(record, str(os.getpid())) == "failing (3)"


# 9 (findings 9 and 12): "\n" only
def test_a_result_line_holding_u2028_is_read_whole(tmp_path):
    log = tmp_path / "w-1.log"
    log.write_text('RESULT {"state": "failed", "error": "bad row\u0085x"}\n')
    assert backfill_status.result_line(log)["error"] == "bad row\u0085x"


def test_a_q_answer_holding_u2028_is_found(tmp_path, monkeypatch):
    answer = '[{"text":"a b"}]\n'
    monkeypatch.setattr(
        runs.subprocess,
        "run",
        lambda *a, **kw: subprocess.CompletedProcess(a, 0, stdout=answer, stderr=""),
    )
    got = runs._query(default_paths(), "x", tmp_path, False, (), Path("q"), {})
    assert got == [{"text": "a b"}]


# 10: the repeated hour after a clock change
def test_an_mtime_in_the_repeated_hour_keeps_its_offset(tmp_path, monkeypatch):
    monkeypatch.setenv("TZ", "America/New_York")
    time.tzset()
    try:
        path = tmp_path / "err_rdb1.log"
        path.write_text("'type\n")
        instant = 1793860200  # 2026-11-01T06:30Z, the second 01:30 in New York
        os.utime(path, (instant, instant))
        records = logs._recent_records([path], 20, None)
        assert lines_document(records)["lines"][0]["time"].endswith("-05:00")
    finally:
        monkeypatch.undo()
        time.tzset()


# 11: a spool import's log is no worker's run
def test_a_receiver_import_log_is_no_workers_run(tmp_path, monkeypatch):
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "status"))
    state = tmp_path / "status" / "attached" / "pb-0123456789ab" / "logs"
    state.mkdir(parents=True)
    (state / "deals.receiver-import-20261219T100000000000.log").write_text('IMPORT {"n": 1}\n')
    rows = backfill_status.rows(paths_for_root(UQF_ROOT))
    assert all("receiver-import" not in row["worker"] for row in rows)
    run = attached_logs.RunLog(Path("x"), "deals.receiver-import", "s", "i")
    assert attached_logs.parser(run)("a")["proctype"] == "receiver"


# 13: server text is printed as it is
def test_a_tunnel_check_error_is_printed_literally(monkeypatch):
    sink = io.StringIO()
    monkeypatch.setattr(target_tunnel, "console", Console(file=sink, width=200))
    for text in ("[prod] authorised use only", "[/srv/uqf] is not a release"):
        target_tunnel._show({"target": "uat", "ssh": "u@h", "error": text, "category": "ssh"})
        assert text in sink.getvalue()


# 14: q's crash newlines do not eat an attached run's tail
def test_an_attached_history_skips_trailing_blank_lines(tmp_path):
    log = tmp_path / "w-20261219T100000000000.log"
    log.write_text("window 1 done\nwindow 2 failed\n'type\n" + "\n" * 5)
    run = attached_logs.RunLog(log, "w", "20261219T100000000000", "i")
    got = [r["message"] for r in attached_logs._history(run, 3)]
    assert got == ["window 1 done", "window 2 failed", "'type"]


# 15: one unreadable owner record does not stop the ledgers being read
def test_an_unreadable_owner_record_leaves_the_state_dirs_readable(tmp_path, monkeypatch):
    from uqs.attach import backfill_owner, config

    state = tmp_path / "state"
    monkeypatch.setattr(cli_runs, "_paths", lambda: default_paths())
    monkeypatch.setattr(
        backfill_owner, "active", lambda attach: [{"worker": "w", "file": "f", "unreadable": True}]
    )
    monkeypatch.setattr(attached_logs, "state_dirs", lambda paths, attach: [state])
    monkeypatch.setattr(config, "load", lambda attach: pytest.fail("a state dir was found"))
    assert cli_runs._where("pb") == [{"directory": state}]


# 16: a refused q login is told by its type
def test_a_refused_q_login_is_access():
    class KolaAuthError(Exception):
        pass

    assert heartbeat_failure(KolaAuthError("Wrong credential.")) == "access"


def test_kolas_own_timeouts_are_classed_as_timeout():
    """What kola raises when q does not answer within `timeout` (health #6): both read as
    "error", while a refused port says "Connection refused (os error 61)". "Not
    Connected." is also what a peer closing straight after the handshake gives, at once:
    a timeout only once the timeout has run out."""

    class KolaIOError(Exception):
        pass

    silent = KolaIOError("Resource temporarily unavailable (os error 35)")
    assert heartbeat_failure(silent) == "timeout"
    gone = KolaIOError("Not Connected.")
    assert heartbeat_failure(gone, elapsed=2.0, timeout=2) == "timeout"
    assert heartbeat_failure(gone, elapsed=0.01, timeout=2) == "error"
    assert heartbeat_failure(gone) == "error"
    assert heartbeat_failure(KolaIOError("Connection refused (os error 61)")) == "refused"


# 17: half a character is held back
def test_a_character_flushed_in_halves_is_read_whole(tmp_path):
    path = tmp_path / "out_p.log"
    path.write_bytes(b"line one\nline two caf\xc3")
    out, stop = io.StringIO(), threading.Event()
    thread = _follow_thread(path, out, stop)
    _until(lambda: "line one\n" in out.getvalue())
    time.sleep(0.1)  # polled at the dangling byte
    with path.open("ab") as f:
        f.write(b"\xa9 done\n")
    _until(lambda: out.getvalue().endswith("done\n"))
    stop.set()
    thread.join(timeout=5)
    assert out.getvalue() == "line one\nline two café done\n"


# 18: a timed-out call stops the child's group, and is answered at the limit
def test_a_timed_out_mcp_call_stops_the_helper_the_child_started(tmp_path, monkeypatch):
    pidfile = tmp_path / "pid"
    code = (
        "import subprocess, sys, time\n"
        "p = subprocess.Popen(['sleep', '60'])\n"
        "open(sys.argv[1], 'w').write(str(p.pid))\n"
        "time.sleep(60)\n"
    )
    monkeypatch.setattr(
        mcp_child, "child_argv", lambda argv: [sys.executable, "-c", code, str(pidfile)]
    )
    monkeypatch.setenv(mcp_child.TIMEOUT_ENV, "1")
    started = time.monotonic()
    with pytest.raises(UqsError, match="did not finish"):
        asyncio.run(mcp_server.run_child(["x"]))
    assert time.monotonic() - started < mcp_child.GRACE
    helper = int(pidfile.read_text())
    _until(lambda: not _alive(helper))


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


# the extra: a field given twice is a usage error
def test_target_set_with_a_field_twice_is_a_usage_error():
    result = CliRunner().invoke(cli.app, ["target", "set", "nosuch", "a=1", "a=2"])
    assert result.exit_code == 2
