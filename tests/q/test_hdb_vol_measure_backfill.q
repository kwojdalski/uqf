/ test_hdb_vol_measure_backfill.q - the bounded twin of vol_measure1 (.qt.qpipe.job.hdb_vol_measure_backfill, #3064).
/ .
/ A twin re-derives what the live job publishes, so the main test runs BOTH over one scenario - the live job tick by tick through its own
/ kind, the worker over an aligned hour through the source's fixture - and requires the same rows, row for row. The scenario has what the
/ cross measures need (a sym on two sources, a second sym) and a fitted model's snapshot, so the pickup of fits is in the comparison.

.qt.qpipe.job.hdb_vol_measure_backfill.t0:2026.09.17D10:00:00
.qt.qpipe.job.hdb_vol_measure_backfill.clock:.qt.qpipe.job.hdb_vol_measure_backfill.t0
.qt.qpipe.job.hdb_vol_measure_backfill.sent:()
.qt.qpipe.job.hdb_vol_measure_backfill.saved:()
.qt.qpipe.job.hdb_vol_measure_backfill.scn:()
.qt.qpipe.job.hdb_vol_measure_backfill.orig:()
.qt.qpipe.job.hdb_vol_measure_backfill.dir:"build/test-status-vol-twin"

.qt.qpipe.job.hdb_vol_measure_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

/ --------------------------------------------------------------- THE SCENARIO

/ How long after its stamp the plant receives a book (its `time`); a test sets it to give the books a recorder latency.
.qt.qpipe.job.hdb_vol_measure_backfill.lag:0D

/ n two-level books a step apart from 10:00:00 of one sym on one source: the mid on the library tests' walk from `base`, shifted by `lag` steps
/ so the series differ, the depth uneven so the depth measures have something to measure.
.qt.qpipe.job.hdb_vol_measure_backfill.books:{[sym;venue;base;lag;n;step]
    mid:base+0.25f*n#(lag rotate 0 1 2 1 0 -1 0 1 3 2 4 3 3 2 0 -2);
    update time:source_time+.qt.qpipe.job.hdb_vol_measure_backfill.lag from ([] source_time:2026.09.17D10:00:00.000000000+step*til n; sym:n#sym; venue:n#venue;
        bid_prices:{[m;i] m-0.05 0.1+0.01*i mod 3}'[mid;til n]; bid_sizes:{[i] 1e6*1 2f+i mod 4}each til n;
        ask_prices:{[m;i] m+0.05 0.1+0.01*i mod 2}'[mid;til n]; ask_sizes:{[i] 2e6*1 3f+i mod 3}each til n)}

/ Two minutes of two-second books: X on two sources, Y on one; before them, a book at 09:50 on X/LP_A for the source's lookback to find.
.qt.qpipe.job.hdb_vol_measure_backfill.scenario:{[]
    a:.qt.qpipe.job.hdb_vol_measure_backfill.books[`X;`LP_A;100f;0;60;0D00:00:02];
    b:.qt.qpipe.job.hdb_vol_measure_backfill.books[`X;`LP_B;100.1;3;60;0D00:00:02];
    c:.qt.qpipe.job.hdb_vol_measure_backfill.books[`Y;`LP_A;50f;5;60;0D00:00:02];
    `source_time xasc a,b,c}

.qt.qpipe.job.hdb_vol_measure_backfill.before:{[]
    update source_time:2026.09.17D09:50:00, time:2026.09.17D09:50:00 from 1#.qt.qpipe.job.hdb_vol_measure_backfill.books[`X;`LP_A;99.5;0;1;0D00:00:01]}

/ The fit both the live job and the twin read: a garch for X on LP_A, ended the day before.
.qt.qpipe.job.hdb_vol_measure_backfill.fit_params:{[] `omega`alpha`beta`step!(1e-8;0.1;0.8;0D00:00:01)}

/ ------------------------------------------------------------------ THE LIVE JOB

/ The books after lo and up to a, fed, and then the grid point a evaluated.
.qt.qpipe.job.hdb_vol_measure_backfill.tick_to:{[o;lo;a]
    rows:select from o where time>lo, time<=a;
    if[count rows; .qpipe.job.vol_measure.on_batch[`market_data;rows]];
    `.qt.qpipe.job.hdb_vol_measure_backfill.clock set a;
    .qpipe.job.vol_measure.evaluate a}

/ The live job over the books (the earlier ones already in its buffer), ticked on its own grid from from_ts to to_ts; every row it published
/ inside [from_ts; to_ts). The job's clock and its zone are moved and put back.
.qt.qpipe.job.hdb_vol_measure_backfill.live:{[o;from_ts;to_ts]
    p:.qpipe.transform.vol_measure.period;
    `.qt.qpipe.job.hdb_vol_measure_backfill.saved set (.qpipe.job.vol_measure.now;.qetl.job.stream.rolling.zone_offset);
    .qetl.job.stream.reset `vol_measure;
    `.qpipe.job.vol_measure.now set {[] .qt.qpipe.job.hdb_vol_measure_backfill.clock};
    `.qetl.job.stream.rolling.zone_offset set {[] 0D};
    `.qt.qpipe.job.hdb_vol_measure_backfill.sent set ();
    .qetl.job.stream.wire[`vol_measure;{[t;x] .qt.qpipe.job.hdb_vol_measure_backfill.sent,:enlist x; count x}];
    pts:from_ts+(p*til `long$(to_ts-from_ts)%p);
    {[o;pts;i] .qt.qpipe.job.hdb_vol_measure_backfill.tick_to[o;$[i=0;-0Wp;pts i-1];pts i]}[o;pts] each til count pts;
    out:raze .qt.qpipe.job.hdb_vol_measure_backfill.sent;
    `.qpipe.job.vol_measure.now set .qt.qpipe.job.hdb_vol_measure_backfill.saved 0;
    `.qetl.job.stream.rolling.zone_offset set .qt.qpipe.job.hdb_vol_measure_backfill.saved 1;
    .qetl.job.stream.reset `vol_measure;
    select from out where as_of>=from_ts, as_of<to_ts}

/ ------------------------------------------------------------------- THE TWIN

.qt.qpipe.job.hdb_vol_measure_backfill.fixture_fn:{[] `market_data`books_before!(.qt.qpipe.job.hdb_vol_measure_backfill.scn;.qt.qpipe.job.hdb_vol_measure_backfill.before[])}

.qt.qpipe.job.hdb_vol_measure_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_vol_measure_backfill.dir];
    system"mkdir -p ",.qt.qpipe.job.hdb_vol_measure_backfill.dir;
    }

.qt.qpipe.job.hdb_vol_measure_backfill.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_vol_measure_backfill.dir];
    `.qt.qpipe.job.hdb_vol_measure_backfill.lag set 0D;
    .qt.support.reset_coverage_ledger[];
    .qt.support.reset_snapshots[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_VOL_BOOK;""];
    .qetl.job.bounded.state.release_lock `hdb_vol_measure_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_vol_measure_backfill;
    `vol_measure set 0#.qetl.plant.shape `vol_measure;
    `.qt.qpipe.job.hdb_vol_measure_backfill.scn set .qt.qpipe.job.hdb_vol_measure_backfill.scenario[];
    `.qt.qpipe.job.hdb_vol_measure_backfill.orig set (.qetl.source.def `hdb_vol_book)`fixture;
    .qt.support.set_field[`.qetl.source.sources;`hdb_vol_book;`fixture;.qt.qpipe.job.hdb_vol_measure_backfill.fixture_fn];
    c:`sym`venue`measure`fit_from`fit_to`n_obs`params!(`X;`LP_A;`garch;2026.09.15D00:00:00;2026.09.16D00:00:00;1000;.qt.qpipe.job.hdb_vol_measure_backfill.fit_params[]);
    .qetl.snapshot.record_as[.qetl.snapshot.id_of[`vol_model;c];`vol_model;c;`test;"a fit"];
    .qpipe.transform.vol_measure.reload[];
    }

.qt.qpipe.job.hdb_vol_measure_backfill.tearDown_release:{[]
    .qt.support.set_field[`.qetl.source.sources;`hdb_vol_book;`fixture;.qt.qpipe.job.hdb_vol_measure_backfill.orig];
    .qpipe.job.hdb_vol_measure_backfill.cleanup[];
    .qt.support.reset_snapshots[];
    .qpipe.transform.vol_measure.reload[];
    }

/ The worker over [from_ts; to_ts) of the scenario, and what it wrote.
.qt.qpipe.job.hdb_vol_measure_backfill.twin:{[from_ts;to_ts]
    .qpipe.job.hdb_vol_measure_backfill.init[.qt.qpipe.job.hdb_vol_measure_backfill.spec_for[`v1;from_ts;to_ts]];
    r:.qpipe.job.hdb_vol_measure_backfill.run[];
    (r;select from (get `vol_measure) where as_of>=from_ts, as_of<to_ts)}

/ The series, comparable: the same columns, in a total order, without the receipt `time`.
.qt.qpipe.job.hdb_vol_measure_backfill.norm:{[t] `as_of`sym`venue`window`measure xasc select as_of, sym, venue, window, measure, val, model_id, feed from t}

/ ---------------------------------------------------------------- DECLARATION

.qt.qpipe.job.hdb_vol_measure_backfill.test_the_twin_is_declared_as_the_live_jobs_table_on_an_aligned_hour_and_is_the_book_partition:{[t]
    d:.qetl.job.bounded.def `hdb_vol_measure_backfill;
    .qunit.assertEquals[(d`dataset;d`width;d`align;d`window_column);(`vol_measure;0D01;0D01;`as_of);"the live table, one aligned hour, cleared on as_of"];
    .qunit.assertEquals[d`target_key;`sym`venue`window`as_of`measure;"the live key"];
    .qunit.assertEquals[(d`twin_of;d`partition;d`partition_column);(`vol_measure;`book;`feed);"the book feed's partition, so it clears only its own rows"];
    .qunit.assertEquals[first .qetl.uptime.twins `vol_measure;`hdb_vol_measure_backfill;"uqs job gaps names it for the book job, and not the trades' twin"];
    .qunit.assertEquals[.qpipe.job.hdb_vol_measure_backfill.width;.qpipe.job.hdb_vol_measure_trades_backfill.width;"the same hour as its sibling"]};

.qt.qpipe.job.hdb_vol_measure_backfill.test_an_unaligned_range_is_refused_because_the_window_is_derived_from_the_hour:{[t]
    .qunit.assertThrows[{.qpipe.job.hdb_vol_measure_backfill.init x};.qt.qpipe.job.hdb_vol_measure_backfill.spec_for[`v1;.qt.qpipe.job.hdb_vol_measure_backfill.t0+0D00:00:30;.qt.qpipe.job.hdb_vol_measure_backfill.t0+0D01:00:30];
        "*multiples of*";"a run not on the hour is refused"]};

.qt.qpipe.job.hdb_vol_measure_backfill.test_the_source_reaches_back_the_longest_window_and_is_complete_through_what_the_hdb_holds:{[t]
    .qunit.assertEquals[.qpipe.source.hdb_vol_book.reach[];last .qpipe.transform.vol_measure.windows;"the buffer the first grid point needs"];
    .qunit.assertEquals[.qpipe.source.hdb_vol_book.complete_through[{2026.09.17D10:00:25}];2026.09.17D10:00:25;"the newest book the HDB holds, and no window beyond it is claimed"];
    .qunit.assertEquals[.qpipe.source.hdb_vol_history.complete_through[{2026.09.17D10:00:25}];2026.09.17D10:00:25;"the fit's history likewise"]};

/ ------------------------------------------------------------------ EQUIVALENCE

.qt.qpipe.job.hdb_vol_measure_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    from_ts:.qt.qpipe.job.hdb_vol_measure_backfill.t0;
    to_ts:.qt.qpipe.job.hdb_vol_measure_backfill.t0+0D01;
    o:.qt.qpipe.job.hdb_vol_measure_backfill.before[],.qt.qpipe.job.hdb_vol_measure_backfill.scn;
    lv:.qt.qpipe.job.hdb_vol_measure_backfill.norm[.qt.qpipe.job.hdb_vol_measure_backfill.live[o;from_ts;to_ts]];
    tw:.qt.qpipe.job.hdb_vol_measure_backfill.twin[from_ts;to_ts];
    .qunit.assertEquals[(tw 0)`state;`completed;"the worker ran"];
    .qunit.assertTrue[(count lv)>2000;"a real series: an hour of grid points, three windows, the keys and the cross rows"];
    .qunit.assertEquals[distinct lv`feed;enlist `book;"all from the book feed"];
    .qunit.assertTrue[`garch in lv`measure;"X on LP_A has a fit, so a model row is part of the comparison"];
    .qunit.assertTrue[(`venue_dispersion in lv`measure) and `basket_vol in lv`measure;"and so are the cross rows"];
    .qunit.assertEquals[count .qt.qpipe.job.hdb_vol_measure_backfill.norm tw 1;count lv;"as many rows"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_vol_measure_backfill.norm[tw 1];lv;"the same series, row for row, to the last digit"]};

.qt.qpipe.job.hdb_vol_measure_backfill.test_the_twin_cuts_each_grid_point_on_the_receipt_as_the_live_job_does:{[t]
    / every book reaches the plant 30ms after its stamp: the book stamped just before a grid point is received after it
    `.qt.qpipe.job.hdb_vol_measure_backfill.lag set 0D00:00:00.030;
    `.qt.qpipe.job.hdb_vol_measure_backfill.scn set .qt.qpipe.job.hdb_vol_measure_backfill.scenario[];
    from_ts:.qt.qpipe.job.hdb_vol_measure_backfill.t0;
    to_ts:.qt.qpipe.job.hdb_vol_measure_backfill.t0+0D01;
    o:.qt.qpipe.job.hdb_vol_measure_backfill.before[],.qt.qpipe.job.hdb_vol_measure_backfill.scn;
    lv:.qt.qpipe.job.hdb_vol_measure_backfill.norm[.qt.qpipe.job.hdb_vol_measure_backfill.live[o;from_ts;to_ts]];
    tw:.qt.qpipe.job.hdb_vol_measure_backfill.twin[from_ts;to_ts];
    `.qt.qpipe.job.hdb_vol_measure_backfill.lag set 0D;
    .qunit.assertEquals[.qt.qpipe.job.hdb_vol_measure_backfill.norm[tw 1];lv;"the same series with a receipt latency"]};

.qt.qpipe.job.hdb_vol_measure_backfill.test_a_fit_made_after_the_window_is_not_in_the_twins_rows_either:{[t]
    c:`sym`venue`measure`fit_from`fit_to`n_obs`params!(`X;`LP_A;`gjr;2026.09.17D00:00:00;2026.09.18D00:00:00;1000;`omega`alpha`gamma`beta`step!(1e-8;0.05;0.1;0.8;0D00:00:01));
    .qetl.snapshot.record_as[.qetl.snapshot.id_of[`vol_model;c];`vol_model;c;`test;"tomorrow's fit"];
    .qpipe.transform.vol_measure.reload[];
    tw:.qt.qpipe.job.hdb_vol_measure_backfill.twin[.qt.qpipe.job.hdb_vol_measure_backfill.t0;.qt.qpipe.job.hdb_vol_measure_backfill.t0+0D01];
    .qunit.assertFalse[`gjr in (tw 1)`measure;"a later fit does not value an earlier window"];
    .qunit.assertTrue[`garch in (tw 1)`measure;"and the earlier fit still does"]};

/ ---------------------------------------------------------------- REPLACEMENT

.qt.qpipe.job.hdb_vol_measure_backfill.test_rerunning_a_window_replaces_its_rows_and_leaves_the_trade_feeds_alone:{[t]
    f:.qt.qpipe.job.hdb_vol_measure_backfill.t0;
    trade_row:([] time:enlist f+0D00:00:30; sym:enlist `X; venue:enlist `V1; window:enlist 0D00:05; as_of:enlist f+0D00:00:30; measure:enlist `trade_rate; val:enlist 1f; model_id:enlist `; feed:enlist `trade);
    `vol_measure set (get `vol_measure),trade_row;
    .qt.qpipe.job.hdb_vol_measure_backfill.twin[f;f+0D01];
    n:count get `vol_measure;
    .qt.qpipe.job.hdb_vol_measure_backfill.twin[f;f+0D01];
    .qunit.assertEquals[count get `vol_measure;n;"same count after a second run"];
    .qunit.assertEquals[count distinct `sym`venue`window`as_of`measure#get `vol_measure;n;"and the key is unique"];
    .qunit.assertEquals[count select from (get `vol_measure) where feed=`trade;1;"the trade feed's row in the window is untouched: the twin is the book partition"]};

.qt.qpipe.job.hdb_vol_measure_backfill.test_a_stale_row_of_the_window_is_cleared_by_the_rerun:{[t]
    f:.qt.qpipe.job.hdb_vol_measure_backfill.t0;
    stale:([] time:enlist f+0D00:00:30; sym:enlist `Q; venue:enlist `LP_Z; window:enlist 0D00:05; as_of:enlist f+0D00:00:30; measure:enlist `rv; val:enlist 9f; model_id:enlist `; feed:enlist `book);
    `vol_measure set (get `vol_measure),stale;
    .qt.qpipe.job.hdb_vol_measure_backfill.twin[f;f+0D01];
    .qunit.assertEquals[count select from (get `vol_measure) where sym=`Q;0;"a book row the re-derivation no longer makes is gone, not kept beside it"]};

/ The worker's own strategy, no override: a rebuild may leave a wrong row and say so, and never deletes one it cannot make again.
.qt.qpipe.job.hdb_vol_measure_backfill.inputs:()
.qt.qpipe.job.hdb_vol_measure_backfill.warned:()

/ Rebuild [from_ts; from_ts+1h) over the books given (cut here as the query cuts them) and return what the hour then holds.
.qt.qpipe.job.hdb_vol_measure_backfill.rebuild:{[from_ts;b]
    .qetl.cfg.set_layers[()!();()!();()!()];
    .qt.support.reset_coverage_ledger[];
    w:select from b where source_time>=from_ts, source_time<from_ts+0D01;
    `.qt.qpipe.job.hdb_vol_measure_backfill.inputs set `market_data`books_before!(w;select from b where source_time<from_ts, source_time>=from_ts-0D01);
    .qt.support.set_field[`.qetl.source.sources;`hdb_vol_book;`fixture;{[] .qt.qpipe.job.hdb_vol_measure_backfill.inputs}];
    was:.qetl.log.ch.warn;
    `.qt.qpipe.job.hdb_vol_measure_backfill.warned set ();
    `.qetl.log.ch.warn set {[c;m;f] if[m like "replace: rows of the window were left*"; .qt.qpipe.job.hdb_vol_measure_backfill.warned,:enlist f]};
    r:@[.qt.qpipe.job.hdb_vol_measure_backfill.twin .;(from_ts;from_ts+0D01);{[e] (enlist[`state]!enlist `$e;())}];
    `.qetl.log.ch.warn set was;
    .qunit.assertEquals[(r 0)`state;`completed;"the hour was rebuilt"];
    .qt.qpipe.job.hdb_vol_measure_backfill.norm r 1}

/ What the live job published for the hour: the rows of a rebuild that read everything.
.qt.qpipe.job.hdb_vol_measure_backfill.published:{[from_ts;b] r:.qt.qpipe.job.hdb_vol_measure_backfill.rebuild[from_ts;b]; .qt.qpipe.job.hdb_vol_measure_backfill.warned:(); r}

/ A minute of books of X at each start given, a second apart.
.qt.qpipe.job.hdb_vol_measure_backfill.at:{[venue;starts]
    b:.qt.qpipe.job.hdb_vol_measure_backfill.books[`X;venue;100f;0;60;0D00:00:01];
    raze {[b;s] update source_time:s+source_time-.qt.qpipe.job.hdb_vol_measure_backfill.t0, time:0D00:00:00.030+s+source_time-.qt.qpipe.job.hdb_vol_measure_backfill.t0 from b}[b] each starts}

.qt.qpipe.job.hdb_vol_measure_backfill.test_a_corrected_venue_leaves_no_rows_behind:{[t]
    f:.qt.qpipe.job.hdb_vol_measure_backfill.t0;
    b:.qt.qpipe.job.hdb_vol_measure_backfill.at[`LP_WRONG;enlist f];
    was:.qt.qpipe.job.hdb_vol_measure_backfill.published[f;b];
    now:.qt.qpipe.job.hdb_vol_measure_backfill.rebuild[f;update venue:`LP_NEW from b];
    .qunit.assertEquals[distinct now`venue;enlist `LP_NEW;"the hour is the corrected venue's alone"];
    .qunit.assertEquals[now;update venue:`LP_NEW from was;"every row, under its right name"];
    .qunit.assertEquals[count .qt.qpipe.job.hdb_vol_measure_backfill.warned;0;"and nothing was left to say"]};

/ LP_B's last book was 23:40 of the 17th, so its 1h rows run into the 18th. The 17th's partition is then purged: the books filed on the
/ 18th are what a read returns, one of LP_A stamped just before midnight and received just after it among them.
.qt.qpipe.job.hdb_vol_measure_backfill.test_a_book_filed_after_midnight_does_not_count_as_the_day_before:{[t]
    f:2026.09.18D00:00:00;
    b:.qt.qpipe.job.hdb_vol_measure_backfill.at[`LP_B;enlist f-0D00:20],.qt.qpipe.job.hdb_vol_measure_backfill.at[`LP_A;(f-0D00:30;f-0D00:00:59.01;f+0D00:05)];
    was:.qt.qpipe.job.hdb_vol_measure_backfill.published[f;b];
    left:select from b where time>=f;
    .qunit.assertTrue[any (left`source_time)<f;"a book of the day before, filed on the day"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_vol_measure_backfill.keys_of .qt.qpipe.job.hdb_vol_measure_backfill.rebuild[f;left];.qt.qpipe.job.hdb_vol_measure_backfill.keys_of was;"no row is lost with the purged day"];
    .qunit.assertTrue[0<count .qt.qpipe.job.hdb_vol_measure_backfill.warned;"and the run says what it left"]};
.qt.qpipe.job.hdb_vol_measure_backfill.keys_of:{[t] `as_of`sym`venue`window`measure#t}

/ The same inside a day, and with one venue's books gone altogether: neither can be told from a correction, so the rows stay.
.qt.qpipe.job.hdb_vol_measure_backfill.test_input_missing_inside_a_day_deletes_nothing:{[t]
    f:.qt.qpipe.job.hdb_vol_measure_backfill.t0;
    b:.qt.qpipe.job.hdb_vol_measure_backfill.at[`LP_B;enlist f-0D00:20],.qt.qpipe.job.hdb_vol_measure_backfill.at[`LP_A;(f-0D00:30;f+0D00:05)];
    was:.qt.qpipe.job.hdb_vol_measure_backfill.published[f;b];
    .qunit.assertTrue[`LP_B in was`venue;"LP_B's 1h rows run into the hour"];
    k:.qt.qpipe.job.hdb_vol_measure_backfill.keys_of;
    .qunit.assertEquals[k .qt.qpipe.job.hdb_vol_measure_backfill.rebuild[f;select from b where source_time>=f];k was;"the hour before was lost"];
    .qunit.assertEquals[k .qt.qpipe.job.hdb_vol_measure_backfill.rebuild[f;select from b where venue=`LP_A];k was;"the venue was never re-imported"];
    of:(first .qt.qpipe.job.hdb_vol_measure_backfill.warned)`of;
    .qunit.assertTrue[all (string key of) like "X|*";"the warning names what it left"];
    .qunit.assertTrue[0<(first .qt.qpipe.job.hdb_vol_measure_backfill.warned)`rows;"and how many"]};

/ The run's snapshot store holds no fit (another status directory, a shipped or attached run): the live job's model rows stay.
.qt.qpipe.job.hdb_vol_measure_backfill.test_a_run_without_the_fits_leaves_the_model_rows:{[t]
    f:.qt.qpipe.job.hdb_vol_measure_backfill.t0;
    b:.qt.qpipe.job.hdb_vol_measure_backfill.at[`LP_A;(f-0D00:30;f+0D00:05)];
    was:.qt.qpipe.job.hdb_vol_measure_backfill.published[f;b];
    .qunit.assertTrue[`garch in was`measure;"the live job had a fit"];
    .qt.support.reset_snapshots[];
    .qpipe.transform.vol_measure.reload[];
    .qunit.assertEquals[.qt.qpipe.job.hdb_vol_measure_backfill.rebuild[f;b];was;"garch included"]};

/ Books of a quarter of an hour that are gone look like books withdrawn: the rows computed from them stay.
.qt.qpipe.job.hdb_vol_measure_backfill.test_input_missing_for_part_of_the_hour_deletes_nothing:{[t]
    f:.qt.qpipe.job.hdb_vol_measure_backfill.t0;
    b:.qt.qpipe.job.hdb_vol_measure_backfill.at[`LP_A;(f-0D00:10;f+0D00:05;f+0D00:20)];
    was:.qt.qpipe.job.hdb_vol_measure_backfill.published[f;b];
    now:.qt.qpipe.job.hdb_vol_measure_backfill.rebuild[f;select from b where not source_time within f+0D00:20 0D00:21];
    k:.qt.qpipe.job.hdb_vol_measure_backfill.keys_of;
    .qunit.assertEquals[k now;k was;"every row is there"]};

/ ---------------------------------------------------------------- WHERE IT DIFFERS

.qt.qpipe.job.hdb_vol_measure_backfill.test_an_hour_with_no_books_publishes_nothing_by_a_bounded_workers_rule:{[t]
    r:.qt.qpipe.job.hdb_vol_measure_backfill.twin[.qt.qpipe.job.hdb_vol_measure_backfill.t0+0D05;.qt.qpipe.job.hdb_vol_measure_backfill.t0+0D06];
    .qunit.assertEquals[count r 1;0;"no books in the window, no run of the transform"]};

.qt.qpipe.job.hdb_vol_measure_backfill.test_the_quality_check_refuses_rows_a_book_twin_cannot_have_made:{[t]
    ok:([] sym:enlist `X; venue:enlist `LP_A; window:enlist 0D00:05; as_of:enlist 2026.09.17D10:00:30; measure:enlist `rv; val:enlist 1f; model_id:enlist `; feed:enlist `book);
    .qunit.assertEquals[count .qpipe.job.hdb_vol_measure_backfill.quality_check ok;0;"a book row is fine"];
    .qunit.assertEquals[first (.qpipe.job.hdb_vol_measure_backfill.quality_check update feed:`trade from ok)`check;`consistent_rows;"a trade row is not"];
    .qunit.assertEquals[first (.qpipe.job.hdb_vol_measure_backfill.quality_check update val:0n from ok)`check;`consistent_rows;"nor a null"];
    .qunit.assertEquals[first (.qpipe.job.hdb_vol_measure_backfill.quality_check update model_id:`vol_model_x from ok)`check;`consistent_rows;"nor a model id on a measure with no fit"]};

.qt.qpipe.job.hdb_vol_measure_backfill.test_the_facts_count_the_grid_points_syms_and_measures:{[t]
    f:.qpipe.job.hdb_vol_measure_backfill.facts ([] as_of:2#2026.09.17D10:00:30; sym:`X`Y; measure:`rv`rv);
    .qunit.assertEquals[f;`as_ofs`syms`measures!1 2 1j;"counted as longs"]};

/ The source against the HDB's market_data, held in memory with its `date` (a handle that evaluates locally): the window half-open, the hour
/ before it as books_before, the declared columns and nothing else - no `date` - and a book outside both left out.
.qt.qpipe.job.hdb_vol_measure_backfill.test_the_source_reads_the_window_and_the_hour_before_it_from_the_hdb:{[t]
    f:.qpipe.source.hdb_vol_book.fixture[];
    b:(f`books_before),f`market_data;
    later:update source_time:source_time+0D01 from -1#b;
    `market_data set update date:`date$source_time from b,later;
    lo:2026.09.17D10:00:00;
    hi:2026.09.17D10:00:39;
    q:.qpipe.source.hdb_vol_book.query[{value x};lo;hi];
    .qunit.assertEquals[key q;`market_data`books_before;"the window and the hour before it"];
    .qunit.assertEquals[cols q`market_data;.qpipe.source.hdb_vol_book.columns;"the declared columns, without the partition's date"];
    .qunit.assertEquals[q`market_data;select from f`market_data where source_time<hi;"the window's books, half-open: the one at its end is not in it"];
    .qunit.assertEquals[q`books_before;f`books_before;"the hour before the window: the 09:59 book"];
    .qunit.assertEquals[.qpipe.source.hdb_vol_book.rows[hi+0D00:00:01;hi+0D00:59;.qetl.io.partition_span[hi+0D00:00:01;hi+0D00:59];.qetl.io.hdb_dates];0#f`market_data;"the book an hour on is in neither"]};

/ #3102: the look-back and the window are one read, and the date padding stops at the day of the window's last
/ nanosecond. A book stamped just before midnight but filed (by receipt) on the next day is still found, either side
/ of a window that ends at midnight or starts just after it.
.qt.qpipe.job.hdb_vol_measure_backfill.test_one_read_finds_books_filed_a_day_after_their_stamp:{[t]
    f:.qpipe.source.hdb_vol_book.fixture[];
    one:{[f;st;dt] update source_time:st, date:dt from 1#f`books_before};
    b:(one[f;2026.09.17D23:59:59.900000000;2026.09.18]),
      (one[f;2026.09.17D22:30:00;2026.09.17]),
      (one[f;2026.09.18D00:00:00.100000000;2026.09.18]),
      (one[f;2026.09.18D23:59:59.900000000;2026.09.19]),
      (one[f;2026.09.16D00:00:00;2026.09.16]);
    `market_data set b;
    / a window that ends at midnight: the 23:59:59.9 book is in it, though filed on the 18th
    q:.qpipe.source.hdb_vol_book.query[{value x};2026.09.17D23:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[q[`market_data]`source_time;enlist 2026.09.17D23:59:59.900000000;"the late-filed book is in the window"];
    .qunit.assertEquals[q[`books_before]`source_time;enlist 2026.09.17D22:30:00;"the look-back is the hour before, and only it"];
    / a window the next day: the 17th's late-filed book is in the hour before it, the 18th's own are in it
    q:.qpipe.source.hdb_vol_book.query[{value x};2026.09.18D00:00:00;2026.09.19D00:00:00];
    .qunit.assertEquals[q[`market_data]`source_time;2026.09.18D00:00:00.100000000 2026.09.18D23:59:59.900000000;"both books of the 18th, the one filed on the 19th too"];
    .qunit.assertEquals[q[`books_before]`source_time;enlist 2026.09.17D23:59:59.900000000;"before the window: the hour's book filed on the 18th"];
    / the same rows the two reads of the window and the look-back returned
    lo:2026.09.18D00:00:00; hi:2026.09.19D00:00:00;
    .qunit.assertEquals[q`market_data;.qpipe.source.hdb_vol_book.rows[lo;hi;.qetl.io.partition_span[lo;hi];.qetl.io.hdb_dates];"the window is what its own read returns"];
    .qunit.assertEquals[q`books_before;.qpipe.source.hdb_vol_book.rows[lo-.qpipe.source.hdb_vol_book.reach[];lo;.qetl.io.partition_span[lo-.qpipe.source.hdb_vol_book.reach[];lo];.qetl.io.hdb_dates];"and the look-back is what its own read returns"];
    delete market_data from `.};

/ The twin's example is the cut written out by hand; the worker's series must be that, on the source's own fixture.
.qt.qpipe.job.hdb_vol_measure_backfill.test_the_series_on_the_fixture_is_the_example_worked_by_hand:{[t]
    f:.qpipe.source.hdb_vol_book.fixture[];
    want:.qpipe.job.hdb_vol_measure_backfill.example_expected[];
    .qunit.assertTrue[0<count want;"the example has rows"];
    .qunit.assertEquals[.qpipe.job.hdb_vol_measure_backfill.series[f`market_data;f`books_before];want;"the series is the example, row for row"]};

/ The vol sources read a look-back before the window and declare it, or -max_read_span counts only the window (#3129).
.qt.qpipe.job.hdb_vol_measure_backfill.test_the_vol_sources_declare_their_read_margin:{[t]
    .qunit.assertEquals[.qetl.source.read_margin `hdb_vol_book;.qpipe.source.hdb_vol_book.reach[];"its look-back"];
    .qunit.assertEquals[.qetl.source.read_margin `hdb_vol_history;(.qpipe.source.hdb_vol_history.days-1)*1D;"the days before the window"];}
