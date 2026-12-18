"""`uqs data alter --map`: a symbol column's values replaced by longs (#3088).

The same real-q setup as test_hdb_alter_cli.py, without its attachment cases: an HDB
of three date partitions holding `deals` with a symbol `side`, run through the CLI.
KDB-X only, like the other alter cases.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.cli.common.shared import app

BUILD_Q = r"""
r:hsym `$getenv`HDB;
put:{[r;d;x] (` sv r,(`$string d),`deals,`) set .Q.en[r] x};
rows:([] time:0D01 0D02 0D03; sym:`EURUSD`GBPUSD`EURUSD; side:`buy`sell`buy; n:1 2 3j);
{[r;d;rows] put[r;d;update time:d+time from rows]}[r;;rows] each 2026.01.01+til 3;
if[count getenv`BAD;
    put[r;2026.01.03;([] time:enlist 2026.01.03D01; sym:enlist `EURUSD;
        side:enlist `hold; n:enlist 1j)]];
exit 0
"""

MAP = "side:buy=1,sell=-1"


@pytest.fixture
def build(q_binary, tmp_path):
    q, env = q_binary
    hdb = tmp_path / "hdb"

    def make(bad: bool = False) -> Path:
        script = tmp_path / "build.q"
        script.write_text(BUILD_Q)
        run_env = {**env, "HDB": str(hdb), "BAD": "1" if bad else ""}
        subprocess.run([q, str(script), "-q"], env=run_env, stdin=subprocess.DEVNULL,
                       capture_output=True, check=True, timeout=60)  # fmt: skip
        return hdb

    return make, q, env


def alter(hdb: Path, *argv: str):
    return CliRunner().invoke(
        app, ["data", "alter", "--table", "deals", "--hdb", str(hdb), *argv], env={"COLUMNS": "300"}
    )


def read_side(q: str, env: dict, hdb: Path, day: str) -> str:
    """The column as q reads it, one text line: its type, then its values."""
    script = hdb.parent / "read.q"
    script.write_text(
        f'sym:get hsym `$"{hdb}/sym"; v:get hsym `$"{hdb}/{day}/deals/side";\n'
        '-1 string[type v]," ",.Q.s1 $[type[v]>19h; sym `long$v; v]; exit 0\n'
    )
    out = subprocess.run([q, str(script), "-q"], env=env, stdin=subprocess.DEVNULL,
                         capture_output=True, text=True, timeout=60)  # fmt: skip
    return (out.stdout + out.stderr).strip()


@pytest.mark.needs_kx_os
def test_a_symbol_column_becomes_longs_and_the_undo_gives_the_symbols_back(build):
    make, q, env = build
    hdb = make()
    assert read_side(q, env, hdb, "2026.01.02") == "20 `buy`sell`buy"
    dry = alter(hdb, "--map", MAP)
    assert dry.exit_code == 0 and "dry run: nothing was changed" in dry.output, dry.output
    assert read_side(q, env, hdb, "2026.01.02") == "20 `buy`sell`buy", "a dry run writes nothing"
    done = alter(hdb, "--map", MAP, "--apply", "--yes", "--json")
    assert done.exit_code == 0, done.output
    for day in ("2026.01.01", "2026.01.02", "2026.01.03"):
        assert read_side(q, env, hdb, day) == "7 1 -1 1", day
    journal = json.loads(done.stdout)["plan"]["journal"]
    undone = alter(hdb, "--undo", journal, "--apply", "--yes")
    assert undone.exit_code == 0, undone.output
    for day in ("2026.01.01", "2026.01.02", "2026.01.03"):
        assert read_side(q, env, hdb, day) == "20 `buy`sell`buy", day


@pytest.mark.needs_kx_os
def test_a_value_the_map_does_not_name_refuses_the_run_before_any_write(build):
    make, q, env = build
    hdb = make(bad=True)
    refused = alter(hdb, "--map", MAP, "--apply", "--yes", "--json")
    assert refused.exit_code == 1, refused.output
    assert "hold in 2026.01.03" in json.loads(refused.stdout)["error"]
    assert "the map does not name" in json.loads(refused.stdout)["error"]
    assert read_side(q, env, hdb, "2026.01.01") == "20 `buy`sell`buy", "no partition was written"


@pytest.mark.needs_kx_os
def test_a_map_that_is_not_one_to_one_is_refused(build):
    make, _, _ = build
    hdb = make()
    refused = alter(hdb, "--map", "side:buy=1,sell=1")
    assert refused.exit_code == 1
    assert "one-to-one" in refused.output


@pytest.mark.needs_kx_os
def test_a_map_works_on_a_symbol_column_only(build):
    make, _, _ = build
    hdb = make()
    refused = alter(hdb, "--map", "n:1=2")
    assert refused.exit_code == 1
    assert "a map works on a symbol column" in refused.output
