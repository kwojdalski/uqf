/ vol_measure.q - the live volatility measures (.qpipe.job.vol_measure and .qpipe.job.vol_measure_trades, #3064).
/ .
/ Two rolling jobs, one table. vol_measure1 subscribes to `market_data` and publishes, per (sym; source), over the last 30 seconds, 5 minutes
/ and hour, every book, bar and cross measure of the registry (.qf.mkt.vol_measures) every 30 seconds; vol_measure_trades1 does the same for
/ the trade measures from `crypto_public_trades`. Both publish `vol_measure`: a long table, one row per (sym; venue; window; as_of; measure),
/ so a measure added to the registry is a row and not a column.
/ .
/ WHY TWO JOBS. The rolling kind (src/etl/core/rolling.q) reads ONE table: its transform takes one input, and the windows are cut on that
/ input's event time. A measure over books and a measure over trades are windows over two tables, so there are two jobs, each declaring the
/ tables it reads; they share every other decision (windows, lateness, period, the measure set, the fits) through one transform namespace
/ (src/etl/transforms/vol_measure.q) and never publish the same row - the `feed` column says which table a row came from, and each twin
/ clears only its own feed's rows.
/ .
/ NO ARITHMETIC HERE, OR THERE. Every value is .qf.mkt.vol_measure[name;window;params], the registry's one dispatcher, on a window cut to the
/ standard column vocabulary. The kind owns the windows' edges, the lateness, eviction, the restart and the midnight roll.
/ .
/ THE KIND: rolling (src/etl/core/rolling.q) - a statistic over the last N, as of now, at several lengths at once. Not bars: a window is
/ not a fixed bucket published once, and the series slides. Not a custom handler: nothing is held but the rows the kind buffers.
/ .
/ THE CLOCK: the book's `source_time` and the trade's `source_time` - the venue's own stamp - not the plant's `time`. A row with no source
/ stamp is dropped by the kind, and logged, as it has no window. The lateness (10 seconds) is how late after its stamp a row may be received
/ and still amend a window not yet published.
/ .
/ THE FITTED MODELS (garch, gjr, har, kalman, hawkes) are published for a key only once the daily fit job (hdb_vol_fit_backfill1) has stored a
/ fit for it, as a snapshot; the job reads the newest by fit end, the snapshot store being a file the fit job writes. See the transform.
/ .
/ On demand, never with the stack: it buffers an hour of every book, and a venue the stack does not record has nothing to measure.
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ The books the book feed reads, with the columns the kind adds. `source` is the market_data source (the venue).
.qpipe.job.vol_measure.book_rows:update window:`timespan$(), as_of:`timestamp$(), inside:`boolean$() from .qetl.plant.columns[`market_data;`source_time`sym`source`bid_prices`bid_sizes`ask_prices`ask_sizes]

/ The trades the trade feed reads, with the columns the kind adds.
.qpipe.job.vol_measure_trades.trade_rows:update window:`timespan$(), as_of:`timestamp$(), inside:`boolean$() from .qetl.plant.columns[`crypto_public_trades;`source_time`venue`sym`side`price`size]

/ The example's book: 40 one-level books a second apart on sym X from one source, the mid walking the 0.25 steps the library's tests use,
/ the 5 minute window ending 10:00:40.
/ @return market_data rows with window, as_of and inside
/ @private
.qpipe.job.vol_measure.example_rows:{[]
    steps:0 1 2 1 0 -1 0 1 3 2;
    mid:100f+(0.25f*40#steps);
    t:2026.09.17D10:00:00.000000000+(1000000000*til 40);
    update window:0D00:05, as_of:2026.09.17D10:00:40, inside:1b from ([] source_time:t; sym:40#`X; source:40#`LP_A;
        bid_prices:enlist each mid-0.05; bid_sizes:enlist each 40#1e6; ask_prices:enlist each mid+0.05; ask_sizes:enlist each 40#2e6)}

/ The example's expected rows: each measure of the book feed on the window .qf.mkt.vol_book makes of the example's books, called through the
/ registry's dispatcher with the params the job passes, and kept when it has a value. Built here, from the library, and not from the
/ transform's own assembly; tests/q/test_vol_measure.q also holds a few of them to values worked by hand.
/ @return the rows of vol_measure, less time
/ @private
.qpipe.job.vol_measure.example_expected:{[]
    r:.qpipe.job.vol_measure.example_rows[];
    w:.qf.mkt.vol_book[r;`source_time];
    names:.qpipe.transform.vol_measure.measures `book;
    names:names where null .qpipe.transform.vol_measure.field[`fit;names];
    names:names where ((.qpipe.transform.vol_measure.field[`input;names]) in `book`bars) and not names=`tick_move;
    bars:.qf.mkt.vol_bars[w;.qpipe.transform.vol_measure.bar_width 0D00:05];
    v:{[w;bars;n] .qf.mkt.vol_measure[n;$[`bars=(.qf.mkt.vol_measures n)`input; bars; w];::]}[w;bars] each names;
    ok:not null v;
    k:count where ok;
    ([] sym:k#`X; venue:k#`LP_A; window:k#0D00:05; as_of:k#2026.09.17D10:00:40; measure:names where ok; val:v where ok; model_id:k#`; feed:k#`book)}

/ The example's trades: 40 trades a second apart on sym X, venue V1, the same price walk, alternating aggressor.
/ @return crypto_public_trades rows with window, as_of and inside
/ @private
.qpipe.job.vol_measure_trades.example_rows:{[]
    px:100f+(0.25f*40#0 1 2 1 0 -1 0 1 3 2);
    update window:0D00:05, as_of:2026.09.17D10:00:40, inside:1b from ([] source_time:2026.09.17D10:00:00.000000000+(1000000000*til 40);
        venue:40#`V1; sym:40#`X; side:40#1 -1; price:px; size:40#1f)}

/ The example's expected trade rows: each trade measure on the window of the example's trades, through the dispatcher.
/ @return the rows of vol_measure, less time
/ @private
.qpipe.job.vol_measure_trades.example_expected:{[]
    r:.qpipe.job.vol_measure_trades.example_rows[];
    w:([] time:r`source_time; price:r`price; size:r`size; side:r`side);
    names:.qpipe.transform.vol_measure.measures `trade;
    names:names where not names=`volume_rv;
    v:{[w;n] .qf.mkt.vol_measure[n;w;::]}[w] each names;
    ok:not null v;
    k:count where ok;
    ([] sym:k#`X; venue:k#`V1; window:k#0D00:05; as_of:k#2026.09.17D10:00:40; measure:names where ok; val:v where ok; model_id:k#`; feed:k#`trade)}

\d .

.qetl.transform.define[`vol_measure;`inputs`output`fn`examples!(
    enlist[`books]!enlist .qpipe.job.vol_measure.book_rows;
    .qetl.plant.published `vol_measure;
    .qpipe.transform.vol_measure.book_stats;
    / Sym X on source LP_A, 40 books a second apart, as of 10:00:40, the 5 minute window holding all of them: every book, bar and cross measure
    / of the registry that has a value on them, in registry order - a measure over venues or syms needs a second one, so none of those is here.
    / The models have no fit, so none is published, and tick_move needs a declared tick, which the shipped configuration has none of, so it is not either.
    enlist `inputs`expected!(
        enlist[`books]!enlist .qpipe.job.vol_measure.example_rows[];
        .qpipe.job.vol_measure.example_expected[]))];

.qetl.transform.define[`vol_measure_trades;`inputs`output`fn`examples!(
    enlist[`trades]!enlist .qpipe.job.vol_measure_trades.trade_rows;
    .qetl.plant.published `vol_measure;
    .qpipe.transform.vol_measure.trade_stats;
    / Sym X on venue V1, 40 trades a second apart, as of 10:00:40, the 5 minute window holding all of them: every trade measure that has a value.
    enlist `inputs`expected!(
        enlist[`trades]!enlist .qpipe.job.vol_measure_trades.example_rows[];
        .qpipe.job.vol_measure_trades.example_expected[]))];

/ Every 30 seconds, over the last 30 seconds, 5 minutes and hour, on the book's source stamp.
.qetl.job.stream.at_rolling[`vol_measure;`procname`events`event_time`transform`outputs`windows`lateness`period`start_with_all`note!(
    `vol_measure1;
    `market_data;
    `source_time;
    `vol_measure;
    enlist `vol_measure;
    .qpipe.transform.vol_measure.windows;
    .qpipe.transform.vol_measure.lateness;
    .qpipe.transform.vol_measure.period;
    0b;
    "rolling volatility measures over the books, per source: every book, bar and cross measure, over the last 30s, 5m and 1h. On demand: it buffers an hour of books")];

.qetl.job.stream.at_rolling[`vol_measure_trades;`procname`events`event_time`transform`outputs`windows`lateness`period`start_with_all`note!(
    `vol_measure_trades1;
    `crypto_public_trades;
    `source_time;
    `vol_measure_trades;
    enlist `vol_measure;
    .qpipe.transform.vol_measure.windows;
    .qpipe.transform.vol_measure.lateness;
    .qpipe.transform.vol_measure.period;
    0b;
    "rolling volatility measures over the public trades, per venue: the trade measures over the last 30s, 5m and 1h. On demand: it buffers an hour of trades")];
