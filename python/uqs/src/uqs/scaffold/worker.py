"""Scaffolding a bounded worker: its source, its worker and its test.

Split from scaffold/jobs.py when adding the source transport took it past the
400-line limit this package holds its modules to. The seam is the one
`uqs job new --kind` already draws: jobs.py plans a streaming job, this plans
a backfill, and both share jobs.py's naming and registration helpers.
"""

from __future__ import annotations

import re

from uqs.model import transports
from uqs.paths import SOURCE_DIR, TABLES_FILE, TEST_DIR, WORKER_DIR, UqsError
from uqs.scaffold.catalog import catalog_actions
from uqs.scaffold.columns import Columns, Shape, as_columns, plant_declarations, type_char
from uqs.scaffold.docs import BACKFILLS, doc_stub_actions
from uqs.scaffold.example import example_body, example_path
from uqs.scaffold.jobs import (
    _DOCS_NOTE,
    _check_name,
    _expected_table_action,
    test_namespace,
)
from uqs.scaffold.plan import FileAction, ScaffoldPlan, WriteMode
from uqs.scaffold.templates import (
    credential_var,
    row_key,
    source_body,
    test_stub,
    worker_body,
)
from uqs.scaffold.timespan import q_timespan
from uqs.scaffold.transform import check_mode

#: A partition is a q symbol: `EURUSD, `binance_spot. Not starting with an
#: underscore, which q reads as the `_` operator: `_spot is ` _ spot (#2825).
_PARTITION = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_]*$")
#: The partition column must name an output column, so it is held to their rule.
_PARTITION_COLUMN = re.compile(r"^[a-z][a-z0-9_]*$")


def _slice_sample(
    cols: list[tuple[str, str]], partition: str | None, column: str | None
) -> dict[str, str]:
    """The fixture value a slice needs: the slice itself, in its column when the
    source has it as a symbol. A fixture row outside the slice is refused at
    publish, so the example the scaffold says to run failed on it (#2830)."""
    if partition is None or not any(c == column and type_char(lit) == "s" for c, lit in cols):
        return {}
    return {str(column): f"`{partition}"}


def _require_symbols(column: str, cols: list[tuple[str, str]], where: str) -> None:
    """Refuse a --slice-column that does not hold symbols (#2918).

    A slice is a symbol, and publish compares the column with it: a long
    column loaded, then failed every window with a bare 'type that named
    neither. `.qetl.job.bounded.define` refuses it too, for a hand-written
    worker; here it is refused before anything is written."""
    literal = dict(cols)[column]
    try:
        held = type_char(literal)
    except UqsError:
        held = " "
    if held != "s":
        raise UqsError(
            f"--slice-column {column!r} is {literal} in {where}, and a --slice is a symbol - "
            "name a symbol column that holds the partition"
        )


def check_width(width: str) -> str:
    """Refuse a width `.qetl.job.bounded.define` would refuse at load (#1576).

    It wants a positive timespan. Written verbatim, a malformed width is a
    parse error in the generated worker and a zero or negative one a refusal,
    both found only when the tree next loads. The check is `--period`'s and
    `--horizon`'s (scaffold/timespan.py, #2121): a q timespan as written, or
    a DURATION rendered as one.
    """
    return q_timespan(width, "--width")


#: A bounded worker's window width when `job new --width` is not given.
DEFAULT_WIDTH = "1D"
#: The column holding a worker's --slice when `--slice-column` is not given.
DEFAULT_PARTITION_COLUMN = "sym"


def bounded_worker(
    name: str,
    dataset: str,
    columns: Columns | None,
    width: str = DEFAULT_WIDTH,
    source: str | None = None,
    procname: str | None = None,
    *,
    reuse_source: bool = False,
    define_table: bool = True,
    transport: str | None = None,
    partition: str | None = None,
    partition_column: str | None = None,
    check: bool = False,
    transform: str = "passthrough",
    shared: tuple[str, str] | None = None,
    twin_of: str | None = None,
    raw: tuple[str, list[tuple[str, str]]] | None = None,
    target_columns: list[tuple[str, str]] | None = None,
    shaped_as: str | None = None,
) -> ScaffoldPlan:
    """Plan a new bounded worker: its source, its worker and its test.

    A backfill is three declarations rather than one - the source says what
    the rows are and how to window them, the worker says which source feeds
    which dataset how wide, and the transform sits between. They are
    scaffolded together because a worker whose source does not exist aborts
    at load: `.qetl.job.bounded.define` resolves it at define time.

    `reuse_source` plans a worker on a source that already exists - a second
    window width or target over rows someone has already declared - so the
    source file is not written. `define_table` is False when the dataset is
    already a plant table, which then must not be defined a second time.
    Both are facts about the tree, so the caller, which has one, decides.

    `transport` is how a new source is reached: `ipc` (a q process, the
    default) or `odbc` (a database, through `.qetl.io.odbc`). It shapes the
    source file, so it is refused for a source that is reused.

    `partition` scopes the worker to one slice of its dataset: coverage is
    kept per (dataset, partition), so it is the only way two workers can fill
    one dataset. `partition_column` is the output column holding it (default
    `sym`): .qetl.job.bounded.define refuses a partition without one, and
    publish refuses rows whose value in it is another partition's (#1539).
    The partition column is checked against the OUTPUT: `columns` when they
    define the dataset, else `target_columns`, the existing dataset's (#1599).
    `check` scaffolds a quality check that fails a window on bad
    rows - most of the tree's workers declare one.

    `transform` is `passthrough` (the batch published as fetched) or `derive`
    (a `.qetl.transform.define` whose example fails until it is written) - see
    scaffold/transform.py. `shared` is (stream job, transform) for a twin of
    a job that declares its transform: the twin applies that one (#884). `twin_of`
    is the streaming job the worker repairs: written into the declaration, so q
    keeps holding the pair to it after this scaffold is gone (#2103).
    `shaped_as` is the plant table whose columns the source's rows carry, which
    a derive's input is named after (#2915): the caller's to find for a source
    it reuses, and the dataset when a new source is declared with its columns.

    `raw` is (physical table, columns) when the new source's adapter reads
    columns other than those it returns: written as the source's `raw`
    contract, which the live source check holds the physical table to. The
    mapping between the two is never guessed - the query is the author's.
    """
    check_mode(transform)
    width = check_width(width)
    _check_name(name, "worker name")
    if name.endswith("_backfill"):
        # NAME is the base the worker, its source and its example are named
        # from, as in the tree: hdb_transfer -> hdb_transfer_backfill (#1228).
        base = name.removesuffix("_backfill")
        raise UqsError(
            f"NAME {name!r} already ends in _backfill, and the worker is NAME_backfill - "
            f"pass {base}, and the worker is {base}_backfill (its source {base}, "
            "or --source)"
        )
    src = source or name
    _check_name(src, "source name")
    _check_name(dataset, "dataset")
    if partition is not None and not _PARTITION.fullmatch(partition):
        raise UqsError(
            f"--slice {partition!r} must be a q symbol - letters, digits and underscores, "
            "not starting with an underscore, e.g. EURUSD"
        )
    if partition_column is not None and partition is None:
        raise UqsError("--slice-column needs --slice: it names the column holding it")
    if partition is not None:
        partition_column = partition_column or DEFAULT_PARTITION_COLUMN
        if not _PARTITION_COLUMN.fullmatch(partition_column):
            raise UqsError(
                f"--slice-column {partition_column!r} must name a column - lower-case, "
                "starting with a letter, then letters, digits and underscores"
            )
    worker = f"{name}_backfill"
    proc = _check_name(procname or f"{name}_backfill1", "procname")
    # Columns shape what is WRITTEN - a new source's fields, a new table - so
    # they are required when either is, and refused when neither is, rather
    # than silently ignored.
    needs_columns = define_table or not reuse_source
    if needs_columns and not columns:
        raise UqsError(
            f"--kind backfill needs --schema: they declare the new source {src!r}'s fields "
            f"and, if {dataset!r} is not yet a plant table, its definition"
        )
    if columns and not needs_columns:
        raise UqsError(
            f"--schema has nothing to shape: source {src!r} and table {dataset!r} both "
            "exist already - drop --schema"
        )
    if shared is not None and not reuse_source:
        # The columns a twin is given are its job's PUBLISHED table, the
        # transform's output; the transform reads its own named inputs. A new
        # source shaped like the output cannot feed it, and the worker would
        # be refused at load (#1600) - so the source must be written first.
        raise UqsError(
            f"--twin-of {shared[0]} applies its transform {shared[1]}, which reads its own "
            f"inputs (.qetl.transform.registry[`{shared[1]}]`inputs), not the table it "
            f"publishes - a new source {src!r} shaped from that table cannot feed it. "
            "Write a source whose fetch hands over those inputs and pass it with --source"
        )
    if reuse_source and raw is not None:
        raise UqsError(
            f"--raw-table shapes a new source, and {src!r} exists already - drop --raw-table"
        )
    if reuse_source and transport is not None:
        raise UqsError(
            f"--transport shapes a new source, and {src!r} exists already - drop --transport"
        )
    # Refused here, by name, before anything is planned: an unknown transport
    # would otherwise reach .qetl.source.define and fail the tree's load.
    transport = transports.get(transport or transports.default()).name
    cols = as_columns(columns) if columns else []
    # Publish holds the DATASET's rows to the partition column, so it must be
    # one of the output's: --schema when they define the dataset, the
    # existing dataset's columns when they shape only a new source (#1599).
    if partition_column and define_table and cols:
        if partition_column not in [c for c, _ in cols]:
            raise UqsError(
                f"--slice-column {partition_column!r} is not among --schema "
                f"({', '.join(c for c, _ in cols)}) - name the column that holds the partition"
            )
        _require_symbols(partition_column, cols, "--schema")
    elif partition_column and target_columns is not None:
        if partition_column not in [c for c, _ in target_columns]:
            raise UqsError(
                f"--slice-column {partition_column!r} is not a column of {dataset} "
                f"({', '.join(c for c, _ in target_columns)}) - name the one that holds "
                "the partition"
            )
        _require_symbols(partition_column, target_columns, dataset)
    output = cols if define_table else target_columns
    if shaped_as is None and not reuse_source and output is not None:
        if [c for c, _ in cols] == [c for c, _ in output]:
            shaped_as = dataset

    actions: list[FileAction] = []
    slice_sample = _slice_sample(cols, partition, partition_column)
    if not reuse_source:
        actions.append(
            FileAction(
                SOURCE_DIR / f"{src}.q",
                source_body(
                    src,
                    dataset,
                    cols,
                    transport,
                    raw,
                    samples=slice_sample,
                    nested=dict(columns.nested) if isinstance(columns, Shape) else None,
                ),  # fmt: skip
            )
        )
    actions.append(
        FileAction(
            WORKER_DIR / f"{worker}.q",
            worker_body(
                worker,
                src,
                dataset,
                width,
                proc,
                partition=partition,
                partition_column=partition_column,
                check=check,
                transform=transform,
                shared=shared,
                twin_of=twin_of,
                shaped_as=shaped_as,
            ),
        )
    )
    if define_table:
        actions += [
            FileAction(
                TABLES_FILE,
                f"\n/ {proc}'s target. SCAFFOLDED: <one line: what a row means>\n"
                f"{plant_declarations(dataset, columns or cols)}",
                mode=WriteMode.APPEND,
            ),
            _expected_table_action(dataset),
        ]
    actions += [
        FileAction(
            TEST_DIR / f"test_{worker}.q",
            test_stub(worker, test_namespace(worker), f"the {worker} bounded worker"),
        ),
    ]
    if reuse_source:
        notes = [f"reuses .qpipe.source.{src}: its query and fixture are already written"]
    else:
        notes = [
            f"write .qpipe.source.{src}.query - parameterised, never concatenated"
            " (see src/etl/core/source_contract.q)",
            f"write .qpipe.source.{src}.fixture - deterministic, same contract as the live source",
            f"declared columns: {', '.join(c for c, _ in cols)}",
            f"row_key is guessed as {row_key(cols)}: rows sharing it are folded into one when "
            f"written - set .qpipe.source.{src}.row_key to what identifies a row",
            f"to go live, give {src} a row in sources.csv - `uqs config sources stub {src}` "
            f"adds one to fill in ({transports.get(transport).expects}); "
            f"{credential_var(src)} overrides it for one run. "
            "With neither, a run is refused unless --fixture asks for the fixture "
            "(a dry run reads it freely)",
        ]
    notes.append("the window is half-open [from;to): >= on the lower bound, < on the upper")
    if shared is not None:
        notes.append(
            f"applies {shared[0]}'s transform {shared[1]}: make the source's fetch hand over "
            f"its inputs, by name (.qetl.transform.registry[`{shared[1]}]`inputs)"
        )
    elif transform == "derive":
        notes.append(
            f"write .qpipe.job.{worker}.derive and the expected rows of its example in "
            f"{worker}_transform - .qetl.transform.verify fails the suite until both are"
        )
    if check:
        notes.append(f"write .qpipe.job.{worker}.quality_check - every window fails until you do")
    else:
        # Not "rerun with --check": the worker just written is what refuses that rerun,
        # as a second worker on one dataset and slice (#2944).
        notes.append(
            "optional: a quality check that fails a window on bad rows - write "
            f".qpipe.job.{worker}.quality_check and declare it as the worker's `check`, as "
            "src/etl/workers/demo_deals_backfill.q does, or "
            f"`uqs job remove {worker}` and scaffold again with --check"
        )
    actions.append(
        FileAction(
            example_path(name),
            example_body(
                name,
                worker,
                src,
                dataset,
                transport,
                credential_var(src),
                raw=raw,
                columns=[c for c, _ in cols],
            ),  # fmt: skip
        )
    )
    notes.append(f"see it run: q {example_path(name).as_posix()} - on the fixture, no stack")
    actions += doc_stub_actions(proc, BACKFILLS)
    notes.append(_DOCS_NOTE.format(proc=proc))
    if define_table:
        actions += catalog_actions(dataset, cols, notes)
    return ScaffoldPlan(name=worker, actions=actions, notes=notes)
