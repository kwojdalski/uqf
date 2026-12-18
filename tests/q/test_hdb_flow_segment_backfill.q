/ test_hdb_flow_segment_backfill.q - the hdb_flow_segment_backfill bounded worker and its source (.qt.qpipe.job.hdb_flow_segment_backfill, #3014).
/ .
/ The segmentation itself is held by test_flow_segment.q; this file holds what the JOB adds around it: what the source reads from the HDB (only the
/ `total curve, only the window, the fit window before it and not after, the partitions a day either side), how far it can vouch for the table, what
/ it holds back rather than publish thin, and that the worker's rows are the segmentation's. Every definition names its whole path: this file never
/ enters the namespace with \d.

.qt.qpipe.job.hdb_flow_segment_backfill.dir:"build/test-status-flow-segment-job"

.qt.qpipe.job.hdb_flow_segment_backfill.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.hdb_flow_segment_backfill.dir];
    system"mkdir -p ",.qt.qpipe.job.hdb_flow_segment_backfill.dir;
    }

.qt.qpipe.job.hdb_flow_segment_backfill.setUp_fresh:{[] .qt.support.reset_snapshots[];}

.qt.qpipe.job.hdb_flow_segment_backfill.tearDown_drop_the_table:{[]
    @[{![`.;();0b;enlist `crypto_trade_markout]};::;{[e] (::)}];
    @[{![`.;();0b;enlist `market_data]};::;{[e] (::)}];
    `.qpipe.source.hdb_flow_segment.segmentation set `public_trade_curve;
    }

/ An in-memory stand-in for the HDB's crypto_trade_markout: the long layout with `date` and `time`. Date and time are the plant's - the trade's
/ source_time plus its furthest horizon - and the table also holds an `execution row, a trade a week on and the day before the fit window.
.qt.qpipe.job.hdb_flow_segment_backfill.table:{[]
    h:.qf.demo.flow_markouts[10;5;2026.09.17D00:00:00];
    e:update kind:`execution from 1#h;
    far:update source_time:source_time+7D from 2#h;
    all_:h,e,far;
    update time:source_time+last .qf.demo.flow_horizons, date:`date$source_time+last .qf.demo.flow_horizons from all_}

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_fixture_satisfies_the_sources_contract_with_a_string_id:{[t]
    .qunit.assertTrue[.qetl.source.validate[`hdb_flow_segment;.qpipe.source.hdb_flow_segment.fixture[]];"the fixture's types are the declared ones: fill_id a string (#3010)"];
    .qunit.assertEquals[type ((.qpipe.source.hdb_flow_segment.fixture[])`crypto_trade_markout)`fill_id;0h;"a list of strings, never symbols"]};

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_source_reads_the_total_curve_of_the_window_and_nothing_else:{[t]
    `crypto_trade_markout set .qt.qpipe.job.hdb_flow_segment_backfill.table[];
    lo:2026.09.17D06:00:00;
    hi:2026.09.17D18:00:00;
    r:.qetl.source.ipc[{value x};.qpipe.source.hdb_flow_segment.markouts[];lo;hi];
    .qunit.assertEquals[cols r;.qpipe.source.hdb_flow_segment.columns;"the declared columns, in order"];
    .qunit.assertTrue[all (r[`source_time]>=lo) and r[`source_time]<hi;"half-open: at or after the start, before the end"];
    .qunit.assertTrue[all r[`kind]=`total;"only the total curve"];
    .qunit.assertEquals[r;`source_time xasc r;"by time"];
    all_:crypto_trade_markout;
    want:count select from all_ where source_time>=lo, source_time<hi, kind=`total;
    .qunit.assertEquals[count r;want;"every one of them"];
    .qunit.assertTrue[want>0;"and there are some in this window: the assertion above is not about nothing"]};

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_fit_window_ends_where_the_window_starts:{[t]
    `crypto_trade_markout set .qt.qpipe.job.hdb_flow_segment_backfill.table[];
    q:.qpipe.source.hdb_flow_segment.query[{value x};2026.09.17D12:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[key q;`crypto_trade_markout`fit_markouts`window`market_book;"the table's own name, the fit window, the window and the market's books"];
    .qunit.assertEquals[count q`market_book;0;"public_trade_curve reads no market, so no book is read for it"];
    .qunit.assertEquals[(q`window)`range_from;enlist 2026.09.17D12:00:00;"the window's start"];
    .qunit.assertEquals[(q`window)`range_to;enlist 2026.09.18D00:00:00;"and end"];
    fit:q`fit_markouts;
    .qunit.assertTrue[all fit[`source_time]<2026.09.17D12:00:00;"the fit window stops where the window starts: nothing after it"];
    .qunit.assertTrue[0<count fit;"and holds the trades before it"];
    .qunit.assertTrue[all (q`crypto_trade_markout)[`source_time]>=2026.09.17D12:00:00;"the window holds none of the fit's"];
    .qunit.assertEquals[(count fit)+count q`crypto_trade_markout;(count select from crypto_trade_markout where kind=`total, source_time<2026.09.18D00:00:00, source_time>=2026.09.17D12:00:00-7D);"between them every total row from a week before to the end of the window"]};

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_table_is_complete_through_its_newest_trades_last_horizon:{[t]
    `crypto_trade_markout set .qt.qpipe.job.hdb_flow_segment_backfill.table[];
    all_:crypto_trade_markout;
    newest:max exec time from all_;
    furthest:max exec horizon from select from all_ where date=max date;
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.complete_through[{value x}];(newest-furthest)&.qetl.mapped.held_cap max all_`date;"the newest row's time less the furthest horizon, no later than what the newest partition can vouch for"];
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.complete_through[{[x] ([] latest:enlist 0Np; furthest:enlist 0Nn)}];-0Wp;"a table with nothing in it has nothing complete"];
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.complete_through[{[x] ([] latest:enlist -0Wp; furthest:enlist 0D00:00:10)}];-0Wp;"an infinite newest time is nothing complete, not an overflow"];
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.complete_through[{[x] ([] latest:enlist 0Wp; furthest:enlist 0D00:00:10)}];-0Wp;"and so is a positive one"]};

/ A table held in memory has no date column: its newest date is the one its times fall on.
.qt.qpipe.job.hdb_flow_segment_backfill.test_an_in_memory_table_without_a_date_column_is_complete_through_its_newest_row:{[t]
    `crypto_trade_markout set update time:2026.09.17D10:00:00, horizon:0D00:01:00 from 1#.qetl.plant.shape `crypto_trade_markout;
    r:.qpipe.source.hdb_flow_segment.complete_through[{value x}];
    delete crypto_trade_markout from `.;
    .qunit.assertEquals[r;2026.09.17D09:59:00&.qetl.mapped.held_cap 2026.09.17;"the newest time less the furthest horizon, capped by its date: an answer, not a 'date error"]};

/ #3342 TIME3-4: the markouts are partitioned on `time`, so a trade whose rows were written after midnight is in the next date's partition, still
/ in the RDB, however early its source_time. The newest row less the furthest horizon is no bound on it: the partition's date caps the answer.
.qt.qpipe.job.hdb_flow_segment_backfill.test_complete_through_is_no_later_than_the_newest_partitions_date_allows:{[t]
    r:([] date:enlist 2026.12.05; latest:enlist 2026.12.05D23:59:59; furthest:enlist 0D00:00:10);
    got:.qpipe.source.hdb_flow_segment.complete_through[{[r;x] r}[r]];
    .qunit.assertEquals[got;2026.12.05D00:00:00;"rows written after midnight are in 2026.12.06's partition, so only before 2026.12.05's midnight is complete"]};

/ BATCH-3: the markout job is on demand, so the newest date's partition of the table is often empty; the older one still holds whole curves.
.qt.qpipe.job.hdb_flow_segment_backfill.test_an_empty_newest_partition_does_not_hide_the_older_ones_curves:{[t]
    root:first system "mktemp -d";
    m:update time:source_time+horizon from .qpipe.source.hdb_flow_segment.fixture[]`crypto_trade_markout;
    m:`time xcols m;
    / the HDB is its own process: loading one here would move this suite's tables and directory
    hsym[`$root,"/m"] set m;
    hsym[`$root,"/probe.q"] 0: (
        "d:hsym `$\"",root,"/hdb\";";
        "m:get hsym `$\"",root,"/m\";";
        "(` sv (.Q.par[d;2026.09.17;`crypto_trade_markout]),`) set .Q.en[d;m];";
        "(` sv (.Q.par[d;2026.09.18;`crypto_trade_markout]),`) set .Q.en[d;0#m];";
        "system \"l ",root,"/hdb\";";
        / under q-coverage the function's text calls the run's hit counters; the child has none, so it gets ones that count nothing
        ".cov.l:{[i]};.cov.bs:{[i]};.cov.b:{[i;v] v};";
        "f:",string[.qpipe.source.hdb_flow_segment.newest_rows],";";
        "hsym[`$\"",root,"/out\"] set f `crypto_trade_markout;";
        "exit 0");
    / "env " first: a command that starts with q is q's own \q, not the shell's - KDB-X starts that child itself, does not wait for it and
    / ignores the redirection, so the read below raced it and found no out (#3171)
    system "env ",.qt.support.q_interpreter[]," ",root,"/probe.q -q </dev/null";
    r:get hsym `$root,"/out";
    got:.qpipe.source.hdb_flow_segment.complete_through[{[r;x] r}[r]];
    system "rm -rf ",root;
    .qunit.assertEquals[(first r`latest);max m`time;"the empty 2026.09.18 partition is skipped: the newest rows are 2026.09.17's"];
    .qunit.assertEquals[first r`date;2026.09.17;"and the date they are held under"];
    .qunit.assertEquals[got;((max m`time)-max m`horizon)&.qetl.mapped.held_cap 2026.09.17;"the older partition's newest row less its furthest horizon, capped by that partition's date"]};

/ #3102: the newest rows are found by walking the partitions newest first and stopping at the first that holds rows, not by aggregating
/ every partition. A table held in memory with the HDB's partition list stands in for one.
.qt.qpipe.job.hdb_flow_segment_backfill.test_the_newest_rows_are_found_walking_partitions_newest_first:{[t]
    had:@[{.Q.PV};::;()];
    tb:([] date:2026.09.15 2026.09.15 2026.09.16 2026.09.16; time:2026.09.15D10:00:00 2026.09.15D11:00:00 2026.09.16D09:00:00 2026.09.16D12:00:00;
        horizon:0D00:01:00 0D00:02:00 0D00:05:00 0D00:03:00);
    `.Q.PV set 2026.09.15 2026.09.16 2026.09.17 2026.09.18;
    `qt_flow_newest set tb;
    r:.qpipe.source.hdb_flow_segment.newest_rows `qt_flow_newest;
    `.Q.PV set had;
    delete qt_flow_newest from `.;
    .qunit.assertEquals[r;([] date:enlist 2026.09.16; latest:enlist 2026.09.16D12:00:00; furthest:enlist 0D00:05:00);"the 17th and 18th hold none: the 16th's newest time and furthest horizon"];
    `.Q.PV set 2026.09.17 2026.09.18;
    `qt_flow_newest set tb;
    r:.qpipe.source.hdb_flow_segment.newest_rows `qt_flow_newest;
    `.Q.PV set had;
    delete qt_flow_newest from `.;
    .qunit.assertEquals[(count r;cols r);(0;`date`latest`furthest);"no partition holds a row: none, still in the two columns"]};

.qt.qpipe.job.hdb_flow_segment_backfill.test_a_window_with_trades_and_too_little_history_is_held_back:{[t]
    q:.qpipe.source.hdb_flow_segment.fixture[];
    w:q`window;
    from_ts:first w`range_from;
    to_ts:first w`range_to;
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.ready[q;from_ts;to_ts];();"the fixture has a day to fit on"];
    thin:@[q;`fit_markouts;{x where (x`fill_id) in 5#distinct x`fill_id}];
    unmet:.qpipe.source.hdb_flow_segment.ready[thin;from_ts;to_ts];
    .qunit.assertEquals[count unmet;1;"one thing is missing"];
    .qunit.assertTrue[(first unmet) like "*are needed to fit";"and it says what"];
    .qunit.assertTrue[(first unmet) like "*hold 5 trades*";"how many there are"];
    empty:@[thin;`crypto_trade_markout;{0#x}];
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.ready[empty;from_ts;to_ts];();"a window with no trades has nothing to assign, and is ready however thin the history"]};

/ The scheduled refit (#3056) is this job run daily: a run whose fit window holds fewer than min_fit trades must say so and store no model.
.qt.qpipe.job.hdb_flow_segment_backfill.test_a_refit_on_too_few_trades_is_skipped_says_so_and_stores_no_model:{[t]
    q:.qpipe.source.hdb_flow_segment.fixture[];
    w:q`window;
    thin:@[q;`fit_markouts;{x where (x`fill_id) in 5#distinct x`fill_id}];
    before:count .qetl.snapshot.audit[];
    s:`window`cfg`batch!(`range_from`range_to!(first w`range_from;first w`range_to);enlist[`source]!enlist `hdb_flow_segment;thin);
    r:.qetl.job.bounded.stage_ready[`hdb_flow_segment_backfill;s];
    .qunit.assertTrue[(r[`failed]`message) like "window not ready - nothing published or claimed*";"the window is held back, and the log line says so"];
    unmet:first (r[`failed]`fields)`unmet;
    .qunit.assertTrue[unmet like "*hold 5 trades*";"naming how many trades there were"];
    .qunit.assertTrue[unmet like "*are needed to fit";"and that more are needed"];
    .qunit.assertEquals[count .qetl.snapshot.audit[];before;"and no model was fitted or stored"];
    ok:.qetl.job.bounded.stage_ready[`hdb_flow_segment_backfill;@[s;`batch;:;q]];
    .qunit.assertTrue[not `failed in key ok;"with enough history the same window goes on to be fitted"]};

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_workers_rows_are_the_segmentations:{[t]
    q:.qpipe.source.hdb_flow_segment.fixture[];
    w:q`window;
    direct:.qetl.segment.run[`public_trade_curve;q`fit_markouts;q`crypto_trade_markout;first w`range_from;first w`range_to];
    rows:.qpipe.job.hdb_flow_segment_backfill.rows[q`crypto_trade_markout;q`fit_markouts;w;q`market_book];
    .qunit.assertEquals[rows;direct`rows;"the transform is the segmentation, run for the window"];
    .qunit.assertEquals[cols rows;cols .qetl.plant.shape `flow_segment;"in the plant table's columns, in its order"];
    .qunit.assertEquals[count rows;count distinct (q`crypto_trade_markout)`fill_id;"a row per trade, of the four rows each has in the long layout"];
    .qunit.assertEquals[count .qpipe.job.hdb_flow_segment_backfill.rows[0#q`crypto_trade_markout;q`fit_markouts;w;q`market_book];0;"a window with no trades publishes nothing"];
    .qunit.assertEquals[count .qpipe.job.hdb_flow_segment_backfill.rows[q`crypto_trade_markout;q`fit_markouts;0#w;q`market_book];0;"nor does one with no bounds"]};

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_job_pins_its_configuration_and_reports_what_it_saw:{[t]
    ids:.qpipe.job.hdb_flow_segment_backfill.pin[];
    .qunit.assertEquals[ids;enlist .qetl.segment.config_id `public_trade_curve;"the segmentation's configuration is what is pinned"];
    .qunit.assertEquals[.qetl.snapshot.content_of first ids;(.qetl.segment.def `public_trade_curve)`spec;"and it holds what the segmentation declares"];
    q:.qpipe.source.hdb_flow_segment.fixture[];
    w:q`window;
    rows:.qpipe.job.hdb_flow_segment_backfill.rows[q`crypto_trade_markout;q`fit_markouts;w;q`market_book];
    f:.qpipe.job.hdb_flow_segment_backfill.facts rows;
    .qunit.assertEquals[f`trades;count rows;"trades"];
    .qunit.assertEquals[f`segments;3;"segments"];
    .qunit.assertEquals[asc f`labels;asc `informed`fast_reverting`noise;"labels"];
    .qunit.assertEquals[f`config_id;first ids;"configuration"];
    .qunit.assertEquals[.qpipe.job.hdb_flow_segment_backfill.facts 0#rows;(enlist `span)!enlist "empty window";"an empty window says so"];
    .qunit.assertEquals[count .qpipe.job.hdb_flow_segment_backfill.quality_check rows;0;"and the batch passes the guard, which records its model"]};

/ --- the market's books (#3051) ------------------------------------------------------------------------------------------------------------

.qt.qpipe.job.hdb_flow_segment_backfill.test_a_segmentation_that_reads_the_market_has_its_books_in_the_fixture_and_the_contract:{[t]
    `.qpipe.source.hdb_flow_segment.segmentation set `public_trade_market_state;
    q:.qpipe.source.hdb_flow_segment.fixture[];
    .qunit.assertTrue[.qetl.source.validate[`hdb_flow_segment;q];"the fixture, with its books, satisfies the declared contract"];
    book:q`market_book;
    .qunit.assertEquals[cols book;`sym`venue`source_time`bid_prices`bid_sizes`ask_prices`ask_sizes;"the books, under market_data's declared names"];
    .qunit.assertTrue[0<count book;"and there are some"];
    w:q`window;
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.ready[q;first w`range_from;first w`range_to];();"the window can be assigned: its trades have books, so the fit window has its entities"];
    stripped:@[q;`market_book;{0#x}];
    unmet:.qpipe.source.hdb_flow_segment.ready[stripped;first w`range_from;first w`range_to];
    .qunit.assertEquals[count unmet;1;"without books no trade has a state, and the window is held back, not published thin"];
    .qunit.assertTrue[(first unmet) like "*hold 0 trades*";"saying how many there are"]};

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_source_reads_the_books_of_its_trades_from_the_mapped_market_and_only_if_it_needs_them:{[t]
    `crypto_trade_markout set .qt.qpipe.job.hdb_flow_segment_backfill.table[];
    / the invented books around the table's trades stand in for the mapped market_data
    trades:select from crypto_trade_markout where kind=`total;
    `.qpipe.source.hdb_flow_segment.segmentation set `public_trade_market_state;
    books:.qf.demo.flow_market[trades;.qetl.segment.market.reach `public_trade_market_state;9];
    full:update market:`crypto, clock:`venue, bid:first each bid_prices, ask:first each ask_prices from books;
    `market_data set .qt.support.stand_in_market_data full;
    before:.qetl.mapped.depth_reads;
    q:.qpipe.source.hdb_flow_segment.query[{value x};2026.09.17D12:00:00;2026.09.18D00:00:00];
    reads:.qetl.mapped.depth_reads-before;
    got:q`market_book;
    all_trades:(q`crypto_trade_markout),q`fit_markouts;
    ref:.qf.demo.flow_market[all_trades;.qetl.segment.market.reach `public_trade_market_state;9];
    .qunit.assertEquals[count got;count ref;"the books of every trade of the window and of the fit window: those the windows hold"];
    .qunit.assertTrue[(count got)<=count books;"and no more than the market the trades were made into"];
    .qunit.assertEquals[reads;count got;"the ladders read are the books returned, never the day's"];
    .qunit.assertTrue[all (got`source_time)<=max all_trades`source_time;"no book after the newest trade"];
    / a segmentation that reads no market asks the market for nothing
    `.qpipe.source.hdb_flow_segment.segmentation set `public_trade_curve;
    before2:.qetl.mapped.depth_reads;
    q2:.qpipe.source.hdb_flow_segment.query[{value x};2026.09.17D12:00:00;2026.09.18D00:00:00];
    .qunit.assertEquals[(count q2`market_book;.qetl.mapped.depth_reads-before2);(0;0);"public_trade_curve: no book is read"]};
