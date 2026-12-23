"""`uqs data check` judges the partitions q discovers, segmented or not (#1783).

The check used to find partitions by listing the HDB root's date-named
directories. A segmented database keeps none there: its root holds `par.txt`,
which names the segment directories, and the partitions live in those. So the
listing saw nothing and the check reported every partition whole - whatever
the segments held - and an invalid segment was never mentioned.

Each fixture here is built by q, then loaded by q, and the check is held to
what q reports (`.Q.pv`, `.Q.pd`, `tables[]`): q is the authority on which
partitions a database has, so the check may not have its own opinion.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from collections.abc import Iterator
from datetime import date
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.data import hdb_check
from uqs.paths import UqsError, UqsPaths, paths_for_root
from uqs.stack import hdb_layout

ROOT = Path(__file__).resolve().parents[3]

#: What every fixture's runtime declares: quote everywhere, trade only on
#: some dates and segments, so a table gap is something real to find.
SCHEMA = "quote:([] sym:`symbol$(); bid:`float$())\ntrade:([] sym:`symbol$(); px:`float$())\n"

#: Builds every fixture under argv[0], one directory each, the HDB root at
#: <fixture>/hdb and any segment beside it at <fixture>/s1, s2 ...
BUILD = r"""
base:first .z.x;
q1:([] sym:`a`b; bid:1 2f);
t1:([] sym:enlist `a; px:enlist 3f);
path:{[x] hsym `$base,"/",x};
/ table t for date d into dir (the root or a segment), enumerated against the root
put:{[fx;dir;d;t;data] (` sv (path fx,"/",dir),(`$string d),t,`) set .Q.en[path fx,"/hdb"] data};
put["conv";"hdb";2026.01.01;`quote;q1];
put["conv";"hdb";2026.01.02;`quote;q1];
put["conv";"hdb";2026.01.02;`trade;t1];
/ two segments: trade only in s2's 2026.01.02, so s1's 2026.01.01 and s2's 2026.01.03 lack it
segmented:{[fx;extra]
    put[fx;"s1";2026.01.01;`quote;q1];
    put[fx;"s2";2026.01.02;`quote;q1];
    put[fx;"s2";2026.01.02;`trade;t1];
    put[fx;"s2";2026.01.03;`quote;q1];
    (` sv (path fx,"/hdb"),`par.txt) 0: (base,"/",fx,"/s1";base,"/",fx,"/s2"),extra};
segmented["seg";()];
/ one date in both segments: s1's copy of 2026.01.02 lacks trade
segmented["split";()];
put["split";"s1";2026.01.02;`quote;q1];
/ par.txt names a segment that does not exist: q loads the others, silently
segmented["missing";enlist base,"/missing/s3"];
/ par.txt names a segment q may not read (made unreadable by the test)
segmented["locked";enlist base,"/locked/s3"];
put["locked";"s3";2026.01.04;`quote;q1];
/ partitions in the root AND par.txt: q refuses to load it ('part)
segmented["stale";()];
put["stale";"hdb";2025.12.31;`quote;q1];
/ par.txt names its segments relatively, as q reads them: against the root (OPSSCR-1)
put["rel";"s1";2026.01.01;`quote;q1];
put["rel";"s2";2026.01.02;`quote;q1];
put["rel";"s2";2026.01.02;`trade;t1];
put["rel";"s2";2026.01.03;`quote;q1];
(` sv (path "rel/hdb"),`par.txt) 0: ("../s1";"../s2");
system "mkdir -p ",base,"/empty/hdb";
exit 0
"""

#: q's own view of a database: load it, then .Q.pv, .Q.pd and tables[], as
#: JSON on one line - or the load's error.
ORACLE = r"""
r:first .z.x;
err:@[{system "l ",x; ""};r;{[e] e}];
if[count err; -1 .j.j enlist[`error]!enlist err; exit 0];
pv:@[value;`.Q.pv;{[e] ()}];
pd:@[value;`.Q.pd;{[e] ()}];
-1 .j.j `pv`pd`tables!(string pv;{[d] 1_string d} each pd;string tables[]);
exit 0
"""


def _q(q_binary, script: str, *args: str, tmp: Path) -> subprocess.CompletedProcess[str]:
    q, env = q_binary
    file = tmp / "script.q"
    file.write_text(script)
    return subprocess.run(
        [q, str(file), *args, "-q"],
        capture_output=True,
        text=True,
        env=env,
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        timeout=120,
        check=False,
    )


@pytest.fixture
def fixtures(tmp_path: Path, q_binary) -> Iterator[Path]:
    base = tmp_path / "fx"
    base.mkdir()
    built = _q(q_binary, BUILD, str(base), tmp=tmp_path)
    assert built.returncode == 0, built.stdout + built.stderr
    locked = base / "locked" / "s3"
    locked.chmod(0)
    yield base
    locked.chmod(0o755)


def q_view(q_binary, hdb: Path, tmp: Path) -> dict:
    """What q discovers in `hdb`: pv, pd and tables, or the load's error."""
    run = _q(q_binary, ORACLE, str(hdb), tmp=tmp)
    return json.loads(run.stdout.strip().splitlines()[-1])


def _paths(base: Path, fixture: str, tmp: Path, schema: str) -> UqsPaths:
    app = tmp / "app"
    app.mkdir(exist_ok=True)
    (app / "database.q").write_text(schema)
    return UqsPaths(
        repo_root=ROOT,
        torqhome=tmp / "torq",
        torqapphome=app,
        torqdata=base / fixture,
        scripts_dir=ROOT / "scripts",
        orchestrator_dir=tmp / "orchestrator",
        runtime="torq",
    )


def data_check(
    monkeypatch, base: Path, fixture: str, tmp: Path, q_binary, schema: str = SCHEMA
) -> tuple[int, dict]:
    """`uqs data check --json` against one fixture, as this runtime's HDB."""
    paths = _paths(base, fixture, tmp, schema)
    monkeypatch.setattr(hdb_check, "_paths", lambda: paths)
    q, env = q_binary
    monkeypatch.setenv("QCMD", q)
    monkeypatch.setenv("QHOME", env["QHOME"])
    argv = ["data", "check", "--json"]
    monkeypatch.setattr(sys, "argv", ["uqs", *argv])  # what json_requested reads
    result = CliRunner().invoke(cli.app, argv, env={"COLUMNS": "300"})
    out = result.stdout
    return result.exit_code, json.loads(out[out.index("{") :])


def _snapshot(base: Path) -> dict[str, tuple[int, int]]:
    """Every readable file and directory under `base`: its size and mtime."""
    seen = {}
    for dirpath, dirnames, filenames in os.walk(base):
        for name in dirnames + filenames:
            p = Path(dirpath) / name
            st = p.lstat()
            seen[str(p.relative_to(base))] = (st.st_size, st.st_mtime_ns)
    return seen


# ---------------------------------------------------------------- q's view


def test_the_fixtures_are_what_q_says_they_are(fixtures, q_binary, tmp_path):
    """The oracle itself: each layout loads, or is refused, as described."""
    conv = q_view(q_binary, fixtures / "conv" / "hdb", tmp_path)
    assert conv["pv"] == ["2026.01.01", "2026.01.02"]
    assert conv["tables"] == ["quote", "trade"]
    seg = q_view(q_binary, fixtures / "seg" / "hdb", tmp_path)
    assert seg["pv"] == ["2026.01.01", "2026.01.02", "2026.01.03"]
    assert [Path(d).name for d in seg["pd"]] == ["s1", "s2", "s2"]
    # the latest partition lacks trade, so q's table list does too
    assert seg["tables"] == ["quote"]
    split = q_view(q_binary, fixtures / "split" / "hdb", tmp_path)
    assert split["pv"] == ["2026.01.01", "2026.01.02", "2026.01.02", "2026.01.03"]
    # q loads past a segment that does not exist, saying nothing
    missing = q_view(q_binary, fixtures / "missing" / "hdb", tmp_path)
    assert missing["pv"] == ["2026.01.01", "2026.01.02", "2026.01.03"]
    assert "Permission denied" in q_view(q_binary, fixtures / "locked" / "hdb", tmp_path)["error"]
    assert q_view(q_binary, fixtures / "stale" / "hdb", tmp_path)["error"] == "part"
    empty = q_view(q_binary, fixtures / "empty" / "hdb", tmp_path)
    assert empty["pv"] == [] and empty["tables"] == []


# ------------------------------------------------------ the check, against it


def test_a_conventional_hdb_names_the_partition_lacking_a_table(
    fixtures, q_binary, tmp_path, monkeypatch
):
    code, doc = data_check(monkeypatch, fixtures, "conv", tmp_path, q_binary)
    assert doc["missing_tables"] == {"2026.01.01": ["trade"]}
    assert code == 1


def test_an_empty_hdb_has_no_partition_to_be_short(fixtures, q_binary, tmp_path, monkeypatch):
    code, doc = data_check(monkeypatch, fixtures, "empty", tmp_path, q_binary)
    assert doc["present"] is True
    assert doc["missing_tables"] == {} and doc["missing_columns"] == {}
    assert code == 0


def test_a_segmented_hdb_is_judged_in_its_segments(fixtures, q_binary, tmp_path, monkeypatch):
    """Every partition q discovers is judged, in the segment that holds it."""
    code, doc = data_check(monkeypatch, fixtures, "seg", tmp_path, q_binary)
    seg = fixtures / "seg"
    assert doc["missing_tables"] == {
        f"{seg / 's1'}/2026.01.01": ["trade"],
        f"{seg / 's2'}/2026.01.03": ["trade"],
    }
    assert code == 1


def test_a_segmented_hdb_has_its_column_types_checked(fixtures, q_binary, tmp_path, monkeypatch):
    """The stored types are read where the partitions are, too: trade's px is
    a float in s2, and a runtime declaring it a long is told so."""
    schema = SCHEMA.replace("px:`float$()", "px:`long$()")
    code, doc = data_check(monkeypatch, fixtures, "seg", tmp_path, q_binary, schema)
    assert doc["types_checked"] is True
    assert [(c["partition"], c["table"], c["column"], c["on_disk"], c["declared"])
            for c in doc["type_changes"]] == [
        (f"{fixtures / 'seg' / 's2'}/2026.01.02", "trade", "px", "f", "j")
    ]  # fmt: skip
    assert code == 1


def test_a_date_in_two_segments_is_judged_in_each(fixtures, q_binary, tmp_path, monkeypatch):
    """q reads a date from every segment holding it, so each copy must be
    whole: the s1 copy of 2026.01.02 lacking trade fails a query on that day."""
    code, doc = data_check(monkeypatch, fixtures, "split", tmp_path, q_binary)
    split = fixtures / "split"
    assert doc["missing_tables"] == {
        f"{split / 's1'}/2026.01.01": ["trade"],
        f"{split / 's1'}/2026.01.02": ["trade"],
        f"{split / 's2'}/2026.01.03": ["trade"],
    }
    assert code == 1


def test_a_segment_that_does_not_exist_is_named(fixtures, q_binary, tmp_path, monkeypatch):
    """q loads past it without a word, which is how data goes missing quietly."""
    code, doc = data_check(monkeypatch, fixtures, "missing", tmp_path, q_binary)
    assert code == 1
    assert doc["ok"] is False
    assert str(fixtures / "missing" / "s3") in doc["error"]
    assert "does not exist" in doc["error"]


def test_a_segment_q_cannot_read_is_named(fixtures, q_binary, tmp_path, monkeypatch):
    code, doc = data_check(monkeypatch, fixtures, "locked", tmp_path, q_binary)
    assert code == 1
    assert doc["ok"] is False
    assert str(fixtures / "locked" / "s3") in doc["error"]
    assert "Permission denied" in doc["error"]


def test_partitions_beside_par_txt_are_refused_as_q_refuses_them(
    fixtures, q_binary, tmp_path, monkeypatch
):
    """q will not load a root holding both, so no partition of it is judged."""
    code, doc = data_check(monkeypatch, fixtures, "stale", tmp_path, q_binary)
    assert code == 1
    assert doc["ok"] is False
    assert "2025.12.31" in doc["error"] and "par.txt" in doc["error"]


@pytest.mark.parametrize("fixture", ["conv", "seg", "split", "missing", "locked", "stale", "empty"])
def test_the_check_writes_nothing(fixtures, q_binary, tmp_path, monkeypatch, fixture):
    """Inspection only: not a file created, resized or touched - a journal,
    a sym file, a repaired table - whatever the layout."""
    before = _snapshot(fixtures)
    data_check(monkeypatch, fixtures, fixture, tmp_path, q_binary)
    assert _snapshot(fixtures) == before


# ------------------------------------------------- the inspection, against q


@pytest.mark.parametrize("fixture", ["conv", "seg", "split", "empty"])
def test_the_partitions_are_the_ones_q_maps(fixtures, q_binary, tmp_path, monkeypatch, fixture):
    """One partition per (.Q.pd, .Q.pv) pair q loads, each in its directory,
    and q's own table list - nothing found that q does not map, and nothing
    q maps left out."""
    q, env = q_binary
    monkeypatch.setenv("QCMD", q)
    monkeypatch.setenv("QHOME", env["QHOME"])
    hdb = fixtures / fixture / "hdb"
    view = q_view(q_binary, hdb, tmp_path)
    layout = hdb_layout.inspect(_paths(fixtures, fixture, tmp_path, SCHEMA), hdb)
    assert layout.source == "q"
    expect = [Path(d if d != "." else hdb) / p for d, p in zip(view["pd"], view["pv"], strict=True)]
    assert sorted(layout.dirs.values()) == sorted(expect)
    assert layout.tables == view["tables"]
    assert layout.segmented == (hdb / "par.txt").exists()


def test_a_q_that_does_not_finish_is_a_refusal_not_an_empty_hdb(fixtures, tmp_path, monkeypatch):
    """A failed inspection is never read as a database with no partitions,
    which `data check` would report as having nothing wrong."""
    fake = tmp_path / "q"
    fake.write_text("#!/bin/sh\necho 'q: killed' >&2\nexit 3\n")
    fake.chmod(0o755)
    monkeypatch.setenv("QCMD", str(fake))
    with pytest.raises(UqsError, match="did not finish: q: killed"):
        hdb_layout.inspect(_paths(fixtures, "conv", tmp_path, SCHEMA), fixtures / "conv" / "hdb")


def test_without_q_a_conventional_root_is_listed_and_a_segmented_one_refused(
    fixtures, tmp_path, monkeypatch
):
    """The filesystem listing stands in only where it sees the whole database."""
    monkeypatch.setattr(hdb_layout, "q_interpreter", lambda env: None)
    conv = fixtures / "conv" / "hdb"
    layout = hdb_layout.inspect(_paths(fixtures, "conv", tmp_path, SCHEMA), conv)
    assert layout.source == "filesystem"
    assert layout.listing["2026.01.01"] == {"quote": ["bid", "sym"]}
    assert layout.dirs["2026.01.02"] == conv / "2026.01.02"
    with pytest.raises(UqsError, match="segmented HDB"):
        hdb_layout.inspect(_paths(fixtures, "seg", tmp_path, SCHEMA), fixtures / "seg" / "hdb")


def test_a_failed_inspection_quotes_the_q_error_not_only_its_backtrace(tmp_path):
    """ERRMSG-8: the refusal quoted the last three lines - the backtrace frames - and
    dropped the one line naming the error."""
    from uqs.qsaid import said

    stderr = (
        "'2026.12.06T08:20:02.233 type\n"
        "  [4]  layout.q:20: f:{x+`a}\n                 ^\n"
        "  [3]  layout.q:30: g 1\n             ^\n"
        "  [2]  layout.q:40: h 1\n             ^\n"
        "  [1]  layout.q:50: k 1\n             ^\n"
    )
    with pytest.raises(UqsError, match=r"did not finish: '2026\.12\.06T08:20:02\.233 type \[3\]"):
        hdb_layout.parse("", stderr, tmp_path)
    assert said(stderr, keep=1) == "'2026.12.06T08:20:02.233 type [1]  layout.q:50: k 1"
    assert said("") == "" and said(None) == ""


def test_the_report_judges_files_against_d_by_the_shared_rule(tmp_path):
    """#3339: layout.q's `listed` (each table's .d) and its files go through
    hdb_shape.table_shape, as the filesystem listing and fill.q do."""
    doc = {
        "segmented": False, "segments": [], "tables": ["t"], "problems": [],
        "partitions": [
            {"partition": "2026.09.15", "dir": str(tmp_path), "tables": {"t": [".d", "px", "time"]},
             "listed": {"t": ["time"]}},
            {"partition": "2026.09.16", "dir": str(tmp_path), "tables": {"t": [".d", "time"]},
             "listed": {"t": ["time", "px"]}},
            {"partition": "2026.09.17", "dir": str(tmp_path), "tables": {"t": [".d", "px", "time"]},
             "listed": {}},
        ],
    }  # fmt: skip
    got = hdb_layout.parse(f"layout|{json.dumps(doc)}\nDONE\n", "", tmp_path)
    assert got.listing == {
        "2026.09.15": {"t": ["time"]},
        "2026.09.16": {"t": ["time"]},
        "2026.09.17": {"t": ["px", "time"]},
    }
    assert got.mismatches == {
        "2026.09.15": {"t": {"no_file": [], "not_in_d": ["px"]}},
        "2026.09.16": {"t": {"no_file": ["px"], "not_in_d": []}},
    }


# --------------------------------------------- relative segments, missing directories


def test_a_segment_named_relatively_is_judged_where_q_reads_it(
    fixtures, q_binary, tmp_path, monkeypatch
):
    """OPSSCR-1: a relative par.txt segment reached the type check as a path from
    the wrong directory, and every partition in it was skipped without a word."""
    schema = SCHEMA.replace("px:`float$()", "px:`long$()")
    code, doc = data_check(monkeypatch, fixtures, "rel", tmp_path, q_binary, schema)
    rel = fixtures / "rel"
    assert doc["missing_tables"] == {
        f"{rel / 's1'}/2026.01.01": ["trade"],
        f"{rel / 's2'}/2026.01.03": ["trade"],
    }
    assert [(c["partition"], c["table"], c["column"]) for c in doc["type_changes"]] == [
        (f"{rel / 's2'}/2026.01.02", "trade", "px")
    ]
    assert code == 1


def _run_script(q_binary, script: str, *args: str) -> subprocess.CompletedProcess[str]:
    q, env = q_binary
    return subprocess.run(
        [q, str(ROOT / "scripts" / "hdb" / script), *args, "-q"],
        capture_output=True,
        text=True,
        env=env,
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        timeout=120,
        check=False,
    )


@pytest.mark.parametrize("script", ["column_types.q", "sort_order.q"])
def test_a_partition_directory_that_is_not_there_is_refused_not_skipped(
    fixtures, q_binary, tmp_path, script
):
    """OPSSCR-1: a missing directory read as one holding no table, so the check
    finished clean over partitions it never read."""
    listed = tmp_path / "partitions.txt"
    listed.write_text(f"{fixtures / 'conv' / 'hdb' / '2026.01.01'}\n{tmp_path / 'gone'}\n")
    schema = tmp_path / "database.q"
    schema.write_text(SCHEMA)
    hdb = fixtures / "conv" / "hdb"
    args = (str(listed), str(schema)) if script == "column_types.q" else (str(hdb), str(listed))
    r = _run_script(q_binary, script, *args)
    assert "DONE" not in r.stdout.splitlines()
    assert f"no partition directory at {tmp_path / 'gone'}" in r.stdout + r.stderr


def test_a_declaration_under_a_directory_with_a_space_is_loaded(fixtures, q_binary, tmp_path):
    """OPSSCR-3: q's \\l refuses a path holding a space ('nyi on KDB-X)."""
    spaced = tmp_path / "with space"
    spaced.mkdir()
    listed = spaced / "partitions.txt"
    listed.write_text(f"{fixtures / 'conv' / 'hdb' / '2026.01.02'}\n")
    schema = spaced / "database.q"
    schema.write_text(SCHEMA.replace("px:`float$()", "px:`long$()"))
    r = _run_script(q_binary, "column_types.q", str(listed), str(schema))
    assert "DONE" in r.stdout.splitlines(), r.stdout + r.stderr
    assert any(line.startswith("type_change|") and "|trade|px|f|j" in line
               for line in r.stdout.splitlines())  # fmt: skip


def _hdb_checks(tmp_path: Path) -> list:
    """Each `uqs data check`/`sample`/`migrate` q run, as (module, call, script, limit)."""
    from uqs.stack import hdb_migrate, hdb_sample, hdb_sorting, hdb_types

    paths = paths_for_root(tmp_path)
    part = {"2026.01.01": tmp_path / "hdb" / "2026.01.01"}
    q, env = Path("q"), {}
    return [
        (hdb_layout, lambda: hdb_layout.inspect(paths, tmp_path / "hdb"), "layout.q", 600),
        (
            hdb_types,
            lambda: hdb_types.type_changes(paths, tmp_path / "db.q", part),
            "column_types.q",
            600,
        ),
        (
            hdb_sorting,
            lambda: hdb_sorting.unsorted(paths, tmp_path / "hdb", part),
            "sort_order.q",
            3600,
        ),
        (hdb_sample, lambda: hdb_sample._run(paths, q, env, [], "TAG|"), "sample.q", 3600),
        (
            hdb_migrate,
            lambda: hdb_migrate._run_stage(
                paths, q, env, tmp_path, date(2026, 1, 1), "t", tmp_path / "s", "check"
            ),
            "stage_migration.q",
            600,
        ),
    ]


def test_a_q_check_past_its_limit_is_a_refusal_naming_it(tmp_path, monkeypatch):
    """A check that ran past its timeout ended the command with a TimeoutExpired
    traceback; it is refused, naming the script and its limit (#3398)."""
    from uqs.stack import hdb_migrate

    def hang(cmd, **kw):
        raise subprocess.TimeoutExpired(cmd, kw["timeout"])

    monkeypatch.setattr(hdb_migrate, "declared_schema", lambda paths: "")
    for module, call, script, limit in _hdb_checks(tmp_path):
        monkeypatch.setattr(module.subprocess, "run", hang)
        with pytest.raises(UqsError, match=rf"{script} did not finish within {limit}s"):
            call()


def test_a_layout_line_q_printed_with_a_non_utf8_name_is_refused_by_name(monkeypatch, tmp_path):
    import subprocess

    from uqs.paths import UqsError
    from uqs.stack import hdb_layout

    paths = type("P", (), {"scripts_dir": tmp_path, "repo_root": tmp_path})()
    monkeypatch.setattr(hdb_layout, "with_interpreter", lambda p: {})
    monkeypatch.setattr(hdb_layout, "q_interpreter", lambda env: Path("/bin/q"))
    monkeypatch.setattr(
        subprocess,
        "run",
        lambda argv, **kw: subprocess.CompletedProcess(
            argv, 0, "d|" + "x" * 300 + "f\ufffdr\n", ""
        ),
    )
    with pytest.raises(UqsError, match=r"near .*f.r"):
        hdb_layout.inspect(paths, tmp_path)  # ty: ignore[invalid-argument-type]


def test_a_table_listed_as_having_no_dot_d_holds_no_column(tmp_path):
    """layout.q lists a table with no .d as an empty .d: its files are no column."""
    doc = {
        "segmented": False, "segments": [], "tables": ["t"], "problems": [],
        "partitions": [
            {"partition": "2026.09.17", "dir": str(tmp_path), "tables": {"t": ["px", "time"]},
             "listed": {"t": []}},
        ],
    }  # fmt: skip
    got = hdb_layout.parse(f"layout|{json.dumps(doc)}\nDONE\n", "", tmp_path)
    assert got.listing == {"2026.09.17": {"t": []}}
    assert got.mismatches == {"2026.09.17": {"t": {"no_file": [], "not_in_d": ["px", "time"]}}}
