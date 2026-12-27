/ test_io_hdb_eod.q - a backfill must not write a date TorQ's end of day has
/ not yet moved into the HDB (#2186), against TorQ's REAL movetohdb.
/ .
/ movetohdb is read out of lib/torq/code/processes/wdb.q and defined verbatim,
/ so these tests fail the way the wdb does if the writer leaves an hdb/D
/ that clashes with the wdb's copy.

.qt.qetl.io.hdb_eod.D:2026.11.05

/ Private: a scratch pair of directories, the older end of day already in the HDB
/ and day D waiting in the wdb, as TorQ leaves them at midnight.
.qt.qetl.io.hdb_eod.stack:{[]
    s:first system"mktemp -d";
    root:hsym `$s,"/hdb"; wdb:hsym `$s,"/wdbhdb";
    D:.qt.qetl.io.hdb_eod.D;
    .Q.dpft[root;D-3;`sym;`trade] [`trade set ([] sym:`a`b; time:2#D-3+0D12; px:1 2f)];
    .Q.dpft[root;D-3;`sym;`quote] [`quote set ([] sym:`a`b; time:2#D-3+0D12; bid:1 2f)];
    / the wdb's splays are enumerated against the HDB's sym file (.wdb.savetables), never one of their own
    save_day:{[root;wdb;d;t;x] (` sv wdb,(`$string d),t,`) set @[.Q.en[root;x];`sym;`p#]}[root;wdb;D];
    save_day[`trade;([] sym:`a`b`c; time:3#D+0D12; px:1 2 3f)];
    save_day[`quote;([] sym:`a`b`c; time:3#D+0D12; bid:1 2 3f)];
    .qetl.io.watch_eod[root;wdb];
    `root`wdb!(root;wdb)}

/ Private: TorQ's movetohdb, verbatim, run for day D in a child q so TorQ's .os
/ and .lg never enter this process (other suites load their own); returns the
/ ERR lines it logged.
.qt.qetl.io.hdb_eod.torq_move:{[st]
    D:.qt.qetl.io.hdb_eod.D;
    f:(first system"mktemp -d"),"/move.q";
    hsym[`$f] 0: (
        "\\l lib/torq/code/common/os.q";
        ".lg.o:{[a;b] ()}; .lg.e:{[a;b] -1 \"ERR \",b};";
        "src:read0 `:lib/torq/code/processes/wdb.q;";
        "i:first where src like \"movetohdb:*\"; j:i+first where (i _ src) like \" }*\";";
        "`.wdb.movetohdb set value (count \"movetohdb:\")_\"\\n\" sv src i+til 1+j-i;";
        (".wdb.movetohdb[\"",(1_string ` sv st[`wdb],`$string D),"\";\"",(1_string ` sv st[`root],`$string D),"\";",string[D],"];");
        "exit 0");
    out:system "env ",.qt.support.q_interpreter[]," ",f," -q 2>&1";
    out where out like "ERR *"}

/ Private: what end of day does after the move - the wdb opens the next day.
.qt.qetl.io.hdb_eod.open_next:{[st]
    .Q.dpft[st`wdb;.qt.qetl.io.hdb_eod.D+1;`sym;`trade] [`trade set ([] sym:`symbol$(); time:`timestamp$(); px:`float$())]}

.qt.qetl.io.hdb_eod.setUp_clean:{[]
    `.qetl.io.eod_wdb set (`symbol$())!(); `.qetl.io.eod_logs set (`symbol$())!();
    `.qetl.io.touched set 0#.qetl.io.touched;
    `.qetl.io.default set .qetl.io.memory;
    }

.qt.qetl.io.hdb_eod.rows:{[] ([] time:enlist .qt.qetl.io.hdb_eod.D+0D10; sym:enlist `x; v:enlist 1f)}

.qt.qetl.io.hdb_eod.test_a_backfill_of_yesterday_before_eod_is_refused_and_eod_moves_the_live_day:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    st:.qt.qetl.io.hdb_eod.stack[];
    D:.qt.qetl.io.hdb_eod.D;
    m:.qetl.io.hdb[st`root;`time];
    .qunit.assertThrows[{x[`write][`upstream_trades;y]}[m];.qt.qetl.io.hdb_eod.rows[];
        "hdb: upstream_trades would write 2026.11.05 into the HDB before TorQ's end of day has moved that date there:*";
        "the refusal names end of day and the way out"];
    m[`finish][::];
    .qunit.assertEquals[key ` sv st[`root],`$string D;();"the refused backfill created no partition for end of day to clash with"];
    errs:.qt.qetl.io.hdb_eod.torq_move st;
    .qunit.assertEquals[count errs;0;"TorQ's movetohdb logged no error"];
    .qunit.assertEquals[count get ` sv st[`root],(`$string D),`trade`;3;"the live day reached the HDB intact"];
    .qunit.assertEquals[key ` sv st[`wdb],`$string D;();"the wdb handed the day over"]};

.qt.qetl.io.hdb_eod.test_after_eod_the_backfill_proceeds:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    st:.qt.qetl.io.hdb_eod.stack[];
    D:.qt.qetl.io.hdb_eod.D;
    .qt.qetl.io.hdb_eod.torq_move st;
    .qt.qetl.io.hdb_eod.open_next st;
    m:.qetl.io.hdb[st`root;`time];
    .qunit.assertEquals[m[`eod_waiting] D;`date$();"the day is no longer waiting"];
    .qunit.assertEquals[m[`write][`upstream_trades;.qt.qetl.io.hdb_eod.rows[]];1;"the backfill writes the handed-over day"];
    m[`finish][::];
    .qunit.assertEquals[count get ` sv st[`root],(`$string D),`upstream_trades`;1;"the backfilled rows are there"];
    .qunit.assertEquals[count get ` sv st[`root],(`$string D),`trade`;3;"and the live rows it sits beside are untouched"]};

.qt.qetl.io.hdb_eod.test_the_plan_waits_for_eod_and_says_so:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    st:.qt.qetl.io.hdb_eod.stack[];
    D:.qt.qetl.io.hdb_eod.D;
    `.qetl.io.default set .qetl.io.hdb[st`root;`time];
    f:`timestamp$D-1; to:`timestamp$D+1;
    .qunit.assertEquals[.qetl.io.eod_waiting_for[.qetl.job.bounded.def `demo_deals_backfill;f;to];enlist D;"the report names the waiting day"];
    .qunit.assertEquals[.qetl.io.clip_to_eod[`demo_deals_backfill;.qetl.job.bounded.def `demo_deals_backfill;f;to];`timestamp$D;
        "the plan stops at the start of the waiting day; the day itself stays uncovered"];
    .qt.qetl.io.hdb_eod.torq_move st;
    .qt.qetl.io.hdb_eod.open_next st;
    .qunit.assertEquals[.qetl.io.clip_to_eod[`demo_deals_backfill;.qetl.job.bounded.def `demo_deals_backfill;f;to];to;"once end of day has run the plan is whole"]};

.qt.qetl.io.hdb_eod.test_a_root_with_no_wdb_has_nothing_to_wait_for:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    .qunit.assertEquals[.qetl.io.eod_waiting[`:/no/such/hdb;enlist .qt.qetl.io.hdb_eod.D];`date$();
        "a root nobody registered a wdb for is not fenced"]};

.qt.qetl.io.hdb_eod.test_finish_does_not_fill_a_partition_that_waits:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    st:.qt.qetl.io.hdb_eod.stack[];
    D:.qt.qetl.io.hdb_eod.D;
    / a partition already in the HDB for a waiting day (made before this fence, or by hand)
    .Q.dpft[st`root;D;`sym;`other] [`other set ([] sym:enlist `a; time:enlist D+0D01; z:enlist 1f)];
    m:.qetl.io.hdb[st`root;`time];
    m[`write][`upstream_trades;([] time:enlist D-1+0D10; sym:enlist `x; v:enlist 1f)];
    m[`finish][::];
    .qunit.assertEquals[key ` sv st[`root],(`$string D),`trade;();"no empty trade table was made in the waiting day"]};

.qt.qetl.io.hdb_eod.test_handed_over_is_before_today_and_past_the_wdbs_directory:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    s:first system"mktemp -d";
    wdb:hsym `$s,"/wdbhdb";
    t0:.z.d-3; t1:.z.d-2; t2:.z.d-1;
    / the wdb holds t0, t1 and t2: nothing has been moved yet
    system "mkdir -p ",s,"/wdbhdb/",string t2;
    system "mkdir -p ",s,"/wdbhdb/",string t0;
    system "mkdir -p ",s,"/wdbhdb/",string t1;
    .qetl.io.watch_eod[`:/no/such/hdb;wdb];
    .qunit.assertEquals[.qetl.io.handed_over[`:/no/such/hdb;(t0;t1;t2;.z.d)];`date$();"every date the wdb still holds is waiting, and today is never handed over"];
    / end of day moved t0 and t1 out of the directory
    system "rm -r ",s,"/wdbhdb/",string t0;
    system "rm -r ",s,"/wdbhdb/",string t1;
    .qunit.assertEquals[.qetl.io.handed_over[`:/no/such/hdb;(t0;t1;t2;.z.d)];t0,t1;"the days the wdb has moved on from are handed over; the day it still holds, and today, are not"];
    .qetl.io.eod_wdb:(`symbol$())!();
    .qunit.assertEquals[.qetl.io.handed_over[`:/no/such/hdb;(t2;.z.d)];enlist t2;"with no wdb registered only today is excluded"]};

.qt.qetl.io.hdb_eod.test_require_handed_over_refuses_today_and_a_waiting_day:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    .qunit.assertTrue[.qetl.io.require_handed_over[`:/no/such/hdb;`replay;.z.d-1];"a past day with no wdb is fine"];
    r:@[.qetl.io.require_handed_over[`:/no/such/hdb;`replay];.z.d;{x}];
    .qunit.assertTrue[r like "*belong to the tickerplant and end-of-day*";"today is refused with the named error"]};

/ Leave nothing registered for the suites that run after this one.
.qt.qetl.io.hdb_eod.tearDown_clean:{[]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    }

.qt.qetl.io.hdb_eod.test_a_plan_clipped_for_eod_is_on_the_eod_channel:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    st:.qt.qetl.io.hdb_eod.stack[];
    `.qetl.io.default set .qetl.io.hdb[st`root;`time];
    lines:.qt.support.captured_log[0b;{
        D:.qt.qetl.io.hdb_eod.D;
        .qetl.io.clip_to_eod[`demo_deals_backfill;.qetl.job.bounded.def `demo_deals_backfill;`timestamp$D-1;`timestamp$D+1]}];
    .qunit.assertEquals[(lines[;0];lines[;1]);(enlist `WARNING;enlist `eod);"the handover clip is an eod line"];
    .qunit.assertEquals[((first lines)[3])`worker;`demo_deals_backfill;"and the worker it clipped is a field"]};

/ Under a native calendar that rolls at 17:00 UTC, the waiting day D starts at
/ D-1 17:00 (#2397). A clip at D's UTC midnight left [D-1 17:00; D) in the plan:
/ rows of D, which the write refuses, failing the whole window.
.qt.qetl.io.hdb_eod.test_the_clip_stops_where_the_native_calendar_starts_the_waiting_day:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    s:first system"mktemp -d";
    root:hsym `$s,"/hdb";
    D:.z.d-1;
    system "mkdir -p ",s,"/wdb/",string[D]," ",s,"/wdb/",string .z.d;
    .qetl.io.watch_eod[root;hsym `$s,"/wdb"];
    saved:(.qetl.io.scoped_roots;.qetl.io.calendar;.qetl.io.native_day_fn);
    `.qetl.io.scoped_roots set enlist `$string root;
    `.qetl.io.calendar set "off=x,adj=y";
    / a stand-in for attached_lib.q's .eodtime.getday at a 17:00 UTC roll
    `.qetl.io.native_day_fn set {[times] `date$times+0D07:00};
    cfg:enlist[`io]!enlist .qetl.io.hdb[root;`time];
    r:@[{[cfg;D] .qetl.io.clip_to_eod[`w;cfg;`timestamp$D-1;`timestamp$D+1]}[cfg];D;{[e] e}];
    `.qetl.io.scoped_roots set saved 0;
    `.qetl.io.calendar set saved 1;
    `.qetl.io.native_day_fn set saved 2;
    .qunit.assertEquals[r;(`timestamp$D-1)+0D17:00;"the plan ends at the first instant the calendar files under D"];
    .qunit.assertEquals[{[D;r] `date$(r-1)+0D07:00}[D;r];D-1;"so its last planned instant is D-1's, which is handed over"]};

/ Today belongs to the tickerplant until its end of day (#3151). The writer refused a window with rows
/ dated today, but an empty one was written and covered, and rows arriving later that day were never
/ fetched. The plan stops at today's first instant instead, with or without a wdb registered.
.qt.qetl.io.hdb_eod.test_a_plan_into_an_hdb_stops_before_today:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    cfg:enlist[`io]!enlist .qetl.io.hdb[hsym `$(first system"mktemp -d"),"/hdb";`time];
    from:`timestamp$.z.d-2;
    .qunit.assertEquals[.qetl.io.eod_waiting_for[cfg;from;.z.p];enlist .z.d;"today is waiting for end of day"];
    .qunit.assertEquals[.qetl.io.clip_to_eod[`w;cfg;from;.z.p];`timestamp$.z.d;"so the plan ends where today begins"];
    .qunit.assertEquals[.qetl.io.clip_to_eod[`w;cfg;`timestamp$.z.d;.z.p];`timestamp$.z.d;"and a plan of today alone is empty"];
    .qunit.assertEquals[.qetl.io.clip_to_eod[`w;cfg;from;`timestamp$.z.d];`timestamp$.z.d;"a plan ending before today is whole"]};

.qt.qetl.io.hdb_eod.test_today_s_clip_is_not_a_warning:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    cfg:enlist[`io]!enlist .qetl.io.hdb[hsym `$(first system"mktemp -d"),"/hdb";`time];
    lines:.qt.support.captured_log[0b;{[cfg;unused_x] .qetl.io.clip_to_eod[`w;cfg;`timestamp$.z.d-1;.z.p]}[cfg]];
    .qunit.assertEquals[lines[;0];enlist `INFO;"every live plan clips today, so it is an INFO line, not a WARNING"]};

/ A bar's row is stamped with the bar's END, so the day's last window's rows are dated the next day (#3516):
/ the plan stops short by the worker's declared output_reach, or the window is built and then refused.
.qt.qetl.io.hdb_eod.test_a_worker_whose_rows_run_past_its_window_is_clipped_by_its_reach:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    root:hsym `$(first system"mktemp -d"),"/hdb";
    `.qetl.io.default set .qetl.io.hdb[root;`time];
    cfg:.qetl.job.bounded.def `hdb_book_liquidity_1m_backfill;
    today:`timestamp$.z.d;
    .qunit.assertEquals[.qetl.io.output_reach cfg;0D00:01;"the minute-bar worker declares its rows run a bar past the window"];
    .qunit.assertEquals[.qetl.io.clip_to_eod[`w;cfg;today-0D02;today];today-0D00:01;"the last minute waits: its bar is stamped at midnight, which is today's"];
    .qunit.assertEquals[.qetl.io.clip_to_eod[`w;cfg;today-0D02;today-0D00:01];today-0D00:01;"a window ending a bar before midnight is whole"];
    .qunit.assertEquals[.qetl.io.clip_to_eod[`w;cfg;today-0D02;today+0D01];today-0D00:01;"and a plan into today stops at the same place"];
    plain:`output_reach _ cfg;
    .qunit.assertEquals[.qetl.io.clip_to_eod[`w;plain;today-0D02;today];today;"without a reach the plan ends at midnight, as before"]};

.qt.qetl.io.hdb_eod.test_every_bar_worker_declares_its_bar_as_its_reach:{[t]
    ws:`hdb_book_liquidity_1m_backfill`hdb_crypto_book_backfill`hdb_exec_bars_backfill`hdb_order_latency_events_backfill`hdb_order_latency_orders_backfill`hdb_flow_segment_stats_backfill;
    d:.qetl.job.bounded.def each ws;
    .qunit.assertEquals[.qetl.io.output_reach each d;d`align;"a bar is stamped with its end, so the reach is the bar"]};

.qt.qetl.io.hdb_eod.test_an_output_reach_that_is_not_a_timespan_of_zero_or_more_is_refused:{[t]
    f:{.qetl.io.require_output_reach[`w;enlist[`output_reach]!enlist x]};
    .qunit.assertThrows[f;5;"*w's output_reach must be a timespan*";"not a timespan"];
    .qunit.assertThrows[f;-0D00:01;"*w's output_reach must not be negative*";"negative"];
    .qunit.assertEquals[f 0Nn;(::);"null declares none"];
    .qunit.assertEquals[.qetl.io.output_reach enlist[`output_reach]!enlist f 0D00:05;0D00:05;"as declared"];
    .qunit.assertEquals[.qetl.io.require_output_reach[`w;()!()];(::);"absent declares none"]};

/ output_reach may be a niladic lambda, read when the plan is cut, as a source's read_margin is (#3516).
.qt.qetl.io.hdb_eod.test_an_output_reach_lambda_is_read_at_call_and_refused_unless_it_gives_a_timespan:{[t]
    ok:enlist[`output_reach]!enlist {[] 0D00:07};
    .qunit.assertEquals[.qetl.io.output_reach ok;0D00:07;"a lambda's value"];
    .qunit.assertThrows[{.qetl.io.require_output_reach[`w;enlist[`output_reach]!enlist x]};{[a] 0D};"*w's output_reach must take no arguments*";"a parameter"];
    f:{.qetl.io.output_reach enlist[`output_reach]!enlist x};
    .qunit.assertThrows[f;{[] 5};"*must return a finite timespan of zero or more, not type -7*";"a long"];
    .qunit.assertThrows[f;{[] -0D00:01};"*must return a finite timespan of zero or more, not -0D00:01*";"negative: the value is named, not a type"];
    .qunit.assertThrows[f;{[] 0Wn};"*must return a finite timespan of zero or more*";"infinite"];
    .qunit.assertThrows[f;{[] '"boom"};"*output_reach failed: boom*";"a failing lambda says so"];
    .qunit.assertEquals[.qetl.io.output_reach ()!();0D;"none declared is no reach"]};

.qt.qetl.io.hdb_eod.test_the_markout_twins_reach_their_furthest_horizon:{[t]
    d:{.qetl.io.output_reach .qetl.job.bounded.def x};
    .qunit.assertEquals[d `hdb_crypto_markout_backfill;.qpipe.transform.markout_core.reach .qpipe.transform.crypto_markout_outputs.job_spec;"crypto"];
    .qunit.assertEquals[d `hdb_crypto_trade_markout_backfill;d `hdb_crypto_markout_backfill;"crypto trades score at the same horizons"];
    .qunit.assertEquals[d `hdb_eq_markout_backfill;.qpipe.transform.markout_core.reach .qpipe.transform.eq_markout_outputs.job_spec;"equity"];
    .qunit.assertEquals[d each `hdb_fx_markouts_backfill`hdb_fx_markout_wide_backfill;2#.qpipe.transform.markout_core.reach .qpipe.transform.fx_markout_outputs.job_spec;"fx, long and wide"];
    .qunit.assertTrue[all 0D<d each `hdb_crypto_markout_backfill`hdb_eq_markout_backfill`hdb_fx_markouts_backfill;"and each is a real reach"]};

/ The stack was stopped in the evening, or wdb1 died in its save: the day waits for an end of day that never comes, and the refusal
/ said to wait for it, for ever.
.qt.qetl.io.hdb_eod.test_a_day_the_wdb_left_behind_is_refused_with_the_replay_that_writes_it:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[];
    st:.qt.qetl.io.hdb_eod.stack[]; D:.qt.qetl.io.hdb_eod.D;
    .qunit.assertEquals[.qetl.io.left_over[st`root;D];`date$();"waiting, while the wdb has opened no later day"];
    .qt.qetl.io.hdb_eod.open_next st;
    .qunit.assertEquals[.qetl.io.left_over[st`root;D+-3 0 1 1];enlist D;"left over once it has; the day it is on is not"];
    st:.qt.qetl.io.hdb_eod.stack[]; system "mkdir ",(1_string st`root),"/",string D+1;
    .qunit.assertEquals[.qetl.io.left_over[st`root;D];enlist D;"or once a sort process has moved a later one"];
    .qunit.assertEquals[.qetl.io.left_over[`:/no/such/hdb;D];`date$();"no wdb registered"];
    .qunit.assertThrows[.qetl.io.require_eod_done[st`root;`t;];D;"hdb: t: end of day never wrote 2026.11.05, whose end the wdb did not see. `uqs data replay --date 2026-11-05 --apply` writes it*then run this again";"whole, with the command"];
    logs:first system "mktemp -d"; .qetl.io.watch_logs[st`root;hsym `$logs]; system "mkdir ",logs,"/crypto_stp1_2026.11.05";
    .qunit.assertTrue[.qetl.io.missed_day[st`root;D] like "*Its log is gone, so no replay can: move what wdb1 saved of it, wdbhdb/2026.11.05*";"no command that cannot work: the only log is another plant's"];
    system "mkdir ",logs,"/stp1_2026.11.05"; .qunit.assertTrue[.qetl.io.missed_day[st`root;D] like "*uqs data replay*";"an empty log is enough: the replay clears the day"];
    .qunit.assertEquals[.qetl.io.missed_day[st`root;D+1];"";"a day that may still come"];
    `.qetl.io.default set .qetl.io.hdb[st`root;`time]; cfg:.qetl.job.bounded.def `demo_deals_backfill;
    lines:.qt.support.captured_log[0b;{[cfg;D;unused_x] .qetl.io.clip_to_eod[`w;cfg;`timestamp$D-1;`timestamp$D+1]}[cfg;D]];
    .qunit.assertTrue[(`WARNING;1b)~(first[lines] 0;(first[lines] 2) like "range clipped: end of day never wrote 2026.11.05*");"the plan cut there says it"];
    .qunit.assertTrue[(first .qetl.io.missed_why `w) like "missed: end of day never wrote 2026.11.05*";"and the run may"];
    .qunit.assertEquals[.qetl.io.missed_why `w;();"once"]};

/ With a sort process a missed day leaves nothing in the wdb's directory: a nightly backfill wrote one table of it, and from then on
/ nothing said the rest was missing.
.qt.qetl.io.hdb_eod.test_a_day_only_the_log_has_is_not_a_backfills:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[]; st:.qt.qetl.io.hdb_eod.stack[]; D:.qt.qetl.io.hdb_eod.D;
    system "rm -rf ",1_string ` sv st[`wdb],`$string D; .qt.qetl.io.hdb_eod.open_next st;
    logs:(first system "mktemp -d"),"/tplogs"; {[logs;d;n] system "mkdir -p ",f:logs,"/stp1_",string d; (hsym `$f,"/stp1_trade_1") 1: n#0x00}[logs]'[D-4 2 1 0;50 50 8 50];
    .qunit.assertEquals[.qetl.io.eod_waiting[st`root;D-til 5];`date$();"no log root named"];
    .qetl.io.watch_logs[st`root;hsym `$logs];
    .qunit.assertEquals[.qetl.io.eod_waiting[st`root;D-til 5];(D-2),D;"logged and not stored; not a day without rows, nor one before the HDB's first"];
    / a stack seeded with the starter pack's sample: its retention rule never applied
    s:hsym `$first system "mktemp -d"; system "mkdir ",(1_string s),"/2015.01.08"; .qetl.io.watch_eod[s;st`wdb]; .qetl.io.watch_logs[s;hsym `$logs];
    .qunit.assertEquals[.qetl.io.eod_waiting[s;D-til 5];`date$();"the sample's days are not the HDB's first"];
    system "mkdir ",(1_string s),"/",string D-1; .qunit.assertEquals[.qetl.io.eod_waiting[s;D-til 5];enlist D;"its own are"];
    .qunit.assertThrows[.qetl.io.require_eod_done[st`root;`t;];D;"hdb: t: end of day never wrote 2026.11.05, whose end the wdb did not see*";"with the command"];
    system "mkdir ",(1_string st`root),"/",string D; .qunit.assertEquals[.qetl.io.left_over[st`root;D];`date$();"once end of day, or the replay, has written it, it is anyone's"]};

/ Any partition dated later than the plant's day made the live day count as left over, and the replay it named lost the rest of it.
.qt.qetl.io.hdb_eod.test_the_plants_own_day_is_never_left_over:{[t]
    .qt.qetl.io.hdb_eod.setUp_clean[]; st:.qt.qetl.io.hdb_eod.stack[];
    {[st;d;at] system "mkdir -p ",(1_string st at),"/",string d}[st]'[.z.d+2 0 -1;`root`wdb`wdb];
    .qunit.assertEquals[.qetl.io.left_over[st`root;.z.d+-1 0 1];enlist .z.d-1;"yesterday is"]};
