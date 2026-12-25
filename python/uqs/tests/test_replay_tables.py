"""`uqs data replay` empties the tables its log holds, and no other: over a scratch HDB,
with the vendored tickerlogreplay.q itself run on the flags the plan builds. Under TorQ's
own default it deletes the day's whole partition, backfilled tables included."""

from __future__ import annotations

import dataclasses
import hashlib
import json
import shutil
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
    replay,
    replay_hold,
    replay_refills,
    replay_tables,
    runs,
    runtime,
)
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
(` sv l,`stpmeta) set ([] seq:0 1 0 0i; logname:p; tbls:enlist each `quote`quote`trade`fx_markout);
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
fail:getenv `UQS_FAIL; n:0;
if[fail~"delete"; .t.d:.os.deldir; .os.deldir:{[x] n+:1; if[n>1; '"injected"]; .t.d x}];
if[fail~"save"; .gc.run:{'"injected"}];
if[fail~"sort"; .sort.sorttab:{[x] '"injected"}];
@[system;"l lib/torq/code/processes/tickerlogreplay.q";{-1 "DIED ",x; exit 9}];
exit 0
"""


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
    done = _q(setup, str(hdb), str(logs))
    assert (hdb / DAY / "quote" / ".d").exists(), done.stdout + done.stderr
    (tmp_path / "tpreplay1.q").write_text(TPREPLAY_Q)
    paths = dataclasses.replace(default_paths(), torqdata=tmp_path / "data")
    plan = replay.ReplayPlan(logs, hdb, schema, 24100, (), None)
    return SimpleNamespace(tmp=tmp_path, hdb=hdb, logs=logs, schema=schema, paths=paths, plan=plan)


def _settle(day, *tables: str, **kw):
    return replay_tables.settle(day.paths, dataclasses.replace(day.plan, tables=tables), **kw)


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


def _count(day, table: str) -> int:
    ask = day.tmp / "count.q"
    ask.write_text("-1 string count get hsym `$.z.x 0; exit 0;")
    return int(_q(ask, f"{day.hdb}/{DAY}/{table}/").stdout.strip())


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
    monkeypatch.setattr(replay_tables.sys, "platform", "darwin")
    with pytest.raises(UqsError, match="gzipped log on Linux only"):
        _settle(day)
    monkeypatch.setattr(replay_tables.sys, "platform", "linux")
    assert _settle(day).tables == ("quote", "trade")
    assert not (day.logs / "stpmeta").exists(), "the log directory is left as it was"
    monkeypatch.setattr(replay_tables.sys, "platform", sys.platform)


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
    monkeypatch.setattr(replay_hold, "run", lambda p, h, name, port, launch, reload: launch())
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
    replay_tables.withdraw(attached.paths, plan)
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
    claim = {"table": "demo_deals", "run_id": "1", "ledger": str(attached.state),
             "touched": ["2026-12-02"]}  # fmt: skip
    writer_of = lambda ledger, r: {"writer": "wr1"}  # noqa: E731
    (said,), _ = replay_refills.refills(attached.paths, [claim], DAY, writer_of)
    assert "--attachment desk" in said and "--writer wr1" in said
    own = {**claim, "ledger": str(attached.tmp / "data" / "status")}
    (said,), _ = replay_refills.refills(attached.paths, [own], DAY, writer_of)
    assert "--attachment" not in said and "--writer" not in said
