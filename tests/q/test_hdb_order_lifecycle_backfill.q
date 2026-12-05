/ test_hdb_order_lifecycle_backfill.q - the order_lifecycle twin (.qt.qpipe.job.hdb_order_lifecycle_backfill, #3092).
/ .
/ LIVE EQUALS BATCH, on the whole story: the live job is fed the reports a day at a time, ending each day as the shell
/ does, and the twin is fed the same reports as one window with the days before it as context. They must publish the
/ same rows - the ended orders, and the open rows of the day's end. Two flows: the hand-built fixture of the source (five
/ orders, one carried over from the day before), and the synthetic source's own, cut so some orders are still working.

.qt.qpipe.job.hdb_order_lifecycle_backfill.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";}
.qt.qpipe.job.hdb_order_lifecycle_backfill.afterNamespace_restore:{[] .qt.fixture.dropcopy.restore[];}

/ Rows without the plant's stamp, in a fixed order.
.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows:{[rows] `cl_ord_id`final_status`created_time xasc (cols[rows] except `time)#rows}

/ The live job over a window of reports and the days before it: the rows it published from the window's first report on.
/ @param before reports of the earlier day(s)
/ @param window the window's reports (one day)
.qt.qpipe.job.hdb_order_lifecycle_backfill.live:{[before;window]
    .qt.fixture.dropcopy.ready `order_lifecycle;
    stamped:{update time:source_time from x};
    .qpipe.job.order_lifecycle.on_batch[`order_events;stamped before];
    .qpipe.job.order_lifecycle.on_endofday `date$max before`source_time;
    skip:count .qt.fixture.dropcopy.published;
    .qpipe.job.order_lifecycle.on_batch[`order_events;stamped window];
    .qpipe.job.order_lifecycle.on_endofday `date$max window`source_time;
    rows:(,/) (skip _ .qt.fixture.dropcopy.published)[;1];
    rows}

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_batch_agrees_with_the_live_job_on_the_fixtures_orders:{[t]
    fx:.qpipe.source.hdb_order_events.fixture[];
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[fx`order_events_before;fx`order_events];
    batch:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[fx`order_events;fx`order_events_before];
    .qunit.assertEquals[count batch;6;"four ended and two open"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows batch;.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows live;"the twin's rows are the live job's, column for column"];
    .qunit.assertEquals[asc exec final_status from batch;asc `filled`filled`canceled`rejected`open`open;"the five courses and the one carried over"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    fx:.qpipe.source.hdb_order_events.fixture[];
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[fx`order_events_before;fx`order_events];
    batch:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[fx`order_events;fx`order_events_before];
    .qunit.assertEquals[.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows batch;.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows live;"live equals batch (the name is the one test_twins.q looks for; the series here is the lifecycle rows)"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_batch_agrees_with_the_live_job_on_the_synthetic_flow_cut_mid_day:{[t]
    ev:.qt.fixture.dropcopy.events 3;
    stop:2026.10.09D09:00:01.100000000;
    window:select from ev where source_time<stop;
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[0#ev;window];
    batch:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[window;0#ev];
    .qunit.assertTrue[any (batch`final_status)=`open;"the cut leaves orders working, so the day ends with open rows"];
    .qunit.assertTrue[any (batch`final_status)=`filled;"and others ended"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows batch;.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows live;"the same rows, ended and open"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_batch_counts_the_same_violations_the_live_job_does:{[t]
    ev:.qt.qpipe.job.order_lifecycle.of[.qt.fixture.dropcopy.events 1;(.qt.fixture.dropcopy.id "V0-0")];
    ev:update cum_qty:0.01 from ev where exec_type=`fill;
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[0#ev;ev];
    batch:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[ev;0#ev];
    .qunit.assertEquals[(first batch`violations;first live`violations);2 2j;"a decreasing CumQty is two violations on both"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_window_without_a_report_publishes_nothing:{[t]
    fx:.qpipe.source.hdb_order_events.fixture[];
    .qunit.assertEquals[.qpipe.job.hdb_order_lifecycle_backfill.rebuild[0#fx`order_events;fx`order_events_before];.qetl.plant.shape `order_lifecycle;"the twin is told its window by its rows, so an empty one has none"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_check_refuses_an_order_that_ended_without_a_done_time:{[t]
    fx:.qpipe.source.hdb_order_events.fixture[];
    rows:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[fx`order_events;fx`order_events_before];
    .qunit.assertEquals[count .qpipe.job.hdb_order_lifecycle_backfill.quality_check rows;0;"the fixture's rows are sound"];
    bad:update done_time:0Np from rows where final_status=`filled;
    r:.qpipe.job.hdb_order_lifecycle_backfill.quality_check bad;
    .qunit.assertEquals[(r`check;r`status);(enlist `lifecycle_shape;enlist `fail);"an ended order with no end"];
    excess:update filled_qty:order_qty+1 from rows where final_status=`canceled;
    .qunit.assertEquals[count .qpipe.job.hdb_order_lifecycle_backfill.quality_check excess;1;"more filled than ordered"]};

/ --- the twin over the live job's rows, and the plant's day (#3198) ----------

/ One report of order C1 of xsim, with the changes given; `time` is the plant's stamp.
.qt.qpipe.job.hdb_order_lifecycle_backfill.report:{[d]
    base:`time`source_time`topic`partition`offset`venue`sym`order_id`cl_ord_id`orig_cl_ord_id`parent_id`exec_id`exec_type`ord_status`side`order_qty`price`last_qty`last_px`cum_qty`text!(
        0Np;0Np;`t;0j;0j;`xsim;`BTC;"V1";"C1";"";"P1";"E";`new;`new;1j;0n;0n;0n;0n;0n;"");
    base,d}
.qt.qpipe.job.hdb_order_lifecycle_backfill.reports:{[ds] (0#.qpipe.source.hdb_order_events.supporting`order_events_before) upsert .qt.qpipe.job.hdb_order_lifecycle_backfill.report each ds}

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_writing_the_twin_over_the_live_days_rows_replaces_its_ended_rows:{[t]
    fx:.qpipe.source.hdb_order_events.fixture[];
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[fx`order_events_before;fx`order_events];
    / the plant stamps a row when it receives it: an ended row a moment after its order ended
    live:(cols .qetl.plant.shape `order_lifecycle) xcols update time:done_time+0D00:00:00.005 from select from live where final_status<>`open;
    twin:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[fx`order_events;fx`order_events_before];
    k:(.qetl.job.bounded.def `hdb_order_lifecycle_backfill)`target_key;
    after:.qetl.io.resolve[`upsert;live;twin;`row_key`target!(k;`order_lifecycle)];
    .qunit.assertEquals[count after;count twin;"each order once: the twin's ended rows replace the live job's, whose `time` is the plant's"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_check_passes_an_overfill_the_machine_records:{[t]
    t0:2026.10.09D10:00:00;
    ev:.qt.qpipe.job.hdb_order_lifecycle_backfill.reports (
        `time`source_time`exec_id`exec_type`ord_status`order_qty`price!(t0;t0;"E0";`new;`new;1f;100f);
        `time`source_time`offset`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+1;t0+1;1;"E1";`partial_fill;`partially_filled;0.6;100f;0.6);
        `time`source_time`offset`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!(t0+2;t0+2;2;"E2";`fill;`filled;0.6;100f;1.2));
    rows:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[ev;0#ev];
    .qunit.assertEquals[(first rows`filled_qty;first rows`violations);(1.2;1j);"the venue overfilled, and the machine applied and counted it"];
    .qunit.assertEquals[count .qpipe.job.hdb_order_lifecycle_backfill.quality_check rows;0;"so the day is not failed for recording it"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_days_are_the_plants_as_the_live_jobs_are:{[t]
    d:2026.10.09;
    a:.qt.qpipe.job.hdb_order_lifecycle_backfill.reports enlist `time`source_time`exec_id`exec_type`ord_status`order_qty`price!(d+23:00:00.003;d+23:00:00.000;"E0";`new;`new;1f;100f);
    / the venue stamps the fill a millisecond before midnight; it reaches the plant after the roll
    b:.qt.qpipe.job.hdb_order_lifecycle_backfill.reports enlist `time`source_time`offset`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!((d+1)+00:00:00.002;d+23:59:59.999;1;"E1";`fill;`filled;1f;100f;1f);
    day:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[a;0#a];
    .qunit.assertEquals[exec final_status from day;enlist `open;"on its own day the order is still working at the plant's end of day, as live"];
    later:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[b;a];
    .qunit.assertEquals[(exec final_status from later;exec done_time from later);(enlist `filled;enlist d+23:59:59.999);"it ends on the next day, at the venue's done_time"];
    .qunit.assertEquals[`date$exec time from later;enlist d+1;"its row stamped inside the day it ended on"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_replay_without_the_plants_stamp_is_refused:{[t]
    ev:delete time from .qpipe.source.hdb_order_events.fixture[]`order_events;
    .qunit.assertThrows[.qpipe.transform.order_lifecycle.replay[;2026.10.09];ev;"order_lifecycle.replay: the events carry no `time`*";"the days are cut on it"]};

/ --- the worker, on its fixture ------------------------------------------

.qt.qpipe.job.hdb_order_lifecycle_backfill.spec_for:{[from_ts;to_ts] `source_version`range_from`range_to!(`v1;from_ts;to_ts)}

.qt.qpipe.job.hdb_order_lifecycle_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_ORDER_EVENTS;""];
    .qetl.job.bounded.state.release_lock `hdb_order_lifecycle_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_order_lifecycle_backfill;
    `order_lifecycle set 0#.qetl.plant.shape `order_lifecycle;}

.qt.qpipe.job.hdb_order_lifecycle_backfill.tearDown_release:{[]
    .qpipe.job.hdb_order_lifecycle_backfill.cleanup[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    delete order_lifecycle from `.;}

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_worker_writes_the_fixtures_orders_for_a_whole_day:{[t]
    .qpipe.job.hdb_order_lifecycle_backfill.init .qt.qpipe.job.hdb_order_lifecycle_backfill.spec_for[2026.10.09D00:00;2026.10.10D00:00];
    r:.qpipe.job.hdb_order_lifecycle_backfill.run[];
    .qunit.assertEquals[(r`state;count order_lifecycle);(`completed;6);"six rows for the day: four ended, two open"];
    .qunit.assertEquals[(order_lifecycle`final_status) where (order_lifecycle`cl_ord_id) in ("CE";"CF");`open`open;"E and F are open at the day's end, E carried over from the day before"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_range_that_is_not_whole_days_is_refused:{[t]
    msg:"init: hdb_order_lifecycle_backfill builds 1D00:00:00.000000000 bars - --from and --to must be multiples of it*";
    .qunit.assertThrows[{.qpipe.job.hdb_order_lifecycle_backfill.init x};
        .qt.qpipe.job.hdb_order_lifecycle_backfill.spec_for[2026.10.09D06:00;2026.10.10D00:00];msg;"a --from inside a day would snapshot the day twice"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_worker_is_the_lifecycle_twin:{[t]
    d:.qetl.job.bounded.def `hdb_order_lifecycle_backfill;
    .qunit.assertEquals[(d`twin_of;d`dataset;d`align);(`order_lifecycle;`order_lifecycle;1D);"declared as the live job's twin, cut to whole days"]};

/ --- the source's query, against a stand-in HDB -----------------------------

.qt.qpipe.job.hdb_order_lifecycle_backfill.hdb:{[msg] value msg}

/ Run f with the HDB's order_events in place, date-partitioned, and put back what was there.
.qt.qpipe.job.hdb_order_lifecycle_backfill.with_order_events:{[tbl;f]
    had:$[`order_events in key `.; (1b;get `order_events); (0b;::)];
    `order_events set tbl;
    r:@[f;::;{[e] `threw,e}];
    $[first had; `order_events set last had; ![`.;();0b;enlist `order_events]];
    r}

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_window_reads_its_day_and_the_reach_before_it:{[t]
    fx:.qpipe.source.hdb_order_events.fixture[];
    all_:fx[`order_events_before],fx`order_events;
    far:update time:time-10D, source_time:source_time-10D from 1#fx`order_events_before;
    after:update time:time+1D, source_time:source_time+1D from 1#fx`order_events;
    tbl:update date:`date$time from far,all_,after;
    r:.qt.qpipe.job.hdb_order_lifecycle_backfill.with_order_events[tbl;{.qpipe.source.hdb_order_events.query[.qt.qpipe.job.hdb_order_lifecycle_backfill.hdb;2026.10.09D00:00;2026.10.10D00:00]}];
    .qunit.assertEquals[key r;`order_events`order_events_before;"the window and its context"];
    .qunit.assertEquals[r`order_events;fx`order_events;"the day's reports, the day after and the day before excluded"];
    .qunit.assertEquals[r`order_events_before;fx`order_events_before;"the reach's worth before it, and not what is older"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_order_events;r];"both satisfy the source's contract"]};
