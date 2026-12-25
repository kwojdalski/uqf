"""The refill a replay prints, run as printed over a scratch HDB a real worker filled: every
day must hold the rows it held before, once. A claim goes whole and one day was deleted, so
repeating a run that appended stored its neighbors twice."""

from __future__ import annotations

import dataclasses
import os
import re
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest

from uqs.interpreter import q_interpreter
from uqs.paths import default_paths, repo_root
from uqs.stack import replay, replay_refills, replay_tables, runs

ROOT = repo_root()
DAY = "2026.09.13"
pytestmark = pytest.mark.skipif(q_interpreter() is None, reason="no q interpreter")

#: demo_deals_backfill over its fixture. Words: HDB, from, to, on_conflict ("own": the
#: worker's), window width ("own"), "untold" for a publish that reports no dates.
WORKER = """
system "l src/init.q"; system "l src/etl/init.q";
a:.z.x; w:`demo_deals_backfill;
if[not "own"~a 3; .qetl.cfg.set_override[`on_conflict;a 3]];
.qetl.cfg.set_override[`fixture_writes;enlist "1"];
.qetl.source.fixture_writes_allowed[]; d:.qetl.job.bounded.def w;
.qetl.io.default:.qetl.io.hdb[hsym `$a 0;(.qetl.source.def d`source)`time_column];
if["untold"~a 5; .qetl.io.touched_since:{[n] `date$()}];
if[not "own"~a 4; ![`.qetl.job.bounded.worker_cfg;enlist (=;`name;enlist w);0b;
    `width`align!2#"N"$a 4]];
.qetl.run.attach[];
(` sv d[`ns],`init)[`source_version`range_from`range_to!(`v1;"P"$a 1;"P"$a 2)];
r:(` sv d[`ns],`run)[]; -1 "RAN"; exit 0
"""
ROWS = """
{f:hsym `$x,"/demo_deals/deal_id"; if[not ()~key f; -1 (-10#x)," ",string count get f]} each .z.x;
exit 0
"""


def _q(script: Path, text: str, *words: str) -> str:
    script.write_text(text)
    done = subprocess.run(
        [str(q_interpreter()), str(script), *words, "-q"], cwd=ROOT, env=os.environ.copy(),
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120, check=False,
    )  # fmt: skip
    return done.stdout + done.stderr


@pytest.mark.parametrize(
    ("conflict", "width", "dates", "span", "command"),
    [
        ("own", "own", "told", ("2026.09.12", "2026.09.15"), True),
        ("own", "own", "untold", ("2026.09.12", "2026.09.15"), True),
        ("append", "own", "told", ("2026.09.12", "2026.09.15"), True),
        # a forced attached writer once: every claim within a day of the replayed one goes
        ("append", "own", "untold", ("2026.09.12", "2026.09.15"), False),
        ("append", "2D", "told", ("2026.09.13", "2026.09.15"), False),
    ],
)
def test_the_printed_refill_leaves_every_day_as_it_was(
    tmp_path, monkeypatch, conflict, width, dates, span, command
):
    hdb, status = tmp_path / "data" / "hdb", tmp_path / "data" / "status"
    hdb.mkdir(parents=True)
    status.mkdir()
    monkeypatch.setenv("UQF_STATUS_DIR", str(status))
    paths = dataclasses.replace(default_paths(), torqdata=tmp_path / "data")

    def fill(start: str, end: str, how: str) -> None:
        said = _q(tmp_path / "w.q", WORKER, str(hdb), start, end, how, width, dates)
        assert "RAN" in said, said

    def rows() -> str:
        return _q(tmp_path / "r.q", ROWS, *(str(d) for d in sorted(hdb.glob("2*"))))

    fill(span[0], span[1], conflict)
    before = rows()
    assert DAY in before, before
    plan = replay.ReplayPlan(tmp_path, hdb, tmp_path / "s.q", 24100, ("demo_deals",), None, day=DAY)
    claims = replay_tables._claims(paths, plan)
    commands, by_hand = replay_refills.refills(paths, claims, DAY)
    assert (len(commands), len(by_hand)) == ((1, 0) if command else (0, 1)), (commands, by_hand)
    replay_tables.withdraw(paths, dataclasses.replace(plan, claims=tuple(claims)))
    shutil.rmtree(hdb / DAY)
    if not command:
        assert "it appended" in by_hand[0] and "twice" in by_hand[0]
        assert "on the days around" in by_hand[0] or "on 2026.09.14 twice" in by_hand[0]
        return
    words = shlex.split(commands[0])
    given = {
        f: words[words.index(f) + 1] for f in words if f in ("--from", "--to", "--on-conflict")
    }
    start, end = (re.sub("T.*", "", given[f]).replace("-", ".") for f in ("--from", "--to"))
    fill(start, end, given.get("--on-conflict", "own"))
    assert rows() == before


def test_a_run_whose_strategy_cannot_be_told_is_taken_to_have_appended(tmp_path, monkeypatch):
    run = {"worker": "no_such_worker", "range_from": "2026-09-12", "range_to": "2026-09-15",
           "source_version": "v1"}  # fmt: skip
    facts: list[dict] = []
    monkeypatch.setattr(runs, "show", lambda *a, **k: ([run], facts))
    claim = {"table": "t", "partition": "", "run_id": "1", "ledger": str(tmp_path), **run}
    one, two = {**claim, "touched": ["2026-09-13"]}, {**claim, "touched": []}
    paths = default_paths()
    _, (said,) = replay_refills.refills(paths, [one, two], DAY)
    assert "may have appended" in said and "[2026-09-12, 2026-09-15)" in said
    assert replay_refills.refills(paths, [one], DAY)[1] == ()  # the replayed day alone: safe
    facts.append({"label": "on_conflict", "text": "replace"})
    assert replay_refills.refills(paths, [one, two], DAY)[1] == ()
