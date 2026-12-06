"""Scaffolding a normalizer: many differently-shaped sources, one canonical table.

Its own module rather than a branch of `jobs.py`: a normalizer is three
declarations in one file - the canonical table, one `.qetl.transform` transform per
source, and the `.qetl.job.stream.normalize` that registers the job - and the transforms
are what make it different. See src/etl/core/normalizer.q for why it is a
kind at all, and src/etl/streaming/executions.q for a finished one.

THE FILE MUST LOAD. `.qetl.transform.define` checks a transform's examples when the
file is loaded, and refuses one with no rows. So every mapping gets a typed
example row - the same sample values a scaffolded source's fixture uses -
and the MAPPING throws instead: the transform suite then fails on it, which
is the red this scaffold is meant to leave, without the tree failing to load.
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping

from uqs.paths import STREAM_DIR, TABLES_FILE, TEST_DIR, UqsError
from uqs.scaffold.catalog import catalog_actions
from uqs.scaffold.columns import (
    TIME_COLUMN,
    Columns,
    Shape,
    as_columns,
    is_known,
    plant_declarations,
)
from uqs.scaffold.docs import NORMALISERS, doc_stub_actions
from uqs.scaffold.jobs import (
    _DOCS_NOTE,
    _check_name,
    _expected_table_action,
    start_with_all_field,
    test_namespace,
)
from uqs.scaffold.plan import FileAction, ScaffoldPlan, WriteMode
from uqs.scaffold.profile import membership, producers_note, profile_names
from uqs.scaffold.samples import Nested, sample_row
from uqs.scaffold.templates import test_stub


def _empty(cols: list[tuple[str, str]]) -> str:
    return "([] " + "; ".join(f"{c}:{lit}" for c, lit in cols) + ")"


def normalizer(
    name: str,
    sources: list[str],
    shape: Columns,
    source_columns: dict[str, list[tuple[str, str]]],
    *,
    known_tables: set[str],
    source_nested: Mapping[str, Nested] | None = None,
    procname: str | None = None,
    start_with_all: bool = False,
    profile: str | None = None,
    unprofiled: str | None = None,
    known_profiles: Iterable[str] | None = None,
) -> ScaffoldPlan:
    """Plan a normalizer publishing `name` from `sources`.

    `shape` is the canonical table - `--schema` as `parse_columns` reads it,
    or the `Shape` `--schema-from` copies - `time` included: the plant's copy
    keeps it, the normalizer's own output drops it, since
    `.qetl.job.stream.normalize` refuses an output carrying `time`.
    `source_columns` is each source's plant schema, the facts the caller reads
    from the tree - a mapping's input starts as its source's whole table -
    and `source_nested` what each source's list columns hold, so an example
    row samples them as their own type (MODSCAF-1).
    """
    _check_name(name, "normalizer name")
    columns = as_columns(shape)
    proc = procname or f"{name}1"
    _check_name(proc, "procname")
    if not sources:
        raise UqsError("--kind normalizer needs --subscribe-to: the source tables it normalizes")
    if name in known_tables:
        raise UqsError(
            f"{name!r} is already a plant table - a normalizer owns its canonical table, "
            "so pick a new name"
        )
    # Every name the file binds in the job's namespace. One the user chose that
    # equals another overwrites it, and the tree fails to load (#1573).
    bound = [("publish", "the publish stub"), (name, "the output table")]
    for src in sources:
        bound += [(src, f"source {src}'s schema"), (f"from_{src}", f"source {src}'s mapping")]
    seen: dict[str, str] = {}
    for binding, role in bound:
        if binding in seen:
            raise UqsError(
                f".qpipe.job.{name}.{binding} would be both {seen[binding]} and {role}: "
                "the name collides with one the normalizer generates - rename the "
                "normalizer, or write this one by hand"
            )
        seen[binding] = role
    missing = [s for s in sources if s not in source_columns]
    if missing:
        raise UqsError(f"no plant definition to read for source(s) {', '.join(missing)}")
    unsampled = sorted({lit for s in sources for _, lit in source_columns[s] if not is_known(lit)})
    if unsampled:
        raise UqsError(
            f"a source column type has no sample value to scaffold an example with: "
            f"{', '.join(unsampled)} - write this normalizer by hand"
        )
    # Plain `symbol`, not the plant's grouped one: this is the transform's
    # declared output, held strictly against the examples, which carry none -
    # as executions.q's own output does. The plant's copy keeps its attribute.
    output = [(c, lit.replace("`g#", "")) for c, lit in columns if c != TIME_COLUMN]
    if not output:
        # The plant stamps `time`, so the normalizer's own output drops it - and an
        # output with nothing left is `([] )`, which the transform registry
        # refuses at load as not an unkeyed table (#1596).
        raise UqsError(
            "--schema must name at least one column besides time: the plant stamps "
            "time itself, so a normalizer publishing time alone has no payload"
        )

    given = source_nested or {}
    made = dict(shape.nested) if isinstance(shape, Shape) else {}
    sections = []
    transforms = []
    for src in sources:
        cols = source_columns[src]
        xf = f"{name}_from_{src}"
        transforms.append(xf)
        sections.append(
            f"""/ SCAFFOLDED. What the {src} mapping reads - {src}'s whole plant schema.
/ Narrow it to the columns from_{src} uses: a column it never touches still
/ breaks it when upstream changes that column.
{src}:{_empty(cols)}

/ SCAFFOLDED. A {src} batch as canonical {name} rows. Throws until written.
/ @param batch a {src} batch
/ @return canonical {name}
from_{src}:{{[batch]
    '"{name}.from_{src}: not implemented";
    }}
"""
        )
    defines = "\n".join(
        f"""/ SCAFFOLDED example: one {src} row, and the {name} row it should become.
.qetl.transform.define[`{xf};`inputs`output`fn`examples!(
    (enlist `{src})!enlist .qpipe.job.{name}.{src};
    .qpipe.job.{name}.{name};
    .qpipe.job.{name}.from_{src};
    enlist `inputs`expected!(
        (enlist `{src})!enlist {sample_row(source_columns[src], given.get(src))};
        {sample_row(output, made)}))];
"""
        for src, xf in zip(sources, transforms, strict=True)
    )
    if len(sources) == 1:
        mapping = f"(enlist `{sources[0]})!enlist `{transforms[0]}"
    else:
        mapping = "`" + "`".join(sources) + "!`" + "`".join(transforms)
    swa_key, swa_value = start_with_all_field(start_with_all)
    body = f"""/ {name}.q - normalizer. SCAFFOLDED: <one line: the one fact, from every source>
/ (.qpipe.job.{name}).
/ .
/ Reads {", ".join(f"`{s}`" for s in sources)}; publishes `{name}`.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\\d .qpipe.job.{name}

/ Where rows go. A stub until .qetl.job.stream.wire points it at a tickerplant
/ (the runner) or at a recorder (a test).
publish:.qetl.job.stream.unwired `{name};

/ The canonical output. No `time`: the plant stamps it.
{name}:{_empty(output)}

{chr(10).join(sections)}
\\d .

{defines}
.qetl.job.stream.normalize[`{name};`procname`output`input{swa_key}`note!(
    `{proc};
    .qpipe.job.{name}.{name};
    {mapping};{swa_value}
    "SCAFFOLDED: say why this exists, and why it does or does not start with the stack")];
"""
    notes = [f"implement .qpipe.job.{name}.from_{s} and its example" for s in sources]
    actions = [
        FileAction(STREAM_DIR / f"{name}.q", body),
        FileAction(
            TABLES_FILE,
            f"\n/ {proc}'s canonical output. SCAFFOLDED: <one line: what a row means>\n"
            f"{plant_declarations(name, shape)}",
            mode=WriteMode.APPEND,
        ),
        _expected_table_action(name),
    ]
    actions += catalog_actions(name, columns, notes)
    ns = test_namespace(name)
    actions += [
        FileAction(
            TEST_DIR / f"test_{name}.q",
            test_stub(name, ns, f"the {name} normalizer", driver=True),
        ),
    ]
    actions += doc_stub_actions(proc, NORMALISERS)
    notes.append(_DOCS_NOTE.format(proc=proc))
    member_actions, member_notes = membership(
        proc,
        profile=profile,
        unprofiled=unprofiled,
        start_with_all=start_with_all,
        known_profiles=profile_names(known_profiles),
        inputs=sources,
    )
    actions += member_actions
    notes += member_notes
    notes.append(producers_note(sources))
    return ScaffoldPlan(name=name, actions=actions, notes=notes)
