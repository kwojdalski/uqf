/ hdb_flow_segment_stats.q - flow_segment's rows of a window, from the local HDB, for the interval statistics' twin (.qpipe.source.hdb_flow_segment_stats, #3061).
/ .
/ hdb_flow_segment_stats_backfill re-derives flow_segment_stats from these rows with the live job's own computation
/ (.qpipe.transform.segment_cells.cells), so a past window - before flow_segment_stats1 ran, or while it was down - has the cells the live job
/ would have published. Only the columns a cell is computed from are read.
/ .
/ The window is on source_time, the clock the cells are cut on, not the plant's `time` the HDB is partitioned by. A flow_segment row is
/ written a day the trade's curve may end on, never before its trade, so the query reads one date either side.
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

/ The window's flow_segment rows, from the HDB. Parameterised, half-open on source_time; the partitions a day either side first. The
/ partitions' enumerated symbols are decoded on the HDB, so the rows arrive as plain symbols however the handle carries an enumeration.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the rows, by source_time
.qpipe.source.hdb_flow_segment_stats.query:{[h;range_from;range_to]
    .qetl.source.ipc[h;{[from_ts;to_ts]
        r:`source_time xasc select source_time, venue, sym, segment, label, confidence, n_trades, notional, curve_end, curve_peak,
            curve_retain, model_id, config_id from `flow_segment
            where date within (-1 1)+`date$(from_ts;to_ts), source_time>=from_ts, source_time<to_ts;
        flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r
      };range_from;range_to]}

/ Four trades of model m: three in the 10:00 interval (two of segment 0 on venue a, one of segment 1 on venue b) and one exactly at
/ 10:05, which opens the next. The live job's example, its prefix row left out - flow_segment holds only whole curves.
/ @return flow_segment rows on 2026.09.17
/ @eg count .qpipe.source.hdb_flow_segment_stats.fixture[]  ->  4
.qpipe.source.hdb_flow_segment_stats.fixture:{[]
    ([] source_time:2026.09.17D10:00:05 2026.09.17D10:01:00 2026.09.17D10:02:00 2026.09.17D10:05:00;
        venue:`a`a`b`a; sym:`X`X`Y`X; segment:0 0 1 0; label:`noise`noise`informed`noise;
        confidence:0.25 0.75 0.6 0.5; n_trades:1 1 1 1; notional:1 3 4 2f;
        curve_end:1 3 5 9f; curve_peak:2 4 6 10f; curve_retain:0.5 0.5 1 0.25; model_id:`m`m`m`m; config_id:`c`c`c`c)}

.qetl.source.define[.qpipe.source.hdb_flow_segment_stats.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz!
    (.qpipe.source.hdb_flow_segment_stats.source_name;`flow_segment;.qpipe.source.hdb_flow_segment_stats.time_column;.qpipe.source.hdb_flow_segment_stats.row_key;.qpipe.source.hdb_flow_segment_stats.columns;.qpipe.source.hdb_flow_segment_stats.types;.qpipe.source.hdb_flow_segment_stats.query;.qpipe.source.hdb_flow_segment_stats.fixture;.qpipe.source.hdb_flow_segment_stats.tz)];

\d .
