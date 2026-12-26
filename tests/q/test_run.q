// test_run.q - tests for src/etl/core/run.q (run identity and
// materialisation metadata). Load src/etl/core/materialisation.q and
// src/etl/core/run.q before this file - .qetl.run.record calls
// .qetl.coverage.require_interval, and the attribution tests read the coverage ledger.


.qt.qetl.run.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

.qt.qetl.run.beforeNamespace_isolate:{[]
    // Set explicitly rather than inherited from whichever suite ran first.
    // The ledger is persisted now, so where it persists TO is this suite's
    // business, and depending on another file's setenv is exactly the kind
    // of ordering coupling that makes a suite pass alone and fail in a run.
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    .qt.support.reset_coverage_ledger[];
    }

/ No run left in flight when the suite ends. The last test of this suite opens
/ runs it never finishes, and a run in flight is process state: the next suite
/ to begin one - .qt.qetl.source.complete_through's backfill was the first - was
/ refused ("a run is already in flight") and recorded its window as failed. It
/ never showed while the suites ran in a hand-kept order that happened to put
/ a suite that releases the run between the two; discovery orders them by name
/ and put them together (#1412), which is the dependency it exists to expose.
.qt.qetl.run.afterNamespace_release:{[] .qetl.run.release[];}

/ A fresh run ledger, metadata table and coverage ledger per test, and no run
/ in flight. `release` rather than `finish`: a test that failed mid-way may
/ have left a run open, and finishing it here would write an outcome nothing
/ observed.
.qt.qetl.run.setUp_fresh:{[]
    .qetl.run.release[];
    ![`.;();0b;`etl_runs`etl_run_meta];
    / The FILES too. Both tables are persisted now, so emptying the
    / in-memory copies is no longer a reset: the next begin[] reloads from
    / disk first and resurrects the previous test's runs - which made the
    / two unfinished[] tests count rows they never created.
    @[{system"rm -f ",x};.qetl.run.table_path `etl_runs;{[e] (::)}];
    @[{system"rm -f ",x};.qetl.run.table_path `etl_run_meta;{[e] (::)}];
    @[{system"rm -f ",x};.qetl.run.meta_tail_path[];{[e] (::)}];
    .qetl.run.init_runs[];
    .qetl.run.init_meta[];
    // Clears the FILE as well as the table. Since the ledger is persisted,
    // emptying the in-memory copy alone is not a reset - the next
    // stage_completion reloads from disk first and resurrects the previous
    // test's rows.
    .qt.support.reset_coverage_ledger[];
    }

/ --- identity ---------------------------------------------------------------

/ #3150: begin in a fresh process - no etl_run_meta in memory and no file -
/ wrote etl_runs with its running row, then threw on etl_run_meta, so the run
/ was never current and its row could never be closed. Its own @eg did this.
.qt.qetl.run.test_begin_in_a_fresh_process_leaves_a_run_it_can_finish:{[t]
    ![`.;();0b;`etl_runs`etl_run_meta];
    id:.qetl.run.begin[`fresh_worker;`dataset`range_from`range_to`width!(`ds;.qt.qetl.run.d 1;.qt.qetl.run.d 2;1D)];
    .qunit.assertEquals[.qetl.run.current[];id;"the run it began is current"];
    .qetl.run.finish[`completed;()!()];
    ![`.;();0b;`etl_runs`etl_run_meta];
    .qetl.run.reload[];
    .qunit.assertEquals[exec status from .qetl.run.runs[] where run_id=id;enlist `completed;
        "and the row on disk is closed, not left running"]};

/ The bug this file exists to prevent. `first 1?0Ng` is the obvious way to
/ mint a guid and q seeds its random state identically at every process
/ start, so it returns the SAME value in every fresh process. Run ids stamp a
/ SHARED ledger, so that would merge two executions under one identity -
/ wrong attribution, which reads as correct, rather than absent attribution,
/ which is visibly absent.
/ .
/ Within one process the collision cannot be observed (the generator advances
/ after the first call), so this asserts the property that actually protects
/ the ledger: two ids minted from the same process differ, and mint does not
/ consume the shared random stream that `1?0Ng` would.
.qt.qetl.run.test_minted_ids_are_distinct:{[t]
    ids:.qetl.run.mint each til 8;
    .qunit.assertEquals[count distinct ids;8;"every minted run id is distinct"]};

.qt.qetl.run.test_mint_does_not_depend_on_the_random_seed:{[t]
    / Same seed, two mints: if mint used 1?0Ng these would be equal, which is
    / exactly the cross-process collision restated in a form one process can
    / observe.
    system"S 12345";
    a:.qetl.run.mint[];
    system"S 12345";
    b:.qetl.run.mint[];
    .qunit.assertFalse[a~b;"a reset random seed must not reproduce a run id"]};

.qt.qetl.run.test_no_run_is_in_flight_initially:{[t]
    .qunit.assertEquals[.qetl.run.is_running[];0b;"a process with no begun run has none in flight"]};

.qt.qetl.run.test_current_is_the_null_guid_outside_a_run:{[t]
    .qunit.assertEquals[null .qetl.run.current[];1b;"current[] answers honestly rather than throwing"]};

.qt.qetl.run.test_require_current_refuses_outside_a_run:{[t]
    .qunit.assertError[{[x] .qetl.run.require_current[]};::;"no run in flight"]};

.qt.qetl.run.test_begin_makes_a_run_current:{[t]
    id:.qetl.run.begin[`w1;()!()];
    .qunit.assertEquals[.qetl.run.current[];id;"begin returns the id it made current"]};

.qt.qetl.run.test_a_second_begin_is_refused:{[t]
    .qetl.run.begin[`w1;()!()];
    .qunit.assertError[{[x] .qetl.run.begin[`w2;()!()]};::;"already in flight"]};

.qt.qetl.run.test_release_clears_without_recording_an_outcome:{[t]
    id:.qetl.run.begin[`w1;()!()];
    .qetl.run.release[];
    .qunit.assertEquals[(.qetl.run.is_running[];first exec status from .qetl.run.of_run[id]);
        (0b;`running);"release clears process state but leaves the run reading running"]};

/ --- lifecycle --------------------------------------------------------------

.qt.qetl.run.test_a_begun_run_is_recorded_immediately:{[t]
    id:.qetl.run.begin[`w1;()!()];
    / Recorded at begin, not at finish: a ledger holding only runs that
    / finished would be blind to the executions a reader most wants to find.
    .qunit.assertEquals[count .qetl.run.of_run[id];1;"the row exists before the run ends"]};

.qt.qetl.run.test_a_begun_run_is_unfinished:{[t]
    .qetl.run.begin[`w1;()!()];
    .qunit.assertEquals[count .qetl.run.unfinished[];1;"a run in flight reports as unfinished"]};

/ #2950: a run that ended with windows left is unfinished too, not only a
/ `running one - the stopped run `job runs stop` says to re-run among them.
.qt.qetl.run.test_a_run_that_ended_with_work_left_is_unfinished:{[t]
    {[s] .qetl.run.begin[`w1;()!()]; .qetl.run.finish[s;()!()]} each `completed`idle`stopped`partial`failed;
    .qetl.run.begin[`w2;()!()];
    .qunit.assertEquals[asc exec status from .qetl.run.unfinished[];`failed`partial`running`stopped;
        "every run but a completed or idle one"]};

/ `uqs job runs list --unfinished` says newest first, as history does: unfinished came back in ledger order.
.qt.qetl.run.test_unfinished_runs_are_newest_first:{[t]
    {[s] .qetl.run.begin[`w1;()!()]; .qetl.run.finish[s;()!()]} each `failed`stopped;
    / ledger order oldest first, whatever the clock's resolution
    `etl_runs set update started_at:2026.01.01D00:00+til count i from etl_runs;
    .qunit.assertEquals[exec status from .qetl.run.unfinished[];`stopped`failed;"the newest first"]};

.qt.qetl.run.test_finish_records_the_outcome_and_closes_the_run:{[t]
    id:.qetl.run.begin[`w1;()!()];
    .qetl.run.finish[`completed;()!()];
    r:first .qetl.run.of_run[id];
    .qunit.assertEquals[(r`status;r[`ended_at]<0Wp;.qetl.run.is_running[]);
        (`completed;1b;0b);"finish sets status and ended_at, and clears the current run"]};

.qt.qetl.run.test_finish_updates_rather_than_appends:{[t]
    id:.qetl.run.begin[`w1;()!()];
    .qetl.run.finish[`completed;()!()];
    / One execution is one row. A second row would make "how many runs were
    / there" ambiguous, and every count over this ledger wrong by the number
    / of runs that finished.
    .qunit.assertEquals[count .qetl.run.of_run[id];1;"finishing a run does not append a second row"]};

.qt.qetl.run.test_finish_only_touches_its_own_run:{[t]
    a:.qetl.run.begin[`w1;()!()];
    .qetl.run.finish[`completed;()!()];
    b:.qetl.run.begin[`w2;()!()];
    .qetl.run.finish[`failed;()!()];
    .qunit.assertEquals[(first exec status from .qetl.run.of_run[a];
                         first exec status from .qetl.run.of_run[b]);
        (`completed;`failed);"each run keeps its own outcome"]};

.qt.qetl.run.test_finish_for_refuses_a_run_another_worker_opened:{[t]
    id:.qetl.run.begin[`w1;()!()];
    .qunit.assertThrows[{[x] .qetl.run.finish_for[`w2;`failed;()!()]};::;
        "finish_for: run in flight belongs to w1 not w2*";"another worker cannot close this run"];
    .qunit.assertEquals[(first exec status from .qetl.run.of_run[id];.qetl.run.current[]);(`running;id);
        "and the refusal closed nothing"];
    .qetl.run.finish_for[`w1;`completed;()!()];
    .qunit.assertEquals[first exec status from .qetl.run.of_run[id];`completed;"the owner closes it"]};

.qt.qetl.run.test_finish_refuses_outside_a_run:{[t]
    .qunit.assertThrows[{[x] .qetl.run.finish[`completed;()!()]};::;"*require_current: no run in flight*";"no run in flight"]};

/ #3338: a torn etl_runs fell back to its .bak, which lacks the newest begin
/ row, and the next persist wrote that older generation back - losing the run
/ for good. The newest generation or a refusal, as for coverage (#3196).
.qt.qetl.run.test_a_torn_ledger_is_refused_not_replaced_by_its_bak:{[t]
    .qetl.run.begin[`wA;()!()]; .qetl.run.finish[`completed;()!()];
    .qetl.run.begin[`wB;()!()];
    p:.qetl.run.table_path`etl_runs;
    (hsym `$p) 1: 0x0102;
    .qunit.assertThrows[{[x] .qetl.run.finish[`completed;()!()]};::;"etl_runs: unreadable - restore it; its .bak is not used*";
        "an unreadable ledger is refused by name"];
    .qunit.assertEquals[0x0102;read1 hsym `$p;"and nothing wrote the older generation over it"];
    .qetl.run.release[]};

/ #3338: a run whose row is not in the ledger had finish "close" zero rows and
/ return its id as if it had closed it.
.qt.qetl.run.test_finish_refuses_a_run_the_ledger_does_not_hold:{[t]
    id:.qetl.run.begin[`w1;()!()];
    .qetl.job.bounded.state.durable_set[.qetl.run.table_path`etl_runs;delete from .qetl.run.runs[] where run_id=id];
    .qunit.assertThrows[{[x] .qetl.run.finish[`completed;()!()]};::;"finish: run * is not in etl_runs - nothing to close";
        "closing a row that is not there closes nothing, and says so"];
    .qetl.run.release[]};

.qt.qetl.run.test_an_interrupted_run_stays_running:{[t]
    / The state a crashed process leaves behind, and the one a reader needs
    / to be able to find. Nothing here can detect a crash, so `running` on a
    / run whose process is gone IS the signal.
    id:.qetl.run.begin[`w1;()!()];
    .qetl.run.release[];
    .qunit.assertEquals[(first exec status from .qetl.run.of_run[id];count .qetl.run.unfinished[]);
        (`running;1);"an abandoned run remains visible as unfinished"]};

/ --- metadata ---------------------------------------------------------------

.qt.qetl.run.test_record_stores_one_row_per_fact:{[t]
    .qetl.run.begin[`w1;()!()];
    n:.qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];`rows`note!(5;"ok")];
    .qunit.assertEquals[(n;count .qetl.run.facts_of[.qetl.run.current[]]);(2;2);"two facts become two rows"]};

.qt.qetl.run.test_record_refuses_outside_a_run:{[t]
    .qunit.assertError[{[x] .qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];(enlist `a)!enlist 1]};
        ::;"no run in flight"]};

.qt.qetl.run.test_record_refuses_a_non_dictionary:{[t]
    .qetl.run.begin[`w1;()!()];
    .qunit.assertThrows[{[x] .qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];x]};
        ([] a:1 2);"*facts must be a dictionary*";"facts must be a dictionary"]};

.qt.qetl.run.test_record_refuses_an_empty_interval:{[t]
    / Metadata is keyed by the window, so a window that covers nothing is as
    / meaningless here as it is in the coverage ledger.
    .qetl.run.begin[`w1;()!()];
    .qunit.assertError[{[x] .qetl.run.record[`ds1;x;x;(enlist `a)!enlist 1]};
        .qt.qetl.run.d[1];"a zero-width window"]};

.qt.qetl.run.test_values_of_every_type_round_trip_as_text:{[t]
    .qetl.run.begin[`w1;()!()];
    .qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];
        `s`str`n`b!(`v1;"hello";42;0b)];
    got:exec label!text from .qetl.run.facts_of[.qetl.run.current[]];
    .qunit.assertEquals[got;`s`str`n`b!("v1";"hello";"42";"0b");
        "a symbol loses its backtick, a string is unquoted, and everything is text"]};

/ #2598: a one-character string is a char atom, and was quoted.
.qt.qetl.run.test_a_char_atom_fact_is_stored_unquoted:{[t]
    .qetl.run.begin[`w1;()!()];
    .qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];`side`venue!("B";"LMAX")];
    got:exec label!text from .qetl.run.facts_of[.qetl.run.current[]];
    .qunit.assertEquals[got;`side`venue!(enlist "B";"LMAX");"B as B, beside LMAX"]};

.qt.qetl.run.test_facts_about_spans_runs:{[t]
    / The cross-run comparison run identity was added to make askable: one
    / window materialised twice, both sets of facts side by side.
    .qetl.run.begin[`w1;()!()];
    .qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];(enlist `rows)!enlist 5];
    .qetl.run.finish[`completed;()!()];
    .qetl.run.begin[`w1;()!()];
    .qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];(enlist `rows)!enlist 9];
    .qetl.run.finish[`completed;()!()];
    / `enlist each "59"`, not `(,"5";,"9")`: a `,` opening a parenthesised
    / list item does not parse in q - it reads as a join with nothing on its
    / left. Each value here is a ONE-CHARACTER STRING, and ("5";"9") would be
    / the two-char vector "59" instead, which is a different assertion.
    .qunit.assertEquals[exec text from .qetl.run.facts_about[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2]];
        enlist each "59";"both runs' facts about one window are visible together"]};

.qt.qetl.run.test_facts_of_isolates_one_run:{[t]
    a:.qetl.run.begin[`w1;()!()];
    .qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];(enlist `rows)!enlist 5];
    .qetl.run.finish[`completed;()!()];
    .qetl.run.begin[`w1;()!()];
    .qetl.run.record[`ds1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];(enlist `rows)!enlist 9];
    .qunit.assertEquals[exec text from .qetl.run.facts_of[a];enlist enlist "5";
        "one run's facts exclude another's"]};

/ --- attribution on the coverage ledger -------------------------------------

.qt.qetl.run.test_coverage_carries_the_current_run:{[t]
    id:.qetl.run.begin[`w1;()!()];
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];10];
    .qunit.assertEquals[first exec run_id from .qetl.coverage.ledger[];id;
        "a materialisation is stamped with the run that produced it"]};

.qt.qetl.run.test_coverage_outside_a_run_records_a_null_run:{[t]
    / An honest null, not an invented identity. A materialisation staged by
    / hand or by a test genuinely belongs to no run, and saying so is better
    / than attributing it to one that did not happen.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];10];
    .qunit.assertEquals[null first exec run_id from .qetl.coverage.ledger[];1b;
        "coverage staged outside a run is recorded as unattributed"]};

.qt.qetl.run.test_materialisations_of_groups_one_execution:{[t]
    id:.qetl.run.begin[`w1;()!()];
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];10];
    .qetl.coverage.stage_completion[`ds2;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];20];
    .qetl.run.finish[`completed;()!()];
    .qetl.run.begin[`w2;()!()];
    .qetl.coverage.stage_completion[`ds3;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];30];
    .qunit.assertEquals[asc exec dataset from .qetl.coverage.materialisations_of[id];
        `s#`ds1`ds2;"one run's materialisations exclude a later run's"]};

.qt.qetl.run.test_materialisations_of_includes_superseded_rows:{[t]
    / What a run produced does not change when a later run restates it.
    / Hiding withdrawn rows would make a fully-restated run look like a run
    / that did nothing.
    id:.qetl.run.begin[`w1;()!()];
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];10];
    .qetl.run.finish[`completed;()!()];
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2]];
    .qunit.assertEquals[count .qetl.coverage.materialisations_of[id];1;
        "a superseded materialisation is still something that run produced"]};

.qt.qetl.run.test_contributing_runs_lists_every_execution_behind_a_dataset:{[t]
    a:.qetl.run.begin[`w1;()!()];
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];10];
    .qetl.run.finish[`completed;()!()];
    b:.qetl.run.begin[`w1;()!()];
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.run.d[2];.qt.qetl.run.d[3];10];
    .qetl.run.finish[`completed;()!()];
    .qunit.assertEquals[.qetl.coverage.contributing_runs[`ds1;`;`v1];(a;b);
        "a backfill run in slices shows every run that contributed, in order"]};

.qt.qetl.run.test_contributing_runs_is_version_specific:{[t]
    / Same reasoning as no-merging-across-versions everywhere else in the ledger: attribution
    / under one release says nothing about another.
    .qetl.run.begin[`w1;()!()];
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[2];10];
    .qetl.run.finish[`completed;()!()];
    b:.qetl.run.begin[`w1;()!()];
    .qetl.coverage.stage_completion[`ds1;`;`v2;.qt.qetl.run.d[1];.qt.qetl.run.d[2];10];
    .qunit.assertEquals[.qetl.coverage.contributing_runs[`ds1;`;`v2];enlist b;
        "runs under v1 do not appear in v2's attribution"]};

/ --- the schema guard -------------------------------------------------------

.qt.qetl.run.test_the_coverage_schema_includes_run_id:{[t]
    .qunit.assertEquals[`run_id in .qetl.coverage.schema;1b;
        "run_id is part of the declared coverage shape, not an extra column"]};

.qt.qetl.run.test_require_run_schema_accepts_the_table_it_describes:{[t]
    .qetl.run.init_runs[];
    .qunit.assertEquals[.qetl.run.require_run_schema[];1b;"the declared shape and the built table agree"]};

.qt.qetl.run.test_require_run_schema_rejects_a_foreign_table:{[t]
    / The case the guard exists for: a ledger some other process built to a
    / different shape, whose reads here would silently return nulls.
    `etl_runs set ([] run_id:0#0Ng; worker:`symbol$());
    .qunit.assertError[{[x] .qetl.run.require_run_schema[]};::;"is missing"]};

/ --- what a run was asked to do, and what it did ----------------------------

.qt.qetl.run.spec:{[] `dataset`source_version`range_from`range_to`width!(`demo_deals;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[3];1D)}

.qt.qetl.run.test_begin_records_what_the_run_was_asked_to_do:{[t]
    id:.qetl.run.begin[`w1;.qt.qetl.run.spec[]];
    r:first .qetl.run.of_run id;
    .qunit.assertEquals[r`dataset`source_version`range_from`range_to`width;
        (`demo_deals;`v1;.qt.qetl.run.d[1];.qt.qetl.run.d[3];1D);
        "the same request columns for every worker, written when the run starts"]};

.qt.qetl.run.test_a_run_with_no_spec_still_gets_a_row:{[t]
    / A run that is not a windowed backfill is still a run.
    id:.qetl.run.begin[`w1;()!()];
    r:first .qetl.run.of_run id;
    .qunit.assertEquals[(r`dataset;null r`range_from;null r`width);(`;1b;1b);"absent keys are nulls"]};

.qt.qetl.run.test_finish_records_the_counts:{[t]
    id:.qetl.run.begin[`w1;.qt.qetl.run.spec[]];
    .qetl.run.finish[`partial;`windows_planned`windows_completed`windows_failed`rows_published!2 1 1 7];
    r:first .qetl.run.of_run id;
    .qunit.assertEquals[r`status`windows_planned`windows_completed`windows_failed`rows_published;
        (`partial;2;1;1;7);"planned, completed, failed, rows - beside the outcome"]};

.qt.qetl.run.test_an_unfinished_run_has_null_counts:{[t]
    id:.qetl.run.begin[`w1;.qt.qetl.run.spec[]];
    r:first .qetl.run.of_run id;
    .qunit.assertEquals[null r`windows_completed`rows_published;11b;"nothing recorded is not zero"]};

/ A ledger from before the range and counts columns: the eight it had.
.qt.qetl.run.old_ledger:{[] ([] run_id:enlist 0Ng; worker:enlist `old_worker; process:enlist `p; host:enlist `h;
    pid:enlist 1i; started_at:enlist .z.p; ended_at:enlist .z.p; status:enlist `completed)}

.qt.qetl.run.test_an_old_ledger_is_refused_naming_the_migration:{[t]
    `etl_runs set .qt.qetl.run.old_ledger[];
    .qunit.assertThrows[{[x] .qetl.run.require_run_schema[]};::;"*uqs job runs upgrade*";
        "an old ledger is not a foreign one - say how to upgrade it"]};

.qt.qetl.run.test_migrate_upgrades_an_old_ledger_on_disk:{[t]
    (hsym `$.qetl.run.table_path `etl_runs) set .qt.qetl.run.old_ledger[];
    .qunit.assertEquals[.qetl.run.migrate[];1;"one row upgraded"];
    .qetl.run.reload[];
    r:first value `etl_runs;
    .qunit.assertEquals[(r`worker;r`dataset;null r`windows_completed);(`old_worker;`;1b);
        "old rows keep what they had, and nulls where nothing was recorded"]};

.qt.qetl.run.test_migrate_leaves_a_current_ledger_alone:{[t]
    .qetl.run.begin[`w1;.qt.qetl.run.spec[]];
    .qunit.assertEquals[.qetl.run.migrate[];0;"nothing to do"]};

.qt.qetl.run.test_migrate_refuses_a_foreign_ledger:{[t]
    (hsym `$.qetl.run.table_path `etl_runs) set ([] run_id:enlist 0Ng; worker:enlist `w);
    .qunit.assertThrows[{[x] .qetl.run.migrate[]};::;"migrate: etl_runs is neither*";
        "a shape it does not know is not its to rewrite"]};

/ --- migration_plan: q is the one authority on what migrate would do (#1782) ---

/ The plan for each of the four states a ledger on disk can be in, as
/ (state; needed; action; rows) - the refusal is asserted by its text where it matters.
.qt.qetl.run.plan_of:{[] p:.qetl.run.migration_plan[]; (p`state;p`needed;p`action;p`rows)}

/ Every file and directory under the status directory, with the ledger's bytes:
/ what a preview must leave exactly as it found it.
.qt.qetl.run.snapshot:{[]
    d:.qetl.job.bounded.state.lock_dir[];
    (asc system"find ",.qetl.job.bounded.state.shell_word[d]," 2>/dev/null";
     $[()~key f:hsym `$.qetl.run.table_path `etl_runs; (); md5 "c"$read1 f])}

.qt.qetl.run.test_plan_of_a_missing_ledger_is_nothing_to_do:{[t]
    .qunit.assertEquals[.qt.qetl.run.plan_of[];(`absent;0b;`none;0);"no file: absent, nothing to migrate"];
    .qunit.assertEquals[(.qetl.run.migration_plan[])`refusal;"";"and nothing to refuse"]};

.qt.qetl.run.test_plan_of_a_current_ledger_is_nothing_to_do:{[t]
    .qetl.run.begin[`w1;.qt.qetl.run.spec[]];
    .qunit.assertEquals[.qt.qetl.run.plan_of[];(`current;0b;`none;0);"current shape: no migration"]};

.qt.qetl.run.test_plan_of_the_previous_shape_counts_the_rows_to_upgrade:{[t]
    (hsym `$.qetl.run.table_path `etl_runs) set 3#.qt.qetl.run.old_ledger[];
    .qunit.assertEquals[.qt.qetl.run.plan_of[];(`previous;1b;`upgrade;3);"the supported previous shape: upgrade every row"]};

.qt.qetl.run.test_plan_of_an_unsupported_ledger_carries_the_refusal:{[t]
    (hsym `$.qetl.run.table_path `etl_runs) set ([] run_id:enlist 0Ng; worker:enlist `w);
    p:.qetl.run.migration_plan[];
    .qunit.assertEquals[(p`state;p`needed;p`action;p`rows);(`unsupported;0b;`refuse;0);"refused, not rewritten"];
    .qunit.assertEquals[p`refusal;"migrate: etl_runs is neither the old shape nor the current one - not ours to rewrite";
        "the reason migrate itself throws"]};

.qt.qetl.run.test_plan_writes_nothing_in_any_state:{[t]
    f:hsym `$.qetl.run.table_path `etl_runs;
    / absent: no ledger file and no lock directory may appear
    before:.qt.qetl.run.snapshot[];
    .qetl.run.migration_plan[];
    .qunit.assertEquals[.qt.qetl.run.snapshot[];before;"absent: the preview created nothing"];
    {[f;ledger]
        f set ledger;
        before:.qt.qetl.run.snapshot[];
        .qetl.run.migration_plan[];
        .qunit.assertEquals[.qt.qetl.run.snapshot[];before;"the preview left the directory and the ledger as it found them"]}[f;] each
        (3#.qt.qetl.run.old_ledger[]; ([] run_id:enlist 0Ng; worker:enlist `w))};

.qt.qetl.run.test_migrate_does_what_the_plan_said:{[t]
    (hsym `$.qetl.run.table_path `etl_runs) set 2#.qt.qetl.run.old_ledger[];
    p:.qetl.run.migration_plan[];
    .qunit.assertEquals[.qetl.run.migrate[];p`rows;"apply upgrades exactly the rows the preview counted"];
    .qunit.assertEquals[(.qetl.run.migration_plan[])`action;`none;"and the plan afterwards has nothing to do"]};

.qt.qetl.run.test_migrate_replans_rather_than_trusting_an_earlier_plan:{[t]
    f:hsym `$.qetl.run.table_path `etl_runs;
    f set .qt.qetl.run.old_ledger[];
    stale:.qetl.run.migration_plan[];
    / Another process gets there first, and replaces the ledger with a shape
    / the stale plan knew nothing about: apply must refuse, not rewrite.
    f set ([] run_id:enlist 0Ng; worker:enlist `w);
    .qunit.assertEquals[stale`action;`upgrade;"the earlier plan said upgrade"];
    .qunit.assertThrows[{[x] .qetl.run.migrate[]};::;"migrate: etl_runs is neither*";
        "the state is inspected again before writing"];
    / ... or has already upgraded it: nothing left to do, not a second upgrade.
    f set .qetl.run.run_schema xcols update dataset:`, source_version:`, range_from:0Np, range_to:0Np, width:0Nn,
        windows_planned:0N, windows_completed:0N, windows_failed:0N, rows_published:0N from .qt.qetl.run.old_ledger[];
    .qunit.assertEquals[.qetl.run.migrate[];0;"already upgraded since the plan: nothing to do"]};

.qt.qetl.run.test_an_unreadable_ledger_fails_the_plan_instead_of_reading_as_nothing_to_do:{[t]
    (hsym `$.qetl.run.table_path `etl_runs) 0: enlist "not a q file";
    / The text is the interpreter's own (a read error differs by build), so the
    / pattern is open - but it throws at all, where a swallowing eval would
    / have returned the "absent" plan.
    .qunit.assertThrows[{[x] .qetl.run.migration_plan[]};::;"*";
        "a ledger q cannot read is a failure, never 'nothing to migrate'"]};

/ --- process identity: the one read of TorQ's .proc (#619) ----------------
/ .
/ .qetl.run.proc_name is the only place src/ reads .proc.procname
/ (check.py etl-layering holds it there). Each behaviour is shown in both
/ hosts: plain q, where .proc does not exist, and a TorQ process.

.qt.qetl.run.test_the_process_name_is_null_in_plain_q:{[t]
    .qunit.assertEquals[.qt.support.with_procname[`;{.qetl.run.proc_name[]}];`;
        "no TorQ, no name - the null symbol, not an error"]};

.qt.qetl.run.test_the_process_name_is_torqs_under_torq:{[t]
    .qunit.assertEquals[.qt.support.with_procname[`runtest_proc1;{.qetl.run.proc_name[]}];`runtest_proc1;
        "TorQ's .proc.procname, read as it is"]};

.qt.qetl.run.test_a_status_file_is_named_by_the_worker_in_plain_q:{[t]
    .qunit.assertEquals[.qt.support.with_procname[`;{.qetl.job.bounded.instance `demo_deals_backfill}];
        `demo_deals_backfill;"without a process name the worker names its own status file"]};

.qt.qetl.run.test_a_status_file_is_named_by_the_process_under_torq:{[t]
    .qunit.assertEquals[.qt.support.with_procname[`runtest_proc1;{.qetl.job.bounded.instance `demo_deals_backfill}];
        `runtest_proc1;"under TorQ the process does, since one process runs one worker (#608)"]};

/ --- #3389 COREA3-9: the upgrade writes as every other ledger writer does ---

/ A plain `set` truncated the ledger first, so a kill mid-upgrade left a torn
/ file. Written durably, the previous generation stays beside it as `.bak`.
.qt.qetl.run.test_migrate_writes_the_ledger_durably:{[t]
    p:.qetl.run.table_path `etl_runs;
    .qetl.job.bounded.state.durable_remove p;
    (hsym `$p) set .qt.qetl.run.old_ledger[];
    .qetl.run.migrate[];
    .qunit.assertEquals[asc cols get hsym `$p,".bak";asc cols .qt.qetl.run.old_ledger[];
        "the old shape is kept as the previous generation, as durable_set keeps it"];
    .qunit.assertEquals[asc cols get hsym `$p;asc .qetl.run.run_schema;"and the upgraded ledger is in place"]};

/ A torn ledger is refused by name, telling the operator to restore it - not a bare 'parse.
.qt.qetl.run.test_plan_of_a_torn_ledger_names_the_restore:{[t]
    f:hsym `$.qetl.run.table_path `etl_runs;
    f set .qt.qetl.run.old_ledger[];
    f 1: 12#read1 f;
    .qunit.assertThrows[{[x] .qetl.run.migration_plan[]};::;"migrate: unreadable - restore it*";
        "the preview names what to do"];
    .qunit.assertThrows[{[x] .qetl.run.migrate[]};::;"migrate: unreadable - restore it*";
        "and so does the upgrade"]};

/ #3239 COREC-5: a run whose process died kept `running in etl_runs for good. The worker's next start closes the in-flight
/ rows of this host whose pid no longer runs, as failed - and leaves a live pid's, this process's and another host's.
.qt.qetl.run.test_close_orphans_fails_only_the_dead_runs_of_this_host:{[t]
    .qetl.run.attach[];
    blank:(.qetl.run.empty_runs[]) 0;
    row:{[blank;w;h;p] enlist blank,`run_id`worker`process`host`pid`started_at`ended_at`status!(.qetl.run.mint[];w;`p;h;`int$p;.z.p;.qetl.run.not_ended;.qetl.run.in_flight)}[blank];
    live:"J"$first system "ps -o ppid= -p ",string .z.i;
    rows:raze (row[`w;.z.h;99999999];row[`w;.z.h;live];row[`w;.z.h;.z.i];row[`w;`elsewhere;99999999];row[`other;.z.h;99999999]);
    `etl_runs set .qetl.run.runs[],rows;
    .qetl.run.persist[];
    closed:.qetl.run.close_orphans `w;
    .qunit.assertEquals[closed;rows[`run_id] 0 2;"the dead pid's run, and one of this very pid that is not this process's current run (#3537 ETL-9)"];
    st:exec status from .qetl.run.runs[] where run_id in rows`run_id;
    .qunit.assertEquals[st;`failed`running`failed`running`running;"closed as failed; the live, another host's and another worker's stay"];
    .qunit.assertTrue[not null exec first ended_at from .qetl.run.runs[] where run_id=first rows`run_id;"with an end"];
    .qunit.assertEquals[.qetl.run.close_orphans `w;0#0Ng;"and a second call closes nothing more"]};

/ The lock layer's staleness rule (#2692): a live pid that began after the run did is a newcomer given a dead run's number.
.qt.qetl.run.test_close_orphans_closes_a_run_whose_pid_a_newcomer_took:{[t]
    .qetl.run.attach[];
    pid:"J"$first system "sleep 30 >/dev/null 2>&1 & echo $!";
    blank:(.qetl.run.empty_runs[]) 0;
    id:.qetl.run.mint[];
    `etl_runs set .qetl.run.runs[],enlist blank,`run_id`worker`process`host`pid`started_at`ended_at`status!(id;`w;`p;.z.h;`int$pid;.z.p-1D;.qetl.run.not_ended;.qetl.run.in_flight);
    .qetl.run.persist[];
    was:.qetl.job.bounded.state.proc_dir;
    .qetl.job.bounded.state.proc_dir:"/nonexistent";  / a ledger row has no proc_start: on Linux a live pid is the run's
    closed:@[.qetl.run.close_orphans;`w;{[e] e}];
    .qetl.job.bounded.state.proc_dir:was;
    system "kill ",string pid;
    .qunit.assertEquals[closed;enlist id;"the pid is alive but began after the run: the run is dead"]};

/ A worker's next start can call it before anything made etl_runs: no table in memory and no file. It threw 'etl_runs.
.qt.qetl.run.test_close_orphans_in_a_fresh_process_closes_nothing:{[t]
    ![`.;();0b;`etl_runs`etl_run_meta];
    .qunit.assertEquals[.qetl.run.close_orphans `w;0#0Ng;"no ledger yet, so no run to close"]};
