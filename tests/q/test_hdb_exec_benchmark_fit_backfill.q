/ test_hdb_exec_benchmark_fit_backfill.q - the daily fit of the pre-trade cost model (.qt.qpipe.job.hdb_exec_benchmark_fit_backfill, #3067).
/ .
/ The worker fits with the library's own .qf.exec.bench_pretrade_cost_fit, so what is held here is the assembly: which syms are fitted, on what span; that the stored
/ snapshot IS the library's fit; that a fit reaches the judging only by its end; that a value computed under it is the dispatcher's with those coefficients; and that a day
/ with nothing to fit publishes nothing.

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.dir:"build/test-status-exec-benchmark-fit"
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day:2026.09.17D00:00:00

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.dir];
    system"mkdir -p ",.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.dir;
    }

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.dir];
    .qt.support.reset_coverage_ledger[];
    .qt.support.reset_snapshots[];
    .qetl.cfg.reset[];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_EXEC_BENCHMARK_HISTORY;""];
    .qetl.job.bounded.state.release_lock `hdb_exec_benchmark_fit_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_exec_benchmark_fit_backfill;
    `exec_benchmark_fit set 0#.qetl.plant.shape `exec_benchmark_fit;
    `.qpipe.job.hdb_exec_benchmark_fit_backfill.fitted set (`symbol$())!();
    `.qpipe.transform.exec_benchmark.sigmas set enlist[`X]!enlist 0.002;
    `.qpipe.transform.exec_benchmark.volumes set enlist[`X]!enlist 1000f;
    .qpipe.transform.exec_benchmark.reload[];
    }

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.tearDown_release:{[]
    `.qpipe.transform.exec_benchmark.sigmas set (`symbol$())!`float$();
    `.qpipe.transform.exec_benchmark.volumes set (`symbol$())!`float$();
    .qpipe.job.hdb_exec_benchmark_fit_backfill.cleanup[];
    .qt.support.reset_snapshots[];
    .qpipe.transform.exec_benchmark.reload[];
    }

/ The worker over the fixture's day, and what it wrote.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day:{[]
    d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
    .qpipe.job.hdb_exec_benchmark_fit_backfill.init[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.spec_for[`v1;d;d+1D]];
    r:.qpipe.job.hdb_exec_benchmark_fit_backfill.run[];
    .qpipe.transform.exec_benchmark.reload[];
    (r;get `exec_benchmark_fit)}

/ The fills the library would be given for the fixture's key, written in its vocabulary by hand: every fill of the two days, placed three seconds before it was filled, a
/ buy or a sell, with the books as the library's book.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.history:{[]
    f:.qpipe.source.hdb_exec_benchmark_history.fixture[];
    e:`source_time xasc (f`history_before),f`executions;
    t:([] time:e`source_time; sym:e`sym; venue:e`venue; price:e`price; size:e`size; side:e`side; level:`fill; placed_time:(e`source_time)-0D00:00:03);
    b:f`market_data;
    book:`time xasc select time:source_time, sym, venue:venue, mid:0.5*(bid+ask), bid, ask, bid_size:0n, ask_size:0n from b;
    (t;enlist[`book]!enlist book)}

/ ---------------------------------------------------------------- DECLARATION

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_the_worker_is_declared_over_an_aligned_day_into_its_own_table:{[t]
    d:.qetl.job.bounded.def `hdb_exec_benchmark_fit_backfill;
    .qunit.assertEquals[(d`dataset;d`width;d`align;d`window_column);(`exec_benchmark_fit;1D;1D;`time);"exec_benchmark_fit, one aligned day, cleared on time"];
    .qunit.assertEquals[d`target_key;`sym`fit_to;"a fit's key"];
    .qunit.assertEquals[(.qetl.job.bounded.def `hdb_exec_benchmark_fit_backfill)`on_conflict;`upsert;"a re-run replaces the fits it makes, and no other"]};

/ -------------------------------------------------------------------- FITS

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_day_is_fitted_per_declared_sym_and_the_snapshot_is_the_librarys_fit:{[t]
    r:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day[];
    .qunit.assertEquals[(r 0)`state;`completed;"the worker ran"];
    out:r 1;
    d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
    .qunit.assertEquals[count out;1;"one sym declared, one fit"];
    .qunit.assertEquals[(first out`sym;first out`time;first out`fit_to);(`X;d;d+1D);"stamped with the day's start, usable from its end"];
    .qunit.assertEquals[first out`fit_from;d-1D;"on the history from its first fill (the day before included)"];
    .qunit.assertEquals[first out`n_obs;600;"six hundred fills with a placement"];
    h:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.history[];
    lib:.qf.exec.bench_pretrade_cost_fit[h 0;h 1;`sigma`volume!(0.002;1000f)];
    c:.qetl.snapshot.content_of first out`model_id;
    .qunit.assertEquals[(c`sym;c`fit_to);(`X;d+1D);"the snapshot carries its key and its end"];
    .qunit.assertEquals[key c`params;key lib;"the library's own dictionary"];
    .qt.support.assertApprox[value c`params;value lib;1e-9;"the stored coefficients are the library's fit on the same fills"];
    .qt.support.assertApprox[(first out`rmse;first out`r2);(lib`rmse;lib`r2);1e-9;"and the row says how well they explain the fills"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_the_fits_reach_the_judging_by_their_end_and_a_value_is_the_dispatchers:{[t]
    .qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day[];
    d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.fit_for[`X`X;(d+0D12;d+1D)]~(`;first exec model_id from get `exec_benchmark_fit);1b;"at noon on the day fitted on the fit (ending at the day's end) is not yet usable; from the end it is"];
    / a refit of an EARLIER day, stored afterwards, does not displace the newer one
    older:`sym`fit_from`fit_to`n_obs`params!(`X;d-2D;d;100;`intercept`spread`impact`nobs`rmse`r2!(9f;9f;9f;100;1f;0.5));
    oid:.qetl.snapshot.record_as[.qetl.snapshot.id_of[`exec_cost_model;older];`exec_cost_model;older;`test;"an older fit, stored later"];
    .qpipe.transform.exec_benchmark.reload[];
    picked:first .qpipe.transform.exec_benchmark.fit_for[enlist `X;enlist d+2D];
    .qunit.assertTrue[not oid=picked;"the fit that ended later wins, not the one stored last"];
    .qunit.assertEquals[(.qetl.snapshot.content_of picked)`fit_to;d+1D;"it is the day's"];
    .qunit.assertEquals[first .qpipe.transform.exec_benchmark.fit_for[enlist `X;enlist d+0D12];oid;"before the day's fit ended, the older one is what there is"];
    / a fill the day after: its pretrade_cost is the dispatcher's with the stored coefficients, tied to the snapshot by model_id
    t0:d+1D+0D10:00:20;
    exe:([] source_time:enlist t0; venue:enlist `V1; sym:enlist `X; side:enlist 1; size:enlist 1.5; price:enlist 100.04; fill_id:enlist "p1"; clock:enlist `venue);
    books:([] source_time:(t0-0D00:00:25;t0-0D00:00:15;t0-0D00:00:05); sym:3#`X; venue:3#`V1; bid:99.995 99.994 99.996; ask:100.005 100.006 100.004; clock:3#`venue);
    orders:([] fill_id:enlist "p1"; parent_id:enlist ""; placed_time:enlist t0-0D00:00:10; liquidity:enlist `aggressive);
    rows:.qpipe.transform.exec_benchmark.fill_rows[exe;books;orders;0#.qpipe.transform.exec_benchmark.parent_orders_in];
    pre:select from rows where benchmark=`pretrade_cost;
    .qunit.assertEquals[count pre;1;"the fill has a pre-trade cost"];
    .qunit.assertEquals[(first pre`level;first pre`judged;first pre`unit);(`fill;`fill;`bps);"judged at fill level, in bps"];
    .qunit.assertEquals[first pre`model_id;picked;"under the fit that ended before it"];
    tr:([] time:enlist t0; sym:enlist `X; venue:enlist `V1; price:enlist 100.04; size:enlist 1.5; side:enlist 1; level:enlist `fill; placed_time:enlist t0-0D00:00:10);
    book:([] time:books`source_time; sym:books`sym; venue:books`venue; mid:0.5*(books[`bid]+books`ask); bid:books`bid; ask:books`ask; bid_size:3#0n; ask_size:3#0n);
    want:.qf.exec.bench_measure[`pretrade_cost;tr;enlist[`book]!enlist book;`params`sigma`volume!((.qetl.snapshot.content_of picked)`params;0.002;1000f)];
    .qt.support.assertApprox[pre`val;want;1e-12;"the dispatcher's value with the stored coefficients"];
    / a fill before every fit ended has none: never a model fitted on the future
    early:update source_time:source_time-2D from exe;
    r2:.qpipe.transform.exec_benchmark.fill_rows[early;update source_time:source_time-2D from books;update placed_time:placed_time-2D from orders;0#.qpipe.transform.exec_benchmark.parent_orders_in];
    .qunit.assertEquals[count select from r2 where benchmark=`pretrade_cost;0;"a fill a day before the earliest fit ended has no fit to use"];
    .qunit.assertTrue[0<count select from r2 where benchmark=`mid_at_trade;"though the market benchmarks are judged all the same"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_sym_without_a_declared_sigma_and_volume_is_not_fitted:{[t]
    f:.qpipe.source.hdb_exec_benchmark_history.fixture[];
    .qunit.assertEquals[count .qpipe.job.hdb_exec_benchmark_fit_backfill.fits[f`executions;f`history_before;f`fill_orders;f`market_data;0#f`declared];0;
        "the model's inputs are a declaration: with none there is no fit, and no default stands in"];
    / the source reads this process's declarations: a sigma with no volume is not one
    `.qpipe.transform.exec_benchmark.volumes set (`symbol$())!`float$();
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.declared[];.qpipe.source.hdb_exec_benchmark_history.supporting`declared;"X has a sigma and no volume, so it is not declared"];
    r:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.with_hdb {.qpipe.source.hdb_exec_benchmark_history.query[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.hdb;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day+1D]};
    .qunit.assertEquals[(count r`executions;count r`declared);(300;0);"the query reads the fills and no declaration"];
    .qunit.assertEquals[count .qpipe.job.hdb_exec_benchmark_fit_backfill.fits[r`executions;r`history_before;r`fill_orders;r`market_data;r`declared];0;"so nothing is fitted"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_the_declarations_are_the_syms_with_both_a_sigma_and_a_volume:{[t]
    `.qpipe.transform.exec_benchmark.sigmas set `X`Y!0.002 0.003;
    `.qpipe.transform.exec_benchmark.volumes set `Z`X!5 1000f;
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.declared[];([] sym:enlist `X; sigma:enlist 0.002; volume:enlist 1000f);"X has both; Y only a sigma, Z only a volume"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_rerunning_a_day_replaces_its_rows_and_stores_no_second_snapshot:{[t]
    .qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day[];
    n:count get `exec_benchmark_fit;
    s:count .qetl.snapshot.audit[];
    .qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day[];
    .qunit.assertEquals[count get `exec_benchmark_fit;n;"the same rows"];
    .qunit.assertEquals[count .qetl.snapshot.audit[];s;"and the same snapshots: a snapshot is the fit's digest, so the same fit is the same id"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_too_few_fills_or_a_constant_spread_leave_the_key_without_a_fit_and_do_not_stop_the_run:{[t]
    f:.qpipe.source.hdb_exec_benchmark_history.fixture[];
    few:.qpipe.job.hdb_exec_benchmark_fit_backfill.fits[10#f`executions;0#f`history_before;f`fill_orders;f`market_data;f`declared];
    .qunit.assertEquals[count few;0;"ten fills are below the library's minimum, refused by name"];
    flat:update bid:99.99, ask:100.01 from f`market_data;
    r:.qpipe.job.hdb_exec_benchmark_fit_backfill.fits[f`executions;f`history_before;f`fill_orders;flat;f`declared];
    .qunit.assertEquals[count r;0;"a spread that never changes cannot be fitted: the features are collinear, refused by name, and the run goes on"];
    nobody:.qpipe.job.hdb_exec_benchmark_fit_backfill.fits[f`executions;f`history_before;0#f`fill_orders;f`market_data;f`declared];
    .qunit.assertEquals[count nobody;0;"no placement, no fit: a flow without orders has nothing to fit"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_the_check_refuses_rows_naming_a_snapshot_nobody_stored:{[t]
    bad:([] time:enlist 2026.09.17D00:00:00; sym:enlist `X; fit_from:enlist 2026.09.16D00:00:00; fit_to:enlist 2026.09.18D00:00:00; n_obs:enlist 10; rmse:enlist 1f; r2:enlist 0.5; model_id:enlist `exec_cost_model_0000000000000000);
    r:.qpipe.job.hdb_exec_benchmark_fit_backfill.check bad;
    .qunit.assertEquals[first r`check;`snapshot_unpinned;"a row naming a fit this process did not make cannot become visible"];
    .qunit.assertEquals[count .qpipe.job.hdb_exec_benchmark_fit_backfill.check 0#bad;0;"nothing to check, nothing to refuse"]};

/ --- the live path, against a stand-in HDB ----------------------------------------------------

/ A handle that runs each query here.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.hdb:{[msg] value msg}

/ The HDB's three tables as it holds them, from the source's own fixture: the two days of fills, their orders and the books around their placements.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.with_hdb:{[f]
    names:`executions`market_data`fill_orders;
    had:{[nm] $[nm in key `.; (1b;get nm); (0b;::)]} each names;
    x:.qpipe.source.hdb_exec_benchmark_history.fixture[];
    `executions set update date:`date$source_time from (x`history_before),x`executions;
    `fill_orders set update date:`date$placed_time from x`fill_orders;
    `market_data set .qt.support.stand_in_market_data update market:`crypto from x`market_data;
    r:@[f;::;{[e] `threw,e}];
    {[nm;k] $[first k; nm set last k; ![`.;();0b;enlist nm]]}'[names;had];
    r}

/ E7: a fill delivered twice is one fill: the HDB holds both rows of the repeat, the history holds the last (hunt 1220 execbench #8: the fills twin's).
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_redelivered_fill_is_one_fill_in_the_history:{[t]
    d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
    r:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.with_hdb {
        x:.qpipe.source.hdb_exec_benchmark_history.fixture[];
        dup:update source_time:source_time+0D00:00:01, date:`date$source_time+0D00:00:01, price:price+1 from 3#x`executions;
        `executions set (get `executions),dup;
        .qpipe.source.hdb_exec_benchmark_history.query[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.hdb;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day+1D]};
    .qunit.assertEquals[(count r`executions;count r`history_before);(300;300);"three redelivered fills are not counted again"];
    x:.qpipe.source.hdb_exec_benchmark_history.fixture[];
    h:(r`history_before),r`executions;
    .qunit.assertEquals[(h`price) h[`fill_id]?/:(3#x`executions)`fill_id;1+(3#x`executions)`price;"each holds its corrected price"];
    .qunit.assertEquals[h`source_time;asc h`source_time;"by source_time"]};

/ An order delivered again with a corrected placed_time: the books of the first placement were read, and the fit judged the fills at the last.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_redelivered_order_is_probed_at_its_last_placement:{[t]
    fits:{[r] first .qpipe.job.hdb_exec_benchmark_fit_backfill.fits[r`executions;r`history_before;r`fill_orders;r`market_data;r`declared]};
    r:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.with_hdb {
        / six seconds earlier: past the age a book may have at the last placement
        `fill_orders set (update placed_time:placed_time-0D00:00:06 from get `fill_orders),get `fill_orders;
        .qpipe.source.hdb_exec_benchmark_history.query[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.hdb;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day+1D]};
    want:fits .qpipe.source.hdb_exec_benchmark_history.fixture[];
    .qunit.assertEquals[(fits r)`n_obs;want`n_obs;"every fill is fitted on"];
    .qt.support.assertApprox[(fits r)`rmse;want`rmse;1e-9;"on the same books"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_the_query_reads_the_day_the_days_before_it_their_orders_and_the_books_at_their_placements:{[t]
    d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
    r:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.with_hdb {.qpipe.source.hdb_exec_benchmark_history.query[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.hdb;(.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day);.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day+1D]};
    f:.qpipe.source.hdb_exec_benchmark_history.fixture[];
    .qunit.assertEquals[(count r`executions;count r`history_before;count r`fill_orders);(300;300;600);"the day, the day before it, and every order"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_exec_benchmark_history;r];"all five inputs in their contracts' shape"];
    .qunit.assertTrue[((count r`market_data)>0) and (count r`market_data)<=count f`market_data;"books: those at the placements, no more than the HDB holds"];
    / fitted on what the query read, the fit is the one the source's own fixture gives
    from_query:.qpipe.job.hdb_exec_benchmark_fit_backfill.fits[r`executions;r`history_before;r`fill_orders;r`market_data;r`declared];
    from_fixture:.qpipe.job.hdb_exec_benchmark_fit_backfill.fits[f`executions;f`history_before;f`fill_orders;f`market_data;f`declared];
    .qunit.assertEquals[count from_query;1;"X is fitted"];
    .qt.support.assertApprox[(first from_query`rmse;first from_query`r2;first from_query`n_obs);(first from_fixture`rmse;first from_fixture`r2;first from_fixture`n_obs);1e-9;"the books the query read are the ones the fit needs"];
    none:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.with_hdb {.qpipe.source.hdb_exec_benchmark_history.query[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.hdb;2026.10.17D00:00:00;2026.10.18D00:00:00]};
    .qunit.assertEquals[(count none`executions;count none`market_data);(0;0);"a window with no fills reads no books"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_an_hdb_without_orders_reads_no_books_and_complete_through_is_the_newest_fill:{[t]
    no_orders:{`fill_orders set 0#update date:`date$placed_time from .qpipe.source.hdb_exec_benchmark_history.fixture[]`fill_orders;
        .qpipe.source.hdb_exec_benchmark_history.query[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.hdb;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day+1D]};
    r:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.with_hdb no_orders;
    .qunit.assertEquals[(count r`executions;count r`fill_orders;count r`market_data);(300;0;0);"fills with no order have no placement to read a book at"];
    .qunit.assertEquals[count .qpipe.job.hdb_exec_benchmark_fit_backfill.fits[r`executions;r`history_before;r`fill_orders;r`market_data;r`declared];0;"and nothing is fitted"];
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_history.complete_through[{2026.09.17D10:00:25}];2026.09.17D10:00:25;"complete through the newest fill the HDB holds"]};

.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_the_facts_count_the_fits_syms_and_fills:{[t]
    f:.qpipe.source.hdb_exec_benchmark_history.fixture[];
    r:.qpipe.job.hdb_exec_benchmark_fit_backfill.fits[f`executions;f`history_before;f`fill_orders;f`market_data;f`declared];
    .qunit.assertEquals[.qpipe.job.hdb_exec_benchmark_fit_backfill.facts r;`fits`syms`fills!(1;1;600);"one fit of one sym on six hundred fills"];
    .qunit.assertEquals[.qpipe.job.hdb_exec_benchmark_fit_backfill.facts 0#r;(enlist `span)!enlist "empty window";"and an empty window says so"]};

/ #3152: the dry-run test is not trapped - a mode that cannot be read fails the check, never defaults to a write.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_the_check_fails_on_a_mode_it_cannot_read:{[t]
    bad:([] time:enlist 2026.09.17D00:00:00; sym:enlist `X; fit_from:enlist 2026.09.16D00:00:00; fit_to:enlist 2026.09.18D00:00:00; n_obs:enlist 10; rmse:enlist 1f; r2:enlist 0.5; model_id:enlist `exec_cost_model_0000000000000000);
    setenv[`UQF_MODE;"plna"];
    .qunit.assertThrows[.qpipe.job.hdb_exec_benchmark_fit_backfill.check;bad;"mode: plna is not one of validate, plan, dry_run, run";"a typo for plan is not a run"]};

/ Only a refusal of the history leaves a sym unfitted: a parameter the library refuses is a defect, and stops the run (#3264 ETLSRC-9).
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_bad_parameter_stops_the_run:{[t]
    f:.qpipe.source.hdb_exec_benchmark_history.fixture[];
    bad:update sigma:0w from f`declared;
    r:@[{[f;bad] .qpipe.job.hdb_exec_benchmark_fit_backfill.fits[f`executions;f`history_before;f`fill_orders;f`market_data;bad]}[f];bad;{[e] (`threw;e)}];
    .qunit.assertEquals[first r;`threw;"an infinite sigma is not a history the fit refuses: the run stops"];
    .qunit.assertTrue[(last r) like "bench_pretrade_cost_fit:*";"with the library's own message"];
    .qunit.assertTrue[.qpipe.job.hdb_exec_benchmark_fit_backfill.refuses_history "bench_pretrade_cost_fit: the features are collinear - the normal equations cannot be solved";"collinear features are a refusal"]};

/ The declarations are the process's: a process that declares none must not run a day and replace the fits an earlier run stored with
/ nothing - the window is not ready, so nothing is published or claimed (#3264 ETLSRC-5).
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_process_with_no_declaration_does_not_replace_the_days_fits:{[t]
    first_run:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day[];
    n:count last first_run;
    .qunit.assertTrue[n>0;"a run with X declared fitted the day"];
    old:.qetl.source.sources[`hdb_exec_benchmark_history;`fixture];
    .qetl.source.sources[`hdb_exec_benchmark_history;`fixture]:{[old] @[old[];`declared;0#]}old;
    .qetl.job.bounded.state.clear_checkpoint `hdb_exec_benchmark_fit_backfill;
    d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
    r:@[{[d] .qpipe.job.hdb_exec_benchmark_fit_backfill.init[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.spec_for[`v2;d;d+1D]];
        .qpipe.job.hdb_exec_benchmark_fit_backfill.run[]};d;{[e] (`threw;e)}];
    .qetl.source.sources[`hdb_exec_benchmark_history;`fixture]:old;
    .qunit.assertFalse[`completed~r`state;"the day is not claimed"];
    .qunit.assertEquals[count get `exec_benchmark_fit;n;"and the stored fits are untouched"];
    u:.qpipe.source.hdb_exec_benchmark_history.ready[@[.qpipe.source.hdb_exec_benchmark_history.fixture[];`declared;0#];d;d+1D];
    .qunit.assertTrue[(first u) like "no sym has both a sigma and a volume declared*";"the reason names what is missing"]};

/ A run fits the syms it declares, says which it left out, and leaves the stored fit of one it does not fit; a sym declared later is fitted
/ under a new source version.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_run_with_other_declarations_leaves_the_fits_it_does_not_make:{[t]
    old:.qetl.source.sources[`hdb_exec_benchmark_history;`fixture];
    / X's history and the same under Y, and the declarations of the process, as the live query returns them
    .qetl.source.sources[`hdb_exec_benchmark_history;`fixture]:{[old;u]
        f:old[] _ `declared;
        two:{[t] $[`fill_id in cols t; t,update fill_id:{"y",x} each fill_id from $[`sym in cols t; update sym:`Y from t; t]; t,update sym:`Y from t]} each f;
        two,enlist[`declared]!enlist .qpipe.transform.exec_benchmark.declared[]}[old];
    `.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.run_as set {[v;syms]
        `.qpipe.transform.exec_benchmark.sigmas set syms!(count syms)#0.002;
        `.qpipe.transform.exec_benchmark.volumes set syms!(count syms)#1000f;
        d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
        .qpipe.job.hdb_exec_benchmark_fit_backfill.init[.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.spec_for[v;d;d+1D]];
        .qpipe.job.hdb_exec_benchmark_fit_backfill.run[];
        asc exec sym from get `exec_benchmark_fit};
    r:@[{[u]
        a:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.run_as[`v1;enlist `X];
        b:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.run_as[`v2;`X`Y];
        lines:.qt.support.captured_log[0b;{[u] .qt.qpipe.job.hdb_exec_benchmark_fit_backfill.run_as[`v3;enlist `X]}];
        (a;b;asc exec sym from get `exec_benchmark_fit;lines)};::;{[e] (e;e;e;())}];
    .qetl.source.sources[`hdb_exec_benchmark_history;`fixture]:old;
    .qunit.assertEquals[3#r;(`s#enlist `X;`s#`X`Y;`s#`X`Y);"X; then Y declared later, under a new version; then X alone leaves Y's fit"];
    said:last each (r 3) where {x[2] like "syms traded and not fitted*"} each r 3;
    .qunit.assertEquals[distinct said@\:`syms;enlist `s#enlist `Y;"and the run that did not declare Y names it"]};

/ hunt 1220 execbench #4: a fit runs with the sigma and volume it was fitted with, so one model_id publishes one value whatever is declared later;
/ a snapshot stored without them (before the fix) runs with the declared ones.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_fit_keeps_the_scaling_it_was_fitted_with:{[t]
    .qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day[];
    d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
    .qunit.assertEquals[(.qetl.snapshot.content_of first exec model_id from get `exec_benchmark_fit)`sigma`volume;0.002 1000f;"the worker stores the declared scaling it fitted with"];
    / by hand, with an impact coefficient that makes sigma matter: a fit with its scaling ending at d+1D, and one stored without ending at noon
    p:`intercept`spread`impact`nobs`rmse`r2!(0.1;0.5;5f;100;1f;0.5);
    with:`sym`fit_from`fit_to`n_obs`params`sigma`volume!(`X;d;d+1D+0D00:00:01;100;p;0.002;1000f);
    old:`sym`fit_from`fit_to`n_obs`params!(`X;d;d+1D+0D12;100;p);
    {.qetl.snapshot.record_as[.qetl.snapshot.id_of[`exec_cost_model;x];`exec_cost_model;x;`test;"a hand-made fit"]} each (with;old);
    .qpipe.transform.exec_benchmark.reload[];
    `.qpipe.transform.exec_benchmark.sigmas set enlist[`X]!enlist 0.008;
    / a fill at t0, placed ten seconds before, its books, and the dispatcher's value for it with a given sigma
    one:{[t0;p;s]
        exe:([] source_time:enlist t0; venue:enlist `V1; sym:enlist `X; side:enlist 1; size:enlist 1.5; price:enlist 100.04; fill_id:enlist "p1"; clock:enlist `venue);
        books:([] source_time:(t0-0D00:00:25;t0-0D00:00:15;t0-0D00:00:05); sym:3#`X; venue:3#`V1; bid:99.995 99.994 99.996; ask:100.005 100.006 100.004; clock:3#`venue);
        orders:([] fill_id:enlist "p1"; parent_id:enlist ""; placed_time:enlist t0-0D00:00:10; liquidity:enlist `aggressive);
        got:exec val from .qpipe.transform.exec_benchmark.fill_rows[exe;books;orders;0#.qpipe.transform.exec_benchmark.parent_orders_in] where benchmark=`pretrade_cost;
        tr:([] time:enlist t0; sym:enlist `X; venue:enlist `V1; price:enlist 100.04; size:enlist 1.5; side:enlist 1; level:enlist `fill; placed_time:enlist t0-0D00:00:10);
        m:enlist[`book]!enlist ([] time:books`source_time; sym:books`sym; venue:books`venue; mid:0.5*(books[`bid]+books`ask); bid:books`bid; ask:books`ask; bid_size:3#0n; ask_size:3#0n);
        (got;.qf.exec.bench_measure[`pretrade_cost;tr;m;`params`sigma`volume!(p;s;1000f)])};
    r:one[d+1D+0D10:00:20;p;0.002];
    .qt.support.assertApprox[r 0;r 1;1e-12;"a changed declaration does not change the fit's value: it runs with sigma 0.002"];
    r:one[d+1D+0D13;p;0.008];
    .qt.support.assertApprox[r 0;r 1;1e-12;"a snapshot with no scaling runs with the declared one"];
    .qunit.assertFalse[(r 1)~(one[d+1D+0D13;p;0.002]) 1;"and the two sigmas give different values"]};

/ hunt 1220 execbench #10: the fit a pretrade_cost uses is the one in force when the order was PLACED, not when it was filled.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_fill_placed_before_a_fit_ended_does_not_use_it:{[t]
    .qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day[];
    t0:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day+1D+0D00:00:05;
    exe:([] source_time:enlist t0; venue:enlist `V1; sym:enlist `X; side:enlist 1; size:enlist 1.5; price:enlist 100.04; fill_id:enlist "p1"; clock:enlist `venue);
    books:([] source_time:(t0-0D00:00:12;t0-0D00:00:04); sym:2#`X; venue:2#`V1; bid:99.995 99.996; ask:100.005 100.004; clock:2#`venue);
    judge:{[exe;books;placed] select from .qpipe.transform.exec_benchmark.fill_rows[exe;books;([] fill_id:enlist "p1"; parent_id:enlist ""; placed_time:enlist placed; liquidity:enlist `aggressive);0#.qpipe.transform.exec_benchmark.parent_orders_in] where benchmark=`pretrade_cost}[exe;books];
    .qunit.assertEquals[count judge t0-0D00:00:10;0;"placed before the day's fit ended: no fit to use"];
    .qunit.assertEquals[count judge t0-0D00:00:03;1;"placed after it: the fit"]};

/ `uqs job check` fits and pins a model in a throwaway directory: nothing may reach the real store, nor be trusted as stored there.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_capture_stores_no_model_and_trusts_none:{[t]
    before:(.qetl.snapshot.verified;.qetl.verify.tree hsym `$.qetl.job.bounded.state.lock_dir[]);
    c:.qetl.verify.capture_bounded[`hdb_exec_benchmark_fit_backfill;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day+1D];
    .qunit.assertEquals[c`failures;();"the guard passes"];
    .qunit.assertEquals[(.qetl.snapshot.verified;.qetl.verify.tree hsym `$.qetl.job.bounded.state.lock_dir[]);before;"the trusted ids and the status directory are as they were"]};

/ Fit A, then another of the same day, then A again: A is stored already, and a tie on fit_to goes to the fit chosen last - the one the fits
/ table names, not the one stored last. Fitting it once more records nothing.
.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.test_a_fit_made_again_after_another_is_the_one_used:{[t]
    d:.qt.qpipe.job.hdb_exec_benchmark_fit_backfill.day;
    .qt.qpipe.job.hdb_exec_benchmark_fit_backfill.fit_day[];
    a:first exec model_id from get `exec_benchmark_fit;
    c:@[.qetl.snapshot.content_of a;`n_obs;+;1];
    b:.qetl.snapshot.record_as[.qetl.snapshot.id_of[.qpipe.transform.exec_benchmark.model_kind;c];.qpipe.transform.exec_benchmark.model_kind;c;`test;"another fit of the day"];
    pick:{[d] .qpipe.transform.exec_benchmark.reload[]; first .qpipe.transform.exec_benchmark.fit_for[enlist `X;enlist d+2D]};
    was:pick d;
    .qpipe.job.hdb_exec_benchmark_fit_backfill.pin enlist a;
    now_used:pick d;
    n:count .qetl.snapshot.audit[];
    .qpipe.job.hdb_exec_benchmark_fit_backfill.pin enlist a;
    .qunit.assertEquals[(was;now_used);(b;a);"the other fit, stored last; then the first, made again"];
    .qunit.assertEquals[count .qetl.snapshot.audit[];n;"already the one in use: nothing recorded"]};
