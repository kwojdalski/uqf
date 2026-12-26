// test_once.q - the --once contract: one unit of a job, then an outcome (.qetl.once,
// src/etl/core/once.q, bounded_once.q and stream_once.q, #2798).
//
// A runner ends the process, so the exit is replaced with a recorder: what the runner WOULD have
// exited with is read back as data. Everything else is the real thing - the real bounded
// lifecycle on demo_deals_backfill (windows d1..d4, with its real reaction), and real streaming
// jobs started on a fake transport that records the timers asked for and the publishes made.

.qt.qetl.once.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

/ the exits a runner made, in order, and the exit it replaced
.qt.qetl.once.exits:`long$()
.qt.qetl.once.saved_exit:{[c] }
.qt.qetl.once.saved_io:()!()

/ what the fake transport carried to the plant: table, rows
.qt.qetl.once.sent:([] tbl:`symbol$(); n:`long$())
.qt.qetl.once.timers_asked:`symbol$()
.qt.qetl.once.timer_calls:0
.qt.qetl.once.batches:0

.qt.qetl.once.jobs:`once_feed`once_timer`once_sub`once_boom
.qt.qetl.once.procs:`once_feed1`once_timer1`once_sub1`once_boom1

.qt.qetl.once.record_exit:{[c] `.qt.qetl.once.exits set .qt.qetl.once.exits,`long$c; c}

.qt.qetl.once.send:{[t;x] `.qt.qetl.once.sent upsert (t;count x); count x}

.qt.qetl.once.upstream:([] ts:.qt.qetl.once.d[1 2 3]; v:1.5 2.5 3.5)
.qt.qetl.once.after:{[cursor] select from .qt.qetl.once.upstream where ts>cursor}

.qt.qetl.once.declare:{[]
    .qetl.job.stream.define[`once_feed;`procname`subscribe_to`outputs`period`poll!(
        `once_feed1;`symbol$();enlist `once_out;0D00:00:01;
        `fetch`normalize`next_cursor`close!(.qt.qetl.once.after;{[page] select ts, v from page};{[page] last page`ts};{[] }))];
    .qetl.job.stream.define[`once_timer;`procname`subscribe_to`outputs`period`on_timer!(
        `once_timer1;`symbol$();enlist `once_out;0D00:00:01;{[] `.qt.qetl.once.timer_calls set 1+.qt.qetl.once.timer_calls})];
    .qetl.job.stream.define[`once_sub;`procname`subscribe_to`outputs`on_batch`period`on_timer!(
        `once_sub1;enlist `once_in;enlist `once_out;
        {[t;x] `.qt.qetl.once.batches set 1+.qt.qetl.once.batches; .qpipe.job.once_sub.publish[`once_out;x]};
        0D00:00:05;{[] `.qt.qetl.once.timer_calls set 1+.qt.qetl.once.timer_calls})];
    }

.qt.qetl.once.forget:{[]
    `.qetl.job.stream.jobs set .qt.qetl.once.jobs _ .qetl.job.stream.jobs;
    `.qetl.job.stream.procnames set .qt.qetl.once.procs _ .qetl.job.stream.procnames;
    .qetl.job.continuous.clear_cursor each .qt.qetl.once.jobs;}

/ A transport that carries nothing anywhere: the timers it is asked for and the publishes made
/ through it are recorded, and the handler the job subscribes with is kept to send a batch to.
.qt.qetl.once.live:{[t;x] }
.qt.qetl.once.transport:{[]
    `connect`publisher`subscribe`timer`recovery!(
        {[] };
        {[unused] .qt.qetl.once.send};
        {[tbls;h;replay] `.qt.qetl.once.live set h; ()};
        {[n;p;f] `.qt.qetl.once.timers_asked set .qt.qetl.once.timers_asked,n; ()};
        0b)}

.qt.qetl.once.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status-once"];
    system"mkdir -p build/test-status-once";
    }

.qt.qetl.once.reset_recorders:{[]
    `.qt.qetl.once.exits set `long$();
    `.qt.qetl.once.sent set 0#.qt.qetl.once.sent;
    `.qt.qetl.once.timers_asked set `symbol$();
    `.qt.qetl.once.timer_calls set 0;
    `.qt.qetl.once.batches set 0;
    `.qt.qetl.once.live set {[t;x] };
    }

.qt.qetl.once.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qt.qetl.once.forget[];
    .qt.qetl.once.declare[];
    .qt.qetl.once.reset_recorders[];
    `.qt.qetl.once.saved_exit set .qetl.once.exit;
    .qetl.once.exit:.qt.qetl.once.record_exit;
    .qetl.job.bounded.once.withdraw[];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    .qetl.run.release[];
    .qetl.reaction.reset_outcomes[];
    .qetl.reaction.history:.qetl.reaction.empty_history[];
    @[hdel;hsym `$.qetl.once.path `once_feed1;{[e] (::)}];
    `.qt.qetl.once.saved_io set .qetl.io.default;
    .qetl.io.default:`write`write_keyed!(.qetl.io.write_memory;.qetl.io.write_memory_keyed);
    }

.qt.qetl.once.tearDown_restore:{[]
    .qetl.once.exit:.qt.qetl.once.saved_exit;
    .qetl.io.default:.qt.qetl.once.saved_io;
    .qetl.job.bounded.once.withdraw[];
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qt.qetl.once.forget[];
    }

/ --- the vocabulary ---------------------------------------------------------------------------

.qt.qetl.once.test_each_outcome_has_its_own_exit_code:{[t]
    .qunit.assertEquals[.qetl.once.codes`done`failed`stopped`no_work;0 1 4 6i;"done 0, failed 1, stopped 4, no_work 6"];
    .qunit.assertEquals[count distinct value .qetl.once.codes;count .qetl.once.codes;"no two outcomes share a code"];
    .qunit.assertEquals[.qetl.once.codes`stopped;.qetl.job.bounded.stop.code;"stopped is the bounded run's own code, not a second number"];
    .qunit.assertEquals[(key .qetl.once.codes)~.qetl.once.outcomes;1b;"every outcome has a code"]};

.qt.qetl.once.test_the_wait_for_input_is_bounded_and_named:{[t]
    .qunit.assertEquals[.qetl.once.timeout_from_flags (`symbol$())!();.qetl.once.default_timeout;"a wait has a default"];
    .qunit.assertEquals[.qetl.once.timeout_from_flags .Q.opt ("-once_timeout";"90");0D00:01:30.000000000;"in seconds"];
    .qunit.assertThrows[.qetl.once.timeout_from_flags;.Q.opt ("-once_timeout";"0.0");"once: -once_timeout must be positive, got 0.0";"zero waits for nothing"];
    .qunit.assertThrows[.qetl.once.timeout_from_flags;.Q.opt ("-once_timeout";"soon");"once: -once_timeout must be a number of seconds, got \"soon\"";"a word is not a wait"];
    .qunit.assertThrows[.qetl.once.timeout_from_flags;.Q.opt ("-once_timeout";"0x10");"once: -once_timeout must be a number of seconds, got \"0x10\"";"a hex literal is not read as 16 (#3537 ETL-13)"];
    .qunit.assertThrows[.qetl.once.timeout_from_flags;.Q.opt ("-once_timeout";"999999");"once: -once_timeout 999999 is past the longest wait, 3600 seconds";"and it has a ceiling"]};

/ #3259: a wait under half a nanosecond rounded to none and was accepted, and words after the
/ number were dropped.
.qt.qetl.once.test_a_wait_that_rounds_to_nothing_or_has_several_words_is_refused:{[t]
    .qunit.assertThrows[.qetl.once.timeout_from_flags;.Q.opt ("-once_timeout";"1e-12");"once: -once_timeout must be positive, got 1e-12";"rounds to 0D"];
    .qunit.assertThrows[.qetl.once.timeout_from_flags;.Q.opt ("-once_timeout";"90";"sec");"once: -once_timeout must be a number of seconds, got \"90 sec\"";"two words"]};

.qt.qetl.once.test_every_kind_names_a_runner_that_exists:{[t]
    .qunit.assertEquals[.qetl.once.unowned[];`symbol$();"each kind's termination is owned by a defined framework function"];
    .qunit.assertEquals[exec kind from .qetl.once.kinds;`poll`timer`subscriber`bounded`reaction;"the five units the contract names"];
    .qunit.assertEquals[exec waits from .qetl.once.kinds;00100b;"only a subscriber waits for input"]};

.qt.qetl.once.test_every_declared_job_resolves_to_a_kind_with_a_runner:{[t]
    d:.qetl.once.declared[];
    .qunit.assertEquals[count d;count .qetl.job.bounded.defined[],.qetl.job.stream.defined[];"every bounded worker and streaming job"];
    bad:exec job from d where not kind in exec kind from .qetl.once.kinds;
    .qunit.assertEquals[bad;`symbol$();"a declared job whose kind the contract does not know would have no --once"];
    .qunit.assertEquals[.qetl.once.kind_of each `once_feed`once_timer`once_sub`demo_deals_backfill;`poll`timer`subscriber`bounded;
        "a poll, a timer, a subscriber and a worker"];
    .qunit.assertThrows[.qetl.once.kind_of;`no_such_job;"once: no_such_job is not a declared streaming job, bounded worker or reaction";"an unknown job is refused by name"]};

.qt.qetl.once.test_a_reaction_is_a_kind_of_its_own:{[t]
    .qunit.assertEquals[.qetl.once.kind_of `rebuild_positions;`reaction;"a reaction has a unit under its parent, and no process of its own"];
    .qunit.assertEquals[.qetl.once.kinds[`reaction]`standalone;0b;"so it is never launched by itself"]};

/ --- the outcome file -------------------------------------------------------------------------

.qt.qetl.once.test_an_outcome_is_written_atomically_and_reads_back:{[t]
    ctx:.qetl.once.context[`once_feed1;`once_feed;`poll];
    .qetl.once.conclude[ctx;`no_work;"no_new_data";0;0;"cursor x"];
    doc:.j.k raze read0 hsym `$.qetl.once.path `once_feed1;
    .qunit.assertEquals[key doc;.qetl.once.fields;"every field, in the order q names them"];
    .qunit.assertEquals[(doc`outcome;doc`code;doc`reason;doc`kind;doc`job);("no_work";6f;"no_new_data";"poll";"once_feed");"what the launcher reads"];
    .qunit.assertEquals[.qt.qetl.once.exits;enlist 6;"and the process left with the same code"];
    .qunit.assertEquals[()~key hsym `$(.qetl.once.path `once_feed1),".tmp";1b;"no half-written file is left beside it"]};

.qt.qetl.once.test_an_unknown_outcome_is_refused:{[t]
    ctx:.qetl.once.context[`once_feed1;`once_feed;`poll];
    .qunit.assertThrows[.qetl.once.conclude[ctx;;"";0;0;""];`maybe;"once: unknown outcome maybe - expected one of done, failed, stopped, no_work";"an outcome outside the vocabulary"]};

/ --- a bounded worker: one planned window -------------------------------------------------------

.qt.qetl.once.run_worker:{[]
    .qpipe.job.demo_deals_backfill.init `source_version`range_from`range_to!(`v1;.qt.qetl.once.d[1];.qt.qetl.once.d[4]);
    .qpipe.job.demo_deals_backfill.run[]}

.qt.qetl.once.test_a_once_run_does_the_first_planned_window_only:{[t]
    .qetl.job.bounded.once.request `demo_deals_backfill;
    r:.qt.qetl.once.run_worker[];
    .qunit.assertEquals[(r`state;r`windows_completed;r`windows_failed);(`completed;1;0);"one window of three"];
    fv:`$"v1~fixture";
    .qunit.assertEquals[.qetl.coverage.is_covered[`demo_deals;`;fv;.z.p;.qt.qetl.once.d[1];.qt.qetl.once.d[2]];1b;"the first window is covered"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`demo_deals;`;fv;.z.p;.qt.qetl.once.d[2];.qt.qetl.once.d[4]];0b;"the rest are not, so the next run plans them"];
    .qunit.assertEquals[r`cursor;.qt.qetl.once.d[2];"the checkpoint is the end of the window that ran"]};

.qt.qetl.once.test_successive_once_runs_walk_the_range_and_then_find_no_work:{[t]
    states:{[i] .qetl.job.bounded.once.request `demo_deals_backfill; r:.qt.qetl.once.run_worker[]; .qpipe.job.demo_deals_backfill.cleanup[]; r`state} each til 4;
    .qunit.assertEquals[states;`completed`completed`completed`idle;"three windows, one per run, then nothing left"];
    .qunit.assertEquals[.qetl.job.bounded.once.outcome each states;`done`done`done`no_work;"done, done, done, then no_work"]};

.qt.qetl.once.test_the_request_is_consumed_by_the_run_it_was_for:{[t]
    .qetl.job.bounded.once.request `demo_deals_backfill;
    .qt.qetl.once.run_worker[];
    .qunit.assertEquals[.qetl.job.bounded.once.target;`;"nothing is left asking for a second one-window run"];
    .qpipe.job.demo_deals_backfill.cleanup[];
    r:.qt.qetl.once.run_worker[];
    .qunit.assertEquals[r`windows_completed;2;"the next run, with no request, does the two windows that remain"]};

/ A --once run finished completed over its whole range, clipped_to "": every status-file reader took the range as covered.
/ Its status error now leads with "once: ", naming the windows it left, which the readers word as a --once's.
.qt.qetl.once.status:{[] .j.k raze read0 hsym `$.qetl.status.file_path .qetl.job.bounded.instance `demo_deals_backfill}

.qt.qetl.once.test_a_once_run_clips_its_range_where_the_windows_it_left_begin:{[t]
    .qetl.job.bounded.once.request `demo_deals_backfill;
    r:.qt.qetl.once.run_worker[];
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;1);"one window, completed"];
    .qunit.assertEquals[.qetl.job.bounded.read_state[`demo_deals_backfill;`clipped_to];.qt.qetl.once.d 2;"clipped where the two windows it left begin"];
    s:.qt.qetl.once.status[];
    .qunit.assertTrue[(s`clipped_to) like "2026-09-12T00:00:00*";"which the status file carries"];
    .qunit.assertEquals[s`error;"once: ran 1 of 3 planned windows, and the 2 it left, the earliest from ",string[.qt.qetl.once.d 2],", stay uncovered - run again without --once to cover them";
        "and says why"]};

.qt.qetl.once.test_a_newest_first_once_run_names_the_windows_it_left:{[t]
    .qetl.cfg.set_override[`window_order;"newest_first"];
    .qetl.job.bounded.once.request `demo_deals_backfill;
    r:.qt.qetl.once.run_worker[];
    .qunit.assertEquals[r`windows_completed;1;"the newest window"];
    .qunit.assertTrue[(.qt.qetl.once.status[]`error) like "once: ran 1 of 3 planned windows, and the 2 it left, the earliest from ",string[.qt.qetl.once.d 1],"*";
        "the two below it, from the range's start"];
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qt.qetl.once.run_worker[];
    .qunit.assertFalse[(.qt.qetl.once.status[]`error) like "once: *";"the next run, without --once, says nothing of one"]};

.qt.qetl.once.test_a_request_for_another_worker_leaves_the_windows_alone:{[t]
    w:([] range_from:.qt.qetl.once.d[1 2];range_to:.qt.qetl.once.d[2 3]);
    .qetl.job.bounded.once.request `some_other_worker;
    .qunit.assertEquals[count .qetl.job.bounded.once.limit[`demo_deals_backfill;w];2;"without --once nothing changes"];
    .qunit.assertEquals[.qetl.job.bounded.once.target;`some_other_worker;"and the other worker's request is still waiting"]};

.qt.qetl.once.test_the_windows_reaction_runs_once_under_its_parents_window:{[t]
    .qetl.job.bounded.once.request `demo_deals_backfill;
    .qt.qetl.once.run_worker[];
    h:select from .qetl.reaction.history where name=`rebuild_positions;
    .qunit.assertEquals[(count h;first h`outcome);(1;`ok);"one invocation, for the one window the parent ran"]};

.qt.qetl.once.test_a_stopped_once_run_is_stopped_and_not_done:{[t]
    .qunit.assertEquals[.qetl.job.bounded.once.outcome each `completed`idle`partial`failed`stopped;`done`no_work`failed`failed`stopped;
        "a partial run is a failure, as it is for an orchestrator"]};

.qt.qetl.once.test_the_bounded_outcome_reaches_the_file_and_the_exit:{[t]
    ctx:.qetl.once.context[`demo_deals_backfill1;`demo_deals_backfill;`bounded];
    .qetl.job.bounded.once.conclude[ctx;`state`windows_completed`rows_published!(`idle;0;0)];
    .qetl.job.bounded.once.conclude[ctx;`state`error!(`failed;"boom")];
    doc:.j.k raze read0 hsym `$.qetl.once.path `demo_deals_backfill1;
    @[hdel;hsym `$.qetl.once.path `demo_deals_backfill1;{[e] (::)}];
    .qunit.assertEquals[.qt.qetl.once.exits;6 1;"no_work then failed"];
    .qunit.assertEquals[(doc`outcome;doc`detail);("failed";"boom");"the failure carries the error"]};

/ A range the plan clips to nothing - wholly after now, so past what any source vouches for - is not
/ "covered": it is no_work (nothing to do NOW, exit 6, as an empty poll is) with its own reason,
/ never all_covered (#2929).
.qt.qetl.once.conclude_doc:{[r]
    ctx:.qetl.once.context[`demo_deals_backfill1;`demo_deals_backfill;`bounded];
    .qetl.job.bounded.once.conclude[ctx;r];
    doc:.j.k raze read0 hsym `$.qetl.once.path `demo_deals_backfill1;
    @[hdel;hsym `$.qetl.once.path `demo_deals_backfill1;{[e] (::)}];
    doc}

.qt.qetl.once.run_future:{[]
    f:`timestamp$.z.d+2;
    .qetl.job.bounded.once.request `demo_deals_backfill;
    .qpipe.job.demo_deals_backfill.init `source_version`range_from`range_to!(`v1;f;f+2D);
    .qpipe.job.demo_deals_backfill.run[]}

.qt.qetl.once.test_a_range_clipped_to_nothing_is_no_work_not_complete_never_all_covered:{[t]
    r:.qt.qetl.once.run_future[];
    .qunit.assertEquals[(r`state;r`windows_completed);(`idle;0);"nothing planned: the range is after now"];
    doc:.qt.qetl.once.conclude_doc r;
    .qunit.assertEquals[(doc`outcome;doc`reason;doc`code);("no_work";"not_complete";6f);"no work now, and the reason says the range is not complete - not that it is covered"];
    .qunit.assertEquals[.qetl.job.bounded.read_state[`demo_deals_backfill;`clipped_to]<`timestamp$.z.d+2;1b;"the plan kept where it was cut"];
    .qunit.assertEquals[.qt.qetl.once.exits;enlist 6;"the no_work code"]};

.qt.qetl.once.test_a_covered_range_after_a_clipped_run_is_all_covered_again:{[t]
    .qt.qetl.once.run_future[];
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qt.qetl.once.run_worker[];
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qetl.job.bounded.once.request `demo_deals_backfill;
    r:.qt.qetl.once.run_worker[];
    .qunit.assertEquals[r`state;`idle;"the range is covered"];
    .qunit.assertEquals[null .qetl.job.bounded.read_state[`demo_deals_backfill;`clipped_to];1b;"an uncut plan leaves no clip from the run before"];
    .qunit.assertEquals[(.qt.qetl.once.conclude_doc r)`reason;"all_covered";"so it is reported covered"]};

/ --- a polling feed: one poll -----------------------------------------------------------------

.qt.qetl.once.test_a_poll_publishes_one_page_and_exits_done:{[t]
    r:.qetl.job.stream.once.run[`once_feed;.qt.qetl.once.transport[];0D00:01:00];
    .qunit.assertEquals[(r`outcome;r`code;r`rows;r`units);(`done;0i;3;1);"one page, three rows"];
    .qunit.assertEquals[.qt.qetl.once.sent;([] tbl:enlist `once_out;n:enlist 3);"published once"];
    .qunit.assertEquals[.qetl.job.continuous.load_cursor `once_feed;.qt.qetl.once.d[3];"and the cursor saved after it"];
    .qunit.assertEquals[.qt.qetl.once.exits;enlist 0;"the process left with the done code"]};

.qt.qetl.once.test_the_poll_timer_is_captured_and_never_scheduled:{[t]
    .qetl.job.stream.once.run[`once_feed;.qt.qetl.once.transport[];0D00:01:00];
    .qunit.assertEquals[.qt.qetl.once.timers_asked inter `once_feed;`symbol$();"the job's own timer did not reach the scheduler"]};

.qt.qetl.once.test_a_poll_with_nothing_new_is_no_work_and_publishes_nothing:{[t]
    .qetl.job.continuous.save_cursor[`once_feed;.qt.qetl.once.d[3]];
    r:.qetl.job.stream.once.run[`once_feed;.qt.qetl.once.transport[];0D00:01:00];
    .qunit.assertEquals[(r`outcome;r`code;r`reason;r`rows);(`no_work;6i;"no_new_data";0);"no page is not a failure and not a success"];
    .qunit.assertEquals[count .qt.qetl.once.sent;0;"nothing is fabricated"]};

.qt.qetl.once.test_a_poll_that_throws_is_failed_with_the_error:{[t]
    `.qetl.job.stream.jobs set .qetl.job.stream.jobs;
    d:.qetl.job.stream.def `once_feed;
    p:d`poll;
    p[`fetch]:{[c] '"upstream refused"};
    d[`poll]:p;
    d[`on_timer]:{[job;unused] .qetl.job.stream.tick job}[`once_feed];
    `.qetl.job.stream.jobs set .qetl.job.stream.jobs,enlist[`once_feed]!enlist enlist d;
    r:.qetl.job.stream.once.run[`once_feed;.qt.qetl.once.transport[];0D00:01:00];
    .qunit.assertEquals[(r`outcome;r`code;r`reason);(`failed;1i;"upstream refused");"the error is the reason"];
    .qunit.assertEquals[count .qt.qetl.once.sent;0;"and nothing was published"]};

/ --- a timer job: one cycle -----------------------------------------------------------------------

.qt.qetl.once.test_a_timer_cycle_runs_once_even_when_it_publishes_nothing:{[t]
    r:.qetl.job.stream.once.run[`once_timer;.qt.qetl.once.transport[];0D00:01:00];
    .qunit.assertEquals[(r`outcome;r`rows;r`units);(`done;0;1);"a cycle that found nothing to emit still ran"];
    .qunit.assertEquals[.qt.qetl.once.timer_calls;1;"the job's timer body ran exactly once"];
    .qunit.assertEquals[count .qt.qetl.once.sent;0;"and no row was made up"]};

/ --- a subscriber: one input batch ---------------------------------------------------------------

.qt.qetl.once.a_batch:{[] ([] sym:`EURUSD`GBPUSD; px:1.1 1.3)}

.qt.qetl.once.test_a_subscriber_waits_and_arms_a_timeout:{[t]
    r:.qetl.job.stream.once.run[`once_sub;.qt.qetl.once.transport[];0D00:00:30];
    .qunit.assertEquals[r;`waiting;"it returns to the event loop, which delivers the batch"];
    .qunit.assertEquals[.qt.qetl.once.timers_asked;enlist `once_sub_once_wait;"the one timer scheduled is the bounded wait"];
    .qunit.assertEquals[count .qt.qetl.once.exits;0;"and it has not ended"]};

.qt.qetl.once.test_the_first_live_batch_ends_the_run_done:{[t]
    .qetl.job.stream.once.run[`once_sub;.qt.qetl.once.transport[];0D00:00:30];
    .qt.qetl.once.live[`once_in;.qt.qetl.once.a_batch[]];
    doc:.j.k raze read0 hsym `$.qetl.once.path `once_sub1;
    @[hdel;hsym `$.qetl.once.path `once_sub1;{[e] (::)}];
    .qunit.assertEquals[(.qt.qetl.once.batches;.qt.qetl.once.exits);(1;enlist 0);"the batch was processed, then the process left done"];
    .qunit.assertEquals[(doc`outcome;doc`rows);("done";2f);"the rows it published are counted"];
    .qunit.assertEquals[.qt.qetl.once.timer_calls;0;"the job's own timer was not run to flush anything"]};

/ The plant's next batch, queued on the handle, runs inside the first batch's publish (#3506): the unit that
/ ended the run was then the nested one, reported as the whole run while two units ran.
.qt.qetl.once.test_a_batch_let_in_by_the_publish_is_not_the_runs_unit:{[t]
    was:.qt.qetl.once.send;
    `.qt.qetl.once.nested set ([] sym:`AUDUSD`NZDUSD`USDCAD; px:0.6 0.55 1.4);
    `.qt.qetl.once.send set {[t;x]
        n:.qt.qetl.once.nested; `.qt.qetl.once.nested set 0#n;
        if[count n; .qt.qetl.once.live[`once_in;n]];
        `.qt.qetl.once.sent upsert (t;count x); count x};
    .qetl.job.stream.once.run[`once_sub;.qt.qetl.once.transport[];0D00:00:30];
    .qt.qetl.once.live[`once_in;.qt.qetl.once.a_batch[]];
    `.qt.qetl.once.send set was;
    doc:.j.k raze read0 hsym `$.qetl.once.path `once_sub1;
    @[hdel;hsym `$.qetl.once.path `once_sub1;{[e] (::)}];
    .qunit.assertEquals[.qt.qetl.once.batches;2;"both batches were processed"];
    .qunit.assertEquals[.qt.qetl.once.exits;enlist 0;"and the run ended once"];
    .qunit.assertEquals[doc`detail;"once_in x 2";"the unit it reports is the first batch, not the one the publish let in"]};

.qt.qetl.once.nested:()

.qt.qetl.once.test_a_second_batch_does_not_end_a_second_run:{[t]
    .qetl.job.stream.once.run[`once_sub;.qt.qetl.once.transport[];0D00:00:30];
    .qt.qetl.once.live[`once_in;.qt.qetl.once.a_batch[]];
    .qetl.job.stream.once.expire[`once_sub;::];
    .qunit.assertEquals[.qt.qetl.once.exits;enlist 0;"the timeout after the batch ended nothing a second time"]};

.qt.qetl.once.test_a_replayed_batch_is_state_and_not_input:{[t]
    .qetl.job.stream.once.run[`once_sub;.qt.qetl.once.transport[];0D00:00:30];
    `.qetl.job.stream.replaying set 1b;
    .qt.qetl.once.live[`once_in;.qt.qetl.once.a_batch[]];
    `.qetl.job.stream.replaying set 0b;
    .qunit.assertEquals[(.qt.qetl.once.batches;count .qt.qetl.once.exits);(1;0);"the job rebuilt from it, and the run kept waiting"]};

.qt.qetl.once.test_a_batch_for_a_table_that_is_not_an_input_does_not_count:{[t]
    .qetl.job.stream.once.run[`once_sub;.qt.qetl.once.transport[];0D00:00:30];
    .qt.qetl.once.live[`once_other;.qt.qetl.once.a_batch[]];
    .qunit.assertEquals[count .qt.qetl.once.exits;0;"only the declared inputs are the unit"]};

.qt.qetl.once.test_no_input_before_the_deadline_is_no_work_with_its_own_reason:{[t]
    .qetl.job.stream.once.run[`once_sub;.qt.qetl.once.transport[];0D00:00:30];
    .qunit.assertEquals[.qetl.job.stream.once.expire[`once_sub;::];0b;"inside the timeout the wait goes on"];
    .qetl.job.stream.once.state[`deadline]:.z.p-0D00:00:01;
    .qunit.assertEquals[.qetl.job.stream.once.expire[`once_sub;::];1b;"past it, the wait ends"];
    doc:.j.k raze read0 hsym `$.qetl.once.path `once_sub1;
    @[hdel;hsym `$.qetl.once.path `once_sub1;{[e] (::)}];
    .qunit.assertEquals[(doc`outcome;doc`reason;doc`code);("no_work";"input_timeout";6f);"no_work, and the reason says it was the wait - not a cancelled query"];
    .qunit.assertEquals[.qt.qetl.once.timer_calls;0;"nothing was flushed to finish"]};

/ #3261: the wait's deadline was set before start, so a replay of the day's log inside start used up the timeout and
/ the first wait tick ended the run before any live batch could arrive.
.qt.qetl.once.test_the_wait_starts_once_start_returns:{[t]
    tr:@[.qt.qetl.once.transport[];`subscribe;:;{[tbls;h;replay]
        `.qt.qetl.once.live set h;
        e:.z.p+0D00:00:00.05; while[.z.p<e; ];
        `.qt.qetl.once.subscribed_at set .z.p; ()}];
    .qetl.job.stream.once.run[`once_sub;tr;0D00:00:30];
    .qunit.assertTrue[.qetl.job.stream.once.state[`deadline]>=.qt.qetl.once.subscribed_at+0D00:00:30;"the timeout counts from the end of start, replay included"];
    .qunit.assertEquals[.qetl.job.stream.once.expire[`once_sub;::];0b;"so the first wait tick goes on waiting"]};

.qt.qetl.once.test_a_batch_the_job_throws_on_is_a_failure:{[t]
    .qetl.job.stream.define[`once_boom;`procname`subscribe_to`outputs`on_batch!(`once_boom1;enlist `once_in;enlist `once_out;{[t;x] '"bad row"})];
    .qetl.job.stream.once.run[`once_boom;.qt.qetl.once.transport[];0D00:00:30];
    .[.qt.qetl.once.live;(`once_in;.qt.qetl.once.a_batch[]);{[e] (::)}];
    doc:.j.k raze read0 hsym `$.qetl.once.path `once_boom1;
    @[hdel;hsym `$.qetl.once.path `once_boom1;{[e] (::)}];
    .qunit.assertEquals[(doc`outcome;doc`reason;.qt.qetl.once.exits);("failed";"bad row";enlist 1);"the error is the reason, and the code is failed's"]};

/ --- a failure to start ---------------------------------------------------------------------------

.qt.qetl.once.test_a_job_that_will_not_start_is_failed:{[t]
    tr:.qt.qetl.once.transport[];
    tr[`connect]:{[] '"no tickerplant"};
    r:.qetl.job.stream.once.run[`once_feed;tr;0D00:01:00];
    .qunit.assertEquals[(r`outcome;r`reason);(`failed;"start failed: no tickerplant");"a transport that will not connect is a failure, not a hang"]};

.qt.qetl.once.test_a_bounded_worker_is_refused_by_the_stream_runner:{[t]
    .qunit.assertThrows[.qetl.job.stream.once.run[`demo_deals_backfill;;0D00:01:00];.qt.qetl.once.transport[];
        "once: demo_deals_backfill is a bounded job, which the stream runner does not run";"each kind has one runner"]};

/ --- a real process: the exit is the outcome's code ----------------------------------------------
/ Every test above replaces the exit. This one does not: a process that runs a poll once and
/ leaves, as torq_stream.q's does, with the real `exit` and the real outcome file.

/ Run one poll in a child q, with the cursor already at `cursor_day` (0 for none); returns
/ (the exit code; the outcome document).
.qt.qetl.once.child:{[cursor_day]
    root:first system "mktemp -d";
    script:("\\l src/init.q";"\\l src/etl/init.q";
        "setenv[`UQF_STATUS_DIR;\"",root,"/st\"];";
        "system \"mkdir -p ",root,"/st\";";
        "d:{[n] 2026.09.10D00:00:00.000000000+n*1D};";
        "up:([] ts:d each 1 2 3; v:1.5 2.5 3.5);";
        "if[",string[cursor_day]," > 0; .qetl.job.continuous.save_cursor[`once_child;d ",string[cursor_day],"]];";
        ".qetl.job.stream.define[`once_child;`procname`subscribe_to`outputs`period`poll!(`once_child1;`symbol$();enlist `once_out;0D00:00:01;`fetch`normalize`next_cursor`close!({[c] select from up where ts>c};{[p] select ts, v from p};{[p] last p`ts};{[] }))];";
        "tr:`connect`publisher`subscribe`timer`recovery!({[] };{[u] {[t;x] count x}};{[a;h;r] ()};{[n;p;f] ()};0b);";
        ".qetl.job.stream.once.run[`once_child;tr;0D00:01:00];";
        "exit 99");
    (hsym `$root,"/child.q") 0: script;
    code:"J"$first system "env ",$[""~getenv `QCMD; "q"; getenv `QCMD]," ",root,"/child.q -q < /dev/null > ",root,"/out.txt 2>&1; echo $?";
    path:root,"/st/once_once_child1.json";
    (code;$[()~key hsym `$path; (); .j.k raze read0 hsym `$path])}

.qt.qetl.once.test_a_real_process_leaves_with_done_after_one_poll:{[t]
    r:.qt.qetl.once.child[0];
    .qunit.assertEquals[r 0;0;"the process exited with the done code, not the 99 after the runner"];
    .qunit.assertEquals[((r 1)`outcome;(r 1)`rows);("done";3f);"and wrote the outcome the launcher reads"]};

.qt.qetl.once.test_a_real_process_leaves_with_the_no_work_code_when_the_poll_is_empty:{[t]
    r:.qt.qetl.once.child[3];
    .qunit.assertEquals[r 0;6;"no page: exit 6, distinct from done and from failed"];
    .qunit.assertEquals[((r 1)`outcome;(r 1)`reason);("no_work";"no_new_data");"and says why"]};

/ #3153 STREAM-4: a one-unit run of a job that restores from its output (bars,
/ rolling) replayed the days it was down across into its windows, then marked
/ today as the day it ran on - without ever running the timer that publishes
/ those windows. The next real start caught nothing up, and they were lost.
.qt.qetl.once.test_a_once_run_of_a_restoring_job_leaves_its_day_marker:{[t]
    d:2026.10.09;
    p:.qetl.job.stream.day_marker_path `exec_bars;
    system "mkdir -p ",.qetl.job.bounded.state.lock_dir[];
    .qetl.job.stream.mark_day_ran[`exec_bars;d-2];
    .qetl.job.stream.reset `exec_bars;
    / the fill is on d-2's log alone: catch-up reads one day at a time (#3372)
    fill:([] time:enlist (d-2)+10:00:30.000; source_time:enlist (d-2)+10:00:30.000; sym:enlist `EURUSD; venue:enlist `fx; fill_id:enlist ""; size:enlist 1e6; price:enlist 1.1);
    tr:.qt.qetl.once.transport[],`earlier_days`plant_day`has_log!({[f;tbls;a;b] $[a=`date$first f`time; enlist (`executions;f); ()]}[fill];{[unused] 2026.10.09};{[day] 1b});
    r:.qetl.job.stream.once.run[`exec_bars;tr;0D00:00:30];
    marker:.qetl.job.stream.last_day_ran `exec_bars;
    held:count .qpipe.job.exec_bars.pending;
    system "rm -f ",p,"*";
    .qetl.job.stream.reset `exec_bars;
    `.qetl.job.stream.running set .qetl.job.stream.running except `exec_bars;
    .qunit.assertEquals[r;`waiting;"the run is armed"];
    .qunit.assertEquals[held;1;"the missed day's window was replayed, and not published"];
    .qunit.assertEquals[marker;d-2;"so the day marker stays, and the next start replays that day again"];
    .qunit.assertFalse[.qetl.job.stream.once.active;"and only the one-unit start is told apart"]};

/ --- rows the publish seam withheld ----------------------------------------------------------------

/ once_timer and once_sub again, with a check of each kind on what they publish.
.qt.qetl.once.declare_checked:{[chk;mode]
    .qt.qetl.once.forget[];
    opts:`check`on_fail!(chk;mode);
    .qetl.job.stream.define[`once_timer;(`procname`subscribe_to`outputs`period`on_timer!(
        `once_timer1;`symbol$();enlist `once_out;0D00:00:01;{[] .qpipe.job.once_timer.publish[`once_out;.qt.qetl.once.a_batch[]]})),opts];
    .qetl.job.stream.define[`once_sub;(`procname`subscribe_to`outputs`on_batch!(
        `once_sub1;enlist `once_in;enlist `once_out;{[t;x] .qpipe.job.once_sub.publish[`once_out;x]})),opts];}

/ The timer's outcome and the subscriber's under a check: outcome and rows of each.
.qt.qetl.once.both_outcomes:{[chk;mode]
    .qt.qetl.once.declare_checked[chk;mode];
    a:.qetl.job.stream.once.run[`once_timer;.qt.qetl.once.transport[];0D00:01:00];
    .qetl.job.stream.once.run[`once_sub;.qt.qetl.once.transport[];0D00:00:30];
    .qt.qetl.once.live[`once_in;.qt.qetl.once.a_batch[]];
    b:.j.k raze read0 hsym `$.qetl.once.path `once_sub1;
    @[hdel;hsym `$.qetl.once.path `once_sub1;{[e] (::)}];
    ((a`outcome;a`rows);(`$b`outcome;"j"$b`rows))}

/ A timer cycle or an input batch whose rows its own check held ended `done, exit 0, rows 0, where a poll in the same
/ case is `failed: a cron line read success for rows that reached no table.
.qt.qetl.once.test_a_unit_whose_rows_were_held_is_failed_whatever_the_kind:{[t]
    bad:{[n;x] ([] check:n#`px; status:n#`fail; detail:n#enlist "bad px"; row:til n)};
    .qunit.assertEquals[.qt.qetl.once.both_outcomes[bad 1;`hold];2#enlist (`failed;0);"held whole: failed"];
    .qunit.assertEquals[.qt.qetl.once.exits;1 1;"and the process leaves with the failed code"];
    .qunit.assertEquals[.qt.qetl.once.both_outcomes[{[x] '"boom"};`drop];2#enlist (`failed;0);"so is a drop check that could not vouch for a row"];
    .qunit.assertEquals[.qt.qetl.once.both_outcomes[bad 1;`drop];2#enlist (`done;1);"a row a drop check names is the declared loss"];
    .qunit.assertEquals[.qt.qetl.once.both_outcomes[bad 2;`drop];2#enlist (`done;0);"every one of them included, as for a poll"]};

.qt.qetl.once.test_a_batch_the_plant_contract_refuses_fails_the_cycle:{[t]
    .qt.qetl.once.forget[];
    .qetl.job.stream.define[`once_timer;`procname`subscribe_to`outputs`period`on_timer!(
        `once_timer1;`symbol$();`once_out`market_data;0D00:00:01;
        {[] .qpipe.job.once_timer.publish[`once_out;.qt.qetl.once.a_batch[]]; .qpipe.job.once_timer.publish[`market_data;([] nosuch:1 2)]})];
    r:.qetl.job.stream.once.run[`once_timer;.qt.qetl.once.transport[];0D00:01:00];
    .qunit.assertEquals[(r`outcome;r`rows);(`failed;2);"one table of two refused: failed, as a poll's page is, with the rows that did go counted"];
    .qunit.assertTrue[r[`reason] like "*plant contract*";"and the reason is the seam's own"]};

/ One timer cycle that publishes a bad table and then a_batch under a `drop check: how it ended.
.qt.qetl.once.first_table:`
.qt.qetl.once.two_tables:{[first_table;chk]
    .qt.qetl.once.forget[];
    `.qt.qetl.once.first_table set first_table;
    .qetl.job.stream.define[`once_timer;`procname`subscribe_to`outputs`period`check`on_fail`on_timer!(
        `once_timer1;`symbol$();first_table,`once_out;0D00:00:01;chk;`drop;
        {[] .qpipe.job.once_timer.publish[.qt.qetl.once.first_table;([] nosuch:1 2)]; .qpipe.job.once_timer.publish[`once_out;.qt.qetl.once.a_batch[]]})];
    .qetl.job.stream.once.run[`once_timer;.qt.qetl.once.transport[];0D00:01:00]}
.qt.qetl.once.names_a_row:{[x] ([] check:enlist `px; status:enlist `fail; detail:enlist "bad"; row:enlist 0)}

/ The unit was judged by its last withhold: a table withheld whole, before a named row of another, was `done.
.qt.qetl.once.test_a_table_withheld_whole_fails_the_unit_whatever_the_next_one_does:{[t]
    r:.qt.qetl.once.two_tables[`once_two;{[x] if[`nosuch in cols x; '"boom"]; .qt.qetl.once.names_a_row x}];
    .qunit.assertEquals[(r`outcome;r`rows);(`failed;1);"the first table's rows reached nothing"]};

/ The reason was the last withhold's too: a contract refusal read "check failed" when a check named a row after it.
.qt.qetl.once.test_the_reason_is_the_withhold_that_failed_the_unit:{[t]
    r:.qt.qetl.once.two_tables[`market_data;{[x] $[`nosuch in cols x; .qetl.job.bounded.no_failures[]; .qt.qetl.once.names_a_row x]}];
    .qunit.assertEquals[r`outcome;`failed;"refused by the contract"];
    .qunit.assertTrue[r[`reason] like "its publish was withheld - plant contract*";"and the reason says so, not the row a check named after it"]};
