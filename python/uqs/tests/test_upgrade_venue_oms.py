"""The documented upgrade for the venue and oms column renames (#3088 SP3), run as written.

market_data, last_value and book_liquidity_1m stored a venue as `source`; order_outcomes stored
its OMS as `source`. docs/guides/upgrading.md gives one `uqs data alter` per table. This builds
an HDB in the old layout, runs those commands, and expects `uqs data check` to find nothing -
and market_data to still be what a markout's as-of join needs: sorted by sym, venue,
source_time, p# on sym, rid the position (a rename moves no data).
"""

from __future__ import annotations

import json
import re
import subprocess
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs.cli import app
from uqs.cli.data import hdb_check
from uqs.paths import UqsPaths

ROOT = Path(__file__).resolve().parents[3]
DOC = ROOT / "docs" / "guides" / "upgrading.md"

#: Each rename the guide lists: table, old column, new column.
RENAMES = (
    ("market_data", "source", "venue"),
    ("last_value", "source", "venue"),
    ("book_liquidity_1m", "source", "venue"),
    ("order_outcomes", "source", "oms"),
)

#: Two days of every table in the OLD layout: the plant's current shape with the one column
#: renamed back. market_data is written sorted by sym, venue, source_time with its rid and
#: pointer, as a finished partition is. argv[0] is the HDB root.
BUILD = r"""
\l src/etl/plant_registry.q
\l src/etl/plant_tables.q
root:hsym `$first .z.x;
put:{[root;d;name;data]
    t:.Q.en[root;data];
    if[name=`market_data; t:@[t;`sym;`p#]];
    (` sv .Q.par[root;d;name],`) set t};
market:{[day]
    n:30; t0:`timestamp$day;
    t:([] time:t0+1000000000*til n; sym:n#`EURUSD`GBPUSD`USDJPY; venue:n#`b`a`c`a`b;
        market:n#`fx; source_time:t0+1000000000*til n; clock:n#`venue);
    t:`sym`venue`source_time xasc t;
    px:1+0.01*til n;
    t:update bid_prices:enlist each px, bid_sizes:n#enlist enlist 1e6,
        ask_prices:enlist each px+0.0002, ask_sizes:n#enlist enlist 1e6,
        bid:px, ask:px+0.0002, rid:til n, two_sided_rid:til n from t;
    (cols .qetl.plant.market_data)#t};
last_value:{[day]
    t0:`timestamp$day;
    ([] time:t0+1000000000*til 3; sym:`EURUSD`GBPUSD`USDJPY; market:3#`fx; venue:`a`b`a;
        source_time:t0+1000000000*til 3; bid:1.1 1.2 1.3; ask:1.2 1.3 1.4; mid:1.15 1.25 1.35)};
book_liquidity_1m:{[day]
    t0:`timestamp$day;
    ([] time:2#t0+0D00:01; sym:2#`EURUSD; venue:`a`b; settlement:2#`unspecified;
        category:2#`unspecified; req_size:2#1e6; bar_start:2#t0; snapshots:2#12; bid_obs:2#12;
        ask_obs:2#12; bid_price:1.1 1.2; ask_price:1.2 1.3; bid_qty:2#1e6; ask_qty:2#1e6;
        bid_full_ratio:2#1f; ask_full_ratio:2#1f)};
order_outcomes:{[day]
    t0:`timestamp$day;
    ([] time:2#t0+0D00:01; source_time:t0+0D00:00:01 0D00:00:02; oms:`orders`orders;
        request_id:("r1";"r2"); source_status:`F`F; outcome:`filled`filled; book:`london`london;
        product:`spot`spot; venue:`xsim`xsim)};
ren:{[t;n;o] (enlist[n]!enlist o) xcol t};
days:2026.01.01 2026.01.02;
{[root;put;ren;market;last_value;book_liquidity_1m;order_outcomes;d]
    put[root;d;`market_data;ren[market d;`venue;`source]];
    put[root;d;`last_value;ren[last_value d;`venue;`source]];
    put[root;d;`book_liquidity_1m;ren[book_liquidity_1m d;`venue;`source]];
    put[root;d;`order_outcomes;ren[order_outcomes d;`oms;`source]]
    }[root;put;ren;market;last_value;book_liquidity_1m;order_outcomes] each days;
exit 0
"""

#: What q loads from the upgraded HDB: market_data's columns, its attribute on sym, whether its
#: rows are in the declared order with the rid still the position, and the renamed columns.
READ = r"""
system"l ",first .z.x;
-1 "COLS|",", " sv string cols market_data;
{[d]
    t:select from market_data where date=d;
    o:flip `sym`venue`source_time!(t`sym;t`venue;t`source_time);
    -1 "SORT|",string[o~`sym`venue`source_time xasc o],"|",string[(t`rid)~til count t],"|",
        string[attr t`sym],"|",string count t} each 2026.01.01 2026.01.02;
-1 "LV|",", " sv string cols last_value;
-1 "BL|",", " sv string cols book_liquidity_1m;
-1 "OO|",", " sv string cols order_outcomes;
-1 "OMS|",", " sv string distinct (select from order_outcomes)`oms;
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


def _uqs(*argv: str):
    return CliRunner().invoke(app, list(argv), env={"COLUMNS": "300"})


#: The check's finding lists, as the command's own JSON names them.
FINDINGS = (
    "missing_tables",
    "missing_columns",
    "column_file_mismatches",
    "type_changes",
    "unsorted",
    "source_time_order",
    "readers",
)


def _files(hdb: Path, renames) -> dict[str, bytes]:
    tables = {t for t, _, _ in renames}
    return {
        str(p.relative_to(hdb)): p.read_bytes()
        for p in sorted(hdb.rglob("*"))
        if p.is_file() and p.parent.name in tables
    }


def _documented_commands() -> list[tuple[str, str, str]]:
    """The (table, old, new) of every `uqs data alter` line in the guide's SP3 section."""
    text = DOC.read_text()
    return re.findall(r"uqs data alter (\w+) --hdb \$HDB --rename (\w+):(\w+) --apply", text)


#: The starter pack's own table, declared beside the plant's; nothing here uses it.
VENDORED = "quote:([] sym:`symbol$(); bid:`float$())\n"


@pytest.fixture
def runtime(tmp_path: Path, q_binary, kdbx, monkeypatch) -> UqsPaths:
    """A runtime whose HDB holds the old-layout partitions."""
    data = tmp_path / "data"
    (data / "hdb").mkdir(parents=True)
    _q(q_binary, BUILD, str(data / "hdb"), tmp=tmp_path)
    app_home = tmp_path / "app"
    app_home.mkdir()
    (app_home / "database.q").write_text(VENDORED)
    paths = UqsPaths(
        repo_root=ROOT,
        torqhome=tmp_path / "torq",
        torqapphome=app_home,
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


def _report(result) -> dict:
    return json.loads(result.stdout[result.stdout.index("{") :])


def test_the_guide_lists_exactly_these_renames():
    assert tuple(_documented_commands()) == RENAMES


def test_the_documented_commands_leave_an_hdb_that_checks_clean(runtime, q_binary, tmp_path):
    hdb = runtime.hdb_dir
    for table, old, new in _documented_commands():
        done = _uqs(
            "data", "alter", table, "--hdb", str(hdb), "--rename", f"{old}:{new}",
            "--apply", "--yes", "--json",
        )  # fmt: skip
        assert done.exit_code == 0, (table, done.output[-800:])
        assert _report(done)["result"]["final_check"]["clean"], (table, done.stdout)

    # What a check still reports is the plant's other tables, which this HDB never held: not a
    # column, a type, an order or an attribute of the four renamed ones.
    checked = _uqs("data", "check", "--json")
    report = _report(checked)
    findings = {k: v for k, v in report.items() if k in FINDINGS and v}
    assert set(findings) == {"missing_tables"}, findings
    held = {t for tables in report["missing_tables"].values() for t in tables}
    assert held.isdisjoint({t for t, _, _ in RENAMES}), held

    # Applying it fills those tables and rewrites none of the four: the files are untouched.
    before = _files(hdb, RENAMES)
    applied = _uqs("data", "check", "--apply", "--yes", "--json")
    assert applied.exit_code == 0 and _report(applied)["ok"] is True, applied.stdout
    assert _files(hdb, RENAMES) == before, "no partition of a renamed table was rewritten"

    out = _q(q_binary, READ, str(hdb), tmp=tmp_path)
    lines = dict(line.split("|", 1) for line in out.splitlines() if "|" in line)
    assert "venue" in lines["COLS"] and "source," not in lines["COLS"], lines
    sorted_rows = [row.split("|")[1:] for row in out.splitlines() if row.startswith("SORT|")]
    # per day: sorted by sym, venue, source_time; rid still the position; p# on sym; no row lost
    assert sorted_rows == [["1", "1", "p", "30"]] * 2, sorted_rows
    assert "venue" in lines["LV"] and "source," not in lines["LV"], lines
    assert "venue" in lines["BL"] and "source," not in lines["BL"], lines
    assert "oms" in lines["OO"] and "source," not in lines["OO"], lines
    assert lines["OMS"] == "orders", "the values are the OMS the column held"


def test_the_old_layout_is_a_finding_before_the_commands(runtime):
    """So the clean check above proves the commands did it: the new columns are missing."""
    checked = _uqs("data", "check", "--json")
    missing = _report(checked)["missing_columns"]
    assert checked.exit_code != 0
    for day in ("2026.01.01", "2026.01.02"):
        assert {t: sorted(c) for t, c in missing[day].items() if t != "market_data"} == {
            "last_value": ["venue"],
            "book_liquidity_1m": ["venue"],
            "order_outcomes": ["oms"],
        }, missing
        assert "venue" in missing[day]["market_data"], missing
