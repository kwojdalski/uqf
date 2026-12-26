"""What each reporting command's `--json` document holds (#1731).

test_json_stdout.py holds that stdout is exactly one document, refusals
included, by running each command for real; these hold the document's SHAPE on
the path that answers, with the stack's reads replaced: the records a script
reads must carry what the table shows, under snake_case keys.
"""

from __future__ import annotations

import dataclasses
import json
import subprocess
from datetime import UTC, datetime
from types import SimpleNamespace

import polars as pl
import pytest
from typer.testing import CliRunner

from uqs import cli, qjson
from uqs.checks import schema_view
from uqs.cli.common import json_out
from uqs.cli.connector import external
from uqs.cli.job import gaps as gaps_cli
from uqs.cli.summary import graph as graph_cli
from uqs.cli.summary import summary_table
from uqs.deploy import control, history, verify
from uqs.interpreter import q_interpreter
from uqs.model.process_graph import Node
from uqs.stack import attached_logs, runtime, stream_preview, table_export
from uqs.stack import gateway as stack_gateway
from uqs.stack import logs as stack_logs
from uqs.stack import procs as stack_procs
from uqs.stack import runs as stack_runs
from uqs.stack import uptime as stack_uptime

runner = CliRunner()


def _doc(argv: list[str]) -> dict:
    result = runner.invoke(cli.app, [*argv, "--json"])
    assert result.exit_code == 0, result.output
    return json.loads(result.stdout)


# ------------------------------------------------------------------ the pieces


def test_snake_turns_column_titles_into_keys():
    assert [json_out.snake(k) for k in ("PortSource", "Depends on", "PID", "run_id")] == [
        "port_source",
        "depends_on",
        "pid",
        "run_id",
    ]


def test_plain_makes_a_kola_table_records_and_a_null_null():
    """kola hands a float 0n over as a null, not a NaN."""
    frame = pl.DataFrame({"sym": ["a"], "px": [None]}, schema={"sym": pl.String, "px": pl.Float64})
    assert json_out.plain({"t": frame}) == {"t": [{"sym": "a", "px": None}]}


needs_q = pytest.mark.skipif(q_interpreter() is None, reason="no q interpreter")


def _through_kola(tmp_path, table: str) -> pl.DataFrame:
    """`table`, a q expression, evaluated by a real q and read back by kola's
    own decoder: the frame `uqs query` gets, short of the socket."""
    import kola

    script = tmp_path / "t.q"
    script.write_text(f'(hsym `$"{tmp_path}/t") set {table};\nexit 0\n')
    q = q_interpreter()
    done = subprocess.run([str(q), str(script), "-q"], capture_output=True, text=True, timeout=60)
    assert done.returncode == 0, done.stdout + done.stderr
    return kola.read_binary6(str(tmp_path / "t"))


@needs_q
def test_a_q_table_reaches_json_with_its_nanoseconds_and_its_infinities(tmp_path):
    """`uqs query --json` and MCP `query` cut every timestamp to the
    microsecond, printed a timespan below one as 0:00:00, and made a float
    0w and 0n alike null (#2874)."""
    frame = _through_kola(
        tmp_path,
        "([] time:(2026.09.13D06:30:00.123456700;2026.09.13D06:30:00.123456800;0Wp;0Np);"
        " left:(0D00:00:00.000000001;0Wn;0Nn;neg 0Wn); price:1.23456789 0w 0n -0w;"
        " size:9007199254740993 1 2 3)",
    )
    rows = json_out.plain({"result": json_out.Verbatim(frame)})["result"]
    assert [r["time"] for r in rows] == [
        "2026-09-13T06:30:00.123456700+00:00",
        "2026-09-13T06:30:00.123456800+00:00",
        "inf",
        None,
    ]
    assert [r["left"] for r in rows] == [1, "inf", None, "-inf"], "a timespan in nanoseconds"
    assert [r["price"] for r in rows] == [1.23456789, "inf", None, "-inf"]
    assert rows[0]["size"] == 9007199254740993


@needs_q
def test_an_integral_infinity_survives_kola_as_a_float_one(tmp_path):
    """kola makes a long 0W, -0W and 0N all null, so `--json` asks q for the
    result through `qjson.carried`: a column holding an infinity as floats,
    every other column as it was (#2874)."""
    frame = _through_kola(tmp_path, qjson.carried('([] n:5 0W 0N -0W; i:"i"$1 0W 2 3; m:1 2 3 4)'))
    rows = json_out.plain(json_out.Verbatim(frame))
    assert [r["n"] for r in rows] == [5.0, "inf", None, "-inf"]
    assert [r["i"] for r in rows] == [1.0, "inf", 2.0, 3.0]
    assert [r["m"] for r in rows] == [1, 2, 3, 4], "a column with no infinity keeps its type"


def test_a_summary_row_loses_its_markup_and_lists_its_graph():
    row = {
        "Process": "rdb1",
        "PID": "",
        "Port": "[dim]6002[/]",
        "Inputs": "quote, trade,\nfx_book",
        "Depends on": "[dim]-[/]",
        "Responds": "-",
    }
    assert summary_table.record(row) == {
        "process": "rdb1",
        "pid": None,
        "port": 6002,
        "inputs": ["quote", "trade", "fx_book"],
        "depends_on": [],
        "responds": None,
    }


def test_the_graph_is_nested_records():
    trees = [Node("stp1", (), False, [Node("rdb1", ("quote",), False, [])])]
    assert graph_cli.tree_records(trees, {"stp1": "up"}) == [
        {
            "process": "stp1",
            "status": "up",
            "tables": [],
            "repeat": False,
            "children": [
                {
                    "process": "rdb1",
                    "status": None,
                    "tables": ["quote"],
                    "repeat": False,
                    "children": [],
                }  # fmt: skip
            ],
        }
    ]


def test_an_external_source_is_typed_not_a_process_name():
    """cliout#8: "(crypto_trades: external)" read as a process every command refuses."""
    trees = [Node("(t: external)", (), False, [Node("a1", ("t",), False, [])])]
    [doc] = graph_cli.tree_records(trees, {})
    assert "process" not in doc and doc["external"] == "t"
    assert doc["children"][0]["process"] == "a1"
    row = {"Process": "a1", "Depends on": "b1, (t: external)"}
    assert summary_table.record(row)["depends_on"] == ["b1", {"external": "t"}]


# ---------------------------------------------------------------- the commands


def test_job_runs_list_prints_runs_with_whole_counts(monkeypatch):
    monkeypatch.setattr(
        stack_runs, "history", lambda *_a, **_k: [{"run_id": "r1", "rows_published": 4.0}]
    )
    (run,) = _doc(["job", "runs", "list"])["runs"]
    assert run["run_id"] == "r1" and run["rows_published"] == 4
    assert run["status"] is None  # every column, each run


def test_job_runs_audit_prints_facts(monkeypatch):
    monkeypatch.setattr(stack_runs, "audit", lambda *_a: [{"run_id": "r1", "label": "rows"}])
    doc = _doc(["job", "runs", "audit", "d", "--from", "2024-01-01", "--to", "2024-01-02"])
    assert doc["facts"][0]["label"] == "rows"


def test_job_gaps_prints_the_gaps_and_their_refills(monkeypatch):
    hole = {"range_from": "2024-01-01T00:00:00.000000000"}
    holes = [hole | {"range_to": "2024-01-01T01:00:00.000000000"}]
    monkeypatch.setattr(stack_uptime, "gaps", lambda *_a: (holes, {"w_backfill": None}, 2))
    monkeypatch.setattr(gaps_cli, "_plant_day_start", lambda: datetime(2026, 1, 1, tzinfo=UTC))
    doc = _doc(["job", "gaps", "j", "--from", "2024-01-01", "--to", "2024-01-02"])
    # the ledger's .z.p, spelt with its UTC offset (#1882)
    utc = [{k: f"{v}+00:00" for k, v in h.items()} for h in holes]
    assert doc["gaps"] == utc and doc["sessions"] == 2 and doc["refillable"]
    (refill,) = doc["refills"]
    assert refill["job"] == "w_backfill"
    assert refill["command"].startswith("uqs job backfill w_backfill --from ")


def test_job_preview_prints_the_previews_own_result(monkeypatch):
    found = {"job": "f", "state": "previewed", "fetched": 3, "trace": [("INFO", "f", "q")]}
    monkeypatch.setattr(stream_preview, "preview", lambda *_a, **_k: found)
    doc = _doc(["job", "preview", "f"])
    assert doc["fetched"] == 3
    assert doc["trace"] == [{"level": "INFO", "source": "f", "message": "q"}]


def test_connector_status_prints_running_as_a_bool(monkeypatch):
    feed = external.FEEDS["kafka"]
    fields = {"running": "True", "pid": "42", "deduplicated by": "x", "log": "/l"}
    monkeypatch.setitem(
        external.FEEDS, "kafka", dataclasses.replace(feed, status=lambda _paths: fields)
    )
    (status,) = _doc(["connector", "status", "kafka"])["connectors"]
    assert status == {"name": "kafka", "running": True, "pid": 42, "deduplicated_by": "x",
                      "log": "/l"}  # fmt: skip


def test_config_get_prints_fields_or_one_field(monkeypatch):
    row = {"procname": "rdb1", "port": "6002"}
    monkeypatch.setattr(stack_procs, "get_process_config", lambda *_a, **_k: row)
    doc = _doc(["config", "show", "rdb1"])
    assert doc["fields"] == [{"field": "procname", "value": "rdb1"},
                             {"field": "port", "value": 6002}]  # fmt: skip
    assert _doc(["config", "show", "rdb1", "port"])["value"] == 6002


def test_logs_prints_the_lines(monkeypatch):
    line = {"time": "t", "procname": "rdb1", "loglevel": "INFO", "message": "m"}
    monkeypatch.setattr(stack_logs, "get_recent_logs", lambda *_a: [line])
    (got,) = _doc(["logs", "rdb1"])["lines"]
    assert got["message"] == "m" and got["host"] is None
    # #2241: the level is `level`, as the --level that filters it, never TorQ's `loglevel`
    assert got["level"] == "INFO" and "loglevel" not in got
    assert set(json_out.LINE_KEYS) <= got.keys()


def test_logs_attach_prints_the_runs_lines(monkeypatch):
    monkeypatch.setattr(attached_logs, "recent", lambda *_a, **_k: [{"message": "RESULT"}])
    # a run has logged: with none, the attachment itself is looked up first (#3088 item 35)
    monkeypatch.setattr(attached_logs, "run_logs", lambda *_a, **_k: ["run.log"])
    assert _doc(["logs", "--attachment", "a"])["lines"][0]["message"] == "RESULT"


def test_schema_prints_tables_or_named_columns(monkeypatch):
    monkeypatch.setattr(schema_view, "resolve_port", lambda *_a: 6002)
    monkeypatch.setattr(
        schema_view, "overview", lambda *_a, **_k: [{"table": "q", "rows": 0, "columns": 2}]
    )
    assert _doc(["schema"])["tables"] == [{"table": "q", "rows": 0, "columns": 2}]
    monkeypatch.setattr(schema_view, "match_tables", lambda *_a, **_k: ["q"])
    monkeypatch.setattr(
        schema_view, "columns", lambda *_a, **_k: [{"column": "sym", "type": "symbol"}]
    )
    assert _doc(["schema", "q"])["columns"] == [{"table": "q", "column": "sym", "type": "symbol"}]


def test_query_json_asks_q_to_carry_its_integral_infinities(monkeypatch):
    sent = []
    monkeypatch.setattr(runtime, "query", lambda expr, *_a, **_k: sent.append(expr) or 1)
    _doc(["query", "--port", "6002", "select from t"])
    assert sent == [qjson.carried("select from t")]
    routed = stack_gateway.expression("select from t", carry=True)
    assert routed.startswith(".gw.syncexecj[") and qjson.CARRY_INFINITIES in routed, (
        "routed, the gateway's deferred reply skips a wrapper: it goes in the join"
    )
    sent.clear()
    typed = '.gw.syncexec["select from t";`rdb`hdb]'
    _doc(["query", "--port", "6002", "--no-gateway", typed])
    assert sent == [stack_gateway.deferred(typed, carry=True)], (
        "a typed .gw.syncexec defers its reply too: the carry goes in its join"
    )


def test_query_export_and_render_kola_carry_too(monkeypatch, tmp_path):
    """kola aborts the process on a month column, a dict of chars or a non-UTF-8 byte: a
    Parquet export and --render kola must not send the expression raw."""
    sent = []
    monkeypatch.setattr(runtime, "query", lambda expr, *_a, **_k: sent.append(expr) or [])
    runner.invoke(
        cli.app, ["query", "--port", "6002", "--export", str(tmp_path / "m.parquet"), "t"]
    )
    runner.invoke(cli.app, ["query", "--port", "6002", "--render", "kola", "t"])
    assert sent == [qjson.carried("t", lite=True)] * 2  # a column keeps its type (#2874)
    sent.clear()
    runner.invoke(cli.app, ["query", "--port", "6002", "--export", str(tmp_path / "m.csv"), "t"])
    runner.invoke(cli.app, ["query", "--port", "6002", "--json", "t"])
    assert sent == [qjson.carried("t")] * 2


def test_query_prints_the_result_as_data(monkeypatch):
    monkeypatch.setattr(
        runtime, "query", lambda *_a, **_k: pl.DataFrame({"sym": ["a", "b"], "n": [1, 2]})
    )
    doc = _doc(["query", "--port", "6002", "select from t"])
    assert doc == {"expression": "select from t", "result": [{"sym": "a", "n": 1},
                                                              {"sym": "b", "n": 2}]}  # fmt: skip


def test_deploy_history_prints_deployments_newest_first(monkeypatch):
    entries = [{"at": "1", "host": "h", "status": "ok"}, {"at": "2", "host": "h", "status": "ok"}]
    monkeypatch.setattr(history, "read", lambda _root: entries)
    monkeypatch.setattr(history, "defaults", lambda _root: {1})
    doc = _doc(["deploy", "history"])
    assert [(d["at"], d["default"]) for d in doc["deployments"]] == [("2", True), ("1", False)]


def test_deploy_history_limit_takes_the_newest_n_and_refuses_less_than_one(monkeypatch):
    """#2514: `found[-0:]` was every entry and `found[--1:]` dropped the oldest."""
    entries = [{"at": f"r{i}", "host": "h", "status": "ok"} for i in range(1, 6)]
    monkeypatch.setattr(history, "read", lambda _root: entries)
    monkeypatch.setattr(history, "defaults", lambda _root: set())
    doc = _doc(["deploy", "history", "--limit", "2"])
    assert [d["at"] for d in doc["deployments"]] == ["r5", "r4"]
    for bad in ("0", "-1"):
        assert runner.invoke(cli.app, ["deploy", "history", "--limit", bad]).exit_code == 2


def test_target_check_prints_the_release(monkeypatch):
    remote = control.Remote("t", "h", "/srv/uqf")
    monkeypatch.setattr(control, "remote_for", lambda *_a: remote)
    monkeypatch.setattr(control, "current_release", lambda _r: "rel-1")
    doc = _doc(["target", "check", "t"])
    assert doc == {"ok": True, "target": "t", "ssh": "h", "dest": "/srv/uqf",
                   "remote_user": None, "release": "rel-1"}  # fmt: skip


def test_deploy_verify_json_leaves_out_the_marker(monkeypatch):
    monkeypatch.setattr(verify, "_expected", lambda *_a: ({"rdb1": 6002}, set()))
    monkeypatch.setattr(verify, "busy_ports", lambda expected, _c: {})
    argv = ["deploy", "check", "--profile", "p", "--ports-free"]
    assert _doc(argv) == {"ok": True, "profile": "p", "busy": {}}
    # without --json: the result on one line, then the marker a push reads
    lines = runner.invoke(cli.app, argv).stdout.splitlines()
    assert json.loads(lines[-2]) == {"ok": True, "profile": "p", "busy": {}}
    assert lines[-1] == verify.OK_MARKER


def test_summary_json_carries_the_lines_under_the_table(monkeypatch):
    from uqs.cli.summary import summary as summary_cli

    rows = [{"Process": "rdb1", "Status": "up", "Port": "6002"}]
    gathered = SimpleNamespace(
        result=SimpleNamespace(returncode=0), rows=rows, heartbeats=None, silent=["rdb1"],
        failing=[],
    )  # fmt: skip
    monkeypatch.setattr(summary_cli, "gather", lambda *_a: gathered)
    doc = _doc(["status"])
    assert doc["processes"] == [{"process": "rdb1", "status": "up", "port": 6002}]
    assert doc["silent"] == ["rdb1"] and doc["heartbeats_collected"] is False


@needs_q
def test_query_export_csv_writes_the_values_the_json_writes(monkeypatch, tmp_path):
    """`--export x.csv` wrote a long 0W as an empty cell, the same as 0N, and
    0Wp as 2262-04-11T23:47:16.854775807 (#2874). The expression the command
    sends is evaluated by a real q and read back by kola's decoder, then the
    real export writes it."""
    table = "([] time:(2026.09.13D06:30:00.123456789;0Wp;0Np); n:1 0W 0N; m:-0W 5 6; px:1.5 0w 0n)"
    work = tmp_path / "q"
    work.mkdir()
    monkeypatch.setattr(runtime, "query", lambda expr, *_a, **_k: _through_kola(work, expr))
    out = tmp_path / "x.csv"
    result = runner.invoke(cli.app, ["query", "--port", "6002", table, "--export", str(out)])
    assert result.exit_code == 0, result.output
    rows = out.read_text().splitlines()
    assert rows[0] == "time,n,m,px"
    assert rows[1:] == [
        "2026-09-13T06:30:00.123456789+00:00,1.0,-inf,1.5",
        "inf,inf,5.0,inf",
        ",,6.0,",
    ]


@needs_q
def test_query_export_csv_of_an_infinite_date_writes_the_file_and_prints(monkeypatch, tmp_path):
    """polars panics printing a date kola clamped, and the command printed before it exported:
    no file, a PanicException traceback."""
    work = tmp_path / "q"
    work.mkdir()
    monkeypatch.setattr(runtime, "query", lambda expr, *_a, **_k: _through_kola(work, expr))
    out = tmp_path / "x.csv"
    table = "([] d:(2026.01.01;0Wd;-0Wd))"
    result = runner.invoke(cli.app, ["query", "--port", "6002", table, "--export", str(out)])
    assert result.exit_code == 0, result.output
    assert out.read_text().splitlines() == ["d", "2026-01-01", "inf", "-inf"]
    assert "inf" in result.output and "2026-01-01" in result.output


@needs_q
def test_large_longs_with_infinities_remain_exact_in_json_and_csv(tmp_path):
    from uqs.stack.table_export import _csv_values

    frame = _through_kola(
        tmp_path, qjson.carried("([] n:9007199254740993 -9007199254740993 0W -0W 0N 0)")
    )
    rows = json_out.plain(json_out.Verbatim(frame))
    values = [9007199254740993, -9007199254740993, "inf", "-inf", None, 0]
    assert [r["n"] for r in rows] == values
    assert _csv_values(frame)["n"].to_list() == [None if v is None else str(v) for v in values]


@pytest.fixture
def q_session():
    """A real q on a free port, and a function that asks it for `expr` through kola's socket
    decoder - the road `uqs query` takes (an atom or a dictionary cannot be read from a file)."""
    import socket
    import time

    import kola

    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    proc = subprocess.Popen(
        [str(q_interpreter()), "-p", f"127.0.0.1:{port}", "-q"],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )  # fmt: skip
    conn = None
    try:
        for _ in range(50):
            try:
                conn = kola.Q("127.0.0.1", port, user="", passwd="", timeout=5)
                conn.connect()
                break
            except Exception:  # noqa: BLE001 - not listening yet
                time.sleep(0.1)
        assert conn is not None, "q did not start"

        def ask(expr: str, lite: bool = False, raw: bool = False):
            answer = conn.sync(qjson.carried(expr, lite=lite))
            return answer if raw else qjson.uncarried(answer)

        yield ask
    finally:
        if conn is not None:
            conn.disconnect()
        proc.kill()
        proc.wait()


def _json_result(ask, expr: str):
    """`expr` as `uqs query --json` would print its result (through qjson.carried)."""
    return json_out.plain({"result": json_out.Verbatim(ask(expr))})["result"]


@needs_q
@pytest.mark.parametrize(
    ("expr", "want"),
    [
        ("0N", None),
        ("0Ni", None),
        ("0Nh", None),
        ("0Nd", None),
        ("0Nt", None),  # S6 S17
        ("0Np", None),
        ("0Nn", None),
        ("0Wp", "inf"),
        ("-0Wp", "-inf"),
        ("0Wn", "inf"),
        ("0Wd", "inf"),
        ("0Wt", "inf"),  # S5 S13
        ("1999.12.31D23:59:59.123456789", "1999-12-31T23:59:59.123456789+00:00"),  # S14
        ("0D00:00:00.123456789", 123456789),
        ("2020.01m", "2020.01"),  # S11: kola cannot decode a month
        ("5", 5),
        ("2026.01.01", "2026-01-01"),
        ("1709.01.01", "1709-01-01"),  # kola reads a date atom before ~1848 a day early
        ("0001.01.01", "0001-01-01"),
        ("9999.12.31", "9999-12-31"),
    ],
)
def test_s5_s6_s11_s13_s14_s17_a_q_atom_keeps_its_null_infinity_and_nanoseconds(
    q_session, expr, want
):
    assert _json_result(q_session, expr) == want


@needs_q
def test_s5_a_dictionary_of_atoms_keeps_its_infinities(q_session):
    assert _json_result(q_session, "`a`b!(0Wp;-0Wn)") == {"a": "inf", "b": "-inf"}
    assert _json_result(q_session, "`a`b!(1800.01.01;1)") == {"a": "1800-01-01", "b": 1}


@needs_q
def test_s2_s3_s4_s11_guid_date_infinity_and_month_columns_decode(q_session):
    rows = _json_result(
        q_session,
        '([] g:"G"$("5ae7962d-3b5f-4a4f-98b1-d2a0c6c5a1ee";"00000000-0000-0000-0000-000000000000");'
        " d:0Wd,-0Wd; m:2020.01 2020.02m)",
    )
    assert [r["g"] for r in rows] == [
        "5ae7962d-3b5f-4a4f-98b1-d2a0c6c5a1ee",
        "00000000-0000-0000-0000-000000000000",
    ]
    assert [r["d"] for r in rows] == ["inf", "-inf"]
    assert [r["m"] for r in rows] == ["2020.01", "2020.02"]


@needs_q
def test_s3_a_guid_column_exports_to_csv(q_session, tmp_path):
    frame = q_session('([] g:"G"$enlist "5ae7962d-3b5f-4a4f-98b1-d2a0c6c5a1ee"; a:1)')
    out = tmp_path / "o.csv"
    table_export.export_table(frame, out)
    assert "5ae7962d-3b5f-4a4f-98b1-d2a0c6c5a1ee" in out.read_text()


@needs_q
@pytest.mark.parametrize(
    ("expr", "want"),
    [
        ("25:00:00.000", 90000 * 10**9),  # a time atom kola clamps to one day
        ("-00:00:01.000", -(10**9)),
        ("0Wt", "inf"),
        ("`a`b!0N 0N", {"a": None, "b": None}),  # kola read a null in a dict's vector as []
        ("`a`b!(0Np;0Np)", {"a": None, "b": None}),
        ("`a`b!(0w;0n)", {"a": "inf", "b": None}),
        ('`a`b!"xy"', {"a": "x", "b": "y"}),  # kola panicked on a dict of a char vector
        ("enlist 0W 1", [["inf", 1.0]]),  # a nested integral infinity
        ("::", None),  # what an assignment shows: nothing, not an empty vector
        ("0Nz", None),  # a datetime atom
        ("0Wz", "inf"),
        ("-0Wz", "-inf"),
        ("`a`b!(2026.01.01T12:00:00.000;0Wz)", {"a": "2026-01-01T12:00:00.000000000+00:00", "b": "inf"}),  # noqa: E501
        ("exec s,p from ([] s:`a`b`c; p:10 20 30)", {"s": ["a", "b", "c"], "p": [10, 20, 30]}),
        ('`a`b!(`x`y;"cd")', {"a": ["x", "y"], "b": "cd"}),
        ('"\\377ab\\303\\251"', "\ufffdab\u00e9"),  # bytes kola aborts on
        ('([] s:("\\377a";"b\\303"))', [{"s": "\ufffda"}, {"s": "b\ufffd"}]),
        ('([] c:"a\\377")', [{"c": "a"}, {"c": "?"}]),
    ],
)  # fmt: skip
def test_a_result_kola_cannot_decode_is_carried_in_a_form_it_can(q_session, expr, want):
    assert _json_result(q_session, expr) == want


@needs_q
@pytest.mark.parametrize(
    ("expr", "want"),
    [
        ("12:00:00.000", "12:00:00"),  # a time atom reads as a time vector's cell does
        ("0Wt", "inf"),
        ("(1;12:00:00.000 13:00:00.123)", [1, ["12:00:00", "13:00:00.123000"]]),
        ("(1;09:30 0Nu)", [1, ["09:30:00", None]]),
        ("(9007199254740993 1;1.5 2.5)", [[9007199254740993, 1], [1.5, 2.5]]),  # no float cast
        ("`a`b!(1 2;3 4f)", {"a": [1, 2], "b": [3.0, 4.0]}),
        ("(1;2026.01.01D00:00 0Np)", [1, ["2026-01-01T00:00:00.000000000+00:00", None]]),
        ("(1;0D01:00 0Nn)", [1, [3600000000000, None]]),  # a timespan stays a number
        ("(1;0D01:00 0Wn)", [1, ["3600000000000", "inf"]]),
        ("([] b:(`x`y;`z`w))", [{"b": ["x", "y"]}, {"b": ["z", "w"]}]),
        ("((`x`y;1);2)", [[["x", "y"], 1], 2]),  # a symbol-first list at depth: kola aborted
        ('("ab";"cd")!1 2', {"ab": 1, "cd": 2}),
        ("`a`b!(`c`d!0N 0N;1)", {"a": {"c": None, "d": None}, "b": 1}),  # noqa: E501
        ("`a`b!(`c`d!(`x`y;2026.01.01 2026.01.02);1)", {"a": {"c": ["x", "y"], "d": ["2026-01-01", "2026-01-02"]}, "b": 1}),  # noqa: E501
    ],
)  # fmt: skip
def test_a_carried_result_keeps_what_kola_can_hold_as_it_was(q_session, expr, want):
    assert _json_result(q_session, expr) == want


@needs_q
def test_a_symbol_first_column_kola_cannot_hold_is_refused_not_fatal(q_session):
    """kola aborts the whole process on `([] b:(`x`y;`z))`; carried, it is an error."""
    with pytest.raises(Exception, match="Not supported"):
        q_session("([] b:(`x`y;`z))")


@needs_q
def test_a_parquet_export_keeps_a_columns_type_and_carries_only_what_kola_cannot_read(
    q_session, tmp_path
):
    frame = q_session(
        "([] id:9007199254740993 0W; n:1 0W; t:12:00:00.000 0Wt; m:2026.01 2026.02m)", lite=True
    )
    assert frame.schema["id"] == pl.Int64 and frame["id"].to_list() == [9007199254740993, None]
    assert frame.schema["n"] == pl.Int64
    assert frame.schema["t"] == pl.Time
    out = tmp_path / "x.parquet"
    table_export.export_table(frame, out)
    assert pl.read_parquet(out)["m"].cast(pl.String).to_list() == ["2026.01", "2026.02"]


@needs_q
@pytest.mark.parametrize(
    ("expr", "lite", "want"),
    [
        # what Parquet writes as null, 2262 or 23:59:59.999999, counted by column
        (
            "([k:`a`b`c] i:0W -0W 0Ni; j:9007199254740993 0W 0N; t:25:00:00.000 -00:00:01.000 0Nt;"
            " u:(23:59;0Wu;0Nu); p:0Wp,-0Wp,0Np; n:(0Wn;0Nn;1D);"
            " d:(0Wd;0Nd;2026.01.01))",
            True,
            {"i": 2, "j": 1, "t": 2, "u": 1, "p": 2, "n": 1, "d": 1},
        ),
        ("([] v:(1 0W;0N 2;`long$()); f:0w 0n 1)", True, {"v": 1}),  # in a list; a float holds it
        ("([] i:1 0N; s:`a`; t:23:59:59.999 0Nt)", True, {}),
        ("([] i:`int$(); p:`timestamp$())", True, {}),
        ("1 0W", True, {}),
        # --json with --export x.parquet: an integer went as a float, a time as a span
        ("([] i:1 0W; t:25:00:00.000 0Wt; p:0Wp,0Np)", False, {"t": 1, "p": 1}),
    ],
)
def test_what_a_columns_type_cannot_hold_is_counted(q_session, expr, lite, want):
    assert qjson.lost(q_session(expr, lite=lite, raw=True)) == want
    frame = q_session(expr, lite=lite)
    assert qjson.LOST not in getattr(frame, "columns", [])


@needs_q
def test_a_parquet_export_names_the_columns_whose_values_changed(
    q_session, tmp_path, monkeypatch, log_text
):
    """`0W` was written as null and `0Wp` as a date in 2262, without a word."""
    monkeypatch.setattr(
        runtime, "query", lambda expr, port, **kw: q_session("([] i:1 0W 0N)", lite=True, raw=True)
    )
    out = tmp_path / "x.parquet"
    result = CliRunner().invoke(cli.app, ["query", "--port", "6002", "--export", str(out), "t"])
    assert result.exit_code == 0, result.output
    assert pl.read_parquet(out).to_dict(as_series=False) == {"i": [1, None, None]}
    said = log_text()
    assert "in a list, the largest integer" in said
    assert "by column: i (1) - " in said and ".csv and --json spell them out" in said
