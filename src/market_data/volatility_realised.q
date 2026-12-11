/ volatility_realised.q - the realised-variance family, measures 1-14 of #3064 (.qf.mkt): realised variance
/ and its jump-robust, signed, noise-robust and alternative-clock forms. The contract (w, p, units, the
/ registry) is volatility.q's; every measure reads the log returns volatility.q's vol_returns makes, on the
/ clock the measure names, so no two sample differently.
/ .
/ References: ABD = Andersen, Bollerslev, Diebold (2003), Econometrica 71; BNS = Barndorff-Nielsen and
/ Shephard (2004), J. Financial Econometrics 2; ADS = Andersen, Dobrev, Schaumburg (2012), J. Econometrics
/ 169; BDHKLS = Barndorff-Nielsen, Hansen, Lunde, Shephard (2008), Econometrica 76; ZMA = Zhang, Mykland,
/ Ait-Sahalia (2005), JASA 100; JLMPV = Jacod, Li, Mykland, Podolskij, Vetter (2009), Stoch. Proc. Appl. 119;
/ BNS-S = Barndorff-Nielsen, Kinnebrock, Shephard (2010) for the signed variation.

\d .

/ pi, once.
.qf.mkt.vol_pi:acos -1f

/ The realised variance of a vector of log returns: the sum of their squares.
/ @param r the log returns
/ @return the sum of squares, null when there is no return
/ @private
.qf.mkt.vol_rv_var:{[r] $[0=count r; 0n; sum r*r]};

/ The bipower variation: (pi/2) * sum |r_i| |r_(i-1)|, robust to jumps (BNS 2004).
/ @param r the log returns
/ @return the variation, null with fewer than two returns
/ @private
.qf.mkt.vol_bipower_var:{[r]
    if[2>count r; :0n];
    a:abs r;
    prod:(1 _ a)*(-1 _ a);
    (.qf.mkt.vol_pi%2f)*sum prod};

/ Realised volatility: the root of the sum of the squared log returns of the mid on a regular grid, the
/ same quantity the library has always called realised_vol, now the first registered measure. The mid at each
/ grid instant is the as-of one; an instant before the first book, or at a null or non-positive mid, is left
/ out and the return is taken between its neighbours. Formula: sqrt(sum r_i^2) (ABD 2003).
/ @param w a window with time and mid
/ @param p step (the grid's spacing, 1 second), start and end (the grid's first and last instant, null for the window's own first and last time)
/ @return one float, the window's volatility, null with fewer than two grid mids
/ @eg .qf.mkt.vol_rv[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100 101 100 101 100f);::]  -> 0.01990066
.qf.mkt.vol_rv:{[w;p] .qf.mkt.vol_on_series[`rv;w;p;`calendar;{[r] .qf.mkt.vol_root .qf.mkt.vol_rv_var r}]};

/ Signature-plot realised volatility: vol_rv at the sampling step the caller names (1s, 5s, 30s, 1m), 5 seconds
/ by default. Evaluating it over a ladder of steps is the signature plot (ABD 2000): a volatility that climbs as
/ the step shortens is microstructure noise, not volatility. Formula: sqrt(sum r_i^2) on the `step` grid.
/ @param w a window with time and mid
/ @param p step (5 seconds), start and end
/ @return one float, null with fewer than two grid mids
/ @eg .qf.mkt.vol_signature[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100 101 100 101 100f);enlist[`step]!enlist 0D00:00:01]  -> 0.01990066
.qf.mkt.vol_signature:{[w;p] .qf.mkt.vol_on_series[`signature;w;p;`calendar;{[r] .qf.mkt.vol_root .qf.mkt.vol_rv_var r}]};

/ Bipower volatility: the jump-robust estimate of the diffusive volatility. Formula: sqrt((pi/2) * sum_{i=2..n}
/ |r_i||r_(i-1)|) (BNS 2004, without the finite-sample n/(n-1) factor).
/ @param w a window with time and mid
/ @param p step, start and end
/ @return one float, null with fewer than two returns
/ @eg .qf.mkt.vol_bipower[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100 101 100 101 100f);::]  -> 0.02160022
.qf.mkt.vol_bipower:{[w;p] .qf.mkt.vol_on_series[`bipower;w;p;`calendar;{[r] .qf.mkt.vol_root .qf.mkt.vol_bipower_var r}]};

/ MinRV volatility: robust to jumps and to zero returns. Formula: sqrt( (pi/(pi-2)) * (n/(n-1)) *
/ sum_{i=1..n-1} min(|r_i|,|r_(i+1)|)^2 ) (ADS 2012).
/ @param w a window with time and mid
/ @param p step, start and end
/ @return one float, null with fewer than two returns
/ @eg .qf.mkt.vol_minrv[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100 101 100 101 100f);::]  -> 0.03301314
.qf.mkt.vol_minrv:{[w;p] .qf.mkt.vol_on_series[`minrv;w;p;`calendar;{[r]
    n:count r;
    if[2>n; :0n];
    a:abs r;
    m:(1 _ a)&(-1 _ a);
    scale:(.qf.mkt.vol_pi%(.qf.mkt.vol_pi-2f))*(n%(n-1));
    .qf.mkt.vol_root scale*sum m*m}]};

/ MedRV volatility: the median-based jump-robust estimate. Formula: sqrt( (pi/(6-4*sqrt 3+pi)) * (n/(n-2)) *
/ sum_{i=2..n-1} med(|r_(i-1)|,|r_i|,|r_(i+1)|)^2 ) (ADS 2012).
/ @param w a window with time and mid
/ @param p step, start and end
/ @return one float, null with fewer than three returns
/ @eg .qf.mkt.vol_medrv[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100 101 100 101 100f);::]  -> 0.02370902
.qf.mkt.vol_medrv:{[w;p] .qf.mkt.vol_on_series[`medrv;w;p;`calendar;{[r]
    n:count r;
    if[3>n; :0n];
    a:abs r;
    x:(n-2)#a;
    y:(n-2)#(1 _ a);
    z:2 _ a;
    mid3:(x&y)|((x|y)&z);
    c:(6f-(4f*sqrt 3f))+.qf.mkt.vol_pi;
    scale:(.qf.mkt.vol_pi%c)*(n%(n-2));
    .qf.mkt.vol_root scale*sum mid3*mid3}]};

/ The jump variation: the realised variance less the bipower variation, floored at zero, in variance units
/ (BNS 2004; a negative difference is sampling noise, not a negative jump).
/ Formula: max(0, sum r_i^2 - (pi/2) sum |r_i||r_(i-1)|).
/ @param w a window with time and mid
/ @param p step, start and end
/ @return one float (a variance), null with fewer than two returns
/ @eg .qf.mkt.vol_jump[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100 100 110 110f);::]  -> 0.00908403
.qf.mkt.vol_jump:{[w;p] .qf.mkt.vol_on_series[`jump;w;p;`calendar;{[r]
    rv:.qf.mkt.vol_rv_var r;
    bv:.qf.mkt.vol_bipower_var r;
    $[any null (rv;bv); 0n; 0f|rv-bv]}]};

/ Upside realised semivariance: the sum of the squared positive returns (BNS-S 2010); with the downside
/ it adds back to the realised variance. Formula: sum_{r_i>0} r_i^2.
/ @param w a window with time and mid
/ @param p step, start and end
/ @return one float (a variance), null with no return
/ @eg .qf.mkt.vol_semivar_up[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100f*exp 0 0.01 0.03 0.02);::]  -> 0.0005
.qf.mkt.vol_semivar_up:{[w;p] .qf.mkt.vol_on_series[`semivar_up;w;p;`calendar;{[r] $[0=count r; 0n; sum (r*r) where r>0f]}]};

/ Downside realised semivariance: the sum of the squared negative returns (BNS-S 2010). Formula: sum_{r_i<0} r_i^2.
/ @param w a window with time and mid
/ @param p step, start and end
/ @return one float (a variance), null with no return
/ @eg .qf.mkt.vol_semivar_down[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100f*exp 0 0.01 0.03 0.02);::]  -> 0.0001
.qf.mkt.vol_semivar_down:{[w;p] .qf.mkt.vol_on_series[`semivar_down;w;p;`calendar;{[r] $[0=count r; 0n; sum (r*r) where r<0f]}]};

/ The Parzen kernel on [0,1]: 1-6x^2+6x^3 up to one half, 2(1-x)^3 beyond.
/ @param x the lag over the bandwidth, in [0,1]
/ @return the weight
/ @private
.qf.mkt.vol_parzen:{[x]
    inner:.qf.math.horner_eval[6 -6 0 1f;x];
    outer:.qf.math.horner_eval[-2 6 -6 2f;x];
    ?[x<=0.5;inner;outer]};

/ Realised kernel volatility with the Parzen kernel: robust to microstructure noise. Formula:
/ sqrt( g_0 + 2 sum_{h=1..H} k((h-1)/H) g_h ), g_h = sum_j r_j r_(j-h), k the Parzen kernel (BDHKLS 2008).
/ @param w a window with time and mid
/ @param p step, start, end and bandwidth (H, 3 lags)
/ @return one float, null with no more than H returns
/ @throws error when bandwidth is not a whole number of at least 1 ("vol_kernel: param bandwidth ..."; a fraction was rounded, #3265)
/ @eg .qf.mkt.vol_kernel[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100f*exp 0 0.01 0.03 0.02);enlist[`bandwidth]!enlist 2]  -> 0.02345208
.qf.mkt.vol_kernel:{[w;p] .qf.mkt.vol_on_returns[`kernel;w;p;`calendar;{[q] .qf.util.param_whole[`vol;`kernel;q;`bandwidth;1]};{[r;q]
    h:`long$q`bandwidth;
    if[(count r)<=h; :0n];
    lags:1+til h;
    gamma:{[r;j] sum (j _ r)*(neg[j] _ r)}[r;]each lags;
    weights:.qf.mkt.vol_parzen (lags-1)%h;
    .qf.mkt.vol_root (sum r*r)+(2f*sum weights*gamma)}]};

/ Two-scale realised volatility: the average of the K-lag overlapping realised variances, less the bias
/ the noise puts in it, estimated from the one-lag realised variance. Formula: sqrt( (1/K) sum_{i=K..n}
/ (Y_i-Y_(i-K))^2 - (nbar/n) sum r_i^2 ), nbar = (n-K+1)/K, Y the log price (ZMA 2005).
/ @param w a window with time and mid
/ @param p step, start, end and k (the slow scale in returns, 5; at least 2 - at k=1 the slow scale is the fast one, and
/   the noise correction cancels the whole variance, so it was 0 whatever the path, #3200)
/ @return one float, null with fewer than k returns
/ @throws error when k is not a whole number of at least 2 ("vol_tsrv: param k ...")
/ @eg .qf.mkt.vol_tsrv[([] time:2026.09.17D10:00:00+1000000000*til 4;mid:100f*exp 0 0.01 0.03 0.02);enlist[`k]!enlist 2]  -> 0.01732051
.qf.mkt.vol_tsrv:{[w;p] .qf.mkt.vol_on_returns[`tsrv;w;p;`calendar;{[q] .qf.util.param_whole[`vol;`tsrv;q;`k;2]};{[r;q]
    n:count r;
    k:`long$q`k;
    if[n<k; :0n];
    levels:0f,sums r;
    lagged:(k _ levels)-(neg[k] _ levels);
    slow:(sum lagged*lagged)%k;
    nbar:((n-k)+1)%k;
    .qf.mkt.vol_root slow-((nbar%n)*sum r*r)}]};

/ Pre-averaged realised volatility: the returns are averaged with a weight g(x)=min(x,1-x) over k_n = ceil(theta*sqrt n)
/ consecutive returns, which averages the noise away, and the noise left is subtracted. Formula, with
/ rbar_i = sum_{j=1..k-1} g(j/k) r_(i+j) and psi1 = k sum_{j=1..k}(g(j/k)-g((j-1)/k))^2, psi2 = (1/k) sum_{j=1..k-1} g(j/k)^2:
/ sqrt( (n/(n-k+2)) / (psi2 k) * sum_{i=0..n-k+1} rbar_i^2  -  psi1/(theta^2 psi2) * sum r^2/(2n) ) (JLMPV 2009, eq. 3.4).
/ @param w a window with time and mid
/ @param p step, start, end, theta (0.5) and k_n (null: ceil(theta*sqrt n); a long sets it directly)
/ @return one float, null when k_n is above the number of returns
/ @throws error when k_n is set and is not a whole number of at least 2, or is null and theta is not positive ("vol_preavg: param ...")
/ @eg .qf.mkt.vol_preavg[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100f*exp 0 0.01 0.03 0.02 0.03);enlist[`k_n]!enlist 3]  -> 0.01779513
.qf.mkt.vol_preavg:{[w;p] .qf.mkt.vol_on_returns[`preavg;w;p;`calendar;{[q]
    if[null q`k_n; :.qf.util.param_positive[`vol;`preavg;q;`theta]];
    .qf.util.param_whole[`vol;`preavg;q;`k_n;2]};{[r;q]
    n:count r;
    kn:$[null q`k_n; `long$ceiling (q`theta)*sqrt n; `long$q`k_n];
    if[(kn<2) or n<kn; :0n];
    theta:kn%sqrt n;
    grid:(til kn+1)%kn;
    weight:grid&(1f-grid);
    inner:1_ -1_ weight;
    psi1:kn*sum (1_ deltas weight) xexp 2;
    psi2:(sum inner*inner)%kn;
    m:(n-kn)+2;
    bar:{[r;g;i] sum g*(r (i+til count g))}[r;inner]each til m;
    signal:(n%m)*((sum bar*bar)%(psi2*kn));
    noise:(psi1%((theta*theta)*psi2))*((sum r*r)%(2*n));
    .qf.mkt.vol_root signal-noise}]};

/ Realised quarticity: the fourth-power variation, the scale of the realised variance's own sampling error.
/ Formula: (n/3) * sum r_i^4 (BNS 2004). In variance units squared.
/ @param w a window with time and mid
/ @param p step, start and end
/ @return one float (a quarticity), null with no return
/ @eg .qf.mkt.vol_quarticity[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100 101 100 101 100f);::]  -> 5.228159e-08
.qf.mkt.vol_quarticity:{[w;p] .qf.mkt.vol_on_series[`quarticity;w;p;`calendar;{[r]
    if[0=count r; :0n];
    sq:r*r;
    ((count r)%3f)*sum sq*sq}]};

/ Tick-time realised volatility: the root of the summed squared log returns between every `every`-th row of the
/ window, not of a calendar grid, so a busy minute weighs by its updates (the tick clock; ABD 2003 sampling in
/ business time). Formula: sqrt(sum r_i^2) over consecutive sampled rows.
/ @param w a window with time and mid
/ @param p every (sample every n-th row, 1), start and end
/ @return one float, null with fewer than two sampled rows
/ @eg .qf.mkt.vol_tick_rv[([] time:2026.09.17D10:00:00 2026.09.17D10:00:05 2026.09.17D10:00:06;mid:100 101 100f);::]  -> 0.01407189
.qf.mkt.vol_tick_rv:{[w;p] .qf.mkt.vol_on_series[`tick_rv;w;p;`tick;{[r] .qf.mkt.vol_root .qf.mkt.vol_rv_var r}]};

/ Volume-clock realised volatility: the root of the summed squared log returns of the trade price between
/ buckets of equal traded size, so information time, not calendar time, sets the sampling (Easley, Lopez de
/ Prado, O'Hara 2012). Formula: sqrt(sum r_i^2) over the prices where each complete bucket closes.
/ @param w a window with time, price and size (trades)
/ @param p bucket (traded size per bucket; required, positive), start and end
/ @return one float, null with no complete bucket (each complete bucket is one return, from the first usable trade to the first close and between closes after it, so one bucket is a one-return volatility, #3388)
/ @throws error when bucket is not positive
/ @eg .qf.mkt.vol_volume_rv[([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02;price:100 101 100f;size:1 1 1f);enlist[`bucket]!enlist 1f]  -> 0.01407189
.qf.mkt.vol_volume_rv:{[w;p] .qf.mkt.vol_on_series[`volume_rv;w;p;`volume;{[r] .qf.mkt.vol_root .qf.mkt.vol_rv_var r}]};

/ The registry rows of measures 1-14.
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`rv;`book;`time`mid;.qf.mkt.vol_grid_defaults;1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`signature;`book;`time`mid;`step`start`end!(0D00:00:05;0Np;0Np);1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`bipower;`book;`time`mid;.qf.mkt.vol_grid_defaults;1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`minrv;`book;`time`mid;.qf.mkt.vol_grid_defaults;1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`medrv;`book;`time`mid;.qf.mkt.vol_grid_defaults;1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`jump;`book;`time`mid;.qf.mkt.vol_grid_defaults;1;`var;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`semivar_up;`book;`time`mid;.qf.mkt.vol_grid_defaults;1;`var;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`semivar_down;`book;`time`mid;.qf.mkt.vol_grid_defaults;1;`var;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`kernel;`book;`time`mid;.qf.mkt.vol_grid_defaults,enlist[`bandwidth]!enlist 3;1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`tsrv;`book;`time`mid;.qf.mkt.vol_grid_defaults,enlist[`k]!enlist 5;1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`preavg;`book;`time`mid;.qf.mkt.vol_grid_defaults,`theta`k_n!(0.5;0N);1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`quarticity;`book;`time`mid;.qf.mkt.vol_grid_defaults;1;`var2;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`tick_rv;`book;`time`mid;`every`start`end!(1;0Np;0Np);2;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`volume_rv;`trade;`time`price`size;`bucket`start`end!(0n;0Np;0Np);2;`vol;`estimator);
