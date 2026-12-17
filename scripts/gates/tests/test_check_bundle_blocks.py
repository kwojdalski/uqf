"""An installed bundle's blocks never become tree content (#881).

Both halves, each seen to fire: the commit gate refuses a block in what
would be committed, and the release build refuses a block from outside its
composition. The gate runs in a throwaway repository, with git's hook
variables cleared - a commit hook exports GIT_DIR, which would otherwise
point every `git` here at the real checkout.
"""

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

from uqs.deploy.artifact import ReleaseError
from uqs.deploy.foreign_blocks import refuse as refuse_foreign_blocks
from uqs.stack.bundle_blocks import block_names, with_block

GATE = Path(__file__).resolve().parents[1] / "policy" / "bundle_blocks.py"
_spec = importlib.util.spec_from_file_location("bundle_blocks", GATE)
assert _spec and _spec.loader
gate = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gate)

TABLES = "src/etl/plant_tables.q"


@pytest.fixture(autouse=True)
def _no_enclosing_repository(monkeypatch):
    for name in [n for n in os.environ if n.startswith("GIT_")]:
        monkeypatch.delenv(name)


def _repo(tmp_path: Path) -> Path:
    subprocess.run(["git", "init", "-q", str(tmp_path)], check=True)
    (tmp_path / "src" / "etl").mkdir(parents=True)
    (tmp_path / TABLES).write_text("trade:([] sym:`symbol$())\n")
    subprocess.run(["git", "-C", str(tmp_path), "add", "-A"], check=True)
    return tmp_path


def _install(root: Path, name: str) -> None:
    path = root / TABLES
    path.write_text(with_block(path.read_text(), name, ["pbt:([] x:`long$())"], TABLES))


def test_a_clean_index_passes(tmp_path):
    _repo(tmp_path)
    assert gate.run(tmp_path) == 0


def test_a_block_only_in_the_working_tree_passes(tmp_path):
    """Prepare is allowed to write it there: only committing it is refused."""
    root = _repo(tmp_path)
    _install(root, "pb")
    assert gate.run(tmp_path) == 0


def test_a_staged_block_is_refused_naming_its_file(tmp_path, capsys):
    root = _repo(tmp_path)
    _install(root, "pb")
    subprocess.run(["git", "-C", str(root), "add", TABLES], check=True)
    assert gate.run(tmp_path) == 1
    out = capsys.readouterr().err
    assert f"{TABLES}:" in out and "/ BEGIN bundle pb" in out


def test_block_names_reads_each_opening_marker():
    text = with_block(with_block("x:1\n", "a", ["y:2"], "t"), "b", ["z:3"], "t")
    assert block_names(text) == ["a", "b"]
    assert block_names("x:1\n") == []


def test_the_build_refuses_a_block_from_outside_its_composition(tmp_path):
    (tmp_path / "src" / "etl").mkdir(parents=True)
    (tmp_path / TABLES).write_text("trade:([] sym:`symbol$())\n")
    _install(tmp_path, "marketwarehouse")
    with pytest.raises(ReleaseError, match=f"{TABLES}: bundle marketwarehouse"):
        refuse_foreign_blocks(tmp_path, [TABLES], "uqf", set())


def test_the_build_allows_its_own_composition_s_block(tmp_path):
    (tmp_path / "src" / "etl").mkdir(parents=True)
    (tmp_path / TABLES).write_text("trade:([] sym:`symbol$())\n")
    _install(tmp_path, "pb")
    refuse_foreign_blocks(tmp_path, [TABLES], "crypto", {"pb"})


# ---------------------------------------- the bundle's files and ledger (#926)


def _install_files(root: Path, name: str) -> None:
    """What an install writes besides the blocks: a job file and the ledger."""
    job = root / "src/etl/sources/pb.q"
    job.parent.mkdir(parents=True, exist_ok=True)
    job.write_text("source_name:`pb\n")
    ledger = {name: {"files": {"src/etl/sources/pb.q": "0"}, "version": "1"}}
    (root / gate.LEDGER).write_text(json.dumps(ledger) + "\n")


def test_installed_files_only_in_the_working_tree_pass(tmp_path):
    root = _repo(tmp_path)
    _install_files(root, "pb")
    assert gate.run(tmp_path) == 0


def test_a_staged_bundle_job_file_is_refused_naming_its_bundle(tmp_path, capsys):
    root = _repo(tmp_path)
    _install_files(root, "pb")
    subprocess.run(["git", "-C", str(root), "add", "src/etl/sources/pb.q"], check=True)
    assert gate.run(tmp_path) == 1
    assert "src/etl/sources/pb.q (bundle pb)" in capsys.readouterr().err


def test_a_staged_bundle_connector_copy_is_refused_naming_its_bundle(tmp_path, capsys):
    """#1776: a bundle's connectors are copied into the tree as its q files are,
    and listed under `connectors` - so they stay out of git the same way."""
    root = _repo(tmp_path)
    copy = root / "src/etl/connectors/pb/pb_feed.py"
    copy.parent.mkdir(parents=True)
    copy.write_text("FEED = None\n")
    ledger = {"pb": {"files": {}, "connectors": ["src/etl/connectors/pb/pb_feed.py"]}}
    (root / gate.LEDGER).write_text(json.dumps(ledger) + "\n")
    subprocess.run(["git", "-C", str(root), "add", str(copy)], check=True)
    assert gate.run(tmp_path) == 1
    assert "src/etl/connectors/pb/pb_feed.py (bundle pb)" in capsys.readouterr().err


def test_the_staged_ledger_is_refused(tmp_path, capsys):
    root = _repo(tmp_path)
    _install_files(root, "pb")
    subprocess.run(["git", "-C", str(root), "add", gate.LEDGER], check=True)
    assert gate.run(tmp_path) == 1
    assert "the bundle ledger" in capsys.readouterr().err


def test_staged_process_overrides_are_refused(tmp_path, capsys):
    root = _repo(tmp_path)
    path = root / gate.OVERRIDES
    path.parent.mkdir(parents=True)
    path.write_text("procname,field,value\ntap1,extras,-tables quote wide_orderbook\n")
    subprocess.run(["git", "-C", str(root), "add", str(path)], check=True)
    assert gate.run(tmp_path) == 1
    assert "host and bundle overrides" in capsys.readouterr().err


def test_staged_bundle_overrides_are_refused(tmp_path, capsys):
    root = _repo(tmp_path)
    path = root / gate.BUNDLE_OVERRIDES
    path.parent.mkdir(parents=True)
    path.write_text("procname,field,value\npiggy_spread1,startwithall,0\n")
    subprocess.run(["git", "-C", str(root), "add", str(path)], check=True)
    assert gate.run(tmp_path) == 1
    assert "installed bundle overrides" in capsys.readouterr().err


def test_a_tree_file_the_ledger_does_not_list_still_commits(tmp_path):
    root = _repo(tmp_path)
    _install_files(root, "pb")
    own = root / "src/etl/sources/mine.q"
    own.write_text("source_name:`mine\n")
    subprocess.run(["git", "-C", str(root), "add", "src/etl/sources/mine.q"], check=True)
    assert gate.run(tmp_path) == 0


def test_check_py_runs_it_over_the_root_s_index(tmp_path, capsys):
    """Through the one command: --root names the repository whose index is read."""
    root = _repo(tmp_path)
    _install(root, "pb")
    subprocess.run(["git", "-C", str(root), "add", TABLES], check=True)
    check = Path(__file__).resolve().parents[1] / "check.py"
    r = subprocess.run(
        [sys.executable, str(check), "bundle-blocks", "--root", str(root)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert r.returncode == 1
    assert "/ BEGIN bundle pb" in r.stderr


# ---------------------------------------- derived files and an unreadable ledger


def _commit(root: Path, files: dict[str, str]) -> None:
    for rel, text in files.items():
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        (root / rel).write_text(text)
    subprocess.run(["git", "-C", str(root), "add", "-A"], check=True)
    subprocess.run(
        ["git", "-C", str(root), "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x"],
        check=True,
    )


SORT = "scripts/torqconfig/sort.csv"


def test_a_derived_file_regenerated_with_a_bundles_table_is_refused(tmp_path, capsys):
    """prepare regenerates plant_schema.json and sort.csv with the bundle's tables
    in them; neither is a bundle file nor carries a marker (#3188, GH2-15)."""
    root = _repo(tmp_path)
    _commit(root, {SORT: "tabname,att,column,sort\ntrade,p,sym,1\n"})
    ledger = {"fx": {"files": {}, "tables": ["fxq"]}}
    (root / gate.LEDGER).write_text(json.dumps(ledger) + "\n")
    (root / SORT).write_text("tabname,att,column,sort\ntrade,p,sym,1\nfxq,p,sym,1\n")
    subprocess.run(["git", "-C", str(root), "add", SORT], check=True)
    assert gate.run(root) == 1
    assert f"{SORT}:3 (bundle fx's table fxq)" in capsys.readouterr().err


def test_a_table_defined_only_in_the_working_tree_block_counts(tmp_path, capsys):
    """An install stopped part-way has written the block, not yet the entry's tables."""
    root = _repo(tmp_path)
    _commit(root, {SORT: "tabname,att,column,sort\n"})
    _install(root, "pb")
    (root / gate.LEDGER).write_text(json.dumps({"pb": {"files": {}, "pending": True}}) + "\n")
    (root / SORT).write_text("tabname,att,column,sort\npbt,p,sym,1\n")
    subprocess.run(["git", "-C", str(root), "add", SORT], check=True)
    assert gate.run(root) == 1
    assert f"{SORT}:2 (bundle pb's table pbt)" in capsys.readouterr().err


def test_a_derived_file_without_a_bundle_table_still_commits(tmp_path):
    root = _repo(tmp_path)
    _commit(root, {SORT: "tabname,att,column,sort\n"})
    (root / gate.LEDGER).write_text(json.dumps({"fx": {"files": {}, "tables": ["fxq"]}}) + "\n")
    (root / SORT).write_text("tabname,att,column,sort\nfxquote,p,sym,1\n")
    subprocess.run(["git", "-C", str(root), "add", SORT], check=True)
    assert gate.run(root) == 0


def test_an_unreadable_ledger_is_refused_not_read_as_empty(tmp_path):
    """Read as {}, it owned nothing and every bundle file passed (#3187, GATES-6)."""
    root = _repo(tmp_path)
    _install_files(root, "pb")
    (root / gate.LEDGER).write_text('{"pb": {"files": {"src/etl/sources/pb.q": "0"}}')
    subprocess.run(["git", "-C", str(root), "add", "src/etl/sources/pb.q"], check=True)
    with pytest.raises(SystemExit, match="installed_bundles.json cannot be read"):
        gate.run(root)
    (root / gate.LEDGER).write_text("[1, 2]\n")
    with pytest.raises(SystemExit, match="is not a"):
        gate.run(root)


def test_a_block_table_declared_under_its_plant_name_counts(tmp_path, capsys):
    """prepare writes `.qetl.plant.<t>:...`, which the block reader never matched,
    so an install stopped part-way covered nothing (GATES-12)."""
    root = _repo(tmp_path)
    _commit(root, {SORT: "tabname,att,column,sort\n"})
    path = root / TABLES
    path.write_text(with_block(path.read_text(), "pb", [".qetl.plant.pbt:([] x:`long$())"], TABLES))
    (root / gate.LEDGER).write_text(json.dumps({"pb": {"files": {}, "pending": True}}) + "\n")
    (root / SORT).write_text("tabname,att,column,sort\npbt,p,sym,1\n")
    subprocess.run(["git", "-C", str(root), "add", SORT], check=True)
    assert gate.run(root) == 1
    assert f"{SORT}:2 (bundle pb's table pbt)" in capsys.readouterr().err


def test_a_diff_noprefix_config_does_not_hide_the_staged_table(tmp_path, capsys):
    """T6: diff.noprefix left no `b/` on `+++`, so every path read empty and nothing was judged."""
    root = _repo(tmp_path)
    subprocess.run(["git", "-C", str(root), "config", "diff.noprefix", "true"], check=True)
    _commit(root, {SORT: "tabname,att,column,sort\n"})
    (root / gate.LEDGER).write_text(json.dumps({"fx": {"files": {}, "tables": ["fxq"]}}) + "\n")
    (root / SORT).write_text("tabname,att,column,sort\nfxq,p,sym,1\n")
    subprocess.run(["git", "-C", str(root), "add", SORT], check=True)
    assert gate.run(root) == 1
    assert f"{SORT}:2 (bundle fx's table fxq)" in capsys.readouterr().err
