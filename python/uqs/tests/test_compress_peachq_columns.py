"""Compressing nested columns PeachQ wrote, on either q.

PeachQ types a plain nested column of one simple type 78h to 97h, in the file, so KDB-X reads
the same from an HDB PeachQ wrote. TorQ's .cmp swaps such a column's file and not its hash
file, after which nothing reads it; `--offline` converts it."""

from __future__ import annotations

import os
import subprocess
from datetime import date
from pathlib import Path

import pytest

from uqs.paths import UqsPaths
from uqs.stack import hdb_compress_offline as engine

ROOT = Path(__file__).resolve().parents[3]
NESTED = ("text", "ladder", "longs", "empties", "mixed")

#: `rows`: the table; written by PeachQ, and compared with by whichever q reads it.
ROWS = """
rows:([] text:string til 500; ladder:{(x;x+1)*1.5} each til 500; longs:{x+0 1 2} each til 500;
    empties:500#enlist 0#0f; mixed:500#(1;"ab";`c); px:500#1.5);
"""
WRITE = (
    ROWS
    + """
{(` sv (hsym `$.z.x 0;`$string x;`deal;`)) set rows} each 2026.11.17 2026.11.18; exit 0
"""
)
#: Every column reads back as `rows`, and how many are compressed.
CHECK = (
    ROWS
    + """
dir:.z.x[0],"/2026.11.17/deal/"; f:{hsym `$dir,string x};
bad:c where not {@[{(get f x)~rows x};x;0b]} each c:cols rows;
-1 "BAD|",(" " sv string bad),"|",string sum {0<count -21!f x} each c; exit 0
"""
)
#: The managed run: the vendored .cmp, behind uqf's wrapper.
MANAGED = """
.lg.o:{[a;b]}; .lg.e:.lg.o; .proc.getconfigfile:{enlist `:none.csv};
system "l lib/torq/code/common/compress.q"; system "l scripts/processes/torq_compress.q";
root:hsym `$.z.x 0; cfg:hsym `$.z.x 1;
cfg 0: ("table,minage,column,calgo,cblocksize,clevel";"default,0,default,2,17,6");
r:@[{.qtorq.compress.apply[root;x;0W]};cfg;{-1 "ERR|",x; exit 1}];
-1 "DONE|",(" " sv string asc distinct r`column); exit 0
"""


def run(binary: Path, tmp: Path, text: str, *words: str) -> str:
    script = tmp / "script.q"
    script.write_text(text)
    done = subprocess.run(
        [str(binary), str(script), *words, "-q"], cwd=ROOT, env=os.environ.copy(), text=True,
        stdin=subprocess.DEVNULL, capture_output=True, timeout=120, check=False,
    )  # fmt: skip
    return done.stdout + done.stderr


@pytest.fixture(params=["kdbx", "peachq"])
def q(request, monkeypatch) -> Path:
    binary = Path(request.getfixturevalue(request.param))
    monkeypatch.setenv("QCMD", str(binary))
    return binary


@pytest.fixture
def hdb(peachq, tmp_path) -> Path:
    root = tmp_path / "hdb"
    said = run(Path(peachq), tmp_path, WRITE, str(root))
    assert (root / "2026.11.18" / "deal" / "ladder#").exists(), said
    return root


def test_the_managed_run_leaves_a_column_peachq_wrote_readable(q, hdb, tmp_path):
    said = run(q, tmp_path, MANAGED, str(hdb), str(tmp_path / "cfg.csv"))
    assert "DONE|mixed px" in said, said
    assert "BAD||2" in run(q, tmp_path, CHECK, str(hdb))


def test_offline_compresses_every_nested_column_peachq_wrote(q, hdb, tmp_path):
    """Only strings were taken for a mapped nested column when the copy was checked: a
    ladder failed the run, "the copy's type is 77 not 86", and every rerun of it."""
    (tmp_path / "scratch").mkdir()
    paths = UqsPaths(
        repo_root=ROOT, torqhome=ROOT / "lib" / "torq",
        torqapphome=ROOT / "lib" / "torq-finance-starter-pack", torqdata=tmp_path / "output",
        scripts_dir=ROOT / "scripts", orchestrator_dir=ROOT / "python" / "uqs", runtime="uqf",
    )  # fmt: skip
    day = date(2026, 11, 17)
    res = engine.apply(paths, engine.Request(
        root=hdb, tables=("deal",), first=day, last=day, tmp_dir=tmp_path / "scratch"
    ))  # fmt: skip
    assert res["state"] == "completed", res
    assert {r["column"] for r in res["rows"] if r["state"] == "converted"} == {*NESTED, "px"}
    assert "BAD||6" in run(q, tmp_path, CHECK, str(hdb))
