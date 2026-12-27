/ test_hdb_vol_measure_trades_backfill.q - the bounded twin of vol_measure_trades1 (.qt.qpipe.job.hdb_vol_measure_trades_backfill, #3064).
/ .
/ The sibling of test_hdb_vol_measure_backfill.q for the trade feed: the live job tick by tick, the worker over an aligned hour through the source's
/ fixture, the same rows row for row - and the twin is the `trade partition of the table it shares with the book feed.

.qt.qpipe.job.hdb_vol_measure_trades_backfill.t0:2026.09.17D10:00:00
.qt.qpipe.job.hdb_vol_measure_trades_backfill.clock:.qt.qpipe.job.hdb_vol_measure_trades_backfill.t0
.qt.qpipe.job.hdb_vol_measure_trades_backfill.sent:()
.qt.qpipe.job.hdb_vol_measure_trades_backfill.saved:()
.qt.qpipe.job.hdb_vol_measure_trades_backfill.scn:()
.qt.qpipe.job.hdb_vol_measure_trades_backfill.orig:()

.qt.qpipe.job.hdb_vol_measure_trades_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

/ Two minutes of trades a second apart on two venues of X and one of Y, the price on the library tests' walk, the aggressor and size varying; and a
/ trade before them for the lookback to find.
.qt.qpipe.job.hdb_vol_measure_trades_backfill.scenario:{[]
    one:{[sym;venue;base;lag;n]
        ([] source_time:2026.09.17D10:00:00.000000000+1000000000*til n; venue:n#venue; sym:n#sym; side:n#1 -1 1;
            price:base+0.25f*n#(lag rotate 0 1 2 1 0 -1 0 1 3 2 4 3 3 2 0 -2); size:n#1 2 0.5 3f;
            trade_id:(string[sym],"-"),/:string til n; time:2026.09.17D10:00:00.000000000+1000000000*til n)};
    `source_time xasc (one[`X;`V1;100f;0;120]),(one[`X;`V2;100.1;3;120]),one[`Y;`V1;50f;5;120]}

.qt.qpipe.job.hdb_vol_measure_trades_backfill.before:{[]
    ([] source_time:enlist 2026.09.17D09:50:00; venue:enlist `V1; sym:enlist `X; side:enlist 1; price:enlist 99.5; size:enlist 1f; trade_id:enlist "b0"; time:enlist 2026.09.17D09:50:00)}

.qt.qpipe.job.hdb_vol_measure_trades_backfill.tick_to:{[o;lo;a]
    rows:select from o where time>lo, time<=a;
    if[count rows; .qpipe.job.vol_measure_trades.on_batch[`crypto_public_trades;rows]];
    `.qt.qpipe.job.hdb_vol_measure_trades_backfill.clock set a;
    .qpipe.job.vol_measure_trades.evaluate a}

.qt.qpipe.job.hdb_vol_measure_trades_backfill.live:{[o;from_ts;to_ts]
    p:.qpipe.transform.vol_measure.period;
    `.qt.qpipe.job.hdb_vol_measure_trades_backfill.saved set (.qpipe.job.vol_measure_trades.now;.qetl.job.stream.rolling.zone_offset);
    .qetl.job.stream.reset `vol_measure_trades;
    `.qpipe.job.vol_measure_trades.now set {[] .qt.qpipe.job.hdb_vol_measure_trades_backfill.clock};
    `.qetl.job.stream.rolling.zone_offset set {[] 0D};
    `.qt.qpipe.job.hdb_vol_measure_trades_backfill.sent set ();
    .qetl.job.stream.wire[`vol_measure_trades;{[t;x] .qt.qpipe.job.hdb_vol_measure_trades_backfill.sent,:enlist x; count x}];
    pts:from_ts+(p*til `long$(to_ts-from_ts)%p);
    {[o;pts;i] .qt.qpipe.job.hdb_vol_measure_trades_backfill.tick_to[o;$[i=0;-0Wp;pts i-1];pts i]}[o;pts] each til count pts;
    out:raze .qt.qpipe.job.hdb_vol_measure_trades_backfill.sent;
    `.qpipe.job.vol_measure_trades.now set .qt.qpipe.job.hdb_vol_measure_trades_backfill.saved 0;
    `.qetl.job.stream.rolling.zone_offset set .qt.qpipe.job.hdb_vol_measure_trades_backfill.saved 1;
    .qetl.job.stream.reset `vol_measure_trades;
    select from out where as_of>=from_ts, as_of<to_ts}

.qt.qpipe.job.hdb_vol_measure_trades_backfill.fixture_fn:{[] `crypto_public_trades`trades_before!(.qt.qpipe.job.hdb_vol_measure_trades_backfill.scn;.qt.qpipe.job.hdb_vol_measure_trades_backfill.before[])}

.qt.qpipe.job.hdb_vol_measure_trades_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status-vol-twin"];
    system"mkdir -p build/test-status-vol-twin";
    }

.qt.qpipe.job.hdb_vol_measure_trades_backfill.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status-vol-twin"];
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_VOL_TRADES;""];
    .qetl.job.bounded.state.release_lock `hdb_vol_measure_trades_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_vol_measure_trades_backfill;
    `vol_measure set 0#.qetl.plant.shape `vol_measure;
    `.qt.qpipe.job.hdb_vol_measure_trades_backfill.scn set .qt.qpipe.job.hdb_vol_measure_trades_backfill.scenario[];
    `.qpipe.transform.vol_measure.buckets set enlist[`X]!enlist 3f;
    `.qt.qpipe.job.hdb_vol_measure_trades_backfill.orig set (.qetl.source.def `hdb_vol_trades)`fixture;
    .qt.support.set_field[`.qetl.source.sources;`hdb_vol_trades;`fixture;.qt.qpipe.job.hdb_vol_measure_trades_backfill.fixture_fn];
    }

.qt.qpipe.job.hdb_vol_measure_trades_backfill.tearDown_release:{[]
    .qt.support.set_field[`.qetl.source.sources;`hdb_vol_trades;`fixture;.qt.qpipe.job.hdb_vol_measure_trades_backfill.orig];
    `.qpipe.transform.vol_measure.buckets set (`symbol$())!`float$();
    .qpipe.job.hdb_vol_measure_trades_backfill.cleanup[];
    }

.qt.qpipe.job.hdb_vol_measure_trades_backfill.twin:{[from_ts;to_ts]
    .qpipe.job.hdb_vol_measure_trades_backfill.init[.qt.qpipe.job.hdb_vol_measure_trades_backfill.spec_for[`v1;from_ts;to_ts]];
    r:.qpipe.job.hdb_vol_measure_trades_backfill.run[];
    (r;select from (get `vol_measure) where as_of>=from_ts, as_of<to_ts)}

.qt.qpipe.job.hdb_vol_measure_trades_backfill.norm:{[t] `as_of`sym`venue`window`measure xasc select as_of, sym, venue, window, measure, val, model_id, feed from t}

.qt.qpipe.job.hdb_vol_measure_trades_backfill.test_the_twin_is_declared_as_the_trade_partition_of_the_live_jobs_table:{[t]
    d:.qetl.job.bounded.def `hdb_vol_measure_trades_backfill;
    .qunit.assertEquals[(d`dataset;d`width;d`align;d`window_column);(`vol_measure;0D01;0D01;`as_of);"the live table, one aligned hour, cleared on as_of"];
    .qunit.assertEquals[(d`twin_of;d`partition;d`partition_column);(`vol_measure_trades;`trade;`feed);"the trade feed's partition"];
    .qunit.assertEquals[first .qetl.uptime.twins `vol_measure_trades;`hdb_vol_measure_trades_backfill;"uqs job gaps names it for the trade job"];
    .qunit.assertEquals[.qpipe.source.hdb_vol_trades.complete_through[{2026.09.17D10:00:25}];2026.09.17D10:00:25;"complete through the newest trade the HDB holds"]};

.qt.qpipe.job.hdb_vol_measure_trades_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    from_ts:.qt.qpipe.job.hdb_vol_measure_trades_backfill.t0;
    to_ts:.qt.qpipe.job.hdb_vol_measure_trades_backfill.t0+0D01;
    o:.qt.qpipe.job.hdb_vol_measure_trades_backfill.before[],.qt.qpipe.job.hdb_vol_measure_trades_backfill.scn;
    lv:.qt.qpipe.job.hdb_vol_measure_trades_backfill.norm[.qt.qpipe.job.hdb_vol_measure_trades_backfill.live[o;from_ts;to_ts]];
    tw:.qt.qpipe.job.hdb_vol_measure_trades_backfill.twin[from_ts;to_ts];
    .qunit.assertEquals[(tw 0)`state;`completed;"the worker ran"];
    .qunit.assertTrue[(count lv)>500;"a real series"];
    .qunit.assertEquals[distinct lv`feed;enlist `trade;"all from the trade feed"];
    .qunit.assertTrue[`volume_rv in lv`measure;"with the declared bucket, volume_rv is part of the comparison"];
    .qunit.assertEquals[count .qt.qpipe.job.hdb_vol_measure_trades_backfill.norm tw 1;count lv;"as many rows"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_vol_measure_trades_backfill.norm[tw 1];lv;"the same series, row for row, to the last digit"]};

.qt.qpipe.job.hdb_vol_measure_trades_backfill.test_rerunning_a_window_replaces_its_rows_and_leaves_the_book_feeds_alone:{[t]
    f:.qt.qpipe.job.hdb_vol_measure_trades_backfill.t0;
    book_row:([] time:enlist f+0D00:00:30; sym:enlist `X; venue:enlist `LP_A; window:enlist 0D00:05; as_of:enlist f+0D00:00:30; measure:enlist `rv; val:enlist 1f; model_id:enlist `; feed:enlist `book);
    `vol_measure set (get `vol_measure),book_row;
    .qt.qpipe.job.hdb_vol_measure_trades_backfill.twin[f;f+0D01];
    n:count get `vol_measure;
    .qt.qpipe.job.hdb_vol_measure_trades_backfill.twin[f;f+0D01];
    .qunit.assertEquals[count get `vol_measure;n;"same count after a second run"];
    .qunit.assertEquals[count select from (get `vol_measure) where feed=`book;1;"the book feed's row in the window is untouched: the twin is the trade partition"]};

/ With the worker's own strategy: trades filed under a venue since corrected leave no row, the book feed's are not this worker's, and a
/ venue whose trades are not there any more keeps its rows.
.qt.qpipe.job.hdb_vol_measure_trades_backfill.test_a_corrected_venue_goes_and_a_missing_one_stays:{[t]
    f:.qt.qpipe.job.hdb_vol_measure_trades_backfill.t0;
    x:.qt.qpipe.job.hdb_vol_measure_trades_backfill.scn;
    v:first x`venue;
    book:([] time:enlist f+0D00:00:30; sym:enlist `X; venue:enlist v; window:enlist 0D00:05; as_of:enlist f+0D00:00:30; measure:enlist `rv; val:enlist 1f; model_id:enlist `; feed:enlist `book);
    `vol_measure set (get `vol_measure),book;
    run:{[f;x]
        .qetl.cfg.set_layers[()!();()!();()!()]; .qt.support.reset_coverage_ledger[];
        `.qt.qpipe.job.hdb_vol_measure_trades_backfill.scn set x;
        .qt.qpipe.job.hdb_vol_measure_trades_backfill.twin[f;f+0D01];
        select from (get `vol_measure) where feed=`trade}[f];
    before:.qt.qpipe.job.hdb_vol_measure_trades_backfill.before[];
    was:run x;
    .qunit.assertTrue[v in was`venue;"the venue has rows"];
    now:run delete from x where venue=v;
    .qunit.assertEquals[count now;count was;"a venue whose trades are gone keeps its rows"];
    `vol_measure set book;
    run x:select from x where venue=v;
    if[not v in before`venue;
        now:run update venue:`V_NEW from x;
        .qunit.assertFalse[v in now`venue;"a corrected venue does not"]];
    .qunit.assertEquals[exec count i from (get `vol_measure) where feed=`book;1;"and the book feed's row is untouched"]};

.qt.qpipe.job.hdb_vol_measure_trades_backfill.test_the_quality_check_refuses_rows_a_trade_twin_cannot_have_made:{[t]
    ok:([] sym:enlist `X; venue:enlist `V1; window:enlist 0D00:05; as_of:enlist 2026.09.17D10:00:30; measure:enlist `trade_rate; val:enlist 1f; model_id:enlist `; feed:enlist `trade);
    .qunit.assertEquals[count .qpipe.job.hdb_vol_measure_trades_backfill.quality_check ok;0;"a trade row is fine"];
    .qunit.assertEquals[first (.qpipe.job.hdb_vol_measure_trades_backfill.quality_check update feed:`book from ok)`check;`consistent_rows;"a book row is not"];
    .qunit.assertEquals[first (.qpipe.job.hdb_vol_measure_trades_backfill.quality_check update model_id:`vol_model_x from ok)`check;`consistent_rows;"nor is a fitted one"]};

/ The source against the HDB's crypto_public_trades, held in memory with its `date`: the window half-open, the hour before it as
/ trades_before, the declared columns and no `date`, and a trade outside both left out.
.qt.qpipe.job.hdb_vol_measure_trades_backfill.test_the_source_reads_the_window_and_the_hour_before_it_from_the_hdb:{[t]
    f:.qpipe.source.hdb_vol_trades.fixture[];
    all_:(f`trades_before),f`crypto_public_trades;
    later:update source_time:source_time+0D01 from -1#all_;
    `crypto_public_trades set update date:`date$source_time from all_,later;
    lo:2026.09.17D10:00:00;
    hi:2026.09.17D10:00:39;
    q:.qpipe.source.hdb_vol_trades.query[{value x};lo;hi];
    .qunit.assertEquals[key q;`crypto_public_trades`trades_before;"the window and the hour before it"];
    .qunit.assertEquals[cols q`crypto_public_trades;.qpipe.source.hdb_vol_trades.columns;"the declared columns, without the partition's date"];
    .qunit.assertEquals[q`crypto_public_trades;select from f`crypto_public_trades where source_time<hi;"the window's trades, half-open"];
    .qunit.assertEquals[q`trades_before;f`trades_before;"the hour before the window"];
    .qunit.assertEquals[.qpipe.source.hdb_vol_trades.rows[hi+0D00:00:01;hi+0D00:59;.qetl.io.partition_span[hi+0D00:00:01;hi+0D00:59];.qetl.io.hdb_dates];0#f`crypto_public_trades;"the trade an hour on is in neither"]};

/ The twin's example is the cut written out by hand; the worker's series must be that, on the source's own fixture.
.qt.qpipe.job.hdb_vol_measure_trades_backfill.test_the_series_on_the_fixture_is_the_example_worked_by_hand:{[t]
    f:.qpipe.source.hdb_vol_trades.fixture[];
    want:.qpipe.job.hdb_vol_measure_trades_backfill.example_expected[];
    .qunit.assertTrue[0<count want;"the example has rows"];
    .qunit.assertEquals[.qpipe.job.hdb_vol_measure_trades_backfill.series[f`crypto_public_trades;f`trades_before];want;"the series is the example, row for row"]};

.qt.qpipe.job.hdb_vol_measure_trades_backfill.test_the_facts_count_the_grid_points_syms_and_measures:{[t]
    f:.qpipe.job.hdb_vol_measure_trades_backfill.facts ([] as_of:2#2026.09.17D10:00:30; sym:`X`Y; measure:`m`m);
    .qunit.assertEquals[f;`as_ofs`syms`measures!1 2 1j;"counted as longs"];
    e:.qpipe.job.hdb_vol_measure_trades_backfill.facts ([] as_of:`timestamp$(); sym:`symbol$(); measure:`symbol$());
    .qunit.assertEquals[e;(enlist `span)!enlist "empty window";"an empty window says so"]};
