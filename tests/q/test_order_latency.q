/ test_order_latency.q - the order latency aggregation and the two live jobs that use it (.qt.qpipe.transform.order_latency, #3093).
/ .
/ The expected values are computed BY HAND from latencies chosen so the nearest-rank percentiles and the histogram buckets are
/ readable off the list: ten latencies sorted ascending, so p50 is the 5th, p90 the 9th, p99 the 10th. Then the counts (a missing stamp
/ and a backwards one are counted, never zero, never dropped), live equals batch, and the synthetic drop copy end to end.

.qt.qpipe.transform.order_latency.afterNamespace_restore:{[]
    .qt.fixture.dropcopy.restore[];
    .qetl.job.stream.reset each `order_latency_events`order_latency_orders;
    {(` sv (.qetl.job.stream.namespace x),`now) set {[] .z.p}} each `order_latency_events`order_latency_orders;}

/ What the tree-wide checks (tests/q/test_twins.q, test_replay_equivalence.q) read from a job's own suite. The twin takes the raw HDB
/ columns, not the stream transform's inputs, so the equivalence is held by the live job and the worker over one set of rows,
/ in the twins' test file.

.qt.qpipe.job.order_latency_events.twin_renames:()!()
.qt.qpipe.job.order_latency_events.twin_test:"tests/q/test_hdb_order_latency_backfill.q: the live job and the worker over one hour of reports, row for row"
.qt.qpipe.job.order_latency_events.replay_excluded:"a bars job: its replay rules are the bars kind's, scripted there through exec_bars, crypto_book_1s and book_liquidity_1m; it adds no time rule of its own, and cuts on the plant's receipt time, which the kind refuses only when the window is already out"

.qt.qpipe.job.order_latency_orders.twin_renames:()!()
.qt.qpipe.job.order_latency_orders.twin_test:"tests/q/test_hdb_order_latency_backfill.q: the live job and the worker over one hour of orders, row for row"
.qt.qpipe.job.order_latency_orders.replay_excluded:"a bars job: its replay rules are the bars kind's, scripted there through exec_bars, crypto_book_1s and book_liquidity_1m; it adds no time rule of its own, and cuts on the plant's receipt time, which the kind refuses only when the window is already out"

/ What tests/q/test_job_output_contracts.q drives the job with: a batch of rows, and the day's end, which closes the hour.
.qt.qpipe.job.order_latency_events.contract_driver:{[]
    was:.qpipe.job.order_latency_events.now;
    .qpipe.job.order_latency_events.now:{[] 2026.10.09D09:00:00};
    .qpipe.job.order_latency_events.on_batch[`order_events;.qt.qpipe.transform.order_latency.fixture[]];
    .qpipe.job.order_latency_events.on_endofday 2026.10.09;
    .qpipe.job.order_latency_events.now:was;}

/ What tests/q/test_job_output_contracts.q drives the job with: a batch of rows, and the day's end, which closes the hour.
.qt.qpipe.job.order_latency_orders.contract_driver:{[]
    was:.qpipe.job.order_latency_orders.now;
    .qpipe.job.order_latency_orders.now:{[] 2026.10.09D09:00:00};
    .qpipe.job.order_latency_orders.on_batch[`order_lifecycle;.qt.qpipe.transform.order_latency.lifecycle[]];
    .qpipe.job.order_latency_orders.on_endofday 2026.10.09;
    .qpipe.job.order_latency_orders.now:was;}

/ Ten valid latencies, ascending, one per bucket's edge case: 50us, 200us, 2ms, 3ms, 20ms, 30ms, 200ms, 2s, 15s, 90s.
.qt.qpipe.transform.order_latency.ten:{[] 0D00:00:00.000050 0D00:00:00.000200 0D00:00:00.002 0D00:00:00.003 0D00:00:00.020 0D00:00:00.030 0D00:00:00.200 0D00:00:02 0D00:00:15 0D00:01:30}

/ The same ten, doubled: 100us (an edge: it is in [100us,1ms)), 400us, 4ms, 6ms, 40ms, 60ms, 400ms, 4s, 30s, 180s.
.qt.qpipe.transform.order_latency.twenty:{[] 2*.qt.qpipe.transform.order_latency.ten[]}

/ order_events stamps for one venue: a report received at time t is stamped lat before by the venue and 2*lat before by sending.
/ @param v the venue
/ @param t0 the first receipt time, then a second apart
/ @param lat the venue latencies
.qt.qpipe.transform.order_latency.reports:{[v;t0;lat]
    t:t0+1000000000*til count lat;
    ([] time:t; receipt_time:t; venue:(count lat)#v; source_time:t-lat; sending_time:t-2*lat; exec_type:(count lat)#`new)}

/ The hour 10:00's reports of the suite: xsim's ten, a report with neither stamp, one stamped after it was received (and no SendingTime),
/ ysim's one report of 1ms, and an xsim report at exactly 11:00:00, which opens the next bar.
.qt.qpipe.transform.order_latency.fixture:{[]
    t:2026.10.09D10:00:00;
    base:.qt.qpipe.transform.order_latency.reports[`xsim;t;.qt.qpipe.transform.order_latency.ten[]];
    odd:([] time:(t+20000000000;t+21000000000); receipt_time:(t+20000000000;t+21000000000); venue:2#`xsim; source_time:(0Np;t+21005000000); sending_time:(0Np;0Np); exec_type:2#`new);
    other:.qt.qpipe.transform.order_latency.reports[`ysim;t+30000000000;enlist 0D00:00:00.001];
    nxt:update time:2026.10.09D11:00:00, receipt_time:2026.10.09D11:00:00, source_time:2026.10.09D10:59:59.990, sending_time:2026.10.09D10:59:59.980 from 1#base;
    base,odd,other,nxt}

/ One bar's row of the summary.
.qt.qpipe.transform.order_latency.row:{[rows;b;v;m] first select from rows where bar_start=b, venue=v, metric=m}

.qt.qpipe.transform.order_latency.test_the_percentiles_of_ten_latencies_are_the_fifth_the_ninth_and_the_tenth:{[t]
    s:.qpipe.transform.order_latency.stats .qt.qpipe.transform.order_latency.ten[];
    .qunit.assertEquals[s`p50;0D00:00:00.020;"ceil(0.5*10) = the 5th smallest"];
    .qunit.assertEquals[s`p90;0D00:00:15;"ceil(0.9*10) = the 9th"];
    .qunit.assertEquals[s`p99;0D00:01:30;"ceil(0.99*10) = the 10th"];
    .qunit.assertEquals[s`max_latency;0D00:01:30;"the largest"];
    .qunit.assertEquals[(s`n_valid;s`n_missing;s`n_negative);3#10 0 0j;"ten valid and nothing missing or backwards"]};

.qt.qpipe.transform.order_latency.test_the_histogram_puts_each_latency_in_its_half_open_bucket:{[t]
    s:.qpipe.transform.order_latency.stats .qt.qpipe.transform.order_latency.ten[];
    b:.qpipe.transform.order_latency.buckets;
    .qunit.assertEquals[s b;1 1 2 2 1 1 1 1j;"50us | 200us | 2ms 3ms | 20ms 30ms | 200ms | 2s | 15s | 90s"];
    d:.qpipe.transform.order_latency.stats .qt.qpipe.transform.order_latency.twenty[];
    .qunit.assertEquals[d b;0 2 2 2 1 1 1 1j;"doubled: 100us is the LOWER edge of [100us,1ms), so it is not in lt_100us"];
    .qunit.assertEquals[sum s b;s`n_valid;"the buckets hold exactly the valid latencies"]};

.qt.qpipe.transform.order_latency.test_a_zero_latency_is_valid_and_lands_in_the_first_bucket:{[t]
    s:.qpipe.transform.order_latency.stats enlist 0D;
    .qunit.assertEquals[(s`n_valid;s`lt_100us;s`p50);(1j;1j;0D);"zero is a latency, not a missing stamp"]};

.qt.qpipe.transform.order_latency.test_missing_and_negative_stamps_are_counted_and_kept_out_of_the_percentiles:{[t]
    lat:.qt.qpipe.transform.order_latency.ten[],(0Nn;0Nn;0Nn;neg 0D00:00:00.001;neg 0D00:00:09);
    s:.qpipe.transform.order_latency.stats lat;
    .qunit.assertEquals[(s`n_valid;s`n_missing;s`n_negative);10 3 2j;"three missing, two backwards, ten valid"];
    .qunit.assertEquals[(s`p50;s`p99;s`max_latency);(0D00:00:00.020;0D00:01:30;0D00:01:30);"the percentiles are those of the ten, not skewed by the others"];
    .qunit.assertEquals[sum s .qpipe.transform.order_latency.buckets;10j;"and so is the histogram"]};

.qt.qpipe.transform.order_latency.test_a_bar_of_only_missing_stamps_has_counts_and_no_latencies:{[t]
    s:.qpipe.transform.order_latency.stats 3#0Nn;
    .qunit.assertEquals[(s`n_valid;s`n_missing;s`n_negative);0 3 0j;"three missing"];
    .qunit.assertTrue[all null s`p50`p90`p99`max_latency;"no percentile where there is no latency"];
    s2:.qpipe.transform.order_latency.stats 0#0D;
    .qunit.assertEquals[s2`n_valid;0j;"an empty bar is zero"]};

.qt.qpipe.transform.order_latency.test_pick_is_the_nearest_rank_by_integer_arithmetic:{[t]
    s:0D00:00:01*1+til 100;
    .qunit.assertEquals[.qpipe.transform.order_latency.pick[s;99];0D00:01:39;"the 99th of 100"];
    .qunit.assertEquals[.qpipe.transform.order_latency.pick[s;50];0D00:00:50;"the 50th of 100"];
    .qunit.assertEquals[.qpipe.transform.order_latency.pick[s 0 1 2;50];0D00:00:02;"the 2nd of 3: ceil(1.5)"];
    .qunit.assertEquals[.qpipe.transform.order_latency.pick[enlist 0D00:00:07;99];0D00:00:07;"one latency is every percentile"]};

.qt.qpipe.transform.order_latency.test_span_is_null_where_either_stamp_is_missing:{[t]
    e:2026.10.09D10:00:01,2026.10.09D10:00:01,0Np;
    s:2026.10.09D10:00:00,0Np,2026.10.09D10:00:00;
    .qunit.assertEquals[.qpipe.transform.order_latency.span[e;s];0D00:00:01,0Nn,0Nn;"a missing stamp is null, never read as 0"]};

/ --- per-report metrics, by hand ----------------------------------------------

.qt.qpipe.transform.order_latency.windowed_events:{[]
    .qetl.job.stream.bars.assign[.qpipe.transform.order_latency.width;`time;.qt.qpipe.transform.order_latency.fixture[]]}

.qt.qpipe.transform.order_latency.test_venue_to_receipt_of_the_fixture_matches_the_hand_computation:{[t]
    r:.qpipe.transform.order_latency.events .qt.qpipe.transform.order_latency.windowed_events[];
    x:.qt.qpipe.transform.order_latency.row[r;2026.10.09D10:00:00;`xsim;`venue_to_receipt];
    .qunit.assertEquals[(x`n_valid;x`n_missing;x`n_negative);10 1 1j;"ten valid, the report with no TransactTime missing, the one stamped after receipt negative"];
    .qunit.assertEquals[(x`p50;x`p90;x`p99;x`max_latency);(0D00:00:00.020;0D00:00:15;0D00:01:30;0D00:01:30);"5th, 9th and 10th of the ten, and the largest"];
    .qunit.assertEquals[x .qpipe.transform.order_latency.buckets;1 1 2 2 1 1 1 1j;"the histogram"];
    .qunit.assertEquals[x`source;`order_events;"measured from order_events"]};

.qt.qpipe.transform.order_latency.test_sending_to_receipt_counts_both_odd_reports_as_missing:{[t]
    r:.qpipe.transform.order_latency.events .qt.qpipe.transform.order_latency.windowed_events[];
    x:.qt.qpipe.transform.order_latency.row[r;2026.10.09D10:00:00;`xsim;`sending_to_receipt];
    .qunit.assertEquals[(x`n_valid;x`n_missing;x`n_negative);10 2 0j;"neither odd report has a SendingTime"];
    .qunit.assertEquals[(x`p50;x`p90;x`p99;x`max_latency);(0D00:00:00.040;0D00:00:30;0D00:03:00;0D00:03:00);"the doubled latencies"];
    .qunit.assertEquals[x .qpipe.transform.order_latency.buckets;0 2 2 2 1 1 1 1j;"100us is in [100us,1ms)"]};

.qt.qpipe.transform.order_latency.test_every_report_is_accounted_for_in_exactly_one_count:{[t]
    w:.qt.qpipe.transform.order_latency.windowed_events[];
    r:.qpipe.transform.order_latency.events w;
    per:select seen:count i by bar_start, venue from w;
    got:select total:first n_valid+n_missing+n_negative by bar_start, venue, metric from r;
    chk:0!select first total by bar_start, venue from got;
    .qunit.assertEquals[chk`total;(0!per)`seen;"n_valid + n_missing + n_negative is the reports the bar saw, for both metrics"]};

.qt.qpipe.transform.order_latency.test_a_report_exactly_on_the_hour_opens_the_next_bar_and_each_venue_has_its_own:{[t]
    r:.qpipe.transform.order_latency.events .qt.qpipe.transform.order_latency.windowed_events[];
    nxt:.qt.qpipe.transform.order_latency.row[r;2026.10.09D11:00:00;`xsim;`venue_to_receipt];
    .qunit.assertEquals[(nxt`n_valid;nxt`p50);(1j;0D00:00:00.010);"10ms from the venue, in the 11:00 bar"];
    y:.qt.qpipe.transform.order_latency.row[r;2026.10.09D10:00:00;`ysim;`venue_to_receipt];
    .qunit.assertEquals[(y`n_valid;y`p50;y`p99;y`lt_1ms;y`lt_10ms);(1j;0D00:00:00.001;0D00:00:00.001;0j;1j);"ysim's 1ms is the lower edge of [1ms,10ms), so lt_1ms excludes it"]};

.qt.qpipe.transform.order_latency.test_a_row_of_the_fixture_that_is_not_new_is_measured_whatever_its_exec_type:{[t]
    w:.qt.qpipe.transform.order_latency.windowed_events[];
    w2:update exec_type:`fill from w;
    .qunit.assertEquals[.qpipe.transform.order_latency.events w2;.qpipe.transform.order_latency.events w;"every report counts, whatever it reports"]};

/ --- per-order metrics ----------------------------------------------------------

/ Ten filled orders of xsim whose submit_to_ack are the ten latencies and whose ack_to_first_fill are twice them, a rejected order (no ack, no fill),
/ an order canceled unfilled (acknowledged, no fill), one acknowledged before it was created, and an open row, which measures nothing.
.qt.qpipe.transform.order_latency.lifecycle:{[]
    c:2026.10.09D10:00:00+1000000000*til 10;
    ten:.qt.qpipe.transform.order_latency.ten[];
    ok:([] time:c+0D00:10; venue:10#`xsim; final_status:10#`filled; created_time:c; ack_time:c+ten; first_fill_time:c+ten+2*ten);
    odd:([] time:4#2026.10.09D10:30:00; venue:4#`xsim; final_status:`rejected`canceled`filled`open;
        created_time:4#2026.10.09D10:20:00;
        ack_time:(0Np;2026.10.09D10:20:01;2026.10.09D10:19:59;2026.10.09D10:20:01);
        first_fill_time:(0Np;0Np;2026.10.09D10:20:02;0Np));
    ok,odd}

.qt.qpipe.transform.order_latency.test_submit_to_ack_and_ack_to_first_fill_of_the_fixture_match_the_hand_computation:{[t]
    w:.qetl.job.stream.bars.assign[.qpipe.transform.order_latency.width;`time;.qt.qpipe.transform.order_latency.lifecycle[]];
    r:.qpipe.transform.order_latency.orders w;
    a:.qt.qpipe.transform.order_latency.row[r;2026.10.09D10:00:00;`xsim;`submit_to_ack];
    f:.qt.qpipe.transform.order_latency.row[r;2026.10.09D10:00:00;`xsim;`ack_to_first_fill];
    / submit_to_ack: the ten, and the canceled order's 1s: eleven valid; the reject has no ack; the filled one acknowledged 1s before its creation is negative
    .qunit.assertEquals[(a`n_valid;a`n_missing;a`n_negative);11 1 1j;"eleven valid, the reject missing, one backwards"];
    .qunit.assertEquals[(a`p50;a`p90;a`p99;a`max_latency);(0D00:00:00.030;0D00:00:15;0D00:01:30;0D00:01:30);"6th, 10th and 11th of the eleven"];
    .qunit.assertEquals[a .qpipe.transform.order_latency.buckets;1 1 2 2 1 2 1 1j;"1s and 2s are both in [1s,10s)"];
    / ack_to_first_fill: the doubled ten, and the odd order's 3s (its first fill 3s after an ack stamped before its creation): eleven valid; the reject and the unfilled are missing
    .qunit.assertEquals[(f`n_valid;f`n_missing;f`n_negative);11 2 0j;"eleven valid, two with no first fill or no ack"];
    .qunit.assertEquals[(f`p50;f`p90;f`p99;f`max_latency);(0D00:00:00.060;0D00:00:30;0D00:03:00;0D00:03:00);"6th, 10th and 11th of the eleven"];
    .qunit.assertEquals[f .qpipe.transform.order_latency.buckets;0 2 2 2 1 2 1 1j;"the histogram"];
    .qunit.assertEquals[a`source;`order_lifecycle;"measured from order_lifecycle"]};

.qt.qpipe.transform.order_latency.test_an_open_row_is_not_counted:{[t]
    w:.qetl.job.stream.bars.assign[.qpipe.transform.order_latency.width;`time;.qt.qpipe.transform.order_latency.lifecycle[]];
    r:.qpipe.transform.order_latency.orders w;
    a:.qt.qpipe.transform.order_latency.row[r;2026.10.09D10:00:00;`xsim;`submit_to_ack];
    .qunit.assertEquals[(a`n_valid)+(a`n_missing)+a`n_negative;13j;"thirteen ended orders; the fourteenth row is open and measures nothing yet"]};

.qt.qpipe.transform.order_latency.test_summarise_and_the_job_transforms_are_empty_for_no_rows:{[t]
    shape:.qetl.plant.published `order_latency;
    .qunit.assertEquals[.qpipe.transform.order_latency.summarize 0#.qpipe.transform.order_latency.observe[.qt.qpipe.transform.order_latency.windowed_events[];`m;`s;`time;`source_time];shape;"no observations, no rows"];
    .qunit.assertEquals[count .qpipe.transform.order_latency.orders select from .qt.qpipe.transform.order_latency.lifecycle[] where final_status=`open;0;"only open rows, no rows"]};

.qt.qpipe.transform.order_latency.test_the_check_passes_sound_bars_and_refuses_a_histogram_that_misses_a_latency:{[t]
    r:.qpipe.transform.order_latency.events .qt.qpipe.transform.order_latency.windowed_events[];
    .qunit.assertEquals[count .qpipe.transform.order_latency.check r;0;"the aggregation's own rows pass"];
    bad:update lt_1s:lt_1s+1 from r;
    .qunit.assertEquals[(.qpipe.transform.order_latency.check bad)`detail;enlist "6 bar(s) whose histogram does not hold its valid latencies, or whose percentiles do not rise";"a histogram that disagrees with n_valid"];
    out:update p50:p99+1 from r where n_valid>0;
    .qunit.assertEquals[(.qpipe.transform.order_latency.check out)`check;enlist `latency_shape;"percentiles that fall"]};

.qt.qpipe.transform.order_latency.test_the_edges_and_the_table_agree:{[t]
    e:.qpipe.transform.order_latency.edges;
    .qunit.assertEquals[count e;count .qpipe.transform.order_latency.buckets;"a bucket for each edge"];
    .qunit.assertEquals[e;asc e;"ascending"];
    .qunit.assertEquals[(-8#cols .qetl.plant.published `order_latency);.qpipe.transform.order_latency.buckets;"the table's last eight columns are the buckets, in order"];
    .qunit.assertEquals[.qpipe.transform.order_latency.stat_cols;(cols .qetl.plant.published `order_latency) except `bar_start`venue`metric`source;"the statistics are the rest of the row"]};

/ --- live equals batch -------------------------------------------------------

/ Drive a live bars job with one batch and the end of its day; the rows it published.
.qt.qpipe.transform.order_latency.live:{[job;tbl;rows]
    .qt.fixture.dropcopy.ready job;
    ns:.qetl.job.stream.namespace job;
    (` sv ns,`now) set {[] 2026.10.09D09:00:00};
    (get ` sv ns,`on_batch)[tbl;rows];
    (get ` sv ns,`on_endofday) 2026.10.09;
    .qt.fixture.dropcopy.rows_of `order_latency}

/ Rows in a fixed order, without the plant's stamp.
.qt.qpipe.transform.order_latency.same:{[rows] `bar_start`venue`metric xasc (cols[rows] except `time)#rows}

.qt.qpipe.transform.order_latency.test_the_live_events_job_and_its_twin_publish_the_same_rows:{[t]
    ev:.qt.qpipe.transform.order_latency.fixture[];
    live:.qt.qpipe.transform.order_latency.live[`order_latency_events;`order_events;ev];
    batch:.qpipe.job.hdb_order_latency_events_backfill.bars ev;
    .qunit.assertEquals[count batch;6;"xsim's two metrics in two hours, ysim's two metrics"];
    .qunit.assertEquals[.qt.qpipe.transform.order_latency.same live;.qt.qpipe.transform.order_latency.same batch;"live equals batch, row for row and column for column"];
    .qunit.assertEquals[(distinct batch`time);2026.10.09D11:00:00 2026.10.09D12:00:00;"the twin stamps a bar with its end"]};

.qt.qpipe.transform.order_latency.test_the_live_orders_job_and_its_twin_publish_the_same_rows:{[t]
    lc:.qt.qpipe.transform.order_latency.lifecycle[];
    live:.qt.qpipe.transform.order_latency.live[`order_latency_orders;`order_lifecycle;lc];
    batch:.qpipe.job.hdb_order_latency_orders_backfill.bars select from lc where not final_status=`open;
    .qunit.assertEquals[count live;2;"two metrics, one bar"];
    .qunit.assertEquals[.qt.qpipe.transform.order_latency.same live;.qt.qpipe.transform.order_latency.same batch;"live equals batch; the twin's source never returns an open row, the live job leaves it out itself"];
    all_:.qpipe.job.hdb_order_latency_orders_backfill.bars lc;
    .qunit.assertEquals[.qt.qpipe.transform.order_latency.same all_;.qt.qpipe.transform.order_latency.same batch;"and given the open row the twin leaves it out too"]};

.qt.qpipe.transform.order_latency.test_the_two_live_jobs_publish_disjoint_keys_of_one_table:{[t]
    a:.qt.qpipe.transform.order_latency.live[`order_latency_events;`order_events;.qt.qpipe.transform.order_latency.fixture[]];
    b:.qt.qpipe.transform.order_latency.live[`order_latency_orders;`order_lifecycle;.qt.qpipe.transform.order_latency.lifecycle[]];
    k:{x`bar_start`venue`metric};
    .qunit.assertEquals[count (k a) inter k b;0;"no (bar; venue; metric) in both: neither job overwrites the other"];
    .qunit.assertEquals[(distinct a`source;distinct b`source);(enlist `order_events;enlist `order_lifecycle);"each is its own source, the column the twins are partitioned by"]};

/ A report the decoder published 5s after the record arrived: `time` is the decoded row's stamp, `receipt_time` the record's (#3472).
/ Measured to `time` the venue latency would be 5.01s; measured to `receipt_time` it is 10ms. Both stamps are in the 10:00 hour.
.qt.qpipe.transform.order_latency.test_the_latency_is_measured_to_the_records_receipt_not_the_decoded_rows_time:{[t]
    x:([] time:enlist 2026.10.09D10:00:05; receipt_time:enlist 2026.10.09D10:00:00.000; venue:enlist `xsim;
        source_time:enlist 2026.09.09D00:00:00; sending_time:enlist 2026.10.09D00:00:00; bar_start:enlist 2026.10.09D10:00:00);
    y:update source_time:2026.10.08D23:59:59.990, sending_time:2026.10.08D23:59:59.980, receipt_time:2026.10.09D00:00:00, time:2026.10.09D00:00:05, bar_start:2026.10.09D00:00:00 from x;
    r:.qpipe.transform.order_latency.events y;
    v:.qt.qpipe.transform.order_latency.row[r;2026.10.09D00:00:00;`xsim;`venue_to_receipt];
    s:.qt.qpipe.transform.order_latency.row[r;2026.10.09D00:00:00;`xsim;`sending_to_receipt];
    .qunit.assertEquals[(v`n_valid;v`p50;v`max_latency);(1j;0D00:00:00.010;0D00:00:00.010);"venue_to_receipt is receipt_time minus source_time, whatever time says"];
    .qunit.assertEquals[(s`n_valid;s`p50);(1j;0D00:00:00.020);"sending_to_receipt is receipt_time minus sending_time"]};

/ --- the drop copy, end to end ---------------------------------------------------

.qt.qpipe.transform.order_latency.test_the_synthetic_drop_copy_gives_consistent_latency_rows_from_both_jobs:{[t]
    ev:.qt.fixture.dropcopy.events 3;
    / the events job
    ev_rows:.qt.qpipe.transform.order_latency.live[`order_latency_events;`order_events;ev];
    n:count ev;
    got:0!select total:sum n_valid+n_missing+n_negative by metric from ev_rows;
    .qunit.assertEquals[got`total;2#n;"both metrics account for every report"];
    v:.qt.qpipe.transform.order_latency.row[ev_rows;2026.10.09D09:00:00;`xsim;`venue_to_receipt];
    lat:asc (ev`receipt_time)-ev`source_time;
    .qunit.assertEquals[v`max_latency;last lat;"the largest is the largest, computed independently"];
    .qunit.assertEquals[v`p50;lat -1+ceiling 0.5*count lat;"the median, nearest rank"];
    .qunit.assertEquals[sum v .qpipe.transform.order_latency.buckets;v`n_valid;"the histogram holds the valid latencies"];
    s:.qt.qpipe.transform.order_latency.row[ev_rows;2026.10.09D09:00:00;`xsim;`sending_to_receipt];
    .qunit.assertEquals[(s`p50;s`max_latency;s`lt_10ms);(0D00:00:00.002;0D00:00:00.002;n);"the record was received 2ms after its SendingTime (the broker's time): the decoded row's later stamp does not count"];
    / the orders job, fed the lifecycle of the same reports
    .qt.fixture.dropcopy.ready `order_lifecycle;
    .qpipe.job.order_lifecycle.on_batch[`order_events;ev];
    done:select from .qt.fixture.dropcopy.rows_of `order_lifecycle where final_status<>`open;
    done:update time:done_time from done;
    ord_rows:.qt.qpipe.transform.order_latency.live[`order_latency_orders;`order_lifecycle;done];
    a:.qt.qpipe.transform.order_latency.row[ord_rows;2026.10.09D09:00:00;`xsim;`submit_to_ack];
    .qunit.assertEquals[(a`n_valid)+(a`n_missing)+a`n_negative;count done;"every ended order is counted once"];
    / the synthetic source sends no pending_new: each order is first seen at its ack, so no submit is measured
    .qunit.assertEquals[(a`n_valid;a`n_missing);(0;count done);"an order first seen at its ack has no submit stamp: missing, never 0"]};

.qt.qpipe.job.order_latency_events.test_the_contract_driver_publishes_the_jobs_bars:{[t]
    .qt.fixture.dropcopy.ready `order_latency_events;
    .qt.qpipe.job.order_latency_events.contract_driver[];
    .qunit.assertEquals[count .qt.fixture.dropcopy.rows_of `order_latency;6;"the driver's batch is barred and published when the day ends"]};

.qt.qpipe.job.order_latency_orders.test_the_contract_driver_publishes_the_jobs_bars:{[t]
    .qt.fixture.dropcopy.ready `order_latency_orders;
    .qt.qpipe.job.order_latency_orders.contract_driver[];
    .qunit.assertEquals[count .qt.fixture.dropcopy.rows_of `order_latency;2;"the driver's batch is barred and published when the day ends"]};

.qt.qpipe.transform.order_latency.test_an_order_first_seen_at_its_ack_has_no_submit_to_ack:{[t]
    t0:2026.10.09D10:00:00;
    x:([] venue:2#`xsim; final_status:2#`filled; created_time:(t0;t0); ack_time:(t0;t0+0D00:00:00.002); first_fill_time:2#t0+0D00:00:00.05; bar_start:2#t0);
    a:.qt.qpipe.transform.order_latency.row[.qpipe.transform.order_latency.orders x;t0;`xsim;`submit_to_ack];
    .qunit.assertEquals[(a`n_valid;a`n_missing;a`max_latency);(1;1;0D00:00:00.002);"created and acknowledged by one report is a missing submit, not a 0 latency"]};
