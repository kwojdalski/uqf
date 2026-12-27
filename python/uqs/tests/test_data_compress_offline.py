"""`uqs data compress --offline`, end to end on a real q: KDB-X and PeachQ.

Each case builds a small synthetic HDB - four days of `deal_a` (time, a `p#sym`
column and a float), and a `deal_n` with a nested column - and runs the command's
engine (scripts/hdb/compress_offline.q) through stack/hdb_compress_offline.py.
What a run does to the HDB is read back by q: every column decoded, and the
algorithm its file reports, before and after.

A step that cannot be reached from outside - a source changed in the middle of
a column, a process killed between the backup and the install, a stop file that
appears while a column is written - is reached through the engine's hooks
(`.qcmpo.hook`): a wrapper script loads the engine, replaces one hook and then
runs the real main, so everything between the hooks is the code under test.
"""

from __future__ import annotations

import json
import signal
import subprocess
from datetime import date, timedelta
from pathlib import Path
from typing import Any, cast

import pytest
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.cli.common import shared
from uqs.cli.common.shared import app
from uqs.cli.data import compress_offline, compress_offline_show, hdb_scope
from uqs.paths import UqsError, UqsPaths
from uqs.stack import hdb_compress_offline as engine
from uqs.stack import q_child

ROOT = Path(__file__).resolve().parents[3]
DAYS = [date(2026, 11, 17), date(2026, 11, 18), date(2026, 11, 19), date(2026, 11, 20)]

BUILD = r"""
r:hsym `$getenv`HDB;
mk:{[r;d]
    n:500;
    `deal_a set `sym xasc ([] time:(`timestamp$d)+til n; sym:n#`AAA`BBB`CCC; px:`float$til n);
    .Q.dpft[r;d;`sym;`deal_a];
    `deal_n set ([] time:(`timestamp$d)+til n; tags:n#(enlist "a";"bc";"def"));
    .Q.dpft[r;d;`time;`deal_n];
    };
mk[r] each 2026.11.17 2026.11.18 2026.11.19 2026.11.20;
exit 0
"""

#: Every column of every partition as JSON lines: its file's compression algorithm
#: (0 for none) and its values, enumerations decoded against the root's sym file.
READ = r"""
root:hsym `$getenv`HDB;
dec:{[root;v] $[(type v) within 20 76; (get ` sv root,key v) `long$v; v]};
parts:asc "D"$k where (k:string key root) like "2*";
{[root;d]
    {[root;d;t]
        dir:.Q.par[root;d;t];
        {[dir;d;t;c]
            f:` sv dir,c;
            h:-21!f;
            k:string[d],"/",string[t],"/",string c;
            -1 .j.j `k`alg`v`blk`lvl!(k;$[count h;h`algorithm;0];dec[root] get f;
                $[count h;h`logicalBlockSize;0];$[count h;h`zipLevel;0]);
            }[dir;d;t] each get ` sv dir,`.d;
        }[root;d] each `deal_a`deal_n;
    }[root] each parts;
exit 0
"""

#: A wrapper that replaces hooks, then runs the real main. @HOOKS@ is the test's.
WRAPPER = r"""
\l scripts/hdb/compress_offline.q
@HOOKS@
\l scripts/hdb/compress_offline_main.q
"""


def activity_db(tmp_path, monkeypatch):
    """The activity history in a file of this test's own, never the checkout's output/."""
    monkeypatch.setenv("UQF_FRONTEND_ACTIVITY_DB", str(tmp_path / "activity.sqlite3"))


@pytest.fixture(autouse=True)
def own_activity_db(tmp_path, monkeypatch):
    activity_db(tmp_path, monkeypatch)


@pytest.fixture(params=["kdbx", "peachq"])
def q(request, monkeypatch) -> tuple[str, Path]:
    """The interpreter this case runs on, and put where uqs finds it (QCMD)."""
    binary = Path(request.getfixturevalue(request.param))
    monkeypatch.setenv("QCMD", str(binary))
    if request.param == "kdbx":
        monkeypatch.setenv("QHOME", str(Path.home() / ".kx"))
    return request.param, binary


def _run_q(binary: Path, script: Path, env: dict[str, str]) -> str:
    out = subprocess.run(
        [str(binary), str(script), "-q"], capture_output=True, text=True, timeout=120,
        stdin=subprocess.DEVNULL, check=False, env=env, cwd=ROOT,
    )  # fmt: skip
    assert out.returncode == 0, out.stdout + out.stderr
    return out.stdout


@pytest.fixture
def hdb(q, tmp_path, monkeypatch) -> Path:
    import os

    root = tmp_path / "hdb"
    env = {**os.environ, "HDB": str(root)}
    script = tmp_path / "build.q"
    script.write_text(BUILD)
    _run_q(q[1], script, env)
    (tmp_path / "scratch").mkdir()
    return root


def snapshot(q, root: Path, tmp: Path) -> dict[str, tuple[Any, ...]]:
    """{partition/table/column: (algorithm, values, block size, level)} read by q."""
    import os

    script = tmp / "read.q"
    script.write_text(READ)
    out = _run_q(q[1], script, {**os.environ, "HDB": str(root)})
    docs = [json.loads(line) for line in out.splitlines() if line.startswith("{")]
    return {d["k"]: (d["alg"], d["v"], d["blk"], d["lvl"]) for d in docs}


def _paths(tmp: Path) -> UqsPaths:
    return UqsPaths(
        repo_root=ROOT, torqhome=ROOT / "lib" / "torq",
        torqapphome=ROOT / "lib" / "torq-finance-starter-pack", torqdata=tmp / "output",
        scripts_dir=ROOT / "scripts", orchestrator_dir=ROOT / "python" / "uqs", runtime="uqf",
    )  # fmt: skip


def req_for(root: Path, tmp: Path, **kw: Any) -> engine.Request:
    base: dict[str, Any] = {
        "root": root, "tables": ("deal_a",), "first": DAYS[0], "last": DAYS[1],
        "tmp_dir": tmp / "scratch",
    }  # fmt: skip
    return engine.Request(**{**base, **kw})


def hooked(monkeypatch, tmp: Path, hooks: str) -> None:
    """Run the engine through a wrapper that has replaced hooks."""
    wrapper = tmp / "wrapper.q"
    wrapper.write_text(WRAPPER.replace("@HOOKS@", hooks))
    monkeypatch.setattr(engine, "SCRIPT", wrapper)


def algs(snap, partition: str, table: str) -> dict[str, int]:
    return {k.split("/")[2]: v[0] for k, v in snap.items() if k.startswith(f"{partition}/{table}/")}


def values(snap) -> dict[str, object]:
    return {k: v[1] for k, v in snap.items()}


# ----------------------------------------------------------------------- apply and rerun


def test_apply_compresses_every_selected_column_and_keeps_every_value(q, hdb, tmp_path):
    before = snapshot(q, hdb, tmp_path)
    assert {a for k, v in before.items() for a in [v[0]]} == {0}
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert res["state"] == "completed"
    after = snapshot(q, hdb, tmp_path)
    assert values(after) == values(before), "decoded values are what they were"
    assert algs(after, "2026.11.17", "deal_a") == {"time": 2, "sym": 2, "px": 2}
    assert algs(after, "2026.11.18", "deal_a") == {"time": 2, "sym": 2, "px": 2}
    assert set(algs(after, "2026.11.19", "deal_a").values()) == {0}, "the range ends before it"
    assert set(algs(after, "2026.11.17", "deal_n").values()) == {0}, "another table: untouched"
    tot = engine.totals(res["rows"])
    assert tot["columns"] == {"converted": 6} and tot["bytes_after"] < tot["bytes_before"]
    assert [p["state"] for p in engine.partitions(res["rows"])] == ["completed", "completed"]
    assert not list((tmp_path / "scratch").rglob("*.tmp")), "no half-written journal left"
    # a finished column leaves no journal entry, so the journal never grows (#3405 OPSSCR3-10)
    assert not list((tmp_path / "scratch").rglob("journal/*.json")), "only unfinished work kept"
    assert not list(Path(f"{hdb}.staging").rglob("compress/*")), (
        "a finished install leaves no marker"
    )


def test_a_rerun_skips_what_is_at_the_target_and_touches_nothing(q, hdb, tmp_path):
    engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    stamps = {p: p.stat().st_mtime_ns for p in hdb.rglob("*") if p.is_file()}
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert res["state"] == "completed"
    assert engine.totals(res["rows"])["columns"] == {"skipped": 6}
    assert {p: p.stat().st_mtime_ns for p in hdb.rglob("*") if p.is_file()} == stamps


def test_a_codec_is_checked_in_the_file_it_wrote_not_assumed(q, hdb, tmp_path):
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, algo="qipc", blocksize=16, level=0))
    assert res["state"] == "completed"
    after = snapshot(q, hdb, tmp_path)
    assert set(algs(after, "2026.11.17", "deal_a").values()) == {1}


def test_a_q_behind_a_wrapper_is_not_taken_for_orphaned(q, hdb, tmp_path, monkeypatch):
    """QCMD may be a script that does not exec: the q's parent is then the script, and a run
    that looked for uqs there stopped at once, "ok", having done nothing."""
    wrapper = tmp_path / "q-wrapper.sh"
    wrapper.write_text(f'#!/bin/sh\n"{q[1]}" "$@"\n')
    wrapper.chmod(0o755)
    monkeypatch.setenv("QCMD", str(wrapper))
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert res["state"] == "completed" and {r["state"] for r in res["rows"]} == {"converted"}


def test_a_signal_ends_the_run_before_the_next_column_and_waits_for_the_q(
    q, hdb, tmp_path, monkeypatch
):
    """A SIGTERM to uqs alone left the q rewriting the HDB, its claims held; a Ctrl-C
    ended the q in the middle of a swap."""
    before = snapshot(q, hdb, tmp_path)
    # once: a second signal ends the q at once, and a slow machine reports two columns before the
    # q has seen the first
    first = [signal.SIGTERM]
    monkeypatch.setattr(
        compress_offline_show, "progress", lambda row: first and signal.raise_signal(first.pop())
    )
    hooked(monkeypatch, tmp_path, '.qcmpo.hook[`copied]:{[c] system "sleep 0.5"};')
    r = offline(hdb, tmp_path, "--apply", "--yes", "--quiesced")
    assert r.exit_code == 130, r.output
    assert "interrupted by a signal" in r.output
    after = snapshot(q, hdb, tmp_path)
    assert values(after) == values(before)
    assert 1 <= sum(a > 0 for part in ("deal_a", "deal_n") for d in ("2026.11.17", "2026.11.18")
                    for a in algs(after, d, part).values()) <= 2  # fmt: skip
    assert not list(tmp_path.glob("hdb.write.claims/c.*")), "and its claims are given up"
    monkeypatch.undo()
    monkeypatch.setenv("QCMD", str(q[1]))
    activity_db(tmp_path, monkeypatch)
    again = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert again["state"] == "completed" and values(snapshot(q, hdb, tmp_path)) == values(before)


def test_a_range_that_holds_no_partition_completes_with_nothing_to_do(q, hdb, tmp_path):
    """OPSSCR-6: its plan had no rows, and reading their states was q's 'type."""
    before = snapshot(q, hdb, tmp_path)
    early = DAYS[0] - timedelta(days=10)
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, first=early, last=early))
    assert res["state"] == "completed" and res["rows"] == []
    assert snapshot(q, hdb, tmp_path) == before


# --------------------------------------------------------------------------- the newest


def test_the_newest_partition_is_refused_even_when_named_alone(q, hdb, tmp_path):
    before = snapshot(q, hdb, tmp_path)
    for kw in ({"first": DAYS[3], "last": DAYS[3]}, {"first": DAYS[0], "last": DAYS[3]}):
        with pytest.raises(UqsError, match="newest partition 2026.11.20 is never compressed"):
            engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, **kw))
    assert snapshot(q, hdb, tmp_path) == before


def test_a_range_with_no_end_leaves_the_newest_partition_out(q, hdb, tmp_path):
    """CLIA3-2: `--from D` alone was always refused, the open end taking in the newest
    partition; it now selects every day from D but the newest, as --older-than does."""
    r = offline(hdb, tmp_path, "--from", "2026-11-18", "--json")
    assert r.exit_code == 0, r.output
    parts = [p["partition"] for p in json.loads(r.stdout)["partitions"]]
    assert parts == ["2026.11.18", "2026.11.19"]


# ---------------------------------------------------------------------------- stopping


def test_a_stop_file_ends_the_run_before_the_next_column_with_the_state_stopped(
    q, hdb, tmp_path, monkeypatch
):
    stop = tmp_path / "stop-now"
    hooked(
        monkeypatch,
        tmp_path,
        ".qcmpo.n:0;"
        f'.qcmpo.hook[`copied]:{{[c] .qcmpo.n+:1; if[.qcmpo.n=2; system "touch {stop}"]}};',
    )
    before = snapshot(q, hdb, tmp_path)
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, stop_file=stop))
    assert res["state"] == "stopped" and "stop file" in res["reason"]
    states = [r["state"] for r in res["rows"]]
    assert states == ["converted", "converted"] + ["stopped"] * 4
    after = snapshot(q, hdb, tmp_path)
    assert values(after) == values(before)
    assert sorted(set(algs(after, "2026.11.17", "deal_a").values())) == [0, 2]
    # the rerun resumes: the two done are skipped, the rest converted
    stop.unlink()
    hooked(monkeypatch, tmp_path, "")
    again = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, stop_file=stop))
    assert engine.totals(again["rows"])["columns"] == {"skipped": 2, "converted": 4}


def test_a_stop_time_already_passed_stops_before_the_first_column(q, hdb, tmp_path):
    from datetime import UTC, datetime

    before = snapshot(q, hdb, tmp_path)
    past = datetime(2020, 1, 1, tzinfo=UTC)
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, stop_at=past))
    assert res["state"] == "stopped" and res["reason"] == "the stop time has passed"
    assert {r["state"] for r in res["rows"]} == {"stopped"}
    assert snapshot(q, hdb, tmp_path) == before


# ------------------------------------------------------------------ failure, untouched


def test_a_source_changed_while_its_copy_was_made_is_abandoned_untouched(
    q, hdb, tmp_path, monkeypatch
):
    victim = hdb / "2026.11.17" / "deal_a" / "px"
    hooked(
        monkeypatch,
        tmp_path,
        '.qcmpo.hook[`copied]:{[c] if["px"~string c`column; '
        f'system "touch -t 202001010101 {victim}"]}};',
    )
    before = snapshot(q, hdb, tmp_path)
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert res["state"] == "failed"
    failed = [r for r in res["rows"] if r["state"] == "failed"]
    assert [r["column"] for r in failed] == ["px"] and "changed while the copy was made" in failed[
        0
    ]["error"]
    assert {r["state"] for r in res["rows"][3:]} == {"pending"}, (
        "the run stops at the first failure"
    )
    after = snapshot(q, hdb, tmp_path)
    assert values(after) == values(before)
    assert after["2026.11.17/deal_a/px"][0] == 0, "the source was not replaced"
    assert not list((tmp_path / "scratch").glob("*/work/*")), "the abandoned copy is deleted"
    entry = json.loads(
        next((tmp_path / "scratch").glob("*/journal/deal_a.2026.11.17.px.json")).read_text()
    )
    assert entry["state"] == "failed"


def test_a_table_that_keeps_changing_under_the_plan_is_listed_changed_and_left_alone(
    q, hdb, tmp_path, monkeypatch
):
    # a directory identity that never holds still: the plan lists the table as changed and goes on
    hooked(monkeypatch, tmp_path, ".qcmpo.stamp:{[t] string .z.p};")
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert res["state"] == "completed"
    assert engine.totals(res["rows"])["columns"] == {"changed": 6}
    assert all("writer replaced it" in r["error"] for r in res["rows"])
    assert set(algs(snapshot(q, hdb, tmp_path), "2026.11.17", "deal_a").values()) == {0}


def test_a_real_writer_swapping_the_table_never_fails_the_plan(q, hdb, tmp_path):
    import shutil
    import threading
    import time

    live = hdb / "2026.11.17" / "deal_a"
    # the writer's own swap (io_hdb_staging.q): the live copy is retired into <root>.staging/old
    old = Path(f"{hdb}.staging") / "old" / "2026.11.17" / "deal_a"
    spare = tmp_path / "spare"
    old.parent.mkdir(parents=True)
    shutil.copytree(live, spare)
    stop = threading.Event()

    def swap() -> None:
        while not stop.is_set():
            live.rename(old)
            time.sleep(0.004)
            spare.rename(live)
            shutil.copytree(old, spare)
            shutil.rmtree(old)
            time.sleep(0.02)

    t = threading.Thread(target=swap)
    t.start()
    try:
        for _ in range(6):
            doc = engine.plan(_paths(tmp_path), req_for(hdb, tmp_path))
            mine = [r for r in doc["rows"] if r["partition"] == "2026.11.17"]
            # `absent` when both looks land between renames: nothing is touched, a rerun takes it
            assert {r["state"] for r in mine} <= {"todo", "changed", "absent"}, mine
    finally:
        stop.set()
        t.join()


def test_a_table_that_is_not_there_is_not_looked_at_twice(q, hdb, tmp_path, monkeypatch):
    log = tmp_path / "looks.txt"
    hooked(
        monkeypatch,
        tmp_path,
        ".qcmpo.stamp0:.qcmpo.stamp;"
        f' .qcmpo.stamp:{{[t] h:hopen hsym `$"{log}"; h "x\\n"; hclose h; .qcmpo.stamp0 t}};',
    )
    req = req_for(hdb, tmp_path, tables=("deal_a", "nosuch", "nope"))
    doc = engine.plan(_paths(tmp_path), req)
    assert {r["state"] for r in doc["rows"] if r["table"] != "deal_a"} == {"absent"}
    # two days of the one table that is there, a look before and one after each; none for the absent
    assert len(log.read_text().split()) == 4


def test_a_table_with_an_empty_dot_d_is_planned_not_a_type_error(q, hdb, tmp_path):
    script = tmp_path / "empty_d.q"
    script.write_text('(hsym `$(getenv`HDB),"/2026.11.18/deal_a/.d") set `symbol$(); exit 0')
    import os

    _run_q(q[1], script, {**os.environ, "HDB": str(hdb)})
    doc = engine.plan(_paths(tmp_path), req_for(hdb, tmp_path))
    assert doc["rows"], "the plan returned, rather than dying on the empty table"


def test_a_date_directory_that_cannot_be_entered_fails_the_run(q, hdb, tmp_path):
    day = hdb / "2026.11.17"
    day.chmod(0)
    try:
        with pytest.raises(UqsError):
            engine.plan(_paths(tmp_path), req_for(hdb, tmp_path))
    finally:
        day.chmod(0o755)


def test_a_run_whose_every_column_was_replaced_meanwhile_is_not_ok(q, hdb, tmp_path, monkeypatch):
    hooked(monkeypatch, tmp_path, ".qcmpo.stamp:{[t] string .z.p};")
    r = offline(hdb, tmp_path, "--apply", "--yes", "--quiesced", "--json")
    assert r.exit_code == 1, r.output
    doc = json.loads(r.stdout)
    assert doc["ok"] is False and "replaced by a writer" in doc["reason"]


def test_a_column_that_cannot_be_read_still_fails_the_run(q, hdb, tmp_path):
    victim = hdb / "2026.11.17" / "deal_a" / "px"
    victim.chmod(0)
    try:
        with pytest.raises(UqsError):
            engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    finally:
        victim.chmod(0o644)


def test_too_little_free_space_fails_the_column_before_anything_is_written(q, hdb, tmp_path):
    before = snapshot(q, hdb, tmp_path)
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, reserve_bytes=10**15))
    assert res["state"] == "failed"
    assert "not enough free space" in res["rows"][0]["error"]
    assert snapshot(q, hdb, tmp_path) == before
    assert not list((tmp_path / "scratch").rglob("journal/*")), "nothing journaled: nothing started"


# --------------------------------------------------------------- an interrupted install


def test_an_interrupted_install_is_refused_on_rerun_with_its_paths_and_the_fix_works(
    q, hdb, tmp_path, monkeypatch
):
    hooked(monkeypatch, tmp_path, '.qcmpo.hook[`moved]:{[c] if["px"~string c`column; exit 3]};')
    before = snapshot(q, hdb, tmp_path)
    with pytest.raises(UqsError):
        engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    live = hdb / "2026.11.17" / "deal_a" / "px"
    assert not live.exists(), "killed between the backup and the install"
    scratch = next((tmp_path / "scratch").glob("uqs-compress-*"))
    backup = scratch / "backup" / "2026.11.17" / "deal_a" / "px"
    assert backup.exists()
    # the HDB's writers learn of the unfinished install from beside the HDB's staging area, not
    # from the scratch, and not from the table directory (KDB-X refuses a stray file in one)
    marker = Path(f"{hdb}.staging") / "compress" / "2026.11.17.deal_a"
    # the entry, the HDB, and the entry from the HDB: what a copy or a moved directory finds it by
    entry, root, relative = marker.read_text().splitlines()
    assert Path(entry).name == "deal_a.2026.11.17.px.json" and Path(root) == hdb.resolve()
    assert relative.startswith("../") and (hdb / relative).samefile(entry)
    assert not (hdb / "2026.11.17" / "deal_a" / ".compress_journal").exists()

    monkeypatch.undo()  # the real engine, no hooks
    activity_db(tmp_path, monkeypatch)  # undo removed it too
    monkeypatch.setenv("QCMD", str(q[1]))
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert res["state"] == "recovery-required" and res["rows"] == []
    (stuck,) = res["interrupted"]
    assert stuck["column"] == "px" and stuck["files"] == [
        {"live": str(live), "backup": str(backup), "backup_present": True}
    ]
    report = engine.plan(_paths(tmp_path), req_for(hdb, tmp_path))
    assert [u["column"] for u in report["interrupted"]] == ["px"]

    backup.replace(live)  # the documented fix: put the original back, drop the entry
    Path(stuck["journal"]).unlink()
    fixed = snapshot(q, hdb, tmp_path)
    assert values(fixed) == values(before) and fixed["2026.11.17/deal_a/px"][0] == 0
    done = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert done["state"] == "completed"
    assert values(snapshot(q, hdb, tmp_path)) == values(before)


def _journal_states(tmp_path) -> list[str]:
    scratch = next((tmp_path / "scratch").glob("uqs-compress-*"))
    return [json.loads(f.read_text())["state"] for f in (scratch / "journal").glob("*.json")]


#: Another process's append to a column file, in q.
APPEND = '{[f] v:get f; f set (`#v),1#v} hsym `$.qcmpo.tdir[c`root;c`partition;c`table],"/px"'


def test_a_row_appended_just_before_a_column_is_moved_is_kept(q, hdb, tmp_path, monkeypatch):
    """After the last comparison and before the move: the row went with the backup."""
    hooked(
        monkeypatch,
        tmp_path,
        f'.qcmpo.hook[`installing]:{{[c] if["px"~string c`column; {APPEND}]}};',
    )
    before = snapshot(q, hdb, tmp_path)["2026.11.17/deal_a/px"][1]
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    (failed,) = [r for r in res["rows"] if r["state"] == "failed"]
    assert res["state"] == "failed" and "it was put back as it is" in failed["error"]
    after = snapshot(q, hdb, tmp_path)["2026.11.17/deal_a/px"]
    assert after[1] == before + before[:1] and after[0] == 0, "with the row, and not compressed"
    assert _journal_states(tmp_path) == ["failed"], "nothing is left to recover"
    assert not list(Path(f"{hdb}.staging").rglob("compress/*")), "and no writer is held off"


def test_rows_written_where_a_column_was_moved_from_join_it(q, hdb, tmp_path, monkeypatch):
    """An append that found no file made one, and the install went over it."""
    live = hdb / "2026.11.17" / "deal_a" / "px"
    hooked(
        monkeypatch,
        tmp_path,
        f'.qcmpo.hook[`moved]:{{[c] if["px"~string c`column; (hsym `$"{live}") set 7 8f]}};',
    )
    before = snapshot(q, hdb, tmp_path)["2026.11.17/deal_a/px"][1]
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert res["state"] == "failed" and _journal_states(tmp_path) == ["failed"]
    after = snapshot(q, hdb, tmp_path)["2026.11.17/deal_a/px"]
    assert after[1] == before + [7, 8] and after[0] == 0


def test_the_marker_is_dropped_after_the_journal_says_installed_never_before(
    q, hdb, tmp_path, monkeypatch
):
    """A kill at the marker's removal leaves the journal `installed` (writers enter only then)."""
    hooked(
        monkeypatch,
        tmp_path,
        ".qcmpo.rm0:.qcmpo.rm; "
        '.qcmpo.rm:{[x] if[x like "*.staging/compress/*"; exit 3]; .qcmpo.rm0 x};',
    )
    with pytest.raises(UqsError):
        engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    assert _journal_states(tmp_path) == ["installed"], (
        "the journal said installed before the marker went"
    )
    assert (Path(f"{hdb}.staging") / "compress" / "2026.11.17.deal_a").exists()


def test_a_journal_that_cannot_say_installed_leaves_the_marker_standing(
    q, hdb, tmp_path, monkeypatch
):
    """Disk full at `installed`: the entry still says installing, so the marker stays."""
    hooked(
        monkeypatch,
        tmp_path,
        ".qcmpo.journal0:.qcmpo.journal; "
        '.qcmpo.journal:{[c;d;t;col;f] if["installed"~f`state; \'"journal: No space"]; '
        ".qcmpo.journal0[c;d;t;col;f]};",
    )
    try:
        engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    except UqsError:
        pass
    assert "installing" in _journal_states(tmp_path)
    assert (Path(f"{hdb}.staging") / "compress" / "2026.11.17.deal_a").exists()


# ------------------------------------------------------------------------ codecs, nested


def test_a_codec_this_q_cannot_write_is_refused_by_name_never_replaced_by_gzip(q, hdb, tmp_path):
    before = snapshot(q, hdb, tmp_path)
    try:
        res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, algo="snappy", level=0))
    except UqsError as exc:
        assert "snappy" in str(exc) and "cannot be written" in str(exc)
        assert snapshot(q, hdb, tmp_path) == before
        return
    # PeachQ v0.94.20261216 writes snappy too: either q writes what was asked.
    assert res["state"] == "completed", "a q with the library writes snappy, as asked"
    after = snapshot(q, hdb, tmp_path)
    assert set(algs(after, "2026.11.17", "deal_a").values()) == {3}
    assert values(after) == values(before)


def test_a_nested_column_is_written_in_kx_layout(q, hdb, tmp_path):
    """c and c#, on KDB-X and on PeachQ v0.94 (v0.92 wrote c alone, and the engine refused it)."""
    before = snapshot(q, hdb, tmp_path)
    files = {p.name for p in (hdb / "2026.11.17" / "deal_n").iterdir()}
    assert {"tags", "tags#"} <= files
    req = req_for(hdb, tmp_path, tables=("deal_a", "deal_n"))
    res = engine.apply(_paths(tmp_path), req)
    assert res["state"] == "completed", [r for r in res["rows"] if r["state"] != "pending"]
    after = snapshot(q, hdb, tmp_path)
    assert values(after) == values(before)
    assert after["2026.11.17/deal_n/tags"][0] == 2
    assert {p.name for p in (hdb / "2026.11.17" / "deal_n").iterdir()} == files, "c and c#, as KX"


# ------------------------------------------------------------------------- the claims


def test_each_table_partition_is_claimed_while_it_is_worked_on(q, hdb, tmp_path, monkeypatch):
    seen = tmp_path / "claims.txt"
    reg = f"{hdb}.write.claims"
    hook = (
        ".qcmpo.seen:();.qcmpo.hook[`copied]:{[c] "
        f'es:string key hsym `$"{reg}"; '
        f'.qcmpo.seen,:raze {{[e] read0 hsym `$"{reg}/",e,"/resources"}} each es; '
        f'(hsym `$"{seen}") 0: .qcmpo.seen}};'
    )
    hooked(monkeypatch, tmp_path, hook)
    engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, tables=("deal_a",)))
    held = set(seen.read_text().split())
    assert held == {"deal_a/2026.11.17", "deal_a/2026.11.18"}
    assert not Path(reg).exists(), "the register goes with the last claim"


def test_the_engine_loads_the_coordinators_modules_as_lock_q_does():
    from uqs.stack.hdb_migrate import LOCK_MODULES

    q = (ROOT / "scripts" / "hdb" / "compress_offline.q").read_text()
    loaded = [ln.removeprefix("\\l ") for ln in q.splitlines() if ln.startswith("\\l ")]
    # and the managed run's policy reader, for each column's codec and age (#3374), and what
    # tells it uqs wants it to stop
    assert loaded == [
        *LOCK_MODULES, "scripts/processes/torq_compress_survey.q", "scripts/hdb/stop_signal.q"
    ]  # fmt: skip


# ------------------------------------------------------------------------ the command


@pytest.fixture
def said(monkeypatch) -> list[str]:
    """What the command refused with, as the log would carry it."""
    messages: list[str] = []

    class Log:
        def error(self, message, *args):
            messages.append(str(message).format(*args))

        def __getattr__(self, _name):
            return lambda *a, **k: None

    monkeypatch.setattr(shared, "log", Log())
    return messages


def cli(*argv: str, **env: str):
    return CliRunner().invoke(app, ["data", "compress", *argv], env={"COLUMNS": "300", **env})


def offline(hdb: Path, tmp: Path, *argv: str):
    """`data compress --offline` on the synthetic HDB, 17th to the 18th unless told."""
    window = ("--from", "2026-11-17", "--to", "2026-11-19")
    args = ["--offline", "--hdb", str(hdb), "--table", "deal_a", "--tmp-dir", str(tmp / "scratch")]
    return cli(
        *args,
        *(argv if any(a.startswith(("--from", "--date")) for a in argv) else (*window, *argv)),
    )


def tree(root: Path) -> dict[str, int]:
    return {str(p): p.stat().st_mtime_ns for p in root.rglob("*")}


def test_a_preview_names_whole_days_start_included_end_excluded_and_writes_nothing(
    q, hdb, tmp_path
):
    before = (tree(hdb), tree(tmp_path / "scratch"))
    r = offline(hdb, tmp_path, "--json")
    assert r.exit_code == 0, r.output
    doc = json.loads(r.stdout)
    assert doc["mode"] == "preview" and doc["newest_partition"] == "2026.11.20"
    assert [p["partition"] for p in doc["partitions"]] == ["2026.11.17", "2026.11.18"]
    assert doc["totals"]["columns_to_compress"] == 6
    named = {w["what"]: w["path"] for w in doc["writes"]}
    assert set(named) == {"scratch", "journal", "lock", "claims", "hdb"}
    assert named["journal"].startswith(named["scratch"]) and named["claims"].endswith(
        ".write.claims"
    )
    assert (tree(hdb), tree(tmp_path / "scratch")) == before, "a preview writes nothing"
    one = json.loads(offline(hdb, tmp_path, "--date", "2026-11-18", "--json").stdout)
    assert [p["partition"] for p in one["partitions"]] == ["2026.11.18"]
    assert offline(hdb, tmp_path, "--from", "2026-11-17T06:00", "--to", "2026-11-19").exit_code != 0


def test_a_table_in_none_of_the_selected_partitions_is_refused_by_name(q, hdb, tmp_path, said):
    """CLIA3-17: a misspelled --table was planned as absent everywhere, and --apply said
    "nothing to do", exit 0."""
    args = ["--offline", "--hdb", str(hdb), "--table", "deal_typo", "--tmp-dir",
            str(tmp_path / "scratch"), "--from", "2026-11-17", "--to", "2026-11-19"]  # fmt: skip
    for extra in ([], ["--apply", "--quiesced", "--yes"]):
        said.clear()
        assert cli(*args, *extra).exit_code != 0
        assert "holds deal_typo in none of the 2 selected partition(s)" in " ".join(said)


def test_older_than_offline_selects_by_the_policys_age_and_leaves_the_newest_alone(
    q, hdb, tmp_path
):
    """TWINS3-2 (#3374): --older-than was refused offline, which read no policy. It now
    means what it means to the managed run: an age on top of the policy's minimum age
    (the tree's default row here, 7 days), counted from today as TorQ counts it."""
    n = _age(DAYS[1])
    args = ("--offline", "--hdb", str(hdb), "--table", "deal_a", "--tmp-dir",
            str(tmp_path / "scratch"), "--json")  # fmt: skip
    r = cli(*args, "--older-than", f"{n}d")
    assert r.exit_code == 0, r.output
    doc = json.loads(r.stdout)
    by = {p["partition"]: (p["to_compress"], p["held"]) for p in doc["partitions"]}
    assert by == {"2026.11.17": (3, 0), "2026.11.18": (3, 0), "2026.11.19": (0, 3)}, (
        "younger than --older-than: held; the newest partition is never selected"
    )
    assert doc["codec"] == {"algo": None, "blocksize": None, "level": None}


# ---------------------------------------------------------------- the compression policy

#: deal_a's policy: px at level 9 in 2^17 blocks, sym left raw, the rest the table's row.
POLICY = """table,minage,column,calgo,cblocksize,clevel
default,7,default,2,16,6
deal_a,@AGE@,default,2,16,6
deal_a,@AGE@,px,2,17,9
deal_a,@AGE@,sym,0,0,0
"""


def _age(day: date) -> int:
    """A partition's age as TorQ counts it: today (q's .z.D, the local date) minus its day."""
    return (date.today() - day).days


def policy(tmp: Path, minage: int) -> Path:
    path = tmp / "compressionconfig.csv"
    path.write_text(POLICY.replace("@AGE@", str(minage)))
    return path


def test_each_column_takes_its_policy_rows_codec_and_a_held_column_is_never_touched(
    q, hdb, tmp_path
):
    """TWINS3-2 (#3374): offline compressed every column with one codec (gzip, 2^17,
    level 6), whatever level, block size or hold the policy gave it."""
    before = snapshot(q, hdb, tmp_path)
    req = req_for(hdb, tmp_path, policy=policy(tmp_path, 7))
    res = engine.apply(_paths(tmp_path), req)
    assert res["state"] == "completed", [r for r in res["rows"] if r["state"] != "pending"]
    after = snapshot(q, hdb, tmp_path)
    assert values(after) == values(before)
    got = {k.split("/")[2]: (v[0], v[2], v[3]) for k, v in after.items()
           if k.startswith("2026.11.17/deal_a/")}  # fmt: skip
    assert got == {"time": (2, 16, 6), "px": (2, 17, 9), "sym": (0, 0, 0)}
    held = [r for r in res["rows"] if r["state"] == "held"]
    assert {r["column"] for r in held} == {"sym"} and len(held) == 2
    assert "leaves it uncompressed" in held[0]["error"]
    # --algo replaces how, never whether: the hold stands
    res = engine.apply(_paths(tmp_path), req_for(hdb, tmp_path, policy=req.policy, algo="qipc"))
    assert set(algs(snapshot(q, hdb, tmp_path), "2026.11.17", "deal_a").values()) == {1, 0}


def test_older_than_is_on_top_of_the_policys_minimum_age_unless_days_are_named(q, hdb, tmp_path):
    """The managed meaning (torq_compress_survey.q's scope): with no days named, a
    column is compressed once its partition is as old as max(minage, --older-than);
    naming days sets minage aside, and --older-than alone bounds the range."""
    pol = policy(tmp_path, _age(DAYS[1]))
    plan = engine.plan(_paths(tmp_path), req_for(hdb, tmp_path, first=None, last=None, policy=pol))
    states = {(r["partition"], r["column"]): r["state"] for r in plan["rows"]}
    assert {p for p, c in states if states[(p, c)] == "todo"} == {"2026.11.17", "2026.11.18"}
    assert states[("2026.11.19", "time")] == "held", "younger than the policy's minimum age"
    assert "2026.11.20" not in {p for p, _ in states}, "the newest partition is never selected"
    older = engine.plan(_paths(tmp_path), req_for(hdb, tmp_path, first=None, last=None,
                                                  policy=pol, older=_age(DAYS[0])))  # fmt: skip
    assert {r["partition"] for r in older["rows"] if r["state"] == "todo"} == {"2026.11.17"}
    far = policy(tmp_path, 36500)
    named = engine.plan(_paths(tmp_path), req_for(hdb, tmp_path, policy=far))
    assert {r["state"] for r in named["rows"] if r["column"] != "sym"} == {"todo"}, (
        "named days compress whatever the policy's minimum age"
    )
    both = engine.plan(_paths(tmp_path), req_for(hdb, tmp_path, policy=far, older=_age(DAYS[0])))
    assert {r["partition"] for r in both["rows"] if r["state"] == "todo"} == {"2026.11.17"}


def test_each_refusal_names_what_is_wrong_and_changes_nothing(q, hdb, tmp_path, said):
    before = tree(hdb)
    refusals = [
        (("--apply", "--yes"), "--offline --apply needs --quiesced"),
        (("--algo", "none"), "decompressing is not offered"),
        (("--algo", "qipc", "--gzip-level", "3"), "--gzip-level is gzip's"),
        # ERRMSG-13: a level out of range under gzip said it "means nothing to gzip"
        (("--algo", "gzip", "--gzip-level", "99"), "--gzip-level 99: gzip's level is 0 to 9"),
        (("--blocksize", "30"), "--blocksize 30"),
        (("--stop-at", "tomorrow"), "--stop-at must be a date or a timestamp"),
        (("--base-port", "5000"), "--base-port does not apply to --offline"),
        (("--sort-csv", "x.csv"), "--sort-csv does not apply to --offline"),
        (("--report", "--apply", "--yes"), "cannot be given together"),
        # V8: what steers a run is refused beside --report, not dropped
        (("--report", "--yes"), "--yes is for --apply"),
        (("--report", "--quiesced"), "--quiesced is for --apply"),
        (("--report", "--stop-file", "x"), "--stop-file is for --apply"),
        (("--report", "--stop-at", "2026-12-01"), "--stop-at is for --apply"),
        (("--report", "--reserve-bytes", "5"), "--reserve-bytes is for --apply"),
    ]
    for argv, text in refusals:
        said.clear()
        r = offline(hdb, tmp_path, *argv)
        assert r.exit_code != 0 and text in " ".join(said), (argv, r.output)
    plain = ["--offline", "--hdb", str(hdb), "--tmp-dir", str(tmp_path / "scratch")]
    for argv, text in [
        (plain + ["--date", "2026-11-17"], "name the tables"),
        (plain + ["--table", "deal_a"], "name the partitions"),
        (
            ["--offline", "--hdb", str(hdb), "--table", "deal_a", "--date", "2026-11-17"],
            "name the scratch",
        ),
        (["--hdb", str(hdb), "--tmp-dir", str(tmp_path)], "--tmp-dir is for --offline"),
        (plain + ["--table", "deal_a", "--date", "2026-11-17", "--attachment", "x"], "give one of"),
    ]:
        said.clear()
        r = cli(*argv)
        assert r.exit_code != 0 and text in " ".join(said), (argv, r.output)
    inside = hdb / "scratch"
    inside.mkdir()
    r = cli(
        "--offline",
        "--hdb",
        str(hdb),
        "--table",
        "deal_a",
        "--date",
        "2026-11-17",
        "--tmp-dir",
        str(inside),
    )
    assert "inside the HDB" in " ".join(said)
    inside.rmdir()
    assert tree(hdb) == before


def test_offline_refuses_a_target_and_a_remote_attachment_by_name(
    q, hdb, tmp_path, monkeypatch, said
):
    class Host:
        name, host = "uat", "uat.example"

    monkeypatch.setattr(hdb_scope, "ssh_host", lambda name: Host)
    token = hdb_scope.ON_TARGET.set("uat")
    try:
        r = offline(hdb, tmp_path)
    finally:
        hdb_scope.ON_TARGET.reset(token)
    assert r.exit_code != 0 and "--hdb is on target uat" in " ".join(said)

    where = cast(Any, type("W", (), {"ssh": "box1"})())
    remote = hdb_scope.Handle("attach", str(hdb), "x", cast(Any, None), where=where)
    monkeypatch.setattr(compress_offline, "resolve", lambda *a, **k: remote)
    r = offline(hdb, tmp_path)
    assert r.exit_code != 0 and "HDB is on box1" in " ".join(said)


def test_quiesced_is_refused_only_while_the_holder_of_a_lock_is_alive(q, hdb, tmp_path, said):
    import os
    import socket
    from datetime import UTC, datetime

    lock = Path(f"{hdb}.write.lock")
    lock.mkdir()
    owner = {
        "pid": os.getpid(),
        "host": socket.gethostname(),
        "started": datetime.now(UTC).isoformat(),
    }
    (lock / "owner").write_text(json.dumps(owner))
    r = offline(hdb, tmp_path, "--apply", "--yes", "--quiesced")
    assert r.exit_code != 0 and f"process {os.getpid()}" in " ".join(said)
    (lock / "owner").write_text(json.dumps({**owner, "pid": 2**22 + 7}))
    said.clear()
    r = offline(hdb, tmp_path, "--apply", "--yes", "--quiesced", "--json")
    assert r.exit_code == 0, (r.output, said)
    assert json.loads(r.stdout)["state"] == "completed", (
        "a dead holder's lock is broken, not obeyed"
    )
    assert not lock.exists()


def test_the_json_tells_completed_stopped_failed_apart_and_a_failure_exits_one(
    q, hdb, tmp_path, monkeypatch
):
    monkeypatch.setenv("UQF_FRONTEND_ACTIVITY_DB", str(tmp_path / "activity.sqlite3"))
    go = ("--apply", "--yes", "--quiesced", "--json")
    stopped = offline(hdb, tmp_path, *go, "--stop-at", "2020-01-01T00:00:00Z")
    assert stopped.exit_code == 0, stopped.output
    doc = json.loads(stopped.stdout)
    assert (doc["state"], doc["ok"], doc["totals"]["columns"]) == ("stopped", True, {"stopped": 6})
    low = offline(hdb, tmp_path, *go, "--reserve-bytes", str(10**15))
    assert low.exit_code == 1
    doc = json.loads(low.stdout)
    assert (doc["state"], doc["ok"]) == ("failed", False)
    assert doc["partitions"][0]["state"] == "failed" and doc["partitions"][1]["state"] == "pending"
    done = offline(hdb, tmp_path, *go)
    assert done.exit_code == 0, done.output
    doc = json.loads(done.stdout)
    assert (doc["state"], doc["ok"], doc["totals"]["columns"]) == (
        "completed",
        True,
        {"converted": 6},
    )
    assert doc["totals"]["bytes_after"] < doc["totals"]["bytes_before"]
    assert [p["state"] for p in doc["partitions"]] == ["completed", "completed"]
    again = json.loads(offline(hdb, tmp_path, *go).stdout)
    assert again["state"] == "completed" and not again["totals"]["columns"].get("converted")


def test_a_q_that_dies_after_converting_columns_reports_them_and_its_exit_code(
    q, hdb, tmp_path, monkeypatch
):
    """#3345 CLIA3-8: a q killed after its last column (an OOM, kill -9) was
    settled "refused" with nothing done, its error the raw COLUMN|/RESULT| lines,
    while the HDB had been rewritten."""

    class Killed(subprocess.Popen):
        def wait(self, *a, **k):
            code = super().wait(*a, **k)
            return 137 if "apply" in list(cast(Any, self.args)) else code  # the plan runs first

    monkeypatch.setattr(q_child.subprocess, "Popen", Killed)
    run = offline(hdb, tmp_path, "--apply", "--yes", "--quiesced", "--json")
    assert run.exit_code == 1, run.output
    doc = json.loads(run.stdout)
    assert (doc["state"], doc["ok"]) == ("failed", False)
    assert doc["totals"]["columns"] == {"converted": 6}, "what it converted is reported"
    assert "exited with code 137 after converting 6 column(s)" in doc["reason"]
    assert "COLUMN|" not in doc["reason"] and "RESULT|" not in doc["reason"]
    import sqlite3

    with sqlite3.connect(tmp_path / "activity.sqlite3") as db:
        outcome, detail = db.execute("select outcome, detail from activity").fetchone()
    # its two partitions on the record, not "failed, 0 partitions, 0 bytes saved"
    assert outcome == "unknown" and json.loads(detail)["partition_count"] == 2, detail


def test_report_says_what_a_run_left_unfinished(q, hdb, tmp_path, monkeypatch):
    hooked(monkeypatch, tmp_path, '.qcmpo.hook[`moved]:{[c] if["px"~string c`column; exit 3]};')
    with pytest.raises(UqsError):
        engine.apply(_paths(tmp_path), req_for(hdb, tmp_path))
    monkeypatch.undo()
    activity_db(tmp_path, monkeypatch)  # undo removed it too
    monkeypatch.setenv("QCMD", str(q[1]))
    r = offline(hdb, tmp_path, "--report", "--json")
    assert r.exit_code == 0, r.output
    doc = json.loads(r.stdout)
    assert doc["state"] == "recovery-required" and doc["mode"] == "report"
    assert [u["column"] for u in doc["interrupted"]] == ["px"]
    text = offline(hdb, tmp_path, "--report").stdout
    assert "RECOVERY REQUIRED" in text and "mv " in text
    run = offline(hdb, tmp_path, "--apply", "--yes", "--quiesced", "--json")
    assert run.exit_code == 1 and json.loads(run.stdout)["state"] == "recovery-required"


@pytest.mark.parametrize(
    ("text", "utc"),
    [("2026-12-01T06:00:00Z", "2026-12-01T06:00:00+00:00"),
     ("2026-12-01T06:00", "2026-12-01T06:00:00+00:00"),
     ("2026.12.01D06:00", "2026-12-01T06:00:00+00:00"),
     ("2026-12-01T07:00+01:00", "2026-12-01T06:00:00+00:00")],
)  # fmt: skip
def test_stop_at_reads_a_time_as_every_to_does(text, utc):
    """#3088 item 48: --stop-at refused a time without an offset and q literals, which
    every --from/--to reads (a bare time UTC)."""
    assert compress_offline.parse_stop_at(text).isoformat() == utc


def test_every_spelling_of_one_hdb_has_one_scratch_directory(tmp_path, monkeypatch):
    """STACK3-3: the scratch directory was named after the root as given, so `hdb/`,
    `./hdb` and the absolute path each had their own beside one write lock."""
    (tmp_path / "hdb").mkdir()
    monkeypatch.chdir(tmp_path)
    names = {
        engine.scratch_dir(
            engine.Request(root=Path(r), tables=("t",), first=None, last=None, tmp_dir=tmp_path)
        ).name
        for r in ("hdb", "hdb/", "./hdb", str(tmp_path / "hdb"), f"{tmp_path}/x/../hdb")
    }
    assert len(names) == 1, names


def test_recovery_says_nothing_moved_when_there_is_no_backup():
    """V10: no `mv` is printed for a backup that is not there."""
    from uqs.cli.data import compress_offline_show

    f = {"live": "/h/a b", "backup": "/s/a b", "backup_present": False}
    assert compress_offline_show.mv(f) == "(no backup of '/h/a b': nothing moved)"
    assert compress_offline_show.mv({**f, "backup_present": True}) == "mv '/s/a b' '/h/a b'"


def test_a_one_off_gzip_takes_gzips_default_level_not_the_stored_level_of_a_qipc_row(
    q, hdb, tmp_path
):
    """H1: px's policy row is qipc at level 0; `--algo gzip` alone made it gzip level 0, which
    stores the column rather than compressing it."""
    path = tmp_path / "compressionconfig.csv"
    path.write_text("table,minage,column,calgo,cblocksize,clevel\n"
                    "deal_a,0,default,1,16,0\ndeal_a,0,px,2,17,9\n")  # fmt: skip
    got = {}
    for algo, level in (("gzip", None), ("gzip", 3)):
        plan = engine.plan(_paths(tmp_path), req_for(hdb, tmp_path, policy=path, algo=algo,
                                                     level=level))  # fmt: skip
        got[level] = {r["column"]: r["level"] for r in plan["rows"] if r["column"]}
    assert got[None]["time"] == 6, "a qipc row moved to gzip takes gzip's own default"
    assert got[None]["px"] == 9, "a gzip row keeps its own level"
    assert got[3]["time"] == 3, "and a level asked for is kept"
