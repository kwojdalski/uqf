/ order_latency.q - the order-latency aggregation, shared by the two live bars jobs and their two HDB twins (#3093).
/ .
/ order_latency_events (a bars job on order_events) and order_latency_orders (a bars job on order_lifecycle) publish
/ ONE table, order_latency, and hdb_order_latency_events_backfill and hdb_order_latency_orders_backfill rebuild it from the
/ HDB. All four summarize with this file's `summarize`, and cut their windows with its one `width`, so a live bar and a
/ rebuilt one are the same number by construction.
/ .
/ WHY TWO JOBS. A bars job reads ONE table, and the four metrics need two: venue_to_receipt and sending_to_receipt are
/ one number per report, from order_events; submit_to_ack and ack_to_first_fill are one per order, from order_lifecycle,
/ which is the only place an order's acknowledgement and first fill are on one row. The metrics are disjoint, so the
/ two jobs write disjoint keys (bar_start; venue; metric) into the one table, and a twin of one can never replace the
/ other's rows (which is why each carries its own `source` column: the twins' coverage and any `replace` are scoped to it).
/ .
/ THE WINDOW is the plant's `time`, half-open, one hour. For order_events that is the stamp of the decoded row (see WHICH
/ RECEIPT for how it relates to the receipt a latency is measured to). For order_lifecycle it is the
/ publication of the order's ended row, so an order belongs to the hour it ENDED in, as the plant saw it (a rebuilt
/ lifecycle row's `time` is its done_time; either way the HDB holds the stamp the live job saw). A row of an order still
/ working (final_status open) measures nothing yet and is left out: the order's ended row is counted once, when it comes.
/ Windowing on `time` and never on a venue stamp is what makes live equal batch row for row: the live job and the HDB
/ read the same stamp.
/ .
/ WHICH RECEIPT (decided, #3472, from #3218 JOBS2-4). The receipt of venue_to_receipt and sending_to_receipt is OUR receipt of
/ the RAW record: the `time` of its kafka_message row, carried into order_events as `receipt_time`. The live dropcopy_decoder and
/ hdb_order_events_backfill both set it from that one stamp (.qetl.kafka.process), so the same records give the same latency
/ live and rebuilt. Not the order_events `time`, which is the plant's stamp of the DECODED row and so also counts the decoder's
/ delay (after a backlog it would measure the backlog); not broker_time, the broker's clock, which is null without a broker.
/ .
/ THE WINDOW STAYS ON `time` (the bars framework cuts on the plant's `time`, and so does the HDB partition). So a report is
/ counted in the hour its order_events row was STAMPED, while its latency is measured to `receipt_time`. For a live row the two
/ differ by the decoder's delay, so a report received just before an hour ends and decoded just after is in the next hour's bar
/ with a latency that is the receipt's. For a row rebuilt by hdb_order_events_backfill, `time` IS the record's receipt (so the
/ rebuilt row lands in the receipt's hour), and the live row it replaces may sit in a later hour; rebuilding a window therefore
/ moves such a report between the neighbouring bars, by at most the decoder's delay. The latency itself never differs.
/ .
/ WIDTH. One hour. No daily rollup: percentiles do not merge (the median of two hours' medians is no one's median), so a
/ day's p99 cannot be made from hourly rows, and a daily bar is a second pass over the raw rows. A second width in
/ the table would collide on its key at every midnight. A desk that wants days sets `width` to 1D here (a bars width must divide a
/ day, and the twins' align follows it) and rebuilds; counts, buckets, n_missing and n_negative add across bars.
/ .
/ NEAREST-RANK percentiles over the valid latencies, so a percentile is a latency that happened: the p-th percentile of
/ n values is the ceil(p*n/100)-th smallest, in integers. A negative latency is a clock problem and is counted, not
/ dropped; a missing stamp is counted and never 0. See .qetl.plant.order_latency.

\d .

/ The bar width. The live jobs declare it and the twins cut by it.
.qpipe.transform.order_latency.width:0D01:00:00

/ How long after a window's end a row may still arrive and amend it: the plant stamps a row before a job sees it.
.qpipe.transform.order_latency.lateness:0D00:00:05

/ The lower edge of each histogram bucket: [0,100us), [100us,1ms), [1ms,10ms), [10ms,100ms), [100ms,1s), [1s,10s), [10s,60s), [60s,inf).
.qpipe.transform.order_latency.edges:0D00:00:00.000000000 0D00:00:00.000100000 0D00:00:00.001000000 0D00:00:00.010000000 0D00:00:00.100000000 0D00:00:01.000000000 0D00:00:10.000000000 0D00:01:00.000000000

/ The histogram's columns, one per edge, in order. order_latency's last eight columns.
.qpipe.transform.order_latency.buckets:`lt_100us`lt_1ms`lt_10ms`lt_100ms`lt_1s`lt_10s`lt_60s`ge_60s

/ The statistics each (bar; venue; metric) carries, in column order.
.qpipe.transform.order_latency.stat_cols:`n_valid`n_missing`n_negative`p50`p90`p99`max_latency,.qpipe.transform.order_latency.buckets

/ The nearest-rank percentile of an ascending list: the ceil(p*n/100)-th, by integer arithmetic so no float rounds a rank.
/ @param sorted valid latencies, ascending
/ @param p the percentile, a whole number 1 to 100
/ @return a timespan, null for an empty list
/ @eg .qpipe.transform.order_latency.pick[0D00:00:01 0D00:00:02 0D00:00:03 0D00:00:04;50]  ->  0D00:00:02.000000000
/ @eg .qpipe.transform.order_latency.pick[0#0D;99]  ->  0Nn
.qpipe.transform.order_latency.pick:{[sorted;p]
    n:count sorted;
    $[0=n; 0Nn; sorted -1+(99+(p*n)) div 100]}

/ The latency from a start stamp to an end stamp, null where either is missing: a missing stamp is never read as zero.
/ @param end_t the later stamps
/ @param start_t the earlier stamps
/ @return timespans, null where a stamp is null
/ @eg .qpipe.transform.order_latency.span[2#2026.10.09D10:00:01;2026.10.09D10:00:00,0Np]  ->  0D00:00:01.000000000 0Nn
.qpipe.transform.order_latency.span:{[end_t;start_t]
    lat:end_t-start_t;
    @[lat;where (null end_t) or null start_t;:;0Nn]}

/ What a bar says about its latencies (null for a missing stamp): the counts, nearest-rank percentiles, maximum and histogram.
/ @param lat one bar's latencies, null where a stamp was missing
/ @return a dict of stat_cols
/ @eg .qpipe.transform.order_latency.stats[(0D00:00:00.002;0D00:00:00.5;0Nn;neg 0D00:00:00.001)]`n_negative  ->  1
.qpipe.transform.order_latency.stats:{[lat]
    gone:null lat;
    backwards:(not gone) and lat<0D00:00:00;
    ok:asc lat where not gone or backwards;
    n:count ok;
    idx:.qpipe.transform.order_latency.edges bin ok;
    cnts:`long$sum each idx=/:til count .qpipe.transform.order_latency.edges;
    p:.qpipe.transform.order_latency.pick[ok];
    .qpipe.transform.order_latency.stat_cols!((n;`long$sum gone;`long$sum backwards;p 50;p 90;p 99;$[n=0; 0Nn; last ok]),cnts)}

/ One row per (bar_start; venue; metric) over the observations.
/ @param obs a table of bar_start, venue, metric, source and lat
/ @return order_latency's columns without time, by bar_start, venue, metric
/ @eg count .qpipe.transform.order_latency.summarize ([] bar_start:2#2026.10.09D10:00:00; venue:`xsim`xsim; metric:`submit_to_ack`ack_to_first_fill; source:2#`order_lifecycle; lat:0D00:00:01 0Nn)  ->  2
.qpipe.transform.order_latency.summarize:{[obs]
    shape:.qetl.plant.published `order_latency;
    if[0=count obs; :shape];
    g:0!select lat by bar_start, venue, metric, source from obs;
    s:.qpipe.transform.order_latency.stats each g`lat;
    (cols shape) xcols `bar_start`venue`metric xasc (`bar_start`venue`metric`source#g),'s}

/ The observations of one metric: each row's bar, venue and latency.
/ @param x rows carrying bar_start, venue and the two stamps
/ @param metric the metric's name
/ @param src the table it is measured from
/ @param end_c the column of the later stamp
/ @param start_c the column of the earlier stamp
/ @return a table of bar_start, venue, metric, source and lat
/ @private
.qpipe.transform.order_latency.observe:{[x;metric;src;end_c;start_c]
    ([] bar_start:x`bar_start; venue:x`venue; metric:(count x)#metric; source:(count x)#src;
        lat:.qpipe.transform.order_latency.span[x end_c;x start_c])}

/ The per-report metrics of a window of order_events: venue_to_receipt (receipt_time minus source_time) and
/ sending_to_receipt (receipt_time minus sending_time), over every report whatever its exec_type.
/ @param x order_events rows carrying receipt_time, venue, source_time, sending_time and bar_start
/ @return order_latency's columns without time
/ @eg count .qpipe.transform.order_latency.events ([] receipt_time:enlist 2026.10.09D10:00:01; venue:enlist `xsim; source_time:enlist 2026.10.09D10:00:00; sending_time:enlist 2026.10.09D10:00:00.5; bar_start:enlist 2026.10.09D10:00:00)  ->  2
.qpipe.transform.order_latency.events:{[x]
    o:.qpipe.transform.order_latency.observe[x;`venue_to_receipt;`order_events;`receipt_time;`source_time];
    o,:.qpipe.transform.order_latency.observe[x;`sending_to_receipt;`order_events;`receipt_time;`sending_time];
    .qpipe.transform.order_latency.summarize o}

/ The per-order metrics of a window of order_lifecycle rows: submit_to_ack (ack_time minus created_time) and
/ ack_to_first_fill (first_fill_time minus ack_time), over the orders that ENDED; an open row is left out. An order
/ that was never acknowledged, or never filled, is a missing stamp for the metric that needs it. So is the submit of
/ an order first seen at its ack: with no pending_new, the lifecycle stamps created_time and ack_time from the one
/ report, so their equal stamps measure nothing and submit_to_ack counts it missing, never 0.
/ @param x order_lifecycle rows carrying venue, final_status, created_time, ack_time, first_fill_time and bar_start
/ @return order_latency's columns without time
/ @eg count .qpipe.transform.order_latency.orders ([] venue:2#`xsim; final_status:`filled`open; created_time:2#2026.10.09D10:00:00; ack_time:2#2026.10.09D10:00:01; first_fill_time:2#2026.10.09D10:00:02; bar_start:2#2026.10.09D10:00:00)  ->  2
.qpipe.transform.order_latency.orders:{[x]
    x:select from x where not final_status=`open;
    submitted:update created_time:?[created_time=ack_time;0Np;created_time] from x;
    o:.qpipe.transform.order_latency.observe[submitted;`submit_to_ack;`order_lifecycle;`ack_time;`created_time];
    o,:.qpipe.transform.order_latency.observe[x;`ack_to_first_fill;`order_lifecycle;`first_fill_time;`ack_time];
    .qpipe.transform.order_latency.summarize o}

/ The twins' quality check: a bar's histogram holds exactly its valid latencies, and its percentiles rise from p50 to p99 to the maximum.
/ @param batch order_latency rows
/ @return no failures, or one row naming the check and how many bars failed it
/ @eg count .qpipe.transform.order_latency.check .qetl.plant.published `order_latency  ->  0
.qpipe.transform.order_latency.check:{[batch]
    if[0=count batch; :.qetl.job.bounded.no_failures[]];
    held:sum batch .qpipe.transform.order_latency.buckets;
    any_valid:batch[`n_valid]>0;
    ordered:(batch[`p50]<=batch`p90) and (batch[`p90]<=batch`p99) and batch[`p99]<=batch`max_latency;
    bad:(held<>batch`n_valid) or any_valid and not ordered;
    $[not any bad;
      .qetl.job.bounded.no_failures[];
      ([] check:enlist `latency_shape; status:enlist `fail;
          detail:enlist string[sum bad]," bar(s) whose histogram does not hold its valid latencies, or whose percentiles do not rise")]}

\d .
