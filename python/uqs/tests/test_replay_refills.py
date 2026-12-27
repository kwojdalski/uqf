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
import sys
from datetime import date
from pathlib import Path

import pytest

from uqs.interpreter import q_interpreter
from uqs.model import load_plan_q
from uqs.paths import UqsError, default_paths, repo_root
from uqs.stack import (
    clean,
    coverage_loss,
    hdb_seed,
    hdb_types,
    replay,
    replay_claims,
    replay_refills,
    replay_tables,
    runs,
)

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
        self.tmp, self.hdb = tmp, tmp / "hdb"
        self.hdb.mkdir(parents=True)
        self.paths = dataclasses.replace(default_paths(), torqdata=tmp)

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
        said = replay_refills.refills(self.paths, claims, [day])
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
        default_paths(), [claim], [DAY], lambda ledger, r: writer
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
    _, (said,) = replay_refills.refills(paths, [one, two], [DAY])
    assert "may have appended" in said and "[2026-09-12, 2026-09-15)" in said
    assert replay_refills.refills(paths, [one], [DAY])[1] == ()  # the replayed day alone: safe
    facts.append({"label": "on_conflict", "text": "replace"})
    assert replay_refills.refills(paths, [one, two], [DAY])[1] == ()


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
    commands, (said,) = replay_refills.refills(default_paths(), [two], [DAY])
    assert commands == () and "refuses a row that is already there" in said
    assert "--on-conflict upsert" in said.split("Refill it with: ")[1]
    one = {**claim, "touched": ["2026-09-13"]}
    (command,), by_hand = replay_refills.refills(default_paths(), [one], [DAY])
    assert "--on-conflict fail" in command and by_hand == ()


def _covered(site: Site) -> list[str]:
    """The starts of the ranges the ledger still claims."""
    rows = runs.query(
        site.paths,
        "select range_from from .qetl.coverage.read_disk[] "
        "where superseded_at=.qetl.coverage.still_current",
        directory=site.tmp / "status", attach=False, loads=(), lines=load_plan_q.selected_tree(()),
    )  # fmt: skip
    return sorted(str(r["range_from"])[:10] for r in rows)


def test_a_clean_of_the_hdb_withdraws_the_claims_of_the_rows_it_removes(site):
    """`uqs clean --match '^hdb$'` left them, and the same backfill then said "already covered"
    and wrote nothing."""
    site.fill("2026.09.12", "2026.09.15", "append")
    (day,) = coverage_loss.of_removed(site.paths, [site.hdb / DAY])
    assert day.said()[0].endswith("withdraws 1 coverage claim(s)")
    clean.clean(site.paths, f"^hdb/{DAY}$")
    assert _covered(site) == ["2026-09-12", "2026-09-14"]

    (rest,) = coverage_loss.of_removed(site.paths, [site.hdb])
    spans = [re.findall(r"--(?:from|to) (\S{10})", refill) for _table, refill in rest.told]
    assert spans == [["2026-09-12", "2026-09-13"], ["2026-09-14", "2026-09-15"]]
    clean.clean(site.paths, "^hdb$")
    assert _covered(site) == [] and not site.hdb.exists()


def test_a_clean_that_takes_the_ledger_too_asks_nothing_of_it(site, monkeypatch):
    site.fill("2026.09.12", "2026.09.13", "own")
    monkeypatch.setattr(replay_tables, "_ledger_q", lambda *a: pytest.fail("the ledger goes too"))
    assert coverage_loss.of_removed(site.paths, [site.hdb, site.tmp / "status"]) == []


def test_a_removal_that_fails_first_leaves_the_claims_standing(site):
    site.fill("2026.09.12", "2026.09.15", "own")
    found = coverage_loss.of_removed(site.paths, [site.hdb])
    with pytest.raises(OSError, match="disk"), coverage_loss.withdrawn(site.paths, found):
        assert _covered(site) == []
        raise OSError("disk")
    assert _covered(site) == ["2026-09-12", "2026-09-13", "2026-09-14"]


@pytest.mark.parametrize("stuck", ["2026.09.12", "2026.09.13", "2026.09.14"])
def test_a_removal_stopped_half_way_withdraws_only_the_days_that_went(site, stuck, log_text):
    """What refills was told for every day, and followed it appended to the days still there."""
    site.fill("2026.09.12", "2026.09.15", "append")
    before = site.rows()
    os.chmod(site.hdb / stuck / "demo_deals", 0o555)
    with pytest.raises(OSError):
        clean.clean(site.paths, "^hdb$")
    os.chmod(site.hdb / stuck / "demo_deals", 0o755)
    left = sorted(d.name for d in site.hdb.glob("2*"))
    assert left == [d for d in ("2026.09.12", "2026.09.13", "2026.09.14") if d >= stuck]
    assert _covered(site) == [d.replace(".", "-") for d in left]
    said = [ln.split("refill: ")[1] for ln in log_text().splitlines() if "refill: " in ln]
    assert len(said) == 3 - len(left)
    for command in said:
        site.follow(command)
    assert site.rows() == before


def test_the_refills_of_a_whole_hdb_leave_a_day_restated_since_to_its_own_version(
    site, monkeypatch
):
    """v1's ran from its first claim to its last, over the day v2 has now: stored twice."""
    v1 = WORKER

    def fill(start: str, end: str, version: str) -> None:
        text = v1.replace("(`v1;", f"(`{version};")
        monkeypatch.setattr(sys.modules[__name__], "WORKER", text)
        site.fill(start, end, "append")

    fill("2026.09.12", "2026.09.15", "v1")
    clean.clean(site.paths, f"^hdb/{DAY}$")
    fill(DAY, "2026.09.14", "v2")
    before = site.rows()
    (plan,) = coverage_loss.of_removed(site.paths, [site.hdb])
    clean.clean(site.paths, "^hdb$")
    commands = [text.removeprefix("refill: ") for _, text in plan.told]
    assert len(commands) == 3
    for command in commands:
        words = shlex.split(command)
        start, end = (words[words.index(f) + 1][:10].replace("-", ".") for f in ("--from", "--to"))
        fill(start, end, words[words.index("--source-version") + 1])
    assert site.rows() == before


def test_two_versions_of_one_day_are_not_both_told_to_be_appended(tmp_path, monkeypatch):
    how = [{"label": "on_conflict", "text": "append"}]
    ran = {
        n: {"worker": "w", "range_from": f, "range_to": t, "source_version": n}
        for n, f, t in (("v1", "2026-09-12", "2026-09-15"), ("v2", "2026-09-13", "2026-09-14"))
    }
    monkeypatch.setattr(runs, "show", lambda paths, run, **k: ([ran[run]], how))
    monkeypatch.setattr(replay_refills, "_declared", lambda paths, worker: ("append", True))
    claims = [
        {"table": "t", "partition": "", "run_id": n, "ledger": str(tmp_path), "touched": [], **r}
        for n, r in ran.items()
    ]
    commands, (said,) = replay_refills.refills(default_paths(), claims, [], whole=True)
    spans = [
        [*re.findall(r"--(?:from|to) (\S{10})", c), c.split("version ")[1][:2]] for c in commands
    ]
    assert spans == [["2026-09-12", "2026-09-13", "v1"], ["2026-09-14", "2026-09-15", "v1"],
                     ["2026-09-13", "2026-09-14", "v2"]]  # fmt: skip
    assert "v1 is not refilled where a later backfill covers it too" in said
    how[0]["text"] = "upsert"  # each row once, however often it is written
    assert len(replay_refills.refills(default_paths(), claims, [], whole=True)[0]) == 2


def test_a_clean_of_the_whole_hdb_lets_go_of_a_day_that_went_before(site):
    """Its claim outlived every clean, and the same backfill went on writing nothing for it."""
    site.fill("2026.09.12", "2026.09.15", "own")
    shutil.rmtree(site.hdb / DAY)  # as an older uqs did
    (plan,) = coverage_loss.of_removed(site.paths, [site.hdb])
    assert f"demo_deals had no rows any more for {DAY}, which these claims still covered" in (
        plan.said()
    )
    clean.clean(site.paths, "^hdb$")
    assert _covered(site) == []


def test_the_runtime_s_own_ledger_is_known_through_a_link(tmp_path, monkeypatch):
    """A seed given the target of a linked hdb took the ledger for one shared by $UQF_STATUS_DIR."""
    monkeypatch.delenv("UQF_STATUS_DIR", raising=False)
    data, disk = tmp_path / "data", tmp_path / "disk" / "hdb"
    disk.mkdir(parents=True)
    (data / "status").mkdir(parents=True)
    (data / "status" / "etl_coverage").write_text("x")
    (data / "hdb").symlink_to(disk)
    paths = dataclasses.replace(default_paths(), torqdata=data)
    assert coverage_loss._shared(paths, disk) == coverage_loss._shared(paths, data / "hdb") == []
    # one kept elsewhere by the last start, in a shell without the variable
    monkeypatch.setattr(replay_tables, "_ledger_q", lambda *a: [{"dataset": "t"}])
    plan = coverage_loss.Emptied(disk, ("t",), (DAY,), "")
    ((_table, said),) = coverage_loss._left_standing(paths, plan, tmp_path / "else")
    assert "UQF_STATUS_DIR" not in said and "last started with it" in said


def test_a_seed_stopped_half_way_keeps_the_coverage_of_the_days_it_did_not_replace(site, log_text):
    """It swaps in one table's day at a time."""
    site.fill("2026.09.12", "2026.09.15", "append")
    days = ["2026.09.12", "2026.09.13"]
    found = coverage_loss.lost(
        site.paths, site.hdb, [(d, "demo_deals") for d in days], undone="nothing was written"
    )
    with pytest.raises(UqsError, match="disk"), coverage_loss.withdrawn(site.paths, found):
        live = site.hdb / days[0] / "demo_deals"
        shutil.copytree(live, site.tmp / "staged")
        shutil.rmtree(live)
        (site.tmp / "staged").rename(live)
        raise UqsError("disk")
    assert _covered(site) == ["2026-09-13", "2026-09-14"]
    (said,) = [ln for ln in log_text().splitlines() if "refill: " in ln]
    assert "--from 2026-09-12T00:00:00 --to 2026-09-13T00:00:00" in said


def test_a_ledger_shared_by_several_runtimes_is_left_and_named(site, monkeypatch, log_text):
    """$UQF_STATUS_DIR gives every runtime of the shell one ledger, and it does not say whose HDB a
    claim is of: a clean of one runtime's HDB withdrew the coverage of another's."""
    site.fill("2026.09.12", "2026.09.15", "append")
    other = dataclasses.replace(site.paths, runtime="fx", torqdata=site.tmp / "fx")
    shutil.copytree(site.hdb, other.hdb_dir)
    (plan,) = coverage_loss.of_removed(other, [other.hdb_dir])
    (said,) = plan.said()
    ledger = site.tmp / "status" / "etl_coverage"
    assert said.startswith(
        f"3 coverage claim(s) of demo_deals over these days are left in {ledger}"
    )
    assert "--source-version" in said
    clean.clean(other, "^hdb$")
    assert not other.hdb_dir.exists() and said in log_text()
    assert len(_covered(site)) == 3


@pytest.mark.needs_kx_os
def test_a_replacing_seed_withdraws_the_claims_of_the_rows_it_replaces(site, monkeypatch):
    """Over the replaced day alone, and the plan says so."""
    site.fill("2026.09.12", "2026.09.15", "append")
    source = dataclasses.replace(site.paths, runtime="other", torqdata=site.tmp / "other")
    shutil.copytree(site.hdb, source.hdb_dir)
    schema = site.tmp / "database.q"
    schema.write_text(hdb_types.declared_schema(site.paths))
    monkeypatch.setattr(hdb_seed, "fill_hdb_partitions", lambda *a, **k: True)
    day = date(2026, 9, 13)

    def seed(**kw):
        return hdb_seed.seed(
            site.paths, source, ["demo_deals"], day, day, hdb=site.hdb, schema=schema, **kw
        )

    assert "withdraws" not in seed(dry_run=True)
    said = seed(dry_run=True, overwrite=True)
    assert "withdraws 1 coverage claim(s)" in said and "demo_deals: refill: " in said
    seed(overwrite=True)
    assert _covered(site) == ["2026-09-12", "2026-09-14"]


def test_a_clean_of_a_table_a_reaction_writes_says_how_to_rebuild_it(site, log_text):
    """No claim is of it, and the backfill that computed it is idle: the day stayed gone, unsaid."""

    def held() -> list[str]:
        return sorted(d.parent.name for d in site.hdb.glob("*/deal_positions"))

    site.fill("2026.09.12", "2026.09.15", "own")
    before = held()
    assert DAY in before
    (plan,) = coverage_loss.of_removed(site.paths, [site.hdb / DAY / "deal_positions"])
    (said,) = plan.said()
    assert "`uqs clean --match '^status/etl_reactions'`" in said
    assert "uqs job backfill demo_deals_backfill --from 2026-09-13 --to 2026-09-14 " in said
    clean.clean(site.paths, f"^hdb/{DAY}/deal_positions$")
    assert "To rebuild it: " in log_text()
    site.fill(DAY, "2026.09.14", "own")
    assert DAY not in held()

    clean.clean(site.paths, "^status/etl_reactions")
    site.fill(DAY, "2026.09.14", "own")
    assert held() == before
    # the rows it reads go too: their own refill computes it
    plans = coverage_loss.of_removed(site.paths, [site.hdb / DAY])
    assert not any(p.notes for p in plans)
