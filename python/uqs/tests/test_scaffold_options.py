"""`uqs job new`'s process options, source transport and q-held spellings.

Each option is read back the way the tree reads it - through the reader the
process registry is built from - rather than by searching the generated text,
so an option that wrote something the registry does not see fails here.

The transports come from the contract surface (#616), and are held to the q
registry that surface is generated from; the credential variable, the one
Python spelling of a q fact left in scaffold/templates.py, is held to the q
file it mirrors, the same way test_q_names.py holds every q name the Python
sends.
"""

from __future__ import annotations

import re
import time
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.job import create
from uqs.model import transports
from uqs.model.declarations import read_file_text
from uqs.paths import UqsError
from uqs.scaffold import jobs
from uqs.scaffold import worker as backfill
from uqs.scaffold.columns import definition_columns, parse_columns
from uqs.scaffold.normalizer import normalizer
from uqs.scaffold.raw_columns import parse_raw_columns

UQF_ROOT = Path(__file__).resolve().parents[3]
CORE = UQF_ROOT / "src" / "etl" / "core"
TRANSPORTS_Q = CORE / "source_transports.q"
CREDENTIALS_Q = CORE / "source_credentials.q"

runner = CliRunner()


def _body(plan: jobs.ScaffoldPlan, suffix: str) -> str:
    return next(a.body for a in plan.actions if str(a.path).endswith(suffix))


def _declared(plan: jobs.ScaffoldPlan, suffix: str):
    (d,) = read_file_text(_body(plan, suffix), Path(suffix))
    return d


# ------------------------------------------------------ procname, start_with_all


def test_a_given_procname_is_the_process_that_runs_it():
    plan = jobs.streaming_job("pulse", [], "pulse", "px:float", "pulsefeed1")
    assert _declared(plan, "pulse.q").procname == "pulsefeed1"


def test_start_with_all_reads_back_as_starting_with_the_stack():
    plan = jobs.streaming_job("pulse", [], "pulse", "px:float", start_with_all=True)
    assert _declared(plan, "pulse.q").start_with_all


def test_without_start_with_all_the_key_is_not_written():
    """Absent means on demand. Writing `0b` would restate the default."""
    body = _body(jobs.streaming_job("pulse", [], "pulse", "px:float"), "pulse.q")
    assert "start_with_all`" not in body.split("define[", 1)[1]


def test_a_normalizer_can_start_with_the_stack_too():
    quote = "quote:([]time:`timestamp$(); sym:`g#`symbol$(); bid:`float$(); ask:`float$())"
    plan = normalizer(
        "ticks",
        ["quote"],
        parse_columns("sym:symbol"),
        {"quote": definition_columns(quote)},
        known_tables={"quote"},
        procname="tick1",
        start_with_all=True,
    )
    d = _declared(plan, "ticks.q")
    assert (d.procname, d.start_with_all) == ("tick1", True)


@pytest.mark.parametrize("width", ["1D", "0D01", "0D01:30", "0D01:00:00", "0D00:00:00.5"])
def test_a_backfill_takes_a_positive_timespan_width(width):
    plan = backfill.bounded_worker("fx", "fx_rates", "px:float", width=width)
    assert f"`fx_rates;{width};" in _body(plan, "fx_backfill.q")


@pytest.mark.parametrize(
    "width",
    ["0D", "-1D", "not_a_width", "0D00:00:00.0000000001", "0D00:60", "106752D", "١D", "1D\n"],
)
def test_a_backfill_width_q_would_refuse_is_refused_before_writing(width):
    # Was written verbatim, and the tree then failed to load: `width must be
    # positive`, or a parse error far from the typo (#1576).
    with pytest.raises(UqsError, match="--width"):
        backfill.bounded_worker("fx", "fx_rates", "px:float", width=width)


def test_a_backfill_takes_a_procname():
    plan = backfill.bounded_worker("fx", "fx_rates", "px:float", procname="fxbf1")
    assert "`fxbf1;" in _body(plan, "fx_backfill.q")


def test_a_backfill_procname_is_checked_like_every_other_kinds():
    # Was emitted as a bare q symbol: `invalid-proc failed the tree's load (#1577).
    with pytest.raises(UqsError, match="procname 'invalid-proc'"):
        backfill.bounded_worker("fx", "fx_rates", "px:float", procname="invalid-proc")


# ------------------------------------------------------------- one subscription


def test_one_subscription_is_written_as_a_list_like_the_tree_writes_it():
    """`enlist `trades`, as `outputs` and the tree's own jobs spell it - not
    the atom `trades`, which define accepts but no other declaration uses."""
    plan = jobs.streaming_job("m", ["trades"], "m_out", "px:float")
    body = _body(plan, "m.q")
    assert "enlist `trades;" in body
    assert _declared(plan, "m.q").subscribe_to == ("trades",)


# ------------------------------------------------------------------- transport


def test_an_ipc_source_declares_no_transport():
    """IPC is `.qetl.source.define`'s default, so saying so adds nothing."""
    body = _body(backfill.bounded_worker("fx", "fx_rates", "px:float"), "sources/fx.q")
    assert "transport" not in body.split(".qetl.source.define", 1)[1]


def test_an_odbc_source_declares_its_transport_and_a_credential_example():
    body = _body(
        backfill.bounded_worker("fx", "fx_rates", "px:float", transport="odbc"), "sources/fx.q"
    )
    define = body.split(".qetl.source.define", 1)[1]
    assert "`tz`transport`credential_example!" in define
    assert ";tz;transport;credential_example)" in define
    assert "transport:`odbc" in body
    assert 'credential_example:"SCAFFOLDED' in body, "a placeholder test_no_scaffold_left will flag"
    assert ".qetl.io.odbc.run_sql" in body, "the query comment is the ODBC one"


def test_a_local_source_declares_its_transport_and_a_directory_example():
    body = _body(
        backfill.bounded_worker("fx", "fx_rates", "px:float", transport="local"), "sources/fx.q"
    )
    assert "transport:`local" in body
    assert 'credential_example:"SCAFFOLDED: e.g. /path/to/hdb"' in body, "a path, not a DSN"
    assert ".qetl.source.local[h;" in body, "the query comment is the local one"


def test_an_unknown_transport_is_refused():
    with pytest.raises(UqsError, match="--transport must be one of"):
        backfill.bounded_worker("fx", "fx_rates", "px:float", transport="http")


def test_a_transport_for_a_source_that_already_exists_is_refused():
    """The transport shapes the source file, and a reused one is not written."""
    with pytest.raises(UqsError, match="drop --transport"):
        backfill.bounded_worker(
            "fx", "fx_rates", None, transport="odbc", reuse_source=True, define_table=False
        )


def test_an_identity_source_declares_no_raw_input():
    body = _body(backfill.bounded_worker("fx", "fx_rates", "px:float"), "sources/fx.q")
    assert "raw:" not in body and "`raw" not in body


def test_a_source_given_its_raw_input_declares_it_apart_from_its_output():
    raw = ("EVENTS", parse_raw_columns("CREATED_AT:timestamp, PAYLOAD:any"))
    body = _body(
        backfill.bounded_worker("fx", "fx_rates", "px:float", transport="odbc", raw=raw),
        "sources/fx.q",
    )
    assert "raw:enlist[`EVENTS]!enlist ([] CREATED_AT:`timestamp$(); PAYLOAD:())" in body
    define = body.split(".qetl.source.define", 1)[1]
    assert "`credential_example`raw!" in define and ";credential_example;raw)" in define
    assert "columns:`time`px" in body, "the output contract is still --schema"
    assert "not implemented" in body, "and the mapping between them is the author's query"


def test_raw_columns_keep_the_source_s_case_and_add_nothing():
    assert parse_raw_columns("CREATED_AT:timestamp, payload:any, Px:float") == [
        ("CREATED_AT", "`timestamp$()"),
        ("payload", "()"),
        ("Px", "`float$()"),
    ]


@pytest.mark.parametrize(
    ("spec", "message"),
    [("CREATED_AT", "must be name:type"), ("X:decimal", "unknown type"), ("", "is empty")],
)
def test_a_malformed_raw_column_is_refused(spec, message):
    with pytest.raises(UqsError, match=message):
        parse_raw_columns(spec)


def test_raw_input_for_a_source_that_already_exists_is_refused():
    with pytest.raises(UqsError, match="--raw-table shapes a new source"):
        backfill.bounded_worker(
            "fx",
            "fx_rates",
            None,
            raw=("EVENTS", parse_raw_columns("X:long")),
            reuse_source=True,
            define_table=False,
        )


def _refusals(monkeypatch, *argv: str) -> list[str]:
    refused: list[str] = []

    def record(exc: Exception) -> None:
        refused.append(str(exc))
        raise SystemExit(1)

    monkeypatch.setattr(create, "_die", record)
    CliRunner().invoke(cli.app, ["job", "new", *argv, "--dry-run"])
    return refused


def test_raw_table_and_raw_columns_come_together(monkeypatch):
    refused = _refusals(
        monkeypatch,
        *("fx", "--kind", "backfill", "--outputs", "fx_rates", "--schema", "px:float"),
        *("--raw-table", "EVENTS"),
    )
    assert any("--raw-table and --raw-columns go together" in r for r in refused), refused


def test_raw_columns_do_not_apply_to_a_streaming_job(monkeypatch):
    refused = _refusals(monkeypatch, "fx", "--raw-columns", "X:long")
    assert any("--raw-columns does not apply to --kind streaming" in r for r in refused), refused


def test_a_new_source_names_the_variable_its_credential_is_read_from():
    notes = backfill.bounded_worker("fx", "fx_rates", "px:float", transport="odbc").notes
    assert any("UQF_SOURCE_CRED_FX" in n and "fixture" in n for n in notes)


def test_a_worker_is_pointed_at_a_quality_check():
    notes = backfill.bounded_worker("fx", "fx_rates", "px:float").notes
    assert any("quality_check" in n for n in notes)


# ------------------------------------------------- held to the q they restate


def test_the_transports_are_the_ones_q_registers():
    """The surface's list is generated from these calls; this catches a
    registration added without re-exporting the surface."""
    # in load order: source_local_hdb.q registers `local` itself (#3488), after
    # source_transports.q
    registered = [
        name
        for path in (TRANSPORTS_Q, TRANSPORTS_Q.with_name("source_local_hdb.q"))
        for name in re.findall(
            r"^\.qetl\.source\.register_transport\[`(\w+);", path.read_text(), re.M
        )
    ]
    assert transports.names() == tuple(registered)
    assert transports.default() == "ipc"


def _surface_with_rows(tmp_path, rows):
    """A tree whose transports.csv has the committed header and these rows."""
    path = tmp_path / transports.TRANSPORTS_FILE
    path.parent.mkdir(parents=True)
    committed = (UQF_ROOT / transports.TRANSPORTS_FILE).read_text().splitlines(keepends=True)
    path.write_text(committed[0] + "".join(rows))
    return tmp_path


def test_a_duplicated_transport_row_is_refused(tmp_path):
    """#2628: get() read the first copy while the surface check read the last."""
    row = '"ipc","1","stale","localhost:5010","/ q"\n'
    root = _surface_with_rows(tmp_path, [row, row.replace("stale", "host:port")])
    with pytest.raises(UqsError, match="repeats ipc"):
        transports.get("ipc", root)


def test_two_default_transports_are_refused_by_name(tmp_path):
    rows = ['"ipc","1","a","b","/ q"\n', '"odbc","1","a","b","/ q"\n']
    with pytest.raises(UqsError, match="marks 2 transports as the default, not one: ipc, odbc"):
        transports.default(_surface_with_rows(tmp_path, rows))


@pytest.mark.parametrize("name", transports.names())
def test_a_scaffolded_source_takes_its_words_from_the_surface(name):
    t = transports.get(name)
    plan = backfill.bounded_worker("fx", "fx_rates", "px:float", transport=name)
    body = _body(plan, "sources/fx.q")
    assert t.query_note.splitlines()[0] in body, "the transport's query guidance"
    if not t.default:
        assert f'credential_example:"SCAFFOLDED: e.g. {t.example}"' in body
    assert any(t.expects in n for n in plan.notes), "and what its credential is"


# ----------------------------------------------------------------- the command


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (
            [
                "x",
                "--kind",
                "backfill",
                "--outputs",
                "x",
                "--schema",
                "a:float",
                "--start-with-all",
            ],
            # refused as a misplaced option, before planning (MODSCAF-6)
            "--start-with-all does not apply to --kind backfill",
        ),
        (
            ["x", "--outputs", "x", "--schema", "a:float", "--transport", "odbc"],
            "--transport does not apply to --kind streaming",
        ),
    ],
)
def test_an_option_that_does_not_apply_to_the_kind_is_refused(argv, message, monkeypatch):
    """The message, not only the exit code: `_die` logs through loguru, which
    CliRunner cannot capture (see test_cli.py), so it is recorded here."""
    from uqs.cli.job import create

    refused: list[str] = []

    def record(exc: Exception) -> None:
        refused.append(str(exc))
        raise SystemExit(1)

    monkeypatch.setattr(create, "_die", record)
    result = runner.invoke(cli.app, ["job", "new", *argv, "--dry-run"])
    assert result.exit_code == 1
    assert refused and message in refused[0]


def test_without_q_the_contract_surface_step_is_named(tmp_path, monkeypatch):
    """No q, no export: the command says what to run instead of leaving the
    contract-surface hook to fail on the next commit unexplained."""
    from uqs.cli.job import regenerate

    monkeypatch.setattr(regenerate, "q_interpreter", lambda: None)
    assert regenerate._regenerate_with_q(tmp_path) is None


class _Died(Exception):
    pass


def _write_plan_dies(
    monkeypatch,
    plan,
    root: Path,
    *,
    dry_run: bool,
    q: bool,
    regenerates: bool = True,
    apply=lambda plan, root: [Path("x.q")],
):
    """write_plan over `plan` with nothing written: the message it dies with,
    or None. Whether q is installed and whether regeneration succeeds are set."""
    from uqs.cli.job import regenerate

    died: list[str] = []

    def die(exc):
        died.append(str(exc))
        raise _Died

    monkeypatch.setattr(regenerate, "_die", die)
    monkeypatch.setattr(regenerate, "q_interpreter", lambda: Path("q") if q else None)
    monkeypatch.setattr(regenerate.write, "apply_plan", apply)
    monkeypatch.setattr(regenerate.write, "prepare", lambda plan, root: None)
    monkeypatch.setattr(regenerate, "report_regeneration", lambda root: regenerates)
    try:
        regenerate.write_plan(plan, root, dry_run=dry_run)
    except _Died:
        return died[0]
    return None


def test_a_scaffold_whose_regeneration_fails_exits_nonzero(monkeypatch, tmp_path):
    """#2916: `could not regenerate` was printed and `job new` exited 0, as
    `job remove` did until #2843 - so a refused operational-docs left the port
    lock without the new process, and nothing said the command had failed."""
    plan = backfill.bounded_worker("fx", "fx_rates", "px:float")
    message = _write_plan_dies(
        monkeypatch, plan, tmp_path, dry_run=False, q=True, regenerates=False
    )
    assert message is not None and message.startswith(
        "scaffolded fx_backfill, but the tree does not regenerate"
    )
    assert _write_plan_dies(monkeypatch, plan, tmp_path, dry_run=False, q=True) is None


def test_a_write_failure_is_one_error_not_a_traceback(monkeypatch, tmp_path):
    """#3468: a read-only file under `job new` surfaced as a raw PermissionError."""

    def unwritable(plan, root):
        raise PermissionError("[Errno 13] Permission denied: 'docs/services/README.md'")

    plan = backfill.bounded_worker("fx", "fx_rates", "px:float")
    message = _write_plan_dies(monkeypatch, plan, tmp_path, dry_run=False, q=True, apply=unwritable)
    assert message is not None and "Permission denied" in message


@pytest.mark.parametrize("dry_run", [False, True])
def test_without_q_a_scaffold_that_defines_a_table_is_refused_before_writing(
    monkeypatch, tmp_path, dry_run
):
    """#2916: without q, plant-schema could not record the new table, so its
    export went stale and every later `job new` - a --dry-run too - was refused.
    The dry run refuses what the real run would (#2827)."""
    plan = backfill.bounded_worker("fx", "fx_rates", "px:float")
    message = _write_plan_dies(monkeypatch, plan, tmp_path, dry_run=dry_run, q=False)
    assert message is not None
    assert "fx_backfill defines a plant table in src/etl/plant_tables.q" in message
    assert "needs q" in message and "Nothing was written" in message


@pytest.mark.parametrize("dry_run", [False, True])
def test_a_refused_plan_is_refused_before_it_is_printed(monkeypatch, tmp_path, dry_run):
    """ERRMSG3-11: a taken name got the whole plan and its next steps, then the refusal."""
    from uqs.cli.job import regenerate

    printed: list[str] = []
    monkeypatch.setattr(regenerate.console, "print", lambda *a, **_k: printed.append(str(a)))
    monkeypatch.setattr(regenerate, "_die", lambda exc: (_ for _ in ()).throw(_Died(str(exc))))

    def taken(plan, root):
        raise UqsError("a job called 'fx_backfill' already exists")

    monkeypatch.setattr(regenerate.write, "prepare", taken)
    plan = backfill.bounded_worker("fx", "fx_rates", "px:float", define_table=False,
                                   target_columns=[("px", "`float$()")])  # fmt: skip
    with pytest.raises(_Died, match="already exists"):
        regenerate.write_plan(plan, tmp_path, dry_run=dry_run)
    assert printed == []


def test_without_q_a_scaffold_into_an_existing_table_is_still_written(monkeypatch, tmp_path):
    plan = backfill.bounded_worker(
        "fx", "fx_rates", "px:float", define_table=False, target_columns=[("px", "`float$()")]
    )
    assert _write_plan_dies(monkeypatch, plan, tmp_path, dry_run=False, q=False) is None


def test_two_scaffolds_at_once_take_turns_and_neither_loses_its_lines(monkeypatch, tmp_path):
    """#2919: two `job new` runs each read the files they append to and wrote
    back what they had read plus their own lines - both exited 0 and one job's
    registrations were gone. The second now waits for the first's write and
    regeneration, says so, and appends to what the first left."""
    import threading

    from uqs.cli.job import regenerate
    from uqs.scaffold.plan import ScaffoldPlan

    target = tmp_path / "plant_tables.q"
    target.write_text("tables\n")
    first_read, go = threading.Event(), threading.Event()
    printed: list[str] = []

    def apply_plan(plan, root):
        text = target.read_text()
        first_read.set()
        go.wait(10)
        target.write_text(text + plan.name + "\n")
        return [target]

    class _Console:
        def print(self, *args, **_):
            printed.append(" ".join(map(str, args)))

    monkeypatch.setattr(regenerate, "console", _Console())
    monkeypatch.setattr(regenerate, "refuse_a_table_without_q", lambda plan: None)
    monkeypatch.setattr(regenerate.write, "apply_plan", apply_plan)
    monkeypatch.setattr(regenerate, "report_regeneration", lambda root: True)
    runs = [
        threading.Thread(
            target=regenerate.write_plan,
            args=(ScaffoldPlan(name=name, actions=[], notes=[]), tmp_path),
            kwargs={"dry_run": False},
        )
        for name in ("job_a", "job_b")
    ]
    runs[0].start()
    assert first_read.wait(10)
    runs[1].start()
    deadline = time.monotonic() + 10
    while not any(line.startswith("[yellow]waiting[/]") for line in printed):
        assert time.monotonic() < deadline, "the second run neither waited nor said so"
        time.sleep(0.01)
    go.set()
    for run in runs:
        run.join(10)
    assert target.read_text() == "tables\njob_a\njob_b\n"
    assert any(f"holds {tmp_path / regenerate.TREE_LOCK}" in line for line in printed)


def test_a_scaffold_regenerates_every_file_a_new_table_or_source_makes_stale():
    """q_facts.py records a new source and a worker's dataset, and
    tableproperties.csv - read from it - lists getdata's tables: left stale,
    their --check hooks and test_catalog.q failed straight after `uqs job new`,
    and `uqs config sources stub` refused the scaffold's own source (#2461)."""
    from uqs.cli.job import regenerate

    targets = [d[1] for d in (*regenerate._DERIVED, *regenerate._WITH_Q)]
    assert {"q-facts", "table-properties", "contract-surface"} <= set(targets)
    assert targets.index("q-facts") < targets.index("table-properties")
    # hunt1220 roundtrip #1: --schema-from a sorted table writes a sorting line
    assert targets.index("plant-schema") < targets.index("sort-config")


def test_a_backfill_into_a_vendored_table_does_not_redefine_it():
    """`quote` is the starter pack's table: --schema shape only the new source,
    and the plant gets no second, source-shaped `quote` definition (#1602).
    A derivation, since a passthrough between the two shapes is refused (#1593)."""
    result = CliRunner().invoke(
        cli.app,
        ["job", "new", "qt", "--kind", "backfill", "--outputs", "quote",
         "--schema", "sym:symbol, bid:float", "--transform", "derive", "--dry-run"],
    )  # fmt: skip
    assert result.exit_code == 0, result.output
    assert "create src/etl/sources/qt.q" in result.output
    assert "plant_tables.q" not in result.output
    assert "uqs_catalog.q" not in result.output
    assert "test_stack_tables.q" not in result.output


@pytest.mark.parametrize(
    ("argv", "given"),
    [
        (["--schema", "a:float"], ("a:float", None)),
        (["--schema-from", "quote"], (None, "quote")),
    ],
)
def test_a_new_tables_shape_is_schema(monkeypatch, argv, given):
    """#1739: --columns is which columns of a table to show (`status`), so a
    new table's shape is --schema."""
    seen = []

    def resolve_shape(columns, columns_from, definitions):
        seen.append((columns, columns_from))
        raise UqsError("stop here")

    monkeypatch.setattr(create.columns_mod, "resolve_shape", resolve_shape)
    _refusals(monkeypatch, "x", "--outputs", "x", *argv)
    assert seen == [given]


def test_a_new_tables_catalog_entry_says_whether_it_is_read_bounded():
    """test_catalog.q needs a querypolicy.csv row or a .qcat.unbounded reason
    for every browsable table: the scaffold writes a SCAFFOLDED reason beside
    the description, which the to-do list finds and `uqs job remove` takes
    back out (#2461)."""
    from uqs.scaffold.catalog import catalog_actions
    from uqs.scaffold.remove_edits import drop_catalog

    notes: list[str] = []
    (action,) = catalog_actions("hunt_metric", [], notes)
    assert ".qcat.unbounded[`hunt_metric]:\n" in action.body
    reason = action.body.split(".qcat.unbounded[`hunt_metric]:\n", 1)[1]
    assert reason.strip().startswith('"SCAFFOLDED:') and reason.rstrip().endswith('";')
    assert any(".qcat.unbounded" in n for n in notes)
    before = "x:1;\n"
    assert drop_catalog(before + action.body, "hunt_metric") == before
