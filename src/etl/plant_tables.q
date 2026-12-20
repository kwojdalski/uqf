/ plant_tables.q - the tickerplant tables the uqf stack publishes into
/ (.qetl.plant), and the one place each table's schema is written.
/ .
/ THESE ARE q TABLES, AND THIS IS WHERE THEY LIVE. They used to be Python
/ string literals in uqs/model/schemas.py, which meant q source that
/ no q parser ever read until stp1 started: a typo surfaced as a failed
/ tickerplant rather than a failed commit, the q-traps check never scanned
/ them (it globs `git ls-files '*.q'`), and the contract surface listed four
/ tables when the system had thirteen.
/ .
/ HOW A TABLE IS LOOKED UP IS NOT HERE: src/etl/plant_registry.q holds the
/ .qetl.plant API (schema, shape, published, ...) and the functions the
/ declarations below call (nested, sorting, equivalence), and is loaded just
/ before this file by everything that loads it (#2503).
/ .
/ HOW THIS FILE IS USED - always LOADED as q, never read as text by Python:
/ .
/   by uqs        scripts/generate/export_plant_schema.q loads this file and
/                 plant_registry.q alone and exports every table's evaluated
/                 schema to src/etl/generated/plant_schema.json (#1781). uqs
/                 reads that: its _generated_schema_content() writes each
/                 definition back from it beside a copy of the vendored
/                 database.q, and points stp1's -schemafile at the copy. The
/                 vendored file is never edited. Change a table, regenerate:
/                 uv run python scripts/generate/derive.py plant-schema
/   by q tests    tests/q/test_stack_tables.q loads it and checks the tables
/                 parse and carry the columns their consumers expect, and
/                 scripts/generate/export_contract_surface.q loads it so these tables
/                 appear in the contract surface alongside the ETL ledgers.
/ .
/ So the definitions are checked by a q parser on every commit, which is the
/ property that was missing.
/ .
/ THE SCHEMA OF A PLANT TABLE IS WRITTEN HERE AND NOWHERE ELSE. A table is
/ written by one job and read by others (executions: the normalizer writes it,
/ posbook reads it), so no job owns its shape. Jobs take it from here with
/ .qetl.plant.schema rather than declaring their own copy - a copy is a second
/ place for the shape to be wrong, and kafka_flow's hand-written buffer once
/ typed trade_id as a symbol the plant carries as a long.
/ .
/ NAMESPACED in q, BARE on the plant. Loaded as q - src/etl/init.q loads it -
/ every definition lands in .qetl.plant, so a process that loads src/ gets no
/ root tables of these names to shadow, or be mistaken for, live data. In
/ stp1's schema file uqs writes each as a bare table name, the form the
/ vendored database.q uses.
/ .
/ No closing `\d .`: `uqs job new` appends a new table's line to the end of
/ this file, and \l restores the caller's namespace itself, so an appended
/ table still lands in .qetl.plant.
/ .
/ Definition order is immaterial to q - these are independent declarations.

\d .

/ The registry first: the declarations below call it.
if[not `nested in key `.qetl.plant; '"plant_tables.q: load src/etl/plant_registry.q first - the declarations call its .qetl.plant.nested, .sorting and .equivalence"];

/ The order book shape every pricing and execution function in src/ expects:
/ vector-valued price and size columns, one row per (time, sym). Matches
/ forwards.q's require_depth_quotes exactly, so a row published here is
/ usable by cross_book_at with no reshaping.
/ .
/ That sentence was FALSE for as long as it stood, and is worth keeping the
/ history of. require_depth_quotes demanded `ts` while this table led with
/ `time` - which .u.upd requires of every table's first column - so
/ cross_book_at refused a real fx_orderbook table outright, and the claim of "no
/ reshaping" went unchallenged because nothing ever called a pricing
/ function with a tickerplant table. scripts/examples/scenario_example.q
/ now does, on every commit, and the timestamp column is `time everywhere.
.qetl.plant.fx_orderbook:([]time:`timestamp$(); sym:`g#`symbol$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:())
.qetl.plant.nested[`fx_orderbook;`bid_prices`bid_sizes`ask_prices`ask_sizes!"FFFF"];

/ Every venue's book, FX and crypto, with its venue and original timestamp
/ kept across normalization. posbook1 marks to its level-0 mids; superbook1
/ merges the FX ones.
/ .
/ clock (#1925) says WHOSE clock source_time is: `venue, the venue's own stamp
/ of the book, or `receipt, this stack's (or the feed handler's) receipt time,
/ which is all a feed with no exchange timestamp has. Every mapping stamps it,
/ because the mapping is the only place that knows; the normalizer's check
/ refuses anything else, null and `unknown included. `unknown is what the
/ history fill (scripts/hdb/clock_rules.csv) writes for a stored row it
/ cannot attribute, so a measure that needs a clock refuses it rather than
/ guess. The column is LAST, so a partition filled afterwards has the same
/ column order as one written from this declaration, and a positional reader
/ of the older columns does not move.
.qetl.plant.market_data:([]time:`timestamp$(); sym:`g#`symbol$(); venue:`symbol$(); market:`symbol$(); source_time:`timestamp$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:(); clock:`symbol$(); bid:`float$(); ask:`float$(); rid:`long$(); two_sided_rid:`long$())
.qetl.plant.nested[`market_data;`bid_prices`bid_sizes`ask_prices`ask_sizes!"FFFF"];

/ bid, ask and rid (#2288), after clock by the same convention: the book's level-0 top FLAT (null for a side the
/ venue withdrew or a level that is no price by .qf.mkt.level_ok - .qf.mkt.top_sides' rule, applied at write time)
/ and the row's position in its partition as sorted (null until the sort that finishes the partition numbers it). A
/ markout joins against the memory-mapped partition and a ladder is a nested column a select would copy, so it reads
/ these and never a ladder (docs/architecture/markout-memory.md). Sorted by sym, venue, source_time with p# on sym: uqf's finish reads that from here, TorQ's from scripts/torqconfig/sort.csv.
.qetl.plant.sorting[`market_data;`sym`venue`source_time!`p``];
/ table -> the column holding a row's position once its partition is in final order: assigned by uqf's finish
/ (io_hdb.q), by TorQ's end-of-day sort (scripts/processes/uqs_row_ids.q) and by `uqs data check --apply`.
.qetl.plant.row_ids:enlist[`market_data]!enlist `rid

/ two_sided_rid (#3000), after rid: the POINTER of the condition `two_sided` - a book both sides of which quote. Each row holds the
/ rid of the latest row of its (sym; venue) run at or before it that passes, null if none; written with the rid by the same three
/ writers (io_hdb.q, uqs_row_ids.q, `uqs data check --apply`). A reference variant whose SELECT asks for a two-sided book reads it
/ at the book the search found and then at that rid: two indexed reads, never a scan of the window.
.qetl.plant.condition[`market_data;`two_sided;"(not null bid) & not null ask"];

/ The flat columns of market_data rows: the ladders' level 0 as bid and ask, and a null rid; the ONE place a mapping gets them.
/ @param rows market_data rows with the four ladders
/ @return the rows with bid, ask (float), rid (long) and each condition's pointer (long, null until the partition is sorted) as their last columns
/ @eg .qetl.plant.with_flat[([] bid_prices:enlist 1.1 1.09; bid_sizes:enlist 1e6 1e6; ask_prices:enlist `float$(); ask_sizes:enlist `float$())]`bid  ->  enlist 1.1
.qetl.plant.with_flat:{[rows]
    pc:.qetl.plant.pointer_cols`market_data;
    n:count rows;
    flat:$[n; .qf.mkt.top_sides rows; ([] bid:`float$(); ask:`float$())];
    rows,'flat,'flip (`rid,pc)!(1+count pc)#enlist n#0N}

/ Complete per-pair snapshots; level provenance stays aligned with prices and sizes. bid_kinds and ask_kinds say per level whether its size
/ adds to the others (`additive) or is a quote for its whole size, an alternative to them (`full): .qf.mkt.sweep_price_kinds.
.qetl.plant.superbook:([]time:`timestamp$(); sym:`g#`symbol$(); as_of:`timestamp$(); bid_prices:(); bid_sizes:(); bid_sources:(); bid_times:(); ask_prices:(); ask_sizes:(); ask_sources:(); ask_times:(); bid_kinds:(); ask_kinds:())
.qetl.plant.nested[`superbook;`bid_prices`bid_sizes`bid_sources`bid_times`ask_prices`ask_sizes`ask_sources`ask_times`bid_kinds`ask_kinds!"FFSPFFSPSS"];

/ Status snapshots, including active=0b to clear an earlier gross opportunity.
.qetl.plant.arbitrage:([]time:`timestamp$(); sym:`g#`symbol$(); as_of:`timestamp$(); active:`boolean$(); buy_source:`symbol$(); sell_source:`symbol$(); ask:`float$(); bid:`float$(); size:`float$(); gross_edge:`float$(); gross_profit:`float$())

/ Synthetic-versus-direct cross opportunities: one pair priced against a
/ route through others (EURJPY against EURUSD x USDJPY). `route` carries the
/ legs so a reader can see what to trade, and `skew` how far apart they were
/ quoted - a synthetic price is only as fresh as its stalest leg. Like
/ `arbitrage`, an append-only status history: read the latest row per sym
/ BEFORE filtering on active.
.qetl.plant.cross_arbitrage:([]time:`timestamp$(); sym:`g#`symbol$(); as_of:`timestamp$(); active:`boolean$(); direction:`symbol$(); route:(); direct_price:`float$(); synthetic_price:`float$(); size:`float$(); gross_edge:`float$(); gross_profit:`float$(); fully_filled:`boolean$(); skew:`timespan$())
.qetl.plant.nested[`cross_arbitrage;(enlist `route)!enlist "S"];

/ An audit trail of runtime configuration changes (.qetl.cfg.audit). `old` is
/ empty on a name's first observation, which is the row that says what the
/ process STARTED with. Values are -3! renderings, because one column has to
/ hold a timespan, a float and a symbol list. WHO made a change is not here:
/ join to TorQ's own usage log at the same timestamp, which records .z.u,
/ .z.a and the command text for every incoming query.
.qetl.plant.config_change:([]time:`timestamp$(); owner:`g#`symbol$(); name:`symbol$(); old:(); new:(); as_of:`timestamp$())
.qetl.plant.nested[`config_change;`old`new!"  "];

/ A deliberately "incorrectly-shaped" wide book: one scalar column per level
/ rather than vector columns, which is the shape real venue feeds arrive in
/ and the input src/market_data/book.q exists to fold.
/ .
/ ELEVEN LEVELS, and the columns are written out rather than generated. The
/ Python version built this string with a comprehension over
/ WIDE_BOOK_LEVELS; a generated schema is harder to read than the 22 lines
/ it saves, and a reader checking whether bids10 exists should be able to
/ look. The bids<n>/asks<n> naming is not free choice - it matches
/ .qf.mkt.derive_level_groups' prefix-plus-contiguous-digit-suffix
/ convention, which is what folds these into bid_prices/ask_prices.
.qetl.plant.wide_orderbook:([]time:`timestamp$(); sym:`g#`symbol$(); bids0:`float$();bids1:`float$();bids2:`float$();bids3:`float$();bids4:`float$();bids5:`float$();bids6:`float$();bids7:`float$();bids8:`float$();bids9:`float$();bids10:`float$();asks0:`float$();asks1:`float$();asks2:`float$();asks3:`float$();asks4:`float$();asks5:`float$();asks6:`float$();asks7:`float$();asks8:`float$();asks9:`float$();asks10:`float$())

/ vectorize1's output: wide_orderbook's bids*/asks* folded into vector columns by
/ .qf.mkt.book_from_wide_levels, then republished onto the tickerplant - an
/ ordinary database table flowing through rdb1/wdb1/hdb, not private state
/ on vectorize1's own process.
.qetl.plant.mkt_orderbook:([]time:`timestamp$(); sym:`g#`symbol$(); bid_prices:(); ask_prices:())
.qetl.plant.nested[`mkt_orderbook;`bid_prices`ask_prices!"FF"];

/ Every Kafka record a consumer delivered, undecoded - the ENVELOPE (#1481).
/ One row per DELIVERY, so a record the broker sent twice is here twice; that is
/ deliberate. This table is the audit trail the decoded tables are checked
/ against, and kafka_flow1 is what removes the repeats before they reach one.
/ .
/ `topic`, `partition` and `offset` are the record's coordinates, read off the
/ message by the consumer and never out of the payload, so a producer cannot
/ forge a replay into looking fresh. Together they are unique in the cluster;
/ `offset` alone is not - two topics both have an offset 5 on partition 0.
/ `msg_key` and `payload` are the characters as received. `broker_time` is the
/ broker's own timestamp (null when the producer set none): `time` says when
/ we heard, this says when the broker took it, and the difference is the lag.
/ .
/ Published by whatever holds the subscription - the q feed kafka_feed1, or the
/ legacy Python consumer. They are interchangeable on purpose: neither decodes.
.qetl.plant.kafka_message:([]time:`timestamp$(); topic:`g#`symbol$(); partition:`long$(); offset:`long$(); msg_key:(); broker_time:`timestamp$(); payload:())
.qetl.plant.nested[`kafka_message;`msg_key`payload!"CC"];

/ A Kafka record kafka_flow1 could not turn into a row (#1481): the record's
/ coordinates, key and payload exactly as received, why, and what the decoder
/ said. `reason` is one of
/   no_mapping     no kafka topic declaration names this topic
/   empty_payload  the record had no payload (a tombstone, or a producer bug)
/   malformed      not valid JSON, not an object, or a declared field absent or mistyped
/   mapping        decoded, but the topic's mapping refused the row
/ A record lands here INSTEAD of being dropped, and this table is read by
/ whoever is told the feed is quiet: the count by reason is the health of a topic.
.qetl.plant.kafka_dead_letter:([]time:`timestamp$(); topic:`g#`symbol$(); partition:`long$(); offset:`long$(); msg_key:(); broker_time:`timestamp$(); reason:`symbol$(); detail:(); payload:())
.qetl.plant.nested[`kafka_dead_letter;`msg_key`detail`payload!"CCC"];

/ Written by the external cryptorust recorder rather than by any
/ scripts/processes/torq_*.q process - see start_crypto_recorder. Carries `venue`
/ because a crypto book is venue-specific in a way an FX book here is not.
/ .
/ `time` is THIS stack's receipt stamp and `source_time` is the venue's own,
/ as for market_data and kafka_message. They were one column until the
/ two were found to be conflated: marks read `time` and published it AS
/ source_time, so the plant's clock reached a downstream consumer wearing the
/ venue's name, and no reader could tell them apart. cryptorust's BookUpdate
/ has carried the venue stamp all along - see kdb_market_data_recorder.rs.
.qetl.plant.crypto_book:([]time:`timestamp$(); source_time:`timestamp$(); venue:`g#`symbol$(); sym:`g#`symbol$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:())
.qetl.plant.nested[`crypto_book;`bid_prices`bid_sizes`ask_prices`ask_sizes!"FFFF"];

/ On-disk order (#3006): sym, venue, time with p# on sym, so each (sym, venue) is ONE contiguous run ascending by plant
/ `time` - what a "latest book of (sym, venue) at or before t" search needs, which an interleaved sym cannot offer short
/ of a scan or a multi-column aj. `time` is never null; `source_time` is null for Binance, so it cannot be the sort key.
/ Whether source_time also ascends within each run is reported by `uqs data check`, not assumed. TorQ's copy of this rule
/ is scripts/torqconfig/sort.csv.
.qetl.plant.sorting[`crypto_book;`sym`venue`time!`p``];

/ An LP's order book as a feed of levels, one row per level: what market_data_from_book_levels reads
/ (src/etl/transforms/fx_source_adapters.q takes its input schema from this table).
/ category and settle say which levels are full-amount spot liquidity; venue must be declared full_amount in .qetl.venue.ladder_sources.
.qetl.plant.book_levels:([]time:`timestamp$(); ts:`timestamp$(); instrument:`symbol$(); venue:`symbol$(); category:`symbol$(); settle:`symbol$(); side:`symbol$(); lvl:`long$(); px:`float$(); qty:`float$())
.qetl.plant.sorting[`book_levels;(enlist `time)!enlist `];

/ crypto_book_1s1's output (#1222): the LAST book state per (venue, sym) per
/ second, bucketed on the venue's source_time, not the plant's `time`. One row
/ per window [bar_start, bar_start+1s) that saw an update; a second with none has
/ no row (no forward fill). source_time is the last update's own stamp, so a
/ reader can see how stale the snapshot is inside its second. `time` is the
/ plant's, on publication; the backfill twin writes the window's end.
.qetl.plant.crypto_book_1s:([]time:`timestamp$(); venue:`g#`symbol$(); sym:`g#`symbol$(); bar_start:`timestamp$(); source_time:`timestamp$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:())
.qetl.plant.nested[`crypto_book_1s;`bid_prices`bid_sizes`ask_prices`ask_sizes!"FFFF"];

/ book_liquidity_1m1's output (#1397): what each provider's FX book could fill
/ at each requested size, averaged over the book snapshots of one minute. One
/ row per (sym, venue, settlement, category, req_size) per window
/ [bar_start, bar_start+1m), cut on the book's source_time; a minute with no
/ snapshot has no row. The averages are over SNAPSHOTS, each weighing the same,
/ not over time. bid_price/ask_price average only the snapshots that priced the
/ side (bid_obs/ask_obs of the `snapshots`), bid_qty/ask_qty over all of them, and
/ the full ratios are the share of all snapshots that filled req_size completely
/ - the semantics are in docs/reference/book-liquidity.md. settlement and
/ category are the eligibility dimensions of the liquidity_book contract:
/ `unspecified` while market_data, which cannot say, is the venue. `time` is
/ the plant's, on publication; the backfill twin writes the window's end.
.qetl.plant.book_liquidity_1m:([]time:`timestamp$(); sym:`g#`symbol$(); venue:`symbol$(); settlement:`symbol$(); category:`symbol$(); req_size:`float$(); bar_start:`timestamp$(); snapshots:`long$(); bid_obs:`long$(); ask_obs:`long$(); bid_price:`float$(); ask_price:`float$(); bid_qty:`float$(); ask_qty:`float$(); bid_full_ratio:`float$(); ask_full_ratio:`float$())

/ Simulated fills from cryptorust's OMS. Distinct from crypto_trades below,
/ which carries real fills: conflating simulated and real execution in one
/ table is how a P&L number stops meaning anything.
.qetl.plant.crypto_sim_fills:([]time:`timestamp$(); sym:`g#`symbol$(); side:`long$(); price:`float$(); size:`float$(); realized_delta_pnl:`float$())

/ Real fills, via cryptorust's get_recent_real_fills. Normalised to the
/ trades shape below - side as a long, not the raw "buy"/"sell" string - so
/ execution analytics reads one convention.
/ .
/ source_time (#1936) is the VENUE's own time for the fill (binance trade.time,
/ bybit execTime, hyperliquid data.time), sent by the recorder right after the
/ `time` that .u.upd stamps; `time` is when the plant received it, which for a
/ POLLED feed trails the trade by up to a poll interval. It is null where the
/ recorder predates the column or the venue gave no time - and in every HDB
/ partition written before it existed: the history fill adds the column as null
/ (scripts/hdb/fill.q), never as a copy of `time`, because a
/ receipt time written into a venue-time column is exactly the lie the clock
/ rule (#1923) refuses. The executions mapping reads a null source_time as
/ "no venue stamp" and falls back to `time` on the `receipt clock.
.qetl.plant.crypto_trades:([]time:`timestamp$(); source_time:`timestamp$(); sym:`g#`symbol$(); venue:`symbol$(); side:`long$(); price:`float$(); size:`float$(); fee:`float$(); fee_ccy:`symbol$(); fill_id:())
.qetl.plant.nested[`crypto_trades;(enlist `fill_id)!enlist "C"];

/ Every public trade a venue printed, with its aggressor (#3013): the MARKET's flow, published by
/ cryptorust's kdb-market-data-recorder when its `trades_table` names this table. Never our own
/ fills - those are crypto_trades - so the two are never summed. `time` is this stack's receipt
/ stamp; `source_time` is the venue's own stamp of the trade, null where the venue gave none (never
/ the local clock written under the venue's name, as crypto_book's is not). side is the AGGRESSOR:
/ +1 a buy lifted the offer, -1 a sell hit the bid, 0 the venue does not say - never defaulted to a
/ direction, because a markout signed by a guess is a wrong number that looks right. trade_id is the
/ venue's own id, a string and never a symbol (#3010: an id that never repeats would grow the sym
/ file with every row); it is unique only within a venue and symbol on some venues. Sorted by sym,
/ venue, source_time with p# on sym: a trade's books are looked up by sym, and the venue-weighted
/ anti_spoof reference (#3017) sums the volume that traded in a window ending at a book's source_time,
/ so it refuses trades not ascending on that clock. A trade with no source_time (null) sorts first in
/ its run: the sort is a placement, and the scoring reads only trades that carry one.
.qetl.plant.crypto_public_trades:([]time:`timestamp$(); source_time:`timestamp$(); venue:`symbol$(); sym:`g#`symbol$(); side:`long$(); price:`float$(); size:`float$(); trade_id:())
.qetl.plant.nested[`crypto_public_trades;(enlist `trade_id)!enlist "C"];
.qetl.plant.sorting[`crypto_public_trades;`sym`venue`source_time!`p``];

/ The trades shape src/execution/execution.q's markout family consumes
/ (sym/time/side/price/pip_factor), so posbook1 reads
/ rows off this table with zero reshaping.
/ UNIQUE IDS ARE STRINGS (#3010): fill_id and request_id are nested
/ char columns, never symbols. A symbol column is enumerated against the HDB's sym file
/ and interned in every process's memory, forever; an id that never repeats grows both
/ with every row. They are strings and not guids because no source's ids are UUIDs: the
/ FX feed's are order numbers, crypto's are the venue's own text ("binance_spot-1"),
/ equity's are the broker's execution ids. An empty string is the null id. What to know
/ when handling one: a single id is a char vector, so compare with ~ never =; a column
/ of one-character ids built from literals collapses to a char vector, so enlist each.
/ scripts/gates/policy/symbol_ids.py refuses a new symbol column named like an id.
/ fill_id (#1080) is the fill's identity: unique per fill, so a keyed consumer
/ never collapses two fills that share a time, sym and price. Null in a
/ partition written before the column existed (uqs data check --apply adds it).
.qetl.plant.trades:([]time:`timestamp$(); sym:`g#`symbol$(); side:`long$(); price:`float$(); size:`float$(); pip_factor:`long$(); fill_id:())
.qetl.plant.nested[`trades;(enlist `fill_id)!enlist "C"];

/ posbook1's output: weighted-average-cost positions, republished onto the
/ tickerplant like mkt_orderbook rather than kept as process-private state.
.qetl.plant.position:([]time:`timestamp$(); sym:`g#`symbol$(); qty:`float$(); avg_price:`float$(); realized_pnl:`float$(); mark_price:`float$(); unrealized_pnl:`float$(); total_pnl:`float$())

/ posbook1's book as a day opens (#943): published at end of day into the
/ new day's log, and restored from by a restart's replay, so positions carry
/ across days and a restart agrees with a process left running. carried_to is
/ the plant time of the last batch the book had applied (#1015).
.qetl.plant.position_open:([]time:`timestamp$(); sym:`g#`symbol$(); qty:`float$(); avg_price:`float$(); realized_pnl:`float$(); carried_to:`timestamp$())

/ executions1's output: every fill the stack carries, as one tape (#885). The
/ `executions` normalizer (src/etl/streaming/executions.q) maps `trades`,
/ `crypto_trades` and the filled rows of `orders` onto this; posbook1 and
/ fxpositions1 read it and nothing else for fills, so desk exposure and P&L
/ net the same population. book and product are the desk's dimensions,
/ null for a fill that carries none. source_time is the source's own stamp,
/ `time` the plant's on the normalized row. Named `executions` because
/ `fills` is a q builtin.
/ .
/ clock (#1925) says whose clock source_time is - `venue (the venue stamped the
/ fill) or `receipt (this stack stamped it on arrival; a polled feed has no
/ venue stamp) - and every mapping sets it; see market_data above for why, for
/ `unknown, and for the column being last.
.qetl.plant.executions:([]time:`timestamp$(); source_time:`timestamp$(); sym:`g#`symbol$(); venue:`symbol$(); side:`long$(); size:`float$(); price:`float$(); fee:`float$(); fee_ccy:`symbol$(); fill_id:(); book:`symbol$(); product:`symbol$(); clock:`symbol$())
.qetl.plant.nested[`executions;(enlist `fill_id)!enlist "C"];

/ exec_bars1's output: time bars of `executions` (#946), one row per sym per
/ window [bar_start, bar_start+width), on the fill's source_time. open and close
/ are the first and last fill by source_time, vwap is size-weighted, volume the
/ summed size. A window with no fills has no row. `time` is the plant's, on
/ publication; the backfill twin writes the window's end.
.qetl.plant.exec_bar:([]time:`timestamp$(); sym:`g#`symbol$(); bar_start:`timestamp$(); open:`float$(); high:`float$(); low:`float$(); close:`float$(); volume:`float$(); vwap:`float$(); trades:`long$())

/ order_quality1's output: rolling order outcomes per book (#1224), one row per
/ book per window length per publication. window is the length (1m, 5m, 1h),
/ as_of the instant the window ends at, (as_of-window, as_of] on the order's
/ time. n_orders counts the orders in it, n_filled and n_rejected how many
/ ended filled and rejected; fill_ratio and reject_ratio are their shares of
/ n_orders, null when the book had no order in the window (a book that traded in
/ the last hour but not the last minute publishes 0 and null for the minute,
/ not a rate of 0). A book with no order in the last hour has no row.
.qetl.plant.order_quality:([]time:`timestamp$(); book:`g#`symbol$(); window:`timespan$(); as_of:`timestamp$(); n_orders:`long$(); n_filled:`long$(); n_rejected:`long$(); fill_ratio:`float$(); reject_ratio:`float$())

/ fx_orders_feed's output: order flow, one row per order in its final status, half of which never becomes a fill.
/ Wider than `trades` because a position keyed on more than sym needs the
/ dimensions to arrive with the order. The executions normalizer keeps the
/ filled ones, by order_status.
.qetl.plant.orders:([]time:`timestamp$(); order_id:`long$(); sym:`g#`symbol$(); book:`symbol$(); product:`symbol$(); side:`long$(); size:`float$(); price:`float$(); order_status:`symbol$())

/ fxpositions1's snapshot: net exposure per (sym, book, product), the
/ whole book on every timer tick rather than only what moved.
.qetl.plant.fx_position:([]time:`timestamp$(); sym:`g#`symbol$(); book:`symbol$(); product:`symbol$(); base_qty:`float$(); quote_qty:`float$(); fill_count:`long$(); break_even:`float$())

/ fxpositions1's book as a day opens (#943), as position_open is posbook1's.
.qetl.plant.fx_position_open:([]time:`timestamp$(); sym:`g#`symbol$(); book:`symbol$(); product:`symbol$(); base_qty:`float$(); quote_qty:`float$(); fill_count:`long$(); carried_to:`timestamp$())

/ fxpositions1's alerts: one row per limit newly crossed, throttled so a
/ standing breach does not republish on every tick.
.qetl.plant.fx_limit_breach:([]time:`timestamp$(); sym:`g#`symbol$(); book:`symbol$(); product:`symbol$(); metric:`symbol$(); observed:`float$(); cap:`float$(); severity:`symbol$(); utilisation:`float$())

/ ------------------------------------------------- declared, not yet produced
/ .
/ Six shapes for parts of an eFX system this tree has not built. They came
/ from env/, which carried them as `.envschema` reference scaffolding that
/ nothing loaded and no lane ran; env/ was deleted because three of its
/ eleven tables named real tickerplant tables while disagreeing with them on
/ columns, and a reference model that contradicts the real thing is worse
/ than none. These six had no counterpart, so they are kept - here, in the
/ one file that declares what the tickerplant carries, rather than in a
/ second model beside it.
/ .
/ THEY ARE THE ONLY TABLES HERE WITH NO PRODUCER, in-tree or external, and
/ that is a deliberate exception rather than an oversight. Every other table
/ in this file is published by a process, by cryptorust's recorder or by a
/ Python feed handler. These are declared so the shape is agreed and
/ reviewable before anything fills them - which is the trade being made
/ against `pipeline-philosophy.md` §3, "nothing exists that does nothing".
/ .
/ What each still needs, so the gap is legible rather than implied:
/ .
/   ccy_exposure     .qf.port.ccy_exposure_in already computes this. Needs a job
/                    that runs it over `position` and `market_data` and
/                    publishes the result - the nearest of the six.
/   reference_data   .qf.px.ccy_pair_legs already derives base/quote. Needs a
/                    loader, and a decision on where the static data lives.
/   connections      VENUE connections, not process ones: .qetl.hb and
/                    `uqs status` already answer process liveness, and this
/                    must not become a second spelling of that.
/   predictions      needs a model. Nothing in this tree produces one.
/   order_routing    needs a router. Nothing in this tree routes.
/   economic_calendar needs an external data source and a licence for it.
/ .
/ `time` first in every one of them, including where env/ used `ts`: the
/ tickerplant's .u.upd requires the first column to be literally `time`, so a
/ shape that disagrees could never be published even once something produced
/ it.

/ Model output, one row per (time, sym, horizon_ms, model). horizon_ms
/ matches the horizon convention markout_at_horizons uses.
.qetl.plant.predictions:([]time:`timestamp$(); sym:`g#`symbol$(); horizon_ms:`long$(); model:`symbol$(); predicted_mid:`float$(); confidence:`float$())

/ Net exposure per currency at an instant, revalued into one reporting
/ currency - .qf.port.ccy_exposure_in's ccy, amount and reporting_amount, with
/ the time and the reporting currency it was computed against.
.qetl.plant.ccy_exposure:([]time:`timestamp$(); ccy:`g#`symbol$(); amount:`float$(); reporting_ccy:`symbol$(); reporting_amount:`float$())

/ Static instrument reference, one row per pair. base_ccy/quote_ccy are
/ .qf.px.ccy_pair_legs' field names, so a row here feeds it unchanged.
.qetl.plant.reference_data:([]time:`timestamp$(); sym:`g#`symbol$(); base_ccy:`symbol$(); quote_ccy:`symbol$(); pip_factor:`long$(); min_size:`float$(); active:`boolean$())

/ Routing decisions, one row per (order, venue). NOT 1:1 with `orders` - an
/ order can split across venues, which is the whole reason this is its own
/ table rather than columns on that one.
.qetl.plant.order_routing:([]time:`timestamp$(); order_id:`long$(); venue:`symbol$(); routed_size:`float$(); routing_reason:`symbol$())

/ Venue connection registry - one row per venue link, not per process.
/ Process liveness is .qetl.hb's heartbeat and `uqs status`; this is the
/ upstream side, which nothing in this tree talks to yet.
.qetl.plant.connections:([]time:`timestamp$(); venue:`g#`symbol$(); host:`symbol$(); port:`long$(); status:`symbol$(); last_heartbeat:`timestamp$())

/ Scheduled macro releases, one row per event. `actual` is null until the
/ event fires, which is what distinguishes a forecast row from a fired one.
.qetl.plant.economic_calendar:([]time:`timestamp$(); event_id:`long$(); ccy:`symbol$(); event_name:`symbol$(); importance:`symbol$(); forecast:`float$(); previous:`float$(); actual:`float$())

/ duckdb_deals_backfill1's target: one mock FX deal read from DuckDB over ODBC.
/ deal_time is when it was dealt; time, as on every plant table, is the plant's.
.qetl.plant.duckdb_deals:([]time:`timestamp$(); deal_time:`timestamp$(); deal_id:`long$(); sym:`g#`symbol$(); side:`long$(); notional:`float$(); rate:`float$())

/ One client FX trade, decoded by kafka_flow1 from a Kafka record on the `uqf.client.flow`
/ topic (#1481). `topic`, `partition` and `offset` are the record's coordinates: they travel
/ with the row so a restart can tell which records it already handled, and so any row
/ can be traced to the exact record it came from. `broker_time` is the broker's clock.
.qetl.plant.client_flow:([]time:`timestamp$(); broker_time:`timestamp$(); sym:`g#`symbol$(); side:`long$(); qty:`float$(); price:`float$(); client:`symbol$(); deal_id:`long$(); topic:`symbol$(); partition:`long$(); offset:`long$())

/ rebuild_positions' output (a reaction on demo_deals): the net notional per
/ pair for each published window, written through demo_deals_backfill's own
/ IO manager - so into the HDB under `uqs job backfill`. `time` is the window's
/ start, which is what the HDB writer partitions by.
.qetl.plant.deal_positions:([]time:`timestamp$(); sym:`g#`symbol$(); bar_start:`timestamp$(); net_notional:`float$(); deals:`long$())

/ hdb_transfer_backfill1's target: one row per trade copied from another kdb+ HDB
/ (source hdb_transfer), as the source holds it plus its notional, price*size in the
/ pair's quote currency.
.qetl.plant.trades_copy:([]time:`timestamp$(); trade_id:`long$(); sym:`g#`symbol$(); price:`float$(); size:`long$(); side:`long$(); notional:`float$())

/ crypto_markout1's output (#1936): the crypto markout dataset of the markout contract
/ (docs/architecture/markout-contract.md), one row per execution, horizon and component, in
/ the contract's 22 core columns (in order, with kind and step after horizon) and the crypto
/ measures after them. kind is `total (the markout against the best mid across venues) or
/ `execution (the move from the fill to the reference at the fill); step is 0 for both, so
/ (venue; sym; fill_id; horizon; kind; step) is a key with no nulls. move is the row's signed move in
/ price units and positive means the market moved in the fill's favour. markout_bps is
/ 10000*move%price. fee_quote is the fill's fee in the QUOTE currency (null when it cannot be
/ valued without a rate), fee_bps that as a share of notional, and markout_net_bps what the fill
/ earned after it - on the `total row only, null elsewhere and null whenever fee_bps is. `clock
/ is the execution's, and so every reference's. config_id names the configuration snapshot the row was
/ produced under (horizons, max_age, report_ccy, rate_timing, rates, contract_version, the domain's rules
/ revision - src/etl/core/config_snapshot.q, #1999): a row no longer repeats report_ccy, rate_timing or
/ contract_version. crossed_ref is 1b when the reference was crossed (best bid above best ask, across the quote group's
/ routes or in a single book) at t0 or at the horizon: a caveat on a priced row, never a status (#3476). Replaces crypto_execution_quality.
.qetl.plant.crypto_markout:([]time:`timestamp$(); source_time:`timestamp$(); clock:`symbol$(); venue:`symbol$(); fill_id:(); sym:`g#`symbol$(); side:`long$(); size:`float$(); horizon:`timespan$(); kind:`symbol$(); step:`long$(); price:`float$(); quote_ccy:`symbol$(); ref_t0:`float$(); ref_t1:`float$(); move:`float$(); quote_amount:`float$(); rate:`float$(); rate_source:`symbol$(); rate_sym:`symbol$(); rate_time:`timestamp$(); report_amount:`float$(); markout_mid:`float$(); markout_spread:`float$(); markout_vol:`float$(); measure_status:`symbol$(); status:`symbol$(); config_id:`symbol$(); crossed_ref:`boolean$(); markout_bps:`float$(); fee_quote:`float$(); fee_bps:`float$(); markout_net_bps:`float$())
.qetl.plant.nested[`crypto_markout;(enlist `fill_id)!enlist "C"];

/ crypto_trade_markout1's output (#3013): crypto_markout's dataset over PUBLIC trades, not our fills - one row
/ per trade, horizon and component, in the same long layout, with the aggressor as the side and no fee
/ (fee_quote and fee_bps are 0, so markout_net_bps equals markout_bps on `total: a public trade carries no fee of ours). fill_id is the public trade's own id, a string, and (venue; sym; fill_id;
/ horizon; kind; step) is the key - a venue numbers its trades per symbol (#3149). A trade whose aggressor the venue did not report (side 0) is not scored with
/ a guessed sign: its rows carry side 0, status `unknown_side and null move, amounts and bps (the references stay). Kept apart from crypto_markout, whose
/ rows are our own executions - a mean over both is a number about neither.
.qetl.plant.crypto_trade_markout:([]time:`timestamp$(); source_time:`timestamp$(); clock:`symbol$(); venue:`symbol$(); fill_id:(); sym:`g#`symbol$(); side:`long$(); size:`float$(); horizon:`timespan$(); kind:`symbol$(); step:`long$(); price:`float$(); quote_ccy:`symbol$(); ref_t0:`float$(); ref_t1:`float$(); move:`float$(); quote_amount:`float$(); rate:`float$(); rate_source:`symbol$(); rate_sym:`symbol$(); rate_time:`timestamp$(); report_amount:`float$(); markout_mid:`float$(); markout_spread:`float$(); markout_vol:`float$(); measure_status:`symbol$(); status:`symbol$(); config_id:`symbol$(); crossed_ref:`boolean$(); markout_bps:`float$(); fee_quote:`float$(); fee_bps:`float$(); markout_net_bps:`float$())
.qetl.plant.nested[`crypto_trade_markout;(enlist `fill_id)!enlist "C"];

/ eq_markout1's output (#1981): the equity markout dataset of the markout contract
/ (docs/architecture/markout-contract.md), one row per execution, horizon and component, in
/ the contract's 22 core columns (in order, with kind and step after horizon) and the equity
/ measure after them. kind is `total (the markout against the mid of the venue's book at the
/ horizon) or `execution (the move from the fill to the reference at the fill); step is 0 for both,
/ so (venue; sym; fill_id; horizon; kind; step) is a key with no nulls. move is the row's signed move
/ in price units and positive means the market moved in the fill's favour. markout_bps is
/ 10000*move%price. A pair whose horizon crosses or lands on the session close, a fill outside
/ every session and a pair across a halt are `unavailable: the move is null, never an overnight gap.
/ `clock is the execution's, and so every reference's. config_id names the configuration snapshot
/ the row was produced under (horizons, max_age, report_ccy, rate_timing, the sessions and halts,
/ the domain's rules revision - src/etl/core/config_snapshot.q, #1999).
.qetl.plant.eq_markout:([]time:`timestamp$(); source_time:`timestamp$(); clock:`symbol$(); venue:`symbol$(); fill_id:(); sym:`g#`symbol$(); side:`long$(); size:`float$(); horizon:`timespan$(); kind:`symbol$(); step:`long$(); price:`float$(); quote_ccy:`symbol$(); ref_t0:`float$(); ref_t1:`float$(); move:`float$(); quote_amount:`float$(); rate:`float$(); rate_source:`symbol$(); rate_sym:`symbol$(); rate_time:`timestamp$(); report_amount:`float$(); markout_mid:`float$(); markout_spread:`float$(); markout_vol:`float$(); measure_status:`symbol$(); status:`symbol$(); config_id:`symbol$(); markout_bps:`float$())
.qetl.plant.nested[`eq_markout;(enlist `fill_id)!enlist "C"];

/ last_value1's output: one row per change to a sym's latest top of book - the current
/ price of a sym is its last row (`select by sym from last_value`). A crypto sym's row is
/ the best bid and ask across live venues, with venue `venues.
.qetl.plant.last_value:([]time:`timestamp$(); sym:`g#`symbol$(); market:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); mid:`float$())

/ fxmarkout1's output (#1395): the normalized FX markout calculation, one row per execution,
/ horizon and component. kind is `total (the markout against the reference mid), `execution (the
/ execution residual), `leg (a cross leg's allocation, step 1 upward) or `residual (what the
/ allocation left over); step is 0 for every kind but a leg, so (venue; sym; fill_id; horizon; kind; step)
/ is a key with no nulls. pips are signed so positive means the market moved in the execution's
/ favour; price_t0 and price_t1 are per kind - see src/etl/transforms/fx_domain.q. The columns of the markout
/ contract (docs/architecture/markout-contract.md) keep their relative order, with FX's own between them (#1935):
/ clock is whose clock source_time is, quote_ccy what price is in, move the signed move in price units, and
/ report_amount the move's money in the snapshot's report_ccy, null when no rate is declared (status `no_rate).
/ config_id names the configuration snapshot (report_ccy, rate_timing, contract_version, horizons, ...) the row was
/ produced under; the rows no longer repeat those three (#1999).
.qetl.plant.fx_markout:([]time:`timestamp$(); source_time:`timestamp$(); clock:`symbol$(); venue:`symbol$(); fill_id:(); sym:`g#`symbol$(); side:`long$(); size:`float$(); horizon:`timespan$(); kind:`symbol$(); step:`long$(); leg:`symbol$(); invert:`boolean$(); price:`float$(); price_t0:`float$(); price_t1:`float$(); quote_ccy:`symbol$(); ref_t0:`float$(); ref_t1:`float$(); move:`float$(); pips:`float$(); pip_factor:`long$(); pip_value:`float$(); quote_amount:`float$(); rate:`float$(); rate_source:`symbol$(); rate_sym:`symbol$(); rate_time:`timestamp$(); report_amount:`float$(); markout_mid:`float$(); markout_spread:`float$(); markout_vol:`float$(); measure_status:`symbol$(); status:`symbol$(); config_id:`symbol$(); version:`symbol$())
.qetl.plant.nested[`fx_markout;(enlist `fill_id)!enlist "C"];

/ fxmarkoutwide1's output (#1395): fx_markout in a row per (venue; sym; fill_id; horizon) - the markout,
/ the execution residual and the reconciling residual side by side, and up to three legs in route
/ order with their inversion and allocation. status is `ok, `partial (priced but a component is not),
/ `unavailable (not priced) or `unreconciled (the legs do not add up); it carries the contract's
/ columns for the total (move, quote_amount, report_amount, the rate) like the long layout (#1935).
.qetl.plant.fx_markout_wide:([]time:`timestamp$(); source_time:`timestamp$(); clock:`symbol$(); venue:`symbol$(); fill_id:(); sym:`g#`symbol$(); side:`long$(); size:`float$(); horizon:`timespan$(); pip_factor:`long$(); pip_value:`float$(); price:`float$(); quote_ccy:`symbol$(); ref_t0:`float$(); ref_t1:`float$(); move:`float$(); total_pips:`float$(); execution_pips:`float$(); residual_pips:`float$(); leg1:`symbol$(); leg1_invert:`boolean$(); leg1_pips:`float$(); leg2:`symbol$(); leg2_invert:`boolean$(); leg2_pips:`float$(); leg3:`symbol$(); leg3_invert:`boolean$(); leg3_pips:`float$(); quote_amount:`float$(); rate:`float$(); rate_source:`symbol$(); rate_sym:`symbol$(); rate_time:`timestamp$(); report_amount:`float$(); markout_mid:`float$(); markout_spread:`float$(); markout_vol:`float$(); measure_status:`symbol$(); status:`symbol$(); config_id:`symbol$(); version:`symbol$())
.qetl.plant.nested[`fx_markout_wide;(enlist `fill_id)!enlist "C"];
/ order_outcomes1's output: the normalized order-outcome contract (#1396), the one
/ shape order_quality1 reads whatever OMS an order came from. One row per STATUS
/ EVENT an oms reported, not per order: `source_time` is the source's own stamp
/ (`time` is the plant's receipt of the normalized row and is never an event
/ time), `oms` + `request_id` is the identity of one request attempt - a
/ request_id is unique only within its oms, so the pair is the key - and
/ `outcome` is `filled, `rejected or `cancelled (terminal: the request ended),
/ `unresolved (a non-terminal update: new, partial fill, amended) or `unmapped (a
/ status code the adapter does not know, or a row without an id). `source_status`
/ is the source's own code, verbatim. book, product and venue are the grouping
/ dimensions and are null where the source gives none: venue is never inferred.
.qetl.plant.order_outcomes:([]time:`timestamp$(); source_time:`timestamp$(); oms:`symbol$(); request_id:(); source_status:`symbol$(); outcome:`symbol$(); book:`symbol$(); product:`symbol$(); venue:`symbol$())
.qetl.plant.nested[`order_outcomes;(enlist `request_id)!enlist "C"];

/ demo_deals_feed1's output: one dealt trade from the demo_deals source - its id, the
/ time it was dealt, the pair, the side, the notional and the rate - the same rows
/ demo_deals_backfill windows into this dataset, which `uqs job check demo_deals` compares.
.qetl.plant.demo_deals:([]time:`timestamp$(); deal_id:`long$(); deal_time:`timestamp$(); sym:`g#`symbol$(); side:`long$(); notional:`float$(); rate:`float$())
/ Each deal is one fact and the dataset never revises one, so the feed and the
/ backfill are equivalent when they return the same deals, each the same number of times.
.qetl.plant.equivalence[`demo_deals;`events];

/ hdb_flow_segment_backfill1's target (#3014): the segment each entity of a window was assigned, one row per entity (a trade, or a
/ venue or sym of many). The entity is the segmentation's (entity); its key columns are venue and fill_id for a trade, and null where the
/ entity has none. segment is the model's number for it, label the name that segment earned (informed, uninformed, fast_reverting,
/ noise, mixed - or a declared one), distance the distance from the entity's features to its centroid in the model's standardised space
/ (null for a rule-based model), margin how much nearer that centroid is than the next, and confidence 1 - nearest/second, in [0,1].
/ n_trades is the trades inside the window that count toward it and notional their size. size_log and aggressor are the entity's
/ features of those names, and curve_end, curve_peak and curve_retain its markout curve's end, furthest move and the share of that
/ move still there at the last horizon, in bps over the volatility estimate; each is null when the segmentation lacks the feature.
/ bar_start is the start of the window assigned and fit_to the end of the window the model was fitted on, which is never after it - no
/ row is assigned by a model that saw its own window. source_time is the entity's (its last trade's) and `time` the earliest its
/ markouts could all be known: source_time plus the furthest horizon. model_id names the fitted model's write-once snapshot (its
/ centroids and standardisation, flow_model_...), and config_id the segmentation's (flow_segmentation_...): a changed feature, window,
/ model or label is a different id. src/etl/core/segment_*.q. fill_id is the trade's id, a string (#3010).
.qetl.plant.flow_segment:([]time:`timestamp$(); source_time:`timestamp$(); venue:`symbol$(); fill_id:(); sym:`g#`symbol$(); entity:`symbol$(); bar_start:`timestamp$(); fit_to:`timestamp$(); segment:`long$(); label:`symbol$(); distance:`float$(); margin:`float$(); confidence:`float$(); n_trades:`long$(); notional:`float$(); size_log:`float$(); aggressor:`float$(); curve_end:`float$(); curve_peak:`float$(); curve_retain:`float$(); model_id:`symbol$(); config_id:`symbol$())
.qetl.plant.nested[`flow_segment;(enlist `fill_id)!enlist "C"];

/ reference_price1's output, and hdb_reference_price_backfill's (#3009): a reference price of one instrument at one instant, from market data
/ alone (src/etl/core/refprice.q). source_time is the instant the price is for; `time` is the plant's stamp. rule is the rule of the
/ definition's rule table that produced the row, config_id the definition's content-addressed version, definition its name. bid, ask and mid
/ are null where the rule's venues had no book within its staleness. Unkeyed: the key of an instant is (definition; sym; source_time), which
/ the backfill replaces on.
.qetl.plant.reference_price:([]time:`timestamp$(); source_time:`timestamp$(); sym:`g#`symbol$(); definition:`symbol$(); bid:`float$(); ask:`float$(); mid:`float$(); rule:`symbol$(); config_id:`symbol$())

/ flow_segment_live1's output (#3045): flow_segment's rows, a trade at a time as its markouts arrive. A row is the segment the trade has under
/ the latest stored model given the horizons that have come in so far: published when the trade's segment is first known (never before its
/ first priced horizon), when a later horizon or a newer model changes it, and once more when its curve is complete. horizons is how many of the
/ model's horizons the assignment used and complete says whether that is all of them; distance, margin and confidence are over the coordinates
/ those horizons give, so a prefix's are not comparable to a complete curve's. A complete row is the row flow_segment holds for the same trade,
/ model and configuration. bar_start is the day of source_time and fit_to the end of the window the model was fitted on. The latest row per
/ (venue; sym; fill_id) is the trade's segment now. Unkeyed. model_id and config_id repeat (src/etl/core/segment_live.q).
.qetl.plant.flow_segment_live:([]time:`timestamp$(); source_time:`timestamp$(); venue:`symbol$(); fill_id:(); sym:`g#`symbol$(); entity:`symbol$(); bar_start:`timestamp$(); fit_to:`timestamp$(); segment:`long$(); label:`symbol$(); distance:`float$(); margin:`float$(); confidence:`float$(); n_trades:`long$(); notional:`float$(); size_log:`float$(); aggressor:`float$(); curve_end:`float$(); curve_peak:`float$(); curve_retain:`float$(); horizons:`long$(); complete:`boolean$(); model_id:`symbol$(); config_id:`symbol$())
.qetl.plant.nested[`flow_segment_live;(enlist `fill_id)!enlist "C"];

/ flow_segment_live1's second output (#3056): how far its live assignment has moved from the model's fit, one row per (model; interval) of the plant's clock.
/ interval_start and interval_end bound the interval the complete rows of flow_segment_live were published in; trades is how many there were. share_tv is the
/ total variation distance between the segments' shares of their notional and the model's fit-time shares (0 the same, 1 disjoint); distance_p50 and
/ distance_p90 are the distance to the assigned centroid's median and 90th percentile (nearest rank), and confidence its mean, each beside the fit's own
/ (fit_distance_p50, fit_distance_p90, fit_confidence - null for a model fitted before they were kept, and for a rule-based one). drifted is whether share_tv,
/ the ratio of the two 90th percentiles or the fall in confidence passed the job's declared threshold: a signal to refit early. An interval with too few
/ complete rows is not judged and has no row. `time` is the plant's. Unkeyed. model_id and config_id repeat (src/etl/core/segment_drift.q).
.qetl.plant.flow_segment_drift:([]time:`timestamp$(); interval_start:`timestamp$(); interval_end:`timestamp$(); model_id:`symbol$(); config_id:`symbol$(); trades:`long$(); share_tv:`float$(); distance_p50:`float$(); distance_p90:`float$(); fit_distance_p50:`float$(); fit_distance_p90:`float$(); confidence:`float$(); fit_confidence:`float$(); drifted:`boolean$())

/ flow_segment_stats1's output, and hdb_flow_segment_stats_backfill's (#3061): flow segmentation's statistics, one row (a cell) per interval of
/ the trades' source_time (bar_start, five minutes), model_id and config_id, segment and label, venue and sym. entities is how many trades the
/ cell holds - flow_segment's rows, or flow_segment_live's complete ones - trades their n_trades and notional their size; share and entity_share
/ are the cell's share of its interval's notional and entities under that model and configuration; confidence, curve_end, curve_peak and
/ curve_retain the means of its trades' (curve_retain skips a flat curve, which has none: retain_entities is how many trades it is the mean of, the weight a sum of cells needs). `time` is the plant's, or the interval's end for a backfill. Unkeyed: the key of a cell is
/ (bar_start; model_id; config_id; segment; label; venue; sym), which the backfill replaces on. model_id and config_id repeat
/ (src/etl/transforms/segment_cells.q).
.qetl.plant.flow_segment_stats:([]time:`timestamp$(); bar_start:`timestamp$(); model_id:`symbol$(); config_id:`symbol$(); segment:`long$(); label:`symbol$(); venue:`symbol$(); sym:`g#`symbol$(); entities:`long$(); trades:`long$(); notional:`float$(); share:`float$(); entity_share:`float$(); confidence:`float$(); curve_end:`float$(); curve_peak:`float$(); curve_retain:`float$(); retain_entities:`long$())

/ The execution benchmarks of #3067 (the library is .qf.exec.bench_*; the registry .qf.exec.bench_measures names each benchmark, its level, its unit
/ and its kind): one row per (feed; venue; sym; trade_id; benchmark), LONG, so adding a benchmark is a row and never a column. exec_benchmark_trades1
/ judges the public prints, exec_benchmark_fills1 our own fills, each once its horizon has passed; their twins re-derive any window from the HDB.
/ trade_time is the judged trade's own stamp (the venue's), and `time` the plant's, or trade_time plus the horizon for a twin. trade_id is the
/ print's id or our fill's fill_id - a string, as the trade carries it - and parent_id the parent order of a fill whose parent is known, empty
/ otherwise. `level` is the information the ROW carries (market for a print, fill for our fill, parent for a fill whose parent is known) and
/ `judged` the level the benchmark was judged at: the benchmark's own, where it applies to the row (a market benchmark of a fill is judged at
/ market, a parent benchmark of a fill with no known parent has no value and so no row). val is in `unit` (price, bps, ratio or sigma),
/ signed so that a cost is positive when it went against the trader; a benchmark a trade cannot support has no row, never a null.
/ model_id names the write-once snapshot (kind exec_cost_model) of the fitted coefficients a pretrade_cost value was computed under, null for
/ every other benchmark. feed (`trade or `fill) says which table the row was judged from: two live jobs and their twins write this table, each
/ clearing only its own feed's rows (the twins' partition_column). Unkeyed: the key is (feed; venue; sym; trade_id; benchmark), which the twins
/ replace on. model_id repeats (one per fit, a handful a day).
.qetl.plant.exec_benchmark:([]time:`timestamp$(); trade_time:`timestamp$(); sym:`g#`symbol$(); venue:`symbol$(); feed:`symbol$(); trade_id:(); parent_id:(); level:`symbol$(); judged:`symbol$(); benchmark:`symbol$(); val:`float$(); unit:`symbol$(); model_id:`symbol$())
.qetl.plant.nested[`exec_benchmark;`trade_id`parent_id!"CC"];

/ hdb_exec_benchmark_fit_backfill1's output (#3067): the pre-trade cost model fitted on our own fills' history, one row per sym. model_id is the
/ write-once snapshot (kind exec_cost_model) holding the coefficients, fit_from and fit_to the span of fills fitted on (fit_to exclusive: a
/ value is computed under a fit only for fills at or after it, never before), n_obs how many fills the fit used, and rmse and r2 how well it
/ explains them. A fit is made once a day. `time` is the start of the day fitted on, fit_to its end. Unkeyed: the key is (sym; fit_to), which
/ the job replaces on. model_id repeats (src/etl/transforms/exec_benchmark.q).
.qetl.plant.exec_benchmark_fit:([]time:`timestamp$(); sym:`g#`symbol$(); fit_from:`timestamp$(); fit_to:`timestamp$(); n_obs:`long$(); rmse:`float$(); r2:`float$(); model_id:`symbol$())
/ The volatility measures of #3064 (the library is .qf.mkt.vol_*; the registry .qf.mkt.vol_measures names each measure, its input and its unit): one
/ row per (sym; venue; window; as_of; measure), LONG, so adding a measure is a row and never a column. vol_measure1 and vol_measure_trades1 publish
/ it live (from market_data and crypto_public_trades), hdb_vol_measure_backfill1 and hdb_vol_measure_trades_backfill1 re-derive a window of it.
/ window is the length of the window that ended at as_of (30 seconds, 5 minutes, 1 hour) and value the measure over it, in the registry's unit and
/ never annualised; a measure a window cannot support has no row. venue is the market_data source or the trade's venue, or `all` for a measure over
/ a sym's venues or over several syms (sym is `all` for a basket). model_id names the write-once snapshot (kind vol_model) of the fitted parameters
/ a model measure was computed under, null for every other measure: a fitted value without its parameters could not be re-derived, so the row
/ says which. feed (`book or `trade) names the table the row was derived from: two live jobs and their twins write this table, each clearing
/ only its own feed's rows (the twins' partition_column). `time` is the plant's, or as_of for a twin. Unkeyed: the key is
/ (sym; venue; window; as_of; measure), which the twins replace on. model_id repeats (one per fit, a handful a day).
.qetl.plant.vol_measure:([]time:`timestamp$(); sym:`g#`symbol$(); venue:`symbol$(); window:`timespan$(); as_of:`timestamp$(); measure:`symbol$(); val:`float$(); model_id:`symbol$(); feed:`symbol$())

/ hdb_vol_fit_backfill1's output (#3064): the volatility models fitted on a trailing history, one row per (sym; venue; measure). model_id is the
/ write-once snapshot (kind vol_model) holding the fitted parameters, fit_from and fit_to the history it was fitted on (fit_to exclusive: the live
/ job uses a fit for windows ending at or after it, never before), n_obs how many mid changes the history held. A fit is made once a day.
/ `time` is the start of the day fitted on (the window's), fit_to its end. Unkeyed: the key is (sym; venue; measure; fit_to), which the job replaces on. model_id repeats (src/etl/transforms/vol_measure.q).
.qetl.plant.vol_fit:([]time:`timestamp$(); sym:`g#`symbol$(); venue:`symbol$(); measure:`symbol$(); fit_from:`timestamp$(); fit_to:`timestamp$(); n_obs:`long$(); model_id:`symbol$())

/ One FIX ExecutionReport (35=8) per row: an order's acknowledgement, fill, cancel, replace or reject as the venue's
/ drop copy reports it (#3091). The columns are the FIX tags, decoded by the one dialect declaration
/ (src/etl/core/fix_dialect.q): `exec_type` (150) as new, partial_fill, fill, canceled, replaced, rejected, expired,
/ pending_new, pending_cancel, trade or another FIX 4.4 ExecType (done_for_day, restated, trade_cancel, trade_correct, ...);
/ `ord_status` (39) in the same words, FIX 4.4's full set; `side` as +1/-1, the plant's convention;
/ the parent order's id in the tag the dialect names (`parent_id`). A tag the message did not carry is null or empty, never invented.
/ `source_time` is TransactTime (60) and `sending_time` SendingTime (52), the venue's; `time` is this stack's receipt.
/ The last four columns are the Kafka provenance contract (src/etl/core/kafka_topics.q): the record the row came from.
/ A file tail and the synthetic source publish through the same envelope, so their offsets are a line or sequence number
/ and a gap in one partition's offsets is a lost message. `broker_time` is null for a record that had no broker.
/ `receipt_time` (#3472) is the `time` of the kafka_message record the row was decoded from: this stack's receipt of the raw
/ record, before any decoder ran. It is the receipt order_latency measures to. `time` keeps its meaning (the plant's stamp of the
/ DECODED row; for a row hdb_order_events_backfill rebuilt, the record's own `time`), so a decoder's delay or backlog moves `time`
/ and never `receipt_time`. Null only for a record handed to the decoder with no `time` of its own. It is framework-supplied, like the
/ coordinates: a topic's mapping never returns it.
/ Published by dropcopy_decoder1; its HDB twin is hdb_order_events_backfill1.
.qetl.plant.order_events:([]time:`timestamp$(); source_time:`timestamp$(); sending_time:`timestamp$(); venue:`g#`symbol$(); sym:`g#`symbol$(); order_id:(); cl_ord_id:(); orig_cl_ord_id:(); parent_id:(); exec_id:(); exec_type:`symbol$(); ord_status:`symbol$(); side:`long$(); order_qty:`float$(); price:`float$(); last_qty:`float$(); last_px:`float$(); cum_qty:`float$(); leaves_qty:`float$(); avg_px:`float$(); fee:`float$(); fee_ccy:`symbol$(); text:(); topic:`symbol$(); partition:`long$(); offset:`long$(); broker_time:`timestamp$(); receipt_time:`timestamp$())
.qetl.plant.nested[`order_events;`order_id`cl_ord_id`orig_cl_ord_id`parent_id`exec_id`text!"CCCCCC"];

/ One row per child ORDER, from its creation to its end, built from order_events (#3092). An order is a chain of
/ ClOrdIDs: a replace gives the order a new one and names the old in OrigClOrdID, and the row follows the chain, so
/ `cl_ord_id` is the FIRST one and `order_id` the first the venue gave. `parent_id` links the child to its parent order.
/ A row is published when the order reaches a terminal state - `final_status` filled, canceled, rejected or expired -
/ and, at end of day, once for each order still working with `final_status` open and its `done_time` null. An order that
/ stays open across days therefore has an open row each day and one terminal row at the end; read the latest.
/ `created_time` is the first report (pending_new or new, or the reject), `ack_time` the report `new`. `filled_qty` is
/ the sum of the fills' last_qty, `avg_px` their quantity-weighted price, `fill_ids` their ExecIDs joined by commas (a comma or percent inside one as %2C or %25, #3429) -
/ the values of crypto_trades.fill_id. `reject_reason` is the reject's text. `violations` counts the illegal
/ transitions the order showed before it ended (a fill that disagrees with cum_qty, cum_qty going down); they are logged
/ as they happen, and one after the end is logged but cannot change a row already published.
/ Published by order_lifecycle1; its HDB twin is hdb_order_lifecycle_backfill1.
.qetl.plant.order_lifecycle:([]time:`timestamp$(); venue:`symbol$(); sym:`g#`symbol$(); order_id:(); cl_ord_id:(); parent_id:(); side:`long$(); order_qty:`float$(); price:`float$(); created_time:`timestamp$(); ack_time:`timestamp$(); first_fill_time:`timestamp$(); last_fill_time:`timestamp$(); done_time:`timestamp$(); final_status:`symbol$(); filled_qty:`float$(); avg_px:`float$(); n_fills:`long$(); n_replaces:`long$(); reject_reason:(); fill_ids:(); violations:`long$())
.qetl.plant.nested[`order_lifecycle;`order_id`cl_ord_id`parent_id`reject_reason`fill_ids!"CCCCC"];

/ The orders order_lifecycle1 is carrying, published at end of day and read back on a restart (the job's carry, #963).
/ One row per order still working at the end of the day: the job drops the orders that ended then, and a restart holds
/ what the running job does (#3429; a snapshot written before then also holds the day's ended orders, which a restart
/ drops). The columns are order_lifecycle's, then what the job needs to go
/ on: `okey` (venue and first ClOrdID as a symbol), `status` (its current state), `chain` (every ClOrdID the order has
/ had, comma-joined and encoded as fill_ids is), `cum_qty` (the last CumQty reported). `carried_to` is the plant time of the last batch applied.
/ Not a table to query: order_lifecycle is.
.qetl.plant.order_open:([]time:`timestamp$(); okey:`symbol$(); venue:`symbol$(); sym:`g#`symbol$(); order_id:(); cl_ord_id:(); parent_id:(); side:`long$(); order_qty:`float$(); price:`float$(); created_time:`timestamp$(); ack_time:`timestamp$(); first_fill_time:`timestamp$(); last_fill_time:`timestamp$(); done_time:`timestamp$(); status:`symbol$(); filled_qty:`float$(); avg_px:`float$(); n_fills:`long$(); n_replaces:`long$(); reject_reason:(); fill_ids:(); violations:`long$(); chain:(); cum_qty:`float$(); carried_to:`timestamp$())
.qetl.plant.nested[`order_open;`order_id`cl_ord_id`parent_id`reject_reason`fill_ids`chain!"CCCCCC"];

/ Order latency, one row per (bar_start, venue, metric): the distribution of how long an order's steps took at a venue over
/ the hour [bar_start, bar_start+1h) of the plant's `time` (#3093). Built from order_events and order_lifecycle by
/ order_latency_events1 and order_latency_orders1; their HDB twins are hdb_order_latency_events_backfill1 and
/ hdb_order_latency_orders_backfill1. The metrics, each a timespan from one stamp to another:
/ .   venue_to_receipt    order_events: `receipt_time` (our receipt of the raw record) minus `source_time` (TransactTime, the venue's clock), per report
/ .   sending_to_receipt  order_events: `receipt_time` minus `sending_time` (SendingTime), per report
/ .   submit_to_ack       order_lifecycle: `ack_time` minus `created_time`, per order that ended in the hour
/ .   ack_to_first_fill   order_lifecycle: `first_fill_time` minus `ack_time`, per order that ended in the hour
/ `source` names the table the metric is measured from, order_events or order_lifecycle: each twin fills one source's rows, so its
/ coverage and any `replace` are scoped to them and never touch the sibling's. A metric belongs to exactly one source.
/ Every row accounts for ALL its inputs: n_valid + n_missing + n_negative is the number of reports or orders the bar
/ measured. n_missing counts those lacking a stamp (never read as 0); n_negative those whose end stamp is before their
/ start, which is a clock problem - the two clocks disagree - kept out of the percentiles and buckets, counted here.
/ p50, p90 and p99 are NEAREST-RANK over the n_valid latencies (the ceil(p*n)-th smallest, so a percentile is a latency
/ that happened); max_latency the largest; all null when n_valid is 0. The last eight columns are a fixed-edge histogram of
/ the valid latencies, half-open: lt_100us is [0, 100us), lt_1ms [100us, 1ms), and so on up to ge_60s [60s, inf); they sum to
/ n_valid. A histogram is a row of fixed columns, not a list: a list column cannot be splayed, and one row per bucket would
/ multiply the table eightfold and break the one key (bar_start; venue; metric). Fixed columns also add: two bars' histograms
/ merge by summing, which percentiles cannot. `time` is the plant's on publication; a twin writes the bar's end.
.qetl.plant.order_latency:([]time:`timestamp$(); bar_start:`timestamp$(); venue:`g#`symbol$(); metric:`symbol$(); source:`symbol$(); n_valid:`long$(); n_missing:`long$(); n_negative:`long$(); p50:`timespan$(); p90:`timespan$(); p99:`timespan$(); max_latency:`timespan$(); lt_100us:`long$(); lt_1ms:`long$(); lt_10ms:`long$(); lt_100ms:`long$(); lt_1s:`long$(); lt_10s:`long$(); lt_60s:`long$(); ge_60s:`long$())

/ The tables with no `sym` column are sorted by `time` alone (#3264). Without a rule of their own TorQ's end-of-day sort applied its
/ `default` rows (sym with p#, then time) and failed on every one of them, leaving the partition unsorted; uqf's own finish already
/ sorted them by time (.qetl.io.sort_rule), so declaring that here changes nothing it writes and gives sort.csv a rule TorQ can apply.
{[t] .qetl.plant.sorting[t;(enlist `time)!enlist `]} each `config_change`kafka_message`kafka_dead_letter`order_quality`ccy_exposure`order_routing`connections`economic_calendar`order_outcomes`flow_segment_drift`order_latency;

/ What each job counted, one row per (process, job, name) that moved in a flush (#3597, src/etl/core/metrics.q). `delta` is a counter's
/ increase since its last flush (null for a gauge) and `current` its running total or the gauge's reading; `run_id` is the process's run,
/ so a restart's totals are never added to the last run's. `item` splits a series by a reason, venue or sym (null: the whole). Rows are published by the process itself on TorQ's timer, `time` is the plant's.
.qetl.plant.job_metrics:([]time:`timestamp$(); sym:`g#`symbol$(); job:`symbol$(); run_id:`long$(); name:`symbol$(); item:`symbol$(); delta:`float$(); current:`float$())
