"""`uqs data sample` (#2812): a row-limited rehearsal copy of HDB tables.

The q-backed tests build a real source HDB and a destination whose sym file
enumerates in another order - the case a file copy gets silently wrong - and
run scripts/hdb/sample.q on whatever q is configured (QCMD), skipping when
none is.
"""

from __future__ import annotations

import hashlib
import json
import os
import socket
import subprocess
from datetime import date, timedelta
from pathlib import Path

import pytest
from typer.testing import CliRunner

from uqs import cli, liveness
from uqs.cli.data import sample as cli_sample
from uqs.interpreter import PEACHQ, q_impl, q_interpreter
from uqs.paths import UqsError, UqsPaths, UqsUsageError
from uqs.stack import hdb_sample

ROOT = Path(__file__).resolve().parents[3]
D19, D20, D21 = date(2026, 11, 19), date(2026, 11, 20), date(2026, 11, 21)

#: The source: quote on both days (5000 rows, then 20), sorted `p# by sym with
#: a second enumerated column and a nested one; trade on the 19th only. The
#: destination's sym file already holds ZZZ USDJPY ebs EURUSD, so the source's
#: indices mean other symbols there.
MAKE = r"""
src:hsym `$"SRC"; dst:hsym `$"DST";
n:5000;
quote:`sym xasc ([] time:2026.11.19D09:00:00+til n; sym:n#`EURUSD`GBPUSD`USDJPY`AUDUSD;
    bid:`float$til n; ask:1+`float$til n; venue:n#`ebs`rtm`ebs; tags:n#(enlist "a";"bc";"def"));
.Q.dpft[src;2026.11.19;`sym;`quote];
quote:`sym xasc ([] time:2026.11.20D09:00:00+til 20; sym:20#`NZDUSD`EURUSD;
    bid:`float$til 20; ask:`float$til 20; venue:20#`rtm; tags:20#(enlist "z";"yy"));
.Q.dpft[src;2026.11.20;`sym;`quote];
trade:([] time:2026.11.19D10:00:00+til 300; sym:300#`EURUSD`USDJPY; px:`float$til 300; sz:til 300);
.Q.dpft[src;2026.11.19;`sym;`trade];
(` sv dst,`sym) set `ZZZ`USDJPY`ebs`EURUSD;
exit 0
"""

#: Every table partition under ROOT as JSON lines: day, table, attribute of
#: sym, and the rows decoded against ROOT's own domain files.
READ = r"""
root:hsym `$"ROOT";
dec:{[root;v] $[(type v) within 20 76; (get ` sv root,key v) `long$v; v]};
parts:asc "D"$string k where (k:key root) like "[0-9]*";
{[root;d]
    {[root;d;t]
        dir:.Q.par[root;d;t];
        if[()~key ` sv dir,`.d; :()];
        c:get ` sv dir,`.d;
        raw:{[dir;c] get ` sv dir,c}[dir] each c;
        v:dec[root] each raw;
        a:$[`sym in c; attr raw c?`sym; `];
        -1 .j.j `day`table`attr`rows!(string d;t;a;flip c!v);
        }[root;d] each key ` sv root,`$string d;
    }[root] each parts;
exit 0
"""


def _q() -> Path:
    q = q_interpreter()
    if q is None:
        pytest.skip("no q interpreter (QCMD) to build and read an HDB with")
    return q


def test_the_script_refuses_one_hdb_however_its_directory_is_spelled(tmp_path):
    """#3542 SC-12: sample.q compared the two roots as text, so `hdb1/` was not `hdb1`."""
    (tmp_path / "hdb1").mkdir()
    args = ["hdb1", "hdb1/", "quote", "2026.01.01", "10", "refuse", "plan", "-"]
    out = subprocess.run(
        [str(_q()), str(ROOT / "scripts/hdb/sample.q"), *args, "-q"],
        capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL,
        check=False, cwd=tmp_path,
    )  # fmt: skip
    assert out.returncode == 1 and "are the same HDB" in out.stderr + out.stdout


def _run(q: Path, script: str, tmp: Path) -> str:
    f = tmp / "script.q"
    f.write_text(script)
    out = subprocess.run([str(q), str(f)], capture_output=True, text=True, timeout=60, check=False)
    assert out.returncode == 0, out.stdout + out.stderr
    return out.stdout


def _paths(tmp: Path) -> UqsPaths:
    return UqsPaths(
        repo_root=ROOT,
        torqhome=ROOT / "lib" / "torq",
        torqapphome=ROOT / "lib" / "torq-finance-starter-pack",
        torqdata=tmp / "output" / "uqs-uqf",
        scripts_dir=ROOT / "scripts",
        orchestrator_dir=ROOT / "python" / "uqs",
        runtime="uqf",
    )


@pytest.fixture
def hdbs(tmp_path: Path) -> tuple[Path, Path, Path]:
    q = _q()
    src, dst = tmp_path / "prod-hdb", tmp_path / "rehearsal-hdb"
    src.mkdir()
    dst.mkdir()
    _run(q, MAKE.replace("SRC", str(src)).replace("DST", str(dst)), tmp_path)
    return src, dst, q


def _read(root: Path, q: Path, tmp: Path) -> dict[tuple[str, str], dict]:
    out = _run(q, READ.replace("ROOT", str(root)), tmp)
    docs = [json.loads(line) for line in out.splitlines() if line.startswith("{")]
    return {(d["day"], d["table"]): d for d in docs}


def _tree(root: Path) -> str:
    h = hashlib.sha256()
    for f in sorted(p for p in root.rglob("*") if p.is_file()):
        h.update(str(f.relative_to(root)).encode() + f.read_bytes())
    return h.hexdigest()


def _sample(tmp, src, dst, tables=("quote", "trade"), days=(D19, D20), limit=1000, **kw):
    return hdb_sample.sample(_paths(tmp), src, dst, list(tables), list(days), limit, **kw)


def test_symbols_decode_in_the_destination_as_in_the_source(hdbs, tmp_path):
    src, dst, q = hdbs
    doc = _sample(tmp_path, src, dst, apply=True)
    have, want = _read(dst, q, tmp_path), _read(src, q, tmp_path)
    got = have[("2026.11.19", "quote")]
    rows = want[("2026.11.19", "quote")]["rows"]
    assert got["rows"] == rows[::5], "every fifth row, spread over the day, decoded the same"
    assert got["attr"] == "p", "the source's `p# on sym is kept on the sample"
    assert have[("2026.11.19", "trade")]["rows"] == want[("2026.11.19", "trade")]["rows"]
    assert doc["copied_rows"] == 1000 + 20 + 300
    sym = _run(q, f'-1 .j.j get hsym `$"{dst}/sym"; exit 0', tmp_path).strip()
    assert json.loads(sym)[:4] == ["ZZZ", "USDJPY", "ebs", "EURUSD"], (
        "the destination's sym file was extended by enumeration, not replaced"
    )


def test_a_dry_run_changes_no_file(hdbs, tmp_path):
    src, dst, _ = hdbs
    before = (_tree(src), _tree(dst), sorted(p.name for p in tmp_path.iterdir()))
    doc = _sample(tmp_path, src, dst)
    assert doc["applied"] is False and len(doc["partitions"]) == 4
    assert (_tree(src), _tree(dst), sorted(p.name for p in tmp_path.iterdir())) == before


def test_the_limit_bounds_every_table_on_every_day(hdbs, tmp_path):
    src, dst, q = hdbs
    _sample(tmp_path, src, dst, limit=7, apply=True)
    counts = {k: len(v["rows"]) for k, v in _read(dst, q, tmp_path).items()}
    assert counts == {
        ("2026.11.19", "quote"): 7,
        ("2026.11.19", "trade"): 7,
        ("2026.11.20", "quote"): 7,
        ("2026.11.20", "trade"): 0,
    }


def test_a_day_without_the_table_gets_an_empty_one_and_a_day_without_a_partition_none(
    hdbs, tmp_path
):
    src, dst, q = hdbs
    doc = _sample(tmp_path, src, dst, days=(D19, D20, D21), apply=True)
    status = {(r["partition"], r["table"]): r["status"] for r in doc["partitions"]}
    assert status[("2026.11.20", "trade")] == "fill"
    assert status[("2026.11.21", "quote")] == status[("2026.11.21", "trade")] == "none"
    assert not (dst / "2026.11.21").exists()
    assert (dst / "2026.11.20" / "trade" / ".d").is_file()
    load = _run(
        q,
        f'system "l {dst}"; -1 string count select from trade where date=2026.11.20; exit 0',
        tmp_path,
    )
    assert load.strip() == "0", "the destination loads and every sampled table is queryable"


def test_sampling_some_tables_into_a_rehearsal_hdb_keeps_every_partition_whole(hdbs, tmp_path):
    """STACKA-13: a second run that samples quote alone on a new day must give that
    day the trade table the destination already holds - and a table new to the
    destination an empty one in the days it already has - or the HDB does not load."""
    src, dst, q = hdbs
    _sample(tmp_path, src, dst, tables=("trade",), days=(D19,), apply=True)
    doc = _sample(tmp_path, src, dst, tables=("quote",), days=(D20,), apply=True)
    status = {(r["partition"], r["table"]): r["status"] for r in doc["partitions"]}
    assert status[("2026.11.20", "trade")] == "fill", "the new day gets the trade it lacked"
    assert status[("2026.11.19", "quote")] == "fill", "the old day gets the quote it lacked"
    load = _run(
        q,
        f'system "l {dst}"; -1 " " sv string (count select from quote; count select from trade);'
        " exit 0",
        tmp_path,
    )
    assert load.strip() == "20 300", "every partition holds every table: the HDB loads whole"


def test_a_new_table_fills_a_destination_day_the_source_has_no_partition_for(hdbs, tmp_path):
    """STACK4-4 (#3346): a sampled day the source lacks is `none`, and the new
    table was left out of the destination's partition for it - the last one,
    so q's table list lost the table and the HDB did not load it."""
    src, dst, q = hdbs
    make = f'''dst:hsym `$"{dst}";
        orders:([] time:2026.11.21D09:00:00+til 3; sym:3#`EURUSD; qty:til 3);
        .Q.dpft[dst;2026.11.21;`sym;`orders]; exit 0'''
    _run(q, make, tmp_path)
    doc = _sample(tmp_path, src, dst, tables=("quote",), days=(D20, D21), apply=True)
    status = {(r["partition"], r["table"]): r["status"] for r in doc["partitions"]}
    assert status[("2026.11.21", "quote")] == "fill", "the destination's day gets the quote"
    load = _run(
        q,
        f'system "l {dst}"; -1 " " sv string (count select from quote; count select from orders);'
        " exit 0",
        tmp_path,
    )
    assert load.strip() == "20 3", "every partition holds every table: the HDB loads whole"


def test_an_empty_table_a_run_filled_is_sampled_over_not_refused_as_a_conflict(hdbs, tmp_path):
    """OPSSCR3-5: a run's fill (or the filler) leaves an empty table in a partition;
    sampling that table there later was refused as a conflict over the empty one
    the sample had written itself."""
    src, dst, q = hdbs
    _sample(tmp_path, src, dst, tables=("trade",), days=(D19,), apply=True)
    _sample(tmp_path, src, dst, tables=("quote",), days=(D20,), apply=True)
    assert len(_read(dst, q, tmp_path)[("2026.11.19", "quote")]["rows"]) == 0, "the fill's"
    doc = _sample(tmp_path, src, dst, tables=("quote",), days=(D19,), apply=True)
    status = {(r["partition"], r["table"]): r["status"] for r in doc["partitions"]}
    assert status[("2026.11.19", "quote")] == "replace"
    assert len(_read(dst, q, tmp_path)[("2026.11.19", "quote")]["rows"]) == 1000


def test_a_schema_mismatch_stops_before_any_write(hdbs, tmp_path):
    src, dst, q = hdbs
    _run(
        q,
        f'dst:hsym `$"{dst}"; trade:([] time:enlist 2026.11.18D10:00; sym:enlist `EURUSD; '
        "px:enlist 1f; sz:enlist 1i); .Q.dpft[dst;2026.11.18;`sym;`trade]; exit 0",
        tmp_path,
    )
    before = _tree(dst)
    with pytest.raises(UqsError, match=r"trade on 2026\.11\.19: column sz is type j, not i"):
        _sample(tmp_path, src, dst, apply=True)
    assert _tree(dst) == before
    assert not list(tmp_path.glob("rehearsal-hdb.sample-*"))


def test_a_nested_enumerated_column_is_refused_by_the_dry_run_too(hdbs, tmp_path):
    """The plan named the table sampled and only --apply refused it: the plan the operator
    confirms must be the one apply carries out."""
    if q_impl() == PEACHQ:
        pytest.skip(
            "PeachQ reads a stored nested enumerated column back as symbols: none to refuse"
        )
    src, _, q = hdbs
    _run(
        q,
        # enumerated by hand: not every engine's .Q.en enumerates a nested column
        f'src:hsym `$"{src}"; .Q.en[src;([] s:`a`b`c`x`y`z)]; sym:get ` sv src,`sym; '
        "ht:([] time:2026.11.19D10:00:00+til 3; sym:`sym$`a`b`c; "
        "tags:(`sym$`x`y;`sym$enlist `z;`sym$enlist `x)); "
        "(` sv src,`2026.11.19`ht`) set ht; exit 0",
        tmp_path,
    )
    dst = tmp_path / "fresh-hdb"
    for apply in (False, True):
        with pytest.raises(UqsError, match=r"ht\.tags on 2026\.11\.19: a nested enumerated column"):
            _sample(tmp_path, src, dst, tables=("ht",), days=(D19,), apply=apply)


def test_a_table_already_there_is_refused_unless_told(hdbs, tmp_path):
    src, dst, q = hdbs
    _sample(tmp_path, src, dst, tables=("trade",), days=(D19,), limit=3, apply=True)
    with pytest.raises(UqsError, match="already holds trade on 2026.11.19 - pass --on-conflict"):
        _sample(tmp_path, src, dst, tables=("trade",), days=(D19,), apply=True)
    kept = _tree(dst / "2026.11.19" / "trade")
    doc = _sample(tmp_path, src, dst, days=(D19,), on_conflict="ignore", apply=True)
    assert doc["skipped_conflicts"] == 1
    assert _tree(dst / "2026.11.19" / "trade") == kept
    assert len(_read(dst, q, tmp_path)[("2026.11.19", "quote")]["rows"]) == 1000
    _sample(tmp_path, src, dst, tables=("trade",), days=(D19,), on_conflict="replace", apply=True)
    assert len(_read(dst, q, tmp_path)[("2026.11.19", "trade")]["rows"]) == 300
    assert not list(tmp_path.glob("rehearsal-hdb.sample-*")), "the replaced table is gone"


def test_a_failed_move_leaves_no_partial_table_visible(hdbs, tmp_path, monkeypatch):
    src, dst, _ = hdbs

    def fail(*_a):
        raise UqsError("disk full")

    monkeypatch.setattr(hdb_sample, "_move_in", fail)
    with pytest.raises(UqsError, match="disk full"):
        _sample(tmp_path, src, dst, apply=True)
    assert sorted(p.name for p in dst.iterdir()) == ["sym"], "no table was exposed"
    assert not list(tmp_path.glob("rehearsal-hdb.sample-*")), "the stage was removed"


def test_an_interrupted_runs_stage_is_reported_then_removed(hdbs, tmp_path):
    src, dst, _ = hdbs
    stale = tmp_path / f"rehearsal-hdb.sample-{socket.gethostname()}-999999-abc"
    (stale / "2026.11.19" / "quote").mkdir(parents=True)
    (stale / "2026.11.19" / "quote" / "bid").write_bytes(b"partial")
    assert _sample(tmp_path, src, dst)["stale_stages"] == [str(stale)]
    assert stale.is_dir(), "a dry run removes nothing"
    doc = _sample(tmp_path, src, dst, apply=True)
    assert doc["recovered"] == [str(stale)] and not stale.exists()


def _stage(root: Path, host: str, pid: int, written: float | None = None, tag="k3_x9") -> Path:
    stage = root.parent / f"{root.name}.sample-{host}-{pid}-{tag}"
    stage.mkdir()
    if written is not None:
        os.utime(stage, (written, written))
    return stage


def test_a_stage_is_stale_only_when_its_process_is_provably_gone(tmp_path, monkeypatch):
    """#2985: uqs.liveness's rule - this host's dead pid, or a live pid that
    started after the stage was last written. Another host's is never judged."""
    # a stage names its pid and no start: on Linux a live pid counts as its writer
    monkeypatch.setattr(liveness, "BOOT_ID", "/nonexistent")
    dst = tmp_path / "rehearsal-hdb"
    host = socket.gethostname()
    gone = subprocess.Popen(["true"])
    gone.wait()
    dead = _stage(dst, host.upper(), gone.pid)  # host compared without case
    recycled = _stage(dst, host, os.getpid(), written=946684800.0)  # 2000-01-01
    _stage(dst, host, os.getpid(), tag="live")  # this run: alive, and started before it wrote
    _stage(dst, "elsewhere.example", gone.pid)
    assert hdb_sample.stale_stages(dst) == sorted([dead, recycled])


def test_a_symlinked_destination_is_locked_where_its_writers_lock_it(tmp_path, monkeypatch):
    """#2985: the lock is named after the root as given, as .qetl.io.hdb_lock names
    it, not after the symlink's target; only the stage sits beside the target."""
    (tmp_path / "volume" / "hdb").mkdir(parents=True)
    (tmp_path / "hdb").symlink_to(tmp_path / "volume" / "hdb")
    (tmp_path / "src" / "2026.11.19").mkdir(parents=True)
    locked: list[tuple[str, Path]] = []
    staged_in: list[Path] = []

    def run(_paths, _q, _env, argv, tag):
        if tag == "STAGED|":
            staged_in.append(Path(argv[-1]))
            return {"staged": []}
        return {"partitions": []}

    monkeypatch.setattr(hdb_sample, "with_interpreter", lambda _p: {})
    monkeypatch.setattr(hdb_sample, "q_interpreter", lambda _e: Path("q"))
    monkeypatch.setattr(hdb_sample, "_run", run)
    monkeypatch.setattr(hdb_sample, "_write_lock", lambda *a, **kw: locked.append((a[3], a[4])))
    hdb_sample.sample(
        _paths(tmp_path), tmp_path / "src", tmp_path / "hdb", ["quote"], [D19], 10, apply=True
    )
    assert locked == [("acquire", tmp_path / "hdb"), ("release", tmp_path / "hdb")]
    assert staged_in[0].parent == (tmp_path / "volume").resolve(), "staged beside the target"


def test_the_source_is_only_read(hdbs, tmp_path):
    src, dst, _ = hdbs
    before = _tree(src)
    _sample(tmp_path, src, dst, apply=True)
    assert _tree(src) == before


def test_a_fresh_destination_is_created(hdbs, tmp_path):
    src, _, q = hdbs
    fresh = tmp_path / "fresh"
    _sample(tmp_path, src, fresh, tables=("trade",), days=(D19,), limit=10, apply=True)
    assert len(_read(fresh, q, tmp_path)[("2026.11.19", "trade")]["rows"]) == 10


@pytest.mark.parametrize(
    ("into", "message"),
    [
        (".", "are the same directory"),
        ("2026.11.19", "is inside the source HDB"),
    ],
)
def test_overlapping_roots_are_refused(tmp_path, into, message):
    src = tmp_path / "hdb"
    (src / "2026.11.19").mkdir(parents=True)
    with pytest.raises(UqsError, match=message):
        hdb_sample.resolve_roots(src, src / into)


def test_a_source_inside_the_destination_is_refused(tmp_path):
    (tmp_path / "out" / "hdb").mkdir(parents=True)
    with pytest.raises(UqsError, match="is inside --into-hdb"):
        hdb_sample.resolve_roots(tmp_path / "out" / "hdb", tmp_path / "out")


def test_a_segmented_hdb_is_refused(tmp_path):
    (tmp_path / "hdb").mkdir()
    (tmp_path / "hdb" / "par.txt").write_text("/seg1\n")
    with pytest.raises(UqsError, match="segmented HDB"):
        hdb_sample.resolve_roots(tmp_path / "hdb", tmp_path / "out")


def test_a_destination_holding_other_files_is_refused(tmp_path):
    """CLIA3-14: a non-empty directory that is no HDB - a checkout, $HOME - took a sym
    file and partitions next to whatever was there."""
    (tmp_path / "hdb").mkdir()
    junk = tmp_path / "junk"
    (junk / "src").mkdir(parents=True)
    (junk / "README.md").write_text("x")
    with pytest.raises(UqsError, match="a directory holding other files, not an HDB"):
        hdb_sample.resolve_roots(tmp_path / "hdb", junk)
    (junk / "sym").write_bytes(b"")
    assert hdb_sample.resolve_roots(tmp_path / "hdb", junk)[1] == junk.resolve()
    (tmp_path / "empty").mkdir()
    (tmp_path / "empty" / ".DS_Store").write_text("")
    assert hdb_sample.resolve_roots(tmp_path / "hdb", tmp_path / "empty")[1].name == "empty"


# ------------------------------------------------------------------- the CLI


@pytest.fixture
def calls(monkeypatch, tmp_path):
    seen: list = []
    monkeypatch.setattr(cli_sample, "_paths", lambda: _paths(tmp_path))

    def sample(paths, src, dst, tables, days, limit, on_conflict=None, *, apply=False):
        seen.append({"tables": tables, "days": days, "limit": limit, "apply": apply})
        return {"source": str(src), "destination": str(dst), "limit": limit,
                "days": [], "tables": tables, "partitions": [], "applied": apply,
                "moved": [], "copied_rows": 0, "recovered": []}  # fmt: skip

    monkeypatch.setattr(cli_sample.hdb_sample, "sample", sample)
    return seen


ARGV = ["data", "sample", "--hdb", "/prod/hdb", "--into-hdb", "/tmp/rehearsal", "--date",
        "2026-11-19", "--table", "quote", "--table", "trade"]  # fmt: skip


def test_the_cli_plans_by_default(calls):
    result = CliRunner().invoke(cli.app, ARGV)
    assert result.exit_code == 0, result.output
    assert calls == [{"tables": ["quote", "trade"], "days": [D19], "limit": 1000, "apply": False}]
    assert "nothing was changed" in result.output


def test_an_applied_sample_needs_the_sources_state(calls, log_text):
    result = CliRunner().invoke(cli.app, [*ARGV, "--apply", "--yes"])
    said = log_text()
    assert result.exit_code == 2 and "--quiesced" in said and "--point-in-time" in said
    assert calls == []


def test_quiesced_is_refused_while_the_sources_lock_is_held(calls, tmp_path, log_text):
    src = tmp_path / "hdb"
    src.mkdir()
    (tmp_path / "hdb.write.lock").write_text("pid 1")
    argv = [*ARGV, "--apply", "--yes", "--quiesced"]
    argv[argv.index("/prod/hdb")] = str(src)
    result = CliRunner().invoke(cli.app, argv)
    assert result.exit_code == 1 and "write lock" in log_text()
    assert calls == []


def test_quiesced_reads_a_symlinked_sources_lock_beside_the_link(calls, tmp_path, log_text):
    """#2985: a writer given the link locks beside the link, not beside its target."""
    (tmp_path / "volume" / "hdb").mkdir(parents=True)
    (tmp_path / "hdb").symlink_to(tmp_path / "volume" / "hdb")
    (tmp_path / "hdb.write.lock").write_text("pid 1")
    argv = [*ARGV, "--apply", "--yes", "--quiesced"]
    argv[argv.index("/prod/hdb")] = str(tmp_path / "hdb")
    result = CliRunner().invoke(cli.app, argv)
    assert result.exit_code == 1 and "write lock" in log_text()
    assert calls == []


def _entry(path: Path, pid: int) -> None:
    """A lock-directory entry as the q coordinator writes it, owned by `pid` on this host."""
    path.mkdir(parents=True)
    (path / "owner").write_text(json.dumps({
        "pid": pid, "host": socket.gethostname().lower(), "pid_space": "", "proc_start": "",
        "started": "2026.12.19D10:00:00.000000000", "op": "backfill",
    }))  # fmt: skip


def _quiesced_argv(src: Path) -> list[str]:
    argv = [*ARGV, "--apply", "--yes", "--quiesced"]
    argv[argv.index("/prod/hdb")] = str(src)
    return argv


def test_quiesced_is_refused_while_a_live_claim_is_held(calls, tmp_path, log_text):
    """#3076: a backfill holds a claim, the root lock only for an instant: no lock file at all."""
    src = tmp_path / "hdb"
    src.mkdir()
    _entry(tmp_path / "hdb.write.claims" / "c.1.1", os.getppid())  # a live process
    result = CliRunner().invoke(cli.app, _quiesced_argv(src))
    assert result.exit_code == 1 and "a claim on it is held" in log_text()
    assert calls == []


def test_quiesced_is_not_refused_by_a_dead_holders_leftover_lock(calls, tmp_path):
    src = tmp_path / "hdb"
    src.mkdir()
    _entry(tmp_path / "hdb.write.lock", 2**22 + 12345)  # no such process
    result = CliRunner().invoke(cli.app, _quiesced_argv(src))
    assert result.exit_code == 0, result.output
    assert calls and calls[-1]["apply"] is True


def test_a_range_samples_each_whole_day(calls):
    argv = [a for a in ARGV if a not in ("--date", "2026-11-19")]
    result = CliRunner().invoke(cli.app, [*argv, "--from", "2026-11-19", "--to", "2026-11-22"])
    assert result.exit_code == 0, result.output
    assert calls[0]["days"] == [D19, D20, D21]


def test_json_names_the_range_as_every_document_does(calls):
    """#3088 item 37: the document carried only a `days` list, where every document
    names a range `range_from`/`range_to`, the end excluded."""
    argv = [a for a in ARGV if a not in ("--date", "2026-11-19")]
    result = CliRunner().invoke(
        cli.app, [*argv, "--from", "2026-11-19", "--to", "2026-11-22", "--json"]
    )
    doc = json.loads(result.stdout)
    assert (doc["range_from"], doc["range_to"]) == (
        "2026-11-19T00:00:00+00:00", "2026-11-22T00:00:00+00:00",
    )  # fmt: skip


def test_json_names_the_whole_days_last_samples_not_its_raw_window(calls):
    """`--days 2 --json` named now-2d .. now, where the days sampled are the two
    before today, midnight to midnight (#3246)."""
    argv = [a for a in ARGV if a not in ("--date", "2026-11-19")]
    result = CliRunner().invoke(cli.app, [*argv, "--days", "2", "--json"])
    assert result.exit_code == 0, result.output
    doc = json.loads(result.stdout)
    days = calls[0]["days"]
    assert len(days) == 2
    assert doc["range_from"] == f"{days[0].isoformat()}T00:00:00+00:00"
    assert doc["range_to"] == f"{(days[-1] + timedelta(days=1)).isoformat()}T00:00:00+00:00"


def test_json_without_yes_apply_is_refused(calls, monkeypatch):
    """#2229: --json never asks, even at a terminal that would say y."""
    argv = [*ARGV, "--apply", "--point-in-time", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    result = CliRunner().invoke(cli.app, argv, input="y\n")
    assert result.exit_code == 1
    doc = json.loads(result.stdout)
    assert doc["ok"] is False and "cannot ask for confirmation: add --yes to sample" in doc["error"]
    assert [c["apply"] for c in calls] == [False]


@pytest.mark.needs_kx_os
def test_the_sample_is_an_hdb_data_alter_can_rehearse_on(hdbs, tmp_path):
    """Criterion 8: the point of a sample - a migration rehearsed on it."""
    from uqs.stack import hdb_alter

    src, dst, q = hdbs
    _sample(tmp_path, src, dst, apply=True)
    paths = _paths(tmp_path)
    check = hdb_alter.run_local(
        paths, hdb_alter.Request(hdb=str(dst), table="quote", operation="check"), apply=False
    )
    assert check["exit_code"] == 0 and check["partitions_lacking"] == []
    assert len(check["shapes"]) == 1, "every sampled partition holds the one schema"
    done = hdb_alter.run_local(
        paths,
        hdb_alter.Request(hdb=str(dst), table="quote", operation="rename", value="bid=bid2"),
        apply=True,
    )
    assert done["applied"] is True and done["exit_code"] == 0
    row = _read(dst, q, tmp_path)[("2026.11.19", "quote")]["rows"][0]
    assert "bid2" in row and "bid" not in row and row["sym"] == "AUDUSD"


def test_another_destinations_stage_is_not_this_ones(tmp_path):
    """V7: a glob metacharacter in the name, or a sibling destination named like a stage."""
    host = socket.gethostname()
    gone = subprocess.Popen(["true"])
    gone.wait()
    sibling = tmp_path / f"a.sample-{host}-1-x"  # a destination of its own
    theirs = _stage(sibling, host, gone.pid)
    _stage(tmp_path / "a[1]", host, gone.pid)
    assert hdb_sample.stale_stages(tmp_path / "a") == []
    assert hdb_sample.stale_stages(tmp_path / "a?") == []
    assert hdb_sample.stale_stages(sibling) == [theirs]


def test_a_refused_lock_leaves_no_destination_directory(tmp_path, monkeypatch):
    """V19: the destination is made after the lock is taken."""
    (tmp_path / "src" / "2026.11.19").mkdir(parents=True)

    def lock(*_a, **_kw):
        raise hdb_sample.UqsError("write lock held")

    monkeypatch.setattr(hdb_sample, "with_interpreter", lambda _p: {})
    monkeypatch.setattr(hdb_sample, "q_interpreter", lambda _e: Path("q"))
    monkeypatch.setattr(hdb_sample, "_run", lambda *a, **k: {"partitions": []})
    monkeypatch.setattr(hdb_sample, "_write_lock", lock)
    with pytest.raises(hdb_sample.UqsError, match="write lock held"):
        hdb_sample.sample(
            _paths(tmp_path), tmp_path / "src", tmp_path / "new", ["quote"], [D19], 10, apply=True
        )
    assert not (tmp_path / "new").exists()


def test_sampling_no_tables_is_a_usage_error(tmp_path):
    with pytest.raises(UqsUsageError, match="name the tables to sample"):
        _sample(tmp_path, tmp_path / "a", tmp_path / "b", tables=())


@pytest.mark.parametrize("apply", [False, True])
def test_a_torn_or_misread_side_is_refused_not_sampled(hdbs, tmp_path, apply):
    """A source partition with a short column was sampled with nulls, a source position past
    its sym file as the blank symbol, and a destination whose sym file was gone got a new one
    from the sample, by which its stored rows then read as other symbols."""
    src, dst, q = hdbs
    _sample(tmp_path, src, dst, days=(D20,), tables=("quote",), apply=True)
    held = (dst / "sym").read_bytes()
    (dst / "sym").unlink()
    with pytest.raises(UqsError, match=r"the destination - hdb: the sym file holds 0 entries"):
        _sample(tmp_path, src, dst, days=(D19,), tables=("quote",), apply=apply)
    assert not (dst / "sym").exists()
    (dst / "sym").write_bytes(held)

    sym = (src / "sym").read_bytes()
    _run(q, f'f:hsym `$"{src}/sym"; f set 1#get f; exit 0', tmp_path)
    with pytest.raises(UqsError, match=r"quote\.\w+ on 2026\.11\.19 needs \d+ entries of `sym"):
        _sample(tmp_path, src, dst, days=(D19,), tables=("quote",), apply=apply)
    (src / "sym").write_bytes(sym)

    cut = f'f:hsym `$"{src}/2026.11.19/quote/bid"; v:get f; v:-9_v til count v; hdel f; f set v'
    _run(q, f"{cut}; exit 0", tmp_path)
    with pytest.raises(UqsError, match=r"different lengths \(sym 5000, bid 4991\)"):
        _sample(tmp_path, src, dst, days=(D19,), tables=("quote",), apply=apply)
    assert not (dst / "2026.11.19").exists()
