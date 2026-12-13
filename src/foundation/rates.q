/ rates.q - discount/growth factors and compounding conversions.
/ t is a year fraction (see daycount.q), r a decimal annual rate (0.05 = 5%).
/ .

\d .

/ Simple-compounding growth factor.
/ @param r decimal annual rate
/ @param t year fraction
/ @return 1+r*t
/ @eg .qf.px.growth_simple[0.05;1]  -> 1.05
.qf.px.growth_simple:{[r;t] 1+(r*t)};

/ Continuous-compounding growth factor.
/ @param r decimal annual rate
/ @param t year fraction
/ @return exp(r*t)
/ @eg .qf.px.growth_cont[0.05;1]  -> 1.051271
.qf.px.growth_cont:{[r;t] exp[r*t]};

/ Simple-compounding discount factor.
/ @param r decimal annual rate
/ @param t year fraction
/ @return 1/(1+r*t)
/ @throws error naming df_simple when t is negative
/ @eg .qf.px.df_simple[0.05;1]  -> 0.952381
.qf.px.df_simple:{[r;t] .qf.util.require_year_fraction[`df_simple;t]; 1%.qf.px.growth_simple[r;t]};

/ Continuous-compounding discount factor.
/ @param r decimal annual rate
/ @param t year fraction
/ @return exp(-r*t)
/ @throws error naming df_cont when t is negative
/ @eg .qf.px.df_cont[0.05;1]  -> 0.9512294
.qf.px.df_cont:{[r;t] .qf.util.require_year_fraction[`df_cont;t]; exp[neg r*t]};

/ Convert a simple-compounded rate to the equivalent continuously
/ compounded rate over the same period t.
/ @param r simple decimal annual rate
/ @param t year fraction
/ @return the continuously compounded rate with the same growth over t
/ @eg .qf.px.simple_to_cont[0.05;1]  -> 0.04879016
/ At t=0 the growth is 1 over a zero period; the t->0 limit is r itself, returned
/ rather than the null 0%0 (? not $: t may be a vector).
.qf.px.simple_to_cont:{[r;t]
    / Near zero, log(1+x)/x loses the interest when 1+x rounds to 1.
    / Its cubic expansion has a next term below 2e-17 for |x| < 1e-4.
    x:r*t;
    ratio:.qf.math.horner_eval[(-0.25;1%3;-0.5;1f);x];
    ?[1e-4>abs x;r*ratio;log[.qf.px.growth_simple[r;t]]%t]};

/ Convert a continuously compounded rate to the equivalent simple rate
/ over the same period t.
/ @param r continuously compounded decimal annual rate
/ @param t year fraction
/ @return the simple rate with the same growth over t
/ @eg .qf.px.cont_to_simple[0.04879016;1]  -> 0.05
/ At t=0 returns r, the t->0 limit, rather than the null 0%0.
.qf.px.cont_to_simple:{[r;t]
    / (exp(x)-1)/x through the cubic term avoids subtracting nearly equal values.
    x:r*t;
    ratio:.qf.math.horner_eval[(1%24;1%6;0.5;1f);x];
    ?[1e-4>abs x;r*ratio;(.qf.px.growth_cont[r;t]-1)%t]};

\d .
