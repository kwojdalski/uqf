// test_volatility_micro.q - tests for src/market_data/volatility_micro.q, measures 28-36 of #3064. Values are worked by
// hand in the comment above each; the shared fixtures are in test_volatility.q.

/ A one-level ladder book a second apart from 10:00:00: bid and ask prices and sizes, one value per row.
.qt.qf.mkt.volatility_micro.ladder:{[bid;ask;bid_size;ask_size]
    n:count bid;
    ([] time:2026.09.17D10:00:00.000000000+1000000000*til n;
        bid_prices:enlist each `float$bid; bid_sizes:enlist each `float$bid_size;
        ask_prices:enlist each `float$ask; ask_sizes:enlist each `float$ask_size)}

/ 40 books and 40 trades on the rich mid walk with a bounce, so every measure of this file has something to measure.
.qt.qf.mkt.volatility_micro.rich_ladder:{[]
    mid:100f+0.25f*40#0 1 2 1 0 -1 0 1 3 2;
    size:5f+40#1 3 2 4 1;
    .qt.qf.mkt.volatility_micro.ladder[mid-0.005;mid+0.005;size;size+40#2 0 1]}

.qt.qf.mkt.volatility_micro.rich_tape:{[]
    px:100f+0.25f*40#0 1 0 1 0 1 0 -1 0 1;
    ([] time:2026.09.17D10:00:00.000000000+1000000000*til 40; price:px; size:40#1 2 3f; side:40#1 -1 1)}

/ The window and params each measure of this file runs on in the generic registry tests (test_volatility.q finds this).
.qt.qf.mkt.volatility_micro.fixtures:{[]
    ladder:.qt.qf.mkt.volatility_micro.rich_ladder[];
    tape:.qt.qf.mkt.volatility_micro.rich_tape[];
    `roll_spread`quoted_spread`spread_vol`microprice_vol`imbalance_vol`depth_depletion`ofi_var`kyle_lambda`amihud!(
        (tape;(::));(ladder;(::));(ladder;(::));(ladder;(::));(ladder;enlist[`levels]!enlist 1);(ladder;(::));(ladder;(::));(tape;(::));
        (tape;enlist[`step]!enlist 0D00:00:10))}

.qt.qf.mkt.volatility_micro.test_the_microstructure_measures_are_registered_with_their_units_and_inputs:{[t]
    names:`roll_spread`quoted_spread`spread_vol`microprice_vol`imbalance_vol`depth_depletion`ofi_var`kyle_lambda`amihud;
    .qunit.assertEquals[`symbol$();names except (key .qf.mkt.vol_measures)`name;"measures 28-36 are registered"];
    .qunit.assertEquals[(.qf.mkt.vol_measures each names)`unit;`bps`bps`bps`vol`ratio`ratio`size2`impact`impact;"each in its unit"];
    .qunit.assertEquals[(.qf.mkt.vol_measures each names)`input;`trade`book`book`book`book`book`book`trade`trade;"each on its input"];
    .qunit.assertTrue[all `size2`impact in .qf.mkt.vol_units;"the two units are in the vocabulary"]};

.qt.qf.mkt.volatility_micro.test_roll_spread_is_twice_the_root_of_minus_the_serial_covariance_in_bps:{[t]
    / prices 100 101 100 101 100: changes +1 -1 +1 -1; lagged pairs (-1,+1) (+1,-1) (-1,+1): means -1/3, 1/3,
    / E[xy] = -1, cov = -1 - (-1/3)(1/3) = -8/9; spread = 2 sqrt(8/9) = 1.885618; mean price 100.4: 1e4 * 1.885618 / 100.4
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 5;price:100 101 100 101 100f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_roll_spread[w;::];enlist 1e4*(2f*sqrt 8f%9f)%100.4;1e-9;"the bounce"];
    / a trend has a positive serial covariance: the model does not hold
    .qunit.assertTrue[null .qf.mkt.vol_roll_spread[([] time:2026.09.17D10:00:00.000000000+1000000000*til 5;price:100 101 103 106 110f);::];"a trend has no Roll spread"];
    / a null price is left out: 100 null 101 100 is three prices, two changes, one lagged pair: not enough for a covariance
    .qunit.assertTrue[null .qf.mkt.vol_roll_spread[([] time:2026.09.17D10:00:00.000000000+1000000000*til 4;price:100 0n 101 100f);::];"two price changes are too few"]};

.qt.qf.mkt.volatility_micro.test_quoted_spread_is_the_mean_touch_spread_in_bps:{[t]
    / bid 99.5 ask 100.5: mid 100, spread 1: 100 bps; bid 99 ask 101: mid 100, spread 2: 200 bps; mean 150
    w:.qt.qf.mkt.volatility_micro.ladder[99.5 99 99.5 99;100.5 101 100.5 101;1 1 1 1;1 1 1 1];
    .qunit.assertEquals[.qf.mkt.vol_quoted_spread[w;::];150f;"100 and 200 bps"];
    .qunit.assertEquals[.qf.mkt.vol_quoted_spread[1#w;::];100f;"one book"];
    .qunit.assertTrue[null .qf.mkt.vol_quoted_spread[.qt.qf.mkt.volatility_micro.ladder[enlist 0f;enlist 100.5;enlist 1;enlist 1];::];"a book with no bid has no spread"]};

.qt.qf.mkt.volatility_micro.test_spread_vol_is_the_sample_deviation_of_the_spread:{[t]
    / spreads 100 200 100 200 bps: mean 150, squared deviations 4 * 2500, / (4-1): sdev = sqrt(10000/3) = 57.73503
    w:.qt.qf.mkt.volatility_micro.ladder[99.5 99 99.5 99;100.5 101 100.5 101;1 1 1 1;1 1 1 1];
    .qt.support.assertApprox[enlist .qf.mkt.vol_spread_vol[w;::];enlist sqrt 10000f%3f;1e-12;"57.73503"];
    .qunit.assertEquals[.qf.mkt.vol_spread_vol[.qt.qf.mkt.volatility_micro.ladder[99.5 99.5 99.5;100.5 100.5 100.5;1 1 1;1 1 1];::];0f;"a steady spread"]};

.qt.qf.mkt.volatility_micro.test_microprice_vol_is_rv_of_the_microprice:{[t]
    / sizes 1:1 make the microprice the mid: 100 101 100 on a 1s grid, returns +-ln(1.01): sqrt(2) ln 1.01 = 0.0140719
    w:.qt.qf.mkt.volatility_micro.ladder[99.5 100.5 99.5;100.5 101.5 100.5;1 1 1;1 1 1];
    .qt.support.assertApprox[enlist .qf.mkt.vol_microprice_vol[w;::];enlist (sqrt 2f)*log 1.01;1e-12;"unit sizes: the mid's rv"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_microprice_vol[w;::];enlist .qf.mkt.vol_rv[([] time:w`time;mid:100 101 100f);::];1e-12;"and the rv of that mid"];
    / bid 99 ask 101 sizes bid 3 ask 1: microprice = (1*99 + 3*101)/4 = 100.5; the next book bid 99 ask 101 sizes 1 3: 99.5
    v:.qt.qf.mkt.volatility_micro.ladder[99 99;101 101;3 1;1 3];
    .qt.support.assertApprox[enlist .qf.mkt.vol_microprice_vol[v;::];enlist abs log 99.5%100.5;1e-12;"size-weighted: the microprice moves while the mid does not"];
    .qunit.assertEquals[.qf.mkt.vol_rv[([] time:v`time;mid:100 100f);::];0f;"the mid is still"]};

.qt.qf.mkt.volatility_micro.test_imbalance_vol_is_the_sample_deviation_of_the_book_imbalance:{[t]
    / bid sizes 3 1 3 1, ask 1 3 1 3 at one level: OBI +0.5 -0.5 +0.5 -0.5, mean 0, sdev = sqrt(4*0.25/3) = 0.5773503
    w:.qt.qf.mkt.volatility_micro.ladder[99.5 99.5 99.5 99.5;100.5 100.5 100.5 100.5;3 1 3 1;1 3 1 3];
    .qt.support.assertApprox[enlist .qf.mkt.vol_imbalance_vol[w;enlist[`levels]!enlist 1];enlist sqrt 1f%3f;1e-12;"one level"];
    / two levels: a second level of 1 on both sides every row shifts OBI to (3+1-1-1)/(3+1+1+1) = 2/6 and its mirror -2/6: sdev = sqrt(4*(1/9)/3)
    w2:update bid_sizes:(3 1f;1 1f;3 1f;1 1f),ask_sizes:(1 1f;3 1f;1 1f;3 1f) from w;
    .qt.support.assertApprox[enlist .qf.mkt.vol_imbalance_vol[w2;enlist[`levels]!enlist 2];enlist sqrt 4f%27f;1e-12;"two levels"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_imbalance_vol[w;enlist[`levels]!enlist 0]};w;"vol_imbalance_vol: param levels must be a whole number, at least 1";"zero levels"]};

.qt.qf.mkt.volatility_micro.test_depth_depletion_is_the_mean_drained_share_of_the_top_queue:{[t]
    / bid sizes 10 5 5 at a held price: drained 0.5 then 0; ask sizes 10 10 0: drained 0 then 10/10 = 1; mean (0.5+0+0+1)/4
    w:.qt.qf.mkt.volatility_micro.ladder[99.5 99.5 99.5;100.5 100.5 100.5;10 5 5;10 10 0];
    .qunit.assertEquals[.qf.mkt.vol_depth_depletion[w;::];0.375;"the pooled share"];
    / a price that worsens counts as the whole queue gone, an improving one as none: bid 99.5 -> 99 is 1
    v:.qt.qf.mkt.volatility_micro.ladder[99.5 99;100.5 100.5;10 10;10 10];
    .qunit.assertEquals[.qf.mkt.vol_depth_depletion[v;::];0.5;"bid worsened: 1, ask held with no loss: 0"]};

.qt.qf.mkt.volatility_micro.test_ofi_var_is_the_sample_variance_of_the_order_flow_imbalance:{[t]
    / bid sizes 10 12 9 at a held price, ask 10 10 10: OFI +2 then -3 (the first book has none); sample variance of 2 -3 = 12.5
    w:.qt.qf.mkt.volatility_micro.ladder[99.5 99.5 99.5;100.5 100.5 100.5;10 12 9;10 10 10];
    .qunit.assertEquals[.qf.mkt.vol_ofi_var[w;::];12.5;"((2-(-0.5))^2 + (-3-(-0.5))^2) / 1"];
    .qunit.assertEquals[.qf.mkt.vol_ofi_var[.qt.qf.mkt.volatility_micro.ladder[99.5 99.5 99.5;100.5 100.5 100.5;10 10 10;10 10 10];::];0f;"no flow, no variance"]};

.qt.qf.mkt.volatility_micro.test_kyle_lambda_is_the_slope_of_return_on_signed_volume:{[t]
    / returns 0.001 -0.002 0.003 against signed volumes (1 buy of 1) (-1 * 2) (1 * 3) = 1 -2 3: r = 0.001 q exactly, slope 0.001
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 4;price:100f*exp 0 0.001 -0.001 0.002;size:1 1 2 3f;side:1 1 -1 1);
    .qt.support.assertApprox[enlist .qf.mkt.vol_kyle_lambda[w;::];enlist 0.001;1e-12;"an exact line"];
    / a drift does not move the slope: returns r = 0.001 q + 0.0005 = 0.0015 -0.0015 0.0035, cumulated 0 0.0015 0 0.0035
    v:update price:100f*exp 0 0.0015 0 0.0035 from w;
    .qt.support.assertApprox[enlist .qf.mkt.vol_kyle_lambda[v;::];enlist 0.001;1e-12;"the slope is the same with a drift"];
    .qunit.assertTrue[null .qf.mkt.vol_kyle_lambda[update side:0 from w;::];"no signed volume, no slope"]};

.qt.qf.mkt.volatility_micro.test_amihud_is_the_mean_absolute_return_per_unit_of_volume_by_bar:{[t]
    / 30s trades, 1 minute bars: bar 1 prices 100 101 sizes 5 5: |ln 1.01| / 10; bar 2 prices 101 100 sizes 4 6: |ln(100/101)| / 10; mean = ln(1.01)/10
    w:([] time:2026.09.17D10:00:00.000000000+30000000000*til 4;price:100 101 101 100f;size:5 5 4 6f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_amihud[w;::];enlist (log 1.01)%10f;1e-12;"two bars of ten"];
    / close to close (#3200): 5s bars of the same trades are single-trade bars, and each bar's return runs from the
    / previous bar's close: ln(101/100)/5, ln(101/101)/4, ln(100/101)/6 - the first bar has no return
    .qt.support.assertApprox[enlist .qf.mkt.vol_amihud[w;enlist[`step]!enlist 0D00:00:05];enlist ((log 1.01)*(1%5)+1%6)%3;1e-12;"one trade per bar still moves close to close"];
    / a price stepping 1% a bar on one trade a bar is not perfectly liquid: |ln 1.01| / 1e6 each bar after the first
    steps:([] time:2026.09.17D10:00:00.000000000+60000000000*til 10;price:100f*1.01 xexp til 10;size:10#1e6);
    .qt.support.assertApprox[enlist .qf.mkt.vol_amihud[steps;::];enlist (log 1.01)%1e6;1e-15;"one trade a bar, 1% a bar"];
    .qunit.assertTrue[null .qf.mkt.vol_amihud[1#steps;enlist[`step]!enlist 0D00:00:05];"one bar has no close-to-close return"];
    .qunit.assertTrue[null .qf.mkt.vol_amihud[update size:0f from w;::];"no volume, no illiquidity"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_amihud[w;enlist[`step]!enlist 0D]};w;"vol_amihud: param step must be a positive timespan";"a zero step"]};

.qt.qf.mkt.volatility_micro.test_the_microstructure_measures_are_one_float_below_min_obs_null_and_refuse_a_missing_column:{[t]
    names:`roll_spread`quoted_spread`spread_vol`microprice_vol`imbalance_vol`depth_depletion`ofi_var`kyle_lambda`amihud;
    fx:.qt.qf.mkt.volatility_micro.fixtures[] names;
    via:{[n;f] .qf.mkt.vol_measure[n;f 0;f 1]}'[names;fx];
    direct:{[n;f] value[(.qf.mkt.vol_measures n)`fn][f 0;f 1]}'[names;fx];
    .qunit.assertEquals[distinct type each via;enlist -9h;"one float atom each"];
    .qunit.assertEquals[via;direct;"dispatcher == direct"];
    .qunit.assertEquals[names where null via;`symbol$();"none null on a window that supports it"];
    thin:{[n;f] .qf.mkt.vol_measure[n;(((.qf.mkt.vol_measures n)`min_obs)-1)#f 0;f 1]}'[names;fx];
    .qunit.assertEquals[names where not null thin;`symbol$();"null one row below min_obs"];
    .qunit.assertThrows[{.qf.mkt.vol_measure[`quoted_spread;([] time:enlist 2026.09.17D10:00:00.000000000;bid_prices:enlist enlist 1f);::]};();"vol_quoted_spread: w is missing required column(s) ask_prices";"a book without asks"];
    .qunit.assertThrows[{.qf.mkt.vol_measure[`kyle_lambda;([] time:enlist 2026.09.17D10:00:00.000000000;price:enlist 1f);::]};();"vol_kyle_lambda: w is missing required column(s) size, side";"trades without sizes"]};

/ ---- params out of range throw, whatever the window's length ----

.qt.qf.mkt.volatility_micro.test_imbalance_vol_microprice_vol_and_amihud_refuse_a_bad_param_on_a_short_window:{[t]
    ladder:.qt.qf.mkt.volatility_micro.rich_ladder[];
    one:1#ladder;
    levels:{[w] .qf.mkt.vol_imbalance_vol[w;enlist[`levels]!enlist 0]};
    .qunit.assertThrows[levels;one;"vol_imbalance_vol: param levels must be a whole number, at least 1";"levels 0, one book (was null)"];
    .qunit.assertThrows[levels;ladder;"vol_imbalance_vol: param levels must be a whole number, at least 1";"levels 0, the whole window"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_microprice_vol[w;enlist[`step]!enlist 0D]};one;"vol_microprice_vol: param step must be a positive timespan";"named after the measure, not vol_grid"];
    trades:.qt.qf.mkt.volatility_micro.rich_tape[];
    .qunit.assertThrows[{[w] .qf.mkt.vol_amihud[w;enlist[`step]!enlist 0D]};1#trades;"vol_amihud: param step must be a positive timespan";"a zero step, one trade (was null)"]};

.qt.qf.mkt.volatility_micro.test_quoted_spread_and_spread_vol_leave_out_a_crossed_book:{[t]
    / #3200: a crossed book (bid 1.1005 above ask 1.1000) has a negative spread, a bad book, which averaged in pulled
    / the mean spread negative. The uncrossed row alone: 1e4 * 0.0002 / 1.1002 = 1.817851 bps. A locked book counts, at 0.
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 2; bid_prices:(enlist 1.1001;enlist 1.1005); ask_prices:(enlist 1.1003;enlist 1.1000));
    .qt.support.assertApprox[enlist .qf.mkt.vol_quoted_spread[w;::];enlist 1e4*0.0002%1.1002;1e-9;"the crossed row is left out"];
    locked:([] time:2026.09.17D10:00:00.000000000+1000000000*til 2; bid_prices:(enlist 1.1001;enlist 1.1); ask_prices:(enlist 1.1003;enlist 1.1));
    .qt.support.assertApprox[enlist .qf.mkt.vol_quoted_spread[locked;::];enlist 0.5*1e4*0.0002%1.1002;1e-9;"a locked book is a spread of 0"];
    .qunit.assertTrue[null .qf.mkt.vol_spread_vol[w;::];"one uncrossed book has no deviation"]};

.qt.qf.mkt.volatility_micro.test_kyle_lambda_and_roll_spread_are_null_where_only_float_noise_varies:{[t]
    / #3265: a constant signed flow has a variance of float noise, and lambda divided by it was -1e13 on PeachQ; a steady trend's
    / serial covariance is zero up to noise, whose sign read as a Roll spread of 4e-8 bps. Both are null, on every interpreter.
    tm:2026.09.17D10:00:00.000000000+1000000000*til 40;
    .qunit.assertTrue[null .qf.mkt.vol_kyle_lambda[([] time:tm; price:100f*exp 0.001*sin til 40; size:40#0.1; side:40#1);::];"constant flow: no variation in signed volume"];
    .qunit.assertTrue[null .qf.mkt.vol_kyle_lambda[([] time:tm; price:100f*exp 0.001*sin til 40; size:40#0.3; side:40#1);::];"another constant flow"];
    .qunit.assertTrue[null .qf.mkt.vol_roll_spread[([] time:tm; price:1.1+0.0001*til 40);::];"a steady trend has no bounce"];
    .qunit.assertTrue[null .qf.mkt.vol_roll_spread[([] time:tm; price:1.1+0.0003*til 40);::];"a steeper one neither"]};

.qt.qf.mkt.volatility_micro.test_imbalance_vol_refuses_a_fraction_of_a_level:{[t]
    / #3265: levels 1.5 was rounded to 2 and measured.
    w:.qt.qf.mkt.volatility_micro.rich_ladder[];
    .qunit.assertThrows[{[w] .qf.mkt.vol_imbalance_vol[w;enlist[`levels]!enlist 1.5]};w;"vol_imbalance_vol: param levels must be a whole number, at least 1";"a fraction of a level"]};

/ #3401 PEACHQ3-6: a constant imbalance gave an sdev of float noise (1.4e-17
/ on KDB-X, 2.8e-17 on PeachQ) where the deviation is 0.
.qt.qf.mkt.volatility_micro.test_a_constant_imbalance_has_an_imbalance_vol_of_exactly_zero:{[t]
    n:120;
    b:([] time:2026.09.17D10:00:00+500000000*til n; bid_sizes:n#enlist 1e6 2e6 3e6; ask_sizes:n#enlist 2e6 1e6 4e6);
    .qunit.assertEquals[.qf.mkt.vol_imbalance_vol[b;::];0f;"0 on every interpreter"]};

/ #3401 PEACHQ3-7: sdev with an infinite element is 0w on KDB-X and 0n on
/ PeachQ; an infinity is left out as a null is.
.qt.qf.mkt.volatility_micro.test_vol_sample_dev_leaves_an_infinity_out:{[t]
    .qt.support.assertApprox[.qf.mkt.vol_sample_dev 1 2 0w -0w 0n;sdev 1 2f;1e-12;"the sdev of what is finite"]};

/ A withdrawn book (no size left) has no imbalance: scored as a balanced 0 it
/ read as a swing and inflated the deviation (#3388 MKTDATA3-10).
.qt.qf.mkt.volatility_micro.test_imbalance_vol_leaves_out_a_withdrawn_book:{[t]
    bs:(30 0 0f;30 0 0f;0 0 0f;30 0 0f); as:(10 0 0f;10 0 0f;0 0 0f;10 0 0f);
    w:([] time:2026.09.17D10:00:00+1000000000*til 4; bid_sizes:bs; ask_sizes:as);
    .qunit.assertEquals[.qf.mkt.vol_imbalance_vol[w;::]; 0f; "three books at 0.5 and a withdrawal do not swing"]};

.qt.qf.mkt.volatility_micro.test_a_withdrawn_book_is_no_quote_for_the_spread_measures:{[t]
    t0:2026.09.17D10:00:00.000000000;
    x:([] t:t0+0D00:00:01*til 2; bid_prices:(enlist 99.99;enlist 99.5); bid_sizes:(enlist 1e6;enlist 0f); ask_prices:(enlist 100.01;enlist 100.5); ask_sizes:(enlist 1e6;enlist 0f));
    w:.qf.mkt.vol_book[x;`t];
    .qt.support.assertApprox[.qf.mkt.vol_quoted_spread[w;::];2f;1e-9*2f;"the 50 bps withdrawn book is left out, 1e4*0.02/100"];
    .qunit.assertTrue[null .qf.mkt.vol_spread_vol[w;::];"one real quote has no spread dispersion"]};

.qt.qf.mkt.volatility_micro.test_ofi_var_of_books_with_no_level_is_null_not_a_zero_variance:{[t]
    n:5;
    e:n#enlist `float$();
    w:([] time:2026.09.17D10:00:00.000000000+0D00:00:01*til n; bid_prices:e; bid_sizes:e; ask_prices:e; ask_sizes:e);
    .qunit.assertTrue[null .qf.mkt.vol_ofi_var[w;::];"nothing quoted, nothing measured"]};

/ A price that did not move (equal by q's tolerant =) is a zero return, so the slope is exactly 0, not 1e-17.
.qt.qf.mkt.volatility_micro.test_kyle_lambda_of_an_unmoved_price_is_zero:{[t]
    j:0 1 0 0 1 2;
    px:0.5*(((109994-1+j)%1e5)+(109994+1+j)%1e5);
    w:([] time:2026.09.17D10:00:00+1000000000*til 6;price:px;size:1 2 1 3 1 2f;side:1 -1 1 1 -1 1);
    .qunit.assertEquals[.qf.mkt.vol_kyle_lambda[w;::];0f;"no price move, no lambda"]};
