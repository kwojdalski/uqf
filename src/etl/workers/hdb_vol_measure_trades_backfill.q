/ hdb_vol_measure_trades_backfill.q - the volatility measures of the trade feed, re-derived from the HDB (.qpipe.job.hdb_vol_measure_trades_backfill, #3064).
/ .
/ The bounded twin of vol_measure_trades1, and the sibling of hdb_vol_measure_backfill (src/etl/workers/hdb_vol_measure_backfill.q, whose header
/ holds the reasoning and the differences from the live job; they are the same here). For each aligned hour the hdb_vol_trades source reads
/ crypto_public_trades of the hour and of the hour before it, and the transform runs them through the rolling kind's own cut with the live job's one
/ statistic (.qpipe.transform.vol_measure.trade_stats) at every grid point of the hour, into the SAME `vol_measure` table. It is the partition
/ `trade of it (partition_column `feed), so its `replace never clears a row of the book feed.

\d .

/ How long a window is: one aligned hour, and the live jobs' grid.
.qpipe.job.hdb_vol_measure_trades_backfill.width:.qpipe.transform.vol_measure.width

/ The series for one window: the live job's statistic at every grid point of it, from the window's trades and the trades before it.
/ @param trades the window's trades
/ @param before the trades before the window (context; any at or after its start are ignored)
/ @return rows in vol_measure's columns, `time` the grid point
.qpipe.job.hdb_vol_measure_trades_backfill.series:{[trades;before]
    ws:.qpipe.transform.vol_measure.window_start[trades`source_time];
    rows:(select from before where source_time<ws),trades;
    out:.qetl.job.stream.rolling.series[`vol_measure_trades;rows;.qpipe.transform.vol_measure.grid[ws]];
    (cols .qetl.plant.shape `vol_measure) xcols update time:as_of from out}

/ The rows are the feed's and a value is a number; a trade measure is never a model.
/ @param batch the transformed rows
/ @return no failures, or the offending rows
.qpipe.job.hdb_vol_measure_trades_backfill.quality_check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    bad:(count select from batch where not feed=`trade)+(count select from batch where null val)+count select from batch where not null model_id;
    $[0=bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `consistent_rows; status:enlist `fail; detail:enlist string[bad]," row(s) a trade twin cannot have made")]}

/ What a run records about its window.
/ @param batch the transformed rows
/ @return the grid points published, syms, and measures
.qpipe.job.hdb_vol_measure_trades_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `as_ofs`syms`measures!(count distinct batch`as_of;count distinct batch`sym;count distinct batch`measure)}

/ The example's rows: the live statistic at every grid point of the fixture's hour, to the trades in (as_of - 1h, as_of] offered to every window
/ length with `inside` worked from the definition (the cut written out, as hdb_vol_measure_backfill's example does).
/ @return rows in vol_measure's columns, `time` the grid point
/ @private
.qpipe.job.hdb_vol_measure_trades_backfill.example_expected:{[]
    f:.qpipe.source.hdb_vol_trades.fixture[];
    all_trades:(f`trades_before),f`crypto_public_trades;
    ws:.qpipe.transform.vol_measure.window_start (f`crypto_public_trades)`source_time;
    reach:last .qpipe.transform.vol_measure.windows;
    wins:.qpipe.transform.vol_measure.windows;
    at:{[all_trades;reach;wins;a]
        live:select from all_trades where source_time>a-reach, source_time<=a;
        t:raze {[live;a;w] update window:w, as_of:a, inside:source_time>a-w from live}[live;a] each wins;
        $[count t; update time:a from .qpipe.transform.vol_measure.trade_stats t; ()]}[all_trades;reach;wins];
    out:raze at each .qpipe.transform.vol_measure.grid ws;
    (cols .qetl.plant.shape `vol_measure) xcols out}

\d .

/ The worker: window = one aligned hour, and a `replace of the feed's rows in it: a trade feed refiled under a corrected venue or sym leaves none of
/ the old one's rows. spare_unread: a row it cannot make again - of a venue it read no trade of, of a measure it has no fit for, in an hour whose
/ look-back is gone - stays, with a warning.
.qetl.transform.define[`hdb_vol_measure_trades;`inputs`output`fn`examples!(
    `crypto_public_trades`trades_before!(2#enlist .qetl.plant.columns[`crypto_public_trades;.qpipe.source.hdb_vol_trades.columns]);
    .qetl.plant.shape `vol_measure;
    {[crypto_public_trades;trades_before] .qpipe.job.hdb_vol_measure_trades_backfill.series[crypto_public_trades;trades_before]};
    enlist `inputs`expected!(
        .qpipe.source.hdb_vol_trades.fixture[];
        .qpipe.job.hdb_vol_measure_trades_backfill.example_expected[]))];

.qetl.job.bounded.define[`hdb_vol_measure_trades_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`align`on_conflict`spare_unread`twin_of`partition`partition_column!
    (`hdb_vol_trades;enlist `vol_measure;.qpipe.job.hdb_vol_measure_trades_backfill.width;`hdb_vol_measure_trades;
     .qpipe.job.hdb_vol_measure_trades_backfill.quality_check;.qpipe.job.hdb_vol_measure_trades_backfill.facts;
     `hdb_vol_measure_trades_backfill1;
     "bounded: re-derives the volatility measures of the public trades from the HDB's crypto_public_trades with the statistic vol_measure_trades1 applies live";
     `sym`venue`window`as_of`measure;`as_of;.qpipe.job.hdb_vol_measure_trades_backfill.width;`replace;`sym`venue`measure;`vol_measure_trades;`trade;`feed)];
