# Crypto books and fills

cryptorust's kdb recorders publish real venue books and fills onto this stack's
tickerplant; `cryptomock1` stands in for them. Starting, stopping and inspecting
the stack as a whole is in [running the uqf stack](../guides/uqs.md).

![The two cryptorust recorders: the market-data recorder publishes venue books into crypto_book, and the fills recorder polls a running cryptorust OMS and publishes crypto_sim_fills and crypto_trades, all onto stp1; cryptomock1 invents the same tables in their place](../diagrams/crypto-recorder.svg)

## Market-data recorder

`uqs connector start crypto`/`stop`/`status` (a nested command group, not flat
`crypto-*` commands - these don't drive `torq.sh`/`process.csv` at all, a
distinct enough concern to read as its own namespace) are a proof of concept
that this demo's kdb+ infra isn't TorQ/q-specific: anything that can speak kdb+
IPC can publish onto the same tickerplant alongside the q feeds ([synthetic
feeds](synthetic-feeds.md)), including a process written in an entirely
different language, in a completely separate project. Specifically, they build
and launch a sibling checkout of
[cryptorust](https://github.com/kwojdalski/cryptorust) (a Rust crypto trading
system - see `~/github_projects/cryptorust`) - its own
`kdb-market-data-recorder` binary (`src/bin/kdb_market_data_recorder.rs` there)
connects live venue order books (Binance, Bybit, ...) straight to this demo's
`stp1` over raw IPC (via the [`kxkdb`](https://github.com/KxSystems/kxkdb)
crate) and calls `.u.upd` directly - the exact same wire protocol the q feeds
use, just from Rust instead of q - with its own reconnect-on-drop loop, so a
`stp1` restart doesn't take it down permanently.

```
uqs connector start crypto                    # binance_spot, BTC-USDT/ETH-USDT by default
uqs connector start crypto --venues binance_spot,bybit_spot --symbols BTC-USDT
uqs connector status crypto
uqs connector stop crypto
```

Rows land in `crypto_book` (`time`/`venue`/`sym`/`bid_prices`/`bid_sizes`/
`ask_prices`/`ask_sizes` - see its definition in `src/etl/plant_tables.q`),
flowing through `rdb1`/`wdb1`/`hdb` exactly like `quote`/`trade`/`fx_orderbook`/
`wide_orderbook`:

```
uqs query "select from crypto_book" --port <rdb1's port>
```

`--book-depth N` sets the levels per side the recorder publishes (the
`book_depth` key of its `kdb_market_data_recorder` section). `connector start`
waits a couple of seconds and refuses to report a start when the recorder has
already exited, or its log shows it refused the configuration, naming the log.

### Which time answers which question

A `crypto_book` partition is stored sorted by `sym`, `venue`, `time` with `p#`
on `sym` (declared in `src/etl/plant_tables.q`), so each (sym, venue) is one
contiguous run.

  | column        | whose clock                | use it for                                                                                           | null?                                                                                                     |
  | ---           | ---                        | ---                                                                                                  | ---                                                                                                       |
  | `time`        | this stack's receipt stamp | what our system could see at an instant; the as-of column of the sort, so the run is ascending by it | never                                                                                                     |
  | `source_time` | the venue's own stamp      | what the market was at an instant                                                                    | yes for Binance, whose depth stream carries no venue stamp (cryptorust does not substitute a local clock) |

Binance books therefore only take part in plant-`time` references. Whether
`source_time` also ascends within each run is a property of the feed, measured
rather than assumed: `uqs data check` reports, per partition, the neighbouring
pairs of one (sym, venue) it judged, how many went backwards, and how many it
skipped for a null `source_time` (`source_time_order` in `--json`; sampled, no
column copied). It is a report, not a failure. A partition written before the
declaration is listed as unsorted, and `uqs data check --apply` rewrites it.

### Public trades

The same recorder can also publish every public trade the venues print - the
market's own flow, not our fills - onto `crypto_public_trades` (#3013). It is
off unless asked for:

```
uqs connector start crypto --trades-table crypto_public_trades
```

`--trades-table` writes cryptorust's `kdb_market_data_recorder.trades_table` key
into the generated config, and the recorder then publishes each trade, batched
per `interval_ms`, as
`.u.upd[crypto_public_trades;(source_time;venue;sym;side;price;size;trade_id)]`
without `time`, which the tickerplant stamps:

  | column          | type        | what it holds                                                                                            |
  | --------------- | ----------- | -------------------------------------------------------------------------------------------------------- |
  | `source_time`   | timestamp   | the venue's own time of the trade; null when the venue gave none, never the local clock                  |
  | `venue`, `sym`  | symbol      | as for `crypto_book`                                                                                     |
  | `side`          | long        | the aggressor: +1 a buy lifted the offer, -1 a sell hit the bid, 0 the venue does not say                |
  | `price`, `size` | float       | the trade's price and base-currency size                                                                 |
  | `trade_id`      | string      | the venue's own id, a char vector and never a symbol (an id that never repeats would grow the sym file)  |

A side the venue did not report is `0`, never defaulted to a direction. The
table must be one the plant defines - `connector start` refuses a name it does
not find in `src/etl/plant_tables.q`. Public trades are scored by
`crypto_trade_markout1` ([markouts](markouts.md)), at every horizon, into
`crypto_trade_markout`; `cryptomock1` prints some of its own so the stack runs
without cryptorust.

Capturing live data: start the stack with the `crypto` profile's tables but not
the mock (`uqs start`, then `uqs start crypto_trade_markout1` - never together
with `cryptomock1`, which publishes onto the same tables), then
`uqs connector start crypto --trades-table crypto_public_trades`.

Requires a `~/github_projects/cryptorust` checkout (override the path via
`$CRYPTORUST_ROOT`) with a Rust toolchain on `PATH` - `connector start crypto`
runs `cargo build` itself the first time, which can take a while. It presents
the tickerplant credential every connector shares to `stp1`'s access list - the
variable `--tp-credential-env NAME` names, else `UQF_TP_CREDENTIAL`, else the
starter pack's labelled demo login ([connector
configuration](../reference/environment.md#connector-configuration)) - so there
is no separate cryptorust-side credential to set up. The generated
`crypto_recorder_config.yaml` holds it, and is written owner-only (0600); the
fills recorder gets its own, `crypto_fills_recorder_config.yaml`, passed as
`--config` rather than putting the credential on its command line.

The q side of what is specific to cryptorust - its recorded DuckDB capture
(`crypto_market_data_backfill1`) and its Kafka book snapshots
(`crypto_book_decoder1`) - is the `sidecars/cryptorust` bundle. The books and
fills above need none of it: `crypto_book`, `crypto_public_trades`,
`crypto_trades` and `crypto_sim_fills` are the tree's, whoever publishes them.

The same books can also come over Kafka: [streaming cryptorust's order
books](../guides/cryptorust-kafka-books.md).

### Bounded workers on the recorded HDB

The crypto runtime (`uqs --runtime crypto`) also has the on-demand bounded
workers that read only what this stack recorded into its HDB:
`hdb_crypto_trade_markout_backfill` (public-trade markouts recomputed from
`crypto_public_trades` and `market_data`, needed only when the markout spec
changes), the crypto book and markout twins, and `hdb_flow_segment_backfill`
(flow segmentation, [guide](../guides/flow-segmentation.md)). There is no
historical source: run one with
`uqs --runtime crypto job backfill <worker> --from .. --to ..`. They are never
started with the stack and hold no plant connection.

The runtime also has `flow_segment_live1`, the live half of flow segmentation:
on demand like them, but a plant subscriber, so it counts against the connection
budget while it runs (`uqs --runtime crypto start flow_segment_live1`, alongside
`crypto_trade_markout1`).

## Fills recorder

`uqs connector start|stop|restart|status|logs crypto-fills` is a separate proof
of concept, alongside the book recorder above: cryptorust's own
`kdb-fills-recorder` binary (`src/bin/kdb_fills_recorder.rs`) polls an
*already-running* cryptorust service's OMS over its own IPC unix socket (default
`/tmp/beacon.sock`) and republishes new fills onto this demo's `stp1`, the
bridge role the `posbook` and `crypto_markout` streaming jobs play inside this
repo's own uqf stack - except this one bridges two entirely different IPC
protocols (cryptorust's JSON-RPC and kdb+'s wire protocol) rather than two kdb+
processes. It polls two independent methods each tick, into two separate tables:

- **`get_recent_fills` -> `crypto_sim_fills`** - the market-making bot's
  *simulated* (paper) fill model: a probabilistic fill simulation run against
  live market data, not a confirmed order that actually executed on an exchange.
  Traced precisely in that binary's own doc header.
- **`get_recent_real_fills` -> `crypto_trades`** - real, confirmed exchange
  fills (cryptorust's `services::trading::execution::Fill`, with
  `venue`/`symbol`/`exchange_fill_id`/`fee`), fed from `Oms:: subscribe_fills()`
  on the cryptorust side. This method didn't exist until it was added
  specifically to close this gap - see `connectors/ipc/ipc.rs`'s real-fill
  listener task and `connectors/ipc/cycle.rs`'s handler on the cryptorust side.

Both are empty/unavailable whenever the polled service has no OMS attached or no
fills have happened yet - not an error, just nothing to publish that tick.

Unlike `connector start crypto`, this doesn't launch its own exchange connectors -
it needs a cryptorust service already running (e.g. `helm start beacon` inside
the cryptorust checkout), with its OMS/trading cycle active before either method
returns anything.

```
uqs connector start crypto-fills                       # polls /tmp/beacon.sock, tags sim rows BTC-USDT
uqs connector start crypto-fills --oms-socket-path /tmp/beacon.sock --symbol ETH-USDT
uqs connector status crypto-fills
uqs connector stop crypto-fills
```

Rows land in `crypto_sim_fills` (`time`/`sym`/`side`/`trade_price`/`size`/
`realized_delta_pnl` - see its definition in `src/etl/plant_tables.q`) and
`crypto_trades` (`time`/`source_time`/`sym`/`venue`/`side`/`trade_price`/`size`/
`fee`/`fee_currency`/`exchange_fill_id` - defined in `src/etl/plant_tables.q`).
`time` is the tickerplant's receipt stamp; `source_time` is the venue's own time
for the fill, which the recorder sends right after it (the exchange's trade
time, `Fill.timestamp_ms`; cryptorust#1062). It is null for a row recorded
before the column existed or by a recorder that predates it, and the markout
path then scores the fill on the plant's receipt clock instead (see [Execution
quality](markouts.md#crypto_markout1)). The recorder and the plant must be
upgraded together: the tickerplant takes rows by position, so an older recorder
publishing one column short is refused rather than misaligned:

```
uqs query "select from crypto_sim_fills" --port <rdb1's port>
uqs query "select from crypto_trades" --port <rdb1's port>
```

`exchange_fill_id` is a **string** column (#3010), not a symbol: a fill id never
repeats, so as a symbol it would append an entry to the HDB's sym file per fill
and grow every process for ever. The recorder must send it as a char vector per
row (kdb+ type 10 inside a general list), not as a symbol atom: a row that
carries a symbol there is refused by the plant's insert. Partitions written
before keep their symbol column until `uqs data check --apply` rewrites it as
strings (the sym file's entries stay).
