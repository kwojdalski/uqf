/ segment_cells.q - flow segmentation's interval statistics, the one computation of its cells (.qpipe.transform.segment_cells, #3061).
/ .
/ A segmentation's statistics are a job's summary, as every other summary in this framework is: a bars job over flow_segment_live
/ (src/etl/streaming/, flow segmentation's statistics job) cuts its complete rows into intervals of `width` on the trade's source_time
/ as they arrive, and its bounded twin (src/etl/workers/) re-derives past intervals from flow_segment. Both call `cells`, so the live
/ and the batch rows of the same trades are the same cells; `uqs segment show` only reads them back and sums them
/ (src/etl/core/segment_tools.q).
/ .
/ A CELL is one (interval; model_id; config_id; segment; label; venue; sym): how many entities (rows) it holds, their trades and
/ notional, the cell's share of its interval's notional and entities under that model and configuration, and the mean confidence and
/ curve end, peak and retain of its rows. A cell's shares are within its (interval; model_id; config_id), so the cells of one interval
/ and model sum to 1. A window of several intervals is read back by summing cells: entities, trades and notional add, and a mean is
/ the entity-weighted mean of the cells' means (exact where no row's value is null).
/ .
/ WHICH ROWS COUNT. flow_segment's rows each count: one per trade, its curve whole. Of flow_segment_live's, only a `complete` row - the
/ one that equals flow_segment's for the same trade, model and configuration (src/etl/core/segment_live.q); a first or changed row is a
/ prefix's assignment and would count a trade more than once.
/ .
/ A shared transform, as src/etl/transforms/exec_bars.q is for the fill bars: it loads before both jobs and needs nothing of flow
/ segmentation's core, so the two jobs load - and `uqs job remove` can take them - without it. Part of flow segmentation, and removed
/ with it (tests/qrun/test_segmentation_removal.py), once the jobs are gone.

\d .

/ The interval a cell covers: five minutes of source_time, as flow_segment_drift's interval. Divides a day, as a bars width must.
.qpipe.transform.segment_cells.width:0D00:05

/ How long after an interval's end a complete row may still arrive and amend it: a trade's row is complete when its last horizon has
/ passed, and the demo grid's is two minutes (.qf.demo.flow_horizons), so a trade of an interval's last second arrives two minutes
/ after the interval's end; a minute more is the plant's slack. A later row is dropped and logged by the bars kind.
.qpipe.transform.segment_cells.lateness:0D00:03

/ The columns a cell is computed from, besides bar_start: flow_segment's, which flow_segment_live's carry too.
.qpipe.transform.segment_cells.reads:`source_time`venue`sym`segment`label`confidence`n_trades`notional`curve_end`curve_peak`curve_retain`model_id`config_id

/ The cells of rows already cut into intervals.
/ @param r the rows, with bar_start and the columns in `reads`; a `complete` column, where there is one, keeps only its true rows
/ @return one row per (bar_start; model_id; config_id; segment; label; venue; sym): entities, trades, notional, share, entity_share,
/ confidence, curve_end, curve_peak and curve_retain, and retain_entities (the trades curve_retain is the mean of: a flat curve has none) - the statistics table's columns without `time`
/ @eg (.qpipe.transform.segment_cells.cells update bar_start:2026.09.17D10:00:00 from ([] source_time:2026.09.17D10:00:05 2026.09.17D10:06:00; venue:`a`a; sym:`X`X; segment:0 1; label:`noise`informed; confidence:0.5 0.5; n_trades:1 1; notional:1 3f; curve_end:1 1f; curve_peak:1 1f; curve_retain:1 1f; model_id:`m`m; config_id:`c`c))`share  ->  0.25 0.75
.qpipe.transform.segment_cells.cells:{[r]
    if[`complete in cols r; r:select from r where complete];
    c:0!select entities:count i, trades:sum n_trades, notional:sum notional, confidence:avg confidence, curve_end:avg curve_end,
        curve_peak:avg curve_peak, curve_retain:avg curve_retain, retain_entities:sum `long$not null curve_retain by bar_start, model_id, config_id, segment, label, venue, sym from r;
    c:update share:notional%sum notional, entity_share:entities%sum entities by bar_start, model_id, config_id from c;
    `bar_start`model_id`config_id`segment`label`venue`sym`entities`trades`notional`share`entity_share`confidence`curve_end`curve_peak`curve_retain`retain_entities#c}

/ The cells of rows not yet cut: each row's interval is its source_time's, cut by the bars kind's own rule, so the twin's intervals are
/ the live job's. `time` is the interval's end: a backfill has no receipt stamp.
/ @param r rows of flow_segment, or flow_segment_live's (only the complete ones count)
/ @return the statistics table's rows, `time` first
/ @eg (.qpipe.transform.segment_cells.rows ([] source_time:2026.09.17D10:00:05 2026.09.17D10:06:00; venue:`a`a; sym:`X`X; segment:0 1; label:`noise`informed; confidence:0.5 0.5; n_trades:1 1; notional:1 3f; curve_end:1 1f; curve_peak:1 1f; curve_retain:1 1f; model_id:`m`m; config_id:`c`c))`bar_start  ->  2026.09.17D10:00:00 2026.09.17D10:05:00
.qpipe.transform.segment_cells.rows:{[r]
    c:.qpipe.transform.segment_cells.cells .qetl.job.stream.bars.assign[.qpipe.transform.segment_cells.width;`source_time;r];
    `time xcols update time:bar_start+.qpipe.transform.segment_cells.width from c}
