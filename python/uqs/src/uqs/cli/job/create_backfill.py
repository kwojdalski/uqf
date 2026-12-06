"""`uqs job new NAME --kind backfill`: planning a bounded worker.

Apart from cli/job/create.py, which reached the module budget: a backfill is the
one `job new` shape that must read the tree it writes into - which workers
already fill a dataset, which tables the plant already defines, whether its
source exists - before it can plan anything.
"""

from __future__ import annotations

import re
from pathlib import Path

from uqs.model import plant_metadata
from uqs.model.declaration_files import declaration_paths
from uqs.model.declarations import (
    declaration_calls,
    declared_outputs,
    read_declarations,
    symbols,
)
from uqs.model.pipeline import PipelineKind
from uqs.model.q_source import strip_q_comments
from uqs.paths import ETL_DIR, SOURCE_DIR, WORKER_DIR, UqsError, UqsUsageError
from uqs.scaffold import worker
from uqs.scaffold.columns import Columns, as_columns, definition_columns, type_char
from uqs.scaffold.plan import ScaffoldPlan
from uqs.scaffold.raw_columns import PHYSICAL_NAME, parse_raw_columns


def workers_filling(repo_root: Path, dataset: str, partition: str | None = None) -> list[str]:
    """Workers that already fill `dataset` in `partition` (None: no partition).

    `.qetl.job.bounded.define` refuses two workers on one dataset AND partition (#60,
    #185), so a second one on a claimed pair is a tree that no longer LOADS.
    Caught here, before anything is written, rather than as a bare error from
    inside a declaration.
    """
    found = []
    for path in declaration_paths(repo_root / WORKER_DIR):
        for fn, name, fields in declaration_calls(path.read_text()):
            if fn != "qetl.job.bounded.define":
                continue
            claimed = symbols(fields["partition"])[:1] if "partition" in fields else ()
            if declared_outputs(fields, name) == (dataset,) and claimed == (
                (partition,) if partition else ()
            ):
                found.append(name)
    return found


def defined_tables(repo_root: Path) -> set[str]:
    """The plant tables the q file defines, as q evaluated them (#1781) - the
    tree being written into rather than the one this package was imported from."""
    return set(plant_metadata.load(repo_root).own())


def twin_target(
    repo_root: Path,
    twin_of: str,
    dataset: str | None,
    shape: Columns | None,
    definitions: dict[str, str],
) -> tuple[str, list[tuple[str, str]]]:
    """The dataset and columns a twin of streaming job `twin_of` writes (#716).

    A twin is a worker whose dataset is a table the job publishes - what
    `.qetl.uptime.twins` looks for, and so what `uqs job gaps` refills from. The
    dataset and its columns are taken from the job's declaration and the
    plant's definition, so the twin writes the right table by construction
    rather than by matching it up by hand.
    """
    jobs = {d.name: d for d in read_declarations(repo_root) if d.kind is not PipelineKind.BACKFILL}
    if twin_of not in jobs:
        raise UqsError(
            f"--twin-of {twin_of!r} is not a streaming job in this tree - "
            f"the streaming jobs are {', '.join(sorted(jobs))}"
        )
    if shape:
        raise UqsError(
            f"--twin-of takes the columns from the table {twin_of} publishes - drop --schema"
        )
    published = list(jobs[twin_of].publishes)
    if not published:
        raise UqsError(
            f"--twin-of {twin_of}: it publishes nothing, so there is no table for a twin to refill"
        )
    if dataset is None:
        if len(published) > 1:
            raise UqsError(
                f"--twin-of {twin_of} publishes {', '.join(published)} - name the one this "
                "twin refills with --outputs"
            )
        dataset = published[0]
    elif dataset not in published:
        raise UqsError(
            f"--outputs {dataset} is not a table {twin_of} publishes ({', '.join(published)}) - "
            "a twin refills what the job publishes, or it is not a twin"
        )
    if dataset not in definitions:
        raise UqsError(f"{dataset} has no definition in the plant to take its columns from")
    return dataset, definition_columns(definitions[dataset])


def shared_transform(
    repo_root: Path, twin_of: str, transform: str | None
) -> tuple[str, str] | None:
    """(twin_of, its declared transform) for a twin to apply, or None when the
    job declares none - the twin then gets `transform`'s scaffold (#884).

    A job that declares its transform decides the twin's, so --transform
    beside it is refused rather than silently overridden."""
    job = next(d for d in read_declarations(repo_root) if d.name == twin_of)
    if not job.transform:
        return None
    if transform is not None:
        raise UqsError(
            f"--twin-of {twin_of} applies the transform it declares ({job.transform}), "
            "so a refill re-derives what it publishes - drop --transform"
        )
    return twin_of, job.transform


#: The declaration directories `src/etl/init.q` loads before workers/: a
#: transform a worker names must be registered in one of them, or
#: `.qetl.job.bounded.define` refuses it as not registered (#1579).
BEFORE_WORKERS = (SOURCE_DIR, ETL_DIR / "transforms")


def require_loaded_before_workers(repo_root: Path, twin_of: str, transform: str) -> None:
    """Refuse a twin whose shared transform is registered too late to load.

    The tree loads sources, transforms, workers, then streaming. A transform
    registered inside a streaming job's file - where the job defines it beside
    its handler - is not registered yet when the twin's worker is defined, so
    the twin would stop the whole tree loading. Extracting it to
    src/etl/transforms/ is the author's move, not the scaffold's to guess.
    """
    # A passthrough registers through its own call (#3204).
    define = re.compile(rf"\.qetl\.transform\.(?:define|passthrough)\[`{re.escape(transform)}\s*;")
    for directory in BEFORE_WORKERS:
        for path in declaration_paths(repo_root / directory):
            if define.search(strip_q_comments(path.read_text())):
                return
    raise UqsError(
        f"--twin-of {twin_of} applies its transform {transform}, which is not registered "
        f"under {' or '.join(d.as_posix() for d in BEFORE_WORKERS)} - the tree loads "
        "workers before streaming jobs, so the twin's worker could not find it. Move "
        f"{transform}'s .qetl.transform.define into src/etl/transforms/ first, as "
        "src/etl/transforms/book_liquidity.q does for book_liquidity_snapshot"
    )


def _meta(cols: list[tuple[str, str]]) -> list[tuple[str, str]]:
    """[(column, meta type char)]: what .qetl.transform compares, attributes aside."""
    out = []
    for name, literal in cols:
        try:
            out.append((name, type_char(literal)))
        except UqsError:
            out.append((name, literal))
    return out


def _shown(cols: list[tuple[str, str]]) -> str:
    return ", ".join(f"{c}:{t}" for c, t in cols)


def check_passthrough(dataset: str, source: str, columns: Columns, definition: str) -> None:
    """Refuse a passthrough from a new source shaped by `columns` into an
    existing `dataset` of another shape (#1593).

    The passthrough declares its input and output as the dataset's shape and
    its example from the source's fixture, which `columns` shape: two shapes,
    which .qetl.transform.define refuses only when the tree next loads."""
    have = _meta(as_columns(columns))
    want = _meta(definition_columns(definition))
    if have != want:
        raise UqsError(
            f"the new source {source}'s columns ({_shown(have)}) are not {dataset}'s "
            f"({_shown(want)}), so a passthrough cannot publish them - pass --transform derive "
            f"and map one to the other, or give --schema {dataset}'s shape"
        )


def _declared(repo_root: Path, source: str) -> list[tuple[str, str]]:
    """[(column, meta type char)] as the existing `source` declares its
    `columns` and `types` - empty when this cannot read them."""
    text = strip_q_comments((repo_root / SOURCE_DIR / f"{source}.q").read_text())
    ns = re.escape(f".qpipe.source.{source}.")
    # `enlist `time` is how the scaffold writes one column (#2829), as for types.
    names = re.search(rf"^{ns}columns\s*:\s*(?:enlist\s*)?((?:`\w+)+)\s*$", text, re.MULTILINE)
    types = re.search(rf'^{ns}types\s*:\s*(?:enlist\s*)?"([^"]*)"', text, re.MULTILINE)
    cols = names.group(1).strip("`").split("`") if names else []
    chars = types.group(1) if types else ""
    return list(zip(cols, chars, strict=True)) if cols and len(cols) == len(chars) else []


def shaped_as(
    repo_root: Path, source: str, dataset: str, tables: dict[str, list[tuple[str, str]]]
) -> str | None:
    """Which of `tables` ({plant table: its columns}) the existing `source`'s
    rows are shaped as - `dataset` before any other - or None for none (#2915).

    A derive's input is the source's rows, and the plant-tables suite refuses
    an input with a plant table's columns under another name (#833). A source
    is usually declared with the columns of the table its first worker fills,
    so a second worker deriving from it reads rows of that table's shape."""
    rows = [c for c, _ in _declared(repo_root, source)]
    same = [t for t, cols in tables.items() if [c for c, _ in cols] == rows]
    return dataset if dataset in same else min(same, default=None)


def check_reused_passthrough(
    repo_root: Path, dataset: str, source: str, target: list[tuple[str, str]]
) -> None:
    """Refuse a passthrough from an existing `source` into `dataset` of another
    shape (#2501) - #1593's check, for a source that is reused.

    The passthrough declares its input as the dataset's shape (`target`: the
    plant's definition, or --schema for a new table), `time` included,
    and its example as the source's fixture, which the source's declared
    `columns` and `types` describe. A source whose declaration this cannot read
    is refused too: whether the two agree is then unknown, and a wrong guess
    stops the whole tree loading."""
    want = _meta(target)
    have = _declared(repo_root, source)
    if not have:
        raise UqsError(
            f"cannot read source {source}'s declared columns and types, so whether a "
            f"passthrough into {dataset} ({_shown(want)}) fits it is unknown - pass "
            "--transform derive and map one to the other"
        )
    if have != want:
        raise UqsError(
            f"source {source}'s columns ({_shown(have)}) are not {dataset}'s ({_shown(want)}), "
            "so a passthrough cannot publish them - pass --transform derive and map one to "
            "the other"
        )


def check_slice_in_fixture(
    repo_root: Path, source: str, worker_name: str, partition: str, column: str
) -> None:
    """Refuse a --slice over an existing `source` whose fixture holds no row in
    it (#2959). With no credential every window runs on that fixture, and
    publish refuses a row outside the slice: a scaffold's fixture holds
    `SCAFFOLD, so every window failed and test_every_worker_runs went red.
    #2830 writes the slice into a NEW source's fixture; an existing one is
    not rewritten, so it must name the slice already. Read as text, as
    `_declared` reads the columns: a fixture that does not name the symbol
    `partition` is taken not to hold it."""
    text = strip_q_comments((repo_root / SOURCE_DIR / f"{source}.q").read_text())
    head = re.search(rf"^\.qpipe\.source\.{re.escape(source)}\.fixture\s*:", text, re.MULTILINE)
    body = text[head.start() :] if head else text
    if head and (end := re.search(r"\n\S", body)):
        body = body[: end.start()]
    if re.search(rf"`{re.escape(partition)}\b|\"{re.escape(partition)}\"", body):
        return
    raise UqsError(
        f"--slice {partition}: source {source}'s fixture holds no row with {column} "
        f"`{partition}, and with no credential {worker_name} runs every window on it - "
        f"publish would refuse each one. Give .qpipe.source.{source}.fixture rows in "
        f"slice {partition} (src/etl/sources/{source}.q), then run this again"
    )


def backfill_plan(
    repo_root: Path,
    name: str,
    dataset: str | None,
    shape: Columns | None,
    *,
    width: str | None,
    source: str | None,
    procname: str | None,
    transport: str | None,
    partition: str | None,
    check: bool,
    partition_column: str | None = None,
    transform: str | None,
    start_with_all: bool,
    twin_of: str | None = None,
    definitions: dict[str, str] | None = None,
    raw_table: str | None = None,
    raw_columns: str | None = None,
    known_tables: set[str] | None = None,
) -> ScaffoldPlan:
    """The bounded worker's plan, or an error naming why there is none.

    `twin_of` names a streaming job whose published table this worker refills:
    its dataset and columns then come from there - see twin_target.
    `known_tables` is every table the plant carries, the vendored starter
    pack's included (cli/job/create_plant.py plant_tables): a dataset among them
    is not defined a second time (#1602). Without it, only the tree's own
    plant_tables.q is read.
    """
    if (raw_table is None) != (raw_columns is None):
        raise UqsUsageError(
            "--raw-table and --raw-columns go together: the physical table the new source "
            "reads, and the columns it reads from it"
        )
    raw = None
    if raw_table is not None:
        if not PHYSICAL_NAME.fullmatch(raw_table):
            raise UqsError(
                f"--raw-table {raw_table!r} must start with a letter and hold only letters, "
                "digits and underscores"
            )
        raw = (raw_table, parse_raw_columns(raw_columns or ""))
    shared = None
    if twin_of is not None:
        dataset, shape = twin_target(repo_root, twin_of, dataset, shape, definitions or {})
        shared = shared_transform(repo_root, twin_of, transform)
        if shared is not None:
            require_loaded_before_workers(repo_root, *shared)
    if start_with_all:
        # A backfill runs a window and exits; `uqs start all` starts
        # standing processes, and .qetl.job.bounded.define has no such key.
        raise UqsError("--start-with-all is for standing jobs, not a backfill - drop it")
    if not dataset:
        raise UqsUsageError("--kind backfill needs --outputs: the table it fills")
    claimed = workers_filling(repo_root, dataset, partition)
    if claimed:
        where = f"slice {partition!r}" if partition else "no slice"
        raise UqsError(
            f"dataset {dataset!r} is already filled by {', '.join(claimed)} "
            f"in {where}, "
            "and .qetl.job.bounded.define refuses two workers on one dataset and "
            "slice - pick another --outputs, or another --slice"
        )
    # An existing source is reused, not rewritten, and an existing
    # table is not defined twice: a second worker over rows someone
    # already declared is the common case after the first.
    reuse_source = (repo_root / SOURCE_DIR / f"{source or name}.q").is_file()
    define_table = dataset not in (
        defined_tables(repo_root) if known_tables is None else known_tables
    )
    if twin_of is not None and reuse_source and not define_table:
        # A twin's columns were read from its job's table, not passed: with
        # its source and table both written already they shape nothing, and
        # are no reason to refuse the plan as --schema would be (#1582).
        shape = None
    if (
        not reuse_source
        and shape
        and shared is None
        and (transform or "passthrough") == "passthrough"
        and dataset in (definitions or {})
    ):
        check_passthrough(dataset, source or name, shape, (definitions or {})[dataset])
    if reuse_source and shared is None and (transform or "passthrough") == "passthrough":
        target = (
            definition_columns(definitions[dataset])
            if definitions and dataset in definitions
            else as_columns(shape)
            if shape
            else None
        )
        if target is not None:
            check_reused_passthrough(repo_root, dataset, source or name, target)
    if reuse_source and partition:
        check_slice_in_fixture(
            repo_root,
            source or name,
            f"{name}_backfill",
            partition,
            partition_column or worker.DEFAULT_PARTITION_COLUMN,
        )
    shaped = None
    if reuse_source and shared is None and transform == "derive":
        tables = {t: definition_columns(d) for t, d in (definitions or {}).items()}
        if define_table and shape:
            tables[dataset] = as_columns(shape)
        shaped = shaped_as(repo_root, source or name, dataset, tables)
    return worker.bounded_worker(
        name,
        dataset,
        shape,
        width=worker.DEFAULT_WIDTH if width is None else width,
        source=source,
        procname=procname,
        transport=transport,
        partition=partition,
        partition_column=partition_column,
        check=check,
        transform=transform or "passthrough",
        shared=shared,
        twin_of=twin_of,
        raw=raw,
        reuse_source=reuse_source,
        define_table=define_table,
        target_columns=(
            definition_columns(definitions[dataset])
            if definitions and dataset in definitions
            else None
        ),
        shaped_as=shaped,
    )
