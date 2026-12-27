"""`uqs data replay` empties the tables its log holds, and no other: over a scratch HDB,
with the vendored tickerlogreplay.q itself run on the flags the plan builds. Under TorQ's
own default it deletes the day's whole partition, backfilled tables included."""

from __future__ import annotations

import dataclasses
import hashlib
import json
import os
import shutil
import socket
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest
from plain_cli import PlainRunner

from uqs import cli
from uqs.interpreter import q_interpreter
from uqs.paths import UqsError, UqsUsageError, default_paths, repo_root
from uqs.stack import (
    attach_state,
    hdb_settle,
    rehearsal_outcome,
    replay,
    replay_claims,
    replay_hold,
    replay_refills,
    replay_schema,
    replay_tables,
    runs,
    runtime,
)
from uqs.stack.fence_load import SYM_CHECK
from uqs.stack.procs import VENDORED_LOAD_OVERLAY

runner = PlainRunner()
ROOT = repo_root()
DAY = "2026.12.02"
pytestmark = pytest.mark.skipif(q_interpreter() is None, reason="no q interpreter")

SCHEMA = """
quote:([]time:`timestamp$();sym:`g#`symbol$();bid:`float$());
trade:([]time:`timestamp$();sym:`g#`symbol$();price:`float$());
fx_markout:([]time:`timestamp$();sym:`g#`symbol$();pnl:`float$());
"""

#: A day's logs as stp1 writes them - one file a table, a second one of quote after a
#: roll, an empty one for the plant's table nothing published - and an HDB that holds the
#: day before and that day, with a table the plant does not know.
SETUP_Q = r"""
rows:{[n;d] ([]time:d+0D00:01*til n;sym:n#`EURUSD;x:n?100f)};
put:{[h;d;t;n;c] (` sv h,(`$string d),t,`) set .Q.en[h] (`time`sym,c) xcol rows[n;d]};
h:hsym `$.z.x 0; l:hsym `$.z.x 1;
{[h;d] put[h;d;`quote;30;`bid]; put[h;d;`trade;30;`price]; put[h;d;`fx_markout;5;`pnl];
  put[h;d;`my_backfilled;7;`v]}[h] each 2026.12.01 2026.12.02;
f:{[l;t;s;m] p:` sv l,`$"stp1_",string[t],"_20261202",s; p set (); o:hopen p;
  {[o;t;x] o enlist (`upd;t;x)}[o;t] each m; hclose o; p};
m:{[n] value flip rows[n;2026.12.02]};
p:(f[l;`quote;"000000";(m 4;m 3)];f[l;`quote;"120000";enlist m 2];f[l;`trade;"000000";(m 5;m 1)];
  f[l;`fx_markout;"000000";enlist 0#/:m 1]);
t:`quote`quote`trade`fx_markout; system "l ",.z.x 2;
(` sv l,`stpmeta) set ([] seq:0 1 0 0i; logname:p; tbls:enlist each t;
  schema:{(enlist x)!enlist 0#value x} each t);
exit 0
"""

#: torq.q's part of tpreplay1, then the overlay and the vendored script: the switches are
#: read as .proc does, and UQS_FAIL throws at one step of the replay.
TPREPLAY_Q = r"""
opts:.Q.opt .z.x;
.lg.o:{[a;b] -1 "INF ",string[a]," ",b;}; .lg.w:.lg.o; .lg.e:{[a;b] -1 "ERR ",string[a]," ",b;};
.err.exitifnull:{}; .err.ex:{[a;b;c] -1 "EX ",b; exit c};
.proc.params:()!(); .proc.supports:{0b}; .gc.run:{};
.proc.getconfigfile:{enlist hsym `$"scripts/torqconfig/sort.csv"}; .dotz.set:{x set y};
.save.manipulate:{[t;x] x};
system "l lib/torq/code/common/os.q"; system "d .";
system "l lib/torq/code/common/dbwriteutils.q"; system "d .";
.save.manipulate:{[t;x] x};
system "l scripts/processes/uqs_replay_clean.q";
{[o;k] (`$k) set $[k like "*tablelist"; `$o `$k; `$first o `$k]}[opts] each string key opts;
{system "l ",ssr[ssr[x;"${UQF_ROOT}/";""];"${UQF_SCRIPTS}";"scripts"]} each OVERLAY;
fail:getenv `UQS_FAIL; n:0;
if[fail~"delete"; .t.d:.os.deldir; .os.deldir:{[x] n+:1; if[n>1; '"injected"]; .t.d x}];
if[fail~"rm"; .os.uqs_deldir:{'"injected"}];
if[fail~"save"; .gc.run:{'"injected"}];
if[fail~"sort"; .sort.sorttab:{[x] '"injected"}];
@[system;"l lib/torq/code/processes/tickerlogreplay.q";{-1 "DIED ",x; exit 9}];
exit 0
"""


#: the sym file's check and what it needs, as tpreplay1 loads them once its switches are read
TPREPLAY_Q = TPREPLAY_Q.replace("OVERLAY;", "(" + ";".join(f'"{f}"' for f in SYM_CHECK) + ");")


def _q(script: Path, *words: str, **env: str) -> subprocess.CompletedProcess[str]:
    import os

    return subprocess.run(
        [str(q_interpreter()), str(script), *words, "-q"],
        cwd=ROOT, env={**os.environ, **env}, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=120,
    )  # fmt: skip


@pytest.fixture
def day(tmp_path):
    """The scratch HDB, the day's log and the runtime's paths over them."""
    hdb, logs = tmp_path / "data" / "hdb", tmp_path / f"stp1_{DAY}"
    hdb.mkdir(parents=True)
    logs.mkdir()
    schema = tmp_path / "database.q"
    schema.write_text(SCHEMA)
    setup = tmp_path / "setup.q"
    setup.write_text(SETUP_Q)
    done = _q(setup, str(hdb), str(logs), str(schema))
    assert (hdb / DAY / "quote" / ".d").exists(), done.stdout + done.stderr
    (tmp_path / "tpreplay1.q").write_text(TPREPLAY_Q)
    paths = dataclasses.replace(default_paths(), torqdata=tmp_path / "data")
    plan = replay.ReplayPlan(logs, hdb, schema, 24100, (), None)
    return SimpleNamespace(tmp=tmp_path, hdb=hdb, logs=logs, schema=schema, paths=paths, plan=plan)


def _settle(day, *tables: str, **kw):
    return replay_tables.settle(day.paths, dataclasses.replace(day.plan, tables=tables), **kw)


def _segmented(day, *, relative: bool = False) -> dict[str, Path]:
    """The scratch HDB moved into three segments, each day where q puts it; the segments, by
    what they are to DAY: the `aim` a replay writes into, and an `other`."""
    segs = [day.hdb.parent / "disk" / f"s{i}" for i in range(3)]
    for seg in segs:
        seg.mkdir(parents=True)
    names = [f"../disk/{s.name}" if relative else str(s) for s in segs]
    (day.hdb / "par.txt").write_text("".join(f"{n}\n" for n in names))
    ask = day.tmp / "par.q"
    ask.write_text('system "cd ",.z.x 0; {-1 string .Q.par[hsym `$.z.x 0;"D"$x;`t]} each 1_.z.x;')
    days = sorted(d.name for d in day.hdb.glob("2*"))
    said = _q(ask, str(day.hdb), *days).stdout.split()
    at = {
        d: next(s for s in segs if s.name == line.split("/")[-3])
        for d, line in zip(days, said, strict=True)
    }
    for d in days:
        (day.hdb / d).rename(at[d] / d)
    return {"aim": at[DAY], "other": next(s for s in segs if s != at[DAY])}


def _tpreplay1(day, flags: list[str], **env: str) -> str:
    done = _q(day.tmp / "tpreplay1.q", *flags, **env)
    return done.stdout + done.stderr


def _bytes(root: Path, but: tuple[str, ...] = ()) -> dict[str, str]:
    """The digest of every file under `root`, leaving out the DAY's tables in `but`."""
    out = {}
    for f in sorted(root.rglob("*")):
        at = f.relative_to(root)
        if f.is_file() and not (at.parts[0] == DAY and at.parts[1] in but) and at.name != "sym":
            out[str(at)] = hashlib.md5(f.read_bytes()).hexdigest()
    return out


def _count(day, table: str, root: Path | None = None) -> int:
    ask = day.tmp / "count.q"
    ask.write_text("-1 string count get hsym `$.z.x 0; exit 0;")
    return int(_q(ask, f"{root or day.hdb}/{DAY}/{table}/").stdout.strip())


def test_a_whole_log_replay_touches_only_the_tables_the_log_has_rows_of(day):
    """HIGH: without --table TorQ deleted the day's whole partition: my_backfilled was gone
    and fx_markout, which the plant knows and logged nothing for, was emptied."""
    before = _bytes(day.hdb, but=("quote", "trade"))
    plan = _settle(day)
    assert (plan.tables, plan.day) == (("quote", "trade"), DAY)
    said = _tpreplay1(day, plan.flags())
    assert "replay complete" in said, said
    assert (_count(day, "quote"), _count(day, "trade")) == (9, 6)
    assert _bytes(day.hdb, but=("quote", "trade")) == before


@pytest.mark.parametrize("step", ["delete", "save", "sort"])
def test_a_replay_that_dies_leaves_every_other_table_as_it_was(day, step):
    before = _bytes(day.hdb, but=("quote", "trade"))
    said = _tpreplay1(day, _settle(day).flags(), UQS_FAIL=step)
    assert "injected" in said and "replay complete" not in said, said
    assert _bytes(day.hdb, but=("quote", "trade")) == before
    said = _tpreplay1(day, _settle(day).flags())  # and it can be run again as it is
    assert "replay complete" in said, said
    assert (_count(day, "quote"), _count(day, "trade")) == (9, 6)


def test_a_replay_into_an_hdb_whose_sym_file_is_gone_deletes_and_writes_nothing(day):
    """tickerlogreplay.q made a new sym file from the day's rows, by which every other
    partition read as other symbols. The way out it names, followed, ends in right data."""
    sym = (day.hdb / "sym").read_bytes()
    before = _bytes(day.hdb)
    (day.hdb / "sym").unlink()
    said = _tpreplay1(day, _settle(day).flags())
    assert "replay complete" not in said and "ERR init not started" in said, said
    assert "Put the HDB's own sym file back from a backup" in said
    assert not (day.hdb / "sym").exists()
    (day.hdb / "sym").write_bytes(sym)
    assert _bytes(day.hdb) == before
    assert "replay complete" in _tpreplay1(day, _settle(day).flags())
    assert (_count(day, "quote"), _count(day, "trade")) == (9, 6)
    size = len((day.hdb / "sym").read_bytes())
    assert (day.hdb.parent / "hdb.write.size").read_text().strip() == str(size)


def test_a_day_that_lacks_a_replayed_table_is_replayed(day):
    """The day holds only what a backfill wrote: cleanhdb's `rm -r` of the missing quote
    ended the replay, having deleted the tables before it."""
    shutil.rmtree(day.hdb / DAY / "quote")
    before = _bytes(day.hdb, but=("quote", "trade"))
    said = _tpreplay1(day, _settle(day).flags())
    assert "replay complete" in said, said
    assert (_count(day, "quote"), _count(day, "trade")) == (9, 6)
    assert _bytes(day.hdb, but=("quote", "trade")) == before
    assert VENDORED_LOAD_OVERLAY["tpreplay1"][0][0].endswith("/uqs_replay_clean.q")


def test_what_a_killed_write_left_of_the_day_is_set_aside_by_its_replay(day):
    """uqf's writer, killed in a swap, leaves the day's retired copy in staging: beside the
    replayed table it is a second one, and every later write of the date was refused."""
    staging = day.hdb.parent / f"{day.hdb.name}.staging"
    for side, table in (("old", "quote"), ("new", "quote"), ("old", "my_backfilled")):
        shutil.copytree(day.hdb / DAY / table, staging / side / DAY / table)
    left = _bytes(staging / "old" / DAY / "quote")
    before = _bytes(day.hdb, but=("quote", "trade"))
    said = _tpreplay1(day, _settle(day).flags())
    assert "replay complete" in said and "set aside what a killed write left" in said, said
    assert _count(day, "quote") == 9
    assert not (staging / "old" / DAY / "quote").exists()
    assert not (staging / "new" / DAY / "quote").exists()
    (kept,) = (staging / "quarantine" / DAY).iterdir()
    assert _bytes(kept) == left, "the retired copy is kept, whole"
    assert (staging / "old" / DAY / "my_backfilled").exists(), "a table not replayed is not touched"
    assert _bytes(day.hdb, but=("quote", "trade")) == before


def test_a_day_the_hdb_lacks_gets_every_table_of_the_schema(day):
    """Nothing is there to lose, and a partition short of a table fails every query over it."""
    shutil.rmtree(day.hdb / DAY)
    before = _bytes(day.hdb)
    plan = _settle(day)
    assert "-.replay.tablelist" not in plan.flags() and not plan.day_in_hdb
    assert "replay complete" in _tpreplay1(day, plan.flags())
    assert (_count(day, "quote"), _count(day, "fx_markout")) == (9, 0)
    after = _bytes(day.hdb)
    assert {k: after[k] for k in before} == before
    (day.hdb / DAY).rename(day.tmp / "segment")  # a segment of a par.txt root holds the day too
    (day.tmp / "seg" / DAY).mkdir(parents=True)
    (day.hdb / "par.txt").write_text(f"{day.tmp / 'seg'}\n")
    assert _settle(day).day_in_hdb


@pytest.mark.parametrize("relative", [False, True])
def test_a_segmented_hdb_is_replayed_inside_its_own_segment(day, relative):
    """KDB-X's .Q.par names a relative segment against the working directory, TorQ's own: the
    day kept its old rows and the log's were written beside the HDB."""
    seg = _segmented(day, relative=relative)
    others = _bytes(day.hdb.parent, but=())
    run = day.tmp / "run"  # tpreplay1's working directory, where ../disk is not the HDB's
    run.mkdir()
    for name in ("lib", "scripts", "src"):
        (run / name).symlink_to(ROOT / name)
    plan = _settle(day)
    done = subprocess.run(
        [str(q_interpreter()), str(day.tmp / "tpreplay1.q"), *plan.flags(), "-q"],
        cwd=run, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120,
    )  # fmt: skip
    assert "replay complete" in done.stdout, done.stdout + done.stderr
    rows = {t: _count(day, t, seg["aim"]) for t in ("quote", "trade", "my_backfilled")}
    assert rows == {"quote": 9, "trade": 6, "my_backfilled": 7}
    assert not (day.tmp / "disk").exists(), "nothing is written outside the HDB"
    new = {k for k in _bytes(day.hdb.parent) if k not in others} - {"hdb.write.size"}
    assert {k.split("/")[1] for k in new} <= {seg["aim"].name}


def test_a_day_held_by_another_segment_than_q_writes_it_into_is_refused(day):
    """A segment added to par.txt reassigns the days: the replay wrote the day a second time,
    beside the old one, and a table only the old one has failed every query."""
    seg = _segmented(day)
    (seg["aim"] / DAY).rename(seg["other"] / DAY)
    before = _bytes(day.hdb.parent)
    with pytest.raises(UqsError) as said:
        _settle(day)
    assert f"move {(seg['other'] / DAY).resolve()} to {(seg['aim'] / DAY).resolve()}" in str(
        said.value
    )
    assert _bytes(day.hdb.parent) == before
    (seg["other"] / DAY).rename(seg["aim"] / DAY)  # the way out it names
    assert _settle(day).day_in_hdb


def test_a_day_in_two_segments_is_replayed_only_where_the_other_copy_is_empty(day):
    seg = _segmented(day)
    shutil.copytree(seg["aim"] / DAY, seg["other"] / DAY)
    empty = day.tmp / "empty.q"
    empty.write_text("p:hsym `$.z.x 0; p set 0#get p; exit 0;")
    _q(empty, f"{seg['other']}/{DAY}/trade/")
    with pytest.raises(UqsError, match=r"in two segments .*: the rows of quote in .* would stay"):
        _settle(day)
    assert _settle(day, "trade").tables == ("trade",)


def test_a_blank_line_of_par_txt_that_takes_the_day_is_refused(day):
    """q reads a line of spaces as a segment: KDB-X would write the day at the root of the
    filesystem, PeachQ into the HDB's own root."""
    seg = _segmented(day)
    par = day.hdb / "par.txt"
    par.write_text(par.read_text().replace(str(seg["aim"]), "  "))
    with pytest.raises(UqsError, match="holds a blank line, which q counts as a segment"):
        _settle(day)


def test_a_segment_whose_name_is_not_utf8_is_still_the_one_it_names(day):
    seg = _segmented(day)
    par = day.hdb / "par.txt"
    named = b"/nowhere/caf\xe9"
    par.write_bytes(par.read_bytes().replace(str(seg["aim"]).encode(), named))
    (seg["aim"] / DAY).rename(seg["other"] / DAY)
    with pytest.raises(UqsError, match="move .* to /nowhere/caf\ufffd/2026.12.02"):
        _settle(day)


@pytest.mark.parametrize(
    ("tables", "said"),
    [
        (("quote", "quotte"), r"has no table quotte \(it lists: fx_markout, quote, trade\)"),
        (("quote", "all"), "has no table all"),
        (("quote", "my_backfilled"), "has no table my_backfilled"),
        (("quote", "fx_markout"), "holds no row of fx_markout, so replaying it would only empty"),
    ],
)
def test_a_name_the_log_does_not_hold_is_refused(day, tables, said):
    """HIGH: `--table quote --table quotte` deleted quote's partition, then died on quotte."""
    with pytest.raises(UqsUsageError, match=said):
        _settle(day, *tables)


@pytest.mark.parametrize("apply", [[], ["--apply", "--yes"]])
def test_the_command_refuses_a_misspelt_table_before_it_starts(day, monkeypatch, apply):
    def explode(*a, **k):
        raise AssertionError("the replay was started")

    monkeypatch.setattr(replay, "start", explode)
    argv = ["data", "replay", "--base-port", "24100", "--tplogdir", str(day.logs),
            "--hdb", str(day.hdb), "--schema-file", str(day.schema), "--table", "quote",
            "--json", *apply]  # fmt: skip
    bad = [*argv, "--table", "quotte"]
    monkeypatch.setattr("sys.argv", ["uqs", *bad])
    refused = runner.invoke(cli.app, bad)
    doc = json.loads(refused.stdout)
    assert refused.exit_code == 2 and doc["ok"] is False and "no table quotte" in doc["error"]
    if not apply:
        monkeypatch.setattr("sys.argv", ["uqs", *argv])
        doc = json.loads(runner.invoke(cli.app, argv).stdout)
        assert (doc["ok"], doc["tables"], doc["day"]) == (True, ["quote"], DAY)


def test_a_log_that_cannot_be_read_whole_is_refused(day):
    """TorQ deletes first and `-11!` throws at the tear, before any row is saved."""
    torn = day.logs / "stp1_trade_20261202000000"
    whole = torn.read_bytes()
    torn.write_bytes(whole[:-5])
    with pytest.raises(UqsError, match="stp1_trade_20261202000000 is torn after its first 1 mess"):
        _settle(day)
    assert _settle(day, "quote").tables == ("quote",), "the whole files still replay"
    torn.unlink()
    with pytest.raises(UqsError, match="stp1_trade_20261202000000 is missing"):
        _settle(day)
    torn.write_bytes(whole)
    day.schema.write_text(SCHEMA.replace("trade:", "trades:"))
    with pytest.raises(UqsUsageError, match="does not define trade, which"):
        _settle(day)
    (day.logs / "stpmeta").write_bytes(b"not q data")
    with pytest.raises(UqsError, match="cannot tell which tables the log holds.*no readable stpm"):
        _settle(day)


def test_a_gzipped_day_is_read_where_torq_replays_one_and_refused_elsewhere(day, monkeypatch):
    for f in day.logs.iterdir():
        subprocess.run(["gzip", str(f)], check=True)
    monkeypatch.setattr(sys, "platform", "darwin")
    with pytest.raises(UqsError, match="gzipped log on Linux only"):
        _settle(day)
    monkeypatch.setattr(sys, "platform", "linux")
    assert _settle(day).tables == ("quote", "trade")
    assert not (day.logs / "stpmeta").exists(), "the log directory is left as it was"
    monkeypatch.setattr(sys, "platform", sys.platform)


#: A backfill's claims: quote's windows of the day and the next, and one of another table.
CLAIM_Q = r"""
\l src/init.q
.qetl.load.only:`symbol$();
\l src/etl/init.q
.qetl.coverage.stage_written[`quote;`;`v1;2026.12.02D00;2026.12.04D00;30;2026.12.02 2026.12.03];
.qetl.coverage.stage_written[`fx_markout;`;`v1;2026.12.02D00;2026.12.03D00;5;enlist 2026.12.02];
exit 0
"""
LEFT_Q = """0!select dataset,range_from from .qetl.coverage.read_disk[]
 where superseded_at=.qetl.coverage.still_current""".replace("\n", "")


def test_backfilled_rows_are_deleted_only_when_the_table_is_named(day, monkeypatch, log_text):
    """A table with log rows and backfilled ones: the ledger went on claiming the rows the
    replay deleted, so no backfill ever planned them again."""
    status = day.tmp / "data" / "status"
    status.mkdir()
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    claim = day.tmp / "claim.q"
    claim.write_text(CLAIM_Q)
    done = _q(claim, UQF_STATUS_DIR=str(status))
    assert (status / "etl_coverage").exists(), done.stdout + done.stderr
    with pytest.raises(UqsError, match="quote holds rows for 2026.12.02 that a backfill publ"):
        _settle(day)
    assert _settle(day, "trade").claims == ()
    with pytest.raises(UqsUsageError, match="--replace-backfilled fx_markout: not a table"):
        _settle(day, "trade", replace_backfilled=["fx_markout"])

    plan = _settle(day, replace_backfilled=["quote"])
    assert [c["table"] for c in plan.claims] == ["quote"] and "backfill of quote" in plan.by_hand[0]

    def left():
        rows = runs.query(day.paths, LEFT_Q, directory=status, attach=False)
        return {(r["dataset"], str(r["range_from"])[:10].replace("-", ".")) for r in rows}

    seen = []

    def launched(paths, args, **kw):
        seen.append(left())
        return subprocess.CompletedProcess(args, 1)

    monkeypatch.setattr(runtime, "run_torq_sh", launched)
    monkeypatch.setattr(replay_hold, "run", lambda p, h, name, port, launch, **kw: launch())
    monkeypatch.setattr(hdb_settle, "settle_staging", lambda *a: None)
    replay.start(day.paths, plan)
    # withdrawn before tpreplay1 starts, whole; the claim of a table not replayed stays
    assert seen == [{("fx_markout", DAY)}]
    assert "do not repeat the backfill of quote for" in log_text()
    with pytest.raises(UqsError, match="recorded coverage of these tables since the plan"):
        replay.start(day.paths, plan)


def test_a_plan_that_was_not_settled_starts_nothing(day):
    with pytest.raises(UqsError, match="which tables the log holds was not established"):
        replay.start(day.paths, day.plan)


def test_a_schema_table_the_day_lacks_is_written_empty_and_no_other_is_touched(day):
    """An end of day that died part way, or a day older than a table: TorQ's own replay of the
    whole log wrote every schema table, and a day short of one fails every query over it."""
    for table in ("trade", "fx_markout"):
        shutil.rmtree(day.hdb / DAY / table)
    odd = day.hdb / DAY / "fx_markout"
    before = _bytes(day.hdb, but=("quote", "trade", "fx_markout"))
    said = _tpreplay1(day, _settle(day, "quote").flags())
    assert "replay complete" in said, said
    assert (_count(day, "quote"), _count(day, "trade"), _count(day, "fx_markout")) == (9, 0, 0)
    assert _bytes(day.hdb, but=("quote", "trade", "fx_markout")) == before
    for other in (day.hdb / DAY / "my_backfilled", day.hdb / "2026.12.01" / "my_backfilled"):
        shutil.rmtree(other)  # q reads the tables of the last partition in every other
    ask = day.tmp / "ask.q"
    ask.write_text('system "l ",.z.x 0; -1 "ROWS ",string count select from fx_markout '
                   "where date within 2026.12.01 2026.12.02; exit 0;")  # fmt: skip
    assert "ROWS 5" in _q(ask, str(day.hdb)).stdout
    shutil.rmtree(odd)  # a directory that is there is left alone, whatever is in it
    odd.mkdir()
    (odd / "note").write_text("mine")
    assert "replay complete" in _tpreplay1(day, _settle(day, "quote").flags())
    assert [f.name for f in odd.iterdir()] == ["note"]


def _claimed(day, status: Path, text: str) -> None:
    status.mkdir(parents=True, exist_ok=True)
    claim = day.tmp / "claim.q"
    claim.write_text(CLAIM_Q[: CLAIM_Q.index(".qetl.coverage")] + text + "\nexit 0\n")
    done = _q(claim, UQF_STATUS_DIR=str(status))
    assert (status / "etl_coverage").exists(), done.stdout + done.stderr


def test_every_claim_without_a_run_keeps_its_own_refill(day, monkeypatch):
    """What a cut leaves of a claim names no run: q's null guid, which grouped them all into
    one, and the other refills were never printed."""
    status = day.tmp / "data" / "status"
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    _claimed(day, status, "\n".join(
        f".qetl.coverage.stage_written[`quote;`{part};`v1;2026.12.02D00;2026.12.0{to}D00;"
        "3;enlist 2026.12.02];" for part, to in (("EURUSD", 3), ("GBPUSD", 3), ("USDJPY", 5))
    ))  # fmt: skip
    plan = _settle(day, "quote", replace_backfilled=["quote"])
    assert len(plan.claims) == 3 and {c["run_id"].strip("0-") for c in plan.claims} == {""}
    assert len(plan.by_hand) == 3 and "quote partition EURUSD for [2026-12-02" in plan.by_hand[0]


@pytest.fixture
def attached(day, monkeypatch):
    """The scratch HDB as an attached stack's, and its ledger; `pin` writes the configuration
    of its attachment, which is otherwise gone."""
    monkeypatch.setenv("UQF_STATUS_DIR", str(day.tmp / "data" / "status"))
    monkeypatch.setenv("UQS_ATTACH_DIR", str(day.tmp / "attachments"))
    native = day.tmp / "native" / "hdb"
    native.parent.mkdir()
    day.hdb.rename(native)
    day.plan = dataclasses.replace(day.plan, hdb_dir=native)
    day.state = day.tmp / "data" / "status" / "attached" / "desk-0123456789ab"

    def pin(hdb: object = native, **stack: str) -> None:
        config = day.tmp / "attachments" / "desk" / attach_state.CONFIG_FILE
        config.parent.mkdir(parents=True, exist_ok=True)
        config.write_text(json.dumps(
            {"stack": {"host": "localhost", **stack}, "storage": {"hdb_dir": str(hdb)}}
        ))  # fmt: skip

    day.pin = pin
    return day


STAGE = ".qetl.coverage.stage_written[`quote;`;`v1;{};{};30;enlist 2026.12.02];"
THE_DAY = STAGE.format("2026.12.02D00", "2026.12.03D00")
#: The ledger as an older uqs wrote it, without the column a read requires.
OLD = "f:hsym `$.qetl.coverage.ledger_path[]; f set delete touched from get f;"


def test_a_ledger_that_may_be_another_hdbs_keeps_its_claims(day, monkeypatch):
    """A copied data directory's setenv.sh names the original's status directory: the copy's replay
    withdrew the original's claims, and the next backfill there wrote the day a second time."""
    monkeypatch.delenv("UQF_STATUS_DIR", raising=False)
    own, other = day.tmp / "data" / "status", day.tmp / "original" / "status"
    _claimed(day, other, THE_DAY)
    monkeypatch.setattr(replay_tables.runs, "recorded_status_dir", lambda paths: other)
    with pytest.raises(UqsError, match=r"left in .*original/status/etl_coverage"):
        _settle(day, "quote")
    plan = _settle(day, "quote", replace_backfilled=["quote"])
    said, again = plan.by_hand
    assert "backfill quote for [2026-12-02" in again and again.endswith("version v1_refill")
    assert plan.claims == () and "1 coverage claim(s) of quote" in said
    assert str(other / "etl_coverage") in said and "another --source-version" in said

    whole = (other / "etl_coverage").read_bytes()
    (other / "etl_coverage").write_bytes(whole[:60])  # what it claims cannot be told: refused
    with pytest.raises(UqsError, match="quote may hold rows .*--replace-backfilled quote accepts"):
        _settle(day, "quote")
    (said,) = _settle(day, "quote", replace_backfilled=["quote"]).by_hand
    assert "cannot be read" in said
    (other / "etl_coverage").write_bytes(whole)

    _claimed(day, own, THE_DAY)  # its own, beside it, is withdrawn as ever
    plan = _settle(day, "quote", replace_backfilled=["quote"])
    replay_claims.withdraw(day.paths, plan)
    left = [runs.query(day.paths, LEFT_Q, directory=d, attach=False) for d in (own, other)]
    assert [len(rows) for rows in left] == [0, 1]


def test_a_stranded_day_that_is_also_claimed_gets_its_backfills_back(day, monkeypatch):
    """A day no end of day wrote, and that backfills had filled in the HDB put back since: the
    replay wrote every table of the day, empty at least, under claims that still stood. The
    backfills then said it was covered, and nothing showed that their rows were missing."""
    monkeypatch.delenv("UQF_STATUS_DIR", raising=False)
    own, other = day.tmp / "data" / "status", day.tmp / "original" / "status"
    nothing = STAGE.format("2026.12.02D00", "2026.12.03D00").replace("`quote", "`trade")
    nothing = nothing.replace("30;enlist 2026.12.02", "0;`date$()")
    text = CLAIM_Q[CLAIM_Q.index(".qetl.coverage") : CLAIM_Q.index("exit 0")] + nothing
    _claimed(day, own, text)
    shutil.rmtree(day.hdb / DAY)

    plan = _settle(day)  # no row is deleted, so nothing is asked
    assert {c["table"] for c in plan.claims} == {"quote", "fx_markout"}, "logged or not"
    assert not plan.day_in_hdb and len(plan.refills + plan.by_hand) == 2 and plan.left == ()
    done = replay_claims.Withdrawal()
    replay_claims.withdraw(day.paths, plan, done)
    assert "replay complete" in _tpreplay1(day, plan.flags())
    assert (_count(day, "quote"), _count(day, "fx_markout")) == (9, 0)
    replay_claims.put_back(day.paths, plan, done)
    assert all(c["went"] for c in done.claims), "the rows were gone before: none is put back"
    rows = runs.query(day.paths, LEFT_Q, directory=own, attach=False)
    assert {r["dataset"] for r in rows} <= {"trade"}, "a backfill plans both again"

    # the claims in a ledger that may be another HDB's stay, and the refill names a version
    shutil.rmtree(own)
    shutil.rmtree(day.hdb / DAY)
    _claimed(day, other, text)
    monkeypatch.setattr(replay_tables.runs, "recorded_status_dir", lambda paths: other)
    plan = _settle(day)
    assert plan.claims == () and {t for t, _ in plan.left} == {"quote", "fx_markout"}
    assert any("refill: uqs job backfill" in x and "v1_refill" in x for x in plan.by_hand)

    # and a ledger that cannot be read is named, own or not, and keeps no day out of the HDB
    for at in (other, own):
        at.mkdir(exist_ok=True)
        (at / "etl_coverage").write_bytes(b"cut")
    plan = _settle(day)
    assert plan.claims == () and len(plan.by_hand) == 2
    assert all("cannot be read" in x for x in plan.by_hand)
    replay_claims.withdraw(day.paths, plan)


def test_an_attached_stacks_backfills_are_protected_too(attached, log_text):
    """Its ledger is this runtime's, in the attached destination's state directory: --hdb at
    that stack's database deleted its backfilled rows without a word."""
    _claimed(attached, attached.state, THE_DAY)
    assert _settle(attached).claims == ()  # which HDB it is of cannot be told: said, not guessed
    assert "claims rows of these tables for 2026.12.02, and the attachment" in log_text()
    attached.pin()
    with pytest.raises(UqsError, match="quote holds rows for 2026.12.02 that a backfill publ"):
        _settle(attached)
    attached.pin("/another/hdb")
    assert _settle(attached).claims == ()


@pytest.mark.parametrize("stack", [{"host": "db7.example.com"}, {"ssh": "me@db7.example.com"}])
def test_the_same_path_on_another_machine_is_another_hdb(attached, stack):
    _claimed(attached, attached.state, THE_DAY)
    attached.pin(**stack)
    assert _settle(attached).claims == ()


def test_a_ledger_that_cannot_be_read_stops_only_its_own_hdbs_replays(attached, log_text):
    """The old ledger of an attachment since removed refused every replay, naming no file."""
    _claimed(attached, attached.state, THE_DAY + OLD)
    assert _settle(attached).tables == ("quote", "trade")
    said = log_text()
    assert f"{attached.state}/etl_coverage cannot be read" in said and "touched" in said
    attached.pin()
    with pytest.raises(UqsError, match=f"coverage ledger {attached.state}/etl_coverage failed"):
        _settle(attached)


def test_a_claim_is_withdrawn_whole_whatever_calendar_filed_its_rows(attached, monkeypatch):
    """A 17:00 stack's day is [12-01T17, 12-02T17): cut at UTC midnight, the claim still
    covered seven hours of deleted rows, and the refill printed never planned them."""
    start, end = "2026.12.01D17", "2026.12.02D17"
    _claimed(attached, attached.state, STAGE.format(start, end))
    attached.pin()
    plan = _settle(attached, "quote", replace_backfilled=["quote"])
    assert "[2026-12-01T17:00:00.000000000, 2026-12-02T17:00:00.000000000)" in plan.by_hand[0]
    replay_claims.withdraw(attached.paths, plan)
    gaps = runs.query(
        attached.paths,
        f".qetl.coverage.gaps[{start};{end};.qetl.coverage.claims[`quote;`;`v1;.z.p]]",
        directory=attached.state, attach=False,
    )  # fmt: skip
    assert [(g["range_from"][:13], g["range_to"][:13]) for g in gaps] in (
        [("2026-12-01T17", "2026-12-02T17")], [("2026-12-01D17", "2026-12-02D17")]
    )  # fmt: skip


def test_an_attached_claims_refill_names_its_attachment(attached, monkeypatch):
    """Without it the command refills this runtime's own HDB."""
    run = {"worker": "demo_deals_backfill", "range_from": "2026-12-02T00:00:00",
           "range_to": "2026-12-03T00:00:00", "source_version": "v1"}  # fmt: skip
    monkeypatch.setattr(runs, "show", lambda *a, **k: ([run], []))
    claim = {**run, "table": "demo_deals", "partition": "", "run_id": "1",
             "ledger": str(attached.state), "touched": ["2026-12-02"]}  # fmt: skip
    writer_of = lambda ledger, r: {"writer": "wr1"}  # noqa: E731
    _, (said,) = replay_refills.refills(attached.paths, [claim], [DAY], writer_of)
    command = said.split("here run: ")[1]
    assert command.startswith("uqs job backfill demo_deals_backfill") and "--writer wr1" in command
    # and that, as it is printed, on the receiver's machine
    there = attached.tmp / "there"
    day_batch = "put[`day_append;`demo_deals;`append;2026.12.02D00;2026.12.03D00];\n"
    other = "put[`next_day;`demo_deals;`append;2026.12.03D00;2026.12.04D00];\n"
    script = attached.tmp / "there.q"
    state = there / "attached" / attached.state.name
    state.mkdir(parents=True)
    script.write_text(JOURNAL_Q + day_batch + other + "exit 0")
    _q(script, UQF_STATUS_DIR=str(state))
    lines = said.split("STATUS its status directory, run: ")[1].split(" - then start")[0]
    script.write_text(lines.replace("STATUS", str(there)))
    _q(script)
    assert _batches(SimpleNamespace(paths=attached.paths, state=state)) == {"next_day": "committed"}
    forced = lambda ledger, r: {"writer": "wr1", "forced": True}  # noqa: E731
    (said,), _ = replay_refills.refills(attached.paths, [claim], [DAY], forced)
    attached.state.mkdir(parents=True)
    (attached.state / "remote_journal").touch()  # withdrawn from it by the replay itself
    (said,), _ = replay_refills.refills(attached.paths, [claim], [DAY], writer_of)
    assert "--attachment desk" in said and "--writer wr1" in said
    own = {**claim, "ledger": str(attached.tmp / "data" / "status")}
    (said,), _ = replay_refills.refills(attached.paths, [own], [DAY], writer_of)
    assert "--attachment" not in said and "--writer" not in said


@pytest.fixture
def started(day, monkeypatch):
    """`replay.start` with the vendored script really run, and only torq.sh and `ps` left out:
    `launch` says what stands in for tpreplay1."""
    status = day.tmp / "data" / "status"
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    monkeypatch.setattr(replay_hold.alive, "running", lambda paths, base_port=None: set())
    monkeypatch.setattr(replay_hold.alive, "instances", lambda paths, base_port=None: {})
    monkeypatch.setattr(replay, "own_readers", lambda paths, plan: [])

    def run(plan, launch) -> None:
        said: list[str] = []

        def torq_sh(paths, args, **kw):
            said.append(launch())
            return subprocess.CompletedProcess(args, 0)

        def finished(*a, **k):
            if "replay complete" not in said[0]:
                raise UqsError("tpreplay1 exited without finishing the replay")

        monkeypatch.setattr(runtime, "run_torq_sh", torq_sh)
        monkeypatch.setattr(replay_hold, "confirm_finished", finished)
        replay.start(day.paths, plan)

    day.start, day.status = run, status
    return day


def test_a_table_parked_by_a_killed_write_is_put_back_before_a_replay_of_others(started):
    """Its day had no directory, so the replay wrote it empty: its rows were out of the HDB,
    and beside the parked copy every later write of the day was refused."""
    day, table = started, "fx_markout"
    parked = day.hdb.parent / f"{day.hdb.name}.staging" / "old" / DAY / table
    parked.parent.mkdir(parents=True)
    (day.hdb / DAY / table).rename(parked)
    plan = _settle(day)
    day.start(plan, lambda: _tpreplay1(day, plan.flags()))
    assert (_count(day, "quote"), _count(day, table)) == (9, 5)
    assert not parked.exists()


CLAIMS = """
.qetl.coverage.stage_written[`quote;`;`v1;2026.12.02D00;2026.12.03D00;30;enlist 2026.12.02];
.qetl.coverage.stage_written[`trade;`;`v1;2026.12.02D00;2026.12.03D00;30;enlist 2026.12.02];
"""


@pytest.mark.parametrize(
    ("dies", "left"),
    [("refused", {"quote", "trade"}), ("before", {"quote", "trade"}), ("delete", {"trade"}),
     ("never", set())],
)  # fmt: skip
def test_only_a_table_whose_rows_were_deleted_loses_its_coverage(started, log_text, dies, left):
    """The launcher's own refusals, and a tpreplay1 that dies as it loads, delete nothing: the
    refill printed all the same stored a backfill that appends twice."""
    day = started
    _claimed(day, day.status, CLAIMS)
    plan = _settle(day, replace_backfilled=["quote", "trade"])

    def launch() -> str:
        if dies == "refused":
            raise UqsError("the launcher is not executable")
        if dies == "before":
            return "'no such file"
        return _tpreplay1(day, plan.flags(), UQS_FAIL="" if dies == "never" else dies)

    if dies == "never":
        day.start(plan, launch)
    else:
        with pytest.raises(UqsError, match="not executable|exited without finishing"):
            day.start(plan, launch)
    rows = runs.query(day.paths, LEFT_Q, directory=day.status, attach=False)
    assert {r["dataset"] for r in rows} == left
    # what to refill is said for the tables that need it alone
    said = [x for x in log_text().split("\n") if "was withdrawn - " in x]
    assert {t for t in ("quote", "trade") if any(t in x for x in said)} == {"quote", "trade"} - left
    if left:  # and it is asked for again, not taken for replayed
        assert {c["table"] for c in _settle(day, *left, replace_backfilled=left).claims} == left


JOURNAL_Q = r"""
system "l src/init.q"; .qetl.load.only:`symbol$(); system "l src/etl/init.q";
.qetl.io.remote.open hsym `$.qetl.job.bounded.state.lock_dir[],"/remote_journal";
b:([] id:1 2);
put:{[b;id;t;how;from;to] .qetl.io.remote.record[id;`attachment`dataset`target`opts!(`desk;t;
  t;`on_conflict`range_from`range_to`source_version!(how;from;to;`v1));`committed;2]}[b];
"""


def _batches(day) -> dict[str, str]:
    rows = runs.query(
        day.paths,
        "select batch_id, state from get hsym "
        '`$.qetl.job.bounded.state.lock_dir[],"/remote_journal"',
        directory=day.state, attach=False,
    )  # fmt: skip
    return {r["batch_id"]: r["state"] for r in rows}


def test_a_receivers_batches_are_withdrawn_with_the_claims(attached, monkeypatch):
    """Its journal still counted them as written: the refill, the same batches, was answered
    `duplicate, and the window recorded as covered with its rows gone."""
    two = STAGE.format("2026.12.02D00", "2026.12.04D00").replace(
        "enlist 2026.12.02", "2026.12.02 2026.12.03"
    )
    day_batches = """
put[`day_append;`quote;`append;2026.12.02D00;2026.12.03D00];
put[`day_upsert;`quote;`upsert;2026.12.02D06;2026.12.02D12];
put[`next_day;`quote;`append;2026.12.05D00;2026.12.06D00];
put[`two_append;`quote;`append;2026.12.02D00;2026.12.04D00];
"""
    _claimed(attached, attached.state, THE_DAY + "\n" + two + "\n" + JOURNAL_Q + day_batches)
    attached.pin()
    plan = _settle(attached, "quote", replace_backfilled=["quote"])
    owner = attached.state / "remote_journal.owner.json"
    owner.write_text(json.dumps({"pid": os.getpid(), "host": socket.gethostname()}))
    with pytest.raises(UqsError, match="a receiver or an import .pid .*receiver stop --attachm"):
        replay_claims.withdraw(attached.paths, plan)
    owner.unlink()
    replay_claims.withdraw(attached.paths, plan)
    # one batch with rows in the next day too is left: written again under append, those double
    assert _batches(attached) == {
        "day_append": "superseded", "day_upsert": "superseded",
        "next_day": "committed", "two_append": "committed",
    }  # fmt: skip


def test_an_unfinished_compression_is_set_aside_with_the_partition_it_was_of(day):
    """Every write of the day was refused, and the recovery that names moved the old column
    over the replayed rows."""
    staging, scratch = day.hdb.parent / f"{day.hdb.name}.staging", day.tmp / "a scratch"
    entry, backup = scratch / "journal" / "quote.bid.json", scratch / "backup" / DAY / "quote"
    for folder in (entry.parent, backup, staging / "compress"):
        folder.mkdir(parents=True)
    (day.hdb / DAY / "quote" / "bid").rename(backup / "bid")
    entry.write_text('{"state":"installing"}')
    marker = staging / "compress" / f"{DAY}.quote"
    marker.write_text(f"{entry}\n")
    said = _tpreplay1(day, _settle(day).flags())
    assert "replay complete" in said and "set aside an unfinished compression" in said, said
    assert _count(day, "quote") == 9
    assert not marker.exists() and not entry.exists() and not backup.exists()
    (kept,) = (staging / "quarantine" / DAY).iterdir()
    found = {str(f.relative_to(kept)) for f in kept.rglob("*") if f.is_file()}
    assert found == {"backup/bid", "journal.json", "marker"}


@pytest.mark.parametrize("dies", ["refused", "delete"])
def test_a_receivers_batches_are_put_back_with_the_claims(started, attached, dies):
    """Refused, the replay left them marked as gone: the same spool imported again was appended
    beside its own rows."""
    day = attached
    trade = THE_DAY.replace("`quote", "`trade")
    batches = "".join(
        f"\nput[`{t}_day;`{t};`append;2026.12.02D00;2026.12.03D00];" for t in ("quote", "trade")
    )
    _claimed(day, day.state, THE_DAY + "\n" + trade + "\n" + JOURNAL_Q + batches)
    day.pin()
    plan = _settle(day, replace_backfilled=["quote", "trade"])

    def launch() -> str:
        if dies == "refused":
            raise UqsError("the launcher is not executable")
        return _tpreplay1(day, plan.flags(), UQS_FAIL=dies)

    with pytest.raises(UqsError):
        day.start(plan, launch)
    quote = "superseded" if dies == "delete" else "committed"
    assert _batches(day) == {"quote_day": quote, "trade_day": "committed"}


@pytest.mark.parametrize("window", ["2026.12.05", DAY], ids=["another day", "the same window"])
def test_coverage_another_run_withdrew_meanwhile_stays_withdrawn(started, window, log_text):
    """Coverage is filed under the ledger's lock, not the root's: what a run of another version
    withdrew of the table while the replay had the root was claimed again."""
    day = started
    stage = ".qetl.coverage.stage_written[`quote;`;`{};{}D00;1D+{}D00;30;enlist {}];\n"
    old = stage.format("v1", DAY, DAY, DAY) + stage.format("v1", *["2026.12.05"] * 3)
    _claimed(day, day.status, old)
    plan = _settle(day, "quote", replace_backfilled=["quote"])

    def launch() -> str:
        gone = f".qetl.coverage.supersede[`quote;`;`v1;{window}D00;1D+{window}D00];\n"
        _claimed(day, day.status, gone + stage.format("v2", window, window, window))
        raise UqsError("the launcher is not executable")

    with pytest.raises(UqsError):
        day.start(plan, launch)
    now = (
        "0!select range_from,source_version from .qetl.coverage.read_disk[] where superseded_at=0Wp"
    )
    rows = runs.query(day.paths, now, directory=day.status, attach=False)
    left = {(str(r["range_from"])[:10].replace("-", "."), r["source_version"]) for r in rows}
    # over the replayed window itself, the newer run may have overwritten the rows
    assert left == {(DAY, "v2" if window == DAY else "v1"),
                    ("2026.12.05", "v1" if window == DAY else "v2")}  # fmt: skip
    # nothing was deleted, so no refill is given: one that appends would store the rows twice
    assert "was withdrawn - " not in log_text()
    assert ("no row of quote for" in log_text()) == (window == DAY)


def test_a_receiver_started_during_the_replay_keeps_its_journal(started, attached, log_text):
    """It read the journal as it started and writes it whole: what was put back under it was lost,
    and nobody was told that the same spool would be stored twice."""
    day = attached
    batch = "\nput[`day_batch;`quote;`append;2026.12.02D00;2026.12.03D00];"
    _claimed(day, day.state, THE_DAY + "\n" + JOURNAL_Q + batch)
    day.pin()
    plan = _settle(day, "quote", replace_backfilled=["quote"])
    owner = day.state / "remote_journal.owner.json"

    def launch() -> str:
        owner.write_text(json.dumps({"pid": os.getpid(), "host": socket.gethostname()}))
        raise UqsError("the launcher is not executable")

    with pytest.raises(UqsError):
        day.start(plan, launch)
    assert _batches(day) == {"day_batch": "superseded"}
    said = log_text()
    assert "takes 1 batch(es) of quote for deleted" in said
    owner.unlink()
    script = day.tmp / "put_back.q"  # and what it says to run, as it is printed
    script.write_text("system " + said.split("in the uqf checkout: system ")[1].split("exit 0")[0])
    _q(script)
    assert _batches(day) == {"day_batch": "committed"}


def test_a_delete_that_is_refused_leaves_the_compression_where_its_recovery_looks(day):
    """Its originals were in quarantine by then, and the live partition short of a column."""
    staging, scratch = day.hdb.parent / f"{day.hdb.name}.staging", day.tmp / "scratch"
    entry, backup = scratch / "journal" / "quote.bid.json", scratch / "backup" / DAY / "quote"
    for folder in (entry.parent, backup, staging / "compress"):
        folder.mkdir(parents=True)
    (day.hdb / DAY / "quote" / "bid").rename(backup / "bid")
    entry.write_text('{"state":"installing"}')
    marker = staging / "compress" / f"{DAY}.quote"
    marker.write_text(f"{entry}\n")
    assert "injected" in _tpreplay1(day, _settle(day).flags(), UQS_FAIL="rm")
    assert marker.exists() and entry.exists() and (backup / "bid").exists()
    shutil.rmtree(day.hdb / DAY / "quote")  # killed between the delete and the moves
    said = _tpreplay1(day, _settle(day).flags())
    assert "replay complete" in said and not marker.exists() and not backup.exists()
    assert (_count(day, "quote"), _count(day, "trade")) == (9, 6)


NEW_QUOTE = {
    "a column added": ("bid:`float$())", "bid:`float$();size:`long$())", "size is not in the log"),
    "a column dropped": (";bid:`float$())", ")", "bid is only in the log"),
    "a type changed": ("bid:`float$())", "bid:())", "bid is a float in the log, now a string"),
    "a column renamed": ("bid:`float$())", "offer:`float$())",
                         "offer is not in the log, bid is only in the log"),
    "two columns swapped": ("time:`timestamp$();sym:`g#`symbol$()",
                            "sym:`g#`symbol$();time:`timestamp$()",
                            "the same columns in another order"),
}  # fmt: skip


@pytest.mark.parametrize("change", NEW_QUOTE)
def test_a_day_logged_under_other_columns_is_refused_before_it_is_deleted(day, change):
    """HIGH: TorQ deleted the day, failed on every row of the log, saved the empty table and
    said it was done; a renamed or swapped column it stored under the wrong name."""
    old, new, how = NEW_QUOTE[change]
    written = day.tmp / "written.q"
    written.write_text(SCHEMA)
    head, quote = SCHEMA.split("trade:")[0], SCHEMA.split("trade:")[0].replace(old, new)
    assert quote != head
    day.schema.write_text(SCHEMA.replace(head, quote))
    with pytest.raises(UqsError) as said:
        _settle(day)
    assert f"quote: {how}. TorQ deletes the day" in str(said.value)
    assert "--schema-file" in str(said.value) and str(day.schema) in str(said.value)
    assert _settle(day, "trade").tables == ("trade",), "a table that fits is replayed alone"
    plan = dataclasses.replace(day.plan, schema_file=written)  # the way out it names
    plan = replay_tables.settle(day.paths, plan)
    assert plan.tables == ("quote", "trade")
    said = _tpreplay1(day, plan.flags())
    assert "replay complete" in said and _count(day, "quote") == 9, said


def test_a_log_with_no_recorded_columns_is_refused(day):
    ask = day.tmp / "bare.q"
    ask.write_text("f:hsym `$.z.x 0; f set delete schema from get f; exit 0;")
    _q(ask, str(day.logs / "stpmeta"))
    with pytest.raises(UqsError, match="does not record the columns quote, trade was logged"):
        _settle(day)


def test_a_replay_that_lost_rows_does_not_report_success(day, tmp_path):
    """TorQ counts the rows it cannot insert, skips them and ends as a whole replay does."""
    logs = dataclasses.replace(day.paths, torqdata=tmp_path / "data")
    logs.log_dir.mkdir()
    err = logs.torq_log("tpreplay1", "err")
    said = "errors were hit when replaying the following tables: quote = 3"
    err.write_text(said)
    before = rehearsal_outcome.marks(logs, "tpreplay1")
    replay_schema.refuse_lost_rows(logs, "tpreplay1", before, day.hdb)  # an earlier run's
    plan = _settle(day)
    day.schema.write_text(SCHEMA.replace("bid:`float$())", "bid:`float$();size:`long$())"))
    err.write_text(f"{said}\n{_tpreplay1(day, plan.flags())}")
    assert "replay complete" in err.read_text()
    with pytest.raises(UqsError, match="could not insert every row .*quote = 7; .*quote = 2"):
        replay_schema.refuse_lost_rows(logs, "tpreplay1", before, day.hdb)
