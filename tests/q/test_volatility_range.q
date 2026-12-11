// test_volatility_range.q - tests for src/market_data/volatility_range.q, measures 15-20 of #3064. Values are worked by
// hand in the comment above each; the shared fixtures are in test_volatility.q.

/ One bar: O 100, H 101, L 99, C 100.5. The logs: ln(H/L) = 0.0200006667, ln(C/O) = 0.0049875415,
/ ln(H/O) = 0.0099503309, ln(H/C) = 0.0049627893, ln(L/O) = -0.0100503359, ln(L/C) = -0.0150131274 (L/C = 99/100.5).
.qt.qf.mkt.volatility_range.one_bar:{[]
    ([] bar_start:enlist 2026.09.17D10:00:00.000000000;open:enlist 100f;high:enlist 101f;low:enlist 99f;close:enlist 100.5)}

/ Three bars: (100 101 99 100.5), (100.5 102 100 101), (101.5 102.5 100.8 102).
.qt.qf.mkt.volatility_range.three_bars:{[]
    ([] bar_start:2026.09.17D10:00:00.000000000+60000000000*0 1 2;open:100 100.5 101.5;high:101 102 102.5;low:99 100 100.8;close:100.5 101 102f)}

.qt.qf.mkt.volatility_range.test_parkinson_is_the_root_of_the_squared_log_range_over_four_ln_two:{[t]
    / ln(101/99)^2 = 4.000267e-4; / (4 ln 2 = 2.7725887) = 1.442803e-4; sqrt = 0.0120116245
    .qt.support.assertApprox[enlist .qf.mkt.vol_parkinson[.qt.qf.mkt.volatility_range.one_bar[];::];enlist 0.012011624486;1e-11;"one bar"];
    / the window variance is the sum over the bars: two identical bars double the variance
    two:raze 2#enlist .qt.qf.mkt.volatility_range.one_bar[];
    .qt.support.assertApprox[enlist .qf.mkt.vol_parkinson[two;::];enlist (sqrt 2f)*0.012011624486;1e-11;"two bars: sqrt 2 times"];
    flat:([] bar_start:enlist 2026.09.17D10:00:00.000000000;open:enlist 100f;high:enlist 100f;low:enlist 100f;close:enlist 100f);
    .qunit.assertEquals[.qf.mkt.vol_parkinson[flat;::];0f;"a flat bar has no range"]};

.qt.qf.mkt.volatility_range.test_garman_klass_adds_the_open_to_close_move:{[t]
    / 0.5 * 0.0200006667^2 = 2.000133e-4; (2 ln 2 - 1) = 0.3862944; * 0.0049875415^2 (2.48756e-5) = 9.60925e-6; difference 1.904041e-4; sqrt 0.0137986971
    .qt.support.assertApprox[enlist .qf.mkt.vol_garman_klass[.qt.qf.mkt.volatility_range.one_bar[];::];enlist 0.013798697106;1e-10;"one bar"];
    flat:([] bar_start:enlist 2026.09.17D10:00:00.000000000;open:enlist 100f;high:enlist 100f;low:enlist 100f;close:enlist 100f);
    .qunit.assertEquals[.qf.mkt.vol_garman_klass[flat;::];0f;"flat"]};

.qt.qf.mkt.volatility_range.test_rogers_satchell_is_drift_free_and_zero_for_a_flat_bar:{[t]
    / ln(H/C) ln(H/O) = 0.0049627893 * 0.0099503309 = 4.938e-5; ln(L/C) ln(L/O) = (-0.0150131274)(-0.0100503359) = 1.50887e-4;
    / sum 2.00268e-4; sqrt = 0.0141524... (see the constant: 0.014160406560)
    .qt.support.assertApprox[enlist .qf.mkt.vol_rogers_satchell[.qt.qf.mkt.volatility_range.one_bar[];::];enlist 0.014160406560;1e-9;"one bar"];
    flat:([] bar_start:enlist 2026.09.17D10:00:00.000000000;open:enlist 100f;high:enlist 100f;low:enlist 100f;close:enlist 100f);
    .qunit.assertEquals[.qf.mkt.vol_rogers_satchell[flat;::];0f;"flat"];
    / a bar that closes at its high and opened at its low still has a range-free diffusion share: O=L, C=H gives ln(H/C)=0 and ln(L/O)=0
    up:([] bar_start:enlist 2026.09.17D10:00:00.000000000;open:enlist 100f;high:enlist 101f;low:enlist 100f;close:enlist 101f);
    .qunit.assertEquals[.qf.mkt.vol_rogers_satchell[up;::];0f;"a monotone bar carries no diffusion"]};

.qt.qf.mkt.volatility_range.test_yang_zhang_combines_the_overnight_open_to_close_and_rogers_satchell_variances:{[t]
    / bars 2 and 3 have a previous close (m = 2): o = ln(100.5/100.5) = 0 and ln(101.5/101) = 0.00493828; c = ln(101/100.5) = 0.00496279,
    / ln(102/101.5) = 0.00491401; rs = 1.95590e-4 and 1.29841e-4 (mean 1.62716e-4); k = 0.34/(1.34 + 3/1) = 0.0783410
    / sample variances (divisor 1): s_o^2 = 0.00493828^2/2 = 1.21930e-5; s_c^2 = (0.00496279-0.00491401)^2/2 = 1.19e-9
    / total = 2 (1.21930e-5 + 0.078341*1.19e-9 + 0.921659*1.62716e-4) = 0.0003243...; sqrt = 0.0180089865
    .qt.support.assertApprox[enlist .qf.mkt.vol_yang_zhang[.qt.qf.mkt.volatility_range.three_bars[];::];enlist 0.018008986496;1e-9;"three bars"];
    .qunit.assertTrue[null .qf.mkt.vol_yang_zhang[2#.qt.qf.mkt.volatility_range.three_bars[];::];"two bars leave one with a previous close, whose variance is undefined"]};

.qt.qf.mkt.volatility_range.test_atr_is_the_mean_log_true_range:{[t]
    / bar 1: ln(101/99) = 0.0200006667 (no previous close). bar 2 against close 100.5: ln(102/100) = 0.0198026273, |ln(102/100.5)| = 0.0148, |ln(100/100.5)| = 0.0050 -> 0.0198026273
    / bar 3 against close 101: ln(102.5/100.8) = 0.0167244429, |ln(102.5/101)| = 0.0147, |ln(100.8/101)| = 0.0020 -> 0.0167244429
    / mean (0.0200006667 + 0.0198026273 + 0.0167244429)/3 = 0.0188425790; the first is the largest of its own, the second too
    .qt.support.assertApprox[enlist .qf.mkt.vol_atr[.qt.qf.mkt.volatility_range.three_bars[];::];enlist 0.018842578981;1e-10;"three bars"];
    / a gap makes the true range exceed the bar's own range: bar 2 opens and trades entirely above the prior close
    gap:([] bar_start:2026.09.17D10:00:00.000000000 2026.09.17D10:01:00.000000000;open:100 110f;high:100 110f;low:100 110f;close:100 110f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_atr[gap;::];enlist 0.5*log 1.1;1e-12;"bar 1 has no range, bar 2 a pure gap of ln 1.1"]};

.qt.qf.mkt.volatility_range.test_the_high_low_range_is_in_basis_points_of_the_whole_window:{[t]
    / the highest high 102.5 over the lowest low 99: 1e4 ln(102.5/99) = 347.42948
    .qt.support.assertApprox[enlist .qf.mkt.vol_hl_range_bps[.qt.qf.mkt.volatility_range.three_bars[];::];enlist 347.429484439;1e-8;"bps"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_hl_range_bps[.qt.qf.mkt.volatility_range.one_bar[];::];enlist 1e4*log 101%99;1e-9;"one bar's own range"]};

.qt.qf.mkt.volatility_range.test_bars_built_from_a_book_window_feed_the_range_estimators:{[t]
    / the shared builder: 100 101 99 inside a minute then 100.5 in the next: the first bar is O100 H101 L99 C99
    w:([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:20.000000000 2026.09.17D10:00:40.000000000 2026.09.17D10:01:10.000000000;mid:100 101 99 100.5);
    b:.qf.mkt.vol_bars[w;0D00:01];
    / the high-low range over both bars is 101 over 99
    .qt.support.assertApprox[enlist .qf.mkt.vol_hl_range_bps[b;::];enlist 1e4*log 101%99;1e-9;"through vol_bars"];
    .qunit.assertTrue[(.qf.mkt.vol_parkinson[b;::])>0f;"a positive Parkinson"]};

.qt.qf.mkt.volatility_range.test_a_bar_opens_on_the_price_in_force_at_its_start:{[t]
    / #3340: one book every 6 s on 5 s bars, the mid 1.1 then 1.10011 1.1 1.10011 1.10022. Each bar held one book, so H=L
    / and every range estimator read 0 while rv read 2 bps. Seeded with the previous close, bars 2-5 run between the
    / two prices they straddle and open and close at the extremes: ln(H/L) = ln 1.0001 for bars 2-4 and ln(1.10022/1.10011)
    / for bar 5, the first bar (no earlier price) 0.
    w:([] time:2026.09.17D10:00:00.5+6000000000*til 5; mid:1.1*1+0.0001*0 1 0 1 2);
    b:.qf.mkt.vol_bars[w;0D00:00:05];
    .qunit.assertEquals[b`open;1.1 1.1 1.10011 1.1 1.10011;"each bar opens on the last close"];
    hl:0f,(3#log 1.10011%1.1),log 1.10022%1.10011;
    .qt.support.assertApprox[enlist .qf.mkt.vol_parkinson[b;::];enlist sqrt (sum hl*hl)%4f*log 2f;1e-12;"Parkinson by hand"];
    / GK: each bar's open-to-close is its whole range (+-hl), so per bar (1/2 - (2 ln 2 - 1)) hl^2
    .qt.support.assertApprox[enlist .qf.mkt.vol_garman_klass[b;::];enlist sqrt (0.5-(2f*log 2f)-1f)*sum hl*hl;1e-12;"Garman-Klass by hand"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_hl_range_bps[b;::];enlist 1e4*log 1.10022%1.1;1e-9;"hl range"]};

.qt.qf.mkt.volatility_range.test_a_one_price_window_makes_no_bar_and_null_ranges:{[t]
    / #3340: one book gave one bar with H=L, so Parkinson, GK, RS, ATR and hl_range read 0 while rv read null
    w:([] time:enlist 2026.09.17D10:00:00.5; mid:enlist 1.1);
    b:.qf.mkt.vol_bars[w;0D00:00:05];
    .qunit.assertEquals[count b;0;"no bar"];
    .qunit.assertEquals[cols b;`bar_start`open`high`low`close;"the bars' columns all the same"];
    r:{[b;n] .qf.mkt.vol_measure[n;b;::]}[b] each `parkinson`garman_klass`rogers_satchell`atr`hl_range_bps;
    .qunit.assertTrue[all null r;"every range estimator null"]};

/ #3401 MKTDATA3-5: the ordering check ran only on `time`, so bars out of
/ order passed, and Yang-Zhang and ATR read the previous close by row.
.qt.qf.mkt.volatility_range.test_bars_out_of_order_are_refused_by_name:{[t]
    b:reverse .qt.qf.mkt.volatility_range.three_bars[];
    .qunit.assertThrows[{[w] .qf.mkt.vol_yang_zhang[w;::]};b;"vol_yang_zhang: column bar_start must be ascending - a window is ordered by time";"yang_zhang"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_atr[w;::]};b;"vol_atr: column bar_start must be ascending*";"atr"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_parkinson[w;::]};update bar_start:0Np from b;"vol_parkinson: column bar_start must not hold a null*";"a null bar_start"]};

.qt.qf.mkt.volatility_range.test_bars_without_prices_are_missing_not_calm:{[t]
    nulls:([] bar_start:2026.09.17D10:00:00+0D00:00:01*til 5; open:5#0n; high:5#0n; low:5#0n; close:5#0n);
    ms:`parkinson`garman_klass`rogers_satchell`yang_zhang`atr`hl_range_bps;
    .qunit.assertEquals[{[w;n] .qf.mkt.vol_measure[n;w;::]}[nulls] each ms;6#0n;"every estimator of an all-null window is null, not 0"];
    full:([] bar_start:2026.09.17D10:00:00+0D00:00:01*til 5; open:100 100.5 101 100.8 101.2; high:101 101.5 102 101.8 102.2; low:99 99.5 100 99.8 100.2; close:100.5 101 100.8 101.2 101.5);
    holed:update open:0n, high:0n, low:0n, close:0n from full where i=0;
    rest:1_ full;
    .qt.support.assertApprox[.qf.mkt.vol_atr[holed;::];.qf.mkt.vol_atr[rest;::];1e-12;"a null bar is dropped, not counted as a bar of no range"];
    .qt.support.assertApprox[.qf.mkt.vol_parkinson[holed;::];.qf.mkt.vol_parkinson[rest;::];1e-12;"likewise for Parkinson"];
    zero:update low:0f from full where i=2;
    .qt.support.assertApprox[.qf.mkt.vol_parkinson[zero;::];.qf.mkt.vol_parkinson[full _ 2;::];1e-12;"a zero low is a withdrawn placeholder, not a price"]};
