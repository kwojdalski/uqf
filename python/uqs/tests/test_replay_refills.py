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
from uqs.stack import replay, replay_claims, replay_refills, replay_tables, runs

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
{f:hsym `$x,"/demo_deals/deal_id"; if[not ()~key f; -1 (-10#x)," ",.Q.s1 asc get f]} each .z.x;
exit 0
"""
#: Rows of another writer on the days given: the log's, or the live stack's.
LIVE = """
load hsym `$.z.x[0],"/sym";
{p:hsym `$x,"/demo_deals/"; p upsert update deal_id:900+til count i from get p} each 1_.z.x;
exit 0
"""


def _q(script: Path, text: str, *words: str) -> str:
    script.write_text(text)
    done = subprocess.run(
        [str(q_interpreter()), str(script), *words, "-q"], cwd=ROOT, env=os.environ.copy(),
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120, check=False,
    )  # fmt: skip
    return done.stdout + done.stderr


class Site:
    """A scratch HDB, the ledger of what filled it, and a replay of one of its days."""

    def __init__(self, tmp: Path):
        self.tmp, self.hdb = tmp, tmp / "data" / "hdb"
        self.hdb.mkdir(parents=True)
        self.paths = dataclasses.replace(default_paths(), torqdata=tmp / "data")

    def fill(self, start: str, end: str, how: str, width: str = "own", dates: str = "told"):
        said = _q(self.tmp / "w.q", WORKER, str(self.hdb), start, end, how, width, dates)
        assert "RAN" in said, said

    def live(self, *days: str) -> None:
        _q(self.tmp / "l.q", LIVE, str(self.hdb), *(str(self.hdb / d) for d in days))

    def rows(self) -> str:
        return _q(self.tmp / "r.q", ROWS, *(str(d) for d in sorted(self.hdb.glob("2*"))))

    def replay(self, day: str = DAY) -> tuple[tuple[str, ...], tuple[str, ...]]:
        """What is printed; the claims are withdrawn and the day is gone (its log held none)."""
        plan = replay.ReplayPlan(
            self.tmp, self.hdb, self.tmp / "s.q", 24100, ("demo_deals",), None, day=day
        )
        claims = tuple(replay_tables._claims(self.paths, plan))
        said = replay_refills.refills(self.paths, claims, day)
        replay_claims.withdraw(self.paths, dataclasses.replace(plan, claims=claims))
        shutil.rmtree(self.hdb / day)
        return said

    def follow(self, command: str, width: str = "own", dates: str = "told") -> None:
        """Run a printed command's backfill, on what it says and nothing else."""
        words = shlex.split(command)
        words = words[words.index("backfill") + 1 :]
        assert words[0] == "demo_deals_backfill"
        flags = ("--from", "--to", "--on-conflict")
        given = {f: words[words.index(f) + 1] for f in flags if f in words}
        start, end = (re.sub("T.*", "", given[f]).replace("-", ".") for f in ("--from", "--to"))
        self.fill(start, end, given.get("--on-conflict", "own"), width, dates)


@pytest.fixture
def site(tmp_path, monkeypatch) -> Site:
    (tmp_path / "status").mkdir()
    monkeypatch.setenv("UQF_STATUS_DIR", str(tmp_path / "status"))
    monkeypatch.setattr(replay_tables.runs, "recorded_status_dir", lambda paths: tmp_path)
    return Site(tmp_path)


def _upsert_of(text: str) -> str:
    assert "it appended" in text and "twice" in text and "clear" not in text.lower()
    return text.split("Refill it with: ")[1]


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
def test_the_printed_refill_leaves_every_day_as_it_was(site, conflict, width, dates, span, command):
    site.fill(span[0], span[1], conflict, width, dates)
    before = site.rows()
    assert DAY in before, before
    commands, by_hand = site.replay()
    assert (len(commands), len(by_hand)) == ((1, 0) if command else (0, 1)), (commands, by_hand)
    site.follow(commands[0] if command else _upsert_of(by_hand[0]), width, dates)
    assert site.rows() == before


def test_an_uncovered_window_of_the_run_is_not_appended_again(site):
    """A1: a stopped forced run recorded no dates, its re-run did. The 12th's claim goes too,
    and the re-run's command took its whole range, the 12th with it, again."""
    site.fill("2026.09.12", "2026.09.13", "append", dates="untold")
    site.fill("2026.09.12", "2026.09.15", "append")
    before = site.rows()
    commands, by_hand = site.replay()
    assert (len(commands), len(by_hand)) == (1, 1)
    for command in commands:
        site.follow(command)
    assert site.rows() == before
    site.follow(_upsert_of(by_hand[0]))
    assert site.rows() == before


def test_a_second_replay_does_not_repeat_the_first_ones_windows(site):
    """A2: two-day windows, and the 15th replayed before the 13th was refilled."""
    site.fill("2026.09.13", "2026.09.17", "append", "2D")
    before = site.rows()
    first, second = site.replay("2026.09.13"), site.replay("2026.09.15")
    for commands, by_hand in (second, first):
        for command in (*commands, *map(_upsert_of, by_hand)):
            site.follow(command, "2D")
    assert site.rows() == before


def test_rows_no_refill_brings_back_are_never_told_to_go(site):
    """B: "clear those days first" deleted the live stack's rows of them for good."""
    site.fill("2026.09.12", "2026.09.15", "append", dates="untold")
    site.live("2026.09.12", "2026.09.14")
    before = site.rows()
    assert "900" in before
    commands, by_hand = site.replay()
    assert commands == () and len(by_hand) == 1
    site.follow(_upsert_of(by_hand[0]))
    assert site.rows() == before


@pytest.mark.parametrize(
    ("declared", "writer"),
    [(("upsert", False), None), (("append", True), None), (("upsert", True), {"forced": True})],
    ids=["no key", "a worker that appends", "the forced writer"],
)
def test_without_upsert_only_the_backfills_own_rows_are_to_be_removed(
    tmp_path, monkeypatch, declared, writer
):
    run = {"worker": "w", "range_from": "2026-09-12", "range_to": "2026-09-15",
           "source_version": "v1"}  # fmt: skip
    how = [{"label": "on_conflict", "text": "append"}]
    monkeypatch.setattr(runs, "show", lambda *a, **k: ([run], how))
    monkeypatch.setattr(replay_refills, "_declared", lambda paths, worker: declared)
    claim = {"table": "t", "partition": "", "run_id": "1", **run,
             "ledger": str(tmp_path / "attached" / "desk-0123456789ab"),
             "touched": ["2026-09-13", "2026-09-14"]}  # fmt: skip
    commands, (said,) = replay_refills.refills(
        default_paths(), [claim], DAY, lambda ledger, r: writer
    )
    assert commands == () and "job backfill" not in said
    assert "Remove from 2026.09.14 only the rows this backfill wrote" in said
    assert "Do NOT delete a whole day" in said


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


def test_a_run_that_refused_rows_already_there_is_not_repeated_over_the_days_that_have_them(
    tmp_path, monkeypatch
):
    """`fail` over two days was to be repeated as it ran: a receiver answers that batch as written,
    and a direct write is refused for the day still there."""
    run = {"worker": "w", "range_from": "2026-09-12", "range_to": "2026-09-15",
           "source_version": "v1"}  # fmt: skip
    how = [{"label": "on_conflict", "text": "fail"}]
    monkeypatch.setattr(runs, "show", lambda *a, **k: ([run], how))
    monkeypatch.setattr(replay_refills, "_declared", lambda paths, worker: ("upsert", True))
    claim = {"table": "t", "partition": "", "run_id": "1", **run, "ledger": str(tmp_path)}
    two = {**claim, "touched": ["2026-09-13", "2026-09-14"]}
    commands, (said,) = replay_refills.refills(default_paths(), [two], DAY)
    assert commands == () and "refuses a row that is already there" in said
    assert "--on-conflict upsert" in said.split("Refill it with: ")[1]
    one = {**claim, "touched": ["2026-09-13"]}
    (command,), by_hand = replay_refills.refills(default_paths(), [one], DAY)
    assert "--on-conflict fail" in command and by_hand == ()
