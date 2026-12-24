// test_risk.q - tests for src/portfolio/risk.q. Load src/foundation/stats.q, src/portfolio/risk.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


.qt.qf.port.risk.test_pip_value_known:{[t] .qt.support.assertApprox[.qf.port.pip_value[1000000;10000];100f;1e-9;"1,000,000 notional, 10000 pip factor -> 100 per pip"]};
.qt.qf.port.risk.test_pip_value_jpy_pip_factor:{[t] .qt.support.assertApprox[.qf.port.pip_value[1000000;100];10000f;1e-9;"JPY-style pip factor of 100"]};

.qt.qf.port.risk.test_pnl_long_profit:{[t] .qt.support.assertApprox[.qf.port.pnl[1000000;1.1000;1.1050;1];5000f;1e-9;"long, price up -> profit"]};
.qt.qf.port.risk.test_pnl_long_loss:{[t] .qt.support.assertApprox[.qf.port.pnl[1000000;1.1000;1.0950;1];-5000f;1e-9;"long, price down -> loss"]};
.qt.qf.port.risk.test_pnl_short_profit:{[t] .qt.support.assertApprox[.qf.port.pnl[1000000;1.1000;1.0950;-1];5000f;1e-9;"short, price down -> profit"]};
.qt.qf.port.risk.test_pnl_short_loss:{[t] .qt.support.assertApprox[.qf.port.pnl[1000000;1.1000;1.1050;-1];-5000f;1e-9;"short, price up -> loss"]};
.qt.qf.port.risk.test_pnl_zero_when_price_unchanged:{[t] .qt.support.assertApprox[.qf.port.pnl[1000000;1.1000;1.1000;1];0f;1e-9;"no price move -> no P&L"]};
.qt.qf.port.risk.test_pnl_refuses_a_side_other_than_one_or_minus_one:{[t] {[s] .qunit.assertThrows[.qf.port.pnl[1000000;1.1000;1.1050;];s;"pnl: side must be 1 or -1, got 1 other";"side ",-3!s]} each 0 2 0N};
.qt.qf.port.risk.test_pnl_zero_notional:{[t] .qt.support.assertApprox[.qf.port.pnl[0;1.1000;1.1050;1];0f;1e-9;"zero notional -> zero P&L regardless of move"]};

.qt.qf.port.risk.test_carry_return_known:{[t] .qt.support.assertApprox[.qf.port.carry_return[1.10;1.1050];0.004545455;1e-6;"(1.1050-1.10)/1.10"]};
.qt.qf.port.risk.test_carry_return_zero_when_flat:{[t] .qt.support.assertApprox[.qf.port.carry_return[1.10;1.10];0f;1e-9;"forward=spot -> zero carry"]};
.qt.qf.port.risk.test_carry_pnl_known:{[t] .qt.support.assertApprox[.qf.port.carry_pnl[1000000;1.10;1.1050];5000f;1e-6;"notional * (fwd-spot)"]};

.qt.qf.port.risk.test_carry_pnl_consistent_with_carry_return:{[t]
    notional:1000000; spot:1.2500; fwd:1.2620;
    lhs:.qf.port.carry_pnl[notional;spot;fwd];
    rhs:notional*.qf.port.carry_return[spot;fwd]*spot;
    .qt.support.assertApprox[lhs;rhs;1e-6;"carry_pnl = notional*carry_return*spot identity"]};

.qt.qf.port.risk.test_var_parametric_zero_at_fifty_percent_confidence:{[t] .qt.support.assertApprox[.qf.port.var_parametric[1000000;0.10;1;0.5];0f;1e-6;"inv_ncdf(0.5)=0 -> zero VaR at 50% confidence"]};

.qt.qf.port.risk.test_var_parametric_known_example:{[t]
    expected:1000000*0.10*sqrt[1%252]*1.644854;
    .qt.support.assertApprox[.qf.port.var_parametric[1000000;0.10;1%252;0.95];expected;1e-2;"1-day 95% VaR on 1mm notional, 10% annual vol"]};

.qt.qf.port.risk.test_var_parametric_scales_with_sqrt_time:{[t]
    notional:1000000; vol:0.12; confidence:0.99;
    var_one_year:.qf.port.var_parametric[notional;vol;1;confidence];
    var_four_years:.qf.port.var_parametric[notional;vol;4;confidence];
    .qt.support.assertApprox[var_four_years;2*var_one_year;1e-6;"VaR scales with sqrt(t): 4y VaR = 2x 1y VaR"]};

.qt.qf.port.risk.test_var_parametric_scales_linearly_with_notional:{[t]
    var_small:.qf.port.var_parametric[1000000;0.10;1;0.95];
    var_large:.qf.port.var_parametric[2000000;0.10;1;0.95];
    .qt.support.assertApprox[var_large;2*var_small;1e-6;"VaR scales linearly with notional"]};

.qt.qf.port.risk.test_var_parametric_higher_confidence_is_larger_var:{[t]
    var95:.qf.port.var_parametric[1000000;0.10;1;0.95];
    var99:.qf.port.var_parametric[1000000;0.10;1;0.99];
    .qunit.assertTrue[var99>var95;"99% VaR must exceed 95% VaR for the same book"]};

/ Deterministic historical P&L series: -100, -99, ..., 98, 99 (200 outcomes)
.qt.qf.port.risk.test_var_historical95:{[t]
    pnl_series:-100+til 200;
    .qt.support.assertApprox[.qf.port.var_historical[pnl_series;0.95];90f;1e-9;"5th percentile of a known series"]};

/ The documented sign behaviour, pinned. The docstring used to promise "a
/ positive loss estimate" while the function returns the negation of the
/ percentile outcome, so an all-profitable series yields a negative "loss"
/ (bugfinder, #182). The docstring was corrected rather than the arithmetic,
/ which makes this the test that holds the two together.
.qt.qf.port.risk.test_var_historical_is_not_moved_by_floating_point_rounding:{[t]
    / (1-0.9)*10 is 0.9999999999999998; floor gave rank 0, the single worst
    / loss (10), where the 90% rank of ten outcomes is the next one (9).
    .qunit.assertEquals[.qf.port.var_historical[neg 1+til 10;0.9];9;"90% of ten outcomes: the 9, not the 10"];
    .qunit.assertEquals[.qf.port.var_historical[neg 1+til 20;0.95];19;"and the case rounding already got right still does"]};

.qt.qf.port.risk.test_var_historical_is_negative_when_the_percentile_is_a_gain:{[t]
    pnl_series:100+til 200;
    .qt.support.assertApprox[.qf.port.var_historical[pnl_series;0.95];-110f;1e-9;
        "a series that never loses at the 5th percentile reports a negative loss, not zero"]};

.qt.qf.port.risk.test_var_historical_ignores_null_outcomes:{[t]
    / asc sorts nulls first, so they stood in for the worst losses (#807).
    p:`float$-50+til 100;
    .qunit.assertEquals[.qf.port.var_historical[p;0.95];45f;"the clean series"];
    .qunit.assertEquals[.qf.port.var_historical[p,3#0n;0.95];45f;"three nulls no longer overstate it as 48"];
    .qunit.assertEquals[.qf.port.var_historical[(6#0n),p;0.95];45f;"six or more no longer make it null"]};

.qt.qf.port.risk.test_var_historical_refuses_a_series_with_no_outcome:{[t]
    .qunit.assertThrows[.qf.port.var_historical[;0.95];3#0n;
        "var_historical: no non-null P&L outcome*";"all null"];
    .qunit.assertThrows[.qf.port.var_historical[;0.95];`float$();
        "var_historical: no non-null P&L outcome*";"empty"]};

.qt.qf.port.risk.test_var_historical99:{[t]
    pnl_series:-100+til 200;
    .qt.support.assertApprox[.qf.port.var_historical[pnl_series;0.99];98f;1e-9;"1st percentile of a known series"]};

.qt.qf.port.risk.test_var_historical_monotonic_in_confidence:{[t]
    pnl_series:-100+til 200;
    var90:.qf.port.var_historical[pnl_series;0.90];
    var95:.qf.port.var_historical[pnl_series;0.95];
    var99:.qf.port.var_historical[pnl_series;0.99];
    .qunit.assertTrue[(var99>=var95)&(var95>=var90);"VaR is non-decreasing as confidence increases"]};

.qt.qf.port.risk.test_var_historical_all_losses_worse_case:{[t]
    / every outcome a loss of exactly 50 -> VaR must be exactly 50 at any confidence
    pnl_series:50#-50;
    .qt.support.assertApprox[.qf.port.var_historical[pnl_series;0.95];50f;1e-9;"uniform -50 loss series gives VaR=50 regardless of confidence"]};

/ #2380: an unknown quantity is not flat - apply_fill read 0n as flat and
/ closed the whole position on it.
.qt.qf.port.risk.test_is_flat_is_false_for_null:{[t]
    .qunit.assertFalse[.qf.port.is_flat 0n;"an unknown quantity is not flat"];
    .qunit.assertEquals[.qf.port.is_flat 0 0n 1e-12 1f;1010b;"a list keeps nulls out of flat too"]};

/ #2431: the percentile index was clamped into range, so 95 (meant as 95%)
/ silently returned the worst outcome and -3 the best.
.qt.qf.port.risk.test_var_historical_refuses_a_percentage_confidence:{[t]
    pat:"var_historical: confidence must be strictly between 0 and 1*";
    .qunit.assertThrows[.qf.port.var_historical[-100+til 200;];95;pat;"95 is not a confidence level"];
    .qunit.assertThrows[.qf.port.var_historical[-100+til 200;];0f;pat;"nor is 0"];
    .qunit.assertThrows[.qf.port.var_historical[-100+til 200;];1f;pat;"nor is 1"];
    .qunit.assertThrows[.qf.port.var_historical[-100+til 200;];0n;pat;"nor a null"]};

/ #3088 items 9 and 10: a negative t was silent (sqrt of it is null) and a bad confidence named inv_ncdf.
.qt.qf.port.risk.test_var_parametric_refuses_a_negative_t_and_names_itself_for_a_bad_confidence:{[t]
    .qunit.assertThrows[.qf.port.var_parametric[1000000;0.10;;0.95];-0.1;"var_parametric: t must be >= 0";"negative t"];
    {[c] .qunit.assertThrows[.qf.port.var_parametric[1000000;0.10;0.1;];c;"var_parametric: confidence must be at least 0.5 and below 1, e.g. 0.95";"confidence ",string c]} each 0 1 95f};

/ #3201: below 0.5 the normal quantile is negative, so the "positive loss estimate" came back as a gain.
.qt.qf.port.risk.test_var_parametric_refuses_a_confidence_under_a_half:{[t]
    {[c] .qunit.assertThrows[.qf.port.var_parametric[1000000;0.10;1%252;];c;"var_parametric: confidence must be at least 0.5 and below 1, e.g. 0.95";"confidence ",string c]} each 0.05 0.3 0.4999};

/ #3266: the absolute 1e-9 floor is under float rounding at desk sizes -
/ 100000000.1+200000000.2-300000000.3 is -6e-8 - so a closed position read
/ open. The netted test scales with what was netted.
.qt.qf.port.risk.test_flat_scales_with_the_quantities_netted:{[t]
    residue:(100000000.1+200000000.2)-300000000.3;
    .qunit.assertFalse[.qf.port.is_flat residue;"the absolute floor alone calls the residue open"];
    .qunit.assertTrue[.qf.port.is_flat_netted[residue;300000000.3];"netted from 3e8, it is residue"];
    .qunit.assertFalse[.qf.port.is_flat_netted[0.01;300000000.3];"a cent of a 3e8 netting is still a holding"];
    .qunit.assertTrue[.qf.port.is_flat_netted[0.1+0.2-0.3;0.3];"small sizes keep the absolute floor"];
    .qunit.assertFalse[.qf.port.is_flat_netted[0n;1e8];"a null is unknown, not flat"]};

/ #3266 (#807): a negative vol returned a negative "loss", a null vol or null t a null one.
.qt.qf.port.risk.test_var_parametric_refuses_a_negative_or_null_vol_and_a_null_horizon:{[t]
    .qunit.assertThrows[.qf.port.var_parametric[1000000;;1%252;0.95];-0.10;"var_parametric: vol must be a non-negative*";"a negative vol"];
    .qunit.assertThrows[.qf.port.var_parametric[1000000;;1%252;0.95];0n;"var_parametric: vol must be a non-negative*";"a null vol"];
    .qunit.assertThrows[.qf.port.var_parametric[1000000;0.10;;0.95];0n;"var_parametric: t is null*";"a null horizon"];
    .qunit.assertEquals[.qf.port.var_parametric[1000000;0f;1%252;0.95];0f;"a zero vol is no risk, not an error"]};

.qt.qf.port.risk.test_pnl_widens_ints_before_multiplying:{[t]
    .qunit.assertEquals[.qf.port.pnl[1000000000i;100i;105i;1i];5000000000;"the five-point gain exceeds the int range"];
    .qunit.assertEquals[.qf.port.pnl[1000000000i;100i;105 95i;-1i];-5000000000 5000000000;"short positions keep the sign of each move"]};

.qt.qf.port.risk.test_var_separates_an_exact_percentile_from_its_neighbours:{[t]
    p:-100 -1 0 1 2 3 4 5 6 7f;
    .qunit.assertEquals[.qf.port.var_historical[p;0.90000000005];100f;"above 90% selects the worst loss"];
    .qunit.assertEquals[.qf.port.var_historical[p;0.9];1f;"90% itself selects the next loss"];
    .qunit.assertEquals[.qf.port.var_historical[p;0.89999999995];1f;"below 90% retains that loss"];
    .qunit.assertEquals[.qf.port.var_historical[neg 1+til 100;0.07];7;"0.07 times 100 rounds just above seven"]};

/ #3538 QL-4: a null notional returned a null VaR, which drops out of every sum and reads inside a limit.
.qt.qf.port.risk.test_var_parametric_refuses_a_null_notional:{[t]
    .qunit.assertThrows[.qf.port.var_parametric[;0.10;1%252;0.95];0n;"var_parametric: notional is null*";"a null notional"];
    .qunit.assertThrows[.qf.port.var_parametric[;0.10;1%252;0.95];1000000 0n;"var_parametric: notional is null*";"a null in a vector"];
    / hand: 1e6 * 0.10 * sqrt(1/252) * 1.6448536 = 10361.6
    .qt.support.assertApprox[.qf.port.var_parametric[-1000000;0.10;1%252;0.95];10361.6;1e-1;"a real notional is unaffected"]};

.qt.qf.port.risk.test_carry_pnl_on_int_quotes_does_not_wrap_at_32_bits:{[t]
    / 1e6 * (19000-16000) = 3e9, past an int's 2.1e9
    .qunit.assertEquals[.qf.port.carry_pnl[1000000i;16000i;19000i];3000000000j;"promoted, as pnl is"]};
