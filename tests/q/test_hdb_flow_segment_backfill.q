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

.qt.qpipe.job.hdb_flow_segment_backfill.tearDown_drop_the_table:{[] @[{![`.;();0b;enlist `crypto_trade_markout]};::;{[e] (::)}];}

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
    .qunit.assertEquals[key q;`crypto_trade_markout`fit_markouts`window;"the table's own name, the fit window and the window"];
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
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.complete_through[{value x}];newest-furthest;"the newest row's time less the furthest horizon: a trade's rows land together once it has passed"];
    .qunit.assertEquals[.qpipe.source.hdb_flow_segment.complete_through[{[x] ([] latest:enlist 0Np; furthest:enlist 0Nn)}];-0Wp;"a table with nothing in it has nothing complete"]};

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

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_workers_rows_are_the_segmentations:{[t]
    q:.qpipe.source.hdb_flow_segment.fixture[];
    w:q`window;
    direct:.qetl.segment.run[`public_trade_curve;q`fit_markouts;q`crypto_trade_markout;first w`range_from;first w`range_to];
    rows:.qpipe.job.hdb_flow_segment_backfill.rows[q`crypto_trade_markout;q`fit_markouts;w];
    .qunit.assertEquals[rows;direct`rows;"the transform is the segmentation, run for the window"];
    .qunit.assertEquals[cols rows;cols .qetl.plant.shape `flow_segment;"in the plant table's columns, in its order"];
    .qunit.assertEquals[count rows;count distinct (q`crypto_trade_markout)`fill_id;"a row per trade, of the four rows each has in the long layout"];
    .qunit.assertEquals[count .qpipe.job.hdb_flow_segment_backfill.rows[0#q`crypto_trade_markout;q`fit_markouts;w];0;"a window with no trades publishes nothing"];
    .qunit.assertEquals[count .qpipe.job.hdb_flow_segment_backfill.rows[q`crypto_trade_markout;q`fit_markouts;0#w];0;"nor does one with no bounds"]};

.qt.qpipe.job.hdb_flow_segment_backfill.test_the_job_pins_its_configuration_and_reports_what_it_saw:{[t]
    ids:.qpipe.job.hdb_flow_segment_backfill.pin[];
    .qunit.assertEquals[ids;enlist .qetl.segment.config_id `public_trade_curve;"the segmentation's configuration is what is pinned"];
    .qunit.assertEquals[.qetl.snapshot.content_of first ids;(.qetl.segment.def `public_trade_curve)`spec;"and it holds what the segmentation declares"];
    q:.qpipe.source.hdb_flow_segment.fixture[];
    w:q`window;
    rows:.qpipe.job.hdb_flow_segment_backfill.rows[q`crypto_trade_markout;q`fit_markouts;w];
    f:.qpipe.job.hdb_flow_segment_backfill.facts rows;
    .qunit.assertEquals[f`trades;count rows;"trades"];
    .qunit.assertEquals[f`segments;3;"segments"];
    .qunit.assertEquals[asc f`labels;asc `informed`fast_reverting`noise;"labels"];
    .qunit.assertEquals[f`config_id;first ids;"configuration"];
    .qunit.assertEquals[.qpipe.job.hdb_flow_segment_backfill.facts 0#rows;(enlist `span)!enlist "empty window";"an empty window says so"];
    .qunit.assertEquals[count .qpipe.job.hdb_flow_segment_backfill.quality_check rows;0;"and the batch passes the guard, which records its model"]};
