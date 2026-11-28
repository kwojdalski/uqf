"""`uqs data check` reports whether crypto_book's source_time ascends within each (sym, venue)
run of a partition, on a disposable HDB (#3006).

crypto_book is stored sym, venue, time (src/etl/plant_tables.q `sorting`): each (sym, venue) is one
contiguous run in plant-time order. Whether the venue's own stamp (source_time) also ascends along
a run is a property of the feed, so `uqs data check` measures it: the neighbouring pairs judged,
those that go backwards, and those with a null stamp (a venue with none, never judged). It is a
report, not a refusal: the exit code and "ok" do not move.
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

VENDORED = "quote:([] sym:`symbol$(); bid:`float$())\n"

#: Two days, each written sym, venue, time with p# on sym (.Q.dpft sorts by sym, stably).
#: 2026.01.01: A/x ascends in source_time (3 pairs), A/y has no stamps (2 null pairs), B/x
#:   ascends (1 pair): 4 judged, 0 backwards, 2 null.
#: 2026.01.02: A/x goes 3,1,2,4 (3 pairs, one backwards), B/y ascends (1 pair): 4 judged, 1 back.
#: Pairs across a run boundary (A/x to A/y, A/y to B/x) are never counted.
BUILD = r"""
\l src/etl/plant_registry.q
\l src/etl/plant_tables.q
root:hsym `$first .z.x;
t0:2026.01.01D00:00:00;
rows:{[day;spec]
    n:count spec 0;
    t:`timestamp$day;
    ([] time:t+1000000000*til n;
        source_time:?[null spec 2;0Np;t+1000000000*spec 2]; venue:spec 1; sym:spec 0;
        bid_prices:n#enlist enlist 1f; bid_sizes:n#enlist enlist 1f;
        ask_prices:n#enlist enlist 1f; ask_sizes:n#enlist enlist 1f)};
day1:rows[2026.01.01;(`A`A`A`A`A`A`A`B`B;`x`x`x`x`y`y`y`x`x;(1 2 3 4),(3#0N),5 6)];
day2:rows[2026.01.02;(`A`A`A`A`B`B;`x`x`x`x`y`y;3 1 2 4 1 2)];
put:{[root;d;data] `crypto_book set .Q.en[root;data]; .Q.dpft[root;d;`sym;`crypto_book]};
put[root;2026.01.01;day1];
put[root;2026.01.02;day2];
exit 0
"""


@pytest.fixture
def runtime(tmp_path: Path, q_binary, kdbx, monkeypatch) -> UqsPaths:
    q, env = q_binary
    data = tmp_path / "data"
    hdb = data / "hdb"
    hdb.mkdir(parents=True)
    script = tmp_path / "build.q"
    script.write_text(BUILD)
    built = subprocess.run(
        [q, str(script), str(hdb), "-q"],
        capture_output=True,
        text=True,
        env=env,
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        timeout=120,
        check=False,
    )
    assert built.returncode == 0, built.stdout + built.stderr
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
    monkeypatch.setenv("QCMD", q)
    monkeypatch.setenv("QHOME", env["QHOME"])
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "status"))
    return paths


def _check(monkeypatch) -> dict:
    argv = ["data", "check", "--json"]
    monkeypatch.setattr(sys, "argv", ["uqs", *argv])
    result = CliRunner().invoke(cli.app, argv, env={"COLUMNS": "300"})
    out = result.stdout
    assert "{" in out, (result.exit_code, out, repr(result.exception))
    return json.loads(out[out.index("{") :])


def test_check_reports_source_time_order_within_each_sym_venue_run(runtime, monkeypatch):
    doc = _check(monkeypatch)
    got = {p["partition"]: p for p in doc["source_time_order"] if p["table"] == "crypto_book"}
    assert set(got) == {"2026.01.01", "2026.01.02"}, doc["source_time_order"]
    # judged pairs, backwards pairs, null pairs
    seen = {d: (p["checked"], p["backwards"], p["null_pairs"]) for d, p in got.items()}
    assert seen == {"2026.01.01": (4, 0, 2), "2026.01.02": (4, 1, 0)}, seen


def test_a_backwards_source_time_is_a_report_not_a_refusal(runtime, monkeypatch):
    doc = _check(monkeypatch)
    ordered = [u for u in doc["unsorted"] if u["table"] == "crypto_book"]
    assert ordered == [], "plant time order holds, so the declared sort is satisfied"
    assert any(p["backwards"] for p in doc["source_time_order"]), "and the backwards day shows"
