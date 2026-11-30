/ test_hdb_flow_segment_stats_backfill.q - flow segmentation's interval statistics re-derived from the HDB (#3061).
/ .
/ The worker runs on its source's fixture (no credential): the cells of a window land in flow_segment_stats under the cell's key, a
/ cell's `time` is its interval's end and windows are cleared on bar_start, so a second window's replace keeps the first's cells, and a
/ range not cut to the interval is refused. That its cells are the live job's is test_flow_segment_stats.q's and test_twins.q's.
/ .
/ Part of flow segmentation, and removed with it (tests/qrun/test_segmentation_removal.py).

.qt.qpipe.job.hdb_flow_segment_stats_backfill.beforeNamespace_status_dir:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    }

.qt.qpipe.job.hdb_flow_segment_stats_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

.qt.qpipe.job.hdb_flow_segment_stats_backfill.setUp_fresh:{[]
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_FLOW_SEGMENT_STATS;""];
    .qetl.job.bounded.state.release_lock `hdb_flow_segment_stats_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_flow_segment_stats_backfill;
    `flow_segment_stats set 0#.qetl.plant.shape `flow_segment_stats;
    }

.qt.qpipe.job.hdb_flow_segment_stats_backfill.tearDown_release:{[] .qpipe.job.hdb_flow_segment_stats_backfill.cleanup[]; }

.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_a_run_writes_each_windows_cells_and_keeps_the_previous_windows:{[t]
    / two one-hour windows: the fixture's trades are all in the first (10:00 to 11:00), the second is empty
    .qpipe.job.hdb_flow_segment_stats_backfill.init[.qt.qpipe.job.hdb_flow_segment_stats_backfill.spec_for[`v1;2026.09.17D10:00;2026.09.17D12:00]];
    r:.qpipe.job.hdb_flow_segment_stats_backfill.run[];
    c:`bar_start`segment xasc select from get `flow_segment_stats;
    .qunit.assertEquals[(r`state;r`windows_completed);(`completed;2);"both windows ran"];
    .qunit.assertEquals[c`bar_start;2026.09.17D10:00 2026.09.17D10:00 2026.09.17D10:05;"the 10:00 and 10:05 intervals' cells"];
    .qunit.assertEquals[c`time;c[`bar_start]+0D00:05;"each stamped at its interval's end"];
    .qunit.assertEquals[c`entities;2 1 1;"the fixture's four trades"]};

.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_an_unaligned_range_is_refused:{[t]
    .qunit.assertThrows[{.qpipe.job.hdb_flow_segment_stats_backfill.init x};
        .qt.qpipe.job.hdb_flow_segment_stats_backfill.spec_for[`v1;2026.09.17D10:01;2026.09.17D12:00];
        "init: hdb_flow_segment_stats_backfill builds 0D00:05:00.000000000 bars - --from and --to must be multiples of it*";
        "a --from inside an interval would split its cell across two windows"]};

.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_the_window_column_and_key_are_the_cells:{[t]
    d:.qetl.job.bounded.def `hdb_flow_segment_stats_backfill;
    .qunit.assertEquals[d`window_column;`bar_start;"windows are cleared on the interval's start"];
    .qunit.assertEquals[d`target_key;`bar_start`model_id`config_id`segment`label`venue`sym;"a cell's key"]};
