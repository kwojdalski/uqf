// test_status.q - tests for .qetl.status, the status writer and its
// transition rules (src/etl/core/status.q).
//
// write_status had no direct q tests before this file - it was exercised only
// indirectly, through the shell's failure helper. That is how the transition gap survived:
// the states were validated and the transitions were not, so every illegal
// one wrote cleanly.
//
// Load src/etl/core/status.q, tests/lib/qunit.q and tests/lib/support.q
// before this file.


.qt.qetl.status.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

.qt.qetl.status.spec:{[] `source_version`range_from`range_to!(`v1;.qt.qetl.status.d[1];.qt.qetl.status.d[2])}
.qt.qetl.status.progress:{[] `cursor`rows_published`windows_completed!(.qt.qetl.status.d[2];10;1)}

.qt.qetl.status.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

/ Each test starts with no status file for its instance, so no test inherits
/ another's state - which for a state MACHINE is the whole ballgame.
.qt.qetl.status.setUp_fresh:{[]
    system"rm -f build/test-status/airflow_status_st1.txt";
    }

.qt.qetl.status.write:{[state;err] .qetl.status.write_status[`w;`st1;state;.qt.qetl.status.spec[];.qt.qetl.status.progress[];err]}

/ --- the writer's existing guarantees --------------------------------------

.qt.qetl.status.test_a_valid_status_writes:{[t]
    .qunit.assertEquals[0<count .qt.qetl.status.write[`starting;""];1b;"a first status writes and returns its path"]};

.qt.qetl.status.test_an_unknown_state_is_refused:{[t]
    .qunit.assertError[{.qt.qetl.status.write[x;""]};`bogus;"the state set is closed"]};

.qt.qetl.status.test_a_failed_state_must_carry_an_error:{[t]
    .qunit.assertError[{.qt.qetl.status.write[`failed;x]};"";"a failure with no message is not a diagnosis"]};

.qt.qetl.status.test_a_reversed_range_is_refused:{[t]
    bad:`source_version`range_from`range_to!(`v1;.qt.qetl.status.d[2];.qt.qetl.status.d[1]);
    .qunit.assertError[{.qetl.status.write_status[`w;`st1;`running;x;.qt.qetl.status.progress[];""]};bad;"a bad range can never reach the file"]};

.qt.qetl.status.test_a_null_source_version_is_refused:{[t]
    bad:`source_version`range_from`range_to!(`;.qt.qetl.status.d[1];.qt.qetl.status.d[2]);
    .qunit.assertError[{.qetl.status.write_status[`w;`st1;`running;x;.qt.qetl.status.progress[];""]};bad;"source_version is mandatory"]};

/ --- reading the previous state --------------------------------------------

.qt.qetl.status.test_no_file_means_no_previous_state:{[t]
    .qunit.assertEquals[null .qetl.status.previous_state `st1;1b;"a first write has nothing to transition from"]};

.qt.qetl.status.test_the_previous_state_is_read_back:{[t]
    .qt.qetl.status.write[`starting;""];
    .qunit.assertEquals[.qetl.status.previous_state `st1;`starting;"the writer can see what it last wrote, across a restart"]};

/ --- the transition rules -------------------------------------------

.qt.qetl.status.test_a_first_state_is_always_permitted:{[t]
    .qunit.assertEquals[.qetl.status.require_transition[`;`failed];1b;"a worker whose init failed before writing `starting must still be able to record it"]};

.qt.qetl.status.test_starting_may_begin_running:{[t]
    .qunit.assertEquals[.qetl.status.require_transition[`starting;`running];1b;"the ordinary path"]};

/ running -> running is the next window, not a stutter.
.qt.qetl.status.test_running_may_continue_running:{[t]
    .qunit.assertEquals[.qetl.status.require_transition[`running;`running];1b;"each window reports progress under the same state"]};

.qt.qetl.status.test_running_may_complete:{[t]
    .qunit.assertEquals[.qetl.status.require_transition[`running;`completed];1b;"a finished run is terminal"]};

/ The case this rule exists for. Either direction resurrects a terminal run,
/ and because the file is overwritten the previous state is GONE - so a
/ correctly recorded failure silently reads as healthy.
.qt.qetl.status.test_a_completed_run_may_not_go_back_to_running:{[t]
    .qunit.assertError[{.qetl.status.require_transition[`completed;x]};`running;"resurrecting a completed run hides whatever happens next"]};

.qt.qetl.status.test_a_failed_run_may_not_report_completed:{[t]
    .qunit.assertError[{.qetl.status.require_transition[`failed;x]};`completed;"a failure overwritten by success is the worst possible silent outcome"]};

.qt.qetl.status.test_an_idle_run_may_not_go_back_to_running:{[t]
    .qunit.assertError[{.qetl.status.require_transition[`idle;x]};`running;"idle is terminal for that run"]};

/ ...but beginning again IS legal. The rule is not "terminal is forever", it
/ is "you may begin a new run, but you may not slip from finished back to
/ in-progress without declaring it".
.qt.qetl.status.test_every_terminal_state_may_start_a_new_run:{[t]
    .qunit.assertEquals[
        .qetl.status.require_transition[;`starting] each `idle`completed`failed;
        111b;
        "a new run announces itself, and that is always allowed"]};

/ A failure must ALWAYS be recordable, from any state. The first version of
/ this rule refused `failed -> failed`, which made a second consecutive
/ failure throw INSIDE the shell's failure helper - the shell's own error path - masking
/ the original error with a complaint about state transitions. A rule that
/ exists to stop a failure being hidden must not itself hide one.
.qt.qetl.status.test_a_failure_is_recordable_from_any_state:{[t]
    .qunit.assertEquals[
        .qetl.status.require_transition[;`failed] each `starting`running`idle`completed`failed;
        11111b;
        "a failure is always recordable, including after another failure"]};

/ ...and through the real error path, not just the rule in isolation. This is
/ the check that found the bug above.
.qt.qetl.status.test_two_consecutive_failures_both_record:{[t]
    system"rm -f build/test-status/airflow_status_st1.txt";
    .qt.qetl.status.write[`failed;"first"];
    .qunit.assertEquals[0<count .qt.qetl.status.write[`failed;"second"];1b;"the shell can report a second failure without throwing in its own handler"]};

.qt.qetl.status.test_an_unknown_previous_state_is_refused:{[t]
    .qunit.assertThrows[{.qetl.status.require_transition[x;`running]};`nonsense;"*previous status is unknown*";"a state nobody defined cannot be reasoned about"]};

/ The error must say what the transition would have HIDDEN, not merely that
/ it was refused - the reader of this error is someone debugging a run that
/ looked fine.
.qt.qetl.status.test_the_refusal_explains_what_it_prevents:{[t]
    err:@[{.qetl.status.require_transition[`failed;x]; ""};`completed;{x}];
    .qunit.assertEquals[err like "*silently read as healthy*";1b;"the message names the consequence, not just the rule"]};

/ --- the writer enforces them ----------------------------------------------

.qt.qetl.status.test_the_writer_refuses_a_forbidden_transition:{[t]
    .qt.qetl.status.write[`completed;""];
    .qunit.assertError[{.qt.qetl.status.write[x;""]};`running;"the writer validates, so a caller cannot forget to"]};

.qt.qetl.status.test_the_writer_allows_a_new_run_after_completion:{[t]
    .qt.qetl.status.write[`completed;""];
    .qunit.assertEquals[0<count .qt.qetl.status.write[`starting;""];1b;"a new run after a completed one is the normal restart"]};

/ A refused write must leave the PREVIOUS status intact. Truncating it would
/ destroy the very record the rule exists to protect.
.qt.qetl.status.test_a_refused_write_leaves_the_recorded_status_alone:{[t]
    .qt.qetl.status.write[`failed;"the real error"];
    @[{.qt.qetl.status.write[x;""]};`completed;{x}];
    .qunit.assertEquals[.qetl.status.previous_state `st1;`failed;"the failure survives an attempt to overwrite it with success"]};

.qt.qetl.status.test_the_file_says_which_process_wrote_it:{[t]
    / A reader on this host whose pid is gone knows a `running file is
    / abandoned - the only way anything outside q can tell dead from slow.
    j:.j.k raze read0 hsym `$.qt.qetl.status.write[`starting;""];
    .qunit.assertEquals[(`long$j`pid;j`host;j`run_id);(`long$.z.i;string .z.h;"");
        "this process's pid and host; no run id before a run opens"]};

/ Two containers sharing a hostname and this directory number their pids apart:
/ the pid space is what tells a reader whose pid it is reading (#3194).
.qt.qetl.status.test_the_file_names_the_writers_pid_space:{[t]
    j:.j.k raze read0 hsym `$.qt.qetl.status.write[`starting;""];
    .qunit.assertTrue[`pid_space in key j;"the key is written, even where its value is empty"];
    .qunit.assertEquals[j`pid_space;.qetl.job.bounded.state.pid_space;"the boot id and pid namespace, or \"\" with no /proc"]};

/ A rehearsal's `completed published nothing: a reader waiting for the run must
/ be able to tell it from the run's own (#3194).
.qt.qetl.status.test_the_file_names_the_runs_mode:{[t]
    keep:.qetl.cfg.override_values;
    .qetl.cfg.set_override[`mode;"dry_run"];
    dry:.j.k raze read0 hsym `$.qt.qetl.status.write[`starting;""];
    .qetl.cfg.set_override[`mode;"run"];
    real:.j.k raze read0 hsym `$.qt.qetl.status.write[`running;""];
    .qetl.cfg.override_values:keep;
    .qunit.assertEquals[(dry`mode;real`mode);("dry_run";"run");"each run records the mode it ran in"]};

.qt.qetl.status.test_a_mode_the_config_refuses_is_recorded_as_none:{[t]
    keep:.qetl.cfg.override_values;
    .qetl.cfg.set_override[`mode;"rehearse"];
    j:.j.k raze read0 hsym `$.qt.qetl.status.write[`starting;""];
    .qetl.cfg.override_values:keep;
    .qunit.assertTrue[`mode in key j;"the key is written, even with no mode to give"];
    .qunit.assertEquals[j`mode;"";"no mode to give, so none - never a guessed run"]};

.qt.qetl.status.test_the_file_carries_the_open_runs_id:{[t]
    keep:.qetl.run.current_run;
    .qetl.run.current_run:id:first 1?0Ng;
    j:.j.k raze read0 hsym `$.qt.qetl.status.write[`starting;""];
    .qetl.run.current_run:keep;
    .qunit.assertEquals[j`run_id;string id;"a reader can name the execution it is looking at"]};

.qt.qetl.status.test_the_ordinary_lifecycle_writes_end_to_end:{[t]
    .qt.qetl.status.write[`starting;""];
    .qt.qetl.status.write[`running;""];
    .qt.qetl.status.write[`running;""];
    .qt.qetl.status.write[`completed;""];
    .qunit.assertEquals[.qetl.status.previous_state `st1;`completed;"start, two windows, finish"]};

/ --- a status directory that is several shell words (#2377) ----------------

/ Unquoted, `mkdir -p` split the directory and made stray ones, and `mv` got
/ four arguments and failed: only the .tmp reached disk and write_status threw.
.qt.qetl.status.test_the_status_file_is_written_under_a_path_of_several_shell_words:{[t]
    root:"build/test-status/odd2377";
    system"rm -rf ",.qetl.job.bounded.state.shell_word root;
    system"mkdir -p ",.qetl.job.bounded.state.shell_word root;
    dir:"st dir;$HOME 'q'";
    setenv[`UQF_STATUS_DIR;root,"/",dir];
    r:@[{.qt.qetl.status.write[`starting;""]; 1b};::;{[e] e}];
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    inside:@[{key hsym `$x};root,"/",dir;{[e] ()}];
    made:key hsym `$root;
    system"rm -rf ",.qetl.job.bounded.state.shell_word root;
    .qunit.assertEquals[r;1b;"the write returns"];
    .qunit.assertEquals[inside;enlist `airflow_status_st1.txt;"the final file, and no .tmp left behind"];
    .qunit.assertEquals[made;enlist `$dir;"and no other directory was created"]};

/ --- neither variable set (#2653) ------------------------------------------

/ The old fallback was TORQDATA,"/status" = "/status", the filesystem root.
.qt.qetl.status.test_status_dir_refuses_when_neither_variable_is_set:{[t]
    was_s:getenv`UQF_STATUS_DIR; was_t:getenv`TORQDATA;
    setenv[`UQF_STATUS_DIR;""]; setenv[`TORQDATA;""];
    r:@[.qetl.status.status_dir;::;{[e] e}];
    setenv[`UQF_STATUS_DIR;was_s]; setenv[`TORQDATA;was_t];
    .qunit.assertEquals[r like "status_dir: set UQF_STATUS_DIR*";1b;"a named refusal, not \"/status\""]};

.qt.qetl.status.test_status_dir_falls_back_to_torqdata_status:{[t]
    was_s:getenv`UQF_STATUS_DIR; was_t:getenv`TORQDATA;
    setenv[`UQF_STATUS_DIR;""]; setenv[`TORQDATA;"/x/data"];
    r:.qetl.status.status_dir[];
    setenv[`UQF_STATUS_DIR;was_s]; setenv[`TORQDATA;was_t];
    .qunit.assertEquals[r;"/x/data/status";"TORQDATA still locates the directory under a TorQ process"]};

/ #3196: a torn status file read as no previous state, so a recorded failure
/ could be followed by `running. It is `unreadable now: begin again or report
/ a failure, nothing that claims progress.
.qt.qetl.status.test_a_torn_status_file_is_unreadable_not_absent:{[t]
    .qt.qetl.status.write[`failed;"boom"];
    p:.qetl.status.file_path`st1;
    (hsym `$p) 0: enlist 20#first read0 hsym `$p;
    .qunit.assertEquals[.qetl.status.previous_state `st1;`unreadable;"a file holding no state is not a missing file"];
    .qunit.assertThrows[.qt.qetl.status.write[;""];`running;"require_transition: the previous status is unreadable, so running could hide a recorded failure*";"progress cannot follow an unreadable status"];
    .qunit.assertEquals[0<count .qt.qetl.status.write[`failed;"again"];1b;"a failure can still be reported"];
    (hsym `$p) 0: enlist "";
    .qunit.assertEquals[0<count .qt.qetl.status.write[`starting;""];1b;"and a new run can begin"]};

/ #3389 COREA3-13: a readable state this version does not know (a newer
/ release's after a rollback, a hand edit) refused every write, so the worker
/ could neither start nor record its failure. It is treated as unreadable.
.qt.qetl.status.test_an_unknown_previous_state_allows_a_new_run_or_a_failure:{[t]
    .qunit.assertEquals[.qetl.status.require_transition[`partial;`starting];1b;"a new run can begin"];
    .qunit.assertEquals[.qetl.status.require_transition[`partial;`failed];1b;"a failure can be recorded"];
    .qunit.assertThrows[.qetl.status.require_transition[`partial;];`running;
        "require_transition: the previous status is unknown (partial), so running could hide a recorded failure*";
        "progress still cannot follow a state it cannot judge"]};
