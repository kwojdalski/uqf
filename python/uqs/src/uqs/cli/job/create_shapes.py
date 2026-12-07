"""`uqs job new NAME --kind backfill`: whether a source's rows fit what a
worker's transform will be handed.

Apart from cli/job/create_backfill.py (the planner) so each stays under the
module budget: these read a source's declaration and a plant table's
definition and refuse a pair that `.qetl.transform.define` or
`.qetl.job.bounded.define` would refuse only when the tree next loads.
"""

from __future__ import annotations

import re
from pathlib import Path

from uqs.model.q_source import strip_q_comments
from uqs.paths import SOURCE_DIR, UqsError
from uqs.scaffold.columns import Columns, as_columns, definition_columns, type_char


def meta(cols: list[tuple[str, str]]) -> list[tuple[str, str]]:
    """[(column, meta type char)]: what .qetl.transform compares, attributes aside."""
    out = []
    for name, literal in cols:
        try:
            out.append((name, type_char(literal)))
        except UqsError:
            out.append((name, literal))
    return out


def shown(cols: list[tuple[str, str]]) -> str:
    return ", ".join(f"{c}:{t}" for c, t in cols)


def check_passthrough(dataset: str, source: str, columns: Columns, definition: str) -> None:
    """Refuse a passthrough from a new source shaped by `columns` into an
    existing `dataset` of another shape (#1593).

    The passthrough declares its input and output as the dataset's shape and
    its example from the source's fixture, which `columns` shape: two shapes,
    which .qetl.transform.define refuses only when the tree next loads."""
    have = meta(as_columns(columns))
    want = meta(definition_columns(definition))
    if have != want:
        raise UqsError(
            f"the new source {source}'s columns ({shown(have)}) are not {dataset}'s "
            f"({shown(want)}), so a passthrough cannot publish them - pass --transform derive "
            f"and map one to the other, or give --schema {dataset}'s shape"
        )


def declared(repo_root: Path, source: str) -> list[tuple[str, str]]:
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
    rows = [c for c, _ in declared(repo_root, source)]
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
    want = meta(target)
    have = declared(repo_root, source)
    if not have:
        raise UqsError(
            f"cannot read source {source}'s declared columns and types, so whether a "
            f"passthrough into {dataset} ({shown(want)}) fits it is unknown - pass "
            "--transform derive and map one to the other"
        )
    if have != want:
        raise UqsError(
            f"source {source}'s columns ({shown(have)}) are not {dataset}'s ({shown(want)}), "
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
    `declared` reads the columns: a fixture that does not name the symbol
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
