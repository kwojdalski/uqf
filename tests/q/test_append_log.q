// test_append_log.q - src/etl/core/append_log.q, and the two ledgers that append to it: the reactions ledger and
// etl_run_meta (#3567). A restart is a read from the files alone, so each test clears the in-memory copy first.

.qt.qetl.alog.p:"build/test-status/alog_eg"

.qt.qetl.alog.setUp_clean:{[]
    system"mkdir -p build/test-status";
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    @[{system"rm -f ",x,"*"};.qt.qetl.alog.p;{[e] (::)}];
    .qetl.reaction.reset_outcomes[];
    `.qetl.alog.max_tail set 256;
    }

.qt.qetl.alog.row:{[n] ([] a:enlist n; b:enlist `x)}

.qt.qetl.alog.test_append_then_scan_round_trips_each_record:{[t]
    .qetl.alog.append[.qt.qetl.alog.p;.qt.qetl.alog.row 1];
    .qetl.alog.append[.qt.qetl.alog.p;.qt.qetl.alog.row 2];
    s:.qetl.alog.scan .qt.qetl.alog.p;
    .qunit.assertEquals[s`records;(.qt.qetl.alog.row 1;.qt.qetl.alog.row 2);"both records, in order"];
    .qunit.assertEquals[s`torn;0b;"nothing follows the last one"]};

.qt.qetl.alog.test_a_torn_last_record_is_dropped_and_the_next_append_starts_clean:{[t]
    .qetl.alog.append[.qt.qetl.alog.p;.qt.qetl.alog.row 1];
    whole:read1 hsym `$.qt.qetl.alog.p;
    (hsym `$.qt.qetl.alog.p) 1: whole,-3_whole;
    s:.qetl.alog.scan .qt.qetl.alog.p;
    .qunit.assertEquals[(count s`records;s`torn);(1;1b);"the whole record is read, the partial one reported"];
    .qetl.alog.append[.qt.qetl.alog.p;.qt.qetl.alog.row 2];
    s:.qetl.alog.scan .qt.qetl.alog.p;
    .qunit.assertEquals[(s`records;s`torn);((.qt.qetl.alog.row 1;.qt.qetl.alog.row 2);0b);"the torn bytes were cut off before the append"]};

.qt.qetl.alog.test_new_rows_with_a_timestamp_matches_whole_rows_among_those_sharing_it:{[t]
    st:([] a:1 2 3; b:`x`y`z; at:2026.01.01D00:00 2026.01.01D00:01 2026.01.01D00:01);
    t1:([] a:2 9 4; b:`y`y`w; at:2026.01.01D00:01 2026.01.01D00:01 2026.01.01D00:05);
    .qunit.assertEquals[.qetl.alog.new_rows[st;t1];1_t1;"the row equal in every column is held, the same time with another value is not, a time the state lacks is not"];
    .qunit.assertEquals[.qetl.alog.new_rows[0#st;t1];t1;"an empty state holds nothing"]};

.qt.qetl.alog.test_new_rows_leaves_what_the_state_holds:{[t]
    .qunit.assertEquals[.qetl.alog.new_rows[([] a:1 2;b:`x`y);([] a:2 3;b:`y`z)];([] a:enlist 3;b:enlist `z);"only the row the state lacks"]};

/ --- the reactions ledger ------------------------------------------------------------------------------------

.qt.qetl.alog.outcome:{[nm;outcome;at] (`ds;`;`v1;nm;2026.09.11D00:00;2026.09.12D00:00;outcome;at;`)}

.qt.qetl.alog.test_an_outcome_is_appended_not_rewritten:{[t]
    .qetl.reaction.persist_outcome .qt.qetl.alog.outcome[`r;`failed;2026.09.11D01:00];
    .qunit.assertEquals[()~key hsym `$.qetl.reaction.outcomes_path[];1b;"the ledger file is not written"];
    .qunit.assertEquals[count .qetl.reaction.outcomes[];1;"yet the outcome is read"];
    .qetl.reaction.persist_outcome .qt.qetl.alog.outcome[`r;`ok;2026.09.11D02:00];
    o:.qetl.reaction.outcomes[];
    .qunit.assertEquals[exec outcome from o;enlist `ok;"an ok supersedes its window's earlier row, as before"]};

.qt.qetl.alog.test_the_tail_is_folded_into_the_ledger_at_max_tail:{[t]
    `.qetl.alog.max_tail set 3;
    {.qetl.reaction.persist_outcome .qt.qetl.alog.outcome[x;`failed;2026.09.11D01:00]} each `a`b`c;
    .qunit.assertEquals[count get hsym `$.qetl.reaction.outcomes_path[];3;"the ledger file holds all three"];
    .qunit.assertEquals[()~key hsym `$.qetl.reaction.outcomes_tail_path[];1b;"and the tail is gone"];
    .qunit.assertEquals[exec name from .qetl.reaction.outcomes[];`a`b`c;"a restart reads them from the file"]};

.qt.qetl.alog.test_a_fold_stopped_before_the_tail_was_cleared_reads_each_outcome_once:{[t]
    `.qetl.alog.max_tail set 3;
    {.qetl.reaction.persist_outcome .qt.qetl.alog.outcome[x;`failed;2026.09.11D01:00]} each `a`b;
    tail:read1 hsym `$.qetl.reaction.outcomes_tail_path[];
    .qetl.reaction.persist_outcome .qt.qetl.alog.outcome[`c;`failed;2026.09.11D01:00];
    (hsym `$.qetl.reaction.outcomes_tail_path[]) 1: tail;
    .qunit.assertEquals[exec name from .qetl.reaction.outcomes[];`a`b`c;"the tail's rows are in the ledger already: read once"]};

/ The fold removed a failure a later ok superseded; re-reading the uncleared tail added it back as "not yet folded".
.qt.qetl.alog.test_a_fold_stopped_before_the_clear_does_not_resurrect_a_superseded_failure:{[t]
    `.qetl.alog.max_tail set 3;
    .qetl.reaction.persist_outcome .qt.qetl.alog.outcome[`a;`failed;2026.09.11D01:00];
    .qetl.reaction.persist_outcome .qt.qetl.alog.outcome[`a;`ok;2026.09.11D02:00];
    tail:read1 hsym `$tp:.qetl.reaction.outcomes_tail_path[];
    .qetl.reaction.persist_outcome b:.qt.qetl.alog.outcome[`b;`failed;2026.09.11D01:00];
    (hsym `$tp) 1: tail;
    .qetl.alog.append[tp;enlist cols[.qetl.reaction.empty_outcomes[]]!b];
    .qunit.assertEquals[asc exec name!outcome from .qetl.reaction.outcomes[];`b`a!`failed`ok;"a's failure stays superseded"]};

.qt.qetl.alog.test_a_torn_outcome_is_dropped_and_the_ledger_is_intact:{[t]
    .qetl.reaction.persist_outcome .qt.qetl.alog.outcome[`a;`failed;2026.09.11D01:00];
    tp:.qetl.reaction.outcomes_tail_path[];
    b:read1 hsym `$tp;
    (hsym `$tp) 1: b,-4_b;
    .qunit.assertEquals[exec name from .qetl.reaction.outcomes[];enlist `a;"the whole record stands, the partial one is dropped"]};

/ --- etl_run_meta --------------------------------------------------------------------------------------------

.qt.qetl.alog.fresh_meta:{[]
    .qetl.run.release[];
    ![`.;();0b;`etl_runs`etl_run_meta];
    @[{system"rm -f ",x};.qetl.run.table_path `etl_runs;{[e] (::)}];
    @[{system"rm -f ",x};.qetl.run.table_path `etl_run_meta;{[e] (::)}];
    @[{system"rm -f ",x};.qetl.run.meta_tail_path[];{[e] (::)}];
    .qetl.run.init_runs[]; .qetl.run.init_meta[]}

.qt.qetl.alog.test_run_facts_are_appended_and_a_restart_reads_base_and_tail:{[t]
    .qt.qetl.alog.fresh_meta[];
    `.qetl.alog.max_tail set 2;
    .qetl.run.begin[`alog_worker;()!()];
    f:{[k] .qetl.run.record[`ds;2026.09.11D00:00;2026.09.12D00:00;(enlist k)!enlist 1]};
    f `one;
    .qunit.assertEquals[()~key hsym `$.qetl.run.table_path `etl_run_meta;1b;"one fact: only the tail is written"];
    f `two;
    .qunit.assertEquals[()~key hsym `$.qetl.run.table_path `etl_run_meta;0b;"the second record folds the tail into the file"];
    f `three;
    ![`.;();0b;enlist `etl_run_meta];
    .qetl.run.init_meta[];
    .qetl.run.reload[];
    .qunit.assertEquals[asc exec label from .qetl.run.meta_table[];`one`three`two;"base and tail, after a restart"];
    .qetl.run.release[]};

/ --- a read that a fold overtakes ------------------------------------------------------------------------------

/ Run f with the first tail scan preceded by `fold`, as a writer's fold lands between a reader's two reads: whichever of
/ the file and the tail a reader takes first, the fold then moves the tail's records into the file and clears the tail.
.qt.qetl.alog.fold_before_first_scan:{[fold;f]
    orig:.qetl.alog.scan;
    `.qt.qetl.alog.armed set 1b;
    `.qetl.alog.scan set {[fold;orig;p] if[.qt.qetl.alog.armed; `.qt.qetl.alog.armed set 0b; fold[::]]; orig p}[fold;orig];
    r:.[{(1b;x[::])};enlist f;{(0b;x)}];
    `.qetl.alog.scan set orig;
    $[first r; last r; 'last r]}

.qt.qetl.alog.test_an_outcomes_read_a_fold_overtakes_still_sees_every_outcome:{[t]
    {.qetl.reaction.persist_outcome .qt.qetl.alog.outcome[x;`failed;2026.09.11D01:00]} each `a`b`c;
    full:.qetl.reaction.outcomes[];
    fold:{[full;u] .qetl.job.bounded.state.durable_set[.qetl.reaction.outcomes_path[];full]; .qetl.alog.clear .qetl.reaction.outcomes_tail_path[]}[full];
    r:.qt.qetl.alog.fold_before_first_scan[fold;{[u] .qetl.reaction.outcomes[]}];
    .qunit.assertEquals[asc exec name from r;`a`b`c;"the fold moved the tail into the file between the reads; none is lost"]};

.qt.qetl.alog.test_a_run_reload_a_fold_overtakes_still_sees_every_fact:{[t]
    .qt.qetl.alog.fresh_meta[];
    `.qetl.alog.max_tail set 10;
    .qetl.run.begin[`alog_worker;()!()];
    f:{[k] .qetl.run.record[`ds;2026.09.11D00:00;2026.09.12D00:00;(enlist k)!enlist 1]};
    f each `one`two;
    full:.qetl.run.meta_table[];
    ![`.;();0b;enlist `etl_run_meta];
    .qetl.run.init_meta[];
    fold:{[full;u] .qetl.job.bounded.state.durable_set[.qetl.run.table_path `etl_run_meta;full]; .qetl.alog.clear .qetl.run.meta_tail_path[]}[full];
    .qt.qetl.alog.fold_before_first_scan[fold;{[u] .qetl.run.reload[]}];
    .qunit.assertEquals[asc exec label from .qetl.run.meta_table[];`one`two;"the fold moved the tail into the file between the reads; none is lost"];
    .qetl.run.release[]};
