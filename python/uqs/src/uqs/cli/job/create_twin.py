"""`uqs job new NAME --kind backfill --twin-of JOB`: a worker that refills what
a streaming job publishes.

Apart from cli/job/create_backfill.py (the planner) so each stays under the
module budget. A twin takes its dataset and columns from the job's
declaration, applies the transform the job declares, and so must be fed by a
source whose contract that transform reads - each refused here, before
anything is written, rather than when the tree next loads.
"""

from __future__ import annotations

import re
from pathlib import Path

from uqs.cli.job.create_shapes import declared, shown
from uqs.model.declaration_files import declaration_paths
from uqs.model.declarations import read_declarations
from uqs.model.pipeline import PipelineKind
from uqs.model.q_source import strip_q_comments
from uqs.paths import ETL_DIR, SOURCE_DIR, UqsError
from uqs.scaffold.columns import Columns, Shape, definition_columns, type_char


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
    if shape:  # name the flag given: --schema-from hands over a whole Shape (#3434 CLIB3-14)
        flag = "--schema-from" if isinstance(shape, Shape) else "--schema"
        raise UqsError(
            f"--twin-of takes the columns from the table {twin_of} publishes - drop {flag}"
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


_PASSTHROUGH = r"\.qetl\.transform\.passthrough\[`{name}\s*;\s*`(\w+)\s*;\s*([^;\]]+?)\s*;"
_PLANT = re.compile(r"\.qetl\.plant\.(published|shape)\s*`(\w+)")


def _resolved(
    text: str, expr: str, definitions: dict[str, str], depth: int = 2
) -> list[tuple[str, str]] | None:
    """The columns `expr` evaluates to, where it is a plant table's shape
    (`.qetl.plant.shape`) or published shape (`.qetl.plant.published`, no
    `time`), directly or through a name `text` assigns one of them to."""
    if (m := _PLANT.fullmatch(expr)) and m.group(2) in definitions:
        cols = definition_columns(definitions[m.group(2)])
        return [c for c in cols if c[0] != "time"] if m.group(1) == "published" else cols
    if depth and re.fullmatch(r"\.[\w.]+", expr):
        if (bound := _binding(text, expr)) is not None:
            return _resolved(text, bound, definitions, depth - 1)
    return None


def _binding(text: str, name: str) -> str | None:
    """What `text` assigns to the dotted `name`: by its whole path, or by its
    leaf inside a `\\d` block of its namespace, as the scaffold writes both."""
    line = r"^{}\s*:\s*(.+?)\s*$"
    if m := re.search(line.format(re.escape(name)), text, re.MULTILINE):
        return m.group(1)
    ns, leaf = name.rsplit(".", 1)
    for block in re.split(r"^\\d\s+", text, flags=re.MULTILINE)[1:]:
        head, _, body = block.partition("\n")
        if head.strip() == ns and (m := re.search(line.format(leaf), body, re.MULTILINE)):
            return m.group(1)
    return None


def transform_inputs(
    repo_root: Path, transform: str, definitions: dict[str, str]
) -> dict[str, list[tuple[str, str]]] | None:
    """{input name: its columns} as `transform` declares them, or None when
    this cannot read them (MODSCAF3-7).

    Read only for a `.qetl.transform.passthrough` registered before workers
    load, whose input is a plant table's shape - the form `uqs job new
    --transform passthrough` writes. A `.qetl.transform.define` builds its
    inputs from arbitrary q, which only q can evaluate: None, and the load
    stays the judge of it."""
    call = re.compile(_PASSTHROUGH.format(name=re.escape(transform)))
    for directory in BEFORE_WORKERS:
        for path in declaration_paths(repo_root / directory):
            text = strip_q_comments(path.read_text())
            if m := call.search(text):
                cols = _resolved(text, m.group(2), definitions)
                return None if cols is None else {m.group(1): cols}
    return None


def _char(literal: str) -> str:
    """A declared column's meta character; " " (any) where it has none."""
    try:
        return type_char(literal)
    except UqsError:
        return " "


def check_twin_source(
    repo_root: Path, twin_of: str, transform: str, source: str, definitions: dict[str, str]
) -> None:
    """Refuse an existing `source` whose contract `twin_of`'s `transform` does
    not read (MODSCAF3-7) - `.qetl.job.bounded.require_transform`'s rule.

    The source's declared `columns` and `types` must be the transform's one
    input, by name, and by type wherever the source names one. A pair this
    cannot read (a define's inputs, a source with supporting inputs, or one
    whose declaration it cannot parse) is left to the load, as before."""
    inputs = transform_inputs(repo_root, transform, definitions)
    have = dict(declared(repo_root, source))
    text = (repo_root / SOURCE_DIR / f"{source}.q").read_text()
    supporting = re.search(
        rf"^\.qpipe\.source\.{re.escape(source)}\.supporting\s*:", text, re.MULTILINE
    )
    if inputs is None or len(inputs) != 1 or not have or supporting:
        return
    got = {c: _char(lit) for c, lit in next(iter(inputs.values()))}
    problems = []
    if missing := [c for c in have if c not in got]:
        problems.append(f"missing column(s) {', '.join(missing)}")
    if extra := [c for c in got if c not in have]:
        problems.append(f"unexpected column(s) {', '.join(extra)}")
    if not problems:
        bad = [c for c, w in have.items() if w != got[c] and w.islower() and got[c] != " "]
        if bad:
            problems.append(
                "wrong type(s): "
                + ", ".join(f"{c} (source {have[c]}, transform {got[c]})" for c in bad)
            )
    if problems:
        shown_got = [(c, t if t != " " else "()") for c, t in got.items()]
        raise UqsError(
            f"--twin-of {twin_of} applies its transform {transform}, which does not read "
            f"source {source}'s contract ({shown(list(have.items()))}): {'; '.join(problems)}. "
            "The worker would stop the tree loading - pass a --source whose columns and types "
            f"are {transform}'s input ({shown(shown_got)})"
        )
