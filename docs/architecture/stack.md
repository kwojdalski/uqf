# uqf stack architecture

Diagrams for the running state of the uqf stack (see
[docs/guides/uqs.md](../guides/uqs.md) for how to actually start/stop/query it).
Reflects what `uqs process list` shows today: the vendored 23-process stack plus
uqf's own additions (`fxfeed1`, `fxorderbookfeed1`, `widefeed1`, `cross1`,
`vectorize1`, `tap1`, `fxtradesfeed1`, `posbook1`, `kafka_feed1`, `kafka_flow1`,
`cryptomock1`, `booklevelsmock1`, `executions1`, `fxordersfeed1`,
`fxpositions1`, `marketdata1`, `superbook1`, `arbitrage1`, `crossarb1`,
`crypto_markout1`, `alert_sink1`, `last_value1`, `exec_bars1`,
`crypto_book_1s1`, `order_quality1`, `fxmarkout1`, `fxmarkoutwide1`,
`order_outcomes1`, `book_liquidity_1m1`, `demo_deals_feed1`,
`crypto_trade_markout1`, `reference_price1`, `flow_segment_live1`,
`flow_segment_stats1`, `vol_measure1`, `vol_measure_trades1`,
`exec_benchmark_trades1`, `exec_benchmark_fills1`, `dropcopy_decoder1`,
`dropcopy_synth1`, `dropcopy_file_feed1`, `order_lifecycle1`,
`order_latency_events1`, `order_latency_orders1`), and twenty-nine bounded
backfill processes (`deals_backfill1`, `events_backfill1`, `upstream_backfill1`,
`duckdb_deals_backfill1`, `hdb_transfer_backfill1`, `hdb_exec_bars_backfill1`,
`hdb_crypto_book_backfill1`, `hdb_order_quality_backfill1`,
`hdb_book_liquidity_1m_backfill1`, `hdb_fx_markouts_backfill1`,
`hdb_fx_markout_wide_backfill1`, `hdb_crypto_markout_backfill1`,
`eq_fills_backfill1`, `hdb_crypto_trade_markout_backfill1`,
`hdb_flow_segment_backfill1`, `hdb_reference_price_backfill1`,
`hdb_market_data_rebuild_backfill1`, `hdb_executions_rebuild_backfill1`,
`hdb_flow_segment_stats_backfill1`, `hdb_vol_measure_backfill1`,
`hdb_vol_measure_trades_backfill1`, `hdb_vol_fit_backfill1`,
`hdb_exec_benchmark_trades_backfill1`, `hdb_exec_benchmark_fills_backfill1`,
`hdb_exec_benchmark_fit_backfill1`, `hdb_order_events_backfill1`,
`hdb_order_lifecycle_backfill1`, `hdb_order_latency_events_backfill1`,
`hdb_order_latency_orders_backfill1`). Declared is not the same as running here -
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
`superbook`) and `arbitrage1` (gross cross-source opportunities into
`arbitrage`). `marketdata1` starts with the stack because `posbook1` values
positions at its mids; `superbook1` and `arbitrage1` are on demand (see the
connection budget below). `crossarb1` is a second consumer of `superbook`, not a
fifth link: it asks whether the direct market is out of line with a route
through other pairs. See [superbook](../services/superbook.md) and
[cross-arbitrage](../services/cross-arbitrage.md).

Each backfill process names the `.qetl.job.bounded` worker it runs, because one
script serves them all and `-worker` picks the worker at runtime.
`verify_pipeline_edges` refuses a worker with no process, a process with no
worker, and a process naming a worker that does not exist.

**Backfills sit in their own band of the topology diagram with no edge to the
tickerplant, and that is the point:** a backfill reads an external source and
writes its target table directly. They are declared processes so that starting
one registers it with discovery - it is visible in `.servers.SERVERS` and found
by proctype `backfill`. `startwithall=0` on all of them: a backfill is a bounded
job triggered with a window range (by Airflow, which owns scheduling), not part
of the stack `uqs start` brings up.

For the per-process table - ports, scripts, the table each owns, subscribe and
publish edges - see [processes.md](../reference/processes.md), **generated**
from the pipeline registry. The diagrams below are authored, because choosing
what to show is a judgement; their process *names* are checked against the
registry by
`test_generated_docs.test_the_prose_architecture_doc_is_consistent_with_the_registry`.

## Process topology

Who connects to whom over IPC. Solid arrows are `.u.upd` publishes or
`.sub.subscribe` subscriptions; dashed arrows are discovery/registration only.

<!-- Source: docs/diagrams/stack-topology.d2. Rendered by
     `scripts/generate/derive.py diagrams`, which CI runs with --check.
     Do not edit the .svg. -->

![Who connects to whom in the running stack: the uqf streaming jobs, the one runner they share, the tickerplant, and storage](../diagrams/stack-topology.svg)

A streaming job declares `subscribe_to` and `outputs`; `.qtorq` opens whichever
handle that implies, and `scripts/processes/torq_stream.q` wires the job's
`publish` to it. The two patterns differ in the handle they use:

- **Publish only** (`fxfeed1`, `fxorderbookfeed1`, `widefeed1`, `fxtradesfeed1`
  and the vendored `feed1`): `.qtorq.feed_handle` finds the tickerplant with
  `.servers.gethandlebytype[`segmentedtickerplant;`any]`, a self-managed handle.
- **Subscribing** (`cross1`, `vectorize1`, `posbook1`) needs a
  `.servers`-managed, access-listed handle: `.qtorq.connect_etl` runs
  `.servers.startup[]` against `accesslist.txt`. They borrow the
  already-credentialed `metrics` proctype rather than adding a password file to
  the vendored tree.

Every process, whichever pattern, is itself started with an access list (q's
`-U`), so nothing connects to it, over IPC or HTTP, without one of its logins:
`uqs.stack.access_list` gives the starter pack's list to each row that names
none, and `process_overrides.csv` may name another in `U` but not clear it. A
start warns when that list lacks a login the stack's own processes seem to
connect with. Under `KDBSECURE` a row with an empty `U` is left to the site's
own code.

A job that both subscribes and republishes (`vectorize1`, `posbook1`) gets both
from the same runner.

### Inputs from outside q

`databento1` (the `sidecars/databento` bundle) folds raw MBP-10, published onto
`databento_mbp10` by an external Python handler, into `eq_orderbook` with the
same `.qetl.transform` the ODBC backfill applies. The handler holds a live
Databento subscription a q process cannot, so `uqs connector start databento`
starts it, not `torq.sh`.

`kafka_flow1` is fed by a Kafka consumer (`external/kafka_streamer.py`; the q
feed on KX's `kfk` interface is `kafka_feed1`). A Kafka topic is, like the
tickerplant log, an ordered replayable record, so joining them means choosing
where the offset commit sits relative to `.u.upd`. Committing first loses a
record undetectably if the consumer dies in the gap; committing after replays
it. The consumer commits after, so every failure is a duplicate rather than a
hole, and `kafka_flow1` drops duplicates by comparing each record's
`(topic;partition;offset)` against a per-partition high-water mark. That is why
those columns are on `kafka_message` and survive onto `client_flow`. Neither
half is correct alone. See [Kafka](../services/kafka.md).

### Crypto

`crypto_book` and `crypto_trades` are declared for cryptorust's two kdb
recorders. `cryptomock1` stands in for both when cryptorust is not running: it
walks a simulated market per (venue, sym), publishes the ladder onto
`crypto_book`, and fills the maker's own touch with cryptorust's fill model. It
is `startwithall:0` and started **instead of** the recorders, never beside them -
two publishers onto one table would interleave invented rows with real ones.
Nothing reads `crypto_sim_fills`; those are the paper strategy's own fills, not
a position.

- `crypto_markout1` scores each crypto fill at 1s and 10s in basis points
  against the best mid across venues, skipping venues whose book is over five
  seconds old, into `crypto_markout`. `uqs start --profile crypto` starts it
  with `cryptomock1` and the two normalizers it reads through (the FX sources
  those normalizers also map stay unfed: `PROFILE_UNFED_INPUTS`).
  `hdb_crypto_markout_backfill1` is its bounded twin over the HDB.
- `crypto_trade_markout1` marks out the MARKET's flow rather than ours: the
  public trades in `crypto_public_trades` (enabled with
  `uqs connector start crypto --trades-table crypto_public_trades`), with the
  aggressor as the side and no fee, into `crypto_trade_markout`. A trade with
  side 0 gets status `unknown_side` and no figure, never a guessed sign. Nothing
  here reaches `executions` or `crypto_markout`. Twin:
  `hdb_crypto_trade_markout_backfill1`.
- `hdb_flow_segment_backfill1` segments that flow into `flow_segment`, fitting
  each window's model on markouts before the window only. `flow_segment_live1`
  is its live half, and `flow_segment_stats1` rolls complete rows into
  `flow_segment_stats` (twin: `hdb_flow_segment_stats_backfill1`). On demand, in
  no profile; the `crypto` runtime has `flow_segment_live1`.
- `exec_benchmark_trades1` (public prints) and `exec_benchmark_fills1` (our
  fills) publish `exec_benchmark`, told apart by `feed`: every benchmark of
  `.qf.exec.bench_measures` that reads only the books, judged once the books
  reach the trade's longest horizon. Twins:
  `hdb_exec_benchmark_trades_backfill1`, `hdb_exec_benchmark_fills_backfill1`;
  `hdb_exec_benchmark_fit_backfill1` fits the pre-trade cost model daily. On
  demand, in no profile.
- `vol_measure1` (books) and `vol_measure_trades1` (public trades) publish
  `vol_measure` for every measure of `.qf.mkt.vol_measures`. Twins:
  `hdb_vol_measure_backfill1`, `hdb_vol_measure_trades_backfill1`;
  `hdb_vol_fit_backfill1` fits the models daily. On demand, in no profile.
- `reference_price1` publishes `reference_price` for every definition declared
  with `.qetl.refprice.define`, computed from `market_data` alone.
  `hdb_reference_price_backfill1` runs the same core over the HDB under the same
  key, filling gaps and recomputing a changed definition. See [defining a
  reference price](../guides/reference-prices.md).
- `eq_markout1` is the equity counterpart: fills of the equity venues (`XNAS`)
  at 5s, 30s and 1min against the venue's book into `eq_markout`, with
  `eq_domain`'s sessions deciding which horizons are priced (a horizon crossing
  the close is `unavailable`, not an overnight gap). On demand: its books come
  from `databento1` and its fills from a live feed a site wires in
  (`eq_fills_backfill1` lands a drop in the HDB). `hdb_eq_markout_backfill1` is
  its twin and the job that does the work until such a feed exists.

See [markouts](../services/markouts.md) for the scoring.

### Normalizers

`executions1` and `marketdata1` are **normalizers**
(`.qetl.job.stream.normalizer`, `src/etl/core/normalizer.q`): they subscribe to
several tables carrying the same fact in different shapes and publish one
canonical table, with one declared `.qetl.transform` per source; `define`
refuses a mapping whose output drifts from the canonical schema. `executions1`
maps `trades` and `crypto_trades` onto `executions`; `marketdata1` maps `quote`,
`fx_orderbook` and `crypto_book` onto `market_data`. `posbook1` reads those two
and nothing else, so a new market is a mapping in a normalizer rather than a
branch in the position job. (`executions`, not `fills`: `fills` is a q builtin
and a table by that name would shadow it in every process holding it.)

`fxordersfeed1` and `fxpositions1` are the [FX positions
service](../services/fx-positions.md), the one pair that runs **two** ways:
`torq_stream.q` starts them like any streaming job, and `run_stream.q` starts
the same job files on stock kdb+ against `.qetl.tick` with `lib/torq` never
loaded. A job is TorQ-free code; the runner decides the transport.

`tap1` is the one process still running its own script
(`scripts/processes/torq_tap.q`): it chooses its tables at runtime, which a
`.qetl.job.stream` declaration cannot express.

### What starts, and why not all of it

`uqs start` does not start every process it knows about, deliberately. A q
process on the community licence in `~/.kx/kc.lic` accepts **sixteen**
concurrent inbound connections and resets the seventeenth. Every streaming job
holds one handle to `stp1`, so the plant is the scarce resource.

The failure is silent: `stp1` does not log the refusal, the shut-out process
retries forever inside `torq_stream.q`'s initialisation, and `uqs status` (a PID
check) reports it `up`. You get a topology decided by start order, different
every boot (#285).

So the budget is declared rather than discovered. `LICENCE_CONNECTION_LIMIT` and
`INBOUND_RESERVE` in `model/pipeline_edges.py` hold the cap and the slots kept
back for ad-hoc handles (`uqs query`, `uqs schema`, the frontend's health view),
and `verify_pipeline_edges` counts the `startwithall=1` plant clients against
them. A process that would push the default start over the cap fails in CI,
naming every client.

Declaring a job and running it are separate decisions. These stay declared, keep
their schema row and place in the DAG, and are one command away:

  | process                                                      | why it is not in the default start                                                                                                                                                           |
  | ---                                                          | ---                                                                                                                                                                                          |
  | `cross1`                                                     | a leaf: it subscribes to `fx_orderbook` and publishes no table, so nothing stalls while it is stopped                                                                                        |
  | `widefeed1`, `vectorize1`                                    | a closed pair - the only producer of `wide_orderbook` and its only consumer - so they start and stop together                                                                                |
  | `kafka_feed1`                                                | consumes a Kafka topic with the native `kfk` library, so it needs `UQF_KFK_HOME` and a broker; on demand, and one per consumer group alongside the Python consumer                           |
  | `kafka_flow1`                                                | subscribes to `kafka_message`, which only a Kafka consumer (`uqs connector start kafka`) publishes, so on a default start it consumes nothing                                                |
  | `dropcopy_decoder1`                                          | subscribes to `kafka_message`, which `kafka_feed1`, `dropcopy_file_feed1` or `dropcopy_synth1` publish its `uqf.dropcopy.*` topics onto, so on a default start it decodes nothing            |
  | `dropcopy_synth1`, `dropcopy_file_feed1`                     | a synthetic drop copy off `crypto_book` (a fixture and demo), and a tail of the log `UQF_DROPCOPY_FILE` names; the second refuses to start without it                                        |
  | `order_lifecycle1`                                           | subscribes to `order_events`, which only `dropcopy_decoder1` publishes, so it builds nothing until a drop-copy producer and the decoder run ([guide](../guides/drop-copy.md))                |
  | `order_latency_{events,orders}1`                             | read `order_events` and `order_lifecycle`: nothing to measure until the decoder runs ([guide](../guides/drop-copy.md))                                                                       |
  | `feed1`                                                      | the starter pack's random demo feed; `fxfeed1` already publishes `quote` from the FX curve, and running both interleaved two producers into one table                                        |
  | `superbook1`, `arbitrage1`                                   | the direct-arbitrage chain off `market_data`: `superbook` is read only by `arbitrage1` and `crossarb1`, and their outputs by nothing, so the chain moves together                            |
  | `crossarb1`                                                  | the synthetic-versus-direct detector, a second consumer of that chain, so it runs with it                                                                                                    |
  | `cryptomock1`, `booklevelsmock1`, `tap1`, the four backfills | on-demand for their own reasons - see the notes in [`processes.md`](../reference/processes.md)                                                                                               |

To run them, start a profile - a named set that pulls in what it reads:
[`guides/runtimes-and-profiles.md`](../guides/runtimes-and-profiles.md#profiles)
lists them, and refuses one the licence cannot hold. Each process above has its
upstream producer in the default set or shed alongside it (held by a test).

## Data pipeline: table by table

What each process reads and writes, and which outputs are persisted rather than
private to their process.

<!-- Source: docs/diagrams/stack-dataflow.d2. -->

![Which process writes which table, and which of those tables is persisted rather than private to its process](../diagrams/stack-dataflow.svg)

`posbook1` runs uqf's position/PnL logic against live data. Its
`.qpipe.job.posbook.book` is a private in-process `.qf.port`-shaped keyed table
that accumulates fills via `.qf.port.apply_fill`, each marked to the mid as of
its own `source_time` (`.qf.mkt.lookup` over an event-time history, so a book
stamped after a fill never marks it); `position` is a snapshot republished per
fill, and is a real persisted table.

A markout cannot score a fill the instant it arrives -
`.qf.exec.markout_at_horizons` needs a quote at trade_time+horizon - so
`crypto_markout1` buffers fills and books in `.qpipe.job.crypto_markout.pending`
and `.history` and scores them on a 1s timer once the furthest horizon's book
should exist. That waiting is the job kind `.qetl.job.stream.at_horizons`
(`src/etl/core/horizon.q`), shared with the FX markout jobs. The buffers live in
the process, so a fill it never saw goes unscored; the
`hdb_*_markout*_backfill1` twins score those from the HDB.

- `exec_bars1` turns `executions` into one-minute bars (`exec_bar`), a **bars
  job** (`.qetl.job.stream.at_bars`, `src/etl/core/bars.q`): it closes a minute
  5 seconds after it ends so a late fill still amends it, closes the day's last
  minutes at end of day, and rebuilds open minutes from the log on restart.
  `hdb_exec_bars_backfill1` rebuilds from the HDB's `executions`.
- `crypto_book_1s1` is a bars job that snapshots rather than aggregates: the
  last `crypto_book` state per `venue, sym` per second, cut on the venue's
  `source_time`, closed half a second after the second ends; a second with no
  update has no row (nothing is forward-filled). `hdb_crypto_book_backfill1`
  rebuilds it; it is in the `crypto` profile.
- `order_quality1` keeps order outcomes over the last minute, five minutes and
  hour (`order_quality`), read from the `order_outcomes` contract that
  `order_outcomes1` publishes, a **rolling job** (`.qetl.job.stream.at_rolling`,
  `src/etl/core/rolling.q`). It re-evaluates sliding windows `(as_of-N, as_of]`
  every five seconds; a late order amends the next publication, windows roll
  across midnight, and a restart replays `order_outcomes` and its own output.
  `hdb_order_quality_backfill1` recomputes the series from the HDB's `orders`.

`cross_quotes` is drawn dashed because it never becomes a database table: it is
`.qpipe.job.cross.crosses`, an in-memory table inside `cross1`, queryable only
by connecting to it (`uqs query cross1 "select from .qpipe.job.cross.crosses"`).
`mkt_orderbook` is a full round trip: `vectorize1` folds `wide_orderbook` and
republishes onto `stp1`, so it flows through `rdb1`/`wdb1`/`hdb` and survives
`vectorize1` restarting.

### A published table is a defined table

`.u.upd` onto a table the tickerplant does not define discards the rows and says
nothing - no throw at the publisher, no log line, no row downstream (#287). The
rule is held from both ends:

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

Process and table additions read the vendored file fresh, generate an extended
copy and point the real process at the copy - the vendored
`lib/torq-finance-starter-pack/appconfig/process.csv` and `database.q` are never
written to.

<!-- Source: docs/diagrams/config-generation.d2. -->

![The vendored process.csv and database.q read fresh on every command, extended, and written to generated copies the stack actually runs on](../diagrams/config-generation.svg)

`bootstrap()` (`python/uqs/src/uqs/stack/runtime.py`) regenerates both files on
every command - `start`, `stop`, `status`, everything - so the generated files
are always a fresh function of the vendored tree plus the small git-tracked
extension files.
