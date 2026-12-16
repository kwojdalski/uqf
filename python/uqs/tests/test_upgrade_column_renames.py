"""The upgrade commands of docs/guides/upgrading.md bring an old HDB to the new schema (#3088).

An HDB written before the SP6/SP7 renames stores `window`, `period`, `exchange_fill_id` and
`trade_id` where the plant now declares `bar_start`, `fill_id` and `deal_id`. The test builds
that old layout with q, runs the `uqs data alter` lines the guide prints (parsed from it, so
the prose cannot drift from what is tested), and expects `uqs data check` to report nothing
and q to read the same values back under the new names.
"""

from __future__ import annotations

import json
import re
import shlex
import subprocess
import sys
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli
from uqs.cli.data import hdb_check
from uqs.paths import UqsPaths

ROOT = Path(__file__).resolve().parents[3]
GUIDE = ROOT / "docs" / "guides" / "upgrading.md"

#: table -> (old column, new column): the renames the guide lists.
RENAMES = {
    "deal_positions": ("window", "bar_start"),
    "flow_segment": ("period", "bar_start"),
    "flow_segment_live": ("period", "bar_start"),
    "crypto_trades": ("exchange_fill_id", "fill_id"),
    "client_flow": ("trade_id", "deal_id"),
}

#: One partition of each table as the old release wrote it: the plant's own columns, one
#: row, under the OLD name of the renamed one. argv[0] is the HDB root.
BUILD = r"""
\l src/etl/plant_registry.q
\l src/etl/plant_tables.q
root:hsym `$first .z.x;
old:`deal_positions`flow_segment`flow_segment_live`crypto_trades`client_flow!
    (`bar_start`window;`bar_start`period;`bar_start`period;`fill_id`exchange_fill_id;`deal_id`trade_id);
one:{[t]
    d:.qetl.plant t;
    r:flip (cols d)!{[v] enlist first v} each d cols d;
    r:update time:enlist 2026.01.01D10:00:00.000000000 from r;
    if[`bar_start in cols r; r:update bar_start:enlist 2026.01.01D00:00:00.000000000 from r];
    if[`fill_id in cols r; r:update fill_id:enlist "id-1" from r];
    if[`deal_id in cols r; r:update deal_id:enlist 77j from r];
    k:old t;
    ((enlist k 0)!enlist k 1) xcol r };
{[root;t] (` sv .Q.par[root;2026.01.01;t],`) set .Q.en[root] one t}[root] each key old;
exit 0
"""

#: The new names, read back through q: type letters and the value each must still hold.
READ = r"""
\c 2000 2000
system"l ",first .z.x;
-1 "DP=",.Q.s1 (select bar_start from deal_positions)`bar_start;
-1 "FS=",.Q.s1 (select bar_start from flow_segment)`bar_start;
-1 "FL=",.Q.s1 (select bar_start from flow_segment_live)`bar_start;
-1 "CT=",.Q.s1 (select fill_id from crypto_trades)`fill_id;
-1 "CF=",.Q.s1 (select deal_id from client_flow)`deal_id;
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


def _guide_commands() -> list[list[str]]:
    """The `uqs data alter` lines of the guide, as argv (without `uqs`)."""
    lines = re.findall(r"^uqs (data alter .+)$", GUIDE.read_text(), flags=re.M)
    return [shlex.split(line) for line in lines]


@pytest.fixture
def runtime(tmp_path: Path, q_binary, monkeypatch) -> UqsPaths:
    data = tmp_path / "data"
    (data / "hdb").mkdir(parents=True)
    app = tmp_path / "app"
    app.mkdir()
    (app / "database.q").write_text("quote:([] sym:`symbol$(); bid:`float$())\n")
    _q(q_binary, BUILD, str(data / "hdb"), tmp=tmp_path)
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


def _uqs(monkeypatch, *argv: str):
    monkeypatch.setattr(sys, "argv", ["uqs", *argv])
    return CliRunner().invoke(cli.app, list(argv), env={"COLUMNS": "300"})


def test_the_guide_lists_exactly_the_renames_the_schema_made():
    got = {c[2]: tuple(c[4].split(":")) for c in _guide_commands()}
    assert got == RENAMES


def test_the_guides_commands_leave_an_old_hdb_passing_check(
    runtime, monkeypatch, q_binary, tmp_path
):
    before = _uqs(monkeypatch, "data", "check", "--json")
    seen = json.loads(before.stdout[before.stdout.index("{") :])
    assert set(seen["missing_columns"]["2026.01.01"]) == set(RENAMES), "the old layout is reported"

    for argv in _guide_commands():
        done = _uqs(monkeypatch, *argv, "--hdb", str(runtime.hdb_dir), "--yes")
        assert done.exit_code == 0, (argv, done.output[-800:])

    after = _uqs(monkeypatch, "data", "check", "--json")
    out = after.stdout
    doc = json.loads(out[out.index("{") :])
    # every table but these five is absent from the fixture, so `ok` is not the test: the
    # schema findings are
    for finding in ("missing_columns", "column_file_mismatches", "type_changes", "unsorted"):
        assert not doc[finding], (finding, doc[finding])

    read = _q(q_binary, READ, str(runtime.hdb_dir), tmp=tmp_path)
    for key, want in {
        "DP": ",2026.01.01D00:00:00.000000000",
        "FS": "2026.01.01D00:00:00.000000000",
        "FL": "2026.01.01D00:00:00.000000000",
        "CT": '"id-1"',
        "CF": ",77",
    }.items():
        assert want in read.split(f"{key}=")[1].splitlines()[0], (key, read)
