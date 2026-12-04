/ order_latency_orders.q - the whole of the per-order latency job (.qpipe.job.order_latency_orders, #3093).
/ .
/ Subscribes to `order_lifecycle` and publishes `order_latency` rows for two metrics, one number per order that ENDED:
/ submit_to_ack (ack_time minus created_time: pending_new, or the first report, to the acknowledgement `new`) and
/ ack_to_first_fill (first_fill_time minus ack_time), per venue per hour of the ended row's receipt. An order that was
/ rejected before an ack, or ended without a fill, has a missing stamp for the metric that needs it: counted in n_missing,
/ never read as 0. The open rows order_lifecycle publishes at end of day measure nothing yet and are left out, so an order
/ that works for days is counted once, in the hour it ended.
/ .
/ ITS SIBLING, order_latency_events, reads order_events for the per-report metrics. See src/etl/transforms/order_latency.q for
/ why they are two jobs and what a window is.
/ .
/ WHAT IS IN THIS FILE: the input shape, the transform's contract with its worked example, and the declaration. The aggregation
/ is shared with hdb_order_latency_orders_backfill.

\d .

/ The lifecycle rows the aggregation reads, with the window the kind cuts for them: the plant's receipt `time`.
.qpipe.job.order_latency_orders.order_rows:update bar_start:`timestamp$() from .qetl.plant.columns[`order_lifecycle;`time`venue`final_status`created_time`ack_time`first_fill_time]

\d .

.qetl.transform.define[`order_latency_orders;`inputs`output`fn`examples!(
    enlist[`ended]!enlist .qpipe.job.order_latency_orders.order_rows;
    .qetl.plant.published `order_latency;
    .qpipe.transform.order_latency.orders;
    / Five lifecycle rows of xsim in the 10:00 hour. Order 1 was acknowledged 2ms after creation and first filled 50ms later.
    / Order 2 was acknowledged after 4ms and canceled unfilled (no first fill). Order 3 was rejected before an ack (neither stamp).
    / Order 4 is an open row, left out. Order 5 was acknowledged BEFORE it was created (negative, a clock problem) and filled 100ms after its ack.
    / submit_to_ack: valid 2ms 4ms (p50 the 1st, p90 and p99 the 2nd), one missing (3), one negative (5); both in [1ms,10ms).
    / ack_to_first_fill: valid 50ms 100ms, two missing (2, 3); 50ms is in [10ms,100ms), 100ms in [100ms,1s).
    enlist `inputs`expected!(
        enlist[`ended]!enlist ([] time:5#2026.10.09D10:30:00; venue:5#`xsim;
            final_status:`filled`canceled`rejected`open`filled;
            created_time:2026.10.09D10:00:00.000 2026.10.09D10:00:00.000 2026.10.09D10:00:00.000 2026.10.09D10:00:00.000 2026.10.09D10:00:00.010;
            ack_time:(2026.10.09D10:00:00.002;2026.10.09D10:00:00.004;0Np;2026.10.09D10:00:00.001;2026.10.09D10:00:00.005);
            first_fill_time:(2026.10.09D10:00:00.052;0Np;0Np;0Np;2026.10.09D10:00:00.105);
            bar_start:5#2026.10.09D10:00:00);
        ([] bar_start:2#2026.10.09D10:00:00; venue:2#`xsim; metric:`ack_to_first_fill`submit_to_ack; source:2#`order_lifecycle;
            n_valid:2 2j; n_missing:2 1j; n_negative:0 1j;
            p50:0D00:00:00.050 0D00:00:00.002; p90:0D00:00:00.100 0D00:00:00.004; p99:0D00:00:00.100 0D00:00:00.004;
            max_latency:0D00:00:00.100 0D00:00:00.004;
            lt_100us:0 0j; lt_1ms:0 0j; lt_10ms:0 2j; lt_100ms:1 0j; lt_1s:1 0j; lt_10s:0 0j; lt_60s:0 0j; ge_60s:0 0j)))];

/ An hourly bar, closed 5 seconds after its hour ends, looked for every 10 seconds. A window is cut on the plant's
/ receipt `time` of the lifecycle row, so a row is refused only when its hour is already out.
.qetl.job.stream.at_bars[`order_latency_orders;`procname`events`by`transform`outputs`owns`width`lateness`period`start_with_all`note!(
    `order_latency_orders1;
    `order_lifecycle;
    `venue;
    `order_latency_orders;
    enlist `order_latency;
    (enlist `source)!enlist `order_lifecycle;
    .qpipe.transform.order_latency.width;
    .qpipe.transform.order_latency.lateness;
    0D00:00:10;
    0b;
    "per venue per hour: how long an order that ended took from its creation to its acknowledgement and from its acknowledgement to its first fill, as nearest-rank percentiles and a fixed-edge histogram, with the orders missing a stamp or running backwards counted; the window is the receipt time of the ended row. Not started with the stack: it needs order_lifecycle1 beside it")];
