/ test_hdb_exec_benchmark_trades_backfill.q - the bounded twin of exec_benchmark_trades1 (.qt.qpipe.job.hdb_exec_benchmark_trades_backfill, #3067).
/ .
/ A twin re-derives what the live job publishes, so the main test runs BOTH over one scenario - the live job through its own horizon kind, the worker over a
/ day through the source's fixture - and requires the same rows, row for row. The scenario has two venues of one sym, a second sym, a print with no aggressor
/ and a print that has no books near it, so what is dropped, what is judged and what has no value are all in the comparison.

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.t0:2026.09.17D10:00:00
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.day:2026.09.17D00:00:00
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.sent:()
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.orig:()
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.scn:()
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.dir:"build/test-status-exec-benchmark-twin"

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

/ ------------------------------------------------------------------- THE SCENARIO

/ A book every two seconds for five minutes on one venue of one sym: the mid on the library tests' walk from `base`, shifted by `lag` steps, a spread that varies.
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.books_of:{[sym;venue;base;lag]
    n:151;
    mid:base+0.01*n#(lag rotate 0 1 2 1 0 -1 0 1 3 2 4 3 3 2 0 -2);
    half:0.005*n#1 2 1 3f;
    / a venue's books are off the others' by a few milliseconds: two books of a sym stamped the same instant have no order
    shift:5000000*(`V1`V2)?venue;
    ([] source_time:2026.09.17D10:00:00.000000000+shift+2000000000*til n; sym:n#sym; venue:n#venue; bid:mid-half; ask:mid+half; clock:n#`venue)}

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.scenario:{[]
    b:`source_time xasc raze (.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.books_of .) each ((`X;`V1;100f;0);(`X;`V2;100.01;3);(`Y;`V1;50f;5));
    b}

/ Prints every seven seconds from 10:00:10 on X (V1 and V2 alternating) and Y, the aggressor alternating, one print with no aggressor, and one on a sym
/ no book has ever quoted, which has nothing to be judged against and so no row.
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.prints:{[]
    n:12;
    t:2026.09.17D10:00:10.000000000+7000000000*til n;
    x:([] source_time:t; venue:n#`V1`V2; sym:n#`X; side:n#1 -1; price:100f+0.01*n#3 1 4 1 5 9 2 6; size:n#1 2 0.5 3f; trade_id:{"x",string x} each til n);
    y:([] source_time:t+0D00:00:01; venue:n#`V1; sym:n#`Y; side:n#-1 1; price:50f+0.01*n#2 7 1 8; size:n#1f; trade_id:{"y",string x} each til n);
    none:([] source_time:enlist 2026.09.17D10:00:30; venue:enlist `V1; sym:enlist `X; side:enlist 0; price:enlist 100f; size:enlist 1f; trade_id:enlist "noagg");
    unbooked:([] source_time:enlist 2026.09.17D10:01:00; venue:enlist `V1; sym:enlist `Z; side:enlist 1; price:enlist 10f; size:enlist 1f; trade_id:enlist "unbooked");
    `source_time xasc x,y,none,unbooked}

/ ------------------------------------------------------------------- THE LIVE JOB

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.live:{[books;prints]
    .qetl.job.stream.reset `exec_benchmark_trades;
    `.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.sent set ();
    .qetl.job.stream.wire[`exec_benchmark_trades;{[t;x] .qt.qpipe.job.hdb_exec_benchmark_trades_backfill.sent,:enlist x; count x}];
    .qpipe.job.exec_benchmark_trades.on_batch[`market_data;update time:source_time+0D00:00:00.1 from books];
    .qpipe.job.exec_benchmark_trades.on_batch[`crypto_public_trades;update time:source_time+0D00:00:00.2 from prints];
    .qpipe.job.exec_benchmark_trades.score_ready 2026.09.17D10:10:00;
    out:raze .qt.qpipe.job.hdb_exec_benchmark_trades_backfill.sent;
    .qetl.job.stream.reset `exec_benchmark_trades;
    out}

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.fixture_fn:{[] `crypto_public_trades`market_data!(.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.prints[];.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.scn)}

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.dir];
    system"mkdir -p ",.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.dir;
    }

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.dir];
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_EXEC_BENCHMARK_TRADES;""];
    .qetl.job.bounded.state.release_lock `hdb_exec_benchmark_trades_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_exec_benchmark_trades_backfill;
    `exec_benchmark set 0#.qetl.plant.shape `exec_benchmark;
    `.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.scn set .qt.qpipe.job.hdb_exec_benchmark_trades_backfill.scenario[];
    `.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.orig set (.qetl.source.def `hdb_exec_benchmark_trades)`fixture;
    .qt.support.set_field[`.qetl.source.sources;`hdb_exec_benchmark_trades;`fixture;.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.fixture_fn];
    }

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.tearDown_release:{[]
    .qt.support.set_field[`.qetl.source.sources;`hdb_exec_benchmark_trades;`fixture;.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.orig];
    .qpipe.job.hdb_exec_benchmark_trades_backfill.cleanup[];
    }

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.twin:{[from_ts;to_ts]
    .qpipe.job.hdb_exec_benchmark_trades_backfill.init[.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.spec_for[`v1;from_ts;to_ts]];
    r:.qpipe.job.hdb_exec_benchmark_trades_backfill.run[];
    (r;get `exec_benchmark)}

/ The rows in a canonical order, less `time`, which is the plant's live and the print's plus the horizon for the twin.
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.norm:{[t]
    r:select trade_time, sym, venue, feed, trade_id, parent_id, level, judged, benchmark, val, unit, model_id from t;
    r iasc flip (r`trade_time;string r`sym;string r`venue;r`trade_id;string r`benchmark)}

/ ------------------------------------------------------------------- THE TESTS

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_the_twin_is_declared_as_the_trade_partition_of_the_live_jobs_table:{[t]
    d:.qetl.job.bounded.def `hdb_exec_benchmark_trades_backfill;
    .qunit.assertEquals[(d`dataset;d`width;d`window_column);(`exec_benchmark;1D;`trade_time);"the live table, a day, cleared on the print's own stamp"];
    .qunit.assertEquals[(d`twin_of;d`partition;d`partition_column);(`exec_benchmark_trades;`trade;`feed);"the print feed's partition"];
    .qunit.assertEquals[d`target_key;`feed`venue`sym`trade_id`benchmark;"a judgement's key"];
    .qunit.assertEquals[first .qetl.uptime.twins `exec_benchmark_trades;`hdb_exec_benchmark_trades_backfill;"uqs job gaps names it for the print job"];
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_trades.complete_through[{2026.09.17D10:00:25}];2026.09.17D09:59:25;"complete through the books reach, less the reversion's furthest horizon (a minute): the prints reach no further"]};

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    sc:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.scn;
    lv:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.norm .qt.qpipe.job.hdb_exec_benchmark_trades_backfill.live[sc;.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.prints[]];
    r:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.twin[.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.day;.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.day+1D];
    .qunit.assertEquals[(r 0)`state;`completed;"the worker ran"];
    tw:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.norm r 1;
    .qunit.assertTrue[(count lv)>60;"a real series"];
    .qunit.assertEquals[distinct lv`feed;enlist `trade;"all from the print feed"];
    .qunit.assertEquals[distinct lv`level;enlist `market;"prints are judged at market"];
    .qunit.assertFalse["noagg" in lv`trade_id;"a print with no aggressor is not judged"];
    .qunit.assertFalse["unbooked" in lv`trade_id;"a print no book has ever quoted has no row: nothing is guessed"];
    .qunit.assertEquals[count tw;count lv;"as many rows"];
    .qunit.assertEquals[tw;lv;"the same judgements, row for row, to the last digit"]};

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_rerunning_a_window_replaces_its_rows_and_leaves_the_fill_feeds_alone:{[t]
    f:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.day;
    fill_row:([] time:enlist f+0D10:00:30; trade_time:enlist f+0D10:00:20; sym:enlist `X; venue:enlist `V1; feed:enlist `fill; trade_id:enlist "f1"; parent_id:enlist ""; level:enlist `fill; judged:enlist `market; benchmark:enlist `mid_at_trade; val:enlist 1f; unit:enlist `price; model_id:enlist `);
    `exec_benchmark set (get `exec_benchmark),fill_row;
    .qt.qpipe.job.hdb_exec_benchmark_trades_backfill.twin[f;f+1D];
    n:count get `exec_benchmark;
    .qt.qpipe.job.hdb_exec_benchmark_trades_backfill.twin[f;f+1D];
    .qunit.assertEquals[count get `exec_benchmark;n;"same count after a second run"];
    .qunit.assertEquals[count select from (get `exec_benchmark) where feed=`fill;1;"the fill feed's row in the window is untouched: the twin is the trade partition"]};

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_the_quality_check_refuses_rows_a_print_twin_cannot_have_made:{[t]
    ok:([] trade_time:enlist 2026.09.17D10:00:10; sym:enlist `X; venue:enlist `V1; feed:enlist `trade; trade_id:enlist "x0"; parent_id:enlist ""; level:enlist `market; judged:enlist `market; benchmark:enlist `mid_at_trade; val:enlist 100f; unit:enlist `price; model_id:enlist `);
    .qunit.assertEquals[count .qpipe.job.hdb_exec_benchmark_trades_backfill.quality_check ok;0;"a print row is fine"];
    .qunit.assertEquals[first (.qpipe.job.hdb_exec_benchmark_trades_backfill.quality_check update feed:`fill from ok)`check;`consistent_rows;"a fill row is not"];
    .qunit.assertEquals[first (.qpipe.job.hdb_exec_benchmark_trades_backfill.quality_check update val:0n from ok)`check;`consistent_rows;"nor is a null"];
    .qunit.assertEquals[first (.qpipe.job.hdb_exec_benchmark_trades_backfill.quality_check update level:`market, judged:`parent from ok)`check;`consistent_rows;"nor one judged above what it is"];
    .qunit.assertEquals[first (.qpipe.job.hdb_exec_benchmark_trades_backfill.quality_check update model_id:`exec_cost_model_x from ok)`check;`consistent_rows;"nor a fitted one"]};

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_a_window_with_prints_and_no_books_is_not_ready:{[t]
    f:.qpipe.source.hdb_exec_benchmark_trades.fixture[];
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_trades.ready[f;2026.09.17D00:00;2026.09.18D00:00];();"the fixture has both"];
    none:@[f;`market_data;:;0#f`market_data];
    .qunit.assertEquals[count .qpipe.source.hdb_exec_benchmark_trades.ready[none;2026.09.17D00:00;2026.09.18D00:00];1;"every row would be empty, and coverage would keep that"];
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_trades.ready[@[f;`crypto_public_trades;:;0#f`crypto_public_trades];2026.09.17D00:00;2026.09.18D00:00];();"no prints, nothing to judge"]};

/ --- the live path, against a stand-in HDB ----------------------------------------------------

/ A handle that runs each query here.
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.hdb:{[msg] value msg}

/ The HDB's two tables as it holds them: date-partitioned, market_data carrying its market.
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.with_hdb:{[f]
    had:{[nm] $[nm in key `.; (1b;get nm); (0b;::)]} each `crypto_public_trades`market_data;
    `crypto_public_trades set update date:`date$source_time from .qpipe.source.hdb_exec_benchmark_trades.raw_trades[];
    `market_data set .qt.support.stand_in_market_data update market:`crypto from .qpipe.source.hdb_exec_benchmark_trades.raw_market_data[];
    r:@[f;::;{[e] `threw,e}];
    {[nm;k] $[first k; nm set last k; ![`.;();0b;enlist nm]]}'[`crypto_public_trades`market_data;had];
    r}

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_the_query_reads_the_prints_and_only_the_books_they_are_judged_against:{[t]
    r:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.with_hdb {.qpipe.source.hdb_exec_benchmark_trades.query[.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.hdb;2026.09.17D00:00:00;2026.09.18D00:00:00]};
    f:.qpipe.source.hdb_exec_benchmark_trades.fixture[];
    .qunit.assertEquals[(r`crypto_public_trades)`trade_id;("t1";"t2";"t3";"t5");"the prints of the window, but not the one with no aggressor"];
    .qunit.assertTrue[((count r`market_data)>0) and (count r`market_data)<=count f`market_data;"books, and no more than the HDB holds: those read at the instants the benchmarks ask about"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_exec_benchmark_trades;r];"and both inputs in their contracts' shape"];
    from_read:.qpipe.transform.exec_benchmark.trade_rows[r`crypto_public_trades;r`market_data];
    from_all:.qpipe.transform.exec_benchmark.trade_rows[r`crypto_public_trades;f`market_data];
    .qunit.assertTrue[(count from_all)>0;"a real series"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.norm from_read;.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.norm from_all;"judged against the books the query read, the prints have the values they have against every book"];
    none:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.with_hdb {.qpipe.source.hdb_exec_benchmark_trades.query[.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.hdb;2026.09.19D00:00:00;2026.09.20D00:00:00]};
    .qunit.assertEquals[(count none`crypto_public_trades;count none`market_data);(0;0);"a window with no prints reads no books"]};

/ The scenario's books with a venue's side withdrawn now and then: every other book of V2 on X (not its first) has no bid, so the venue's latest book is often one-sided
/ and its previous one (two seconds before) is two-sided.
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.withdrawn:{[]
    b:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.scenario[];
    ix:exec i from b where sym=`X, venue=`V2;
    update bid:0n from b where i in ix where 1=(til count ix) mod 2}

/ The same scenario with every other book of V2 on X sent without its stamp: market_data files it on the `receipt clock, which the live job drops.
.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.unstamped:{[]
    b:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.scenario[];
    ix:exec i from b where sym=`X, venue=`V2;
    update clock:`receipt from b where i in ix where 1=(til count ix) mod 2}

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.read_as_live:{[b;what]
    had:{[nm] $[nm in key `.; (1b;get nm); (0b;::)]} each `crypto_public_trades`market_data;
    `crypto_public_trades set update date:`date$source_time from .qpipe.source.hdb_exec_benchmark_trades.raw_trades[];
    `market_data set .qt.support.stand_in_market_data update market:`crypto from b;
    r:@[{.qpipe.source.hdb_exec_benchmark_trades.query[.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.hdb;2026.09.17D00:00:00;2026.09.18D00:00:00]};::;{[e] `threw,e}];
    {[nm;k] $[first k; nm set last k; ![`.;();0b;enlist nm]]}'[`crypto_public_trades`market_data;had];
    .qunit.assertTrue[99h=type r;"the query ran"];
    from_read:.qpipe.transform.exec_benchmark.trade_rows[r`crypto_public_trades;r`market_data];
    from_all:.qpipe.transform.exec_benchmark.trade_rows[r`crypto_public_trades;b];
    .qunit.assertTrue[(count from_all)>0;"a real series"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.norm from_read;.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.norm from_all;what]}

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_a_venue_with_a_withdrawn_side_is_read_through_its_last_two_sided_book:{[t]
    b:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.withdrawn[];
    .qunit.assertTrue[0<sum null b`bid;"the scenario has one-sided books"];
    .qt.qpipe.job.hdb_exec_benchmark_trades_backfill.read_as_live[b;"the twin judges a print against each venue's last two-sided book, as the live job does"]};

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_a_venue_that_sent_a_book_without_its_stamp_is_read_through_its_last_stamped_book:{[t]
    b:.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.unstamped[];
    .qunit.assertTrue[`receipt in b`clock;"the scenario has books on the receipt clock"];
    .qt.qpipe.job.hdb_exec_benchmark_trades_backfill.read_as_live[b;"the twin judges a print against each venue's last book on the venue's clock, as the live job does"]};

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_complete_through_is_the_books_reach_less_the_furthest_horizon_and_never_a_wrapped_instant:{[t]
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_trades.complete_through[{2026.09.17D12:00:00}];2026.09.17D12:00:00-0D00:01:00;"the books' reach less the minute the reversion reads on; the prints reach as far"];
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_trades.complete_through[{-0Wp}];-0Wp;"an HDB with no books vouches for nothing, not a far-future instant"]};

.qt.qpipe.job.hdb_exec_benchmark_trades_backfill.test_the_declared_examples_hold_and_the_expected_rows_are_the_dispatchers:{[t]
    .qunit.assertTrue[all (.qetl.transform.verify `hdb_exec_benchmark_trades)`passed;"the twin's examples hold"];
    live:.qpipe.job.exec_benchmark_trades.example_expected[];
    .qunit.assertEquals[distinct live`benchmark;`mid_at_trade`spread_capture`best_venue`consolidated_mid`reversion;"the live example expects every benchmark of the set for the print"];
    twin:.qetl.transform.registry `hdb_exec_benchmark_trades;
    .qunit.assertEquals[((first twin`examples)`expected)`time;(live`trade_time)+.qpipe.transform.exec_benchmark.horizon[];"the twin's example is the live one with the horizon added to its time"]};
