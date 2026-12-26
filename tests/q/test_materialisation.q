// test_materialisation.q - tests for src/etl/core/materialisation.q (the append-only
// completeness ledger) and the checkpoint functions in
// src/etl/core/backfill_state.q. Load src/etl/core/status.q,
// src/etl/core/backfill_state.q, src/etl/core/materialisation.q, tests/lib/qunit.q
// and tests/lib/support.q before this file.


.qt.qetl.coverage.d:{[n] 2026.09.10D00:00:00.000000000+(n*1D)}

.qt.qetl.coverage.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    / a fresh ledger per run, so these tests never depend on each other's rows.
    / `value` is load-bearing: init_ledger returns the SYMBOL `etl_coverage,
    / so `0#init_ledger[]` is an empty SYMBOL VECTOR, not an empty table.
    / That went unnoticed because init_ledger re-creates the table on the
    / next call (an empty vector is not in `tables`), so every test healed
    / itself on first use - until require_schema called `meta` directly and
    / got a type error. Another silent-heal, in the test harness this time.
    .qt.support.reset_coverage_ledger[];
    }

// Clears the FILE as well as the table. Since the ledger is persisted,
// emptying the in-memory copy alone is not a reset - the next
// stage_completion reloads from disk first and resurrects the previous
// test's rows.
.qt.qetl.coverage.setUp_fresh_ledger:{[] .qt.support.reset_coverage_ledger[];}

/ --- interval validation ------------------------------------------

.qt.qetl.coverage.test_an_empty_interval_is_rejected:{[t]
    .qunit.assertError[{.qetl.coverage.require_interval[x;x]};.qt.qetl.coverage.d[1];"from=to covers nothing, so recording it would claim completeness for no data"]};

.qt.qetl.coverage.test_a_reversed_interval_is_rejected:{[t]
    .qunit.assertError[{.qetl.coverage.require_interval[x 0;x 1]};(.qt.qetl.coverage.d[2];.qt.qetl.coverage.d[1]);"a reversed interval is rejected at construction"]};

/ --- composition: the boundary rule -------------------------------

/ With half-open intervals [Mon;Tue) and [Tue;Wed) are contiguous, so they
/ compose. This is the case a naive implementation gets right by accident.
/ Each compose test compares the whole composed table with `~`: a count says
/ nothing about the bounds, so a compose that kept one row with the wrong
/ range_from passed every count check (#3318).
.qt.qetl.coverage.test_boundary_adjacent_intervals_compose:{[t]
    d:.qt.qetl.coverage.d;
    ivs:([] range_from:d 1 2; range_to:d 2 3);
    .qunit.assertEquals[.qetl.coverage.compose ivs;([] range_from:enlist d 1; range_to:enlist d 3);
        "[Mon,Tue) and [Tue,Wed) are contiguous and compose to [Mon,Wed)"]};

/ ...and this is the case it gets WRONG: merging across a real gap silently
/ reports a missing day as covered.
.qt.qetl.coverage.test_intervals_with_a_day_between_them_do_not_compose:{[t]
    d:.qt.qetl.coverage.d;
    ivs:([] range_from:d 1 3; range_to:d 2 4);
    .qunit.assertEquals[.qetl.coverage.compose ivs;ivs;"a real gap must not be merged away: both intervals, as they were"]};

.qt.qetl.coverage.test_overlapping_intervals_compose_to_the_outer_bound:{[t]
    d:.qt.qetl.coverage.d;
    ivs:([] range_from:d 1 2; range_to:d 3 4);
    .qunit.assertEquals[.qetl.coverage.compose ivs;([] range_from:enlist d 1; range_to:enlist d 4);
        "overlapping intervals compose to the outer bounds"]};

/ Out of order, [d2,d3) then [d1,d2) composed without the sort to [d2,d3): one
/ row, the count of the forward answer, with day 1's coverage lost (#3318).
.qt.qetl.coverage.test_composition_is_order_independent:{[t]
    d:.qt.qetl.coverage.d;
    fwd:([] range_from:d 1 2; range_to:d 2 3);
    rev:([] range_from:d 2 1; range_to:d 3 2);
    want:([] range_from:enlist d 1; range_to:enlist d 3);
    .qunit.assertEquals[.qetl.coverage.compose fwd;want;"forward input composes to [d1,d3)"];
    .qunit.assertEquals[.qetl.coverage.compose rev;want;"and so does the same input reversed"]};

/ --- recording ----------------------------------------------------

.qt.qetl.coverage.test_a_completed_window_is_recorded:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];1234];
    .qunit.assertEquals[count .qetl.coverage.intervals[`markouts;`;`v1;.z.p];1;"a staged window appears in the ledger"]};

/ The counter-intuitive requirement, and the one most likely to be
/ optimised away by someone who has not read this: an EMPTY window is still
/ recorded. It is positive evidence the range was examined and held nothing,
/ which is not the same as never having been attempted.
.qt.qetl.coverage.test_an_empty_window_is_still_recorded:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];0];
    .qunit.assertTrue[.qetl.coverage.is_covered[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];"a window that published nothing still counts as covered"]};

.qt.qetl.coverage.test_a_null_source_version_is_refused:{[t]
    .qunit.assertError[{.qetl.coverage.stage_completion[`markouts;`;`;x 0;x 1;5]};(.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]);"coverage under one source release says nothing about another"]};

.qt.qetl.coverage.test_staging_rejects_an_empty_range:{[t]
    .qunit.assertError[{.qetl.coverage.stage_completion[`markouts;`;`v1;x;x;5]};.qt.qetl.coverage.d[1];"a zero-width window cannot be recorded as coverage"]};

/ --- version isolation --------------------------------------

/ The rule: intervals from different versions are NEVER merged
/ to satisfy a dependency. A v1 window must not make a v2 range look covered.
.qt.qetl.coverage.test_coverage_does_not_leak_across_source_versions:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[5];100];
    .qunit.assertEquals[count .qetl.coverage.intervals[`markouts;`;`v2;.z.p];0;"a v1 window is invisible to a v2 query"];
    .qunit.assertTrue[not .qetl.coverage.is_covered[`markouts;`;`v2;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[5]];"v1 coverage must not satisfy a v2 dependency"]};

.qt.qetl.coverage.test_coverage_does_not_leak_across_datasets:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[5];100];
    .qunit.assertEquals[count .qetl.coverage.intervals[`deals;`;`v1;.z.p];0;"one dataset's coverage says nothing about another's"]};

/ --- gaps ----------------------------------------------------------------

.qt.qetl.coverage.test_an_empty_ledger_reports_the_whole_range_missing:{[t]
    got:.qetl.coverage.missing[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[3]];
    .qunit.assertEquals[count got;1;"nothing covered means one gap"];
    .qunit.assertEquals[first got`range_from;.qt.qetl.coverage.d[1];"the gap starts where the request did"]};

.qt.qetl.coverage.test_a_middle_gap_is_found:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];5];
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[4];.qt.qetl.coverage.d[5];5];
    got:.qetl.coverage.missing[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[5]];
    .qunit.assertEquals[count got;1;"one gap between the two windows"];
    .qunit.assertEquals[first got`range_from;.qt.qetl.coverage.d[2];"the gap starts where the first window ended"];
    .qunit.assertEquals[first got`range_to;.qt.qetl.coverage.d[4];"and ends where the second began"]};

.qt.qetl.coverage.test_coverage_wider_than_the_request_clips_to_it:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[10];5];
    .qunit.assertTrue[.qetl.coverage.is_covered[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[3];.qt.qetl.coverage.d[4]];"a wide window covers a narrow request"]};

.qt.qetl.coverage.test_coverage_outside_the_request_is_ignored:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[8];.qt.qetl.coverage.d[9];5];
    .qunit.assertTrue[not .qetl.coverage.is_covered[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];"an unrelated window does not cover the request"]};

.qt.qetl.coverage.test_require_covered_names_the_missing_ranges:{[t]
    msg:@[{.qetl.coverage.require_covered[`markouts;`;`v1;.z.p;x 0;x 1];""};(.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[3]);{x}];
    .qunit.assertTrue[msg like "*missing*";"a refusal names what is missing, so a caller can narrow its request"]};

.qt.qetl.coverage.test_require_covered_passes_when_complete:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[3];5];
    .qunit.assertTrue[.qetl.coverage.require_covered[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[3]];"a fully covered range is admitted"]};

/ --- private checkpoints ------------------------------------------

.qt.qetl.coverage.test_no_checkpoint_returns_null:{[t]
    .qetl.job.bounded.state.clear_checkpoint[`cp_absent];
    .qunit.assertTrue[null .qetl.job.bounded.state.load_checkpoint[`cp_absent;.qt.qetl.coverage.spec[]];"no checkpoint means start from the beginning"]};

.qt.qetl.coverage.spec:{[] `source_version`range_from`range_to!(`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2])}

.qt.qetl.coverage.test_a_matching_specification_resumes:{[t]
    .qetl.job.bounded.state.save_checkpoint[`cp_match;.qt.qetl.coverage.spec[];(.qt.qetl.coverage.d[1])+0D12];
    .qunit.assertEquals[.qetl.job.bounded.state.load_checkpoint[`cp_match;.qt.qetl.coverage.spec[]];(.qt.qetl.coverage.d[1])+0D12;"an identical run specification resumes from its cursor"]};

/ "Discard saved state when the current specification differs". A
/ cursor is only meaningful relative to the run that produced it: resuming a
/ [Sep1,Sep5) cursor into a [Sep1,Sep30) run would skip most of the range
/ while reporting progress.
.qt.qetl.coverage.test_a_widened_range_discards_the_checkpoint:{[t]
    .qetl.job.bounded.state.save_checkpoint[`cp_wide;.qt.qetl.coverage.spec[];(.qt.qetl.coverage.d[1])+0D12];
    wider:`source_version`range_from`range_to!(`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[9]);
    .qunit.assertTrue[null .qetl.job.bounded.state.load_checkpoint[`cp_wide;wider];"a different range is a different run"]};

.qt.qetl.coverage.test_a_new_source_version_discards_the_checkpoint:{[t]
    .qetl.job.bounded.state.save_checkpoint[`cp_ver;.qt.qetl.coverage.spec[];(.qt.qetl.coverage.d[1])+0D12];
    newver:`source_version`range_from`range_to!(`v2;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]);
    .qunit.assertTrue[null .qetl.job.bounded.state.load_checkpoint[`cp_ver;newver];"a new source release is a different run"]};

.qt.qetl.coverage.test_clearing_a_checkpoint_restarts_from_the_beginning:{[t]
    .qetl.job.bounded.state.save_checkpoint[`cp_clear;.qt.qetl.coverage.spec[];(.qt.qetl.coverage.d[1])+0D12];
    .qetl.job.bounded.state.clear_checkpoint[`cp_clear];
    .qunit.assertTrue[null .qetl.job.bounded.state.load_checkpoint[`cp_clear;.qt.qetl.coverage.spec[]];"a cleared checkpoint means start over"]};

/ A checkpoint is private: it is never evidence that a dataset is
/ complete. Completeness has exactly one channel, the etl_coverage ledger.
.qt.qetl.coverage.test_a_checkpoint_is_not_coverage:{[t]
    .qetl.job.bounded.state.save_checkpoint[`cp_private;.qt.qetl.coverage.spec[];.qt.qetl.coverage.d[2]];
    .qunit.assertTrue[not .qetl.coverage.is_covered[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];"a worker reaching the end of a range does not by itself make it covered"]};

/ --- the assumed schema, and refusing to trust a different one (#60) -----

/ These are not tests of the schema (which is unverified by definition) but of
/ the GUARD: that a differently-shaped ledger is refused loudly rather than
/ read silently. That is the whole mitigation available without canonical
/ access.

.qt.qetl.coverage.test_the_assumed_schema_is_accepted:{[t]
    .qt.support.reset_coverage_ledger[];
    .qunit.assertEquals[.qetl.coverage.require_schema[];1b;"the shape this file creates is the shape it assumes"]};

/ The dangerous case #60 was filed for. A partition key means every read here
/ aggregates across partitions, so a range covered in one partition and empty
/ in the others reads as COMPLETE - with no error, because every row found is
/ valid.
.qt.qetl.coverage.test_an_undeclared_column_is_refused_rather_than_ignored:{[t]
    / Every declared column PRESENT plus an extra `date`, so the refusal
    / exercises the extra-column path rather than the missing-column one.
    / After superseded_at was added, omitting it made these two tests pass
    / for the wrong reason - the message named the missing column, and the
    / `date` assertion below would have gone on matching a refusal about a
    / different column entirely.
    `etl_coverage set update date:`date$() from .qt.support.foreign_coverage_ledger[];
    r:@[{.qetl.coverage.require_schema[]; ""};::;{x}];
    / restore via the helper, which DELETES first - calling init_ledger here
    / would leave the wrong-shaped table in place for every later suite.
    .qt.support.reset_coverage_ledger[];
    / Asserts the offending COLUMN is named, not that the message contains a
    / particular English word. The first version matched "*partition*" - my
    / own prose - and failed the moment the wording improved, which is a
    / test coupled to phrasing rather than to behaviour. The column name is
    / what an operator actually needs.
    .qunit.assertEquals[r like "*date*";1b;"an unexpected column is refused, and the refusal names it"]};

/ --- the partition dimension (#185) ----------------------------------------

/ These are the tests the column exists for. Every one of them would pass
/ trivially before it was added - and each describes a way a backfill could
/ have reported a gap-ridden range as complete.

/ THE CENTRAL PROPERTY. Coverage of one partition must not satisfy a read of
/ another. Without it, the first worker to finish a window would tell every
/ other partition its work was already done.
.qt.qetl.coverage.test_coverage_of_one_partition_does_not_cover_another:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[
        .qetl.coverage.is_covered[`markouts;`USDJPY;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
        0b;
        "a range covered for EURUSD says nothing whatever about USDJPY"]};

.qt.qetl.coverage.test_a_partition_covers_its_own_range:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[
        .qetl.coverage.is_covered[`markouts;`EURUSD;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
        1b;
        "the partition that was filled reads as covered"]};

/ Two partitions each half-done must NOT compose into one covered range.
/ This is the failure mode in its purest form: the intervals are adjacent and
/ would merge perfectly if the partition were ignored, so an implementation
/ that dropped the filter would report both days complete for both symbols.
.qt.qetl.coverage.test_two_partitions_do_not_compose_into_one_range:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.stage_completion[`markouts;`USDJPY;`v1;.qt.qetl.coverage.d[2];.qt.qetl.coverage.d[3];10];
    .qunit.assertEquals[
        .qetl.coverage.is_covered[`markouts;`EURUSD;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[3]];
        0b;
        "EURUSD covers day one only - USDJPY's day two must not fill its gap"]};

.qt.qetl.coverage.test_the_gap_a_partition_reports_is_its_own:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.stage_completion[`markouts;`USDJPY;`v1;.qt.qetl.coverage.d[2];.qt.qetl.coverage.d[3];10];
    m:.qetl.coverage.missing[`markouts;`EURUSD;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[3]];
    .qunit.assertEquals[count m;1;"one gap"];
    .qunit.assertEquals[(first m)`range_from;.qt.qetl.coverage.d[2];"the gap starts where EURUSD's own coverage stopped"]};

/ --- the unpartitioned sentinel -------------------------------------------

/ ` means "this dataset has no partition dimension". It is a value like any
/ other, so the isolation has to hold in BOTH directions - that is what makes
/ adding the column safe for every dataset that does not use it.
.qt.qetl.coverage.test_an_unpartitioned_read_does_not_see_partitioned_rows:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[
        .qetl.coverage.is_covered[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
        0b;
        "coverage recorded for a symbol does not make the dataset-wide claim true"]};

.qt.qetl.coverage.test_a_partitioned_read_does_not_see_unpartitioned_rows:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[
        .qetl.coverage.is_covered[`markouts;`EURUSD;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
        0b;
        "a dataset-wide claim does not answer for one symbol either"]};

.qt.qetl.coverage.test_the_sentinel_is_a_partition_like_any_other:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[
        .qetl.coverage.is_covered[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
        1b;
        "a dataset with no partition dimension behaves exactly as it did before the column existed"]};

/ Unlike source_version, a null partition is LEGAL - it is the sentinel. This
/ pins that distinction, because "reject nulls" is the obvious thing to copy
/ from stage_completion's neighbouring guard and it would break every
/ unpartitioned dataset in the tree.
.qt.qetl.coverage.test_a_null_partition_is_the_sentinel_not_an_error:{[t]
    .qunit.assertEquals[
        0<.qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
        1b;
        "` is a legitimate value meaning no partition dimension, not a caller who forgot"]};

/ --- supersession is partition-scoped -------------------------------------

/ Restating EURUSD must not withdraw USDJPY. An unpartitioned supersede would
/ do exactly that, silently, leaving the other partitions reading as
/ uncovered until someone noticed and republished them.
.qt.qetl.coverage.test_superseding_one_partition_leaves_another_standing:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.stage_completion[`markouts;`USDJPY;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    n:.qetl.coverage.supersede[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qunit.assertEquals[n;1;"exactly one claim withdrawn, not both"];
    .qunit.assertEquals[
        .qetl.coverage.is_covered[`markouts;`USDJPY;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
        1b;
        "USDJPY's claim was never in question and still stands"]};

.qt.qetl.coverage.test_superseding_one_partition_withdraws_that_partition:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.supersede[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qunit.assertEquals[
        .qetl.coverage.is_covered[`markouts;`EURUSD;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
        0b;
        "the restated partition is no longer covered"]};

/ --- the audit reads are scoped too ---------------------------------------

.qt.qetl.coverage.test_history_is_one_partitions_claims:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.stage_completion[`markouts;`USDJPY;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[count .qetl.coverage.history[`markouts;`EURUSD;`v1];1;
        "history answers for the partition asked about, not the dataset"]};

.qt.qetl.coverage.test_contributing_runs_is_one_partitions_runs:{[t]
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.stage_completion[`markouts;`USDJPY;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[count .qetl.coverage.contributing_runs[`markouts;`EURUSD;`v1];1;
        "one partition, one contributing run - not the two that touched the dataset"]};

/ --- the schema itself ----------------------------------------------------

.qt.qetl.coverage.test_partition_is_part_of_the_declared_schema:{[t]
    .qunit.assertEquals[`partition in .qetl.coverage.schema;1b;
        "a column every read filters on must be declared, or require_schema would call a correct ledger foreign"]};

.qt.qetl.coverage.test_partition_follows_dataset_in_the_schema:{[t]
    / Order is not cosmetic: the ledger is a published table, and a reader
    / scanning it should meet the four key columns together before the
    / measures. dataset then partition then source_version is that key.
    .qunit.assertEquals[3#.qetl.coverage.schema;`dataset`partition`source_version;
        "the key columns lead, in the order the signatures take them"]};

/ --- attach: the guard that actually fires (#60) ---------------------------

/ require_schema existed, was tested, and was called from NO live path -
/ a guard that cannot fire protects nothing, and worse, its existence reads
/ as protection to anyone auditing the code. attach is the call site, and
/ these tests are about WHEN it bites rather than what it checks.

.qt.qetl.coverage.test_attaching_to_an_absent_ledger_creates_it:{[t]
    ![`.;();0b;enlist `etl_coverage];
    .qunit.assertEquals[.qetl.coverage.attach[];`etl_coverage;"a first attach creates the ledger rather than refusing"]};

/ Checking a table we just built would only ever confirm itself, so the
/ absent case deliberately does not validate.
.qt.qetl.coverage.test_attaching_to_a_ledger_we_created_does_not_second_guess_it:{[t]
    ![`.;();0b;enlist `etl_coverage];
    .qetl.coverage.attach[];
    .qunit.assertEquals[.qetl.coverage.attach[];`etl_coverage;"a second attach to our own ledger is fine"]};

/ The case #60 is about: a ledger someone ELSE created, whose shape is
/ evidence rather than our assumption.
.qt.qetl.coverage.test_attaching_to_a_foreign_ledger_with_an_extra_column_is_refused:{[t]
    / Every declared column PRESENT plus an extra `date`, so the refusal
    / exercises the extra-column path rather than the missing-column one.
    / After superseded_at was added, omitting it made these two tests pass
    / for the wrong reason - the message named the missing column, and the
    / `date` assertion below would have gone on matching a refusal about a
    / different column entirely.
    `etl_coverage set update date:`date$() from .qt.support.foreign_coverage_ledger[];
    r:@[{.qetl.coverage.attach[]; ""};::;{x}];
    .qt.support.reset_coverage_ledger[];
    .qunit.assertEquals[r like "*date*";1b;"an existing ledger of the wrong shape is refused by column name before a single read is trusted"]};

.qt.qetl.coverage.test_attaching_to_a_foreign_ledger_missing_a_column_is_refused:{[t]
    `etl_coverage set ([] dataset:`symbol$(); range_from:`timestamp$();
        range_to:`timestamp$(); rows_published:`long$(); recorded_at:`timestamp$());
    r:@[{.qetl.coverage.attach[]; ""};::;{x}];
    .qt.support.reset_coverage_ledger[];
    .qunit.assertEquals[r like "*source_version*";1b;"a ledger without source_version is named, not read anyway"]};

.qt.qetl.coverage.test_attaching_to_a_correctly_shaped_foreign_ledger_succeeds:{[t]
    / same columns, built independently of init_ledger
    `etl_coverage set .qt.support.foreign_coverage_ledger[];
    .qunit.assertEquals[.qetl.coverage.attach[];`etl_coverage;"a foreign ledger of the right shape is accepted"]};

/ --- persistence (durable, cross-process) ---------------------------------

.qt.qetl.coverage.test_a_staged_completion_reaches_disk:{[t]
    / The bug this closes: the ledger used to be an in-memory table that died
    / with the worker, so a bounded worker - which runs a range and exits -
    / took its own coverage with it, and the ledger's "durable cross-process
    / completeness" was true of nothing.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[count key hsym `$.qetl.coverage.ledger_path[];1;
        "staging a completion writes the ledger to disk"]};

.qt.qetl.coverage.test_reload_restores_what_another_process_would_have_written:{[t]
    / Stands in for a second process: stage, drop the in-memory table the way
    / a fresh interpreter would have none, reload, and the rows are back.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    ![`.;();0b;enlist `etl_coverage];
    .qetl.coverage.reload[];
    .qunit.assertEquals[count .qetl.coverage.ledger[];1;
        "a process that did not stage the row can still read it"]};

.qt.qetl.coverage.test_attach_reloads_so_a_worker_sees_earlier_coverage:{[t]
    / attach is the entry point .qetl.job.bounded.init calls, so this is the path a real
    / worker takes. Without the reload here, coverage skipping can
    / never fire across runs.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    ![`.;();0b;enlist `etl_coverage];
    .qetl.coverage.attach[];
    .qunit.assertEquals[count .qetl.coverage.ledger[];1;"attach picks up the persisted ledger"]};

.qt.qetl.coverage.test_a_supersession_is_persisted_too:{[t]
    / A withdrawn claim that came back after a restart would be the worst
    / failure this file has, so supersede persists on the same path.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    ![`.;();0b;enlist `etl_coverage];
    .qetl.coverage.reload[];
    .qunit.assertEquals[count .qetl.coverage.valid_at[`ds1;`;`v1;.z.p];0;
        "the withdrawal survives the process, not just the claim"]};

.qt.qetl.coverage.test_reload_with_no_file_is_not_an_error:{[t]
    / A first run has nothing to reload, which is ordinary rather than a
    / fault.
    @[{system"rm -f ",x};.qetl.coverage.ledger_path[];{[e] (::)}];
    ![`.;();0b;enlist `etl_coverage];
    .qetl.coverage.reload[];
    .qunit.assertEquals[count .qetl.coverage.ledger[];0;"no file means an empty ledger, not a throw"]};

.qt.qetl.coverage.test_reload_refuses_a_file_of_the_wrong_shape:{[t]
    / A ledger written by an older version of this tree has an older shape.
    / require_schema is the guard, and reload runs it - so an old file is
    / refused by name rather than read and silently aggregated across a
    / column it does not have.
    (hsym `$.qetl.coverage.ledger_path[]) set ([] dataset:`symbol$(); range_from:`timestamp$());
    r:@[{.qetl.coverage.reload[]; ""};::;{x}];
    .qt.support.reset_coverage_ledger[];
    .qunit.assertEquals[r like "*source_version*";1b;
        "a stale ledger file is named and refused, not loaded"]};

/ Does the lock directory exist? `key` cannot answer this: it returns () for
/ a missing path AND for an empty directory, so the obvious check passes
/ whether or not the lock is held. Shelling out to `test -d` distinguishes
/ them, which is the whole point of the two tests below.
/ Is the ledger lock held?
/ .
/ `key` alone cannot answer it: it returns () for a missing path AND for an
/ empty directory, so the obvious check passes whether or not the lock is
/ held. What makes this work is that with_lock writes an `owner` file inside
/ the lock directory - so a held lock is a NON-EMPTY directory and an absent
/ one is (), which are distinguishable.
/ .
/ An earlier version shelled out to `test -d`. Two things were wrong with it:
/ q's `system` throws 'os when the command exits non-zero, and its stdout was
/ not reliably captured back into q - so the probe both raised on the absent
/ case and misreported the present one.
.qt.qetl.coverage.lock_exists:{[] 0<count @[{key hsym `$x};.qetl.coverage.lock_path[];{[e] ()}]}

.qt.qetl.coverage.test_with_lock_releases_even_when_the_body_throws:{[t]
    / An error path that skips the release wedges every later write on the
    / host, so the release has to survive a throw.
    r:@[{.qetl.coverage.with_lock[{[x] '"boom"};enlist 1]; ""};::;{x}];
    .qunit.assertEquals[(r like "*boom*";.qt.qetl.coverage.lock_exists[]);(1b;0b);
        "the lock is released and the error re-thrown"]};

.qt.qetl.coverage.test_with_lock_actually_defers_the_body:{[t]
    / The trap that made the first version of this wrong: a fully-applied
    / projection in q is a CALL, so `with_lock {...}[args]` runs the body
    / BEFORE with_lock is entered, and the lock protects nothing. Nothing
    / about the return value reveals that, which is why it shipped looking
    / correct - so this asserts the lock is HELD while the body runs.
    held:.qetl.coverage.with_lock[{[x] .qt.qetl.coverage.lock_exists[]};enlist 1];
    .qunit.assertEquals[(held;.qt.qetl.coverage.lock_exists[]);(1b;0b);
        "the body runs inside the critical section, and it is released after"]};

.qt.qetl.coverage.test_the_foreign_fixture_tracks_the_declared_schema:{[t]
    / The canary for the three tests above. They need a ledger carrying every
    / declared column, so that a refusal exercises the EXTRA-column path
    / rather than the missing-column one. When .qetl.coverage.schema gains a column and
    / the fixture does not, they all start passing for the wrong reason or
    / failing for a confusing one - so this fails first, and says what to fix.
    .qunit.assertEquals[cols .qt.support.foreign_coverage_ledger[];.qetl.coverage.schema;
        "the hand-built fixture must carry exactly .qetl.coverage.schema's columns - update the fixture in testutil.q, not require_schema"]};

.qt.qetl.coverage.test_a_missing_column_is_refused:{[t]
    `etl_coverage set ([] dataset:`symbol$(); range_from:`timestamp$();
        range_to:`timestamp$(); rows_published:`long$(); recorded_at:`timestamp$());
    r:@[{.qetl.coverage.require_schema[]; ""};::;{x}];
    / restore via the helper, which DELETES first - calling init_ledger here
    / would leave the wrong-shaped table in place for every later suite.
    .qt.support.reset_coverage_ledger[];
    .qunit.assertEquals[r like "*source_version*";1b;"a ledger without source_version is named as such, not read anyway"]};


/ --- supersession --------------------------------------------------

/ The decisions this implements, so a reader need not go to the design note:
/ bitemporal rows (option A), a REQUIRED as-of on every read, and a natural
/ per-source row key. The first two are what these tests exercise.

.qt.qetl.coverage.test_a_claim_is_current_when_made:{[t]
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[.qetl.coverage.is_covered[`ds1;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];1b;
        "a freshly staged window is covered as of now"]};

.qt.qetl.coverage.test_superseding_withdraws_the_claim_going_forward:{[t]
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qunit.assertEquals[.qetl.coverage.is_covered[`ds1;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];0b;
        "a withdrawn claim no longer covers the range"]};

.qt.qetl.coverage.test_the_earlier_answer_is_still_answerable:{[t]
    / The whole point of option A. Overwriting would have made this
    / unanswerable, which is exactly the audit question a restatement
    / provokes: what did we believe before the correction?
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    before:.z.p;
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qunit.assertEquals[.qetl.coverage.is_covered[`ds1;`;`v1;before;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];1b;
        "as of before the restatement, the range was covered - and still reads that way"]};

.qt.qetl.coverage.test_a_republished_window_is_covered_again:{[t]
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];12];
    .qunit.assertEquals[.qetl.coverage.is_covered[`ds1;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];1b;
        "withdraw then republish leaves the range covered by the new claim"]};

.qt.qetl.coverage.test_supersede_withdraws_an_overlapping_claim_not_only_a_contained_one:{[t]
    / A restatement of one day inside a ten-day claim must withdraw that
    / claim: after the correction the wide claim is no longer wholly true,
    / and leaving it standing would report the restated day as still covered
    / by the superseded belief.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[10];100];
    n:.qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[5];.qt.qetl.coverage.d[6]];
    .qunit.assertEquals[n;1;"the overlapping wide claim is withdrawn, not skipped"]};

.qt.qetl.coverage.test_supersede_leaves_a_disjoint_claim_alone:{[t]
    / The boundary that is easy to get backwards. [1;2) and [2;3) share an
    / endpoint and do NOT overlap, because the ranges are half-open.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    n:.qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[2];.qt.qetl.coverage.d[3]];
    .qunit.assertEquals[n;0;"a claim that merely abuts the restated range is untouched"]};

.qt.qetl.coverage.test_supersede_does_not_cross_datasets:{[t]
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.stage_completion[`ds2;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qunit.assertEquals[.qetl.coverage.is_covered[`ds2;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];1b;
        "withdrawing one dataset's claim leaves another's standing"]};

.qt.qetl.coverage.test_supersede_does_not_cross_source_versions:{[t]
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.stage_completion[`ds1;`;`v2;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qunit.assertEquals[.qetl.coverage.is_covered[`ds1;`;`v2;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];1b;
        "a restatement at one source_version says nothing about another"]};

.qt.qetl.coverage.test_superseding_nothing_reports_zero:{[t]
    .qunit.assertEquals[.qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];0;
        "withdrawing from an empty ledger is a no-op, not an error"]};

.qt.qetl.coverage.test_supersede_refuses_an_improper_interval:{[t]
    .qunit.assertError[{.qetl.coverage.supersede[`ds1;`;`v1;x 0;x 1]};(.qt.qetl.coverage.d[2];.qt.qetl.coverage.d[1]);
        "a backwards range is refused before any row is touched"]};

.qt.qetl.coverage.test_history_keeps_the_withdrawn_row:{[t]
    / Append-only in the sense that matters: nothing is deleted, so the
    / audit view still shows both beliefs.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];12];
    .qunit.assertEquals[count .qetl.coverage.history[`ds1;`;`v1];2;
        "both the withdrawn claim and its replacement remain on record"]};

/ #3402: recorded_at<=as_of<superseded_at - the recorded bound was held by a test,
/ the superseded one was not, so `as_of<=superseded_at` passed every suite.
.qt.qetl.coverage.test_a_read_at_the_supersession_instant_no_longer_sees_the_claim:{[t]
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.supersede[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    withdrawn:first exec superseded_at from .qetl.coverage.history[`ds1;`;`v1];
    .qunit.assertEquals[count .qetl.coverage.valid_at[`ds1;`;`v1;withdrawn];0;
        "at the instant it was withdrawn, the claim is no longer true"];
    .qunit.assertEquals[count .qetl.coverage.valid_at[`ds1;`;`v1;withdrawn-1];1;
        "a nanosecond before, it still was"]};

.qt.qetl.coverage.test_current_rows_use_infinity_not_null:{[t]
    / 0Wp, not 0Np. A null would make `as_of<superseded_at` false for every
    / current row, so a fully published range would read as empty - a
    / plausible wrong answer rather than an error.
    .qetl.coverage.stage_completion[`ds1;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qunit.assertEquals[first exec superseded_at from .qetl.coverage.history[`ds1;`;`v1];0Wp;
        "an unsuperseded claim carries infinity, so the as-of test needs no null case"]};

/ #3150: the ledger used to fall back to its .bak when the file would not
/ read, on the reasoning that losing the last write is an under-claim. It is
/ not when the last write WITHDREW a claim: the .bak brings the claim back as
/ current, and the next write persists it. An unreadable ledger is refused.
.qt.qetl.coverage.test_a_corrupted_ledger_file_is_refused_not_read_from_its_bak:{[t]
    .qetl.coverage.stage_completion[`ds_crash;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];10];
    .qetl.coverage.stage_completion[`ds_crash;`;`v1;.qt.qetl.coverage.d[2];.qt.qetl.coverage.d[3];20];
    system"printf 'garbage' > ",.qetl.coverage.ledger_path[];
    .qunit.assertThrows[.qetl.coverage.reload;::;"etl_coverage: unreadable - restore it; its .bak is not used*";
        "a worker stops rather than reloads an older generation"];
    .qt.support.reset_coverage_ledger[]};

.qt.qetl.coverage.test_a_superseded_claim_never_comes_back_from_the_bak:{[t]
    f:.qt.qetl.coverage.d[1]; e:.qt.qetl.coverage.d[2];
    .qetl.coverage.stage_completion[`ds_bak;`;`v1;f;e;5];
    .qetl.coverage.supersede[`ds_bak;`;`v1;f;e];
    / the .bak is the generation before the supersede, holding the claim current
    (hsym `$.qetl.coverage.ledger_path[]) 1: 0x00010203;
    .qunit.assertThrows[{.qetl.coverage.claims[`ds_bak;`;`v1;.z.p]};::;"etl_coverage: unreadable*";
        "a reader is refused, not told the withdrawn range is covered"];
    .qunit.assertThrows[{.qetl.coverage.stage_completion[`ds_other;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];1]};::;
        "etl_coverage: unreadable*";"and no writer persists the old generation over the file"];
    .qunit.assertEquals[read1 hsym `$.qetl.coverage.ledger_path[];0x00010203;
        "the file is left for the operator to restore, not replaced from the .bak"];
    .qt.support.reset_coverage_ledger[]};

/ #3150: require_schema guarded only reload. The readers that never load the
/ ledger - claims for the gateway's /coverage and `uqs job gaps`, ready_claims,
/ partitions_of, unreleased - read a ledger with an extra row-distinguishing
/ column and aggregated across it.
.qt.qetl.coverage.test_every_disk_reader_refuses_a_ledger_of_another_shape:{[t]
    led:update venue:`XLON from .qetl.coverage.empty_ledger[];
    led:led upsert (`ds7;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];5j;.z.p;0Wp;0Ng;enlist `date$();`XLON);
    .qetl.job.bounded.state.durable_set[.qetl.coverage.ledger_path[];led];
    m:"require_schema: etl_coverage has unexpected column(s) venue*";
    .qunit.assertThrows[{.qetl.coverage.claims[`ds7;`;`v1;.z.p]};::;m;"claims"];
    .qunit.assertThrows[{.qetl.coverage.ready_claims[`ds7;`;`v1;.z.p]};::;m;"ready_claims"];
    .qunit.assertThrows[.qetl.coverage.partitions_of;`ds7;m;"partitions_of"];
    .qunit.assertThrows[.qetl.coverage.unreleased;.z.p;m;"unreleased"];
    .qunit.assertThrows[.qetl.coverage.reload;::;m;"and reload, as before"];
    .qt.support.reset_coverage_ledger[]};

/ #3150: an overwrite withdrew another version's whole claim, so a 1-day v2
/ upsert erased six days of v1 coverage over rows v2 never touched. The claim
/ is cut: what lies outside the overwritten window stays v1's.
.qt.qetl.coverage.test_an_overwrite_cuts_another_versions_claim_to_the_window:{[t]
    d:.qt.qetl.coverage.d;
    .qetl.coverage.stage_written[`ds8;`;`v1;d 1;d 8;700;(`date$d 1)+til 7];
    .qetl.coverage.stage_overwriting[`ds8;`;`v2;d 3;d 4;100;enlist `date$d 3];
    .qunit.assertEquals[.qetl.coverage.intervals[`ds8;`;`v1;.z.p];([] range_from:d 1 4; range_to:d 3 8);
        "v1 keeps the days either side of the window v2 overwrote"];
    .qunit.assertEquals[.qetl.coverage.intervals[`ds8;`;`v2;.z.p];([] range_from:enlist d 3; range_to:enlist d 4);
        "and v2 holds the window"];
    h:select from .qetl.coverage.history[`ds8;`;`v1] where superseded_at=0Wp;
    .qunit.assertEquals[exec touched from `range_from xasc h;((`date$d 1)+til 2;(`date$d 4)+til 4);
        "each remainder keeps only the touched dates inside it"];
    at:exec first recorded_at from .qetl.coverage.history[`ds8;`;`v1];
    .qunit.assertEquals[.qetl.coverage.intervals[`ds8;`;`v1;at];([] range_from:enlist d 1; range_to:enlist d 8);
        "and an as-of before the overwrite reads as it did"]};

/ #3318: the overwrite above is one partition, pinned by composed intervals. This
/ one has two partitions and asserts the whole ledger, rows_published and
/ partition included: the remainders carry no row count (null: unknown, not none), the
/ other partition's claim is untouched, and a second overwrite under the same
/ version withdraws nothing of its own.
.qt.qetl.coverage.test_an_overwrite_in_one_partition_leaves_the_ledger_exact:{[t]
    d:.qt.qetl.coverage.d;
    .qetl.coverage.stage_written[`ds9;`EURUSD;`v1;d 1;d 5;400;`date$d 1 2 3 4];
    .qetl.coverage.stage_written[`ds9;`USDJPY;`v1;d 1;d 5;400;`date$d 1 2 3 4];
    .qetl.coverage.stage_overwriting[`ds9;`EURUSD;`v2;d 2;d 3;100;enlist `date$d 2];
    .qetl.coverage.stage_overwriting[`ds9;`EURUSD;`v2;d 2;d 3;100;enlist `date$d 2];
    got:`partition`source_version`range_from`current xasc
        select partition, source_version, range_from, range_to, rows_published, touched, current:superseded_at=0Wp
        from .qetl.coverage.ledger[] where dataset=`ds9;
    want:([] partition:`EURUSD`EURUSD`EURUSD`EURUSD`EURUSD`USDJPY;
        source_version:`v1`v1`v1`v2`v2`v1;
        range_from:d 1 1 3 2 2 1;
        range_to:d 5 2 5 3 3 5;
        rows_published:400 0N 0N 100 100 400j;
        touched:(`date$d 1 2 3 4;enlist `date$d 1;`date$d 3 4;enlist `date$d 2;enlist `date$d 2;`date$d 1 2 3 4);
        current:011111b);
    .qunit.assertEquals[got;want;"the ledger, row by row"]};

/ #1081: a reader that is not a worker - gateway1, for the frontend's
/ /coverage - reads the claims from the ledger FILE the workers persist, not
/ from a table in its own memory or on a tier that never holds one.
.qt.qetl.coverage.test_claims_reads_what_the_workers_persisted:{[t]
    .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];5];
    .qetl.coverage.stage_completion[`markouts;`EURUSD;`v1;.qt.qetl.coverage.d[3];.qt.qetl.coverage.d[4];5];
    .qetl.coverage.stage_completion[`markouts;`;`v2;.qt.qetl.coverage.d[5];.qt.qetl.coverage.d[6];5];
    / a reader in another process has no etl_coverage of its own
    ![`.;();0b;enlist `etl_coverage];
    c:.qetl.coverage.claims[`markouts;`;`v1;.z.p];
    .qunit.assertEquals[c;([] range_from:enlist .qt.qetl.coverage.d[1]; range_to:enlist .qt.qetl.coverage.d[2]);
        "the file's claim for this partition and release, and no other's"];
    .qunit.assertEquals[count .qetl.coverage.claims[`markouts;`;`v1;.qt.qetl.coverage.d[0]];0;
        "and nothing recorded after the as-of"]};

.qt.qetl.coverage.test_claims_with_no_ledger_yet_is_empty_not_an_error:{[t]
    saved:getenv`UQF_STATUS_DIR;
    setenv[`UQF_STATUS_DIR;"build/test-status-no-ledger"];
    c:@[{.qetl.coverage.claims[`markouts;`;`v1;.z.p]};::;{x}];
    setenv[`UQF_STATUS_DIR;saved];
    .qunit.assertEquals[c;([] range_from:`timestamp$(); range_to:`timestamp$());"a first run has nothing to claim"]};

/ #1101: a ledger with the right column names and a wrong type was
/ accepted, and failed later in a comparison far from here.
.qt.qetl.coverage.test_a_ledger_with_a_column_of_the_wrong_type_is_refused_by_name:{[t]
    good:.qetl.coverage.empty_ledger[];
    bad:update rows_published:`int$() from good;
    `etl_coverage set bad;
    r:@[.qetl.coverage.require_schema;::;{x}];
    `etl_coverage set good;
    .qunit.assertTrue[r like "require_types: etl_coverage has rows_published as i, not j*";"names the column and both types"];
    .qunit.assertEquals[.qetl.coverage.require_schema[];1b;"the right types pass"]};

.qt.qetl.coverage.test_require_types_ignores_a_general_column:{[t]
    .qunit.assertEquals[.qetl.job.bounded.state.require_types[`t;([] a:enlist 1; b:enlist "x");([] a:`long$(); b:())];1b;
        "a general column has no single type to hold it to"]};

/ #2308: only an EMPTY general column read back is skipped. A populated one
/ mixing longs and symbols passed for a long column.
.qt.qetl.coverage.test_require_types_refuses_a_populated_general_column_for_a_typed_one:{[t]
    .qunit.assertThrows[.qetl.job.bounded.state.require_types[`t;;([] id:`long$())];([] id:(1;`a));
        "require_types: t has id as general, not j*";"a mixed column is not a long one"];
    .qunit.assertEquals[.qetl.job.bounded.state.require_types[`t;([] id:());([] id:`long$())];1b;
        "an empty general column read back still passes - it has no type to be wrong"]};
/ --- query readiness (#1094) -------------------------------------------------
/ Coverage means written. Readiness is a watermark per (dataset, partition,
/ release): the claims recorded at or before it are queryable.

.qt.qetl.coverage.rdy:{[ds] ([] dataset:enlist ds; partition:enlist `; source_version:enlist `v1)}

.qt.qetl.coverage.test_a_store_with_immediate_visibility_is_ready_as_it_writes:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rdy_a;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];1];
    .qunit.assertEquals[count .qetl.coverage.ready_claims[`rdy_a;`;`v1;.z.p];0;"written, and not yet said to be ready"];
    .qetl.coverage.note_written[`rdy_a;`;`v1;0b];
    .qunit.assertEquals[count .qetl.coverage.ready_claims[`rdy_a;`;`v1;.z.p];1;"no deferral: ready as it is written"];
    .qunit.assertEquals[.qetl.coverage.outstanding[`rdy_a;`;`v1];0b;"and nothing is owed"]};

.qt.qetl.coverage.test_a_deferring_deployment_holds_readiness_until_it_releases:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rdy_b;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];1];
    .qetl.coverage.note_written[`rdy_b;`;`v1;1b];
    held:(count .qetl.coverage.ready_claims[`rdy_b;`;`v1;.z.p];.qetl.coverage.outstanding[`rdy_b;`;`v1]);
    released:.qetl.coverage.release_ready .z.p;
    .qunit.assertEquals[held;(0;1b);"covered but not queryable, and owed"];
    .qunit.assertEquals[(released;count .qetl.coverage.ready_claims[`rdy_b;`;`v1;.z.p];count .qetl.coverage.unready);1 1 0;
        "released: queryable, and nothing left held"]};

.qt.qetl.coverage.test_a_claim_recorded_after_the_watermark_is_not_ready:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rdy_c;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];1];
    .qetl.coverage.mark_ready[.qt.qetl.coverage.rdy[`rdy_c];.z.p];
    / a restatement re-stages the window after the reload that showed the first
    .qetl.coverage.supersede[`rdy_c;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2]];
    .qetl.coverage.stage_completion[`rdy_c;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[2];2];
    .qunit.assertEquals[(count .qetl.coverage.claims[`rdy_c;`;`v1;.z.p];count .qetl.coverage.ready_claims[`rdy_c;`;`v1;.z.p]);1 0;
        "the new claim is covered, and not ready until the HDB has the restated rows"];
    .qunit.assertEquals[.qetl.coverage.outstanding[`rdy_c;`;`v1];1b;"so the next run owes a reload"]};

.qt.qetl.coverage.test_a_watermark_never_moves_back:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.mark_ready[.qt.qetl.coverage.rdy[`rdy_d];2026.10.10D12:00];
    .qetl.coverage.mark_ready[.qt.qetl.coverage.rdy[`rdy_d];2026.10.10D11:00];
    .qunit.assertEquals[(.qetl.coverage.ready_table[])[`dataset`partition`source_version!(`rdy_d;`;`v1)]`ready_at;2026.10.10D12:00;
        "a late, older release does not unready what a newer one showed"]};

/ --- the dates a release lets through (#1773) -------------------------------
/ release_ready releases EVERY current claim recorded before the watermark, so the dates to verify
/ are those of all of them, an earlier run's included - not only the current run's windows.

.qt.qetl.coverage.test_release_dates_follow_half_open_claims:{[t]
    .qt.support.reset_coverage_ledger[];
    / [Sep 10 22:00; Sep 11 02:00) spans two dates; [Sep 12 00:00; Sep 13 00:00) is Sep 12 alone
    .qetl.coverage.stage_completion[`rel_a;`;`v1;2026.09.10D22:00;2026.09.11D02:00;5];
    .qetl.coverage.stage_completion[`rel_a;`;`v1;2026.09.12D00:00;2026.09.13D00:00;5];
    r:.qetl.coverage.release_dates[.qt.qetl.coverage.rdy[`rel_a];.z.p];
    .qunit.assertEquals[r`date;2026.09.10 2026.09.11 2026.09.12;"a window ending at midnight does not claim the next day"]};

/ #2549: on a stack rolling at 22:00 UTC the day's claim also writes the next partition.
.qt.qetl.coverage.test_release_dates_follow_the_roll_calendar:{[t]
    .qt.support.reset_coverage_ledger[];
    saved:(.qetl.io.calendar;.qetl.io.native_day_fn);
    `.qetl.io.calendar set "off=7200000000000,adj=0";
    `.qetl.io.native_day_fn set {[times] `date$times+0D02:00};
    .qetl.coverage.stage_completion[`rel_cal;`;`v1;2026.03.02D00:00;2026.03.03D00:00;10];
    r:@[.qetl.coverage.release_dates[.qt.qetl.coverage.rdy[`rel_cal];];.z.p;{[e] e}];
    `.qetl.io.calendar set saved 0;
    `.qetl.io.native_day_fn set saved 1;
    .qunit.assertEquals[r`date;2026.03.02 2026.03.03;"the partitions the writer files the claim's rows under"]};

/ A remainder's touched dates are plant days: on a stack rolling at 22:00 UTC the cut keeps those its window lies in.
.qt.qetl.coverage.test_a_remainder_keeps_the_plant_days_its_window_lies_in:{[t]
    .qt.support.reset_coverage_ledger[];
    saved:(.qetl.io.calendar;.qetl.io.native_day_fn);
    `.qetl.io.calendar set "off=7200000000000,adj=0";
    `.qetl.io.native_day_fn set {[times] `date$times+0D02:00};
    r:2026.01.01D22:00;
    .qetl.coverage.stage_written[`rem_cal;`;`v1;r;r+3D;30;2026.01.02 2026.01.03 2026.01.04];
    .qetl.coverage.stage_overwriting[`rem_cal;`;`v2;r+1D;r+2D;10;enlist 2026.01.03];
    res:@[{select range_from,touched from .qetl.coverage.ledger[] where dataset=`rem_cal,source_version=`v1,superseded_at=0Wp};::;{[e] e}];
    `.qetl.io.calendar set saved 0;
    `.qetl.io.native_day_fn set saved 1;
    .qunit.assertEquals[(`range_from xasc res)`touched;(enlist 2026.01.02;enlist 2026.01.04);"each remainder holds the one plant day it lies in, not the UTC day it ends in"]};

/ #2549: a markout twin's `time` is source_time plus its furthest horizon, so a window ending at midnight
/ writes the NEXT day's partition, which no mapping of the claim's endpoints can know. The claim records the
/ partitions the writer reported touching, and release_dates names those.
.qt.qetl.coverage.test_release_dates_name_the_partitions_a_claim_wrote:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_written[`rel_mk;`;`v1;2026.09.10D00:00;2026.09.11D00:00;10;2026.09.10 2026.09.11];
    r:.qetl.coverage.release_dates[.qt.qetl.coverage.rdy[`rel_mk];.z.p];
    .qunit.assertEquals[r`date;2026.09.10 2026.09.11;"the horizon-shifted partition is checked though the window ends at midnight"];
    .qunit.assertEquals[.qetl.coverage.unreleased[.z.p];([] dataset:2#`rel_mk; date:2026.09.10 2026.09.11);
        "and it is held back from maintenance until released"]};

/ A claim that recorded nothing keeps the endpoint mapping; one that recorded partitions is not widened by it.
.qt.qetl.coverage.test_release_dates_fall_back_to_the_endpoints_where_nothing_was_recorded:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rel_fb;`;`v1;2026.09.10D22:00;2026.09.11D02:00;5];
    .qetl.coverage.stage_written[`rel_fb;`;`v1;2026.09.12D00:00;2026.09.14D00:00;5;enlist 2026.09.13];
    .qunit.assertEquals[(.qetl.coverage.release_dates[.qt.qetl.coverage.rdy[`rel_fb];.z.p])`date;2026.09.10 2026.09.11 2026.09.13;
        "unrecorded claim: the endpoints' dates; recorded claim: exactly what was written"]};

/ A ledger written before `touched` existed is refused, with the way to migrate it.
.qt.qetl.coverage.test_a_ledger_without_touched_is_refused_with_the_migration:{[t]
    `etl_coverage set delete touched from .qt.support.foreign_coverage_ledger[];
    r:.qunit.assertThrows[{.qetl.coverage.require_schema[]};::;"require_schema: etl_coverage is missing touched*";"an old ledger is refused, naming the column"];
    .qunit.assertTrue[0<count ss[r;"migrate: update touched:(count i)#enlist `date$()"];"and says how to migrate it"];
    .qt.support.reset_coverage_ledger[]};

/ What an overwrite leaves of a claim is a remainder: rows_published 0 because the parent's share is unknown, not because it held none.
/ Its dates still hold the parent's rows, so a release must check them.
.qt.qetl.coverage.test_release_dates_keep_the_remainders_an_overwrite_left:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_written[`rel_rem;`;`v1;2026.01.05D00:00;2026.01.10D00:00;500;2026.01.05+til 5];
    .qetl.coverage.stage_overwriting[`rel_rem;`;`v2;2026.01.07D00:00;2026.01.08D00:00;100;enlist 2026.01.07];
    k:([] dataset:1#`rel_rem; partition:1#`; source_version:1#`v1);
    .qunit.assertEquals[(.qetl.coverage.release_dates[k;.z.p])`date;2026.01.05 2026.01.06 2026.01.08 2026.01.09;"the days either side of the overwritten one"];
    .qetl.coverage.stage_completion[`rel_rem;`;`v1;2026.01.20D00:00;2026.01.21D00:00;0];
    .qunit.assertEquals[(.qetl.coverage.release_dates[k;.z.p])`date;2026.01.05 2026.01.06 2026.01.08 2026.01.09;"and a real window of no rows is still skipped"]};

/ A remainder is told by what it carries (a null count), not by a parent still in the ledger: retention's remainders, and one whose
/ superseded parent a later pruning removed, stay kept. A remainder an older process wrote (0 beside its superseded parent) is kept as well.
.qt.qetl.coverage.test_a_remainder_is_known_by_its_null_count_not_by_its_parent:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_written[`rel_ret;`;`v1;2026.01.05D00:00;2026.01.08D00:00;300;2026.01.05+til 3];
    .qetl.coverage.stage_completion[`rel_ret;`;`v1;2026.01.06D00:00;2026.01.08D00:00;0N];
    c:.qetl.coverage.claims_recorded[`rel_ret;`;`v1;.z.p];
    .qunit.assertEquals[(exec remainder from c where range_from=2026.01.06D00:00);enlist 1b;"a null count is a remainder"];
    .qunit.assertEquals[(exec remainder from c where range_from=2026.01.05D00:00);enlist 0b;"a counted claim is not"];
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rel_ret;`;`v1;2026.01.05D00:00;2026.01.06D00:00;0];
    .qunit.assertEquals[(exec remainder from .qetl.coverage.claims_recorded[`rel_ret;`;`v1;.z.p]);enlist 0b;"a 0 with no superseded parent is a window that published nothing"]};

.qt.qetl.coverage.test_release_dates_skip_a_claim_that_published_nothing:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rel_b;`;`v1;2026.09.10D00:00;2026.09.11D00:00;0];
    .qetl.coverage.stage_completion[`rel_b;`;`v1;2026.09.11D00:00;2026.09.12D00:00;3];
    .qunit.assertEquals[(.qetl.coverage.release_dates[.qt.qetl.coverage.rdy[`rel_b];.z.p])`date;enlist 2026.09.11;
        "an empty window leaves no partition to check"]};

.qt.qetl.coverage.test_release_dates_cover_an_earlier_runs_unreleased_claims:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rel_c;`;`v1;2026.09.10D00:00;2026.09.11D00:00;4];
    / the earlier run's reload failed: no watermark moved. This run adds another window.
    .qetl.coverage.stage_completion[`rel_c;`;`v1;2026.09.14D00:00;2026.09.15D00:00;4];
    .qunit.assertEquals[(.qetl.coverage.release_dates[.qt.qetl.coverage.rdy[`rel_c];.z.p])`date;2026.09.10 2026.09.14;
        "the watermark would release both, so both dates are checked"]};

.qt.qetl.coverage.test_release_dates_leave_out_what_the_watermark_already_released:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rel_d;`;`v1;2026.09.10D00:00;2026.09.11D00:00;4];
    .qetl.coverage.mark_ready[.qt.qetl.coverage.rdy[`rel_d];.z.p];
    .qetl.coverage.stage_completion[`rel_d;`;`v1;2026.09.14D00:00;2026.09.15D00:00;4];
    .qunit.assertEquals[(.qetl.coverage.release_dates[.qt.qetl.coverage.rdy[`rel_d];.z.p])`date;enlist 2026.09.14;
        "only claims recorded after the old watermark are being released"]};

.qt.qetl.coverage.test_release_dates_ignore_other_keys_and_withdrawn_claims:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`rel_e;`;`v1;2026.09.10D00:00;2026.09.11D00:00;4];
    .qetl.coverage.stage_completion[`rel_e;`;`v2;2026.09.12D00:00;2026.09.13D00:00;4];
    .qetl.coverage.stage_completion[`rel_e;`;`v1;2026.09.20D00:00;2026.09.21D00:00;4];
    .qetl.coverage.supersede[`rel_e;`;`v1;2026.09.20D00:00;2026.09.21D00:00];
    .qunit.assertEquals[(.qetl.coverage.release_dates[.qt.qetl.coverage.rdy[`rel_e];.z.p])`date;enlist 2026.09.10;
        "another source_version's claim and a withdrawn one are not released"];
    .qunit.assertEquals[count .qetl.coverage.release_dates[0#.qt.qetl.coverage.rdy[`rel_e];.z.p];0;"no keys, no dates"]};

/ --- the days still being written (#2147) -----------------------------------
/ What HDB maintenance leaves alone: every key's unreleased dates, read from the file.

.qt.qetl.coverage.test_unreleased_is_every_keys_dates_not_yet_released:{[t]
    .qt.support.reset_coverage_ledger[];
    .qetl.coverage.stage_completion[`unr_a;`;`v1;2026.09.10D00:00;2026.09.11D00:00;4];
    .qetl.coverage.mark_ready[.qt.qetl.coverage.rdy[`unr_a];.z.p];
    .qetl.coverage.stage_completion[`unr_a;`;`v1;2026.09.14D00:00;2026.09.15D00:00;4];
    .qetl.coverage.stage_completion[`unr_b;`EURUSD;`v1;2026.09.12D22:00;2026.09.13D02:00;4];
    .qetl.coverage.stage_completion[`unr_c;`;`v1;2026.09.16D00:00;2026.09.17D00:00;0];
    .qunit.assertEquals[.qetl.coverage.unreleased .z.p;
        ([] dataset:`unr_a`unr_b`unr_b; date:2026.09.14 2026.09.12 2026.09.13);
        "released days and empty windows are out; every other key's days are in, per dataset"]};

.qt.qetl.coverage.test_unreleased_with_no_ledger_is_empty:{[t]
    saved:getenv`UQF_STATUS_DIR;
    setenv[`UQF_STATUS_DIR;"build/test-status-no-ledger"];
    r:@[.qetl.coverage.unreleased;.z.p;{x}];
    setenv[`UQF_STATUS_DIR;saved];
    .qunit.assertEquals[r;([] dataset:`symbol$(); date:`date$());"no ledger, nothing being written"]};

/ --- #2274: coverage lines are on the coverage channel ------------------------

.qt.qetl.coverage.test_coverage_lines_are_on_the_coverage_channel:{[t]
    lines:.qt.support.captured_log[0b;{
        .qetl.log.debug[1b];
        .qetl.coverage.stage_completion[`markouts;`;`v1;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[3];5];
        .qetl.coverage.require_covered[`markouts;`;`v1;.z.p;.qt.qetl.coverage.d[1];.qt.qetl.coverage.d[3]];
        .qetl.log.debug[0b]}];
    .qunit.assertEquals[(lines[;1];lines[;2]);(`coverage`coverage;("coverage recorded";"upstream coverage check"));
        "recording and checking coverage are the coverage channel's"];
    .qunit.assertEquals[(first lines)[3]`dataset;`markouts;"the dataset is a field, not the id"]};

/ A run while the clock was 2 days ahead claimed days that had not happened, empty. The corrected clock hid those claims only
/ until their recorded_at came, and then the days were skipped for good.
.qt.qetl.coverage.test_claims_recorded_later_than_now_are_withdrawn_for_good:{[t]
    d:.qt.qetl.coverage.d; now:.z.p;
    .qetl.coverage.stage_completion[`demo_deals;`;`v1;;;1]'[d 0 1 2;d 1 2 3];
    .qetl.coverage.stage_completion[`other;`;`v1;d 1;d 2;1];
    / the clock was ahead when all but the first were written
    `etl_coverage set update recorded_at:recorded_at+2D from .qetl.coverage.ledger[] where i>0; .qetl.coverage.persist[];
    .qetl.coverage.mark_ready[([] dataset:enlist `demo_deals; partition:enlist `; source_version:enlist `v1);now+2D];
    later:now+5D;
    .qunit.assertEquals[.qetl.coverage.is_covered[`demo_deals;`;`v1;later;d 0;d 3];1b;"once their time comes, the claims would count"];
    .qunit.assertEquals[.qetl.coverage.withdraw_future[`demo_deals;`;`v1;d 0;d 2;1b];0;"its window is past, so it may be good: it stays until something replaces it"];
    .qunit.assertEquals[.qetl.coverage.withdraw_future[`demo_deals;`;`v1;d 0;d 2;0b];1;"the one whose window meets the range, as that is published"];
    .qunit.assertEquals[.qetl.coverage.withdraw_future[`demo_deals;`;`v1;d 0;d 2;0b];0;"once"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`demo_deals;`;`v1;later;;]'[d 0 1 2;d 1 2 3];101b;"it counts at no later time; the honest claim and the one outside the range stay"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`other;`;`v1;later;d 1;d 2];1b;"another dataset's stays"];
    .qunit.assertEquals[count .qetl.coverage.read_disk[];4;"no row leaves the ledger"];
    .qunit.assertTrue[.z.p>=first exec ready_at from .qetl.coverage.ready_table[];"nor is a claim to come queryable before its reload"]};

/ Before a plan only claims over windows that have not happened go; a claim wider than a published window keeps the rest; and
/ one a few seconds ahead is another host's good claim.
.qt.qetl.coverage.test_a_future_claim_goes_only_where_it_is_wrong_or_replaced:{[t]
    now:.z.p; day:`timestamp$`date$now; wd:.qetl.coverage.withdraw_future[`demo_deals;`;`v1];
    .qetl.coverage.stage_completion[`demo_deals;`;`v1;;;1]'[day-3D 1D -1D;day-1D 0D -2D];
    `etl_coverage set update recorded_at:recorded_at+2D from .qetl.coverage.ledger[]; .qetl.coverage.persist[];
    .qunit.assertEquals[wd[day-3D;day+3D;1b];1;"the day after tomorrow's: nobody can have covered it"];
    .qunit.assertEquals[wd[day-3D;day-2D;0b];1;"one day of a two-day claim is published"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`demo_deals;`;`v1;now+5D;;]'[day-3 2 1*1D;day-2 1 0*1D];011b;"its other day, and yesterday, still count in time"];
    .qetl.coverage.stage_completion[`near;`;`v1;day-1D;day;1];
    `etl_coverage set update recorded_at:.z.p+0D00:01 from .qetl.coverage.ledger[] where dataset=`near; .qetl.coverage.persist[];
    .qunit.assertEquals[.qetl.coverage.withdraw_future[`near;`;`v1;day-1D;day;0b];0;"a host a minute ahead is not wrong"];
    .qunit.assertEquals[.qetl.coverage.is_covered[`near;`;`v1;.qetl.coverage.plan_as_of[];day-1D;day];1b;"and a plan counts its claim"]};
