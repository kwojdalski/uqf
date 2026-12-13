// test_rates.q - tests for src/foundation/rates.q. Load src/foundation/rates.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


.qt.qf.px.rates.test_growth_simple_zero_rate:{[t] .qt.support.assertApprox[.qf.px.growth_simple[0f;5];1f;1e-9;"no rate -> no growth"]};
.qt.qf.px.rates.test_growth_simple_zero_time:{[t] .qt.support.assertApprox[.qf.px.growth_simple[0.05;0f];1f;1e-9;"no time -> no growth"]};
.qt.qf.px.rates.test_growth_simple_known:{[t] .qt.support.assertApprox[.qf.px.growth_simple[0.05;1];1.05;1e-9;"5% for 1y simple"]};
.qt.qf.px.rates.test_growth_cont_zero_rate:{[t] .qt.support.assertApprox[.qf.px.growth_cont[0f;5];1f;1e-9;"no rate -> no growth"]};
.qt.qf.px.rates.test_growth_cont_known:{[t] .qt.support.assertApprox[.qf.px.growth_cont[0.05;1];1.051271;1e-6;"5% for 1y continuous"]};

.qt.qf.px.rates.test_df_simple_known:{[t] .qt.support.assertApprox[.qf.px.df_simple[0.05;1];0.952381;1e-6;"1/1.05"]};
.qt.qf.px.rates.test_df_cont_known:{[t] .qt.support.assertApprox[.qf.px.df_cont[0.05;1];0.9512294;1e-6;"exp(-0.05)"]};
.qt.qf.px.rates.test_df_cont_zero_time:{[t] .qt.support.assertApprox[.qf.px.df_cont[0.07;0f];1f;1e-9;"no time -> no discounting"]};
.qt.qf.px.rates.test_df_simple_zero_time:{[t] .qt.support.assertApprox[.qf.px.df_simple[0.07;0f];1f;1e-9;"no time -> no discounting"]};

.qt.qf.px.rates.test_df_simple_inverts_growth_simple:{[t]
    rs:0.01 0.03 0.05 0.10;
    ts:0.25 0.5 1 2;
    .qt.support.assertApprox[.qf.px.df_simple[rs;ts]*.qf.px.growth_simple[rs;ts];1+(0*rs);1e-9;"df*growth=1 (simple) across several rate/tenor pairs"]};

.qt.qf.px.rates.test_df_cont_inverts_growth_cont:{[t]
    rs:0.01 0.03 0.05 0.10;
    ts:0.25 0.5 1 2;
    .qt.support.assertApprox[.qf.px.df_cont[rs;ts]*.qf.px.growth_cont[rs;ts];1+(0*rs);1e-9;"df*growth=1 (continuous) across several rate/tenor pairs"]};

.qt.qf.px.rates.test_simple_to_cont_known:{[t] .qt.support.assertApprox[.qf.px.simple_to_cont[0.05;1];0.04879016;1e-6;"ln(1.05)"]};

.qt.qf.px.rates.test_simple_to_cont_round_trip:{[t]
    rs:0.005 0.02 0.05 0.08 0.15;
    ts:0.1 0.5 1 2 5;
    cont_rates:.qf.px.simple_to_cont[rs;ts];
    .qt.support.assertApprox[.qf.px.cont_to_simple[cont_rates;ts];rs;1e-6;"cont_to_simple(simple_to_cont(r))=r round trip"]};

.qt.qf.px.rates.test_simple_cont_equivalent_growth:{[t]
    r:0.06; tt:1.5;
    cont_r:.qf.px.simple_to_cont[r;tt];
    .qt.support.assertApprox[.qf.px.growth_cont[cont_r;tt];.qf.px.growth_simple[r;tt];1e-6;"converted cont rate gives the same growth factor as the original simple rate"]};

/ t->0 limit of both conversions is r itself (#1256), not the null 0%0.
.qt.qf.px.rates.test_simple_cont_conversions_at_t_zero_return_r:{[t]
    .qunit.assertEquals[.qf.px.simple_to_cont[0.05;0f];0.05;"simple_to_cont at t=0"];
    .qunit.assertEquals[.qf.px.cont_to_simple[0.05;0f];0.05;"cont_to_simple at t=0"];
    .qt.support.assertApprox[.qf.px.simple_to_cont[0.05 0.05;0 1f];0.05 0.04879016;1e-7;"vector t mixing 0 and 1"]};

/ #3088 item 9: a negative t priced silently in the discount factors.
.qt.qf.px.rates.test_discount_factors_refuse_a_negative_year_fraction:{[t]
    .qunit.assertThrows[.qf.px.df_simple[0.05;];-1f;"df_simple: t must be >= 0";"simple discount factor, negative t"];
    .qunit.assertThrows[.qf.px.df_cont[0.05;];-1f;"df_cont: t must be >= 0";"continuous discount factor, negative t"];
    .qt.support.assertApprox[.qf.px.df_simple[0.05;1];0.952381;1e-6;"a positive t still discounts"]};

.qt.qf.px.rates.test_short_periods_retain_the_annual_rate:{[t]
    terms:0 1e-15 1e-12 1f;
    .qt.support.assertApprox[.qf.px.simple_to_cont[0.05;terms];0.05 0.05 0.04999999999999875 0.048790164169432;1e-14;"tiny simple growth"];
    .qt.support.assertApprox[.qf.px.cont_to_simple[0.05;terms];0.05 0.05 0.05000000000000125 0.051271096376024;1e-14;"tiny continuous growth"];
    .qt.support.assertApprox[.qf.px.cont_to_simple[-0.03;1e-15];-0.03;1e-15;"negative rates too"];
    .qunit.assertTrue[null .qf.px.simple_to_cont[0.05;0n];"a missing term is still missing"]};
