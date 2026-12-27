/ test_hdb_order_lifecycle_backfill.q - the order_lifecycle twin (.qt.qpipe.job.hdb_order_lifecycle_backfill, #3092).
/ .
/ LIVE EQUALS BATCH, on the whole story: the live job is fed the reports a day at a time, ending each day as the shell
/ does, and the twin is fed the same reports as one window with the days before it as context. They must publish the
/ same rows - the ended orders, and the open rows of the day before's end, which the live job publishes after the roll
/ into the window's day (#3208). Two flows: the hand-built fixture of the source (five
/ orders, one carried over from the day before), and the synthetic source's own, cut so some orders are still working.

.qt.qpipe.job.hdb_order_lifecycle_backfill.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";}
.qt.qpipe.job.hdb_order_lifecycle_backfill.afterNamespace_restore:{[] .qt.fixture.dropcopy.restore[];}

/ Rows without the plant's stamp, in a fixed order.
.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows:{[rows] `cl_ord_id`final_status`created_time xasc (cols[rows] except `time)#rows}

/ The live job over a window of reports and the days before it: the rows the plant files in the window's day - the open
/ rows the day before ended with, which it publishes after the roll, and the orders the window's reports end.
/ @param before reports of the earlier day(s)
/ @param window the window's reports (one day)
.qt.qpipe.job.hdb_order_lifecycle_backfill.live:{[before;window]
    .qt.fixture.dropcopy.ready `order_lifecycle;
    stamped:{update time:source_time from x};
    .qpipe.job.order_lifecycle.on_batch[`order_events;stamped before];
    skip:count .qt.fixture.dropcopy.published;
    .qpipe.job.order_lifecycle.on_endofday `date$max before`source_time;
    .qpipe.job.order_lifecycle.on_batch[`order_events;stamped window];
    stop:count .qt.fixture.dropcopy.published;
    .qpipe.job.order_lifecycle.on_endofday `date$max window`source_time;
    rows:(,/) (skip _ stop#.qt.fixture.dropcopy.published)[;1];
    $[count rows; rows; .qetl.plant.shape `order_lifecycle]}

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_batch_agrees_with_the_live_job_on_the_fixtures_orders:{[t]
    fx:.qpipe.source.hdb_order_events.fixture[];
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[fx`order_events_before;fx`order_events];
    batch:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[fx`order_events;fx`order_events_before];
    .qunit.assertEquals[count batch;5;"four ended, and the one open when the day before ended"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows batch;.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows live;"the twin's rows are the live job's, column for column"];
    .qunit.assertEquals[asc exec final_status from batch;asc `filled`filled`canceled`rejected`open;"the four courses and the one carried over"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    fx:.qpipe.source.hdb_order_events.fixture[];
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[fx`order_events_before;fx`order_events];
    batch:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[fx`order_events;fx`order_events_before];
    .qunit.assertEquals[.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows batch;.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows live;"live equals batch (the name is the one test_twins.q looks for; the series here is the lifecycle rows)"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_the_batch_agrees_with_the_live_job_on_the_synthetic_flow_cut_mid_day:{[t]
    ev:.qt.fixture.dropcopy.events 3;
    stop:2026.10.09D09:00:01.200000000;
    window:select from ev where source_time<stop;
    / the rest of the flow, a day later: the next window, which the cut day's open rows open
    later:update time:source_time+1D, source_time:source_time+1D from select from ev where source_time>=stop;
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[window;later];
    batch:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[later;window];
    .qunit.assertTrue[any (batch`final_status)=`open;"the cut left orders working, so the next day opens with open rows"];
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
    base:`time`source_time`topic`partition`offset`venue`sym`order_id`cl_ord_id`orig_cl_ord_id`parent_id`exec_id`exec_type`ord_status`side`order_qty`price`last_qty`last_px`cum_qty`avg_px`text!(
        0Np;0Np;`t;0j;0j;`xsim;`BTC;"V1";"C1";"";"P1";"E";`new;`new;1j;0n;0n;0n;0n;0n;0n;"");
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
    .qunit.assertEquals[count day;0;"on its own day the order is still working at the plant's end of day: its open row is the next day's"];
    later:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[b;a];
    .qunit.assertEquals[(exec final_status from later;exec done_time from later);(`open`filled;(0Np;d+23:59:59.999));"the next day opens with it working, and it ends there, at the venue's done_time"];
    .qunit.assertEquals[`date$exec time from later;2#d+1;"both rows stamped inside the next day"]};

/ #3208: an order open at the end of D and ended on D+1, both days rebuilt over what the live job published. The live
/ job's open row of D is in D+1 (published after the roll); the twin's open row used to be in D, under no key of D+1's
/ rows, so the day had two.
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_rebuilding_both_days_of_an_order_open_across_midnight_leaves_one_open_row:{[t]
    d:2026.10.09;
    a:.qt.qpipe.job.hdb_order_lifecycle_backfill.reports enlist `time`source_time`exec_id`exec_type`ord_status`order_qty`price!(d+23:00:00.003;d+23:00:00.000;"E0";`new;`new;1f;100f);
    b:.qt.qpipe.job.hdb_order_lifecycle_backfill.reports enlist `time`source_time`offset`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty!((d+1)+10:00:00.002;(d+1)+10:00:00.000;1;"E1";`fill;`filled;1f;100f;1f);
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[a;b];
    / the plant's stamp: the open row a moment after the roll, the ended one a moment after its order ended
    live:(cols .qetl.plant.shape `order_lifecycle) xcols update time:?[final_status=`open;(`timestamp$d+1)+0D00:00:00.005;done_time+0D00:00:00.005] from live;
    k:(.qetl.job.bounded.def `hdb_order_lifecycle_backfill)`target_key;
    on_d:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[a;0#a];
    on_next:.qetl.io.resolve[`upsert;live;.qpipe.job.hdb_order_lifecycle_backfill.rebuild[b;a];`row_key`target!(k;`order_lifecycle)];
    .qunit.assertEquals[exec final_status from on_d,on_next;`open`filled;"one open row and one ended row across the two days"];
    .qunit.assertEquals[`date$exec time from on_next;2#d+1;"both in the day the live job filed them in"]};

.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_replay_without_the_plants_stamp_is_refused:{[t]
    ev:delete time from .qpipe.source.hdb_order_events.fixture[]`order_events;
    .qunit.assertThrows[.qpipe.transform.order_lifecycle.replay[;2026.10.09D00:00 2026.10.10D00:00];ev;"order_lifecycle.replay: the events carry no `time`*";"the days are cut on it"]};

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
    .qunit.assertEquals[(r`state;count order_lifecycle);(`completed;5);"five rows for the day: four ended, and E open from the day before"];
    .qunit.assertEquals[(order_lifecycle`final_status) where (order_lifecycle`cl_ord_id) in ("CE";"CF");enlist `open;"E is open as the day begins; E and F at its end are the next day's"]};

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

/ --- a plant that rolls off UTC midnight (#3516 H02) -----------------------

/ A stack rolling at 21:00 UTC (17:00 New York in winter): the calendar text the launcher passes, the rolltimeoffset -3h.
.qt.qpipe.job.hdb_order_lifecycle_backfill.roll21:"off=-10800000000000,adj=0"

/ Order `cl` (venue order `vid`) created at t0 and ended by a fill at t1, as the plant stamped the reports.
.qt.qpipe.job.hdb_order_lifecycle_backfill.order_over:{[vid;cl;t0;t1]
    b:`t0`venue`sym`order_id`parent_id`side`qty`px!(t0;`xsim;`BTC;vid;"P1";1j;1f;62000f);
    n:.qpipe.source.hdb_order_events.order[b] enlist (0;cl;"";cl,"1";`new;`new;0n;0n;0f;"");
    f:.qpipe.source.hdb_order_events.order[@[b;`t0;:;t1]] enlist (0;cl;"";cl,"2";`fill;`filled;1f;62000f;1f;"");
    n,f}

/ CG is created at 22:00 UTC on the 9th and filled at 10:00 on the 10th - inside ONE plant day, the one that began at the 9th's
/ 21:00 roll; CH is created at 10:00 on the 9th and filled at 22:00 - across the roll. Cut at UTC midnight the twin put an
/ open row on CG, which was never open at an end of day, and none on CH, which was (H02).
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_plant_that_rolls_at_2100_utc_gets_the_live_jobs_rows_not_a_utc_midnights:{[t]
    g:.qt.qpipe.job.hdb_order_lifecycle_backfill.order_over["VG";"CG";2026.10.09D22:00:00;2026.10.10D10:00:00];
    h:.qt.qpipe.job.hdb_order_lifecycle_backfill.order_over["VH";"CH";2026.10.09D10:00:00;2026.10.09D22:00:00];
    ev:update offset:i from `time xasc g,h;
    w9:select from ev where time<2026.10.10D00:00, time>=2026.10.09D00:00;
    w10:select from ev where time>=2026.10.10D00:00;
    got:{[ev;w9;w10]
        .qetl.io.use_calendar .qt.qpipe.job.hdb_order_lifecycle_backfill.roll21;
        r:@[{(1b;.qpipe.job.hdb_order_lifecycle_backfill.rebuild[x 0;x 1],.qpipe.job.hdb_order_lifecycle_backfill.rebuild[x 2;x 0])};(w9;select from ev where time<2026.10.09D00:00;w10);{(0b;x)}];
        .qetl.io.use_calendar "";
        if[not first r; 'last r];
        `time xasc last r}[ev;w9;w10];
    .qunit.assertEquals[exec (cl_ord_id;final_status) from got;(("CH";"CH";"CG");`open`filled`filled);"CH is open at the roll and filled after it; CG was never open"];
    .qunit.assertEquals[exec time from got where final_status=`open;enlist 2026.10.09D21:00:00.000000000;"an open row is stamped the plant's roll, the first nanosecond of its day"];
    .qunit.assertTrue[all (exec time from got) within (2026.10.09D21:00:00.000000000;2026.10.10D21:00:00.000000000-1);"every row is inside the plant day that began at the roll"]};

/ A correction and a bust after an order ended: live and twin publish the one row it ended with, so order_latency and
/ parent_rollup count it once, as it ended (review of hunt 1220 orders: an ended row is published once).
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_bust_after_the_end_leaves_live_and_twin_one_row:{[t]
    t0:2026.10.09D10:00:00;
    ev:.qt.qpipe.job.hdb_order_lifecycle_backfill.reports (
        `time`source_time`exec_id`exec_type`ord_status`order_qty`price`cum_qty!(t0;t0;"E0";`new;`new;10f;100f;0f);
        `time`source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty`avg_px!(t0+0D00:01;t0+0D00:01;"E1";`fill;`filled;10f;100f;10f;100f);
        `time`source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty`avg_px!(t0+0D00:02;t0+0D00:02;"E2";`trade_correct;`filled;10f;99f;10f;99f);
        `time`source_time`exec_id`exec_type`ord_status`last_qty`last_px`cum_qty`avg_px!(t0+0D00:03;t0+0D00:03;"E3";`trade_cancel;`new;10f;99f;0f;0f));
    live:.qt.qpipe.job.hdb_order_lifecycle_backfill.live[0#ev;ev];
    twin:.qpipe.job.hdb_order_lifecycle_backfill.rebuild[ev;0#ev];
    .qunit.assertEquals[.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows twin;.qt.qpipe.job.hdb_order_lifecycle_backfill.same_rows live;"live and twin agree"];
    .qunit.assertEquals[(count live;first live`avg_px);(1;100f);"one row, as the order ended"];
    lat:.qpipe.transform.order_latency.orders update bar_start:t0 from live;
    .qunit.assertEquals[exec sum n_valid+n_missing+n_negative from lat where metric=`ack_to_first_fill;1;"order_latency counts it once"];
    .qunit.assertEquals[(first .qf.exec.parent_rollup live)`n_filled`filled_qty;(1;10f);"parent_rollup as it ended"]};

/ --- a rebuild over corrected reports -------------------------------------------

/ One day of the worker's own run, no conflict override, over the reports given (all of them; the source's fixture is cut here
/ as its query cuts them), and the rows the table then holds.
.qt.qpipe.job.hdb_order_lifecycle_backfill.input:()
.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day:{[version;d;ev]
    .qetl.cfg.set_layers[()!();()!();()!()];
    .qt.support.reset_coverage_ledger[];
    `.qt.qpipe.job.hdb_order_lifecycle_backfill.input set (select from ev where time>=`timestamp$d, time<`timestamp$d+1;select from ev where time<`timestamp$d);
    was:(.qetl.source.def `hdb_order_events)`fixture;
    .qt.support.set_field[`.qetl.source.sources;`hdb_order_events;`fixture;{[] `order_events`order_events_before!.qt.qpipe.job.hdb_order_lifecycle_backfill.input}];
    r:@[{[a] .qpipe.job.hdb_order_lifecycle_backfill.init `source_version`range_from`range_to!(a 0;`timestamp$a 1;`timestamp$1+a 1); .qpipe.job.hdb_order_lifecycle_backfill.run[]};(version;d);{[e] `state`error!(`threw;e)}];
    .qt.support.set_field[`.qetl.source.sources;`hdb_order_events;`fixture;was];
    .qunit.assertEquals[r`state;`completed;"the day was rebuilt"];
    `time`cl_ord_id xasc select time, cl_ord_id, final_status from order_lifecycle}

/ Order cl acknowledged at t0 and, unless how is `working, ended at t1 with exec type and status `how.
.qt.qpipe.job.hdb_order_lifecycle_backfill.course:{[cl;t0;t1;how]
    r:.qt.qpipe.job.hdb_order_lifecycle_backfill.reports enlist `time`source_time`cl_ord_id`exec_id`exec_type`ord_status`order_qty`price!(t0;t0;cl;cl,"1";`new;`new;1f;100f);
    if[how=`working; :r];
    e:`time`source_time`offset`cl_ord_id`exec_id`exec_type`ord_status!(t1;t1;1;cl;cl,"2";$[how=`filled;`fill;how];how);
    r,.qt.qpipe.job.hdb_order_lifecycle_backfill.reports enlist $[how=`filled; e,`last_qty`last_px`cum_qty!(1f;100f;1f); e]}

/ The end of C1 was first decoded as a cancel, then as the fill it was. The key holds the status, so an upsert left both rows.
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_an_order_whose_end_was_corrected_ends_once:{[t]
    d:2026.10.09; t0:(`timestamp$d)+0D10:00:00.000;
    c:.qt.qpipe.job.hdb_order_lifecycle_backfill.course["C1";t0;t0+0D00:01];
    first_run:.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v1;d;c `canceled];
    .qunit.assertEquals[first_run`final_status;enlist `canceled;"as first decoded"];
    again:.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v2;d;c `filled];
    .qunit.assertEquals[again`final_status;enlist `filled;"the corrected day holds the order once, as it ended"]};

/ C1's fill was missing from D, so D+1 opened with it working; with D repaired, D+1's rebuild must drop that open row.
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_an_open_row_goes_when_the_day_before_is_repaired:{[t]
    d:2026.10.09; t0:(`timestamp$d)+0D10:00:00.000;
    c1:.qt.qpipe.job.hdb_order_lifecycle_backfill.course["C1";t0;t0+0D00:01];
    c2:.qt.qpipe.job.hdb_order_lifecycle_backfill.course["C2";t0;t0+1D;`filled];
    held:.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v1;d+1;c1[`working],c2];
    .qunit.assertEquals[flip held`cl_ord_id`final_status;(("C1";`open);("C2";`open);("C2";`filled));"both open as D+1 begins"];
    held:.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v2;d+1;c1[`filled],c2];
    .qunit.assertEquals[flip held`cl_ord_id`final_status;(("C2";`open);("C2";`filled));"C1 ended on D, so D+1 has no row of it"]};

/ What a rebuild could not have made again stays: an order from before the days it read, and the row of an order that ended on D
/ which the live job stamped a moment into D+1, and an order of which it read no report.
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_rebuild_leaves_the_rows_it_cannot_make_again:{[t]
    d:2026.10.09; t0:(`timestamp$d)+0D10:00:00.000;
    ev:.qt.qpipe.job.hdb_order_lifecycle_backfill.course["C2";t0;t0+1D;`filled];
    row:first .qt.qpipe.job.hdb_order_lifecycle_backfill.rows_of .qt.qpipe.job.hdb_order_lifecycle_backfill.course["C0";t0;t0;`filled];
    held:(cols order_lifecycle)#/:(
        row,`time`cl_ord_id`final_status`created_time`done_time!((1D+`timestamp$d)+0D00:00:00.005;"OLD";`open;t0-30D;0Np);
        row,`time`cl_ord_id`final_status`created_time`done_time!((1D+`timestamp$d)+0D10:00:00.005;"GAP";`filled;t0-2D;(1D+`timestamp$d)+0D10:00:00.000);
        row,`time`cl_ord_id`final_status`created_time`done_time!((1D+`timestamp$d)+0D00:00:00.001;"LATE";`filled;t0;(`timestamp$d)+0D23:59:59.999);
        row,`time`cl_ord_id`final_status`created_time`done_time!((1D+`timestamp$d)+0D00:00:00.005;"GONE";`open;t0;0Np));
    `order_lifecycle set (0#order_lifecycle) upsert held;
    got:.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v1;d+1;ev];
    .qunit.assertEquals[asc `$got`cl_ord_id;asc `OLD`GAP`LATE`GONE`C2`C2;
        "kept: created before the reach, created on a day no report of which was read, ended the day before, and an open order nothing reports"]};
.qt.qpipe.job.hdb_order_lifecycle_backfill.rows_of:{[ev] .qpipe.job.hdb_order_lifecycle_backfill.rebuild[ev;0#ev]}

/ Reports missing on a day that has others look like corrected ones: whatever part of an order is gone, its row stays, and the run says so.
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_an_order_with_a_report_missing_keeps_its_row:{[t]
    d:2026.10.09; t0:(`timestamp$d)+0D10:00:00.000;
    c:.qt.qpipe.job.hdb_order_lifecycle_backfill.course;
    ev:c["C1";t0;t0+0D00:01;`filled],c["C2";t0+0D01;t0+0D02;`canceled],c["C3";t0+0D03;t0+0D04;`filled];
    was:.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v1;d;ev];
    lost:(select from ev where not cl_ord_id~\:"C2";             / the whole order
        select from ev where not exec_id~\:"C21";                 / its creation
        select from ev where not exec_id~\:"C22");                / its end: the run has it working
    got:{[d;was;lost;i] `order_lifecycle set 0#order_lifecycle; .qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v1;d;was]; .qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v2;d;lost i]}[d;ev;lost] each til 3;
    .qunit.assertEquals[got;3#enlist was;"all three rows are there, however much of C2 was lost"];
    / the creating report is the corrected one: no report bears the old id, so its row stays beside the right one
    renamed:update cl_ord_id:count[i]#enlist "C9" from ev where cl_ord_id~\:"C2";
    .qunit.assertEquals[asc (.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v3;d;renamed])`cl_ord_id;("C1";"C2";"C3";"C9");"kept, and said"]};

/ An order whose reports do not fit together may lack one: fills short of CumQty, here, and an end that differs from the stored one.
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_an_end_among_reports_that_do_not_fit_clears_nothing:{[t]
    d:2026.10.09; t0:(`timestamp$d)+0D10:00:00.000;
    c:.qt.qpipe.job.hdb_order_lifecycle_backfill.course["C1";t0;t0+0D00:01];
    .qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v1;d;c `filled];
    got:.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v2;d;update cum_qty:1f from (c `canceled) where exec_type=`canceled];
    .qunit.assertEquals[asc got`final_status;`canceled`filled;"CumQty names a fill the run never read, so the filled row stays"]};

/ A day with no report runs no transform, so it clears nothing: the open rows the live job published stay.
.qt.qpipe.job.hdb_order_lifecycle_backfill.test_a_day_with_no_report_keeps_the_live_open_rows:{[t]
    d:2026.10.09; t0:(`timestamp$d)+0D10:00:00.000;
    ev:.qt.qpipe.job.hdb_order_lifecycle_backfill.course["C1";t0;t0;`working];
    `order_lifecycle set (0#order_lifecycle) upsert update time:(1D+`timestamp$d)+0D00:00:00.005, final_status:`open, done_time:0Np from .qt.qpipe.job.hdb_order_lifecycle_backfill.rows_of .qt.qpipe.job.hdb_order_lifecycle_backfill.course["C1";t0;t0;`filled];
    got:.qt.qpipe.job.hdb_order_lifecycle_backfill.run_day[`v1;d+1;ev];
    .qunit.assertEquals[got`final_status;enlist `open;"the row the twin has no input to make is still there"]};
