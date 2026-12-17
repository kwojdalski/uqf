"""Tests for `uqs job new` (scaffold/jobs.py, worker.py, templates.py).

WHAT IS WORTH TESTING HERE. Not that the templates produce a particular
string - that would pin the prose and break on every wording change. What
matters is that what they produce is still READABLE BY THE TREE:

  * the generated `.qetl.job.stream.define` block parses with the same regex
    `pipeline_edges` reads real jobs with, so a template that drifts out of
    what the tree can parse fails the build rather than rotting quietly;
  * the generated table definition parses with the same regex `model/schemas.py`
    reads `plant_tables.q` with;
  * the plan refuses rather than half-writing.

WHAT THESE CANNOT CATCH. Whether the generated q LOADS. That needs a q
process and a whole tree, and both templates have already been caught
failing it once: a fixture that threw stopped src/etl/init.q loading, and an
empty one was refused by `.qetl.transform.define`, which requires at least one example
with rows. The comments in scaffold/templates.py record both.
"""

from __future__ import annotations

import shutil
from pathlib import Path

import pytest

from uqs.model.declarations import Declaration, read_file_text
from uqs.model.load_plan import LoadPlan, read_facts
from uqs.model.pipeline import PipelineKind
from uqs.model.schemas import _DEFINITION
from uqs.paths import STACK_TABLES_TEST, UqsError
from uqs.scaffold import horizon, jobs, normalizer, profile, write
from uqs.scaffold import worker as backfill
from uqs.scaffold.columns import parse_columns
from uqs.scaffold.docs import SHOWCASE_PAGE, STACK_PAGE
from uqs.scaffold.plan import WriteMode

UQF_ROOT = Path(__file__).resolve().parents[3]


def _body(plan: jobs.ScaffoldPlan, suffix: str) -> str:
    return next(a.body for a in plan.actions if str(a.path).endswith(suffix))


# ------------------------------------------------------- the parse contract


def _declared(plan: jobs.ScaffoldPlan, suffix: str) -> list[Declaration]:
    """What the registry would read from a scaffolded file - the same reader
    the process registry is built from, so a template that stopped matching
    it would generate a job no process runs."""
    return read_file_text(_body(plan, suffix), Path(suffix))


def test_a_scaffolded_job_declares_edges_the_tree_can_read():
    """The anti-rot test: the process registry is built by reading these
    declarations, so the generated one has to read back as what was asked."""
    plan = jobs.streaming_job("markout2", ["trades", "quote"], "my_metric", "px:float")
    (d,) = _declared(plan, "markout2.q")
    assert (d.procname, d.subscribe_to, d.publishes) == (
        "markout21",
        ("trades", "quote"),
        ("my_metric",),
    )
    assert d.kind is PipelineKind.ETL
    assert not d.start_with_all, "a scaffolded job is on demand until someone decides otherwise"


def test_a_scaffolded_feed_declares_no_subscription():
    """`symbol$()` and a one-table list are the two cases the registry most
    needs to tell apart, so the empty one is spelled explicitly."""
    plan = jobs.streaming_job("tickfeed", [], "ticks", "px:float")
    (d,) = _declared(plan, "tickfeed.q")
    assert d.subscribe_to == ()
    assert d.kind is PipelineKind.FEED, "a job that subscribes to nothing is a feed"


def test_a_scaffolded_worker_declares_its_process():
    """A worker's process is read from its own `.qetl.job.bounded.define`, so the
    scaffolded one must name the process the plan says it runs."""
    plan = backfill.bounded_worker("fx_rates", "fx_rates", "mid:float")
    (d,) = _declared(plan, "fx_rates_backfill.q")
    assert (d.procname, d.worker, d.kind) == (
        "fx_rates_backfill1",
        "fx_rates_backfill",
        PipelineKind.BACKFILL,
    )


def test_a_scaffolded_table_parses_as_a_definition():
    """model/schemas.py reads plant_tables.q with this regex, and Pipeline.schema
    resolves through it - a definition it cannot see is a table the plant
    never defines."""
    plan = jobs.streaming_job("j", [], "my_metric", "sym:symbol, px:float")
    body = _body(plan, "plant_tables.q")
    found = _DEFINITION.search(body)
    assert found and found.group(1) == "my_metric"


# ------------------------------------------------------------ the columns


def test_time_is_added_when_the_caller_forgets_it():
    """Every plant table has one, `.u.upd` stamps it, and a table without it
    is refused later by a publish path that assumes it."""
    assert parse_columns("px:float")[0][0] == "time"


def test_sym_keeps_its_grouped_attribute():
    """Every table in plant_tables.q groups sym. A missing `g#` is a
    performance cliff with no error attached."""
    cols = dict(parse_columns("sym:symbol"))
    assert cols["sym"] == "`g#`symbol$()"


@pytest.mark.parametrize("spec", ["px", "px:nosuchtype", ""])
def test_a_malformed_column_spec_is_refused(spec):
    with pytest.raises(UqsError):
        parse_columns(spec)


def test_publishing_without_columns_is_refused():
    """The plant must define a table before anything writes to it: `.u.upd`
    onto an undefined table discards the rows in silence (#288)."""
    with pytest.raises(UqsError, match="--schema"):
        jobs.streaming_job("j", [], "my_metric", None)


def test_columns_without_publishing_is_refused():
    with pytest.raises(UqsError, match="no --outputs"):
        jobs.streaming_job("j", ["trades"], None, "px:float")


# --------------------------------------------------------- the bounded path


def test_a_scaffolded_worker_declares_its_source_and_dataset():
    plan = backfill.bounded_worker("fx_rates", "fx_rates", "sym:symbol, mid:float")
    worker = _body(plan, "fx_rates_backfill.q")
    assert ".qetl.job.bounded.define[`fx_rates_backfill;" in worker
    assert "`fx_rates;enlist `fx_rates;1D;" in worker


def test_a_scaffolded_fixture_carries_a_row():
    """Neither a throw nor empty, and both were caught the hard way: a
    throwing fixture stops src/etl/init.q loading, because the worker's
    .qetl.transform.passthrough reads it AT LOAD TIME - and an empty one is refused by
    .qetl.transform.define, which requires at least one example with rows."""
    plan = backfill.bounded_worker("fx_rates", "fx_rates", "mid:float")
    source = _body(plan, "sources/fx_rates.q")
    assert "enlist" in source.split("fixture:")[1], "the fixture must carry a row"
    assert "not implemented" not in source.split("fixture:")[1].split(".qetl.source.define")[0]


# ------------------------------------------------------------- refusing


def test_a_bad_name_is_refused_before_anything_is_planned():
    for name in ("Markout", "2fast", "with-dash", ""):
        with pytest.raises(UqsError, match="must be lower-case, start with a letter"):
            jobs.streaming_job(name, [], None, None)


def test_a_name_too_long_for_a_filename_is_refused_before_anything_is_written(tmp_path):
    """#2507: a 251-character name passed the pattern and then crashed the
    write on the filesystem's 255-byte filename limit."""
    plan = jobs.streaming_job("a" + "b" * 250, ["trades"], None, None, unprofiled="x")
    with pytest.raises(UqsError, match=f"over the {write.MAX_FILENAME}"):
        write.apply_plan(plan, tmp_path)
    assert list(tmp_path.iterdir()) == []


def test_a_plan_refuses_wholesale_rather_than_half_writing(tmp_path: Path):
    """A scaffold that created three files and then refused the fourth would
    leave a tree that neither loads nor reverts cleanly - and the half that
    landed registers itself on load."""
    plan = jobs.streaming_job("j", ["trades"], None, None)
    (tmp_path / "src" / "etl" / "streaming").mkdir(parents=True)
    (tmp_path / "src" / "etl" / "streaming" / "j.q").write_text("already here")
    with pytest.raises(UqsError, match="already exists"):
        write.apply_plan(plan, tmp_path)
    assert (tmp_path / "src" / "etl" / "streaming" / "j.q").read_text() == "already here"
    assert not (tmp_path / "tests").exists(), "nothing else was written"


@pytest.mark.parametrize(
    ("there", "said"),
    [
        ("/ the shipped suite\n", r"already exists - pick another name$"),
        ("/ SCAFFOLDED. throws until written\n", r"pick another name, or undo .*`uqs job remove`"),
    ],
)
def test_a_name_collision_offers_removal_only_for_a_scaffold(tmp_path: Path, there, said):
    """#3402: "remove it first" was said of any file in the way - often shipped code,
    such as the core catalog suite or the Kafka connector."""
    plan = jobs.streaming_job("j", ["trades"], None, None)
    (tmp_path / "src" / "etl" / "streaming").mkdir(parents=True)
    (tmp_path / "src" / "etl" / "streaming" / "j.q").write_text(there)
    with pytest.raises(UqsError, match=said) as refused:
        write.apply_plan(plan, tmp_path)
    assert "remove it first" not in str(refused.value)


def test_a_process_another_job_runs_is_refused_before_anything_is_written(tmp_path: Path):
    """#1572: --proc of an existing job's process wrote the new job, and
    the tree then refused to load - one process runs one job."""
    streaming = tmp_path / "src" / "etl" / "streaming"
    streaming.mkdir(parents=True)
    existing = jobs.streaming_job("posbook", ["trades"], None, None).actions[0]
    (tmp_path / existing.path).write_text(existing.body)
    plan = jobs.streaming_job("audit_proc_clash", ["trades"], None, None, procname="posbook1")
    with pytest.raises(UqsError, match="posbook1.*posbook"):
        write.apply_plan(plan, tmp_path)
    assert sorted(p.name for p in streaming.iterdir()) == ["posbook.q"], "nothing was written"


_COLS = [("sym", "`symbol$()"), ("px", "`float$()")]


def _copy_of_the_tree(root: Path) -> None:
    """src/ and every file a scaffold appends to: without them a plan is
    refused for a missing file, which would hide the refusal under test."""
    shutil.copytree(UQF_ROOT / "src", root / "src")
    shutil.copytree(UQF_ROOT / "scripts" / "processes", root / "scripts" / "processes")
    for rel in (STACK_TABLES_TEST, STACK_PAGE, SHOWCASE_PAGE, profile.PROFILES_FILE):
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(UQF_ROOT / rel, root / rel)


_DEFS = {
    t: f".qetl.plant.{t}:([]time:`timestamp$(); sym:`symbol$(); px:`float$())"
    for t in ("trades", "dev_out")
}


@pytest.mark.parametrize(
    ("plan", "existing"),
    [
        # a horizon job registers a transform named like itself
        (
            lambda: horizon.horizon_job(
                "cross_quotes",
                ["trades", "quote"],
                parse_columns("sym:symbol, px:float"),
                {"trades": _COLS, "quote": _COLS},
                "5s",
                known_tables={"trades", "quote"},
                unprofiled="x",
            ),
            "cross_quotes",
        ),
        # a normalizer registers <name>_from_<src>
        (
            lambda: normalizer.normalizer(
                "liquidity_book",
                ["market_data"],
                parse_columns("sym:symbol, px:float"),
                {"market_data": _COLS},
                known_tables={"market_data"},
                unprofiled="x",
            ),
            "liquidity_book_from_market_data",
        ),
        # a streaming --transform registers <name>_<mode>
        (
            lambda: jobs.streaming_job(
                "demo_events",
                ["trades"],
                "dev_out",
                None,
                transform="passthrough",
                definitions=_DEFS,
                known_tables={"trades", "dev_out"},
                unprofiled="x",
            ),
            "demo_events_passthrough",
        ),
    ],
)
def test_a_transform_the_tree_registers_is_refused_before_anything_is_written(
    tmp_path: Path, plan, existing: str
):
    """#2499: each shape names its transforms after the job or source, and
    .qetl.transform.define upserts - so a scaffold silently replaced an
    existing job's transform in every process, and exited 0."""
    _copy_of_the_tree(tmp_path)
    before = sorted(p.relative_to(tmp_path) for p in tmp_path.rglob("*"))
    with pytest.raises(UqsError, match=rf"transform {existing}, which src/etl/\S+ already"):
        write.apply_plan(plan(), tmp_path)
    assert sorted(p.relative_to(tmp_path) for p in tmp_path.rglob("*")) == before


def test_a_second_worker_on_a_source_registers_its_own_passthrough(tmp_path: Path):
    """#2499: a second worker over a source someone already declared wrote
    `<src>_passthrough` again - the name the source's own worker holds. It is
    named after the worker instead, so both load and neither replaces the other."""
    _copy_of_the_tree(tmp_path)
    write.apply_plan(backfill.bounded_worker("ledger", "ledger", "sym:symbol, amt:float"), tmp_path)
    second = backfill.bounded_worker(
        "ledger_eur",
        "ledger",
        None,
        source="ledger",
        reuse_source=True,
        define_table=False,
        partition="EURUSD",
    )
    write.apply_plan(second, tmp_path)
    registered = [(f.path, k) for f in read_facts(tmp_path) for k in f.registers if "ledger" in k]
    assert sorted(registered) == [
        ("src/etl/sources/ledger.q", "source:ledger"),
        ("src/etl/workers/ledger_backfill.q", "transform:ledger_passthrough"),
        ("src/etl/workers/ledger_eur_backfill.q", "transform:ledger_eur_backfill_passthrough"),
    ]
    LoadPlan(read_facts(tmp_path))  # refuses a transform two files register


@pytest.mark.parametrize(
    "plan",
    [
        lambda: jobs.streaming_job(
            "demo_events_backfill", [], "zz_de", "sym:symbol, px:float", unprofiled="t"
        ),
        lambda: normalizer.normalizer(
            "demo_events_backfill",
            ["trades"],
            parse_columns("sym:symbol, px:float"),
            {"trades": _COLS},
            known_tables={"trades"},
            unprofiled="t",
        ),
        lambda: horizon.horizon_job(
            "demo_events_backfill",
            ["trades", "quote"],
            parse_columns("sym:symbol, px:float"),
            {"trades": _COLS, "quote": _COLS},
            "5s",
            known_tables={"trades", "quote"},
            unprofiled="t",
        ),
    ],
)
def test_a_name_a_job_of_another_kind_has_is_refused_before_anything_is_written(
    tmp_path: Path, plan
):
    """#2500: a streaming job, normalizer or horizon job named like a bounded
    worker had no file of its name to clash with, so it was written - and
    `.qetl.job.*.define` then refused it, and the whole tree stopped loading."""
    _copy_of_the_tree(tmp_path)
    before = sorted(p.relative_to(tmp_path) for p in tmp_path.rglob("*"))
    with pytest.raises(UqsError, match="'demo_events_backfill' already exists.*backfill"):
        write.apply_plan(plan(), tmp_path)
    assert sorted(p.relative_to(tmp_path) for p in tmp_path.rglob("*")) == before


def test_appending_to_a_missing_file_is_refused(tmp_path: Path):
    plan = jobs.streaming_job("j", ["trades"], None, None)
    with pytest.raises(UqsError, match="nothing to append to"):
        write.apply_plan(plan, tmp_path)


# ----------------------------------------------- naming the test suite


def _test_body(plan: jobs.ScaffoldPlan) -> str:
    """The generated TEST file, not the job file - both end in .q, and the job
    file declares its own `.qpipe.job.<name>` namespace. Nor the q table list,
    which the plan appends to and whose name also starts `test_`."""
    return next(
        a.body
        for a in plan.actions
        if a.path.name.startswith("test_") and a.path != jobs.STACK_TABLES_TEST
    )


def _definitions(body: str) -> list[str]:
    """The names a test file defines at the start of a line, before the colon."""
    return [line.split(":", 1)[0] for line in body.splitlines() if line.startswith(".qt.")]


def test_a_suite_is_named_after_the_production_owner_it_tests():
    """#1412: `.qpipe.job.<job>` is tested in `.qt.qpipe.job.<job>`, for every
    kind of job, because the jobs share one namespace and its unique names. The
    old `test` / `bftest` / `rxtest` suffixes kept kinds of the same base name
    apart, which the namespace already does."""
    assert jobs.test_namespace("fx_rates") == "qt.qpipe.job.fx_rates"
    assert jobs.test_namespace("fx_rates_backfill") == "qt.qpipe.job.fx_rates_backfill"


def test_a_scaffolded_test_defines_its_suite_and_only_its_suite():
    """The name is computed once and every definition in the file starts with it:
    a file declaring some other namespace is a suite nothing was told about, the
    original bug (#350) wearing a different hat."""
    for plan, owner in (
        (jobs.streaming_job("markout2", ["trades"], None, None), "markout2"),
        (backfill.bounded_worker("fx_rates", "fx_rates", "mid:float"), "fx_rates_backfill"),
    ):
        suite = f".{jobs.test_namespace(owner)}"
        defined = _definitions(_test_body(plan))
        assert defined, "the stub defines a test"
        assert all(d.startswith(f"{suite}.") for d in defined), (suite, defined)
        assert any(d.rsplit(".", 1)[1].startswith("test_") for d in defined)


def test_a_scaffolded_test_never_enters_a_namespace():
    """q 4.0 rejects a nested context, and a leading dot is absolute, so a suite
    defines from the root with its whole path; the loader finds it by what it
    holds. A `\\d` line would still load here and fail there."""
    for plan in (
        jobs.streaming_job("markout2", ["trades"], None, None),
        jobs.streaming_job("markout3", ["trades"], "mk3", "v:float"),
        backfill.bounded_worker("fx_rates", "fx_rates", "mid:float"),
    ):
        body = _test_body(plan)
        assert not [ln for ln in body.splitlines() if ln.startswith("\\d")], body


def test_a_scaffold_registers_nothing_with_the_runner():
    """The runner finds a suite by the tests it holds (tests/lib/discovery.q),
    so naming it is the whole of adding it. Nothing touches tests/run_tests.q:
    the list that file used to carry, and this scaffold used to append to, is gone."""
    for plan in (
        jobs.streaming_job("markout2", ["trades"], None, None),
        backfill.bounded_worker("fx_rates", "fx_rates", "mid:float"),
    ):
        assert not [a for a in plan.actions if "run_tests" in str(a.path)]


# ------------------------------------------ registering the owned table


def test_a_job_that_owns_a_table_adds_it_to_the_q_table_list():
    """test_stack_tables.q's `expected` is a gate every new table passes
    through. Before the scaffold appended to it, every job that owned a table
    left a red suite that was not about the job."""
    for plan, table in (
        (backfill.bounded_worker("fx_rates", "fx_rates", "mid:float"), "fx_rates"),
        (jobs.streaming_job("markout2", ["trades"], "my_metric", "px:float"), "my_metric"),
    ):
        assert _body(plan, "test_stack_tables.q") == f"`{table}"


def test_a_job_that_owns_no_table_leaves_the_q_table_list_alone():
    plan = jobs.streaming_job("markout2", ["trades"], None, None)
    assert jobs.STACK_TABLES_TEST not in [a.path for a in plan.actions]


def test_the_table_goes_at_the_end_of_the_expected_list():
    before = ".qt.qetl.plant.tables.expected:`quotes`trades\nnext:1\n"
    after = write._with_expected_table(before, "`fx_rates")
    assert ".qt.qetl.plant.tables.expected:`quotes`trades`fx_rates\n" in after
    assert after.endswith("next:1\n"), "the rest of the file is untouched"


@pytest.mark.parametrize(
    "content",
    [
        "no list here\n",
        ".qt.qetl.plant.tables.expected:`a\n.qt.qetl.plant.tables.expected:`b\n",
        ".qt.qetl.plant.tables.expected:`quotes`fx_rates\n",
    ],
)
def test_a_table_list_that_does_not_look_right_is_refused(content):
    """No list, two lists, or the table already listed - which means the q
    file already defines it, and the scaffold would be redefining it."""
    with pytest.raises(UqsError):
        write._with_expected_table(content, "`fx_rates")


def test_a_table_whose_name_extends_a_listed_one_is_not_a_duplicate():
    """Matched as a whole symbol, not a substring: `fx_rates_old` being listed
    says nothing about `fx_rates`."""
    after = write._with_expected_table(
        ".qt.qetl.plant.tables.expected:`fx_rates_old\n", "`fx_rates"
    )
    assert after == ".qt.qetl.plant.tables.expected:`fx_rates_old`fx_rates\n"


# ------------------------------------------- a worker on what already exists


def test_a_worker_on_an_existing_source_does_not_rewrite_it():
    """The second worker over a source someone already wrote - another width,
    another target - used to be refused: the plan always CREATED the source
    file, and apply_plan refuses a file that exists."""
    plan = backfill.bounded_worker(
        "fx_rates_1h", "fx_rates", None, source="fx_rates", reuse_source=True, define_table=False
    )
    paths = [str(a.path) for a in plan.actions]
    assert not any(p.startswith(str(backfill.SOURCE_DIR)) for p in paths)
    assert str(backfill.WORKER_DIR / "fx_rates_1h_backfill.q") in paths


def test_an_existing_table_is_not_defined_twice():
    plan = backfill.bounded_worker("fx_rates_1h", "fx_rates", "mid:float", define_table=False)
    paths = [a.path for a in plan.actions]
    assert jobs.TABLES_FILE not in paths
    assert jobs.STACK_TABLES_TEST not in paths
    assert backfill.SOURCE_DIR / "fx_rates_1h.q" in paths, "a new source still needs its file"


def test_columns_are_required_when_something_new_is_written():
    with pytest.raises(UqsError, match="needs --schema"):
        backfill.bounded_worker("fx_rates", "fx_rates", None)
    with pytest.raises(UqsError, match="needs --schema"):
        backfill.bounded_worker("fx_rates", "fx_rates", None, reuse_source=True)


def test_columns_with_nothing_to_shape_are_refused_not_ignored():
    with pytest.raises(UqsError, match="nothing to shape"):
        backfill.bounded_worker(
            "fx_rates", "fx_rates", "mid:float", reuse_source=True, define_table=False
        )


def test_every_plan_names_the_stack_page_line_it_cannot_write():
    """docs/architecture/stack.md is authored prose and pytest fails until
    it names the process - so the plan says so, rather than leaving that red to
    be discovered."""
    for plan, proc in (
        (backfill.bounded_worker("fx_rates", "fx_rates", "mid:float"), "fx_rates_backfill1"),
        (jobs.streaming_job("markout2", ["trades"], None, None), "markout21"),
    ):
        assert any(proc in n and "stack.md" in n for n in plan.notes), plan.notes


# --------------------------------------------------------------- write mode


def test_every_action_declares_a_known_write_mode():
    """`mode` was a bare string, and the branching read `if create ... else
    append`. A typo therefore did not raise: it fell past the guard that checks
    the target exists - which tests for "append" exactly - and reached
    `read_text()` on a file that might not be there."""
    for plan in (
        jobs.streaming_job("markout2", ["trades"], "my_metric", "px:float"),
        backfill.bounded_worker("fx_rates", "fx_rates", "mid:float"),
    ):
        assert all(a.mode in tuple(WriteMode) for a in plan.actions)


def test_the_mode_still_renders_as_its_own_word():
    """It reaches `describe()`, which --dry-run prints, so a bare Enum would
    turn the plan into `WriteMode.APPEND`."""
    action = jobs.FileAction(Path("x.q"), "body", mode=WriteMode.APPEND)
    assert action.describe().startswith("append to x.q")
    assert jobs.FileAction(Path("x.q"), "body").describe().startswith("create x.q")


def test_a_one_line_body_is_described_in_the_singular():
    """A table-list entry is one symbol, so --dry-run used to print "1 lines"."""
    assert "(1 line)" in jobs.FileAction(Path("x"), "`atable").describe()


def test_a_job_publishing_a_new_table_is_told_about_the_desk_catalog():
    """Both pytest failures a scaffold leaves are prose, and the notes are the
    only warning of either.

    The catalog note was missing, so publishing a new table left TWO pytest
    failures while `uqs job new` named one of them - and the guide described one
    too. An unannounced failure in a tree with 1030 passing tests reads as
    "the scaffold is broken", not "your turn".
    """
    plan = jobs.streaming_job("catprobe", ["quote"], "cat_probe", "sym:symbol, v:float")
    notes = " ".join(plan.notes)
    assert "uqs_catalog.q" in notes
    assert "cat_probe" in notes
    assert ".qcat.hidden" in notes, "the opt-out has to be offered, not just the entry"


def test_a_job_publishing_nothing_is_not_sent_to_the_catalog():
    """A job that keeps its output local adds no table, so the catalog has
    nothing to describe. A note here would be advice that does not apply,
    which is how notes stop being read."""
    plan = jobs.streaming_job("localprobe", ["quote"], None, None)
    assert "uqs_catalog.q" not in " ".join(plan.notes)


def test_a_bounded_worker_is_told_about_its_dataset():
    """A backfill's new table is its dataset (the worker's one output), not a
    published table, so it needs the note by a different name - and the first
    version of this only wired it into the streaming path."""
    plan = backfill.bounded_worker("fxprobe", "fx_probe", "sym:symbol, mid:float")
    notes = " ".join(plan.notes)
    assert "uqs_catalog.q" in notes and "fx_probe" in notes


# ------------------------------------------- publishes, subscribe_to, the plant

#: What `uqs job new` passes as the plant's tables: vendored `quote` and this
#: tree's `trades` and `orders`.
_PLANT = {"quote", "trades", "orders"}


def _writes_to(plan: jobs.ScaffoldPlan, path: Path) -> bool:
    return any(a.path == path for a in plan.actions)


@pytest.mark.parametrize("publishes", ["My_Table", "a b", "1st"])
def test_a_published_table_name_is_checked_like_every_other_name(publishes):
    """It was not, and `--outputs a,b` wrote `enlist `a,b` into the job and
    `a,b:([]...)` into plant_tables.q - q that does not load."""
    with pytest.raises(UqsError, match="published table"):
        jobs.streaming_job("j", ["quote"], publishes, "v:float", known_tables=_PLANT)


@pytest.mark.parametrize("publishes", ["schema", "shape", "columns", "nested", "elements"])
def test_a_new_table_may_not_take_a_plant_runtime_name(publishes):
    """#1597: plant tables and the plant's own functions share .qetl.plant, so
    `.qetl.plant.schema:([]...)` replaced the function every reader calls."""
    with pytest.raises(UqsError, match="plant runtime"):
        jobs.streaming_job("j", ["quote"], publishes, "v:float", known_tables=_PLANT)


def test_an_ordinary_new_table_name_is_not_reserved():
    plan = jobs.streaming_job("j", ["quote"], "audit_api_out", "v:float", known_tables=_PLANT)
    assert _writes_to(plan, jobs.TABLES_FILE)


def test_a_job_publishes_onto_an_existing_table_without_redefining_it():
    """A second producer of a plant table was refused ("needs --schema") and,
    given columns, would have defined the table twice."""
    plan = jobs.streaming_job("orders2", [], "orders", None, known_tables=_PLANT)
    (d,) = _declared(plan, "orders2.q")
    assert d.publishes == ("orders",)
    assert not _writes_to(plan, jobs.TABLES_FILE)
    assert not _writes_to(plan, jobs.STACK_TABLES_TEST)
    assert "uqs_catalog.q" not in " ".join(plan.notes), "the table is already described"


def test_a_job_can_publish_an_existing_and_a_new_table():
    plan = jobs.streaming_job(
        "both", ["quote"], "orders, both_out", "sym:symbol, v:float", known_tables=_PLANT
    )
    (d,) = _declared(plan, "both.q")
    assert d.publishes == ("orders", "both_out")
    tables = _body(plan, str(jobs.TABLES_FILE))
    assert "both_out:([]" in tables and "orders:([]" not in tables
    assert "both_out" in " ".join(plan.notes) and "orders" not in " ".join(plan.notes)


def test_two_new_tables_are_refused_because_columns_shapes_one():
    with pytest.raises(UqsError, match="can shape only one"):
        jobs.streaming_job("j", ["quote"], "a_out,b_out", "v:float", known_tables=_PLANT)


def test_columns_for_a_table_that_already_exists_are_refused_not_ignored():
    with pytest.raises(UqsError, match="already defined by the plant"):
        jobs.streaming_job("j", [], "orders", "v:float", known_tables=_PLANT)


def test_a_subscription_to_a_table_nothing_defines_is_refused():
    """It scaffolded happily and the job sat idle after `uqs start`."""
    with pytest.raises(UqsError) as excinfo:
        jobs.streaming_job("j", ["quote", "no_such_table"], None, None, known_tables=_PLANT)
    assert "no_such_table" in str(excinfo.value)
    assert "quote" not in str(excinfo.value).split(" - ")[0], "only the unknown one is named"


def test_without_the_plant_every_published_table_is_new():
    """The plan-only call, as the tests above this section make it."""
    plan = jobs.streaming_job("j", ["anything"], "orders", "v:float")
    assert "orders:([]" in _body(plan, str(jobs.TABLES_FILE))


# ------------------------------------------------------------ the desk catalog


def test_a_new_table_gets_its_catalog_entry_with_a_placeholder_description():
    """One line of q, fully qualified, appended to uqs_catalog.q.

    Only the prose: the columns used to be written here too, as a row each in
    columns.csv, and are `meta`'s answer now.
    """
    plan = jobs.streaming_job("cat2", ["quote"], "cat_two", "sym:symbol, v:float, n:long")
    entry = _body(plan, "uqs_catalog.q")
    assert entry.startswith(".qcat.describe[`cat_two]:")
    assert "SCAFFOLDED:" in entry
    assert not any("csv" in str(a.path) for a in plan.actions)


def test_the_catalog_entry_is_qualified_so_it_lands_in_the_namespace():
    """It is appended past uqs_catalog.q's `\\d .`, so a bare `describe[...]`
    would make a ROOT-level dictionary and the table would silently not be
    catalogued."""
    plan = jobs.streaming_job("cat4", ["quote"], "cat_four", "sym:symbol")
    assert _body(plan, "uqs_catalog.q").startswith(".qcat.describe[`")


def test_a_worker_dataset_gets_a_catalog_entry_only_when_it_is_new():
    new = backfill.bounded_worker("fxprobe", "fx_probe", "sym:symbol, mid:float")
    assert _body(new, "uqs_catalog.q").startswith(".qcat.describe[`fx_probe]:")
    old = backfill.bounded_worker("fxprobe", "fx_probe", "mid:float", define_table=False)
    assert not any(str(a.path).endswith("uqs_catalog.q") for a in old.actions)


def test_a_type_the_old_catalog_could_not_hold_is_now_catalogued_anyway():
    """The writer used to refuse a table with a column it had no catalog type
    for, because it had to write that type into columns.csv. It does not write
    types any more, so `date` - which has no QType - no longer blocks the
    description."""
    plan = jobs.streaming_job("cat3", ["quote"], "cat_three", "sym:symbol, d:date")
    assert _body(plan, "uqs_catalog.q").startswith(".qcat.describe[`cat_three]:")


# ------------------------------------------------ the output-contract driver


def _test_file(plan: jobs.ScaffoldPlan, name: str) -> str:
    return _body(plan, f"test_{name}.q")


def test_a_job_that_subscribes_and_publishes_gets_a_throwing_contract_driver():
    """test_job_output_contracts.q finds it by this exact name, in this
    namespace, and it must throw until written rather than pass on nothing."""
    body = _test_file(jobs.streaming_job("zz", ["quote"], "zz_out", "v:float"), "zz")
    suite = ".qt.qpipe.job.zz"
    assert f"{suite}.contract_driver:{{[]" in body
    driver = body[body.index("contract_driver:") :]
    assert f"'\"zz: write {suite}.contract_driver" in driver, "it throws"
    assert "SCAFFOLDED" in body[body.index("test_zz_is_implemented") :], "and is marked"


@pytest.mark.parametrize(
    ("subscribe_to", "publishes", "columns"),
    [([], "feed_out", "v:float"), (["quote"], None, None)],
    ids=["a-feed-runs-on-its-timer", "a-job-publishing-nothing-has-nothing-to-check"],
)
def test_no_driver_where_the_contract_test_needs_none(subscribe_to, publishes, columns):
    body = _test_file(jobs.streaming_job("zz", subscribe_to, publishes, columns), "zz")
    assert "contract_driver" not in body


# ------------------------------------------------------- requirement citations


def test_the_query_note_cites_the_rule_that_actually_says_it():
    """`parameterised, never concatenated` is enforced by
    `src/etl/core/source_contract.q`, which refuses a string query - so that is
    what the note points at. It once cited the half-open interval rule instead,
    and a reader who followed it landed on interval arithmetic while reading
    about query construction.
    """
    plan = backfill.bounded_worker("citeprobe", "cite_probe", "sym:symbol, mid:float")
    query_notes = [note for note in plan.notes if ".query" in note]
    assert query_notes, "the scaffold no longer tells you to write query"
    assert "source_contract.q" in query_notes[0]
    assert "Half-open" not in query_notes[0], "the interval rule is not this one"


def test_the_quality_check_note_names_a_route_that_is_not_refused():
    """#2944: the note said "rerun with --check", and the rerun is refused -
    the worker just written already fills the dataset, and a second one on
    the same dataset and slice is refused. It now names the routes that work:
    write the check by hand, or remove the job and scaffold it again."""
    plan = backfill.bounded_worker("citeprobe", "cite_probe", "sym:symbol, mid:float")
    (note,) = [n for n in plan.notes if "quality check" in n]
    assert "rerun with --check" not in note
    assert "`uqs job remove citeprobe_backfill` and scaffold again with --check" in note
    assert ".qpipe.job.citeprobe_backfill.quality_check" in note
    assert "src/etl/workers/demo_deals_backfill.q" in note


def test_the_source_template_keeps_the_two_rules_apart():
    """Both apply to `query`, and they are different rules. One sentence
    carrying both invites exactly the confusion the note above had."""
    plan = backfill.bounded_worker("citeprobe", "cite_probe", "sym:symbol, mid:float")
    source = _body(plan, "citeprobe.q")
    assert "source_contract.q" in source, "the parameterised-query rule"
    assert "Half-open [range_from;range_to)" in source, "the half-open interval rule"
    assert "DIFFERENT rule" in source, "and the template says they are not the same one"


def test_a_trailing_newline_does_not_pass_as_part_of_a_name():
    """#1586: `$` matches before a final newline, so `re.match` let
    'audit_bad\\n' through when an explicit procname skipped the derived check,
    and the job file `audit_bad\\n.q` failed to parse."""
    with pytest.raises(UqsError, match="job name"):
        jobs.streaming_job("audit_bad\n", [], None, None, procname="audit_valid_proc")


def test_a_period_refuses_a_trailing_newline():
    with pytest.raises(UqsError, match="or a q timespan"):
        jobs.check_period("0D00:00:01\n")


def test_the_source_header_says_what_its_fixture_does():
    """#3204 UQS3-11: the header said `fixture` throws until written, but it
    returns a placeholder row - which a run with no credential publishes."""
    from uqs.scaffold.templates import source_body  # noqa: PLC0415

    text = source_body("ledger", "ledger", parse_columns("amt:float"))
    header = text.split("\n\n", 1)[0]
    assert "`fixture` throw" not in header and "and `fixture`" not in header, header
    assert "placeholder row" in header and "publishes it" in header
    fixture = text[text.index("\nfixture:") :].split("\n\n", 1)[0]
    assert "'" not in fixture, "the fixture never throws"


def test_a_procname_torq_sh_would_read_as_its_own_flag_is_refused():
    """STACK3-2: `torq.sh start <procname>` greps the name for `csv` and `extras`."""
    from uqs.scaffold.jobs import _check_name

    with pytest.raises(UqsError, match="procname 'csvfeed1' contains 'csv' or 'extras'"):
        _check_name("csvfeed1", "procname")
    assert _check_name("csvfeed", "job name") == "csvfeed"


def test_the_procname_all_is_refused():
    """MODSCAF3-14: torq.sh, `uqs logs` and the deployment read `all` as every process."""
    from uqs.scaffold.jobs import _check_name

    with pytest.raises(UqsError, match="procname 'all' is the word torq.sh"):
        _check_name("all", "procname")
    assert _check_name("all", "job name") == "all"
    assert _check_name("allfeed1", "procname") == "allfeed1"
