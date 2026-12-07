// test_worker_runtime.q - tests for src/etl/core/worker_runtime.q (.qetl.job.bounded.runtime):
// retry classification, bounded backoff, the dry-run gate, coverage
// skipping and init-time dependency resolution. Load src/etl/core/status.q,
// src/etl/core/backfill_state.q, src/etl/core/materialisation.q,
// src/etl/core/worker_config.q, src/etl/core/worker_runtime.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


.qt.qetl.job.bounded.runtime.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

/ A policy with no delay at all, so the retry tests assert on behaviour
/ rather than sleeping through their own backoff.
.qt.qetl.job.bounded.runtime.fast:{[attempts] `max_attempts`base_delay_ms`max_delay_ms!(attempts;0j;0j)}

.qt.qetl.job.bounded.runtime.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    .qt.support.reset_coverage_ledger[];
    }

.qt.qetl.job.bounded.runtime.setUp_fresh:{[]
    // Clears the FILE as well as the table. Since the ledger is persisted,
    // emptying the in-memory copy alone is not a reset - the next
    // stage_completion reloads from disk first and resurrects the previous
    // test's rows.
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[()!();()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_MODE;""];
    .qetl.job.bounded.runtime.connected_override:();
    .qetl.job.bounded.runtime.declared_dependencies:(`symbol$())!();
    }

/ --- classification ---------------------------------

.qt.qetl.job.bounded.runtime.test_a_connection_failure_is_transport:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify["connection refused by rdb"];`transport;"a refused socket may genuinely succeed on the next attempt"]};

.qt.qetl.job.bounded.runtime.test_a_timeout_is_transport:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify["query timed out after 30s"];`transport;"a timeout is transient"]};

/ Retrying a schema mismatch produces the same mismatch more slowly, and
/ buries the real error under max_attempts identical copies.
.qt.qetl.job.bounded.runtime.test_a_schema_failure_is_data:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify["schema mismatch on column px"];`data;"the payload is wrong, so the next attempt is identical"]};

.qt.qetl.job.bounded.runtime.test_a_cast_failure_is_data:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify["cast error: cannot convert"];`data;"a bad cast is deterministic"]};

/ The overlap is real, and the safe direction is terminal. "schema mismatch
/ on connection to rdb" mentions a connection, but retrying it is pointless -
/ so data patterns are tested first.
.qt.qetl.job.bounded.runtime.test_data_wins_when_an_error_mentions_both:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify["schema mismatch on connection to rdb"];`data;"a data error naming a connection is still a data error"]};

/ Defaulting the other way means a genuine bug retries to the cap and then
/ fails anyway, having hidden itself for the duration.
.qt.qetl.job.bounded.runtime.test_an_unrecognised_error_is_terminal:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify["something nobody anticipated"];`data;"an unclassifiable error must not retry silently"]};

/ #3338: a connect that never succeeded is as transient as a dropped link. Each
/ of these carries a data word ("invalid", "null") or no transport word at all.
.qt.qetl.job.bounded.runtime.test_a_failed_connect_is_transport:{[t]
    msgs:("[MySQL][ODBC 8.0(w) Driver]Can't connect to MySQL server on 'db:3306' (111)";
      "HY000 [MySQL][ODBC 8.0(w) Driver]MySQL server has gone away";
      "08001 [unixODBC]could not connect to server";
      "08001 [MySQL][ODBC 8.0(a) Driver]Unknown MySQL server host 'db' (-2)";
      "08001 [unixODBC]Unable to connect to data source (invalid null handle)");
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify each msgs;5#`transport;"a failed connect is retried, not terminal"]};

.qt.qetl.job.bounded.runtime.test_only_transport_errors_are_retryable:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.retryable each ("connection reset";"type error");10b;"retryable follows the classification"]};

/ --- backoff -------------------------------------------------------------

.qt.qetl.job.bounded.runtime.test_backoff_is_exponential:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.backoff_ms[.qetl.job.bounded.runtime.default_policy] each 1 2 3;250 500 1000j;"each attempt waits twice as long"]};

/ Unbounded growth would leave a worker sitting in backoff for longer than
/ Airflow's own timeout, which is the layer that owns timing out.
.qt.qetl.job.bounded.runtime.test_backoff_is_capped:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.backoff_ms[.qetl.job.bounded.runtime.default_policy;20];8000j;"backoff never exceeds max_delay_ms"]};

.qt.qetl.job.bounded.runtime.test_the_policy_is_config_driven:{[t]
    .qetl.cfg.set_layers[()!();()!();(enlist `retry_max_attempts)!enlist "7"];
    .qunit.assertEquals[.qetl.job.bounded.runtime.policy[]`max_attempts;7j;"the retry policy comes from configuration, not a literal"]};

.qt.qetl.job.bounded.runtime.test_the_policy_falls_back_to_the_defaults:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.policy[]`max_attempts;.qetl.job.bounded.runtime.default_policy`max_attempts;"an unconfigured policy is the documented default"]};

/ #2599: zero attempts fetched nothing and reported every window as a transport failure.
.qt.qetl.job.bounded.runtime.test_a_policy_of_no_attempts_is_refused:{[t]
    .qetl.cfg.set_layers[()!();()!();(enlist `retry_max_attempts)!enlist "0"];
    .qunit.assertThrows[.qetl.job.bounded.runtime.policy;::;"retry: retry_max_attempts (from the default layer) must be at least 1, not 0";"zero attempts"];
    .qetl.cfg.set_layers[()!();()!();(enlist `retry_base_delay_ms)!enlist "-5"];
    .qunit.assertThrows[.qetl.job.bounded.runtime.policy;::;"retry: the retry delays must not be negative";"a negative delay"]};

/ --- retrying ------------------------------------------------------------

.qt.qetl.job.bounded.runtime.test_a_successful_attempt_does_not_retry:{[t]
    r:.qetl.job.bounded.runtime.with_retry[.qt.qetl.job.bounded.runtime.fast[3];{42}];
    .qunit.assertEquals[(r`state;r`attempts;r`result);(`ok;1;42);"success on the first attempt costs one attempt"]};

/ The point of retrying at all: a transient failure followed by a success.
.qt.qetl.job.bounded.runtime.test_a_transport_failure_retries_and_can_succeed:{[t]
    `.qt.qetl.job.bounded.runtime.calls set 0;
    r:.qetl.job.bounded.runtime.with_retry[.qt.qetl.job.bounded.runtime.fast[3];
        {.qt.qetl.job.bounded.runtime.calls+:1; if[.qt.qetl.job.bounded.runtime.calls<3;'"connection reset"]; `recovered}];
    .qunit.assertEquals[(r`state;r`attempts;r`result);(`ok;3;`recovered);"two transient failures then a success, in three attempts"]};

.qt.qetl.job.bounded.runtime.test_retries_are_bounded:{[t]
    `.qt.qetl.job.bounded.runtime.calls set 0;
    r:.qetl.job.bounded.runtime.with_retry[.qt.qetl.job.bounded.runtime.fast[3];{.qt.qetl.job.bounded.runtime.calls+:1; '"connection refused"}];
    .qunit.assertEquals[(r`state;r`kind;.qt.qetl.job.bounded.runtime.calls);(`failed;`transport;3);"exhausting the policy stops, rather than retrying forever"]};

/ As a behavioural assertion: the attempt function is called
/ exactly ONCE for a data failure, however many attempts the policy allows.
.qt.qetl.job.bounded.runtime.test_a_data_failure_is_not_retried_at_all:{[t]
    `.qt.qetl.job.bounded.runtime.calls set 0;
    r:.qetl.job.bounded.runtime.with_retry[.qt.qetl.job.bounded.runtime.fast[5];{.qt.qetl.job.bounded.runtime.calls+:1; '"type error on column px"}];
    .qunit.assertEquals[(r`state;r`kind;.qt.qetl.job.bounded.runtime.calls);(`failed;`data;1);"a deterministic failure is attempted once, not five times"]};

/ Exhaustion is terminal for the window - with_retry returns a failed
/ state rather than throwing, so the caller decides to move on.
.qt.qetl.job.bounded.runtime.test_exhaustion_returns_a_failed_state_rather_than_throwing:{[t]
    r:.qetl.job.bounded.runtime.with_retry[.qt.qetl.job.bounded.runtime.fast[2];{'"connection reset"}];
    .qunit.assertEquals[(r`state;0<count r`error);(`failed;1b);"a terminal failure carries its error rather than unwinding the caller"]};

/ --- the authority split ------------------------------------------

.qt.qetl.job.bounded.runtime.test_q_owns_checkpoints_and_coverage:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.owner each `checkpoints`coverage_events`source_reads;`q`q`q;"the facts q produces are q's"]};

.qt.qetl.job.bounded.runtime.test_airflow_owns_scheduling_and_alerting:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.owner each `scheduling`retries`alert_routing;`airflow`airflow`airflow;"the decisions about when and whether are Airflow's"]};

/ The authority split is a FIXED list. An unlisted concern means the split needs
/ amending, which is a decision - not something to infer at runtime.
.qt.qetl.job.bounded.runtime.test_an_unassigned_concern_is_an_error_not_a_guess:{[t]
    .qunit.assertError[{.qetl.job.bounded.runtime.owner x};`log_rotation;"an unlisted concern is reported rather than assigned by guesswork"]};

/ --- dry run -----------------------------------------------------

.qt.qetl.job.bounded.runtime.test_the_gate_performs_the_effect_on_a_real_run:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.commit[0b;`publish_rows;{99};()];(`done;`publish_rows;99);"a real run does the work"]};

/ The action THROWS. A `skipped result therefore proves it was never called,
/ which a return value alone could not.
.qt.qetl.job.bounded.runtime.test_the_gate_does_not_even_call_the_action_on_a_dry_run:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.commit[1b;`publish_rows;{'"MUST NOT RUN"};()];(`skipped;`publish_rows);"dry-run withholds the call itself, not just its result"]};

/ Arguments are passed separately and applied only on the non-dry branch,
/ because a fully-applied projection in q is a CALL, not a deferred one.
.qt.qetl.job.bounded.runtime.test_the_gate_applies_arguments_only_on_a_real_run:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.commit[0b;`publish_coverage;{[a;b] a+b};(2;3)];(`done;`publish_coverage;5);"arguments reach a multi-argument action"]};

.qt.qetl.job.bounded.runtime.test_an_unknown_effect_is_rejected:{[t]
    .qunit.assertError[{.qetl.job.bounded.runtime.commit[0b;x;{1};()]};`send_email;"the set of suppressed effects is closed, so nothing bypasses the gate by naming a new effect"]};

/ EVERY durable effect is on the list - the three a window makes, and the
/ four that used to leak past it: the run ledger, the facts, the store's
/ finish (which reloads the HDB) and the reactions. Suppressing only some is
/ the dangerous partial: a dry run that still wrote etl_runs read as a run.
/ .
/ This only pins the list, so it fails when the list is edited and not when
/ a new effect skips it. What catches that is
/ test_every_worker_runs.q's test_a_dry_run_leaves_everything_durable_as_it_was.
.qt.qetl.job.bounded.runtime.test_dry_run_suppresses_every_durable_effect:{[t]
    .qunit.assertEquals[asc .qetl.job.bounded.runtime.suppressed_in_dry_run;
        asc `publish_rows`publish_coverage`write_checkpoint`record_run`record_facts`finish_store`notify_reactions`pin_config;
        "rows, coverage, checkpoint, run ledger, facts, store finish, reactions and the configuration pin are all withheld"]};

/ --- run modes ---------------------------------------------------

.qt.qetl.job.bounded.runtime.test_the_mode_is_run_unless_something_says_otherwise:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.mode[];`run;"no setting means a real run"]};

.qt.qetl.job.bounded.runtime.test_the_older_dry_run_flag_still_means_dry_run:{[t]
    setenv[`UQF_DRY_RUN;"true"];
    m:.qetl.job.bounded.runtime.mode[];
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[m;`dry_run;"UQF_DRY_RUN=true is the dry_run mode"]};

/ A typo in the flag that asks for a rehearsal must not publish (#2303): get_flag only notes an
/ unrecognised value and returns 0b, which used to make it a real run.
.qt.qetl.job.bounded.runtime.test_a_malformed_dry_run_flag_refuses_rather_than_running_for_real:{[t]
    setenv[`UQF_DRY_RUN;"tru"];
    r:@[{(1b;.qetl.job.bounded.runtime.mode[])};::;{(0b;x)}];
    d:@[{(1b;.qetl.job.bounded.runtime.is_dry_run[])};::;{(0b;x)}];
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[r;(0b;"mode: dry_run is tru, not a boolean - use one of 1, true, yes, on, 0, false, no, off");"the mode is refused, naming the value and the spellings"];
    .qunit.assertEquals[first d;0b;"and so is every gated effect: is_dry_run throws rather than answering run"]};

.qt.qetl.job.bounded.runtime.test_every_documented_dry_run_spelling_keeps_its_meaning:{[t]
    on:{[v] setenv[`UQF_DRY_RUN;v]; .qetl.job.bounded.runtime.mode[]} each (enlist "1";"true";"YES";"on");
    off:{[v] setenv[`UQF_DRY_RUN;v]; .qetl.job.bounded.runtime.mode[]} each (enlist "0";"false";"No";"off";"");
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[on;4#`dry_run;"each truthy spelling is a dry run, case-insensitively"];
    .qunit.assertEquals[off;5#`run;"each falsy spelling, and none at all, is a real run"]};

.qt.qetl.job.bounded.runtime.test_the_mode_setting_names_any_of_the_four:{[t]
    seen:{[m] .qetl.cfg.set_override[`mode;m]; .qetl.job.bounded.runtime.mode[]} each ("validate";"plan";"DRY_RUN";"run");
    .qunit.assertEquals[seen;`validate`plan`dry_run`run;"each mode reads back, case-insensitively"]};

/ The split uqs reads as q_facts.READ_ONLY_RUN_MODES and attached_backfill.q refuses (#1867).
.qt.qetl.job.bounded.runtime.test_the_read_only_modes_are_modes_that_never_reach_the_window_loop:{[t]
    ro:.qetl.job.bounded.runtime.read_only_modes;
    .qunit.assertEquals[ro except .qetl.job.bounded.runtime.modes;`symbol$();"every read-only mode is one of the modes"];
    .qunit.assertTrue[(count .qetl.job.bounded.runtime.modes)>count ro;"at least one mode executes"];
    .qunit.assertEquals[.qetl.job.bounded.runtime.modes except ro;`dry_run`run;"the executing modes are the two that open the source"]};

/ How getdata reads a worker's dataset (#1869): a plant table as the plant says,
/ whatever the worker's output omits; any other by its output.
.qt.qetl.job.bounded.runtime.test_a_dataset_that_is_a_plant_table_is_read_as_the_plant_says:{[t]
    .qunit.assertEquals[.qetl.job.bounded.read_time_column `duckdb_deals;`time;"its output has only deal_time; the HDB writer stamps time, and the plant is read by it"];
    .qunit.assertEquals[.qetl.job.bounded.read_instrument_column `order_quality;`book;"the plant's declared exception"]};

.qt.qetl.job.bounded.runtime.test_a_dataset_that_is_not_a_plant_table_is_read_by_its_output:{[t]
    / imported_trades, not demo_deals: demo_deals is a plant table since #1851.
    .qunit.assertEquals[`imported_trades in .qetl.plant.names[];0b;"imported_trades has no plant table"];
    .qunit.assertEquals[.qetl.job.bounded.read_time_column `imported_trades;`time;"stamped by the HDB writer"];
    .qunit.assertEquals[.qetl.job.bounded.read_instrument_column `imported_trades;`sym;"its output carries sym"]};

.qt.qetl.job.bounded.runtime.test_an_unknown_mode_is_refused_by_name:{[t]
    .qetl.cfg.set_override[`mode;"rehearse"];
    .qunit.assertThrows[{.qetl.job.bounded.runtime.mode[]};::;"mode: rehearse is not one of*";"a typo fails rather than running for real"]};

/ One of the two is a mistake, and guessing which either writes when someone
/ asked not to or does not write when they asked to.
.qt.qetl.job.bounded.runtime.test_run_together_with_the_dry_run_flag_is_refused:{[t]
    .qetl.cfg.set_override[`mode;"run"];
    setenv[`UQF_DRY_RUN;"true"];
    r:@[{.qetl.job.bounded.runtime.mode[]};::;{x}];
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[r;"mode: run, but dry_run is also set - unset one of them";"the contradiction is named"]};

.qt.qetl.job.bounded.runtime.test_only_a_real_run_is_allowed_an_effect:{[t]
    seen:{[m] .qetl.cfg.set_override[`mode;m]; .qetl.job.bounded.runtime.allows`record_run} each ("validate";"plan";"dry_run";"run");
    .qunit.assertEquals[seen;0001b;"validate, plan and dry_run make no durable effect"]};

.qt.qetl.job.bounded.runtime.test_an_effect_off_the_list_cannot_be_asked_about:{[t]
    .qunit.assertThrows[.qetl.job.bounded.runtime.allows;`send_email;"allows: send_email is not one of*";"a new effect has to be added to the list, not bypass it"]};

.qt.qetl.job.bounded.runtime.test_a_dry_run_publishes_no_coverage_at_all:{[t]
    setenv[`UQF_DRY_RUN;"true"];
    r:.qetl.job.bounded.runtime.finish_window[`w;`markouts;`;
        `source_version`range_from`range_to!(`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]);
        .qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2];{1000}];
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[(r`dry_run;r`rows_published;count value `etl_coverage);(1b;0;0);"a diagnostic run leaves the ledger untouched"]};

.qt.qetl.job.bounded.runtime.test_a_dry_run_writes_no_checkpoint:{[t]
    .qetl.job.bounded.state.clear_checkpoint `dryworker;
    setenv[`UQF_DRY_RUN;"true"];
    .qetl.job.bounded.runtime.finish_window[`dryworker;`markouts;`;
        `source_version`range_from`range_to!(`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]);
        .qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2];{5}];
    setenv[`UQF_DRY_RUN;""];
    .qunit.assertEquals[
        .qetl.job.bounded.state.load_checkpoint[`dryworker;`source_version`range_from`range_to!(`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2])];
        0Np;
        "no resumable state survives a diagnostic run"]};

.qt.qetl.job.bounded.runtime.test_a_real_run_publishes_all_three:{[t]
    .qetl.job.bounded.state.clear_checkpoint `realworker;
    spec:`source_version`range_from`range_to!(`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]);
    r:.qetl.job.bounded.runtime.finish_window[`realworker;`markouts;`;spec;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2];{7}];
    .qunit.assertEquals[
        (r`rows_published;count value `etl_coverage;.qetl.job.bounded.state.load_checkpoint[`realworker;spec]);
        (7;1;.qt.qetl.job.bounded.runtime.d[2]);
        "rows, one coverage row, and a cursor at the window's end"]};

/ #3150: a checkpoint that failed after coverage was staged failed the window,
/ and the run said a re-run would retry it - but the window was covered, so
/ the re-run was idle. The window is complete; the failed checkpoint is noted.
.qt.qetl.job.bounded.runtime.test_a_failed_checkpoint_after_coverage_does_not_fail_the_window:{[t]
    spec:`source_version`range_from`range_to!(`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]);
    saved:.qetl.job.bounded.state.save_checkpoint;
    .qetl.job.bounded.state.save_checkpoint:{[w;s;c] '"No space left on device"};
    r:@[.qetl.job.bounded.runtime.finish_window .;
        (`ckptworker;`markouts;`;spec;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2];{7});
        {[e] e}];
    .qetl.job.bounded.state.save_checkpoint:saved;
    .qunit.assertEquals[99h;type r;"finish_window returns, it does not throw"];
    .qunit.assertEquals[(r`rows_published;first r`covered;r`checkpointed);(7;`done;(`failed;`write_checkpoint;"No space left on device"));
        "rows and coverage done, and the checkpoint reported as not written"]};

/ --- coverage skipping -------------------------------------------

.qt.qetl.job.bounded.runtime.test_an_uncovered_window_needs_fetching:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.needs_fetch[`markouts;`;`v1;.z.p;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]];1b;"nothing published means there is work to do"]};

.qt.qetl.job.bounded.runtime.test_a_covered_window_is_skipped:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2];10];
    .qunit.assertEquals[.qetl.job.bounded.runtime.needs_fetch[`markouts;`;`v1;.z.p;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]];0b;"a retry does not re-fetch a published window"]};

/ No merging across versions, in the direction that matters: a version bump exists precisely to
/ force re-extraction, so v1 coverage must not suppress a v2 fetch.
.qt.qetl.job.bounded.runtime.test_coverage_at_one_version_does_not_skip_another:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2];10];
    .qunit.assertEquals[.qetl.job.bounded.runtime.needs_fetch[`markouts;`;`v2;.z.p;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]];1b;"a source_version bump forces the re-fetch it exists to force"]};

/ A retry after a partial run should redo only what is missing, not the
/ whole range.
.qt.qetl.job.bounded.runtime.test_a_partial_run_leaves_only_the_gap_to_redo:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2];10];
    gap:.qetl.job.bounded.runtime.remaining[`markouts;`;`v1;.z.p;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[4]];
    .qunit.assertEquals[(count gap;first gap`range_from);(1;.qt.qetl.job.bounded.runtime.d[2]);"the retry resumes at the boundary, not at the start"]};

/ --- dependencies ------------------------------------------------

.qt.qetl.job.bounded.runtime.test_a_worker_with_no_declared_dependencies_starts:{[t]
    .qunit.assertEquals[.qetl.job.bounded.runtime.require_dependencies[`plain];`plain;"declaring nothing requires nothing"]};

.qt.qetl.job.bounded.runtime.test_a_satisfied_dependency_starts:{[t]
    .qetl.job.bounded.runtime.declare_dependencies[`w;`tickerplant`hdb];
    .qetl.job.bounded.runtime.connected_override:`tickerplant`hdb`rdb;
    .qunit.assertEquals[.qetl.job.bounded.runtime.require_dependencies[`w];`w;"every declared connection resolves"]};

/ At init, not at first use: a worker that runs for twenty minutes before
/ discovering the hdb was never reachable has already published a partial
/ window.
.qt.qetl.job.bounded.runtime.test_a_missing_dependency_refuses_to_start:{[t]
    .qetl.job.bounded.runtime.declare_dependencies[`w;`tickerplant`hdb];
    .qetl.job.bounded.runtime.connected_override:enlist `tickerplant;
    .qunit.assertError[{.qetl.job.bounded.runtime.require_dependencies[x]};`w;"an unavailable dependency fails initialisation rather than a later window"]};

.qt.qetl.job.bounded.runtime.test_every_missing_dependency_is_named_at_once:{[t]
    .qetl.job.bounded.runtime.declare_dependencies[`w;`tickerplant`hdb`rdb];
    .qetl.job.bounded.runtime.connected_override:enlist `tickerplant;
    err:@[{.qetl.job.bounded.runtime.require_dependencies[x]; ""};`w;{x}];
    / `like`, not `in`: `in` on two strings compares per-character and would
    / pass for any message containing the letters h, d and b anywhere.
    .qunit.assertEquals[all err like/: ("*hdb*";"*rdb*");1b;"both missing dependencies are reported, not just the first"]};

/ One process type, as an atom, is a one-element list (#2402). Stored bare, it
/ made the registry a symbol vector: the worker itself, a worker that declared
/ nothing and every later declaration then threw 'type.
.qt.qetl.job.bounded.runtime.test_a_single_dependency_given_as_an_atom_is_a_list_of_one:{[t]
    .qetl.job.bounded.runtime.declare_dependencies[`w;`hdb];
    .qetl.job.bounded.runtime.connected_override:enlist `hdb;
    .qunit.assertEquals[.qetl.job.bounded.runtime.require_dependencies[`w];`w;"the one dependency resolves"];
    .qunit.assertEquals[.qetl.job.bounded.runtime.require_dependencies[`plain];`plain;"declaring nothing still requires nothing"];
    .qunit.assertEquals[.qetl.job.bounded.runtime.declare_dependencies[`x;`tickerplant`hdb];`tickerplant`hdb;"and a later worker can declare two"];
    .qunit.assertThrows[.qetl.job.bounded.runtime.declare_dependencies[`y;];"hdb";
        "declare_dependencies: y's process types must be a symbol or a symbol list, got type 10";"a string is not a process type"]};

/ Distinct from needs_fetch: that asks about this worker's OUTPUT, this asks
/ about its INPUT. Computing markouts over a range whose trades are missing
/ would record coverage asserting the work was done.
.qt.qetl.job.bounded.runtime.test_an_unpublished_upstream_blocks_the_run:{[t]
    .qunit.assertError[{.qetl.job.bounded.runtime.require_upstream[`trades;`;`v1;.z.p;x 0;x 1]};(.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]);"a coverage precondition is checked before the run, not assumed"]};

.qt.qetl.job.bounded.runtime.test_a_published_upstream_admits_the_run:{[t]
    .qetl.coverage.stage_completion[`trades;`;`v1;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2];500];
    .qunit.assertEquals[.qetl.job.bounded.runtime.require_upstream[`trades;`;`v1;.z.p;.qt.qetl.job.bounded.runtime.d[1];.qt.qetl.job.bounded.runtime.d[2]];1b;"a fully published upstream lets the run proceed"]};

/ ---------------------------------------------------------------------------
/ Inherited delegators: every worker, not two of them
/ ---------------------------------------------------------------------------
/ `.qetl.job.bounded.define` STAMPS each worker namespace with a delegator per inherited
/ method - `.qpipe.job.x.fetch` is `{[from_ts;to_ts] .qetl.job.bounded.fetch[`x;from_ts;to_ts]}`
/ and so on. `fetch` is the one that matters: two same-typed timestamps, so a
/ swap is silent and would fetch a window nobody asked for.
/ .
/ Two workers carry a hand-written regression test for exactly that
/ (test_demo_deals_backfill.q, test_event_tape.q), and the other two carry
/ none - which is why eighteen `.qpipe.job` names sit in coverage_baseline.txt.
/ Writing that test twice more would cover those two and leave the fifth
/ worker, whenever it arrives, uncovered again.
/ .
/ So this asserts the PROPERTY instead. `.qetl.job.bounded.delegate` reads the parameter
/ names off `.qetl.job.bounded`'s own function and passes them through positionally, so
/ argument order cannot drift per worker - and that is a fact about the
/ stamping, checkable once for every worker that exists.

/ Each worker's stamped delegator parameter names.
/ .
/ NOT dropped: the delegator takes the shell's arguments MINUS `worker`, which
/ it supplies itself. `.qetl.job.bounded.fetch` is [worker;from_ts;to_ts] and
/ `.qpipe.job.x.fetch` is [from_ts;to_ts], so it is the SHELL side that loses its
/ first name in the comparison below.
.qt.qetl.job.bounded.runtime.delegator_args:{[worker;nm]
    .qt.qetl.job.bounded.runtime.drop_niladic (value value ` sv (.qetl.job.bounded.worker_root,worker),nm)[1]}

/ q spells "takes no arguments" two ways, and both appear here: a lambda
/ written `{[] ...}` parses to `enlist `` (one empty-symbol parameter), while
/ dropping `worker` off a one-argument shell function leaves `symbol$()`.
/ They mean the same thing, so the comparison normalises rather than treating
/ `.qpipe.job.x.run` as a mismatch against `.qetl.job.bounded.run`.
.qt.qetl.job.bounded.runtime.drop_niladic:{[args] $[args~enlist `; `symbol$(); args]}

.qt.qetl.job.bounded.runtime.test_every_worker_inherits_every_method:{[t]
    workers:.qt.support.etl_declaration_names["src/etl/workers"];
    pairs:raze {[w] {[w;nm] (w;nm)}[w] each .qetl.job.bounded.inherited_methods} each workers;
    missing:pairs where not {[p] p[1] in .qetl.job.bounded.state.ns_names .qetl.job.bounded.namespace p 0} each pairs;
    .qunit.assertEquals[count missing;0;
        "every declared worker has every inherited method stamped onto it"]};

.qt.qetl.job.bounded.runtime.test_every_workers_delegator_takes_the_shells_own_arguments:{[t]
    / The anti-swap property, for all four workers and every method at once.
    / A delegator built with its arguments reordered - or with a name the
    / shell does not use - fails here rather than in whichever worker nobody
    / wrote a regression test for.
    workers:.qt.support.etl_declaration_names["src/etl/workers"];
    pairs:raze {[w] {[w;nm] (w;nm)}[w] each .qetl.job.bounded.inherited_methods} each workers;
    wrong:pairs where not {[p]
        (1_(value value ` sv `.qetl.job.bounded,p 1)[1])~.qt.qetl.job.bounded.runtime.delegator_args[p 0;p 1]} each pairs;
    .qunit.assertEquals[count wrong;0;
        "each stamped delegator takes .qetl.job.bounded's own parameter names, in .qetl.job.bounded's own order"]};

.qt.qetl.job.bounded.runtime.test_fetch_is_the_method_this_protects:{[t]
    / Executable documentation: fetch is the only inherited method with two
    / same-typed arguments, which is what makes a swap silent rather than a
    / type error. If another such method is added, this test says so.
    two_same:.qetl.job.bounded.inherited_methods where {[nm]
        args:1_(value value ` sv `.qetl.job.bounded,nm)[1];
        2=count args} each .qetl.job.bounded.inherited_methods;
    .qunit.assertEquals[two_same;enlist `fetch;
        "fetch is the two-argument method; a new one needs the same scrutiny"]};

.qt.qetl.job.bounded.runtime.test_every_workers_spec_reads_its_own_state:{[t]
    / CALLS each delegator rather than only reading its parse tree, which is
    / what the three tests above do. Both matter and they are not the same
    / check: a stamped delegator with correct parameter names can still be
    / wired to the wrong worker, and `spec` is the one inherited method that
    / is safe to call on every worker unconditionally - it reads state and
    / writes none.
    / .
    / It is also what takes these names OUT of coverage_baseline.txt: a
    / structural test proves the shape without ever entering the function,
    / so the coverage lane rightly still called them uncovered.
    workers:.qt.support.etl_declaration_names["src/etl/workers"];
    shapes:{[w] asc key (` sv (.qetl.job.bounded.worker_root,w),`spec)[]} each workers;
    want:count[workers]#enlist asc `source_version`range_from`range_to;
    .qunit.assertEquals[shapes;want;
        "every worker's spec returns its own three state keys"]};

.qt.qetl.job.bounded.runtime.test_the_dependency_check_is_on_the_ipc_channel:{[t]
    .qetl.job.bounded.runtime.declare_dependencies[`w;`tickerplant`hdb];
    .qetl.job.bounded.runtime.connected_override:`tickerplant`hdb`rdb;
    lines:.qt.support.captured_log[0b;{.qetl.log.debug[1b]; .qetl.job.bounded.runtime.require_dependencies[`w]; .qetl.log.debug[0b]}];
    .qunit.assertEquals[(lines[;1];lines[;2]);(enlist `ipc;enlist "dependencies");"which connections it needs is an ipc line"]};

/ --- the policy is bounded (#3152) ---------------------------------------

.qt.qetl.job.bounded.runtime.test_an_infinite_retry_setting_is_refused:{[t]
    .qetl.cfg.set_layers[()!();()!();`retry_max_attempts`retry_max_delay_ms!("0W";"0W")];
    / PeachQ reads "0W" as null (not an integer), KDB-X as 0W (not finite): refused either way
    e:@[.qetl.job.bounded.runtime.require_valid_config;::;{[e] ssr[e;"not an integer";"not a finite integer"]}];
    .qunit.assertEquals[e;
        "worker config invalid (2 problem(s)): setting retry_max_delay_ms (from the default layer) is not a finite integer: 0W; setting retry_max_attempts (from the default layer) is not a finite integer: 0W";
        "0W used to mean retry forever with no cap on the wait"]};

.qt.qetl.job.bounded.runtime.test_a_policy_past_its_ceiling_is_refused:{[t]
    .qetl.cfg.set_layers[()!();()!();(enlist `retry_max_attempts)!enlist "101"];
    .qunit.assertThrows[.qetl.job.bounded.runtime.policy;::;"retry: retry_max_attempts (from the default layer) must be at most 100, not 101";"too many attempts"];
    .qetl.cfg.set_layers[()!();()!();(enlist `retry_max_delay_ms)!enlist "600001"];
    .qunit.assertThrows[.qetl.job.bounded.runtime.policy;::;"retry: retry_max_delay_ms (from the default layer) must be at most 600000, not 600001";"too long a wait"];
    .qetl.cfg.set_layers[()!();()!();`retry_max_attempts`retry_max_delay_ms!("100";"600000")];
    .qunit.assertEquals[.qetl.job.bounded.runtime.policy[]`max_attempts`max_delay_ms;100 600000j;"the ceiling itself is allowed"]};

/ The raw delay of a late attempt is past the range of a long; it is capped before the cast.
.qt.qetl.job.bounded.runtime.test_a_late_attempts_backoff_is_still_the_cap:{[t]
    pol:`max_attempts`base_delay_ms`max_delay_ms!(100j;250j;600000j);
    .qunit.assertEquals[.qetl.job.bounded.runtime.backoff_ms[pol] each 40 70 100;3#600000j;"the cap, not an overflow"]};

/ --- #3259 ----------------------------------------------------------------

/ A lost ODBC link, a host that does not resolve and a TLS stream cut short carried no
/ transport word - or a data one, "(null)", "invalid" - and were never retried.
.qt.qetl.job.bounded.runtime.test_transport_failures_worded_without_a_transport_word_retry:{[t]
    e:("[unixODBC][MySQL][ODBC 8.0 Driver]Communication link failure";"08S01 Communication link failure";
       "hop. OS reports: nodename nor servname provided, or not known";
       "could not translate host name \"db\" to address: Temporary failure in name resolution";
       "Connection timed out (invalid socket)";"SSL SYSCALL error: EOF detected";"server closed the connection unexpectedly (null)");
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify each e;(count e)#`transport;"each is a transport failure"];
    .qunit.assertEquals[.qetl.job.bounded.runtime.classify "schema mismatch on connection to rdb";`data;"a data failure that names a connection is still data"]};

/ An empty -on_conflict died on a bare 'type, an empty -mode said the value must be a string.
.qt.qetl.job.bounded.runtime.test_a_run_flag_with_no_value_or_several_is_refused_by_name:{[t]
    .qunit.assertThrows[.qetl.job.bounded.runtime.use_on_conflict["demo";];.Q.opt enlist "-on_conflict";"demo: -on_conflict is given with no value";"no strategy"];
    .qunit.assertThrows[.qetl.job.bounded.runtime.use_mode["demo";];.Q.opt enlist "-mode";"demo: -mode is given with no value";"no mode"];
    .qunit.assertThrows[.qetl.job.bounded.runtime.use_mode["demo";];.Q.opt ("-mode";"dry_run";"run");"demo: -mode takes one word, not 2 (dry_run run)*";"two modes"]};

/ The ceiling's refusal named UQF_RETRY_MAX_ATTEMPTS for a value set in the overrides.
.qt.qetl.job.bounded.runtime.test_a_policy_refusal_names_the_layer_that_set_it:{[t]
    .qetl.cfg.set_layers[(enlist `retry_max_attempts)!enlist "101";()!();()!()];
    .qunit.assertThrows[.qetl.job.bounded.runtime.policy;::;"retry: retry_max_attempts (from the overrides layer) must be at most 100, not 101";"not the variable, which is unset"]};
