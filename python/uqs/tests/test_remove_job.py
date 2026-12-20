"""`uqs job remove`: undoing a scaffold, worked out from the tree.

The property that matters is the round trip: scaffold into a copy of the real
tree, remove, and every file is BYTE-identical to before. A removal that left
a blank line in plant_tables.q or a stray backtick in a list would pass a test
that only checked the job file was gone.

The other half is what it must not take: a table another job still reads, a
source another worker still uses, and a job that has been written.
"""

from __future__ import annotations

import re
import shutil
from pathlib import Path
from typing import Any

import pytest

from uqs.paths import CATALOG_FILE, STACK_TABLES_TEST, TABLES_FILE, UqsError
from uqs.scaffold import jobs, write
from uqs.scaffold import worker as backfill
from uqs.scaffold.columns import definition_columns, parse_columns, table_definition
from uqs.scaffold.docs import SHOWCASE_PAGE, STACK_PAGE
from uqs.scaffold.horizon import horizon_job
from uqs.scaffold.normalizer import normalizer
from uqs.scaffold.profile import PROFILES_FILE, UNPROFILED_FILE
from uqs.scaffold.reaction import reaction
from uqs.scaffold.remove import plan_removal

UQF_ROOT = Path(__file__).resolve().parents[3]
#: Every file a scaffold appends to or a removal edits.
_TRACKED = (
    TABLES_FILE,
    CATALOG_FILE,
    STACK_TABLES_TEST,
    PROFILES_FILE,
    UNPROFILED_FILE,
    STACK_PAGE,
    SHOWCASE_PAGE,
)


@pytest.fixture
def tree(tmp_path: Path) -> Path:
    """A copy of what scaffolding and removal touch: src/, the plant's q files,
    the test list, profiles.py, unprofiled.py and the two doc pages a process is named on."""
    shutil.copytree(UQF_ROOT / "src", tmp_path / "src")
    shutil.copytree(UQF_ROOT / "scripts" / "processes", tmp_path / "scripts" / "processes")
    for rel in (STACK_TABLES_TEST, PROFILES_FILE, UNPROFILED_FILE, STACK_PAGE, SHOWCASE_PAGE):
        (tmp_path / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(UQF_ROOT / rel, tmp_path / rel)
    return tmp_path


def _snapshot(root: Path) -> dict[Path, str]:
    files = {rel: (root / rel).read_text() for rel in _TRACKED}
    for d in (
        "src/etl/streaming",
        "src/etl/workers",
        "src/etl/sources",
        "src/etl/transforms",
        "src/etl/reactions",
        "tests/q",
        "scripts/examples",
    ):
        files.update({p.relative_to(root): p.read_text() for p in (root / d).glob("*.q")})
    return files


def _remove(root: Path, name: str, **kwargs) -> None:
    plan_removal(root, name, **kwargs).apply(root)


def test_a_feed_and_its_consumer_round_trip_exactly(tree):
    before = _snapshot(tree)
    write.apply_plan(
        jobs.streaming_job(
            "pulse",
            [],
            "pulse",
            "sym:symbol, px:float",
            period="0D00:00:00.500",
            profile="crypto",
            known_profiles=("crypto",),
        ),
        tree,
    )
    write.apply_plan(
        jobs.streaming_job(
            "pulsestat",
            ["pulse"],
            "pulse_stats",
            "sym:symbol, n:long",
            known_tables={"pulse"},
            unprofiled="a demo aggregate, started by hand",
            known_profiles=("crypto",),
        ),
        tree,
    )
    assert _snapshot(tree) != before
    _remove(tree, "pulsestat")
    _remove(tree, "pulse")
    after = _snapshot(tree)
    changed = sorted(str(p) for p in set(before) | set(after) if before.get(p) != after.get(p))
    assert not changed, f"not restored: {changed}"


def test_a_backfill_round_trips_with_its_source(tree):
    before = _snapshot(tree)
    write.apply_plan(
        backfill.bounded_worker(
            "ledger", "ledger", "sym:symbol, amt:float", transport="odbc", check=True
        ),
        tree,
    )
    _remove(tree, "ledger")
    assert _snapshot(tree) == before


def test_a_reaction_round_trips_exactly(tree):
    """Its file and its test - and nothing else is touched, since a reaction
    has no table, profile or port, and no list names its suite."""
    before = _snapshot(tree)
    plan = reaction(
        "rebuild_exposure",
        "demo_deals",
        ["positions"],
        producers={"demo_deals": ["deals_backfill1"]},
        taken=set(),
    )
    write.apply_plan(plan, tree)
    assert _snapshot(tree) != before
    removal = plan_removal(tree, "rebuild_exposure")
    assert not removal.rewrites
    removal.apply(tree)
    assert _snapshot(tree) == before


def test_a_feed_whose_file_is_gone_is_still_removed_by_name(tree):
    """#2945: with the job file deleted by hand, its registrations stayed, each
    refused `uqs job new`'s rerun in turn, and remove found no job. They are
    found by name now, and the round trip is exact."""
    before = _snapshot(tree)
    write.apply_plan(
        jobs.streaming_job("half", [], "half_out", "sym:symbol, px:float", unprofiled="on demand"),
        tree,
    )
    (tree / "src/etl/streaming/half.q").unlink()
    removal = plan_removal(tree, "half")
    assert "no job file for half" in removal.notes[0]
    removal.apply(tree)
    assert _snapshot(tree) == before


def test_a_backfill_whose_worker_is_gone_takes_its_source_and_example(tree):
    before = _snapshot(tree)
    write.apply_plan(backfill.bounded_worker("ledger", "ledger", "sym:symbol, amt:float"), tree)
    (tree / "src/etl/workers/ledger_backfill.q").unlink()
    _remove(tree, "ledger")
    assert _snapshot(tree) == before


def test_a_name_with_nothing_left_is_still_refused_as_no_job(tree):
    with pytest.raises(UqsError, match="0 job files match 'nosuchjob'"):
        plan_removal(tree, "nosuchjob")


def test_a_written_test_left_behind_is_refused_without_the_override(tree):
    """The leftovers go on the rule the job file's would: a file no longer
    as the scaffold wrote it is written work."""
    write.apply_plan(
        jobs.streaming_job("half", [], "half_out", "sym:symbol, px:float", unprofiled="x"), tree
    )
    (tree / "src/etl/streaming/half.q").unlink()
    test = tree / "tests/q/test_half.q"
    test.write_text(test.read_text().replace("SCAFFOLDED", "written"))
    with pytest.raises(UqsError, match="tests/q/test_half.q no longer read as the scaffold"):
        plan_removal(tree, "half")
    assert plan_removal(tree, "half", force=True).deletes == [Path("tests/q/test_half.q")]


@pytest.mark.parametrize(
    ("name", "refusal"),
    [
        (
            "crossarb",
            r"crossarb1 is declared by job cross_arbitrage .*uqs job remove cross_arbitrage",
        ),
        ("tap", r"tap1 is a process the stack runs that no job declares"),
    ],
)
def test_a_name_another_process_answers_to_is_refused_not_stripped(tree, name, refusal):
    """MODSCAF3-1: with no job file named NAME, the leftovers path took NAME1
    for the scaffold's process and dropped it from the profiles - crossarb1,
    cross_arbitrage's live process, and tap1, which has its own script - and
    reported success."""
    before = _snapshot(tree)
    for force in (False, True):
        with pytest.raises(UqsError, match=refusal):
            plan_removal(tree, name, force=force)
    assert _snapshot(tree) == before


def test_a_shorthand_for_a_living_stream_job_named_like_a_backfill_is_refused(tree):
    """MODSCAF3-1: `remove zq_lag` read a streaming job zq_lag_backfill as a
    backfill's leftovers, and planned to delete its test and doc stubs while
    its job file stayed."""
    write.apply_plan(
        jobs.streaming_job("zq_lag_backfill", [], "zq_lag_out", _FEED, unprofiled="x"), tree
    )
    with pytest.raises(UqsError, match="zq_lag_backfill is declared by job zq_lag_backfill"):
        plan_removal(tree, "zq_lag")
    assert Path("tests/q/test_zq_lag_backfill.q") in plan_removal(tree, "zq_lag_backfill").deletes


def test_a_written_test_that_kept_the_generated_header_is_refused(tree):
    """MODSCAF3-16: the stub's header says SCAFFOLDED, and a test written first
    - as the stub asks - that kept it was deleted as a scaffold. A test is
    proven unwritten by the regenerated stub, not by its markers."""
    write.apply_plan(
        jobs.streaming_job("zq_m", ["trades"], "zq_m_out", _FEED, unprofiled="x"), tree
    )
    test = tree / "tests/q/test_zq_m.q"
    header = "\n".join(test.read_text().splitlines()[:5])
    test.write_text(
        header + '\n\n.qt.qpipe.job.zq_m.test_real:{[t] .qunit.assertEquals[1;1;"real"]}\n'
    )
    with pytest.raises(UqsError, match="tests/q/test_zq_m.q no longer read as the scaffold"):
        plan_removal(tree, "zq_m")
    assert Path("tests/q/test_zq_m.q") in plan_removal(tree, "zq_m", force=True).deletes


def test_a_config_key_spelling_a_source_is_not_a_reader(tree):
    """MODSCAF3-4: a dictionary key in another suite that spelled the source's
    name kept the source, and through it the table, catalog and expected
    entries. Only a reference that resolves to the source reads it."""
    before = _snapshot(tree)
    write.apply_plan(
        backfill.bounded_worker("zq_rates", "zq_rates_tbl", "sym:symbol, mid:float"), tree
    )
    other = tree / "tests/q/test_zq_config.q"
    other.write_text("x:id s[enlist[`zq_rates]!enlist enlist[`PLN]!enlist 0.25];\n")
    removal = plan_removal(tree, "zq_rates")
    assert Path("src/etl/sources/zq_rates.q") in removal.deletes, removal.notes
    removal.apply(tree)
    other.unlink()
    assert _snapshot(tree) == before


def test_an_enlist_dict_key_spelling_a_table_is_not_a_use(tree):
    """#3467: `enlist[`rates]!...` is a dictionary key; it kept the scaffolded table."""
    before = _snapshot(tree)
    write.apply_plan(jobs.streaming_job("zq_pf", [], "zq_rates", "px:float"), tree)
    other = tree / "tests/q/test_zq_markout.q"
    other.write_text("x:id s[enlist[`zq_rates]!enlist enlist[`PLN]!enlist 0.25];\n")
    removal = plan_removal(tree, "zq_pf")
    assert not any("kept table zq_rates" in n for n in removal.notes), removal.notes
    removal.apply(tree)
    other.unlink()
    assert _snapshot(tree) == before


def _cli_remove(tree, monkeypatch, *args):
    from typer.testing import CliRunner

    from uqs import cli
    from uqs.cli.job import remove as remove_cli

    monkeypatch.setattr(remove_cli, "_paths", lambda: type("P", (), {"repo_root": tree})())
    monkeypatch.setattr(remove_cli, "report_regeneration", lambda root: True)
    return CliRunner().invoke(cli.app, ["job", "remove", "pulse", *args])


def test_a_reference_holding_square_brackets_is_printed_as_text(tree, monkeypatch):
    """#3464: a line naming the job with `[/mnt/src]` crashed Rich with a MarkupError."""
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    guide = tree / "docs/guide.md"
    guide.parent.mkdir(parents=True, exist_ok=True)
    guide.write_text("Start `pulse1` first, [red]v2[/red] from [/mnt/src]\n")
    result = _cli_remove(tree, monkeypatch, "-n")
    assert result.exit_code == 0, result.output
    assert "[/mnt/src]" in result.output


def test_a_strict_dry_run_exits_as_the_real_run_does(tree, monkeypatch):
    """#3466: --strict --dry-run said it would refuse and exited 0."""
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    guide = tree / "docs/guide.md"
    guide.parent.mkdir(parents=True, exist_ok=True)
    guide.write_text("Start `pulse1` first.\n")
    assert _cli_remove(tree, monkeypatch, "-n", "--strict").exit_code == 1
    assert _cli_remove(tree, monkeypatch, "--strict", "-y").exit_code == 1
    assert _cli_remove(tree, monkeypatch, "-n").exit_code == 0


_FEED = "sym:symbol, px:float"
_FEED_TABLE = table_definition("rt_ticks", parse_columns(_FEED))
_REF_TABLE = table_definition("rt_ref", parse_columns(_FEED))
_DEFS = {"rt_ticks": definition_columns(_FEED_TABLE), "rt_ref": definition_columns(_REF_TABLE)}
_KNOWN = {"rt_ticks", "rt_ref"}

#: One plan per job kind the scaffold supports, built when the test runs - each
#: reads the two feeds the tree holds by then.
_KINDS = {
    "poll feed": lambda: jobs.streaming_job("rtpoll", [], "rt_poll", _FEED, poll=True),
    "etl handler": lambda: jobs.streaming_job(
        "rtetl", ["rt_ticks"], "rt_stats", "sym:symbol, n:long", known_tables=_KNOWN
    ),
    "passthrough": lambda: jobs.streaming_job(
        "rtpass",
        ["rt_ticks"],
        "rt_echo",
        _FEED,
        known_tables=_KNOWN,
        transform="passthrough",
        definitions={"rt_ticks": _FEED_TABLE},
    ),
    "derive": lambda: jobs.streaming_job(
        "rtderive",
        ["rt_ticks"],
        "rt_derived",
        "sym:symbol, n:long",
        known_tables=_KNOWN,
        transform="derive",
        definitions={"rt_ticks": _FEED_TABLE},
    ),
    "normalizer": lambda: normalizer(
        "rtnorm",
        ["rt_ticks"],
        parse_columns("sym:symbol, mid:float"),
        {"rt_ticks": _DEFS["rt_ticks"]},
        known_tables=_KNOWN,
    ),
    "horizon": lambda: horizon_job(
        "rthz",
        ["rt_ticks", "rt_ref"],
        parse_columns("sym:symbol, px:float"),
        _DEFS,
        "0D00:00:10",
        known_tables=_KNOWN,
    ),
    "backfill (ipc)": lambda: backfill.bounded_worker("rtbf", "rt_hist", _FEED),
    "backfill (derive)": lambda: backfill.bounded_worker(
        "rtbfd", "rt_bfd", _FEED, transform="derive"
    ),
    "backfill (local)": lambda: backfill.bounded_worker(
        "rtloc", "rt_loc", _FEED, transport="local"
    ),
}


@pytest.mark.parametrize("label", list(_KINDS))
def test_every_job_kind_scaffolds_and_removes_exactly(tree, label):
    """Scaffold then remove, for each supported kind: the tree is byte-identical
    to before, and the scaffold named the suite after the job it tests without
    asking any list to know it (#1412)."""
    write.apply_plan(jobs.streaming_job("rt_feed", [], "rt_ticks", _FEED), tree)
    write.apply_plan(jobs.streaming_job("rt_reffeed", [], "rt_ref", _FEED), tree)
    before = _snapshot(tree)
    plan = _KINDS[label]()
    write.apply_plan(plan, tree)
    assert _snapshot(tree) != before
    tests = [
        a for a in plan.actions if a.path.parent == Path("tests/q") and a.mode.value == "create"
    ]
    assert tests, "a kind with no test would be a job nothing checks"
    suite = jobs.test_namespace(plan.name)
    assert suite == f"qt.qpipe.job.{plan.name}"
    assert all(f".{suite}." in a.body for a in tests), (label, suite)
    _remove(tree, plan.name)
    assert _snapshot(tree) == before, label


#: A hand-written q script that reads the pulse table without subscribing to it.
_PULSE_REPORT = Path("scripts/pulse_report.q")


def _pulse_and_a_reader(tree: Path, extra: str = "") -> Path:
    """The pulse feed, and a q script that reads its table: a use of the
    table, but no subscription, so removing pulse is not refused (#2925)."""
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    (tree / _PULSE_REPORT).write_text("/ a report\nn:count select from `pulse\n" + extra)
    return tree / _PULSE_REPORT


def test_a_table_something_else_reads_is_kept(tree):
    _pulse_and_a_reader(tree)
    removal = plan_removal(tree, "pulse")
    assert TABLES_FILE not in removal.rewrites, "pulse_report.q still reads pulse"
    assert any(f"kept table pulse: {_PULSE_REPORT} uses it" in n for n in removal.notes)


def test_a_producer_another_job_subscribes_to_is_refused_naming_the_subscriber(tree):
    """#2925: the table was kept, the removal exited 0, and every profile
    holding the subscriber then started it with nothing feeding it."""
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    write.apply_plan(
        jobs.streaming_job("pulsestat", ["pulse"], "pulse_stats", "n:long", known_tables={"pulse"}),
        tree,
    )
    refusal = (
        r"pulse cannot be removed while another job depends on it: pulsestat "
        r"\(src/etl/streaming/pulsestat.q\) subscribes to pulse, which only pulse publishes "
        r"- remove it first"
    )
    for force in (False, True):
        with pytest.raises(UqsError, match=refusal):
            plan_removal(tree, "pulse", force=force)


def test_a_producer_whose_table_something_else_publishes_is_removable(tree):
    """A second publisher still feeds the subscriber, so nothing is refused."""
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    write.apply_plan(
        jobs.streaming_job("pulse_too", [], "pulse", None, known_tables={"pulse"}), tree
    )
    write.apply_plan(
        jobs.streaming_job("pulsestat", ["pulse"], "pulse_stats", "n:long", known_tables={"pulse"}),
        tree,
    )
    removal = plan_removal(tree, "pulse")
    assert any("kept table pulse" in n for n in removal.notes), removal.notes


def test_a_source_another_worker_reads_is_kept(tree):
    write.apply_plan(backfill.bounded_worker("ledger", "ledger", "amt:float"), tree)
    write.apply_plan(
        backfill.bounded_worker(
            "ledger_eur",
            "ledger",
            None,
            source="ledger",
            reuse_source=True,
            define_table=False,
            partition="EURUSD",
        ),
        tree,
    )
    removal = plan_removal(tree, "ledger")
    assert Path("src/etl/sources/ledger.q") not in removal.deletes
    assert any("kept table ledger" in n for n in removal.notes)


def test_the_last_worker_on_a_shared_source_takes_the_table_its_source_reads(tree):
    """#3204 UQS3-2: removing the source's first worker kept its table - the
    source names it - and removing the last then deleted the source but left
    the table behind, defined by a job that was gone."""
    before = _snapshot(tree)
    write.apply_plan(backfill.bounded_worker("ledger", "ledger", "amt:float"), tree)
    write.apply_plan(
        backfill.bounded_worker(
            "ledger_two", "ledger_two", "amt:float", source="ledger", reuse_source=True
        ),
        tree,
    )
    _remove(tree, "ledger")
    removal = plan_removal(tree, "ledger_two")
    assert any("removed table ledger" in n for n in removal.notes), removal.notes
    removal.apply(tree)
    after = _snapshot(tree)
    changed = sorted(str(p) for p in set(before) | set(after) if before.get(p) != after.get(p))
    assert not changed, f"not restored: {changed}"


def test_a_written_job_is_refused_without_force(tree):
    """alert_sink carries no SCAFFOLDED marker: it is real work, not a scaffold."""
    with pytest.raises(UqsError, match="carries no SCAFFOLDED marker - it was written by hand"):
        plan_removal(tree, "alert_sink")
    assert (
        Path("src/etl/streaming/alert_sink.q")
        in plan_removal(tree, "alert_sink", force=True).deletes
    )


def test_a_name_that_matches_no_job_is_refused(tree):
    with pytest.raises(UqsError, match="0 job files match 'nope'"):
        plan_removal(tree, "nope")


def test_nothing_is_touched_until_apply(tree):
    before = _snapshot(tree)
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    scaffolded = _snapshot(tree)
    plan_removal(tree, "pulse")
    assert _snapshot(tree) == scaffolded != before


# ------------------------------------------------ what still names it (#717)


def _referenced(removal) -> set[str]:
    return {str(r.path) for r in removal.references}


def test_a_fresh_scaffold_leaves_nothing_naming_it(tree):
    """Every file a scaffold writes is one the removal edits or deletes, so a
    job nobody has built on is reported clean - the rewritten files are
    searched in their NEW text, not as they are on disk."""
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    assert plan_removal(tree, "pulse").references == []


@pytest.mark.parametrize(
    "rel",
    ["output/uqs/logs/pulse1.log.txt", "python/uqs/src/uqs/generated/q_producers.py"],
)
def test_run_output_and_a_regenerated_file_are_not_references(tree, rel):
    # UQSREST-8: the stack's gitignored output/ was searched; UQS3-1: so was
    # q_producers.py, which regeneration rewrites - either made --strict refuse.
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    (tree / rel).parent.mkdir(parents=True, exist_ok=True)
    (tree / rel).write_text('"pulse": ("pulse",),\n')
    assert plan_removal(tree, "pulse").references == []


def test_an_example_and_a_docs_page_naming_it_are_listed(tree):
    """The acceptance case: hdb_transfer has an example script and a docs page,
    which --even-if-edited would otherwise have left stale."""
    for rel in ("scripts/examples/hdb_transfer_example.q", "docs/scaffolding/hdb-transfer.md"):
        (tree / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(UQF_ROOT / rel, tree / rel)
    removal = plan_removal(tree, "hdb_transfer", force=True)
    assert {
        "scripts/examples/hdb_transfer_example.q",
        "docs/scaffolding/hdb-transfer.md",
    } <= _referenced(removal)
    assert all(r.line > 0 for r in removal.references), "each with its line number"
    assert "still named in" in removal.render()


def test_what_the_removal_keeps_is_not_reported(tree):
    """A table something else reads is kept, so its other mentions are why it
    stays - not something left behind."""
    _pulse_and_a_reader(tree)
    removal = plan_removal(tree, "pulse")
    assert str(_PULSE_REPORT) not in _referenced(removal)


def test_a_kept_table_does_not_hide_a_call_into_the_removed_job(tree):
    """#1589: the job and its table share a name. A script reads the table,
    so the table stays - but a call into the removed job's namespace is still a
    reference, not a use of the table."""
    _pulse_and_a_reader(tree, "poke:{[] .qpipe.job.pulse.on_timer[]}\n")
    removal = plan_removal(tree, "pulse")
    assert any("kept table pulse" in n for n in removal.notes)
    refs = [r for r in removal.references if r.path == _PULSE_REPORT]
    assert [r.text for r in refs] == ["poke:{[] .qpipe.job.pulse.on_timer[]}"]


def test_a_name_inside_a_longer_one_is_not_a_reference(tree):
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    (tree / "docs").mkdir(exist_ok=True)
    (tree / "docs" / "note.md").write_text("pulsed and pulse_extra are other things\n")
    assert plan_removal(tree, "pulse").references == []
    (tree / "docs" / "note.md").write_text("see `pulse1`\n")
    assert _referenced(plan_removal(tree, "pulse")) == {"docs/note.md"}, "its process is named"


def test_prose_names_a_job_only_as_code(tree):
    """MODSCAF-11: a job named for a common word was named by every sentence
    holding the word, so --strict never passed for it. In prose a name counts
    in a code span, a fenced block, a file name or a qualified q name."""
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    (tree / "docs").mkdir(exist_ok=True)
    note = tree / "docs" / "note.md"
    note.write_text("a steady pulse of quotes\nthe pulse is the heartbeat\n")
    assert plan_removal(tree, "pulse").references == []
    for named in ("`uqs job new pulse`", "src/etl/streaming/pulse.q", ".qpipe.job.pulse.x"):
        note.write_text(f"see {named} here\n")
        assert _referenced(plan_removal(tree, "pulse")) == {"docs/note.md"}, named
    note.write_text("```\nuqs start pulse1\n```\n")
    assert [r.line for r in plan_removal(tree, "pulse").references] == [2]
    (tree / "docs" / "note.q").write_text("/ pulse beats\n")
    assert _referenced(plan_removal(tree, "pulse")) == {"docs/note.md", "docs/note.q"}, "q is code"


def test_strict_refuses_and_dry_run_only_says_it_would(tree, monkeypatch):
    from typer.testing import CliRunner

    from uqs import cli
    from uqs.cli.job import remove as remove_cli

    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    (tree / "docs").mkdir(exist_ok=True)
    (tree / "docs" / "note.md").write_text("the `pulse` job\n")
    monkeypatch.setattr(remove_cli, "_paths", lambda: type("P", (), {"repo_root": tree})())
    refused: list[str] = []

    def record(exc: Exception) -> None:
        refused.append(str(exc))
        raise SystemExit(1)

    monkeypatch.setattr(remove_cli, "_die", record)
    runner = CliRunner()
    shown = runner.invoke(cli.app, ["job", "remove", "pulse", "--dry-run", "--strict"])
    assert shown.exit_code == 1 and "--strict would refuse" in shown.output  # #3466
    result = runner.invoke(cli.app, ["job", "remove", "pulse", "--strict", "--yes"])
    assert result.exit_code == 1 and refused and "1 line(s)" in refused[0]
    assert (tree / "src/etl/streaming/pulse.q").is_file(), "and nothing was removed"


def test_a_guest_writer_does_not_take_an_authored_table(tree):
    """#1585: a job that only publishes onto a table it did not define leaves
    that table - its definition, comment, catalog entry and expected entry."""
    write.apply_plan(jobs.streaming_job("audit_existing", [], "audit_existing", "px:float"), tree)
    tables = tree / TABLES_FILE
    # Make the table authored: the scaffold's comment rewritten by hand.
    text = tables.read_text().replace(
        "/ audit_existing1's output. SCAFFOLDED: <one line: what a row means>",
        "/ Hand-written: an audit print, one row per check.",
    )
    tables.write_text(text)
    # Nothing else writes or reads it: only its authored definition remains.
    (tree / "src/etl/streaming/audit_existing.q").unlink()
    (tree / "tests/q/test_audit_existing.q").unlink()
    before = _snapshot(tree)
    write.apply_plan(
        jobs.streaming_job(
            "audit_guest", [], "audit_existing", None, known_tables={"audit_existing"}
        ),
        tree,
    )
    removal = plan_removal(tree, "audit_guest")
    assert any("kept table audit_existing" in n for n in removal.notes)
    removal.apply(tree)
    after = _snapshot(tree)
    changed = sorted(str(p) for p in set(before) | set(after) if before.get(p) != after.get(p))
    assert not changed, f"not restored: {changed}"


def test_a_feed_with_a_list_column_round_trips_with_its_nested_declaration(tree):
    # #1567: the table's definition went but its `.qetl.plant.nested` line
    # stayed, and plant_tables.q then failed to load: no table to resolve.
    before = _snapshot(tree)
    write.apply_plan(
        jobs.streaming_job(
            "listbook",
            [],
            "listbook",
            "sym:symbol, levels:list",
            unprofiled="a demo feed, started by hand",
            known_profiles=("crypto",),
        ),
        tree,
    )
    assert ".qetl.plant.nested[`listbook;" in (tree / TABLES_FILE).read_text()
    _remove(tree, "listbook")
    assert ".qetl.plant.nested[`listbook;" not in (tree / TABLES_FILE).read_text()
    after = _snapshot(tree)
    changed = sorted(str(p) for p in set(before) | set(after) if before.get(p) != after.get(p))
    assert not changed, f"not restored: {changed}"


def test_a_copied_sort_rule_goes_with_its_table_and_the_plant_still_loads(tree, q_binary):
    # UQSREST-3: a --schema-from scaffold writes a `.qetl.plant.sorting` line;
    # removal dropped the definition but kept that line, and plant_tables.q
    # then refused to load: "plant: no table sortbook".
    import subprocess

    from uqs.scaffold.columns import Shape

    # hunt1220 roundtrip #2: a copy carries its source's row ids and conditions too
    shape = Shape(
        (("time", "`timestamp$()"), ("sym", "`g#`symbol$()"), ("px", "`float$()"),
         ("rid", "`long$()"), ("priced_rid", "`long$()")),
        (),
        (("sym", "p"), ("time", "")),
        "rid",
        (("priced", "not null px"),),
    )  # fmt: skip
    before = _snapshot(tree)
    write.apply_plan(
        jobs.streaming_job(
            "sortbook",
            [],
            "sortbook",
            shape,
            unprofiled="a demo feed, started by hand",
            known_profiles=("crypto",),
        ),
        tree,
    )
    written = (tree / TABLES_FILE).read_text()
    assert ".qetl.plant.sorting[`sortbook;" in written
    assert ".qetl.plant.row_ids[`sortbook]:`rid;" in written
    assert '.qetl.plant.condition[`sortbook;`priced;"not null px"];' in written
    _remove(tree, "sortbook")
    assert "`sortbook" not in (tree / TABLES_FILE).read_text()
    after = _snapshot(tree)
    changed = sorted(str(p) for p in set(before) | set(after) if before.get(p) != after.get(p))
    assert not changed, f"not restored: {changed}"
    q, env = q_binary
    boot = tree / "load_plant.q"
    boot.write_text(
        '\\l src/etl/plant_registry.q\n\\l src/etl/plant_tables.q\n-1 "loaded";\nexit 0\n'
    )
    run = subprocess.run(
        [q, str(boot), "-q"], cwd=tree, env=env, capture_output=True, text=True, timeout=60
    )
    assert run.stdout.strip() == "loaded", run.stdout + run.stderr


def _literal(text: str, name: str):
    """The dict literal `name` is assigned in a profiles module's source."""
    import ast

    for node in ast.parse(text).body:
        if (
            isinstance(node, ast.AnnAssign)
            and getattr(node.target, "id", None) == name
            and node.value is not None
        ):
            return ast.literal_eval(node.value)
    raise AssertionError(f"no {name} in that source")


@pytest.mark.parametrize("proc", ["default", "crypto"])
def test_removing_a_process_named_like_a_profile_keeps_that_profile(proc):
    # #1566: a process named `default` was removed by dropping every entry
    # keyed `"default": (`, which is PROFILES["default"] itself.
    from uqs.scaffold import profile
    from uqs.scaffold.remove_edits import drop_from_profiles

    before = PROFILES_FILE.read_text()
    joined = profile._with_member(before, "arbitrage", proc)
    after = drop_from_profiles(joined, proc)
    assert _literal(after, "PROFILES") == _literal(before, "PROFILES")
    exempt = UNPROFILED_FILE.read_text()
    assert drop_from_profiles(exempt, proc) == exempt


def _fx_one_per_line(text: str, extra: str) -> str:
    """profiles.py with the fx profile written a member per line, plus `extra`
    - the layout "add it by hand" leaves a profile past the line limit."""
    one_line = '    "fx": ("posbook1", "fxpositions1", "last_value1"),\n'
    assert one_line in text, "the fx profile as profiles.py writes it"
    members = ["posbook1", "fxpositions1", extra, "last_value1"]
    return text.replace(
        one_line, '    "fx": (\n' + "".join(f'        "{m}",\n' for m in members) + "    ),\n"
    )


def test_removing_a_process_drops_it_from_a_profile_written_a_member_per_line():
    """#2926: only a one-line tuple was edited, so the process stayed in a
    multi-line profile, the removal reported success and the profile could
    no longer start."""
    from uqs.scaffold.remove_edits import drop_from_profiles

    before = PROFILES_FILE.read_text()
    listed = _fx_one_per_line(before, "zq_ml1")
    after = drop_from_profiles(listed, "zq_ml1")
    assert _literal(after, "PROFILES") == _literal(before, "PROFILES")
    assert after == _fx_one_per_line(before, "zq_ml1").replace('        "zq_ml1",\n', "")


def test_removing_from_a_profile_job_new_wrapped_keeps_the_shape_ruff_format_keeps():
    """#2917 wraps a profile past 100 characters a member per line; #2926's
    removal reads that shape back. Dropping the member that brings it under
    the limit leaves it wrapped (the trailing comma keeps ruff from joining
    it, and job new keeps a wrapped profile wrapped), and dropping the last
    leaves `()`, not `(\n    ),`, which ruff format would rewrite."""
    from uqs.scaffold.profile import _with_member
    from uqs.scaffold.remove_edits import drop_from_profiles

    base = 'PROFILES: dict[str, tuple[str, ...]] = {\n    "p": ("job_a",),\n}\n'
    long_b, long_c = "job_b_with_a_rather_long_plausible_name1", "job_c_with_a_longer_name2"
    wrapped = _with_member(_with_member(_with_member(base, "p", long_b), "p", long_c), "p", "job_d")

    def shape(*members: str) -> str:
        body = "".join(f'        "{m}",\n' for m in members)
        return f'PROFILES: dict[str, tuple[str, ...]] = {{\n    "p": (\n{body}    ),\n}}\n'

    assert wrapped == shape("job_a", long_b, long_c, "job_d"), "the shape job new writes"
    under = drop_from_profiles(wrapped, long_c)
    assert under == shape("job_a", long_b, "job_d")
    assert _with_member(under, "p", "job_e") == shape("job_a", long_b, "job_d", "job_e")
    for proc in (long_b, "job_d", "job_a"):
        under = drop_from_profiles(under, proc)
    assert under == 'PROFILES: dict[str, tuple[str, ...]] = {\n    "p": (),\n}\n'


def test_a_profile_layout_the_removal_cannot_edit_refuses_the_removal():
    """Rather than leave the process in a profile and report success (#2926)."""
    from uqs.scaffold.remove_edits import drop_from_profiles

    text = PROFILES_FILE.read_text().replace(
        '"fx": ("posbook1", "fxpositions1", "last_value1"),',
        '"fx": ("posbook1", "fxpositions1",\n           "zq_ml1", "last_value1"),',
    )
    with pytest.raises(UqsError, match=r"still lists zq_ml1 in a profile this cannot edit"):
        drop_from_profiles(text, "zq_ml1")


def test_removing_an_exempt_process_named_like_a_profile_drops_only_its_exemption():
    from uqs.scaffold import profile
    from uqs.scaffold.remove_edits import drop_from_profiles

    before = UNPROFILED_FILE.read_text()
    exempt = profile._with_unprofiled(
        before, profile._unprofiled_entry("default", "a demo, started by hand")
    )
    assert "default" in _literal(exempt, "UNPROFILED")
    after = drop_from_profiles(exempt, "default")
    assert after == before


def test_a_written_job_is_removed_only_through_the_named_override(tree, monkeypatch):
    """#1852: the bypass is `--override even-if-edited --reason`, as every other is."""
    argv = ["--override", "even-if-edited", "--reason", "rewriting it from scratch"]
    from typer.testing import CliRunner

    from uqs import cli
    from uqs.cli.job import remove as remove_cli

    runner = CliRunner()
    monkeypatch.setattr(remove_cli, "_paths", lambda: type("P", (), {"repo_root": tree})())
    errors: list[str] = []

    def record(exc: Exception) -> None:
        errors.append(str(exc))
        raise SystemExit(1)

    monkeypatch.setattr(remove_cli, "_die", record)
    refused = runner.invoke(cli.app, ["job", "remove", "alert_sink", "--dry-run"])
    assert refused.exit_code == 1 and any("even-if-edited" in e for e in errors)
    errors.clear()
    shown = runner.invoke(cli.app, ["job", "remove", "alert_sink", "--dry-run", *argv])
    assert shown.exit_code == 0 and errors == [], errors
    assert "alert_sink.q" in shown.output


def test_a_removal_not_confirmed_exits_1_and_removes_nothing(tree, monkeypatch):
    """A no to `job remove` exited 0 while every other command's no exited 1,
    and with no terminal it prompted into the void (#1885)."""
    from typer.testing import CliRunner

    from uqs import cli
    from uqs.cli.common import safety
    from uqs.cli.job import remove as remove_cli

    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    monkeypatch.setattr(remove_cli, "_paths", lambda: type("P", (), {"repo_root": tree})())
    runner = CliRunner()
    unasked = runner.invoke(cli.app, ["job", "remove", "pulse"])
    assert unasked.exit_code == 1 and "Aborted" not in unasked.output
    monkeypatch.setattr(safety, "interactive", lambda: True)
    declined = runner.invoke(cli.app, ["job", "remove", "pulse"], input="n\n")
    assert declined.exit_code == safety.EXIT_DECLINED == 1
    assert (tree / "src/etl/streaming/pulse.q").is_file(), "and nothing was removed"


# --------------------------- only what the scaffold provably wrote goes (#2831-#2843)


def _with_python(tree: Path) -> Path:
    """The tree, with the directories a connector scaffold writes into."""
    from uqs.scaffold.external import EXTERNAL_DIR, PY_TEST_DIR

    for rel in (EXTERNAL_DIR, PY_TEST_DIR):
        (tree / rel).mkdir(parents=True, exist_ok=True)
    return tree


def test_a_plain_job_named_like_a_shipped_connector_leaves_its_modules(tree):
    """#2831: a subscriber called `kafka` is not the Kafka connector: the
    hand-written kafka_streamer.py and kafka_feed.py are not its to delete."""
    from uqs.scaffold.external import EXTERNAL_DIR

    _with_python(tree)
    for module in ("kafka_streamer.py", "kafka_feed.py"):
        shutil.copy2(UQF_ROOT / EXTERNAL_DIR / module, tree / EXTERNAL_DIR / module)
    write.apply_plan(jobs.streaming_job("kafka", [], "zz_k", "sym:symbol, px:float"), tree)
    removal = plan_removal(tree, "kafka")
    assert not [p for p in removal.deletes if p.suffix == ".py"], removal.deletes
    assert any("kafka_feed.py" in n for n in removal.notes), removal.notes
    removal.apply(tree)
    assert (tree / EXTERNAL_DIR / "kafka_streamer.py").is_file()
    assert (tree / EXTERNAL_DIR / "kafka_feed.py").is_file()


def _connector(tree: Path) -> None:
    from uqs.scaffold.external import external_feed

    write.apply_plan(
        external_feed(
            "zq_conn",
            "zq_conn_raw",
            "zq_conn_out",
            "sym:symbol, px:float",
            known_tables=set(),
            unprofiled="a test feed",
        ),
        _with_python(tree),
    )


@pytest.mark.parametrize(
    "written",
    [
        "python/uqs/src/uqs/external/zq_conn_streamer.py",
        "python/uqs/tests/test_zq_conn_streamer.py",
        "tests/q/test_zq_conn.q",
        "python/uqs/src/uqs/external/zq_conn_feed.py",
    ],
)
def test_a_written_file_of_a_scaffolded_job_needs_the_override(tree, written):
    """#2832: only the job file's marker was checked, so a written streamer,
    feed module or test went with the scaffold - silently."""
    _connector(tree)
    path = tree / written
    path.write_text(path.read_text().replace("SCAFFOLDED", "written") + "\n# real work\n")
    with pytest.raises(UqsError, match=re.escape(written)):
        plan_removal(tree, "zq_conn")
    assert Path(written) in plan_removal(tree, "zq_conn", force=True).deletes


def test_an_unedited_connector_still_goes_whole(tree):
    from uqs.scaffold.external import external_files

    _connector(tree)
    removal = plan_removal(tree, "zq_conn")
    assert {Path(f) for f in external_files("zq_conn")} <= set(removal.deletes)


def test_a_source_a_streaming_job_reads_is_kept(tree):
    """#2833: only other bounded workers were asked; a streaming feed reading
    the source through `.qetl.source.for_source` lost it, override or not."""
    write.apply_plan(backfill.bounded_worker("zq_deals", "zq_deals_hist", "amt:float"), tree)
    write.apply_plan(jobs.streaming_job("zq_deals_feed", [], "zq_deals_live", "amt:float"), tree)
    feed = tree / "src/etl/streaming/zq_deals_feed.q"
    feed.write_text(feed.read_text() + "src:.qetl.source.for_source `zq_deals\n")
    for force in (False, True):
        removal = plan_removal(tree, "zq_deals", force=force)
        assert Path("src/etl/sources/zq_deals.q") not in removal.deletes
        assert any("zq_deals_feed.q" in n for n in removal.notes), removal.notes


def _twin(tree: Path) -> None:
    write.apply_plan(jobs.streaming_job("zq_a", [], "zq_a_t", "sym:symbol, px:float"), tree)
    write.apply_plan(
        backfill.bounded_worker(
            "zq_a_hist", "zq_a_t", "sym:symbol, px:float", twin_of="zq_a", define_table=False
        ),
        tree,
    )


def test_a_job_with_a_twin_is_refused_naming_the_twin(tree):
    """#2834: the live job went and its twin's twin_of resolved to nothing."""
    _twin(tree)
    with pytest.raises(UqsError, match=r"zq_a_hist_backfill.*remove it first"):
        plan_removal(tree, "zq_a", force=True)


def test_removing_a_twin_does_not_list_its_streaming_jobs_lines_as_leftovers(tree):
    """C09: the twin's source shares its name with the streaming job that stays, so every
    line of that job was listed as one to "remove or rewrite by hand"."""
    write.apply_plan(jobs.streaming_job("zq_c", [], "zq_c_t", "sym:symbol, px:float"), tree)
    write.apply_plan(
        backfill.bounded_worker(
            "zq_c", "zq_c_t", "sym:symbol, px:float", twin_of="zq_c", define_table=False
        ),
        tree,
    )
    removal = plan_removal(tree, "zq_c_backfill")
    assert Path("src/etl/sources/zq_c.q") in removal.deletes, "the twin's source goes"
    stale = {str(ref.path) for ref in removal.references}
    assert not {p for p in stale if "streaming/zq_c.q" in p or "test_zq_c.q" in p}, (
        removal.references
    )


def test_a_worker_a_reaction_watches_is_refused_naming_the_reaction(tree):
    write.apply_plan(backfill.bounded_worker("zq_bf", "zq_bf", "amt:float"), tree)
    write.apply_plan(
        reaction("zq_re", "zq_bf", ["zq_re"], producers={"zq_bf": ["zq_bf1"]}, taken=set()),
        tree,
    )
    with pytest.raises(UqsError, match=r"zq_re.*remove it first"):
        plan_removal(tree, "zq_bf", force=True)


def test_a_stream_and_its_twin_removed_in_the_order_allowed_restore_the_tree(tree):
    """#2842: both jobs gone left zq_a_t defined with no owner. The live job
    is now refused while its twin stands, and the other order is exact."""
    before = _snapshot(tree)
    _twin(tree)
    _remove(tree, "zq_a_hist")
    _remove(tree, "zq_a")
    after = _snapshot(tree)
    changed = sorted(str(p) for p in set(before) | set(after) if before.get(p) != after.get(p))
    assert not changed, f"not restored: {changed}"


def test_the_last_job_on_a_scaffolded_table_takes_it_when_its_definer_is_gone(tree):
    """#2842: a guest writer removed after the job that defined the table left
    the definition with nobody to remove it."""
    before = _snapshot(tree)
    write.apply_plan(jobs.streaming_job("zq_def", [], "zq_shared", "px:float"), tree)
    write.apply_plan(
        jobs.streaming_job("zq_guest", [], "zq_shared", None, known_tables={"zq_shared"}), tree
    )
    assert any("kept table zq_shared" in n for n in plan_removal(tree, "zq_def").notes)
    _remove(tree, "zq_def")
    _remove(tree, "zq_guest")
    after = _snapshot(tree)
    changed = sorted(str(p) for p in set(before) | set(after) if before.get(p) != after.get(p))
    assert not changed, f"not restored: {changed}"


def test_the_last_reader_of_a_scaffolded_table_takes_it_when_its_definer_is_gone(tree):
    """#2924: #2842's rule asked only about the tables a job writes, so once
    the job that defined a table was gone, removing its last subscriber left
    the definition, its catalog lines and its expected entry behind."""
    files = (TABLES_FILE, CATALOG_FILE, STACK_TABLES_TEST)
    before = {rel: (tree / rel).read_text() for rel in files}
    write.apply_plan(jobs.streaming_job("zq_p", [], "zq_shared", "px:float"), tree)
    write.apply_plan(
        jobs.streaming_job("zq_q", ["zq_shared"], "zq_q_out", "n:long", known_tables={"zq_shared"}),
        tree,
    )
    # The job that defined zq_shared is gone; its definition is still unwritten.
    (tree / "src/etl/streaming/zq_p.q").unlink()
    (tree / "tests/q/test_zq_p.q").unlink()
    removal = plan_removal(tree, "zq_q")
    assert any("removed table zq_shared" in n for n in removal.notes), removal.notes
    assert removal.references == []
    removal.apply(tree)
    assert {rel: (tree / rel).read_text() for rel in files} == before


def test_a_table_the_removed_job_reads_stays_while_its_definer_does(tree):
    write.apply_plan(jobs.streaming_job("zq_p", [], "zq_shared", "px:float"), tree)
    write.apply_plan(
        jobs.streaming_job("zq_q", ["zq_shared"], "zq_q_out", "n:long", known_tables={"zq_shared"}),
        tree,
    )
    removal = plan_removal(tree, "zq_q")
    assert not any("zq_shared" in n for n in removal.notes), removal.notes
    removal.apply(tree)
    assert ".qetl.plant.zq_shared:([]" in (tree / TABLES_FILE).read_text(), "zq_p still writes it"


def test_a_stream_and_a_backfill_under_one_name_are_each_removable(tree):
    """#2840: `zq_s` matched the stream and zq_s_backfill both, so the stream
    had no name that removed it."""
    write.apply_plan(jobs.streaming_job("zq_s", [], "zq_s_t", "px:float"), tree)
    write.apply_plan(backfill.bounded_worker("zq_s", "zq_s_hist", "amt:float"), tree)
    assert Path("src/etl/streaming/zq_s.q") in plan_removal(tree, "zq_s").deletes
    assert Path("src/etl/workers/zq_s_backfill.q") in plan_removal(tree, "zq_s_backfill").deletes


def _install_bundle(tree: Path, where: Path) -> None:
    """A one-job bundle, installed into `tree` as `uqs job install` would."""
    from uqs.stack import bundles

    where.mkdir()
    (where / "bundle.json").write_text('{"name": "zqbundle", "version": "1.0.0"}')
    (where / "zq_bjob.q").write_text(
        ".qetl.job.stream.define[`zq_bjob;`procname`outputs!(`zq_bjob1;enlist `zq_btab)];\n"
    )
    (where / "tables.q").write_text("/ zq_bjob1's table\nzq_btab:([]time:`timestamp$();px:())\n")
    (where / "catalog.q").write_text('.qcat.describe[`zq_btab]:\n    "one zqbundle print";\n')
    bundles.install(bundles.plan(bundles.read_bundle(where), tree), tree)


def test_a_job_a_bundle_installed_is_refused_naming_the_bundle(tree, tmp_path):
    """#2923: the refusal offered --override even-if-edited, which deleted the
    file and cut its table and catalog entries out of the bundle's blocks,
    while the ledger still recorded all three."""
    from uqs.paths import BUNDLE_LEDGER

    _install_bundle(tree, tmp_path / "zqbundle")
    job = tree / "src/etl/streaming/zq_bjob.q"
    assert "zq_bjob.q" in (tree / BUNDLE_LEDGER).read_text(), "the install recorded it"
    refusal = (
        r"src/etl/streaming/zq_bjob.q was installed by bundle zqbundle .*take the job out of "
        r"the bundle's folder and install the bundle again \(`uqs job install <folder>`"
    )
    before = _snapshot(tree)
    for force in (False, True):
        with pytest.raises(UqsError, match=refusal):
            plan_removal(tree, "zq_bjob", force=force)
    assert job.is_file() and _snapshot(tree) == before


def test_a_bundle_job_whose_file_is_gone_is_still_refused_naming_the_bundle(tree, tmp_path):
    """MODSCAF3-15: with the job file deleted by hand, the leftovers path cut
    its table out of the bundle's block while the ledger still claimed it."""
    _install_bundle(tree, tmp_path / "zqbundle")
    (tree / "src/etl/streaming/zq_bjob.q").unlink()
    before = _snapshot(tree)
    for force in (False, True):
        with pytest.raises(UqsError, match=r"zq_bjob was installed by bundle zqbundle .*install"):
            plan_removal(tree, "zq_bjob", force=force)
    assert _snapshot(tree) == before


#: The files the removal regenerates, each as a scaffold leaves it naming the job.
_REGENERATED = {
    "python/uqs/src/uqs/generated/q_facts.py": '    "pulse": ("pulse",),\n',
    "python/uqf_airflow_provider/src/uqf_airflow_provider/q_facts.py": '    "pulse": ("pulse",),\n',
    "scripts/torqconfig/dataaccess/tableproperties.csv": ",pulse,time,sym,sym,,,,\n",
}


def test_strict_does_not_count_what_the_removal_regenerates(tree):
    """#2838: q_facts.py and tableproperties.csv name every scaffolded table,
    so --strict refused every job with one."""
    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    for rel, line in _REGENERATED.items():
        (tree / rel).parent.mkdir(parents=True, exist_ok=True)
        (tree / rel).write_text(line)
    assert plan_removal(tree, "pulse").references == []


def test_strict_does_not_count_the_generated_profile_table(tree):
    """#2920: the runtimes guide's profile table is a block the removal's own
    operational-docs run rewrites, and it names every profile's processes - so
    --strict refused every job in a profile. The prose around it still counts."""
    guide = Path("docs/guides/runtimes-and-profiles.md")
    write.apply_plan(
        jobs.streaming_job(
            "pulse", [], "pulse", "px:float", profile="depth", known_profiles=("depth",)
        ),
        tree,
    )
    (tree / guide).parent.mkdir(parents=True, exist_ok=True)
    end = "<!-- END GENERATED profile table -->"
    text = (UQF_ROOT / guide).read_text()
    assert text.count(end) == 1, "the block operational_docs.py owns in the real guide"
    # A row as operational-docs writes it once pulse1 is in the depth profile.
    listed = text.replace(
        end, f"  | `depth` | `vectorize1`, `cross1`, `pulse1` | 19 | 9/14 |\n\n{end}"
    )
    (tree / guide).write_text(listed)
    assert plan_removal(tree, "pulse").references == []
    (tree / guide).write_text(listed + "\nStart `pulse1` first.\n")
    refs = plan_removal(tree, "pulse").references
    assert [(r.path, r.text) for r in refs] == [(guide, "Start `pulse1` first.")]


def test_a_removal_that_breaks_regeneration_exits_nonzero(tree, monkeypatch):
    """#2843: `could not regenerate` was printed and the exit code stayed 0."""
    from typer.testing import CliRunner

    from uqs import cli
    from uqs.cli.job import remove as remove_cli

    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    monkeypatch.setattr(remove_cli, "_paths", lambda: type("P", (), {"repo_root": tree})())
    monkeypatch.setattr(remove_cli, "report_regeneration", lambda root: False)
    result = CliRunner().invoke(cli.app, ["job", "remove", "pulse", "--yes"])
    assert result.exit_code == 1, result.output
    assert "removed pulse" in result.output
    assert not (tree / "src/etl/streaming/pulse.q").exists()


def test_json_without_yes_is_refused_and_removes_nothing(tree, monkeypatch, terminal):
    """#3088 item 41: job remove printed text only; --json is one document and never asks."""
    import json

    from typer.testing import CliRunner

    from uqs import cli
    from uqs.cli.job import remove as remove_cli

    write.apply_plan(jobs.streaming_job("pulse", [], "pulse", "px:float"), tree)
    monkeypatch.setattr(remove_cli, "_paths", lambda: type("P", (), {"repo_root": tree})())
    monkeypatch.setattr(remove_cli, "report_regeneration", lambda root: True)
    runner = CliRunner()
    planned = json.loads(runner.invoke(cli.app, ["job", "remove", "pulse", "-n", "--json"]).stdout)
    assert planned["dry_run"] is True and "src/etl/streaming/pulse.q" in planned["deletes"]
    argv = ["job", "remove", "pulse", "--json"]
    monkeypatch.setattr("sys.argv", ["uqs", *argv])  # json_requested reads it
    refused = runner.invoke(cli.app, argv, input="y\n")
    doc = json.loads(refused.stdout)
    assert refused.exit_code == 1 and "add --yes to remove the job" in doc["error"]
    assert (tree / "src/etl/streaming/pulse.q").is_file(), "nothing was removed"
    done = runner.invoke(cli.app, [*argv, "--yes"])
    doc = json.loads(done.stdout)
    assert done.exit_code == 0 and (doc["job"], doc["dry_run"], doc["ok"]) == ("pulse", False, True)
    assert not (tree / "src/etl/streaming/pulse.q").exists()


def test_a_job_whose_handler_is_written_is_refused_though_its_header_says_scaffolded(tree):
    """MODSCAF-3: any SCAFFOLDED marker kept a job a scaffold, and the header's
    and the note's stay until someone describes the job - so a job whose
    handler had been written was deleted with it."""
    write.apply_plan(jobs.streaming_job("rt_feed", [], "rt_ticks", _FEED), tree)
    write.apply_plan(_KINDS["etl handler"](), tree)
    job = tree / "src/etl/streaming/rtetl.q"
    text = job.read_text()
    start = text.index("/ SCAFFOLDED. This throws")
    end = text.index("not implemented", start)
    end = text.index("}", end)
    job.write_text(text[:start] + ".qpipe.job.rtetl.on_batch:{[t;x] ()" + text[end:])
    assert "SCAFFOLDED: <one line" in job.read_text(), "the header still says SCAFFOLDED"
    with pytest.raises(UqsError, match="rtetl.q has no SCAFFOLDED marker left but its"):
        plan_removal(tree, "rtetl")
    assert Path("src/etl/streaming/rtetl.q") in plan_removal(tree, "rtetl", force=True).deletes


def test_a_job_with_no_marker_at_all_is_named_as_no_scaffold(tree):
    """ERRMSG3-16: a job the tree ships was never scaffolded, yet was told its
    marker was gone "but its description and note"; and a file git tracks was
    offered the override rather than `git rm`."""
    import subprocess

    with pytest.raises(UqsError, match="alert_sink.q carries no SCAFFOLDED marker - it was") as e:
        plan_removal(tree, "alert_sink")
    assert "description and note" not in str(e.value) and "even-if-edited" in str(e.value)
    subprocess.run(["git", "init", "-q", str(tree)], check=True)
    subprocess.run(["git", "-C", str(tree), "add", "src/etl/streaming/alert_sink.q"], check=True)
    with pytest.raises(UqsError, match=r"git tracks it: remove it by hand \(`git rm`\)") as e:
        plan_removal(tree, "alert_sink")
    assert "--override" not in str(e.value)


def test_a_source_whose_query_is_written_is_refused(tree):
    """MODSCAF-3: a source keeps three SCAFFOLDED comments once its query is
    written; the stub gone from beside "throws until it is written" is what says so."""
    write.apply_plan(backfill.bounded_worker("rtbf", "rt_hist", _FEED), tree)
    src = tree / "src/etl/sources/rtbf.q"
    scaffolded = src.read_text()
    src.write_text(scaffolded.replace('not implemented"', 'written"'))
    with pytest.raises(UqsError, match="src/etl/sources/rtbf.q no longer read as the scaffold"):
        plan_removal(tree, "rtbf")
    # and with the comment saying it throws dropped too: two other markers remain
    written = re.sub(r"/ SCAFFOLDED\. `query` throws[^\n]*\n", "", scaffolded)
    src.write_text(written.replace('not implemented"', 'written"'))
    assert "SCAFFOLDED" in src.read_text()
    with pytest.raises(UqsError, match="src/etl/sources/rtbf.q no longer read as the scaffold"):
        plan_removal(tree, "rtbf")


def test_a_source_whose_fixture_is_written_is_refused(tree):
    """MODSCAF3-16: a source whose fixture was written, its `query` still the
    stub, read as a scaffold and was deleted. The parts the scaffold
    regenerates from the declared columns - fixture, row key, zone - prove it."""
    write.apply_plan(backfill.bounded_worker("rtbf", "rt_hist", _FEED), tree)
    src = tree / "src/etl/sources/rtbf.q"
    scaffolded = src.read_text()
    for written in (
        scaffolded.replace("px:enlist 1.0)}", "px:enlist 101.25)}"),
        scaffolded.replace("row_key:`time`sym", "row_key:`time`sym`px"),
        scaffolded.replace("tz:`UTC", 'tz:`$"Europe/London"'),
    ):
        assert written != scaffolded
        src.write_text(written)
        with pytest.raises(UqsError, match="src/etl/sources/rtbf.q no longer read as the scaffold"):
            plan_removal(tree, "rtbf")
    src.write_text(scaffolded)
    assert Path("src/etl/sources/rtbf.q") in plan_removal(tree, "rtbf").deletes


@pytest.mark.parametrize(
    "kwargs",
    [
        {},
        {"transport": "local"},
        {"transport": "odbc"},
        {"partition": "EURUSD"},
        {"columns": "sym:symbol, px:float, levels:list"},
        {"raw": ("rt_raw", [("ts", "`timestamp$()"), ("px", "`float$()")])},
    ],
)
def test_every_scaffolded_source_reads_as_untouched(kwargs):
    """The regenerable parts hold for every source the scaffold writes: each
    transport, a slice's value in its column, a list column, a raw table."""
    from uqs.scaffold.remove_guards import untouched_source

    args: dict[str, Any] = dict(kwargs)
    plan = backfill.bounded_worker("rtbf", "rt_hist", args.pop("columns", _FEED), **args)
    (body,) = [a.body for a in plan.actions if a.path == Path("src/etl/sources/rtbf.q")]
    flat = write.flat_source(body, UQF_ROOT)
    assert untouched_source(flat, "rtbf") and untouched_source(body, "rtbf")


def test_a_passthrough_whose_handler_is_edited_is_refused(tree):
    """MODSCAF-3: a passthrough job carries no marker but its header and note,
    so its generated handler is the proof it is still the scaffold's."""
    write.apply_plan(jobs.streaming_job("rt_feed", [], "rt_ticks", _FEED), tree)
    write.apply_plan(_KINDS["passthrough"](), tree)
    job = tree / "src/etl/streaming/rtpass.q"
    job.write_text(job.read_text().replace("if[0=count x; :()];", "if[0=count x; :0#x];"))
    with pytest.raises(UqsError, match="rtpass.q has no SCAFFOLDED marker left"):
        plan_removal(tree, "rtpass")


@pytest.mark.parametrize("table", ["hz"])
def test_a_table_named_like_a_column_the_tree_reads_still_goes(tree, table):
    """MODSCAF-4: any `NAME symbol kept the table - `t`hz` and a column list
    holding `hz` included - so a removal left the scaffold's table orphaned.
    A lone symbol is still a use: `bps, a benchmark's unit, cannot be told
    from a table by its text, and keeping a table is the safe mistake."""
    assert re.search(rf"\w`{table}\b", (tree / "src/etl/core/segment_live.q").read_text())
    before = _snapshot(tree)
    write.apply_plan(jobs.streaming_job(f"{table}_feed", [], table, _FEED), tree)
    removal = plan_removal(tree, f"{table}_feed")
    assert not any("kept table" in n for n in removal.notes), removal.notes
    removal.apply(tree)
    assert _snapshot(tree) == before


def test_a_table_listed_among_plant_tables_is_still_a_use(tree):
    """A list of tables - a policy, a gateway list - names a table as a table."""
    from uqs.scaffold.remove_policy import _names

    assert _names("x:`trades`rt_new;", "rt_new", {"trades"})
    assert _names("f `rt_new", "rt_new", set())
    assert not _names("c:`id`venue`rt_new", "rt_new", {"trades"})
    assert not _names("t`rt_new", "rt_new", {"trades"})


def test_a_removal_that_fails_part_way_leaves_the_tree_as_it_was(tree, monkeypatch):
    """D03: an unwritable file stopped the removal after the first rewrites, as a
    traceback; the rerun then planned from the half-edited tree, exited 0 and
    left the catalog describing a table no longer defined."""
    write.apply_plan(
        jobs.streaming_job("zz_rx", ["trades"], "zz_out", "sym:symbol, px:float", unprofiled="x"),
        tree,
    )
    before = _snapshot(tree)
    removal = plan_removal(tree, "zz_rx")
    assert len(removal.rewrites) > 1 and removal.deletes
    last = list(removal.rewrites)[-1]
    real = Path.write_text

    def refuse(self, *a, **k):
        if self == tree / last:
            raise PermissionError(13, "Permission denied", str(self))
        return real(self, *a, **k)

    monkeypatch.setattr(Path, "write_text", refuse)
    with pytest.raises(UqsError, match="could not remove zz_rx.*nothing was changed"):
        removal.apply(tree)
    monkeypatch.setattr(Path, "write_text", real)
    assert _snapshot(tree) == before
    plan_removal(tree, "zz_rx").apply(tree)
    assert "zz_out" not in (tree / CATALOG_FILE).read_text()


def test_removing_a_process_drops_its_one_line_exemption():
    """V2: `"eq_markout1": "why",` is the live form of an UNPROFILED entry."""
    from uqs.scaffold.remove_edits import drop_from_profiles

    after = drop_from_profiles(UNPROFILED_FILE.read_text(), "eq_markout1")
    assert '"eq_markout1"' not in after
    assert '"kafka_flow1"' in after
