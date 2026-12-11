// test_volatility_cross.q - tests for src/market_data/volatility_cross.q, measures 43-46 of #3064. Values are worked by
// hand in the comment above each; the shared fixtures are in test_volatility.q.

/ One series of a cross window: `label`s rows a second apart from 10:00:00 reading the mids.
.qt.qf.mkt.volatility_cross.series:{[label;mids]
    n:count mids;
    ([] time:2026.09.17D10:00:00.000000000+1000000000*til n; mid:`float$mids; venue:n#label)}

/ The mids that make log returns r: 100 * exp of their cumulative sum.
.qt.qf.mkt.volatility_cross.walk:{[r] 100f*exp 0f,sums r}

/ Several series in one window, ordered by time as a window is.
.qt.qf.mkt.volatility_cross.stack:{[parts] `time xasc raze parts}

/ A cross window every measure can run on: venues A and B of one walk, B a hundredth above, and a series each side of REF.
.qt.qf.mkt.volatility_cross.rich:{[]
    steps:0 1 2 1 0 -1 0 1 3 2;
    ref:100f+0.25f*20#steps;
    other:100f+0.25f*20#reverse steps;
    w:.qt.qf.mkt.volatility_cross.stack(.qt.qf.mkt.volatility_cross.series[`REF;ref];.qt.qf.mkt.volatility_cross.series[`X;other];.qt.qf.mkt.volatility_cross.series[`Y;ref+other-100f]);
    update bid:mid-0.005,ask:mid+0.005 from w}

/ The window and params each measure of this file runs on in the generic registry tests (test_volatility.q finds this).
.qt.qf.mkt.volatility_cross.fixtures:{[]
    w:.qt.qf.mkt.volatility_cross.rich[];
    pair:select from w where venue in `REF`X;
    `venue_dispersion`venue_crossing`beta_residual`basket_vol!((w;(::));(w;(::));(pair;enlist[`reference]!enlist `REF);(w;(::)))}

.qt.qf.mkt.volatility_cross.test_the_cross_measures_are_registered_on_the_cross_input:{[t]
    names:`venue_dispersion`venue_crossing`beta_residual`basket_vol;
    .qunit.assertEquals[`symbol$();names except (key .qf.mkt.vol_measures)`name;"measures 43-46 are registered"];
    .qunit.assertEquals[(.qf.mkt.vol_measures each names)`input;4#`cross;"on the cross input"];
    .qunit.assertEquals[(.qf.mkt.vol_measures each names)`unit;`bps`ratio`vol`vol;"each in its unit"];
    .qunit.assertTrue[all `venue in/: (.qf.mkt.vol_measures each names)`needs;"every one needs the venue column"]};

.qt.qf.mkt.volatility_cross.test_venue_dispersion_is_the_cross_venue_deviation_of_the_mid_in_bps:{[t]
    / A 99 and B 101 at both instants: sdev(99,101) = sqrt 2, mean 100: 1e4 sqrt(2) / 100 = 141.4214 bps
    w:.qt.qf.mkt.volatility_cross.stack(.qt.qf.mkt.volatility_cross.series[`A;99 99];.qt.qf.mkt.volatility_cross.series[`B;101 101]);
    .qt.support.assertApprox[enlist .qf.mkt.vol_venue_dispersion[w;::];enlist 100f*sqrt 2f;1e-12;"99 against 101"];
    / B starts a second late: the first instant has one venue and is left out, the second has both - the same answer
    v:.qt.qf.mkt.volatility_cross.stack(.qt.qf.mkt.volatility_cross.series[`A;99 99];1_ update time:time+1000000000 from .qt.qf.mkt.volatility_cross.series[`B;101 101]);
    .qt.support.assertApprox[enlist .qf.mkt.vol_venue_dispersion[v;::];enlist 100f*sqrt 2f;1e-12;"an instant with one venue does not count"];
    .qunit.assertEquals[.qf.mkt.vol_venue_dispersion[.qt.qf.mkt.volatility_cross.stack(.qt.qf.mkt.volatility_cross.series[`A;99 99];.qt.qf.mkt.volatility_cross.series[`B;99 99]);::];0f;"agreeing venues"];
    .qunit.assertTrue[null .qf.mkt.vol_venue_dispersion[.qt.qf.mkt.volatility_cross.series[`A;99 99 99];::];"one venue has nothing to disagree with"];
    .qunit.assertThrows[{.qf.mkt.vol_venue_dispersion[([] time:2#2026.09.17D10:00:00.000000000;mid:99 101f;venue:"ab");::]};();"vol_venue_dispersion: column venue must be a symbol column, plain or enumerated";"a venue that is not a symbol"]};

.qt.qf.mkt.volatility_cross.test_venue_crossing_is_the_share_of_instants_where_one_bid_is_above_anothers_ask:{[t]
    / A quotes 99.9/100.0 throughout; B quotes 100.1/100.2 at 10:00:00 (its bid is above A's ask: crossed) and
    / 99.95/100.05 at 10:00:01 (not): one of two instants
    a:([] time:2026.09.17D10:00:00.000000000+1000000000*0 1; bid:99.9 99.9; ask:100 100f; venue:`A`A);
    b:([] time:2026.09.17D10:00:00.000000000+1000000000*0 1; bid:100.1 99.95; ask:100.2 100.05; venue:`B`B);
    .qunit.assertEquals[.qf.mkt.vol_venue_crossing[`time xasc a,b;::];0.5;"one of two instants crossed"];
    / a venue's own bid above its own ask is not a disagreement between venues: A 100.1/100.0 against B 99.0/101.0
    own:([] time:2026.09.17D10:00:00.000000000+1000000000*0 0 1 1; bid:100.1 99.0 100.1 99.0; ask:100.0 101.0 100.0 101.0; venue:`A`B`A`B);
    .qunit.assertEquals[.qf.mkt.vol_venue_crossing[own;::];0f;"a crossed book of one venue alone"];
    .qunit.assertTrue[null .qf.mkt.vol_venue_crossing[a;::];"one venue: no instant with two"]};

.qt.qf.mkt.volatility_cross.test_beta_residual_is_the_vol_left_after_the_reference_is_regressed_out:{[t]
    / reference returns b = .01 -.01 .01 -.01; target a = 2 b + e with e = .001 .001 -.001 -.001 (mean 0, orthogonal to b):
    / beta = 2 and the residual is e, sqrt(4 * 1e-6) = 0.002
    b:0.01 -0.01 0.01 -0.01;
    e:0.001 0.001 -0.001 -0.001;
    w:.qt.qf.mkt.volatility_cross.stack(.qt.qf.mkt.volatility_cross.series[`REF;.qt.qf.mkt.volatility_cross.walk b];.qt.qf.mkt.volatility_cross.series[`X;.qt.qf.mkt.volatility_cross.walk (2f*b)+e]);
    .qt.support.assertApprox[enlist .qf.mkt.vol_beta_residual[w;enlist[`reference]!enlist `REF];enlist 0.002;1e-10;"the idiosyncratic part"];
    / a target that is exactly 2x the reference has no residual
    v:.qt.qf.mkt.volatility_cross.stack(.qt.qf.mkt.volatility_cross.series[`REF;.qt.qf.mkt.volatility_cross.walk b];.qt.qf.mkt.volatility_cross.series[`X;.qt.qf.mkt.volatility_cross.walk 2f*b]);
    .qt.support.assertApprox[enlist .qf.mkt.vol_beta_residual[v;enlist[`reference]!enlist `REF];enlist 0f;1e-10;"fully explained"];
    / three series: the target must be named, and then the other series is ignored
    three:.qt.qf.mkt.volatility_cross.stack(w;.qt.qf.mkt.volatility_cross.series[`Y;.qt.qf.mkt.volatility_cross.walk 0.05 -0.05 0.05 -0.05]);
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;enlist[`reference]!enlist `REF]};three;"vol_beta_residual: param target must name the series to measure - the window holds 2 series besides the reference";"an ambiguous target"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_beta_residual[three;`reference`target!(`REF;`X)];enlist 0.002;1e-10;"the named target"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;::]};w;"vol_beta_residual: param reference must name the reference series in the venue column";"no reference named"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;enlist[`reference]!enlist `BTC]};w;"vol_beta_residual: param reference BTC is not among the window's venue labels: REF, X";"a reference the window lacks"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;`reference`target!(`REF;`Z)]};w;"vol_beta_residual: param target Z is not a series of the window other than the reference";"a target the window lacks"];
    / a reference that never moves cannot be regressed on
    flat:.qt.qf.mkt.volatility_cross.stack(.qt.qf.mkt.volatility_cross.series[`REF;5#100f];.qt.qf.mkt.volatility_cross.series[`X;.qt.qf.mkt.volatility_cross.walk b]);
    .qunit.assertTrue[null .qf.mkt.vol_beta_residual[flat;enlist[`reference]!enlist `REF];"a flat reference"]};

.qt.qf.mkt.volatility_cross.test_basket_vol_interpolates_between_the_root_sum_of_squares_and_the_sum_of_vols_by_the_correlation:{[t]
    a:0.01 -0.01 0.01 -0.01;
    s:{[a;b] .qt.qf.mkt.volatility_cross.stack(.qt.qf.mkt.volatility_cross.series[`A;.qt.qf.mkt.volatility_cross.walk a];.qt.qf.mkt.volatility_cross.series[`B;.qt.qf.mkt.volatility_cross.walk b])}[a];
    / each series has s = sqrt(4 * 1e-4) = 0.02, equal weights 1/2. Uncorrelated (b = .01 .01 -.01 -.01, corr 0): variance
    / = 0 + 1 * (0.25*4e-4 + 0.25*4e-4) = 2e-4: 0.01414214
    .qt.support.assertApprox[enlist .qf.mkt.vol_basket_vol[s 0.01 0.01 -0.01 -0.01;::];enlist sqrt 2e-4;1e-12;"rho 0"];
    / the same series twice (rho 1): (0.5*0.02 + 0.5*0.02)^2 = 4e-4: 0.02
    .qt.support.assertApprox[enlist .qf.mkt.vol_basket_vol[s a;::];enlist 0.02;1e-12;"rho 1"];
    / opposite series (rho -1): -1 * 4e-4... (sum w s)^2 = 4e-4 so -4e-4, own = 2 * 2e-4 = 4e-4: 0
    .qt.support.assertApprox[enlist .qf.mkt.vol_basket_vol[s neg a;::];enlist 0f;1e-6;"rho -1 cancels"];
    / all the weight on one series is that series' vol whatever the correlation
    .qt.support.assertApprox[enlist .qf.mkt.vol_basket_vol[s 0.01 0.01 -0.01 -0.01;enlist[`weights]!enlist `A`B!1 0f];enlist 0.02;1e-12;"a basket of one"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_basket_vol[w;enlist[`weights]!enlist enlist[`A]!enlist 1f]};s a;"vol_basket_vol: param weights omit B";"weights that omit a series"];
    .qunit.assertTrue[null .qf.mkt.vol_basket_vol[.qt.qf.mkt.volatility_cross.series[`A;.qt.qf.mkt.volatility_cross.walk a];::];"one series is not a basket"]};

.qt.qf.mkt.volatility_cross.test_the_cross_measures_are_one_float_below_min_obs_null_and_refuse_a_missing_column:{[t]
    names:`venue_dispersion`venue_crossing`beta_residual`basket_vol;
    fx:.qt.qf.mkt.volatility_cross.fixtures[] names;
    via:{[n;f] .qf.mkt.vol_measure[n;f 0;f 1]}'[names;fx];
    direct:{[n;f] value[(.qf.mkt.vol_measures n)`fn][f 0;f 1]}'[names;fx];
    .qunit.assertEquals[distinct type each via;enlist -9h;"one float atom each"];
    .qunit.assertEquals[via;direct;"dispatcher == direct"];
    .qunit.assertEquals[names where null via;`symbol$();"none null on a window that supports it"];
    thin:{[n;f] .qf.mkt.vol_measure[n;(((.qf.mkt.vol_measures n)`min_obs)-1)#f 0;f 1]}'[names;fx];
    .qunit.assertEquals[names where not null thin;`symbol$();"null one row below min_obs"];
    .qunit.assertThrows[{.qf.mkt.vol_measure[`venue_dispersion;([] time:enlist 2026.09.17D10:00:00.000000000;mid:enlist 1f);::]};();"vol_venue_dispersion: w is missing required column(s) venue";"no venue column"];
    .qunit.assertThrows[{.qf.mkt.vol_measure[`venue_crossing;([] time:enlist 2026.09.17D10:00:00.000000000;mid:enlist 1f;venue:enlist `A);::]};();"vol_venue_crossing: w is missing required column(s) bid, ask";"no quotes"]};

/ ---- params and labels are checked against the window before any null, however short it is ----

.qt.qf.mkt.volatility_cross.test_the_cross_measures_refuse_a_bad_param_or_label_on_a_window_too_short_for_the_null:{[t]
    w:.qt.qf.mkt.volatility_cross.rich[];
    one:1#select from w where venue=`REF;
    / the venue column must be a symbol column, on every cross measure
    flat:update venue:1 from one;
    .qunit.assertThrows[{[w] .qf.mkt.vol_venue_dispersion[w;::]};flat;"vol_venue_dispersion: column venue must be a symbol column, plain or enumerated";"dispersion, one row"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_venue_crossing[w;::]};flat;"vol_venue_crossing: column venue must be a symbol column, plain or enumerated";"crossing, one row"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_basket_vol[w;::]};flat;"vol_basket_vol: column venue must be a symbol column, plain or enumerated";"basket, one row"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;enlist[`reference]!enlist `REF]};flat;"vol_beta_residual: column venue must be a symbol column, plain or enumerated";"beta residual, one row"];
    / the reference and the target, against the labels the window holds
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;::]};one;"vol_beta_residual: param reference must name the reference series in the venue column";"no reference, one row"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;enlist[`reference]!enlist `BTC]};one;"vol_beta_residual: param reference BTC is not among the window's venue labels: REF";"a reference the window lacks, one row"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;enlist[`reference]!enlist `REF]};one;"vol_beta_residual: param target must name the series to measure - the window holds 0 series besides the reference";"no series besides the reference, one row"];
    two:select from w where venue in `REF`X;
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;`reference`target!(`REF;`Z)]};1#two;"vol_beta_residual: param target Z is not a series*";"a target the window lacks, one row"];
    / the basket's weights
    .qunit.assertThrows[{[w] .qf.mkt.vol_basket_vol[w;enlist[`weights]!enlist 1 2f]};one;"vol_basket_vol: param weights must be a dictionary of venue label -> weight";"weights that are not a dictionary, one row"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_basket_vol[w;enlist[`weights]!enlist (enlist `REF)!enlist `a]};one;"vol_basket_vol: param weights must hold numbers";"weights that are not numbers, one row"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_basket_vol[w;enlist[`weights]!enlist (enlist `X)!enlist 1f]};one;"vol_basket_vol: param weights omit REF";"weights that omit the window's label, one row (was null)"];
    / the common grid's step
    .qunit.assertThrows[{[w] .qf.mkt.vol_venue_crossing[w;enlist[`step]!enlist 0D]};one;"vol_venue_crossing: param step must be a positive timespan";"a zero step, one row"]};

.qt.qf.mkt.volatility_cross.test_a_venue_that_went_quiet_stops_counting_after_max_age:{[t]
    / #3200: venue A quotes once at 10:00:00 and goes quiet; B quotes every second, drifting up 1% over ten minutes.
    / A's one mid was carried to every instant, so the window read as two venues ever further apart (35 bps) and
    / crossed 98% of the time. A quote older than max_age (5s) is not a quote: only the first five seconds have two
    / venues, B at 100 + i/600 against A at 100.
    n:600;
    b:100f+(til n)%600;
    w:`time xasc ([] time:2026.09.17D10:00:00.000000000,2026.09.17D10:00:00.000000000+1000000000*til n; mid:100f,b; venue:`A,n#`B);
    w:update bid:mid-0.01, ask:mid+0.01 from w;
    / instants 0..5: A is 0..5 seconds old; the dispersion of (100; 100 + i/600) is 1e4 * (i/600)/sqrt 2 / mean
    i:til 6;
    expected:avg 1e4*((i%600)%sqrt 2f)%100f+0.5*i%600;
    .qt.support.assertApprox[enlist .qf.mkt.vol_venue_dispersion[w;::];enlist expected;1e-9;"only the instants A was fresh at"];
    .qunit.assertEquals[.qf.mkt.vol_venue_crossing[w;::];0f;"never crossed while both quoted"];
    / a max_age as long as the window carries A to the end, as before
    .qunit.assertTrue[30f<.qf.mkt.vol_venue_dispersion[w;enlist[`max_age]!enlist 0D01];"an hour's max_age keeps A in"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_venue_dispersion[w;enlist[`max_age]!enlist 0D]};w;"vol_venue_dispersion: param max_age must be a positive timespan";"a zero max_age"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_venue_crossing[w;enlist[`max_age]!enlist 0D]};w;"vol_venue_crossing: param max_age must be a positive timespan";"a zero max_age"]};

.qt.qf.mkt.volatility_cross.test_beta_residual_and_basket_vol_drop_a_series_that_went_silent:{[t]
    / #3265: a target that stops quoting after 10 seconds was carried at its last mid to the window's end, a run of zero returns.
    / Under max_age (5 seconds by default) it has no mid once its last is older, so the window measures as its overlap does.
    tt:2026.09.17D10:00:00.000000000+1000000000*til 60;
    ref:100f*exp sums 0.001*sin 1.3*til 60;
    x:100f*exp sums 0.002*cos 0.7*til 60;
    silent:`time xasc ([] time:tt,10#tt; mid:ref,10#x; venue:(60#`REF),10#`X);
    overlap:select from silent where time<tt 15;
    p:enlist[`reference]!enlist `REF;
    .qunit.assertEquals[.qf.mkt.vol_beta_residual[silent;p];.qf.mkt.vol_beta_residual[overlap;p];"beta_residual: the silent series' carried mids are not returns"];
    .qunit.assertEquals[.qf.mkt.vol_basket_vol[silent;::];.qf.mkt.vol_basket_vol[overlap;::];"basket_vol likewise"];
    .qunit.assertTrue[(.qf.mkt.vol_beta_residual[silent;`reference`max_age!(`REF;0D01)])<>.qf.mkt.vol_beta_residual[silent;p];"an hour's max_age carries it, as before"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_beta_residual[w;`reference`max_age!(`REF;0D)]};silent;"vol_beta_residual: param max_age must be a positive timespan";"a zero max_age"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_basket_vol[w;enlist[`max_age]!enlist 0D]};silent;"vol_basket_vol: param max_age must be a positive timespan";"basket too"]};

.qt.qf.mkt.volatility_cross.test_basket_vol_refuses_a_null_or_infinite_weight:{[t]
    / #3265: a weight of 0w or 0n passed the type check and made the basket infinite or null.
    b:([] time:2026.09.17D10:00:00.000000000+1000000000*0 1 2 3 0 1 2 3; mid:100 101 102 103 100 99 98 97f; venue:`A`A`A`A`B`B`B`B);
    run:{[b;wts] .qf.mkt.vol_basket_vol[b;enlist[`weights]!enlist `A`B!wts]}[b];
    .qunit.assertThrows[run;0.5 0w;"vol_basket_vol: param weights must be finite";"an infinite weight"];
    .qunit.assertThrows[run;0n 1f;"vol_basket_vol: param weights must not hold a null";"a null weight"];
    .qunit.assertTrue[not null run 0.5 0.5;"finite weights measure"]};

/ #3401 MKTDATA3-14: a venue column read from an HDB is an enumerated symbol
/ column (20h), and was refused as "not a symbol column".
.qt.qf.mkt.volatility_cross.test_an_enumerated_venue_column_reads_as_its_symbols:{[t]
    w:([] time:2026.09.17D10:00:00+1000000000*0 0 1 1 2 2; mid:100 100.1 101 101.05 100 100.02; venue:`A`B`A`B`A`B);
    .qt.fixture.venue_domain:`symbol$();
    we:update venue:`.qt.fixture.venue_domain?venue from w;
    .qunit.assertEquals[type we`venue;20h;"the fixture is enumerated"];
    .qunit.assertEquals[.qf.mkt.vol_venue_dispersion[we;::];.qf.mkt.vol_venue_dispersion[w;::];"the same as the plain symbols"]};

/ #3401 PEACHQ3-6: three identical series cancel in the basket variance, and
/ the float noise left (1.5e-11 on KDB-X, 0 on PeachQ) decided the value.
.qt.qf.mkt.volatility_cross.test_a_basket_whose_terms_cancel_has_a_vol_of_exactly_zero:{[t]
    n:60; i:til n;
    w:([] time:2026.09.17D10:00:00+1000000000*i; mid:1.1*1.0001 xexp i; venue:n#`A`B`C);
    .qunit.assertEquals[.qf.mkt.vol_basket_vol[w;::];0f;"0 on every interpreter"]};

.qt.qf.mkt.volatility_cross.test_a_zero_ask_placeholder_is_not_a_crossed_market:{[t]
    w:([] time:2026.09.17D10:00:00+0D00:00:01*til 4; venue:`a`b`a`b; bid:4#1f; ask:1.1 0 1.1 0);
    .qunit.assertEquals[.qf.mkt.vol_venue_crossing[w;::];0n;"venue b's zero ask is no quote: only one venue quotes both sides"];
    both:([] time:2026.09.17D10:00:00+0D00:00:01*til 4; venue:`a`b`a`b; bid:4#1f; ask:1.1 1.1 1.1 1.1);
    .qunit.assertEquals[.qf.mkt.vol_venue_crossing[both;::];0f;"two real quotes that do not cross"]};
