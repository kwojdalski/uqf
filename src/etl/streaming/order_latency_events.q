/ order_latency_events.q - the whole of the per-report order latency job (.qpipe.job.order_latency_events, #3093).
/ .
/ Subscribes to `order_events` and publishes `order_latency` rows for two metrics, one number per report: venue_to_receipt
/ (`receipt_time`, our receipt of the raw record, minus `source_time`, FIX 60, the venue's clock) and sending_to_receipt
/ (`receipt_time` minus `sending_time`, FIX 52), per venue per hour of the row's `time`. The distribution - nearest-rank p50, p90, p99, max, a fixed-edge
/ histogram - and the counts of reports with a missing stamp or a negative latency are in .qetl.plant.order_latency.
/ .
/ ITS SIBLING, order_latency_orders, reads order_lifecycle for the per-order metrics (submit_to_ack, ack_to_first_fill):
/ a bars job reads one table, and the two sets of metrics live on two. They publish disjoint keys of one table.
/ .
/ WHAT IS IN THIS FILE: the input shape, the transform's contract with its worked example, and the declaration. The windows,
/ the lateness rule, end of day and replay are the bars kind's (src/etl/core/bars.q, #946); the aggregation is
/ src/etl/transforms/order_latency.q, shared with hdb_order_latency_events_backfill.

\d .

/ The reports the aggregation reads, with the window the kind cuts for them: the plant's `time`; the latency is measured to `receipt_time`.
.qpipe.job.order_latency_events.report_rows:update bar_start:`timestamp$() from .qetl.plant.columns[`order_events;`time`receipt_time`venue`source_time`sending_time]

\d .

.qetl.transform.define[`order_latency_events;`inputs`output`fn`examples!(
    enlist[`reports]!enlist .qpipe.job.order_latency_events.report_rows;
    .qetl.plant.published `order_latency;
    .qpipe.transform.order_latency.events;
    / Three reports of xsim received in the 10:00 hour. Report 1 took 10ms from the venue and 5ms from its sending; report 2
    / 3ms from the venue and has no SendingTime (missing, never 0); report 3 was stamped 10ms AFTER it was received (a
    / clock problem: negative, counted, kept out of the percentiles) and took 4ms from sending.
    / venue_to_receipt: valid 3ms 10ms; p50 is the 1st of 2 (3ms), p90 and p99 the 2nd (10ms); 3ms is in [1ms,10ms), 10ms in [10ms,100ms).
    / sending_to_receipt: valid 4ms 5ms, both in [1ms,10ms).
    enlist `inputs`expected!(
        enlist[`reports]!enlist ([] time:2026.10.09D10:00:00.010 2026.10.09D10:00:00.020 2026.10.09D10:00:00.030;
            receipt_time:2026.10.09D10:00:00.010 2026.10.09D10:00:00.020 2026.10.09D10:00:00.030;
            venue:3#`xsim;
            source_time:2026.10.09D10:00:00.000 2026.10.09D10:00:00.017 2026.10.09D10:00:00.040;
            sending_time:(2026.10.09D10:00:00.005;0Np;2026.10.09D10:00:00.026);
            bar_start:3#2026.10.09D10:00:00);
        ([] bar_start:2#2026.10.09D10:00:00; venue:2#`xsim; metric:`sending_to_receipt`venue_to_receipt; source:2#`order_events;
            n_valid:2 2j; n_missing:1 0j; n_negative:0 1j;
            p50:0D00:00:00.004 0D00:00:00.003; p90:0D00:00:00.005 0D00:00:00.010; p99:0D00:00:00.005 0D00:00:00.010;
            max_latency:0D00:00:00.005 0D00:00:00.010;
            lt_100us:0 0j; lt_1ms:0 0j; lt_10ms:2 1j; lt_100ms:0 1j; lt_1s:0 0j; lt_10s:0 0j; lt_60s:0 0j; ge_60s:0 0j)))];

/ An hourly bar, closed 5 seconds after its hour ends, looked for every 10 seconds. A window is cut on the plant's
/ `time`, so a report is refused only when its hour is already out. The kind also closes the day's last hours at end of day.
.qetl.job.stream.at_bars[`order_latency_events;`procname`events`by`transform`outputs`owns`width`lateness`period`start_with_all`note!(
    `order_latency_events1;
    `order_events;
    `venue;
    `order_latency_events;
    enlist `order_latency;
    (enlist `source)!enlist `order_events;
    .qpipe.transform.order_latency.width;
    .qpipe.transform.order_latency.lateness;
    0D00:00:10;
    0b;
    "per venue per hour: how long a drop-copy report took from the venue's TransactTime and SendingTime to this stack's receipt, as nearest-rank percentiles and a fixed-edge histogram, with the reports missing a stamp or running backwards counted; the window is the row's time. Not started with the stack: it needs the drop-copy decoder beside it")];
