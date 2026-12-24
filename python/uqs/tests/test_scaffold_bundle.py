"""`uqs job new ... --bundle DIR` (scaffold/bundle.py, cli/job/create_bundle.py).

The planners read this tree, through a scratch copy with the bundle installed;
every test writes only into a bundle under tmp_path, and checks that the tree's
own files are left as they were.
"""

from __future__ import annotations

import importlib.util
import json
import re
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.job import create, create_bundle, create_reaction
from uqs.paths import CATALOG_FILE, STACK_TABLES_TEST, TABLES_FILE, UqsError
from uqs.scaffold import bundle as bundle_mod
from uqs.scaffold.plan import FileAction, ScaffoldPlan, WriteMode
from uqs.stack import bundle_additions, bundles

UQF_ROOT = Path(__file__).resolve().parents[3]
TRADES = [
    "mock_trades", "--kind", "backfill", "--outputs", "mock_trades",
    "--schema", "trade_time:timestamp, sym:symbol, px:float",
]  # fmt: skip


@pytest.fixture
def tree_files():
    """The tree files a tree scaffold appends to; each test asserts they are unchanged."""
    paths = [UQF_ROOT / p for p in (TABLES_FILE, CATALOG_FILE, STACK_TABLES_TEST)]
    before = {p: p.read_text() for p in paths}
    yield
    assert {p: p.read_text() for p in paths} == before, "--bundle wrote into the tree"


def _job_new(argv: list[str], monkeypatch) -> tuple[str, list[str]]:
    """Run `uqs job new`; return its output and any refusal it raised."""
    refused: list[str] = []

    def record(exc: Exception) -> None:
        refused.append(str(exc))
        raise SystemExit(1)

    for module in (create, create_bundle, create_reaction):
        monkeypatch.setattr(module, "_die", record)
    result = CliRunner().invoke(cli.app, ["job", "new", *argv])
    assert refused or result.exception is None, result.exception
    return result.stdout, refused


def test_a_backfill_lands_in_a_new_bundle(tmp_path, monkeypatch, tree_files):
    folder = tmp_path / "mockups"
    _out, refused = _job_new([*TRADES, "--bundle", str(folder)], monkeypatch)
    assert refused == []
    assert json.loads((folder / "bundle.json").read_text()) == {
        "name": "mockups",
        "version": bundle_mod.FIRST_VERSION,
    }
    names = sorted(p.name for p in folder.iterdir())
    assert names == [
        "bundle.json", "catalog.q", "mock_trades.q", "mock_trades_backfill.q",
        "tables.q", "test_mock_trades_backfill.q",
    ]  # fmt: skip
    # The first table makes tables.q, with no leading blank line.
    assert (folder / "tables.q").read_text().startswith("/ ")
    # And what was written is a bundle the installer reads.
    bundles.read_bundle(folder)


def test_a_bundle_scaffold_writes_under_the_tree_lock(tmp_path, monkeypatch, tree_files):
    """#3672: two `job new --bundle` at once lost one's tables.q / catalog.q entry."""
    from contextlib import contextmanager

    held: list[str] = []

    @contextmanager
    def lock(_root):
        held.append("taken")
        yield
        held.append("released")

    real = create_bundle.write.apply_plan
    monkeypatch.setattr(create_bundle, "tree_lock", lock)
    monkeypatch.setattr(
        create_bundle.write, "apply_plan", lambda *a, **kw: held.append("write") or real(*a, **kw)
    )
    _out, refused = _job_new([*TRADES, "--bundle", str(tmp_path / "mockups")], monkeypatch)
    assert refused == []
    assert held == ["taken", "write", "released"]


def test_a_second_job_sees_the_first(tmp_path, monkeypatch, tree_files):
    """A reaction on the bundle's own dataset: no worker in the TREE fills
    mock_trades, so planning against the tree alone would refuse it."""
    folder = tmp_path / "mockups"
    _job_new([*TRADES, "--bundle", str(folder)], monkeypatch)
    argv = ["mock_rollup", "--triggered-by", "mock_trades", "--bundle", str(folder)]
    _out, refused = _job_new(argv, monkeypatch)
    assert refused == []
    assert (folder / "mock_rollup.q").is_file()


def test_a_streaming_job_may_subscribe_to_a_bundle_table(tmp_path, monkeypatch, tree_files):
    folder = tmp_path / "mockups"
    feed = ["mock_ticks", "--outputs", "mock_ticks", "--schema", "sym:symbol, bid:float"]
    _job_new([*feed, "--bundle", str(folder)], monkeypatch)
    etl = ["mock_mids", "--subscribe-to", "mock_ticks", "--outputs", "mock_mids",
           "--schema", "sym:symbol, mid:float", "--bundle", str(folder)]  # fmt: skip
    _out, refused = _job_new(etl, monkeypatch)
    assert refused == []
    assert "mock_mids:([]" in (folder / "tables.q").read_text()


def test_a_transform_mode_job_carries_its_transform_in_its_own_bundle_file(
    tmp_path, monkeypatch, tree_files
):
    """#3204: a tree scaffold writes the transform to src/etl/transforms/, which
    a bundle has no place for - so the bundle's job file holds it."""
    folder = tmp_path / "mockups"
    feed = ["mock_ticks", "--outputs", "mock_ticks", "--schema", "sym:symbol, bid:float"]
    _job_new([*feed, "--bundle", str(folder)], monkeypatch)
    echo = ["mock_echo", "--subscribe-to", "mock_ticks", "--outputs", "mock_echo",
            "--schema-from", "mock_ticks", "--transform", "passthrough",
            "--bundle", str(folder)]  # fmt: skip
    _out, refused = _job_new(echo, monkeypatch)
    assert refused == []
    job = (folder / "mock_echo.q").read_text()
    assert "on_batch" in job and ".qetl.transform.passthrough[`mock_echo_passthrough;" in job
    assert "\\d .qpipe" not in job, "written fully qualified"
    # #3348: the job's define refuses a transform not yet registered, so the
    # transform must come first in the one file
    assert job.index(".qetl.transform.passthrough[") < job.index(".qetl.job.stream.define[")
    bundles.read_bundle(folder)


def test_a_bundle_job_passes_the_nested_contexts_gate(tmp_path, monkeypatch, tree_files):
    """#2502: a bundle's job file is written fully qualified, as a tree one is:
    the nested-contexts gate scans sidecars/, and installing copies it to src/."""
    spec = importlib.util.spec_from_file_location(
        "nested_contexts_2502", UQF_ROOT / "scripts/gates/policy/nested_contexts.py"
    )
    assert spec is not None and spec.loader is not None
    gate = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(gate)
    folder = tmp_path / "sidecars" / "bx"
    argv = ["bx", "--subscribe-to", "trades", "--outputs", "bx_out",
            "--schema", "sym:symbol, px:float", "--bundle", str(folder)]  # fmt: skip
    _out, refused = _job_new(argv, monkeypatch)
    assert refused == [] and (folder / "bx.q").is_file()
    assert gate.problems(tmp_path) == []
    assert ".qpipe.job.bx.on_batch:" in (folder / "bx.q").read_text()


def test_a_dry_run_writes_nothing(tmp_path, monkeypatch, tree_files):
    folder = tmp_path / "mockups"
    out, refused = _job_new([*TRADES, "--bundle", str(folder), "--dry-run"], monkeypatch)
    assert refused == [] and not folder.exists()
    assert "tests/q/test_stack_tables.q" in out  # named among what a bundle does not write


@pytest.mark.parametrize("option", [["--profile", "essential"], ["--unprofiled", "why"]])
def test_a_profile_option_is_refused(tmp_path, monkeypatch, option):
    argv = ["mock_ticks", "--outputs", "mock_ticks", "--schema", "sym:symbol", *option]
    _out, refused = _job_new([*argv, "--bundle", str(tmp_path / "mockups")], monkeypatch)
    assert refused and "does not apply with --bundle" in refused[0]


def test_a_bundle_job_is_told_how_it_joins_a_stack_not_to_pick_a_profile(
    tmp_path, monkeypatch, tree_files
):
    """--profile and --unprofiled are refused with --bundle, so a note telling
    the operator to pass one led straight into that refusal (#2488)."""
    argv = ["mock_q2", "--outputs", "mock_q2", "--schema",
            "source_time:timestamp, sym:symbol, px:float",
            "--bundle", str(tmp_path / "mockups"), "--dry-run"]  # fmt: skip
    out, refused = _job_new(argv, monkeypatch)
    assert refused == []
    notes = [line for line in out.splitlines() if "note:" in line]
    assert not [n for n in notes if "--profile" in n or "--unprofiled" in n], notes
    assert any("runtime_bundles.json" in n and "uqs deploy push --jobs" in n for n in notes)


def test_the_test_command_a_bundle_scaffold_names_runs_that_bundle():
    """#3204 UQS3-12: the note named test_bundle_suites.py, which runs only
    the bundles under sidecars/ - never one scaffolded anywhere else."""
    out = bundle_mod.into_bundle(ScaffoldPlan("x", [], []), Path("elsewhere/mockups"))
    assert "uv run python scripts/dev/bundle_suite.py elsewhere/mockups" in out.notes[-1]
    assert "test_bundle_suites" not in out.notes[-1]


def test_every_sidecar_readme_names_its_bundle_by_a_path_bundle_suite_reads():
    """#3204 UQS3-13: bundle_suite.py takes a bundle FOLDER, and a README
    that gave the bare name had it refused."""
    commands = [
        (readme, arg)
        for readme in sorted((UQF_ROOT / "sidecars").glob("*/README.md"))
        for arg in re.findall(r"scripts/dev/bundle_suite\.py ([\w./-]+)", readme.read_text())
        if not arg.startswith("-")
    ]
    assert commands, "the READMEs no longer name bundle_suite.py - rewrite this test"
    for readme, arg in commands:
        assert bundles.is_bundle(UQF_ROOT / arg), f"{readme}: bundle_suite.py {arg}"


def test_a_folder_that_cannot_name_a_bundle_is_refused(tmp_path):
    with pytest.raises(UqsError, match="not lower_snake_case"):
        bundle_mod.check_folder(tmp_path / "Mock-Ups")


def test_a_symlink_is_judged_by_the_name_its_manifest_would_take(tmp_path):
    """#2841: the folder name was checked as typed and written resolved, so a
    link `mockups` -> `Real-Dir` wrote a manifest the next step refused."""
    (tmp_path / "Real-Dir").mkdir()
    (tmp_path / "mockups").symlink_to(tmp_path / "Real-Dir")
    with pytest.raises(UqsError, match="'Real-Dir' is not lower_snake_case"):
        bundle_mod.check_folder(tmp_path / "mockups")


def test_dot_names_a_bundle_after_the_current_folder(tmp_path, monkeypatch):
    """#2841: `--bundle .` inside a validly named folder was refused, as ''."""
    (tmp_path / "mockups").mkdir()
    monkeypatch.chdir(tmp_path / "mockups")
    bundle_mod.check_folder(Path("."))
    assert bundle_mod.bundle_name(Path(".")) == "mockups"


def test_tree_registrations_are_dropped_and_named():
    plan = ScaffoldPlan(
        "x",
        [
            FileAction(Path("src/etl/streaming/x.q"), "job\n"),
            FileAction(TABLES_FILE, "\n/ x\nx:([]a:())\n", WriteMode.APPEND),
            FileAction(STACK_TABLES_TEST, "`x", WriteMode.APPEND),
        ],
        [f"describe x: replace its SCAFFOLDED line in {CATALOG_FILE} - or, if not, hide it"],
    )
    out = bundle_mod.into_bundle(plan, Path("b"))
    assert [a.path for a in out.actions] == [
        Path("b/bundle.json"), Path("b/x.q"), Path("b/tables.q"),
    ]  # fmt: skip
    assert out.actions[2].mode is WriteMode.CREATE and out.actions[2].body == "/ x\nx:([]a:())\n"
    assert any(str(STACK_TABLES_TEST) in n and "not written" in n for n in out.notes)


def test_a_job_named_like_a_test_is_refused_before_writing(tmp_path, monkeypatch, tree_files):
    """#1583: the installer reads every test_*.q as a test, so a job so named
    would land in the bundle and then never install."""
    folder = tmp_path / "mockups"
    argv = ["test_audit_feed", "--kind", "backfill", "--outputs", "test_audit_feed",
            "--schema", "trade_time:timestamp, sym:symbol, px:float"]  # fmt: skip
    _out, refused = _job_new([*argv, "--bundle", str(folder)], monkeypatch)
    assert any("test_" in r for r in refused), refused
    assert not folder.exists()


def test_an_external_feed_lands_in_a_bundle_with_its_connector(tmp_path, monkeypatch, tree_files):
    """#1776 (was #1570's refusal): a bundle carries its connectors, so an
    external scaffold writes NAME_feed.py, NAME_streamer.py and their test into
    the bundle beside the q job and the raw table - and nothing into uqs."""
    folder = tmp_path / "mockups"
    argv = ["audit_ext", "--kind", "connector", "--raw-table", "audit_ext_raw",
            "--outputs", "audit_ext_out", "--schema", "sym:symbol, px:float"]  # fmt: skip
    _out, refused = _job_new([*argv, "--bundle", str(folder)], monkeypatch)
    assert refused == []
    names = {p.name for p in folder.iterdir()}
    assert {"audit_ext_feed.py", "audit_ext_streamer.py", "test_audit_ext_streamer.py"} <= names
    assert "audit_ext_raw:([]" in (folder / "tables.q").read_text()
    test = (folder / "test_audit_ext_streamer.py").read_text()
    assert "import audit_ext_streamer" in test and "uqs.external" not in test, (
        "the test imports the streamer from beside the installed connector"
    )
    feed = (folder / "audit_ext_feed.py").read_text()
    assert 'produces={RAW_TABLE: "the external audit_ext feed' in feed
    assert not list((UQF_ROOT / "python/uqs").rglob("*audit_ext*")), "nothing into uqs"


def test_two_appends_to_a_new_bundle_file_both_land(tmp_path):
    """#1569: each append to a file the bundle did not have yet became its own
    CREATE, so the second overwrote the first."""
    folder = tmp_path / "mockups"
    plan = ScaffoldPlan(
        "audit_ext",
        [
            FileAction(
                TABLES_FILE, "\n.qetl.plant.audit_raw:([] time:`timestamp$())\n", WriteMode.APPEND
            ),
            FileAction(
                TABLES_FILE,
                "\n.qetl.plant.audit_quotes:([] time:`timestamp$())\n",
                WriteMode.APPEND,
            ),
            FileAction(CATALOG_FILE, '\n.qcat.describe[`audit_raw]:"raw"\n', WriteMode.APPEND),
            FileAction(
                CATALOG_FILE, '\n.qcat.describe[`audit_quotes]:"quotes"\n', WriteMode.APPEND
            ),
        ],
        [],
    )
    redirected = bundle_mod.into_bundle(plan, folder)
    targets = [a.path for a in redirected.actions]
    assert len(targets) == len(set(targets)), targets
    from uqs.scaffold import write

    write.apply_plan(redirected, Path("/"))
    tables = (folder / bundle_additions.TABLES).read_text()
    catalog = (folder / bundle_additions.CATALOG).read_text()
    assert "audit_raw" in tables and "audit_quotes" in tables
    assert "audit_raw" in catalog and "audit_quotes" in catalog


def test_two_creates_of_one_bundle_file_are_refused(tmp_path):
    from uqs.paths import STREAM_DIR

    plan = ScaffoldPlan(
        "dup",
        [FileAction(STREAM_DIR / "dup.q", "a\n"), FileAction(STREAM_DIR / "dup.q", "b\n")],
        [],
    )
    with pytest.raises(UqsError, match="more than once"):
        bundle_mod.into_bundle(plan, tmp_path / "mockups")
