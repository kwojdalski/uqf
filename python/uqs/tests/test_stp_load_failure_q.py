"""What `uqs start` prints when stp1 fails while it loads: the reason, on both engines.

TorQ's stp1 answers a bad exit through a logger that exits, so on KDB-X the line saying why was
under 660 of "Bad exit!" (scripts/torqcode/segmentedtickerplant/exit.q). stp1 is started here as
torq.sh starts it - its composed `load` column and the stack's own environment - and read as
`uqs start` reads it."""

from __future__ import annotations

import os
import random
import socket
import string
import subprocess
from dataclasses import replace
from pathlib import Path

import pytest

from uqs import paths as stack_paths
from uqs.stack import start_check
from uqs.stack.env import build_env
from uqs.stack.procs import effective_process_rows

REPO = Path(stack_paths.__file__).resolve().parents[4]
SCHEMA = "executions:([] time:`timestamp$(); sym:`symbol$(); fill_id:{})\n"

#: An older release's open log: a row of `executions` whose fill_id was a symbol. The day before
#: and after too, so midnight in the plant's zone is not a flake.
OLD_LOG = """
{[root;d]
    dir:` sv root,`$"stp1_",string d;
    f:` sv dir,`stp1_executions; f set (); h:hopen f;
    h enlist (`upd;`executions;(enlist .z.p;enlist `EURUSD;enlist `f1)); hclose h;
    (` sv dir,`stpmeta) set ([] seq:enlist 1i; logname:enlist f; tbls:enlist enlist `executions;
        schema:enlist enlist[`executions]!enlist ([] time:`timestamp$(); sym:`$(); fill_id:`$()));
    }[hsym `$.z.x 0] each .z.d+-1 0 1;
exit 0
""".replace("\n    ", " ").replace("\n{", "{")


def free_port() -> int:
    """A port nothing listens on, never an ephemeral one: an outgoing connection of any process may
    take one of those before q binds it. Nor one with a /tmp/kx.<port> a killed q left behind,
    beside which PeachQ refuses to listen."""
    for port in random.sample(range(20000, 32000), 100):
        if Path(f"/tmp/kx.{port}").exists():
            continue
        with socket.socket() as s:
            try:
                s.bind(("", port))
            except OSError:
                continue
            return port
    raise AssertionError("100 ports between 20000 and 31999 are all taken")


@pytest.fixture(params=["kdbx", "peachq"])
def q(request) -> Path:
    return Path(request.getfixturevalue(request.param))


@pytest.mark.parametrize("failure", ["old log", "no schema"])
def test_the_reason_a_tickerplant_did_not_start_is_in_the_lines_uqs_start_prints(
    q, failure, tmp_path
):
    paths = replace(stack_paths.paths_for_root(REPO, "uqf"), torqdata=tmp_path)
    port = str(free_port())
    env = {**os.environ, **build_env(paths, int(port)), "QCMD": str(q)}
    for made in (paths.log_dir, tmp_path / "tplogs", tmp_path / "hdb"):
        made.mkdir(parents=True, exist_ok=True)
    schema = tmp_path / "schema.q"
    if failure == "old log":
        schema.write_text(SCHEMA.format("()"))
        script = tmp_path / "old_log.q"
        script.write_text(OLD_LOG)
        subprocess.run([q, script, tmp_path / "tplogs", "-q"], env=env, check=True, timeout=60,
                       stdin=subprocess.DEVNULL)  # fmt: skip
    rows = {r["procname"]: r for r in effective_process_rows(paths)}
    load = string.Template(rows["stp1"]["load"]).substitute(env).split()
    procfile = tmp_path / "process.csv"
    procfile.write_text(
        "host,port,proctype,procname,U,localtime,g,T,w,load,startwithall,extras,qcmd\n"
        f"localhost,{port},segmentedtickerplant,stp1,,1,0,,,,1,,q\n"
    )
    ran = subprocess.run(
        [q, f"{env['TORQHOME']}/torq.q", "-stackid", port, "-proctype", "segmentedtickerplant",
         "-procname", "stp1", "-localtime", "1", "-g", "0", "-load", *load,
         "-schemafile", schema, "-tplogdir", tmp_path / "tplogs", "-procfile", procfile],
        env=env, cwd=REPO, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120,
        check=False,
    )  # fmt: skip
    assert ran.returncode, ran.stdout[-2000:]
    log, tail = start_check.log_tail(paths, "stp1")
    assert log == paths.torq_log("stp1", "err")
    said = "\n".join(tail)
    why = "fill_id is a symbol in the log, now a string" if failure == "old log" else str(schema)
    assert why in said, said
    assert "Bad exit!" not in log.read_text(), "the plant did not log its way back into itself"
