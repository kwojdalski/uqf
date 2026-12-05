"""Scaffolding a job's transform: `--transform passthrough` or `--transform derive`.

A bounded worker always has a transform between its source and its dataset;
until #714 the scaffold could only write the passthrough, so every job that
derived anything - a notional, a markout - rewrote it by hand as a
`.qetl.transform.define`. `derive` writes that define instead: the input's
shape, the output's shape, and one example whose expected output is left
empty and marked SCAFFOLDED.

A streaming job (#742) gets the same two modes, and with them the handler the
transform needs: route the one subscribed table, drop the plant's `time`,
apply the transform, publish the result. Only for one table in and one out -
joins, buffering, timers and state are the job's business, and a scaffold that
guessed at them would be wrong more often than right. Without `--transform` a
streaming job keeps the custom-handler scaffold it always had.

WHY THE EXAMPLE IS EMPTY. `.qetl.transform.define` checks an example's SHAPE
when the file loads, and `.qetl.transform.verify` checks its VALUES when the
suite runs. An empty table of the output's shape passes the first and fails
the second for any real derivation of a non-empty fixture - so the tree loads,
and the suite says exactly which transform is unwritten.
"""

from __future__ import annotations

from uqs.paths import UqsError
from uqs.scaffold.columns import TIME_COLUMN, sample_value, type_char

#: The values `--transform` takes.
MODES = ("passthrough", "derive")


def check_mode(mode: str) -> str:
    """`mode`, or an error naming the ones there are."""
    if mode not in MODES:
        raise UqsError(f"--transform must be one of {', '.join(MODES)}, not {mode!r}")
    return mode


def without_time(cols: list[tuple[str, str]]) -> list[tuple[str, str]]:
    """A plant table's columns as a job sees them: the plant stamps `time`."""
    return [(c, lit) for c, lit in cols if c != TIME_COLUMN]


def fixture_row(cols: list[tuple[str, str]]) -> str:
    """One deterministic row of `cols`, as a q table literal."""
    if not cols:
        raise UqsError("a transform's input needs at least one column besides time")
    return "([] " + "; ".join(f"{c}:enlist {sample_value(lit)}" for c, lit in cols) + ")"


#: Two distinct values per column type, by `meta` character, none of them an
#: identity (no 0, no 1): a derive example on one row of 1s cannot tell
#: `price*size` from `price`, `price%size` or a constant (#2891).
_TWO_VALUES = {
    "p": "2026.01.01D00:00:01.000000000 2026.01.01D00:00:02.000000000",
    "s": "`SCAFFOLD_A`SCAFFOLD_B",
    "f": "2.0 3.0",
    "j": "5 7j",
    "i": "5 7i",
    "h": "5 7h",
    "b": "01b",
    "c": '"ab"',
    "d": "2026.01.02 2026.01.03",
    "t": "00:00:02.000 00:00:03.000",
    "n": "0D00:00:02 0D00:00:03",
    " ": "(2 3f;5 7f)",
}


def fixture_rows(cols: list[tuple[str, str]]) -> str:
    """Two rows of `cols` whose every column differs, as a q table literal."""
    if not cols:
        raise UqsError("a transform's input needs at least one column besides time")
    return "([] " + "; ".join(f"{c}:{_TWO_VALUES[type_char(lit)]}" for c, lit in cols) + ")"


# ------------------------------------------------------------------ BACKFILL


def worker_transform(
    mode: str,
    worker: str,
    src: str,
    dataset: str,
    shared: tuple[str, str] | None = None,
    shaped_as: str | None = None,
) -> tuple[str, str, str]:
    """A worker's transform: (q inside its namespace, q after it, transform name).

    `shared` is (stream job, its declared transform) for a twin: the twin then
    applies that transform rather than one of its own, so a refill re-derives
    what the job publishes (#884), and nothing is written for `mode`.

    The input is NAMED after the plant table whose columns it carries: the
    plant-tables suite refuses one that has a plant table's columns under
    another name (#833), so `batch` left a fresh scaffold failing a test about
    a transform its author had not touched (#2915). A passthrough's input is
    the dataset's shape, so it is the dataset's name. A derive's is the
    source's rows: `shaped_as` is the plant table they are shaped as, when the
    caller knows of one, and without one it stays `batch`. The runtime hands a
    one-input transform its batch under whatever name it declares."""
    if shared is not None:
        job, name = shared
        after = f"""/ {job}'s own transform, as it declares it: a refill re-derives what
/ {job} publishes, by construction (#884). The source's fetch must hand over
/ that transform's inputs, under its input names:
/ .qetl.transform.registry[`{name}]`inputs.
"""
        return "", after, name
    if mode == "passthrough":
        # The source's own worker (NAME_backfill on source NAME) names it after
        # the source; any other worker - a second slice or target over a
        # source already declared - after itself, or it would register the
        # name the source's own worker already holds (#2499).
        xf = f"{src}_passthrough" if worker == f"{src}_backfill" else f"{worker}_passthrough"
        after = f"""/ Pass-through until a real transform is needed: the batch is published as
/ fetched. Its shape is {dataset}'s, `time` kept (the fixture carries it), taken
/ from the plant rather than copied from the fixture (#1360); the example is
/ what .qetl.transform checks it against. The input is named after {dataset}
/ because it carries its columns: the plant-tables suite holds it to that name.
.qetl.transform.passthrough[`{xf};`{dataset};.qetl.plant.shape `{dataset};.qpipe.source.{src}.fixture[]];
"""  # noqa: E501
        return "", after, xf
    name = f"{worker}_transform"
    inside = f"""
/ SCAFFOLDED. One fetched batch, as the source delivers it, into rows of
/ {dataset}. Throws until written, so every window fails until it is.
/ @param batch rows of .qpipe.source.{src}'s contract
/ @return rows of {dataset}
derive:{{[batch]
    '"{worker}.derive: not implemented";
    }}
"""
    given = shaped_as or "batch"
    named = (
        f"""/ The input is named after {shaped_as} because the source's rows carry its
/ columns, and the plant-tables suite holds such an input to that name. Once the
/ source returns other columns, call it `batch`.
"""
        if shaped_as
        else ""
    )
    after = f"""/ The transform between source and dataset. Its example's expected output is
/ SCAFFOLDED - an empty {dataset}, which no real derivation of the fixture
/ returns - so .qetl.transform.verify fails it, and the suite with it, until
/ derive is written and the expected rows say what it should return.
{named}.qetl.transform.define[`{name};`inputs`output`fn`examples!(
    (enlist `{given})!enlist 0#.qpipe.source.{src}.fixture[];
    .qetl.plant.shape `{dataset};
    .qpipe.job.{worker}.derive;
    enlist `inputs`expected!(
        (enlist `{given})!enlist .qpipe.source.{src}.fixture[];
        / SCAFFOLDED: the rows derive returns for the fixture above
        0#.qetl.plant.shape `{dataset}))];
"""
    return inside, after, name


# ----------------------------------------------------------------- STREAMING


def check_streaming(
    name: str,
    mode: str,
    subscribe_to: list[str],
    publishes: list[str],
    *,
    poll: bool,
    period: str | None,
) -> None:
    """Refuse a streaming transform the scaffold cannot write honestly."""
    check_mode(mode)
    if poll:
        raise UqsError(
            f"--transform {mode} wires a subscribed table to a published one, and --poll scaffolds "
            "a feed that fetches its own pages - drop one of them"
        )
    if not subscribe_to:
        raise UqsError(
            f"--transform {mode} needs --subscribe-to: a feed subscribes to nothing, so there is "
            "no batch to transform"
        )
    if len(subscribe_to) != 1 or len(publishes) != 1:
        raise UqsError(
            f"--transform {mode} scaffolds one table in and one out, and {name} reads "
            f"{len(subscribe_to)} and publishes {len(publishes)} - joining or splitting tables is "
            "the job's own logic: drop --transform for the custom-handler scaffold"
        )
    if period is not None:
        raise UqsError(
            f"--transform {mode} publishes as each batch arrives; --period adds a timer whose "
            "work the scaffold cannot know - drop --period, or drop --transform for the "
            "custom-handler scaffold"
        )


def check_passthrough_shapes(
    sub: str, pub: str, in_cols: list[tuple[str, str]], out_cols: list[tuple[str, str]]
) -> None:
    """Refuse a passthrough whose input and output differ, saying how."""
    have = [(c, type_char(lit)) for c, lit in in_cols]
    want = [(c, type_char(lit)) for c, lit in out_cols]
    if have == want:
        return
    raise UqsError(
        f"--transform passthrough publishes {sub}'s rows unchanged, but {pub} is not that shape: "
        f"{sub} has {', '.join(f'{c}:{t}' for c, t in have)}; "
        f"{pub} has {', '.join(f'{c}:{t}' for c, t in want)} (time aside). "
        f"Use --transform derive to reshape them"
        + (f", or --schema-from {sub} to define {pub} as a copy" if not want else "")
    )


def streaming_transform(
    name: str, mode: str, sub: str, pub: str, in_cols: list[tuple[str, str]]
) -> tuple[str, str, str]:
    """A transform-mode streaming job's q: (its handler, inside the job's
    namespace; the transform's own file, src/etl/transforms/<name>.q;
    transform name). `in_cols` is `sub`'s columns without `time`.

    The transform has a file of its own because the tree loads transforms,
    then workers, then streaming jobs: defined in the job's file, it was not
    registered yet when a twin's worker, which applies it, was defined - so
    `--twin-of` refused every such job (#3204)."""
    xf = f"{name}_{mode}"
    ns = f".qpipe.transform.{name}"
    derive = (
        f"""
/ SCAFFOLDED. A batch of {sub} rows, shaped as `input`, into rows of {pub},
/ shaped as `output`. Throws until written - and the example below fails
/ .qetl.transform.verify until both this and its expected rows are.
/ @param batch rows of input's shape
/ @return rows of output's shape
derive:{{[batch]
    '"{name}.derive: not implemented";
    }}
"""
        if mode == "derive"
        else ""
    )
    if mode == "derive":
        fixture = f"""/ SCAFFOLDED. Two {sub} rows, every value distinct and none 0 or 1: the
/ transform's example input, and what the generated tests drive the handler
/ with. Replace them with rows that exercise what derive does - the example
/ is the only check of its values.
/ @return a table of input's shape
fixture:{{[] {fixture_rows(in_cols)}}}"""
    else:
        fixture = f"""/ One deterministic {sub} row: the transform's example input, and what the
/ generated tests drive the handler with.
/ @return a one-row table of input's shape
fixture:{{[] {fixture_row(in_cols)}}}"""
    handler = f"""/ Route one batch through {xf} ({ns}). Only {sub} is accepted -
/ another table is refused rather than forwarded - and an empty batch
/ publishes nothing. The plant's `time` is dropped on the way in; .u.upd
/ stamps the published rows' own.
/ @param t the table the batch arrived on
/ @param x the rows, as a table
/ @return nothing
/ @throws error naming the table, when it is not {sub}
on_batch:{{[t;x]
    if[not t=`{sub};
        '"{name}.on_batch: subscribes to `{sub}, not `",string t];
    if[0=count x; :()];
    rows:.qetl.transform.apply[`{xf};(enlist `batch)!enlist (cols {ns}.input)#x];
    if[count rows; .qpipe.job.{name}.publish[`{pub};rows]];
    }}"""
    if mode == "passthrough":
        register = f"""
/ {sub}'s rows, published unchanged. The example is the fixture.
.qetl.transform.passthrough[`{xf};`batch;{ns}.input;{ns}.fixture[]];
"""
    else:
        register = f"""
/ The transform the handler applies. Its example's expected output is
/ SCAFFOLDED - an empty {pub}, which no real derivation of the fixture
/ returns - so .qetl.transform.verify fails it until the rows are written.
.qetl.transform.define[`{xf};`inputs`output`fn`examples!(
    (enlist `batch)!enlist {ns}.input;
    {ns}.output;
    {ns}.derive;
    enlist `inputs`expected!(
        (enlist `batch)!enlist {ns}.fixture[];
        / SCAFFOLDED: the rows derive returns for the fixture above
        {ns}.output))];
"""
    own_file = f"""/ {name}.q - SCAFFOLDED: <one line: what {xf} does> ({ns}).
/ .
/ The transform the {name} streaming job applies.
/ .
/ Its own file, not src/etl/streaming/{name}.q: the tree loads transforms
/ before workers, so a twin's worker (`uqs job new NAME --kind backfill
/ --twin-of {name}`) can apply it too.

\\d {ns}

/ The shapes the handler moves rows between: what {sub} carries and what
/ {pub} takes, both without `time` - the plant stamps its own (invariant 1).
input:.qetl.plant.published `{sub}
output:.qetl.plant.published `{pub}

{fixture}
{derive}
\\d .
{register}"""
    return handler, own_file, xf


def streaming_test(name: str, namespace: str, mode: str, sub: str, pub: str) -> str:
    """The generated tests: routing, the empty batch, and what reaches `pub`.

    For a passthrough every test passes as written. For a derive the two that
    need the transform fail until it - and its example - are written.

    Every definition is written from the root with its whole path (`.{ns}.x`),
    so there is no `\\d` and a helper is called by its full name (#1412).
    """
    ns = f".{namespace}"
    xf = f"{name}_{mode}"
    if mode == "passthrough":
        output_tests = f"""
{ns}.test_fixture_rows_reach_{pub}:{{[t]
    {ns}.wired[];
    .qpipe.job.{name}.on_batch[`{sub};{ns}.batch[]];
    .qunit.assertEquals[{ns}.recorded[;0];enlist `{pub};"one batch, published to {pub}"];
    .qunit.assertEquals[first {ns}.recorded[;1];.qpipe.transform.{name}.fixture[];
        "the rows unchanged, without time"]}};
"""
    else:
        output_tests = f"""
/ SCAFFOLDED until written: fails while derive throws or the example's
/ expected rows are not what it returns.
{ns}.test_the_transform_returns_its_example:{{[t]
    r:select from .qetl.transform.verify `{xf} where not passed;
    .qunit.assertTrue[0=count r;
        "write .qpipe.transform.{name}.derive and its example's expected rows - ",
        $[count r;first r`detail;""]]}};

{ns}.test_derived_rows_reach_{pub}:{{[t]
    {ns}.wired[];
    .qpipe.job.{name}.on_batch[`{sub};{ns}.batch[]];
    want:(first .qetl.transform.def["scaffold";`{xf}]`examples)`expected;
    .qunit.assertEquals[{ns}.recorded[;0];enlist `{pub};"one batch, published to {pub}"];
    .qunit.assertEquals[first {ns}.recorded[;1];want;"the example's expected rows"]}};
"""
    return f"""/ test_{name}.q - the {name} streaming job ({ns}).
/ .
/ Generated with --transform {mode}: the handler routes {sub} through the
/ {xf} transform to {pub}. These tests hold the routing, the empty batch
/ and what is published; replace or extend them as the job grows.
/ .
/ Every definition names its whole path: this file never enters {ns} with
/ \\d, so a helper here is called by its full name too.

/ What the job published, as (table; rows) pairs.
{ns}.recorded:()

/ Point the job's publish at `recorded`, emptied.
{ns}.wired:{{[] `{ns}.recorded set ();
    .qetl.job.stream.wire[`{name};{{[t;x] `{ns}.recorded set {ns}.recorded,enlist (t;x)}}];}}

/ A {sub} batch as the plant delivers it: the fixture, stamped with `time`.
{ns}.batch:{{[] update time:2026.01.01D00:00:00.000000000 from .qpipe.transform.{name}.fixture[]}}

{ns}.test_another_table_is_refused_not_forwarded:{{[t]
    {ns}.wired[];
    .qunit.assertThrows[.qpipe.job.{name}.on_batch[`not_{sub}];{ns}.batch[];
        "*subscribes to `{sub}*";
        "a table the job does not subscribe to is an error, never forwarded"];
    .qunit.assertEquals[count {ns}.recorded;0;"and nothing is published"]}};

{ns}.test_an_empty_batch_publishes_nothing:{{[t]
    {ns}.wired[];
    .qpipe.job.{name}.on_batch[`{sub};0#{ns}.batch[]];
    .qunit.assertEquals[count {ns}.recorded;0;"an empty batch is not an empty publish"]}};
{output_tests}
/ What test_job_output_contracts.q drives {name} with: one {sub} batch, so
/ what it publishes is held to {pub}'s plant table by name, order and type.
{ns}.contract_driver:{{[] .qpipe.job.{name}.on_batch[`{sub};{ns}.batch[]]}}
"""
