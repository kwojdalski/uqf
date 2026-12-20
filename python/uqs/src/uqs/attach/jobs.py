"""Which job an attachment is for, the process that runs it, and the tables it
needs the stack to have.

Two sources, one answer:

  * a sidecar BUNDLE folder (`--bundle`): the job's `.q` declaration and the
    bundle's `tables.q`, read as text. Nothing is installed in this checkout -
    the point of attaching is that the stack is somewhere else.
  * the checkout's own tree (no `--bundle`): the job as already installed or
    shipped here, its tables as q evaluated `src/etl/plant_tables.q`
    (uqs.model.plant_metadata, #1781) - never its text.

The tables an attachment registers are the job's `outputs` that the job's
source DEFINES. A table the job publishes that nothing here defines (the
vendored `quote`, say) is not ours to create; the plan checks it already
exists on the stack instead.
"""

from __future__ import annotations

import re
from collections.abc import Callable
from dataclasses import dataclass, replace
from pathlib import Path

from uqs.attach.config import AttachmentError
from uqs.attach.schema import (
    SchemaError,
    TableSpec,
    check_sorting,
    parse_definition,
    parse_nested,
    parse_sorting,
    spec_of,
)
from uqs.model import plant_metadata
from uqs.model.declarations import Declaration, read_file
from uqs.model.q_source import strip_q_comments
from uqs.paths import TABLES_FILE, UqsError
from uqs.stack import bundle_additions, bundles

_TABLE_LINE = re.compile(r"^(?:\.qetl\.plant\.)?([a-z_][a-z0-9_]*):\(\[\]")


@dataclass(frozen=True)
class JobSpec:
    job: str
    procname: str
    #: tables the job publishes and its source defines, in publish order
    tables: tuple[TableSpec, ...]
    #: tables the job publishes that must already exist on the stack
    external: tuple[str, ...]
    #: {"bundle", "version", "folder"} for a bundle, {} for this checkout's tree
    origin: dict


def definitions(text: str) -> dict[str, str]:
    """{table: its `name:([]...)` line} of a tables.q's text, read as q loads it: a
    line inside a block comment, or after a lone `\\`, defines nothing (ATTACH-4). A
    table defined twice keeps its LAST line, as q's load of the file does; attach and
    backfill both read this."""
    code = strip_q_comments(text)
    return {m.group(1): line for line in code.splitlines() if (m := _TABLE_LINE.match(line))}


def _nested(text: str, where: str) -> dict[str, dict[str, str]]:
    """The `nested[...]` element types the file declares: {table: {column: char}}."""
    out: dict[str, dict[str, str]] = {}
    for line in text.splitlines():
        try:
            found = parse_nested(line)
        except SchemaError as exc:
            raise AttachmentError(f"{where}: {exc}") from None
        if found:
            out.setdefault(found[0], {}).update(found[1])
    return out


def _sorting(text: str, where: str) -> dict[str, tuple[tuple[str, str], ...]]:
    """The `sorting[...]` rules the file declares: {table: ((column, attribute), ...)}.
    A table declared twice is refused: which one is the layout would be a guess."""
    out: dict[str, tuple[tuple[str, str], ...]] = {}
    for line in text.splitlines():
        try:
            found = parse_sorting(line)
        except SchemaError as exc:
            raise AttachmentError(f"{where}: {exc}") from None
        if found:
            if found[0] in out:
                raise AttachmentError(f"{where}: sorting[] for {found[0]} is declared twice")
            out[found[0]] = found[1]
    return out


def _spec(table: str, line: str, where: str, nested: dict[str, str], sort: tuple = ()) -> TableSpec:
    try:
        spec = replace(parse_definition(line, nested), sort=sort)
        check_sorting(spec)
    except SchemaError as exc:
        raise AttachmentError(f"{where}: table {table}: {exc}") from None
    return spec


def _pick(declarations: list[Declaration], job: str, where: str) -> Declaration:
    found = [d for d in declarations if d.name == job]
    if not found:
        streaming = sorted(d.name for d in declarations if d.publishes)
        raise AttachmentError(
            f"{where} declares no streaming job {job!r}"
            + (f" - it has {', '.join(streaming)}" if streaming else "")
        )
    return found[0]


def from_bundle(job: str, folder: Path) -> JobSpec:
    """`job` out of the bundle at `folder`."""
    try:
        bundle = bundles.read_bundle(folder)
    except UqsError as exc:
        raise AttachmentError(str(exc)) from None
    declarations: list[Declaration] = []
    for path in sorted(folder.glob("*.q")):
        if path.name in bundle_additions.ADDITIONS or path.name.startswith("test_"):
            continue
        declarations += read_file(path)
    decl = _pick(declarations, job, f"bundle {bundle.name}")
    if not decl.publishes:
        raise AttachmentError(f"{job} publishes nothing, so there is nothing to attach")
    tables_q = folder / bundle_additions.TABLES
    where = f"bundle {bundle.name}/{bundle_additions.TABLES}"
    if tables_q.is_file():
        # the lines install accepts, no others: a `sorting [` this reader would not
        # recognise was dropped here, and the declared sort with it
        try:
            bundle_additions.table_lines(bundle, set())
        except UqsError as exc:
            raise AttachmentError(str(exc)) from None
    text = strip_q_comments(tables_q.read_text()) if tables_q.is_file() else ""
    defined, nested, sorting = definitions(text), _nested(text, where), _sorting(text, where)
    return _build(
        decl,
        set(defined),
        lambda t: _spec(t, defined[t], where, nested.get(t, {}), sorting.get(t, ())),
        bundle,
    )


def from_tree(job: str, root: Path) -> JobSpec:
    """`job` as this checkout's tree declares it."""
    from uqs.model.declarations import read_declarations

    decl = _pick(read_declarations(root), job, "this tree")
    if not decl.publishes:
        raise AttachmentError(f"{job} publishes nothing, so there is nothing to attach")
    try:
        own = plant_metadata.load(root).own()
    except plant_metadata.SchemaMetadataError as exc:
        raise AttachmentError(str(exc)) from None
    return _build(decl, set(own), lambda t: _evaluated(own[t]), None)


def _evaluated(table: plant_metadata.Table) -> TableSpec:
    """A tree table's spec, from what q evaluated (#1781) - never its text."""
    try:
        return spec_of(table)
    except SchemaError as exc:
        raise AttachmentError(f"{TABLES_FILE}: table {table.name}: {exc}") from None


def _build(
    decl: Declaration, defined: set[str], spec: Callable[[str], TableSpec], bundle
) -> JobSpec:
    tables = tuple(spec(t) for t in decl.publishes if t in defined)
    external = tuple(t for t in decl.publishes if t not in defined)
    origin = (
        {"bundle": bundle.name, "version": bundle.version, "folder": str(bundle.root)}
        if bundle
        else {}
    )
    return JobSpec(decl.name, decl.procname, tables, external, origin)


def resolve(job: str, bundle: Path | None, root: Path) -> JobSpec:
    return from_bundle(job, bundle) if bundle is not None else from_tree(job, root)
