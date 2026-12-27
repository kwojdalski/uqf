// test_bounded_metrics.q - a bounded run publishes its progress as job_metrics rows (src/etl/core/bounded_metrics.q, #3602).
//
// The real lifecycle on demo_deals_backfill (three daily windows, d1..d4), the io manager replaced by memory and the metrics
// sink by one that keeps what it is sent.
//
// Load src/etl/core/*.q, src/etl/sources/demo_deals.q, src/etl/workers/demo_deals_backfill.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.

.qt.qetl.job.bounded.metrics.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

.qt.qetl.job.bounded.metrics.worker:`demo_deals_backfill

.qt.qetl.job.bounded.metrics.got:()

.qt.qetl.job.bounded.metrics.sink:{[rows] `.qt.qetl.job.bounded.metrics.got set .qt.qetl.job.bounded.metrics.got,enlist rows;}

.qt.qetl.job.bounded.metrics.saved:()

.qt.qetl.job.bounded.metrics.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";}

.qt.qetl.job.bounded.metrics.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    .qetl.run.release[];
    `.qt.qetl.job.bounded.metrics.saved set (.qetl.io.default;.qetl.metrics.state;.qetl.metrics.sink;.qetl.job.bounded.metrics.seen);
    .qetl.io.default:`write`write_keyed!(.qetl.io.write_memory;.qetl.io.write_memory_keyed);
    delete from `.qetl.metrics.state;
    `.qetl.job.bounded.metrics.seen set ()!();
    `.qt.qetl.job.bounded.metrics.got set ();
    `.qetl.metrics.sink set .qt.qetl.job.bounded.metrics.sink;}

.qt.qetl.job.bounded.metrics.tearDown_release:{[]
    `.qetl.io.default set .qt.qetl.job.bounded.metrics.saved 0;
    `.qetl.metrics.state set .qt.qetl.job.bounded.metrics.saved 1;
    `.qetl.metrics.sink set .qt.qetl.job.bounded.metrics.saved 2;
    `.qetl.job.bounded.metrics.seen set .qt.qetl.job.bounded.metrics.saved 3;
    .qpipe.job.demo_deals_backfill.cleanup[];}

.qt.qetl.job.bounded.metrics.run:{[]
    d:.qt.qetl.job.bounded.metrics.d;
    .qpipe.job.demo_deals_backfill.init `source_version`range_from`range_to!(`v1;d 1;d 4);
    .qpipe.job.demo_deals_backfill.run[]}

.qt.qetl.job.bounded.metrics.test_deltas_sum_to_the_status_files_counters_and_gauges_are_set:{[t]
    r:.qt.qetl.job.bounded.metrics.run[];
    rows:raze .qt.qetl.job.bounded.metrics.got;
    tot:exec sum delta by name from rows where name in `windows_completed`windows_failed`rows_fetched`rows_published;
    .qunit.assertEquals[tot`windows_completed;`float$r`windows_completed;"completed windows"];
    .qunit.assertEquals[tot`rows_published;`float$r`rows_published;"rows published"];
    .qunit.assertEquals[tot`rows_fetched;`float$r`rows_fetched;"rows fetched"];
    .qunit.assertEquals[3;count select from rows where name=`windows_completed,delta>0;"one row per window, not one at the end"];
    .qunit.assertEquals[last exec current from rows where name=`windows_planned;3f;"the plan"];
    .qunit.assertEquals[last exec current from rows where name=`reactions_owed;0f;"nothing owed"];
    .qunit.assertTrue[(last exec current from rows where name=`last_beat)>0f;"a last beat"];
    .qunit.assertTrue[all .qt.qetl.job.bounded.metrics.worker=exec distinct job from rows;"every row is the worker's"]};

.qt.qetl.job.bounded.metrics.test_a_second_run_counts_from_zero_again:{[t]
    .qt.qetl.job.bounded.metrics.run[];
    `.qt.qetl.job.bounded.metrics.got set ();
    `.qetl.metrics.state set 0#.qetl.metrics.state;
    .qt.support.reset_coverage_ledger[];
    r:.qt.qetl.job.bounded.metrics.run[];
    rows:raze .qt.qetl.job.bounded.metrics.got;
    .qunit.assertEquals[(exec sum delta from rows where name=`windows_completed);`float$r`windows_completed;"the second run's deltas are its own"]};

.qt.qetl.job.bounded.metrics.test_no_sink_publishes_nothing_and_the_run_is_unaffected:{[t]
    `.qetl.metrics.sink set (::);
    r:.qt.qetl.job.bounded.metrics.run[];
    .qunit.assertEquals[(r`state;count .qt.qetl.job.bounded.metrics.got);(`completed;0);"the status file is the contract"]};

.qt.qetl.job.bounded.metrics.test_a_sink_that_throws_does_not_fail_the_run:{[t]
    `.qetl.metrics.sink set {[rows] '"plant down"};
    r:.qt.qetl.job.bounded.metrics.run[];
    .qunit.assertEquals[r`state;`completed;"a down plant never fails a window"]};

.qt.qetl.job.bounded.metrics.test_a_worker_that_stops_beating_keeps_an_old_last_beat:{[t]
    b0:(`long$.z.p)%1000000000;
    .qt.qetl.job.bounded.metrics.run[];
    b1:(`long$.z.p)%1000000000;
    beat:exec last current from raze[.qt.qetl.job.bounded.metrics.got] where name=`last_beat;
    .qunit.assertTrue[(beat>=b0) and beat<=b1;"the last beat is the run's own, stamped by it - nothing after the run moves it, so it only ages"]};

.qt.qetl.job.bounded.metrics.seen_progress:()

.qt.qetl.job.bounded.metrics.test_progress_at_each_window_is_completed_plus_failed_over_planned:{[t]
    `.qetl.metrics.sink set {[rows] `.qt.qetl.job.bounded.metrics.seen_progress set .qt.qetl.job.bounded.metrics.seen_progress,enlist first (.qetl.metrics.snapshot[])`jobs;};
    `.qt.qetl.job.bounded.metrics.seen_progress set ();
    .qt.qetl.job.bounded.metrics.run[];
    p:(uj/) enlist each .qt.qetl.job.bounded.metrics.seen_progress;
    .qunit.assertEquals[distinct p`pct_complete;(1f%3;2f%3;1f);"a third, two thirds, all - at each window"];
    .qunit.assertEquals[distinct p`kind;enlist `bounded;"a bounded job"];
    .qunit.assertEquals[last p`state;`done;"done at the end"];
    .qunit.assertTrue[(first p`eta_seconds)>=0f;"an eta while running"]};

.qt.qetl.job.bounded.metrics.test_stale_after_is_three_longest_windows_never_under_ten_minutes:{[t]
    w:.qt.qetl.job.bounded.metrics.worker;
    `.qetl.job.bounded.metrics.windows set ()!();
    `.qetl.job.bounded.metrics.windows set enlist[w]!enlist (.z.p-0D00:00:02;0D);
    .qunit.assertEquals[.qetl.job.bounded.metrics.stale_after w;600f;"two-second windows: the floor"];
    `.qetl.job.bounded.metrics.windows set enlist[w]!enlist (.z.p-0D01:00:00;0D);
    long:.qetl.job.bounded.metrics.stale_after w;
    .qunit.assertTrue[long>=10800f;"an hour-long window: three hours before it reads stalled"];
    `.qetl.job.bounded.metrics.windows set enlist[w]!enlist (.z.p-0D00:00:02;0D00:30:00);
    .qunit.assertEquals[.qetl.job.bounded.metrics.stale_after w;5400f;"the longest so far is kept"]};

.qt.qetl.job.bounded.metrics.test_a_run_publishes_its_stale_after:{[t]
    `.qetl.job.bounded.metrics.windows set ()!();
    .qt.qetl.job.bounded.metrics.run[];
    rows:raze .qt.qetl.job.bounded.metrics.got;
    .qunit.assertTrue[all 600f<=exec current from rows where name=`stale_after;"published, at least the floor"];
    .qunit.assertTrue[0<count select from rows where name=`stale_after;"every flush carries it"]};

// The deadline is kept in the worker's state, not its progress dict, so it was never published (jobcmd #1); and a run's
// last publish said nothing of how it ended, so one that stopped with windows left read running, then stalled (jobcmd #3).
.qt.qetl.job.bounded.metrics.test_the_deadline_and_the_end_state_are_published:{[t]
    .qetl.cfg.set_layers[enlist[`max_duration_ms]!enlist "3600000";()!();()!()];
    .qt.qetl.job.bounded.metrics.run[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    rows:raze .qt.qetl.job.bounded.metrics.got;
    .qunit.assertTrue[0<count select from rows where name=`deadline, not null current;"the deadline gauge"];
    .qunit.assertEquals[exec item from rows where name=`run_ended;enlist `completed;"run_ended once, under its end state"];
    .qunit.assertEquals[exec state from .qetl.metrics.progress update time:.z.p from rows;enlist `done;"which progress reads"]};
