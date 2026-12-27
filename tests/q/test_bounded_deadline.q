// test_bounded_deadline.q - an optional time limit on a bounded run, checked between windows
// (src/etl/core/bounded_deadline.q, #3601).
//
// The run is the real lifecycle on demo_deals_backfill (three daily windows, d1..d4), with the
// worker's stored declaration given a limit. The clock the limit is read from is replaced by one that
// advances ten minutes at every look, so "the limit passes" is a count of windows, not a wait: with a
// limit of 25 minutes the start reads minute 0 and the looks before windows 1, 2 and 3 read 10, 20 and
// 30 - the run does two windows and stops at the third's boundary.
//
// Load src/etl/core/*.q, src/etl/sources/demo_deals.q, src/etl/workers/demo_deals_backfill.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


.qt.qetl.job.bounded.deadline.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

.qt.qetl.job.bounded.deadline.spec:`source_version`range_from`range_to!(`v1;.qt.qetl.job.bounded.deadline.d[1];.qt.qetl.job.bounded.deadline.d[4])

.qt.qetl.job.bounded.deadline.worker:`demo_deals_backfill

/ the stored declaration a test replaces, and the clock it replaces
.qt.qetl.job.bounded.deadline.saved:()!()

/ looks at the clock so far: the Nth reads ten minutes after the (N-1)th, the first at minute 0
.qt.qetl.job.bounded.deadline.looks:0

.qt.qetl.job.bounded.deadline.clock:{[]
    n:.qt.qetl.job.bounded.deadline.looks;
    `.qt.qetl.job.bounded.deadline.looks set n+1;
    2026.12.01D12:00:00.000000000+n*0D00:10}

/ Declare the limit and what it does, in the stored row.
.qt.qetl.job.bounded.deadline.declare:{[limit;on_max]
    w:.qt.qetl.job.bounded.deadline.worker;
    `.qetl.job.bounded.worker_cfg set update max_duration:limit, on_max_duration:on_max from .qetl.job.bounded.worker_cfg where name=w}

.qt.qetl.job.bounded.deadline.status:{[] .j.k first read0 hsym `$.qetl.status.file_path .qt.qetl.job.bounded.deadline.worker}

/ A null timestamp is "" in the status file on KDB-X and a JSON null on PeachQ: either is "none".
.qt.qetl.job.bounded.deadline.none:{[v] $[-9h=type v; null v; (v~"") or (v~(::)) or v~()]}

.qt.qetl.job.bounded.deadline.run:{[]
    .qpipe.job.demo_deals_backfill.init .qt.qetl.job.bounded.deadline.spec;
    .qpipe.job.demo_deals_backfill.run[]}

.qt.qetl.job.bounded.deadline.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qetl.job.bounded.deadline.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    .qetl.run.release[];
    `.qt.qetl.job.bounded.deadline.looks set 0;
    `.qt.qetl.job.bounded.deadline.saved set `cfg`now`io!(.qetl.job.bounded.worker_cfg;.qetl.job.bounded.deadline.now;.qetl.io.default);
    `.qetl.job.bounded.deadline.now set .qt.qetl.job.bounded.deadline.clock;
    .qetl.io.default:.qetl.io.memory;
    }

.qt.qetl.job.bounded.deadline.tearDown_release:{[]
    `.qetl.job.bounded.worker_cfg set .qt.qetl.job.bounded.deadline.saved`cfg;
    `.qetl.job.bounded.deadline.now set .qt.qetl.job.bounded.deadline.saved`now;
    .qetl.io.default:.qt.qetl.job.bounded.deadline.saved`io;
    .qetl.cfg.reset[];
    .qpipe.job.demo_deals_backfill.cleanup[];
    }

/ --- a limit that passes -------------------------------------------------------

.qt.qetl.job.bounded.deadline.test_fail_ends_failed_at_the_first_boundary_past_the_limit_naming_it:{[t]
    .qt.qetl.job.bounded.deadline.declare[0D00:25;`fail];
    r:.qt.qetl.job.bounded.deadline.run[];
    d:.qt.qetl.job.bounded.deadline.d;
    .qunit.assertEquals[(r`state;r`windows_completed;r`windows_failed);(`failed;2;0);"two windows finished, the third never started, and the run is failed"];
    .qunit.assertEquals[r`error;"max_duration 0D00:25:00.000000000 exceeded after 2 of 3 windows; covered through ",string d 3;"the error names the limit, the windows done and where coverage stands"];
    .qunit.assertEquals[.qetl.job.bounded.exit_code r`state;1i;"a failure's exit code"];
    s:.qt.qetl.job.bounded.deadline.status[];
    .qunit.assertEquals[(s`state;s`deadline);("failed";"2026-12-01T12:25:00.000000000");"the status file says failed, and carries the run's deadline"]};

.qt.qetl.job.bounded.deadline.test_fail_leaves_only_the_finished_windows_and_a_rerun_plans_the_rest:{[t]
    .qt.qetl.job.bounded.deadline.declare[0D00:25;`fail];
    .qt.qetl.job.bounded.deadline.run[];
    fv:`$"v1~fixture";
    d:.qt.qetl.job.bounded.deadline.d;
    .qunit.assertEquals[count select from .qetl.coverage.ledger[] where dataset=`demo_deals;2;"one coverage row per finished window"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`demo_deals;`;fv;.z.p;d 3;d 4];0b;"the window it did not start is not claimed"];
    .qt.qetl.job.bounded.deadline.declare[0Nn;`fail];
    r:.qt.qetl.job.bounded.deadline.run[];
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;1);"the rerun does the one window left"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`demo_deals;`;fv;.z.p;d 1;d 4];1b;"and the whole range is covered"]};

.qt.qetl.job.bounded.deadline.test_complete_ends_completed_with_clipped_to_where_it_stopped:{[t]
    .qt.qetl.job.bounded.deadline.declare[0D00:25;`complete];
    r:.qt.qetl.job.bounded.deadline.run[];
    d:.qt.qetl.job.bounded.deadline.d;
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;2);"two windows finished and the run is completed, not failed or stopped"];
    .qunit.assertEquals[(.qetl.job.bounded.stop.result_code r;r[`uncovered] like "its plan stopped at 2026.09.13D*");(1i;1b);"exit 1, as --wait exits for it: the end of its range is not covered (#3317)"];
    s:.qt.qetl.job.bounded.deadline.status[];
    .qunit.assertEquals[(s`state;s`clipped_to);("completed";"2026-09-13T00:00:00.000000000");"clipped_to is the start of the first window it did not begin, so the rest reads as not covered"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`demo_deals;`;`$"v1~fixture";.z.p;d 3;d 4];0b;"and it is not covered"];
    id:last exec run_id from .qetl.run.runs[];
    .qunit.assertEquals[exec text from .qetl.run.meta_table[] where run_id=id, label=`clipped_to;enlist "2026.09.13D00:00:00.000000000";
        "the run ledger keeps the clip too, for a reader once the status file is overwritten"]};

.qt.qetl.job.bounded.deadline.test_a_limit_the_run_finishes_inside_changes_nothing:{[t]
    .qt.qetl.job.bounded.deadline.declare[1D;`fail];
    r:.qt.qetl.job.bounded.deadline.run[];
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;3);"every window done before the limit"];
    s:.qt.qetl.job.bounded.deadline.status[];
    .qunit.assertEquals[(.qt.qetl.job.bounded.deadline.none s`clipped_to;s`error);(1b;"");"no clip and no error"]};

.qt.qetl.job.bounded.deadline.test_a_limit_past_q_s_last_instant_never_passes:{[t]
    .qt.qetl.job.bounded.deadline.declare[100000D;`fail];
    r:.qt.qetl.job.bounded.deadline.run[];
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;3);"now+100000D wrapped to 1716 and ended the run before its first window"]};

.qt.qetl.job.bounded.deadline.test_no_limit_changes_nothing_and_the_status_file_has_no_deadline:{[t]
    r:.qt.qetl.job.bounded.deadline.run[];
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;3);"the worker declares no limit and does all three windows"];
    .qunit.assertEquals[.qt.qetl.job.bounded.deadline.looks;0;"the clock is never read for a run with no limit"];
    .qunit.assertEquals[.qt.qetl.job.bounded.deadline.none (.qt.qetl.job.bounded.deadline.status[])`deadline;1b;"the deadline field is empty"]};

/ --- the run's own limit -------------------------------------------------------

.qt.qetl.job.bounded.deadline.test_the_flag_outranks_the_declaration:{[t]
    .qt.qetl.job.bounded.deadline.declare[1D;`fail];
    got:.qetl.job.bounded.deadline.use["backfill";.Q.opt ("-max_duration";"0D00:25")];
    .qunit.assertEquals[got;0D00:25;"the limit in force is the flag's"];
    r:.qt.qetl.job.bounded.deadline.run[];
    .qunit.assertEquals[(r`state;r`windows_completed);(`failed;2);"and the run ends at it, not at the declared day"]};

.qt.qetl.job.bounded.deadline.test_a_flag_that_is_no_positive_timespan_is_refused_with_a_message:{[t]
    f:{[v] .qetl.job.bounded.deadline.use["backfill";.Q.opt ("-max_duration";v)]};
    msg:"backfill: -max_duration must be a positive q timespan such as 0D00:15 or 0D01:00, got ";
    .qunit.assertThrows[f;"0D00:00";msg,"0D00:00";"zero is no limit"];
    .qunit.assertThrows[f;"soon";msg,"soon";"words are no timespan"];
    .qunit.assertThrows[f;"3600";msg,"3600";"nor is a bare number, which q would read as some other span"];
    .qunit.assertEquals[.qetl.job.bounded.deadline.use["backfill";()!()];0Nn;"no flag, no limit from it"]};

.qt.qetl.job.bounded.deadline.test_a_declaration_with_a_bad_limit_is_refused:{[t]
    f:{[d] .qetl.job.bounded.deadline.declared["define: w";d]};
    .qunit.assertThrows[f;enlist[`max_duration]!enlist -1D;"define: w's max_duration must be positive";"a negative limit"];
    .qunit.assertThrows[f;enlist[`max_duration]!enlist 15;"define: w's max_duration must be a timespan, e.g. 0D00:15";"a bare number"];
    .qunit.assertThrows[f;enlist[`on_max_duration]!enlist `stop;"define: w's on_max_duration must be one of fail, complete";"an outcome there is none of"];
    .qunit.assertThrows[f;enlist[`on_max_duration]!enlist "fail";"define: w's on_max_duration must be one of fail, complete";"a string, not a symbol"];
    .qunit.assertEquals[(f ()!())`on_max_duration;`fail;"fail by default"]};

.qt.qetl.job.bounded.deadline.test_complete_is_refused_for_a_run_that_goes_newest_first:{[t]
    .qt.qetl.job.bounded.deadline.declare[0D00:25;`complete];
    .qetl.cfg.set_override[`window_order;"newest_first"];
    f:{[spec] .qpipe.job.demo_deals_backfill.init spec; .qpipe.job.demo_deals_backfill.run[]};
    .qunit.assertThrows[f;.qt.qetl.job.bounded.deadline.spec;"max_duration: demo_deals_backfill completes on max_duration but runs newest first*";"the windows it left would lie below the ones it did"]};

/ --- a day end of day never wrote ------------------------------------------------

/ A nightly backfill of a day the wdb did not see the end of ended as a success with a WARN, and one over a longer range exited 1
/ saying its source was not complete.
.qt.qetl.job.bounded.deadline.test_a_plan_cut_at_a_day_end_of_day_never_wrote_says_so_and_is_no_success:{[t]
    d:.qt.qetl.job.bounded.deadline.d; gone:`date$d 3;
    .qetl.io.default:.qetl.io.memory,`eod_waiting`missed!({[gone;ds] ds where ds=gone}[gone];{[gone;day] $[day=gone; "end of day never wrote it. `uqs data replay` does"; ""]}[gone]);
    r:.qt.qetl.job.bounded.deadline.run[];
    .qunit.assertEquals[(r`state;r`windows_completed;.qetl.job.bounded.stop.result_code r;r`uncovered);(`completed;2;1i;"missed: end of day never wrote it. `uqs data replay` does");"the days before it are done, and exit 1 names it"];
    .qpipe.job.demo_deals_backfill.init @[.qt.qetl.job.bounded.deadline.spec;`range_from;:;d 3];
    r:.qpipe.job.demo_deals_backfill.run[];
    .qunit.assertEquals[(r`state;.qetl.job.bounded.stop.result_code r;r`uncovered);(`idle;1i;"missed: end of day never wrote it. `uqs data replay` does");"that day alone: no work, and no success"];
    s:.qt.qetl.job.bounded.deadline.status[];
    .qunit.assertEquals[(s`state;s`error);("idle";r`uncovered);"the status file leads with it, for --wait, Airflow and the browser"];
    .qetl.io.default:.qetl.io.memory; r:.qt.qetl.job.bounded.deadline.run[];
    .qunit.assertEquals[(r`state;`uncovered in key r);(`completed;0b);"written, the same command is a success"]};
