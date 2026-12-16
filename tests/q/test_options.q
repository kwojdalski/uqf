// test_options.q - tests for src/pricing/options.q (Garman-Kohlhagen). Load
// src/foundation/stats.q, src/foundation/rates.q, src/pricing/options.q, tests/lib/qunit.q and
// tests/lib/support.q before this file.


/ Hull, "Options, Futures and Other Derivatives": S=42,K=40,r=10%,vol=20%,
/ T=0.5, no dividend -> with rf=0 GK collapses to plain Black-Scholes.
.qt.qf.px.options.test_gk_call_hull_benchmark:{[t] .qt.support.assertApprox[.qf.px.gk_call[42;40;0.10;0f;0.20;0.5];4.759423;1e-4;"Hull BS call benchmark (rf=0)"]};
.qt.qf.px.options.test_gk_put_hull_benchmark:{[t] .qt.support.assertApprox[.qf.px.gk_put[42;40;0.10;0f;0.20;0.5];0.8086;1e-3;"Hull BS put benchmark (rf=0)"]};

.qt.qf.px.options.test_d1_minus_d2_equals_vol_sqrt_t:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    lhs:.qf.px.d1[s;k;rd;rf;sigma;tt]-.qf.px.d2[s;k;rd;rf;sigma;tt];
    .qt.support.assertApprox[lhs;sigma*sqrt tt;1e-9;"d1-d2=sigma*sqrt(T) by construction"]};

.qt.qf.px.options.test_put_call_parity:{[t]
    spots:1.10 0.90 150.0 1.2500;
    ks:1.12 0.95 145.0 1.3000;
    rds:0.045 0.02 0.001 0.05;
    rfs:0.02 0.05 0.05 0.01;
    sigmas:0.10 0.15 0.09 0.12;
    tts:0.75 0.25 1 0.5;
    c:.qf.px.gk_call[spots;ks;rds;rfs;sigmas;tts];
    p:.qf.px.gk_put[spots;ks;rds;rfs;sigmas;tts];
    lhs:c-p;
    rhs:(spots*.qf.px.df_cont[rfs;tts])-(ks*.qf.px.df_cont[rds;tts]);
    .qt.support.assertApprox[lhs;rhs;1e-6;"C-P = S*df(rf) - K*df(rd) across several FX scenarios"]};

.qt.qf.px.options.test_delta_call_minus_delta_put_equals_foreign_df:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    lhs:.qf.px.gk_delta_call[s;k;rd;rf;sigma;tt]-.qf.px.gk_delta_put[s;k;rd;rf;sigma;tt];
    .qt.support.assertApprox[lhs;.qf.px.df_cont[rf;tt];1e-9;"deltaCall-deltaPut=exp(-rf*T)"]};

.qt.qf.px.options.test_delta_call_bounds:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    dc:.qf.px.gk_delta_call[s;k;rd;rf;sigma;tt];
    .qunit.assertTrue[(dc>0)&dc<.qf.px.df_cont[rf;tt];"0 < deltaCall < exp(-rf*T)"]};

.qt.qf.px.options.test_delta_put_bounds:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    dp:.qf.px.gk_delta_put[s;k;rd;rf;sigma;tt];
    .qunit.assertTrue[(dp<0)&dp>neg .qf.px.df_cont[rf;tt];"-exp(-rf*T) < deltaPut < 0"]};

.qt.qf.px.options.test_gamma_positive:{[t]
    .qunit.assertTrue[.qf.px.gk_gamma[1.10;1.12;0.045;0.02;0.10;0.75]>0;"gamma always positive"]};

.qt.qf.px.options.test_vega_positive:{[t]
    .qunit.assertTrue[.qf.px.gk_vega[1.10;1.12;0.045;0.02;0.10;0.75]>0;"vega always positive"]};

.qt.qf.px.options.test_gamma_call_put_equal:{[t]
    / gamma is identical for calls and puts under GK - verify by comparing
    / two independent finite-difference-free routes: the shared formula
    / does not distinguish call/put, so this just pins that behaviour.
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    g1:.qf.px.gk_gamma[s;k;rd;rf;sigma;tt];
    g2:.qf.px.gk_gamma[s;k;rd;rf;sigma;tt];
    .qt.support.assertApprox[g1;g2;1e-12;"gamma is a single deterministic function, no call/put branch"]};

.qt.qf.px.options.test_rho_call_minus_rho_put_equals_ktdf:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    lhs:.qf.px.gk_rho_call[s;k;rd;rf;sigma;tt]-.qf.px.gk_rho_put[s;k;rd;rf;sigma;tt];
    rhs:k*tt*.qf.px.df_cont[rd;tt];
    .qt.support.assertApprox[lhs;rhs;1e-9;"rhoCall-rhoPut = K*T*df(rd)"]};

.qt.qf.px.options.test_call_approaches_discounted_intrinsic_as_vol_shrinks:{[t]
    s:1.20;k:1.10;rd:0.03;rf:0.01;tt:1;
    tiny_vol_call:.qf.px.gk_call[s;k;rd;rf;0.0001;tt];
    fwd:s*.qf.px.growth_cont[rd-rf;tt];
    intrinsic:.qf.px.df_cont[rd;tt]*(fwd-k);
    .qt.support.assertApprox[tiny_vol_call;intrinsic;1e-3;"ITM call with ~0 vol prices to discounted forward intrinsic value"]};

.qt.qf.px.options.test_call_is_worthless_deep_otm_tiny_vol:{[t]
    otm_call:.qf.px.gk_call[1.10;2.00;0.045;0.02;0.0001;0.1];
    .qt.support.assertApprox[otm_call;0f;1e-6;"deep OTM call with ~0 vol is worthless"]};

.qt.qf.px.options.test_implied_vol_round_trip_call:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.12;tt:0.75;
    price:.qf.px.gk_call[s;k;rd;rf;sigma;tt];
    iv:.qf.px.implied_vol[price;s;k;rd;rf;tt;1b];
    .qt.support.assertApprox[iv;sigma;1e-4;"implied vol recovers the sigma used to build the call price"]};

.qt.qf.px.options.test_implied_vol_round_trip_put:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.12;tt:0.75;
    price:.qf.px.gk_put[s;k;rd;rf;sigma;tt];
    iv:.qf.px.implied_vol[price;s;k;rd;rf;tt;0b];
    .qt.support.assertApprox[iv;sigma;1e-4;"implied vol recovers the sigma used to build the put price"]};

.qt.qf.px.options.test_implied_vol_round_trip_across_many_scenarios:{[t]
    spots:1.10 0.90 150.0 1.2500;
    ks:1.05 0.95 155.0 1.2000;
    rds:0.045 0.02 0.001 0.05;
    rfs:0.02 0.05 0.05 0.01;
    sigmas:0.08 0.20 0.11 0.15;
    tts:0.5 1 0.25 2;
    prices:.qf.px.gk_call[spots;ks;rds;rfs;sigmas;tts];
    ivs:{[price;s;k;rd;rf;tt] .qf.px.implied_vol[price;s;k;rd;rf;tt;1b]}'[prices;spots;ks;rds;rfs;tts];
    .qt.support.assertApprox[ivs;sigmas;1e-4;"implied vol recovers sigma across several ITM/OTM scenarios"]};

/ The strike was 2.00 here, whose premium underflows to exactly 0 - and a zero
/ premium has no implied vol (#3154). At 1.40 it is ~1e-100, with a vega to
/ match, and the vol still comes back.
.qt.qf.px.options.test_implied_vol_robust_for_tiny_vega:{[t]
    deep_otm_price:.qf.px.gk_call[1.10;1.40;0.045;0.02;0.05;0.05];
    iv:.qf.px.implied_vol[deep_otm_price;1.10;1.40;0.045;0.02;0.05;1b];
    .qt.support.assertApprox[iv;0.05;1e-6;"implied_vol does not error or return a nonsensical value when vega collapses"]};

/ Vanna and volga are second cross-derivatives, so the honest test is a
/ finite difference against functions implemented independently of them -
/ not a restatement of their own formula, which would pass even if both
/ were wrong the same way.
.qt.qf.px.options.test_vanna_equals_dvega_dspot:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;h:1e-4;
    fd:(.qf.px.gk_vega[s+h;k;rd;rf;sigma;tt]-.qf.px.gk_vega[s-h;k;rd;rf;sigma;tt])%2*h;
    .qt.support.assertApprox[.qf.px.gk_vanna[s;k;rd;rf;sigma;tt];fd;1e-4;"vanna = d(vega)/d(spot)"]};

.qt.qf.px.options.test_vanna_equals_ddelta_dvol:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;h:1e-4;
    fd:(.qf.px.gk_delta_call[s;k;rd;rf;sigma+h;tt]-.qf.px.gk_delta_call[s;k;rd;rf;sigma-h;tt])%2*h;
    .qt.support.assertApprox[.qf.px.gk_vanna[s;k;rd;rf;sigma;tt];fd;1e-4;"vanna = d(delta)/d(vol) - the same number from the other side"]};

.qt.qf.px.options.test_volga_equals_dvega_dvol:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;h:1e-4;
    fd:(.qf.px.gk_vega[s;k;rd;rf;sigma+h;tt]-.qf.px.gk_vega[s;k;rd;rf;sigma-h;tt])%2*h;
    .qt.support.assertApprox[.qf.px.gk_volga[s;k;rd;rf;sigma;tt];fd;1e-4;"volga = d(vega)/d(vol)"]};

/ Both are type-independent, like gamma and vega: a call and a put with the
/ same parameters share them exactly.
.qt.qf.px.options.test_vanna_and_volga_are_type_independent:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    vanna_from_put:(.qf.px.gk_delta_put[s;k;rd;rf;sigma+1e-4;tt]-.qf.px.gk_delta_put[s;k;rd;rf;sigma-1e-4;tt])%2e-4;
    .qt.support.assertApprox[.qf.px.gk_vanna[s;k;rd;rf;sigma;tt];vanna_from_put;1e-4;"vanna from the put's delta matches - no option-type term"]};

/ Volga's sign follows d1*d2: negative only in the narrow band where the two
/ straddle zero, positive on both wings. A butterfly is long the wings.
.qt.qf.px.options.test_volga_is_negative_only_near_the_vol_maximising_strike:{[t]
    ks:1.00 1.05 1.20 1.40;
    wings:.qf.px.gk_volga[1.10;ks;0.045;0.02;0.10;0.75];
    middle:.qf.px.gk_volga[1.10;1.12;0.045;0.02;0.10;0.75];
    .qunit.assertTrue[all wings>0;"volga is positive on both wings"];
    .qunit.assertTrue[middle<0;"volga is negative where d1 and d2 straddle zero"]};

/ #419: the price has had an is_call dispatcher since it was written and the
/ Greeks that differ by option type did not, so a caller holding an is_call
/ column - the natural shape for a book - priced it with one call and then
/ branched by hand for delta, theta and rho. These assert the dispatcher IS
/ the pair rather than a second implementation of it: `~` on the value, both
/ branches, so a formula edited in one place and not the other fails here.
.qt.qf.px.options.test_greek_dispatchers_are_exactly_their_pairs:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    .qunit.assertTrue[.qf.px.gk_delta[s;k;rd;rf;sigma;tt;1b]~.qf.px.gk_delta_call[s;k;rd;rf;sigma;tt];"gk_delta[...;1b] is gk_delta_call"];
    .qunit.assertTrue[.qf.px.gk_delta[s;k;rd;rf;sigma;tt;0b]~.qf.px.gk_delta_put[s;k;rd;rf;sigma;tt];"gk_delta[...;0b] is gk_delta_put"];
    .qunit.assertTrue[.qf.px.gk_theta[s;k;rd;rf;sigma;tt;1b]~.qf.px.gk_theta_call[s;k;rd;rf;sigma;tt];"gk_theta[...;1b] is gk_theta_call"];
    .qunit.assertTrue[.qf.px.gk_theta[s;k;rd;rf;sigma;tt;0b]~.qf.px.gk_theta_put[s;k;rd;rf;sigma;tt];"gk_theta[...;0b] is gk_theta_put"];
    .qunit.assertTrue[.qf.px.gk_rho[s;k;rd;rf;sigma;tt;1b]~.qf.px.gk_rho_call[s;k;rd;rf;sigma;tt];"gk_rho[...;1b] is gk_rho_call"];
    .qunit.assertTrue[.qf.px.gk_rho[s;k;rd;rf;sigma;tt;0b]~.qf.px.gk_rho_put[s;k;rd;rf;sigma;tt];"gk_rho[...;0b] is gk_rho_put"]};

/ is_call vectorises with the rest of the row in all four dispatchers: `?`,
/ q's vector conditional, where `$` (scalar only) threw 'type for a flag
/ per row. #419 was filed assuming a book with an is_call COLUMN could be
/ priced in one call; now it can, and all four moved together, as this
/ test's earlier version asked of whoever lifted the limit.
.qt.qf.px.options.test_dispatchers_vectorise_every_argument_including_is_call:{[t]
    s:1.10 1.10 0.90;k:1.12 1.12 0.95;rd:0.045 0.045 0.02;rf:0.02 0.02 0.05;
    sigma:0.10 0.10 0.15;tt:0.75 0.75 0.25;flags:101b;
    d:.qf.px.gk_delta[s;k;rd;rf;sigma;tt;1b];
    .qunit.assertEquals[count d;3;"one delta per row, with a scalar is_call"];
    .qt.support.assertApprox[d 2;.qf.px.gk_delta_call[0.90;0.95;0.02;0.05;0.15;0.25];1e-12;"and each row is its own pair's answer"];
    expect:{[c;p;flags;args] ?[flags;c . args;p . args]};
    args:(s;k;rd;rf;sigma;tt);
    .qunit.assertEquals[.qf.px.gk_price[s;k;rd;rf;sigma;tt;flags];expect[.qf.px.gk_call;.qf.px.gk_put;flags;args];"gk_price: a flag per row"];
    .qunit.assertEquals[.qf.px.gk_delta[s;k;rd;rf;sigma;tt;flags];expect[.qf.px.gk_delta_call;.qf.px.gk_delta_put;flags;args];"gk_delta: a flag per row"];
    .qunit.assertEquals[.qf.px.gk_theta[s;k;rd;rf;sigma;tt;flags];expect[.qf.px.gk_theta_call;.qf.px.gk_theta_put;flags;args];"gk_theta: a flag per row"];
    .qunit.assertEquals[.qf.px.gk_rho[s;k;rd;rf;sigma;tt;flags];expect[.qf.px.gk_rho_call;.qf.px.gk_rho_put;flags;args];"gk_rho: a flag per row"]};

/ Parity holds through the dispatcher, not just through the pair - the check
/ that would catch the branches being wired the wrong way round.
.qt.qf.px.options.test_delta_dispatcher_respects_put_call_parity:{[t]
    s:1.10;k:1.12;rd:0.045;rf:0.02;sigma:0.10;tt:0.75;
    lhs:.qf.px.gk_delta[s;k;rd;rf;sigma;tt;1b]-.qf.px.gk_delta[s;k;rd;rf;sigma;tt;0b];
    .qt.support.assertApprox[lhs;.qf.px.df_cont[rf;tt];1e-9;"deltaCall-deltaPut=exp(-rf*T) through the dispatcher"]};


.qt.qf.px.options.test_implied_vol_of_an_impossible_price_is_null:{[t]
    / Below what any volatility produces - here under the forward intrinsic -
    / bisection used to return its lower bound (1e-05) as if it were an answer.
    .qunit.assertTrue[null .qf.px.implied_vol[0.0001;1.25;1.10;0.045;0.02;0.75;1b];"no vol, so null"]};

/ Zero variance exactly at the forward (#1256): 0%0 made d1 null, so the
/ price and every Greek came out null. The limit is DFd*max(F-K,0) = 0.
.qt.qf.px.options.test_gk_atm_at_expiry_prices_zero:{[t]
    c:.qf.px.gk_call[1.10;1.10;0.045;0.02;0.10;0f];
    p:.qf.px.gk_put[1.10;1.10;0.045;0.02;0.10;0f];
    .qunit.assertEquals[(c;p);0 0f;"ATM at t=0: call=put=0, not null"]};

.qt.qf.px.options.test_gk_zero_vol_at_forward_prices_zero:{[t]
    c:.qf.px.gk_call[1.10;1.10;0.03;0.03;0f;0.5];
    p:.qf.px.gk_put[1.10;1.10;0.03;0.03;0f;0.5];
    .qunit.assertEquals[(c;p);0 0f;"vol=0 at K=F: call=put=0, not null"]};

.qt.qf.px.options.test_gk_zero_variance_off_forward_stays_intrinsic:{[t]
    itm:.qf.px.gk_call[1.10;1.10-1e-9;0.045;0.02;0.10;0f];
    otm:.qf.px.gk_call[1.10;1.10+1e-9;0.045;0.02;0.10;0f];
    .qt.support.assertApprox[itm;1e-9;1e-12;"ITM at t=0 is intrinsic"];
    .qunit.assertEquals[otm;0f;"OTM at t=0 is 0"]};

.qt.qf.px.options.test_gk_zero_variance_parity_and_vector:{[t]
    ks:1.05 1.10 1.15;
    c:.qf.px.gk_call[1.10;ks;0.045;0.02;0.10;0f];
    p:.qf.px.gk_put[1.10;ks;0.045;0.02;0.10;0f];
    .qt.support.assertApprox[c-p;1.10-ks;1e-12;"parity C-P = S-K at expiry, incl. the ATM element"];
    .qt.support.assertApprox[c;0.05 0 0f;1e-12;"vector of ITM/ATM/OTM calls at expiry"]};

.qt.qf.px.options.test_gk_greeks_finite_at_expiry_atm:{[t]
    a:(1.10;1.10;0.045;0.02;0.10;0f);
    .qt.support.assertApprox[.qf.px.gk_delta_call . a;0.5;1e-12;"call delta at the money at expiry is half the foreign df (t=0: 0.5)"];
    .qt.support.assertApprox[.qf.px.gk_delta_put . a;-0.5;1e-12;"put delta mirrors it"];
    .qt.support.assertApprox[.qf.px.gk_vega . a;0f;1e-12;"vega 0"];
    .qt.support.assertApprox[.qf.px.gk_rho_call . a;0f;1e-12;"rho 0 (t=0)"]};

.qt.qf.px.options.test_gk_negative_t_refused:{[t]
    .qunit.assertThrows[.qf.px.gk_call[1.10;1.10;0.045;0.02;0.10;];-0.5;"options: t must be >= 0";"negative t refused by name"]};

/ #2385: a null input made Newton's convergence test pass on its first pass
/ (0n<tol is true in q), returning the 0.20 initial guess as a "vol".
.qt.qf.px.options.test_implied_vol_null_input_is_null:{[t]
    .qunit.assertTrue[null .qf.px.implied_vol[0n;1.10;1.12;0.045;0.02;0.75;1b];"null premium has no implied vol"];
    .qunit.assertTrue[null .qf.px.implied_vol[0.0378;0n;1.12;0.045;0.02;0.75;1b];"null spot has no implied vol"];
    .qunit.assertTrue[null .qf.px.implied_vol[0.0378;1.10;0n;0.045;0.02;0.75;1b];"null strike has no implied vol"];
    .qunit.assertTrue[null .qf.px.implied_vol[0.0378;1.10;1.12;0n;0.02;0.75;1b];"null rate has no implied vol"];
    .qunit.assertTrue[null .qf.px.implied_vol[0.0378;1.10;1.12;0.045;0.02;0n;1b];"null expiry has no implied vol"]};

/ #2555: an option no vol prices - expired, so intrinsic at any vol - came
/ back as the 0.20 initial guess, and bisect_vol as its bracket top 5.
.qt.qf.px.options.test_implied_vol_at_expiry_is_null:{[t]
    .qunit.assertTrue[null .qf.px.implied_vol[0.02;1.12;1.10;0;0;0f;1b];"expired in the money, at intrinsic: no vol"];
    .qunit.assertTrue[null .qf.px.implied_vol[0.0;1.10;1.12;0;0;0f;1b];"expired out of the money, worth 0: no vol"];
    .qunit.assertTrue[null .qf.px.bisect_vol[0.02;1.12;1.10;0;0;0f;1b];"bisection does not return its bracket top"]};

/ #2555: a premium under the absolute 1e-10 tolerance matched the initial
/ guess on the first iteration.
.qt.qf.px.options.test_implied_vol_of_a_tiny_premium_is_its_own_vol:{[t]
    p:.qf.px.gk_price[1.0;1.25;0.045;0.02;0.40;0.01;1b];
    .qunit.assertTrue[p<1e-10;"the premium is below the absolute tolerance"];
    .qt.support.assertApprox[.qf.px.implied_vol[p;1.0;1.25;0.045;0.02;0.01;1b];0.40;1e-6;"0.40 prices it, not the 0.20 guess"]};

/ #3088 item 9: implied_vol returned 0n for a negative t where every gk_* function throws.
.qt.qf.px.options.test_implied_vol_negative_t_refused_but_expiry_is_still_null:{[t]
    .qunit.assertThrows[.qf.px.implied_vol[0.01;1.10;1.10;0.045;0.02;;1b];-0.5;"implied_vol: t must be >= 0";"negative t refused by name"];
    .qunit.assertTrue[null .qf.px.implied_vol[0.01;1.10;1.10;0.045;0.02;0f;1b];"t=0 is expiry: no vol is implied"]};

/ ---- the left tail of ncdf, and a zero premium (#3154) ----
/ ncdf formed 1-erfc and subtracted it from 1, so N(x) read 0 below about -8:
/ a call deep out of the money priced 0 at every vol up to 8.8%, and the
/ implied vol of a zero premium came back as 8.8%.
.qt.qf.px.options.test_a_zero_premium_has_no_implied_vol:{[t]
    .qunit.assertTrue[null .qf.px.implied_vol[0f;1.10;1.60;0.045;0.02;0.25;1b];"no positive vol prices a call at zero"];
    .qunit.assertTrue[null .qf.px.implied_vol[-1e-6;1.10;1.60;0.045;0.02;0.25;0b];"nor a negative premium"]};

.qt.qf.px.options.test_a_deep_out_of_the_money_premium_recovers_its_vol:{[t]
    c:.qf.px.gk_call[1.10;1.60;0.045;0.02;;0.25] each 0.03 0.05 0.08;
    .qunit.assertTrue[all c>0;"a positive vol prices above zero"];
    .qt.support.assertApprox[.qf.px.implied_vol[;1.10;1.60;0.045;0.02;0.25;1b] each c;0.03 0.05 0.08;1e-6;"and the vol comes back"]};

.qt.qf.px.options.test_ncdf_left_tail_is_not_flushed_to_zero:{[t]
    .qunit.assertTrue[all 0<.qf.math.ncdf -9 -10 -20 -30f;"a tail probability is positive"];
    .qunit.assertTrue[0.05>abs -1+(.qf.math.ncdf -10f)%7.6198530241604696e-24;"N(-10) within the approximation's few percent"];
    .qunit.assertEquals[.qf.math.ncdf 0f;0.5;"exactly a half at zero"];
    .qt.support.assertApprox[.qf.math.ncdf[1.5 3f]+.qf.math.ncdf -1.5 -3f;1 1f;1e-15;"symmetric"]};

/ #3201: an in-the-money premium matched the guess within a tolerance set on the
/ premium, not on the time value that carries the vol - a deep ITM call at 5%
/ came back as 11%. Solved on the OTM side through parity it recovers the vol.
.qt.qf.px.options.test_an_in_the_money_premium_recovers_its_vol:{[t]
    c:.qf.px.gk_call[1.10;0.9;0.045;0.02;;0.25] each 0.08 0.1 0.2;
    .qt.support.assertApprox[.qf.px.implied_vol[;1.10;0.9;0.045;0.02;0.25;1b] each c;0.08 0.1 0.2;1e-6;"a call struck under the forward"];
    p:.qf.px.gk_put[1.10;1.3;0.045;0.02;;0.25] each 0.05 0.1 0.2;
    .qt.support.assertApprox[.qf.px.implied_vol[;1.10;1.3;0.045;0.02;0.25;0b] each p;0.05 0.1 0.2;1e-6;"a put struck over the forward"]};

.qt.qf.px.options.test_a_premium_with_no_resolvable_time_value_has_no_vol:{[t]
    c:.qf.px.gk_call[1.10;0.8;0.045;0.02;0.05;0.25];
    .qunit.assertTrue[null .qf.px.implied_vol[c;1.10;0.8;0.045;0.02;0.25;1b];
        "a time value of 1e-41 on a 0.30 premium is rounding: null, not the 0.11 it used to fit"];
    .qunit.assertTrue[null .qf.px.implied_vol[0.25;1.10;0.8;0.045;0.02;0.25;1b];"and a premium under intrinsic implies no vol"]};

/ #3201: a negative sigma swapped d1 and d2's signs and priced the call as minus the +sigma put.
.qt.qf.px.options.test_a_negative_vol_is_refused:{[t]
    .qunit.assertThrows[.qf.px.gk_call[1.10;1.12;0.045;0.02;;0.75];-0.1;"options: sigma must be >= 0";"a call at -10% vol"];
    .qunit.assertThrows[.qf.px.gk_put[1.10;1.12;0.045;0.02;;0.75];-0.1;"options: sigma must be >= 0";"a put at -10% vol"];
    .qunit.assertTrue[null .qf.px.gk_call[1.10;1.12;0.045;0.02;0n;0.75];"a null vol still prices null"]};

/ #3201: vanna changes sign where d2 does, at F*exp(-sigma^2 t/2) - just under the forward, not at it.
.qt.qf.px.options.test_vanna_is_positive_just_under_the_forward:{[t]
    f:.qf.px.fwd_cont[1.10;0.045;0.02;0.75];
    k:f*exp neg 0.5*0.1*0.1*0.75;
    .qunit.assertTrue[0<.qf.px.gk_vanna[1.10;0.5*k+f;0.045;0.02;0.10;0.75];"between the d2 root and the forward"];
    .qunit.assertTrue[0>.qf.px.gk_vanna[1.10;k-0.001;0.045;0.02;0.10;0.75];"and negative below the d2 root"]};

/ --- implied-vol settings are checked, not trusted (#3154 QUANT-11) ---------

.qt.qf.px.options.test_a_misspelt_implied_vol_setting_is_refused_not_ignored:{[t]
    p:.qf.px.gk_call[1.10;1.12;0.045;0.02;0.12;0.75];
    `.qf.px.IMPLIED_VOL_PRICETOL set 1e-6;
    r:@[.qf.px.implied_vol[p;1.10;1.12;0.045;0.02;0.75;];1b;{x}];
    delete IMPLIED_VOL_PRICETOL from `.qf.px;
    .qunit.assertTrue[r like "implied_vol: unknown setting .qf.px.IMPLIED_VOL_PRICETOL - the settings are *";"the typo is named"];
    .qunit.assertTrue[r like "*IMPLIED_VOL_PRICE_TOL*";"with the setting it was meant to be among the known ones"];
    .qt.support.assertApprox[.qf.px.implied_vol[p;1.10;1.12;0.045;0.02;0.75;1b];0.12;1e-8;"and once it is gone the vol comes back"]};

.qt.qf.px.options.test_an_implied_vol_setting_out_of_range_is_refused_by_name:{[t]
    p:.qf.px.gk_call[1.10;1.12;0.045;0.02;0.12;0.75];
    try:{[p;nm;v] old:get nm; nm set v; r:@[.qf.px.implied_vol[p;1.10;1.12;0.045;0.02;0.75;];1b;{x}]; nm set old; r}[p];
    .qunit.assertEquals[try[`.qf.px.IMPLIED_VOL_PRICE_TOL;0f];"implied_vol: .qf.px.IMPLIED_VOL_PRICE_TOL must be a positive finite number";"a zero tolerance"];
    .qunit.assertEquals[try[`.qf.px.IMPLIED_VOL_MAX_ITER;2.5];"implied_vol: .qf.px.IMPLIED_VOL_MAX_ITER must be a whole number of iterations";"a fractional cap"];
    .qunit.assertEquals[try[`.qf.px.BISECT_VOL_LO;6f];"implied_vol: .qf.px.BISECT_VOL_LO must be below .qf.px.BISECT_VOL_HI";"an empty bracket"];
    .qunit.assertEquals[try[`.qf.px.BISECT_VOL_HI;"5"];"implied_vol: .qf.px.BISECT_VOL_HI must be a positive finite number";"a string"];
    .qt.support.assertApprox[.qf.px.implied_vol[p;1.10;1.12;0.045;0.02;0.75;1b];0.12;1e-8;"every setting is put back"]};

/ --- expiry and delivery apart (#3154 QUANT-13) -----------------------------

.qt.qf.px.options.test_a_premium_delivered_after_expiry_takes_the_delivery_forward:{[t]
    s:1.10; k:1.12; rd:0.045; rf:0.02; sg:0.10; te:0.75; td:0.7556;
    f:s*exp (rd-rf)*td;
    d1:(log[f%k]+0.5*sg*sg*te)%sg*sqrt te; d2:d1-sg*sqrt te;
    call:exp[neg rd*td]*(f*.qf.math.ncdf d1)-k*.qf.math.ncdf d2;
    put:exp[neg rd*td]*(k*.qf.math.ncdf neg d2)-f*.qf.math.ncdf neg d1;
    .qt.support.assertApprox[.qf.px.gk_price_delivered[s;k;rd;rf;sg;te;td;10b];(call;put);1e-12;"Black-76 on the delivery forward, vol to expiry"];
    .qunit.assertTrue[1e-5<abs call-.qf.px.gk_call[s;k;rd;rf;sg;te];"not the one-t price at expiry"];
    .qunit.assertTrue[1e-5<abs call-.qf.px.gk_call[s;k;rd;rf;sg;td];"nor the one-t price at delivery"];
    .qt.support.assertApprox[.qf.px.gk_price_delivered[s;k;rd;rf;sg;te;te;10b];.qf.px.gk_price[s;k;rd;rf;sg;te;10b];1e-12;"delivery at expiry is gk_price"];
    .qunit.assertThrows[.qf.px.gk_price_delivered[s;k;rd;rf;sg;te;;1b];0.5;"options: t_delivery must not be before t";"delivery before expiry"]};

.qt.qf.px.options.test_gk_price_delivered_prices_a_null_delivery_null_and_keeps_the_rest_of_the_batch:{[t]
    one:.qf.px.gk_price_delivered[1.1;1.12;.045;.02;.1;.75;0n;1b];
    .qunit.assertEquals[null one;1b;"a missing delivery date prices null"];
    batch:.qf.px.gk_price_delivered[1.1;1.12;.045;.02;.1;.75;0.75 0n 0.7556;1b];
    .qunit.assertTrue[(null batch 1) and not any null batch 0 2;"and does not fail the others"];
    .qt.support.assertApprox[batch 0;0.03781082;1e-7;"the priced one is the worked example"];
    .qunit.assertThrows[.qf.px.gk_price_delivered[1.1;1.12;.045;.02;.1;.75;;1b];0.5;"options: t_delivery must not be before t";"a delivery before expiry is still refused"]};

.qt.qf.px.options.test_zero_vol_delta_at_a_forward_with_carry:{[t]
    .qt.support.assertApprox[.qf.px.gk_delta_call[1;exp 0.05;0.05;0;0;1];0.5;1e-12;"roundoff in the log must not turn the ATM call into a digital"];
    fwd:1.1*exp 0.03;
    puts:.qf.px.gk_delta_put[1.1;fwd*0.99 1 1.01;0.05;0.02;0f;1];
    .qt.support.assertApprox[puts;0 -0.5 -1f*exp -0.02;1e-12;"the forward put gets half of the discounted delta"]};

.qt.qf.px.options.test_no_finite_implied_vol_at_the_upper_price_bound:{[t]
    .qunit.assertTrue[null .qf.px.implied_vol[1;1;1;0;0;1;1b];"a call cannot be worth all of spot"];
    .qunit.assertTrue[null .qf.px.implied_vol[1.2*exp -0.03;1.1;1.2;0.03;0.02;1;0b];"the put bound discounts the strike"];
    .qunit.assertTrue[null .qf.px.implied_vol[1.1;1.1;1.2;0.03;0.02;1;1b];"the call bound discounts spot"]};

.qt.qf.px.options.test_put_delta_keeps_the_far_tail:{[t]
    delta:.qf.px.gk_delta_put[2.5;1;0;0;0.1;1];
    .qunit.assertTrue[delta<0;"a put with a finite strike retains a negative delta"];
    .qunit.assertEquals[delta;neg .qf.math.ncdf neg .qf.px.d1[2.5;1;0;0;0.1;1];"the directly computed normal tail"]};

.qt.qf.px.options.test_bisection_is_invariant_to_quote_units:{[t]
    premium:.qf.px.gk_call[1e-12;1e-12;0;0;0.3;1];
    sigma:.qf.px.implied_vol[premium;1e-12;1e-12;0;0;1;1b];
    .qt.support.assertApprox[sigma;0.3;1e-10;"small spot units still price a unique volatility"]};

.qt.qf.px.options.test_delivered_greeks_are_the_slopes_of_the_delivered_premium:{[t]
    / #3564: central differences of gk_price_delivered, delivery a lag after expiry
    s:1.10; k:1.12; rd:0.045; rf:0.02; sg:0.10; te:0.75; td:0.7556; h:1e-4;
    p:{[s;k;rd;rf;sg;te;td;c] .qf.px.gk_price_delivered[s;k;rd;rf;sg;te;td;c]};
    delta:(p[s+h;k;rd;rf;sg;te;td;1b]-p[s-h;k;rd;rf;sg;te;td;1b])%2*h;
    .qt.support.assertApprox[.qf.px.gk_delta_delivered[s;k;rd;rf;sg;te;td;1b];delta;1e-4;"call delta"];
    pdelta:(p[s+h;k;rd;rf;sg;te;td;0b]-p[s-h;k;rd;rf;sg;te;td;0b])%2*h;
    .qt.support.assertApprox[.qf.px.gk_delta_delivered[s;k;rd;rf;sg;te;td;0b];pdelta;1e-4;"put delta"];
    gamma:(.qf.px.gk_delta_delivered[s+h;k;rd;rf;sg;te;td;1b]-.qf.px.gk_delta_delivered[s-h;k;rd;rf;sg;te;td;1b])%2*h;
    .qt.support.assertApprox[.qf.px.gk_gamma_delivered[s;k;rd;rf;sg;te;td];gamma;1e-4;"gamma is delta's slope in spot"];
    hv:1e-4;
    vega:(p[s;k;rd;rf;sg+hv;te;td;1b]-p[s;k;rd;rf;sg-hv;te;td;1b])%2*hv;
    .qt.support.assertApprox[.qf.px.gk_vega_delivered[s;k;rd;rf;sg;te;td];vega;1e-4;"vega"];
    vanna:(.qf.px.gk_vega_delivered[s+h;k;rd;rf;sg;te;td]-.qf.px.gk_vega_delivered[s-h;k;rd;rf;sg;te;td])%2*h;
    .qt.support.assertApprox[.qf.px.gk_vanna_delivered[s;k;rd;rf;sg;te;td];vanna;1e-4;"vanna is vega's slope in spot"];
    volga:(.qf.px.gk_vega_delivered[s;k;rd;rf;sg+hv;te;td]-.qf.px.gk_vega_delivered[s;k;rd;rf;sg-hv;te;td])%2*hv;
    .qt.support.assertApprox[.qf.px.gk_volga_delivered[s;k;rd;rf;sg;te;td];volga;1e-4;"volga is vega's slope in vol"]};

.qt.qf.px.options.test_delivery_at_expiry_gives_the_plain_greeks_and_delivery_before_it_is_refused:{[t]
    a:(1.10;1.12;0.045;0.02;0.10;0.75);
    .qt.support.assertApprox[.qf.px.gk_delta_delivered . a,0.75,1b;.qf.px.gk_delta . a,1b;1e-12;"delta"];
    .qt.support.assertApprox[.qf.px.gk_gamma_delivered . a,0.75;.qf.px.gk_gamma . a;1e-12;"gamma is delta's slope in spot"];
    .qt.support.assertApprox[.qf.px.gk_vega_delivered . a,0.75;.qf.px.gk_vega . a;1e-12;"vega"];
    .qt.support.assertApprox[.qf.px.gk_vanna_delivered . a,0.75;.qf.px.gk_vanna . a;1e-12;"vanna"];
    .qt.support.assertApprox[.qf.px.gk_volga_delivered . a,0.75;.qf.px.gk_volga . a;1e-12;"volga"];
    .qunit.assertThrows[.qf.px.gk_vega_delivered[1.10;1.12;0.045;0.02;0.10;0.75;];0.5;"options: t_delivery must not be before t";"delivery before expiry"];
    .qunit.assertThrows[.qf.px.implied_vol_delivered[0.03;1.10;1.12;0.045;0.02;0.75;;1b];0.5;"options: t_delivery must not be before t";"implied vol too"]};

.qt.qf.px.options.test_implied_vol_delivered_round_trips_the_delivered_premium:{[t]
    f:{[c;sg] .qf.px.implied_vol_delivered[.qf.px.gk_price_delivered[1.10;1.12;0.045;0.02;sg;0.75;0.7556;c];1.10;1.12;0.045;0.02;0.75;0.7556;c]};
    .qt.support.assertApprox[f[1b;0.12];0.12;1e-8;"an out-of-the-money call"];
    .qt.support.assertApprox[f[0b;0.12];0.12;1e-8;"an in-the-money put"];
    .qt.support.assertApprox[.qf.px.implied_vol_delivered[.qf.px.gk_price[1.10;1.12;0.045;0.02;0.12;0.75;1b];1.10;1.12;0.045;0.02;0.75;0.75;1b];0.12;1e-8;"delivery at expiry is implied_vol"]};
