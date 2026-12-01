/ flow_segment_stats.q - flow segmentation's interval statistics, as assignments arrive (.qpipe.job.flow_segment_stats, #3061).
/ .
/ Reads `flow_segment_live`; publishes `flow_segment_stats`: per interval of the trade's source_time (.qpipe.transform.segment_cells.width, five
/ minutes), per model and configuration, one row per segment, venue and sym - its entities, trades and notional, its share of the
/ interval's notional and entities, and the mean confidence and curve end, peak and retain. `uqs segment show` reads these rows back;
/ it computes nothing of its own.
/ .
/ THE KIND: bars (src/etl/core/bars.q). Each interval is a window of the trades' event time, closed once and published once, with a row
/ that arrives late amending a window still open - the bars kind owns lateness, end of day and the restart, so this file declares only
/ what differs. Not rolling: a cell is a statistic of one interval, not a trailing window. Not a custom handler: nothing here is state
/ beyond the open windows.
/ .
/ ONE COMPUTATION. The aggregation is .qpipe.transform.segment_cells.cells (src/etl/transforms/segment_cells.q), which the twin,
/ hdb_flow_segment_stats_backfill, applies to flow_segment's rows of a past window: only a `complete` flow_segment_live row counts, and
/ a complete row is flow_segment's for the same trade, so the live and the batch cells of the same trades agree (tests/q/test_twins.q,
/ and test_flow_segment_stats.q holds the two on one set of rows).
/ .
/ A WINDOW per (model_id; config_id): the kind's `by`. Every cell of an interval and model is published together, so their shares are
/ the whole interval's.
/ .
/ On demand, never with the stack: it reads flow_segment_live, which runs only when started by hand.
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1).

\d .

/ The flow_segment_live rows the aggregation reads, with the window the kind cuts for it.
.qpipe.job.flow_segment_stats.live_rows:update bar_start:`timestamp$() from .qetl.plant.columns[`flow_segment_live;.qpipe.transform.segment_cells.reads,`complete]

\d .

.qetl.transform.define[`flow_segment_stats;`inputs`output`fn`examples!(
    enlist[`live]!enlist .qpipe.job.flow_segment_stats.live_rows;
    .qetl.plant.published `flow_segment_stats;
    {[live] .qpipe.transform.segment_cells.cells live};
    / model m: in the 10:00 interval venue a has two trades of segment 0 (notional 1 and 3) and venue b one of segment 1 (notional 4);
    / a fourth row is a prefix (complete 0b) and is not counted. A trade AT 10:05 opens the next interval (half-open). Shares are of
    / the interval's notional, 4 and 4 of 8, and of its entities, 2 and 1 of 3.
    enlist `inputs`expected!(
        enlist[`live]!enlist ([] source_time:2026.09.17D10:00:05 2026.09.17D10:01:00 2026.09.17D10:02:00 2026.09.17D10:03:00 2026.09.17D10:05:00;
            venue:`a`a`b`b`a; sym:`X`X`Y`Y`X; segment:0 0 1 1 0; label:`noise`noise`informed`informed`noise;
            confidence:0.25 0.75 0.6 0.9 0.5; n_trades:1 1 1 1 1; notional:1 3 4 9 2f;
            curve_end:1 3 5 7 9f; curve_peak:2 4 6 8 10f; curve_retain:0.5 0.5 1 1 0.25;
            model_id:`m`m`m`m`m; config_id:`c`c`c`c`c; complete:11101b;
            bar_start:2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:05:00);
        ([] bar_start:2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:05:00; model_id:`m`m`m; config_id:`c`c`c; segment:0 1 0;
            label:`noise`informed`noise; venue:`a`b`a; sym:`X`Y`X; entities:2 1 1; trades:2 1 1; notional:4 4 2f; share:0.5 0.5 1;
            entity_share:(2%3;1%3;1f); confidence:0.5 0.6 0.5; curve_end:2 5 9f; curve_peak:3 6 10f; curve_retain:0.5 1 0.25; retain_entities:2 1 1)))];

/ Five-minute intervals, closed a minute after they end (a complete row may be that late and still amend one), looked for every five
/ seconds. The kind restores open intervals from the log. End of day waits out the lateness (end_of_day `lateness): the plant stamps a
/ complete row only after the trade's furthest horizon, so a trade of the day's last seconds lands after the roll and must still amend its
/ interval, as the twin counts it.
.qetl.job.stream.at_bars[`flow_segment_stats;`procname`events`event_time`end_of_day`by`transform`outputs`width`lateness`period`note!(
    `flow_segment_stats1;
    `flow_segment_live;
    `source_time;
    `lateness;
    `model_id`config_id;
    `flow_segment_stats;
    enlist `flow_segment_stats;
    .qpipe.transform.segment_cells.width;
    .qpipe.transform.segment_cells.lateness;
    0D00:00:05;
    "flow segmentation's interval statistics off flow_segment_live's complete rows: per five minutes, model, segment, venue and sym. On demand: it needs flow_segment_live1 running")];
