"""docs/guides/upgrading.md, run as written (#3088).

One HDB in the OLD layout holds every table the guide renames: two days of each, the plant's
current shape with the renamed columns back under their old names and `side` back as `buy`/`sell`
symbols. The test parses every `uqs data alter` line out of the guide (so the prose cannot drift
from what is tested), runs them in order, and requires `uqs data check` to find nothing to change
and q to read the same values back under the new names. `market_data` also keeps what a markout's
as-of join needs: sorted by sym, venue, source_time, `p#` on sym, rid the position - a rename moves
no data. The guide's list is pinned to the schema: each new name is declared in
src/etl/generated/plant_schema.json and no old name is.
"""

from __future__ import annotations

import json
import re
import shlex
import subprocess
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs.cli import app
from uqs.cli.data import hdb_check
from uqs.paths import UqsPaths

ROOT = Path(__file__).resolve().parents[3]
GUIDE = ROOT / "docs" / "guides" / "upgrading.md"
SCHEMA = json.loads((ROOT / "src" / "etl" / "generated" / "plant_schema.json").read_text())[
    "tables"
]

#: Every `uqs data alter` the guide prints, in its order: (table, flag, spec).
COMMANDS = (
    ("market_data", "--rename", "source:venue"),
    ("last_value", "--rename", "source:venue"),
    ("book_liquidity_1m", "--rename", "source:venue"),
    ("order_outcomes", "--rename", "source:oms"),
    ("client_flow", "--map", "side:buy=1,sell=-1"),
    ("duckdb_deals", "--map", "side:buy=1,sell=-1"),
    ("demo_deals", "--map", "side:buy=1,sell=-1"),
    ("trades_copy", "--map", "side:buy=1,sell=-1"),
    ("trades", "--rename", "trade_price:price"),
    ("crypto_trades", "--rename", "trade_price:price"),
    ("crypto_sim_fills", "--rename", "trade_price:price"),
    ("deal_positions", "--rename", "window:bar_start"),
    ("flow_segment", "--rename", "period:bar_start"),
    ("flow_segment_live", "--rename", "period:bar_start"),
    ("crypto_trades", "--rename", "exchange_fill_id:fill_id"),
    ("client_flow", "--rename", "trade_id:deal_id"),
    ("crypto_trades", "--rename", "fee_currency:fee_ccy"),
)

#: The old layout, as q builds it. argv[0] is the HDB root, then one spec per guide command:
#: "r:table:new:old" puts a renamed column back under its old name, "m:table:side:side" writes
#: side as `buy`/`sell` symbols.
BUILD = r"""
\l src/etl/plant_registry.q
\l src/etl/plant_tables.q
days:2026.01.01 2026.01.02;
specs:{`$":" vs x} each 1_.z.x;
/ a distinct value in every column, so a rename that mixed two columns up is seen
val:{[day;ch;ci] $[
    ch="s"; (`$"s",string ci),`$"t",string ci;
    ch=" "; ("xx",string ci;"yy",string ci);
    ch="p"; (`timestamp$day)+0D00:00:01*1 2+ci;
    ch="f"; 1.5 2.5+ci;
    ch="j"; 1 2+10*ci;
    ch$1 2]};
generic:{[t;day]
    m:meta .qetl.plant.shape t;
    flip (exec c from m)!val[day]'[exec t from m;til count m]};
/ market_data as a finished partition is: sorted by sym, venue, source_time, with its rid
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
/ the table in the new layout, then as the old release wrote it
new:{[t;day] $[t=`market_data; market day; generic[t;day]]};
kind:{[t] $[any `m=specs[;0] where t=specs[;1]; `m; `r]};
want:{[t;day] r:new[t;day]; $[kind[t]=`m; update side:(count r)#1 -1j from r; r]};
old:{[t;day]
    r:new[t;day];
    back:{[r;s]
        $[s[0]=`m; update side:(count r)#`buy`sell from r; (enlist[s 2]!enlist s 3) xcol r]};
    back/[r;specs where t=specs[;1]]};
"""

BUILD_RUN = r"""
root:hsym `$first .z.x;
put:{[d;name;data]
    t:.Q.en[root;data];
    if[name=`market_data; t:@[t;`sym;`p#]];
    (` sv .Q.par[root;d;name],`) set t};
{[t] {[t;d] put[d;t;old[t;d]]}[t] each days} each distinct specs[;1];
exit 0
"""

#: What q loads from the upgraded HDB: every table whole, under its new names, against the layout
#: the release leaves, and market_data's order.
READ_RUN = r"""
system"l ",first .z.x;
/ an enumerated column is read as its symbols
plain:{[x] $[(abs type x) within 20 76; value x; x]};
/ the columns of the stored table that differ from the layout the release leaves
unlike:{[t;d]
    e:want[t;d];
    g:(cols e)#?[t;enlist(=;`date;d);0b;()];
    c:cols e;
    c where not (plain each (flip g) c)~'(flip e) c};
{[t] {[t;d] -1 "VAL|",string[t],"|",string[d],"|",", " sv string unlike[t;d]}[t] each days}
    each distinct specs[;1];
{[d]
    t:?[`market_data;enlist(=;`date;d);0b;()];
    o:flip `sym`venue`source_time!(t`sym;t`venue;t`source_time);
    -1 "SORT|",string[o~`sym`venue`source_time xasc o],"|",string[(t`rid)~til count t],"|",
        string[attr t`sym],"|",string count t} each days;
exit 0
"""


def _specs() -> list[str]:
    """The builder's argv: kind:table:new:old. A map names `side` on both ends."""
    out = []
    for table, flag, spec in COMMANDS:
        if flag == "--map":
            out.append(f"m:{table}:side:side")
        else:
            old, new = spec.split(":")
            out.append(f"r:{table}:{new}:{old}")
    return out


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


def _report(result) -> dict:
    return json.loads(result.stdout[result.stdout.index("{") :])


def _documented() -> list[tuple[str, str, str]]:
    """(table, flag, spec) of every `uqs data alter` line in the guide, in its order."""
    lines = re.findall(r"^uqs (data alter .+)$", GUIDE.read_text(), flags=re.M)
    assert lines, "the guide prints no command"
    out = []
    for line in lines:
        argv = shlex.split(line)
        assert argv[:3] == ["data", "alter", "--table"] and argv[4:6] == ["--hdb", "$HDB"], line
        assert argv[8:] == ["--apply", "--yes"], line
        out.append((argv[3], argv[6], argv[7]))
    return out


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

#: The starter pack's own table, declared beside the plant's; nothing here uses it.
VENDORED = "quote:([] sym:`symbol$(); bid:`float$())\n"


def _files(hdb: Path, tables: set[str]) -> dict[str, bytes]:
    return {
        str(p.relative_to(hdb)): p.read_bytes()
        for p in sorted(hdb.rglob("*"))
        if p.is_file() and p.parent.name in tables
    }


@pytest.fixture
def runtime(tmp_path: Path, q_binary, kdbx, monkeypatch) -> UqsPaths:
    """A runtime whose HDB holds the old-layout partitions of every renamed table."""
    data = tmp_path / "data"
    (data / "hdb").mkdir(parents=True)
    _q(q_binary, BUILD + BUILD_RUN, str(data / "hdb"), *_specs(), tmp=tmp_path)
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


def test_the_guide_lists_exactly_the_renames_the_schema_made():
    assert tuple(_documented()) == COMMANDS
    for table, flag, spec in COMMANDS:
        columns = {c["name"]: c["type"] for c in SCHEMA[table]["columns"]}
        if flag == "--rename":
            old, new = spec.split(":")
            assert new in columns, (table, new, "the schema does not declare the new name")
            assert old not in columns, (table, old, "the schema still declares the old name")
        else:
            assert columns["side"] == "j", (table, "side is a long")


@pytest.mark.needs_kx_os
def test_the_guides_commands_take_an_old_hdb_to_the_new_schema(runtime, q_binary, tmp_path):
    hdb = runtime.hdb_dir
    tables = {t for t, _, _ in COMMANDS}

    # so the clean check below proves the commands did it: the old layout is a finding
    before = _report(_uqs("data", "check", "--json"))
    day = "2026.01.01"
    held = set(before["missing_columns"][day]) | {
        c["table"] for c in before["type_changes"] if c["partition"] == day
    }
    assert tables <= held, before

    for table, flag, spec in _documented():
        done = _uqs(
            "data", "alter", table, "--hdb", str(hdb), flag, spec, "--apply", "--yes", "--json"
        )  # fmt: skip
        assert done.exit_code == 0, (table, flag, spec, done.output[-800:])
        assert _report(done)["result"]["status"] == "applied", (table, spec, done.stdout)

    # What a check still reports is the plant's other tables, which this HDB never held: not a
    # column, a type, an order or an attribute of a renamed one.
    report = _report(_uqs("data", "check", "--json"))
    findings = {k: v for k, v in report.items() if k in FINDINGS and v}
    assert set(findings) == {"missing_tables"}, findings
    assert {t for held in report["missing_tables"].values() for t in held}.isdisjoint(tables)

    # Applying it fills those tables and rewrites none of the renamed ones: the files are untouched.
    files = _files(hdb, tables)
    applied = _uqs("data", "check", "--apply", "--yes", "--json")
    assert applied.exit_code == 0 and _report(applied)["ok"] is True, applied.stdout
    assert _files(hdb, tables) == files, "no partition of a renamed table was rewritten"

    out = _q(q_binary, BUILD + READ_RUN, str(hdb), *_specs(), tmp=tmp_path)
    values = [line.split("|") for line in out.splitlines() if line.startswith("VAL|")]
    assert {v[1] for v in values} == tables
    assert all(v[3] == "" for v in values), values  # the columns that differ
    sorted_rows = [row.split("|")[1:] for row in out.splitlines() if row.startswith("SORT|")]
    # per day: sorted by sym, venue, source_time; rid still the position; p# on sym; no row lost
    assert sorted_rows == [["1", "1", "p", "30"]] * 2, sorted_rows
