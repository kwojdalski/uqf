/ test_flow_segment_stats.q - flow segmentation's interval statistics, live and re-derived (#3061): the flow_segment_stats bars job
/ (.qt.qpipe.job.flow_segment_stats) and its twin hdb_flow_segment_stats_backfill.
/ .
/ Drives the REAL job through its bars-kind handlers with a moved clock and a recorder for publish. What is held: only a complete
/ flow_segment_live row counts; a cell's shares are its interval's under one model; an interval is published once, when it has closed; a
/ row past the lateness is dropped; and LIVE == BATCH - the job fed a set of trades as complete live rows publishes exactly the cells the
/ twin derives from the same trades' flow_segment rows.
/ .
/ Part of flow segmentation, and removed with it (tests/qrun/test_segmentation_removal.py).

.qt.qpipe.job.flow_segment_stats.t0:2026.09.17D10:00:00

/ The stream transform's input is `live`; the twin's is `segment_rows` (tests/q/test_twins.q reads this).
.qt.qpipe.job.flow_segment_stats.twin_renames:enlist[`live]!enlist `segment_rows

/ Why tests/q/test_replay_equivalence.q does not script it (its second home for a reason, read there): a bars job whose replay - the
/ restore from its own published cells, a late row judged on its receipt stamp - is the bars kind's, which that suite already scripts
/ through exec_bars, crypto_book_1s and book_liquidity_1m; this job adds no time rule of its own. Kept here, with the job, so removing
/ flow segmentation takes it too.
.qt.qpipe.job.flow_segment_stats.replay_excluded:"a bars job: its replay rules are the bars kind's, scripted there through exec_bars, crypto_book_1s and book_liquidity_1m; it adds no time rule of its own"

/ The clock the job reads, which the tests move.
.qt.qpipe.job.flow_segment_stats.clock:.qt.qpipe.job.flow_segment_stats.t0
.qt.qpipe.job.flow_segment_stats.sent:()
.qt.qpipe.job.flow_segment_stats.saved:()

.qt.qpipe.job.flow_segment_stats.stand_in_clock:{[]
    if[not 100h=type .qt.qpipe.job.flow_segment_stats.saved; `.qt.qpipe.job.flow_segment_stats.saved set .qpipe.job.flow_segment_stats.now];
    .qpipe.job.flow_segment_stats.now:{[] .qt.qpipe.job.flow_segment_stats.clock}}

.qt.qpipe.job.flow_segment_stats.restore_clock:{[]
    if[100h=type .qt.qpipe.job.flow_segment_stats.saved; .qpipe.job.flow_segment_stats.now:.qt.qpipe.job.flow_segment_stats.saved]}

.qt.qpipe.job.flow_segment_stats.fresh:{[]
    .qetl.job.stream.reset `flow_segment_stats;
    `.qt.qpipe.job.flow_segment_stats.clock set .qt.qpipe.job.flow_segment_stats.t0;
    `.qt.qpipe.job.flow_segment_stats.sent set ();
    .qt.qpipe.job.flow_segment_stats.stand_in_clock[];
    .qetl.job.stream.wire[`flow_segment_stats;{[t;x] .qt.qpipe.job.flow_segment_stats.sent,:enlist (t;x); count x}];}

.qt.qpipe.job.flow_segment_stats.tearDown_clock:{[] .qt.qpipe.job.flow_segment_stats.restore_clock[]; .qetl.job.stream.reset `flow_segment_stats}

.qt.qpipe.job.flow_segment_stats.published:{[] raze last each .qt.qpipe.job.flow_segment_stats.sent}

/ flow_segment rows as flow_segment_live delivers them: complete (or not), stamped by the plant `lag` after the trade.
/ @param r flow_segment rows
/ @param done whether each is complete
/ @param lag how long after source_time the plant stamped it
.qt.qpipe.job.flow_segment_stats.live:{[r;done;lag]
    s:.qetl.plant.published `flow_segment_live;
    r:update horizons:3, complete:done from r;
    `time xcols update time:source_time+lag from (cols s)#r}

/ Four trades of model m as rows of flow_segment_live's whole shape: three in the 10:00 interval (two of segment 0 on venue a, one of
/ segment 1 on venue b) and one exactly at 10:05, which opens the next.
.qt.qpipe.job.flow_segment_stats.trades:{[]
    f:([] source_time:2026.09.17D10:00:05 2026.09.17D10:01:00 2026.09.17D10:02:00 2026.09.17D10:05:00;
        venue:`a`a`b`a; sym:`X`X`Y`X; segment:0 0 1 0; label:`noise`noise`informed`noise;
        confidence:0.25 0.75 0.6 0.5; n_trades:1 1 1 1; notional:1 3 4 2f;
        curve_end:1 3 5 9f; curve_peak:2 4 6 10f; curve_retain:0.5 0.5 1 0.25; model_id:`m`m`m`m; config_id:`c`c`c`c);
    s:.qetl.plant.published `flow_segment_live;
    n:count f;
    nul:{[n;x] $[0h=type x; n#enlist ""; n#x 0N]}[n] each flip s;
    (flip nul),'f}

.qt.qpipe.job.flow_segment_stats.feed:{[rows] .qpipe.job.flow_segment_stats.on_batch[`flow_segment_live;rows]}

/ What test_job_output_contracts.q drives it with: the fixture's trades, complete, then the day's end, which closes their intervals.
.qt.qpipe.job.flow_segment_stats.contract_driver:{[]
    .qetl.job.stream.reset `flow_segment_stats;
    `.qt.qpipe.job.flow_segment_stats.clock set .qt.qpipe.job.flow_segment_stats.t0;
    .qt.qpipe.job.flow_segment_stats.stand_in_clock[];
    t:.qt.qpipe.job.flow_segment_stats.trades[];
    .qt.qpipe.job.flow_segment_stats.feed .qt.qpipe.job.flow_segment_stats.live[t;(count t)#1b;0D00:00:10];
    .qpipe.job.flow_segment_stats.on_endofday 2026.09.17;
    .qt.qpipe.job.flow_segment_stats.restore_clock[];
    }

.qt.qpipe.job.flow_segment_stats.test_the_declaration_is_five_minute_source_time_bars_per_model:{[t]
    d:.qetl.job.stream.bars.def `flow_segment_stats;
    .qunit.assertEquals[(d`width;d`event_time;d`by;d`input);(0D00:05:00;`source_time;`model_id`config_id;`live);
        "five-minute windows on the trade's own clock, a window per model and configuration"];
    .qunit.assertEquals[.qetl.job.stream.def[`flow_segment_stats]`subscribe_to;enlist `flow_segment_live;"reads flow_segment_live"];
    .qunit.assertTrue[not 1b~.qetl.job.stream.def[`flow_segment_stats]`start_with_all;"on demand, not in start-all"];
    .qunit.assertEquals[.qetl.uptime.twins `flow_segment_stats;enlist `hdb_flow_segment_stats_backfill;"the backfill refills it"];
    w:.qetl.job.bounded.def `hdb_flow_segment_stats_backfill;
    .qunit.assertEquals[(w`dataset;w`window_column;w`align);(`flow_segment_stats;`bar_start;0D00:05:00);"same table, same window, same width"]};

.qt.qpipe.job.flow_segment_stats.test_both_transforms_return_their_examples:{[t]
    r:select from (.qetl.transform.verify `flow_segment_stats),.qetl.transform.verify `flow_segment_stats_twin where not passed;
    .qunit.assertTrue[0=count r;"every example passes - ",$[count r;first r`detail;""]]};

.qt.qpipe.job.flow_segment_stats.test_an_interval_is_published_once_when_it_has_closed:{[t]
    .qt.qpipe.job.flow_segment_stats.fresh[];
    tr:.qt.qpipe.job.flow_segment_stats.trades[];
    .qt.qpipe.job.flow_segment_stats.feed .qt.qpipe.job.flow_segment_stats.live[tr;(count tr)#1b;0D00:00:10];
    .qpipe.job.flow_segment_stats.close_ready 2026.09.17D10:07:59;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_stats.sent;0;"10:00's interval is open until three minutes after it ends"];
    .qpipe.job.flow_segment_stats.close_ready 2026.09.17D10:08:00;
    p:.qt.qpipe.job.flow_segment_stats.published[];
    .qunit.assertEquals[distinct p`bar_start;enlist 2026.09.17D10:00:00;"10:00's cells, not yet 10:05's"];
    .qunit.assertEquals[p`notional;4 4f;"two of segment 0 on venue a (1 and 3), one of segment 1 on b"];
    .qunit.assertEquals[p`share;0.5 0.5;"each half the interval's notional"];
    .qpipe.job.flow_segment_stats.close_ready 2026.09.17D10:08:01;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_stats.sent;1;"and never again"]};

.qt.qpipe.job.flow_segment_stats.test_only_a_complete_row_counts:{[t]
    .qt.qpipe.job.flow_segment_stats.fresh[];
    tr:.qt.qpipe.job.flow_segment_stats.trades[];
    / each trade first as a prefix, then complete: counted once
    .qt.qpipe.job.flow_segment_stats.feed .qt.qpipe.job.flow_segment_stats.live[tr;(count tr)#0b;0D00:00:02];
    .qt.qpipe.job.flow_segment_stats.feed .qt.qpipe.job.flow_segment_stats.live[tr;(count tr)#1b;0D00:00:10];
    .qpipe.job.flow_segment_stats.on_endofday 2026.09.17;
    p:.qt.qpipe.job.flow_segment_stats.published[];
    .qunit.assertEquals[sum p`entities;count tr;"each trade once"];
    .qunit.assertEquals[sum p`notional;sum tr`notional;"its notional once"]};

.qt.qpipe.job.flow_segment_stats.test_a_row_past_the_lateness_is_dropped:{[t]
    .qt.qpipe.job.flow_segment_stats.fresh[];
    tr:1#.qt.qpipe.job.flow_segment_stats.trades[];
    / stamped 10:09:05, past 10:00's end plus three minutes
    .qt.qpipe.job.flow_segment_stats.feed .qt.qpipe.job.flow_segment_stats.live[tr;enlist 1b;0D00:09];
    .qpipe.job.flow_segment_stats.on_endofday 2026.09.17;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_stats.sent;0;"nothing published"];
    .qunit.assertEquals[exec reason from .qpipe.job.flow_segment_stats.dropped;enlist `late;"the row is in the dropped ledger"]};

/ X3: a trade of an interval's last second has its row complete after the demo grid's two-minute horizon, a minute and more past the
/ interval's end: it amends the interval, as the twin counts it.
.qt.qpipe.job.flow_segment_stats.test_a_trade_of_the_last_second_is_counted_when_its_two_minute_horizon_lands:{[t]
    .qt.qpipe.job.flow_segment_stats.fresh[];
    tr:1#.qt.qpipe.job.flow_segment_stats.trades[];
    tr:update source_time:2026.09.17D10:04:59 from tr;
    .qt.qpipe.job.flow_segment_stats.feed .qt.qpipe.job.flow_segment_stats.live[tr;enlist 1b;.qf.demo.flow_horizons 3];
    .qpipe.job.flow_segment_stats.close_ready 2026.09.17D10:08:00;
    .qunit.assertEquals[(count .qpipe.job.flow_segment_stats.dropped;sum .qt.qpipe.job.flow_segment_stats.published[]`entities);(0;1j);"counted, not dropped as late"]};

/ The rule a twin is held to, on more than the example: the shipped segmentation's demo assignment (180 trades over a day), fed live as
/ complete rows and re-derived from flow_segment - the same cells, row for row.
.qt.qpipe.job.flow_segment_stats.test_live_equals_batch_on_the_same_trades:{[t]
    .qt.qpipe.job.flow_segment_stats.fresh[];
    r:(.qetl.segment.demo[])`rows;
    .qt.qpipe.job.flow_segment_stats.feed .qt.qpipe.job.flow_segment_stats.live[r;(count r)#1b;0D00:00:10];
    .qpipe.job.flow_segment_stats.on_endofday each distinct `date$r`source_time;
    / the day's last intervals wait out their lateness (end_of_day `lateness): the timer closes them
    .qpipe.job.flow_segment_stats.close_ready 1D+max r`source_time;
    live:`bar_start`model_id`config_id`segment`label`venue`sym xasc .qt.qpipe.job.flow_segment_stats.published[];
    batch:`bar_start`model_id`config_id`segment`label`venue`sym xasc delete time from .qetl.transform.apply[`flow_segment_stats_twin;enlist[`segment_rows]!enlist .qpipe.transform.segment_cells.reads#r];
    .qunit.assertTrue[0<count live;"the demo's trades make cells"];
    .qunit.assertEquals[live;batch;"the live cells are the twin's"]};

/ BATCH-2: the plant stamps a complete row only after the trade's furthest horizon, so a trade at 23:59:55 is stamped 00:00:05, after the end of
/ day that closed the 23:55 interval. The interval waits out its lateness, so that row amends it and the live cell counts what the twin counts.
.qt.qpipe.job.flow_segment_stats.test_the_days_last_trades_are_not_dropped_by_end_of_day:{[t]
    .qt.qpipe.job.flow_segment_stats.fresh[];
    r:update source_time:2026.09.17D23:57:00 2026.09.17D23:59:55 2026.09.17D23:59:56 from 3#.qt.qpipe.job.flow_segment_stats.trades[];
    live:.qt.qpipe.job.flow_segment_stats.live[r;(count r)#1b;0D00:00:10];
    .qpipe.job.flow_segment_stats.on_batch[`flow_segment_live;1#live];
    .qpipe.job.flow_segment_stats.on_endofday 2026.09.17;
    .qunit.assertEquals[count .qt.qpipe.job.flow_segment_stats.sent;0;"the 23:55 interval is still open: its lateness has not passed"];
    .qpipe.job.flow_segment_stats.on_batch[`flow_segment_live;1_live];
    .qunit.assertEquals[count .qpipe.job.flow_segment_stats.dropped;0;"a row stamped after the roll amends its interval"];
    .qpipe.job.flow_segment_stats.close_ready 2026.09.18D00:03:00;
    p:.qt.qpipe.job.flow_segment_stats.published[];
    twin:.qetl.transform.apply[`flow_segment_stats_twin;enlist[`segment_rows]!enlist .qpipe.transform.segment_cells.reads#r];
    .qunit.assertEquals[sum p`entities;count r;"every trade of the interval, as the twin counts them"];
    .qunit.assertEquals[`bar_start`model_id`config_id`segment`label`venue`sym xasc delete time from p;`bar_start`model_id`config_id`segment`label`venue`sym xasc delete time from twin;"the live cells are the twin's"]};
