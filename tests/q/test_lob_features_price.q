/ test_lob_features_price.q - the spread, price, shape and impact features of
/ src/market_data/lob_features_price.q (#3125). Every value is worked by hand above its assertion, on the demo
/ window test_lob_features.q describes: over 10:00:00-10:00:10 its books B0-B3 are in force 3, 3, 2 and 2
/ seconds, B2 is one-sided (no ask) and B3 locked at 99.96. A one-sided book's time drops out of a twa whose
/ value needs both sides, so such a twa divides by 8, not 10.

/ A feature on the demo window of one ladder kind, with params over the demo span.
.qt.qf.mkt.lob_features_price.v:{[name;kind;extra]
    .qf.mkt.lob_measure[name;.qf.demo.lob_window kind;.qf.demo.lob_span,extra]}

.qt.qf.mkt.lob_features_price.near:{[actual;expected;msg] .qt.support.assertApprox[actual;expected;1e-9*1|abs expected;msg]}

.qt.qf.mkt.lob_features_price.test_spread_bps__time_weights_the_touch_spread:{[t]
    v:.qt.qf.mkt.lob_features_price.v[`spread_bps;`additive];
    / 1e4*(a0-b0)/mid: B0 0.02/100 = 2, B1 0.04/100 = 4, B2 one-sided, B3 locked 0: twa (2*3+4*3+0*2)/8
    .qt.qf.mkt.lob_features_price.near[v ()!();2.25;"the twa"];
    .qt.qf.mkt.lob_features_price.near[v enlist[`agg]!enlist `mean;2f;"(2+4+0)/3, each book once"];
    .qt.qf.mkt.lob_features_price.near[v enlist[`agg]!enlist `max;4f;"the widest"];
    .qunit.assertEquals[v enlist[`agg]!enlist `last;0f;"the locked book in force at the end"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_price.v[`spread_bps;`additive];enlist[`agg]!enlist `median;"lob_spread_bps: param agg must be one of twa, last, mean, min, max, p95";"an unknown agg"]};

.qt.qf.mkt.lob_features_price.test_sweep_spread_bps__blends_additive_levels_and_takes_the_covering_full_amount_level:{[t]
    v:.qt.qf.mkt.lob_features_price.v[`sweep_spread_bps];
    / additive, 2m: B0 ask (100.01+100.02)/2, bid (99.99+99.98)/2: 0.03 -> 3 bps; B1 ask (100.02+100.04)/2, bid 99.98: 5;
    / B3 ask 99.96, bid (99.96+99.95)/2: 1e4*0.005/99.96
    .qt.qf.mkt.lob_features_price.near[v[`additive;enlist[`size]!enlist 2e6];((3*3f)+(3*5f)+2*1e4*0.005%99.96)%8;"additive"];
    / full amount, 2m: B0 ask 100.02 (the 2m level), bid 99.98: 4; B1 ask 100.04, bid 99.98: 6; B3 no bid level holds 2m: null
    .qt.qf.mkt.lob_features_price.near[v[`full_amount;enlist[`size]!enlist 2e6];((3*4f)+3*6f)%6;"full amount"];
    / 1m fills at the touch everywhere: the quoted spread
    .qt.qf.mkt.lob_features_price.near[v[`additive;()!()];2.25;"1m is the touch"];
    .qunit.assertThrows[v[`additive];enlist[`size]!enlist 0;"lob_sweep_spread_bps: param size must be a positive number (a null is refused)";"a zero size"];
    .qunit.assertThrows[v[`additive];enlist[`size]!enlist 0w;"lob_sweep_spread_bps: param size must be finite";"an infinite size"]};

.qt.qf.mkt.lob_features_price.test_sweep_cost_bps__is_the_one_way_cost_from_the_mid:{[t]
    v:.qt.qf.mkt.lob_features_price.v[`sweep_cost_bps];
    / buy 2m, additive: B0 100.015 vs 100: 1.5; B1 100.03: 3; B3 99.96 vs 99.96: 0
    .qt.qf.mkt.lob_features_price.near[v[`additive;enlist[`size]!enlist 2e6];((3*1.5)+(3*3f)+2*0f)%8;"buy"];
    / sell 2m: B0 100-99.985: 1.5; B1 100-99.98: 2; B3 99.96-99.955
    .qt.qf.mkt.lob_features_price.near[v[`additive;`size`direction!(2e6;`sell)];((3*1.5)+(3*2f)+2*1e4*0.005%99.96)%8;"sell"];
    / buy 2m, full amount: B0 100.02: 2; B1 100.04: 4; B3 99.96: 0
    .qt.qf.mkt.lob_features_price.near[v[`full_amount;enlist[`size]!enlist 2e6];((3*2f)+3*4f)%8;"buy, full amount"];
    .qunit.assertThrows[v[`additive];enlist[`direction]!enlist `up;"lob_sweep_cost_bps: param direction must be one of buy, sell";"an unknown direction"]};

.qt.qf.mkt.lob_features_price.test_microprice_offset_bps__leans_to_the_larger_queue:{[t]
    / B0 sizes 1m:1m and B3 equal prices: 0; B1 bid 99.98 x2m, ask 100.02 x1m: (1*99.98+2*100.02)/3 = 100.0066667, 0.6666667 bps
    .qt.qf.mkt.lob_features_price.near[.qt.qf.mkt.lob_features_price.v[`microprice_offset_bps;`additive;()!()];(3*1e4*((300.02%3)-100)%100)%8;"twa (0 + 3*0.667 + 0)/8"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_price.v[`microprice_offset_bps;`additive];enlist[`size]!enlist 1e6;"lob_microprice_offset_bps: unknown option(s) size - known: *";"a param it does not take"]};

.qt.qf.mkt.lob_features_price.test_mid_last__is_the_mid_in_force_at_the_end:{[t]
    .qt.qf.mkt.lob_features_price.near[.qt.qf.mkt.lob_features_price.v[`mid_last;`additive;()!()];99.96;"B3's mid"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_price.v[`mid_last;`additive];enlist[`agg]!enlist `twa;"lob_mid_last: param agg must be one of last";"only last"]};

.qt.qf.mkt.lob_features_price.test_mid_return_bps__is_the_log_move_between_the_books_at_start_and_end:{[t]
    / B0's mid 100 at start, B3's 99.96 at end
    .qt.qf.mkt.lob_features_price.near[.qt.qf.mkt.lob_features_price.v[`mid_return_bps;`additive;()!()];1e4*log 0.9996;"1e4 ln(99.96/100)"];
    / a window starting before the first book has no mid at its start
    .qunit.assertTrue[null .qt.qf.mkt.lob_features_price.v[`mid_return_bps;`additive;enlist[`start]!enlist 2026.09.17D09:59:00];"no opening book"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_price.v[`mid_return_bps;`additive];enlist[`end]!enlist 2026.09.17D09:00:00;"lob_mid_return_bps: param end must not be before start";"bounds the wrong way round"]};

.qt.qf.mkt.lob_features_price.test_slope_bps__is_the_price_per_unit_of_depth_with_full_amount_sizes_made_marginal:{[t]
    v:.qt.qf.mkt.lob_features_price.v[`slope_bps];
    / bid, additive: B0 (99.99-99.97)/6m, B1 (99.98-99.97)/4m, B2 one level: null, B3 (99.96-99.95)/2m; each 1e4*|.|/mid
    want:((3*1e4*(0.02%6e6)%100)+(3*1e4*(0.01%4e6)%100)+2*1e4*(0.01%2e6)%99.96)%8;
    .qt.support.assertApprox[v[`additive;()!()];want;1e-15;"bid, additive"];
    / ask, additive: B0 (100.03-100.01)/6m, B1 (100.04-100.02)/5m, B3 (99.97-99.96)/4m
    want:((3*1e4*(0.02%6e6)%100)+(3*1e4*(0.02%5e6)%100)+2*1e4*(0.01%4e6)%99.96)%8;
    .qt.support.assertApprox[v[`additive;enlist[`book_side]!enlist `ask];want;1e-15;"ask, additive"];
    / bid, full amount: B0 sizes 1 2 3m add 1m each: 0.02/3m; B1 2 2m and B3 1 1m: the second level adds nothing, one level: null
    .qt.support.assertApprox[v[`full_amount;()!()];1e4*(0.02%3e6)%100;1e-15;"full amount: B0 only"];
    / two levels: B0 (99.99-99.98)/3m
    .qt.support.assertApprox[v[`additive;enlist[`levels]!enlist 2];((3*1e4*(0.01%3e6)%100)+(3*1e4*(0.01%4e6)%100)+2*1e4*(0.01%2e6)%99.96)%8;1e-15;"truncated to two levels"];
    .qunit.assertThrows[v[`additive];enlist[`levels]!enlist 1;"lob_slope_bps: param levels must be a whole number, at least 2";"one level has no slope"];
    .qunit.assertThrows[v[`additive];enlist[`book_side]!enlist `both;"lob_slope_bps: param book_side must be one of bid, ask";"one side at a time"]};

.qt.qf.mkt.lob_features_price.test_slope_asymmetry__is_the_log_ratio_of_the_bid_and_ask_slopes:{[t]
    / B0 equal slopes: 0; B1 bid 0.01/4m against ask 0.02/5m: ln 0.625; B3 bid 0.01/2m against ask 0.01/4m: ln 2
    .qt.qf.mkt.lob_features_price.near[.qt.qf.mkt.lob_features_price.v[`slope_asymmetry;`additive;()!()];((3*0f)+(3*log 0.625)+2*log 2)%8;"additive"];
    / full amount: only B0 has a slope on both sides, and they are equal
    .qt.qf.mkt.lob_features_price.near[.qt.qf.mkt.lob_features_price.v[`slope_asymmetry;`full_amount;()!()];0f;"full amount"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_price.v[`slope_asymmetry;`additive];enlist[`levels]!enlist 2.5;"lob_slope_asymmetry: param levels must be a whole number, at least 2";"a fractional level count"]};

.qt.qf.mkt.lob_features_price.test_book_lambda__is_the_cost_from_the_touch_per_unit_of_size:{[t]
    v:.qt.qf.mkt.lob_features_price.v[`book_lambda];
    / buy 2m: B0 (100.015-100.01)/100.01, B1 (100.03-100.02)/100.02, B2 no ask: null, B3 99.96 at the touch: 0; each 1e4*./2m
    want:((3*(1e4*0.005%100.01)%2e6)+(3*(1e4*0.01%100.02)%2e6)+2*0f)%8;
    .qt.support.assertApprox[v[`additive;enlist[`size]!enlist 2e6];want;1e-15;"buy"];
    / sell 2m: B0 (99.99-99.985)/99.99, B1 0, B2 one 1m level: null, B3 (99.96-99.955)/99.96
    want:((3*(1e4*0.005%99.99)%2e6)+(3*0f)+2*(1e4*0.005%99.96)%2e6)%8;
    .qt.support.assertApprox[v[`additive;`size`direction!(2e6;`sell)];want;1e-15;"sell"];
    .qunit.assertThrows[v[`additive];enlist[`size]!enlist -1;"lob_book_lambda: param size must be a positive number (a null is refused)";"a negative size"]};

.qt.qf.mkt.lob_features_price.test_impact_convexity__compares_the_cost_of_two_sizes:{[t]
    v:.qt.qf.mkt.lob_features_price.v[`impact_convexity];
    / buy 2m and 4m from the touch: B0 0.005 then 1m at 100.01, 2m at 100.02, 1m at 100.03 = 100.02, 0.01: (0.01/0.005)/2 = 1;
    / B1 0.01 then 1m at 100.02 and 3m at 100.04 = 100.035, 0.015: 1.5/2 = 0.75 (both over a0 = 100.02); B3 2m costs nothing: null
    .qt.qf.mkt.lob_features_price.near[v[`additive;`size1`size2!2e6 4e6];((3*1f)+3*0.75)%6;"additive"];
    / the defaults: 1m fills at the touch everywhere, a zero cost to compare against
    .qunit.assertTrue[null v[`additive;()!()];"1m costs nothing from the touch"];
    .qunit.assertThrows[v[`additive];`size1`size2!4e6 2e6;"lob_impact_convexity: param size2 must be larger than size1";"sizes the wrong way round"]};

.qt.qf.mkt.lob_features_price.test_a_sweep_that_stays_on_the_touch_costs_nothing_not_a_float_residue:{[t]
    / 1e6 of a 2e6 touch level at 0.0089991: (1e6*p)%1e6 is an ulp off p, a cost of 1.9e-12 bps that made the convexity 1.15e11
    mk:{[ap;az] .qf.mkt.lob_book[([] t:2026.01.01D00:00:00 2026.01.01D00:00:10; bid_prices:2#enlist enlist 0.0089982; bid_sizes:2#enlist enlist 5e6;
        ask_prices:2#enlist ap; ask_sizes:2#enlist az; ladder:`additive`additive);`t;0Np;0Np]};
    w:mk[0.0089991 0.0090009;2e6 2e6];
    p:`size1`size2`direction!(1e6;3e6;`buy);
    .qunit.assertTrue[null .qf.mkt.lob_impact_convexity[w;p];"size1 fills at the touch, so there is no cost to compare against"];
    .qunit.assertEquals[.qf.mkt.lob_cost_from_touch[w;`buy;1e6];0 0f;"and its cost is exactly zero"];
    .qunit.assertTrue[0f<first .qf.mkt.lob_cost_from_touch[w;`buy;3e6];"a sweep past the touch still costs"]};

.qt.qf.mkt.lob_features_price.test_a_crossed_book_is_left_out_of_the_spread:{[t]
    / #3340: four 1 s books, three at 1.1000/1.1002 and one crossed at 1.1004/1.1002. The crossed book's -1.8 bps was
    / weighed in (twa 0.909, min -1.818); null on it, the spread is the valid books' 1e4*0.0002/1.1001, as vol_quoted_spread.
    tm:2026.09.17D10:00:00+1000000000*til 4;
    x:([] t:tm; bid_prices:enlist each 1.1000 1.1000 1.1004 1.1000; bid_sizes:4#enlist enlist 1e6;
        ask_prices:4#enlist enlist 1.1002; ask_sizes:4#enlist enlist 1e6; ladder:4#`additive);
    span:`start`end!(tm 0;2026.09.17D10:00:04);
    w:.qf.mkt.lob_book[x;`t;span`start;span`end];
    s:1e4*0.0002%1.1001;
    .qt.qf.mkt.lob_features_price.near[.qf.mkt.lob_spread_bps[w;span];s;"twa"];
    .qt.qf.mkt.lob_features_price.near[.qf.mkt.lob_spread_bps[w;span,enlist[`agg]!enlist `min];s;"min"];
    .qt.qf.mkt.lob_features_price.near[.qf.mkt.vol_quoted_spread[.qf.mkt.vol_book[x;`t];::];s;"vol_quoted_spread agrees"];
    / the sweep's spread: 1m at the touch on each side is the touch spread, the crossed book's null too
    .qt.qf.mkt.lob_features_price.near[.qf.mkt.lob_sweep_spread_bps[w;span,`size`agg!(1e6;`min)];s;"sweep min"]};

/ #3538 QL2-2: the opening book was taken whatever its age; a day-old book with a 5s max_age gave -4.0008 bps.
.qt.qf.mkt.lob_features_price.test_mid_return_bps__refuses_a_stale_opening_book:{[t]
    w:.qf.demo.lob_window`additive;
    stale:update time:2026.09.16D10:00:00.000000000 from w where i=0;
    .qunit.assertTrue[null .qf.mkt.lob_measure[`mid_return_bps;stale;.qf.demo.lob_span];"a book from the previous day is no start mid"];
    .qt.qf.mkt.lob_features_price.near[.qf.mkt.lob_measure[`mid_return_bps;w;.qf.demo.lob_span];1e4*log 0.9996;"a fresh opening book still gives 1e4 ln(99.96/100)"]};

/ The closing book is held to the same freshness as the opening one: a book 59 minutes old at end gives no direction.
.qt.qf.mkt.lob_features_price.test_mid_return_bps__refuses_a_stale_closing_book:{[t]
    s:2026.09.17D10:00:00.000000000;
    x:([] t:s+0D00:00:01*0 1; bid_prices:(enlist 1.0999;enlist 1.1999); bid_sizes:(enlist 1e6;enlist 1e6); ask_prices:(enlist 1.1001;enlist 1.2001); ask_sizes:(enlist 1e6;enlist 1e6); ladder:`additive`additive);
    p:`start`end!(s;s+0D01);
    .qunit.assertTrue[null .qf.mkt.lob_mid_return_bps[.qf.mkt.lob_book[x;`t;p`start;p`end];p];"the end book is 59 minutes old"]};

/ A book arriving exactly at end is the one in force there: agg last reads it, though it has no duration yet.
.qt.qf.mkt.lob_features_price.test_agg_last_reads_a_book_arriving_exactly_at_end:{[t]
    s:2026.09.17D10:00:00.000000000;
    x:([] t:s+0D00:00:01*0 1 2; bid_prices:(enlist 99.99;enlist 100.09;enlist 100.19); bid_sizes:3#enlist enlist 1e6; ask_prices:(enlist 100.01;enlist 100.11;enlist 100.21); ask_sizes:3#enlist enlist 1e6; ladder:3#`additive);
    p:`start`end!(s;s+0D00:00:02);
    .qt.qf.mkt.lob_features_price.near[.qf.mkt.lob_mid_last[.qf.mkt.lob_book[x;`t;p`start;p`end];p];100.2;"the book at end"];
    .qt.qf.mkt.lob_features_price.near[.qf.mkt.lob_spread_bps[.qf.mkt.lob_book[x;`t;p`start;p`end];p,enlist[`agg]!enlist `last];1e4*0.02%100.2;"spread, agg last"]};

/ A crossed book is left out of the one-way sweep cost, as spread_bps leaves it out (#3340): it was -5 bps and averaged in.
.qt.qf.mkt.lob_features_price.test_sweep_cost_bps__leaves_a_crossed_book_out:{[t]
    s:2026.09.17D10:00:00.000000000;
    x:([] t:s+0D00:00:01*0 1; bid_prices:(enlist 99.99;enlist 100.05); bid_sizes:2#enlist enlist 1e6; ask_prices:(enlist 100.01;enlist 99.95); ask_sizes:2#enlist enlist 1e6; ladder:`additive`additive);
    p:`start`end!(s;s+0D00:00:02);
    w:.qf.mkt.lob_book[x;`t;p`start;p`end];
    .qunit.assertTrue[null (.qf.mkt.lob_series[`sweep_cost_bps;w;p]) 1;"null for the crossed book"];
    .qt.qf.mkt.lob_features_price.near[.qf.mkt.lob_sweep_cost_bps[w;p];1f;"the window is the good book's"]};
