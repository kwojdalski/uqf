/ hdb_order_latency_events_backfill.q - rebuild the per-report order latency bars from the HDB (.qpipe.job.hdb_order_latency_events_backfill, #3093).
/ .
/ The bounded twin of the live order_latency_events job. For each window, the hdb_order_stamps source reads the
/ HDB's order_events stamps, this worker's transform cuts them into the live job's windows (.qetl.job.stream.bars.assign, on
/ the plant's `time`, as the live job does) and summarises them with the live job's own function
/ (src/etl/transforms/order_latency.q), and the bars land in the SAME `order_latency` table.
/ .
/ LIVE EQUALS BATCH, row for row, because the two share the stamp the window is cut on (the plant's `time`, stored in the HDB
/ exactly as the live job saw it) and the aggregation. tests/q/test_order_latency.q feeds both the same reports and requires the same rows.
/ .
/ THE KEY IS (bar_start; venue; metric), and the worker is PARTITIONED by `source` (order_events): its sibling
/ hdb_order_latency_orders_backfill writes the other metrics of the same bars, so each declares its partition and a `replace` clears only
/ its own rows of a window, never the sibling's. A bar is one row per key, so a rerun overwrites rather than duplicates.
/ .
/ A bar is never split across windows, so one that straddled a boundary would be built twice from part of its reports. The worker
/ declares align (the bar width) and a run whose --from or --to is not a multiple of it is refused.
/ The output's own `time` is bar_start+width, the bar's END; the live job leaves it for the plant to stamp.

\d .

/ The bars for a window of reports, with the shared aggregation. Kept: `time`, the bar's end.
/ @param reports order_events stamps: time, source_time, sending_time, venue
/ @return one row per bar_start, venue and metric, in order_latency's columns
/ @eg count .qpipe.job.hdb_order_latency_events_backfill.bars .qpipe.source.hdb_order_stamps.fixture[]  ->  2
.qpipe.job.hdb_order_latency_events_backfill.bars:{[reports]
    windowed:.qetl.job.stream.bars.assign[.qpipe.transform.order_latency.width;`time;reports];
    b:.qpipe.transform.order_latency.events windowed;
    (cols .qetl.plant.shape `order_latency) xcols update time:bar_start+.qpipe.transform.order_latency.width from b}

\d .

/ The same bars as the live transform's example, from reports with no bar_start.
.qetl.transform.define[`hdb_order_latency_events;`inputs`output`fn`examples!(
    enlist[`order_events]!enlist 0#.qpipe.source.hdb_order_stamps.fixture[];
    .qetl.plant.shape `order_latency;
    .qpipe.job.hdb_order_latency_events_backfill.bars;
    enlist `inputs`expected!(
        enlist[`order_events]!enlist .qpipe.source.hdb_order_stamps.fixture[];
        ([] time:2#2026.10.09D11:00:00; bar_start:2#2026.10.09D10:00:00; venue:2#`xsim; metric:`sending_to_receipt`venue_to_receipt; source:2#`order_events;
            n_valid:2 2j; n_missing:1 0j; n_negative:0 1j;
            p50:0D00:00:00.004 0D00:00:00.003; p90:0D00:00:00.005 0D00:00:00.010; p99:0D00:00:00.005 0D00:00:00.010;
            max_latency:0D00:00:00.005 0D00:00:00.010;
            lt_100us:0 0j; lt_1ms:0 0j; lt_10ms:2 1j; lt_100ms:0 1j; lt_1s:0 0j; lt_10s:0 0j; lt_60s:0 0j; ge_60s:0 0j)))];

.qetl.job.bounded.define[`hdb_order_latency_events_backfill;
    `source`outputs`width`transform`check`procname`note`target_key`window_column`align`output_reach`twin_of`partition`partition_column`on_conflict!
    (`hdb_order_stamps;enlist `order_latency;1D;`hdb_order_latency_events;
     .qpipe.transform.order_latency.check;
     `hdb_order_latency_events_backfill1;
     "bounded: rebuilds the per-report order latency bars from the HDB's order_events with the aggregation order_latency_events1 applies live; partitioned by source, as its sibling writes other metrics of the same bars";
     `bar_start`venue`metric;`bar_start;.qpipe.transform.order_latency.width;.qpipe.transform.order_latency.width;`order_latency_events;`order_events;`source;`replace)];
