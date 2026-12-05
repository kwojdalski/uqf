/ vol_measure_trades.q - the live volatility measures over the public trades (.qpipe.job.vol_measure_trades, #3064).
/ .
/ The trade half of the volatility series: vol_measure_trades1 subscribes to `crypto_public_trades` and publishes, per (sym; venue), over the
/ last 30 seconds, 5 minutes and hour, every trade measure of the registry (.qf.mkt.vol_measures) every 30 seconds, into `vol_measure` with
/ feed `trade. Everything but the table it reads is shared with the book job (vol_measure.q) through the transform namespace
/ (src/etl/transforms/vol_measure.q): windows, lateness, period, the measure set, the fits. See vol_measure.q's header for why there are two.
/ .
/ The transform's input is `prints`, not a plant table's name: it carries the trade columns the kind adds to (window, as_of, inside).
/ On demand, never with the stack. Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ The trades the trade feed reads, with the columns the kind adds; venue and
/ trade_id are a print's identity, so a redelivery counts once.
.qpipe.job.vol_measure_trades.trade_rows:update window:`timespan$(), as_of:`timestamp$(), inside:`boolean$() from .qetl.plant.columns[`crypto_public_trades;`source_time`venue`sym`side`price`size`trade_id]

/ The example's trades: 40 trades a second apart on sym X, venue V1, the same price walk, alternating aggressor.
/ @return crypto_public_trades rows with window, as_of and inside
/ @private
.qpipe.job.vol_measure_trades.example_rows:{[]
    px:100f+(0.25f*40#0 1 2 1 0 -1 0 1 3 2);
    update window:0D00:05, as_of:2026.09.17D10:00:40, inside:1b from ([] source_time:2026.09.17D10:00:00.000000000+(1000000000*til 40);
        venue:40#`V1; sym:40#`X; side:40#1 -1; price:px; size:40#1f; trade_id:string til 40)}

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

.qetl.transform.define[`vol_measure_trades;`inputs`output`fn`examples!(
    enlist[`prints]!enlist .qpipe.job.vol_measure_trades.trade_rows;
    .qetl.plant.published `vol_measure;
    .qpipe.transform.vol_measure.trade_stats;
    / Sym X on venue V1, 40 trades a second apart, as of 10:00:40, the 5 minute window holding all of them: every trade measure that has a value.
    enlist `inputs`expected!(
        enlist[`prints]!enlist .qpipe.job.vol_measure_trades.example_rows[];
        .qpipe.job.vol_measure_trades.example_expected[]))];

.qetl.job.stream.at_rolling[`vol_measure_trades;`procname`events`event_time`transform`outputs`owns`windows`lateness`period`start_with_all`note!(
    `vol_measure_trades1;
    `crypto_public_trades;
    `source_time;
    `vol_measure_trades;
    enlist `vol_measure;
    (enlist `feed)!enlist `trade;
    .qpipe.transform.vol_measure.windows;
    .qpipe.transform.vol_measure.lateness;
    .qpipe.transform.vol_measure.period;
    0b;
    "rolling volatility measures over the public trades, per venue: the trade measures over the last 30s, 5m and 1h. On demand: it buffers an hour of trades")];
