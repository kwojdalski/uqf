/ hdb_order_latency_orders_backfill.q - rebuild the per-order latency bars from the HDB (.qpipe.job.hdb_order_latency_orders_backfill, #3093).
/ .
/ The bounded twin of the live order_latency_orders job. For each window, the hdb_ended_orders source reads the HDB's
/ order_lifecycle rows of orders that ended, this worker's transform cuts them into the live job's windows (on the plant's
/ `time`, as the live job does) and summarises them with the live job's own function
/ (src/etl/transforms/order_latency.q), and the bars land in the SAME `order_latency` table.
/ .
/ Live equals batch, row for row, for the reason in hdb_order_latency_events_backfill, whose sibling this is: the key is
/ (bar_start; venue; metric) and the worker is partitioned by `source` (order_lifecycle), so a `replace` never clears the per-report
/ metrics the sibling wrote into the same bars. The worker declares align (the bar width), as the sibling does.
/ The output's own `time` is bar_start+width, the bar's end.

\d .

/ The bars for a window of ended orders, with the shared aggregation. Kept: `time`, the bar's end.
/ @param ended order_lifecycle rows of ended orders: time, venue, final_status, created_time, ack_time, first_fill_time
/ @return one row per bar_start, venue and metric, in order_latency's columns
/ @eg count .qpipe.job.hdb_order_latency_orders_backfill.bars .qpipe.source.hdb_ended_orders.fixture[]  ->  2
.qpipe.job.hdb_order_latency_orders_backfill.bars:{[ended]
    windowed:.qetl.job.stream.bars.assign[.qpipe.transform.order_latency.width;`time;ended];
    b:.qpipe.transform.order_latency.orders windowed;
    (cols .qetl.plant.shape `order_latency) xcols update time:bar_start+.qpipe.transform.order_latency.width from b}

\d .

/ The same bars as the live transform's example, from the ended orders with no bar_start.
.qetl.transform.define[`hdb_order_latency_orders;`inputs`output`fn`examples!(
    enlist[`order_lifecycle]!enlist 0#.qpipe.source.hdb_ended_orders.fixture[];
    .qetl.plant.shape `order_latency;
    .qpipe.job.hdb_order_latency_orders_backfill.bars;
    enlist `inputs`expected!(
        enlist[`order_lifecycle]!enlist .qpipe.source.hdb_ended_orders.fixture[];
        ([] time:2#2026.10.09D11:00:00; bar_start:2#2026.10.09D10:00:00; venue:2#`xsim; metric:`ack_to_first_fill`submit_to_ack; source:2#`order_lifecycle;
            n_valid:2 2j; n_missing:2 1j; n_negative:0 1j;
            p50:0D00:00:00.050 0D00:00:00.002; p90:0D00:00:00.100 0D00:00:00.004; p99:0D00:00:00.100 0D00:00:00.004;
            max_latency:0D00:00:00.100 0D00:00:00.004;
            lt_100us:0 0j; lt_1ms:0 0j; lt_10ms:0 2j; lt_100ms:1 0j; lt_1s:1 0j; lt_10s:0 0j; lt_60s:0 0j; ge_60s:0 0j)))];

.qetl.job.bounded.define[`hdb_order_latency_orders_backfill;
    `source`outputs`width`transform`check`procname`note`target_key`window_column`align`output_reach`twin_of`partition`partition_column`on_conflict!
    (`hdb_ended_orders;enlist `order_latency;1D;`hdb_order_latency_orders;
     .qpipe.transform.order_latency.check;
     `hdb_order_latency_orders_backfill1;
     "bounded: rebuilds the per-order latency bars from the HDB's order_lifecycle with the aggregation order_latency_orders1 applies live; partitioned by source, as its sibling writes other metrics of the same bars";
     `bar_start`venue`metric;`bar_start;.qpipe.transform.order_latency.width;.qpipe.transform.order_latency.width;`order_latency_orders;`order_lifecycle;`source;`replace)];
