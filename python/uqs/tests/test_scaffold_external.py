"""`uqs job new NAME --kind connector` (#715): a Python publisher outside q, its
raw table, and the q job that reshapes it - written, found, and removed."""

from __future__ import annotations

import re
import shutil
import subprocess
import sys
import types
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.external import feeds, lifecycle
from uqs.external.kafka_streamer import ACCEPT_Q
from uqs.model import dependencies
from uqs.paths import CATALOG_FILE, STACK_TABLES_TEST, TABLES_FILE, UqsError
from uqs.scaffold import write
from uqs.scaffold.docs import SHOWCASE_PAGE, STACK_PAGE
from uqs.scaffold.external import external_feed, external_files
from uqs.scaffold.plan import WriteMode
from uqs.scaffold.profile import PROFILES_FILE, UNPROFILED_FILE
from uqs.scaffold.remove import plan_removal

UQF_ROOT = Path(__file__).resolve().parents[3]
runner = CliRunner()


def _plan():
    return external_feed(
        "ws",
        "ws_raw",
        "ws_quotes",
        "sym:symbol, px:float",
        known_tables={"quote"},
        unprofiled="a test feed",
    )


def _body(plan, suffix: str) -> str:
    return next(a.body for a in plan.actions if str(a.path).endswith(suffix))


def test_the_plan_writes_both_halves_and_both_tables():
    plan = _plan()
    paths = {str(a.path) for a in plan.actions}
    assert set(external_files("ws")) <= paths, "streamer, feed module, and their test"
    assert "src/etl/streaming/ws.q" in paths, "the q job reshaping the raw table"
    tables = "".join(a.body for a in plan.actions if a.path == TABLES_FILE)
    assert "ws_raw:([]" in tables and "ws_quotes:([]" in tables


def test_the_q_job_subscribes_to_the_raw_table_and_publishes_the_other():
    job = _body(_plan(), "streaming/ws.q")
    assert "enlist `ws_raw" in job and "enlist `ws_quotes" in job


def test_the_generated_python_compiles_and_never_sends_time():
    plan = _plan()
    streamer = _body(plan, "ws_streamer.py")
    compile(streamer, "ws_streamer.py", "exec")
    compile(_body(plan, "ws_feed.py"), "ws_feed.py", "exec")
    assert 'WIRE = {"sym": "s", "px": "f"}' in streamer, (
        ".u.upd stamps time; the publisher must not"
    )
    assert "SCAFFOLDED" in streamer and "NotImplementedError" in streamer


@pytest.mark.parametrize("name", ["ws", "kfeed"])
def test_the_generated_python_passes_the_repos_ruff(name):
    """#2504: an untouched scaffold is committable - the pinned ruff the
    pre-commit hooks run (lint, isort, format) accepts every Python file it
    writes, read with this repository's own configuration."""
    plan = external_feed(
        name,
        f"{name}_raw",
        f"{name}_out",
        "sym:symbol, px:float",
        known_tables={"quote"},
        unprofiled="a test feed",
    )
    created = [a for a in plan.actions if a.path.suffix == ".py" and a.mode is WriteMode.CREATE]
    assert len(created) == 3
    for action in created:
        for check in (["check", "--no-fix"], ["format", "--check"]):
            result = subprocess.run(
                [sys.executable, "-m", "ruff", *check, "--stdin-filename", str(action.path), "-"],
                input=action.body,
                text=True,
                capture_output=True,
                cwd=UQF_ROOT,
            )
            assert result.returncode == 0, f"ruff {check[0]} {action.path}:\n{result.stdout}"


class _Q:
    """kola.Q, recording each sync and answering as the plant would."""

    sent: list[tuple] = []
    answer: object = True

    def __init__(self, *args, **kwargs):
        pass

    def connect(self):
        pass

    def sync(self, *args):
        _Q.sent.append(args)
        return _Q.answer


def _streamer(monkeypatch, schema: str = "sym:symbol, px:float") -> dict:
    _Q.sent, _Q.answer = [], True
    monkeypatch.setitem(sys.modules, "kola", types.SimpleNamespace(Q=_Q))
    plan = external_feed("ws", "ws_raw", "ws_quotes", schema, known_tables={"quote"},
                         unprofiled="a test feed")  # fmt: skip
    streamer: dict = {"__name__": "ws_streamer"}
    exec(compile(_body(plan, "ws_streamer.py"), "ws_streamer.py", "exec"), streamer)
    monkeypatch.setenv("UQF_TP_CREDENTIAL", "u:p")  # from its launcher, never argv (#1853)
    return streamer


def test_the_generated_publisher_sends_a_list_of_columns_in_field_order(monkeypatch):
    """#1580: .u.upd gets one list per column, by position. The segmented
    tickerplant prepends its time column with `(enlist ...),x`, which a list
    accepts and a dictionary answers with `type`."""
    streamer = _streamer(monkeypatch)
    streamer["batches"] = lambda: iter([[{"px": 1.0, "sym": "BTC"}, {"px": 2.0, "sym": "ETH"}]])
    assert streamer["main"](["--port", "5010"]) == 0
    ((fn, table, columns),) = _Q.sent
    assert (fn, table) == (ACCEPT_Q, "ws_raw")
    assert [c.to_list() for c in columns] == [["BTC", "ETH"], [1.0, 2.0]]


def test_the_generated_publisher_types_each_column_as_the_raw_table_declares(monkeypatch):
    """#2873: a float column of whole numbers went as longs, an int beside a
    float as a general list, a None as `::` - each refused by the plant."""
    import polars as pl  # noqa: PLC0415

    streamer = _streamer(monkeypatch, "sym:symbol, px:float, n:long, ok:boolean, c:char")
    rows = [{"sym": "A", "px": 100, "n": None, "ok": True, "c": "x"},
            {"sym": "B", "px": 100.5, "n": 7, "ok": False, "c": "y"}]  # fmt: skip
    sym, px, n, ok, c = streamer["to_columns"](rows)
    assert (sym.dtype, px.dtype, n.dtype, ok.dtype) == (pl.Categorical, pl.Float64, pl.Int64,
                                                        pl.Boolean)  # fmt: skip
    assert px.to_list() == [100.0, 100.5] and n.to_list() == [None, 7]
    assert c == b"xy"


def test_the_generated_publisher_raises_for_a_batch_the_plant_refused(monkeypatch):
    """#2873: the bare `.u.upd` returned for an update the tickerplant sent to
    its error log, so the author's acknowledgement after it ran and the batch
    was gone. ACCEPT_Q answers the error text, and publish raises on it."""
    streamer = _streamer(monkeypatch)
    _Q.answer = "type"
    streamer["batches"] = lambda: iter([[{"px": 1.0, "sym": "BTC"}]])
    with pytest.raises(UqsError, match="refused the ws_raw batch .* NOT stored.*: type"):
        streamer["main"](["--port", "5010"])


def test_the_feed_module_declares_itself_for_the_cli():
    feed = _body(_plan(), "ws_feed.py")
    assert "FEED = ExternalFeed(" in feed
    assert "def start(paths: UqsPaths, options: Mapping[str, Any]) -> int:" in feed
    assert 'produces={RAW_TABLE: "the external ws feed (`uqs connector start ws`)"}' in feed


def test_the_generated_start_waits_for_its_streamer_to_stay_up(tmp_path):
    """#3176: as cryptorust's recorders do, so a streamer that exits at once is
    a failed start rather than a pid nothing runs under."""
    feed: dict = {"__name__": "ws_feed", "__file__": str(tmp_path / "ws_feed.py")}
    exec(compile(_body(_plan(), "ws_feed.py"), "ws_feed.py", "exec"), feed)
    started: dict = {}
    feed["connection"] = types.SimpleNamespace(
        tickerplant_port=lambda paths, base: 5010,
        tp_credential=lambda c: "u:p",
        credential_env=lambda c: {},
        TP_HOST="localhost",
    )
    feed["_process"] = lambda paths: types.SimpleNamespace(
        start=lambda cmd, **kw: started.update(kw) or 7
    )
    paths = types.SimpleNamespace(repo_root=tmp_path)
    assert feed["start"](paths, {"base_port": None, "tp_credential": None}) == 7
    assert started["settle_seconds"] == lifecycle.START_SETTLE_SECONDS > 0


@pytest.mark.parametrize(
    ("raw", "message"),
    [("quote", "already a plant table"), ("ws_quotes", "must differ")],
)
def test_a_raw_table_that_exists_or_doubles_the_output_is_refused(raw, message):
    with pytest.raises(UqsError, match=message):
        external_feed("ws", raw, "ws_quotes", "sym:symbol", known_tables={"quote"})


def test_discover_finds_a_module_that_declares_a_feed(monkeypatch):
    feed = feeds.ExternalFeed("fake", lambda p, o: 1, lambda p: None, lambda p: {})
    module = types.ModuleType("uqs.external.fake_feed")
    module.FEED = feed  # ty: ignore[unresolved-attribute]
    monkeypatch.setitem(sys.modules, "uqs.external.fake_feed", module)
    real = feeds.pkgutil.iter_modules
    monkeypatch.setattr(
        feeds.pkgutil,
        "iter_modules",
        lambda path: [*real(path), types.SimpleNamespace(name="fake_feed")],
    )
    assert feeds.discover()["fake"] is feed


def test_every_connector_declares_itself():
    """#1776: no feed is hand-wired into the CLI any more."""
    assert {"kafka", "crypto", "crypto-fills"} <= set(feeds.discover())


def test_raw_table_is_refused_on_another_kind_and_required_on_external():
    other = runner.invoke(cli.app, ["job", "new", "x", "--raw-table", "r", "--dry-run"])
    assert other.exit_code != 0
    missing = runner.invoke(cli.app, ["job", "new", "x", "--kind", "connector", "--dry-run"])
    assert missing.exit_code != 0


@pytest.fixture
def tree(tmp_path: Path) -> Path:
    shutil.copytree(UQF_ROOT / "src", tmp_path / "src")
    shutil.copytree(UQF_ROOT / "scripts" / "processes", tmp_path / "scripts" / "processes")
    for rel in (
        STACK_TABLES_TEST,
        PROFILES_FILE,
        UNPROFILED_FILE,
        STACK_PAGE,
        SHOWCASE_PAGE,
    ):
        (tmp_path / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(UQF_ROOT / rel, tmp_path / rel)
    for rel in ("python/uqs/src/uqs/external", "python/uqs/tests"):
        (tmp_path / rel).mkdir(parents=True, exist_ok=True)
    return tmp_path


def test_scaffold_then_remove_leaves_the_tree_as_it_was(tree):
    watched = [
        TABLES_FILE,
        STACK_TABLES_TEST,
        STACK_PAGE,
        SHOWCASE_PAGE,
        CATALOG_FILE,
    ]
    before = {p: (tree / p).read_text() for p in watched}
    write.apply_plan(_plan(), tree)
    assert all((tree / f).is_file() for f in external_files("ws"))
    plan_removal(tree, "ws").apply(tree)
    assert not any((tree / f).exists() for f in external_files("ws")), "the Python pair goes"
    assert not (tree / "src/etl/streaming/ws.q").exists()
    after = {p: (tree / p).read_text() for p in watched}
    assert after == before, "tables, lists and catalog restored"
    assert dependencies.external_producers(tree) == {}, "what it produced went with its module"


def test_a_scaffolded_feed_names_its_raw_table_where_the_stack_looks(tree):
    """#888: the raw table is fed from outside the stack, and the two places
    that must say so do, without a hand edit: the feed's own `produces`, which
    `uqs start` and test_dependencies read (#1776), and the catalog, which
    test_catalog.q reads. dependencies.py is not edited."""
    assert dependencies.external_producers(tree) == {}
    write.apply_plan(_plan(), tree)
    assert dependencies.external_producers(tree) == {
        "ws_raw": "the external ws feed (`uqs connector start ws`)"
    }
    catalog = (tree / CATALOG_FILE).read_text()
    assert ".qcat.hidden[`ws_raw]:" in catalog and ".qcat.describe[`ws_quotes]" in catalog


#: Run in a process of its own: the CLI builds `connector start` at import.
_HELP_WITH_A_SCAFFOLDED_FEED = """
import dataclasses, pkgutil, sys, types
from uqs.external import feeds, lifecycle
from uqs.external.kafka_streamer import ACCEPT_Q
module = types.ModuleType("uqs.external.ws_feed")
exec(compile(sys.stdin.read(), "ws_feed.py", "exec"), module.__dict__)
option = feeds.FeedOption("ws_url", "Websocket to subscribe to", default="wss://x")
module.FEED = dataclasses.replace(module.FEED, options=(option,))
sys.modules["uqs.external.ws_feed"] = module
# ws_raw is in the plan's scratch tree, not this one's plant_tables.q (#1786)
feeds.unplanted = lambda feed, paths: []
real = pkgutil.iter_modules
pkgutil.iter_modules = lambda path: [*real(path), types.SimpleNamespace(name="ws_feed")]
from typer.testing import CliRunner
from uqs import cli
def run(*argv):
    print(CliRunner().invoke(cli.app, list(argv), env={"COLUMNS": "300"}).output)
run("connector", "start", "--help")
run("connector", "restart", "ws", "-n", "--ws-url", "y")
"""


def test_a_scaffolded_feed_with_options_reaches_connector_start_help():
    """#1776: a feed declares its options, and `connector start` and `restart`
    take them - no CLI edit, which only option-less feeds could do before."""
    done = subprocess.run(
        [sys.executable, "-c", _HELP_WITH_A_SCAFFOLDED_FEED],
        input=_body(_plan(), "ws_feed.py"),
        capture_output=True,
        text=True,
        check=False,
        timeout=120,
    )
    assert done.returncode == 0, done.stderr
    # CI forces colour: compare the text without its escape codes
    out = re.sub(r"\x1b\[[0-9;]*m", "", done.stdout)
    assert "--ws-url" in out and "Websocket to subscribe to" in out and "(ws)" in out
    assert "would restart ws with ws_url=y" in out


def test_a_feed_can_publish_onto_an_existing_canonical_table():
    """#1581: --schema shapes the NEW raw table, which an external feed
    always defines. Onto an existing output they were forwarded to the q job,
    which refused them as shaping nothing - and dropping them is not allowed."""
    plan = external_feed(
        "ws", "ws_raw", "quote", "sym:symbol, px:float",
        known_tables={"quote"}, unprofiled="a test feed",
    )  # fmt: skip
    tables = "".join(a.body for a in plan.actions if a.path == TABLES_FILE)
    assert ".qetl.plant.ws_raw:" in tables, "the raw table is still defined"
    assert ".qetl.plant.quote:" not in tables, "the existing output is not redefined"


@pytest.mark.parametrize("outputs", ["quote,trade", "quote, trade"])
def test_a_feed_can_publish_onto_two_existing_tables(outputs):
    """MODSCAF-5: --outputs was compared as one string, so two existing tables
    were "new" and --schema reached the q job, which refused it as shaping
    nothing; and with a space, the job refused " trade" as a table name."""
    plan = external_feed(
        "ws", "ws_raw", outputs, "sym:symbol, px:float",
        known_tables={"quote", "trade"}, unprofiled="a test feed",
    )  # fmt: skip
    tables = "".join(a.body for a in plan.actions if a.path == TABLES_FILE)
    assert ".qetl.plant.ws_raw:" in tables and ".qetl.plant.trade:" not in tables
    assert "`quote`trade" in _body(plan, "streaming/ws.q")


def test_a_raw_table_among_the_outputs_is_refused():
    with pytest.raises(UqsError, match="--raw-table and --outputs must differ"):
        external_feed("ws", "ws_raw", "quote, ws_raw", "sym:symbol", known_tables={"quote"})


def test_every_connector_pid_file_is_its_runtimes_like_its_log(tmp_path):
    """#3204 UQS3-5: the pid files sat in the checkout, shared by every
    runtime, while each runtime's log was its own - so one runtime's start
    refused while another's connector ran, and its stop stopped that one."""
    from uqs.paths import paths_for_root  # noqa: PLC0415

    module = types.ModuleType("ws_feed")
    exec(compile(_body(_plan(), "ws_feed.py"), "ws_feed.py", "exec"), module.__dict__)  # noqa: S102
    one, two = (paths_for_root(tmp_path, runtime) for runtime in ("uqf", "crypto"))
    for paths in (one, two):
        pids = [
            module._process(paths).pid_path,
            paths.crypto_recorder_pid_path,
            paths.crypto_fills_recorder_pid_path,
            paths.kafka_feed_pid_path,
        ]
        assert {p.parent for p in pids} == {paths.log_dir.parent}, pids
    assert module._process(one).pid_path != module._process(two).pid_path
