/ test_hdb_order_latency_backfill.q - the two order latency twins and their sources (#3093).
/ .
/ .qt.qpipe.job.hdb_order_latency_events_backfill and .qt.qpipe.job.hdb_order_latency_orders_backfill run each worker over its source's
/ fixture into the plant table `order_latency`, and read each source's query against a stand-in HDB. Live equals batch is in
/ test_order_latency.q, where the live jobs are driven. The workers share one table, so each declares a partition (its `source`)
/ and these tests run them under `replace`, the strategy that would delete the sibling's rows if the partition were not scoped.

.qt.qpipe.job.hdb_order_latency_events_backfill.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";}
.qt.qpipe.job.hdb_order_latency_events_backfill.afterNamespace_restore:{[] .qt.qpipe.transform.order_latency.afterNamespace_restore[];}
.qt.qpipe.job.hdb_order_latency_orders_backfill.afterNamespace_restore:{[] .qt.qpipe.transform.order_latency.afterNamespace_restore[];}
.qt.qpipe.job.hdb_order_latency_orders_backfill.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";}

/ A bar of the sibling's source, in the hour the fixture writes: it must survive a `replace` by this worker.
.qt.qpipe.job.hdb_order_latency_events_backfill.sibling:{[src;m]
    r:1#.qetl.plant.shape `order_latency;
    update time:2026.10.09D11:00:00, bar_start:2026.10.09D10:00:00, venue:`xsim, metric:m, source:src, n_valid:7 from r}

.qt.qpipe.job.hdb_order_latency_events_backfill.spec_for:{[from_ts;to_ts] `source_version`range_from`range_to!(`v1;from_ts;to_ts)}

.qt.qpipe.job.hdb_order_latency_orders_backfill.spec_for:{[from_ts;to_ts] `source_version`range_from`range_to!(`v1;from_ts;to_ts)}

.qt.qpipe.job.hdb_order_latency_events_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_ORDER_STAMPS;""];
    .qetl.job.bounded.state.release_lock `hdb_order_latency_events_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_order_latency_events_backfill;
    `order_latency set 0#.qetl.plant.shape `order_latency;}

.qt.qpipe.job.hdb_order_latency_orders_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_ENDED_ORDERS;""];
    .qetl.job.bounded.state.release_lock `hdb_order_latency_orders_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_order_latency_orders_backfill;
    `order_latency set 0#.qetl.plant.shape `order_latency;}

.qt.qpipe.job.hdb_order_latency_events_backfill.tearDown_release:{[]
    .qpipe.job.hdb_order_latency_events_backfill.cleanup[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    delete order_latency from `.;}

.qt.qpipe.job.hdb_order_latency_orders_backfill.tearDown_release:{[]
    .qpipe.job.hdb_order_latency_orders_backfill.cleanup[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    delete order_latency from `.;}

/ --- the events twin ---------------------------------------------------------

/ Run f with the HDB's table in place, date-partitioned, and put back what was there.
.qt.qpipe.job.hdb_order_latency_events_backfill.with_table:{[name;tbl;f]
    had:$[name in key `.; (1b;get name); (0b;::)];
    name set tbl;
    r:@[f;::;{[e] `threw,e}];
    $[first had; name set last had; ![`.;();0b;enlist name]];
    r}

.qt.qpipe.job.hdb_order_latency_events_backfill.test_the_worker_writes_the_fixtures_two_bars:{[t]
    .qpipe.job.hdb_order_latency_events_backfill.init .qt.qpipe.job.hdb_order_latency_events_backfill.spec_for[2026.10.09D10:00;2026.10.09D11:00];
    r:.qpipe.job.hdb_order_latency_events_backfill.run[];
    b:`metric xasc select from order_latency;
    .qunit.assertEquals[(r`state;count b);(`completed;2);"one bar per metric"];
    .qunit.assertEquals[b`metric;`sending_to_receipt`venue_to_receipt;"both per-report metrics"];
    .qunit.assertEquals[b`time;2#2026.10.09D11:00:00;"stamped with the bar's end"];
    .qunit.assertEquals[(b`n_valid;b`n_missing;b`n_negative);(2 2j;1 0j;0 1j);"the fixture: 10ms and 3ms from the venue (one stamped after receipt); 5ms and 4ms from sending, one with no SendingTime"];
    .qunit.assertEquals[b`source;2#`order_events;"every row names its source"]};

.qt.qpipe.job.hdb_order_latency_events_backfill.test_replace_clears_only_this_workers_rows_and_not_the_siblings:{[t]
    `order_latency set (.qt.qpipe.job.hdb_order_latency_events_backfill.sibling[`order_lifecycle;`submit_to_ack]),.qt.qpipe.job.hdb_order_latency_events_backfill.sibling[`order_events;`venue_to_receipt];
    .qpipe.job.hdb_order_latency_events_backfill.init .qt.qpipe.job.hdb_order_latency_events_backfill.spec_for[2026.10.09D10:00;2026.10.09D11:00];
    .qpipe.job.hdb_order_latency_events_backfill.run[];
    b:select from order_latency;
    .qunit.assertEquals[count b;3;"the rebuilt bars replaced the stale venue_to_receipt row, and the sibling's row stayed"];
    .qunit.assertEquals[(select n_valid from b where metric=`submit_to_ack)`n_valid;enlist 7j;"the sibling's bar is as it was"];
    .qunit.assertEquals[(select n_valid from b where metric=`venue_to_receipt)`n_valid;enlist 2j;"and this worker's bar is the rebuilt one, not the stale 7"]};

.qt.qpipe.job.hdb_order_latency_events_backfill.test_a_range_that_is_not_whole_hours_is_refused:{[t]
    msg:"init: hdb_order_latency_events_backfill builds 0D01:00:00.000000000 bars - --from and --to must be multiples of it*";
    .qunit.assertThrows[{.qpipe.job.hdb_order_latency_events_backfill.init x};
        .qt.qpipe.job.hdb_order_latency_events_backfill.spec_for[2026.10.09D10:30;2026.10.09D11:00];msg;"a --from inside an hour would build the hour twice"]};

.qt.qpipe.job.hdb_order_latency_events_backfill.test_the_worker_is_the_events_jobs_twin_partitioned_by_source:{[t]
    d:.qetl.job.bounded.def `hdb_order_latency_events_backfill;
    .qunit.assertEquals[(d`twin_of;d`dataset;d`align;d`partition;d`partition_column);(`order_latency_events;`order_latency;.qpipe.transform.order_latency.width;`order_events;`source);"the live job's twin, cut to the bar width, scoped to its source"]};

.qt.qpipe.job.hdb_order_latency_events_backfill.test_the_source_reads_the_window_on_the_plants_time:{[t]
    fx:.qpipe.source.hdb_order_stamps.fixture[];
    tbl:update date:`date$time from (update time:time-1D from 1#fx),fx,update time:time+1D from 1#fx;
    r:.qt.qpipe.job.hdb_order_latency_events_backfill.with_table[`order_events;tbl;{.qpipe.source.hdb_order_stamps.query[{[msg] value msg};2026.10.09D00:00;2026.10.10D00:00]}];
    .qunit.assertEquals[r;fx;"the day's reports, the day before and the day after excluded"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_order_stamps;r];"and they satisfy the source's contract"]};

/ --- the orders twin ----------------------------------------------------------

/ Run f with the HDB's table in place, date-partitioned, and put back what was there.
.qt.qpipe.job.hdb_order_latency_orders_backfill.with_table:{[name;tbl;f]
    had:$[name in key `.; (1b;get name); (0b;::)];
    name set tbl;
    r:@[f;::;{[e] `threw,e}];
    $[first had; name set last had; ![`.;();0b;enlist name]];
    r}

.qt.qpipe.job.hdb_order_latency_orders_backfill.test_the_worker_writes_the_fixtures_two_bars:{[t]
    .qpipe.job.hdb_order_latency_orders_backfill.init .qt.qpipe.job.hdb_order_latency_orders_backfill.spec_for[2026.10.09D10:00;2026.10.09D11:00];
    r:.qpipe.job.hdb_order_latency_orders_backfill.run[];
    b:`metric xasc select from order_latency;
    .qunit.assertEquals[(r`state;count b);(`completed;2);"one bar per metric"];
    .qunit.assertEquals[b`metric;`ack_to_first_fill`submit_to_ack;"both per-order metrics"];
    .qunit.assertEquals[(b`n_valid;b`n_missing;b`n_negative);(2 2j;2 1j;0 1j);"two valid of each; the reject and the unfilled have a stamp missing, one order was acknowledged before it was created"];
    .qunit.assertEquals[(b`p50;b`max_latency);(0D00:00:00.050 0D00:00:00.002;0D00:00:00.100 0D00:00:00.004);"the hand-computed percentiles"];
    .qunit.assertEquals[b`source;2#`order_lifecycle;"every row names its source"]};

.qt.qpipe.job.hdb_order_latency_orders_backfill.test_replace_clears_only_this_workers_rows_and_not_the_siblings:{[t]
    `order_latency set .qt.qpipe.job.hdb_order_latency_events_backfill.sibling[`order_events;`venue_to_receipt];
    .qpipe.job.hdb_order_latency_orders_backfill.init .qt.qpipe.job.hdb_order_latency_orders_backfill.spec_for[2026.10.09D10:00;2026.10.09D11:00];
    .qpipe.job.hdb_order_latency_orders_backfill.run[];
    .qunit.assertEquals[(select from order_latency where metric=`venue_to_receipt)`n_valid;enlist 7j;"the per-report bar the sibling wrote is untouched"];
    .qunit.assertEquals[count select from order_latency;3;"and this worker's two bars are added"]};

.qt.qpipe.job.hdb_order_latency_orders_backfill.test_the_worker_is_the_orders_jobs_twin_partitioned_by_source:{[t]
    d:.qetl.job.bounded.def `hdb_order_latency_orders_backfill;
    .qunit.assertEquals[(d`twin_of;d`dataset;d`align;d`partition;d`partition_column);(`order_latency_orders;`order_latency;.qpipe.transform.order_latency.width;`order_lifecycle;`source);"the live job's twin, cut to the bar width, scoped to its source"]};

.qt.qpipe.job.hdb_order_latency_orders_backfill.test_the_source_returns_the_ended_orders_of_the_window_only:{[t]
    fx:.qpipe.source.hdb_ended_orders.fixture[];
    open:update final_status:`open, cl_ord_id:enlist "OO" from 1#fx;
    tbl:update date:`date$time from (update time:time-1D from 1#fx),fx,open,update time:time+1D from 1#fx;
    r:.qt.qpipe.job.hdb_order_latency_orders_backfill.with_table[`order_lifecycle;tbl;{.qpipe.source.hdb_ended_orders.query[{[msg] value msg};2026.10.09D00:00;2026.10.10D00:00]}];
    .qunit.assertEquals[r;fx;"the window's ended orders; the open row and the neighbouring days are excluded"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_ended_orders;r];"and they satisfy the source's contract"]};

.qt.qpipe.job.hdb_order_latency_orders_backfill.test_a_range_that_is_not_whole_hours_is_refused:{[t]
    msg:"init: hdb_order_latency_orders_backfill builds 0D01:00:00.000000000 bars - --from and --to must be multiples of it*";
    .qunit.assertThrows[{.qpipe.job.hdb_order_latency_orders_backfill.init x};
        .qt.qpipe.job.hdb_order_latency_orders_backfill.spec_for[2026.10.09D10:00;2026.10.09D11:30];msg;"a --to inside an hour would build the hour twice"]};

/ The live job and the worker over one hour, row for row (tests/q/test_twins.q finds it by this name).
.qt.qpipe.job.hdb_order_latency_events_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    ev:.qt.qpipe.transform.order_latency.fixture[];
    live:.qt.qpipe.transform.order_latency.live[`order_latency_events;`order_events;ev];
    batch:.qpipe.job.hdb_order_latency_events_backfill.bars ev;
    .qunit.assertEquals[.qt.qpipe.transform.order_latency.same batch;.qt.qpipe.transform.order_latency.same live;"the same bars, column for column"]};

.qt.qpipe.job.hdb_order_latency_orders_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    lc:.qt.qpipe.transform.order_latency.lifecycle[];
    live:.qt.qpipe.transform.order_latency.live[`order_latency_orders;`order_lifecycle;lc];
    batch:.qpipe.job.hdb_order_latency_orders_backfill.bars select from lc where not final_status=`open;
    .qunit.assertEquals[.qt.qpipe.transform.order_latency.same batch;.qt.qpipe.transform.order_latency.same live;"the same bars, column for column"]};

.qt.qpipe.job.hdb_order_latency_events_backfill.test_a_report_filed_under_the_next_date_is_read_by_its_time:{[t]
    / a stack rolling at 17:00 New York files 21:30 UTC under the NEXT date (#3519)
    fx:.qpipe.source.hdb_order_stamps.fixture[];
    tbl:update date:2026.10.10, time:2026.10.09D21:30, receipt_time:2026.10.09D21:30 from 1#fx;
    / the calendar in force is that roll (a stand-in for TorQ's getday: 21:00 UTC and after is the next date), so the span
    / is computed from it and not from the UTC date
    saved:(.qetl.io.calendar;.qetl.io.native_day_fn);
    `.qetl.io.calendar set "off=x,adj=y";
    `.qetl.io.native_day_fn set {[times] `date$times+0D03:00};
    r:.qt.qpipe.job.hdb_order_latency_events_backfill.with_table[`order_events;tbl;{.qpipe.source.hdb_order_stamps.query[{[msg] value msg};2026.10.09D21:00;2026.10.09D22:00]}];
    r2:.qt.qpipe.job.hdb_order_latency_events_backfill.with_table[`order_events;tbl;{.qpipe.source.hdb_order_stamps.query[{[msg] value msg};2026.10.09D20:00;2026.10.09D21:00]}];
    `.qetl.io.calendar set saved 0;
    `.qetl.io.native_day_fn set saved 1;
    .qunit.assertEquals[count r;1;"the report in the window is read though its partition is the next day's"];
    .qunit.assertEquals[count r2;0;"and a window it is not in still excludes it"]};
