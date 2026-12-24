# Databento market depth

A live market-data feed: an external Python handler publishes raw MBP-10 rows,
and `databento1` folds them into the book shape. Starting, stopping and
inspecting the stack as a whole is in [running the uqf stack](../guides/uqs.md).

![The Databento handler publishes raw MBP-10 rows to stp1; databento1 subscribes, folds them with the same .qetl.transform the ODBC backfill applies, and publishes eq_orderbook](../diagrams/databento.svg)

**Install the bundle first.** Everything on this page - `databento_mbp10`,
`databento1`, `eq_orderbook`, the ODBC source, the backfill
`databento_backfill1`, and the Python handler itself (`databento_feed.py` and
the `databento_streamer.py` it runs) - is the `sidecars/databento` bundle, kept
out of the tree because it is tied to one outside system:

```
uqs job install sidecars/databento --dry-run
uqs job install sidecars/databento --yes
```

Run the second from a separate clone holding an untracked `.uqf-instance` file
(`git clone <repo> <dir> && touch <dir>/.uqf-instance`); the command refuses in
a development checkout.

The handler is installed with the q half, from the same snapshot, into
`src/etl/connectors/databento/`, and runs from there - never from the bundle's
folder, so the streamer and the table it writes columns into by position are
always one version. Until the bundle is installed there is no `databento`
connector: `uqs connector start databento` reports an unknown connector, and
`--databento-dataset` and `--api-key` are unknown options. Editing the bundle's
`databento_feed.py` changes nothing until it is installed again.

`uqs connector start databento`/`stop`/`status` subscribe to
[Databento](https://databento.com) and stream MBP-10 into this stack: the live
counterpart to the ODBC backfill in
[`new-pipeline.md`](../guides/new-pipeline.md), with the same schema and fold.

```
uqs connector start databento                                  # XNAS.ITCH, AAPL/MSFT
uqs connector start databento --databento-dataset XNAS.ITCH --symbols AAPL,TSLA
uqs connector status databento
uqs connector stop databento
```

Needs `$DATABENTO_API_KEY` (Databento's own variable, so an existing export
works). It refuses to start without one rather than failing on its first call.

**Two halves, and the split is the point.** A Python handler holds the
subscription and publishes raw MBP-10 onto `databento_mbp10` - forty per-level
columns, exactly as Databento sends them. `databento1`, an ordinary streaming
job, subscribes to that and republishes `eq_orderbook`, folding the forty
columns into four level-0-first vectors with **the same `.qetl.transform`
transform the backfill uses**. The fold exists once, in q, with its own worked
examples; the Python side decides nothing about what a book is.

**What the handler does translate is the wire format.** A real `MBP10Msg`
carries prices as fixed-point integers (1e-9 units), `ts_event` as nanoseconds
since 1970, `side`/`action` as enums, and no symbol, only an `instrument_id`.
The handler reads prices through the record's own `pretty_*` converters, sends
`ts_event` as an ns timestamp, stores the enums' letters, and names the
instrument from the stream's `SymbolMappingMsg` (the live client's
`symbology_map`). A record whose `instrument_id` has no mapping is refused and
logged to `databento_feed.log`, never published with a null `sym`.

**Equity books also reach `market_data`.** `databento1` maps each folded book
onto the canonical `market_data` table as it publishes `eq_orderbook`: `market`
is `equity`, `clock` is `venue`, `venue` is `XNAS` (the dataset, declared as
`.qpipe.job.eq_orderbook.market_source`) and `source_time` is the book's
`ts_event`, never its receipt `time`. It lives in the bundle because the table
it reads exists only with the bundle, so the core `marketdata1` cannot subscribe
to it; `market_data.from_quote` still passes FX only. Crossed snapshots are
dropped by `market_data`'s own gate before they publish, and the `eq_orderbook`
rows are never withheld by it. The historical backfill writes `eq_orderbook`
only. The equity domain of the markout core is `src/etl/transforms/eq_domain.q`,
and `eq_markout` is the dataset that scores equity fills against these books
([markouts](markouts.md#eq_markout1)).

**An empty level's size is null, and history holds both spellings.** A book
level with no price has a null price and a null size, which is what the live
handler publishes and what the fold now writes for a backfill. Backfilled
partitions written before that hold Databento's padding, `0`, at those levels.
The readers (`order_book_imbalance`, `book_pressure_at_level`, `depth_ratio` and
`imbalance_vol`, built on them) read a trailing run of null sizes as `0`, so old
partitions, new ones and live rows give one answer for a thin book; a null with
a size behind it is still bad data and stays null. A reader that sees sizes and
not prices cannot tell a bad null at the very end of a ladder from an undefined
level, and reads it as `0` too.

A side with no level at all is the exception. An old partition reads it as a
size of `0` (an imbalance of 1 or -1), and a new partition or a live row gives
null. Filter those books out (`null first bid_prices`, or the ask's) before
comparing the measures across old and new dates.

The handler is not a process.csv row, for the same reason cryptorust is not: a q
process cannot hold a Databento subscription, so it gets a pidfile and a
subprocess rather than a `torq.sh` entry. `databento1` *is* a normal row, but
`startwithall=0`: with no handler running nothing publishes the table it
subscribes to, so it starts with the handler (`uqs start databento1`) or not at
all.

```
uqs query "select from eq_orderbook" --port 6052   # rdb1
uqs query "select time, ts_event, sym, price from eq_orderbook" --port 6052
```

Rows carry **both** clocks: `time` is stamped by the tickerplant on receipt,
`ts_event` is Databento's own. Their difference is the feed's latency, and a
feed whose venue clock is wrong is visible.
