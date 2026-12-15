/ hdb_vol_trades.q - the public trades the volatility measures are computed from, out of the local HDB (.qpipe.source.hdb_vol_trades, #3064).
/ .
/ hdb_vol_measure_trades_backfill re-derives vol_measure's trade rows from these with the live job's own statistic
/ (.qpipe.transform.vol_measure.trade_stats, through the rolling kind's cut). The shape and the reasons are hdb_vol_book's
/ (src/etl/sources/hdb_vol_book.q): the primary input `crypto_public_trades` is the window's, on source_time; `trades_before` the longest window before it, as
/ context; it is complete through the newest trade the HDB holds, capped by its newest partition's date (.qetl.mapped.held_cap, #3342). A trade has no ladder, so only its venue, sym, aggressor, price and size are read.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_VOL_TRADES=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture below
/ is used.

\d .

.qpipe.source.hdb_vol_trades.source_name:`hdb_vol_trades

.qpipe.source.hdb_vol_trades.columns:`source_time`venue`sym`side`price`size`trade_id`time
.qpipe.source.hdb_vol_trades.types:"pssjffCp"

.qpipe.source.hdb_vol_trades.time_column:`source_time

/ A venue's trade id is not unique across syms, and none is read: two trades can share an instant, so the key is not unique to a row.
.qpipe.source.hdb_vol_trades.row_key:`venue`sym`source_time

/ The supporting input: the trades before the window, read by the transform as `trades_before`.
.qpipe.source.hdb_vol_trades.supporting:enlist[`trades_before]!enlist .qetl.plant.columns[`crypto_public_trades;.qpipe.source.hdb_vol_trades.columns]

.qpipe.source.hdb_vol_trades.tz:`UTC

/ How far before a window its trades are read: the longest window published.
/ @return a timespan
/ @eg .qpipe.source.hdb_vol_trades.reach[]  ->  0D01
.qpipe.source.hdb_vol_trades.reach:{[] last .qpipe.transform.vol_measure.windows}

/ Venue time against the plant's `time` the HDB is partitioned by: see .qetl.io.venue_skew for the default and what a row beyond it costs.
.qpipe.source.hdb_vol_trades.skew:.qetl.io.venue_skew

/ The trades of [from_ts; to_ts), from the HDB, enumerated symbols decoded there.
/ What runs on the HDB: `query` sends it through .qetl.source.ipc, once for the window and once for the look-back before it.
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return the trades, by source_time
/ @private
.qpipe.source.hdb_vol_trades.rows:{[from_ts;to_ts;span]
    r:`source_time xasc select source_time, venue, sym, side, price, size, trade_id, time from `crypto_public_trades
        where date within span, source_time>=from_ts, source_time<to_ts;
    flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r}

/ The window's trades, and the longest window's worth before it.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `crypto_public_trades`trades_before!(the window's trades; the trades before it)
.qpipe.source.hdb_vol_trades.query:{[h;range_from;range_to]
    `crypto_public_trades`trades_before!(.qetl.source.ipc_span[h;.qpipe.source.hdb_vol_trades.rows;range_from;range_to;.qpipe.source.hdb_vol_trades.skew];
        .qetl.source.ipc_span[h;.qpipe.source.hdb_vol_trades.rows;range_from-.qpipe.source.hdb_vol_trades.reach[];range_from;.qpipe.source.hdb_vol_trades.skew])}

/ The instant through which the HDB holds the trades: its newest trade's source stamp, capped by its newest partition's date, -0Wp when it holds none.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the trades are present
/ @eg .qpipe.source.hdb_vol_trades.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:25.000000000
.qpipe.source.hdb_vol_trades.complete_through:{[h]
    .qetl.source.ipc_call[h;{[a] .qetl.mapped.newest_stamp[a;`source_time]};enlist `crypto_public_trades]}

/ The fixture's trades on 2026.09.17: sym X on venue V1, forty a second apart from 10:00:00, alternating aggressor, and one at 09:59:00.
/ @return `crypto_public_trades`trades_before!(...)
/ @eg count .qpipe.source.hdb_vol_trades.fixture[]`crypto_public_trades  ->  40
.qpipe.source.hdb_vol_trades.fixture:{[]
    px:100f+(0.25f*40#0 1 2 1 0 -1 0 1 3 2);
    t:([] source_time:2026.09.17D10:00:00.000000000+(1000000000*til 40); venue:40#`V1; sym:40#`X; side:40#1 -1; price:px; size:40#1f; trade_id:string til 40);
    t:update time:source_time from t;
    before:([] source_time:enlist 2026.09.17D09:59:00; venue:enlist `V1; sym:enlist `X; side:enlist 1; price:enlist 100f; size:enlist 1f; trade_id:enlist "b0"; time:enlist 2026.09.17D09:59:00);
    `crypto_public_trades`trades_before!(t;before)}

.qetl.source.define[.qpipe.source.hdb_vol_trades.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through!
    (.qpipe.source.hdb_vol_trades.source_name;`crypto_public_trades;.qpipe.source.hdb_vol_trades.time_column;.qpipe.source.hdb_vol_trades.row_key;.qpipe.source.hdb_vol_trades.columns;.qpipe.source.hdb_vol_trades.types;.qpipe.source.hdb_vol_trades.query;.qpipe.source.hdb_vol_trades.fixture;.qpipe.source.hdb_vol_trades.tz;.qpipe.source.hdb_vol_trades.supporting;.qpipe.source.hdb_vol_trades.complete_through)];

\d .
