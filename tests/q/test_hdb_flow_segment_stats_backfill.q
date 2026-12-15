/ test_hdb_flow_segment_stats_backfill.q - flow segmentation's interval statistics re-derived from the HDB (#3061).
/ .
/ The worker runs on its source's fixture (no credential): the cells of a window land in flow_segment_stats under the cell's key, a
/ cell's `time` is its interval's end and windows are cleared on bar_start, so a second window's replace keeps the first's cells, and a
/ range not cut to the interval is refused. Its source's query is run against a stand-in HDB: the window's rows, half-open, from the
/ partitions around it, its enumerations decoded. That its cells are the live job's is test_flow_segment_stats.q's and test_twins.q's.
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

/ BATCH-4: the live job's cells carry the LIVE model, the twin's the model flow_segment was fitted with, so the two never share a key. The worker's
/ own on_conflict (no override) must clear the window's cells whatever their model, or `uqs segment show` counts every trade twice.
.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_the_twin_replaces_the_live_jobs_cells_of_its_window:{[t]
    .qunit.assertEquals[.qetl.job.bounded.on_conflict `hdb_flow_segment_stats_backfill;`replace;"declared, not left to a config layer"];
    live:update model_id:`L from .qetl.transform.apply[`flow_segment_stats_twin;enlist[`segment_rows]!enlist .qpipe.source.hdb_flow_segment_stats.fixture[]];
    `flow_segment_stats set live;
    .qpipe.job.hdb_flow_segment_stats_backfill.init[.qt.qpipe.job.hdb_flow_segment_stats_backfill.spec_for[`v1;2026.09.17D10:00;2026.09.17D11:00]];
    r:.qpipe.job.hdb_flow_segment_stats_backfill.run[];
    c:get `flow_segment_stats;
    .qunit.assertEquals[r`state;`completed;"the window ran"];
    .qunit.assertEquals[distinct c`model_id;enlist `m;"the live model's cells are gone, the twin's are the only ones"];
    .qunit.assertEquals[sum c`entities;4;"the fixture's four trades, each counted once"];
    s:.qetl.segment.tools.summed[`public_trade_curve;update config_id:.qetl.segment.config_id[`public_trade_curve] from c;20];
    .qunit.assertEquals[(s`entities;s`notional);(4;10f);"what `uqs segment show` reports: four trades, notional ten"]};

.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_an_unaligned_range_is_refused:{[t]
    .qunit.assertThrows[{.qpipe.job.hdb_flow_segment_stats_backfill.init x};
        .qt.qpipe.job.hdb_flow_segment_stats_backfill.spec_for[`v1;2026.09.17D10:01;2026.09.17D12:00];
        "init: hdb_flow_segment_stats_backfill builds 0D00:05:00.000000000 bars - --from and --to must be multiples of it*";
        "a --from inside an interval would split its cell across two windows"]};

.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_the_window_column_and_key_are_the_cells:{[t]
    d:.qetl.job.bounded.def `hdb_flow_segment_stats_backfill;
    .qunit.assertEquals[d`window_column;`bar_start;"windows are cleared on the interval's start"];
    .qunit.assertEquals[d`target_key;`bar_start`model_id`config_id`segment`label`venue`sym;"a cell's key"]};

/ --- the source's query, against a stand-in HDB ----------------------------------------------------------------------------------------

/ A handle standing in for the HDB's: what the query sent, then run here, as the HDB would run it.
.qt.qpipe.job.hdb_flow_segment_stats_backfill.sent:()
.qt.qpipe.job.hdb_flow_segment_stats_backfill.hdb:{[msg] .qt.qpipe.job.hdb_flow_segment_stats_backfill.sent,:enlist 1_msg; value msg}

/ The HDB's flow_segment as it holds it: date-partitioned (the day a row was written, which may be the day after its trade), venue and
/ label enumerated. Five trades: one before the window, one AT its start, two inside (one written the next day), one AT its end.
.qt.qpipe.job.hdb_flow_segment_stats_backfill.with_hdb:{[f]
    had:$[`flow_segment in key `.; (1b;get `flow_segment); (0b;::)];
    f0:.qpipe.source.hdb_flow_segment_stats.fixture[];
    r:5#f0,f0;
    r:update source_time:2026.09.17D09:59:59 2026.09.17D10:00:00 2026.09.17D10:30:00 2026.09.17D10:59:59 2026.09.17D11:00:00,
        notional:1 2 3 4 5f from r;
    `.qt.qpipe.job.hdb_flow_segment_stats_backfill.domain set distinct r[`venue],r`label;
    r:update venue:`.qt.qpipe.job.hdb_flow_segment_stats_backfill.domain$venue, label:`.qt.qpipe.job.hdb_flow_segment_stats_backfill.domain$label from r;
    `flow_segment set `date xcols update date:2026.09.17 2026.09.17 2026.09.17 2026.09.18 2026.09.17 from r;
    `.qt.qpipe.job.hdb_flow_segment_stats_backfill.sent set ();
    out:@[f;::;{[e] `threw,e}];
    $[first had; `flow_segment set last had; ![`.;();0b;enlist `flow_segment]];
    out}

.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_the_query_reads_the_window_half_open_and_decoded:{[t]
    r:.qt.qpipe.job.hdb_flow_segment_stats_backfill.with_hdb {
        .qpipe.source.hdb_flow_segment_stats.query[.qt.qpipe.job.hdb_flow_segment_stats_backfill.hdb;2026.09.17D10:00:00;2026.09.17D11:00:00]};
    .qunit.assertEquals[count .qt.qpipe.job.hdb_flow_segment_stats_backfill.sent;1;"one query"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_flow_segment_stats_backfill.sent 0;(2026.09.17D10:00:00;2026.09.17D11:00:00;2026.09.16 2026.09.18);"over the window itself, and the dates it can be filed under: the source's day of skew either side"];
    .qunit.assertEquals[r`notional;2 3 4f;"from is in, to is out - and the row written the next day is read"];
    .qunit.assertEquals[cols r;.qpipe.source.hdb_flow_segment_stats.columns;"the source's columns, no date"];
    .qunit.assertEquals[type each r`venue`label;11 11h;"the enumerations arrive as plain symbols"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_flow_segment_stats;r];"the live rows satisfy the source's contract"]};

/ BATCH-6: flow_segment is written by another worker, window by window. The twin may be planned only as far as that worker's ledger claims, or an
/ hour flow_segment does not hold yet completes empty and, the claim being permanent, is never filled.
.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_the_twin_is_planned_only_as_far_as_flow_segment_is_covered:{[t]
    .qpipe.job.hdb_flow_segment_stats_backfill.init[.qt.qpipe.job.hdb_flow_segment_stats_backfill.spec_for[`v1;2026.09.17D10:00;2026.09.17D12:00]];
    ct:{.qpipe.source.hdb_flow_segment_stats.complete_through 1i};
    up:.qetl.job.bounded.def `hdb_flow_segment_backfill;
    v:(.qetl.job.bounded.spec `hdb_flow_segment_stats_backfill)`source_version;  / the run's release as the ledger sees it (tagged on the fixture)
    .qunit.assertEquals[ct[];-0Wp;"nothing of flow_segment is covered: nothing is complete"];
    .qunit.assertEquals[.qetl.source.clip_to_complete[`hdb_flow_segment_stats_backfill;`hdb_flow_segment_stats;1i;1b;2026.09.17D12:00];-0Wp;"so a live plan is clipped to nothing, and the hours stay uncovered"];
    .qetl.coverage.stage_completion[up`dataset;up`partition;v;2026.09.17D10:00;2026.09.17D11:00;5];
    .qunit.assertEquals[ct[];2026.09.17D11:00:00;"flow_segment covered to 11:00"];
    .qetl.coverage.stage_completion[up`dataset;up`partition;v;2026.09.17D11:00;2026.09.17D12:00;5];
    .qunit.assertEquals[ct[];2026.09.17D12:00:00;"and the next window extends it: the run's later call fills the rest"];
    .qetl.coverage.stage_completion[up`dataset;up`partition;`other;2026.09.17D12:00;2026.09.17D13:00;5];
    .qunit.assertEquals[ct[];2026.09.17D12:00:00;"another release's coverage is not merged in"]};

/ #3314: torq_backfill.q loads only the worker's closure, and the upstream was named only by a symbol the load plan did not follow - so
/ complete_through found the upstream undefined, returned -0Wp, and every live run was idle with no error.
.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_a_selected_load_of_the_twin_defines_its_upstream_worker:{[t]
    w:.qt.support.selected_load `hdb_flow_segment_stats_backfill;
    .qunit.assertTrue[`hdb_flow_segment_stats_backfill in w;"the twin itself"];
    .qunit.assertTrue[.qpipe.source.hdb_flow_segment_stats.upstream in w;"and the worker whose coverage its complete_through reads"]};

.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_an_upstream_not_loaded_is_refused_by_name:{[t]
    .qpipe.job.hdb_flow_segment_stats_backfill.init[.qt.qpipe.job.hdb_flow_segment_stats_backfill.spec_for[`v1;2026.09.17D10:00;2026.09.17D12:00]];
    keep:.qpipe.source.hdb_flow_segment_stats.upstream;
    .qpipe.source.hdb_flow_segment_stats.upstream:`zz_not_loaded;
    r:.qunit.assertThrows[.qpipe.source.hdb_flow_segment_stats.complete_through;1i;
        "hdb_flow_segment_stats: complete_through reads zz_not_loaded's coverage, and zz_not_loaded is not loaded in this process*";
        "not -0Wp, which clips every live window away with no error"];
    .qpipe.source.hdb_flow_segment_stats.upstream:keep;
    r};

.qt.qpipe.job.hdb_flow_segment_stats_backfill.test_a_gap_in_flow_segments_coverage_stops_the_bound:{[t]
    .qpipe.job.hdb_flow_segment_stats_backfill.init[.qt.qpipe.job.hdb_flow_segment_stats_backfill.spec_for[`v1;2026.09.17D10:00;2026.09.17D13:00]];
    up:.qetl.job.bounded.def `hdb_flow_segment_backfill;
    v:(.qetl.job.bounded.spec `hdb_flow_segment_stats_backfill)`source_version;  / the run's release as the ledger sees it (tagged on the fixture)
    .qetl.coverage.stage_completion[up`dataset;up`partition;v;2026.09.17D10:00;2026.09.17D11:00;5];
    .qetl.coverage.stage_completion[up`dataset;up`partition;v;2026.09.17D12:00;2026.09.17D13:00;5];
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment_stats.complete_through 1i;2026.09.17D11:00:00;"11:00 to 12:00 was never segmented: the bound stops at the gap"]};
