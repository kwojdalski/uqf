/ test_hdb_exec_benchmark_fills_backfill.q - the bounded twin of exec_benchmark_fills1 (.qt.qpipe.job.hdb_exec_benchmark_fills_backfill, #3067).
/ .
/ The sibling of test_hdb_exec_benchmark_trades_backfill.q for our own fills. Over a flow with NO orders the live job and the worker give the same rows, row for row;
/ with the orders and parents the HDB holds, the worker judges each fill at the level they give it, and every one of those values is the dispatcher's.

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.day:2026.09.17D00:00:00
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.sent:()
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.orig:()
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.dir:"build/test-status-exec-benchmark-fills-twin"

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.spec_for:{[version;from_ts;to_ts] `source_version`range_from`range_to!(version;from_ts;to_ts)}

/ The source's own fixture, with the orders and parents emptied or not.
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_orders:1b
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.fixture_fn:{[]
    f:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.orig[];
    $[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_orders; f; @[@[f;`fill_orders;:;0#f`fill_orders];`parent_orders;:;0#f`parent_orders]]}

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.norm:{[t]
    r:select trade_time, sym, venue, feed, trade_id, parent_id, level, judged, benchmark, val, unit, model_id from t;
    r iasc flip (r`trade_time;string r`sym;string r`venue;r`trade_id;string r`benchmark)}

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.live:{[f]
    .qetl.job.stream.reset `exec_benchmark_fills;
    `.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.sent set ();
    .qetl.job.stream.wire[`exec_benchmark_fills;{[t;x] .qt.qpipe.job.hdb_exec_benchmark_fills_backfill.sent,:enlist x; count x}];
    books:f`market_data;
    last_of:select by sym, venue from books;
    closing:update source_time:2026.09.17D11:00:00 from 0!last_of;
    .qpipe.job.exec_benchmark_fills.on_batch[`market_data;update time:source_time+0D00:00:00.1 from books,closing];
    .qpipe.job.exec_benchmark_fills.on_batch[`executions;update time:source_time+0D00:00:00.2 from (f`executions) where clock=`venue];
    .qpipe.job.exec_benchmark_fills.score_ready 2026.09.17D11:30:00;
    out:raze .qt.qpipe.job.hdb_exec_benchmark_fills_backfill.sent;
    .qetl.job.stream.reset `exec_benchmark_fills;
    out}

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.dir];
    system"mkdir -p ",.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.dir;
    }

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.dir];
    .qt.support.reset_coverage_ledger[];
    .qt.support.reset_snapshots[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_EXEC_BENCHMARK_FILLS;""];
    .qetl.job.bounded.state.release_lock `hdb_exec_benchmark_fills_backfill;
    .qetl.job.bounded.state.clear_checkpoint `hdb_exec_benchmark_fills_backfill;
    `exec_benchmark set 0#.qetl.plant.shape `exec_benchmark;
    `.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.orig set (.qetl.source.def `hdb_exec_benchmark_fills)`fixture;
    `.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_orders set 1b;
    .qt.support.set_field[`.qetl.source.sources;`hdb_exec_benchmark_fills;`fixture;.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.fixture_fn];
    .qpipe.transform.exec_benchmark.reload[];
    }

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.tearDown_release:{[]
    .qt.support.set_field[`.qetl.source.sources;`hdb_exec_benchmark_fills;`fixture;.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.orig];
    `.qpipe.transform.exec_benchmark.sigmas set (`symbol$())!`float$();
    `.qpipe.transform.exec_benchmark.volumes set (`symbol$())!`float$();
    .qpipe.job.hdb_exec_benchmark_fills_backfill.cleanup[];
    .qt.support.reset_snapshots[];
    .qpipe.transform.exec_benchmark.reload[];
    }

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.twin:{[]
    d:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.day;
    .qpipe.job.hdb_exec_benchmark_fills_backfill.init[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.spec_for[`v1;d;d+1D]];
    r:.qpipe.job.hdb_exec_benchmark_fills_backfill.run[];
    (r;get `exec_benchmark)}

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_the_twin_is_declared_as_the_fill_partition_of_the_live_jobs_table:{[t]
    d:.qetl.job.bounded.def `hdb_exec_benchmark_fills_backfill;
    .qunit.assertEquals[(d`dataset;d`width;d`window_column);(`exec_benchmark;1D;`trade_time);"the live table, a day, cleared on the fill's own stamp"];
    .qunit.assertEquals[(d`twin_of;d`partition;d`partition_column);(`exec_benchmark_fills;`fill;`feed);"the fill feed's partition"];
    .qunit.assertEquals[first .qetl.uptime.twins `exec_benchmark_fills;`hdb_exec_benchmark_fills_backfill;"uqs job gaps names it for the fill job"];
    .qunit.assertEquals[.qetl.uptime.twins `exec_benchmark_trades;enlist `hdb_exec_benchmark_trades_backfill;"and the print job's twin is the print twin alone"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_the_twin_gives_the_live_series_over_an_hour_row_for_row:{[t]
    `.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_orders set 0b;
    f:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.fixture_fn[];
    lv:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.norm .qt.qpipe.job.hdb_exec_benchmark_fills_backfill.live f;
    r:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.twin[];
    .qunit.assertEquals[(r 0)`state;`completed;"the worker ran"];
    tw:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.norm r 1;
    .qunit.assertTrue[(count lv)>8;"a real series"];
    .qunit.assertEquals[distinct lv`feed;enlist `fill;"all from the fill feed"];
    .qunit.assertEquals[(distinct lv`level;distinct lv`judged);(enlist `fill;enlist `market);"fills with no order are judged at market, on what they are"];
    .qunit.assertFalse["f4" in lv`trade_id;"the fill on the receipt clock is not judged"];
    .qunit.assertEquals[tw;lv;"the same judgements, row for row, to the last digit"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_with_orders_and_parents_a_fill_is_judged_at_the_level_they_give_it:{[t]
    r:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.twin[];
    out:r 1;
    .qunit.assertEquals[(r 0)`state;`completed;"the worker ran"];
    by:{[o;id] select from o where trade_id~\:id}[out];
    .qunit.assertEquals[asc distinct (by "f1")`level;enlist `parent;"a child of a known parent is a parent-level row"];
    .qunit.assertEquals[asc distinct (by "f1")`judged;`market`parent;"judged at market by the market benchmarks and at parent by the parent's"];
    .qunit.assertEquals[distinct (by "f1")`parent_id;enlist "P1";"and names its parent"];
    .qunit.assertEquals[distinct (by "f3")`level;enlist `fill;"a fill with an order and no parent is a fill"];
    .qunit.assertTrue[`queue_drift in (by "f3")`benchmark;"a passive fill has its queue drift"];
    .qunit.assertFalse[`queue_drift in (by "f1")`benchmark;"an aggressive one has none: it did not rest"];
    .qunit.assertFalse[`arrival_mid in (by "f3")`benchmark;"a fill with no parent has no parent benchmark: never a guess"];
    .qunit.assertEquals[count by "f4";0;"the receipt-clock fill is not judged"];
    / every value is the dispatcher's, on the fills as the library's vocabulary has them
    f:.qpipe.source.hdb_exec_benchmark_fills.fixture[];
    b:f`market_data;
    book:select time:source_time, sym, venue:venue, mid:0.5*(bid+ask), bid, ask, bid_size:0n, ask_size:0n from b;
    p:f`parent_orders;
    parents:select parent_id:`$parent_id, side, decision_time, start_time, end_time, total_qty, limit_price from p;
    e:3#f`executions;
    tr:([] time:e`source_time; sym:e`sym; venue:e`venue; price:e`price; size:e`size; side:e`side; level:`parent`parent`fill;
        placed_time:2026.09.17D10:00:10 2026.09.17D10:00:10 2026.09.17D10:00:30; liquidity:`aggressive`aggressive`passive; parent_id:`P1`P1`);
    m:`book`parents!(book;parents);
    check:{[out;tr;m;n]
        v:.qf.exec.bench_measure[n;tr;m;::];
        got:exec val from out where benchmark=n;
        want:v where not null v;
        $[(count got)=count want; all 1e-12>abs got-want; 0b]}[out;tr;m];
    .qunit.assertTrue[all check each `mid_at_trade`spread_capture`reversion`queue_drift`arrival_mid`decision_price`arrival_far`arrival_near`end_mid`delay_cost;"each is the dispatcher's"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_rerunning_a_window_replaces_its_rows:{[t]
    .qt.qpipe.job.hdb_exec_benchmark_fills_backfill.twin[];
    n:count get `exec_benchmark;
    .qunit.assertTrue[n>0;"it wrote"];
    .qt.qpipe.job.hdb_exec_benchmark_fills_backfill.twin[];
    .qunit.assertEquals[count get `exec_benchmark;n;"the same rows after a second run"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_the_quality_check_refuses_a_parent_row_that_names_no_parent_and_the_reverse:{[t]
    ok:([] trade_time:enlist 2026.09.17D10:00:20; sym:enlist `X; venue:enlist `V1; feed:enlist `fill; trade_id:enlist "f1"; parent_id:enlist "P1"; level:enlist `parent; judged:enlist `parent; benchmark:enlist `arrival_mid; val:enlist 100f; unit:enlist `price; model_id:enlist `);
    .qunit.assertEquals[count .qpipe.job.hdb_exec_benchmark_fills_backfill.quality_check ok;0;"a parent row naming its parent is fine"];
    .qunit.assertEquals[first (.qpipe.job.hdb_exec_benchmark_fills_backfill.quality_check update parent_id:enlist "" from ok)`check;`consistent_rows;"a parent row with no parent is not"];
    .qunit.assertEquals[first (.qpipe.job.hdb_exec_benchmark_fills_backfill.quality_check update level:`fill from ok)`check;`consistent_rows;"nor a fill row that names one"]};

/ --- the live path, against a stand-in HDB ----------------------------------------------------

/ A handle that runs each query here.
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb:{[msg] value msg}

/ The HDB's tables as it holds them: date-partitioned, market_data carrying its market; the two optional tables there or not.
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb:{[orders;f]
    names:`executions`market_data`fill_orders`parent_orders;
    had:{[nm] $[nm in key `.; (1b;get nm); (0b;::)]} each names;
    `executions set update date:`date$source_time from .qpipe.source.hdb_exec_benchmark_fills.raw_executions[];
    `market_data set .qt.support.stand_in_market_data update market:`crypto from .qpipe.source.hdb_exec_benchmark_fills.raw_market_data[];
    if[orders;
        `fill_orders set update date:`date$placed_time from .qpipe.source.hdb_exec_benchmark_fills.raw_fill_orders[];
        `parent_orders set .qpipe.source.hdb_exec_benchmark_fills.raw_parent_orders[]];
    r:@[f;::;{[e] `threw,e}];
    {[nm;k] $[first k; nm set last k; ![`.;();0b;enlist nm]]}'[names;had];
    r}

/ hunt 1220 execbench #2: a window holding a fill of a parent the books have not reached the end of is not complete: its end_mid would be lost
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_complete_through_stops_at_the_first_fill_of_a_parent_the_books_have_not_reached_the_end_of:{[t]
    / P1 works 10:00:10 to 10:00:50; its first fill, f1, is at 10:00:20. change edits parent_orders before the read.
    open:{[change;latest] .qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;{[change;latest;unused]
        `parent_orders set change get `parent_orders;
        .qpipe.source.hdb_exec_benchmark_fills.first_open_parent_fill[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;latest;1D]}[change;latest]]};
    .qunit.assertEquals[open[::;2026.09.17D10:01:00];0Wp;"books past the parent's end hold nothing back"];
    .qunit.assertEquals[open[::;2026.09.17D10:00:30];2026.09.17D10:00:20;"books short of it hold the window back to its first fill"];
    .qunit.assertEquals[open[{update end_time:0Wp from x};2026.09.17D10:00:30];0Wp;"an open-ended parent holds nothing back: its end_mid is null, as before"];
    .qunit.assertEquals[open[{update end_time:end_time+2D from x};2026.09.17D10:00:30];0Wp;"nor one working longer than the hold"];
    .qunit.assertEquals[open[{(update end_time:2026.12.31D00:00:00 from x),x};2026.09.17D10:01:00];0Wp;"an amended parent is its last delivery"];
    moved:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;{[unused]
        fo:get `fill_orders; `fill_orders set fo,update parent_id:(count i)#enlist "" from select from fo where fill_id like "f1";
        .qpipe.source.hdb_exec_benchmark_fills.first_open_parent_fill[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.17D10:00:25;1D]}];
    .qunit.assertEquals[moved;2026.09.17D10:00:30;"so is an order: f1, moved off the parent since, holds nothing back - f2 does"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[0b;{[unused] .qpipe.source.hdb_exec_benchmark_fills.first_open_parent_fill[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.17D10:00:30;1D]}];0Wp;"an HDB with no parents holds nothing back"];
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_fills.complete_through[{2026.09.17D10:00:25}];2026.09.17D09:59:25;"and complete_through is the least of the three"]};

/ On a stack that rolls behind UTC (midnight in New York) the parent's rows of 02:00 UTC on the 18th are filed under the 17th.
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_an_open_parent_filed_under_the_plants_day_before_its_utc_date_holds_the_window:{[t]
    r:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;{[unused]
        by_16h:{[nm;cs] nm set ![get nm;();0b;cs!{(+;x;0D16)} each cs]};
        by_16h'[`executions`fill_orders`parent_orders;(enlist `source_time;enlist `placed_time;`decision_time`start_time`end_time)];
        .qpipe.source.hdb_exec_benchmark_fills.first_open_parent_fill[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.18D02:00:30;1D]}];
    .qunit.assertEquals[r;2026.09.18D02:00:20;"its first fill, in the partition of the 17th"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_the_query_reads_the_fills_their_orders_and_parents_and_only_the_books_they_are_judged_against:{[t]
    r:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;{.qpipe.source.hdb_exec_benchmark_fills.query[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.17D00:00:00;2026.09.18D00:00:00]}];
    f:.qpipe.source.hdb_exec_benchmark_fills.fixture[];
    .qunit.assertEquals[(r`executions)`fill_id;("f1";"f2";"f3");"the fills of the venue's clock: not the receipt-clock one"];
    .qunit.assertEquals[(count r`fill_orders;(r`parent_orders)`parent_id);(3;enlist "P1");"their orders, and the parent of those that have one"];
    .qunit.assertTrue[.qetl.source.validate[`hdb_exec_benchmark_fills;r];"all four inputs in their contracts' shape"];
    from_read:.qpipe.transform.exec_benchmark.fill_rows[r`executions;r`market_data;r`fill_orders;r`parent_orders];
    from_all:.qpipe.transform.exec_benchmark.fill_rows[r`executions;f`market_data;r`fill_orders;r`parent_orders];
    .qunit.assertTrue[`arrival_mid in from_read`benchmark;"the parent's reference prices are read: the probes include its instants"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.norm from_read;.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.norm from_all;"judged against the books the query read, the fills have the values they have against every book"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_a_window_starting_after_the_parent_still_reads_the_parents_books:{[t]
    f:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;{
        r:.qpipe.source.hdb_exec_benchmark_fills.query[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.17D10:00:25;2026.09.18D00:00:00];
        (.qpipe.transform.exec_benchmark.fill_rows[r`executions;r`market_data;r`fill_orders;r`parent_orders];.qpipe.transform.exec_benchmark.fill_rows[r`executions;.qpipe.source.hdb_exec_benchmark_fills.raw_market_data[];r`fill_orders;r`parent_orders])}];
    .qunit.assertTrue[all `arrival_mid`decision_price`arrival_far`arrival_near`delay_cost in (f 0)`benchmark;"the parent's rows, read at its decision and start before the window, are there"];
    .qunit.assertEquals[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.norm f 0;.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.norm f 1;"the window's boundary changes no benchmark"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_a_placement_between_other_probes_is_probed:{[t]
    r:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;{
        md:.qpipe.source.hdb_exec_benchmark_fills.raw_market_data[];
        md:`source_time xasc md,([] source_time:2026.09.17D10:00:33 2026.09.17D10:00:33.001; sym:`X`X; venue:`V1`V2; bid:100.99 100.99; ask:101.01 101.01; clock:`venue`venue);
        fo:.qpipe.source.hdb_exec_benchmark_fills.raw_fill_orders[];
        fo:update placed_time:2026.09.17D10:00:34 from fo where fill_id like "f3";
        `market_data set .qt.support.stand_in_market_data update market:`crypto from md;
        `fill_orders set update date:`date$placed_time from fo;
        r:.qpipe.source.hdb_exec_benchmark_fills.query[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.17D00:00:00;2026.09.18D00:00:00];
        (r;.qpipe.transform.exec_benchmark.fill_rows[r`executions;r`market_data;r`fill_orders;r`parent_orders];.qpipe.transform.exec_benchmark.fill_rows[r`executions;delete date, rid, market from md;r`fill_orders;r`parent_orders])}];
    pick:{[x] select trade_id, benchmark, val from x where trade_id like "f3", benchmark=`queue_drift};
    .qunit.assertTrue[0<count pick r 1;"f3 has a queue_drift"];
    .qunit.assertEquals[pick r 1;pick r 2;"queue_drift against the books read is what it is against every book"]};

/ An order delivered again with a corrected placed_time: the books of the first placement were read and the fill judged at the last, so it had no queue_drift.
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_a_redelivered_order_is_probed_at_its_last_placement:{[t]
    r:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;{
        fo:.qpipe.source.hdb_exec_benchmark_fills.raw_fill_orders[];
        / f3 was placed at 10:00:25, not at the 10:00:39 its first delivery said; the window starts after both, so no other fill's probe reads there
        fo:(update placed_time:2026.09.17D10:00:39 from fo where fill_id like "f3"),update placed_time:2026.09.17D10:00:25 from select from fo where fill_id like "f3";
        `fill_orders set update date:`date$placed_time from fo;
        r:.qpipe.source.hdb_exec_benchmark_fills.query[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.17D10:00:35;2026.09.18D00:00:00];
        .qpipe.transform.exec_benchmark.fill_rows[r`executions;;r`fill_orders;r`parent_orders] each (r`market_data;.qpipe.source.hdb_exec_benchmark_fills.raw_market_data[])}];
    pick:{[x] select trade_id, benchmark, val from x where trade_id like "f3", benchmark=`queue_drift};
    .qunit.assertEquals[count pick r 1;1;"f3 has a queue_drift against every book"];
    .qunit.assertEquals[pick r 0;pick r 1;"and the same against the books the query read"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_an_hdb_without_the_optional_tables_gives_empty_ones_and_the_fills_alone:{[t]
    r:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[0b;{.qpipe.source.hdb_exec_benchmark_fills.query[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.17D00:00:00;2026.09.18D00:00:00]}];
    .qunit.assertEquals[(count r`executions;count r`fill_orders;count r`parent_orders);(3;0;0);"no orders, no parents: the fills are judged on what they are"];
    out:.qpipe.transform.exec_benchmark.fill_rows[r`executions;r`market_data;r`fill_orders;r`parent_orders];
    .qunit.assertEquals[(distinct out`level;distinct out`judged);(enlist `fill;enlist `market);"at fill level, by the market benchmarks"];
    none:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;{.qpipe.source.hdb_exec_benchmark_fills.query[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.19D00:00:00;2026.09.20D00:00:00]}];
    .qunit.assertEquals[(count none`executions;count none`market_data);(0;0);"a window with no fills reads no books"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_the_parents_instants_are_probed_and_complete_through_is_the_books_reach_less_a_minute:{[t]
    p:.qpipe.source.hdb_exec_benchmark_fills.parent_probes .qpipe.source.hdb_exec_benchmark_fills.raw_parent_orders[];
    .qunit.assertEquals[p`time;2026.09.17D10:00:00 2026.09.17D10:00:10 2026.09.17D10:00:50;"the decision, the start and the end"];
    .qunit.assertEquals[count .qpipe.source.hdb_exec_benchmark_fills.parent_probes 0#.qpipe.source.hdb_exec_benchmark_fills.raw_parent_orders[];0;"no parents, no probes"];
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_fills.complete_through[{2026.09.17D12:00:00}];2026.09.17D12:00:00-0D00:01:00;"the books' reach less the reversion's furthest horizon"];
    .qunit.assertEquals[.qpipe.source.hdb_exec_benchmark_fills.complete_through[{-0Wp}];-0Wp;"no books, nothing complete"]};

.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_the_expected_rows_are_the_dispatchers_and_cover_every_level:{[t]
    .qunit.assertTrue[all (.qetl.transform.verify `hdb_exec_benchmark_fills)`passed;"the twin's examples hold"];
    twin:.qetl.transform.registry `hdb_exec_benchmark_fills;
    want:(first twin`examples)`expected;
    .qunit.assertEquals[asc distinct want`level;`fill`parent;"the example holds a fill and a parent row"];
    .qunit.assertEquals[want`time;(want`trade_time)+.qpipe.transform.exec_benchmark.horizon[];"its time is the fill's stamp plus the horizon"];
    .qunit.assertEquals[want;.qpipe.job.hdb_exec_benchmark_fills_backfill.example_expected[];"and the declared example is that function's, worked from the fixture"];
    live:.qpipe.job.exec_benchmark_fills.example_expected[];
    .qunit.assertEquals[distinct live`level;enlist `fill;"the live job's example is at fill level: it knows no order"];
    .qunit.assertEquals[distinct live`judged;enlist `market;"judged at market"]};

/ #3516: a sym with no declared sigma and volume has no pretrade_cost, so a replace would delete the values an earlier, fully declared run wrote.
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_a_window_holding_pretrade_cost_of_an_undeclared_sym_is_refused:{[t]
    run:{.qpipe.source.hdb_exec_benchmark_fills.query[.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.hdb;2026.09.17D00:00:00;2026.09.18D00:00:00]};
    row:`time`trade_time`sym`venue`feed`trade_id`parent_id`level`judged`benchmark`val`unit`model_id!(2026.09.17D10:01:30;2026.09.17D10:00:30;`X;`V1;`fill;"f2";"";`fill;`market;`pretrade_cost;1.5;`bps;`m1);
    saved:(.qpipe.transform.exec_benchmark.sigmas;.qpipe.transform.exec_benchmark.volumes);
    `exec_benchmark set (0#.qetl.plant.shape `exec_benchmark) upsert row;
    `.qpipe.transform.exec_benchmark.sigmas set (`symbol$())!`float$();
    `.qpipe.transform.exec_benchmark.volumes set (`symbol$())!`float$();
    r:.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;run];
    `.qpipe.transform.exec_benchmark.sigmas set (`X`Y)!1 2f;
    `.qpipe.transform.exec_benchmark.volumes set (`X`Y)!10 20f;
    / declared, and the snapshot store holds no fit of X, or one that ended only after the order was placed (10:00:10), though before the fill
    / (10:00:30): neither can make the value again
    cached:(.qpipe.transform.exec_benchmark.cache;.qpipe.transform.exec_benchmark.cached_at);
    `.qpipe.transform.exec_benchmark.cached_at set .z.p;
    fits:{[at] ([] sym:(count at)#`X; fit_from:at-3D; fit_to:at; model_id:(count at)#`m1; recorded:at)};
    judge:{[run;fits;at] `.qpipe.transform.exec_benchmark.cache set fits at; .qt.qpipe.job.hdb_exec_benchmark_fills_backfill.with_hdb[1b;run]}[run;fits];
    unfitted:judge each (0#0Np;enlist 2026.09.17D10:00:20);
    ok:judge enlist 2026.09.17D10:00:10;
    `.qpipe.transform.exec_benchmark.cache set cached 0;
    `.qpipe.transform.exec_benchmark.cached_at set cached 1;
    `.qpipe.transform.exec_benchmark.sigmas set saved 0;
    `.qpipe.transform.exec_benchmark.volumes set saved 1;
    .qunit.assertTrue[(`threw~first r) and (1_r) like "*the target holds pretrade_cost of X in the window*";"the refusal names the sym not declared"];
    .qunit.assertTrue[all {(`threw~first x) and (1_x) like "*holds pretrade_cost of X, but this process's snapshot store holds no fit of it*"} each unfitted;"so does the one for a sym with no usable fit"];
    .qunit.assertEquals[count ok`executions;3;"a window holding only declared and fitted syms is read"]};

/ Its rows are stamped at the trade plus the horizon and settle, so the plan holds the day's last window back by that much (output_reach, #3516); the trades twin too.
.qt.qpipe.job.hdb_exec_benchmark_fills_backfill.test_both_benchmark_twins_reach_their_horizon_and_settle:{[t]
    d:{.qetl.io.output_reach .qetl.job.bounded.def x};
    .qunit.assertEquals[d each `hdb_exec_benchmark_fills_backfill`hdb_exec_benchmark_trades_backfill;2#.qpipe.transform.exec_benchmark.horizon[];"a benchmark is stamped at the trade plus its horizon and settle"]};
