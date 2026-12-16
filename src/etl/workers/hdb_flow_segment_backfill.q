/ hdb_flow_segment_backfill.q - segment the flow of a window of markouts from the HDB (.qpipe.job.hdb_flow_segment_backfill, #3014).
/ .
/ For each window the hdb_flow_segment source reads the window's markouts and the fit_span before it; this worker's transform fits the
/ segmentation's model on the PAST and assigns the window's trades to its segments (src/etl/core/segment_run.q), and the rows land in
/ flow_segment, one per trade. Which segmentation it runs is the source's (public_trade_curve); the part choices are the segmentation's, in
/ its own file, and a changed one is a new config_id on the rows - not a change here.
/ .
/ A DATASET HOLDS ONE SEGMENTATION AT A TIME. on_conflict is `replace, which clears the window's rows by `source_time` before it writes: a
/ second segmentation writing the same table would clear the first's. A second segmentation is a second table (or worker over another
/ slice); the model each window used is kept regardless, as a write-once snapshot its rows name (model_id).
/ .
/ PUBLISH BEFORE YOU CLAIM, TWICE OVER. The configuration is pinned before the first window (`pin`), and the `check` records the models a
/ batch names before the rows are written, so no row is visible whose model, or configuration, could not be explained later.

\d .

/ What the rows must hold to be worth publishing: every row has a label and a confidence, and the configuration and models it names are
/ durable. See .qetl.segment.check_rows.
/ @param batch the transformed rows
/ @return no failures, or the failures
/ @eg count .qpipe.job.hdb_flow_segment_backfill.quality_check[0#.qetl.plant.shape `flow_segment]  ->  0
.qpipe.job.hdb_flow_segment_backfill.quality_check:{[batch] .qetl.segment.check_rows batch}

/ What a run records about its window: the trades segmented, the segments they fell in and the model.
/ @param batch the transformed rows
/ @return trades, segments, labels, the model and the configuration
/ @eg .qpipe.job.hdb_flow_segment_backfill.facts[0#.qetl.plant.shape `flow_segment]  ->  (enlist `span)!enlist "empty window"
.qpipe.job.hdb_flow_segment_backfill.facts:{[batch]
    if[0=count batch; :(enlist `span)!enlist "empty window"];
    `trades`segments`labels`model_id`config_id`fit_to!(count batch;count distinct batch`segment;distinct batch`label;first batch`model_id;first batch`config_id;first batch`fit_to)}

/ The segmentation a window is assigned, with the model fitted on the window's past.
/ @param markouts the window's markouts
/ @param fit_markouts the markouts of the fit window before it
/ @param window one row: range_from, range_to
/ @param market_book the books of the market the trades were made into (empty unless the segmentation reads them)
/ @return the flow_segment rows of the window, empty when it holds no trades
/ @throws error when the window is too small to fit on (the source holds such a window back before it is run), or lib/ml is absent
/ @eg count .qpipe.job.hdb_flow_segment_backfill.rows[0#.qetl.segment.empty_long[];0#.qetl.segment.empty_long[];([] range_from:enlist 2026.09.17D00:00:00; range_to:enlist 2026.09.18D00:00:00);.qetl.segment.market.empty_tape[]]  ->  0
.qpipe.job.hdb_flow_segment_backfill.rows:{[markouts;fit_markouts;window;market_book]
    if[(0=count window) or 0=count markouts; :.qetl.plant.shape `flow_segment];
    (.qetl.segment.run_with[.qpipe.source.hdb_flow_segment.segmentation;fit_markouts;markouts;first window`range_from;first window`range_to;market_book])`rows}

/ Pin the segmentation's configuration durably, before the first window runs.
/ @return the snapshot id, as a one-item list
/ @eg count .qpipe.job.hdb_flow_segment_backfill.pin[]  ->  1
.qpipe.job.hdb_flow_segment_backfill.pin:{[]
    enlist .qetl.segment.pin[.qpipe.source.hdb_flow_segment.segmentation;"flow segmentation: hdb_flow_segment_backfill1"]}

\d .

/ The window the transform's example is worked for.
.qpipe.job.hdb_flow_segment_backfill.example_window:([] range_from:enlist 2026.09.17D00:00:00; range_to:enlist 2026.09.18D00:00:00)

/ The example's inputs: the table's name -> six noise-free trades in the window, then 36 on the day before it, the window and no books (the example's
/ segmentation reads no market).
/ @return the transform's inputs, in declared order
/ @eg count (.qpipe.job.hdb_flow_segment_backfill.example_inputs[])`fit_markouts  ->  144
.qpipe.job.hdb_flow_segment_backfill.example_inputs:{[]
    ((enlist (.qpipe.source.hdb_flow_segment.spec[])`input),`fit_markouts`window`market_book)!(
        .qetl.segment.eg_markouts[2026.09.17D00:00:00;6];.qetl.segment.eg_markouts[2026.09.16D00:00:00;36];.qpipe.job.hdb_flow_segment_backfill.example_window;.qetl.segment.market.empty_tape[])}

/ What the example's window comes to, worked from the invented trades, which are exact: informed trades follow 1, 3, 6 and 10 bps at the four
/ horizons, spike ones 6, 4, 1 and 0, noise ones nothing, and the first-horizon dispersion of the fit window is 1.4826 x a median absolute
/ deviation of 1, so a curve's units are bps / 1.4826. Hence the informed trades' curve ends at 10 / 1.4826 = 6.7449 and keeps all of it
/ (retain 1), the spike ones peak at 6 / 1.4826 = 4.0469 and end at 0 (retain 0), and noise stays at 0 - the labels follow. Size is log
/ (0.5 or 1 x 60000) and the aggressor alternates by trade pair. distance, margin and confidence come from the size, aggressor and time-of-day
/ coordinates alone, since a trade sits exactly on its curve's centroid: they are the model's and tests/q/test_flow_segment.q proves them.
/ The segment numbers are the model's order by distance from the origin: noise (0), spike (1), informed (2). model_id is the fit's.
/ @return the output the transform should return for the example
/ @eg count .qpipe.job.hdb_flow_segment_backfill.example_rows[]  ->  6
.qpipe.job.hdb_flow_segment_backfill.example_rows:{[]
    window:first .qpipe.job.hdb_flow_segment_backfill.example_window`range_from;
    inputs:.qpipe.job.hdb_flow_segment_backfill.example_inputs[];
    spec:.qetl.segment.def .qpipe.source.hdb_flow_segment.segmentation;
    / The model's id needs k-means, which needs lib/ml. This runs at load, and a tree that cannot cluster must still load: it gets a null id here,
    / and the example then fails `verify` naming the mismatch, where it would otherwise stop every declaration from loading.
    model_id:.[{[name;rows;window] (.qetl.segment.fit[name;.qetl.segment.prepare[name;rows;window;window];window-7D;window])`model_id};
        (.qpipe.source.hdb_flow_segment.segmentation;inputs`fit_markouts;window);{[e] `}];
    informed_end:10%1.4826;
    spike_peak:6%1.4826;
    flip `time`source_time`venue`fill_id`sym`entity`bar_start`fit_to`segment`label`distance`margin`confidence`n_trades`notional`size_log`aggressor`curve_end`curve_peak`curve_retain`model_id`config_id!(
        2026.09.17D00:02:00 2026.09.17D00:12:00 2026.09.17D00:22:00 2026.09.17D00:32:00 2026.09.17D00:42:00 2026.09.17D00:52:00;
        2026.09.17D00:00:00 2026.09.17D00:10:00 2026.09.17D00:20:00 2026.09.17D00:30:00 2026.09.17D00:40:00 2026.09.17D00:50:00;
        6#`a;("ins_0";"spk_1";"noi_2";"ins_3";"spk_4";"noi_5");6#`$"BTC-USDT";6#`trade;6#window;6#window;
        2 1 0 2 1 0;`informed`fast_reverting`noise`informed`fast_reverting`noise;
        1.42801283624794 1.42801283624794 1.42801283624794 1.04282566925224 1.04282566925224 1.04282566925224;
        10.2972003473182 5.73036438898107 5.71121699520788 10.6399515788498 6.04726925228021 6.0309832019631;
        0.878210074828369 0.800511653505065 0.799976626336354 0.910738204871478 0.852917953737798 0.852579326323659;
        6#1;30000 30000 30000 60000 60000 60000f;10.3089526606443 10.3089526606443 10.3089526606443 11.0020998412042 11.0020998412042 11.0020998412042;
        1 1 1 -1 -1 -1f;(informed_end;0f;0f;informed_end;0f;0f);(informed_end;spike_peak;0f;informed_end;spike_peak;0f);1 0 0n 1 0 0n;6#model_id;6#spec`config_id)}

.qetl.transform.define[`hdb_flow_segment_rows;`inputs`output`fn`examples!(
    ((enlist (.qpipe.source.hdb_flow_segment.spec[])`input),`fit_markouts`window`market_book)!(.qetl.segment.empty_long[];.qetl.segment.empty_long[];([] range_from:`timestamp$(); range_to:`timestamp$());.qetl.segment.market.empty_tape[]);
    .qetl.plant.shape `flow_segment;
    .qpipe.job.hdb_flow_segment_backfill.rows;
    enlist `inputs`expected!(.qpipe.job.hdb_flow_segment_backfill.example_inputs[];.qpipe.job.hdb_flow_segment_backfill.example_rows[]))];

.qetl.job.bounded.define[`hdb_flow_segment_backfill;
    `source`outputs`width`transform`check`facts`procname`note`target_key`window_column`on_conflict`pin`reads!
    (`hdb_flow_segment;enlist `flow_segment;1D;`hdb_flow_segment_rows;
     .qpipe.job.hdb_flow_segment_backfill.quality_check;.qpipe.job.hdb_flow_segment_backfill.facts;
     `hdb_flow_segment_backfill1;
     "bounded: segments each trade of the HDB's crypto markouts by the shape of its markout curve, into flow_segment, with a model fitted on the week before the window";
     `config_id`venue`sym`fill_id;`source_time;`replace;.qpipe.job.hdb_flow_segment_backfill.pin;enlist `crypto_trade_markout)];
