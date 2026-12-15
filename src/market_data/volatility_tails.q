/ volatility_tails.q - the tail and regime measures, 47-50 of #3064 plus the two regime ratios (.qf.mkt): the SHAPE
/ of the return distribution (skew, kurtosis, the furthest the mid strays), whether volatility clusters, and how
/ the volatility of now compares with the volatility of the window. The contract (w, p, units, the registry) is
/ volatility.q's; the returns are vol_returns' calendar returns, the same every other measure reads.
/ .
/ References: Amaya, Christoffersen, Jacobs, Vasquez (2015), J. Financial Economics 118 (realised skewness and
/ kurtosis from intraday returns, normalised by the realised variance); Ding, Granger, Engle (1993), J. Empirical
/ Finance 1 (the autocorrelation of absolute returns, volatility clustering); the ratio of a short to a long
/ volatility is the standard regime indicator (Corsi 2009, J. Financial Econometrics 7, for the horizons), and the
/ volatility of volatility is the dispersion of sub-window realised volatilities (Barndorff-Nielsen, Veraart 2012).

\d .

/ The log returns of a window's mid on the calendar grid with the instant each is earned at (the later of its two
/ instants): the same sampling as vol_returns, kept with its time.
/ @param w a window with time and mid
/ @param q the merged params, holding step, start and end
/ @return a table time, r
/ @private
.qf.mkt.vol_timed_returns:{[w;q]
    g:.qf.mkt.vol_grid_span[w;q`start;q`end;q`step];
    k:select time, mid from g where .qf.mkt.vol_is_price mid;
    / "f"$: PeachQ's deltas of an empty float vector is () (#1047, #3401)
    ([] time:1_ k`time; r:"f"$1_ deltas log k`mid)};

/ Realised skewness: the third standardised moment of the intraday returns, positive when the big moves are up.
/ Formula: sqrt(n) * sum r^3 / (sum r^2)^(3/2) (Amaya et al. 2015).
/ @param w a window with time and mid
/ @param p step, start and end as for vol_rv
/ @return one float (ratio), null with fewer than three returns or no variation
/ @eg .qf.mkt.vol_realised_skew[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100f*exp 0 0.01 0.03 0.02);::]  -> 0.942809
.qf.mkt.vol_realised_skew:{[w;p] .qf.mkt.vol_on_series[`realised_skew;w;p;`calendar;{[r]
    n:count r;
    rv:sum r*r;
    $[(3>n) or rv=0f; 0n; (sqrt `float$n)*((sum r*r*r)%(rv xexp 1.5))]}]};

/ Realised kurtosis: the fourth standardised moment of the intraday returns, 3 for gaussian returns, large when a
/ few returns dominate. Formula: n * sum r^4 / (sum r^2)^2 (Amaya et al. 2015).
/ @param w a window with time and mid
/ @param p step, start and end as for vol_rv
/ @return one float (ratio), null with fewer than three returns or no variation
/ @eg .qf.mkt.vol_realised_kurt[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100f*exp 0 0.01 0.03 0.02);::]  -> 1.5
.qf.mkt.vol_realised_kurt:{[w;p] .qf.mkt.vol_on_series[`realised_kurt;w;p;`calendar;{[r]
    n:count r;
    rv:sum r*r;
    r4:sum (r*r)*(r*r);
    $[(3>n) or rv=0f; 0n; (n*r4)%(rv*rv)]}]};

/ Maximum excursion: the furthest the mid gets from the window's first mid, in basis points - the one-sided worst
/ case a position opened at the start would have seen, either way (a mid that is not a price - null, zero, negative or
/ infinite - is left out: a zero mid read as one was a 10000 bps excursion, #3200). Formula: 10^4 * max_t |mid_t / mid_0 - 1|.
/ One priced mid has gone nowhere it could be measured from, so it is null, not 0 (#3340).
/ @param w a window with time and mid
/ @param p (::)
/ @return one float (bps), null with fewer than two priced mids
/ @eg .qf.mkt.vol_max_excursion[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100 101 99.5 100.2);::]  -> 100f
.qf.mkt.vol_max_excursion:{[w;p]
    if[.qf.mkt.vol_skip[`max_excursion;w;p]; :0n];
    m:(`float$w`mid) where .qf.mkt.vol_mid_priced w;
    if[2>count m; :0n];
    rel:(m%first m)-1f;
    .qf.mkt.vol_finish[`max_excursion;1e4*max abs rel]};

/ Absolute-return autocorrelation: the correlation between the size of a return and the size of the return `lag`
/ steps before it - positive when volatility clusters (calm follows calm, storm follows storm). Formula: corr(|r_i|,
/ |r_(i-lag)|) over the calendar returns.
/ @param w a window with time and mid
/ @param p lag (the return lag, 1), step, start and end
/ @return one float (ratio in [-1,1]), null with fewer than three lagged pairs or no variation in |r| (.qf.math.is_flat:
/   returns of one size differ by float noise, which cor read as 1 on PeachQ and null on KDB-X, #3265)
/ @throws error when lag is not a whole number of at least 1
/ @eg .qf.mkt.vol_abs_autocorr[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100f*exp 0 0.01 -0.02 0 -0.04);::]  -> -0.5
.qf.mkt.vol_abs_autocorr:{[w;p]
    q:.qf.mkt.vol_params[`abs_autocorr;w;p];
    .qf.mkt.vol_clock_params[`abs_autocorr;q;`calendar];
    .qf.util.param_whole[`vol;`abs_autocorr;q;`lag;1];
    if[.qf.mkt.vol_thin[`abs_autocorr;w]; :0n];
    a:abs .qf.mkt.vol_returns_for[w;q;`calendar];
    k:`long$q`lag;
    if[3>(count a)-k; :0n];
    x:k _ a;
    y:neg[k] _ a;
    if[(.qf.math.is_flat x) or .qf.math.is_flat y; :0n];
    c:cor[x;y];
    .qf.mkt.vol_finish[`abs_autocorr;$[null c; 0n; c]]};

/ Short-to-long volatility ratio: the typical return size of the last `short` of the window against that of the whole
/ window - above 1 the market is heating up, below 1 cooling down; per-return, so the two spans compare directly.
/ Formula: sqrt( mean(r^2 : t > t_end - short) / mean(r^2) ) over the calendar returns.
/ @param w a window with time and mid
/ @param p short (the recent span, 10 seconds), step, start and end
/ @return one float (ratio), null when no return falls in the short span or the window never moves
/ @throws error when short is not a positive timespan
/ @eg .qf.mkt.vol_ratio_short_long[([] time:2026.09.17D10:00:00+1000000000*til 7;mid:100f*exp 0 0.01 0.02 0.03 0.04 0.06 0.08);enlist[`short]!enlist 0D00:00:02]  -> 1.414214
.qf.mkt.vol_ratio_short_long:{[w;p]
    q:.qf.mkt.vol_params[`ratio_short_long;w;p];
    .qf.mkt.vol_clock_params[`ratio_short_long;q;`calendar];
    .qf.util.param_span[`vol;`ratio_short_long;q;`short];
    if[.qf.mkt.vol_thin[`ratio_short_long;w]; :0n];
    tr:.qf.mkt.vol_timed_returns[w;q];
    if[0=count tr; :0n];
    recent:select from tr where time>(last time)-q`short;
    long_var:avg (tr`r)*tr`r;
    .qf.mkt.vol_finish[`ratio_short_long;$[(0=count recent) or long_var=0f; 0n; sqrt (avg (recent`r)*recent`r)%long_var]]};

/ Volatility of volatility: the sample standard deviation of the realised volatilities of consecutive sub-windows of
/ width `sub` (from the first return) - how unsteady the volatility itself is. Formula: sdev_k( sqrt(sum_{i in k} r_i^2) )
/ over the WHOLE sub-windows k: a trailing one the window ends inside holds fewer returns, so its realised vol is
/ smaller by construction and read as a swing in volatility - a constant 3% path came out at 0.6% (#3200). A
/ sub-window [b, b+sub) is whole when the returns run to b+sub-step.
/ @param w a window with time and mid
/ @param p sub (the sub-window width, 10 seconds), step, start and end
/ @return one float (vol), null with fewer than three whole sub-windows
/ @throws error when sub is not a positive timespan or not a multiple of step
/ @eg .qf.mkt.vol_volvol[([] time:2026.09.17D10:00:00+1000000000*til 7;mid:100f*exp 0 0.03 0.07 0.13 0.21 0.24 0.28);enlist[`sub]!enlist 0D00:00:02]  -> 0.02886751
.qf.mkt.vol_volvol:{[w;p]
    q:.qf.mkt.vol_params[`volvol;w;p];
    .qf.mkt.vol_clock_params[`volvol;q;`calendar];
    .qf.util.param_span[`vol;`volvol;q;`sub];
    / returns sit on the step grid: a sub that is not a multiple of step cuts buckets of unequal size, and a constant-vol path then reads as unsteady (#3538)
    if[0<("j"$q`sub) mod "j"$q`step; '"vol_volvol: param sub must be a multiple of step"];
    if[.qf.mkt.vol_thin[`volvol;w]; :0n];
    tr:.qf.mkt.vol_timed_returns[w;q];
    if[0=count tr; :0n];
    offset:(tr`time)-first tr`time;
    bucket:(q`sub) xbar offset;
    groups:value group bucket;
    whole:groups where ((bucket first each groups)+q`sub)<=(last offset)+q`step;
    vols:{[r;i] sqrt sum (r i)*r i}[tr`r] each whole;
    .qf.mkt.vol_finish[`volvol;$[3>count vols; 0n; sdev vols]]};

/ The registry rows of measures 47-50 and the two regime ratios.
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`realised_skew;`book;`time`mid;.qf.mkt.vol_grid_defaults;4;`ratio;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`realised_kurt;`book;`time`mid;.qf.mkt.vol_grid_defaults;4;`ratio;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`max_excursion;`book;`time`mid;()!();2;`bps;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`abs_autocorr;`book;`time`mid;.qf.mkt.vol_grid_defaults,enlist[`lag]!enlist 1;5;`ratio;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`ratio_short_long;`book;`time`mid;.qf.mkt.vol_grid_defaults,enlist[`short]!enlist 0D00:00:10;3;`ratio;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`volvol;`book;`time`mid;.qf.mkt.vol_grid_defaults,enlist[`sub]!enlist 0D00:00:10;4;`vol;`estimator);
