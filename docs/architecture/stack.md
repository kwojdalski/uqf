# uqf stack architecture

Diagrams for the running state of the uqf stack (see
[docs/guides/uqs.md](../guides/uqs.md) for how to actually start/stop/query it).
Reflects what `uqs process list` shows today: the vendored 23-process stack plus
uqf's own additions (`fxfeed1`, `fxorderbookfeed1`, `widefeed1`, `cross1`,
`vectorize1`, `tap1`, `fxtradesfeed1`, `posbook1`, `kafka_feed1`, `kafka_flow1`,
`cryptomock1`, `executions1`, `fxordersfeed1`, `fxpositions1`, `marketdata1`,
`superbook1`, `arbitrage1`, `crossarb1`, `crypto_markout1`, `alert_sink1`,
`last_value1`, `exec_bars1`, `crypto_book_1s1`, `order_quality1`, `fxmarkout1`,
`fxmarkoutwide1`, `order_outcomes1`, `book_liquidity_1m1`, `demo_deals_feed1`,
`crypto_trade_markout1`, `reference_price1`, `flow_segment_live1`,
`flow_segment_stats1`, `vol_measure1`, `vol_measure_trades1`,
`exec_benchmark_trades1`, `exec_benchmark_fills1`), and twenty-three bounded
backfill processes (`deals_backfill1`, `events_backfill1`, `upstream_backfill1`,
`duckdb_deals_backfill1`, `hdb_transfer_backfill1`, `hdb_exec_bars_backfill1`,
`hdb_crypto_book_backfill1`, `hdb_order_quality_backfill1`,
`hdb_book_liquidity_1m_backfill1`, `hdb_fx_markouts_backfill1`,
`hdb_fx_markout_wide_backfill1`, `hdb_crypto_markout_backfill1`,
`eq_fills_backfill1`, `hdb_crypto_trade_markout_backfill1`,
`hdb_flow_segment_backfill1`, `hdb_reference_price_backfill1`,
`hdb_flow_segment_stats_backfill1`, `hdb_vol_measure_backfill1`,
`hdb_vol_measure_trades_backfill1`, `hdb_vol_fit_backfill1`,
`hdb_exec_benchmark_trades_backfill1`, `hdb_exec_benchmark_fills_backfill1`,
`hdb_exec_benchmark_fit_backfill1`). Declared is not the same as running here -
see [what starts with the stack](#what-starts-and-why-not-all-of-it).

Five more processes exist only when a sidecar bundle is installed, because each
is tied to one outside system: `databento1` and `databento_backfill1`
(`sidecars/databento`), `crypto_book_decoder1` and
`crypto_market_data_backfill1` (`sidecars/cryptorust`), and `flink_vwap1`
(`sidecars/flink`). They keep their ports (the port lock is append-only), but
`uqs process list` shows them only once `uqs job install sidecars/<name>` has
run, and no profile starts them.

Direct FX arbitrage flows through `marketdata1` (`quote`, `fx_orderbook` and
`crypto_book` into `market_data`), `superbook1` (the FX source books merged into
`superbook`), and `arbitrage1` (gross cross-source price opportunities into
`arbitrage`). `marketdata1` starts with the stack, because `posbook1` values
positions at its mids; `superbook1` and `arbitrage1` are on demand rather than
part of `uqs start` - see the connection budget below. See [the superbook
guide](../services/superbook.md) for source identity, expiry and the query for
currently active opportunities.

`crossarb1` reads the same `superbook` and asks the other arbitrage question:
not "are two sources crossed on one pair" but "is the direct market out of line
with a route through other pairs" - EURJPY against EURUSD x USDJPY, into
`cross_arbitrage`. It is a second CONSUMER of that chain rather than a fifth
link in it, so it can run with or without `arbitrage1`. See [the cross-arbitrage
guide](../services/cross-arbitrage.md).

Each backfill process now NAMES the `.qetl.job.bounded` worker it runs. One
script serves all four and its `-worker` flag picks which at runtime, so until
that field existed nothing statically joined a process to its worker --- and two
workers (`eq_orderbook_backfill`, `upstream_trades_backfill`) sat fully declared
with no process able to start them. `verify_pipeline_edges` now refuses a worker
with no process, a process with no worker, and a process naming a worker that
does not exist.

**The backfills are on the topology diagram but have no edge to the tickerplant,
and that is the point.** They were left off entirely at first, on the reasoning
that a backfill neither publishes to the tickerplant nor subscribes --- it reads
an external source and writes its target table directly --- so drawing one would
put an edge where there is none. True, but their absence read as an omission
rather than as a fact: a reader counting processes found eleven in
`uqs process list` and nine in the picture. They now sit in their own band, with
no edge and with the reason written on the box.

They are declared processes so that **starting one wires it to discovery**: TorQ
registers a declared process at startup, so a running backfill is visible in
`.servers.SERVERS` and can be found by proctype `backfill`. Before that they
were spawned ad hoc and were invisible to the fleet. `startwithall=0` on both ---
a backfill is a bounded job triggered with a window range (by Airflow, which
owns scheduling), not part of the stack `uqs start` brings up.

For the authoritative per-process table - ports, scripts, the table each owns,
and its subscribe/publish edges - see [processes.md](../reference/processes.md),
which is **generated** from the pipeline registry rather than written by hand.
The diagrams below are authored, because choosing what to show is a judgement;
their process *names* are checked against the registry by
`test_generated_docs.test_the_prose_architecture_doc_is_consistent_with_the_registry`,
which is how `tap1`'s absence from this paragraph was found.

## Process topology

Who connects to whom over IPC. Solid arrows are `.u.upd` publishes or
`.sub.subscribe` subscriptions (real data flow); dashed arrows are
discovery/registration only.

<!-- Source: docs/diagrams/stack-topology.d2. Rendered by
     `scripts/generate/derive.py diagrams`, which CI runs with --check.
     Do not edit the .svg. -->

![Who connects to whom in the running stack: the uqf streaming jobs, the one runner they share, the tickerplant, and storage](../diagrams/stack-topology.svg)

Two different connection patterns coexist, deliberately - **and since #204 no
job performs either one itself**. A streaming job declares `subscribe_to` and
`outputs`; `.qtorq` opens whichever handle that implies, and
`scripts/processes/torq_stream.q` wires the job's `publish` to it. The patterns
are still worth knowing, because they are why some processes need a credential
and some do not:

- **Publish only** (`fxfeed1`/`fxorderbookfeed1`/`widefeed1`/`fxtradesfeed1`,
  and the vendored `feed1`) needs no credential: `.qtorq.feed_handle` finds the
  tickerplant with
  `.servers.gethandlebytype[\`segmentedtickerplant;\`any\]` and that is a self-managed handle, no `.servers.startup\[\]\`.
- **Subscribing** (`cross1`/`vectorize1`/`posbook1`) needs a real
  `.servers`-managed, access-listed handle - `.qtorq.subscribe_etl` runs
  `.servers.startup[]` against `accesslist.txt`. They borrow the
  already-credentialed `metrics` proctype rather than adding a password file to
  the vendored tree (see `model/pipeline.py`'s `_ETL_ACCESS_LIST`).

A job that both subscribes and republishes - `vectorize1`, `posbook1` - needs
both, and gets both from the same runner. That used to be something each script
arranged for itself, which is what made the eight of them near-copies.

`databento1` (the `sidecars/databento` bundle's) is the newest subscriber and
the only one whose input comes from outside q entirely: an external Python
handler (the bundle's `databento_feed.py`, installed with it) holds a live
Databento subscription and publishes raw MBP-10 onto `databento_mbp10`, and
`databento1` folds it into `eq_orderbook` with the same `.qetl.transform`
transform the ODBC backfill applies. The handler is not a process here, for the
reason cryptorust is not: a q process cannot hold that subscription, so it is
started by `uqs connector start databento` rather than by `torq.sh`.

`kafka_flow1` is the second subscriber fed from outside its own process, and it
exists to answer a question `databento1` never has to. Its input comes from a
Kafka consumer holding a subscription - today the Python one
(`external/kafka_streamer.py`); a q feed on KX's `kfk` interface replaces the
need for it under #1481 - and a Kafka topic is the same kind of object as the
tickerplant log it feeds: an ordered, replayable record of what happened.
Joining the two means choosing where the offset commit sits relative to
`.u.upd`. Committing first loses a record undetectably if the consumer dies in
the gap; committing after replays it. The consumer commits after, so every
failure is a duplicate rather than a hole, and `kafka_flow1` removes the
duplicates by comparing each record's `(topic;partition;offset)` against a
per-partition high-water mark. That is why those three coordinates are columns
on `kafka_message` and survive onto `client_flow`: the plant is what has to
outlive a redelivery. Neither half is correct alone. (This page used to say a q
process cannot hold a Kafka subscription. It can: KX's `kfk` interface wraps
`librdkafka`. The consumer is outside the tickerplant either way.)

The crypto half of the stack has the same shape, with one difference in who
publishes the raw rows. `crypto_book` and `crypto_trades` are declared for
cryptorust's two kdb recorders, which are Rust binaries connected to live
venues. `cryptomock1` stands in for both when cryptorust is not running: it
walks a simulated market per (venue, sym), publishes the ladder onto
`crypto_book`, and fills the maker's own touch using cryptorust's fill model,
publishing each fill onto `crypto_trades` in the recorder's exact wire shape. It
is `startwithall:0` and started **instead of** cryptorust's recorders, never
beside them - two publishers onto one table would interleave invented rows with
real ones. Neither it nor anything downstream reads `crypto_sim_fills`; those
are the paper strategy's own fills and are not a position.

`crypto_markout1` marks those real fills out: it subscribes to the canonical
`executions` and `market_data` (below), and scores each crypto fill at 1s and
10s in basis points against the best mid across venues, skipping any venue whose
book is more than five seconds old, into `crypto_markout`. It is the crypto
counterpart of `fxmarkout1`. It does not start with the stack:
`uqs start --profile crypto` starts it with `cryptomock1` and the two
normalizers it reads through (the FX sources those normalizers also map stay
unfed, `PROFILE_UNFED_INPUTS`). A fill is on the venue's clock when cryptorust's
recorder sends the venue's fill time as `crypto_trades.source_time`, and on the
plant's receipt clock when it does not. `hdb_crypto_markout_backfill1` is its
bounded twin: it scores a window of the HDB's `executions` and `market_data`
with the same transform and writes the same table, replacing what the live job
wrote for the window, so the fills `crypto_markout1` never saw are marked out
too.

`crypto_trade_markout1` marks out the MARKET's flow rather than ours (#3013):
the public trades cryptorust's recorder publishes into `crypto_public_trades`
when `uqs connector start crypto --trades-table crypto_public_trades` turns that
on (`cryptomock1` prints some too), scored with the same spec, core and domain
as `crypto_markout1` - every horizon, against the best mid across venues - with
the aggressor as the side and no fee, into its own `crypto_trade_markout`. A
trade whose aggressor the venue did not report (side 0) gets rows with status
`unknown_side` and no figure, never a guessed sign. Nothing here reaches
`executions` or `crypto_markout`, which are our own fills.
`hdb_crypto_trade_markout_backfill1` is its bounded twin over the HDB. It joins
the `crypto` profile. `hdb_flow_segment_backfill1` reads those markouts back
from the HDB and segments the flow (#3014): for each window it fits the
segmentation's model on the markouts before the window only, assigns each of the
window's trades to a segment, and writes one row per trade into `flow_segment`.
`flow_segment_live1` is its live half (#3045): it subscribes to
`crypto_trade_markout`, assigns each public trade a segment as its markouts
arrive - from the newest model that has been stored, over the horizons that have
come in - and publishes `flow_segment_live` when a trade's segment is first
known, when it changes, and when its curve completes. On demand, in no profile;
the `crypto` runtime has it. `flow_segment_stats1` (#3061) rolls its complete
rows into `flow_segment_stats`, five-minute bars of each segment's share by
model, venue and sym, and `hdb_flow_segment_stats_backfill1` is its bounded twin
over the HDB's `flow_segment`. Both on demand, in no profile.

`exec_benchmark_trades1` and `exec_benchmark_fills1` publish `exec_benchmark`
(#3067): every benchmark of the registry `.qf.exec.bench_measures` that reads
only the books - mid at the trade, spread capture, best venue, consolidated mid
and the reversion - one row per trade and benchmark, judged once the books have
reached the trade's longest horizon. The first judges the public prints in
`crypto_public_trades`, the second our own fills in `executions`, both against
`market_data`, told apart by `feed`. `hdb_exec_benchmark_trades_backfill1` and
`hdb_exec_benchmark_fills_backfill1` are their bounded twins over the HDB (the
fills' twin also judges the fill- and parent-level benchmarks where the HDB
holds the orders), and `hdb_exec_benchmark_fit_backfill1` fits the pre-trade
cost model daily for the fills to be judged by. All on demand, in no profile.
`vol_measure1` and `vol_measure_trades1` publish `vol_measure` (#3064): every
volatility measure of the registry `.qf.mkt.vol_measures`, over the last 30
seconds, 5 minutes and hour, one row per measure - the first from the books in
`market_data`, the second from `crypto_public_trades`, told apart by `feed`.
`hdb_vol_measure_backfill1` and `hdb_vol_measure_trades_backfill1` are their
bounded twins over the HDB, and `hdb_vol_fit_backfill1` fits the models (GARCH,
GJR, HAR, Kalman, Hawkes) daily for the live jobs to use. All on demand, in no
profile.

`reference_price1` publishes `reference_price` (#3009): for every definition
declared with `.qetl.refprice.define`, one row per instant its time-regime rules
produce a price for, computed from `market_data` alone and independent of any
markout. It is on demand and in no profile. `hdb_reference_price_backfill1` is
its bounded twin: it runs the same core over the HDB's mapped `market_data` and
writes the same table under the same key, so it fills the instants the live job
was down for and recomputes a changed definition's history. See [defining a
reference price](../guides/reference-prices.md).

`eq_markout1` is the equity counterpart (#1981), over the same two canonical
tables: it scores the fills of the equity venues (`XNAS`) at 5s, 30s and 1min in
basis points against the mid of the venue's book into `eq_markout`, with the
sessions and halts of `eq_domain` deciding which horizons are priced - a horizon
that crosses or lands on the close is `unavailable`, not an overnight gap. It is
on demand and in no profile: its books come from the Databento bundle's
`databento1` and its fills from a live feed a site wires in, which this tree
does not ship (`eq_fills_backfill1` lands a drop in the HDB).
`hdb_eq_markout_backfill1` is its bounded twin and, until such a feed exists,
the job that does the work: it scores the HDB's equity `executions` against its
`market_data` with the same transform.

`executions1` and `marketdata1` are **normalizers** - a job kind of their own
(`.qetl.job.stream.normalizer`, `src/etl/core/normalizer.q`). A normalizer
subscribes to several tables that carry the same fact in different shapes and
publishes one canonical table, with one declared `.qetl.transform` transform per
source; `define` refuses a mapping whose output drifts from the canonical
schema. `executions1` maps `trades` and `crypto_trades` onto `executions`;
`marketdata1` maps `quote`, `fx_orderbook` and `crypto_book` onto `market_data`.
`posbook1` reads those two and nothing else, marking each fill to the mid as of
its own time, so one position book carries FX and crypto from one subscription
each, and a new market is a mapping in a normalizer rather than a branch in the
position job. (Note `executions`, not `fills`: `fills` is a q builtin, and a
table by that name would shadow the verb in every process holding it.)

`fxordersfeed1` and `fxpositions1` are the FX positions service: synthetic order
flow in, through `executions1` as fills, net exposure by (sym, book, product)
out, with limit breaches throttled so a standing breach does not republish every
tick. They are worth a note because they are the one pair that runs **two**
ways. `torq_stream.q` starts them here like any other streaming job;
`run_stream.q` starts the same job files, with `executions` between them, on
stock kdb+ against `.qetl.tick`, with `lib/torq` never loaded. That is the
publish seam working as intended - a job is TorQ-free code and the runner
decides the transport - and being runnable without TorQ was never a reason not
to be startable with it.

`tap1` is the one process still running its own script
(`scripts/processes/torq_tap.q`): it chooses its tables at runtime rather than
declaring them, which is exactly what a `.qetl.job.stream` declaration cannot
express.

### What starts, and why not all of it

`uqs start` does not start every process it knows about, and that is deliberate.
A q process running on the community licence in `~/.kx/kc.lic` accepts
**sixteen** concurrent inbound connections and resets the seventeenth. Every
streaming job is its own process holding one handle to `stp1`, so the plant is
the scarce resource in this topology, and the sixteen slots are spent before the
process list runs out.

The failure is silent, which is the part worth knowing. `stp1` does not log the
refusal, the shut-out process retries forever inside `torq_stream.q`'s
initialisation, and because `uqs status` is a PID check it reports that process
as `up`. Nothing anywhere says the stack is short. What you get instead is a
topology decided by start order - whichever sixteen processes won the race that
boot - which changes every time. It was found the hard way when `fxpositions1`
and `executions1` came up "up" and never subscribed to anything (#285).

So the budget is declared rather than discovered. `LICENCE_CONNECTION_LIMIT` and
`INBOUND_RESERVE` in `model/pipeline_edges.py` hold the cap and the slots kept
back for ad-hoc handles (`uqs query`, `uqs schema`, the frontend's health view
each take one while they run), and `verify_pipeline_edges` counts the
`startwithall=1` plant clients against them. Adding a process that would push
the default start over the cap now fails in CI, naming every client, rather than
quietly costing someone else their slot.

Declaring a job and running it are separate decisions. These stay declared, keep
their schema row and their place in the DAG, and are one command away:

  | process                                   | why it is not in the default start                                                                                                                                                           |
  | ---                                       | ---                                                                                                                                                                                          |
  | `cross1`                                  | a leaf: it subscribes to `fx_orderbook` and publishes no table, so nothing stalls while it is stopped                                                                                        |
  | `widefeed1`, `vectorize1`                 | a closed pair - the only producer of `wide_orderbook` and its only consumer - so they start and stop together                                                                                |
  | `kafka_feed1`                             | consumes a Kafka topic with the native `kfk` library, so it needs `UQF_KFK_HOME` and a broker; on demand, and one per consumer group alongside the Python consumer                           |
  | `kafka_flow1`                             | subscribes to `kafka_message`, which only a Kafka consumer (`uqs connector start kafka`) publishes, so on a default start it consumes nothing                                                |
  | `feed1`                                   | the starter pack's random demo feed; `fxfeed1` already publishes `quote` from the FX curve, and running both interleaved two producers into one table                                        |
  | `superbook1`, `arbitrage1`                | the direct-arbitrage chain off `market_data`: `superbook` is read only by `arbitrage1` and `crossarb1`, and their outputs by nothing, so the chain moves together                            |
  | `crossarb1`                               | the synthetic-versus-direct detector, a second consumer of that chain, so it runs with it                                                                                                    |
  | `cryptomock1`, `tap1`, the four backfills | on-demand for their own reasons - see the notes in [`processes.md`](../reference/processes.md)                                                                                               |

To run them, start a profile - a named set that pulls in what it reads - rather
than adding processes to the default start:
[`guides/runtimes-and-profiles.md`](../guides/runtimes-and-profiles.md#profiles)
lists them, and refuses one the licence cannot hold. Each process above has its
upstream producer either in the default set or shed alongside it, so starting
one is enough - that property is held by a test, not by habit.

## Data pipeline: table by table

What each process actually reads and writes, and where the two uqf ETL processes
diverge - one publishes its output back onto the tickerplant (a real, persisted
table), the other keeps it private to the process.

<!-- Source: docs/diagrams/stack-dataflow.d2. -->

![Which process writes which table, and which of those tables is persisted rather than private to its process](../diagrams/stack-dataflow.svg)

`posbook1` runs uqf's actual eFX business logic (position/PnL, not just
market-data reshaping) against live data. Its `.qpipe.job.posbook.book` (a
private, in-process `.qf.port`-shaped keyed table, same "wrap a pure function
with local mutable state" pattern `cross1`'s `.qpipe.job.cross.fx_orderbook`
mirror uses) accumulates fills via `.qf.port.apply_fill`, marked to the mid as
of each fill's own `source_time` (`.qf.mkt.lookup` over an event-time history,
so a book stamped after a fill never marks it); `position` is a snapshot
republished per fill. A markout can't score a fill the instant it arrives -
`.qf.exec.markout_at_horizons` needs a reference quote at trade_time+horizon,
which by definition hasn't happened yet - so `crypto_markout1` buffers fills and
books in `.qpipe.job.crypto_markout.pending`/`.qpipe.job.crypto_markout.history`
and scores+drains them on a 1s repeating timer once each fill is old enough that
its furthest horizon's book should already exist. That waiting is a job kind of
its own, `.qetl.job.stream.at_horizons` (`src/etl/core/horizon.q`), shared with
the FX markout jobs: it also bounds the reference history to what a waiting fill
can still use. Unlike `cross_quotes`, `position` is a real, persisted table
(round-trips through `rdb1`/`wdb1`/`hdb`, same as `mkt_orderbook`), since this
history is worth keeping.

`exec_bars1` turns `executions` into one-minute bars (`exec_bar`: open, high,
low, close, vwap, volume per sym), a **bars job** (`.qetl.job.stream.at_bars`,
`src/etl/core/bars.q`): it closes a minute 5 seconds after it ends, so a late
fill still amends it, closes the day's last minutes at end of day, and rebuilds
its open minutes from the log on restart. `hdb_exec_bars_backfill1` rebuilds
bars from the HDB's `executions` with the same aggregation, under the key
`sym, bar_start`.

`order_quality1` keeps order outcomes over the last minute, five minutes and
hour (`order_quality`: requests, fills, rejects and their ratios per book), read
from the order-outcome contract (`order_outcomes`, which `order_outcomes1`
publishes: each order source is one declared mapping onto it), a **rolling job**
(`.qetl.job.stream.at_rolling`, `src/etl/core/rolling.q`). Where a bar is one
interval published once, this re-evaluates sliding windows `(as_of-N, as_of]`
every five seconds; a late order amends the next publication, the windows roll
across midnight, and a restart replays `order_outcomes` and its own output to
publish what an uninterrupted job would have. `hdb_order_quality_backfill1`
recomputes the same series from the HDB's `orders`, through the same adapter and
statistic. `crypto_book_1s1` is a second bars job, this time a snapshot rather
than an aggregate: it turns `crypto_book` into `crypto_book_1s`, the last book
state per `venue, sym` per second, cut on the venue's `source_time` (not the
plant's `time`). It closes a second half a second after it ends, and a second
with no update has no row - nothing is forward-filled.
`hdb_crypto_book_backfill1` rebuilds the snapshots from the HDB's `crypto_book`
with the same pick, under the key `venue, sym, bar_start`. It is in the `crypto`
profile.

`crypto_markout1`'s buffers live in its process, so a fill it never saw goes
unscored: it was down, restarting, or the fill came before it. Its bounded twin,
`hdb_crypto_markout_backfill1`, scores those fills from the HDB, as
`hdb_fx_markouts_backfill1` does the FX markouts. See
[markouts](../services/markouts.md).

`cross_quotes` is drawn dashed because it never becomes a real database table -
it's `.qpipe.job.cross.crosses`, a plain in-memory table inside `cross1`'s own
process, queryable only by connecting to `cross1` directly
(`uqs query "select from cross_quotes" --port 6075`). `mkt_orderbook` is a full
round trip instead: `vectorize1` folds `wide_orderbook` and republishes onto
`stp1`, so it flows through `rdb1`/`wdb1`/`hdb` exactly like any vendored table
and survives past `vectorize1` restarting.

### A published table is a defined table

`.u.upd` onto a table the tickerplant does not define discards the rows and says
nothing - no throw at the publisher, no line in the plant's log, no row
downstream. It is the quietest failure in the stack, and it is not theoretical:
`fxpositions1` published a correct sixteen-row book every five seconds onto
`fx_position` and `fx_limit_breach` for as long as it had been running, and
neither table existed (#287). Both had been defined in `src/etl/plant_tables.q`
the whole time - the registry simply never asked for them, because `database.q`
was generated from each pipeline's `schema` field and `fxpositions1` publishes
two tables and owns neither.

The rule now holds from both ends:

- **At declaration.** `database.q` is generated from what each pipeline says it
  *publishes*, so a table a pipeline sends rows to is a table `stp1` is told
  about, and there is no second field to forget.
  `plant_schema.undefined_published_tables` reports any that slip through, and
  the Python suite fails on a non-empty answer.
- **At startup.** `.qtorq.assert_publishable` asks the plant for `tables[]`
  before wiring a job's publish seam, and refuses to start when a declared table
  is absent - naming every missing one, so a single restart fixes them all.

Adding a table is therefore two edits and no third: define it in
`plant_tables.q`, and name it in the publishing pipeline's `outputs`.

## Config generation

Every process/table addition here (`fxfeed1` onwards) follows the same rule:
read the vendored file fresh, generate an extended copy, point the real process
at the copy - the vendored `lib/torq-finance-starter-pack/appconfig/process.csv`
and `database.q` are never written to.

<!-- Source: docs/diagrams/config-generation.d2. -->

![The vendored process.csv and database.q read fresh on every command, extended, and written to generated copies the stack actually runs on](../diagrams/config-generation.svg)

`bootstrap()` (`python/uqs/src/uqs/stack/runtime.py`) regenerates both files on
every command - `start`, `stop`, `status`, everything - so nothing here is a
one-time setup step; the generated files are always a fresh function of the
vendored tree plus whatever's in the three small, git-tracked extension files.
