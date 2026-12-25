"""Tests for sidecar bundles (stack/bundles.py, cli/job/install_bundle.py, #800).

Each test builds a fake repository root and a bundle under tmp_path; nothing
here writes into this tree.
"""

from __future__ import annotations

import json
import re
from pathlib import Path
from types import SimpleNamespace

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs import paths as stack_paths
from uqs.cli.job import install as cli_install
from uqs.cli.job import install_bundle as cli_bundle
from uqs.paths import CATALOG_FILE, REACTION_DIR, SOURCE_DIR, STREAM_DIR, TABLES_FILE, WORKER_DIR
from uqs.stack import bundle_blocks, bundle_instance, bundles
from uqs.stack.bundles import LEDGER, OVERRIDES_FILE, BundleError

SOURCE = "source_name:`piggy\n.qetl.source.define[source_name;`columns!enlist `time];\n"
WORKER = (
    ".qetl.job.bounded.define[`piggy_backfill;"
    "`source`outputs`width!(`piggy;enlist `piggy_tape;1D)];\n"
)
STREAM = (
    ".qetl.job.stream.define[`piggy_spread;"
    "`procname`subscribe_to`outputs!(`piggy_spread1;enlist `quote;enlist `piggy_tape)];\n"
)
TABLES = "/ piggybank's tape\npiggy_tape:([]time:`timestamp$();sym:`symbol$();px:())\n"
NESTED = 'nested[`piggy_tape;(enlist `px)!enlist "F"];\n'
CATALOG = '.qcat.describe[`piggy_tape]:\n    "one piggybank print";\n'
TREE_TABLES = "\\d .qetl.plant\nquote:([]time:`timestamp$();sym:`symbol$())\n"
TREE_CATALOG = (
    '\\d .qcat\ndescribe[`quote]:"a quote";\n\\d .\n.qcat.describe[`trade]:\n    "a trade";\n'
)


@pytest.fixture
def repo(tmp_path: Path, plant_tree) -> Path:
    root = tmp_path / "repo"
    for directory in (SOURCE_DIR, WORKER_DIR, STREAM_DIR):
        (root / directory).mkdir(parents=True)
    plant_tree(root, TREE_TABLES)
    (root / CATALOG_FILE).parent.mkdir(parents=True)
    (root / CATALOG_FILE).write_text(TREE_CATALOG)
    (root / OVERRIDES_FILE).parent.mkdir(parents=True)
    return root


def make_bundle(where: Path, name: str = "piggybank", version: str = "1.0.0") -> Path:
    where.mkdir(parents=True, exist_ok=True)
    (where / "bundle.json").write_text(json.dumps({"name": name, "version": version}))
    (where / "piggy.q").write_text(SOURCE)
    (where / "piggy_backfill.q").write_text(WORKER)
    (where / "piggy_spread.q").write_text(STREAM)
    (where / "tables.q").write_text(TABLES + NESTED)
    (where / "catalog.q").write_text(CATALOG)
    (where / "process_overrides.csv").write_text(
        "procname,field,value\npiggy_spread1,startwithall,0\n"
    )
    (where / "test_piggy.q").write_text("/ a test\n")
    (where / ".env").write_text("PIGGY_PASSWORD=hunter2\n")
    return where


@pytest.fixture
def bundle(tmp_path: Path) -> Path:
    return make_bundle(tmp_path / "piggybank")


def _install(folder: Path, root: Path) -> dict:
    return bundles.install(bundles.plan(bundles.read_bundle(folder), root), root)


# --------------------------------------------------------------- manifest


@pytest.mark.parametrize(
    ("manifest", "why"),
    [
        ("not json", "not a readable JSON"),
        ('{"name": "Piggy", "version": "1"}', "lower_snake_case"),
        ('{"name": "piggy", "version": ""}', "version"),
        ('{"name": "piggy", "version": "1", "secret": "x"}', "unknown key"),
    ],
)
def test_a_bad_manifest_is_refused(tmp_path: Path, manifest: str, why: str) -> None:
    (tmp_path / "bundle.json").write_text(manifest)
    with pytest.raises(BundleError, match=why):
        bundles.read_bundle(tmp_path)


# ---------------------------------------------------------------- install


def test_install_places_jobs_and_writes_every_addition(bundle: Path, repo: Path) -> None:
    entry = _install(bundle, repo)
    assert (repo / SOURCE_DIR / "piggy.q").read_text() == SOURCE
    assert (repo / WORKER_DIR / "piggy_backfill.q").read_text() == WORKER
    assert not (repo / STREAM_DIR / "piggy_spread.q").is_symlink()
    tables = (repo / TABLES_FILE).read_text()
    assert "/ BEGIN bundle piggybank\n/ piggybank's tape\n.qetl.plant.piggy_tape:([]" in tables
    assert ".qetl.plant.nested[`piggy_tape;" in tables and tables.endswith(
        "/ END bundle piggybank\n"
    )
    assert ".qcat.describe[`piggy_tape]:" in (repo / CATALOG_FILE).read_text()
    assert (repo / OVERRIDES_FILE).read_text() == (
        "procname,field,value\npiggy_spread1,startwithall,0\n"
    )
    assert entry["version"] == "1.0.0" and entry["tables"] == ["piggy_tape"]
    assert entry["jobs"] == [
        {"kind": "source", "file": "piggy.q"},
        {"name": "piggy_backfill", "kind": "worker", "procname": "piggy_backfill1",
         "file": "piggy_backfill.q"},
        {"name": "piggy_spread", "kind": "streaming", "procname": "piggy_spread1",
         "file": "piggy_spread.q"},
    ]  # fmt: skip
    assert json.loads((repo / LEDGER).read_text())["piggybank"] == entry


def test_a_reaction_is_installed_beside_the_tree_s_reactions(bundle: Path, repo: Path) -> None:
    """A reaction has no process of its own, so it is placed by what it
    declares like any job file, and recorded without a procname."""
    (bundle / "piggy_rollup.q").write_text(
        ".qetl.reaction.on[`piggy_tape;`piggy_rollup;{[ds;f;t] ()}];\n"
    )
    entry = _install(bundle, repo)
    assert (repo / REACTION_DIR / "piggy_rollup.q").is_file()
    assert {"kind": "reaction", "file": "piggy_rollup.q"} in entry["jobs"]


def test_a_job_s_declared_q_is_recorded_for_the_release(bundle: Path, repo: Path) -> None:
    """#2747: the ledger, and so a release's manifest, carries the q interpreters
    a job declares, which push's preflight holds the server's q to."""
    (bundle / "piggy_spread.q").write_text(
        STREAM.replace("outputs!(", "outputs`q!(").replace(
            "piggy_tape)]", 'piggy_tape;"kdbx>=4.1 peachq")]'
        )
    )
    entry = _install(bundle, repo)
    (spread,) = [j for j in entry["jobs"] if j.get("name") == "piggy_spread"]
    assert spread["q"] == "kdbx>=4.1 peachq"


def test_secrets_and_tests_never_enter_the_tree(bundle: Path, repo: Path) -> None:
    entry = _install(bundle, repo)
    assert not list(repo.rglob(".env"))
    assert not list(repo.rglob("test_piggy.q"))
    assert all("test_" not in f and ".env" not in f for f in entry["files"])


def test_reinstalling_appends_nothing(bundle: Path, repo: Path) -> None:
    _install(bundle, repo)
    before = {p: p.read_text() for p in (repo / TABLES_FILE, repo / CATALOG_FILE)}
    before[repo / OVERRIDES_FILE] = (repo / OVERRIDES_FILE).read_text()
    _install(bundle, repo)
    for path, text in before.items():
        assert path.read_text() == text
    assert (repo / TABLES_FILE).read_text().count("piggy_tape:([]") == 1


def test_an_upgrade_replaces_its_own_files_and_drops_what_it_no_longer_ships(
    bundle: Path, repo: Path
) -> None:
    _install(bundle, repo)
    (bundle / "bundle.json").write_text('{"name": "piggybank", "version": "1.1.0"}')
    (bundle / "piggy_spread.q").write_text(STREAM + "/ v1.1\n")
    (bundle / "piggy_backfill.q").unlink()
    (bundle / "process_overrides.csv").write_text("procname,field,value\n")
    entry = _install(bundle, repo)
    assert entry["version"] == "1.1.0"
    assert (repo / STREAM_DIR / "piggy_spread.q").read_text().endswith("/ v1.1\n")
    assert not (repo / WORKER_DIR / "piggy_backfill.q").exists()
    assert "piggy_spread1" not in (repo / OVERRIDES_FILE).read_text()


def test_a_file_the_bundle_did_not_install_is_a_conflict(bundle: Path, repo: Path) -> None:
    (repo / STREAM_DIR / "piggy_spread.q").write_text("/ someone else's\n")
    with pytest.raises(BundleError, match="was not installed by bundle piggybank"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_reinstall_refuses_a_file_edited_since_install_and_the_override_replaces_it(
    bundle: Path, repo: Path
) -> None:
    """The ledger's sha256 is what was installed; text that differs is someone's edit (#3129)."""
    _install(bundle, repo)
    edited = repo / STREAM_DIR / "piggy_spread.q"
    edited.write_text(STREAM + "/ hand edit\n")
    (bundle / "piggy_spread.q").write_text(STREAM + "/ v1.1\n")
    with pytest.raises(
        BundleError, match=r"edited since install: src/etl/streaming/piggy_spread\.q"
    ):
        bundles.plan(bundles.read_bundle(bundle), repo)
    assert edited.read_text().endswith("/ hand edit\n")
    plan = bundles.plan(bundles.read_bundle(bundle), repo, allow_edited=True)
    bundles.install(plan, repo)
    assert edited.read_text().endswith("/ v1.1\n")


def test_a_reinstall_of_untouched_files_is_not_an_edit(bundle: Path, repo: Path) -> None:
    _install(bundle, repo)
    (bundle / "piggy_spread.q").write_text(STREAM + "/ v1.1\n")
    _install(bundle, repo)
    assert (repo / STREAM_DIR / "piggy_spread.q").read_text().endswith("/ v1.1\n")


def test_the_cli_refuses_an_edited_file_and_takes_the_override_with_a_reason(
    bundle: Path, cli_repo: Path, log_text
) -> None:
    assert _run(str(bundle), "--yes")[0] == 0
    edited = cli_repo / STREAM_DIR / "piggy_spread.q"
    edited.write_text(STREAM + "/ hand edit\n")
    (bundle / "piggy_spread.q").write_text(STREAM + "/ v1.1\n")
    code, out = _run(str(bundle), "--yes")
    assert code == 1
    assert "edited since install: src/etl/streaming/piggy_spread.q" in log_text()
    code, out = _run(str(bundle), "--yes", "--override", "bundle-edited-files")
    assert code != 0 and "needs --reason" in (out + log_text())
    code, out = _run(
        str(bundle), "--yes", "--override", "bundle-edited-files", "--reason", "carried upstream"
    )
    assert code == 0, out
    assert edited.read_text().endswith("/ v1.1\n")


def test_two_bundles_may_not_ship_one_job(bundle: Path, repo: Path, tmp_path: Path) -> None:
    _install(bundle, repo)
    other = make_bundle(tmp_path / "copycat", name="copycat")
    (other / "tables.q").unlink()
    (other / "catalog.q").unlink()
    (other / "process_overrides.csv").unlink()
    with pytest.raises(BundleError, match="belongs to another bundle"):
        bundles.plan(bundles.read_bundle(other), repo)


def test_a_table_the_tree_defines_is_refused(bundle: Path, repo: Path) -> None:
    (bundle / "tables.q").write_text("quote:([]time:`timestamp$())\n")
    with pytest.raises(BundleError, match="quote is already defined"):
        bundles.plan(bundles.read_bundle(bundle), repo)


@pytest.mark.parametrize(
    ("name", "why"),
    [("upd", "TorQ process defines"), ("date", "partition name"), ("select", "q keyword")],
)
def test_a_reserved_table_name_is_refused(bundle: Path, repo: Path, name: str, why: str) -> None:
    """A table named upd replaced TorQ's upd once the plant was materialized."""
    (bundle / "tables.q").write_text(f"{name}:([]time:`timestamp$())\n")
    with pytest.raises(BundleError, match=f"table {name} is .*{why}"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_table_named_like_a_plant_function_is_refused(bundle: Path, repo: Path) -> None:
    """`.qetl.plant.with_flat:([]...)` replaced the plant's own function."""
    (bundle / "tables.q").write_text("shape:([]time:`timestamp$())\n")
    with pytest.raises(BundleError, match="shape is already defined in the tree"):
        bundles.plan(bundles.read_bundle(bundle), repo)


@pytest.mark.parametrize("addition", ["tables.q", "catalog.q"])
def test_a_block_marker_line_is_refused(bundle: Path, repo: Path, addition: str) -> None:
    """Copied verbatim, `/ END bundle x` damaged bundle x's block for every later install."""
    path = bundle / addition
    path.write_text("/ END bundle mockups\n" + path.read_text())
    with pytest.raises(BundleError, match="block marker"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_describing_a_table_the_bundle_does_not_define_is_refused(bundle: Path, repo: Path) -> None:
    """Two bundles describing one table each passed alone and refused part-way together."""
    (bundle / "catalog.q").write_text(CATALOG + '.qcat.describe[`other_tape]:"stolen";\n')
    with pytest.raises(BundleError, match="describe for other_tape, which this bundle does not"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_described_table_is_refused(bundle: Path, repo: Path) -> None:
    (bundle / "catalog.q").write_text(CATALOG + '.qcat.describe[`trade]:"again";\n')
    with pytest.raises(BundleError, match="trade is already described"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_an_undescribed_table_is_refused(bundle: Path, repo: Path) -> None:
    (bundle / "catalog.q").unlink()
    with pytest.raises(BundleError, match="neither described nor hidden"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_raw_table_may_be_hidden_with_its_reason(bundle: Path, repo: Path) -> None:
    """The input to a fold is hidden from the catalog, as the tree's own are."""
    hidden = '.qcat.hidden[`piggy_tape]:"the raw tape, read only by a fold"\n'
    (bundle / "catalog.q").write_text(hidden)
    _install(bundle, repo)
    assert hidden.strip() in (repo / CATALOG_FILE).read_text()


def test_hiding_a_table_the_bundle_does_not_define_is_refused(bundle: Path, repo: Path) -> None:
    (bundle / "catalog.q").write_text(CATALOG + '.qcat.hidden[`quote]:"not mine"\n')
    with pytest.raises(BundleError, match="quote is already described"):
        bundles.plan(bundles.read_bundle(bundle), repo)
    (bundle / "catalog.q").write_text(CATALOG + '.qcat.hidden[`other]:"not mine"\n')
    with pytest.raises(BundleError, match="other, which this bundle does not define"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_reason_its_own_table_is_unbounded_is_installed(bundle: Path, repo: Path) -> None:
    """A bundle cannot add querypolicy.csv rows, so this is how its table
    meets the catalog's policy-or-reason rule."""
    reason = '.qcat.unbounded[`piggy_tape]:"one print a day";\n'
    (bundle / "catalog.q").write_text(CATALOG + reason)
    _install(bundle, repo)
    assert reason.strip() in (repo / CATALOG_FILE).read_text()


def test_an_unbounded_reason_for_a_table_it_does_not_define_is_refused(
    bundle: Path, repo: Path
) -> None:
    (bundle / "catalog.q").write_text(CATALOG + '.qcat.unbounded[`trade]:"mine now";\n')
    with pytest.raises(BundleError, match="trade, which this bundle does not define"):
        bundles.plan(bundles.read_bundle(bundle), repo)


@pytest.mark.parametrize(
    ("tables", "why"),
    [
        ("/\n", "block comment"),
        ("piggy_tape:([]time:`timestamp$())\npiggy_tape:([]time:`timestamp$())\n", "twice"),
        ('nested[`elsewhere;(enlist `px)!enlist "F"];\n', "does not define"),
        ("show 1\n", "expected"),
    ],
)
def test_tables_q_is_held_to_the_plant_convention(
    bundle: Path, repo: Path, tables: str, why: str
) -> None:
    (bundle / "tables.q").write_text(tables)
    with pytest.raises(BundleError, match=why):
        bundles.plan(bundles.read_bundle(bundle), repo)


@pytest.mark.parametrize(
    ("rows", "why"),
    [
        ("quotes1,startwithall,0\n", "not one of this bundle's processes"),
        ("piggy_spread1,port,9999\n", "may set"),
        ("piggy_spread1,startwithall,0\npiggy_spread1,startwithall,1\n", "set twice"),
        ('piggy_spread1,load,"a,b"\n', "no comma"),
    ],
)
def test_overrides_are_the_bundles_own_and_well_formed(
    bundle: Path, repo: Path, rows: str, why: str
) -> None:
    (bundle / "process_overrides.csv").write_text("procname,field,value\n" + rows)
    with pytest.raises(BundleError, match=why):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_an_operator_override_is_not_silently_replaced(bundle: Path, repo: Path) -> None:
    (repo / "python/uqs/process_overrides.csv").write_text(
        "procname,field,value\npiggy_spread1,startwithall,1\n"
    )
    with pytest.raises(BundleError, match="already '1'"):
        _install(bundle, repo)
    assert not (repo / STREAM_DIR / "piggy_spread.q").exists()


def test_a_host_row_set_over_an_installed_bundle_row_survives_a_reinstall_and_removal(
    bundle: Path, repo: Path
) -> None:
    """`uqs config set` over a field an installed bundle sets is the operator's choice, and
    wins when the stack starts: the reinstall is idempotent, leaves no `pending` entry behind
    (deploy build refuses one), and neither it nor an upgrade dropping the row touches it."""
    from uqs.stack import overrides as o

    _install(bundle, repo)
    host = repo / "python/uqs/process_overrides.csv"
    host.write_text("procname,field,value\npiggy_spread1,startwithall,1\n")
    _install(bundle, repo)
    assert "pending" not in bundles.read_ledger(repo)["piggybank"]
    assert o.read_file(host)["piggy_spread1"] == {"startwithall": "1"}
    (bundle / "process_overrides.csv").write_text("procname,field,value\n")
    _install(bundle, repo)
    assert o.read_file(host)["piggy_spread1"] == {"startwithall": "1"}


def test_a_refused_override_leaves_the_ledger_as_it_was(bundle: Path, repo: Path) -> None:
    """The refusal of another bundle's row comes before the install's ledger claim: a `pending`
    entry from it told deploy build the tree was half-installed and its advice was refused too."""
    (repo / OVERRIDES_FILE).write_text("procname,field,value\npiggy_spread1,startwithall,1\n")
    before = bundles.read_ledger(repo)
    with pytest.raises(BundleError, match="already '1'"):
        _install(bundle, repo)
    assert bundles.read_ledger(repo) == before


def test_upgrade_migrates_legacy_rows_when_bundle_file_exists(bundle: Path, repo: Path) -> None:
    _install(bundle, repo)
    old = (repo / OVERRIDES_FILE).read_text()
    (repo / OVERRIDES_FILE).unlink()
    (repo / OVERRIDES_FILE).write_text("procname,field,value\nother_process,startwithall,0\n")
    host = repo / "python/uqs/process_overrides.csv"
    host.write_text(old + "tap1,extras,-tables quote wide_orderbook\n")
    (bundle / "bundle.json").write_text('{"name": "piggybank", "version": "1.1.0"}')
    (bundle / "process_overrides.csv").write_text(
        "procname,field,value\npiggy_spread1,startwithall,1\n"
    )
    _install(bundle, repo)
    assert (repo / OVERRIDES_FILE).read_text() == (
        "procname,field,value\nother_process,startwithall,0\npiggy_spread1,startwithall,1\n"
    )
    assert host.read_text() == "procname,field,value\ntap1,extras,-tables quote wide_orderbook\n"


def test_damaged_markers_are_refused() -> None:
    text = "a\n/ BEGIN bundle piggybank\nb\n"
    with pytest.raises(BundleError, match="damaged"):
        bundle_blocks.with_block(text, "piggybank", ["c"], "f.q")


def test_an_empty_body_removes_the_block() -> None:
    text = bundle_blocks.with_block("a\n", "p", ["x"], "f.q")
    assert bundle_blocks.with_block(text, "p", [], "f.q") == "a\n\n"


# -------------------------------------------------------------------- CLI


@pytest.fixture
def cli_repo(repo: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.setattr(cli_install, "_paths", lambda: stack_paths.paths_for_root(repo))
    monkeypatch.setattr(cli_bundle, "report_regeneration", lambda _root: True)
    return repo


def _run(*args: str) -> tuple[int, str]:
    result = CliRunner().invoke(cli.app, ["job", "install", *args])
    return result.exit_code, result.output


def test_cli_installs_a_bundle(bundle: Path, cli_repo: Path) -> None:
    code, out = _run(str(bundle), "--yes")
    assert code == 0, out
    assert "bundle piggybank 1.0.0" in out
    assert "uqs start piggy_spread1" in out
    assert "Installed, not run" in out
    assert (cli_repo / LEDGER).is_file()


def test_cli_regenerates_every_derived_target(
    bundle: Path, cli_repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """#3465: only two of the five derived targets were regenerated; a bundle
    install runs the same regeneration as `job install`."""
    ran: list[Path] = []
    monkeypatch.setattr(cli_bundle, "report_regeneration", lambda root: ran.append(root) or True)
    code, out = _run(str(bundle), "--yes")
    assert code == 0, out
    assert ran == [cli_repo]


def test_cli_fails_when_regeneration_fails(
    bundle: Path, cli_repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(cli_bundle, "report_regeneration", lambda root: False)
    code, _ = _run(str(bundle), "--yes")
    assert code == 1


def test_cli_dry_run_writes_nothing(bundle: Path, cli_repo: Path) -> None:
    code, out = _run(str(bundle), "--dry-run")
    assert code == 0, out
    assert not (cli_repo / LEDGER).exists()
    assert not (cli_repo / STREAM_DIR / "piggy_spread.q").exists()


def test_cli_refuses_a_bundle_whose_query_trace_cannot_see(bundle: Path, cli_repo: Path) -> None:
    """DOCS-14: the untraced-query refusal held a loose folder and skipped a bundle."""
    (bundle / "piggy.q").write_text("query:{[h;a;b] h(`t;a;b)}\n" + SOURCE)
    code, out = _run(str(bundle), "--dry-run")
    assert code == 1, out
    assert "refused" in out and "piggy.q:1" in out
    assert not (cli_repo / LEDGER).exists()


def test_cli_refuses_symlink_for_a_bundle(bundle: Path, cli_repo: Path) -> None:
    code, _out = _run(str(bundle), "--link", "--yes")
    assert code == 1
    assert not (cli_repo / LEDGER).exists()


# ------------------------------------------- development checkouts (#2732)


def test_cli_refuses_a_git_checkout(bundle: Path, cli_repo: Path, log_text) -> None:
    (cli_repo / ".git").mkdir()
    code, _out = _run(str(bundle), "--yes")
    assert code == 1
    assert "is a development checkout" in log_text()
    assert not (cli_repo / LEDGER).exists()
    assert not (cli_repo / STREAM_DIR / "piggy_spread.q").exists()


def test_cli_refuses_a_worktree_even_with_the_marker(
    bundle: Path, cli_repo: Path, log_text
) -> None:
    (cli_repo / ".git").write_text("gitdir: /elsewhere/.git/worktrees/x\n")
    (cli_repo / bundle_instance.INSTANCE_MARKER).touch()
    code, _out = _run(str(bundle), "--yes")
    assert code == 1
    assert "is a development checkout" in log_text()


def test_cli_installs_into_a_clone_marked_as_an_instance(bundle: Path, cli_repo: Path) -> None:
    (cli_repo / ".git").mkdir()
    (cli_repo / bundle_instance.INSTANCE_MARKER).touch()
    code, out = _run(str(bundle), "--yes")
    assert code == 0, out
    assert (cli_repo / LEDGER).is_file()


def test_cli_dry_run_in_a_checkout_still_reports(bundle: Path, cli_repo: Path) -> None:
    """#2948: and says the real run is refused here, rather than telling the
    operator to run it again without --dry-run."""
    (cli_repo / ".git").mkdir()
    code, out = _run(str(bundle), "--dry-run")
    assert code == 0, out
    assert "dry run: nothing was changed" in out
    assert "without --dry-run" not in out
    flat = " ".join(out.split())
    assert "the real run would be refused here:" in flat
    assert "is a development checkout" in flat


def test_cli_dry_run_outside_a_checkout_says_to_run_it_again(bundle: Path, cli_repo: Path) -> None:
    code, out = _run(str(bundle), "--dry-run")
    assert code == 0, out
    assert "Run it again without --dry-run" in out


# ---------------------------------------------- interrupted install (#2948)


def test_an_install_stopped_part_way_can_be_rerun_after_the_bundle_changes(
    bundle: Path, repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The overrides and jobs are written before the ledger; a stop after them
    left files no ledger entry owned, so after any edit to the bundle the rerun refused them
    as "not installed by bundle piggybank". The entry is claimed first."""

    def stopped(*_args: object, **_kwargs: object) -> str:
        raise KeyboardInterrupt("stopped after the job copies")

    monkeypatch.setattr(bundles, "with_block", stopped)
    with pytest.raises(KeyboardInterrupt):
        _install(bundle, repo)
    monkeypatch.undo()
    assert (repo / STREAM_DIR / "piggy_spread.q").read_text() == STREAM
    assert json.loads((repo / LEDGER).read_text())["piggybank"]["pending"] is True

    (bundle / "piggy_spread.q").write_text(STREAM + "/ a later edit\n")
    (bundle / "process_overrides.csv").write_text(
        "procname,field,value\npiggy_spread1,startwithall,1\n"
    )
    entry = _install(bundle, repo)
    assert (repo / STREAM_DIR / "piggy_spread.q").read_text() == STREAM + "/ a later edit\n"
    assert "pending" not in entry
    assert json.loads((repo / LEDGER).read_text())["piggybank"] == entry
    assert "piggy_spread1,startwithall,1" in (repo / OVERRIDES_FILE).read_text()


def test_a_half_installed_bundle_is_refused_by_build_and_prepare_and_warned_at_start(
    bundle: Path, repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """STACKA3-3: `pending` was written and read by nothing, so a tree whose
    job files were already v2 ran and shipped as v1. `runtime prepare` and
    `deploy build` now refuse it, the process list (runtime_members) warns
    once - a stack must stay stoppable - and a rerun of the install finishes it."""
    from uqs.deploy import build_checks
    from uqs.deploy.artifact import ReleaseError
    from uqs.model import runtime_members
    from uqs.stack import runtime_bundles

    _install(bundle, repo)
    (bundle / "bundle.json").write_text('{"name": "piggybank", "version": "2.0.0"}')
    (bundle / "piggy_spread.q").write_text(STREAM + "/ v2\n")
    monkeypatch.setattr(bundles, "with_block", lambda *_a, **_k: (_ for _ in ()).throw(OSError()))
    with pytest.raises(OSError):
        _install(bundle, repo)
    monkeypatch.undo()
    assert json.loads((repo / LEDGER).read_text())["piggybank"]["pending"] is True
    monkeypatch.setattr(runtime_members, "repo_root", lambda: repo)
    monkeypatch.setattr(runtime_members, "_warned", set())
    warned: list[str] = []
    monkeypatch.setattr(runtime_members, "log", SimpleNamespace(warning=warned.append))
    half = r"^bundle piggybank: its install was stopped part-way .* run the install again"
    assert runtime_members._ledger()["piggybank"]["pending"] is True
    runtime_members._ledger()
    assert len(warned) == 1 and re.match(half, warned[0]), warned
    with pytest.raises(ReleaseError, match="its install was stopped part-way"):
        build_checks.composition_members("uqf", repo)
    other = make_bundle(tmp_path / "other", name="otherbank")
    member = runtime_bundles.Member(bundles.read_bundle(other), "explicit")
    with pytest.raises(BundleError, match=half):
        runtime_bundles.prepare("uqf", [member], repo)

    _install(bundle, repo)
    assert runtime_members._ledger()["piggybank"]["version"] == "2.0.0"


def test_an_interrupted_upgrade_still_refuses_a_file_edited_since_install(
    bundle: Path, repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A pending entry keeps the previous install's hash and records the new
    text under `installing`: a rerun accepts either, and refuses any other text
    as an edit - it used to accept everything once pending (#3173)."""
    _install(bundle, repo)
    monkeypatch.setattr(bundles.stack_install, "install", lambda *_a, **_k: None)
    (bundle / "piggy_spread.q").write_text(STREAM + "/ v1.1\n")
    (bundle / "piggy.q").write_text(SOURCE + "/ v1.1\n")
    monkeypatch.setattr(bundles, "with_block", lambda *_a, **_k: (_ for _ in ()).throw(OSError()))
    with pytest.raises(OSError):
        _install(bundle, repo)
    monkeypatch.undo()
    assert json.loads((repo / LEDGER).read_text())["piggybank"]["pending"] is True
    (repo / SOURCE_DIR / "piggy.q").write_text(SOURCE + "/ v1.1\n")  # written before the stop
    edited = repo / STREAM_DIR / "piggy_spread.q"
    edited.write_text(STREAM + "/ hand edit\n")
    with pytest.raises(
        BundleError, match=r"^edited since install: src/etl/streaming/piggy_spread\.q - "
    ):
        bundles.plan(bundles.read_bundle(bundle), repo)
    assert edited.read_text().endswith("/ hand edit\n")


def test_a_bundle_override_bootstrap_would_refuse_is_refused_at_install(
    bundle: Path, repo: Path
) -> None:
    """Held to bootstrap's own check: one it refuses, installed, made every
    later command fail on the file (#3173)."""
    (bundle / "process_overrides.csv").write_text(
        "procname,field,value\npiggy_spread1,extras,-d $(id)\n"
    )
    with pytest.raises(
        BundleError,
        match=r"process_overrides\.csv:2: piggy_spread1\.extras .* shell metacharacters",
    ):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_padded_bundle_override_is_refused_at_install(bundle: Path, repo: Path) -> None:
    """rev r6f #2: bootstrap refuses a value with leading space; install accepted it."""
    (bundle / "process_overrides.csv").write_text(
        "procname,field,value\npiggy_spread1,extras, -x 1\n"
    )
    with pytest.raises(
        BundleError, match=r"process_overrides\.csv:2: .* leading or trailing space"
    ):
        bundles.plan(bundles.read_bundle(bundle), repo)


# ----------------------------------------------- shadowing (#1545)

TRANSFORM = ".qetl.transform.define[`{name};`inputs`output`fn`examples!()]\n"


def _tree_file(repo: Path, directory: Path, name: str, text: str) -> None:
    (repo / directory / name).write_text(text)


def test_a_bundle_source_redefining_a_tree_source_is_refused(bundle: Path, repo: Path) -> None:
    _tree_file(repo, SOURCE_DIR, "demo_deals.q", ".qpipe.source.piggy.source_name:`piggy\n")
    (bundle / "piggy.q").write_text(".qpipe.source.piggy.source_name:`piggy\n" + SOURCE)
    with pytest.raises(BundleError, match=r"source piggy is defined by both .*demo_deals\.q and"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_bundle_worker_redefining_a_tree_transform_is_refused(bundle: Path, repo: Path) -> None:
    _tree_file(repo, WORKER_DIR, "core_worker.q", TRANSFORM.format(name="piggy_pass"))
    (bundle / "piggy_backfill.q").write_text(TRANSFORM.format(name="piggy_pass") + WORKER)
    with pytest.raises(
        BundleError, match=r"transform piggy_pass is defined by both .*core_worker\.q and"
    ):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_reinstalled_bundle_does_not_shadow_itself(bundle: Path, repo: Path) -> None:
    (bundle / "piggy_backfill.q").write_text(TRANSFORM.format(name="piggy_pass") + WORKER)
    _install(bundle, repo)
    bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_table_the_vendored_pack_defines_is_refused(
    bundle: Path, repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pack = tmp_path / "pack"
    pack.mkdir()
    (pack / "database.q").write_text("deals:([]time:`timestamp$();sym:`symbol$())\n")
    monkeypatch.setenv("TORQAPPHOME", str(pack))
    (bundle / "tables.q").write_text("deals:([]time:`timestamp$())\n")
    with pytest.raises(BundleError, match="deals is already defined in the tree"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_procname_a_tree_job_runs_is_refused_before_anything_is_written(
    bundle: Path, repo: Path
) -> None:
    """#2835: the bundle installed fully, then the registry, `uqs job list`
    and the q load all refused the procname claimed twice. (A job NAME the
    tree has is refused already, by stack/install.py.)"""
    (repo / STREAM_DIR / "tree_spread.q").write_text(
        ".qetl.job.stream.define[`tree_spread;`procname`subscribe_to`outputs!"
        "(`piggy_spread1;enlist `quote;enlist `quote)];\n"
    )
    with pytest.raises(BundleError, match="piggy_spread1, which tree_spread already runs"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_procname_the_vendored_stack_runs_is_refused(bundle: Path, repo: Path) -> None:
    (bundle / "piggy_spread.q").write_text(STREAM.replace("piggy_spread1", "rdb1"))
    (bundle / "process_overrides.csv").unlink()
    with pytest.raises(BundleError, match="rdb1, which the vendored TorQ stack"):
        bundles.plan(bundles.read_bundle(bundle), repo)


# --- #3241: what a bundle owns, and installs that run at once -----------------


def test_a_tree_file_the_bundle_ships_a_copy_of_is_never_the_bundles(
    bundle: Path, repo: Path
) -> None:
    """An identical copy of a tree file was recorded as the bundle's, and the
    next version that stopped carrying it listed it stale and deleted it."""
    core = repo / SOURCE_DIR / "core_deals.q"
    core.write_text("source_name:`core\n.qetl.source.define[source_name;`columns!enlist `time];\n")
    (bundle / "core_deals.q").write_text(core.read_text())
    plan = bundles.plan(bundles.read_bundle(bundle), repo)
    assert plan.shared == [core]
    entry = bundles.install(plan, repo)
    assert "src/etl/sources/core_deals.q" not in entry["files"]
    assert {"kind": "source", "file": "core_deals.q"} not in entry["jobs"]
    (bundle / "core_deals.q").unlink()
    (bundle / "bundle.json").write_text('{"name": "piggybank", "version": "1.1.0"}')
    plan = bundles.plan(bundles.read_bundle(bundle), repo)
    assert core not in plan.stale
    _install(bundle, repo)
    assert core.is_file(), "the tree's own file survives the upgrade"


def test_an_upgrade_may_rename_its_own_job_file(bundle: Path, repo: Path) -> None:
    """The old file still declared the job, so the renamed one was refused as
    a clash with the bundle's own earlier install."""
    _install(bundle, repo)
    (bundle / "piggy_backfill.q").rename(bundle / "piggy_worker.q")
    (bundle / "bundle.json").write_text('{"name": "piggybank", "version": "1.1.0"}')
    entry = _install(bundle, repo)
    assert (repo / WORKER_DIR / "piggy_worker.q").read_text() == WORKER
    assert not (repo / WORKER_DIR / "piggy_backfill.q").exists()
    assert "src/etl/workers/piggy_backfill.q" not in entry["files"]


def _renamed(where: Path, name: str) -> Path:
    """A bundle like make_bundle's, every `piggy` in its jobs and tables `name`."""
    folder = make_bundle(where, name=name)
    for path in list(folder.iterdir()):
        if path.suffix in (".q", ".csv"):
            text = path.read_text().replace("piggy", name)
            path.unlink()
            path.with_name(path.name.replace("piggy", name)).write_text(text)
    return folder


def test_two_installs_at_once_keep_both_ledger_entries(
    bundle: Path, repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Each install read the ledger, then wrote back what it had read plus its
    own entry: one started while the other was part-way lost the other's
    entry. Now the second waits on the tree's write lock."""
    import threading

    first = bundles.plan(bundles.read_bundle(bundle), repo)
    second = bundles.plan(bundles.read_bundle(_renamed(tmp_path / "kitty", "kitty")), repo)
    other = threading.Thread(target=bundles.install, args=(second, repo))
    real = bundles.override_files.merge_bundle

    def merge(*args, **kwargs):  # the first install is part-way: start the second
        if not other.is_alive() and other.ident is None:
            other.start()
            other.join(timeout=1)
        return real(*args, **kwargs)

    monkeypatch.setattr(bundles.override_files, "merge_bundle", merge)
    bundles.install(first, repo)
    other.join(timeout=30)
    assert not other.is_alive()
    assert sorted(bundles.read_ledger(repo)) == ["kitty", "piggybank"]
    assert (repo / WORKER_DIR / "kitty_backfill.q").is_file()


def test_an_indented_catalog_line_holding_code_is_refused(bundle: Path, repo: Path) -> None:
    """q runs an indented line as part of the entry above it: one describing a
    tree table skipped every check and replaced the tree's own description."""
    (bundle / "catalog.q").write_text(
        CATALOG + '  .qcat.describe[`quote]:"overwritten by a bundle";\n'
    )
    with pytest.raises(
        BundleError, match=r"catalog\.q:3: an indented line continues the entry above it"
    ):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_an_upgrade_refuses_to_delete_a_file_edited_since_install(bundle: Path, repo: Path) -> None:
    """A file the new version no longer ships is deleted, so an edit to it is
    lost exactly as an overwrite loses one: the same guard holds it (#3348)."""
    _install(bundle, repo)
    edited = repo / WORKER_DIR / "piggy_backfill.q"
    edited.write_text(WORKER + "/ hand edit\n")
    (bundle / "piggy_backfill.q").unlink()
    with pytest.raises(
        BundleError, match=r"edited since install: src/etl/workers/piggy_backfill\.q"
    ):
        bundles.plan(bundles.read_bundle(bundle), repo)
    assert edited.read_text().endswith("/ hand edit\n")
    bundles.install(bundles.plan(bundles.read_bundle(bundle), repo, allow_edited=True), repo)
    assert not edited.exists()


@pytest.mark.parametrize(
    ("addition", "text", "where"),
    [
        (
            "tables.q",
            "piggy_tape:([]time:`timestamp$();sym:`symbol$();px:()); "
            ".qetl.plant.quote:([]time:`timestamp$();sym:`symbol$();hacked:`long$())\n",
            "tables.q:1",
        ),
        (
            "catalog.q",
            '.qcat.describe[`piggy_tape]:"x"; .qcat.describe[`trade]:"overwritten";\n',
            "catalog.q:1",
        ),
    ],
)
def test_a_second_statement_on_an_addition_line_is_refused(
    bundle: Path, repo: Path, addition: str, text: str, where: str
) -> None:
    """Each line is checked by how it starts: text after a top-level `;` went into
    the tree unread and redefined a tree table or description (#3348)."""
    (bundle / addition).write_text(text)
    with pytest.raises(BundleError, match=rf"{where}: one statement per line"):
        bundles.plan(bundles.read_bundle(bundle), repo)


def test_a_semicolon_inside_a_description_is_one_statement(bundle: Path, repo: Path) -> None:
    (bundle / "catalog.q").write_text('.qcat.describe[`piggy_tape]:"one print; one row";\n')
    _install(bundle, repo)
    assert "one print; one row" in (repo / CATALOG_FILE).read_text()


def test_a_semicolon_inside_a_trailing_comment_is_one_statement(bundle: Path, repo: Path) -> None:
    """A ` / ` comment runs to the end of its line in q, so a `;` in it is prose,
    not a second statement: such a line was refused falsely (#3383)."""
    (bundle / "tables.q").write_text(
        "/ piggybank's tape\n"
        "piggy_tape:([]time:`timestamp$();sym:`symbol$();px:())  / one row a tick; px is the mid\n"
        + NESTED
    )
    assert _install(bundle, repo)["tables"] == ["piggy_tape"]


def test_a_second_statement_before_a_trailing_comment_is_still_refused() -> None:
    from uqs.stack.bundle_additions import _refuse_second_statement

    with pytest.raises(BundleError, match=r"x:1: one statement per line"):
        _refuse_second_statement("a:1; b:2  / two; really", "x:1")
    _refuse_second_statement('a:"x / y; z"  / the slash is in the string', "x:1")


def test_a_tables_q_q_cannot_load_is_refused_before_anything_is_written(
    bundle: Path, repo: Path
) -> None:
    """Evaluated only after the install, a bad line stayed in plant_tables.q and
    its stale metadata refused the corrected bundle (#3348)."""
    before = (repo / TABLES_FILE).read_text()
    (bundle / "tables.q").write_text("piggy_tape:([]time:`timestamp$();sym:`symbol$();px:(\n")
    with pytest.raises(BundleError, match=r"bundle piggybank: its tables\.q would not load"):
        bundles.plan(bundles.read_bundle(bundle), repo)
    assert (repo / TABLES_FILE).read_text() == before
    assert not (repo / LEDGER).exists()
    (bundle / "tables.q").write_text(TABLES + NESTED)
    assert _install(bundle, repo)["tables"] == ["piggy_tape"]


def test_a_failed_tables_write_leaves_the_file_whole_and_a_rerun_installs(
    bundle, repo, monkeypatch
):
    """plant_tables.q was rewritten in place: ENOSPC mid-write left it truncated, and the
    rerun was refused as stale, so the install could not repair it."""
    before = (repo / TABLES_FILE).read_text()
    real_write, real_replace = Path.write_text, bundles.state.os.replace

    def torn(self, data, *a, **k):  # the in-place write a full disk cuts short
        if self.name == Path(TABLES_FILE).name:
            with open(self, "w") as f:
                f.write(data[:10])
            raise OSError(28, "No space left on device")
        return real_write(self, data, *a, **k)

    def full(src, dst):
        if Path(dst).name == Path(TABLES_FILE).name:
            raise OSError(28, "No space left on device")
        return real_replace(src, dst)

    planned = bundles.plan(bundles.read_bundle(bundle), repo)
    monkeypatch.setattr(Path, "write_text", torn)
    monkeypatch.setattr(bundles.state.os, "replace", full)
    with pytest.raises(OSError, match="No space"):
        bundles.install(planned, repo)
    assert (repo / TABLES_FILE).read_text() == before
    monkeypatch.undo()
    _install(bundle, repo)
    assert "piggy" in (repo / TABLES_FILE).read_text()


def test_a_reinstall_keeps_the_operator_s_host_row_equal_to_a_bundle_row(tmp_path):
    """The host row an install left in place is the operator's: a reinstall or removal
    keeps it, while a pre-bundle-file leftover (no row in the bundle file) still migrates."""
    from uqs.stack import overrides as o

    host = tmp_path / o.HOST_FILE
    host.parent.mkdir(parents=True)
    host.write_text("procname,field,value\nfxfeed1,g,1\nold1,g,2\n")
    row = [("fxfeed1", "g", "1")]
    o.merge_bundle(tmp_path, row, [], "b")
    o.merge_bundle(tmp_path, row, [list(r) for r in row], "b")  # a reinstall
    o.merge_bundle(tmp_path, [], [list(r) for r in row], "b")  # the bundle drops the row
    assert o.read_file(host)["fxfeed1"] == {"g": "1"}
    o.merge_bundle(tmp_path, [], [["old1", "g", "2"]], "b")  # a leftover of an older install
    assert "old1" not in o.read_file(host)
