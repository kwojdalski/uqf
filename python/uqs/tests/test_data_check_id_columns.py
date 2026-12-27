"""`uqs data check` reports a unique id stored as symbols, and `--apply` converts it (#3010).

fill_id, exchange_fill_id and request_id were symbol columns and are strings now: an id
that never repeats grows the HDB's sym file by an entry per row. A partition written
before holds them enumerated. The check names each one (`enum` on disk, `list` declared)
and exits 1; `--apply` rewrites the column as strings, reading the old one through the
sym file and leaving that file as it was. Judged from outside, by what q loads.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.data import hdb_check
from uqs.paths import UqsPaths

ROOT = Path(__file__).resolve().parents[3]

#: The starter pack's own table, declared beside the plant's; nothing here uses it.
VENDORED = "quote:([] sym:`symbol$(); bid:`float$())\n"

#: Two partitions as they were written before the change: ids as enumerated symbols, in
#: executions (two ids sharing a text across days, and a null one) and in order_outcomes.
#: argv[0] is the HDB root.
BUILD = r"""
\l src/etl/plant_registry.q
\l src/etl/plant_tables.q
root:hsym `$first .z.x;
put:{[root;d;t;data] (` sv .Q.par[root;d;t],`) set .Q.en[root;data]};
exe:{[ids]
    n:count ids;
    d:.qetl.plant.executions;
    t:flip (cols d)!{[n;v] n#first v}[n;] each d cols d;
    update time:n#2026.01.01D10:00:00.000000000, source_time:n#2026.01.01D10:00:00.000000000,
        venue:n#`fx, sym:n#`EURUSD, fill_id:ids, clock:n#`venue from t};
put[root;2026.01.01;`executions;exe `$("1001";"fx-1700000000000000000-7";"")];
put[root;2026.01.02;`executions;exe `$("1001";"x")];
out:{[ids]
    n:count ids;
    d:.qetl.plant.order_outcomes;
    t:flip (cols d)!{[n;v] n#first v}[n;] each d cols d;
    update time:n#2026.01.01D10:00:00.000000000, source_time:n#2026.01.01D10:00:00.000000000,
        source:n#`orders, request_id:ids, outcome:n#`filled from t};
put[root;2026.01.01;`order_outcomes;out `r1`r2];
exit 0
"""

#: The ids q loads from the migrated HDB, as text, and the types they are stored as.
READ = r"""
\c 2000 2000
system"l ",first .z.x;
-1 "EXE=",.Q.s1 (select fill_id from executions)`fill_id;
-1 "OUT=",.Q.s1 (select request_id from order_outcomes)`request_id;
-1 "TYPES=",.Q.s1 exec c!t from 0!meta executions where c in `fill_id`venue;
exit 0
"""


def _q(q_binary, script: str, *args: str, tmp: Path) -> str:
    q, env = q_binary
    file = tmp / f"{abs(hash(script))}.q"
    file.write_text(script)
    result = subprocess.run(
        [q, str(file), *args, "-q"],
        capture_output=True,
        text=True,
        env=env,
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        timeout=120,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    return result.stdout


@pytest.fixture
def runtime(tmp_path: Path, q_binary, monkeypatch) -> UqsPaths:
    """A runtime whose HDB holds partitions with symbol ids."""
    data = tmp_path / "data"
    hdb = data / "hdb"
    hdb.mkdir(parents=True)
    _q(q_binary, BUILD, str(hdb), tmp=tmp_path)
    app = tmp_path / "app"
    app.mkdir()
    (app / "database.q").write_text(VENDORED)
    paths = UqsPaths(
        repo_root=ROOT,
        torqhome=tmp_path / "torq",
        torqapphome=app,
        torqdata=data,
        scripts_dir=ROOT / "scripts",
        orchestrator_dir=tmp_path / "orchestrator",
        runtime="uqf",
    )
    monkeypatch.setattr(hdb_check, "_paths", lambda: paths)
    q, env = q_binary
    monkeypatch.setenv("QCMD", q)
    monkeypatch.setenv("QHOME", env["QHOME"])
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "status"))
    return paths


def _uqs(monkeypatch, *argv: str) -> tuple[int, dict]:
    monkeypatch.setattr(sys, "argv", ["uqs", *argv])
    result = CliRunner().invoke(cli.app, list(argv), env={"COLUMNS": "300"})
    out = result.stdout
    assert "{" in out, (result.exit_code, out, repr(result.exception))
    return result.exit_code, json.loads(out[out.index("{") :])


def _id_changes(doc: dict) -> set[tuple[str, str, str, str, str]]:
    return {
        (c["partition"], c["table"], c["column"], c["on_disk"], c["declared"])
        for c in doc["type_changes"]
        if c["column"] in ("fill_id", "request_id")
    }


def test_check_names_each_id_column_stored_as_symbols_and_changes_nothing(runtime, monkeypatch):
    before = sorted(
        (p.relative_to(runtime.hdb_dir), p.read_bytes())
        for p in runtime.hdb_dir.rglob("*")
        if p.is_file()
    )
    code, doc = _uqs(monkeypatch, "data", "check", "--json")
    assert code == 1 and doc["ok"] is False, doc
    assert _id_changes(doc) == {
        ("2026.01.01", "executions", "fill_id", "enum", "list"),
        ("2026.01.02", "executions", "fill_id", "enum", "list"),
        ("2026.01.01", "order_outcomes", "request_id", "enum", "list"),
    }
    after = sorted(
        (p.relative_to(runtime.hdb_dir), p.read_bytes())
        for p in runtime.hdb_dir.rglob("*")
        if p.is_file()
    )
    assert after == before, "a check writes nothing"


@pytest.mark.needs_kx_os
def test_apply_reads_the_same_ids_back_as_text_and_leaves_the_sym_file(
    runtime, monkeypatch, q_binary, tmp_path
):
    sym = (runtime.hdb_dir / "sym").read_bytes()
    code, doc = _uqs(monkeypatch, "data", "check", "--apply", "--yes", "--json")
    assert code == 0, doc
    assert doc["ok"] is True and _id_changes(doc) == set()
    assert (runtime.hdb_dir / "sym").read_bytes() == sym, "the sym file is never rewritten"

    out = _q(q_binary, READ, str(runtime.hdb_dir), tmp=tmp_path)
    exe = out.split("EXE=")[1].splitlines()[0]
    assert exe == '("1001";"fx-1700000000000000000-7";"";"1001";,"x")', exe
    assert out.split("OUT=")[1].splitlines()[0] == '("r1";"r2")'
    assert out.split("TYPES=")[1].splitlines()[0] == '`venue`fill_id!"sC"'


@pytest.mark.needs_kx_os
def test_a_second_apply_changes_nothing(runtime, monkeypatch):
    assert _uqs(monkeypatch, "data", "check", "--apply", "--yes", "--json")[0] == 0
    before = sorted(
        (p.relative_to(runtime.hdb_dir), p.read_bytes())
        for p in runtime.hdb_dir.rglob("*")
        if p.is_file()
    )
    code, doc = _uqs(monkeypatch, "data", "check", "--apply", "--yes", "--json")
    assert code == 0 and doc["ok"] is True
    after = sorted(
        (p.relative_to(runtime.hdb_dir), p.read_bytes())
        for p in runtime.hdb_dir.rglob("*")
        if p.is_file()
    )
    assert after == before


@pytest.mark.needs_kx_os
def test_apply_asks_the_running_hdb_to_reload_what_it_wrote(runtime, monkeypatch):
    """X03: the whole-runtime --apply wrote tables under a running hdb1 and never told it."""
    asked: list[int | None] = []
    row = {"process": "hdb1", "ok": True, "outcome": "reloaded", "detail": "reloaded"}
    monkeypatch.setattr(
        hdb_check.hdb_alter,
        "reload_own_readers",
        lambda paths, port=None: asked.append(port) or [row],
    )
    given = ("data", "check", "--apply", "--additive", "--yes", "--json")
    code, doc = _uqs(monkeypatch, *given)
    assert asked == [None], "the readers were not asked to reload"
    assert doc["readers"] == [row]
    # a stack started under another base port: the default's are another stack's
    _uqs(monkeypatch, *given, "--base-port", "30100")
    assert asked == [None, 30100]
