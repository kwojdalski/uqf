/ test_lob.q - the order-book family's shared sweep, .qf.mkt.lob_ladder and .qf.mkt.lob_sweep (#3125).
/ .
/ Every expected value is worked by hand in the comment above it. The reference ask
/ ladder is 1m at 1.1001, 2m at 1.1003, 3m at 1.1006 (6m deep); the reference bid
/ ladder is 1m at 1.0999, 5m at 1.0998, 3m at 1.0990.

.qt.qf.mkt.lob.tol:1e-12

.qt.qf.mkt.lob.askp:1.1001 1.1003 1.1006
.qt.qf.mkt.lob.asks:1e6 2e6 3e6
.qt.qf.mkt.lob.bidp:1.0999 1.0998 1.0990
.qt.qf.mkt.lob.bids:1e6 5e6 3e6

/ One book's sweep at one size, as a dictionary.
.qt.qf.mkt.lob.one:{[side;p;z;kind;q] first .qf.mkt.lob_sweep[.qf.mkt.lob_ladder[side;enlist p;enlist z;kind];q]}

.qt.qf.mkt.lob.test_an_additive_sweep_blends_the_levels_it_consumes:{[t]
    / 1m: exactly the best level
    r:.qt.qf.mkt.lob.one[`ask;.qt.qf.mkt.lob.askp;.qt.qf.mkt.lob.asks;`additive;1e6];
    .qunit.assertEquals[r;`price`avg_price`filled`full`worst`levels!(1.1001;1.1001;1e6;1b;1.1001;1);"1m fills at the best level"];
    / 3m: exactly the first two levels, (1.1001 + 2*1.1003)/3 = 3.3007/3
    r:.qt.qf.mkt.lob.one[`ask;.qt.qf.mkt.lob.askp;.qt.qf.mkt.lob.asks;`additive;3e6];
    .qt.support.assertApprox[r`price;3.3007%3;.qt.qf.mkt.lob.tol;"3m: a cumulative size of exactly q fills"];
    .qunit.assertEquals[(r`filled;r`full;r`worst;r`levels);(3e6;1b;1.1003;2);"two levels touched"];
    / 4.5m: 1m at 1.1001, 2m at 1.1003, 1.5m of the 3m at 1.1006 = (1.1001+2.2006+1.6509)/4.5 = 4.9516/4.5
    r:.qt.qf.mkt.lob.one[`ask;.qt.qf.mkt.lob.askp;.qt.qf.mkt.lob.asks;`additive;4.5e6];
    .qt.support.assertApprox[r`price;4.9516%4.5;.qt.qf.mkt.lob.tol;"4.5m: the last level part-consumed"];
    .qunit.assertEquals[(r`filled;r`worst;r`levels);(4.5e6;1.1006;3);"three levels touched"]};

.qt.qf.mkt.lob.test_an_additive_sweep_that_cannot_fill_has_no_price_but_says_what_filled:{[t]
    / 7m against 6m: the cost of the whole 7m is unknown; what filled is all 6m at (1.1001+2.2006+3.3018)/6 = 6.6025/6
    r:.qt.qf.mkt.lob.one[`ask;.qt.qf.mkt.lob.askp;.qt.qf.mkt.lob.asks;`additive;7e6];
    .qunit.assertTrue[null r`price;"no VWAP to q when q does not fill"];
    .qt.support.assertApprox[r`avg_price;6.6025%6;.qt.qf.mkt.lob.tol;"the average of what filled"];
    .qunit.assertEquals[(r`filled;r`full;r`worst;r`levels);(6e6;0b;1.1006;3);"the whole depth, not full"]};

.qt.qf.mkt.lob.test_a_full_amount_ladder_deals_q_at_the_first_level_that_covers_it:{[t]
    / 1m: the best level holds exactly 1m
    r:.qt.qf.mkt.lob.one[`bid;.qt.qf.mkt.lob.bidp;.qt.qf.mkt.lob.bids;`full_amount;1e6];
    .qunit.assertEquals[r;`price`avg_price`filled`full`worst`levels!(1.0999;1.0999;1e6;1b;1.0999;1);"1m at the best level"];
    / 2m: the 1m level is too small and is NOT added to the next; the 5m level covers it, alone
    r:.qt.qf.mkt.lob.one[`bid;.qt.qf.mkt.lob.bidp;.qt.qf.mkt.lob.bids;`full_amount;2e6];
    .qunit.assertEquals[(r`price;r`filled;r`full;r`levels);(1.0998;2e6;1b;1);"2m at the 5m level's price, not a blend"];
    / 5m: exactly the 5m level
    r:.qt.qf.mkt.lob.one[`bid;.qt.qf.mkt.lob.bidp;.qt.qf.mkt.lob.bids;`full_amount;5e6];
    .qunit.assertEquals[(r`price;r`full);(1.0998;1b);"a level of exactly q covers it"]};

.qt.qf.mkt.lob.test_an_unfillable_full_amount_request_has_no_price_and_reports_the_largest_level:{[t]
    / 6m: no level holds 6m; the most to be had is the 5m level at 1.0998 - never 1m+5m+3m
    r:.qt.qf.mkt.lob.one[`bid;.qt.qf.mkt.lob.bidp;.qt.qf.mkt.lob.bids;`full_amount;6e6];
    .qunit.assertTrue[null r`price;"no level covers 6m"];
    .qunit.assertEquals[(r`avg_price;r`filled;r`full;r`levels);(1.0998;5e6;0b;1);"the largest level, not a sum"]};

.qt.qf.mkt.lob.test_depth_is_the_sum_when_additive_and_the_largest_level_when_full_amount:{[t]
    ladder:.qf.mkt.lob_ladder[`bid;2#enlist .qt.qf.mkt.lob.bidp;2#enlist .qt.qf.mkt.lob.bids;`additive`full_amount];
    / 1+5+3 = 9m additive; max 1 5 3 = 5m full amount
    .qunit.assertEquals[ladder`depth;9e6 5e6;"the same ladder, two depths"];
    .qunit.assertEquals[(ladder`top;ladder`levels;ladder`fa);(5e6 5e6;3 3;01b);"top, usable levels and kind per book"];
    r:.qf.mkt.lob_sweep[ladder;6e6];
    / additive 6m: 1m at 1.0999 and 5m at 1.0998 = 6.5989/6; full amount: unfillable
    .qt.support.assertApprox[first r`price;6.5989%6;.qt.qf.mkt.lob.tol;"one kind per book in one sweep"];
    .qunit.assertTrue[null last r`price;"and the full-amount book has no price for 6m"];
    .qunit.assertEquals[r`full;10b;"only the additive book fills 6m"]};

.qt.qf.mkt.lob.test_an_empty_side_fills_nothing_on_either_kind:{[t]
    ladder:.qf.mkt.lob_ladder[`ask;(`float$();());(`float$();());`additive`full_amount];
    .qunit.assertEquals[ladder`depth;0 0f;"no depth"];
    r:.qf.mkt.lob_sweep[ladder;1e6];
    .qunit.assertTrue[all raze null r`price`avg_price`worst;"no price"];
    .qunit.assertEquals[(r`filled;r`full;r`levels);(0 0f;00b;0 0);"nothing filled, no level touched"];
    .qunit.assertEquals[count .qf.mkt.lob_sweep[.qf.mkt.lob_ladder[`bid;();();`additive];1e6];0;"no books, no rows"]};

.qt.qf.mkt.lob.test_an_invalid_level_counts_as_zero_size:{[t]
    / the null-priced and the zero-sized levels are not levels: 2m sweeps 1.1001 and 1.1003 = 1.1002
    r:.qt.qf.mkt.lob.one[`ask;1.1001 0n 1.1002 1.1003;1e6 1e6 0 1e6;`additive;2e6];
    .qt.support.assertApprox[r`price;1.1002;.qt.qf.mkt.lob.tol;"priced over the usable levels only"];
    .qunit.assertEquals[(r`filled;r`worst;r`levels);(2e6;1.1003;2);"two usable levels touched"];
    ladder:.qf.mkt.lob_ladder[`ask;enlist 1.1001 0n 1.1002 1.1003;enlist 1e6 1e6 0 1e6;`additive];
    .qunit.assertEquals[(ladder`depth;ladder`levels);(enlist 2e6;enlist 2);"invalid levels add no depth"]};

.qt.qf.mkt.lob.test_a_side_out_of_order_or_ragged_is_an_empty_side:{[t]
    / an ask whose usable levels fall, a bid whose rise, and prices without matching sizes
    ladder:.qf.mkt.lob_ladder[`ask;(1.1003 1.1001;1.1001 1.1001;1.1001 1.1002);(1e6 1e6;1e6 1e6;enlist 1e6);`additive];
    .qunit.assertEquals[ladder`depth;0 2e6 0;"only the ordered side (equal prices are fine) has depth"];
    bid:.qf.mkt.lob_ladder[`bid;enlist 1.0998 1.0999;enlist 1e6 1e6;`full_amount];
    .qunit.assertEquals[bid`depth;enlist 0f;"a rising bid is not best first"]};

.qt.qf.mkt.lob.test_q_may_be_one_size_per_book:{[t]
    ladder:.qf.mkt.lob_ladder[`ask;2#enlist .qt.qf.mkt.lob.askp;2#enlist .qt.qf.mkt.lob.asks;`additive];
    r:.qf.mkt.lob_sweep[ladder;1e6 3e6];
    .qt.support.assertApprox[r`price;(1.1001;3.3007%3);.qt.qf.mkt.lob.tol;"each book at its own size"]};

/ The additive arithmetic is sweep_price's, book for book: two implementations of one walk must not drift.
.qt.qf.mkt.lob.test_an_additive_sweep_agrees_with_sweep_price:{[t]
    ps:(.qt.qf.mkt.lob.askp;1.1001 0n 1.1003;enlist 1.1;`float$());
    zs:(.qt.qf.mkt.lob.asks;1e6 1e6 1e6;enlist 5e5;`float$());
    sizes:5e5 1e6 2.5e6 7e6;
    ladder:.qf.mkt.lob_ladder[`ask;ps;zs;`additive];
    got:raze {[ladder;q] .qf.mkt.lob_sweep[ladder;q]}[ladder] each sizes;
    ref:raze {[ps;zs;q] {[p;z;q] r:.qf.mkt.sweep_price[p;z;q]; `avg_price`filled`full`worst!(r`avg_price;"f"$r`filled_size;r`fully_filled;r`worst_price)}[;;q]'[ps;zs]}[ps;zs] each sizes;
    .qunit.assertEquals[`avg_price`filled`full`worst#got;ref;"the same average, fill and worst price"]};

.qt.qf.mkt.lob.test_a_bad_side_kind_or_shape_is_refused_by_name:{[t]
    p:enlist .qt.qf.mkt.lob.askp;
    z:enlist .qt.qf.mkt.lob.asks;
    .qunit.assertThrows[{[x] .qf.mkt.lob_ladder[`mid;x 0;x 1;`additive]};(p;z);"lob_ladder: book_side must be bid or ask";"a side that is not bid or ask"];
    .qunit.assertThrows[{[x] .qf.mkt.lob_ladder[`ask;x 0;();`additive]};(p;z);"lob_ladder: prices and sizes must hold one ladder per book, got 1 and 0";"prices and sizes of different books"];
    .qunit.assertThrows[{[x] .qf.mkt.lob_ladder[`ask;x 0;x 1;`]};(p;z);"lob_ladder: kind must be additive or full_amount, got null (an undeclared ladder)";"a null kind is a ladder nobody declared"];
    .qunit.assertThrows[{[x] .qf.mkt.lob_ladder[`ask;x 0;x 1;`partial]};(p;z);"lob_ladder: kind must be additive or full_amount, got partial";"a kind outside the vocabulary"];
    .qunit.assertThrows[{[x] .qf.mkt.lob_ladder[`ask;x 0;x 1;`additive`additive]};(p;z);"lob_ladder: kind must be one symbol or one per book (1)";"a kind per book of the wrong count"]};

.qt.qf.mkt.lob.test_a_size_that_is_not_positive_and_finite_is_refused:{[t]
    ladder:.qf.mkt.lob_ladder[`ask;enlist .qt.qf.mkt.lob.askp;enlist .qt.qf.mkt.lob.asks;`additive];
    .qunit.assertThrows[.qf.mkt.lob_sweep[ladder;];0;"lob_sweep: every q must be positive and finite";"zero"];
    .qunit.assertThrows[.qf.mkt.lob_sweep[ladder;];-1e6;"lob_sweep: every q must be positive and finite";"negative"];
    .qunit.assertThrows[.qf.mkt.lob_sweep[ladder;];0n;"lob_sweep: every q must be positive and finite";"null"];
    .qunit.assertThrows[.qf.mkt.lob_sweep[ladder;];0w;"lob_sweep: every q must be positive and finite";"infinite"];
    .qunit.assertThrows[.qf.mkt.lob_sweep[ladder;];1e6 2e6;"lob_sweep: q must be one size or one per book (1), got 2";"a size per book of the wrong count"]};

.qt.qf.mkt.lob.test_first_flagged_finds_each_books_first_flagged_level:{[t]
    .qunit.assertEquals[.qf.mkt.lob_first_flagged[0 0 1 1 3;01011b;4];1 3 0N 4;"per book, null where none is flagged"]};

.qt.qf.mkt.lob.test_a_window_before_the_first_book_is_an_empty_window_not_a_type_error:{[t]
    t0:2026.09.17D10:00:00.000000000;
    b:([] source_time:t0+0D00:00:01*til 3; bid_prices:3#enlist 1.1 1.09; bid_sizes:3#enlist 1 1f; ask_prices:3#enlist 1.2 1.21; ask_sizes:3#enlist 1 1f; ladder:3#`additive);
    w:.qf.mkt.lob_book[b;`source_time;t0-0D00:01;t0-0D00:00:30];
    .qunit.assertEquals[count w;0;"no book in or before the window"];
    .qunit.assertEquals[type w`bid_size;9h;"typed columns"];
    .qunit.assertEquals[count .qf.mkt.vol_book[0#b;`source_time];0;"vol_book of an empty slice"]};

.qt.qf.mkt.lob.crossed_window:{[bids;asks]
    c:([] time:2026.09.17D10:00:00+0D00:00:10*til 10; ladder:10#`additive);
    update mid:.5*bids+asks, bid:bids, ask:asks, bid_size:1f, ask_size:1f, bid_prices:enlist each bids, bid_sizes:enlist each 10#1f, ask_prices:enlist each asks, ask_sizes:enlist each 10#1f from c}

.qt.qf.mkt.lob.test_a_window_crossed_for_most_of_its_length_is_thin_for_the_spread:{[t]
    p:`start`end`max_age!(2026.09.17D10:00:00;2026.09.17D10:01:40;0D00:01);
    crossed:.qt.qf.mkt.lob.crossed_window[1f,9#1.2;10#1.1];
    one_sided:.qt.qf.mkt.lob.crossed_window[1f,9#0n;10#1.1];
    normal:.qt.qf.mkt.lob.crossed_window[10#1f;10#1.1];
    .qunit.assertEquals[.qf.mkt.lob_spread_bps[crossed;p];0n;"crossed for 90 s of 100: null, as one-sided is"];
    .qunit.assertEquals[.qf.mkt.lob_spread_bps[one_sided;p];0n;"the one-sided window"];
    .qunit.assertEquals[.qf.mkt.lob_sweep_spread_bps[crossed;p,enlist[`size]!enlist 1f];0n;"the sweep spread likewise"];
    .qunit.assertTrue[not null .qf.mkt.lob_spread_bps[normal;p];"an uncrossed window still has its spread"];
    .qt.support.assertApprox[.qf.mkt.lob_cover_uncrossed[crossed;p];0.1;1e-9;"the cover of the crossed window is the 10 s of valid book"];
    .qt.support.assertApprox[.qf.mkt.lob_cover[crossed;p];1f;1e-9;"lob_cover is the two-sided share and is unchanged"]};

.qt.qf.mkt.lob.test_a_window_crossed_for_most_of_its_length_is_thin_for_the_sweep_cost_too:{[t]
    p:`start`end`max_age`size!(2026.09.17D10:00:00;2026.09.17D10:01:40;0D00:01;1f);
    crossed:.qt.qf.mkt.lob.crossed_window[1f,9#1.2;10#1.1];
    normal:.qt.qf.mkt.lob.crossed_window[10#1f;10#1.1];
    .qunit.assertEquals[.qf.mkt.lob_sweep_cost_bps[crossed;p];0n;"crossed for 90 s of 100: the cost of the one good book is not the window's"];
    .qunit.assertTrue[not null .qf.mkt.lob_sweep_cost_bps[normal;p];"an uncrossed window still has its cost"]};

.qt.qf.mkt.lob.test_depth_within_bps_counts_the_level_exactly_bps_from_the_mid:{[t]
    b:([] time:2026.09.17D10:00:00+0D00:00:01*til 2; mid:100 100f; bid:99.99 99.99; ask:100.01 100.01; bid_prices:2#enlist enlist 99.99; bid_sizes:2#enlist enlist 1f; ask_prices:2#enlist enlist 100.01; ask_sizes:2#enlist enlist 1f; ladder:2#`additive);
    p:`start`end`bps!(2026.09.17D10:00:00;2026.09.17D10:00:02;1f);
    .qunit.assertEquals[.qf.mkt.lob_depth_within_bps[b;p];2f;"both touches are 1 bp away and inside 1 bp"];
    .qunit.assertEquals[.qf.mkt.lob_depth_within_bps[b;@[p;`bps;:;0.99]];0f;"and outside 0.99 bp"]};

.qt.qf.mkt.lob.test_the_staleness_policy_is_read_when_a_feature_is_called_not_when_it_registered:{[t]
    was:.qf.mkt.reference_max_age;
    `.qf.mkt.reference_max_age set 0D00:01;
    w:.qf.demo.lob_window`additive;
    seen:@[{(.qf.mkt.lob_params[`spread_bps;x;::])`max_age};w;{[e] `$e}];
    vol:@[{(.qf.mkt.vol_params[`venue_dispersion;x;::])`max_age};([] time:enlist 2026.09.17D10:00:00.000000000; mid:enlist 1.1; venue:enlist `a);{[e] `$e}];
    `.qf.mkt.reference_max_age set was;
    .qunit.assertEquals[seen;0D00:01;"the lob features read the current policy"];
    .qunit.assertEquals[vol;0D00:01;"and so do the cross-venue measures"]};


.qt.qf.mkt.lob.test_an_additive_sweep_ignores_float_residue_on_the_next_level:{[t]
    r:.qf.mkt.lob_sweep[.qf.mkt.lob_ladder[`ask;enlist 1.1 1.2 1.3;enlist 0.7 0.1 0.4;`additive];0.8];
    .qunit.assertEquals[(first r`worst;first r`levels);(1.2;2);"two levels fill 0.8 (#3519)"]};

/ #3538 QL2-3: agg last skipped the dur>0 filter and returned a book that was not in force.
.qt.qf.mkt.lob.test_agg_last_is_null_when_the_last_book_has_no_duration:{[t]
    .qunit.assertEquals[.qf.mkt.lob_agg[`last;2 4 5f;3 3 2f];5f;"a book in force: its value"];
    .qunit.assertTrue[null .qf.mkt.lob_agg[`last;2 4 5f;3 3 0f];"a book past max_age has no duration: null, not 5"]};

.qt.qf.mkt.lob.test_a_keyed_window_is_refused_by_name:{[t]
    w:.qf.demo.lob_window`additive;
    .qunit.assertThrows[{[w] .qf.mkt.lob_spread_bps[`time xkey w;.qf.demo.lob_span]};w;"lob_spread_bps: w must be an unkeyed table, not a keyed one (0! w)";"a keyed window is no bare 'type"]};

.qt.qf.mkt.lob.test_in_force_and_durations_refuse_a_keyed_window_by_name:{[t]
    k:`time xkey .qf.demo.lob_window`additive;
    .qunit.assertThrows[.qf.mkt.lob_in_force[k;];.qf.demo.lob_span;"lob_in_force: w must be an unkeyed table*";"lob_in_force"];
    .qunit.assertThrows[.qf.mkt.lob_durations[k;];.qf.demo.lob_span,enlist[`max_age]!enlist 0D00:00:05;"lob_durations: w must be an unkeyed table*";"lob_durations"]};

.qt.qf.mkt.lob.test_max_age_0Wn_is_no_limit_for_the_durations:{[t]
    / t+0Wn wrapped, so every book aged out at once
    w:.qf.demo.lob_window`additive;
    open:.qf.mkt.lob_durations[w;.qf.demo.lob_span,enlist[`max_age]!enlist 0Wn];
    huge:.qf.mkt.lob_durations[w;.qf.demo.lob_span,enlist[`max_age]!enlist 365D];
    .qunit.assertEquals[open;huge;"0Wn weighs the books as a year does"];
    .qunit.assertTrue[0f<sum open;"and some book is in force"]};

.qt.qf.mkt.lob.test_an_enumerated_ladder_column_is_read_by_lob_sides:{[t]
    / `symbol$ of an enumeration is a 'type on KDB-X
    `.qt.qf.mkt.lob.dom set `additive`full_amount;
    w:.qf.demo.lob_window`additive;
    e:update ladder:`.qt.qf.mkt.lob.dom$ladder from w;
    .qunit.assertEquals[.qf.mkt.lob_sides e;.qf.mkt.lob_sides w;"an enumerated ladder column reads as a plain one"]};

.qt.qf.mkt.lob.test_a_huge_finite_max_age_is_no_limit_either:{[t]
    w:.qf.demo.lob_window`additive;
    .qunit.assertEquals[.qf.mkt.lob_durations[w;.qf.demo.lob_span,enlist[`max_age]!enlist 106751D];.qf.mkt.lob_durations[w;.qf.demo.lob_span,enlist[`max_age]!enlist 365D];"t+max_age past the clock did not wrap"]};

.qt.qf.mkt.lob.test_a_book_with_no_time_is_never_in_force_for_ever:{[t]
    w:update time:0Np from .qf.demo.lob_window[`additive] where i=0;
    d:.qf.mkt.lob_durations[w;]each {.qf.demo.lob_span,enlist[`max_age]!enlist x} each 0D00:00:01 0Wn;
    .qunit.assertEquals[first each d;0 0f;"a null time has no duration, whatever the limit"]};
