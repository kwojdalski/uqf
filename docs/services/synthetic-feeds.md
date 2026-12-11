# Synthetic FX feeds

Processes: `fxfeed1` and `fxorderbookfeed1`.

The two feeds that invent market data for the demo, and how to add another.
Starting, stopping and inspecting the stack as a whole is in [running the uqf
stack](../guides/uqs.md).

![The two feed declarations, both reading the same .qf.demo level, publish quote and fx_orderbook to stp1; the schema file from bootstrap is what lets the unchanged rdb1, wdb1 and hdb store the new table](../diagrams/synthetic-feeds.svg)

## fxfeed1

`src/etl/streaming/fx_feed.q` publishes synthetic top-of-book quotes for
`EURUSD`/`GBPUSD`/`USDJPY`/`AUDUSD`/`EURJPY` (a level wandering around a fixed
spot, shared with every other feed through `.qf.demo.level`; bid and ask one pip
either side of it, so two pips wide) into the `quote` table the vendored `feed1`
writes equity quotes into: `sym` is just a symbol column, so FX pairs and equity
tickers coexist with no schema change. It is the worked example for "how do I
add a process that publishes rows".

**It is a declaration, not a process script.** The job file declares its timer
body and the table it publishes, `.qetl.job.stream.define` records that, and one
generic runner, `scripts/processes/torq_stream.q`, is what TorQ starts; the
procname decides which job runs. The job itself owns three things:

1. build one row per pair as plain vectors (not dicts keyed by pair: a dict
   silently produces a `length` error on insert)
2. hand them to its own `publish`, which the runner wires to the tickerplant -
   the job never calls `.u.upd` or touches discovery itself
3. declare `period` and `on_timer`, which is what makes it a feed rather than a
   subscriber

To add your own, write a job file under `src/etl/streaming/` and register it
with `.qetl.job.stream.define`: the process registry is read from the
declaration, and a new process is given the next free port in
`scripts/processes/process_ports.csv`. `uqs job new` scaffolds it; see [adding a
pipeline](../guides/new-pipeline.md).

## fxorderbookfeed1

`src/etl/streaming/fx_orderbook_feed.q` publishes synthetic depth-aware FX
quotes (3 levels per side, level-0-first vectors) into `fx_orderbook`:
`time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes - the shape
`.qf.util.require_depth_quotes` checks, so its rows go to
`.qf.mkt.cross_book_at` and the other depth functions as they are.

A new table needs no change to `rdb.q`/`wdb.q`/`hdb.q`: the vendored RDB's
default `subscribeto:` `` ` `` means "every table in the schema", and WDB writes
down whatever the RDB has. It needs two things:

1. **Schema** - `uqs.model.plant_schema._generated_schema_content()` appends the
   `fx_orderbook` table definition, written back from what q evaluated
   (`src/etl/generated/plant_schema.json`), to a *copy* of the vendored
   `database.q` (written to `output/uqs/database.q` on every `bootstrap()`, same
   generate-never-edit approach as `process.csv`), and
   `uqs.stack.procs._composed_rows()` repoints `stp1`'s `-schemafile` extras arg
   at that copy instead of the vendored file.
2. **Feed** - the `fx_orderbook_feed` job itself, wired in as a process.csv row
   exactly like `fxfeed1`, running under the shared `torq_stream.q` runner.

```
uqs query \
    "select time,sym,bid_prices,ask_prices from fx_orderbook" --port 6052        # rdb1
uqs query \
    "select ts:time,sym,bid_prices,bid_sizes,ask_prices,ask_sizes from fx_orderbook" --port 6052
```

After an EOD writedown (`exec -- eod`/`wdb1`'s own cycle, or just leaving the
demo running past midnight) `fx_orderbook` rows land in the HDB alongside
`quote`/`trade`, queryable the same way.
