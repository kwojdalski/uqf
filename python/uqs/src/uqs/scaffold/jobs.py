"""Scaffolding a new ETL job: the files, and where each line of it goes.

WHAT THIS IS FOR. Adding a job was six hand-edits before the declaration
directories were globbed and `schema` became derived, and the process
registry is now read from the job's own q declaration - so what is left is
the job file and its test, which are the actual work. This gives both a
correct skeleton, and makes the few appends the tree cannot derive: the
table, and the lists that gate a new table and a new test namespace.

WHAT IT DELIBERATELY DOES NOT DO. It does not write the job's logic. The
generated `on_batch`/`fetch` THROWS, and the generated test asserts real
behaviour and fails. A scaffold that produced something green-but-empty
would be manufacturing exactly the failure `checks/stack_smoke.py` exists to catch:
a process that is `up`, heartbeating, and publishing nothing.

A PLAN, NOT A WRITE. Every entry point returns a `ScaffoldPlan` - a list of
file actions - which the caller renders (`--dry-run`) or applies. That is
what lets the templates be tested without a repository to write into, and
`test_scaffold.py` holds the generated `.qetl.job.stream.define` block against the
same regex `pipeline_edges` parses real jobs with, so a template that drifts
out of what the tree can read fails the build rather than rotting quietly.
"""

from __future__ import annotations

import re
from collections.abc import Iterable

from uqs.paths import (
    STACK_TABLES_TEST,
    STREAM_DIR,
    TABLES_FILE,
    TEST_DIR,
    TRANSFORM_DIR,
    UqsError,
)
from uqs.scaffold import poll as poll_steps
from uqs.scaffold.catalog import catalog_actions
from uqs.scaffold.columns import (
    Columns,
    as_columns,
    definition_columns,
    plant_declarations,
)
from uqs.scaffold.docs import ANALYTICS, FEEDS, doc_stub_actions
from uqs.scaffold.plan import FileAction, ScaffoldPlan, WriteMode
from uqs.scaffold.profile import membership, profile_names
from uqs.scaffold.templates import test_stub
from uqs.scaffold.timespan import q_timespan
from uqs.scaffold.transform import (
    check_passthrough_shapes,
    check_streaming,
    streaming_test,
    streaming_transform,
    without_time,
)
from uqs.stack.launcher import TORQ_SH_WORDS

#: The layout comes from `paths`, which is the one place that knows it - see
#: its own docstring. `scaffold` previously spelled all seven here, including
#: its own package path as a string literal.
_IDENTIFIER = re.compile(r"^[a-z][a-z0-9_]*$")


def test_namespace(job: str) -> str:
    """The q namespace a job's generated test defines, without its leading dot.

    A suite mirrors the production owner it tests (#1412): the job
    `.qpipe.job.<job>` is tested in `.qt.qpipe.job.<job>`, whatever kind it is.
    One rule serves a streaming job, a normalizer, a horizon job, a bounded
    worker and a reaction because they share the `.qpipe.job` namespace and
    its unique names (`.qetl.job.*.define` refuses a repeat), so the old
    `test` / `bftest` / `rxtest` suffixes, which kept jobs of different kinds
    from claiming one suite, are not needed.

    Computed here and nowhere else - tests/lib/discovery.q's `job_suite` is
    its q twin, and python/uqs/tests/test_scaffold.py holds the two to the same
    answer. Nothing registers the name: the suite loader finds a suite by the
    tests it holds, so naming it is the whole of "adding it to the runner".
    """
    return f"qt.qpipe.job.{job}"


#: The documentation no generator writes, because both pages are authored
#: prose. The scaffold writes a SCAFFOLDED placeholder into each
#: (scaffold/docs.py), test_no_scaffold_left.py fails until both are replaced,
#: and this note is what stops that failure being a surprise.
_DOCS_NOTE = (
    "describe {proc}: replace its SCAFFOLDED card in docs/services/README.md and its "
    "SCAFFOLDED comment in docs/architecture/stack.md"
)


def _expected_table_action(table: str) -> FileAction:
    """Add `table` to test_stack_tables.q's `expected` list - a deliberate
    gate, but the scaffold defines the table and names its owner in the same
    plan, which is the thought the gate asks for.
    """
    return FileAction(STACK_TABLES_TEST, f"`{table}", mode=WriteMode.APPEND)


def _check_name(name: str, what: str) -> str:
    if not _IDENTIFIER.fullmatch(name):
        raise UqsError(
            f"{what} {name!r} must be lower-case, start with a letter, and hold only "
            "letters, digits and underscores - it becomes a q namespace and a filename"
        )
    if what == "procname" and any(word in name for word in TORQ_SH_WORDS):  # STACK3-2
        raise UqsError(f"procname {name!r} contains 'csv' or 'extras', which torq.sh reads"
                       " as its own flags anywhere - pass --proc without either")  # fmt: skip
    return name


def check_period(period: str) -> str:
    """Refuse a period `.qetl.job.stream.define` would refuse at load.

    define wants a positive timespan; a malformed one is a q parse error in
    the generated file, and a zero one a refusal - both found only when the
    tree next loads, far from the typo. The check is on the value q reads
    (#1598): a minute of 60 does not parse, and a day count past q's 64-bit
    range wraps - 213504D becomes about 25 minutes, and loads. A DURATION -
    `5s` - is rendered as the q timespan it is (#2121).
    """
    return q_timespan(period, "--period")


def start_with_all_field(start_with_all: bool) -> tuple[str, str]:
    """The declaration key and value line for `start_with_all`, or nothing.

    Written only when it is on: absent means on demand, and a scaffold that
    wrote `0b` would be a line saying what the default already says.
    """
    return ("`start_with_all", "\n    1b;") if start_with_all else ("", "")


def _transform_shapes(
    sub: str, pub: str, columns: Columns | None, definitions: dict[str, str] | None
) -> tuple[list[tuple[str, str]], list[tuple[str, str]]]:
    """`sub`'s and `pub`'s columns without `time`: `pub`'s from --schema when
    the scaffold defines it, else from the plant like `sub`'s."""
    defs = definitions or {}
    if sub not in defs:
        raise UqsError(f"--transform needs {sub}'s shape, and no plant table definition was found")
    if columns:
        return without_time(definition_columns(defs[sub])), without_time(as_columns(columns))
    if pub not in defs:
        raise UqsError(f"--transform needs {pub}'s shape: give --schema, or publish a plant table")
    return without_time(definition_columns(defs[sub])), without_time(definition_columns(defs[pub]))


def streaming_job(
    name: str,
    subscribe_to: list[str],
    publishes: str | None,
    columns: Columns | None,
    procname: str | None = None,
    *,
    known_tables: set[str] | None = None,
    start_with_all: bool = False,
    period: str | None = None,
    profile: str | None = None,
    unprofiled: str | None = None,
    known_profiles: Iterable[str] | None = None,
    poll: bool = False,
    cursor: str | None = None,
    transform: str | None = None,
    definitions: dict[str, str] | None = None,
    showcase: str | None = None,
) -> ScaffoldPlan:
    """Plan a new streaming job: the q file, its table and its test.

    `kind` is derived rather than asked for - a job that subscribes to
    nothing is a feed, and one that subscribes is an etl. There is no third
    answer the caller could give that the edges do not already imply.

    `publishes` is one table or a comma-separated list. `known_tables` is
    every table the plant defines - a fact about the tree, so the caller,
    which has one, supplies it, as it supplies `define_table` to
    `bounded_worker`. With it, a subscription to a table nothing defines is
    refused here rather than found idle after `uqs start`, and a published
    table that already exists is published onto rather than defined twice.
    Without it every published table is new.

    `start_with_all` declares the job part of `uqs start all`. Off by default,
    as in `.qetl.job.stream.define`: a new process joins the default start
    only once someone has decided the connection budget has room for it.

    `period` is how often the job's timer fires. A feed always has one - it
    is what makes the feed publish - and ticks every second unless told
    otherwise. An etl has one only when asked, as markout and fx_positions
    do: an `on_timer` beside its `on_batch`, for work due on the clock rather
    than on a batch.

    `profile`, `unprofiled` and `known_profiles` place the process in a start
    profile or exempt it - see scaffold/profile.py.

    `poll` scaffolds a feed as polling steps instead of one on_timer, so it
    can be previewed; `cursor` names the fields of a compound cursor - see
    scaffold/poll.py.

    `transform` (`passthrough` or `derive`) writes the handler too, for one
    table in and one out - see scaffold/transform.py. `definitions` maps each
    plant table to its q definition, which that needs for the tables' shapes.

    `showcase` is the Services - Showcase section the process's placeholder
    card goes in: Feeds for a feed and Analytics otherwise, unless the caller
    knows better (an external source's job) - see scaffold/docs.py.
    """
    _check_name(name, "job name")
    if period is not None:
        period = check_period(period)
    proc = procname or f"{name}1"
    _check_name(proc, "procname")
    for table in subscribe_to:
        _check_name(table, "subscribed table")
    pubs = [p.strip() for p in (publishes or "").split(",") if p.strip()]
    for table in pubs:
        _check_name(table, "published table")
    # The planner refuses a repeat itself, not only `uqs job new` (#2946): one
    # written twice is declared twice, and its table defined twice (UQSREST-19).
    for flag, listed in (("--subscribe-to", subscribe_to), ("--outputs", pubs)):
        if twice := sorted({t for t in listed if listed.count(t) > 1}):
            raise UqsError(f"{flag} names {', '.join(twice)} more than once - give each once")
    if known_tables is not None:
        unknown = [t for t in subscribe_to if t not in known_tables]
        if unknown:
            raise UqsError(
                f"--subscribe-to names {', '.join(unknown)}, which no plant table defines - a job "
                "subscribed to it would start, heartbeat and never receive a row. Scaffold the "
                "job that publishes it first, or check the spelling"
            )
    new_tables = [t for t in pubs if known_tables is None or t not in known_tables]
    is_feed = not subscribe_to
    fields = poll_steps.cursor_fields(cursor)
    if fields and not poll:
        raise UqsError("--cursor-fields shapes a polling feed's cursor - add --poll")
    if poll and not is_feed:
        raise UqsError(
            f"--poll is for a feed, and {name} subscribes to {', '.join(subscribe_to)}: the plant "
            "delivers its input, so there is no page to fetch - drop --poll or --subscribe-to"
        )
    if poll and not pubs:
        raise UqsError("--poll needs --outputs: a polling feed publishes what it fetches")
    actions: list[FileAction] = []
    notes: list[str] = []

    # `enlist` for one table, as for `outputs` below and as the tree's own
    # jobs write it: a bare `trades is an atom, which define accepts but which
    # reads as a different shape from every other declaration.
    sub_literal = "`symbol$()" if is_feed else poll_steps.symbol_list(subscribe_to)
    pub_literal = poll_steps.symbol_list(pubs) if pubs else "`symbol$()"
    # (handler, its arguments) in declaration order: a batch handler when the
    # job subscribes, then a timer when it is a feed or was given a period.
    handlers = [] if is_feed else [("on_batch", "[t;x]")]
    tick = period or ("0D00:00:01" if is_feed else None)
    if tick:
        handlers.append(("on_timer", "[]"))
    keys = "".join(f"`{h}" if h != "on_timer" else "`period`on_timer" for h, _ in handlers)
    values = "".join(
        f"\n    .qpipe.job.{name}.{h};"
        if h != "on_timer"
        else f"\n    {tick};\n    .qpipe.job.{name}.{h};"
        for h, _ in handlers
    )
    stubs = "\n\n".join(
        f"""{h}:{{{args}
    '"{name}.{h}: not implemented";
    }}"""
        for h, args in handlers
    )
    scaffolded = """/ SCAFFOLDED. This throws until it is written - a job that silently did
/ nothing would report `up`, heartbeat, and publish no rows, which is the
/ one failure the stack smoke check exists to find.
"""
    if poll:
        keys, values = poll_steps.declaration(name, tick or "0D00:00:01", fields)
        stubs = poll_steps.steps(name, ", ".join(pubs), fields)
        # A compound next_cursor is written whole; only the timestamp one is a stub.
        written = ("fetch", "normalize") if fields else ("fetch", "normalize", "next_cursor")
        handlers = [(h, "") for h in written]
        scaffolded = ""
    own_file = ""
    if transform is not None:
        check_streaming(name, transform, subscribe_to, pubs, poll=poll, period=period)
        in_cols, out_cols = _transform_shapes(subscribe_to[0], pubs[0], columns, definitions)
        if transform == "passthrough":
            check_passthrough_shapes(subscribe_to[0], pubs[0], in_cols, out_cols)
        stubs, own_file, xf = streaming_transform(
            name, transform, subscribe_to[0], pubs[0], in_cols
        )
        # Declared, so a twin refilling the table applies the same rows (#1571).
        keys += "`transform"
        values += f"\n    `{xf};"
        scaffolded = ""
    swa_key, swa_value = start_with_all_field(start_with_all)

    reads = "nothing" if is_feed else ", ".join(f"`{t}`" for t in subscribe_to)
    writes = ", ".join(f"`{t}`" for t in pubs) if pubs else "nothing - it keeps its output local"

    body = f"""/ {name}.q - SCAFFOLDED: <one line: what this job is for> (.qpipe.job.{name}).
/ .
/ Reads {reads}; publishes {writes}.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\\d .qpipe.job.{name}

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant
/ (the runner) or at a recorder (a test). Never call .u.upd from here.
publish:.qetl.job.stream.unwired `{name};

{scaffolded}{stubs}

\\d .

/ The process registry is read from this declaration: `procname` is the
/ process that runs it, and `start_with_all` whether `uqs start all` starts it
/ (absent: on demand, until the connection budget has room).
.qetl.job.stream.define[`{name};`procname`subscribe_to`outputs{keys}{swa_key}`note!(
    `{proc};
    {sub_literal};
    {pub_literal};{values}{swa_value}
    "SCAFFOLDED: say why this exists, and why it does or does not start with the stack")];
"""
    actions.append(FileAction(STREAM_DIR / f"{name}.q", body))
    if own_file:
        actions.append(FileAction(TRANSFORM_DIR / f"{name}.q", own_file))

    # --schema shapes ONE new table. A table that already exists is published
    # onto as it is; two new ones would need two column specs this option
    # cannot carry, so that is refused rather than guessed at.
    if len(new_tables) > 1:
        raise UqsError(
            f"--outputs names {len(new_tables)} tables the plant does not define yet "
            f"({', '.join(new_tables)}), and --schema can shape only one - scaffold with one "
            "new table and add the others to src/etl/plant_tables.q by hand"
        )
    if new_tables:
        if not columns:
            raise UqsError(
                f"--outputs {new_tables[0]} needs --schema: the plant must define a table "
                "before anything writes to it, or .u.upd discards the rows in silence"
            )
        cols = as_columns(columns)
        actions.append(
            FileAction(
                TABLES_FILE,
                f"\n/ {proc}'s output. SCAFFOLDED: <one line: what a row means>\n"
                f"{plant_declarations(new_tables[0], columns)}",
                mode=WriteMode.APPEND,
            )
        )
        actions.append(_expected_table_action(new_tables[0]))
        actions += catalog_actions(new_tables[0], cols, notes)
    elif columns:
        raise UqsError(
            "--schema has nothing to shape: "
            + (
                f"{', '.join(pubs)} already defined by the plant - drop --schema"
                if pubs
                else "no --outputs, so there is no table to define"
            )
        )

    ns = test_namespace(name)
    test_body = (
        test_stub(name, ns, f"the {name} streaming job", driver=bool(subscribe_to and pubs))
        if transform is None
        else streaming_test(name, ns, transform, subscribe_to[0], pubs[0])
    )
    actions.append(FileAction(TEST_DIR / f"test_{name}.q", test_body))
    if transform is None:
        notes.append(
            f"implement {', '.join(f'.qpipe.job.{name}.{h}' for h, _ in handlers)}, "
            "then replace the scaffolded test"
        )
    elif transform == "derive":
        notes.append(
            f"write .qpipe.transform.{name}.derive and the expected rows of {xf}'s example - "
            "the generated tests fail until both are"
        )
    else:
        notes.append(f"the handler forwards {subscribe_to[0]} to {pubs[0]} as written")
    actions += doc_stub_actions(proc, showcase or (FEEDS if is_feed else ANALYTICS))
    notes.append(_DOCS_NOTE.format(proc=proc))
    member_actions, member_notes = membership(
        proc,
        profile=profile,
        unprofiled=unprofiled,
        start_with_all=start_with_all,
        known_profiles=profile_names(known_profiles),
        inputs=subscribe_to,
    )
    actions += member_actions
    notes += member_notes
    if not is_feed:
        notes.append("start it with its producers: " + " ".join(sorted(set(subscribe_to))))
    return ScaffoldPlan(name=name, actions=actions, notes=notes)
