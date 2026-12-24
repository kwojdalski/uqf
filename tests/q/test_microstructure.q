// test_microstructure.q - tests for src/market_data/microstructure.q. Load
// src/init.q, tests/lib/qunit.q and tests/lib/support.q before this file.


.qt.qf.mkt.microstructure.test_level_at_extracts_the_right_level:{[t]
    rows:enlist 100 200 300;
    .qt.support.assertApprox[first .qf.mkt.level_at[rows;1];200f;1e-9;"level 1 of the one row"]};

.qt.qf.mkt.microstructure.test_level_at_nulls_a_too_short_row:{[t]
    rows:enlist 100 200 300;
    .qunit.assertTrue[null first .qf.mkt.level_at[rows;5];"level 5 doesn't exist on a 3-level row -> null, not an error"]};

/ #3102 item 32: the vectorised level_at keeps the null for a missing level, and the generic-empty guards.
.qt.qf.mkt.microstructure.test_level_at_mixed_depths_generic_empty_rows_and_no_rows:{[t]
    rows:(100 200 300;enlist 7;();`long$());
    .qunit.assertEquals[.qf.mkt.level_at[rows;0];100 7f,2#0n;"level 0: rows with no level at all are null"];
    .qunit.assertEquals[.qf.mkt.level_at[rows;2];300f,3#0n;"level 2: only the deep row has it"];
    .qunit.assertEquals[.qf.mkt.level_at[rows;9];4#0n;"no row deep enough: nothing is indexed"];
    .qunit.assertEquals[.qf.mkt.level_at[();0];`float$();"no rows at all is an empty float vector"];
    .qunit.assertEquals[.qf.mkt.level_at[(1 2f;3 4);0];1 3f;"float and long rows mix into one float vector"]};

/ #3102 item 34: a book shallower than n_levels is summed over the levels it has.
.qt.qf.mkt.microstructure.test_order_book_imbalance_of_a_shallow_book_sums_the_levels_present:{[t]
    bids:(1 1f;1 1f;enlist 3f;enlist 1f);
    asks:(1 1f;enlist 1f;1 1f;enlist 3f);
    r:.qf.mkt.order_book_imbalance[bids;asks;2];
    .qt.support.assertApprox[r;0f,(1f%3f),0.2,-0.5;1e-12;"each side summed over the levels it has, never a null for the book"];
    .qunit.assertEquals[.qf.mkt.order_book_imbalance[enlist `float$();enlist `float$();3];enlist 0f;"a book with no levels has no size to weigh: 0"];
    .qunit.assertTrue[null first .qf.mkt.order_book_imbalance[enlist 0n 1f;enlist 1 1f;2];"a level that exists with a null size is still a null"]};

/ #3102 item 31: windows scored together equal the one-window rule.
.qt.qf.mkt.microstructure.test_window_variances_equal_window_variance_per_window:{[t]
    vals:0.01*(til 30) mod 7;
    vals[12]:0n;
    vals[20 21 22]:0.5;
    ends:4+til 26;
    one:{[v;e] .qf.mkt.window_variance[v (e-3)+til 4]}[vals;] each ends;
    r:.qf.mkt.window_variances[vals;4;ends];
    .qunit.assertEquals[null r;null one;"a window holding a null is null"];
    .qunit.assertEquals[0f=r;0f=one;"a window of equal values is exactly 0"];
    .qt.support.assertApprox[r where not null r;one where not null one;1e-15;"the others agree to rounding"];
    .qunit.assertEquals[.qf.mkt.window_variances[vals;4;ends];raze .qf.mkt.window_variances[vals;4;] each 5 cut ends;"chunking does not change a value"]};


/ ---- book_pressure_at_level ----

.qt.qf.mkt.microstructure.test_book_pressure_at_level_known_imbalance:{[t]
    r:.qf.mkt.book_pressure_at_level[enlist 100 50;enlist 40 60;0];
    .qt.support.assertApprox[first r;60f%140f;1e-9;"(100-40)/(100+40) at level 0"]};

.qt.qf.mkt.microstructure.test_book_pressure_at_level_both_sizes_zero_is_exactly_zero:{[t]
    r:.qf.mkt.book_pressure_at_level[enlist 0 50;enlist 0 60;0];
    .qt.support.assertApprox[first r;0f;1e-9;"both sizes 0 at an existing level -> exactly 0, not null"]};

.qt.qf.mkt.microstructure.test_book_pressure_at_level_row_too_shallow_is_null:{[t]
    r:.qf.mkt.book_pressure_at_level[enlist 100 50;enlist 40 60;5];
    .qunit.assertTrue[null first r;"level 5 doesn't exist on a 2-level row -> null"]};

/ ---- order_book_imbalance ----

.qt.qf.mkt.microstructure.test_order_book_imbalance_known_value:{[t]
    r:.qf.mkt.order_book_imbalance[enlist 100 50;enlist 40 60;2];
    .qt.support.assertApprox[first r;0.2;1e-9;"(150-100)/(150+100) aggregated across 2 levels"]};

.qt.qf.mkt.microstructure.test_order_book_imbalance_is_not_sum_of_per_level_pressures:{[t]
    / same book as above: level-0 pressure is 60/140, level-1 pressure is
    / -10/110 - summing those directly gives a different (and unbounded-
    / in-general) number from the aggregate-then-ratio OBI definition.
    level0:first .qf.mkt.book_pressure_at_level[enlist 100 50;enlist 40 60;0];
    level1:first .qf.mkt.book_pressure_at_level[enlist 100 50;enlist 40 60;1];
    sum_of_ratios:level0+level1;
    obi:first .qf.mkt.order_book_imbalance[enlist 100 50;enlist 40 60;2];
    .qunit.assertTrue[1e-9<abs sum_of_ratios-obi;"aggregate-then-ratio OBI differs from summing per-level pressures"]};

/ ---- microprice / microprice_divergence ----

.qt.qf.mkt.microstructure.test_microprice_known_value:{[t]
    r:.qf.mkt.microprice[enlist enlist 1.1000;enlist enlist 100;enlist enlist 1.1002;enlist enlist 300];
    .qt.support.assertApprox[first r;1.10005;1e-9;"size-weighted toward the heavier (ask) side"]};

/ Both L0 sizes 0 used to fall back to the mid; a withdrawn side is absent by
/ top_sides' rule, so two of them are no book and no microprice (#3154).
.qt.qf.mkt.microstructure.test_microprice_is_null_when_both_l0_sizes_zero:{[t]
    r:.qf.mkt.microprice[enlist enlist 1.1000;enlist enlist 0;enlist enlist 1.1002;enlist enlist 0];
    .qunit.assertTrue[null first r;"both L0 sizes 0 -> both sides withdrawn -> null"]};

.qt.qf.mkt.microstructure.test_microprice_divergence_known_value:{[t]
    r:.qf.mkt.microprice_divergence[enlist enlist 1.1000;enlist enlist 100;enlist enlist 1.1002;enlist enlist 300];
    .qt.support.assertApprox[first r;-0.00005;1e-9;"microprice - mid_price"]};

/ ---- spread_bps ----

.qt.qf.mkt.microstructure.test_spread_bps_known_value:{[t]
    r:.qf.mkt.spread_bps[enlist enlist 1.1000;enlist enlist 1.1002];
    .qt.support.assertApprox[first r;10000*0.0002%1.1001;1e-6;"10000*(ask-bid)/mid"]};

/ #2536: a zero-priced L0 side was read as a price, so a one-sided book gave
/ a spread of +-20000 bps and a microprice of 0.55 on a 1.1 market.
.qt.qf.mkt.microstructure.test_a_level_zero_that_is_not_a_price_is_absent:{[t]
    bids:(enlist 0f;enlist 1.1;enlist 0n;enlist -1.1;enlist 0w;1.1 1.0998);
    asks:(enlist 1.1;enlist 0f;enlist 1.1;enlist 1.1002;enlist 1.1002;1.1002 1.1004);
    .qunit.assertEquals[5#.qf.mkt.spread_bps[bids;asks];5#0n;"a zero, null, negative or infinite L0 nulls the spread"];
    .qunit.assertEquals[5#.qf.mkt.mid_price[bids;asks];5#0n;"and the mid"];
    .qunit.assertEquals[.qf.mkt.microprice[2#bids;2#enlist enlist 100f;2#asks;2#enlist enlist 100f];0n 0n;"and the microprice, not 0.55"];
    .qt.support.assertApprox[last .qf.mkt.spread_bps[bids;asks];10000*0.0002%1.1001;1e-6;"a two-sided book is unchanged"]};

/ ---- depth_ratio ----

.qt.qf.mkt.microstructure.test_depth_ratio_known_value_and_shallow_row_is_null:{[t]
    bid_sizes:(100 20;100 20 20 20 20);
    ask_sizes:(100 20 20 20 20;100 20 20 20 20);
    r:.qf.mkt.depth_ratio[bid_sizes;ask_sizes];
    .qunit.assertTrue[null r 0;"row 0's bid side only has 2 levels - not enough for a 5-level depth_ratio -> null"];
    .qt.support.assertApprox[r 1;1.25;1e-9;"row 1: (100+100)/((20+20+20+20)+(20+20+20+20))"]};

/ ---- vwmp_skew ----

.qt.qf.mkt.microstructure.test_vwmp_skew_matches_direct_vwap_call:{[t]
    bid_prices:enlist 1.1000 1.0996;
    bid_sizes:enlist 300 100;
    ask_prices:enlist 1.1002 1.1010;
    ask_sizes:enlist 100 100;
    vw_mid:.qf.exec.vwap[1.1000 1.0996 1.1002 1.1010;300 100 100 100];
    simple_mid:0.5*(1.1000+1.1002);
    l0_spread:1.1002-1.1000;
    expected:(vw_mid-simple_mid)%l0_spread;
    r:.qf.mkt.vwmp_skew[bid_prices;bid_sizes;ask_prices;ask_sizes;2];
    .qt.support.assertApprox[first r;expected;1e-9;"vwmp_skew matches a direct vwap call over the same concatenated levels"]};

.qt.qf.mkt.microstructure.test_vwmp_skew_locked_or_crossed_l0_is_null_not_infinite:{[t]
    bid_prices:(1.1000 1.0996;1.1000 1.0996;1.1000 1.0996);
    bid_sizes:(300 100;300 100;300 100);
    ask_prices:(1.1000 1.1010;1.0999 1.1010;1.1002 1.1010);
    ask_sizes:(100 100;100 100;100 100);
    r:.qf.mkt.vwmp_skew[bid_prices;bid_sizes;ask_prices;ask_sizes;2];
    .qunit.assertTrue[null r 0;"locked L0 (spread 0) -> null, not +-0w"];
    .qunit.assertTrue[null r 1;"crossed L0 (negative spread) -> null"];
    .qunit.assertTrue[not null r 2;"normal L0 still gives a value"];
    .qunit.assertTrue[0w>abs avg r where not null r;"avg over a series with a locked row stays finite"]};

/ #2384: a level level_ok rejects was weighted (its size stayed in the
/ denominator), giving skews like -1374.75 or 0w.
.qt.qf.mkt.microstructure.test_vwmp_skew_skips_a_level_that_is_not_a_price:{[t]
    ref:.qf.mkt.vwmp_skew[enlist enlist 1.1000;enlist enlist 100f;enlist 1.1002 1.1004;enlist 100 100f;2];
    bad:.qf.mkt.vwmp_skew[(1.1000 0n;1.1000 0f;1.1000 0w);3#enlist 100 100f;3#enlist 1.1002 1.1004;3#enlist 100 100f;2];
    .qunit.assertEquals[bad;3#ref;"a null, zero or infinite level is absent, not weighted"];
    l0:.qf.mkt.vwmp_skew[(0n 1.0998;0 1.0998f);2#enlist 100 100f;2#enlist 1.1002 1.1004;2#enlist 100 100f;2];
    .qunit.assertTrue[all null l0;"an L0 that is not a price nulls the row"]};

/ ---- book_slope ----

.qt.qf.mkt.microstructure.test_book_slope_same_sign_for_bid_and_ask:{[t]
    / #3200: a bid and an ask ladder of the same shape have the same slope - the ask read negative before
    bid_slope:first .qf.mkt.book_slope[enlist 1.1000 1.0998 1.0996;enlist 100 100 100];
    ask_slope:first .qf.mkt.book_slope[enlist 1.1002 1.1004 1.1006;enlist 100 100 100];
    .qt.support.assertApprox[bid_slope;0.0004%300;1e-9;"bid ladder: |P0-Plast|/sum(sizes)"];
    .qt.support.assertApprox[ask_slope;0.0004%300;1e-9;"ask ladder: |P0-Plast|/sum(sizes), positive as the bid's"]};

/ ---- book_convexity ----

.qt.qf.mkt.microstructure.test_book_convexity_bid_and_ask_signs_mirror:{[t]
    bid_convexity:first .qf.mkt.book_convexity[enlist 1.1000 1.0998 1.0995;`bid];
    ask_convexity:first .qf.mkt.book_convexity[enlist 1.1002 1.1004 1.1007;`ask];
    .qt.support.assertApprox[bid_convexity;-0.0001;1e-9;"bid: (P0-P1)-(P1-P2)"];
    .qt.support.assertApprox[ask_convexity;-0.0001;1e-9;"ask: negated so a similarly-shaped ladder reads the same sign as the bid side"]};

.qt.qf.mkt.microstructure.test_book_convexity_too_few_levels_is_null:{[t]
    r:.qf.mkt.book_convexity[enlist 1.1000 1.0998;`bid];
    .qunit.assertTrue[null first r;"only 2 levels present -> null, not an index error"]};

.qt.qf.mkt.microstructure.test_book_convexity_rejects_anything_but_bid_or_ask:{[t]
    / Each of these used to be read as the bid side and return a number (#415):
    / a typo, a trade-direction word, and the trade-direction encoding.
    {[s] .qunit.assertThrows[.qf.mkt.book_convexity[enlist 1.1000 1.0998 1.0995;];s;
        "book_convexity: book_side must be `bid or `ask, got *";
        "a side that is not a book side is refused by name, not read as `bid"]} each (`aks;`sell;-1)};

/ ---- vamp ----

.qt.qf.mkt.microstructure.test_vamp_matches_two_explicit_sweep_price_calls:{[t]
    bid_prices:enlist 1.1000 1.0998;
    bid_sizes:enlist 1000000 1000000;
    ask_prices:enlist 1.1002 1.1004;
    ask_sizes:enlist 1000000 1000000;
    notional:500000;
    ask_size_target:notional%1.1002;
    bid_size_target:notional%1.1000;
    buy_leg:.qf.mkt.sweep_price[1.1002 1.1004;1000000 1000000;ask_size_target];
    sell_leg:.qf.mkt.sweep_price[1.1000 1.0998;1000000 1000000;bid_size_target];
    expected:0.5*((buy_leg`avg_price)+sell_leg`avg_price);
    r:.qf.mkt.vamp[bid_prices;bid_sizes;ask_prices;ask_sizes;notional];
    .qt.support.assertApprox[first r;expected;1e-9;"vamp matches averaging two direct sweep_price legs"]};

.qt.qf.mkt.microstructure.test_vamp_with_per_row_notional_vector:{[t]
    bid_prices:(1.1000 1.0998;1.2000 1.1998);
    bid_sizes:(1000000 1000000;1000000 1000000);
    ask_prices:(1.1002 1.1004;1.2002 1.2004);
    ask_sizes:(1000000 1000000;1000000 1000000);
    notional:500000 700000;
    r:.qf.mkt.vamp[bid_prices;bid_sizes;ask_prices;ask_sizes;notional];
    .qt.support.assertApprox[r 0;1.1001;1e-9;"row 0 uses notional 500000"];
    .qt.support.assertApprox[r 1;1.2001;1e-9;"row 1 uses its own notional 700000"]};

/ #2379: a withdrawn side used to make vamp throw for the whole vector.
.qt.qf.mkt.microstructure.test_vamp_nulls_a_one_sided_row:{[t]
    r:.qf.mkt.vamp[(1.1000 1.0998;1.1000 1.0998);(1e6 1e6;1e6 1e6);(1.1002 1.1004;`float$());(1e6 1e6;`float$());500000];
    .qunit.assertEquals[count r;2;"one value per row"];
    .qt.support.assertApprox[first r;1.1001;1e-9;"two-sided row priced"];
    .qunit.assertTrue[null last r;"one-sided row is null, not an error"];
    zero_l0:.qf.mkt.vamp[enlist 0 1.0998;enlist 1e6 1e6;enlist 1.1002 1.1004;enlist 1e6 1e6;500000];
    .qunit.assertTrue[null first zero_l0;"an L0 that is not a price nulls the row"]};

/ #2534: an ask ladder of 200 units cannot fill a 1e6 notional, and its
/ partial avg_price (1.25) gave a VAMP of 1.175, a deep book's 1.15 moved.
.qt.qf.mkt.microstructure.test_vamp_nulls_a_row_a_side_cannot_fill:{[t]
    r:.qf.mkt.vamp[(1.1 1.0;1.1 1.0);(1e9 1e9;1e9 1e9);(1.2 1.3;1.2 1.3);(100 100f;1e9 1e9);1e6];
    .qunit.assertTrue[null first r;"a thin ask does not price"];
    .qt.support.assertApprox[last r;1.15;1e-12;"a deep one does"];
    .qunit.assertTrue[null first .qf.mkt.vamp[enlist 1.1 1.0;enlist 100 100f;enlist 1.2 1.3;enlist 1e9 1e9;1e6];"nor a thin bid"]};

/ ---- Tier 2 shared fixture ----

/ 4-row EURUSD quotes fixture: time 1s apart, both sides equal to the same
/ per-row mid value (so mid_price is exactly that value by construction).
.qt.qf.mkt.microstructure.mk_mid_quotes:{[dummy]
    t0:2026.01.01D09:00:00.000000000;
    mids:1.1000 1.1010 1.1005 1.1020;
    ([] time:t0+(1000000000*til 4);
        sym:4#`EURUSD;
        bid_prices:enlist each mids;
        bid_sizes:enlist each 4#100;
        ask_prices:enlist each mids;
        ask_sizes:enlist each 4#100)};

.qt.qf.mkt.microstructure.test_mid_price_velocity_and_acceleration_known_values:{[t]
    quotes:.qt.qf.mkt.microstructure.mk_mid_quotes[::];
    velocity:.qf.mkt.mid_price_velocity[quotes;`EURUSD];
    .qunit.assertTrue[null velocity 0;"no prior snapshot for the first row -> null"];
    .qt.support.assertApprox[velocity 1;0.0010;1e-9;"1.1010-1.1000"];
    .qt.support.assertApprox[velocity 2;-0.0005;1e-9;"1.1005-1.1010"];
    .qt.support.assertApprox[velocity 3;0.0015;1e-9;"1.1020-1.1005"];
    accel:.qf.mkt.mid_price_acceleration[quotes;`EURUSD];
    .qunit.assertTrue[null accel 0;"first row has no velocity to diff -> null"];
    .qunit.assertTrue[null accel 1;"second row's velocity diffs against a null first velocity -> null"];
    .qt.support.assertApprox[accel 2;-0.0015;1e-9;"-0.0005-0.0010"];
    .qt.support.assertApprox[accel 3;0.0020;1e-9;"0.0015-(-0.0005)"]};

/ ---- queue_depletion_rate ----

.qt.qf.mkt.microstructure.test_queue_depletion_rate_depletion_and_replenishment:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+(1000000000*til 3);
        sym:3#`EURUSD;
        bid_prices:enlist each 3#1.10;
        bid_sizes:enlist each 100 60 80;
        ask_prices:enlist each 3#1.11;
        ask_sizes:enlist each 3#100);
    r:.qf.mkt.queue_depletion_rate[quotes;`EURUSD;`bid];
    .qunit.assertTrue[null r 0;"no prior snapshot -> null"];
    .qt.support.assertApprox[r 1;0.4;1e-9;"size fell from 100 to 60: (100-60)/100"];
    .qt.support.assertApprox[r 2;0f;1e-9;"size rose from 60 to 80 - clamped at 0, not negative"]};

/ #1031: the prior top QUEUE, not the L0 size whatever its price did. Row 1's
/ bid improves to 1.1001 and the 1.1000 queue, untouched, is now L1: it used
/ to read (5-1)/5 = 0.8. Row 2's bid falls below 1.1001, so that queue is
/ gone: it used to read 0, the 8M at 1.0999 being larger.
.qt.qf.mkt.microstructure.test_queue_depletion_rate_compares_the_prior_queue_across_a_price_move:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+(1000000000*til 3);
        sym:3#`EURUSD;
        bid_prices:(1.1000 1.0999;1.1001 1.1000;1.0999 1.0998);
        bid_sizes:(5e6 3e6;1e6 5e6;8e6 2e6);
        ask_prices:3#enlist 1.1003 1.1004;
        ask_sizes:3#enlist 1e6 1e6);
    r:.qf.mkt.queue_depletion_rate[quotes;`EURUSD;`bid];
    .qunit.assertTrue[null r 0;"no prior snapshot -> null"];
    .qt.support.assertApprox[r 1;0f;1e-9;"a better bid leaves the prior queue untouched"];
    .qt.support.assertApprox[r 2;1f;1e-9;"a worse bid means the prior queue is gone"]};

.qt.qf.mkt.microstructure.test_queue_depletion_rate_reads_the_ask_side_the_other_way_round:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+(1000000000*til 4);
        sym:4#`EURUSD;
        bid_prices:4#enlist 1.1000;
        bid_sizes:4#enlist 100f;
        ask_prices:enlist each 1.1003 1.1002 1.1002 1.1004;
        ask_sizes:enlist each 100 300 150 500f);
    r:.qf.mkt.queue_depletion_rate[quotes;`EURUSD;`ask];
    .qunit.assertEquals[r;0n 0 0.5 1f;"down is better for an ask: 0, then (300-150)/300, then up is worse: 1"]};

.qt.qf.mkt.microstructure.test_queue_depletion_rate_a_withdrawn_side_drains_and_its_return_does_not:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+(1000000000*til 4);
        sym:4#`EURUSD;
        bid_prices:(enlist 1.1000;`float$();`float$();enlist 1.1000);
        bid_sizes:(enlist 100f;`float$();`float$();enlist 100f);
        ask_prices:4#enlist 1.1002;
        ask_sizes:4#enlist 100f);
    r:.qf.mkt.queue_depletion_rate[quotes;`EURUSD;`bid];
    .qunit.assertEquals[r;0n 1 0n 0f;
        "withdrawal consumes the queue; absent to absent has no queue to drain; a return is new"]};

.qt.qf.mkt.microstructure.test_queue_depletion_rate_rejects_bad_side:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:enlist t0; sym:enlist `EURUSD;
        bid_prices:enlist enlist 1.10; bid_sizes:enlist enlist 100;
        ask_prices:enlist enlist 1.11; ask_sizes:enlist enlist 100);
    wrapper:{[q] .qf.mkt.queue_depletion_rate[q;`EURUSD;`mid]};
    .qunit.assertThrows[wrapper;quotes;"queue_depletion_rate: book_side must be `bid or `ask, got `mid";
        "side other than `bid/`ask is rejected"];
    / A non-SYMBOL side used to reach `string` and throw a bare 'type, losing
    / the message this test exists to assert. #415 fixed that for the three
    / functions it named; these two kept the old shape.
    .qunit.assertThrows[{[q] .qf.mkt.queue_depletion_rate[q;`EURUSD;1]};quotes;
        "queue_depletion_rate: book_side must be `bid or `ask, got 1";
        "an integer side is named too, rather than throwing a bare 'type"]};

/ ---- ofi ----

/ 4-row EURUSD quotes covering, across both sides, all three OFI branches
/ (price improves / unchanged / worsens) over three transitions.
.qt.qf.mkt.microstructure.mk_ofi_quotes:{[dummy]
    t0:2026.01.01D09:00:00.000000000;
    ([] time:t0+(1000000000*til 4);
        sym:4#`EURUSD;
        bid_prices:enlist each 1.1000 1.1001 1.1000 1.1000;
        bid_sizes:enlist each 100 150 90 120;
        ask_prices:enlist each 1.1002 1.1002 1.1001 1.1003;
        ask_sizes:enlist each 100 80 200 50)};

.qt.qf.mkt.microstructure.test_ofi_covers_improve_unchanged_worsen_on_both_sides:{[t]
    quotes:.qt.qf.mkt.microstructure.mk_ofi_quotes[::];
    r:.qf.mkt.ofi[quotes;`EURUSD];
    .qunit.assertTrue[null r 0;"no prior snapshot -> null"];
    / row 1: bid improves (150), ask unchanged (80-100=-20) -> 150-(-20)
    .qt.support.assertApprox[r 1;170f;1e-9;"bid price-improve branch, ask unchanged branch"];
    / row 2: bid worsens (-150), ask improves (200) -> -150-200
    .qt.support.assertApprox[r 2;-350f;1e-9;"bid price-worsen branch, ask price-improve branch"];
    / row 3: bid unchanged (120-90=30), ask worsens (-200) -> 30-(-200)
    .qt.support.assertApprox[r 3;230f;1e-9;"bid unchanged branch, ask price-worsen branch"]};

/ #1032: L0 OFI and one-level multilevel OFI are one quantity. With the ask
/ withdrawn for a row and back the next, ofi used to be null on both rows.
.qt.qf.mkt.microstructure.test_ofi_agrees_with_one_level_multilevel_on_a_withdrawn_side:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+(1000000000*til 3);
        sym:3#`EURUSD;
        bid_prices:3#enlist enlist 1.1000;
        bid_sizes:3#enlist enlist 1e6;
        ask_prices:(enlist 1.1002;`float$();enlist 1.1002);
        ask_sizes:(enlist 2e6;`float$();enlist 2e6));
    r:.qf.mkt.ofi[quotes;`EURUSD];
    .qunit.assertEquals[r;0n 2e6 -2e6;"the ask's withdrawal is +2M of flow, its return -2M"];
    .qunit.assertEquals[r;.qf.mkt.ofi_multilevel[quotes;`EURUSD;1];"ofi is ofi_multilevel at one level"]};

/ ---- ofi_multilevel ----

.qt.qf.mkt.microstructure.test_ofi_multilevel_level_disappearing_is_negative_flow:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+0 1000000000;
        sym:2#`EURUSD;
        bid_prices:(1.1000 1.0998;enlist 1.1000);
        bid_sizes:(100 50;enlist 100);
        ask_prices:(1.1002 1.1004;1.1002 1.1004);
        ask_sizes:(100 50;100 50));
    r:.qf.mkt.ofi_multilevel[quotes;`EURUSD;2];
    .qunit.assertTrue[null r 0;"no prior snapshot -> null"];
    / level 0 unchanged on both sides -> 0 contribution; level 1's bid
    / disappears (50 -> gone) while ask level 1 is unchanged -> -50
    .qt.support.assertApprox[r 1;-50f;1e-9;"bid level 1 disappearing shows up as -50, not a dropped/null contribution"]};

.qt.qf.mkt.microstructure.test_ofi_multilevel_ask_level_disappearing_and_reappearing:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+(1000000000*til 5);
        sym:5#`EURUSD;
        bid_prices:5#enlist 1.1000 1.0998;
        bid_sizes:5#enlist 100 50;
        ask_prices:(1.1002 1.1004;enlist 1.1002;enlist 1.1002;1.1002 1.1004;1.1002 1.1004);
        ask_sizes:(100 50;enlist 100;enlist 100;100 70;100 70));
    r:.qf.mkt.ofi_multilevel[quotes;`EURUSD;2];
    .qunit.assertEquals[r;0n 50 0 -70 0f;"ask removal adds 50, continued absence adds zero, reappearance subtracts the new 70, unchanged depth adds zero"]};

.qt.qf.mkt.microstructure.test_ofi_multilevel_absent_deeper_levels_preserve_l0_flow:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+0 1000000000;
        sym:2#`EURUSD;
        bid_prices:2#enlist enlist 1.1000;
        bid_sizes:2#enlist enlist 100;
        ask_prices:2#enlist enlist 1.1002;
        ask_sizes:enlist each 100 70);
    r:.qf.mkt.ofi_multilevel[quotes;`EURUSD;3];
    .qunit.assertEquals[r;0n 30f;"levels absent on both sides contribute zero while the L0 ask reduction contributes +30"]};

/ ---- rolling_ofi / spread_ratio (thin builtin wrappers) ----

.qt.qf.mkt.microstructure.test_rolling_ofi_matches_msum_directly:{[t]
    series:1 -1 2 0 -3;
    .qt.support.assertApprox[1_ .qf.mkt.rolling_ofi[series;2];1_ msum[2;series];1e-9;"rolling_ofi is msum once the window fills"]};

.qt.qf.mkt.microstructure.test_spread_ratio_matches_direct_spread_bps_and_mavg:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+(1000000000*til 3);
        sym:3#`EURUSD;
        bid_prices:enlist each 3#1.1000;
        bid_sizes:enlist each 3#100;
        ask_prices:enlist each 1.1002 1.1004 1.1006;
        ask_sizes:enlist each 3#100);
    spreads:.qf.mkt.spread_bps[quotes`bid_prices;quotes`ask_prices];
    expected:spreads%mavg[2;spreads];
    r:.qf.mkt.spread_ratio[quotes;`EURUSD;2];
    .qunit.assertTrue[null first r;"the row before the first full window has no ratio (#3401)"];
    .qt.support.assertApprox[1_ r;1_ expected;1e-9;"spread_ratio matches spread_bps % mavg computed directly"]};

/ ---- inter_event_time ----

.qt.qf.mkt.microstructure.test_inter_event_time_known_irregular_gaps:{[t]
    t0:2026.01.01D09:00:00.000000000;
    quotes:([] time:t0+0 1000000000 3000000000;
        sym:3#`EURUSD;
        bid_prices:enlist each 3#1.10;
        bid_sizes:enlist each 3#100;
        ask_prices:enlist each 3#1.11;
        ask_sizes:enlist each 3#100);
    r:.qf.mkt.inter_event_time[quotes;`EURUSD];
    .qunit.assertTrue[null r 0;"no prior quote -> null gap"];
    .qt.support.assertApprox[r 1;log 2;1e-6;"1s gap -> log(1+1)"];
    .qt.support.assertApprox[r 2;log 3;1e-6;"2s gap -> log(1+2)"]};

/ ---- ofi_autocorrelation ----

.qt.qf.mkt.microstructure.test_ofi_autocorrelation_known_window:{[t]
    series:1 -1 2 0 -3 4;
    r:.qf.mkt.ofi_autocorrelation[series;4];
    .qunit.assertTrue[all null 3#r;"fewer than window rows of history -> null"];
    / window ending at index 3: segment 1 -1 2 0 -> lagged 1 -1 2, current -1 2 0
    expected:cor[1 -1 2f;-1 2 0f];
    .qt.support.assertApprox[r 3;expected;1e-9;"lag-1 correlation over the first full window"];
    .qt.support.assertApprox[r 5;cor[2 0 -3f;0 -3 4f];1e-9;"lag-1 correlation over the last window"]};

.qt.qf.mkt.microstructure.test_ofi_autocorrelation_rejects_degenerate_windows:{[t]
    / windows 2 and 3 give 1 or 2 lag pairs: a null or a forced +-1 correlation
    pat:"ofi_autocorrelation: window must be >= 4*";
    f:{[w] .qf.mkt.ofi_autocorrelation[1 2 3 5 8 13f;w]};
    .qunit.assertThrows[f;2;pat;"window 2 (one pair, always null) is refused"];
    .qunit.assertThrows[f;3;pat;"window 3 (two pairs, forced +-1) is refused"]};

/ #2430: ofi's index 0 is null, so the first full window held only two lag
/ pairs and wrote the forced -1 that window>=4 was meant to refuse.
.qt.qf.mkt.microstructure.test_ofi_autocorrelation_skips_the_warmup_null:{[t]
    r:.qf.mkt.ofi_autocorrelation[0n 700 800 300 0 -200 300f;4];
    .qunit.assertTrue[null r 3;"two lag pairs are not a correlation"];
    .qt.support.assertApprox[r 4;cor[700 800 300f;800 300 0f];1e-9;"the next window has three full pairs"]};

/ ---- require_depth_quotes reuse ----

.qt.qf.mkt.microstructure.test_ofi_rejects_quotes_missing_a_required_column:{[t]
    quotes:.qt.qf.mkt.microstructure.mk_ofi_quotes[::];
    bad:delete ask_sizes from quotes;
    wrapper:{[q] .qf.mkt.ofi[q;`EURUSD]};
    .qunit.assertThrows[wrapper;bad;"*is missing required column*";"a quotes table missing a required column is rejected immediately"]};


/ --- large trades (ROADMAP #27) -------------------------------------------

/ A tape of ten trades with sizes 1..10, so every expected value below is
/ arithmetic a reader can check: the sizes sum to 55, and the nearest-rank
/ quantile of ten items is just an index.
/ .
/ The `add` and `cancel` rows are not decoration. Every function here filters
/ to action=`trade, and a threshold computed over all events rather than
/ trades would be silently wrong - it would not error, it would return a
/ plausible number.
.qt.qf.mkt.microstructure.lt_tape:{[]
    ([] time:2026.09.11D09:00:00.000000000+(0D00:00:01*til 12);
        sym:12#`EURUSD;
        action:(10#`trade),`add`cancel;
        side:12#1;
        / "f"$ on the whole vector, not `100 200f` appended to a long
        / vector: concatenating a long vector with a float one in q yields a
        / MIXED GENERAL LIST (type 0h), not a promoted float vector. The
        / values print identically, so the first version of this fixture
        / looked right and compared unequal against a float.
        size:"f"$(1+til 10),100 200;
        price:12#1.10)};

.qt.qf.mkt.microstructure.test_the_threshold_is_the_largest_trade_at_q_one:{[t]
    .qunit.assertEquals[.qf.mkt.large_trade_threshold[.qt.qf.mkt.microstructure.lt_tape[];1.0];10f;
        "q=1.0 is the largest size that actually traded"]};

.qt.qf.mkt.microstructure.test_the_threshold_is_a_size_that_traded:{[t]
    / Nearest-rank, no interpolation: the threshold is always a real observed
    / size, never a number between two of them.
    .qunit.assertEquals[.qf.mkt.large_trade_threshold[.qt.qf.mkt.microstructure.lt_tape[];0.5];5f;
        "the median of sizes 1..10 by nearest rank is the fifth smallest"]};

.qt.qf.mkt.microstructure.test_non_trade_events_do_not_move_the_threshold:{[t]
    / The add and cancel rows carry sizes of 100 and 200 - far larger than any
    / trade. If they leaked into the distribution the threshold would jump,
    / and nothing would report an error.
    .qunit.assertEquals[.qf.mkt.large_trade_threshold[.qt.qf.mkt.microstructure.lt_tape[];1.0];10f;
        "adds and cancels are excluded from the size distribution"]};

.qt.qf.mkt.microstructure.test_the_count_ratio_includes_the_threshold_trade:{[t]
    / >= not >, so a trade of exactly the ninetieth-percentile size counts as
    / large. On ten trades that makes the ratio 0.2 rather than 0.1, which is
    / the detail most likely to look like an off-by-one and is not.
    .qunit.assertEquals[.qf.mkt.large_trade_ratio[.qt.qf.mkt.microstructure.lt_tape[];0.9];0.2;
        "trades at or above the threshold are large, including the threshold itself"]};

.qt.qf.mkt.microstructure.test_the_volume_share_is_not_the_count_share:{[t]
    / The whole reason both exist. Sizes 9 and 10 are 2 of 10 trades but
    / carry 19 of 55 units.
    .qt.support.assertApprox[.qf.mkt.large_trade_volume_share[.qt.qf.mkt.microstructure.lt_tape[];0.9];19%55;1e-12;
        "the volume share reports the volume those trades carried, not their count"]};

.qt.qf.mkt.microstructure.test_a_median_split_covers_most_volume:{[t]
    / Sizes 5..10 sum to 45 of 55 - the heavy tail this metric exists to show.
    .qt.support.assertApprox[.qf.mkt.large_trade_volume_share[.qt.qf.mkt.microstructure.lt_tape[];0.5];45%55;1e-12;
        "the larger half of trades by count carries far more than half the volume"]};

/ #2545: the -1e-9 slack in the rank took a tiny q to rank 0 and a null,
/ which large_trade_ratio then read as no trades at all.
.qt.qf.mkt.microstructure.test_a_tiny_quantile_is_the_smallest_trade:{[t]
    .qunit.assertEquals[.qf.mkt.large_trade_threshold[.qt.qf.mkt.microstructure.lt_tape[];1e-11];1f;
        "q just above 0 is the smallest trade, not null"]};

.qt.qf.mkt.microstructure.test_an_empty_tape_is_null_not_zero:{[t]
    / 0n, not 0: no trades means the question has no answer, and a 0 would
    / read as "no large trades" and average into a series as though it were a
    / measurement.
    .qunit.assertEquals[.qf.mkt.large_trade_ratio[0#.qt.qf.mkt.microstructure.lt_tape[];0.9];0n;
        "a tape with no trades reports null rather than zero"]};

.qt.qf.mkt.microstructure.test_a_quantile_above_one_is_refused:{[t]
    .qunit.assertError[{.qf.mkt.large_trade_threshold[.qt.qf.mkt.microstructure.lt_tape[];x]};1.5;
        "a quantile outside (0;1] is refused rather than clamped"]};

.qt.qf.mkt.microstructure.test_a_zero_quantile_is_refused:{[t]
    / Zero would index before the smallest element. Refused rather than
    / treated as "the smallest", because a caller writing 0 meant something
    / and it was not that.
    .qunit.assertError[{.qf.mkt.large_trade_threshold[.qt.qf.mkt.microstructure.lt_tape[];x]};0.0;
        "a zero quantile is refused"]};

.qt.qf.mkt.microstructure.test_a_malformed_tape_is_refused:{[t]
    .qunit.assertThrows[{.qf.mkt.large_trade_ratio[x;0.9]};([] wrong:1 2 3);"*is missing required column*";
        "the tape contract is checked before any size is read"]};


/ --- odd lots (#360) -------------------------------------------------------

/ Six trades: four below 1e6 (three buys of 1e5, 2e5, 3e5 and a sell of 4e5)
/ and two at or above it. The sell of exactly 1e6 is the boundary case: a
/ round lot, not an odd one. The add and cancel rows are small on purpose -
/ if they leaked in they would count as odd lots.
.qt.qf.mkt.microstructure.ol_tape:{[]
    ([] time:2026.09.11D09:00:00.000000000+(0D00:00:01*til 8);
        sym:8#`EURUSD;
        action:(6#`trade),`add`cancel;
        side:1 1 1 -1 -1 1 1 -1;
        size:1e5 2e5 3e5 4e5 1e6 5e6 1e3 1e3;
        price:8#1.10)};

.qt.qf.mkt.microstructure.test_odd_lot_trade_ratio_counts_trades_strictly_below_the_threshold:{[t]
    .qunit.assertEquals[.qf.mkt.odd_lot_trade_ratio[.qt.qf.mkt.microstructure.ol_tape[];1e6];4%6;
        "four of six trades are below 1e6; the trade of exactly 1e6 is a round lot"]};

.qt.qf.mkt.microstructure.test_odd_lot_trade_ratio_moves_with_the_threshold:{[t]
    / The point of taking it as an argument: the caller decides what small means.
    .qunit.assertEquals[.qf.mkt.odd_lot_trade_ratio[.qt.qf.mkt.microstructure.ol_tape[];2.5e5];2%6;
        "a lower threshold admits fewer trades"]};

.qt.qf.mkt.microstructure.test_odd_lot_imbalance_is_net_volume_over_odd_lot_volume:{[t]
    / Buys 1e5+2e5+3e5=6e5, sell 4e5: (6e5-4e5)%1e6. The 1e6 sell and 5e6
    / buy are round lots and must not move it.
    .qt.support.assertApprox[.qf.mkt.odd_lot_imbalance[.qt.qf.mkt.microstructure.ol_tape[];1e6];0.2;1e-12;
        "signed odd-lot volume over total odd-lot volume"]};

.qt.qf.mkt.microstructure.test_odd_lot_imbalance_with_no_odd_lots_is_null:{[t]
    .qunit.assertEquals[.qf.mkt.odd_lot_imbalance[.qt.qf.mkt.microstructure.ol_tape[];1e4];0n;
        "no trade below the threshold means no answer, not a balanced zero"]};

.qt.qf.mkt.microstructure.test_odd_lot_trade_ratio_of_an_empty_tape_is_null:{[t]
    .qunit.assertEquals[.qf.mkt.odd_lot_trade_ratio[0#.qt.qf.mkt.microstructure.ol_tape[];1e6];0n;
        "a tape with no trades reports null rather than zero"]};

.qt.qf.mkt.microstructure.test_odd_lot_threshold_must_be_a_positive_number:{[t]
    / Each would make size<threshold false everywhere and report "no odd
    / lots" instead of erroring.
    {[x] .qunit.assertThrows[.qf.mkt.odd_lot_trade_ratio[.qt.qf.mkt.microstructure.ol_tape[];];x;
        "odd_lot_trade_ratio: threshold must be positive, got *";
        "a zero or negative threshold is refused"]} each (0f;-1e6);
    .qunit.assertThrows[.qf.mkt.odd_lot_imbalance[.qt.qf.mkt.microstructure.ol_tape[];];0n;
        "odd_lot_imbalance: threshold must be positive, got *";
        "a null threshold is refused"];
    .qunit.assertThrows[.qf.mkt.odd_lot_imbalance[.qt.qf.mkt.microstructure.ol_tape[];];`big;
        "odd_lot_imbalance: threshold must be a numeric atom, got type *";
        "a non-numeric threshold is refused"]};


/ ---- zero denominators: null, never infinity -----------------------------

.qt.qf.mkt.microstructure.test_depth_ratio_with_zero_deeper_levels_is_null_not_infinity:{[t]
    / Zero size is WITHDRAWAL, not absence - superbook.q says so where it
    / builds these books - so a book with nothing behind the touch is an
    / ordinary state. It used to give 0w.
    r:.qf.mkt.depth_ratio[enlist 100 0 0 0 0f;enlist 100 0 0 0 0f];
    .qunit.assertTrue[null first r;
        "deeper levels present but empty: undefined, not +inf"]};

.qt.qf.mkt.microstructure.test_book_slope_with_no_size_is_null_not_infinity:{[t]
    r:.qf.mkt.book_slope[enlist 1.1000 1.0998;enlist 0 0f];
    .qunit.assertTrue[null first r;"a withdrawn book has no slope"]};

.qt.qf.mkt.microstructure.test_a_withdrawn_row_does_not_poison_the_series:{[t]
    / The consequence, which is what makes this a bug rather than a nicety:
    / one withdrawn snapshot among three used to make avg and max infinite.
    prices:(1.1000 1.0998 1.0996;1.1000 1.0998 1.0996;1.1000 1.0998 1.0996);
    sizes:(100 100 100f;0 0 0f;100 100 100f);
    r:.qf.mkt.book_slope[prices;sizes];
    .qunit.assertTrue[not any 0w=r;"no row is infinity"];
    .qunit.assertEquals[count r where not null r;2;
        "the withdrawn row nulls out and the other two survive"]};

/ #2535: P_last came from the ladder's raw end, so a null pad nulled the row
/ and a zero pad inflated the slope ~5000x; convexity read a zero pad as P2.
.qt.qf.mkt.microstructure.test_book_shape_skips_levels_that_are_not_level_ok:{[t]
    r:.qf.mkt.book_slope[(1.1 1.0998 0n 0n;1.1 1.0998 0 0f;1.1 0 0f);(100 100 0n 0n;100 100 0 0f;100 0 0f)];
    .qt.support.assertApprox[2#r;2#1e-6;1e-15;"a null or zero pad is skipped: (1.1-1.0998)/200"];
    .qunit.assertTrue[null last r;"one usable level has no slope"];
    c:.qf.mkt.book_convexity[(1.1 1.0998 0n;1.1 1.0998 0f;1.1 1.0998 0w 1.0995);`bid];
    .qunit.assertEquals[2#c;0n 0n;"two usable levels have no convexity, not -1.0996"];
    .qt.support.assertApprox[last c;-0.0001;1e-12;"an infinite level is skipped too"]};

.qt.qf.mkt.microstructure.test_book_slope_and_depth_ratio_are_unchanged_on_normal_books:{[t]
    .qt.support.assertApprox[first .qf.mkt.book_slope[enlist 1.1000 1.0998 1.0996;enlist 100 100 100f];
        1.333333e-06;1e-12;"the guard must not move a normal answer"];
    .qt.support.assertApprox[first .qf.mkt.depth_ratio[enlist 100 20 20 20 20f;enlist 100 20 20 20 20f];
        1.25;1e-12;"nor this one"]};

/ ---- streaming analytics (#332) ----

/ n quote rows for one sym, 1s apart from t0, with a random walk in the L0
/ bid and random sizes - seeded, so the fixture is fixed.
.qt.qf.mkt.microstructure.st_quotes_for:{[s;n;t0;seed]
    system "S ",string seed;
    bid:1.1+(0.0001*(sums -1+n?3));
    ask:bid+(0.0001*(1+n?2));
    ([] time:t0+(1000000000*til n); sym:n#s;
        bid_prices:enlist each bid; bid_sizes:enlist each `float$100*(1+n?5);
        ask_prices:enlist each ask; ask_sizes:enlist each `float$100*(1+n?5))}

/ Two syms interleaved, half a second apart.
.qt.qf.mkt.microstructure.st_quotes:{[] `time xasc (.qt.qf.mkt.microstructure.st_quotes_for[`EURUSD;30;2026.01.02D10:00:00;7]),.qt.qf.mkt.microstructure.st_quotes_for[`GBPUSD;30;2026.01.02D10:00:00.5;11]}

/ A tape of trades (and some adds) for two syms.
.qt.qf.mkt.microstructure.st_tape:{[]
    system "S 5";
    n:40;
    ([] time:2026.01.02D10:00:00+(500000000*til n); sym:n?`EURUSD`GBPUSD; action:n?`trade`trade`add;
        side:n?-1 1; size:`float$1000*(1+n?9))}

.qt.qf.mkt.microstructure.st_cfg:{[] (enlist `window)!enlist 4}

.qt.qf.mkt.microstructure.st_quote_metrics:`ofi`rolling_ofi`return_variance

/ Feed `chunks` (a list of batch dicts) through a fresh stream; return the
/ final state and the concatenated outputs, batch-local `row` removed.
.qt.qf.mkt.microstructure.st_run:{[metrics;chunks]
    cfg:.qt.qf.mkt.microstructure.st_cfg[];
    step:{[cfg;acc;b]
        r:.qf.mkt.stream_update[acc 0;b;cfg];
        q:$[98h=type r`quotes; delete row from r`quotes; ()];
        t:$[98h=type r`trades; delete row from r`trades; ()];
        (r`state;(acc 1),q;(acc 2),t)}[cfg];
    step/[(.qf.mkt.stream_init[metrics;cfg];();());chunks]}

.qt.qf.mkt.microstructure.test_stream_equals_batch_for_each_sym:{[t]
    q:.qt.qf.mkt.microstructure.st_quotes[];
    o:(.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;enlist (enlist `quotes)!enlist q]) 1;
    check:{[q;o;s]
        e:select from o where sym=s;
        flows:.qf.mkt.ofi[q;s];
        (e[`ofi]~flows) and (e[`rolling_ofi]~.qf.mkt.rolling_ofi[flows;4]) and e[`return_variance]~.qf.mkt.rolling_return_variance[q;s;4]};
    .qunit.assertEquals[check[q;o;] each `EURUSD`GBPUSD;11b;"ofi, rolling_ofi, return_variance equal the batch functions, warm-up nulls included"]};

.qt.qf.mkt.microstructure.test_stream_equals_batch_at_every_prefix:{[t]
    q:.qt.qf.mkt.microstructure.st_quotes[];
    o:(.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;enlist (enlist `quotes)!enlist q]) 1;
    at_prefix:{[q;o;k]
        p:k#q;
        e:select from (k#o) where sym=`EURUSD;
        (e[`ofi]~.qf.mkt.ofi[p;`EURUSD]) and e[`return_variance]~.qf.mkt.rolling_return_variance[p;`EURUSD;4]};
    .qunit.assertEquals[all at_prefix[q;o;] each 1+til count q;1b;"each prefix of the stream is the batch answer on that prefix"]};

.qt.qf.mkt.microstructure.test_stream_chunking_does_not_change_anything:{[t]
    q:.qt.qf.mkt.microstructure.st_quotes[];
    whole:.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;enlist (enlist `quotes)!enlist q];
    rows:.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;{(enlist `quotes)!enlist x} each 1 cut q];
    ragged:.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;{(enlist `quotes)!enlist x} each (0 3 4 19 40) cut q];
    .qunit.assertEquals[(rows 1;ragged 1);(whole 1;whole 1);"single rows and ragged chunks give the same outputs"];
    .qunit.assertEquals[(rows 0;ragged 0);(whole 0;whole 0);"and the same final state"]};

.qt.qf.mkt.microstructure.test_stream_resumes_from_a_checkpoint:{[t]
    q:.qt.qf.mkt.microstructure.st_quotes[];
    cfg:.qt.qf.mkt.microstructure.st_cfg[];
    whole:.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;enlist (enlist `quotes)!enlist q];
    first_half:.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;enlist (enlist `quotes)!enlist 25#q];
    saved:-8!first_half 0;
    r:.qf.mkt.stream_update[-9!saved;(enlist `quotes)!enlist 25_q;cfg];
    .qunit.assertEquals[r`state;whole 0;"serialised, restored and continued: the same state"];
    .qunit.assertEquals[delete row from r`quotes;25_whole 1;"and the same outputs"]};

.qt.qf.mkt.microstructure.test_stream_trade_flow_equals_batch_per_sym:{[t]
    tape:.qt.qf.mkt.microstructure.st_tape[];
    r:.qt.qf.mkt.microstructure.st_run[enlist `signed_trade_flow;{(enlist `tape)!enlist x} each (0 7 8 33) cut tape];
    check:{[tape;o;s]
        e:select from o where sym=s;
        ref:.qf.mkt.cumulative_trade_flow select from tape where sym=s;
        e[`cum_flow]~ref`cum_flow};
    .qunit.assertEquals[check[tape;r 2;] each `EURUSD`GBPUSD;11b;"cumulative flow per sym, chunked, equals the batch"]};

/ #2427: the tape was filtered to trades before rows were numbered, so `row`
/ indexed the trade events, not the tape - rows 0 1 here, an add and a trade.
.qt.qf.mkt.microstructure.test_stream_trade_rows_index_the_tape:{[t]
    tape:([] time:2026.01.02D10:00:00+(1000000000*til 4); sym:4#`EURUSD; action:`add`trade`cancel`trade; side:1 1 -1 -1; size:100 200 300 400f);
    r:.qf.mkt.stream_update[.qf.mkt.stream_init[`signed_trade_flow;::];(enlist `tape)!enlist tape;::];
    .qunit.assertEquals[r[`trades;`row];1 3;"row is the trade's index in the tape batch"];
    .qunit.assertEquals[tape[`size] r[`trades;`row];abs r[`trades;`signed_flow];"so indexing the tape by row finds each flow's trade"]};

.qt.qf.mkt.microstructure.test_stream_constant_returns_have_zero_variance:{[t]
    n:12;
    flat:([] time:2026.01.02D10:00:00+(1000000000*til n); sym:n#`EURUSD;
        bid_prices:n#enlist enlist 1.1; bid_sizes:n#enlist enlist 1f; ask_prices:n#enlist enlist 1.1002; ask_sizes:n#enlist enlist 1f);
    o:(.qt.qf.mkt.microstructure.st_run[enlist `return_variance;enlist (enlist `quotes)!enlist flat]) 1;
    .qunit.assertEquals[o`return_variance;(4#0n),(n-4)#0f;"null through warm-up, then exactly 0"]};

/ #2382: while the ask is withdrawn every return is null, and 0n=0n let an
/ all-null window through the identical-returns test as variance 0. A window
/ holding a null return is null, batch and stream alike, until `window` real
/ returns have come back.
.qt.qf.mkt.microstructure.test_return_variance_is_null_for_a_window_with_no_return:{[t]
    n:10;
    asks:(enlist 1.1002;`float$();`float$();`float$();`float$()),enlist each 1.1004 1.1003 1.1006 1.1002 1.1005;
    q:([] time:2026.01.02D10:00:00+(0D00:00:01*til n); sym:n#`EURUSD; bid_prices:n#enlist enlist 1.1; bid_sizes:n#enlist enlist 1e6;
        ask_prices:asks; ask_sizes:{$[count x;enlist 1e6;`float$()]} each asks);
    batch:.qf.mkt.rolling_return_variance[q;`EURUSD;3];
    .qunit.assertEquals[null batch;(8#1b),00b;"no variance until three real returns are back (rows 6 to 8)"];
    cfg:enlist[`window]!enlist 3;
    stream:(.qf.mkt.stream_update[.qf.mkt.stream_init[enlist `return_variance;cfg];(enlist `quotes)!enlist q;cfg])[`quotes;`return_variance];
    .qunit.assertEquals[stream;batch;"the stream gives the same answer"]};

.qt.qf.mkt.microstructure.test_stream_syms_do_not_contaminate_each_other:{[t]
    q:.qt.qf.mkt.microstructure.st_quotes[];
    mixed:(.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;enlist (enlist `quotes)!enlist q]) 1;
    alone:(.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;enlist (enlist `quotes)!enlist select from q where sym=`EURUSD]) 1;
    .qunit.assertEquals[select from mixed where sym=`EURUSD;alone;"EURUSD's stream is the same with GBPUSD interleaved"]};

.qt.qf.mkt.microstructure.test_stream_late_rows_are_refused_by_default:{[t]
    q:.qt.qf.mkt.microstructure.st_quotes[];
    cfg:.qt.qf.mkt.microstructure.st_cfg[];
    st:(.qf.mkt.stream_update[.qf.mkt.stream_init[`ofi;cfg];(enlist `quotes)!enlist 10#q;cfg])`state;
    .qunit.assertThrows[.qf.mkt.stream_update[st;;cfg];(enlist `quotes)!enlist 2#q;
        "stream_update: 1 late quote row(s) for EURUSD*";"an earlier row than already processed"]};

.qt.qf.mkt.microstructure.test_stream_late_rows_can_be_dropped_and_counted:{[t]
    q:.qt.qf.mkt.microstructure.st_quotes[];
    cfg:(`window`late)!(4;`drop);
    st:(.qf.mkt.stream_update[.qf.mkt.stream_init[`ofi;cfg];(enlist `quotes)!enlist 10#q;cfg])`state;
    r:.qf.mkt.stream_update[st;(enlist `quotes)!enlist (2#q),10_q;cfg];
    .qunit.assertEquals[r[`state;`dropped];2;"both late rows counted"];
    .qunit.assertEquals[r[`quotes;`row];2+til 50;"and missing from the output"]};

.qt.qf.mkt.microstructure.test_stream_reset_starts_a_sym_over:{[t]
    q:select from .qt.qf.mkt.microstructure.st_quotes[] where sym=`EURUSD;
    cfg:.qt.qf.mkt.microstructure.st_cfg[];
    st:(.qf.mkt.stream_update[.qf.mkt.stream_init[`ofi;cfg];(enlist `quotes)!enlist 10#q;cfg])`state;
    r:.qf.mkt.stream_update[.qf.mkt.stream_reset[st;`EURUSD];(enlist `quotes)!enlist 10_q;cfg];
    .qunit.assertEquals[first r[`quotes;`ofi];0n;"the first row after a reset has no prior snapshot"];
    .qunit.assertEquals[r[`quotes;`ofi];.qf.mkt.ofi[10_q;`EURUSD];"the stream restarts as the batch would on the new session"]};

.qt.qf.mkt.microstructure.test_stream_refuses_a_changed_config_and_a_foreign_version:{[t]
    cfg:.qt.qf.mkt.microstructure.st_cfg[];
    st:.qf.mkt.stream_init[`ofi;cfg];
    q:(enlist `quotes)!enlist 3#.qt.qf.mkt.microstructure.st_quotes[];
    .qunit.assertThrows[.qf.mkt.stream_update[st;q;];(enlist `window)!enlist 9;"stream_update: config differs*";"a changed window"];
    .qunit.assertThrows[.qf.mkt.stream_update[;q;cfg];@[st;`version;:;2];"stream_update: state is version 2*";"another version"]};

.qt.qf.mkt.microstructure.test_stream_refuses_unknown_metrics_and_time_windows:{[t]
    .qunit.assertThrows[.qf.mkt.stream_init[;::];`vpin;"stream_init: unknown metric(s) vpin*";"vpin is not streamed"];
    .qunit.assertThrows[.qf.mkt.stream_init[`ofi;];(enlist `window_mode)!enlist `time;"stream: window_mode must be `count*";"no time window yet"]};

.qt.qf.mkt.microstructure.test_stream_refuses_opts_that_are_not_a_dictionary:{[t]
    / Each of these used to run on the default 20-row window (#804).
    msg:"stream: opts must be (::) for the defaults, or a dictionary of*";
    / `window!enlist 5 is ENUMERATION (type 20), the case #804 found. KDB-X
    / refuses it with the message above; PeachQ throws 'window first, the
    / moment the value is used (its enumeration domain names no variable).
    / Either way it is REFUSED rather than run on the default 20-row window,
    / which is what this asserts - the message is checked on the two cases
    / below, which read the same on both interpreters.
    r:@[.qf.mkt.stream_init[`ofi;];`window!enlist 5;{[e] e}];
    .qunit.assertEquals[type r;10h;"`window!enlist 5 is refused, not run on the defaults"];
    .qunit.assertThrows[.qf.mkt.stream_init[`ofi;];5;msg;"a bare window"];
    .qunit.assertThrows[.qf.mkt.stream_init[`ofi;];`windw;msg;"a symbol"];
    .qunit.assertEquals[(.qf.mkt.stream_init[`ofi;::])[`config;`window];20;"(::) still gives the defaults"]};

.qt.qf.mkt.microstructure.test_stream_refuses_an_unknown_option:{[t]
    .qunit.assertThrows[.qf.mkt.stream_init[`ofi;];(enlist `windw)!enlist 5;
        "stream: unknown option(s) windw - known: window, window_mode, late";"a misspelt window is refused, not run on 20 rows"]};

.qt.qf.mkt.microstructure.test_stream_snapshot_reports_each_sym:{[t]
    q:.qt.qf.mkt.microstructure.st_quotes[];
    st:(.qt.qf.mkt.microstructure.st_run[.qt.qf.mkt.microstructure.st_quote_metrics;enlist (enlist `quotes)!enlist q]) 0;
    snap:.qf.mkt.stream_snapshot st;
    .qunit.assertEquals[snap`sym;`EURUSD`GBPUSD;"one row per sym"];
    .qunit.assertEquals[snap`quote_rows;30 30;"rows seen"];
    .qunit.assertEquals[first snap`rolling_ofi;last .qf.mkt.rolling_ofi[.qf.mkt.ofi[q;`EURUSD];4];"the last rolling value"]};


/ --- best_mid_across_venues (#886) ----------------------------------------

.qt.qf.mkt.microstructure.test_the_best_mid_takes_the_best_side_from_any_venue:{[t]
    tob:([] time:2#2026.09.17D10:00:00; sym:2#`$"BTC-USDT"; venue:`a`b; bid:62000 62004f; ask:62010 62008f);
    tg:([] sym:enlist `$"BTC-USDT"; time:enlist 2026.09.17D10:00:01);
    .qunit.assertEquals[.qf.mkt.best_mid_across_venues[tob;tg;0D00:00:05];enlist 62006f;
        "bid 62004 and ask 62008, both from b"]};

.qt.qf.mkt.microstructure.test_a_venue_older_than_max_age_does_not_count:{[t]
    tob:([] time:2026.09.17D10:00:00 2026.09.17D10:00:08; sym:2#`$"BTC-USDT"; venue:`a`b; bid:62000 61990f; ask:62010 62020f);
    tg:([] sym:enlist `$"BTC-USDT"; time:enlist 2026.09.17D10:00:09);
    .qunit.assertEquals[.qf.mkt.best_mid_across_venues[tob;tg;0D00:00:05];enlist 62005f;
        "a is nine seconds old: b's mid alone"]};

.qt.qf.mkt.microstructure.test_no_live_venue_is_a_null_not_a_guess:{[t]
    tob:([] time:enlist 2026.09.17D10:00:00; sym:enlist `$"BTC-USDT"; venue:enlist `a; bid:enlist 62000f; ask:enlist 0n);
    tg:([] sym:(`$"BTC-USDT";`$"ETH-USDT"); time:2#2026.09.17D10:00:01);
    .qunit.assertEquals[.qf.mkt.best_mid_across_venues[tob;tg;0D00:00:05];0n 0n;
        "a missing side, and a sym no venue quotes, both price as null"]};

.qt.qf.mkt.microstructure.test_one_staleness_policy_serves_both_jobs:{[t]
    .qunit.assertEquals[.qpipe.transform.crypto_markout_outputs.job_spec`max_age;.qf.mkt.reference_max_age;
        "crypto_markout reads the library's limit rather than keeping its own"]};

/ ---- float-rounding edges (#1045, #1046) ----

/ A tape of trades of the given sizes, sides buy buy sell repeating.
.qt.qf.mkt.microstructure.fr_tape:{[s] n:count s;
    ([] time:2026.01.01D09:00:00+(0D00:00:01*til n); sym:n#`BTCUSD; action:n#`trade; side:n#1 1 -1; size:s)};

.qt.qf.mkt.microstructure.test_ten_tenths_fill_one_whole_bucket:{[t]
    / 10*0.1 sums to 0.9999999999999999; a bare floor made that 0 buckets.
    b:.qf.mkt.volume_buckets[.qt.qf.mkt.microstructure.fr_tape[10#0.1];1f];
    .qunit.assertEquals[count b;1;"ten 0.1 trades fill one 1.0 bucket"];
    .qt.support.assertApprox[first b`buy_volume;0.7;1e-9;"seven buys"];
    .qt.support.assertApprox[first .qf.mkt.vpin[.qt.qf.mkt.microstructure.fr_tape[10#0.1];1f;1]`vpin;0.4;1e-9;"|0.7-0.3|/1"]};

.qt.qf.mkt.microstructure.test_tenth_sized_buckets_count_every_trade:{[t]
    .qunit.assertEquals[count .qf.mkt.volume_buckets[.qt.qf.mkt.microstructure.fr_tape[10#0.1];0.1];10;"ten 0.1 buckets, not 9"];
    .qunit.assertEquals[count .qf.mkt.volume_buckets[.qt.qf.mkt.microstructure.fr_tape[7#0.1];0.1];7;"seven 0.1 buckets, not 6"]};

.qt.qf.mkt.microstructure.test_long_fractional_tape_keeps_its_last_bucket:{[t]
    / 100000 trades of 0.07 sum to ~6999.9999999921: an absolute 1e-9 is too small at this scale (#1262).
    tape:.qt.qf.mkt.microstructure.fr_tape[100000#0.07];
    b:.qf.mkt.volume_buckets[tape;0.7];
    .qunit.assertEquals[count b;10000;"10000 buckets, not 9999"];
    .qunit.assertEquals[last b`end_time;last tape`time;"the last bucket ends at the last trade"]};

.qt.qf.mkt.microstructure.test_the_threshold_rank_survives_float_noise:{[t]
    / 0.07*100 is 7.000000000000001, which a bare ceiling took to rank 8.
    tape:.qt.qf.mkt.microstructure.fr_tape[1f+til 100];
    .qunit.assertEquals[.qf.mkt.large_trade_threshold[tape;0.07];7f;"q=0.07 of 1..100 is 7"];
    .qunit.assertEquals[.qf.mkt.large_trade_threshold[tape;0.55];55f;"q=0.55 of 1..100 is 55"];
    .qt.support.assertApprox[.qf.mkt.large_trade_ratio[tape;0.07];0.94;1e-12;"94 of 100 trades are >= 7"]};

/ ---- a sym with no quotes (#1047) ----

.qt.qf.mkt.microstructure.test_tier2_functions_return_empty_for_a_sym_with_no_quotes:{[t]
    q:1#.qt.qf.mkt.microstructure.mk_mid_quotes[::];
    .qunit.assertEquals[.qf.mkt.mid_price_velocity[q;`GBPUSD];`float$();"velocity"];
    .qunit.assertEquals[.qf.mkt.mid_price_acceleration[q;`GBPUSD];`float$();"acceleration"];
    .qunit.assertEquals[.qf.mkt.queue_depletion_rate[q;`GBPUSD;`bid];`float$();"depletion"];
    .qunit.assertEquals[.qf.mkt.ofi[q;`GBPUSD];`float$();"ofi"];
    .qunit.assertEquals[.qf.mkt.ofi_multilevel[q;`GBPUSD;3];`float$();"ofi_multilevel"];
    .qunit.assertEquals[.qf.mkt.rolling_return_variance[q;`GBPUSD;3];`float$();"variance"]};

.qt.qf.mkt.microstructure.test_an_empty_sym_still_validates_the_side:{[t]
    .qunit.assertThrows[.qf.mkt.queue_depletion_rate[1#.qt.qf.mkt.microstructure.mk_mid_quotes[::];`GBPUSD;];`mid;
        "queue_depletion_rate: book_side must be `bid or `ask*";"a bad side is refused even with no rows"]};
/ --- the stream reads a withdrawn side as ofi does (#1111) ------------------
/ #1032 moved the batch functions onto side_transition, which reads an
/ absent ask as 0w with size 0. The stream kept raw nulls, so a withdrawn
/ ask's flow was null and msum read it as 0.

/ EURUSD with its ask withdrawn on row 1 and back on row 2.
.qt.qf.mkt.microstructure.withdrawn:{[] ([] time:2026.01.01D10:00:00+(0D00:00:01*til 4); sym:`EURUSD;
    bid_prices:4#enlist enlist 1.1; bid_sizes:4#enlist enlist 1e6;
    ask_prices:(enlist 1.1002;`float$();enlist 1.1002;enlist 1.1002);
    ask_sizes:(enlist 2e6;`float$();enlist 2e6;enlist 2e6))}

.qt.qf.mkt.microstructure.test_the_stream_reads_a_withdrawn_ask_as_ofi_does:{[t]
    q:.qt.qf.mkt.microstructure.withdrawn[];
    cfg:enlist[`window]!enlist 2;
    r:.qf.mkt.stream_update[.qf.mkt.stream_init[`ofi`rolling_ofi;cfg];enlist[`quotes]!enlist q;cfg];
    want:.qf.mkt.ofi[q;`EURUSD];
    .qunit.assertEquals[r[`quotes]`ofi;want;"the queue leaving is +2e6, its return -2e6 - as the batch says"];
    .qunit.assertEquals[r[`quotes]`rolling_ofi;.qf.mkt.rolling_ofi[want;2];"so the rolling sum is not silently 0"]};

.qt.qf.mkt.microstructure.test_a_batch_boundary_at_the_withdrawal_changes_nothing:{[t]
    q:.qt.qf.mkt.microstructure.withdrawn[];
    cfg:enlist[`window]!enlist 2;
    a:.qf.mkt.stream_update[.qf.mkt.stream_init[`ofi;cfg];enlist[`quotes]!enlist 2#q;cfg];
    b:.qf.mkt.stream_update[a`state;enlist[`quotes]!enlist 2_q;cfg];
    .qunit.assertEquals[(a[`quotes]`ofi),b[`quotes]`ofi;.qf.mkt.ofi[q;`EURUSD];
        "the state holds the withdrawn ask as the rule reads it"]};

/ #3154: the streaming return_variance built its mid from the raw level 0, so a
/ zero bid gave a return the batch reference (mid_price) nulls, and the
/ promised equality broke.
.qt.qf.mkt.microstructure.test_stream_return_variance_equals_batch_over_a_bad_level_zero:{[t]
    n:8;
    bp:1.1 1.1001 1.1002 0 1.1001 1.1003 1.1002 1.1004;
    q:([] time:2026.01.02D10:00:00+1000000000*til n; sym:n#`EURUSD; bid_prices:enlist each bp; bid_sizes:n#enlist enlist 1e6;
        ask_prices:enlist each bp+0.0002; ask_sizes:n#enlist enlist 1e6);
    cfg:enlist[`window]!enlist 3;
    s:.qf.mkt.stream_update[.qf.mkt.stream_init[`return_variance;cfg];(enlist `quotes)!enlist q;cfg];
    .qunit.assertEquals[s[`quotes;`return_variance];.qf.mkt.rolling_return_variance[q;`EURUSD;3];"stream equals batch"]};

/ #3154: microprice read a zero-size (withdrawn) level 0 as a price - the
/ microprice of a book with no bid was that bid - where top_sides, vol_book
/ and crossed_top call the side absent. One rule now: top_sides'.
.qt.qf.mkt.microstructure.test_microprice_takes_level_zero_by_top_sides:{[t]
    bids:(1.1 1.09;enlist 1.1;enlist 1.1); bsz:(0 1e6;enlist 0f;enlist 1e6);
    asks:(1.2 1.21;enlist 1.1002;enlist 1.1002); asz:(1e6 1e6;enlist 0f;enlist 0w);
    tops:.qf.mkt.top_sides ([] bid_prices:bids; bid_sizes:bsz; ask_prices:asks; ask_sizes:asz);
    .qunit.assertEquals[null tops`bid;110b;"top_sides calls a zero-size level 0 absent"];
    .qunit.assertEquals[null .qf.mkt.microprice[bids;bsz;asks;asz];111b;"and so does microprice: a withdrawn or infinite side nulls it"];
    price_tops:.qf.mkt.top_sides ([] bid_prices:bids; ask_prices:asks);
    .qunit.assertEquals[.qf.mkt.mid_price[bids;asks];0.5*(price_tops`bid)+price_tops`ask;"mid_price is top_sides' mid, on prices alone"]};

/ ---- #3200 ----

/ Two snapshots of EURUSD: the bid holds 1.1 x 5; the ask is 1.2 x 4, then `ap` x `as`.
.qt.qf.mkt.microstructure.ask_withdrawn:{[ap;as]
    ([] time:2026.09.17D10:00:00.000000000+1000000000*til 2; sym:`EURUSD`EURUSD; bid_prices:2#enlist enlist 1.1; bid_sizes:2#enlist enlist 5f;
        ask_prices:(enlist 1.2;ap); ask_sizes:(enlist 4f;as))}

.qt.qf.mkt.microstructure.test_a_level_that_is_not_level_ok_is_absent_to_the_flow_features:{[t]
    / #3200: a price-0 placeholder read as a price was an ask that IMPROVED to 0 with size 0 - e_ask 0, ofi 0 - where a
    / withdrawn ask is gone: e_ask = -4, ofi = 4. Every way of withdrawing it reads the same now.
    mk:.qt.qf.mkt.microstructure.ask_withdrawn;
    .qunit.assertEquals[.qf.mkt.ofi[mk[`float$();`float$()];`EURUSD];0n 4;"an empty ask"];
    .qunit.assertEquals[.qf.mkt.ofi[mk[enlist 0f;enlist 0f];`EURUSD];0n 4;"a price-0 placeholder"];
    .qunit.assertEquals[.qf.mkt.ofi[mk[enlist 0n;enlist 0n];`EURUSD];0n 4;"a null placeholder"];
    .qunit.assertEquals[.qf.mkt.ofi_multilevel[mk[enlist 0f;enlist 0f];`EURUSD;1];0n 4;"ofi_multilevel reads the same rule"];
    / the queue at the touch is gone, all of it
    .qunit.assertEquals[.qf.mkt.queue_depletion_rate[mk[enlist 0f;enlist 0f];`EURUSD;`ask];0n 1;"queue depletion: a price-0 ask worsened"];
    / and the stream agrees with the batch
    s:.qf.mkt.stream_init[`ofi;(::)];
    r:.qf.mkt.stream_update[s;enlist[`quotes]!enlist mk[enlist 0f;enlist 0f];::];
    .qunit.assertEquals[r[`quotes;`ofi];0n 4;"the stream reads it as the batch does"]};

.qt.qf.mkt.microstructure.test_the_batch_rolling_functions_refuse_a_window_that_is_not_a_positive_integer:{[t]
    / #3200: window 0 gave msum zeros and mavg nulls, and -2 / 1.5 bare 'domain / 'type
    q:([] time:2026.01.01D10:00:00.000000000+1000000000*til 5; sym:5#`A; bid_prices:enlist each 1.1 1.101 1.102 1.101 1.1; bid_sizes:5#enlist enlist 1f;
        ask_prices:enlist each 1.1002 1.1012 1.1022 1.1012 1.1002; ask_sizes:5#enlist enlist 1f);
    {[q;w]
        msg:{[fn;w] fn,": window must be a positive integer number of rows, got ",.Q.s1 w};
        .qunit.assertThrows[{[a] .qf.mkt.rolling_ofi[1 2 3f;a]};w;msg["rolling_ofi";w];"rolling_ofi ",.Q.s1 w];
        .qunit.assertThrows[{[a] .qf.mkt.rolling_return_variance[a 0;`A;a 1]};(q;w);msg["rolling_return_variance";w];"rolling_return_variance ",.Q.s1 w];
        .qunit.assertThrows[{[a] .qf.mkt.spread_ratio[a 0;`A;a 1]};(q;w);msg["spread_ratio";w];"spread_ratio ",.Q.s1 w]
        }[q] each (0;-2;1.5;0N);
    .qunit.assertEquals[.qf.mkt.rolling_ofi[1 -1 2 0 -3f;2];0n 0 1 2 -3f;"a positive window still rolls"]};

.qt.qf.mkt.microstructure.test_the_ladder_shape_features_read_a_generic_empty_side_as_withdrawn_and_vamp_refuses_by_its_own_name:{[t]
    / #3200: a withdrawn side that is a generic () made vwmp_skew fail 'type for the whole vector; it is null for that row
    .qunit.assertEquals[.qf.mkt.vwmp_skew[(1.1 1.0998;());(100 100f;());(1.1002 1.1004;1.1002 1.1004);(100 100f;100 100f);2];0 0n;"generic empty"];
    .qunit.assertEquals[.qf.mkt.vwmp_skew[(1.1 1.0998;`float$());(100 100f;`float$());(1.1002 1.1004;1.1002 1.1004);(100 100f;100 100f);2];0 0n;"typed empty, the same"];
    / vamp refused a bad notional as sweep_price, a function the caller never called
    bp:(1.1 1.0998;1.1 1.0998); bs:2#enlist 1e6 1e6; ap:(1.1002 1.1004;1.1002 1.1004); as:2#enlist 1e6 1e6;
    run:{[bp;bs;ap;as;n] .qf.mkt.vamp[bp;bs;ap;as;n]}[bp;bs;ap;as];
    .qunit.assertThrows[run;enlist 5e5;"vamp: notional must be an atom or one per row - got 1 for 2 row(s)";"a notional vector too short"];
    .qunit.assertThrows[run;0;"vamp: notional must be positive";"a zero notional"];
    .qunit.assertThrows[run;5e5 0n;"vamp: notional must be positive";"a null notional"];
    .qunit.assertThrows[run;`a;"vamp: notional must be a number";"a symbol"];
    .qt.support.assertApprox[run 5e5;1.1001 1.1001;1e-12;"an atom broadcasts"]};

.qt.qf.mkt.microstructure.test_best_across_venues_reads_max_age_as_every_max_age_is_read:{[t]
    / #3265: a null max_age (asof's "no limit") priced nothing, every age comparing above it, and a long was read as nanoseconds.
    tob:([] time:2026.09.17D10:00:00 2026.09.17D10:00:00; sym:2#`BTC; venue:`a`b; bid:62000 62004f; ask:62010 62008f);
    tg:([] sym:enlist `BTC; time:enlist 2026.09.17D10:00:01);
    .qunit.assertEquals[.qf.mkt.best_across_venues[tob;tg;0Nn]`mid;enlist 62006f;"a null max_age is no limit"];
    .qunit.assertEquals[.qf.mkt.best_across_venues[tob;tg;0Wn]`mid;enlist 62006f;"and so is 0Wn"];
    .qunit.assertThrows[{[tob;tg] .qf.mkt.best_across_venues[tob;tg;5]}[tob];tg;"best_across_venues: max_age must be a timespan*";"a long is refused"];
    .qunit.assertThrows[{[tob;tg] .qf.mkt.best_across_venues[tob;tg;neg 0D00:00:01]}[tob];tg;"best_across_venues: max_age must not be negative";"a negative max_age"]};

.qt.qf.mkt.microstructure.test_spread_ratio_leaves_a_crossed_book_out_of_its_mean:{[t]
    / #3265: the crossed row's negative spread was averaged in, pulling the mean toward zero. It is null, its ratio is null, and the
    / uncrossed rows of one spread are each 1.
    q:([] time:2026.09.17D10:00:00+1000000000*til 4; sym:`E`E`E`E; bid_prices:(enlist 1.0999;enlist 1.0999;enlist 1.1004;enlist 1.0999); bid_sizes:4#enlist enlist 1f; ask_prices:4#enlist enlist 1.1001; ask_sizes:4#enlist enlist 1f);
    r:.qf.mkt.spread_ratio[q;`E;2];
    .qunit.assertTrue[null r 2;"the crossed row has no ratio"];
    .qt.support.assertApprox[r 1 3;1 1f;1e-12;"the others are 1, the crossed row out of the mean"]};

.qt.qf.mkt.microstructure.test_ofi_autocorrelation_and_vpin_refuse_a_fraction_by_name:{[t]
    / #3265: a fractional window or bucket count failed with a bare 'type.
    s:1 -1 2 0 -3 4 1 -2f;
    .qunit.assertThrows[{[s;w] .qf.mkt.ofi_autocorrelation[s;w]}[s];4.5;"ofi_autocorrelation: window must be a positive integer number of rows*";"a fractional window"];
    .qunit.assertThrows[{[s;w] .qf.mkt.ofi_autocorrelation[s;w]}[s];0N;"ofi_autocorrelation: window must be a positive integer number of rows*";"a null window"];
    tape:([] time:2026.09.17D10:00:00+1000000000*til 6; sym:6#`A; action:6#`trade; side:1 1 -1 1 -1 -1; size:6#1f);
    .qunit.assertThrows[{[tape;n] .qf.mkt.vpin[tape;1f;n]}[tape];2.5;"vpin: n_buckets must be a positive integer number of buckets*";"fractional buckets"];
    .qunit.assertEquals[count .qf.mkt.vpin[tape;1f;2];6;"a whole count measures"]};

.qt.qf.mkt.microstructure.test_n_levels_is_refused_when_it_is_not_a_positive_whole_number:{[t]
    / #3265: zero levels gave a misaligned atom, a fraction or a negative count a bare 'type or 'domain.
    q:([] time:2026.09.17D10:00:00+1000000000*til 3; sym:`E`E`E; bid_prices:3#enlist 1.1 1.09; bid_sizes:(1 1f;2 1f;3 1f); ask_prices:3#enlist 1.2 1.21; ask_sizes:3#enlist 1 1f);
    .qunit.assertThrows[{[q;n] .qf.mkt.ofi_multilevel[q;`E;n]}[q];0;"ofi_multilevel: n_levels must be a positive integer number of book levels*";"zero levels"];
    .qunit.assertThrows[{[q;n] .qf.mkt.ofi_multilevel[q;`E;n]}[q];-1;"ofi_multilevel: n_levels must be a positive integer*";"negative"];
    .qunit.assertThrows[{[q;n] .qf.mkt.order_book_imbalance[q`bid_sizes;q`ask_sizes;n]}[q];0;"order_book_imbalance: n_levels must be a positive integer*";"imbalance, zero"];
    .qunit.assertThrows[{[q;n] .qf.mkt.order_book_imbalance[q`bid_sizes;q`ask_sizes;n]}[q];1.5;"order_book_imbalance: n_levels must be a positive integer*";"imbalance, a fraction"];
    .qunit.assertThrows[{[q;n] .qf.mkt.vwmp_skew[q`bid_prices;q`bid_sizes;q`ask_prices;q`ask_sizes;n]}[q];0;"vwmp_skew: n_levels must be a positive integer*";"skew, zero"];
    .qunit.assertEquals[count .qf.mkt.order_book_imbalance[q`bid_sizes;q`ask_sizes;2];3;"two levels measure"]};

.qt.qf.mkt.microstructure.test_stream_update_takes_a_tape_sorted_within_each_sym:{[t]
    / #3265: the doc asks for rows sorted per sym, as the quotes path takes them; the tape path demanded the whole tape sorted.
    st:.qf.mkt.stream_init[`signed_trade_flow;(::)];
    tp:([] time:2026.09.17D10:00:01 2026.09.17D10:00:02 2026.09.17D10:00:00; sym:`A`A`B; action:3#`trade; side:1 1 -1; size:1 2 3f);
    o:.qf.mkt.stream_update[st;enlist[`tape]!enlist tp;(::)];
    .qunit.assertEquals[o[`trades;`cum_flow];1 3 -3f;"per-sym running flow"];
    bad:update time:reverse time from tp where sym=`A;
    .qunit.assertThrows[{[st;b] .qf.mkt.stream_update[st;enlist[`tape]!enlist b;(::)]}[st];bad;"stream_update: trade rows are not sorted by time within a sym";"a sym out of order is still refused"]};

.qt.qf.mkt.microstructure.test_stream_update_returns_a_typed_empty_table_when_no_row_is_accepted:{[t]
    / #3265: an empty batch, or one whose rows were all dropped late, returned an untyped () a consumer could not select from.
    st:.qf.mkt.stream_init[`ofi;(::)];
    qt:([] time:`timestamp$(); sym:`symbol$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:());
    o:.qf.mkt.stream_update[st;enlist[`quotes]!enlist qt;(::)];
    .qunit.assertEquals[meta o`quotes;meta ([] row:`long$(); sym:`symbol$(); time:`timestamp$(); ofi:`float$());"typed, with the chosen metric"];
    tt:.qf.mkt.stream_init[`signed_trade_flow;(::)];
    tape:([] time:enlist 2026.09.17D10:00:00; sym:enlist `A; action:enlist `cancel; side:enlist 1; size:enlist 1f);
    ot:.qf.mkt.stream_update[tt;enlist[`tape]!enlist tape;(::)];
    .qunit.assertEquals[cols ot`trades;`row`sym`time`signed_flow`cum_flow;"a tape with no trade, typed too"];
    .qunit.assertEquals[count ot`trades;0;"and empty"]};

.qt.qf.mkt.microstructure.test_cumulative_trade_flow_is_a_float_as_the_stream_cum_flow_is:{[t]
    / #3265: long sizes gave a long batch cum_flow, so the documented equality with stream_update's float failed.
    tape:([] time:2026.09.17D10:00:00+1000000000*til 3; sym:3#`A; action:3#`trade; side:1 -1 1; size:1 2 3);
    o:.qf.mkt.stream_update[.qf.mkt.stream_init[`signed_trade_flow;(::)];enlist[`tape]!enlist tape;(::)];
    .qunit.assertEquals[exec cum_flow from .qf.mkt.cumulative_trade_flow tape;1 -1 2f;"a float"];
    .qunit.assertEquals[exec cum_flow from o`trades;exec cum_flow from .qf.mkt.cumulative_trade_flow tape;"equal to the stream's"]};

.qt.qf.mkt.microstructure.test_mid_moves_reads_a_mid_one_ulp_away_as_no_move:{[t]
    / #3340: bids 1.00002 1.00001 against asks 1.00004 1.00005 keep the mid at 1.00003, but 0.5*(bid+ask) lands 2.2e-16 apart
    mids:0.5*1.00002 1.00001 1.00002+1.00004 1.00005 1.00004;
    .qunit.assertTrue[0f<>(mids 1)-mids 0;"the raw mids differ by an ulp"];
    .qunit.assertEquals[.qf.mkt.mid_moves mids;0 0f;"no move"];
    / a real move is kept exactly as the difference; a null mid gives null moves, never zero ones
    .qunit.assertEquals[.qf.mkt.mid_moves 100 101 0n 0n 101.5;(1f;0n;0n;0n);"a move, then nulls"];
    .qunit.assertEquals[.qf.mkt.mid_moves `float$();`float$();"no mids, no moves"]};

.qt.qf.mkt.microstructure.test_mid_price_velocity_is_zero_when_the_spread_widens_symmetrically:{[t]
    / #3340: read +-2.2e-16 for a mid that never moved
    q:([] time:2026.09.17D10:00:00+1000000000*til 4; sym:4#`X; bid_prices:enlist each 1.00002 1.00001 1.00002 1.00001;
        bid_sizes:4#enlist enlist 1e6; ask_prices:enlist each 1.00004 1.00005 1.00004 1.00005; ask_sizes:4#enlist enlist 1e6);
    .qunit.assertEquals[.qf.mkt.mid_price_velocity[q;`X];0n 0 0 0f;"null then zeros"]};

.qt.qf.mkt.microstructure.test_price_ticks_rounds_a_half_tick_mid_away_from_zero:{[t]
    / #3340: a one-pip spread on 5-dp prices puts the mid on a half tick. By hand: 1.100035 is 110003.5 ticks of 0.00001
    / and 1.100045 is 110004.5, so half away from zero they are 110004 and 110005. Mids built from decimal-parsed prices
    / land a hair either side of the half; every one of these 2000 must still round away.
    .qunit.assertEquals[.qf.mkt.price_ticks[0.5*1.10003 1.10004+1.10004 1.10005;0.00001];110004 110005;"two adjacent levels"];
    k:110000+til 2000;
    b:{"F"$string x} each k%100000;
    a:{"F"$string x} each (k+1)%100000;
    .qunit.assertEquals[.qf.mkt.price_ticks[0.5*b+a;0.00001];k+1;"every half tick away from zero"];
    .qunit.assertEquals[.qf.mkt.price_ticks[-2.5 0.5 1.4 1.6 -1.6;1f];-3 1 1 2 -2;"whole ticks, negative ones too"]};

/ #3401 MKTDATA3-6: rolling_ofi gave 0 at row 0 (ofi's null summed as 0) and a
/ partial sum until the window filled, where vpin and rolling_return_variance
/ null their warm-up; the stream reproduced the same 0.
.qt.qf.mkt.microstructure.test_rolling_ofi_is_null_before_its_first_full_window_in_batch_and_stream:{[t]
    .qunit.assertEquals[.qf.mkt.rolling_ofi[0n 2 2 0;3];0n 0n 4 4f;"null until three rows exist"];
    q:.qt.qf.mkt.microstructure.mk_ofi_quotes[::];
    cfg:enlist[`window]!enlist 3;
    want:.qf.mkt.rolling_ofi[.qf.mkt.ofi[q;`EURUSD];3];
    .qunit.assertTrue[all null 2#want;"the batch warm-up is null"];
    one:.qf.mkt.stream_update[.qf.mkt.stream_init[`rolling_ofi;cfg];enlist[`quotes]!enlist q;cfg];
    .qunit.assertEquals[one[`quotes]`rolling_ofi;want;"the stream agrees with the batch"];
    a:.qf.mkt.stream_update[.qf.mkt.stream_init[`rolling_ofi;cfg];enlist[`quotes]!enlist 1#q;cfg];
    b:.qf.mkt.stream_update[a`state;enlist[`quotes]!enlist 1_q;cfg];
    .qunit.assertEquals[(a[`quotes]`rolling_ofi),b[`quotes]`rolling_ofi;want;"and so does a stream fed one row, then the rest"]};

/ #3401 MKTDATA3-8: a negative or null level read nulls and a fraction threw a
/ bare 'type.
.qt.qf.mkt.microstructure.test_book_pressure_at_level_refuses_a_level_that_is_not_a_whole_number_by_name:{[t]
    f:{[l] .qf.mkt.book_pressure_at_level[enlist 100 50;enlist 40 60;l]};
    {[f;l] .qunit.assertThrows[f;l;"book_pressure_at_level: level must be a whole number of at least 0*";"level ",.Q.s1 l]}[f] each (-1;0N;1.5);
    .qt.support.assertApprox[f 1;enlist -0.0909090909;1e-9;"level 1 still reads"]};

/ One whole-number rule (#3430): .qf.util.param_whole took 3f as 3 while require_levels, require_window, vpin and a
/ stream's window refused it, so the same parameter was accepted through one door and refused through the other. They
/ all ask .qf.util.is_whole now: an integral float is the whole number, a fraction or an infinity is refused by name.
.qt.qf.mkt.microstructure.test_an_integral_float_is_the_whole_number_through_every_check:{[t]
    bs:enlist 100 50 20f; as:enlist 40 60 10f;
    / (170 - 110) % (170 + 110), by hand
    .qt.support.assertApprox[.qf.mkt.order_book_imbalance[bs;as;3f];enlist 60%280;1e-12;"3f levels is 3 levels"];
    .qunit.assertEquals[.qf.mkt.order_book_imbalance[bs;as;3f];.qf.mkt.order_book_imbalance[bs;as;3];"the same answer as the long"];
    .qunit.assertEquals[.qf.mkt.rolling_ofi[1 2 3f;2f];0n 3 5f;"a 2f window is 2 rows: 1+2, 2+3"];
    .qunit.assertEquals[.qf.mkt.book_pressure_at_level[enlist 100 50;enlist 40 60;1f];.qf.mkt.book_pressure_at_level[enlist 100 50;enlist 40 60;1];"level 1f is level 1"];
    .qunit.assertEquals[.qf.mkt.vwmp_skew[enlist 1.1000 1.0998;enlist 100 100;enlist 1.1002 1.1004;enlist 100 100;2f];enlist 0f;"vwmp_skew takes 2f"];
    .qunit.assertEquals[(.qf.mkt.stream_config enlist[`window]!enlist 5f)`window;5;"a stream's 5f window is 5, a long"]};

.qt.qf.mkt.microstructure.test_a_fraction_or_an_infinity_is_still_refused_by_name:{[t]
    bs:enlist 100 50 20f; as:enlist 40 60 10f;
    {[bs;as;n] .qunit.assertThrows[{[bs;as;n] .qf.mkt.order_book_imbalance[bs;as;n]}[bs;as];n;"order_book_imbalance: n_levels must be a positive integer*";"n_levels ",.Q.s1 n]}[bs;as] each (2.5;0f;0W;0w);
    {[w] .qunit.assertThrows[{[w] .qf.mkt.rolling_ofi[1 2 3f;w]};w;"rolling_ofi: window must be a positive integer*";"window ",.Q.s1 w]} each (1.5;0W);
    .qunit.assertThrows[{[w] .qf.mkt.stream_config enlist[`window]!enlist w};2.5;"stream: window must be a positive integer*";"a stream's fractional window"]};

.qt.qf.mkt.microstructure.test_order_book_imbalance_of_no_rows_is_an_empty_float_vector:{[t]
    .qunit.assertEquals[.qf.mkt.order_book_imbalance[();();2];`float$();"no rows is no imbalance, not a type error"];
    .qunit.assertEquals[.qf.mkt.sum_levels[();2];`float$();"and no size summed"]};


.qt.qf.mkt.microstructure.test_book_convexity_takes_long_and_real_ladders_like_float_ones:{[t]
    f:.qf.mkt.book_convexity[enlist 62000 61999 61997f;`bid];
    .qunit.assertEquals[.qf.mkt.book_convexity[enlist 62000 61999 61997;`bid];f;"a long ladder (#3519)"];
    .qunit.assertEquals[.qf.mkt.book_convexity[(62000 61999 61997f;62000 61999 61997);`bid];2#f;"a column mixing float and long rows"];
    .qunit.assertEquals[count .qf.mkt.book_convexity[enlist 1.1 1.0998 1.0995e;`bid];1;"a real ladder"]};

/ Q6: the trades table's columns followed the tape's order when it had rows, the documented order when empty.
.qt.qf.mkt.microstructure.test_stream_trades_columns_are_in_the_documented_order:{[t]
    tape:([] size:enlist 5f; side:enlist 1; action:enlist `trade; sym:enlist `A; time:enlist 2026.09.17D10:00:00);
    r:.qf.mkt.stream_update[.qf.mkt.stream_init[`signed_trade_flow;::];(enlist `tape)!enlist tape;::];
    .qunit.assertEquals[cols r`trades;`row`sym`time`signed_flow`cum_flow;"the same columns whether or not the batch had trades"]};

.qt.qf.mkt.microstructure.test_best_across_venues_ignores_a_non_positive_side_like_a_null_one:{[t]
    tg:([] sym:enlist `BTC; time:enlist 2026.09.17D10:00:01);
    tob:([] time:2#2026.09.17D10:00:00; sym:2#`BTC; venue:`a`b; bid:62000 -1f; ask:62010 0f);
    r:.qf.mkt.best_across_venues[tob;tg;0Nn];
    .qunit.assertEquals[(first r`bid;first r`ask);62000 62010f;"a 0 ask and a -1 bid on the other venue are no price"];
    e:.qf.mkt.best_across_venues[([] time:enlist 2026.09.17D10:00:00; sym:enlist `BTC; venue:enlist `a; bid:enlist -1f; ask:enlist 0f);tg;0Nn];
    .qunit.assertTrue[(null first e`bid) and (null first e`ask) and null first e`mid;"a lone empty book prices nothing"]};

/ --- r3b: int ladders and keyed inputs -----------------------------------

.qt.qf.mkt.microstructure.test_book_slope_sums_an_int_ladder_without_overflow:{[t]
    p:enlist 1.1 1.0 0.9;
    .qunit.assertEquals[.qf.mkt.book_slope[p;enlist 3#1500000000i];.qf.mkt.book_slope[p;enlist 3#1500000000f];"int ladder = float ladder"]};

.qt.qf.mkt.microstructure.test_keyed_depth_quotes_read_as_their_rows:{[t]
    n:4;
    q:([] time:2026.01.05D10:00:00.000000000+0D00:00:01*til n; sym:`EURUSD; bid_prices:n#enlist 1.1 1.09; bid_sizes:n#enlist 1e6 1e6; ask_prices:n#enlist 1.11 1.12; ask_sizes:n#enlist 1e6 1e6; qid:til n);
    k:`qid xkey q;
    .qunit.assertEquals[.qf.mkt.ofi[k;`EURUSD];.qf.mkt.ofi[q;`EURUSD];"quotes_for_sym"];
    .qunit.assertEquals[.qf.mkt.cross_book_at[k;`EURUSD;2026.01.05D11:00:00.000000000;enlist 1e6;enlist `mid];.qf.mkt.cross_book_at[q;`EURUSD;2026.01.05D11:00:00.000000000;enlist 1e6;enlist `mid];"cross_book_at"];
    s0:.qf.mkt.stream_init[`ofi;::];
    f:{[s;x] (.qf.mkt.stream_update[s;enlist[`quotes]!enlist x;::])`quotes};
    .qunit.assertEquals[f[s0;k];f[s0;q];"stream_update"]};

.qt.qf.mkt.microstructure.test_best_across_venues_reads_a_keyed_tob:{[t]
    tob:([] time:2#2026.09.17D10:00:00.000000000; sym:2#`BTC; venue:`a`b; bid:62000 62004f; ask:62010 62008f);
    tg:([] sym:enlist `BTC; time:enlist 2026.09.17D10:00:01.000000000);
    .qunit.assertEquals[.qf.mkt.best_across_venues[`sym`venue`time xkey tob;tg;0D00:00:05];.qf.mkt.best_across_venues[tob;tg;0D00:00:05];"keyed tob"]};

.qt.qf.mkt.microstructure.test_best_across_venues_reads_keyed_targets_as_their_rows:{[t]
    tob:([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:00.000000000; sym:2#`BTC; venue:`a`b; bid:62000 62004f; ask:62010 62008f);
    tg:([] sym:enlist `BTC; time:enlist 2026.09.17D10:00:01.000000000);
    .qunit.assertEquals[.qf.mkt.best_across_venues[tob;`sym xkey tg;0D00:00:05];.qf.mkt.best_across_venues[tob;tg;0D00:00:05];"keyed targets"]};

/ A parameter's name used as a column name must not capture the parameter inside qSQL (#3200).
.qt.qf.mkt.microstructure.test_columns_named_like_parameters_shadow_nothing:{[t]
    t0:2026.09.17D10:00:00.000000000;
    tt:([] time:t0+til 3; sym:3#`A; action:3#`trade; side:1 -1 1; size:1 2 3f);
    .qunit.assertEquals[.qf.mkt.odd_lot_imbalance[update threshold:0f from tt;2.5];.qf.mkt.odd_lot_imbalance[tt;2.5];"a threshold column"];
    bq:([] time:t0+0D00:00:01*til 4; sym:`A`A`B`B; bid_prices:4#enlist 1 2f; bid_sizes:4#enlist 1 1f; ask_prices:4#enlist 3 4f; ask_sizes:4#enlist 1 1f);
    cfg:enlist[`window]!enlist 2;
    st:.qf.mkt.stream_init[`ofi`signed_trade_flow;cfg];
    tp:0#tt;
    base:(.qf.mkt.stream_update[st;`quotes`tape!(bq;tp);cfg])`quotes;
    shadowed:(.qf.mkt.stream_update[st;`quotes`tape!(update s:`B from bq;tp);cfg])`quotes;
    .qunit.assertEquals[shadowed;base;"a column named s shadows no sym"];
    tob:([] time:2#t0; sym:2#`X; venue:`a`b; bid:1 2f; ask:3 4f);
    tg:([] sym:enlist `X; time:enlist t0+1000000000);
    .qunit.assertEquals[.qf.mkt.best_across_venues[update v:`b from tob;tg;0D00:00:05];.qf.mkt.best_across_venues[tob;tg;0D00:00:05];"a column named v shadows no venue"]};

.qt.qf.mkt.microstructure.test_newer_venue_tops_matches_an_enumerated_batch_to_plain_held_keys:{[t]
    / an enumerated sym never matched a plain held key on KDB-X, so a stale book was let through
    `.qt.qf.mkt.microstructure.dom set `A`B`a`b;
    held:2!([] sym:enlist `A; venue:enlist `a; time:enlist 2026.09.17D10:00:01.000000000; bid:enlist 100f; ask:enlist 101f);
    tops:([] sym:`.qt.qf.mkt.microstructure.dom$`A`A`B; venue:`.qt.qf.mkt.microstructure.dom$`a`b`a; time:3#2026.09.17D10:00:00.000000000; bid:1 2 3f; ask:2 3 4f);
    en:{[x] update sym:`.qt.qf.mkt.microstructure.dom$sym, venue:`.qt.qf.mkt.microstructure.dom$venue from x};
    want:{[held;tops] `symbol$.qf.mkt.plain_syms (.qf.mkt.newer_venue_tops[held;tops])`venue};
    pt:update sym:`symbol$.qf.mkt.plain_syms sym, venue:`symbol$.qf.mkt.plain_syms venue from tops;
    eh:2!en 0!held;
    .qunit.assertEquals[want[held;pt];`b`a;"plain held, plain batch: the stale A/a book is dropped, the others kept"];
    .qunit.assertEquals[want[held;tops];`b`a;"plain held, enum batch"];
    .qunit.assertEquals[want[eh;pt];`b`a;"enum held, plain batch"];
    .qunit.assertEquals[want[eh;tops];`b`a;"enum held, enum batch"]};

.qt.qf.mkt.microstructure.test_odd_lot_imbalance_reads_a_keyed_tape_and_ignores_a_threshold_column:{[t]
    tt:([] time:2026.09.17D10:00:00.000000000+til 3; sym:3#`A; action:3#`trade; side:1 -1 1; size:1 2 3f);
    .qunit.assertEquals[.qf.mkt.odd_lot_imbalance[`time xkey tt;2.5];.qf.mkt.odd_lot_imbalance[tt;2.5];"a keyed tape reads as its rows"];
    .qunit.assertEquals[.qf.mkt.odd_lot_imbalance[`time xkey update threshold:0f from tt;2.5];.qf.mkt.odd_lot_imbalance[tt;2.5];"keyed with a threshold column"]};

.qt.qf.mkt.microstructure.test_quotes_for_sym_ignores_a_target_sym_column:{[t]
    q:([] time:2026.09.17D10:00:00.000000000+til 4; sym:`A`B`A`B; bid_prices:4#enlist 1 2f; bid_sizes:4#enlist 1 1f; ask_prices:4#enlist 3 4f; ask_sizes:4#enlist 1 1f);
    .qunit.assertEquals[(.qf.mkt.quotes_for_sym[`t;update target_sym:`B from q;`A])`time;2026.09.17D10:00:00.000000000 2026.09.17D10:00:00.000000002;"the parameter, not the column, picks the sym"]};

/ A constant flow has no autocorrelation: cor of identical floats read 1 (KDB-X on 10#0.3, PeachQ on 10#0.1).
.qt.qf.mkt.microstructure.test_ofi_autocorrelation_of_a_constant_flow_is_null:{[t]
    .qunit.assertTrue[all null .qf.mkt.ofi_autocorrelation[10#0.3;8];"0.3"];
    .qunit.assertTrue[all null .qf.mkt.ofi_autocorrelation[10#0.1;8];"0.1"];
    .qt.support.assertApprox[.qf.mkt.ofi_autocorrelation[1e6+1 -1 2 0 -3 4f;4] 5;cor[2 0 -3f;0 -3 4f];1e-6;"a flow on a large level still has one"]};

/ hunt 1224 #11: an empty level's size is 0 in old backfilled partitions and null in new ones and live rows (eq_orderbook's
/ contract); the readers give one answer for 0, null and (where the reader allows one) a missing level.
.qt.qf.mkt.microstructure.test_an_undefined_level_weighs_the_same_as_0_or_null:{[t]
    z:enlist 100 50 0 0 0f; n:enlist 100 50 0n 0n 0n; ask:enlist 40 60 10 5 5f;
    .qunit.assertEquals[.qf.mkt.order_book_imbalance[n;ask;4];.qf.mkt.order_book_imbalance[z;ask;4];"imbalance: null tail = 0 tail"];
    .qunit.assertEquals[.qf.mkt.order_book_imbalance[n;ask;4];.qf.mkt.order_book_imbalance[enlist 100 50f;ask;4];"and a missing tail"];
    .qunit.assertEquals[.qf.mkt.book_pressure_at_level[n;enlist 40 0 0 0 0f;3];.qf.mkt.book_pressure_at_level[z;enlist 40 0 0 0 0f;3];"pressure: an undefined level on both sides is 0"];
    .qunit.assertEquals[.qf.mkt.book_pressure_at_level[n;ask;3];.qf.mkt.book_pressure_at_level[z;ask;3];"pressure: null tail = 0 tail"];
    .qunit.assertEquals[.qf.mkt.depth_ratio[enlist 100 20 20 0n 0n;ask];.qf.mkt.depth_ratio[enlist 100 20 20 0 0f;ask];"depth ratio: null tail = 0 tail"];
    w:{[bs] ([] time:2026.09.17D10:00:00+1000000000*til 4; bid_sizes:4#enlist bs; ask_sizes:(enlist 1f;enlist 3f;enlist 1f;enlist 3f))};
    v:{[w] .qf.mkt.vol_imbalance_vol[w;enlist[`levels]!enlist 3]};
    .qunit.assertEquals[v w 3 1 0n 0n;v w 3 1 0 0f;"imbalance vol: null tail = 0 tail"];
    .qunit.assertTrue[null first .qf.mkt.order_book_imbalance[enlist 100 0n 50f;ask;3];"a null with a size behind it is still bad data"];
    .qunit.assertTrue[null first .qf.mkt.order_book_imbalance[enlist enlist 0n;enlist enlist 1f;1];"and a null level 0 is a side with no book"]};
