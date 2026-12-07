"""A site TORQAPPHOME that is not the starter pack (#773): what its own
process.csv, schema spelling and missing sample data do to a bootstrap (#3390)."""

from __future__ import annotations

from pathlib import Path

import pytest

from uqs.paths import UqsError, UqsPaths
from uqs.stack import prerequisites, procs, runtime
from uqs.stack.schemafile import GENERATED_SCHEMA, repointed_schemafile
from uqs.stack.site_fields import PROCESS_FIELDS_ENV

HEADER = "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd"


def _site(tmp_path: Path, header: str = HEADER, stp1_extras: str = "") -> UqsPaths:
    """A site pack with only database.q and process.csv - no sample hdb or dqe."""
    app = tmp_path / "sitepack"
    (app / "appconfig").mkdir(parents=True)
    (app / "database.q").write_text("quote:([]time:`timestamp$(); sym:`symbol$())\n")
    extra = ",3" if header.endswith("taskset_no") else ""
    (app / "appconfig" / "process.csv").write_text(
        f"{header}\n"
        f"localhost,{{KDBBASEPORT}},segmentedtickerplant,stp1,,1,0,,,stp.q,1,{stp1_extras},q{extra}\n"
    )
    return UqsPaths(
        repo_root=tmp_path,
        torqhome=tmp_path / "torq",
        torqapphome=app,
        torqdata=tmp_path / "output" / "uqs",
        scripts_dir=tmp_path / "scripts",
        orchestrator_dir=tmp_path / "python" / "uqs",
    )


def _stp1(paths: UqsPaths) -> dict[str, str]:
    return next(r for r in procs.effective_process_rows(paths) if r["procname"] == "stp1")


def test_an_undeclared_site_column_is_refused_naming_the_variable(tmp_path, monkeypatch):
    """It crashed every bootstrap with the csv module's ValueError on writing."""
    monkeypatch.delenv(PROCESS_FIELDS_ENV, raising=False)
    paths = _site(tmp_path, f"{HEADER},taskset_no")
    with pytest.raises(UqsError, match=rf"\['taskset_no'\].*{PROCESS_FIELDS_ENV}=taskset_no"):
        procs.effective_process_rows(paths)


def test_a_declared_site_column_keeps_the_site_files_value(tmp_path, monkeypatch):
    monkeypatch.setenv(PROCESS_FIELDS_ENV, "taskset_no")
    assert _stp1(_site(tmp_path, f"{HEADER},taskset_no"))["taskset_no"] == "3"


def test_a_bom_before_the_header_is_not_part_of_its_first_column(tmp_path, monkeypatch):
    monkeypatch.delenv(PROCESS_FIELDS_ENV, raising=False)
    assert _stp1(_site(tmp_path, "﻿" + HEADER))["host"] == "localhost"


@pytest.mark.parametrize("spelling", ["${TORQAPPHOME}", "$TORQAPPHOME"])
def test_stp1s_schemafile_is_repointed_in_either_spelling(tmp_path, monkeypatch, spelling):
    """`$TORQAPPHOME/database.q` was left alone: stp1 ran without a uqf table."""
    monkeypatch.delenv(PROCESS_FIELDS_ENV, raising=False)
    paths = _site(tmp_path, stp1_extras=f"-schemafile {spelling}/database.q -tplogdir x")
    assert _stp1(paths)["extras"].startswith(f"-schemafile {GENERATED_SCHEMA} -tplogdir x")


def test_a_schemafile_naming_another_file_is_refused():
    with pytest.raises(UqsError, match="-schemafile other than"):
        repointed_schemafile("-schemafile ${TORQAPPHOME}/site_schema.q", "process.csv")
    assert repointed_schemafile("-tplogdir x", "process.csv") == "-tplogdir x"


def test_a_site_pack_without_the_sample_data_seeds_empty_directories(tmp_path):
    """It passed prerequisites, then every bootstrap raised FileNotFoundError."""
    paths = _site(tmp_path)
    runtime._seed_data_dir(paths)
    assert list(paths.hdb_dir.iterdir()) == []
    assert (paths.torqdata / "dqe").is_dir()


def test_a_data_root_on_another_filesystem_is_not_called_safe_with_the_stack_up(
    tmp_path, monkeypatch
):
    """Across filesystems mv copies then deletes: not safe with the stack up."""
    paths = _site(tmp_path)
    (tmp_path / "scripts" / "output" / "uqs").mkdir(parents=True)
    monkeypatch.setattr(prerequisites, "_same_filesystem", lambda a, b: False)
    with pytest.raises(UqsError) as refused:
        prerequisites.check_data_dir_was_migrated(paths)
    assert "safe with the stack up" not in str(refused.value)
    assert "different filesystems" in str(refused.value)
    monkeypatch.setattr(prerequisites, "_same_filesystem", lambda a, b: True)
    with pytest.raises(UqsError, match="safe with the stack up"):
        prerequisites.check_data_dir_was_migrated(paths)


def test_same_filesystem_compares_the_targets_nearest_existing_ancestor(tmp_path):
    (tmp_path / "old").mkdir()
    assert prerequisites._same_filesystem(tmp_path / "old", tmp_path / "new" / "uqs")
