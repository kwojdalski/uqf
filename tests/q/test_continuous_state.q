// test_continuous_state.q - tests for src/etl/core/continuous_state.q
// (.qetl.job.continuous), the continuous-worker pattern.
//
// The sentence these tests exist to hold: "do not publish a
// resume-completion claim merely because a continuous cursor advanced."
// A continuous cursor means "I have seen up to here", not "everything up to
// here is complete" - so several tests below assert the ABSENCE of a
// coverage claim, which is the only way to test that distinction.
//
// Load src/etl/core/status.q, src/etl/core/backfill_state.q,
// src/etl/core/materialisation.q, src/etl/core/continuous_state.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


.qt.qetl.job.continuous.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

.qt.qetl.job.continuous.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qetl.job.continuous.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.job.continuous.clear_cursor `tailer;
    }

/ A cursor saved, and saved again, into a status directory that does not
/ exist yet and whose path is several shell words (#2324): save_cursor's
/ `mkdir -p` and the rename behind it each split it, unquoted.
.qt.qetl.job.continuous.test_a_cursor_round_trips_under_a_path_of_several_shell_words:{[t]
    root:"build/test-status/odd cursor";
    system"rm -rf ",.qetl.job.bounded.state.shell_word root;
    setenv[`UQF_STATUS_DIR;root,"/state with spaces;$HOME"];
    r:@[{.qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[1]];
        .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[2]];
        c:.qetl.job.continuous.load_cursor `tailer;
        .qetl.job.continuous.clear_cursor `tailer;
        c};::;{[e] e}];
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"rm -rf ",.qetl.job.bounded.state.shell_word root;
    .qunit.assertEquals[r;.qt.qetl.job.continuous.d[2];"the cursor written last is the one read back"]};

/ --- a crash mid-write (#633) --------------------------------------

/ What 0: onto the cursor file used to leave after a kill mid-write: half a
/ line, which load_cursor read as 0Np - "never ran" - so a polling feed
/ restarted from its own beginning and republished everything.
.qt.qetl.job.continuous.truncate:{[path] system"printf '{\"cursor\":\"2026-09' > ",path}

.qt.qetl.job.continuous.test_a_truncated_cursor_falls_back_to_the_previous_one:{[t]
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[1]];
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[2]];
    .qt.qetl.job.continuous.truncate[.qetl.job.continuous.cursor_path `tailer];
    .qunit.assertEquals[.qetl.job.continuous.load_cursor `tailer;.qt.qetl.job.continuous.d[1];
        "the generation before it: one page fetched again, never everything"]};

.qt.qetl.job.continuous.test_an_unreadable_cursor_with_nothing_before_it_is_refused:{[t]
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[1]];
    .qt.qetl.job.continuous.truncate[.qetl.job.continuous.cursor_path `tailer];
    .qunit.assertThrows[.qetl.job.continuous.load_cursor;`tailer;"*and so is its .bak*";
        "refused, never a null a feed would read as its first run"]};

/ #2314: valid JSON with a bad value was accepted as the primary, so the .bak
/ was never tried - an invalid timestamp read as 0Np, a first start, and a
/ missing field threw.
.qt.qetl.job.continuous.test_a_cursor_that_is_not_a_timestamp_falls_back_to_the_previous_one:{[t]
    p:.qetl.job.continuous.cursor_path `tailer;
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[1]];
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[2]];
    (hsym `$p) 0: enlist "{\"cursor\":\"not-a-time\"}";
    .qunit.assertEquals[.qetl.job.continuous.load_cursor `tailer;.qt.qetl.job.continuous.d[1];
        "an invalid timestamp is a bad file, not a first start"];
    (hsym `$p) 0: enlist "{\"saved_at\":\"2026-09-11T00:00:00.000000000\"}";
    .qunit.assertEquals[.qetl.job.continuous.load_cursor `tailer;.qt.qetl.job.continuous.d[1];
        "and so is one with no cursor field"]};

.qt.qetl.job.continuous.test_two_cursor_files_that_are_not_timestamps_are_refused:{[t]
    p:.qetl.job.continuous.cursor_path `tailer;
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[1]];
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[2]];
    {(hsym `$x) 0: enlist "{\"cursor\":\"not-a-time\"}"} each (p;p,".bak");
    e:.qunit.assertThrows[.qetl.job.continuous.load_cursor;`tailer;"*and so is its .bak*";
        "unreadable state, never a valid first start"];
    .qunit.assertTrue[e like "*is not a timestamp*";"and it says what is wrong with the file"]};

/ Clearing only the cursor file would leave its .bak behind, and a later
/ unreadable write would then fall back to the cursor from BEFORE the clear.
.qt.qetl.job.continuous.test_a_cleared_cursor_does_not_come_back_through_its_previous_generation:{[t]
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[1]];
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[2]];
    .qetl.job.continuous.clear_cursor `tailer;
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[5]];
    .qt.qetl.job.continuous.truncate[.qetl.job.continuous.cursor_path `tailer];
    .qunit.assertThrows[.qetl.job.continuous.load_cursor;`tailer;"load_cursor: *";
        "the cleared generation is gone, so there is nothing stale to resume from"]};

.qt.qetl.job.continuous.test_a_truncated_compound_cursor_falls_back_to_the_previous_one:{[t]
    .qetl.job.continuous.save_cursor_value[`tailer;`t`id!(1;`a)];
    .qetl.job.continuous.save_cursor_value[`tailer;`t`id!(2;`b)];
    system"printf 'garbage' > ",.qetl.job.continuous.cursor_value_path `tailer;
    .qunit.assertEquals[.qetl.job.continuous.load_cursor_value `tailer;`t`id!(1;`a);
        "a compound cursor gets the same protection as a timestamp one"]};

.qt.qetl.job.continuous.test_an_unreadable_compound_cursor_with_nothing_before_it_is_refused:{[t]
    .qetl.job.continuous.save_cursor_value[`tailer;`t`id!(1;`a)];
    system"printf 'garbage' > ",.qetl.job.continuous.cursor_value_path `tailer;
    .qunit.assertThrows[.qetl.job.continuous.load_cursor_value;`tailer;"load_cursor_value: *";
        "refused, never the (::) a feed reads as its first run"]};

/ --- cursor state -------------------------------------------------

/ A first run has no cursor. Treating that as an error would make every
/ fresh deployment need manual seeding.
.qt.qetl.job.continuous.test_an_absent_cursor_is_null_not_an_error:{[t]
    .qunit.assertEquals[null .qetl.job.continuous.load_cursor `tailer;1b;"a worker that has never run has no cursor, which is not a failure"]};

.qt.qetl.job.continuous.test_a_saved_cursor_round_trips:{[t]
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[2]];
    .qunit.assertEquals[.qetl.job.continuous.load_cursor `tailer;.qt.qetl.job.continuous.d[2];"the cursor survives a save and load"]};

.qt.qetl.job.continuous.test_clearing_a_cursor_restarts_from_nothing:{[t]
    .qetl.job.continuous.save_cursor[`tailer;.qt.qetl.job.continuous.d[2]];
    .qetl.job.continuous.clear_cursor `tailer;
    .qunit.assertEquals[null .qetl.job.continuous.load_cursor `tailer;1b;"a cleared cursor is as if the worker had never run"]};

/ The filenames must differ, or a bounded resume could read a tailer's
/ cursor and skip history it never published.
.qt.qetl.job.continuous.test_a_continuous_cursor_is_not_a_bounded_checkpoint:{[t]
    .qunit.assertEquals[.qetl.job.continuous.cursor_path[`tailer]~.qetl.job.bounded.state.checkpoint_path[`tailer];0b;"the two kinds of state live in different files and can never be read for each other"]};
