# ETL

An etl subscribes to one or more plant tables, computes something from each
batch, and republishes. Most of this stack is etls: `posbook1` folds fills into
positions, `crypto_markout1` scores execution quality, `arbitrage1` finds
crossed levels in a merged book.

If your rows come from a timer rather than a subscription you want
[feed.md](feed.md); if you are spelling several tables into one shape,
[normalizer.md](normalizer.md) does most of the work for you.

## Command

```bash
uqs job new spreadmon --subscribe-to fx_orderbook \
    --outputs spread_bps --schema "sym:symbol, spread:float"
```

`--subscribe-to` is what makes it an etl rather than a feed. It takes a
comma-separated list --- subscribing to two tables is legal and common
(`crypto_markout1` reads `crypto_trades` and `crypto_book`).

<!-- scaffold-transcript: spreadmon --subscribe-to fx_orderbook --outputs spread_bps --schema "sym:symbol, spread:float" -->
```
scaffold spreadmon:
  create src/etl/streaming/spreadmon.q
  append to src/etl/plant_tables.q
  append to tests/q/test_stack_tables.q
  append to scripts/processes/uqs_catalog.q
  create tests/q/test_spreadmon.q
  append to docs/architecture/stack.md
  append to docs/services/README.md
  note: describe spread_bps: replace its two SCAFFOLDED lines in scripts/processes/uqs_catalog.q - the description, and the .qcat.unbounded reason (or swap that for a querypolicy.csv row) - or, if the desk should not see it, delete both and add the table to .qcat.hidden with the reason
  note: implement .qpipe.job.spreadmon.on_batch, then replace the scaffolded test
  note: describe spreadmon1: replace its SCAFFOLDED card in docs/services/README.md and its SCAFFOLDED comment in docs/architecture/stack.md
  note: add spreadmon1 to a profile: name it in a profile's tuple in python/uqs/src/uqs/model/profiles.py, or exempt it in python/uqs/src/uqs/model/unprofiled.py with the reason (before it is written, --profile NAME or --unprofiled REASON does either) - `uqs profile list` shows the sets and their connection budget
  note: start it with its producers: fxorderbookfeed1
```

That last note is the one to read. `fx_orderbook` has a producer ---
`fxorderbookfeed1` --- and an etl started without it subscribes
**successfully**, heartbeats, reports `up`, and receives nothing. There is no
error and no symptom except an output table that stays empty.

## What you get

```q
\d .

.qpipe.job.spreadmon.publish:.qetl.job.stream.unwired `spreadmon;

.qpipe.job.spreadmon.on_batch:{[t;x]
    '"spreadmon.on_batch: not implemented";
    }

\d .

.qetl.job.stream.define[`spreadmon;`procname`subscribe_to`outputs`on_batch`note!(
    `spreadmon1;
    `fx_orderbook;
    enlist `spread_bps;
    .qpipe.job.spreadmon.on_batch;
    "SCAFFOLDED: say why this exists, and why it does or does not start with the stack")];
```

**`on_batch` takes two arguments**, and the first is the one that catches people
out. `t` is the table name the batch arrived on --- a symbol, not the data ---
so a job subscribing to two tables branches on it:

```q
on_batch:{[t;x]
    $[t=`trades; .qpipe.job.spreadmon.from_trades x;
      t=`quote;  .qpipe.job.spreadmon.from_quote x;
      ()]}
```

`x` is the rows, and **carries a `time` column the plant stamped**: drop it with
`` `time _ x ``, not `` `time _ batch `` with the arguments swapped, which
throws `'type` on every batch while the process stays `up` and consumes nothing.

## One table in, one out: `--transform`

When the job only forwards or reshapes one table, the scaffold can write the
handler too:

```
uqs job new trades_echo --subscribe-to trades --outputs trades_echo \
    --schema-from trades --transform passthrough
uqs job new trades_notional --subscribe-to trades --outputs notional \
    --schema "sym:symbol, notional:float" --transform derive
```

Both write an `on_batch` that accepts only the subscribed table (another one is
an error, never forwarded), drops the plant's `time`, applies a
`.qetl.transform` and publishes the result; an empty batch publishes nothing.
The generated test file covers that routing, the empty batch and what reaches
the published table, plus the `contract_driver`.

The transform - its input and output shapes, its fixture and `derive` - goes in
a file of its own, `src/etl/transforms/<name>.q` (`.qpipe.transform.<name>`),
not in the job's: the tree loads transforms before workers, so a backfill made
with `--twin-of <name>` can apply the same transform.

- `passthrough` publishes the rows unchanged through
  `.qetl.transform.passthrough`, so it is refused unless both tables have the
  same columns and types, `time` aside. Its tests pass as written.
- `derive` declares a `.qetl.transform.define` from the input's shape to the
  output's, with a fixture as its example and an EMPTY expected output, both
  marked `SCAFFOLDED`. The fixture is two rows whose values all differ and none
  is 0 or 1, so a wrong formula cannot match by accident - replace them with
  rows that exercise what `derive` does. The file loads; `derive` throws and the
  example fails `.qetl.transform.verify` until you write it and its expected
  rows.

Only one subscribed and one published table, and no `--period`: a join, a buffer
or a timer is the job's own logic, so `--transform` refuses them, as it refuses
a feed. Without `--transform` you get the custom handler above.

## Rules

**Never call `.u.upd`.** Call `publish`. The runner wires it to the plant, a
test wires it to a recorder, and `check.py etl-layering` fails the build if
anything under `src/` reaches for `.qtorq`.

**Never publish `time`.** The plant stamps its own (invariant 1).

**An empty batch is legal.** Publishing nothing for a tick is normal, and every
aggregate has to survive it --- `0=count data` on the way in is cheaper than a
null propagating into a P&L number.

## Testing it without a stack

The reason `publish` is a stub rather than a direct `.u.upd` call: a test wires
it to a recorder and reads the job's output as data. Use
`.qetl.job.stream.wire`, not an assignment to the namespace's `publish`:

```q
.qetl.job.stream.wire[`spreadmon; {[t;x] `.mytest.published set (t;x); count x}];
.qpipe.job.spreadmon.on_batch[`fx_orderbook; fixture];
.qunit.assertEquals[count last .mytest.published; 3; "one row per quoted pair"];
```

**Wire it before driving the job, unconditionally.** `publish` starts as
`.qetl.job.stream.unwired`, which *throws*, and `on_batch` only reaches it when
a batch produces output. A test that drove the job and happened to produce
nothing passes while leaving `publish` unwired, then fails under another suite's
leftover state. `tests/q/test_cross_arbitrage.q` is the worked example.

## Then

Implement `on_batch`, replace `tests/q/test_spreadmon.q`, and add `spreadmon1`
to a profile --- an etl is usually the **leaf** a profile names, because it is
the output you came for. Adding it as a leaf pulls its producers in
automatically; you never list them.
