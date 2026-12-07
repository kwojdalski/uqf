"""`uqs job new NAME --kind backfill`: planning a bounded worker.

Apart from cli/job/create.py, which reached the module budget: a backfill is the
one `job new` shape that must read the tree it writes into - which workers
already fill a dataset, which tables the plant already defines, whether its
source exists - before it can plan anything. What a twin reads is
cli/job/create_twin.py, and whether a source's rows fit its transform
cli/job/create_shapes.py.
"""

from __future__ import annotations

from pathlib import Path

from uqs.cli.job.create_shapes import (
    check_passthrough,
    check_reused_passthrough,
    check_slice_in_fixture,
    shaped_as,
)
from uqs.cli.job.create_twin import (
    check_twin_source,
    require_loaded_before_workers,
    shared_transform,
    twin_target,
)
from uqs.model import plant_metadata
from uqs.model.declaration_files import declaration_paths
from uqs.model.declarations import declaration_calls, declared_outputs, symbols
from uqs.paths import SOURCE_DIR, WORKER_DIR, UqsError, UqsUsageError
from uqs.scaffold import worker
from uqs.scaffold.columns import Columns, as_columns, definition_columns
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
    if shared is not None and reuse_source:
        check_twin_source(repo_root, *shared, source or name, definitions or {})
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
