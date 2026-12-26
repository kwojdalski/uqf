"""Tests for stack/runtime.py's process plumbing and schema_view's live reads.

stack/runtime.py sat at 61% and checks/schema_view.py at 60%. What was untested is where
this package meets something outside Python: the torq.sh subprocess, the kdb+
IPC in `query`, file export, and schema_view's translation of what a real
`meta` returns.

That last one is why a real q process is started here rather than kola being
mocked. The whole job of schema_view is turning `meta`'s encoding - case as
the vector/atom distinction, a space for a general column, bytes for chars -
into something a reader can use. A mock would encode MY understanding of
`meta`, and the tests would then pass against it however wrong that was.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path
from typing import Any

import polars as pl
import pytest

from uqs.checks import schema_view
from uqs.paths import UqsError, UqsPaths
from uqs.stack import listing, runtime, table_export

#: Tables whose `meta` exercises each translation schema_view makes.
SCHEMA_SCRIPT = """
quotes:([] sym:`g#`EURUSD`GBPUSD; bid_prices:(1.1 1.09;1.25 1.24); venue:("EBS";"REUTERS"));
trades:([] time:2#2026.09.17D09:00:00.000000000; sym:`s#`EURUSD`GBPUSD; px:1.1 1.2);
mixed:([] payload:(1;`a));
"""


def _paths(root: Path = Path("/repo")) -> UqsPaths:
    """A real path bundle, so these tests type-check against the signatures
    they exercise. Nothing here touches the paths - the subprocess is patched."""
    return UqsPaths(
        repo_root=root,
        torqhome=root / "lib" / "torq",
        torqapphome=root / "lib" / "torq-finance-starter-pack",
        torqdata=root / "output" / "uqs",
        scripts_dir=root / "scripts",
        orchestrator_dir=root / "python" / "uqs",
    )


@pytest.fixture(autouse=True)
def _no_port_check(monkeypatch):
    """The verbs' torq.sh arguments are what is under test here; the check
    for another stack on the ports reads `ps` and process.csv, which these
    stand-in paths do not have. test_occupancy.py covers it."""
    from uqs.stack import occupancy

    monkeypatch.setattr(occupancy, "refuse_if_taken", lambda *_a, **_k: None)


@pytest.fixture(autouse=True)
def _no_stack_lock(monkeypatch):
    """The stand-in paths' $TORQDATA cannot be created, so the stack's lock
    file cannot be either; test_generated_files.py covers the lock."""
    from contextlib import nullcontext

    from uqs.stack import generated

    monkeypatch.setattr(generated, "lifecycle_lock", lambda *_a, **_k: nullcontext())


@pytest.fixture(scope="module")
def q_port(start_q, tmp_path_factory) -> Any:
    script = tmp_path_factory.mktemp("q") / "schema.q"
    script.write_text(SCHEMA_SCRIPT)
    with start_q(str(script)) as port:
        yield port


# --------------------------------------------------------------- run_torq_sh


def test_run_torq_sh_extends_the_environment_rather_than_replacing_it(monkeypatch):
    """subprocess.run's env= REPLACES the environment. Passing only the
    generated variables would lose PATH, and envsubst and q would
    stop resolving though they are on PATH in the calling shell."""
    monkeypatch.delenv("UQS_TORQ_LAUNCHER", raising=False)
    seen: dict[str, Any] = {}
    monkeypatch.setattr(
        runtime, "bootstrap", lambda paths, base_port, selected=None: {"KDBBASEPORT": "7000"}
    )
    monkeypatch.setattr(subprocess, "run", lambda cmd, **kw: seen.update(cmd=cmd, **kw) or "RESULT")
    assert runtime.run_torq_sh(_paths(), ["summary"], base_port=7000, capture=True) == "RESULT"
    assert seen["cmd"] == ["/repo/lib/torq/torq.sh", "summary"]
    assert seen["env"]["KDBBASEPORT"] == "7000"
    assert seen["env"]["PATH"] == os.environ["PATH"], "the inherited PATH survives"
    assert seen["capture_output"] is True
    assert seen["check"] is False, "a non-zero torq.sh is a result to report, not an exception"


def test_run_torq_sh_runs_a_site_launcher_under_the_generated_env(monkeypatch, tmp_path):
    """UQS_TORQ_LAUNCHER replaces $TORQHOME/torq.sh and nothing else: TORQHOME
    stays the core, and SETENV/TORQPROCESSES stay the generated ones, so the
    site's launcher starts this tree's processes."""
    launcher = tmp_path / "bin" / "torq.sh"
    launcher.parent.mkdir()
    launcher.write_text("#!/bin/sh\n")
    launcher.chmod(0o755)
    monkeypatch.setenv("UQS_TORQ_LAUNCHER", str(launcher))
    generated = {
        "TORQHOME": "/repo/lib/torq",
        "SETENV": "/repo/output/uqs/setenv.sh",
        "TORQPROCESSES": "/repo/output/uqs/process.csv",
    }
    seen: dict[str, Any] = {}
    monkeypatch.setattr(runtime, "bootstrap", lambda paths, base_port, selected=None: generated)
    # The launcher is under test, not the q-version guard (#882): with a real
    # q installed, the guard would ask it through the stubbed subprocess.run.
    monkeypatch.setattr(runtime.qtree, "refuse_unloadable", lambda paths, env: None)
    # nor the access lists: this checkout has no process.csv
    asked = runtime.start_policy.access_check
    monkeypatch.setattr(asked, "_started", lambda *_: ([], set(), False))
    monkeypatch.setattr(subprocess, "run", lambda cmd, **kw: seen.update(cmd=cmd, **kw))
    runtime.run_torq_sh(_paths(), ["start", "all"])
    assert seen["cmd"] == [str(launcher), "start", "all"]
    assert {k: seen["env"][k] for k in generated} == generated


@pytest.mark.parametrize(
    ("value", "message"),
    [
        ("bin/torq.sh", "must be an absolute path"),
        ("/nonexistent/torq.sh", "is not an executable file"),
        ("PLAIN", "is not an executable file"),
    ],
)
def test_a_launcher_that_cannot_run_is_refused(monkeypatch, tmp_path, value, message):
    """Refused BEFORE bootstrap: bootstrap writes the data directory, the
    generated process.csv and setenv.sh, and a start that is going to be
    refused must not have written any of them first."""
    if value == "PLAIN":
        plain = tmp_path / "torq.sh"
        plain.write_text("")
        plain.chmod(0o644)
        value = str(plain)
    monkeypatch.setenv("UQS_TORQ_LAUNCHER", value)
    monkeypatch.setattr(runtime, "bootstrap", lambda *_a, **_k: pytest.fail("bootstrapped"))
    monkeypatch.setattr(subprocess, "run", lambda *_a, **_k: pytest.fail("ran"))
    with pytest.raises(UqsError, match=f"UQS_TORQ_LAUNCHER=.*{message}"):
        runtime.run_torq_sh(_paths(), ["summary"])


@pytest.mark.parametrize(
    ("fn", "extra", "argv"),
    [
        (runtime.start, {"procs": "rdb1"}, ["start", "rdb1"]),
        (runtime.restart, {"procs": "hdb1"}, ["restart", "hdb1"]),
        (runtime.start, {"procs": "rdb1", "trace": True}, ["start", "rdb1", "-extras", "-trace"]),
        (
            runtime.restart,
            {"procs": "hdb1", "trace": True},
            ["restart", "hdb1", "-extras", "-trace"],
        ),
    ],
)
def test_each_verb_passes_torq_sh_its_own_arguments(monkeypatch, fn, extra, argv):
    """A stop runs no torq.sh at all (tests/test_stack_stopping.py, #2689)."""
    seen: dict[str, Any] = {}
    # The paths are fake; the name check has its own tests (test_start_policy).
    monkeypatch.setattr(
        runtime, "run_torq_sh", lambda paths, args, **kw: seen.update(args=args, **kw)
    )
    fn(_paths(), base_port=6100, **extra)
    assert seen["args"] == argv
    assert seen["base_port"] == 6100


def test_print_composes_its_lines_and_lifecycle_verbs_stream(monkeypatch):
    """print never runs torq.sh, which needs bootstrap to have written its
    process.csv and setenv.sh first (#1880): it composes the lines and returns
    them as torq.sh print would. start/stop/restart stream live to the terminal."""
    seen: dict[str, bool] = {}
    monkeypatch.setattr(
        runtime, "run_torq_sh", lambda paths, args, **kw: seen.__setitem__(args[0], kw["capture"])
    )
    monkeypatch.setattr(runtime, "bootstrap", lambda *_a, **_k: pytest.fail("bootstrapped"))
    line = runtime.start_lines.StartLine("rdb1", "q torq.q -procname rdb1", "/logs/torqrdb1.txt")
    monkeypatch.setattr(runtime.start_lines, "plan", lambda *_a, **_k: [line])
    printed = runtime.print_procs(_paths(), "rdb1")
    assert printed.stdout == (
        "Start line for rdb1:\n"
        "nohup q torq.q -procname rdb1 </dev/null >/logs/torqrdb1.txt 2>&1 &\n"
    )
    runtime.start(_paths())
    assert seen == {"start": False}


# --------------------------------------------------------------------- query


def test_query_runs_an_expression_on_a_live_process(q_port):
    assert runtime.query("1+1", q_port, user="", passwd="") == 2


def test_query_returns_a_table_as_a_dataframe(q_port):
    out = runtime.query("select from trades", q_port, user="", passwd="")
    assert isinstance(out, pl.DataFrame)
    assert out.height == 2


def test_query_disconnects_even_when_the_expression_fails(q_port):
    """A q error must not leak a connection: the community licence caps
    concurrent connections, so leaked handles eventually refuse everything."""
    for _ in range(20):
        with pytest.raises(Exception, match="nope"):
            runtime.query("'nope", q_port, user="", passwd="")
    assert runtime.query("1", q_port, user="", passwd="") == 1


# ------------------------------------------------------- query, rendered by q


def test_render_returns_what_the_q_console_prints(q_port):
    out = runtime.query("select from trades", q_port, user="", passwd="", render=(40, 120))
    assert isinstance(out, str)
    lines = out.splitlines()
    assert lines[0].split() == ["time", "sym", "px"]
    assert set(lines[1]) == {"-"}
    assert "2026.09.17D09:00:00.000000000 EURUSD 1.1" in out


def test_render_shows_an_atom_and_a_string_as_q_does(q_port):
    assert runtime.query("1+1", q_port, user="", passwd="", render=(40, 120)) == "2\n"
    assert runtime.query('"abc"', q_port, user="", passwd="", render=(40, 120)) == '"abc"\n'


def test_render_runs_an_expression_with_its_own_semicolons_and_quotes(q_port):
    out = runtime.query('a:"x;y"; count a', q_port, user="", passwd="", render=(40, 120))
    assert out == "3\n"


def test_render_fits_the_given_width_and_puts_the_servers_back(q_port):
    """`\\c` is the SERVER's, so a wrapper that left it changed would change
    every later caller's output - including after an expression that threw.

    The server's size is set first: q takes it from LINES/COLUMNS, and a q
    started without them can hold a null width (seen as `25 0N` on PeachQ in
    CI, #1696), which no `\\c` can be set back to - the test would then judge
    the environment it inherited, not the wrapper."""
    runtime.query('system"c 25 80"', q_port, user="", passwd="")
    before = runtime.query('system"c"', q_port, user="", passwd="")
    assert list(before) == [25, 80]
    wide = "til 200"
    narrow = runtime.query(wide, q_port, user="", passwd="", render=(20, 40))
    assert max(len(line) for line in narrow.splitlines()) <= 40
    with pytest.raises(Exception, match="nope"):
        runtime.query("'nope", q_port, user="", passwd="", render=(20, 40))
    after = runtime.query('system"c"', q_port, user="", passwd="")
    assert list(after) == list(before)


# -------------------------------------------------------------- export_table


def test_export_writes_csv_from_a_list_of_rows(tmp_path):
    target = tmp_path / "out.csv"
    table_export.export_table([{"procname": "rdb1", "port": "6052"}], target)
    assert target.read_text().splitlines() == ["procname,port", "rdb1,6052"]


def test_export_writes_parquet_from_a_dataframe(tmp_path):
    target = tmp_path / "out.parquet"
    table_export.export_table(pl.DataFrame({"sym": ["EURUSD"], "px": [1.1]}), target)
    assert pl.read_parquet(target).to_dicts() == [{"sym": "EURUSD", "px": 1.1}]


def test_export_matches_the_extension_case_insensitively(tmp_path):
    target = tmp_path / "OUT.CSV"
    table_export.export_table([{"a": 1}], target)
    assert target.exists()


def test_a_scalar_result_is_refused_rather_than_wrapped(tmp_path):
    """`count trades` is a number, not rows. Wrapping it in a one-cell table
    would write a file that looks like data and is not."""
    with pytest.raises(UqsError, match="tabular"):
        table_export.export_table(2, tmp_path / "out.csv")


def test_an_unknown_extension_is_refused(tmp_path):
    with pytest.raises(UqsError, match=r"\.csv or \.parquet"):
        table_export.export_table([{"a": 1}], tmp_path / "out.xlsx")


def test_a_path_that_cannot_be_written_is_a_refusal_not_a_traceback(tmp_path):
    """#2606: polars' FileNotFoundError reached the user as a traceback."""
    with pytest.raises(UqsError, match="cannot write"):
        table_export.export_table([{"a": 1}], tmp_path / "missing" / "out.csv")
    with pytest.raises(UqsError, match="is not a directory"):
        table_export.check_path(tmp_path / "missing" / "out.csv")


def test_a_list_column_is_written_to_csv_as_its_cell_text(tmp_path):
    """#2517: CSV holds no nested data, and polars refused the whole file."""
    target = tmp_path / "out.csv"
    table_export.export_table([{"id": "s1", "datasets": ["fx_markout", "eq"]}], target)
    assert target.read_text().splitlines() == ["id,datasets", 's1,"fx_markout, eq"']
    parquet = tmp_path / "out.parquet"
    table_export.export_table([{"id": "s1", "datasets": ["fx_markout"]}], parquet)
    assert pl.read_parquet(parquet).to_dicts() == [{"id": "s1", "datasets": ["fx_markout"]}]


def test_a_key_or_a_value_first_seen_after_row_100_is_exported(tmp_path):
    """STACKB-1: polars inferred the schema from the first 100 rows, so a
    later key was dropped and a later value type was a traceback."""
    target = tmp_path / "out.csv"
    rows = [{"a": None} for _ in range(150)] + [{"a": 2.5, "b": "late"}]
    table_export.export_table(rows, target)
    lines = target.read_text().splitlines()
    assert lines[0] == "a,b"
    assert lines[-1] == "2.5,late"


def test_rows_whose_types_cannot_share_a_column_are_refused(tmp_path):
    """STACKB-1: a refusal by name, not polars' SchemaError traceback."""
    with pytest.raises(UqsError, match="cannot export these rows to"):
        table_export.export_table([{"a": 1}, {"a": [1]}], tmp_path / "out.csv")


# ---------------------------------------------------- schema_view, live meta


def test_table_names_are_read_from_the_process(q_port):
    assert set(schema_view.table_names(q_port)) >= {"quotes", "trades", "mixed"}


def test_the_overview_counts_rows_and_columns(q_port):
    rows = {r["table"]: r for r in schema_view.overview(q_port)}
    assert rows["quotes"] == {"table": "quotes", "rows": 2, "columns": 3}
    assert rows["mixed"]["columns"] == 1


def test_columns_translate_a_real_meta(q_port):
    """The translation this module exists for, against q's own `meta` rather
    than a guess at it."""
    cols = {c["column"]: c for c in schema_view.columns("quotes", q_port)}
    assert cols["sym"]["type"] == "symbol"
    assert cols["sym"]["attribute"] == "grouped", "an attribute is spelled out"
    assert cols["bid_prices"]["type"] == "float vector", "case carries vector-ness"
    assert cols["bid_prices"]["q"] == "F"
    assert cols["venue"]["type"] == "char vector"


def test_a_sorted_attribute_and_a_timestamp_are_named(q_port):
    cols = {c["column"]: c for c in schema_view.columns("trades", q_port)}
    assert cols["sym"]["attribute"] == "sorted"
    assert cols["time"]["type"] == "timestamp"
    assert cols["px"]["attribute"] == "", "no attribute is an empty cell, not a guess"


def test_a_general_column_is_named_general_not_blank(q_port):
    """q reports a general column as a SPACE - invisible in any rendering."""
    (col,) = schema_view.columns("mixed", q_port)
    assert col["type"] == "general"
    assert col["q"] == " "


def test_an_unknown_table_is_refused_naming_what_exists(q_port):
    """The name is validated against the live list before it reaches an
    expression - the one-escape-path discipline for a symbol that cannot be
    parameterised."""
    with pytest.raises(UqsError, match="quotes") as exc:
        schema_view.columns("quotes; exit 0", q_port)
    assert "not a table" in str(exc.value)


def test_a_pattern_is_matched_against_live_names(q_port):
    assert schema_view.match_tables("*s", q_port) == [
        n for n in schema_view.table_names(q_port) if n.endswith("s")
    ]


# ------------------------------------------------------- schema_view helpers


def test_a_non_table_result_is_refused():
    with pytest.raises(UqsError, match="expected a table"):
        schema_view._rows(42)


def test_a_list_result_passes_through():
    assert schema_view._rows([{"a": 1}]) == [{"a": 1}]


@pytest.mark.parametrize(("raw", "text"), [(b"EBS", "EBS"), ("EBS", "EBS"), (None, "")])
def test_a_meta_cell_decodes_bytes_and_none(raw, text):
    """kola hands back bytes for q char columns and str for symbols, which
    are the same thing to a reader."""
    assert schema_view._decode(raw) == text


# ------------------------------------------------ heartbeat states (listing)


def test_an_unreachable_monitor_is_none_not_an_empty_all_clear(monkeypatch):
    """None means "monitoring could not be reached"; {} would mean "heard
    from nobody". Rendering one as the other turns a monitoring gap into an
    all-clear, or an all-clear into a panic."""
    monkeypatch.setattr(listing, "_monitor_port", lambda paths, base_port: 1)

    def unreachable(expr, port):
        raise ConnectionRefusedError("nothing listening")

    monkeypatch.setattr(listing, "query", unreachable)
    assert listing.heartbeat_states(_paths()) is None


def test_heartbeat_states_reads_monitor1_s_table(monkeypatch):
    monkeypatch.setattr(listing, "_monitor_port", lambda paths, base_port: 6059)
    seen: dict[str, Any] = {}

    def answer(expr, port, timeout=0):
        seen["port"] = port
        seen["timeout"] = timeout
        return pl.DataFrame({"procname": ["rdb1"], "warning": [False], "error": [False]})

    monkeypatch.setattr(listing, "query", answer)
    assert listing.heartbeat_states(_paths(), base_port=6050) == {"rdb1": "ok"}
    assert seen["port"] == 6059, "the monitor's port comes from the registry"


def test_the_heartbeat_query_gets_the_timeout_it_is_given(monkeypatch):
    """The reason it exists: monitor1 at its licence connection cap accepts
    the TCP connection and then does not answer, so a heartbeat lookup with
    no timeout hangs `summary` indefinitely."""
    monkeypatch.setattr(listing, "_monitor_port", lambda paths, base_port: 6059)
    seen: dict[str, Any] = {}

    def answer(expr, port, timeout=0):
        seen["timeout"] = timeout
        return pl.DataFrame({"procname": ["rdb1"], "warning": [False], "error": [False]})

    monkeypatch.setattr(listing, "query", answer)
    listing.heartbeat_states(_paths(), base_port=6050, timeout=7)
    assert seen["timeout"] == 7


def test_the_monitor_port_is_refused_when_monitor1_is_not_declared(monkeypatch):
    monkeypatch.setattr(
        listing,
        "_list_processes",
        lambda paths, base_port: [{"procname": "rdb1", "proctype": "rdb", "port": "6052"}],
    )
    with pytest.raises(UqsError, match="not a declared process"):
        listing._monitor_port(_paths(), 6050)


def test_the_monitor_port_is_resolved_from_the_registry(monkeypatch):
    """By proctype: monitor1 renamed through an override was never queried."""
    monkeypatch.setattr(
        listing,
        "_list_processes",
        lambda paths, base_port: [{"procname": "mon1", "proctype": "monitor", "port": "6061"}],
    )
    assert listing._monitor_port(_paths(), 6050) == 6061


def test_error_outranks_warning_and_nameless_rows_are_skipped():
    """A process past the error tolerance is past the warning one too;
    reporting the lesser would understate it."""
    rows = [
        {"procname": "rdb1", "warning": True, "error": True},
        {"procname": "hdb1", "warning": True, "error": False},
        {"procname": "gw1", "warning": False, "error": False},
        {"procname": "", "warning": True, "error": True},
    ]
    assert listing._heartbeat_by_procname(rows) == {"rdb1": "error", "hdb1": "warning", "gw1": "ok"}


def test_no_rows_is_an_empty_mapping():
    assert listing._heartbeat_by_procname(None) == {}


def test_export_csv_quotes_formula_cells(tmp_path):
    """A text cell starting = + - @ is written with a leading ' (W20)."""
    target = tmp_path / "out.csv"
    table_export.export_table([{"a": "=1+1", "b": "-x", "c": "ok", "d": -3}], target)
    assert target.read_text().splitlines()[1] == "'=1+1,'-x,ok,-3"


def test_a_q_error_text_with_a_byte_that_is_not_utf8_reaches_kola_repaired(q_port):
    """kola aborts the WHOLE process (exit 134) on such a byte in an error text, so it runs in a
    process of its own: the text comes back with the byte replaced."""
    import subprocess
    import sys

    code = (
        "import sys\n"
        "from uqs.stack import runtime\n"
        "try:\n"
        "    runtime.query('\\'\"caf\\\\351\"', int(sys.argv[1]), user='', passwd='')\n"
        "except Exception as exc:\n"
        "    print(repr(str(exc)))\n"
    )
    done = subprocess.run(
        [sys.executable, "-c", code, str(q_port)], capture_output=True, text=True, timeout=60
    )
    assert done.returncode == 0, done.stdout + done.stderr
    assert "caf\\ufffd" in done.stdout or "caf\ufffd" in done.stdout, done.stdout


def test_an_answer_polars_cannot_hold_is_an_error_not_a_panic_that_ends_the_process(q_port):
    """`exec d from t` over a date list holding 0Wd: polars raises PanicException, a BaseException,
    on first use of the answer, and it ended the one-shot query."""
    from loguru import logger
    from typer.testing import CliRunner

    import uqs.cli.entry  # noqa: F401 - registers every command on the app
    from uqs.cli.common.shared import app

    said: list[str] = []
    sink = logger.add(said.append, level="ERROR")
    try:
        for args in (["--render", "kola"],):
            done = CliRunner().invoke(
                app, ["query", "--port", str(q_port), "--no-gateway", *args, "2026.01.01 0Wd"]
            )
            assert done.exit_code == 1, done.output
    finally:
        logger.remove(sink)
    assert any("kola could not represent the answer" in m for m in said), said


@pytest.mark.parametrize("call", [".gw.syncexec", ".gw.syncexecj"])
def test_a_gateway_call_reaches_the_gateway_under_its_own_name(call):
    """TorQ's permissions grant the call by name: inside a trap's lambda they refused a role that
    may make it. Its reply is deferred, so the trap saw none of its errors either."""
    from uqs import kola_safe

    typed = f'{call}["select from trade";`rdb]'
    assert kola_safe.trapped(typed) == typed
    assert kola_safe.trapped("select from trade") != "select from trade"
