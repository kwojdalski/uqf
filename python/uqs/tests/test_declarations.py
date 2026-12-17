"""Tests for the process registry being DERIVED from q declarations.

Two properties carry the change. A job file is the whole registration - one
dropped into the streaming or workers directory becomes a process with no
other edit. And a process's port never moves when others are added around
it, which is what the port lock is for.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from uqs.model import registry
from uqs.model.declarations import (
    Declaration,
    dictionary_fields,
    read_declarations,
    read_file_text,
    symbols,
)
from uqs.model.pipeline import PipelineKind
from uqs.model.q_source import split_top_level, strip_q_comments
from uqs.model.registry import PIPELINES
from uqs.paths import PROCESS_PORTS_FILE, STREAM_DIR, TABLES_FILE, WORKER_DIR, UqsError

# ------------------------------------------------------------------ parsing


def test_a_semicolon_inside_a_string_or_bracket_does_not_split():
    """A note is prose, and prose has semicolons in it - cross1's does."""
    assert split_top_level('`a; "x; y"; f[1;2]; (3;4)') == ["`a", '"x; y"', "f[1;2]", "(3;4)"]


def test_a_markout_jobs_pairs_are_read_beside_their_keys():
    """The markout constructor takes (key; value) pairs; the registry reads them (#2651)."""
    text = (
        ".qetl.job.stream.at_horizons[`demo_markout;.qpipe.transform.markout_job.decl[`demo_markout;(\n"
        "    (`procname;`demo_markout1);\n"
        "    (`events;`executions);\n"
        '    (`note;"a; note");\n'
        "    (`outputs;enlist `demo_markout))]];\n"
    )
    (decl,) = read_file_text(text, Path("demo_markout.q"))
    assert (decl.procname, decl.subscribe_to, decl.publishes) == (
        "demo_markout1",
        ("executions",),
        ("demo_markout",),
    )
    assert decl.note == "a; note"
    with pytest.raises(UqsError, match="not a"):
        dictionary_fields(".qpipe.transform.markout_job.decl[`x;(`procname;`x1)]")


def test_a_newline_between_bang_and_paren_is_read():
    """The worker files put one there; a `!(` split read them as nothing."""
    fields = dictionary_fields("`source`outputs!\n    (`s;enlist `d)")
    assert fields == {"source": "`s", "outputs": "enlist `d"}


def _one(source: str):
    (declaration,) = read_file_text(source, Path("x.q"))
    return declaration


def test_a_feed_is_a_job_that_subscribes_to_nothing():
    d = _one(
        ".qetl.job.stream.define[`f;`procname`subscribe_to`outputs`period`on_timer!(\n"
        "    `f1;`symbol$();enlist `t;0D00:00:01;.qpipe.job.f.on_timer)];"
    )
    assert (d.procname, d.kind, d.subscribe_to, d.publishes) == (
        "f1",
        PipelineKind.FEED,
        (),
        ("t",),
    )
    assert not d.start_with_all, "absent start_with_all means on demand"


def test_autostart_and_note_are_read_and_the_note_unescaped():
    d = _one(
        ".qetl.job.stream.define[`j;`procname`subscribe_to`outputs`on_batch`start_with_all`note!(\n"
        '    `j1;enlist `a;`symbol$();.qpipe.job.j.on_batch;1b;"says \\"hi\\"; twice")];'
    )
    assert (d.kind, d.start_with_all, d.note) == (PipelineKind.ETL, True, 'says "hi"; twice')


@pytest.mark.parametrize(
    "declaration",
    [
        # legal q, but a name rather than the literal the parser reads
        ".qpipe.job.vjob.decl:`subscribe_to`outputs!(`executions;`symbol$());\n"
        ".qetl.job.stream.define[`vjob;.qpipe.job.vjob.decl];",
        # a base dictionary joined to more keys
        ".qetl.job.stream.define[`vjob;base,`start_with_all!(1b)];",
        # three keys, two values
        ".qetl.job.stream.define[`vjob;`procname`subscribe_to`outputs!(`vjob1;`executions)];",
    ],
)
def test_a_declaration_the_parser_cannot_read_is_refused_not_read_as_empty(declaration):
    """q loads each of these as a job; the parser read no fields, or shifted
    or dropped some, and derived a process with no subscription (#2850)."""
    with pytest.raises(UqsError, match="vjob: its declaration must be a literal"):
        read_file_text(declaration, Path("src/etl/streaming/vjob.q"))


def test_a_worker_with_an_empty_procname_is_refused_as_a_streaming_job_is():
    """It raised an uncaught IndexError where the streaming branch refuses."""
    with pytest.raises(UqsError, match="w: declares an empty procname"):
        _one(".qetl.job.bounded.define[`w;`procname`source`outputs!(`symbol$();`s;enlist `d)];")


def test_an_autostart_that_is_not_a_boolean_is_refused():
    with pytest.raises(UqsError, match="start_with_all must be 1b or 0b"):
        _one(
            ".qetl.job.stream.define[`j;`procname`subscribe_to`outputs`start_with_all!(`j1;`a;`b;`yes)];"
        )


def test_a_worker_with_no_procname_runs_as_its_name_and_1():
    """The same default q applies, so the two sides cannot disagree."""
    d = _one(".qetl.job.bounded.define[`w;`source`outputs`width`transform!(`s;enlist `d;1D;`x)];")
    assert (d.procname, d.worker, d.kind) == ("w1", "w", PipelineKind.BACKFILL)


def test_a_streaming_job_and_a_kind_with_no_procname_run_as_their_name_and_1():
    """q defaults procname in both shells (#2115), so this side must too."""
    j = _one(".qetl.job.stream.define[`j;`subscribe_to`outputs!(`a;`b)];")
    k = _one(
        ".qetl.job.stream.at_bars[`k;"
        "`events`transform`outputs`width`lateness`period!(`a;`t;`b;1D;0D;1D)];"
    )
    assert (j.procname, k.procname) == ("j1", "k1")


def test_a_worker_carries_the_source_it_reads_and_the_dataset_it_writes():
    """What `uqs status` shows for a backfill: without these its row was all
    dashes, the same as a process that touches nothing."""
    d = _one(".qetl.job.bounded.define[`w;`source`outputs`width`transform!(`s;enlist `d;1D;`x)];")
    assert (d.source, d.dataset) == ("s", "d")


def test_a_streaming_job_has_no_worker_source_or_dataset():
    d = _one(".qetl.job.stream.define[`j;`procname`subscribe_to`outputs!(`j1;`a;`b)];")
    assert (d.source, d.dataset) == ("", "")


def test_a_retired_dataset_key_is_refused_with_its_migration():
    """The reader refuses what q refuses, rather than reading a worker that fills nothing."""
    with pytest.raises(UqsError, match="`dataset` is now `outputs`: rename the key and enlist"):
        _one(".qetl.job.bounded.define[`w;`source`dataset`width`transform!(`s;`d;1D;`x)];")


def test_a_retired_publishes_key_is_refused_with_its_migration():
    with pytest.raises(UqsError, match="`publishes` is now `outputs`: rename the key"):
        _one(".qetl.job.stream.define[`j;`procname`subscribe_to`publishes!(`j1;`a;`b)];")


def test_a_bars_job_reads_its_one_table_from_outputs():
    d = _one(
        ".qetl.job.stream.at_bars[`b;`procname`events`transform`outputs`width!"
        "(`b1;`fills;`xf;enlist `bars;0D00:01)];"
    )
    assert (d.subscribe_to, d.publishes) == (("fills",), ("bars",))


def test_a_worker_may_not_ask_to_start_with_the_stack():
    with pytest.raises(UqsError, match="never starts with the stack"):
        _one(
            ".qetl.job.bounded.define[`w;"
            "`source`outputs`width`transform`start_with_all!(`s;enlist `d;1D;`x;1b)];"
        )


def test_a_commented_out_declaration_is_not_a_process():
    assert (
        read_file_text("/ .qetl.job.bounded.define[`w;`source!(enlist `s)];\n", Path("x.q")) == []
    )


_JOB = (
    ".qetl.job.stream.define[`j;`procname`subscribe_to`outputs!(\n"
    "    `j1;\n"
    "    {subscribe}\n"
    "    {publishes})];\n"
)


def test_a_trailing_comment_with_an_open_bracket_is_not_code():
    """#2605: `/ the raw tape (fills` read as code left the call unterminated,
    and every uqs command failed at import."""
    d = _one(_JOB.format(subscribe="enlist `trades;   / the raw tape (fills", publishes="`out"))
    assert (d.subscribe_to, d.publishes) == (("trades",), ("out",))


def test_a_trailing_comment_with_a_semicolon_does_not_shift_the_values():
    """#2605: `/ one process; see #285` split into two more values."""
    d = _one(_JOB.format(subscribe="`trades;   / one process; see #285", publishes="enlist `out"))
    assert (d.subscribe_to, d.publishes) == (("trades",), ("out",))


def test_a_slash_that_is_not_after_whitespace_is_code_and_one_in_a_string_too():
    assert strip_q_comments('x:+/[1 2];  y:"a / b" / note') == 'x:+/[1 2];  y:"a / b"'
    assert strip_q_comments("f:`:dir/file") == "f:`:dir/file"


def test_a_declaration_in_a_block_comment_is_not_a_process():
    source = "/\n" + _JOB.format(subscribe="`a;", publishes="`b") + "\\\n"
    assert read_file_text(source, Path("x.q")) == []


def test_nothing_after_a_lone_backslash_loads():
    source = "x:1\n\\\n" + _JOB.format(subscribe="`a;", publishes="`b")
    assert read_file_text(source, Path("x.q")) == []


def test_after_a_block_comment_closes_declarations_count_again():
    source = "/\nignored (\n\\\n" + _JOB.format(subscribe="`a;", publishes="`b")
    assert [d.name for d in read_file_text(source, Path("x.q"))] == ["j"]


def test_the_empty_list_join_idiom_is_a_list_of_one():
    """#2605: `(),`trades` read as a phantom table `(),`."""
    assert symbols("(),`trades") == ("trades",)
    assert symbols("(), `a`b") == ("a", "b")


@pytest.mark.parametrize("value", ["(`a;`b)", "`a,`b", "enlist[`a],`b", "(enlist `a),`b"])
def test_every_spelling_of_a_symbol_list_reads_as_its_symbols(value):
    """UQSREST-4: `(`a;`b)` read as `a;` and `b)`, `enlist[`a]` as `[` and `a]`."""
    assert symbols(value) == ("a", "b")


@pytest.mark.parametrize("value", ["`$()", "` $ ()", "0#`a", "0#`symbol$()", "()"])
def test_every_empty_spelling_of_a_symbol_list_reads_as_none(value):
    """MODSCAF-8: `$() read as a table called `$`, and 0#`a as `0#` and `a`."""
    assert symbols(value) == ()


def test_a_cast_or_take_the_reader_cannot_read_is_refused_by_name():
    with pytest.raises(UqsError, match="is not a symbol list this can read"):
        symbols("2#`a`b`c")


@pytest.mark.parametrize("value", ["distinct `a`b", "`a`b except `b", "` a", "2#`a`b`c"])
def test_a_name_or_verb_in_a_symbol_list_is_refused_not_read_as_a_table(value):
    """MODSCAF3-10: `distinct` came back as a symbol, and `` `b except `` merged into
    `bexcept`. A value with no symbol at all (a computed list) is not covered: deferred."""
    with pytest.raises(UqsError, match="is not a symbol list this can read"):
        symbols(value)


def test_every_q_string_escape_in_a_note_is_decoded_as_q_decodes_it():
    """MODSCAF-9: \\r came back as `r`, and \\012 - a newline by its octal
    code - as `012`. What q's -3! of the same literal shows."""
    d = _one(
        ".qetl.job.stream.define[`j;`procname`subscribe_to`outputs`on_batch`note!(\n"
        '    `j1;enlist `a;`symbol$();.qpipe.job.j.on_batch;"a\\tb\\rc\\012d\\\\e")];'
    )
    assert d.note == "a\tb\rc\nd\\e"


# ------------------------------------------------------------------- ports


def test_a_locked_offset_is_kept_and_a_new_one_goes_after_every_locked_one():
    """After RETIRED ones too: a stopped process's offset is never reused, so a
    stale config pointing at it cannot reach a different process."""
    locked = {"a1": 24, "retired1": 30}
    assert registry.allocate_offsets(["a1", "new2", "new1"], locked) == {
        "a1": 24,
        "new1": 31,
        "new2": 32,
    }


def test_a_new_process_past_one_runtimes_port_span_is_refused(tmp_path):
    """#2949: offset PORT_SPAN is the next runtime's base port. The lock is
    append-only, so once offset PORT_SPAN-1 is handed out - to a retired row
    too - the next writer must refuse before it writes the job."""
    span = registry.PORT_SPAN
    lock = tmp_path / PROCESS_PORTS_FILE
    lock.parent.mkdir(parents=True)
    lock.write_text(f"procname,offset\ntap1,1\nold1,{span - 3}\n")
    new = Declaration("job_a", "job_a1", PipelineKind.ETL, (), ("tbl",), False, "",
                      tmp_path / "job_a.q")  # fmt: skip
    registry.refuse_taken([new], [], tmp_path)  # offset span-2, inside
    lock.write_text(f"procname,offset\ntap1,1\nold1,{span - 3}\nretired1,{span - 1}\n")
    with pytest.raises(
        UqsError, match=f"job_a1 would get port offset {span}, but each runtime's ports"
    ):
        registry.refuse_taken([new], [], tmp_path)
    lock.write_text(
        f"procname,offset\ntap1,1\nold1,{span - 3}\nretired1,{span - 1}\njob_a1,{span - 2}\n"
    )
    registry.refuse_taken([new], [], tmp_path)  # locked: it keeps its offset


@pytest.mark.parametrize("procname", ["hdb", "metrics", "localhost", "startwithall", "q"])
def test_a_procname_that_is_another_cell_of_process_csv_is_refused(tmp_path, procname):
    """torq.sh finds a process's row with awk '/,NAME,/': `hdb` is also hdb1's proctype,
    and the job's own process then started with no proctype and no load (#3519)."""
    lock = tmp_path / PROCESS_PORTS_FILE
    lock.parent.mkdir(parents=True)
    lock.write_text("procname,offset\ntap1,1\n")
    new = Declaration("job_a", procname, PipelineKind.ETL, (), ("tbl",), False, "",
                      tmp_path / "job_a.q")  # fmt: skip
    with pytest.raises(
        UqsError, match=f"job_a would run as {procname}, which is also a value or column"
    ):
        registry.refuse_taken([new], [], tmp_path)


def test_a_job_named_like_a_reaction_is_refused(tmp_path):
    """MODSCAF-13: a reaction is `.qpipe.job.<name>` too, so a streaming job
    or worker given its name replaced its handler - refused only for kinds
    that have a declaration."""
    reactions = tmp_path / "src/etl/reactions"
    reactions.mkdir(parents=True)
    (reactions / "deal_volume.q").write_text(
        ".qetl.reaction.on[`demo_deals;`deal_volume;.qpipe.job.deal_volume.handler];\n"
    )
    new = Declaration("deal_volume", "deal_volume1", PipelineKind.ETL, (), ("tbl",), False, "",
                      tmp_path / "deal_volume.q")  # fmt: skip
    with pytest.raises(UqsError, match="a job called 'deal_volume' already exists \\(a reaction"):
        registry.refuse_taken([new], [], tmp_path)


def test_the_lock_keeps_every_row_it_had():
    text = registry.render_port_lock({"retired1": 30, "a1": 24}, {"a1": 24, "b1": 31})
    rows = [line for line in text.splitlines() if not line.startswith("#")]
    assert rows == ["procname,offset", "a1,24", "retired1,30", "b1,31"]


def test_a_procname_listed_twice_in_the_lock_is_refused_naming_it(tmp_path):
    """#3542 GEN-6: a dict built from the rows kept the last and dropped the other,
    so the maximum could fall and its offset be handed out again."""
    lock = tmp_path / registry.PROCESS_PORTS_FILE
    lock.parent.mkdir(parents=True)
    lock.write_text("procname,offset\na1,24\nb1,40\nb1,25\n")
    with pytest.raises(ValueError, match="lists b1 more than once"):
        registry.read_port_lock(tmp_path)


def test_the_committed_lock_covers_every_process():
    """What `derive.py operational-docs --check` enforces in CI, held here too:
    a process the lock lacks has an offset that moves as others are added."""
    locked = registry.read_port_lock(Path(__file__).resolve().parents[3])
    assert {p.procname for p in PIPELINES} <= set(locked)


# --------------------------------------------------------- plug and play


def test_every_declaration_in_the_tree_is_a_process():
    root = Path(__file__).resolve().parents[3]
    declared = {d.procname for d in read_declarations(root)}
    non_job = {p.procname for p in registry.NON_JOB_PIPELINES}
    assert {p.procname for p in PIPELINES} == declared | non_job


def _tree(tmp_path: Path) -> Path:
    (tmp_path / STREAM_DIR).mkdir(parents=True)
    (tmp_path / WORKER_DIR).mkdir(parents=True)
    (tmp_path / TABLES_FILE).parent.mkdir(parents=True, exist_ok=True)
    (tmp_path / TABLES_FILE).write_text("ticks:([]time:`timestamp$(); px:`float$())\n")
    (tmp_path / PROCESS_PORTS_FILE).parent.mkdir(parents=True, exist_ok=True)
    (tmp_path / PROCESS_PORTS_FILE).write_text("procname,offset\ntap1,28\n")
    return tmp_path


def test_a_non_job_process_subscribes_only_to_plant_tables():
    """tap1's default `-tables` names tables the plant has (#2420): TorQ only
    logs, at info level, a table the tickerplant does not carry, so a stale
    name taps nothing without an error."""
    from uqs.model import plant_metadata

    plant = set(plant_metadata.load().tables)
    for p in registry.NON_JOB_PIPELINES:
        words = p.extras.split()
        if "-tables" not in words:
            continue
        named = words[words.index("-tables") + 1 :]
        named = named[: next((i for i, w in enumerate(named) if w.startswith("-")), len(named))]
        assert named, p.procname
        assert set(named) <= plant, (p.procname, sorted(set(named) - plant))


def test_a_job_file_is_the_whole_registration(tmp_path):
    """The point of the change: drop a job and a worker into the tree and both
    are processes, with ports, and nothing else was edited."""
    root = _tree(tmp_path)
    (root / STREAM_DIR / "tick.q").write_text(
        ".qetl.job.stream.define[`tick;`procname`subscribe_to`outputs`period`on_timer`start_with_all!(\n"
        "    `tick1;`symbol$();enlist `ticks;0D00:00:01;.qpipe.job.tick.on_timer;1b)];\n"
    )
    (root / WORKER_DIR / "w.q").write_text(
        ".qetl.job.bounded.define[`w;`source`outputs`width`transform!(`s;enlist `d;1D;`x)];\n"
    )
    built = {p.procname: p for p in registry.build_pipelines(root)}
    assert set(built) == {"tap1", "tick1", "w1"}
    # which of these the tree defines is asked of q's metadata only on use (#1781)
    assert (built["tick1"].sole_publisher_of, built["tick1"].startwithall) == (("ticks",), "1")
    assert (built["w1"].worker, built["w1"].startwithall) == ("w", "0")
    assert (built["tap1"].offset, built["tick1"].offset, built["w1"].offset) == (28, 29, 30)


def test_two_declarations_claiming_one_process_are_refused(tmp_path):
    root = _tree(tmp_path)
    for name in ("a", "b"):
        (root / STREAM_DIR / f"{name}.q").write_text(
            f".qetl.job.stream.define[`{name};`procname`subscribe_to`outputs`on_batch!("
            f"`same1;enlist `t;`symbol$();.qpipe.job.{name}.on_batch)];\n"
        )
    with pytest.raises(ValueError, match="same1"):
        registry.build_pipelines(root)


def test_a_single_source_normalizer_reads_its_one_source():
    """`(enlist `a)!enlist `xf` is how one source is written; the parentheses
    used to reach `symbols`, which returned `(enlist` and `a)`."""
    (d,) = read_file_text(
        ".qetl.job.stream.normalize[`n;`procname`output`input!"
        "(`n1;.qpipe.job.n.n;(enlist `quote)!enlist `xf)];",
        Path("n.q"),
    )
    assert d.subscribe_to == ("quote",)


def test_a_worker_may_declare_a_default_source_version():
    d = _one(
        ".qetl.job.bounded.define[`w;"
        "`source`outputs`width`transform`source_version!(`s;enlist `d;1D;`x;`v1)];"
    )
    assert d.source_version == "v1"


def test_a_call_inside_a_q_string_is_not_a_declaration_or_a_reaction():
    """V1, V3: log text or a note naming `.qpipe.job.feed[`x;...` registered phantoms (or
    refused the whole tree read for a non-literal one)."""
    from uqs.model.declarations import declaration_calls, reaction_calls

    source = (
        '.qetl.log.info["see .qetl.job.stream.define[`ghost;notaliteral]"];\n'
        '.qetl.log.info["and .qetl.reaction.on[`trades;`phantom]"];\n'
    )
    assert declaration_calls(source) == []
    assert reaction_calls(source) == []
