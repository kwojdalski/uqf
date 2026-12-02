/ test_flow_segment_logic_fixes.q - the logic defects a second review of flow segmentation found (#3080), each held as a reference value or a refusal that
/ names its cause. The first (#3063) is test_flow_segment_core_fixes.q; the live job's own (a publish that failed, the live row filters) are in
/ test_flow_segment_live.q.
/ .
/ WHAT IS HELD HERE:
/   completeness is judged over the model's horizons only: a stray horizon is not read, and a window with none at one of them is refused by name;
/   a robust spread that is zero (most short-horizon markouts exactly 0) falls back to the standard deviation, so the curve keeps its scale;
/   a segmentation with no markout_curve is refused by the live job, whose rows could never be complete;
/   a feature reads the books STRICTLY before the trade, sums the levels a side has, refuses levels the tape does not keep, and is null (never a
/     shorter window) where the book in force at its window's start is older than max_age;
/   a decayed trade of weight 1e-15 is not a trade: an entity's size is its effective sample size;
/   a sum of cells weights curve_retain by the trades that had one.

.qt.qetl.segment.logic.dir:"build/test-status-flow-segment-logic-fixes"

.qt.qetl.segment.logic.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.segment.logic.dir];
    system"mkdir -p ",.qt.qetl.segment.logic.dir;
    }

.qt.qetl.segment.logic.setUp_fresh:{[]
    .qt.support.reset_snapshots[];
    .qetl.segment.fitted:(`symbol$())!();
    }

.qt.qetl.segment.logic.tearDown_forget:{[]
    keep:(key .qetl.segment.segmentations) where not (key .qetl.segment.segmentations) like "lg_*";
    .qetl.segment.segmentations:keep#.qetl.segment.segmentations;
    .qetl.segment.ml.root:"lib/ml";
    }

/ --- builders ---------------------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.logic.t0:2026.09.17D10:00:00

.qt.qetl.segment.logic.fit_rows:{[] .qf.demo.flow_markouts[60;11;2026.09.16D00:00:00]}
.qt.qetl.segment.logic.apply_rows:{[] .qf.demo.flow_markouts[60;12;2026.09.17D00:00:00]}

/ One book on (X; a), five levels a side unless the ladders given are shorter.
.qt.qetl.segment.logic.book:{[at;bp;bs;ap;sz]
    ([] sym:enlist `X; source:enlist `a; source_time:enlist at; bid_prices:enlist bp; bid_sizes:enlist bs; ask_prices:enlist ap; ask_sizes:enlist sz)}

/ A tape from books at the given instants, the mid at each given, a one-lot book either side.
.qt.qetl.segment.logic.mid_tape:{[ts;mid]
    n:count ts;
    .qetl.mapped.arrange[.qetl.segment.market.order[];([] sym:n#`X; source:n#`a; source_time:ts; bid_prices:enlist each mid-0.01; bid_sizes:n#enlist enlist 1f; ask_prices:enlist each mid+0.01; ask_sizes:n#enlist enlist 1f)]}

/ A trade on (X; a) at an instant.
.qt.qetl.segment.logic.trade:{[at] ([] sym:enlist `X; venue:enlist `a; source_time:enlist at; price:enlist 100f)}

/ A registered feature's function.
.qt.qetl.segment.logic.fn:{[name] (first .qetl.segment.features name)`fn}

/ --- LOGIC-1: completeness over the model's horizons ------------------------------------------------------------------------------------

.qt.qetl.segment.logic.test_a_stray_horizon_in_the_window_does_not_make_every_trade_incomplete:{[t]
    fit:.qt.qetl.segment.logic.fit_rows[];
    win:.qt.qetl.segment.logic.apply_rows[];
    w0:2026.09.17D00:00:00;
    stray:update horizon:0D00:00:45, source_time:w0+0D01 from 1#select from win where kind=`total;
    clean:.qetl.segment.run[`public_trade_curve;fit;win;w0;w0+1D];
    r:.qetl.segment.run[`public_trade_curve;fit;win,stray;w0;w0+1D];
    .qunit.assertEquals[count clean`rows;180;"the clean window assigns its 180 trades"];
    .qunit.assertEquals[count r`rows;180;"one stray 45s row leaves all 180 assigned, not none"];
    .qunit.assertEquals[r`rows;clean`rows;"and nothing it says changes the rows"]};

.qt.qetl.segment.logic.test_a_stray_horizon_in_the_fit_window_does_not_take_the_fit_to_one_entity:{[t]
    fit:.qt.qetl.segment.logic.fit_rows[];
    w0:2026.09.17D00:00:00;
    stray:update horizon:0D00:00:45 from 1#select from fit where kind=`total;
    / the clean count, not a literal: the demo's draws differ between interpreters (179 on PeachQ, 180 on KDB-X)
    clean:.qetl.segment.fit_size[`public_trade_curve;fit;w0];
    .qunit.assertTrue[clean>100;"the clean fit window has its entities"];
    .qunit.assertEquals[.qetl.segment.fit_size[`public_trade_curve;fit,stray;w0];clean;"a stray row on one trade leaves them all, not 1"];
    tr:.qetl.segment.trades fit,stray;
    .qunit.assertEquals[tr`grid;.qf.demo.flow_horizons;"the grid is the horizon set most trades carry"];
    .qunit.assertEquals[tr`kept;(.qetl.segment.trades fit)`kept;"the trade with the stray horizon is complete over that grid"]};

.qt.qetl.segment.logic.test_a_window_with_no_markout_at_a_horizon_of_the_model_is_refused_by_name:{[t]
    fit:.qt.qetl.segment.logic.fit_rows[];
    win:.qt.qetl.segment.logic.apply_rows[];
    nolast:select from win where horizon<>0D00:02;
    .qunit.assertThrows[.qetl.segment.run[`public_trade_curve;fit;nolast;2026.09.17D00:00:00];2026.09.18D00:00:00;"segment: the window has trades but no markout at horizon 0D00:02:00*";"refused, not published as an empty window whose coverage would be claimed"];
    w:([] range_from:enlist 2026.09.17D00:00:00; range_to:enlist 2026.09.18D00:00:00);
    .qunit.assertThrows[.qpipe.job.hdb_flow_segment_backfill.rows[nolast;fit;w];.qetl.segment.market.empty_tape[];"segment: the window has trades but no markout at horizon*";"the worker's rows refuse it as the run does"];
    .qunit.assertEquals[count .qetl.segment.run[`public_trade_curve;fit;0#win;2026.09.17D00:00:00;2026.09.18D00:00:00]`rows;0;"a window with no trade at all is still nothing to assign"]};

/ --- LOGIC-2: the spread when the MAD is 0 ----------------------------------------------------------------------------------------------

.qt.qetl.segment.logic.test_a_zero_median_absolute_deviation_falls_back_to_the_standard_deviation:{[t]
    b:(60#0f),(20#5f),20#-5f;
    s:100#`X;
    .qunit.assertEquals[.qf.math.robust_std b;0f;"more than half the markouts are exactly 0, so the MAD is 0"];
    .qt.support.assertApprox[distinct .qetl.segment.volatility[s;b;20f];enlist dev b;1e-12;"the curve is divided by the standard deviation, not by 1"];
    wide:(60#0f),(20#50f),20#-50f;
    .qt.support.assertApprox[(distinct .qetl.segment.volatility[s;wide;20f])%distinct .qetl.segment.volatility[s;b;20f];enlist 10f;1e-12;"tails ten times as wide give a scale ten times as large: the curve keeps its scale invariance"];
    .qt.support.assertApprox[.qetl.segment.market_volatility b;dev b;1e-12;"and the market's figure, which is what a model stores"];
    .qunit.assertEquals[.qetl.segment.market_volatility 100#0f;0n;"a set that does not vary at all has no spread: null"];
    .qt.support.assertApprox[.qetl.segment.market_volatility 1 2 3 4 100f;1.4826;1e-12;"the robust estimator stays the default where the MAD is not 0"]};

/ --- LOGIC-4: a live job needs a curve to complete ---------------------------------------------------------------------------------------

.qt.qetl.segment.logic.test_a_segmentation_with_no_markout_curve_is_refused_by_the_live_check:{[t]
    .qetl.segment.define[`lg_nocurve;`entity`features`window`model`label`input!(`trade;`size`aggressor`time_of_day;`single;`name`params!(`kmeans;`k`seed!(2;7));`name`params!(`named;enlist[`names]!enlist `a`b);`crypto_trade_markout)];
    .qunit.assertThrows[.qetl.segment.live_check;`lg_nocurve;"segment: lg_nocurve has no markout_curve feature*";"its rows would be complete:0b with horizons:0 for ever"];
    .qunit.assertEquals[.qetl.segment.live_check `public_trade_curve;`public_trade_curve;"the shipped segmentation, which has a curve, is still fit for it"]};

/ --- LOGIC-5: the books strictly before the trade ----------------------------------------------------------------------------------------

.qt.qetl.segment.logic.test_a_book_stamped_at_the_trade_is_not_the_book_it_was_made_into:{[t]
    T:.qt.qetl.segment.logic.t0;
    b:.qt.qetl.segment.logic.book;
    / the pre-trade book is 3 v 1 on each of five levels (0.5); the book stamped at the trade's instant is what the trade left: 0.1 v 1.9 (-0.9)
    tape:.qetl.mapped.arrange[.qetl.segment.market.order[];(b[T-0D00:00:01;99.99-0.01*til 5;5#3f;100.01+0.01*til 5;5#1f]),b[T;99.99-0.01*til 5;5#0.1;100.01+0.01*til 5;5#1.9]];
    ta:.qetl.segment.market.attach[.qt.qetl.segment.logic.trade T;tape;0D];
    .qunit.assertEquals[ta`book_age;enlist 0D00:00:01;"the book in force is the one before the trade"];
    p:`max_age`levels!(0D00:00:10;5);
    .qt.support.assertApprox[(.qt.qetl.segment.logic.fn[`book_imbalance][ta;enlist[`tape]!enlist tape;p])`book_imbalance;enlist 0.5;1e-12;"its imbalance is 0.5, not the -0.9 the trade left"];
    / a tape whose only book is stamped at the trade has no book before it
    only:.qetl.mapped.arrange[.qetl.segment.market.order[];b[T;99.99-0.01*til 5;5#0.1;100.01+0.01*til 5;5#1.9]];
    to:.qetl.segment.market.attach[.qt.qetl.segment.logic.trade T;only;0D];
    .qunit.assertEquals[to`book_age;enlist 0Nn;"no book before the trade: no book in force"];
    .qunit.assertEquals[(.qt.qetl.segment.logic.fn[`book_imbalance][to;enlist[`tape]!enlist only;p])`book_imbalance;enlist 0n;"and so a null, never the trade's own effect"]};

/ --- LOGIC-6: the levels a side has ------------------------------------------------------------------------------------------------------

.qt.qetl.segment.logic.test_a_side_thinner_than_the_levels_asked_is_summed_over_the_levels_it_has:{[t]
    T:.qt.qetl.segment.logic.t0;
    thin:.qetl.mapped.arrange[.qetl.segment.market.order[];.qt.qetl.segment.logic.book[T-0D00:00:01;4#99.99;4#3f;4#100.01;4#1f]];
    ta:.qetl.segment.market.attach[.qt.qetl.segment.logic.trade T;thin;0D];
    p:`max_age`levels!(0D00:00:10;5);
    v:(.qt.qetl.segment.logic.fn[`book_imbalance][ta;enlist[`tape]!enlist thin;p])`book_imbalance;
    .qt.support.assertApprox[v;enlist 0.5;1e-12;"four levels of 3 against 4 of 1 is 12-4 over 12+4, not a null set aside"];
    .qunit.assertThrows[.qetl.segment.part["feature";.qetl.segment.features;];`name`params!(`book_imbalance;enlist[`levels]!enlist 10);"segment: feature book_imbalance: levels must be from 1 to 5*";"levels the tape does not keep are refused by name"];
    .qunit.assertEquals[(.qetl.segment.part["feature";.qetl.segment.features;`name`params!(`book_imbalance;enlist[`levels]!enlist 5)]) 0;`book_imbalance;"the tape's own depth is accepted"]};

/ --- LOGIC-7: a stale base is null, not a shorter window ----------------------------------------------------------------------------------

.qt.qetl.segment.logic.test_a_window_whose_base_book_is_stale_has_no_volatility_rather_than_a_zero:{[t]
    T:.qt.qetl.segment.logic.t0;
    p:`window`step`max_age!(0D00:00:30;0D00:00:01;0D00:00:10);
    / the mid moves 100 -> 101 at T-20s. A base 45s old is 15s old at the window's start (T-30s): past max_age 10s
    stale:.qt.qetl.segment.logic.mid_tape[T-0D00:00:45 0D00:00:20 0D00:00:01;100 101 101f];
    ts:.qetl.segment.market.attach[.qt.qetl.segment.logic.trade T;stale;0D00:00:30];
    .qunit.assertEquals[(.qetl.segment.market.vol_of[`rv;ts;enlist[`tape]!enlist stale;p])`rv;enlist 0n;"a base too old to be a state: null, not the 0 of the shortened window"];
    / a base 31s old is 1s old at the start: the window is whole and sees the move
    fresh:.qt.qetl.segment.logic.mid_tape[T-0D00:00:31 0D00:00:20 0D00:00:01;100 101 101f];
    tf:.qetl.segment.market.attach[.qt.qetl.segment.logic.trade T;fresh;0D00:00:30];
    .qt.support.assertApprox[(.qetl.segment.market.vol_of[`rv;tf;enlist[`tape]!enlist fresh;p])`rv;enlist 1e4*log 101%100;1e-9;"a fresh base: the realised volatility of the move, 99.5 bps"];
    / a window the market began inside has nothing older to be stale
    young:.qt.qetl.segment.logic.mid_tape[T-0D00:00:20 0D00:00:01;101 101f];
    ty:.qetl.segment.market.attach[.qt.qetl.segment.logic.trade T;young;0D00:00:30];
    .qunit.assertEquals[(.qetl.segment.market.windows_with[ty;enlist[`tape]!enlist young;0D00:00:30;0D00:00:10])`based;enlist 1b;"no book before the window's start is not a stale one"]};

.qt.qetl.segment.logic.test_a_window_whose_base_book_is_stale_has_no_order_flow_rather_than_a_zero:{[t]
    T:.qt.qetl.segment.logic.t0;
    p:`window`max_age!(0D00:00:10;0D00:00:10);
    f:.qt.qetl.segment.logic.fn`ofi_10s;
    / the window is [T-10s, T): the base is the last book at or before T-10s
    old:.qt.qetl.segment.logic.mid_tape[T-0D00:00:25 0D00:00:05;100 100f];
    to:.qetl.segment.market.attach[.qt.qetl.segment.logic.trade T;old;0D00:00:10];
    .qunit.assertEquals[(f[to;enlist[`tape]!enlist old;p])`ofi_10s;enlist 0n;"the base is 15s old at the window's start: null, not a flow of 0"];
    near:.qt.qetl.segment.logic.mid_tape[T-0D00:00:15 0D00:00:05;100 101f];
    tn:.qetl.segment.market.attach[.qt.qetl.segment.logic.trade T;near;0D00:00:10];
    .qunit.assertEquals[0=count (f[tn;enlist[`tape]!enlist near;p])`ofi_10s;0b;"a base 5s old is a base"];
    .qunit.assertEquals[null first (f[tn;enlist[`tape]!enlist near;p])`ofi_10s;0b;"and the flow is a number"]};

/ --- LOGIC-9: the effective sample size ---------------------------------------------------------------------------------------------------

.qt.qetl.segment.logic.test_a_trade_weighted_to_nothing_by_a_decay_does_not_count_as_one:{[t]
    .qetl.segment.define[`lg_decay;`entity`features`window`model`label`input`min_sample`shrink`min_fit!(`sym;`size`burstiness;`name`params!(`exp_decay;enlist[`halflife]!enlist 0D01);`name`params!(`tiers;`column`edges!(`size_log;enlist 9f));`name`params!(`named;enlist[`names]!enlist `small`big);`crypto_trade_markout;5;10f;1)];
    one:{[f;at;sz] ([] source_time:2#at; venue:2#`a; fill_id:2#enlist f; sym:2#`X; side:2#1; size:2#sz; price:2#100f; horizon:0D00:00:01 0D00:00:10; kind:2#`total; move:0.01 0.02)};
    / one trade now and four 48 half-lives (2 days at a half-life of an hour) ago, weight 3.6e-15: five trades by count, one by weight
    r:raze (one["a";2026.09.16D23:00:00;1f];one["b";2026.09.14D23:00:00;1f];one["c";2026.09.14D23:00:01;1f];one["d";2026.09.14D23:00:02;1f];one["e";2026.09.14D23:00:03;1f]);
    p:.qetl.segment.prepare[`lg_decay;r;2026.09.17D00:00:00;0Wp];
    .qunit.assertEquals[(p`insufficient;count p`entities);(1;0);"an entity of one trade's weight is below min_sample 5, not an entity of five"];
    / the same five trades inside one trailing window, each weight 1
    near:raze one'[("a";"b";"c";"d";"e");2026.09.16D18:00:00+0D01*til 5;5#1f];
    .qetl.segment.define[`lg_trail;`entity`features`window`model`label`input`min_sample`shrink`min_fit!(`sym;`size`burstiness;`name`params!(`trailing;enlist[`span]!enlist 1D);`name`params!(`tiers;`column`edges!(`size_log;enlist 9f));`name`params!(`named;enlist[`names]!enlist `small`big);`crypto_trade_markout;5;10f;1)];
    c:.qetl.segment.prepare[`lg_trail;near;2026.09.17D00:00:00;0Wp];
    .qunit.assertEquals[(first (c`entities)`n_trades;first (c`entities)`notional);(5;500f);"a trailing window's weights are 0 or 1, so its effective size is the count and its notional the sum"]};

/ --- LOGIC-10: a sum of cells and the curves that have a retain -----------------------------------------------------------------------------

.qt.qetl.segment.logic.test_curve_retain_is_summed_by_the_trades_that_have_one:{[t]
    cid:.qetl.segment.config_id `public_trade_curve;
    / 11 trades of one segment: nine flat curves (retain null) and one of retain 1 in the 10:00 cell, one of retain 0 in the 10:05 cell
    r:([] source_time:(10#2026.09.17D10:01:00),2026.09.17D10:06:00; venue:11#`a; sym:11#`X; segment:11#0; label:11#`noise; confidence:11#0.5; n_trades:11#1; notional:11#1f;
        curve_end:11#0f; curve_peak:11#0f; curve_retain:(9#0n),1 0f; model_id:11#`m; config_id:11#cid);
    c:.qpipe.transform.segment_cells.rows r;
    .qunit.assertEquals[c`retain_entities;1 1;"each cell says how many of its trades have a retain"];
    .qunit.assertEquals[c`entities;10 1;"of the entities it holds"];
    s:.qetl.segment.tools.summed[`public_trade_curve;c;20];
    .qt.support.assertApprox[(s`segments)`curve_retain;enlist 0.5;1e-12;"the mean of the two retains, 1 and 0, not 10 to 1 toward the cell of flat curves"];
    .qt.support.assertApprox[(s`segments)`curve_end;enlist 0f;1e-12;"the other curve figures are every entity's, and are unchanged"];
    old:(enlist `retain_entities) _ c;
    .qunit.assertThrows[.qetl.segment.tools.summed[`public_trade_curve;;20];old;"segment: the cells have no retain_entities column*";"cells written before the column are refused by name, not summed wrongly"]};

/ #3102: windows_with finds each window's base by bisection; it must give what the scan it replaced gave, over ties, a book exactly at the
/ window's start, books all before it and none before it.
.qt.qetl.segment.logic.scan_windows:{[tm;reach;max_age;lo;hi;t1]
    if[lo>=hi; :(`long$();1b)];
    ix:lo+til hi-lo;
    ts:tm ix;
    t0:t1-reach;
    before:sum ts<t0;
    exact:(before<count ts) and t0=ts before;
    has_base:(before>0) and not exact;
    stale:has_base and max_age<t0-ts before-1;
    start:$[has_base and not stale; before-1; before];
    (ix start+til (count ix)-start;not stale)}

.qt.qetl.segment.logic.test_the_base_found_by_bisection_is_the_one_a_scan_finds:{[t]
    T:.qt.qetl.segment.logic.t0;
    ts:T+0D00:00:01*0 0 1 3 3 3 7 8 8 20 20 21 40;
    tape:([] source_time:ts);
    ends:T+0D00:00:01*0 1 2 3 4 7 8 9 19 20 21 25 41 60 100;
    tr:([] source_time:ends; tape_lo:(count ends)#0; tape_hi:(count ends)#count ts);
    w:.qetl.segment.market.windows_with[tr;enlist[`tape]!enlist tape;0D00:00:05;0D00:00:03];
    want:.qt.qetl.segment.logic.scan_windows[ts;0D00:00:05;0D00:00:03;0;count ts]'[ends];
    .qunit.assertEquals[w`ix;want@\:0;"every trade's window rows"];
    .qunit.assertEquals[w`based;want@\:1;"and whether each has its base"];
    one:.qetl.segment.market.windows_with[([] source_time:enlist T+0D00:00:10;tape_lo:enlist 4;tape_hi:enlist 5);enlist[`tape]!enlist tape;0D00:00:05;0D00:00:03];
    .qunit.assertEquals[(one`ix;one`based);(enlist enlist 4;enlist 1b);"a one-book window"]}
