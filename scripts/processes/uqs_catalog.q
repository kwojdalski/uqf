/ uqs_catalog.q - the desk catalog's authored half (.qcat): what each
/ tickerplant table is for, and which are deliberately not browsable.
/ .
/ WHAT IS HERE AND WHAT IS NOT. The columns a table has, and their types, are
/ NOT here: they come from `meta` on a process that holds the data. That is
/ the same argument uqs's own `schema` command makes - a catalogue of
/ DECLARATIONS is confidently wrong exactly when it matters, when a
/ tickerplant failed to load its schema file or an RDB has not replayed. This
/ file carries only what cannot be derived: prose, and a decision.
/ .
/ Until this existed, both halves lived in python/uqf_frontend/catalog/ as two
/ CSVs - including a 203-row copy of every column and type, which needed a
/ drift test to keep it honest against src/etl/plant_tables.q. That
/ copy is gone; `meta` answers it.
/ .
/ WHO LOADS THIS. gateway1, via VENDORED_LOAD_OVERLAY in uqs/stack/procs.py.
/ The frontend's `Gateway.call` runs a program on the gateway process itself,
/ so this has to be there rather than on a data tier. The generated
/ database.q would have been the obvious home and is the wrong one: only stp1
/ is given -schemafile.
/ .
/ HIDDEN IS A DECLARATION, NOT AN ABSENCE. A table nobody describes is not
/ browsable either, so silence would be enough to hide one - and then
/ "deliberately not exposed" and "nobody got round to describing it" would
/ look identical. tests/q/test_catalog.q refuses a published table that is in
/ neither list, so the only way to hide one is to say so here, with a reason.

\d .qcat

/ Every table a desk may browse, and what it is for. The frontend joins this
/ against the live `meta` and browses the intersection, so an entry here for
/ a table the database does not have exposes nothing.
describe:(`symbol$())!();

describe[`arbitrage]:
    "Gross direct cross-source bid-over-ask opportunities, one status per pair and snapshot. Select the latest row per pair before filtering active; inactive rows clear previous opportunities";
describe[`book_liquidity_1m]:
    "What each FX liquidity provider's book could fill, per requested size, averaged over one minute of book snapshots: built by book_liquidity_1m1 from market_data and rebuildable from the HDB by hdb_book_liquidity_1m_backfill, cut on the book's source_time. bid_price/ask_price are the mean sweep price over the snapshots that priced the side (bid_obs/ask_obs of the snapshots), bid_qty/ask_qty the mean quantity actually available (an empty side counts as zero), bid_full_ratio/ask_full_ratio the share of snapshots that filled req_size completely. The mean is over snapshots, each weighing the same - not weighted by how long a book stood. settlement and category are the liquidity_book eligibility dimensions, unspecified while market_data is the source";
describe[`config_change]:
    "Runtime configuration changes, one row per watched variable per change. old is empty on a variable's first observation, which records what the process started with. Values are rendered rather than typed, because one column holds every config type. WHO made a change is not here - join TorQ's usage log at the same timestamp";
describe[`book_levels]:
    "An LP's order book as a feed of levels, one row per level (side bid or ask, lvl 0 the best), tagged with a liquidity category and a settle code. marketdata1 reads it through market_data_from_book_levels: only FULL_AMOUNT spot levels of a feed declared full_amount in .qetl.venue.ladder_sources become market_data snapshots, one per pair, feed and ts. time is the plant's receipt time, ts the feed's own";
describe[`cross_arbitrage]:
    "Synthetic-versus-direct cross-currency opportunities: one pair priced against a route through others (EURJPY against EURUSD x USDJPY). route carries the legs, skew how far apart they were quoted, fully_filled whether the notional can be worked through every leg. Like arbitrage, select the latest row per pair before filtering active";
describe[`crypto_book]:
    "Live venue order books published by cryptorust's kdb-market-data-recorder (uqs connector start crypto): top-of-book and depth per venue and symbol as per-row level vectors, the same shape as fx_orderbook. Two clocks: source_time is the venue's own stamp and time is the tickerplant's, stamped on receipt. Read source_time for when the market was in this state, and their difference for how long it took to get here";
describe[`crypto_book_1s]:
    "One-second snapshots of crypto_book, built by crypto_book_1s1 and rebuildable from the HDB by hdb_crypto_book_backfill: per venue and sym, the book (all four ladders) as of the last update inside [bar_start, bar_start+1s), cut on source_time (the venue's clock), not the tickerplant's. source_time here is that last update's own stamp, so bar_start+1s minus it is how stale the snapshot is. A second with no update has no row - nothing is forward-filled; the newest second lags about 0.5s past its end";
describe[`crypto_sim_fills]:
    "Simulated (paper) fills from cryptorust's OMS fill model, run against live market data - not confirmed executions; those are crypto_trades. Kept apart so a P&L number always says which of the two it came from";
describe[`crypto_trades]:
    "Real confirmed exchange executions recorded from the OMS. source_time is the venue's own time for the fill (null for a row recorded before the column existed or by a recorder that predates it); time is when the plant received it";
describe[`demo_deals]:
    "One dealt trade from the demo deal source: its id, the time it was dealt, the pair, the side, the notional and the rate - a row per deal. A generic analogue of an external relational deal source, landed by the demo_deals_backfill bounded worker. Synthetic by design - the real source is bank-internal and out of scope for this repository";
describe[`etl_coverage]:
    "Append-only completeness ledger: which [range_from, range_to) window of which dataset is published, at which source_version. A window with rows_published=0 still counts as covered - that is what distinguishes 'ran, found nothing' from 'never ran'";
describe[`event_tape]:
    "Per-event order/trade tape: add, cancel and trade events with the aggressor side on a trade. A superset of trades, so a tape filtered to action='trade' is trade-shaped. Sorted ascending by time by contract - see docs/architecture/event-tape.md";
describe[`exec_bar]:
    "One-minute bars of executions per sym, built by exec_bars1 and rebuildable from the HDB by hdb_exec_bars_backfill: open, high, low, close, size-weighted vwap, volume and fill count for [bar_start, bar_start+1m) on the fill's source_time. A minute with no fills has no row; the minute a fill can still amend is not yet published, so the newest bar lags by about 5s past its end";
describe[`order_quality]:
    "Rolling order outcomes per book from order_quality1: over the last 1m, 5m and 1h ending at as_of, the orders in the window, how many ended filled and rejected, and the fill and reject ratios. Windows are (as_of-window, as_of] on the order's time, published every five seconds. A book quiet in a short window shows 0 orders and null ratios (no order says nothing about a rate); a book with no order in the last hour has no row";
describe[`order_outcomes]:
    "The normalized order-outcome contract from order_outcomes1: one row per status event an order source reported, whatever the source's own table, columns and status codes. oms + request_id is the identity of one request attempt (a request_id is unique only within its oms); outcome is filled, rejected or cancelled (the request ended), unresolved (a non-terminal update) or unmapped (a code the adapter does not know). source_time is the source's own stamp, time the plant's. book, product and venue are null where the source gives none - a venue is never inferred. This is what order_quality1 reads";
describe[`executions]:
    "Every fill table the stack carries, spelled one way by the executions normalizer: the FX trades, cryptorust's crypto_trades and every filled order of the desk's orders (those rows carry book and product). source_time is the source's own stamp, time the plant's on the normalized row; clock says whose clock source_time is (venue or receipt) and no other value is published. This is what posbook1 reads";
describe[`job_metrics]:
    "What each ETL job counted: one row per (process, job, counter) that moved since the last flush, published by the process on TorQ's timer (.qetl.metrics, #3597). delta is a counter's increase since its last flush (null for a gauge) and current its running total or the gauge's reading; run_id is the process's run, so sum delta within a run_id, never across a restart's totals. item splits a series by reason, venue or sym (null: the job's whole; a breakdown row is never added to it). Bounded workers publish their progress here too (windows_completed, rows_published, last_beat, ...). sym is the process";
describe[`fx_limit_breach]:
    "fxpositions1's alerts: one row per limit newly crossed, throttled so a standing breach does not republish on every tick. utilisation is the observed value over the cap";
describe[`fx_position]:
    "fxpositions1's snapshot: net exposure per (sym, book, product), republished whole on every timer tick rather than only what moved. base_qty and quote_qty are both carried because an FX position is two currencies and reporting one hides a cross; break_even is the rate at which closing out leaves the desk flat";
describe[`market_data]:
    "Full book snapshots per sym and source, normalized from quote and fx_orderbook (FX) and crypto_book (one book per venue). source_time is the source's own time where it has one, else the original receipt time, and clock says which (venue or receipt; no other value is published); zero size or empty sides withdraw liquidity. posbook1 marks positions to the level-0 mid";
describe[`mkt_orderbook]:
    "vectorize1's output: wide_orderbook folded into the vector-column shape every pricing and execution function in src/ expects, one row per (time, sym)";
describe[`orders]:
    "Order flow from fx_orders_feed: every order in its final status, half of which never becomes a fill. order_status is what fxpositions1 filters on; book and product are the dimensions a position is keyed on beyond sym. For the fills these became, see executions";
describe[`position]:
    "Running position book marked to the prevailing mid, with realised and unrealized P&L";
describe[`fx_orderbook]:
    "FX top-of-book and depth as per-row level vectors";
describe[`superbook]:
    "Latest fresh direct FX liquidity merged across sources, bids descending and asks ascending, with aligned source and original timestamp vectors. Empty snapshots clear expired books";
describe[`trades]:
    "Client fills, shaped to match .qf.port.apply_fill and .qf.exec.markout_at_horizons exactly";
describe[`imported_trades]:
    "One trade moved over IPC from another kdb+ process's HDB by upstream_trades_backfill, with the upstream's int size widened to long, its buy/sell side as 1/-1 and its zero-size rows dropped. Written by a bounded worker rather than a feed, so it is only as complete as the windows etl_coverage says were run";
describe[`wide_orderbook]:
    "The unfolded book widefeed1 publishes: one column per level per side, bids0..bids10 and asks0..asks10. vectorize1 folds it into mkt_orderbook; a reader wanting a book usually wants that one instead";

/ The six declared-but-not-yet-produced tables (see plant_tables.q's block on
/ them). Described rather than hidden: a desk SHOULD be able to see that the
/ shape exists and what it is meant to hold - the description is the only
/ place that says so, since the table itself is empty and will stay empty
/ until something produces it. Each says so plainly rather than reading as a
/ table that merely happens to have no rows today.
describe[`predictions]:
    "Model output per (time, sym, horizon_ms, model). DECLARED, NOT YET PRODUCED - nothing in this tree runs a model, so the shape is agreed and the table is empty";
describe[`ccy_exposure]:
    "Net exposure per currency at an instant, revalued into one reporting currency. DECLARED, NOT YET PRODUCED - .qf.port.ccy_exposure_in computes this, but no job publishes it yet";
describe[`reference_data]:
    "Static instrument reference per pair, base and quote legs as .qf.px.ccy_pair_legs names them. DECLARED, NOT YET PRODUCED - no loader, and no decision yet on where the static data lives";
describe[`order_routing]:
    "Routing decisions, one row per (order, venue) - not 1:1 with orders, since an order can split. DECLARED, NOT YET PRODUCED - nothing in this tree routes";
describe[`connections]:
    "Venue connection registry, one row per venue link. NOT process liveness, which is .qetl.hb and `uqs status`. DECLARED, NOT YET PRODUCED";
describe[`economic_calendar]:
    "Scheduled macro releases, actual null until the event fires. DECLARED, NOT YET PRODUCED - needs an external data source and a licence for it";

/ Tables that exist and are deliberately NOT browsable, each with the reason.
/ The reason is data rather than a comment so the test can require one: a
/ hidden table with no reason is how "we forgot" gets recorded as a decision.
hidden:(`symbol$())!();
hidden[`fx_position_open]:
    "fxpositions1's book as each day opens (#943), published so a restart restores the carried positions from the day's log. A record for recovery, not a view: fx_position is the book to browse";
hidden[`position_open]:
    "posbook1's book as each day opens (#943), for the same recovery; position is the one to browse";
hidden[`kafka_message]:
    "the RAW Kafka envelope - every record a consumer delivered, undecoded, published by the q feed kafka_feed1 (or the legacy Python consumer) and read only by kafka_flow1, which decodes and deduplicates it. It holds every redelivery the broker sent, so a desk reading it would see replayed records twice - the decoded tables (client_flow) are the ones to browse; kafka_dead_letter is the one to watch";
hidden[`order_open]:
    "order_lifecycle1's working orders as each day opens, published so a restart restores the orders it was carrying from the day's log (its carry, #963). A record for recovery, not a view: order_lifecycle is the table to browse";

/ Browsable tables with NO row in scripts/torqconfig/dataaccess/querypolicy.csv,
/ each with the reason (#889). The browser's /query runs a whole select on
/ the tier and only then truncates to max_rows; the policy file's maxrange,
/ required filters and byte limit bind only gateway logins that are not
/ trusted, and the frontend logs in as one that is. So a browsable table
/ without a policy is read unbounded, and that has to be a decision, held
/ by tests/q/test_catalog.q: every browsable table is in the policy file or
/ here. A new table therefore cannot become browsable unbounded by omission.
/ .
/ "NOT YET ASSESSED" is the honest reason for most of them today: they were
/ browsable before this list existed, and nobody has measured their rate
/ and written a policy with its basis. Each one assessed leaves this list
/ for the policy file.
/ .
/ A policy row with no role that allows `raw` also publishes the table, live,
/ to outside subscribers on sctp1 (scripts/torqcode/handlers/subscribers.q).
unbounded:(`symbol$())!();
unbounded[`predictions`ccy_exposure`reference_data`order_routing`connections`economic_calendar]:
    6#enlist "declared, not yet produced: no rows to bound. Its policy row is due with its first producer";
unbounded[`config_change]:
    "one row per watched variable per change - a handful a day";
unbounded[`crypto_book_1s]:
    "one row per venue and sym per second with an update - at most 86400 a day per pair, a downsample of crypto_book rather than ticks; its policy row is due once a desk reads it through the gateway";
unbounded[`book_liquidity_1m]:
    "one row per FX provider and requested size per minute with a book - a few thousand a day for a handful of providers and sizes, not ticks; its policy row is due once a desk reads it through the gateway";
unbounded[`exec_bar]:
    "one row per sym per minute - 1440 a day for a sym that trades all day, not ticks; its policy row is due once a desk reads it through the gateway";
unbounded[`order_outcomes]:
    "one row per status event the order sources report - about one a second from the demo orders feed, a few a request from a real OMS: bounded by order flow, not ticks; its policy row is due once a desk reads it through the gateway";
unbounded[`order_quality]:
    "one row per book per window length every five seconds - 52 thousand a day for a book that has traded in the last hour: bounded by books and time, not by ticks; its policy row is due once a desk reads it through the gateway";
unbounded[`job_metrics]:
    "NOT YET ASSESSED (#3597): at most one row per job and counter per flush interval (30s) per process, so small; read with no time range until a querypolicy.csv row has a measured basis";
unbounded[`fx_limit_breach]:
    "one row per limit newly crossed, throttled so a standing breach does not repeat";
unbounded[`etl_coverage]:
    "one ledger row per published window per dataset - hundreds a day, not ticks";
unbounded[`fx_markout]:
    "a row per component per horizon per execution - about 18 rows a second at one execution a second, not ticks; its policy row is due once a desk reads it through the gateway";
unbounded[`fx_markout_wide]:
    "a row per horizon per execution - about 4 rows a second at one execution a second, not ticks; its policy row is due once a desk reads it through the gateway";
unbounded[`eq_markout]:
    "a row per component per horizon per equity fill (six a fill at the shipped grid), at the rate fills arrive - orders of magnitude below ticks; its policy row is due once a desk reads it through the gateway";
unbounded[`crypto_public_trades]:
    "NOT YET ASSESSED (#3013): every public trade of the subscribed pairs - a few a second a pair on a major spot venue, so tens of rows a second for a handful of pairs and venues, about 100 bytes a row; a day of a busy pair is hundreds of thousands of rows. Read with a sym and a time range until a querypolicy.csv row with a measured basis replaces this";
unbounded[`crypto_trade_markout]:
    "NOT YET ASSESSED (#3013): four rows per public trade at the shipped grid (a total and an execution component at two horizons), so hundreds of rows a second at the trade rate and about 250 bytes a row; its policy row is due once a desk reads it through the gateway";
unbounded[`deal_positions]:
    "one row per pair per published window of demo_deals";
unbounded[`kafka_dead_letter]:
    "NOT YET ASSESSED (#1481): empty on a healthy topic and one row per undecodable record otherwise, so its volume is the producer's, not ours. Read with no time range until a querypolicy.csv row has a measured basis";
unbounded[`imported_trades]:
    "NOT YET ASSESSED (#1363): found by the catalog gate once it counted worker datasets; a backfilled sample, not a feed - its policy row is due with a measured basis";
unbounded[`book_levels]:
    "NOT YET ASSESSED (#3581): one row per level per snapshot of an LP feed, newly wired; its volume is the feed's. Read with no time range until a querypolicy.csv row has a measured basis";
/ One reason for many tables: its length is the list's own, never a typed count (#1840).
unbounded,:{x!(count x)#enlist y}[`arbitrage`cross_arbitrage`crypto_book`crypto_sim_fills`crypto_trades`demo_deals`event_tape`executions`fx_position`market_data`orders`position`fx_orderbook`superbook`trades`wide_orderbook`client_flow`trades_copy;
    "NOT YET ASSESSED (#889): browsable before this list existed; read with no time range or byte limit, only max_rows, until a querypolicy.csv row with a measured basis replaces this"];

/ The browsable surface: every described table that is not hidden.
/ .
/ `except` on the keys rather than a filter over a table, because both sides
/ are dictionaries keyed by table name and that is the whole operation.
/ @return a table of `table (symbol) and `description (string), one row per
/   browsable table, in key order
/ @eg .qcat.surface[]
surface:{[]
    visible:(key describe) except key hidden;
    ([] table:visible; description:describe visible)};

\d .

/ --- scaffolded entries --------------------------------------------------
/ .
/ `uqs job new` appends here, below the `\d .` above rather than inside the
/ namespace block, because APPEND is the only write mode the scaffold has and
/ it writes at the end of the file.
/ .
/ FULLY QUALIFIED, and that is not decoration: a bare `describe[...]` at this
/ point would create a ROOT-level `describe` dictionary and the catalog would
/ silently not gain the table - which tests/q/test_catalog.q would then fail
/ on, naming the table as neither described nor hidden. Moving an entry up
/ into the block above is a tidy-up, never a fix.
.qcat.describe[`duckdb_deals]:
    "one mock FX deal - pair, side, notional and rate - backfilled from a DuckDB file over ODBC";
.qcat.describe[`deal_positions]:
    "Net FX notional per pair for one published window of demo_deals - buys add, sells take away - built by the rebuild_positions reaction as each window is backfilled, and written where the deals were. Keyed by (sym; bar_start): a re-published window replaces its rows, so a pair holds one row per window";
.qcat.describe[`client_flow]:
    "One client FX trade consumed off a Kafka topic, deduplicated by kafka_flow1 on the (topic;partition;offset) the record carries - so a broker redelivery does not show the desk the same trade twice. Carries those coordinates, so any row can be traced back to the exact Kafka record";
.qcat.describe[`kafka_dead_letter]:
    "A Kafka record kafka_flow1 could not turn into a row, kept instead of dropped: its coordinates, key and payload exactly as received, a reason (no_mapping, empty_payload, malformed or mapping) and what the decoder said. The count by reason is the health of a topic";
.qcat.describe[`trades_copy]:
    "One trade copied out of another kdb+ HDB on this machine by hdb_transfer_backfill, with its notional (price times size, in the quote currency) added on the way - the worked example of moving data from one kdb+ database into another; scripts/examples/hdb_transfer_example.q runs it end to end";
.qcat.describe[`crypto_markout]:
    "Markout of a real crypto fill, one row per fill, horizon and component (kind: total, or execution for the move from the fill to the reference at the fill): the markout in bps (markout_bps, 10000 times the signed move over the price) against the best mid across venues, the fee in the quote currency and in bps, and the markout net of it on the total row. Built on the markout contract's core columns, so the clock the fill and the reference share, the conversion to report_ccy and the status are on every row; a null markout_bps with status unavailable means no venue had a live book at that horizon, with status clock_mismatch that the fill was not on the books' clock - never a zero";
.qcat.describe[`crypto_public_trades]:
    "Every public trade a crypto venue printed, published by cryptorust's kdb-market-data-recorder when its trades_table names this table - the market's own flow, not our fills (those are crypto_trades). side is the aggressor: 1 a buy lifted the offer, -1 a sell hit the bid, 0 the venue does not say (never a guessed direction). source_time is the venue's own stamp of the trade (null where the venue gave none); time is when the plant received it. trade_id is the venue's own id, a string, unique only within a venue and symbol on some venues";
.qcat.describe[`crypto_trade_markout]:
    "Markout of a public crypto trade, in the layout of crypto_markout: one row per trade, horizon and component (kind: total, or execution), the markout in bps (markout_bps) against the best mid across venues with the aggressor as the side and no fee, so markout_net_bps equals markout_bps on the total row. fill_id is the public trade's id, a string. status unknown_side with a null markout_bps means the venue did not report the aggressor: the references are there, the sign is not, and none is guessed. Never mixed with crypto_markout, whose rows are our own fills";
.qcat.describe[`eq_markout]:
    "Markout of an equity fill, one row per fill, horizon and component (kind: total, or execution for the move from the fill to the reference at the fill): the markout in bps (markout_bps, 10000 times the signed move over the price) against the mid of the venue's book. Built on the markout contract's core columns, so the clock, the conversion to report_ccy and the status are on every row; status unavailable with a null move means no book covered the horizon or the pair crossed the session close or a halt (never an overnight gap), clock_mismatch that the fill was not on the books' clock - never a zero";
.qcat.describe[`last_value]:
    "One change to a pair's current price: the newest level-0 bid, ask and mid across sources, FX and crypto, with the venue that quoted it and its own source_time. Appended only when a newer book replaces the held one, so read the latest row per sym (select by sym) for the one shared current price";
.qcat.describe[`fx_markout]:
    "One component of one execution at one horizon, from the normalized FX markout calculation: the markout against the reference mid, the execution residual, each cross leg's allocation, or the reconciling residual (kind), in pips and in money (the quote currency, and the reporting currency where a rate is declared), with the prices behind it and whose clock they are on - a row per (venue, sym, fill_id, horizon, kind, step)";
.qcat.describe[`fx_markout_wide]:
    "One execution at one horizon, from the normalized FX markout calculation: the markout, the execution residual and the reconciling residual side by side, with up to three cross legs and their allocations - the wide layout of fx_markout, with the total's money, a row per (venue, sym, fill_id, horizon)";
.qcat.describe[`flow_segment]:
    "The segment a trade (or a venue or sym) was assigned by markout behaviour: informed, uninformed, fast_reverting, noise or mixed, with its distance to the segment's centroid, confidence, and the model and configuration that made it - a row per entity and window";
.qcat.unbounded[`flow_segment]:
    "a row per trade assigned, at most one per trade in the markout dataset it reads - a day of crypto markouts is a few hundred thousand trades; the fit window's models live in config snapshots, not here";
.qcat.describe[`reference_price]:
    "A reference price: the market's price for one instrument at one instant under a rule of the definition (source_time is the instant, rule the rule that produced it, config_id the definition's version) - a row per book change, grid tick or throttled interval";
.qcat.unbounded[`reference_price]:
    "one row per instant a definition's rules produce: at most one a second for a grid rule, one a book change for an events rule - a day of a few instruments is thousands to hundreds of thousands of rows";
.qcat.describe[`flow_segment_live]:
    "The segment a public trade has as its markouts arrive, by the newest stored flow model: flow_segment's row for a trade, published when its segment is first known (its first priced horizon is in, never before), when a later horizon or a newer model changes it, and when its curve completes. horizons says how many of the model's horizons the row used and complete whether that is all; distance, margin and confidence are over those horizons alone. Read the latest row per (venue, sym, fill_id) for a trade's segment now; a complete row is the one flow_segment holds for it";
.qcat.unbounded[`flow_segment_live]:
    "a row when a trade's segment is first known, again for each change and once at completion: at most a few a trade, and about one in the usual case of a trade whose markouts arrive together - a day of crypto markouts is a few hundred thousand trades";
.qcat.describe[`flow_segment_drift]:
    "How far the live flow segmentation has moved from the model it assigns by, one row per model and interval: the segments' shares of the flow against the model's fit-time shares (share_tv, their total variation distance), the median and 90th percentile of the distance to the assigned centroid and the mean confidence against the fit's, and whether any passed its declared threshold (drifted) - a signal to refit early";
.qcat.unbounded[`flow_segment_drift]:
    "a row per model per interval of a few minutes in which enough complete rows were published: a few hundred a day at most, and nothing when the job is not running";
.qcat.describe[`flow_segment_stats]:
    "Flow segmentation's statistics, one row per five-minute interval of the trades' source_time, model and configuration, segment, venue and sym: how many trades the cell holds, their notional, its share of the interval's notional and trades under that model, and the mean confidence and markout curve end, peak and retain. Sum a window's cells for its shares - what uqs segment show does";
.qcat.unbounded[`flow_segment_stats]:
    "a row per interval, model, segment, venue and sym that had a complete trade: 288 intervals a day times a few segments, venues and syms - thousands of rows a day, not the trades themselves";
.qcat.describe[`exec_benchmark]:
    "The execution benchmarks of the public prints and of our own fills, one row per trade and benchmark: val is the registry's benchmark (.qf.exec.bench_measures) of the trade, in unit (price, bps, ratio or sigma) and signed so that a cost is positive when it went against the trader. level is what the row is (market for a print, fill for our fill, parent for a fill whose parent order is known) and judged the level the benchmark was judged at; trade_id is the print's or the fill's id and parent_id its parent order's, empty when none is known. feed says which table the row was judged from (trade or fill); model_id names the snapshot of the fitted coefficients a pretrade_cost value ran under, null otherwise. A benchmark a trade cannot support has no row";
.qcat.unbounded[`exec_benchmark]:
    "a row per trade and benchmark while an execution benchmark job runs: five or more benchmarks per print - millions of rows a day for a busy tape - and nothing when no job is running";
.qcat.describe[`exec_benchmark_fit]:
    "The pre-trade cost model fitted once a day on the trailing history of our own fills, one row per sym: the span fitted on (fit_from to fit_to, the end from which the benchmark jobs may use it), how many fills it held, the fit's rmse and r2, and the id of the write-once snapshot holding the coefficients.";
.qcat.unbounded[`exec_benchmark_fit]:
    "a row per sym per day: the syms with a declared sigma and volume, not the fills";
.qcat.describe[`vol_measure]:
    "The volatility measures of the books and the public trades, one row per sym, venue, window and measure: val is the registry's measure (.qf.mkt.vol_measures) over the last 30 seconds, 5 minutes or hour ending at as_of, in the unit the registry declares and never annualised. venue is the book venue or the trade venue, or all for a measure across a sym's venues or across the syms; model_id names the snapshot of the fitted parameters a model measure ran under, null otherwise; feed says which table the row was derived from (book or trade). A measure a window cannot support has no row.";
.qcat.unbounded[`vol_measure]:
    "a row per sym, venue, window and measure every 30 seconds while a volatility job runs: tens of measures times three windows times the keys - millions of rows a day for a busy book, and nothing when no job is running";
.qcat.describe[`vol_fit]:
    "The volatility models fitted once a day on the books' trailing history, one row per sym, venue and model: the span fitted on (fit_from to fit_to, the end from which the live job may use it), how many mid changes it held, and the id of the write-once snapshot holding the fitted parameters.";
.qcat.unbounded[`vol_fit]:
    "a row per sym, venue and fitted model per day: a few models times the keys, not the books";
.qcat.describe[`order_events]:
    "One FIX ExecutionReport of an order's drop copy - an acknowledgement, a fill, a cancel, a replace or a reject - as the venue reported it, decoded by dropcopy_decoder1 through the venue's declared tag map. exec_type and ord_status are words (new, partial_fill, fill, canceled, replaced, rejected, expired, pending_new, pending_cancel, trade, and FIX 4.4's others such as trade_cancel and trade_correct), side is +1/-1, parent_id links a child order to its parent, exec_id of a fill is the id crypto_trades.fill_id holds. A tag the message did not carry is null, never a default. topic, partition and offset name the record it came from: the offsets of a topic run without a gap, so a jump is a lost message";
.qcat.unbounded[`order_events]:
    "a row per execution report: the reports of the crypto child orders of a day, tens of thousands at the busiest, narrow rows, and the table is partitioned by date";
.qcat.describe[`order_lifecycle]:
    "One child order from creation to its end, built from order_events: when it was created, acknowledged, first and last filled and finished, how much it filled at what average price, how many fills and replaces it had, how it ended (final_status: filled, canceled, rejected, expired) and why a reject, and the ExecIDs of its fills (comma-joined, the values of crypto_trades.fill_id). An order is one row under its first ClOrdID however often it was replaced. An order still working at the end of a day also has a row with final_status open and no done_time, so an order that spans days has an open row each day and one terminal row: read the latest per (venue, cl_ord_id). violations counts the illegal transitions the order showed, never repaired";
.qcat.unbounded[`order_lifecycle]:
    "a row per child order that ended, plus one per order still working at each day's end: thousands a day, narrow rows, partitioned by date";
.qcat.describe[`order_latency]:
    "How long an order's steps took at a venue, one row per hour (bar_start), venue and metric. Metrics: venue_to_receipt and sending_to_receipt (per drop-copy report, from order_events: order_events' receipt_time, this stack's receipt of the raw record, minus the venue's TransactTime or SendingTime) and submit_to_ack and ack_to_first_fill (per order that ended, from order_lifecycle). n_valid latencies give nearest-rank p50, p90, p99, max_latency and a fixed-edge histogram (lt_100us up to ge_60s, half-open, summing to n_valid); n_missing counts reports or orders lacking a stamp (never read as zero) and n_negative those whose end is before their start, a clock problem kept out of the percentiles; n_valid + n_missing + n_negative is everything the bar measured. source names the table a metric is measured from. Percentiles of different hours cannot be merged, but counts and buckets add";
.qcat.unbounded[`order_latency]:
    "a row per hour per venue per metric: a few venues times four metrics times 24 hours a day, narrow rows, partitioned by date";
