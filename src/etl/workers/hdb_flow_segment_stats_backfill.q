/ hdb_flow_segment_stats_backfill.q - flow segmentation's interval statistics, re-derived from the HDB (.qpipe.job.hdb_flow_segment_stats_backfill, #3061).
/ .
/ The bounded twin of flow_segment_stats1: for each window, the hdb_flow_segment_stats source reads flow_segment's rows, and the
/ transform cuts them into the live job's intervals and computes their cells with the live job's own function
/ (.qpipe.transform.segment_cells.rows, over .qpipe.transform.segment_cells.cells), into the SAME flow_segment_stats table. The target key is the cell's,
/ so writing a window the live job also published replaces those rows - but model_id is in it, and the live job's cells carry the LIVE model
/ (the newest stored) where the twin's carry the model flow_segment was fitted with for that window: the two are never one key. So the
/ worker is on_conflict `replace on bar_start, which clears every cell of the window whatever its model, and `uqs segment show` never
/ counts a trade twice.
/ .
/ A cell is never split across windows: the worker declares align (the interval) and a run whose --from or --to is not a multiple of
/ it is refused. A row's `time` is its interval's end, so window_column says bar_start: `replace clears the cells the window produced,
/ not the previous window's last.

\d .

/ What this run saw beyond its row count: the cells and the entities they hold.
/ @param batch the transformed cells
/ @return a dictionary
.qpipe.job.hdb_flow_segment_stats_backfill.facts:{[batch]
    if[0=count batch; :(enlist `window)!enlist "empty window"];
    `cells`entities!(count batch;sum batch`entities)}

\d .

/ The live job's cells, from flow_segment rows with no interval yet: the same as flow_segment_stats's example for the same trades.
.qetl.transform.define[`flow_segment_stats_twin;`inputs`output`fn`examples!(
    enlist[`segment_rows]!enlist 0#.qpipe.source.hdb_flow_segment_stats.fixture[];
    .qetl.plant.shape `flow_segment_stats;
    {[segment_rows] .qpipe.transform.segment_cells.rows segment_rows};
    enlist `inputs`expected!(
        enlist[`segment_rows]!enlist .qpipe.source.hdb_flow_segment_stats.fixture[];
        ([] time:2026.09.17D10:05:00 2026.09.17D10:05:00 2026.09.17D10:10:00;
            bar_start:2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:05:00; model_id:`m`m`m; config_id:`c`c`c; segment:0 1 0;
            label:`noise`informed`noise; venue:`a`b`a; sym:`X`Y`X; entities:2 1 1; trades:2 1 1; notional:4 4 2f; share:0.5 0.5 1;
            entity_share:(2%3;1%3;1f); confidence:0.5 0.6 0.5; curve_end:2 5 9f; curve_peak:3 6 10f; curve_retain:0.5 1 0.25; retain_entities:2 1 1)))];

.qetl.job.bounded.define[`hdb_flow_segment_stats_backfill;
    `source`outputs`width`transform`facts`procname`note`target_key`window_column`on_conflict`align`output_reach`twin_of!
        (`hdb_flow_segment_stats;enlist `flow_segment_stats;0D01;`flow_segment_stats_twin;.qpipe.job.hdb_flow_segment_stats_backfill.facts;
         `hdb_flow_segment_stats_backfill1;
         "bounded: re-derives flow segmentation's interval statistics from the HDB's flow_segment with the computation flow_segment_stats1 applies live";
         `bar_start`model_id`config_id`segment`label`venue`sym;`bar_start;`replace;.qpipe.transform.segment_cells.width;.qpipe.transform.segment_cells.width;`flow_segment_stats)];
