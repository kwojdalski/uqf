/ test_bounded_days.q - a bounded run over specific days (src/etl/core/bounded_days.q, #3481).
/ .
/ The real lifecycle on demo_deals_backfill, one daily window a day. Days 1, 3 and 5 are named; days 2
/ and 4 lie between them and are never named, so a run that planned them would show in coverage.

system "l scripts/jobs/attached_lib.q";

.qt.qetl.job.bounded.days.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

/ the release a v1 run on demo_deals' fixture records under
.qt.qetl.job.bounded.days.fv:`$"v1~fixture"

.qt.qetl.job.bounded.days.worker:`demo_deals_backfill

/ what the command line of `uqs job backfill --date ... --date ...` carries
.qt.qetl.job.bounded.days.opts:{[words] .Q.opt ("-worker";"demo_deals_backfill";"-version";"v1";"-dates"),words}

/ a run over days given as -dates words: parse, register, init and run, as torq_backfill.q does
.qt.qetl.job.bounded.days.run:{[words]
    o:.qt.qetl.job.bounded.days.opts words;
    s:.qetl.job.bounded.spec_from_flags o;
    .qetl.job.bounded.days.use[`demo_deals_backfill;o];
    .qpipe.job.demo_deals_backfill.init s`spec;
    .qpipe.job.demo_deals_backfill.run[]}

.qt.qetl.job.bounded.days.covered:{[n]
    .qetl.coverage.is_covered[`demo_deals;`;.qt.qetl.job.bounded.days.fv;.z.p;.qt.qetl.job.bounded.days.d n;.qt.qetl.job.bounded.days.d n+1]}

.qt.qetl.job.bounded.days.three:("2026.09.11";"2026.09.13";"2026.09.15")

.qt.qetl.job.bounded.days.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qetl.job.bounded.days.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_WINDOW_ORDER;""];
    setenv[`UQF_SOURCE_CRED_DEMO_DEALS;""];
    .qetl.job.bounded.state.release_lock `demo_deals_backfill;
    .qetl.job.bounded.state.clear_checkpoint `demo_deals_backfill;
    `demo_deals set 0#.qpipe.source.demo_deals.fixture[];
    .qetl.run.release[];
    .qetl.job.bounded.days.use[`demo_deals_backfill;()!()];
    }

.qt.qetl.job.bounded.days.tearDown_release:{[]
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qetl.job.bounded.days.use[`demo_deals_backfill;()!()];
    .qetl.cfg.reset[];
    }

/ --- the flag -------------------------------------------------------------

.qt.qetl.job.bounded.days.test_dates_are_ascending_and_counted_once:{[t]
    d:.qetl.job.bounded.days.parse .Q.opt ("-dates";"2026-11-04";"2026.10.19";"2026.11.04");
    .qunit.assertEquals[d;2026.10.19 2026.11.04;"two days, oldest first, the repeat dropped"]};

.qt.qetl.job.bounded.days.test_the_range_is_what_the_days_span:{[t]
    s:.qetl.job.bounded.spec_from_flags .qt.qetl.job.bounded.days.opts .qt.qetl.job.bounded.days.three;
    .qunit.assertEquals[(s[`spec]`range_from;s[`spec]`range_to);.qt.qetl.job.bounded.days.d 1 6;"first midnight to the end of the last day"]};

/ X6: on a stack whose day D begins at D-1 17:00 UTC, -dates names the plant's day, not a UTC midnight.
.qt.qetl.job.bounded.days.test_dates_on_a_calendar_stack_name_the_plants_days:{[t]
    c:"off=-25200000000000,adj=0";
    o:.qetl.job.bounded.spec_from_flags .Q.opt ("-worker";"demo_deals_backfill";"-version";"v1";"-dates";"2026.11.04";"-calendar";c);
    s:.qetl.io.plant_day_start 2026.11.04;
    e:.qetl.io.plant_day_start 2026.11.05;
    .qetl.io.use_calendar "";
    .qunit.assertEquals[(2026.11.03D17:00:00.000000000;2026.11.04D17:00:00.000000000);(s;e);"the stack's day is 17:00 to 17:00"];
    .qunit.assertEquals[(o[`spec]`range_from;o[`spec]`range_to);(s;e);"the plan spans the plant's day, not UTC midnights"]};

.qt.qetl.job.bounded.days.test_dates_refuse_a_range_a_non_date_and_nothing:{[t]
    .qunit.assertThrows[{.qetl.job.bounded.days.parse .Q.opt ("-dates";"2026.09.11";"-from";"2026.09.10")};::;"backfill: -dates names the days to run - it cannot be given with -from or -to";"a mix with -from"];
    .qunit.assertThrows[{.qetl.job.bounded.days.parse .Q.opt ("-dates";"2026.09.11D06:00";"xy")};::;"backfill: -dates takes dates alone (2026.10.19 or 2026-10-19), not: 2026.09.11D06:00 xy";"a timestamp is not a day"];
    .qunit.assertThrows[{.qetl.job.bounded.days.parse .Q.opt enlist "-dates"};::;"backfill: -dates is given with no value*";"no days"]};

.qt.qetl.job.bounded.days.test_a_run_without_dates_is_a_plain_range:{[t]
    .qetl.job.bounded.days.use[`demo_deals_backfill;.qt.qetl.job.bounded.days.opts .qt.qetl.job.bounded.days.three];
    .qetl.job.bounded.days.use[`demo_deals_backfill;()!()];
    .qunit.assertEquals[.qetl.job.bounded.days.given `demo_deals_backfill;0b;"the days do not outlive their run"]};

/ --- the plan ---------------------------------------------------------------

.qt.qetl.job.bounded.days.test_three_days_plan_exactly_those_windows:{[t]
    o:.qt.qetl.job.bounded.days.opts .qt.qetl.job.bounded.days.three;
    .qetl.job.bounded.days.use[`demo_deals_backfill;o];
    p:.qetl.job.bounded.plan_only[`demo_deals_backfill;(.qetl.job.bounded.spec_from_flags o)`spec];
    .qunit.assertEquals[p`planned;3;"three windows, not the five the span holds"];
    .qunit.assertEquals[p`windows;3;"and validate counts the named days' windows too"];
    .qunit.assertEquals[exec range_from from p`plan;.qt.qetl.job.bounded.days.d 1 3 5;"days 1, 3 and 5; none between"]};

.qt.qetl.job.bounded.days.test_newest_first_orders_the_days_too:{[t]
    .qetl.cfg.set_override[`window_order;"newest_first"];
    o:.qt.qetl.job.bounded.days.opts .qt.qetl.job.bounded.days.three;
    .qetl.job.bounded.days.use[`demo_deals_backfill;o];
    p:.qetl.job.bounded.plan_only[`demo_deals_backfill;(.qetl.job.bounded.spec_from_flags o)`spec];
    .qunit.assertEquals[exec range_from from p`plan;.qt.qetl.job.bounded.days.d 5 3 1;"the newest day first, across days"]};

/ --- a run ------------------------------------------------------------------

.qt.qetl.job.bounded.days.test_a_run_covers_the_named_days_and_no_other:{[t]
    r:.qt.qetl.job.bounded.days.run .qt.qetl.job.bounded.days.three;
    .qunit.assertEquals[(r`state;r`windows_completed;r`windows_failed);(`completed;3;0);"three windows"];
    .qunit.assertEquals[.qt.qetl.job.bounded.days.covered each 1 2 3 4 5;10101b;"days 1, 3 and 5 are covered; 2 and 4 are not"]};

.qt.qetl.job.bounded.days.test_a_covered_day_is_skipped_and_named:{[t]
    .qt.qetl.job.bounded.days.run enlist "2026.09.13";
    .qpipe.job.demo_deals_backfill.cleanup[];
    r:.qt.qetl.job.bounded.days.run .qt.qetl.job.bounded.days.three;
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;2);"the covered day is not run again"];
    .qunit.assertEquals[(first .qetl.job.bounded.days.seen `demo_deals_backfill)`covered;enlist 2026.09.13;"and it is named"];
    .qunit.assertEquals[.qetl.job.bounded.days.why[`demo_deals_backfill;([] range_from:.qt.qetl.job.bounded.days.d 1 5);(enlist `windows_completed)!enlist 2];
        ("days completed: 2026.09.11 2026.09.15";"days already covered: 2026.09.13");"the status says which days are done and which were covered"]};

.qt.qetl.job.bounded.days.test_every_day_covered_is_idle_and_named:{[t]
    .qt.qetl.job.bounded.days.run .qt.qetl.job.bounded.days.three;
    .qpipe.job.demo_deals_backfill.cleanup[];
    r:.qt.qetl.job.bounded.days.run .qt.qetl.job.bounded.days.three;
    s:.j.k first read0 hsym `$.qetl.status.file_path `demo_deals_backfill;
    .qunit.assertEquals[(r`state;r`windows_completed);(`idle;0);"nothing to do"];
    .qunit.assertEquals[s`error;"days already covered: 2026.09.11 2026.09.13 2026.09.15";"and the status names the days"]};

/ A fixture that fails on its Nth call; the others return the fixture. init asks it once to validate it,
/ so the Nth call is the (N-1)th window.
.qt.qetl.job.bounded.days.calls:0
.qt.qetl.job.bounded.days.failing:0
.qt.qetl.job.bounded.days.fail_on:{[n]
    `.qt.qetl.job.bounded.days.calls set 0;
    `.qt.qetl.job.bounded.days.failing set n;
    orig:(.qetl.source.def `demo_deals)`fixture;
    .qt.support.set_field[`.qetl.source.sources;`demo_deals;`fixture;{[]
        `.qt.qetl.job.bounded.days.calls set 1+.qt.qetl.job.bounded.days.calls;
        if[.qt.qetl.job.bounded.days.failing=.qt.qetl.job.bounded.days.calls; '"type error on column px"];
        .qpipe.source.demo_deals.fixture[]}];
    orig}

.qt.qetl.job.bounded.days.test_a_failure_on_day_two_stops_the_run_and_a_rerun_finishes_it:{[t]
    orig:.qt.qetl.job.bounded.days.fail_on 3;
    r:.qt.qetl.job.bounded.days.run .qt.qetl.job.bounded.days.three;
    .qt.support.set_field[`.qetl.source.sources;`demo_deals;`fixture;orig];
    s:.j.k first read0 hsym `$.qetl.status.file_path `demo_deals_backfill;
    .qunit.assertEquals[(r`state;r`windows_completed;r`windows_failed);(`partial;1;1);"day two failed and day three was not attempted"];
    .qunit.assertEquals[.qt.qetl.job.bounded.days.calls;3;"the source was asked once to validate, then for days one and two - never day three"];
    .qunit.assertEquals[.qt.qetl.job.bounded.days.covered each 1 3 5;100b;"day one is covered; two and three are not"];
    .qunit.assertTrue[(s`error) like "*days completed: 2026.09.11; days not completed: 2026.09.13 2026.09.15 - the same command finishes them";"the status names the days"];
    .qpipe.job.demo_deals_backfill.cleanup[];
    r2:.qt.qetl.job.bounded.days.run .qt.qetl.job.bounded.days.three;
    .qunit.assertEquals[(r2`state;r2`windows_completed);(`completed;2);"the rerun does days two and three and skips day one"];
    .qunit.assertEquals[.qt.qetl.job.bounded.days.covered each 1 3 5;111b;"all three are covered"]};

.qt.qetl.job.bounded.days.test_a_range_still_goes_on_after_a_failed_window:{[t]
    orig:.qt.qetl.job.bounded.days.fail_on 3;
    .qpipe.job.demo_deals_backfill.init `source_version`range_from`range_to!(`v1;.qt.qetl.job.bounded.days.d 1;.qt.qetl.job.bounded.days.d 4);
    r:.qpipe.job.demo_deals_backfill.run[];
    .qt.support.set_field[`.qetl.source.sources;`demo_deals;`fixture;orig];
    .qunit.assertEquals[(r`state;r`windows_completed;r`windows_failed);(`partial;2;1);"only named days stop at a failure"]};

/ --- the run's facts ----------------------------------------------------------

.qt.qetl.job.bounded.days.test_the_days_are_a_run_fact:{[t]
    .qt.qetl.job.bounded.days.run .qt.qetl.job.bounded.days.three;
    f:exec text from .qetl.run.meta_table[] where label=`dates;
    .qunit.assertEquals[last f;"2026.09.11 2026.09.13 2026.09.15";"what a rerun command replays as --date"]};

/ A named day the plan's end clips away was dropped from the status text: "days completed" named the one done and the
/ other said nothing, so a reader could not tell it was never attempted.
.qt.qetl.job.bounded.days.test_a_named_day_the_clip_removes_is_listed_as_not_completed:{[t]
    w:`demo_deals_backfill;
    .qetl.job.bounded.days.use[w;.qt.qetl.job.bounded.days.opts ("2026.09.11";"2026.09.20")];
    gaps:{[l;h] ([] range_from:enlist l; range_to:enlist h)};
    plan:.qetl.job.bounded.days.remaining[w;gaps;{`timestamp$x};.qt.qetl.job.bounded.days.d 1;.qt.qetl.job.bounded.days.d 3];
    text:.qetl.job.bounded.days.why[w;plan;(enlist `windows_completed)!enlist 1];
    .qetl.job.bounded.days.use[w;()!()];
    .qunit.assertEquals[count plan;1;"only the day inside the range is planned"];
    .qunit.assertEquals[text;("days completed: 2026.09.11";"days not completed: 2026.09.20 - the same command finishes them");"the clipped day is named"]};

/ A run that ends idle did not say which named days were never done, and a run given only days after the range's end
/ died with a bare 'type: the note's default dictionary had an atom key.
.qt.qetl.job.bounded.days.test_an_idle_run_names_the_days_it_did_not_do:{[t]
    future:string .z.d+5;
    words:(future;"2026.09.11";"2026.09.11";"2026.09.12");
    r1:.qt.qetl.job.bounded.days.run words;
    .qpipe.job.demo_deals_backfill.cleanup[];
    r2:.qt.qetl.job.bounded.days.run words;
    s:.j.k first read0 hsym `$.qetl.status.file_path `demo_deals_backfill;
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qunit.assertEquals[(r1`state;r2`state);`completed`idle;"the second run finds nothing to do"];
    .qunit.assertEquals[s`error;"days already covered: 2026.09.11 2026.09.12; days not completed: ",future," - the same command finishes them";"and says both"]};

.qt.qetl.job.bounded.days.test_only_future_days_end_idle_not_in_a_type_error:{[t]
    future:string .z.d+5;
    r:.qt.qetl.job.bounded.days.run enlist future;
    s:.j.k first read0 hsym `$.qetl.status.file_path `demo_deals_backfill;
    .qpipe.job.demo_deals_backfill.cleanup[];
    .qunit.assertEquals[r`state;`idle;"idle"];
    .qunit.assertEquals[s`error;"days not completed: ",future," - the same command finishes them";"naming the day"]};
