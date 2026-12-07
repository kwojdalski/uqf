// test_volatility_realised.q - tests for src/market_data/volatility_realised.q, measures 1-14 of #3064. Every value is
// worked by hand in the comment above it; the shared fixtures are in test_volatility.q.

/ The window of mids 100 101 100 101 100 one second apart: four log returns, +a -a +a -a, a = ln 1.01 = 0.009950330853.
.qt.qf.mkt.volatility_realised.zigzag:{[] .qt.qf.mkt.volatility.book 100 101 100 101 100f}

/ The window whose log returns are exactly 0.01 0.02 -0.01 (mids 100*exp of the cumulated returns 0 0.01 0.03 0.02).
.qt.qf.mkt.volatility_realised.three:{[] .qt.qf.mkt.volatility.book 100f*exp 0 0.01 0.03 0.02}

/ The same with a fourth return of 0.01.
.qt.qf.mkt.volatility_realised.four:{[] .qt.qf.mkt.volatility.book 100f*exp 0 0.01 0.03 0.02 0.03}

.qt.qf.mkt.volatility_realised.test_rv_is_the_root_sum_of_squared_log_returns:{[t]
    / four returns of size a: sqrt(4 a^2) = 2a = 0.019900661706
    .qt.support.assertApprox[enlist .qf.mkt.vol_rv[.qt.qf.mkt.volatility_realised.zigzag[];::];enlist 0.019900661706;1e-11;"2a"];
    / the ported realised_vol case (#3051): the grid reads 100 100 100 101 101 101 100.5, moves ln(101/100) and ln(100.5/101)
    w:([] time:2026.09.17D09:59:50.000000000 2026.09.17D10:00:10.000000000 2026.09.17D10:00:20.000000000;mid:100 101 100.5);
    p:`step`start`end!(0D00:00:05;2026.09.17D10:00:00.000000000;2026.09.17D10:00:30.000000000);
    want:sqrt ((log 101%100) xexp 2)+((log 100.5%101) xexp 2);
    .qt.support.assertApprox[enlist .qf.mkt.vol_rv[w;p];enlist want;1e-12;"the root of the two moves' squares"];
    / the value the segmentation feature has always had: 1e4 * the root = bps
    .qt.support.assertApprox[enlist 1e4*.qf.mkt.vol_rv[w;p];enlist 1e4*want;1e-8;"in bps"]};

.qt.qf.mkt.volatility_realised.test_rv_of_a_constant_mid_is_zero_and_of_a_single_book_or_an_unpriced_window_is_null:{[t]
    .qunit.assertEquals[.qf.mkt.vol_rv[.qt.qf.mkt.volatility.book 100 100 100 100f;::];0f;"a mid that never moves"];
    .qunit.assertTrue[null .qf.mkt.vol_rv[.qt.qf.mkt.volatility.book enlist 100f;::];"one book is one grid instant: no return"];
    .qunit.assertTrue[null .qf.mkt.vol_rv[.qt.qf.mkt.volatility.book 0n 0n 0n;::];"all-null mids"];
    / the segmentation case: a window from before the book to the instant, the book in force at the start is the base
    w:([] time:enlist 2026.09.17D09:59:50.000000000;mid:enlist 100f);
    p:`step`start`end!(0D00:00:01;2026.09.17D10:00:00.000000000;2026.09.17D10:00:03.000000000);
    .qunit.assertEquals[.qf.mkt.vol_rv[w;p];0f;"one old book, a flat window"]};

.qt.qf.mkt.volatility_realised.test_signature_is_rv_at_its_own_step_and_a_ladder_of_steps_is_the_signature_plot:{[t]
    w:.qt.qf.mkt.volatility.book 100 101 100 101 100 101 100 101 100 101 100f;
    / 1s sampling reads ten returns of size a: sqrt(10) a; 2s sampling reads five zero returns... the mids at even seconds are all 100
    .qt.support.assertApprox[enlist .qf.mkt.vol_signature[w;enlist[`step]!enlist 0D00:00:01];enlist (sqrt 10f)*log 1.01;1e-12;"1 second"];
    .qunit.assertEquals[.qf.mkt.vol_signature[w;enlist[`step]!enlist 0D00:00:02];0f;"2 seconds sees none of the bounce: the signature plot's noise signal"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_signature[w;enlist[`step]!enlist 0D00:00:01];enlist .qf.mkt.vol_rv[w;::];1e-15;"rv's default step is 1s"];
    .qunit.assertEquals[(.qf.mkt.vol_measures`signature)[`defaults]`step;0D00:00:05;"5 seconds by default"]};

.qt.qf.mkt.volatility_realised.test_bipower_is_pi_over_two_times_the_sum_of_adjacent_absolute_return_products:{[t]
    / |r| = a four times: three adjacent products a^2 each: sqrt((pi/2) 3 a^2) = a sqrt(3 pi / 2) = 0.0216002157
    .qt.support.assertApprox[enlist .qf.mkt.vol_bipower[.qt.qf.mkt.volatility_realised.zigzag[];::];enlist 0.021600215666;1e-11;"a sqrt(3pi/2)"];
    / a single jump in a flat window carries no bipower: returns 0 ln1.1 0
    jumpy:.qt.qf.mkt.volatility.book 100 100 110 110f;
    .qunit.assertEquals[.qf.mkt.vol_bipower[jumpy;::];0f;"every adjacent product has a zero in it"];
    .qunit.assertTrue[null .qf.mkt.vol_bipower[.qt.qf.mkt.volatility.book 100 101f;::];"one return has no neighbour"]};

.qt.qf.mkt.volatility_realised.test_minrv_and_medrv_use_their_scaling_constants:{[t]
    z:.qt.qf.mkt.volatility_realised.zigzag[];
    / MinRV: n=4, the min of each adjacent pair is a: three terms a^2; (pi/(pi-2)) (4/3) 3 a^2 = 4 pi a^2/(pi-2); sqrt = 0.0330131428
    .qt.support.assertApprox[enlist .qf.mkt.vol_minrv[z;::];enlist 0.033013142828;1e-11;"a sqrt(4pi/(pi-2))"];
    / MedRV: n=4, the median of each of the two triples is a; (pi/(6-4 sqrt3+pi)) (4/2) 2 a^2 = 4 a^2 pi/2.21339...; sqrt = 0.0237090165
    .qt.support.assertApprox[enlist .qf.mkt.vol_medrv[z;::];enlist 0.023709016468;1e-11;"the median estimator"];
    / MinRV and MedRV shrug off one jump the realised variance does not: returns 0 0 b 0 0 with b = ln 1.1
    spike:.qt.qf.mkt.volatility.book 100 100 100 110 110 110f;
    .qunit.assertEquals[.qf.mkt.vol_medrv[spike;::];0f;"the median of every triple of returns is zero"];
    .qunit.assertEquals[.qf.mkt.vol_minrv[spike;::];0f;"the min of every pair is zero"];
    .qunit.assertTrue[null .qf.mkt.vol_medrv[.qt.qf.mkt.volatility.book 100 101 100f;::];"two returns are too few for a triple"];
    .qunit.assertTrue[null .qf.mkt.vol_minrv[.qt.qf.mkt.volatility.book 100 101f;::];"one return is too few for a pair"]};

.qt.qf.mkt.volatility_realised.test_jump_is_the_floored_excess_of_the_realised_over_the_bipower_variation:{[t]
    / returns 0 b 0, b = ln 1.1 = 0.0953101798: rv variance b^2 = 0.00908403, bipower 0, so the jump is b^2
    .qt.support.assertApprox[enlist .qf.mkt.vol_jump[.qt.qf.mkt.volatility.book 100 100 110 110f;::];enlist 0.009084030374;1e-12;"all of the variance is jump"];
    / the zigzag: rv variance 4 a^2 < bipower variance 3 (pi/2) a^2 = 4.71 a^2: floored at zero
    .qunit.assertEquals[.qf.mkt.vol_jump[.qt.qf.mkt.volatility_realised.zigzag[];::];0f;"no negative jump"];
    .qunit.assertEquals[.qf.mkt.vol_jump[.qt.qf.mkt.volatility.book 100 100 100f;::];0f;"flat"];
    .qunit.assertTrue[null .qf.mkt.vol_jump[.qt.qf.mkt.volatility.book 100 101f;::];"one return"]};

.qt.qf.mkt.volatility_realised.test_semivariances_split_the_realised_variance_by_the_sign_of_the_return:{[t]
    z:.qt.qf.mkt.volatility_realised.zigzag[];
    / two up returns and two down, each a^2 = 9.9007e-05: each side 2 a^2 = 1.98018e-04
    .qt.support.assertApprox[enlist .qf.mkt.vol_semivar_up[z;::];enlist 2f*(log 1.01) xexp 2;1e-15;"two up moves"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_semivar_down[z;::];enlist 2f*(log 1.01) xexp 2;1e-15;"two down moves"];
    / returns 0.01 0.02 -0.01: up 0.0001+0.0004 = 0.0005, down 0.0001; together rv^2 = 0.0006
    w:.qt.qf.mkt.volatility_realised.three[];
    .qt.support.assertApprox[enlist .qf.mkt.vol_semivar_up[w;::];enlist 0.0005;1e-15;"up"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_semivar_down[w;::];enlist 0.0001;1e-15;"down"];
    .qt.support.assertApprox[enlist (.qf.mkt.vol_semivar_up[w;::])+.qf.mkt.vol_semivar_down[w;::];enlist (.qf.mkt.vol_rv[w;::]) xexp 2;1e-15;"up + down = the realised variance"]};

.qt.qf.mkt.volatility_realised.test_the_parzen_kernel_weights_and_the_realised_kernel:{[t]
    / k(0)=1, k(.5)=1-6/4+6/8=0.25 from both branches, k(1)=0
    .qt.support.assertApprox[.qf.mkt.vol_parzen 0 0.25 0.5 0.75 1f;1 0.71875 0.25 0.03125 0f;1e-15;"1-6x^2+6x^3 to a half, 2(1-x)^3 beyond"];
    / returns 0.01 0.02 -0.01: g0 = 0.0006; g1 = 0.01*0.02 + 0.02*(-0.01) = 0; g2 = 0.01*(-0.01) = -0.0001
    / H=1: weight k(0)=1: 0.0006 + 2*(1*0) = 0.0006
    w:.qt.qf.mkt.volatility_realised.three[];
    .qt.support.assertApprox[enlist .qf.mkt.vol_kernel[w;enlist[`bandwidth]!enlist 1];enlist sqrt 0.0006;1e-12;"H=1"];
    / H=2: weights k(0)=1, k(1/2)=0.25: 0.0006 + 2*(1*0 + 0.25*(-0.0001)) = 0.00055
    .qt.support.assertApprox[enlist .qf.mkt.vol_kernel[w;enlist[`bandwidth]!enlist 2];enlist sqrt 0.00055;1e-12;"H=2"];
    .qunit.assertTrue[null .qf.mkt.vol_kernel[w;enlist[`bandwidth]!enlist 3];"a bandwidth not below the number of returns"];
    .qunit.assertEquals[.qf.mkt.vol_kernel[.qt.qf.mkt.volatility_realised.zigzag[];enlist[`bandwidth]!enlist 1];0f;"a negative estimate is floored: 4a^2 - 6a^2 < 0"]};

.qt.qf.mkt.volatility_realised.test_tsrv_subtracts_the_noise_bias_estimated_from_the_one_lag_variance:{[t]
    / returns 0.01 0.02 -0.01, levels 0 0.01 0.03 0.02, K=2: two-lag differences 0.03 and 0.01, squares 0.0009+0.0001=0.001, / K = 0.0005;
    / nbar = (n-K+1)/K = (3-2+1)/2 = 1; bias = (nbar/n) rv = (1/3) 0.0006 = 0.0002; TSRV = 0.0005-0.0002 = 0.0003
    .qt.support.assertApprox[enlist .qf.mkt.vol_tsrv[.qt.qf.mkt.volatility_realised.three[];enlist[`k]!enlist 2];enlist sqrt 0.0003;1e-12;"0.0003"];
    .qunit.assertTrue[null .qf.mkt.vol_tsrv[.qt.qf.mkt.volatility_realised.three[];enlist[`k]!enlist 4];"fewer returns than the slow scale"];
    / with K=1 the two scales coincide and the estimator is rv - rv = 0 whatever the path: refused, not 0 (#3200)
    .qunit.assertThrows[{[w] .qf.mkt.vol_tsrv[w;enlist[`k]!enlist 1]};.qt.qf.mkt.volatility_realised.three[];"vol_tsrv: param k must be a whole number, at least 2";"K=1 cancels itself"]};

.qt.qf.mkt.volatility_realised.test_preaveraged_rv_weights_the_returns_and_subtracts_the_noise_term:{[t]
    / returns 0.01 0.02 -0.01 0.01 (n=4), k_n=3: g(1/3)=g(2/3)=1/3; rbar_i = (r_(i+1)+r_(i+2))/3 for i=0..2 (n-k+2=3 terms)
    /   = 0.03/3, 0.01/3, 0 -> sum of squares 0.0001 + 0.0000111111 = 0.000111111
    / psi2 = (1/3)(1/9+1/9) = 2/27, psi1 = 3 (1/9+0+1/9) = 2/3; theta^2 = k^2/n = 9/4
    / signal = (4/3) 0.000111111/(psi2 k = 2/9) = 0.00066667; noise = (psi1/(theta^2 psi2)) (sum r^2/(2n)) = 4 * 0.0007/8 = 0.00035
    / result sqrt(0.00066667 - 0.00035) = sqrt(0.000316667) = 0.0177951304
    .qt.support.assertApprox[enlist .qf.mkt.vol_preavg[.qt.qf.mkt.volatility_realised.four[];enlist[`k_n]!enlist 3];enlist 0.017795130420;1e-10;"k_n = 3"];
    / k_n from theta: ceil(0.5 sqrt 4) = 1 is below 2: not enough averaging to run
    .qunit.assertTrue[null .qf.mkt.vol_preavg[.qt.qf.mkt.volatility_realised.four[];::];"theta*sqrt(n) rounds to 1: null"];
    .qunit.assertTrue[null .qf.mkt.vol_preavg[.qt.qf.mkt.volatility_realised.four[];enlist[`k_n]!enlist 9];"k_n above the number of returns"];
    / the default, on 39 returns: k_n = ceil(0.5 sqrt 39) = 4, the same as passing it
    big:.qt.qf.mkt.volatility.rich_book[];
    .qunit.assertEquals[.qf.mkt.vol_preavg[big;::];.qf.mkt.vol_preavg[big;enlist[`k_n]!enlist 4];"k_n = ceil(theta sqrt n)"]};

.qt.qf.mkt.volatility_realised.test_quarticity_is_n_over_three_times_the_sum_of_fourth_powers:{[t]
    / four returns of size a: (4/3) 4 a^4 = (16/3) a^4 = 5.228159e-08 with a^4 = 9.80199e-09
    a:log 1.01;
    .qt.support.assertApprox[enlist .qf.mkt.vol_quarticity[.qt.qf.mkt.volatility_realised.zigzag[];::];enlist (16f%3f)*a xexp 4;1e-20;"16 a^4 / 3"];
    .qunit.assertEquals[.qf.mkt.vol_quarticity[.qt.qf.mkt.volatility.book 100 100f;::];0f;"flat"]};

.qt.qf.mkt.volatility_realised.test_tick_rv_samples_by_rows_not_by_the_calendar:{[t]
    / rows at 0s 5s 6s with mids 100 101 100: two returns a, -a: sqrt(2) a = 0.0140722
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*0 5 6;mid:100 101 100f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_tick_rv[w;::];enlist (sqrt 2f)*log 1.01;1e-12;"every row"];
    / the calendar grid on 1s sees the same three books as 7 instants: 100 x5, 101, 100: also two moves here, but over a different clock
    / every second row reads rows 0 and 2: 100 and 100
    .qunit.assertEquals[.qf.mkt.vol_tick_rv[w;enlist[`every]!enlist 2];0f;"rows 0 and 2 only"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_rv[w;enlist[`every]!enlist 3];"a single sampled row"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_rv[1#w;::];"below min_obs"]};

.qt.qf.mkt.volatility_realised.test_volume_rv_samples_by_traded_size:{[t]
    / prices 100 101 100 sizes 1 1 1, bucket 1: the first trade opens, closes at every trade: returns 0, a, -a: sqrt(2) a
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*0 1 2;price:100 101 100f;size:1 1 1f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_volume_rv[w;enlist[`bucket]!enlist 1f];enlist (sqrt 2f)*log 1.01;1e-12;"bucket 1"];
    / bucket 2: one bucket, opened at 100 and closed at the second trade, 101 - one return, not none (#3388)
    .qt.support.assertApprox[enlist .qf.mkt.vol_volume_rv[w;enlist[`bucket]!enlist 2f];enlist log 1.01;1e-12;"one bucket is one return"];
    / a window's size, 3, in buckets of 1.5: opens at 100, closes at running size 1.5 (row 1) and 3 (row 2): 100 -> 101 -> 100
    .qt.support.assertApprox[enlist .qf.mkt.vol_volume_rv[w;enlist[`bucket]!enlist 1.5f];enlist (sqrt 2f)*log 1.01;1e-12;"a bucket of 1.5"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_volume_rv[w;::]};w;"vol_volume_rv: param bucket must be a positive number*";"the bucket is required"]};

.qt.qf.mkt.volatility_realised.test_the_bipower_of_pure_noise_does_not_exceed_the_realised_variance_by_more_than_pi_over_two:{[t]
    / a property over a deterministic zigzag of random-looking sizes: bipower variance <= (pi/2) rv variance, since
    / |r_i||r_(i-1)| <= (r_i^2 + r_(i-1)^2)/2 and every square is counted at most twice
    mids:100f*exp sums 0.001*(-1 1 2 -3 1 -1 4 -2 2 -1 3 -4 1 1 -2 2 -3 5 -1 1)%1f;
    w:.qt.qf.mkt.volatility.book mids;
    rv:.qf.mkt.vol_rv[w;::];
    bp:.qf.mkt.vol_bipower[w;::];
    .qunit.assertTrue[(bp*bp)<=(.qf.mkt.vol_pi%2f)*(rv*rv)*1.000000001;"bipower variance <= (pi/2) rv variance"];
    .qunit.assertTrue[(.qf.mkt.vol_jump[w;::])<=rv*rv;"the jump is part of the realised variance"]};

/ ---- params out of range throw, whatever the window's length ----

.qt.qf.mkt.volatility_realised.test_kernel_tsrv_and_preavg_refuse_an_out_of_range_param_instead_of_returning_null:{[t]
    short:.qt.qf.mkt.volatility.book enlist 100f;
    long:.qt.qf.mkt.volatility.rich_book[];
    kernel:{[w] .qf.mkt.vol_kernel[w;enlist[`bandwidth]!enlist 0]};
    .qunit.assertThrows[kernel;short;"vol_kernel: param bandwidth must be a whole number, at least 1";"bandwidth 0, one row"];
    .qunit.assertThrows[kernel;long;"vol_kernel: param bandwidth must be a whole number, at least 1";"bandwidth 0, forty rows (was null)"];
    tsrv:{[w] .qf.mkt.vol_tsrv[w;enlist[`k]!enlist 0]};
    .qunit.assertThrows[tsrv;short;"vol_tsrv: param k must be a whole number, at least 2";"k 0, one row"];
    .qunit.assertThrows[tsrv;long;"vol_tsrv: param k must be a whole number, at least 2";"k 0, forty rows (was null)"];
    preavg:{[w] .qf.mkt.vol_preavg[w;enlist[`k_n]!enlist 1]};
    .qunit.assertThrows[preavg;short;"vol_preavg: param k_n must be a whole number, at least 2";"k_n 1, one row"];
    .qunit.assertThrows[preavg;long;"vol_preavg: param k_n must be a whole number, at least 2";"k_n 1, forty rows (was null)"];
    theta:{[w] .qf.mkt.vol_preavg[w;enlist[`theta]!enlist 0f]};
    .qunit.assertThrows[theta;short;"vol_preavg: param theta must be a positive number (a null is refused)";"theta 0 with k_n left to it, one row"];
    .qunit.assertThrows[theta;long;"vol_preavg: param theta must be a positive number*";"theta 0, forty rows"];
    / a valid k_n makes theta irrelevant, and a k_n above the number of returns is still a null, not a refusal
    .qunit.assertTrue[not null .qf.mkt.vol_preavg[long;`k_n`theta!(3;0f)];"theta is not read when k_n is stated"];
    .qunit.assertTrue[null .qf.mkt.vol_preavg[long;enlist[`k_n]!enlist 500];"a k_n above the returns is a null"]};

.qt.qf.mkt.volatility_realised.test_a_whole_number_param_refuses_a_fraction:{[t]
    / #3265: bandwidth 2.5, k 2.5 and k_n 2.5 were rounded and measured as 3 (or 2).
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 9; mid:100f*exp 0 0.01 0.03 0.02 0.035 0.01 0.02 0.04 0.03);
    .qunit.assertThrows[{[w] .qf.mkt.vol_kernel[w;enlist[`bandwidth]!enlist 2.5]};w;"vol_kernel: param bandwidth must be a whole number, at least 1";"bandwidth"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_tsrv[w;enlist[`k]!enlist 2.5]};w;"vol_tsrv: param k must be a whole number, at least 2";"k"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_preavg[w;enlist[`k_n]!enlist 2.5]};w;"vol_preavg: param k_n must be a whole number, at least 2";"k_n"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_tick_rv[w;enlist[`every]!enlist 1.5]};w;"vol_tick_rv: param every must be a whole number, at least 1";"every"];
    .qunit.assertEquals[.qf.mkt.vol_kernel[w;enlist[`bandwidth]!enlist 3f];.qf.mkt.vol_kernel[w;enlist[`bandwidth]!enlist 3];"an integral float is still a whole number"]};
