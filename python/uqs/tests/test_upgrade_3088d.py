"""The upgrade notes' commands, run (#3088: SP1, SP4, SP9).

docs/guides/upgrading.md gives, per table, the `uqs data alter` commands an existing
HDB needs. This builds an HDB in the OLD layout - the plant's schema with `trade_price`,
`fee_currency` and a symbol `side` - runs every command the page prints, and then holds
the result to the new schema: the columns and their types as src/etl/generated/
plant_schema.json declares them, and `uqs data check` finding nothing to change.
KDB-X only, like the other alter cases.
"""

from __future__ import annotations

import json
import re
import shlex
import subprocess
from pathlib import Path

from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.cli.common.shared import app

ROOT = Path(__file__).resolve().parents[3]
PAGE = ROOT / "docs" / "guides" / "upgrading.md"
SCHEMA = json.loads((ROOT / "src" / "etl" / "generated" / "plant_schema.json").read_text())[
    "tables"
]

#: What each table's stored columns were called, and typed, before the release.
OLD_NAMES = {"trade_price": "price", "fee_currency": "fee_ccy"}
TABLES = (
    "trades", "crypto_trades", "crypto_sim_fills",
    "client_flow", "duckdb_deals", "demo_deals", "trades_copy",
)  # fmt: skip
SYMBOL_SIDE = {"client_flow", "duckdb_deals", "demo_deals", "trades_copy"}

#: One synthetic value per q type letter, two rows.
VALUES = {"p": "d+0D01 0D02", "s": "`a`b", "j": "1 2j", "f": "1.5 2.5", " ": '("xx";"yy")'}


def old_columns(table: str) -> list[tuple[str, str]]:
    """The table as an HDB written before the release holds it."""
    cols = []
    for c in SCHEMA[table]["columns"]:
        name = next(
            (old for old, new in OLD_NAMES.items() if new == c["name"] and (table, old) in OLD_HAS),
            c["name"],
        )
        cols.append((name, "s" if c["name"] == "side" and table in SYMBOL_SIDE else c["type"]))
    return cols


#: The tables that spelled these columns the old way.
OLD_HAS = {("trades", "trade_price"), ("crypto_trades", "trade_price"),
           ("crypto_sim_fills", "trade_price"), ("crypto_trades", "fee_currency")}  # fmt: skip


def q_row(name: str, typ: str) -> str:
    if name == "side":
        return "`buy`sell" if typ == "s" else "1 -1j"
    return VALUES[typ]


def build_script(hdb: Path) -> str:
    """q that writes every table as two date partitions, enumerated against one sym file."""
    lines = [f'r:hsym `$"{hdb}";', "put:{[d;t;x] (` sv r,(`$string d),t,`) set .Q.en[r] x};"]
    for t in TABLES:
        cols = "; ".join(f"{n}:{q_row(n, ty)}" for n, ty in old_columns(t))
        lines.append(f"{{[d] put[d;`{t};([] {cols})]}} each 2026.01.01 2026.01.02;")
    return "\n".join([*lines, "exit 0", ""])


def commands() -> list[list[str]]:
    """Every `uqs data alter ...` line the upgrade page prints, as an argv."""
    lines = re.findall(r"^uqs (data alter .*)$", PAGE.read_text(), flags=re.M)
    assert lines, "the upgrade page prints no command"
    return [shlex.split(line) for line in lines]


def run(argv: list[str]):
    return CliRunner().invoke(app, argv, env={"COLUMNS": "300"})


def test_the_documented_commands_take_an_old_hdb_to_the_new_schema(q_binary, tmp_path):
    q, env = q_binary
    hdb = tmp_path / "hdb"
    script = tmp_path / "old_layout.q"
    script.write_text(build_script(hdb))
    subprocess.run([q, str(script), "-q"], env=env, stdin=subprocess.DEVNULL,
                   capture_output=True, check=True, timeout=120)  # fmt: skip
    for argv in commands():
        argv = [str(hdb) if a == "/path/to/hdb" else a for a in argv]
        done = run([*argv, "--json"])
        assert done.exit_code == 0, (argv, done.output)
        assert json.loads(done.stdout)["result"]["status"] == "applied", argv
    for t in TABLES:
        want = [(c["name"], c["type"]) for c in SCHEMA[t]["columns"]]
        planned = run(
            [
                "data",
                "alter",
                t,
                "--hdb",
                str(hdb),
                "--reorder",
                ",".join(n for n, _ in want),
                "--json",
            ]
        )
        shape = json.loads(planned.stdout)["plan"]["source"]
        assert shape["cols"] == [n for n, _ in want], t
        assert shape["types"] == "".join("*" if ty == " " else ty for _, ty in want), t
        checked = run(["data", "check", "--hdb", str(hdb), "--table", t, "--json"])
        assert checked.exit_code == 0, (t, checked.output)
        assert json.loads(checked.stdout)["plan"]["partitions_touched"] == [], t
