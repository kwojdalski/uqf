"""Scaffolding a horizon job: an event evaluated once its horizon has passed (#949).

`uqs job new NAME --kind horizon --subscribe-to EVENTS,REFERENCE --horizon 0D00:00:10
--schema ...` writes one file: the two inputs (each table's whole plant
schema, to narrow), the output table NAME, a scoring function that throws until
written, the two-input `.qetl.transform` it is declared as, and the
`.qetl.job.stream.at_horizons` that registers the job - see
src/etl/core/horizon.q for the kind, and src/etl/streaming/crypto_markout.q for
a finished one.

THE FILE MUST LOAD, as a normalizer's must: the transform's example is one
typed row of each input and of the output, so it loads, and the scoring
function throws - the transform suite then fails on it, which is the red a
scaffold leaves. Readiness, windows, identity and expiry (event_time,
ready_on, legs, lookback, identity, expire_after) are left for the author to
declare: which an event needs is the job's to say, not the scaffold's to guess.
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping

from uqs.generated.q_facts import HORIZON_INSTALLED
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
from uqs.scaffold.docs import ANALYTICS, doc_stub_actions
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
from uqs.scaffold.timespan import q_timespan

#: What the file binds in the job's namespace besides the output NAME (#1573).
_GENERATED = {
    "events": "`events`, the events' schema",
    "reference": "`reference`, the reference's schema",
    "score": "`score`, the scoring function",
}


def _empty(cols: list[tuple[str, str]]) -> str:
    return "([] " + "; ".join(f"{c}:{lit}" for c, lit in cols) + ")"


def horizon_job(
    name: str,
    subscribe_to: list[str],
    shape: Columns | None,
    source_columns: dict[str, list[tuple[str, str]]],
    horizon: str | None,
    *,
    known_tables: set[str],
    source_nested: Mapping[str, Nested] | None = None,
    publishes: str | None = None,
    procname: str | None = None,
    start_with_all: bool = False,
    profile: str | None = None,
    unprofiled: str | None = None,
    known_profiles: Iterable[str] | None = None,
) -> ScaffoldPlan:
    """Plan a horizon job publishing `name`: `subscribe_to` is the events
    table then the reference table; `shape` the new output table, `time`
    included as `parse_columns` reads it, or the `Shape` `--schema-from`
    copies; `source_columns` each plant table's columns, read from the tree,
    and `source_nested` what their list columns hold (MODSCAF-1)."""
    _check_name(name, "horizon job name")
    columns = as_columns(shape) if shape else None
    proc = procname or f"{name}1"
    _check_name(proc, "procname")
    if len(subscribe_to) != 2:
        raise UqsError(
            "--kind horizon needs --subscribe-to EVENTS,REFERENCE: the table whose rows "
            "are evaluated, then the table they are evaluated against"
        )
    if subscribe_to[0] == subscribe_to[1]:
        raise UqsError("a horizon job needs distinct events and reference tables")
    if publishes:
        raise UqsError("a horizon job publishes its own NAME - drop --outputs")
    if not shape or not columns:
        raise UqsError("--kind horizon needs --schema: the table it publishes")
    if not horizon:
        raise UqsError(
            "--kind horizon needs --horizon, a DURATION (10s) or a q timespan such as "
            f"0D00:00:10, not {horizon!r}"
        )
    horizon = q_timespan(horizon, "--horizon")
    if name in known_tables:
        raise UqsError(f"{name!r} is already a plant table - a horizon job owns its output")
    # The output NAME is .qpipe.job.NAME.NAME: the file's own bindings, and
    # those define installs there - q's list, not a copy of it (MODSCAF-12).
    taken = {**_GENERATED, **{n: f"`{n}`, which define installs" for n in HORIZON_INSTALLED}}
    if name in taken:
        raise UqsError(
            f"horizon job name {name!r} collides with {taken[name]}, which the "
            f"job also defines in .qpipe.job.{name} - one would overwrite the other; "
            "pick another name"
        )
    events, reference = subscribe_to
    missing = [t for t in subscribe_to if t not in source_columns]
    if missing:
        raise UqsError(f"no plant definition to read for {', '.join(missing)}")
    if "sym" not in {c for c, _ in source_columns[reference]}:
        raise UqsError(
            f"{reference} carries no sym, which a horizon job keys its reference on by "
            "default - write this one by hand and declare `by`"
        )
    unsampled = sorted(
        {lit for t in subscribe_to for _, lit in source_columns[t] if not is_known(lit)}
    )
    if unsampled:
        raise UqsError(
            f"a column type has no sample value to scaffold an example with: "
            f"{', '.join(unsampled)} - write this horizon job by hand"
        )
    output = [(c, lit.replace("`g#", "")) for c, lit in columns if c != TIME_COLUMN]
    if not output:
        # The plant stamps `time`, so the horizon job's own output drops it - and an
        # output with nothing left is `([] )`, which the transform registry
        # refuses at load as not an unkeyed table (#1596).
        raise UqsError(
            "--schema must name at least one column besides time: the plant stamps "
            "time itself, so a horizon job publishing time alone has no payload"
        )
    ev = [(c, lit.replace("`g#", "")) for c, lit in source_columns[events]]
    ref = [(c, lit.replace("`g#", "")) for c, lit in source_columns[reference]]
    given = source_nested or {}
    made = dict(shape.nested) if isinstance(shape, Shape) else {}
    rows = f"{sample_row(ev, given.get(events))};{sample_row(ref, given.get(reference))}"
    swa_key, swa_value = start_with_all_field(start_with_all)
    body = f"""/ {name}.q - horizon job. SCAFFOLDED: <one line: what is evaluated, and when>
/ (.qpipe.job.{name}).
/ .
/ Evaluates each `{events}` row {horizon} after it, against `{reference}`;
/ publishes `{name}`. The queue, timer, readiness and eviction are the
/ horizon kind's (src/etl/core/horizon.q): this file is the scoring.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.

\\d .qpipe.job.{name}

/ SCAFFOLDED. What the scoring reads - each table's whole plant schema.
/ Narrow both to the columns `score` uses: a column it never touches still
/ breaks it when upstream changes that column. The transform's inputs keep
/ the tables' names either way: the plant-tables suite checks an input named
/ after a plant table against it, and refuses its columns under another name.
events:{_empty(ev)}
reference:{_empty(ref)}

/ The output. No `time`: the plant stamps it.
{name}:{_empty(output)}

/ SCAFFOLDED. Each event evaluated against the reference, as `{name}` rows.
/ Throws until written.
/ @param events the events whose horizon has passed
/ @param reference the reference rows still held
/ @return {name} rows
score:{{[events;reference]
    '"{name}.score: not implemented";
    }}

\\d .

/ SCAFFOLDED example: one event, one reference row, and the row they become.
.qetl.transform.define[`{name};`inputs`output`fn`examples!(
    `{events}`{reference}!(.qpipe.job.{name}.events;.qpipe.job.{name}.reference);
    .qpipe.job.{name}.{name};
    .qpipe.job.{name}.score;
    enlist `inputs`expected!(
        `{events}`{reference}!({rows});
        {sample_row(output, made)}))];

/ SCAFFOLDED. Optional keys, each off until declared (src/etl/core/horizon.q):
/ event_time (e.g. `source_time), ready_on `reference with legs and lookback,
/ identity, expire_after.
.qetl.job.stream.at_horizons[`{name};`procname`events`reference`transform`outputs`horizon`period{swa_key}`note`ephemeral!(
    `{proc};
    `{events};
    `{reference};
    `{name};
    enlist `{name};
    {horizon};
    0D00:00:01;{swa_value}
    "SCAFFOLDED: say why this exists, and why it does or does not start with the stack";
    "SCAFFOLDED: why losing events still waiting for their horizon on a restart is acceptable")];
"""
    notes = [f"implement .qpipe.job.{name}.score and its example"]
    actions = [
        FileAction(STREAM_DIR / f"{name}.q", body),
        FileAction(
            TABLES_FILE,
            f"\n/ {proc}'s output. SCAFFOLDED: <one line: what a row means>\n"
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
            test_stub(name, ns, f"the {name} horizon job", driver=True),
        ),
    ]
    actions += doc_stub_actions(proc, ANALYTICS)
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
    notes.append(producers_note([events, reference]))
    return ScaffoldPlan(name=name, actions=actions, notes=notes)
