"""The shared HDB against a release's schema during a deployment (#870).

prepare's check is the release's own `uqs data check --json`, faked here
by what it prints. The dry run's listing (LIST_PY) runs for real, with bash
and python3, against an HDB under tmp_path. The q type check runs on PeachQ:
the `peachq` fixture's (conftest.py), the pinned build unless chosen otherwise.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

from uqs.deploy import hdb
from uqs.deploy.config import DeployError, make_config
from uqs.deploy.stages import Deployment


def _done(stdout: str = "", rc: int = 0) -> subprocess.CompletedProcess:
    return subprocess.CompletedProcess([], rc, stdout=stdout, stderr="")


class FakeRemote:
    """Answers `uqs data check` by its arguments; records every script."""

    def __init__(self, check: dict, fixed: dict | None = None) -> None:
        self.check, self.fixed = check, fixed
        self.scripts: list[str] = []

    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        self.scripts.append(script)
        body = (self.fixed if "--apply" in script else self.check) or {}
        return _done(json.dumps(body, indent=2) + "\n", rc=1 if body.get("missing_tables") else 0)


class LocalRemote:
    def run(self, script: str, timeout: int, stage: str, as_login: bool = False):
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=False)


def _dep(remote, dest="/opt/uqf", fix_hdb=False, data_dir=None) -> Deployment:
    cfg = make_config(
        artifact="",
        ssh="h",
        dest=dest,
        profile="essential",
        fix_hdb="the test fills it" if fix_hdb else None,
        data_dir=data_dir,
    )
    return Deployment(cfg, remote)


SHORT = {
    "present": True,
    "missing_tables": {"2026.01.01": ["book"]},
    "missing_columns": {"2026.01.02": {"quote": ["venue"]}},
    "type_changes": [],
    "types_checked": True,
}
CLEAN = {**SHORT, "missing_tables": {}, "missing_columns": {}}


def test_no_hdb_yet_is_nothing_to_judge():
    assert hdb.check(_dep(FakeRemote({"present": False})), "/r") == {"hdb": "absent"}


def test_a_short_partition_is_refused_without_fix_hdb():
    remote = FakeRemote(SHORT)
    with pytest.raises(DeployError, match=r"2 HDB partition\(s\) lack .*pass --override fix-hdb"):
        hdb.check(_dep(remote), "/r")
    assert not any("--apply" in s for s in remote.scripts), "nothing is written"


def test_fix_hdb_fills_and_checks_again():
    remote = FakeRemote(SHORT, fixed=CLEAN)
    got = hdb.check(_dep(remote, fix_hdb=True), "/r")
    assert got["hdb"] == "filled" and got["filled"]["tables"] == {"2026.01.01": ["book"]}
    assert "data check --apply --additive --yes --json" in remote.scripts[-1]


UNSORTED = {**CLEAN, "ok": False, "unsorted": [
    {"partition": "2026.01.02", "table": "market_data", "why": "not sorted by sym"}]}  # fmt: skip


@pytest.mark.parametrize("fix_hdb", [False, True])
def test_an_unsorted_partition_is_refused_and_never_rewritten(fix_hdb):
    """Rewriting a partition is a migration; prepare runs beside the previous
    release's stack, so the gate refuses and runs no --apply at all (#3179)."""
    remote = FakeRemote({**UNSORTED, **SHORT, "ok": False}, fixed=CLEAN)
    said = (
        r"1 HDB partition\(s\) out of their declared sort order "
        r"\(2026.01.02 market_data: not sorted by sym\) - rewriting them is a migration"
    )
    with pytest.raises(DeployError, match=said):
        hdb.check(_dep(remote, fix_hdb=fix_hdb), "/r")
    assert not any("--apply" in s for s in remote.scripts), "nothing is written"


def test_a_check_not_ok_for_an_unnamed_reason_is_refused():
    with pytest.raises(DeployError, match="not ok for a reason deploy cannot name"):
        hdb.check(_dep(FakeRemote({**CLEAN, "ok": False})), "/r")


def test_a_day_the_end_of_day_missed_does_not_stop_a_push():
    found = {**CLEAN, "ok": False, "whole": True, "days_not_in_hdb": ["2026-11-10"]}
    assert hdb.check(_dep(FakeRemote(found)), "/r")["hdb"] == "ok"
    with pytest.raises(DeployError, match="not ok for a reason deploy cannot name"):
        hdb.check(_dep(FakeRemote({**found, "whole": False})), "/r")
    with pytest.raises(DeployError, match="Volume not mounted"):
        hdb.check(_dep(FakeRemote({**found, "hdb_unmounted": "Volume not mounted? x"})), "/r")


def test_the_fill_runs_only_the_additive_apply():
    """fix-hdb's pass is `--apply --additive`: the plain --apply folds and rewrites
    partitions, which needs the stack stopped (#3179)."""
    remote = FakeRemote(SHORT, fixed=CLEAN)
    hdb.check(_dep(remote, fix_hdb=True), "/r")
    applied = [s for s in remote.scripts if "--apply" in s]
    assert len(applied) == 1 and "--apply --additive " in applied[0]


def test_fix_hdb_that_leaves_a_gap_is_refused():
    with pytest.raises(DeployError, match="left tables or columns missing"):
        hdb.check(_dep(FakeRemote(SHORT, fixed=SHORT), fix_hdb=True), "/r")


@pytest.mark.parametrize("fix_hdb", [False, True])
def test_a_type_change_is_always_refused(fix_hdb):
    changed = {**CLEAN, "type_changes": [
        {"partition": "2026.01.02", "table": "book", "column": "px", "on_disk": "j",
         "declared": "f"}]}  # fmt: skip
    with pytest.raises(DeployError, match=r"book\.px stored as j, declared f"):
        hdb.check(_dep(FakeRemote(changed), fix_hdb=fix_hdb), "/r")


@pytest.mark.parametrize("fix_hdb", [False, True])
def test_a_d_that_disagrees_with_its_files_is_refused_and_never_filled(fix_hdb):
    """#3339: the fill would have written nulls over a column file `.d` does not
    name; the gate names the table and runs no --apply."""
    odd = {**SHORT, "ok": False, "column_file_mismatches": {
        "2026.01.02": {"quote": {"no_file": [], "not_in_d": ["venue"]}}}}  # fmt: skip
    remote = FakeRemote(odd, fixed=CLEAN)
    with pytest.raises(DeployError, match=r"\.d and column files disagree \(2026.01.02/quote\)"):
        hdb.check(_dep(remote, fix_hdb=fix_hdb), "/r")
    assert not any("--apply" in s for s in remote.scripts), "nothing is written"


def _hdb(root: Path) -> None:
    for part, tables in {"2026.01.01": {"quote": ["time", "sym"]}, "2026.01.02": {}}.items():
        (root / part).mkdir(parents=True)
        for t, cols in tables.items():
            (root / part / t).mkdir()
            (root / part / t / ".d").write_bytes(b"")
            for c in cols:
                (root / part / t / c).write_bytes(b"")
    (root / "sym").write_bytes(b"")


def test_the_dry_run_lists_what_would_be_filled_from_the_servers_hdb(tmp_path):
    data = tmp_path / "data"
    _hdb(data / "uqs" / "hdb")
    dep = _dep(LocalRemote(), data_dir=str(data))
    shape = {"quote": ["time", "sym", "venue"], "book": ["time"]}
    line = hdb.planned(dep, {"hdb_shape": shape})
    # book is in neither partition; quote is in one, short of venue
    assert line.startswith("3 missing table(s) and 1 missing column(s) in 2 partition(s)")
    assert "refused without --override fix-hdb" in line
    fixing = _dep(LocalRemote(), data_dir=str(data), fix_hdb=True)
    assert "filled by --override fix-hdb" in hdb.planned(fixing, {"hdb_shape": shape})


def test_the_dry_run_of_a_complete_hdb_has_nothing_to_fill(tmp_path):
    _hdb(tmp_path / "uqs" / "hdb")
    (tmp_path / "uqs" / "hdb" / "2026.01.02" / "quote").mkdir()
    for c in ("time", "sym", ".d"):
        (tmp_path / "uqs" / "hdb" / "2026.01.02" / "quote" / c).write_bytes(b"")
    dep = _dep(LocalRemote(), data_dir=str(tmp_path))
    line = hdb.planned(dep, {"hdb_shape": {"quote": ["time", "sym"]}})
    assert line.startswith("every partition holds every declared table and column")


def test_a_nested_columns_hash_file_alone_is_a_gap_here_and_on_the_server(tmp_path):
    """TWINS-4: a table with `bid_prices#` but no `bid_prices` file was whole to the
    local check (the `#` stripped) and short to deploy's: one rule now, both sides."""
    from uqs.stack import hdb_shape

    table = tmp_path / "hdb" / "2026.01.02" / "book"
    table.mkdir(parents=True)
    for f in (".d", "time", "ask_prices", "ask_prices#", "bid_prices#"):
        (table / f).write_bytes(b"")
    out = subprocess.run(
        ["python3", "-c", hdb.LIST_PY, str(tmp_path / "hdb")],
        capture_output=True, text=True, check=True,
    )  # fmt: skip
    server = set(json.loads(out.stdout)["partitions"]["2026.01.02"]["book"])
    assert server == hdb_shape.table_columns(table) == {"time", "ask_prices"}


def test_the_dry_run_names_a_d_that_disagrees_with_its_files(peachq, tmp_path):
    """#3374 (TWINS3-3): the listing read files only, so a column file `.d` does not
    name (or a `.d` name with no file) planned as whole. It now reads `.d` by
    hdb_shape's rule, and the plan names the table prepare will refuse."""
    from uqs.stack import hdb_shape

    root = tmp_path / "uqs" / "hdb"
    (tmp_path / "mk.q").write_text(
        "t:([] time:2#2026.09.15D10:00; px:1.5 2.5);\n"
        "`:uqs/hdb/2026.09.15/t/ set t; `:uqs/hdb/2026.09.16/t/ set t;"
        " `:uqs/hdb/2026.09.17/t/ set t;\n"
        "`:uqs/hdb/2026.09.15/t/.d set enlist `time;\n"
        "`:uqs/hdb/2026.09.17/t/.d set `time`px`venue;\n"
        "`:uqs/hdb/2026.09.18/t/px set 1 2f;\nexit 0\n"
    )
    subprocess.run([str(peachq), "mk.q", "-q"], cwd=tmp_path, check=True, stdin=subprocess.DEVNULL)
    out = subprocess.run(
        ["python3", "-c", hdb.LIST_PY, str(root)], capture_output=True, text=True, check=True
    ).stdout
    listing, odd = hdb_shape.listing_and_mismatches(root)
    assert json.loads(out) == {"partitions": listing, "mismatches": odd}
    assert odd == {
        "2026.09.15": {"t": {"no_file": [], "not_in_d": ["px"]}},
        "2026.09.17": {"t": {"no_file": ["venue"], "not_in_d": []}},
        "2026.09.18": {"t": {"no_file": [], "not_in_d": ["px"]}},
    }
    line = hdb.planned(
        _dep(LocalRemote(), data_dir=str(tmp_path)), {"hdb_shape": {"t": ["time", "px"]}}
    )
    assert line.startswith("3 table(s) whose .d and column files disagree")
    assert "2026.09.15/t; 2026.09.17/t; 2026.09.18/t" in line and "refused in prepare" in line


def test_an_artifact_without_a_shape_is_not_judged_in_the_dry_run():
    assert "built before #870" in hdb.planned(_dep(LocalRemote()), {})


def test_the_type_check_finds_a_column_stored_as_another_type(peachq, tmp_path):
    from uqs.stack import hdb_types

    script = Path(__file__).resolve().parents[3] / "scripts" / hdb_types.TYPES_SCRIPT
    (tmp_path / "mk.q").write_text(
        "`:hdb/2026.01.01/book/ set .Q.en[`:hdb] ([] sym:`a`b; px:1 2f);\n"
        "`:hdb/2026.01.02/book/ set .Q.en[`:hdb] ([] sym:`a`b; px:1 2);\nexit 0\n"
    )
    (tmp_path / "schema.q").write_text("book:([] sym:`symbol$(); px:`float$())\n")
    # the partitions it reads are named to it - hdb/layout.q's, in `data check`
    (tmp_path / "partitions.txt").write_text("hdb/2026.01.01\nhdb/2026.01.02\n")
    subprocess.run([str(peachq), "mk.q", "-q"], cwd=tmp_path, check=True, stdin=subprocess.DEVNULL)
    out = subprocess.run(
        [str(peachq), str(script), "partitions.txt", "schema.q", "-q"],
        cwd=tmp_path, capture_output=True, text=True, stdin=subprocess.DEVNULL, check=False,
    ).stdout.splitlines()  # fmt: skip
    assert out == ["type_change|hdb/2026.01.02|book|px|j|f", "DONE"]


def test_the_dry_run_does_not_judge_a_segmented_hdb_by_its_root(tmp_path):
    """A segmented HDB's partitions are in its segments, which only q's load
    finds: the listing says so rather than reporting a root with no partition
    as a database with nothing to fill (#1783)."""
    root = tmp_path / "uqs" / "hdb"
    root.mkdir(parents=True)
    (root / "par.txt").write_text(f"{tmp_path / 's1'}\n")
    dep = _dep(LocalRemote(), data_dir=str(tmp_path))
    line = hdb.planned(dep, {"hdb_shape": {"quote": ["time", "sym"]}})
    assert line.startswith("not judged - a segmented HDB (par.txt)")
