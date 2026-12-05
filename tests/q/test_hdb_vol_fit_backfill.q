/ test_hdb_vol_fit_backfill.q - the daily fit of the volatility models (.qt.qpipe.job.hdb_vol_fit_backfill, #3064).
/ .
/ The worker fits with the registry's own `fit` functions, so what is held here is the assembly: which keys are fitted, on what span, under
/ which step; that the stored snapshot IS the library's fit; that a fit reaches the live job only by its end; and that a day with nothing to
/ fit publishes nothing.

.qt.qpipe.job.hdb_vol_fit_backfill.dir:"build/test-status-vol-fit"
.qt.qpipe.job.hdb_vol_fit_backfill.day:2026.09.17D00:00:00
.qt.qpipe.job.hdb_vol_fit_backfill.orig:()

.qt.qpipe.job.hdb_vol_fit_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

.qt.qpipe.job.hdb_vol_fit_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_vol_fit_backfill.dir];
    system"mkdir -p ",.qt.qpipe.job.hdb_vol_fit_backfill.dir;
    }

.qt.qpipe.job.hdb_vol_fit_backfill.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_vol_fit_backfill.dir];
    .qt.support.reset_coverage_ledger[];
    .qt.support.reset_snapshots[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_VOL_HISTORY;""];
    .qetl.job.bounded.state.release_lock `hdb_vol_fit_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_vol_fit_backfill;
    `vol_fit set 0#.qetl.plant.shape `vol_fit;
    `.qpipe.job.hdb_vol_fit_backfill.fitted set (`symbol$())!();
    .qpipe.transform.vol_measure.reload[];
    }

.qt.qpipe.job.hdb_vol_fit_backfill.tearDown_release:{[]
    .qpipe.job.hdb_vol_fit_backfill.cleanup[];
    .qt.support.reset_snapshots[];
    .qpipe.transform.vol_measure.reload[];
    }

/ The worker over the fixture's day, and what it wrote.
.qt.qpipe.job.hdb_vol_fit_backfill.fit_day:{[]
    d:.qt.qpipe.job.hdb_vol_fit_backfill.day;
    .qpipe.job.hdb_vol_fit_backfill.init[.qt.qpipe.job.hdb_vol_fit_backfill.spec_for[`v1;d;d+1D]];
    r:.qpipe.job.hdb_vol_fit_backfill.run[];
    .qpipe.transform.vol_measure.reload[];
    (r;get `vol_fit)}

/ The history the library would be given for the fixture's key, as the worker builds it.
.qt.qpipe.job.hdb_vol_fit_backfill.history:{[]
    f:.qpipe.source.hdb_vol_history.fixture[];
    r:`source_time xasc (f`history_before),f`market_data;
    ([] time:r`source_time; mid:0.5*(r`bid)+r`ask)}

/ ---------------------------------------------------------------- DECLARATION

.qt.qpipe.job.hdb_vol_fit_backfill.test_the_worker_is_declared_over_an_aligned_day_and_ships_the_optimiser:{[t]
    d:.qetl.job.bounded.def `hdb_vol_fit_backfill;
    .qunit.assertEquals[(d`dataset;d`width;d`align;d`window_column);(`vol_fit;1D;1D;`time);"vol_fit, one aligned day, cleared on time"];
    .qunit.assertEquals[d`target_key;`sym`venue`measure`fit_to;"a fit's key"];
    .qunit.assertEquals[.qpipe.job.hdb_vol_fit_backfill.measures[];`garch`gjr`har`kalman`hawkes;"the registry's fitted models"];
    need:"lib/ml/ml/optimize/optimize.q";
    .qunit.assertTrue[need in .qetl.load.vendored;"a release carries the optimiser the fits run on"];
    .qunit.assertTrue[all {not ()~key hsym `$x} each .qetl.load.vendored where .qetl.load.vendored like "lib/ml/*";"and the files are there"];
    .qunit.assertTrue[("lib/ml/LICENSE-ml") in .qetl.load.vendored;"with its licence"]};

/ -------------------------------------------------------------------- FITS

.qt.qpipe.job.hdb_vol_fit_backfill.test_a_day_is_fitted_per_key_and_model_and_each_snapshot_is_the_librarys_fit:{[t]
    r:.qt.qpipe.job.hdb_vol_fit_backfill.fit_day[];
    .qunit.assertEquals[(r 0)`state;`completed;"the worker ran"];
    out:r 1;
    .qunit.assertEquals[asc out`measure;`garch`gjr`hawkes`kalman;"four models fitted; HAR needs 42 five-minute buckets and the history has fewer: refused by name, not fitted"];
    .qunit.assertEquals[distinct out`sym;enlist `X;"for X"];
    .qunit.assertEquals[distinct out`venue;enlist `LP_A;"on its source"];
    d:.qt.qpipe.job.hdb_vol_fit_backfill.day;
    .qunit.assertEquals[distinct out`time;enlist d;"stamped with the day's start"];
    .qunit.assertEquals[distinct out`fit_to;enlist d+1D;"the fit may be used from the day's end"];
    .qunit.assertEquals[distinct out`fit_from;enlist d-0D00:50;"on the history from its first book (the days before included)"];
    .qunit.assertEquals[distinct out`n_obs;enlist 6000;"six thousand mid changes"];
    h:.qt.qpipe.job.hdb_vol_fit_backfill.history[];
    p:enlist[`step]!enlist .qpipe.job.hdb_vol_fit_backfill.step;
    g:.qetl.snapshot.content_of first exec model_id from out where measure=`garch;
    .qunit.assertEquals[g`params;.qf.mkt.vol_garch_fit[h;p];"the stored parameters are the library's fit on the same history, at the same step"];
    k:.qetl.snapshot.content_of first exec model_id from out where measure=`hawkes;
    .qunit.assertEquals[k`params;.qf.mkt.vol_hawkes_fit[h;::];"a model with no step is fitted without one"];
    .qunit.assertEquals[(g`sym;g`venue;g`measure;g`fit_to);(`X;`LP_A;`garch;d+1D);"the snapshot carries its key and its end"]};

.qt.qpipe.job.hdb_vol_fit_backfill.test_the_fits_reach_the_live_job_by_their_end:{[t]
    .qt.qpipe.job.hdb_vol_fit_backfill.fit_day[];
    d:.qt.qpipe.job.hdb_vol_fit_backfill.day;
    .qunit.assertEquals[count .qpipe.transform.vol_measure.fits_at d+0D12;0;"at noon on the day fitted on, the fit (ending at the day's end) is not yet usable"];
    f:.qpipe.transform.vol_measure.fits_at d+1D;
    .qunit.assertEquals[asc (key f)[;`measure];`garch`gjr`hawkes`kalman;"from the day's end it is"];
    / a refit of an EARLIER day, stored afterwards, does not displace the newer one
    older:`sym`venue`measure`fit_from`fit_to`n_obs`params!(`X;`LP_A;`garch;d-2D;d;100;`omega`alpha`beta`step!(1e-8;0.3;0.3;0D00:00:10));
    oid:.qetl.snapshot.record_as[.qetl.snapshot.id_of[`vol_model;older];`vol_model;older;`test;"an older fit, stored later"];
    .qpipe.transform.vol_measure.reload[];
    g:(.qpipe.transform.vol_measure.fits_at d+2D) `X`LP_A`garch;
    .qunit.assertTrue[not oid=g`model_id;"the fit that ended later wins, not the one stored last"];
    .qunit.assertEquals[g`fit_to;d+1D;"it is the day's"]};

/ A day fitted again (its books corrected) ties the first fit on fit_to: the fit recorded
/ last is used, as vol_fit keeps the last write - not the larger md5 id (#3199). The
/ later fit is given the SMALLER id, so the old tie-break would pick the superseded one.
.qt.qpipe.job.hdb_vol_fit_backfill.test_a_refit_of_one_day_is_used_over_the_first_fit:{[t]
    d:.qt.qpipe.job.hdb_vol_fit_backfill.day;
    c1:`sym`venue`measure`fit_from`fit_to`n_obs`params!(`X;`LP_A;`garch;d-2D;d+1D;5000;`omega`alpha`beta!1e-6 0.05 0.90);
    c2:@[c1;`params;:;`omega`alpha`beta!2e-6 0.08 0.85];
    ids:.qetl.snapshot.id_of[`vol_model] each (c1;c2);
    / record the larger id first, so the refit (recorded second) has the smaller id
    order:idesc ids;
    .qetl.snapshot.record_as[ids order 0;`vol_model;(c1;c2) order 0;`test;"the first fit"];
    .qetl.snapshot.record_as[ids order 1;`vol_model;(c1;c2) order 1;`test;"the refit"];
    .qpipe.transform.vol_measure.reload[];
    g:(.qpipe.transform.vol_measure.fits_at d+2D) `X`LP_A`garch;
    .qunit.assertEquals[g`model_id;ids order 1;"the fit recorded last is used"]};

.qt.qpipe.job.hdb_vol_fit_backfill.test_rerunning_a_day_replaces_its_rows_and_stores_no_second_snapshot:{[t]
    .qt.qpipe.job.hdb_vol_fit_backfill.fit_day[];
    n:count get `vol_fit;
    s:count .qetl.snapshot.audit[];
    .qt.qpipe.job.hdb_vol_fit_backfill.fit_day[];
    .qunit.assertEquals[count get `vol_fit;n;"the same rows"];
    .qunit.assertEquals[count .qetl.snapshot.audit[];s;"and the same snapshots: a snapshot is the fit's digest, so the same fit is the same id"]};

.qt.qpipe.job.hdb_vol_fit_backfill.test_a_day_with_too_few_mid_changes_is_not_fitted:{[t]
    f:.qpipe.source.hdb_vol_history.fixture[];
    r:.qetl.transform.apply[`hdb_vol_fit;`market_data`history_before!(100#f`market_data;0#f`history_before)];
    .qunit.assertEquals[count r;0;"100 changes are below the minimum of 200"];
    .qunit.assertEquals[.qpipe.job.hdb_vol_fit_backfill.min_changes;200;"the minimum"]};

.qt.qpipe.job.hdb_vol_fit_backfill.test_a_history_the_library_refuses_leaves_the_key_without_a_fit_and_does_not_stop_the_run:{[t]
    / a mid that never moves: GARCH refuses a motionless history by name (vol_garch_fit: ...)
    f:.qpipe.source.hdb_vol_history.fixture[];
    flat:update bid:99.99, ask:100.01 from f`market_data;
    r:.qpipe.job.hdb_vol_fit_backfill.fits[flat;0#f`history_before];
    .qunit.assertEquals[count r;0;"no model is fitted to a mid that does not move, and the run goes on"]};

.qt.qpipe.job.hdb_vol_fit_backfill.test_the_check_refuses_rows_naming_a_snapshot_nobody_stored:{[t]
    bad:([] time:enlist 2026.09.17D00:00:00; sym:enlist `X; venue:enlist `LP_A; measure:enlist `garch; fit_from:enlist 2026.09.16D00:00:00; fit_to:enlist 2026.09.18D00:00:00; n_obs:enlist 10; model_id:enlist `vol_model_0000000000000000);
    r:.qpipe.job.hdb_vol_fit_backfill.check bad;
    .qunit.assertEquals[first r`check;`snapshot_unpinned;"a row naming a fit this process did not make cannot become visible"];
    .qunit.assertEquals[count .qpipe.job.hdb_vol_fit_backfill.check 0#bad;0;"nothing to check, nothing to refuse"]};

/ The history source against the HDB's market_data: only quotes that moved (a repeat of the last bid and ask is not a new price), none with a
/ null side, the window half-open and the days before it as history_before, in the declared columns.
.qt.qpipe.job.hdb_vol_fit_backfill.test_the_history_source_reads_moved_quotes_of_the_window_and_the_days_before:{[t]
    f:.qpipe.source.hdb_vol_history.fixture[];
    h:(f`history_before),f`market_data;
    repeat:update source_time:source_time+0D00:00:00.5 from 1#f`market_data;
    blank:update source_time:source_time+0D00:00:00.25, bid:0n from 1#f`market_data;
    md:`source_time xasc h,repeat,blank;
    `market_data set update date:`date$source_time from md;
    lo:2026.09.17D00:00:00;
    hi:2026.09.17D00:30:00;
    q:.qpipe.source.hdb_vol_history.query[{value x};lo;hi];
    .qunit.assertEquals[key q;`market_data`history_before;"the window and the days before it"];
    w:q`market_data;
    .qunit.assertEquals[cols w;`source_time`sym`source`bid`ask;"the declared columns"];
    .qunit.assertTrue[all (w[`source_time]>=lo) and w[`source_time]<hi;"half-open"];
    .qunit.assertFalse[any null w`bid;"no quote with a null side"];
    .qunit.assertFalse[(first repeat`source_time) in w`source_time;"a repeat of the last quote is not a move"];
    want:select source_time, sym, source, bid, ask from (select from f`market_data where source_time<hi) where (differ bid) or differ ask;
    .qunit.assertEquals[w;want;"every move of the window"];
    .qunit.assertTrue[all (q`history_before)[`source_time]<lo;"the history ends where the window starts"];
    .qunit.assertTrue[0<count q`history_before;"and holds the day before"]};

/ #3152: the dry-run test is not trapped - a mode that cannot be read fails the check, never defaults to a write.
.qt.qpipe.job.hdb_vol_fit_backfill.test_the_check_fails_on_a_mode_it_cannot_read:{[t]
    bad:([] time:enlist 2026.09.17D00:00:00; sym:enlist `X; venue:enlist `LP_A; measure:enlist `garch; fit_from:enlist 2026.09.16D00:00:00; fit_to:enlist 2026.09.18D00:00:00; n_obs:enlist 10; model_id:enlist `vol_model_0000000000000000);
    setenv[`UQF_MODE;"plna"];
    .qunit.assertThrows[.qpipe.job.hdb_vol_fit_backfill.check;bad;"mode: plna is not one of validate, plan, dry_run, run";"a typo for plan is not a run"]};
