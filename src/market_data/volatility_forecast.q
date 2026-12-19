/ volatility_forecast.q - the three fitted models that are not conditional-variance recursions, measures 40-42 of
/ #3064 (.qf.mkt): the HAR-RV forecast, the Kalman stochastic-volatility filter and the Hawkes intensity. The
/ contract, and what a fitted model is (fit[history;p] -> a parameter dictionary, the measure runs the recursion on
/ p`params, refused by name without it), is the header of volatility_models.q; the helpers it defines are used here.
/ .
/ FITS. HAR-RV is ordinary least squares, in q (lsq). The Kalman filter and the Hawkes process are fitted by
/ maximum likelihood on lib/ml's BFGS over unconstrained parameters, the constraints held by the map to the
/ model's parameters (as there):
/   Kalman SV    mu free, phi = 2*sigmoid(b)-1 in (-1,1), sigma_eta = exp(c) > 0;
/   Hawkes       mu = exp(a) > 0, alpha = sigmoid(b) in (0,1), beta = exp(c) > 0.
/ HAR-RV is unconstrained (a linear forecast); a forecast below zero is read as zero variance.
/ .
/ References: Corsi (2009), J. Financial Econometrics 7 (HAR-RV); Harvey, Ruiz, Shephard (1994), Rev. Economic
/ Studies 61 (the quasi-likelihood Kalman filter on log squared returns); Hawkes (1971), Biometrika 58; Ogata (1981),
/ IEEE Trans. Information Theory 27 (the likelihood of a self-exciting process); Bacry, Mastromatteo, Muzy (2015),
/ Market Microstructure and Liquidity 1 (Hawkes processes in finance).

\d .

/ The realised variance of each complete bucket of m returns, the buckets aligned to the LAST return so the latest data
/ is always in the newest bucket; a leading partial bucket is dropped.
/ @param r the returns on the calendar grid, oldest first
/ @param m returns per bucket
/ @return the bucket realised variances, oldest first
/ @private
.qf.mkt.vol_har_buckets:{[r;m]
    k:(count r) div m;
    if[0=k; :`float$()];
    tail:(neg k*m)#r;
    sum each (k;m)#tail*tail};

/ The HAR components at every bucket from the first with a full monthly look-back: the bucket's own realised
/ variance (the "daily"), the mean of the last `weekly` and of the last `monthly` buckets.
/ @param rv the bucket realised variances
/ @param weekly buckets in the weekly mean
/ @param monthly buckets in the monthly mean
/ @return a table d, w, m, one row per bucket from the (monthly)th
/ @private
.qf.mkt.vol_har_components:{[rv;weekly;monthly]
    from_i:monthly-1;
    rows:from_i+til (count rv)-from_i;
    cum:0f,sums rv;
    wmean:(cum[rows+1]-cum[(rows+1)-weekly])%weekly;
    mmean:(cum[rows+1]-cum[(rows+1)-monthly])%monthly;
    ([] d:rv rows; w:wmean; m:mmean)};

/ Whether a design's rows are collinear: some row lies within a relative 1e-8 of the span of the rows before it (Gram-Schmidt). lsq
/ gives nulls for a singular design on KDB-X and finite garbage, or 'domain, on PeachQ, so the rank is checked here, the same on both.
/ @param design a matrix, one row per regressor
/ @return 1b when the rows are not linearly independent
/ @private
/ @eg .qf.mkt.vol_har_collinear (1 2 3f;2 4 6f)  -> 1b
.qf.mkt.vol_har_collinear:{[design]
    basis:(); bad:0b; i:0;
    while[i<count design;
        r:design i;
        res:r-$[count basis; sum (basis mmu r)*basis; 0f*r];
        n:sqrt res mmu res;
        if[n<=1e-8*sqrt r mmu r; bad:1b; i:count design];
        basis,:enlist res%n;
        i+:1];
    bad}

/ Refuse a HAR sampling that is not a whole number of steps per bucket or whose look-backs are not 1 <= weekly <= monthly.
/ @param name the caller, without the vol_ prefix: har, or har_fit when the fit is called
/ @param q the merged params
/ @return the number of steps per bucket
/ @throws error naming the param that is wrong
/ @private
.qf.mkt.vol_har_sampling:{[name;q]
    label:"vol_",string name;
    step:`long$q`step;
    bucket:`long$q`bucket;
    if[not (bucket>=step) and 0=bucket mod step; '(label,": param bucket must be a whole number of steps, at least one")];
    .qf.util.param_whole[`vol;name;q;`weekly;1];
    wk:q`weekly;
    mo:q`monthly;
    if[not (mo=floor mo) and mo>=wk; '(label,": param monthly must be a whole number, not below weekly (",string[wk],")")];
    bucket div step};

/ Fit a HAR-RV forecast by ordinary least squares: regress the next bucket's realised variance on the current bucket's, the
/ mean of the last `weekly` buckets' and the mean of the last `monthly` buckets' (Corsi 2009's daily, weekly and monthly
/ components, here over intraday buckets: `bucket` of the window's time is the "day", 5 minutes by default). The history needs
/ `monthly` + 20 complete buckets. Deterministic, unconstrained.
/ @param history a window with time and mid
/ @param p bucket (the "day", 5 minutes), weekly (5), monthly (22), step, start and end; a `params` key is ignored
/ @return a dictionary c, b_d, b_w, b_m (the intercept and the three loadings), r2, nobs, and step, bucket, weekly, monthly - pass it as p`params
/ @throws error when the sampling is unusable or the history has too few buckets
/ @eg .qf.mkt.vol_har_fit[([] time:2026.09.17D10:00:00+1000000000*til 200;mid:100f*exp sums 0.001*(sin 1.7*til 200)*1f+0.5*cos 0.31*til 200);`bucket`weekly`monthly!(0D00:00:02;2;4)]
.qf.mkt.vol_har_fit:{[history;p]
    qr:.qf.mkt.vol_fit_input[`har;history;p;1];
    q:qr 0;
    m:.qf.mkt.vol_har_sampling[`har_fit;q];
    rv:.qf.mkt.vol_har_buckets[qr 1;m];
    / an integral float (5f) is a whole number (#3430): the look-backs index and take, so they are longs
    weekly:`long$q`weekly;
    monthly:`long$q`monthly;
    rows:(count rv)-monthly;
    if[rows<20; '("vol_har_fit: the history gives ",string[count rv]," buckets and a fit needs at least ",string monthly+20)];
    comp:.qf.mkt.vol_har_components[rv;weekly;monthly];
    regress:(-1_ comp`d;-1_ comp`w;-1_ comp`m);
    ones:1f+(0f*regress 0);
    design:(enlist ones),regress;
    y:rv monthly+til rows;
    if[.qf.mkt.vol_har_collinear design; '"vol_har_fit: the regression is singular (the history's components are collinear)"];
    beta:first (enlist y) lsq design;
    fitted:(beta 0)+((beta 1)*design 1);
    fitted:(fitted+((beta 2)*design 2))+((beta 3)*design 3);
    resid:y-fitted;
    spread:y-avg y;
    r2:1f-((sum resid*resid)%(sum spread*spread));
    `c`b_d`b_w`b_m`r2`nobs`step`bucket`weekly`monthly!(beta 0;beta 1;beta 2;beta 3;r2;rows;q`step;q`bucket;weekly;monthly)};

/ HAR-RV forecast volatility: the fitted HAR regression applied to the window's latest buckets - the forecast of the NEXT
/ bucket's volatility, the root of a realised-variance forecast, on the scale of vol_rv over one bucket. Formula:
/ RV_next = c + b_d RV_now + b_w mean(RV, last weekly) + b_m mean(RV, last monthly), RV_k the sum of the squared
/ log returns of bucket k (Corsi 2009); a forecast below zero reads as zero.
/ @param w a window with time and mid
/ @param p params (required: the vol_har_fit dictionary), bucket (5 minutes), weekly (5), monthly (22), step, start and end
/ @return one float (a volatility), null when the window holds fewer than `monthly` complete buckets
/ @throws error when params is missing, incomplete or fitted at another sampling
/ @eg .qf.mkt.vol_har[([] time:2026.09.17D10:00:00+1000000000*til 5;mid:100f*exp 0 0.001 0.003 0.0 0.002);`bucket`weekly`monthly`params!(0D00:00:01;2;3;`c`b_d`b_w`b_m`step`bucket`weekly`monthly!(1e-7;0.3;0.4;0.2;0D00:00:01;0D00:00:01;2;3))]  -> 0.002243509
.qf.mkt.vol_har:{[w;p]
    .qf.mkt.vol_model_run[`har;w;p;{[q]
        .qf.mkt.vol_har_sampling[`har;q];
        .qf.mkt.vol_model_params[`har;{[f] ""};q];
        1b};{[r;q]
        f:q`params;
        rv:.qf.mkt.vol_har_buckets[r;.qf.mkt.vol_har_sampling[`har;q]];
        if[(count rv)<q`monthly; :0n];
        daily:last rv;
        weekly:avg (neg `long$q`weekly)#rv;
        monthly:avg (neg `long$q`monthly)#rv;
        pred:(f`c)+((f`b_d)*daily);
        pred:(pred+((f`b_w)*weekly))+((f`b_m)*monthly);
        .qf.mkt.vol_root pred}]};

/ E log(chi-square 1) = psi(1/2) + ln 2: the mean of the log of a squared standard normal, the observation noise of the
/ log-squared-return transform.
.qf.mkt.vol_kalman_mean:-1.2703628454614782

/ Its variance, pi^2/2.
.qf.mkt.vol_kalman_var:(.qf.mkt.vol_pi*.qf.mkt.vol_pi)%2f

/ The Kalman filter of the state a_t = h_t - mu (AR(1), coefficient phi, innovation variance s2) observed through
/ z_t = a_t + noise of variance rvar: the predicted state mean and variance before each observation, and the next.
/ @param z the centred observations
/ @param phi the persistence
/ @param s2 the innovation variance
/ @param rvar the observation noise variance
/ @return (the predicted means; the predicted variances), each n+1 long: for t=1..n and then the next
/ @private
.qf.mkt.vol_kalman_filter:{[z;phi;s2;rvar]
    start:(0f;s2%(1f-(phi*phi)));
    step:{[ph;s2;rv;st;y]
        mm:st 0;
        pp:st 1;
        gain:pp%(pp+rv);
        mf:mm+(gain*(y-mm));
        pf:pp*(1f-gain);
        ((ph*mf);((ph*ph)*pf)+s2)}[phi;s2;rvar];
    flip (enlist start),step\[start;z]};

/ The mean negative quasi-log-likelihood of the observations under the filter (the prediction-error decomposition).
/ @param z the centred observations
/ @param phi the persistence
/ @param s2 the innovation variance
/ @return the average of (log F_t + v_t^2/F_t)/2
/ @private
.qf.mkt.vol_kalman_nll:{[z;phi;s2]
    rvar:.qf.mkt.vol_kalman_var;
    mp:.qf.mkt.vol_kalman_filter[z;phi;s2;rvar];
    mm:-1_ mp 0;
    pp:-1_ mp 1;
    f:pp+rvar;
    v:z-mm;
    0.5*avg ((log f)+((v*v)%f))};

/ The model's parameters from the optimiser's free vector.
/ @param u the free vector: mu, the logit of (phi+1)/2, log sigma_eta
/ @return a dictionary mu, phi, sigma_eta
/ @private
.qf.mkt.vol_kalman_unpack:{[u]
    `mu`phi`sigma_eta!(u 0;(2f*.qf.mkt.vol_sigmoid u 1)-1f;exp -30f|30f&u 2)};

/ The centred observations of the stochastic-volatility filter: log(r^2+offset) less the noise mean and the level mu.
/ @param r the returns
/ @param offset the offset added to each squared return
/ @param mu the mean of the log variance
/ @return the observations
/ @private
.qf.mkt.vol_kalman_obs:{[r;offset;mu]
    ((log offset+(r*r))-.qf.mkt.vol_kalman_mean)-mu};

/ Fit the stochastic-volatility model by quasi-maximum likelihood (Harvey, Ruiz, Shephard 1994): log r_t^2 = h_t + e_t,
/ h_t = mu + phi (h_(t-1) - mu) + eta_t, the noise e_t treated as Gaussian with the log chi-square's mean and variance and
/ h_t filtered by a Kalman filter; lib/ml BFGS over (mu, phi, sigma_eta), phi in (-1,1) and sigma_eta>0 by
/ reparametrisation. A zero return has no log, so r^2 gets a small offset, `offset_share` of the mean squared return (1e-5;
/ stored, in return units, in the result): the larger it is the more it flattens the low-volatility tail and biases
/ sigma_eta down, the smaller the more a zero return (an unchanged mid) pulls on the fit, so fit on a step at which the
/ mid usually moves. At least 100 returns, a few thousand to be steady. Deterministic per interpreter (BFGS may stop at another point on KDB-X and PeachQ).
/ @param history a window with time and mid
/ @param p offset_share (1e-5; the fit's own param, positive - the measure has no such param), step, start and end (the sampling the parameters belong to); a `params` key is ignored
/ @return a dictionary mu (the mean log variance), phi, sigma_eta, offset, loglik (the quasi-log-likelihood of log r^2), nobs, iter and step - pass it as p`params
/ @throws error when offset_share is not positive, the history is too short, does not move, or lib/ml is missing
/ @eg .qf.mkt.vol_kalman_fit[([] time:2026.09.17D10:00:00+1000000000*til 400;mid:100f*exp sums 0.001*(sin 1.7*til 400)*1f+0.5*cos 0.31*til 400);::]
.qf.mkt.vol_kalman_fit:{[history;p]
    own:`offset_share;
    given:$[99h=type p; p; ()!()];
    share:$[own in key given; given own; 1e-5];
    .qf.util.param_positive[`vol;`kalman_fit;enlist[own]!enlist share;own];
    rest:$[99h=type p; (key[p] except own)#p; p];
    qr:.qf.mkt.vol_fit_input[`kalman;history;rest;100];
    q:qr 0;
    r:qr 1;
    n:count r;
    var0:(sum r*r)%n;
    z:r%sqrt var0;
    offset:`float$share;
    y:(log offset+(z*z))-.qf.mkt.vol_kalman_mean;
    objective:{[y;u]
        par:.qf.mkt.vol_kalman_unpack u;
        .qf.mkt.vol_kalman_nll[y-par`mu;par`phi;(par`sigma_eta)*par`sigma_eta]}[y];
    start:(avg y;log 19f;log 0.2);
    res:.qf.mkt.vol_minimise[`vol_kalman_fit;objective;start];
    par:.qf.mkt.vol_kalman_unpack res`xVals;
    per_return:(res`funcRet)+(0.5*log 2f*.qf.mkt.vol_pi);
    `mu`phi`sigma_eta`offset`loglik`nobs`iter`step!((par[`mu]+log var0);par`phi;par`sigma_eta;offset*var0;neg n*per_return;n;res`numIter;q`step)};

/ Kalman stochastic-volatility forecast: the filtered log variance carried one step ahead, as a volatility. The window's
/ returns run through the filter with the fitted parameters in p`params (vol_kalman_fit); the forecast is the mean of the
/ lognormal variance. Formula: z_t = log(r_t^2 + offset) - E log chi2(1) - mu; filter a_t = phi a_(t-1) + eta_t on z_t;
/ the next variance is exp(mu + m + P/2), m and P the one-step-ahead state mean and variance (Harvey, Ruiz, Shephard 1994).
/ @param w a window with time and mid
/ @param p params (required: the vol_kalman_fit dictionary), step, start and end
/ @return one float (the volatility of the next return), null below its 30 rows
/ @throws error when params is missing, incomplete, outside the constraints or fitted at another step
/ @eg .qf.mkt.vol_kalman[([] time:2026.09.17D10:00:00+1000000000*til 40;mid:100f*exp 0.002*40#0 1 -1 0 1);enlist[`params]!enlist `mu`phi`sigma_eta`offset`step!(-12f;0f;0.3;1e-8;0D00:00:01)]  -> 0.002535156
.qf.mkt.vol_kalman:{[w;p]
    .qf.mkt.vol_model_run[`kalman;w;p;{[q]
        .qf.mkt.vol_model_params[`kalman;{[f]
            if[not (abs f`phi)<1f; :"phi must be inside (-1,1) (a stationary log variance)"];
            if[not (f`sigma_eta)>0f; :"sigma_eta must be positive"];
            if[not (f`offset)>0f; :"offset must be positive"];
            ""};q]};{[r;q]
        f:q`params;
        z:.qf.mkt.vol_kalman_obs[r;f`offset;f`mu];
        s2:(f`sigma_eta)*f`sigma_eta;
        mp:.qf.mkt.vol_kalman_filter[z;f`phi;s2;.qf.mkt.vol_kalman_var];
        logvar:((f`mu)+last mp 0)+(0.5*last mp 1);
        .qf.mkt.vol_root exp logvar}]};

/ The mid-change events of a window: the seconds, from its first priced row, at which the mid changed from the previous
/ priced row, and the span of the window in seconds. A priced row is one whose mid is a price (vol_mid_priced): a zero
/ placeholder read as one was two change events, to 0 and back (#3265). Whether the mid changed is mid_moves' rule, the
/ one the tick measures read (#3340). The span runs to the window's last row, priced or not: a window that ends on
/ one-sided books still ends there, and measured to the last priced row it left the excitation undecayed (#3340).
/ @param w a window with time and mid
/ @return a dictionary span (seconds from the first priced row to the window's last row), events (seconds of each change)
/ @private
.qf.mkt.vol_mid_events:{[w]
    priced:.qf.mkt.vol_mid_priced w;
    t:(w`time) where priced;
    m:(`float$w`mid) where priced;
    if[2>count t; :`span`events!(0f;`float$())];
    sec:(`float$t-first t)%1e9;
    moved:0f<>.qf.mkt.mid_moves m;
    `span`events!((`float$(last w`time)-first t)%1e9;(1_ sec) where moved)};

/ The mean negative log-likelihood of an exponential-kernel Hawkes process on [0,horizon] (Ogata 1981).
/ Formula: -( sum_i log(mu + alpha beta A_i) - mu T - alpha sum_i (1 - exp(-beta (T - t_i))) ) / n,
/ A_i = exp(-beta (t_i - t_(i-1))) (1 + A_(i-1)), A_1 = 0.
/ @param tau the event times, ascending
/ @param horizon the observation length T
/ @param mu the baseline rate
/ @param alpha the branching ratio
/ @param beta the decay rate
/ @return the average negative log-likelihood per event
/ @private
.qf.mkt.vol_hawkes_nll:{[tau;horizon;mu;alpha;beta]
    n:count tau;
    decay:@[exp neg beta*deltas tau;0;:;0f];
    excite:{[x;y] y*(1f+x)}\[0f;decay];
    intensity:mu+((alpha*beta)*excite);
    remaining:exp neg beta*(horizon-tau);
    compensator:(mu*horizon)+(alpha*(sum 1f-remaining));
    neg ((sum log intensity)-compensator)%n};

/ The model's parameters from the optimiser's free vector.
/ @param u the free vector: log mu, the logit of alpha, log beta
/ @return a dictionary mu, alpha, beta
/ @private
.qf.mkt.vol_hawkes_unpack:{[u]
    `mu`alpha`beta!(exp -30f|30f&u 0;.qf.mkt.vol_sigmoid u 1;exp -30f|30f&u 2)};

/ Fit a Hawkes process with an exponential kernel to the window's mid-change events by maximum likelihood (lib/ml BFGS):
/ the intensity is lambda(t) = mu + alpha beta sum_(t_i<t) exp(-beta (t - t_i)), a baseline rate mu per second plus every
/ past change exciting more by alpha (the branching ratio, the expected changes each one triggers) decaying at rate beta
/ per second. mu>0, 0<alpha<1 and beta>0 by reparametrisation. Time is first rescaled to unit mean gap. At least 30
/ events. Deterministic per interpreter (BFGS may stop at another point on KDB-X and PeachQ).
/ @param history a window with time and mid
/ @param p (::) - the events are the window's own mid changes
/ @return a dictionary mu (per second), alpha, beta (per second), loglik, nobs (events), iter - pass it as p`params
/ @throws error when the history has fewer than 30 mid changes or lib/ml is missing
/ @eg .qf.mkt.vol_hawkes_fit[([] time:2026.09.17D10:00:00+1000000000*sums 1+(til 80) mod 3;mid:100f+0.01*til 80);::]
.qf.mkt.vol_hawkes_fit:{[history;p]
    .qf.mkt.vol_params_as["vol_hawkes_fit";`hawkes;history;p];
    ev:.qf.mkt.vol_mid_events history;
    tau:ev`events;
    n:count tau;
    if[n<30; '("vol_hawkes_fit: the history has ",string[n]," mid changes and a fit needs at least 30")];
    scale:(ev`span)%n;
    unit:tau%scale;
    horizon:(ev`span)%scale;
    objective:{[unit;horizon;u]
        par:.qf.mkt.vol_hawkes_unpack u;
        .qf.mkt.vol_hawkes_nll[unit;horizon;par`mu;par`alpha;par`beta]}[unit;horizon];
    res:.qf.mkt.vol_minimise[`vol_hawkes_fit;objective;(log 0.5;0f;0f)];
    par:.qf.mkt.vol_hawkes_unpack res`xVals;
    `mu`alpha`beta`loglik`nobs`iter!((par[`mu]%scale);par`alpha;(par[`beta]%scale);(neg n*res`funcRet)-(n*log scale);n;res`numIter)};

/ Hawkes intensity: the model's current rate of mid changes, per second, at the window's last row - the baseline plus what
/ the window's own changes still excite (events before the window are not seen, so a window much shorter than 1/beta
/ understates it). Formula: lambda = mu + alpha beta sum_i exp(-beta (T - t_i)) over the window's mid changes t_i, T the
/ window's span to its last row, priced or not (Hawkes 1971; Bacry, Mastromatteo, Muzy 2015).
/ @param w a window with time and mid
/ @param p params (required: the vol_hawkes_fit dictionary)
/ @return one float (a rate per second), null below 2 rows or below 2 priced mids
/ @throws error when params is missing, incomplete or outside the constraints (mu>0, 0<=alpha<1, beta>0)
/ @eg .qf.mkt.vol_hawkes[([] time:2026.09.17D10:00:00+1000000000*til 3;mid:100 101 102f);enlist[`params]!enlist `mu`alpha`beta!(0.2;0.5;1f)]  -> 0.8839397
.qf.mkt.vol_hawkes:{[w;p]
    q:.qf.mkt.vol_params[`hawkes;w;p];
    .qf.mkt.vol_model_params[`hawkes;{[f]
        if[not (f`mu)>0f; :"mu must be positive"];
        if[not ((f`alpha)>=0f) and (f`alpha)<1f; :"alpha must be in [0,1) (a branching ratio below 1)"];
        if[not (f`beta)>0f; :"beta must be positive"];
        ""};q];
    if[.qf.mkt.vol_thin[`hawkes;w]; :0n];
    / below two priced mids there is no change to excite anything: a dead feed is null, not the baseline rate
    if[2>sum .qf.mkt.vol_is_price .qf.mkt.vol_prices w; :0n];
    f:q`params;
    ev:.qf.mkt.vol_mid_events w;
    excite:sum exp neg (f`beta)*((ev`span)-ev`events);
    .qf.mkt.vol_finish[`hawkes;`float$(f`mu)+(((f`alpha)*f`beta)*excite)]};

/ The registry rows of measures 40-42.
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind`fit!(`har;`book;`time`mid;.qf.mkt.vol_grid_defaults,`bucket`weekly`monthly`params!(0D00:05;5;22;());2;`vol;`model;`.qf.mkt.vol_har_fit);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind`fit!(`kalman;`book;`time`mid;.qf.mkt.vol_grid_defaults,enlist[`params]!enlist ();30;`vol;`model;`.qf.mkt.vol_kalman_fit);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind`fit!(`hawkes;`book;`time`mid;enlist[`params]!enlist ();2;`rate_per_s;`model;`.qf.mkt.vol_hawkes_fit);
