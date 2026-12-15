/ hdb_flow_segment_stats.q - flow_segment's rows of a window, from the local HDB, for the interval statistics' twin (.qpipe.source.hdb_flow_segment_stats, #3061).
/ .
/ hdb_flow_segment_stats_backfill re-derives flow_segment_stats from these rows with the live job's own computation
/ (.qpipe.transform.segment_cells.cells), so a past window - before flow_segment_stats1 ran, or while it was down - has the cells the live job
/ would have published. Only the columns a cell is computed from are read.
/ .
/ The window is on source_time, the clock the cells are cut on, not the plant's `time` the HDB is partitioned by. A flow_segment row is
/ written a day the trade's curve may end on, never before its trade, so the source's `skew` is a day, not the shared venue_skew.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_FLOW_SEGMENT_STATS=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the
/ fixture below is used.

\d .

.qpipe.source.hdb_flow_segment_stats.source_name:`hdb_flow_segment_stats

/ The columns a cell is computed from (.qpipe.transform.segment_cells.reads).
.qpipe.source.hdb_flow_segment_stats.columns:`source_time`venue`sym`segment`label`confidence`n_trades`notional`curve_end`curve_peak`curve_retain`model_id`config_id
.qpipe.source.hdb_flow_segment_stats.types:"pssjsfjffffss"

.qpipe.source.hdb_flow_segment_stats.time_column:`source_time

/ A row is a trade's segment under one model: the trade's id is not read (no cell needs it), so the key is its instant, venue and sym
/ under the model. The worker writes by its own target_key, the cell's.
.qpipe.source.hdb_flow_segment_stats.row_key:`source_time`venue`sym`model_id`config_id

/ .u.upd stamps `time` in UTC, and the source's own stamps are UTC.
.qpipe.source.hdb_flow_segment_stats.tz:`UTC

/ A row's `time` is its trade's source_time plus the curve's length, up to a day later: a day of skew keeps the old blanket's reach.
/ A row further out than the skew is never read (see .qetl.io.venue_skew).
.qpipe.source.hdb_flow_segment_stats.skew:1D

/ The window's flow_segment rows, from the HDB. Parameterised, half-open on source_time; the partitions the window can be filed under first. The
/ partitions' enumerated symbols are decoded on the HDB, so the rows arrive as plain symbols however the handle carries an enumeration.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the rows, by source_time
.qpipe.source.hdb_flow_segment_stats.query:{[h;range_from;range_to]
    .qetl.source.ipc_span[h;{[from_ts;to_ts;span]
        r:`source_time xasc select source_time, venue, sym, segment, label, confidence, n_trades, notional, curve_end, curve_peak,
            curve_retain, model_id, config_id from `flow_segment
            where date within span, source_time>=from_ts, source_time<to_ts;
        flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r
      };range_from;range_to;.qpipe.source.hdb_flow_segment_stats.skew]}

/ Four trades of model m: three in the 10:00 interval (two of segment 0 on venue a, one of segment 1 on venue b) and one exactly at
/ 10:05, which opens the next. The live job's example, its prefix row left out - flow_segment holds only whole curves.
/ @return flow_segment rows on 2026.09.17
/ @eg count .qpipe.source.hdb_flow_segment_stats.fixture[]  ->  4
.qpipe.source.hdb_flow_segment_stats.fixture:{[]
    ([] source_time:2026.09.17D10:00:05 2026.09.17D10:01:00 2026.09.17D10:02:00 2026.09.17D10:05:00;
        venue:`a`a`b`a; sym:`X`X`Y`X; segment:0 0 1 0; label:`noise`noise`informed`noise;
        confidence:0.25 0.75 0.6 0.5; n_trades:1 1 1 1; notional:1 3 4 2f;
        curve_end:1 3 5 9f; curve_peak:2 4 6 10f; curve_retain:0.5 0.5 1 0.25; model_id:`m`m`m`m; config_id:`c`c`c`c)}

/ The worker whose coverage of flow_segment this twin reads (hdb_flow_segment_backfill writes the table, window by window). Declared under
/ `upstream` so the load plan follows it (#3314): a process that loads only this twin's closure loads that worker's declaration too.
.qpipe.source.hdb_flow_segment_stats.upstream:`hdb_flow_segment_backfill

/ The worker that runs on this source, whose run's range and release the hook reads.
.qpipe.source.hdb_flow_segment_stats.reader:`hdb_flow_segment_stats_backfill

/ How far flow_segment is written, from where the ledger says hdb_flow_segment_backfill has covered it: the end of the contiguous coverage that
/ holds the run's range_from, at the run's source_version (the two workers are run at one release; coverage under one release says nothing of
/ another). A window past it is not claimed: flow_segment is written by ANOTHER worker, so the hour might be empty for want of it, and a claim
/ is permanent. The ledger is the only thing that knows - the HDB cannot tell an hour never segmented from one with no trades. Nothing
/ covered from range_from, or no run in progress, is nothing complete. The handle is not used: the answer is the local ledger's.
/ The upstream worker not loaded in this process is refused by name (#3314): its coverage cannot be read, and -0Wp would clip every live
/ window to nothing with no error.
/ @param h the HDB's handle (unused)
/ @return the exclusive instant through which flow_segment is written; -0Wp when nothing from the run's start is
/ @eg type .qpipe.source.hdb_flow_segment_stats.complete_through  ->  100h
.qpipe.source.hdb_flow_segment_stats.complete_through:{[h]
    w:.qpipe.source.hdb_flow_segment_stats.upstream;
    if[not w in .qetl.job.bounded.defined[];
        '"hdb_flow_segment_stats: complete_through reads ",string[w],"'s coverage, and ",string[w]," is not loaded in this process - ",
            "declare it as the source's upstream so the load plan loads it"];
    s:.qetl.job.bounded.spec .qpipe.source.hdb_flow_segment_stats.reader;
    if[null s`range_from; :-0Wp];
    c:.qetl.job.bounded.def w;
    iv:.qetl.coverage.intervals[c`dataset;c`partition;s`source_version;.z.p];
    iv:select from iv where range_from<=s`range_from, range_to>s`range_from;
    $[0=count iv; -0Wp; first iv`range_to]}

.qetl.source.define[.qpipe.source.hdb_flow_segment_stats.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`complete_through!
    (.qpipe.source.hdb_flow_segment_stats.source_name;`flow_segment;.qpipe.source.hdb_flow_segment_stats.time_column;.qpipe.source.hdb_flow_segment_stats.row_key;.qpipe.source.hdb_flow_segment_stats.columns;.qpipe.source.hdb_flow_segment_stats.types;.qpipe.source.hdb_flow_segment_stats.query;.qpipe.source.hdb_flow_segment_stats.fixture;.qpipe.source.hdb_flow_segment_stats.tz;.qpipe.source.hdb_flow_segment_stats.complete_through)];

\d .
