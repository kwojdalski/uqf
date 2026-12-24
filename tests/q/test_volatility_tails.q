// test_volatility_tails.q - tests for src/market_data/volatility_tails.q, measures 47-50 and the two regime ratios of
// #3064. Values are worked by hand in the comment above each; the shared fixtures are in test_volatility.q.

/ A book of mids from log returns r, a second apart: 100 * exp of the cumulative returns.
.qt.qf.mkt.volatility_tails.walk:{[r] .qt.qf.mkt.volatility.book 100f*exp 0f,sums r}

.qt.qf.mkt.volatility_tails.test_the_tail_measures_are_registered_in_their_units:{[t]
    names:`realised_skew`realised_kurt`max_excursion`abs_autocorr`ratio_short_long`volvol;
    .qunit.assertEquals[`symbol$();names except (key .qf.mkt.vol_measures)`name;"registered"];
    .qunit.assertEquals[(.qf.mkt.vol_measures each names)`unit;`ratio`ratio`bps`ratio`ratio`vol;"each in its unit"]};

.qt.qf.mkt.volatility_tails.test_realised_skew_is_the_standardised_third_moment_of_the_returns:{[t]
    / returns .01 .02 -.01: n = 3, sum r^2 = 6e-4, sum r^3 = 1e-6 + 8e-6 - 1e-6 = 8e-6: sqrt(3) * 8e-6 / (6e-4)^1.5 = 0.9428090
    w:.qt.qf.mkt.volatility_tails.walk 0.01 0.02 -0.01;
    .qt.support.assertApprox[enlist .qf.mkt.vol_realised_skew[w;::];enlist (sqrt 3f)*8e-6%6e-4 xexp 1.5;1e-9;"positive skew"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_realised_skew[.qt.qf.mkt.volatility_tails.walk -0.01 -0.02 0.01;::];enlist neg (sqrt 3f)*8e-6%6e-4 xexp 1.5;1e-9;"the mirror image"];
    .qunit.assertEquals[.qf.mkt.vol_realised_skew[.qt.qf.mkt.volatility_tails.walk 0.01 -0.01 0.01 -0.01;::];0f;"a symmetric zigzag"];
    .qunit.assertTrue[null .qf.mkt.vol_realised_skew[.qt.qf.mkt.volatility.book 100 100 100 100f;::];"no movement, no skew"]};

.qt.qf.mkt.volatility_tails.test_realised_kurt_is_the_standardised_fourth_moment_of_the_returns:{[t]
    / returns .01 .02 -.01: sum r^2 = 6e-4, sum r^4 = 1e-8 + 16e-8 + 1e-8 = 18e-8: 3 * 18e-8 / 36e-8 = 1.5
    .qt.support.assertApprox[enlist .qf.mkt.vol_realised_kurt[.qt.qf.mkt.volatility_tails.walk 0.01 0.02 -0.01;::];enlist 1.5;1e-9;"1.5"];
    / four returns of one size: n * n a^4 / (n a^2)^2 = 1, the least a sample can have
    .qt.support.assertApprox[enlist .qf.mkt.vol_realised_kurt[.qt.qf.mkt.volatility_tails.walk 0.01 -0.01 0.01 -0.01;::];enlist 1f;1e-9;"equal returns"];
    / one big return among eight small: kurtosis near n
    .qunit.assertTrue[(.qf.mkt.vol_realised_kurt[.qt.qf.mkt.volatility_tails.walk 0.001 0.001 0.001 0.001 0.001 0.001 0.001 0.1;::])>7f;"a jump is a fat tail"]};

.qt.qf.mkt.volatility_tails.test_max_excursion_is_the_furthest_the_mid_strays_from_its_first_in_bps:{[t]
    / 100 101 99.5 100.2: |+1%| |-0.5%| |+0.2%|: 1% = 100 bps
    .qunit.assertEquals[.qf.mkt.vol_max_excursion[.qt.qf.mkt.volatility.book 100 101 99.5 100.2;::];100f;"up 100 bps"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_max_excursion[.qt.qf.mkt.volatility.book 100 99.5 99.2;::];enlist 80f;1e-9;"down 80 bps is the worst"];
    .qunit.assertEquals[.qf.mkt.vol_max_excursion[.qt.qf.mkt.volatility.book 100 100f;::];0f;"a still mid"];
    .qunit.assertEquals[.qf.mkt.vol_max_excursion[.qt.qf.mkt.volatility.book 0n 100 101f;::];100f;"a null mid is left out, the first mid present is the base"];
    / #3200: a zero mid is not a price - left out, so the first priced mid is the base, and a zero later is no 10000 bps move
    .qunit.assertEquals[.qf.mkt.vol_max_excursion[.qt.qf.mkt.volatility.book 0 100 101f;::];100f;"a zero mid is left out, not a base"];
    .qunit.assertEquals[.qf.mkt.vol_max_excursion[.qt.qf.mkt.volatility.book 100 100.5 0 101f;::];100f;"a zero mid inside is left out"];
    .qunit.assertTrue[null .qf.mkt.vol_max_excursion[.qt.qf.mkt.volatility.book 0 0f;::];"no priced mid"];
    .qunit.assertTrue[null .qf.mkt.vol_max_excursion[.qt.qf.mkt.volatility.book 0n 0n;::];"no mid at all"]};

.qt.qf.mkt.volatility_tails.test_abs_autocorr_is_the_correlation_of_a_return_size_with_the_one_before:{[t]
    / returns .01 -.03 .02 -.04: |r| 1 3 2 4 (x .01); lag 1 pairs x = 3 2 4, y = 1 3 2: dx = 0 -1 1, dy = -1 1 0:
    / sum dx dy = -1, sum dx^2 = sum dy^2 = 2: -0.5
    .qt.support.assertApprox[enlist .qf.mkt.vol_abs_autocorr[.qt.qf.mkt.volatility_tails.walk 0.01 -0.03 0.02 -0.04;::];enlist -0.5;1e-9;"lag 1"];
    / |r| 1 2 1 2 1 2: lag 1 alternates (corr -1), lag 2 repeats (corr 1)
    w:.qt.qf.mkt.volatility_tails.walk 0.01 0.02 -0.01 -0.02 0.01 0.02;
    .qt.support.assertApprox[enlist .qf.mkt.vol_abs_autocorr[w;::];enlist -1f;1e-9;"lag 1 of an alternation"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_abs_autocorr[w;enlist[`lag]!enlist 2];enlist 1f;1e-9;"lag 2 of an alternation"];
    .qunit.assertTrue[null .qf.mkt.vol_abs_autocorr[.qt.qf.mkt.volatility_tails.walk 0.01 -0.03 0.02 -0.04;enlist[`lag]!enlist 2];"two lagged pairs are too few"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_abs_autocorr[w;enlist[`lag]!enlist 0]};w;"vol_abs_autocorr: param lag must be a whole number, at least 1";"a zero lag"]};

.qt.qf.mkt.volatility_tails.test_ratio_short_long_compares_the_recent_return_size_with_the_whole_windows:{[t]
    / returns .01 .01 .01 .01 .02 .02: mean r^2 = (4e-4 + 8e-4)/6 = 2e-4; the last 2 seconds hold the two .02: mean 4e-4;
    / sqrt(4e-4 / 2e-4) = sqrt 2 = 1.414214
    w:.qt.qf.mkt.volatility_tails.walk 0.01 0.01 0.01 0.01 0.02 0.02;
    .qt.support.assertApprox[enlist .qf.mkt.vol_ratio_short_long[w;enlist[`short]!enlist 0D00:00:02];enlist sqrt 2f;1e-9;"heating up"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_ratio_short_long[w;enlist[`short]!enlist 0D00:01];enlist 1f;1e-9;"a short span as long as the window is the window"];
    / the first two seconds instead: the calm returns .01 .01 of the last 2 seconds of a reversed window: sqrt(1e-4/2e-4)
    .qt.support.assertApprox[enlist .qf.mkt.vol_ratio_short_long[.qt.qf.mkt.volatility_tails.walk 0.02 0.02 0.01 0.01 0.01 0.01;enlist[`short]!enlist 0D00:00:02];enlist sqrt 0.5;1e-9;"cooling down"];
    .qunit.assertTrue[null .qf.mkt.vol_ratio_short_long[.qt.qf.mkt.volatility.book 100 100 100 100f;::];"a window that never moves"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_ratio_short_long[w;enlist[`short]!enlist 0D]};w;"vol_ratio_short_long: param short must be a positive timespan";"a zero span"]};

.qt.qf.mkt.volatility_tails.test_volvol_is_the_sample_deviation_of_the_sub_window_vols:{[t]
    / returns .03 .04 | .06 .08 | .03 .04 in 2 second sub-windows: vols .05 .10 .05, mean 1/15, squared deviations
    / (1/60)^2 + (1/30)^2 + (1/60)^2 = 1/1200 * ... = 5/3600, / 2: sdev = sqrt(1/1200) = 0.02886751
    w:.qt.qf.mkt.volatility_tails.walk 0.03 0.04 0.06 0.08 0.03 0.04;
    .qt.support.assertApprox[enlist .qf.mkt.vol_volvol[w;enlist[`sub]!enlist 0D00:00:02];enlist sqrt 1f%1200f;1e-9;"three sub-windows"];
    .qunit.assertEquals[.qf.mkt.vol_volvol[.qt.qf.mkt.volatility_tails.walk 0.01 -0.01 0.01 -0.01 0.01 -0.01;enlist[`sub]!enlist 0D00:00:02];0f;"steady volatility"];
    .qunit.assertTrue[null .qf.mkt.vol_volvol[w;enlist[`sub]!enlist 0D00:00:03];"two sub-windows are too few"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_volvol[w;enlist[`sub]!enlist 0D]};w;"vol_volvol: param sub must be a positive timespan";"a zero width"]};

.qt.qf.mkt.volatility_tails.test_the_tail_measures_are_one_float_below_min_obs_null_and_refuse_a_missing_column:{[t]
    names:`realised_skew`realised_kurt`max_excursion`abs_autocorr`ratio_short_long`volvol;
    fx:.qt.qf.mkt.volatility.fixture each names;
    via:{[n;f] .qf.mkt.vol_measure[n;f 0;f 1]}'[names;fx];
    direct:{[n;f] value[(.qf.mkt.vol_measures n)`fn][f 0;f 1]}'[names;fx];
    .qunit.assertEquals[distinct type each via;enlist -9h;"one float atom each"];
    .qunit.assertEquals[via;direct;"dispatcher == direct"];
    .qunit.assertEquals[names where null via;`symbol$();"none null on a window that supports it"];
    thin:{[n;f] .qf.mkt.vol_measure[n;(((.qf.mkt.vol_measures n)`min_obs)-1)#f 0;f 1]}'[names;fx];
    .qunit.assertEquals[names where not null thin;`symbol$();"null one row below min_obs"];
    .qunit.assertThrows[{.qf.mkt.vol_measure[`volvol;([] time:enlist 2026.09.17D10:00:00.000000000);::]};();"vol_volvol: w is missing required column(s) mid";"no mid"]};

/ ---- params out of range throw, whatever the window's length ----

.qt.qf.mkt.volatility_tails.test_the_tail_measures_name_themselves_and_not_the_grid_when_a_param_is_bad_on_a_short_window:{[t]
    short:.qt.qf.mkt.volatility.book enlist 100f;
    .qunit.assertThrows[{[w] .qf.mkt.vol_ratio_short_long[w;enlist[`step]!enlist 0D]};short;"vol_ratio_short_long: param step must be a positive timespan";"ratio_short_long step"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_volvol[w;enlist[`step]!enlist 0D]};short;"vol_volvol: param step must be a positive timespan";"volvol step"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_abs_autocorr[w;enlist[`step]!enlist 0D]};short;"vol_abs_autocorr: param step must be a positive timespan";"abs_autocorr step"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_abs_autocorr[w;enlist[`lag]!enlist 0]};short;"vol_abs_autocorr: param lag must be a whole number, at least 1";"lag 0, one row"]};

.qt.qf.mkt.volatility_tails.test_volvol_leaves_out_a_trailing_partial_sub_window:{[t]
    / #3200: a constant 3% a second path has no volatility of volatility. Eight returns in 2s sub-windows are four whole
    / ones (0); seven returns are three whole ones and one of a single return, whose smaller realised vol read as a swing
    / in volatility (0.0062). It is left out.
    w:.qt.qf.mkt.volatility.book 100f*exp 0.03*til 9;
    sub:enlist[`sub]!enlist 0D00:00:02;
    .qt.support.assertApprox[enlist .qf.mkt.vol_volvol[w;sub];enlist 0f;1e-12;"four whole sub-windows"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_volvol[8#w;sub];enlist 0f;1e-12;"three whole, the trailing one left out"];
    .qunit.assertTrue[null .qf.mkt.vol_volvol[6#w;sub];"five returns: two whole sub-windows are not enough"]};

.qt.qf.mkt.volatility_tails.test_abs_autocorr_is_null_when_every_return_has_one_size:{[t]
    / #3265: a mid alternating 1.1, 1.1001 has returns of one size, which differ only by float noise; cor read that noise as 1 on
    / PeachQ and as null on KDB-X. No variation in |r|, as documented, is null.
    tm:2026.09.17D10:00:00.000000000+1000000000*til 40;
    .qunit.assertTrue[null .qf.mkt.vol_abs_autocorr[([] time:tm; mid:40#1.1 1.1001);::];"returns of one size, up to noise"];
    .qunit.assertTrue[null .qf.mkt.vol_abs_autocorr[([] time:tm; mid:40#100 101f);::];"and exactly"]};

.qt.qf.mkt.volatility_tails.test_abs_autocorr_refuses_a_fraction_of_a_lag:{[t]
    / #3265: lag 1.5 was rounded to 2.
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 9; mid:100f*exp 0 0.01 0.03 0.02 0.035 0.01 0.02 0.04 0.03);
    .qunit.assertThrows[{[w] .qf.mkt.vol_abs_autocorr[w;enlist[`lag]!enlist 1.5]};w;"vol_abs_autocorr: param lag must be a whole number, at least 1";"a fraction of a lag"]};

.qt.qf.mkt.volatility_tails.test_max_excursion_is_null_on_one_priced_mid:{[t]
    / #3340: one priced mid (the other row one-sided) read 0 bps, not null
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 2; mid:100 0n);
    .qunit.assertTrue[null .qf.mkt.vol_max_excursion[w;::];"null"]};

/ #3538 QL2-4: a sub that is not a multiple of step cut buckets of unequal size, so a constant-vol path read as unsteady.
.qt.qf.mkt.volatility_tails.test_volvol_refuses_a_sub_that_is_not_a_multiple_of_step:{[t]
    / 20 returns of 0.01 a second; on a 2s grid every return is 0.02, so each whole 4s sub-window holds two and its vol is
    / sqrt(2*0.02^2) alike: sdev 0
    w:.qt.qf.mkt.volatility_tails.walk 20#0.01;
    two:enlist[`step]!enlist 0D00:00:02;
    .qt.support.assertApprox[enlist .qf.mkt.vol_volvol[w;two,enlist[`sub]!enlist 0D00:00:04];enlist 0f;1e-9;"a multiple of step: a steady path"];
    .qunit.assertThrows[.qf.mkt.vol_volvol[w;];two,enlist[`sub]!enlist 0D00:00:03;"vol_volvol: param sub must be a multiple of step";"3s buckets of a 2s grid hold one or two returns"]};

/ A mid that did not move can sit an ulp away (0.5*(bid+ask) of a symmetric widening): mid_moves' rule says it is no return,
/ so the shape and regime measures read null for it, as for a flat 100 100 100. A real move of 1e-7 is still a return.
.qt.qf.mkt.volatility_tails.test_a_mid_one_ulp_off_is_no_return:{[t]
    j:120#0 1 0 0 1 2;
    w:update mid:0.5*bid+ask from ([] time:2026.09.17D10:00:00+1000000000*til 120;bid:(109994-1+j)%1e5;ask:(109994+1+j)%1e5);
    .qunit.assertTrue[1<count distinct `long$1e17*w`mid;"the fixture's mid does carry ulp noise"];
    .qunit.assertEquals[0#0f;.qf.mkt.vol_returns[w;::] except 0f;"every return is exactly 0"];
    .qunit.assertTrue[null .qf.mkt.vol_realised_skew[w;::];"skew"];
    .qunit.assertTrue[null .qf.mkt.vol_realised_kurt[w;::];"kurt"];
    .qunit.assertTrue[null .qf.mkt.vol_ratio_short_long[w;::];"ratio"];
    .qunit.assertTrue[null .qf.mkt.vol_abs_autocorr[w;::];"autocorrelation"];
    tiny:.qt.qf.mkt.volatility_tails.walk 1e-7*0.5 -1 2 -0.5 1 -2 1 -1 0.5 1.5 -1;
    .qunit.assertTrue[not null .qf.mkt.vol_realised_kurt[tiny;::];"a tiny real move is measured"]};
