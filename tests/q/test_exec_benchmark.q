/ test_exec_benchmark.q - the one computation of the execution benchmark rows (.qt.qpipe.transform.exec_benchmark, #3067).
/ .
/ The live jobs and their twins call trade_rows and fill_rows, which put the plant's rows into the library's vocabulary and call the dispatcher. What is held here is that assembly:
/ which rows are judged, at what level, what is recorded, that the values are the dispatcher's, and that the guide's table is the registry's and the jobs' set.

.qt.qpipe.transform.exec_benchmark.t0:2026.09.17D10:00:00.000000000

/ One venue's books a second apart for two minutes on sym X, the mid walking the library tests' steps.
.qt.qpipe.transform.exec_benchmark.books:{[]
    n:121;
    mid:100f+0.01*n#0 1 2 1 0 -1 0 1 3 2;
    ([] source_time:.qt.qpipe.transform.exec_benchmark.t0+1000000000*til n; sym:n#`X; venue:n#`V1; bid:mid-0.005; ask:mid+0.005; clock:n#`venue)}

/ The library's vocabulary for the same books.
.qt.qpipe.transform.exec_benchmark.book:{[]
    b:.qt.qpipe.transform.exec_benchmark.books[];
    select time:source_time, sym, venue:venue, mid:0.5*(bid+ask), bid, ask, bid_size:0n, ask_size:0n from b}

/ Three prints: a buy, a sell, and one whose aggressor the venue did not report.
.qt.qpipe.transform.exec_benchmark.prints:{[]
    ([] source_time:.qt.qpipe.transform.exec_benchmark.t0+1000000000*5 8 12; venue:3#`V1; sym:3#`X; side:1 -1 0; price:100.03 100.0 100.01; size:2 1 1f; trade_id:("p1";"p2";"p3"))}

.qt.qpipe.transform.exec_benchmark.test_a_print_is_judged_by_the_dispatcher_at_market_and_one_with_no_aggressor_is_not_judged:{[t]
    r:.qpipe.transform.exec_benchmark.trade_rows[.qt.qpipe.transform.exec_benchmark.prints[];.qt.qpipe.transform.exec_benchmark.books[]];
    .qunit.assertEquals[distinct r`trade_id;("p1";"p2");"the print with side 0 has no sign to cost with: not judged"];
    .qunit.assertEquals[(distinct r`level;distinct r`judged;distinct r`feed);(enlist `market;enlist `market;enlist `trade);"market rows, judged at market"];
    p:.qt.qpipe.transform.exec_benchmark.prints[];
    tr:([] time:p`source_time; sym:p`sym; venue:p`venue; price:p`price; size:p`size; side:p`side; level:`market) where (p`side) in 1 -1;
    m:enlist[`book]!enlist .qt.qpipe.transform.exec_benchmark.book[];
    one:{[tr;m;r;n]
        want:.qf.exec.bench_measure[n;tr;m;::];
        got:exec val from r where benchmark=n;
        (got~want where not null want)}[tr;m;r];
    .qunit.assertTrue[all one each .qpipe.transform.exec_benchmark.names`trade;"each value is the dispatcher's, in the print's order"];
    / worked by hand: the buy at 100.03 against the mid at second 5 (the walk's step 5 is -1, mid 99.99): 1e4*(100.03-99.99)/99.99
    .qt.support.assertApprox[first exec val from r where benchmark=`mid_at_trade, trade_id~\:"p1";99.99;1e-12;"the mid at the buy is the book's at second 5"]};

.qt.qpipe.transform.exec_benchmark.test_a_book_on_another_clock_or_one_sided_is_no_reference:{[t]
    b:.qt.qpipe.transform.exec_benchmark.books[];
    receipt:update clock:`receipt from b;
    .qunit.assertEquals[count .qpipe.transform.exec_benchmark.trade_rows[.qt.qpipe.transform.exec_benchmark.prints[];receipt];0;"a book on the receipt clock is not the venue's: nothing is judged"];
    one_sided:update bid:0n from b;
    .qunit.assertEquals[count .qpipe.transform.exec_benchmark.book_of one_sided;0;"a book with no bid is no mid"];
    / hunt 1220 execbench #1: an infinite side passed bid>0f and published an infinite mid
    .qunit.assertEquals[count .qpipe.transform.exec_benchmark.book_of update ask:0w from b;0;"a book with an infinite ask is no mid"];
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.keep update bid:0w from b;(count b)#0b;"and the live job does not keep it"];
    .qunit.assertEquals[(.qpipe.transform.exec_benchmark.book_of b)`time;b`source_time;"the rest are kept by time"]};

.qt.qpipe.transform.exec_benchmark.test_a_fill_with_a_parent_is_a_parent_row_judged_at_each_benchmarks_own_level:{[t]
    exe:([] source_time:.qt.qpipe.transform.exec_benchmark.t0+1000000000*20 30; venue:2#`V1; sym:2#`X; side:1 1; size:1 2f; price:100.04 100.05; fill_id:("a1";"a2"); clock:2#`venue);
    fo:([] fill_id:("a1";"a2"); parent_id:("P1";""); placed_time:.qt.qpipe.transform.exec_benchmark.t0+1000000000*10 15; liquidity:`aggressive`passive);
    po:([] parent_id:enlist "P1"; sym:enlist `X; side:enlist 1; decision_time:enlist .qt.qpipe.transform.exec_benchmark.t0+1000000000*5; start_time:enlist .qt.qpipe.transform.exec_benchmark.t0+1000000000*10; end_time:enlist .qt.qpipe.transform.exec_benchmark.t0+1000000000*40; total_qty:enlist 3f; limit_price:enlist 0n);
    r:.qpipe.transform.exec_benchmark.fill_rows[exe;.qt.qpipe.transform.exec_benchmark.books[];fo;po];
    a1:select from r where trade_id~\:"a1";
    a2:select from r where trade_id~\:"a2";
    .qunit.assertEquals[(distinct a1`level;distinct a1`parent_id);(enlist `parent;enlist "P1");"a1's parent is known"];
    .qunit.assertEquals[(distinct a2`level;distinct a2`parent_id);(enlist `fill;enlist "");"a2 names none"];
    .qunit.assertEquals[asc distinct a1`judged;`market`parent;"a1 is judged at market by the market benchmarks and at parent by the parent's"];
    .qunit.assertTrue[(`arrival_mid in a1`benchmark) and not `arrival_mid in a2`benchmark;"a parent benchmark has a value for a1 only: never a guess"];
    .qunit.assertTrue[(`queue_drift in a2`benchmark) and not `queue_drift in a1`benchmark;"queue drift is the passive fill's: a1 crossed the spread"];
    / the parent's arrival mid is the mid at its start (second 10, the book's step 0 of the next cycle: 100.00 + 0.01*0 ... = the walk's 10th step) read through the dispatcher
    m:`book`parents!(.qt.qpipe.transform.exec_benchmark.book[];select parent_id:`P1, side, decision_time, start_time, end_time, total_qty, limit_price from po);
    tr:([] time:enlist .qt.qpipe.transform.exec_benchmark.t0+1000000000*20; sym:enlist `X; venue:enlist `V1; price:enlist 100.04; size:enlist 1f; side:enlist 1; level:enlist `parent; placed_time:enlist .qt.qpipe.transform.exec_benchmark.t0+1000000000*10; liquidity:enlist `aggressive; parent_id:enlist `P1);
    .qt.support.assertApprox[first exec val from a1 where benchmark=`arrival_mid;first .qf.exec.bench_measure[`arrival_mid;tr;m;::];1e-12;"the parent's arrival mid, the dispatcher's"]};

.qt.qpipe.transform.exec_benchmark.test_a_fill_on_the_receipt_clock_or_with_no_side_is_not_judged_and_the_keep_says_so:{[t]
    exe:([] source_time:(.qt.qpipe.transform.exec_benchmark.t0+1000000000*20;.qt.qpipe.transform.exec_benchmark.t0+1000000000*30;0Np); venue:3#`V1; sym:3#`X; side:1 0 1; size:1 2 1f; price:100.04 100.05 100.0; fill_id:("a1";"a2";"a3"); clock:`receipt`venue`venue);
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.keep exe;000b;"a receipt-clock fill, one with no side and one with no time: none is kept"];
    r:.qpipe.transform.exec_benchmark.fill_rows_live[exe;.qt.qpipe.transform.exec_benchmark.books[]];
    .qunit.assertEquals[count r;0;"and none is judged"];
    bk:.qt.qpipe.transform.exec_benchmark.books[];
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.keep bk;(count bk)#1b;"every venue-clock two-sided book is kept"];
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.keep update bid:0n from bk;(count bk)#0b;"and none with a side missing"]};

.qt.qpipe.transform.exec_benchmark.test_the_horizon_reach_and_steps_come_from_the_registrys_reversion:{[t]
    h:((.qf.exec.bench_measures `reversion)`defaults)`horizons;
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.horizon[];(max h)+0D00:00:01;"a settling second beyond the longest"];
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.steps[];(enlist 0D),h;"zero, then each horizon"];
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.reach_before[];.qf.mkt.reference_max_age;"the age a book may have"]};

.qt.qpipe.transform.exec_benchmark.test_pretrade_cost_needs_a_declared_sigma_and_volume_and_a_fit:{[t]
    exe:([] source_time:enlist .qt.qpipe.transform.exec_benchmark.t0+1000000000*20; venue:enlist `V1; sym:enlist `X; side:enlist 1; size:enlist 1f; price:enlist 100.04; fill_id:enlist "a1"; clock:enlist `venue);
    fo:([] fill_id:enlist "a1"; parent_id:enlist ""; placed_time:enlist .qt.qpipe.transform.exec_benchmark.t0+1000000000*10; liquidity:enlist `aggressive);
    r:.qpipe.transform.exec_benchmark.fill_rows[exe;.qt.qpipe.transform.exec_benchmark.books[];fo;0#.qpipe.transform.exec_benchmark.parent_orders_in];
    .qunit.assertFalse[`pretrade_cost in r`benchmark;"no declaration, no fit: no row, and no default stands in"];
    .qunit.assertEquals[first .qpipe.transform.exec_benchmark.fit_for[enlist `X;enlist .qt.qpipe.transform.exec_benchmark.t0];`;"no fit to pick"]};

/ ------------------------------------------------------------------ THE GUIDE

/ The rows of one table of the guide: those between its heading and the next one, whose first cell is a backticked name.
.qt.qpipe.transform.exec_benchmark.guide_rows:{[heading]
    lines:read0 hsym `$"docs/guides/execution-benchmarks.md";
    from_i:first where heading~/:lines;
    rest:(from_i+1)_lines;
    upto:first where {"#"=first x} each rest;
    section:upto#rest;
    section where {"  | `"~5#x} each section}

.qt.qpipe.transform.exec_benchmark.test_the_guides_table_is_the_registry_row_for_row_and_the_jobs_set:{[t]
    rows:.qt.qpipe.transform.exec_benchmark.guide_rows "## The benchmarks";
    cells:{[r] trim each "|" vs r} each rows;
    named:{`$ssr[x 1;"`";""]} each cells;
    reg:0!.qf.exec.bench_measures;
    .qunit.assertEquals[asc named;asc reg`name;"the guide's table is the registry, row for row"];
    levels:{`$x 2} each cells;
    .qunit.assertEquals[levels;(reg`level) (reg`name)?named;"each with the registry's level"];
    units:{`$x 4} each cells;
    .qunit.assertEquals[units;(reg`unit) (reg`name)?named;"and unit"];
    kinds:{`$x 3} each cells;
    .qunit.assertEquals[kinds;(reg`kind) (reg`name)?named;"and kind"];
    jobs:{" " vs x 5} each cells;
    in_prints:named where {`prints in `$x} each jobs;
    in_fills:named where {`fills in `$x} each jobs;
    .qunit.assertEquals[asc in_prints;asc .qpipe.transform.exec_benchmark.names`trade;"the benchmarks the guide says the print job publishes are the job's set"];
    .qunit.assertEquals[asc in_fills;asc .qpipe.transform.exec_benchmark.names`fill;"and the fill job's"]};

/ A fill id is matched to its order as a string: unique ids interned as symbols would grow the pool for the life of the live job (#3264 ETLSRC-11).
.qt.qpipe.transform.exec_benchmark.test_fill_ids_are_matched_without_interning_a_symbol:{[t]
    n:40;
    ids:{"etlsrc11_fill_",string x} each til n;
    exe:([] source_time:.qt.qpipe.transform.exec_benchmark.t0+1000000000*20+til n; venue:n#`V1; sym:n#`X; side:n#1; size:n#1f; price:n#100.04; fill_id:ids; clock:n#`venue);
    fo:([] fill_id:reverse ids; parent_id:n#enlist ""; placed_time:reverse .qt.qpipe.transform.exec_benchmark.t0+1000000000*10+til n; liquidity:n#`aggressive);
    before:.Q.w[]`syms;
    r:.qpipe.transform.exec_benchmark.fills_of[exe;fo;0#.qpipe.transform.exec_benchmark.parent_orders_in];
    after:.Q.w[]`syms;
    .qunit.assertEquals[(r`t)`placed_time;.qt.qpipe.transform.exec_benchmark.t0+1000000000*10+til n;"each fill finds its own order's placement"];
    .qunit.assertEquals[after-before;0;"and no symbol was interned for an id"]};

/ #3263 ETLINST-10: books of one source_time from two venues were left in arrival order, and the as-of
/ reads the last of them - so the live job and its twin, fed the same books in another order, judged a
/ trade against different books. They are put in venue order.
.qt.qpipe.transform.exec_benchmark.test_books_of_one_instant_are_read_in_venue_order_whatever_their_arrival:{[t]
    t0:.qt.qpipe.transform.exec_benchmark.t0;
    b:([] source_time:2#t0; sym:2#`X; venue:`V2`V1; bid:100 101f; ask:100.01 101.01; clock:2#`venue);
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.book_of b;.qpipe.transform.exec_benchmark.book_of reverse b;"the same books whichever arrived first"];
    .qunit.assertEquals[exec venue from .qpipe.transform.exec_benchmark.book_of b;`V1`V2;"in venue order"];
    p:([] source_time:enlist t0+1000000000; venue:enlist `V1; sym:enlist `X; side:enlist 1; price:enlist 101.02; size:enlist 1f; trade_id:enlist "p1");
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.trade_rows[p;b];.qpipe.transform.exec_benchmark.trade_rows[p;reverse b];"and so the same benchmark rows"]};

/ #3341 (ETLINST3-5): a day fitted again stores a second snapshot with the same fit_to; the tie went to the larger md5 id, so the
/ superseded fit was used about half the time. The one recorded last wins, as in vol_measure.
.qt.qpipe.transform.exec_benchmark.test_a_day_fitted_again_uses_the_fit_recorded_last_in_either_store_order:{[t]
    old:`exec_cost_model_ffff0000aaaa; new:`exec_cost_model_0000ffffaaaa;
    fits:([] sym:`X`X; fit_from:2#2026.09.10D00:00; fit_to:2#2026.09.17D00:00; model_id:old,new; recorded:2026.09.17D01:00 2026.09.17D02:00);
    pick:{[f] `.qpipe.transform.exec_benchmark.cache set f; `.qpipe.transform.exec_benchmark.cached_at set .z.p;
        first .qpipe.transform.exec_benchmark.fit_for[enlist `X;enlist 2026.09.17D10:00:00]};
    got:(pick fits;pick reverse fits);
    `.qpipe.transform.exec_benchmark.cache set ();
    `.qpipe.transform.exec_benchmark.cached_at set 0Np;
    .qunit.assertEquals[got;(new;new);"the re-fit, whichever was stored first"]};

/ #3341 (ETLINST3-6): a print or fill at a price of 0 or 0w was judged and published as an infinite or -10000 bps benchmark.
.qt.qpipe.transform.exec_benchmark.test_a_print_or_fill_with_an_unusable_price_or_size_is_not_judged_and_not_kept:{[t]
    bk:.qt.qpipe.transform.exec_benchmark.books[];
    p:update price:0w 0 100.01, size:2 1 0f, side:1 -1 1 from .qt.qpipe.transform.exec_benchmark.prints[];
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.keep p;000b;"an infinite price, a zero price and a zero size: none is kept"];
    .qunit.assertEquals[count .qpipe.transform.exec_benchmark.trade_rows[p;bk];0;"and none is judged"];
    exe:([] source_time:.qt.qpipe.transform.exec_benchmark.t0+1000000000*20 30; venue:2#`V1; sym:2#`X; side:1 -1; size:1 0w; price:0 100.05; fill_id:("a1";"a2"); clock:2#`venue);
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.keep exe;00b;"a fill at 0 and one of infinite size are not kept"];
    .qunit.assertEquals[count .qpipe.transform.exec_benchmark.fill_rows_live[exe;bk];0;"nor judged"]};

/ Parent ids are matched as strings, as fill ids are: one interned per parent grew the symbol pool for the life of a
/ backfill process, window after window (#3430).
.qt.qpipe.transform.exec_benchmark.test_parent_ids_are_never_interned:{[t]
    batch:{[k;n]
        ids:{"q3430parent",string x} each k+til n;
        fo:([] fill_id:{"q3430fill",string x} each k+til n; parent_id:ids; placed_time:n#.qt.qpipe.transform.exec_benchmark.t0; liquidity:n#`aggressive);
        po:([] parent_id:ids; sym:n#`X; side:n#1; decision_time:n#.qt.qpipe.transform.exec_benchmark.t0; start_time:n#.qt.qpipe.transform.exec_benchmark.t0; end_time:n#.qt.qpipe.transform.exec_benchmark.t0+0D01; total_qty:n#1f; limit_price:n#0n);
        exe:([] source_time:n#.qt.qpipe.transform.exec_benchmark.t0+0D00:00:01; venue:n#`V1; sym:n#`X; side:n#1; size:n#1f; price:n#100f; fill_id:fo`fill_id; clock:n#`venue);
        .qpipe.transform.exec_benchmark.fills_of[exe;fo;po]};
    batch[0;10];
    s0:.Q.w[]`syms;
    p:batch[1000;500];
    .qunit.assertEquals[(.Q.w[]`syms)-s0;0;"500 new parents intern no symbol"];
    .qunit.assertEquals[(distinct p[`t]`level;first p[`t]`parent_id;first p[`parents]`parent_id);(enlist `parent;"q3430parent1000";"q3430parent1000");"each fill is a parent row, its parent id a string"]};

/ hunt 1220 execbench #3: an amended parent (two rows of one parent_id) is its last row, and a child on the other side from its parent is
/ judged as a fill - neither aborts the whole window, as the library's refusals did
.qt.qpipe.transform.exec_benchmark.test_an_amended_parent_or_a_child_of_the_other_side_does_not_abort_the_window:{[t]
    f:.qpipe.source.hdb_exec_benchmark_fills.fixture[];
    po:f`parent_orders;
    rows:{[f;po] .qpipe.transform.exec_benchmark.fill_rows[f`executions;f`market_data;f`fill_orders;po]}[f];
    good:rows po;
    amended:rows po,update end_time:end_time+0D00:00:05 from po;
    .qunit.assertEquals[count amended;count good;"an amended parent judges every fill"];
    .qunit.assertEquals[exec val from amended where benchmark=`end_mid;exec val from (rows update end_time:end_time+0D00:00:05 from po) where benchmark=`end_mid;"by its last row"];
    other:rows update side:-1 from po;
    .qunit.assertTrue[0<count other;"a window with a child on the other side is still judged"];
    .qunit.assertEquals[exec distinct level from other;enlist `fill;"its children as fills"]};

/ hunt 1220 execbench #9: a redelivered fill_orders row (a corrected placed_time) is the one used
.qt.qpipe.transform.exec_benchmark.test_a_redelivered_order_is_its_last_delivery:{[t]
    f:.qpipe.source.hdb_exec_benchmark_fills.fixture[];
    fo:(f`fill_orders),([] fill_id:enlist "f3"; parent_id:enlist ""; placed_time:enlist 2026.09.17D10:00:35; liquidity:enlist `passive);
    p:.qpipe.transform.exec_benchmark.fills_of[f`executions;fo;f`parent_orders];
    .qunit.assertEquals[(p`t)[`placed_time] first where (p`ids)~\:"f3";2026.09.17D10:00:35;"the corrected placement"]};

/ Two syms reuse a fill id, and fill_orders names a fill by its id alone: an order whose parent is of another sym is not the fill's own.
.qt.qpipe.transform.exec_benchmark.test_a_fill_is_not_the_child_of_another_syms_parent:{[t]
    f:.qpipe.source.hdb_exec_benchmark_fills.fixture[];
    / Y's fill carries the id of X's f1, with no order of its own
    exe:(f`executions),update sym:`Y, venue:`V2 from 1#f`executions;
    md:(f`market_data),update sym:`Y from f`market_data;
    of:{[exe;md;fo;po] select from .qpipe.transform.exec_benchmark.fill_rows[exe;md;fo;po] where trade_id like "f1"}[exe;md];
    r:of[f`fill_orders;f`parent_orders];
    .qunit.assertEquals[exec distinct level from r where sym=`X;enlist `parent;"X's fill is P1's child"];
    y:select from r where sym=`Y;
    .qunit.assertEquals[(distinct y`level;distinct y`judged;distinct y`parent_id);(enlist `fill;enlist `market;enlist "");"Y's has no order: the market benchmarks and nothing of a placement or a parent"];
    / with an order of its own, delivered after X's, each keeps its own
    fo:(f`fill_orders),([] fill_id:enlist "f1"; parent_id:enlist "P2"; placed_time:enlist 2026.09.17D10:00:12; liquidity:enlist `passive);
    po:(f`parent_orders),update parent_id:enlist "P2", sym:`Y from f`parent_orders;
    b:of[fo;po];
    .qunit.assertEquals[exec distinct parent_id by sym from b;`X`Y!(enlist "P1";enlist "P2");"told apart by the parent's sym"];
    .qunit.assertEquals[.qpipe.transform.exec_benchmark.order_of[exe;fo;po];0 1 2 0N 3;"each fill's order row"]};
