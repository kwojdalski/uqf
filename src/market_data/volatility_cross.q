/ volatility_cross.q - the cross-series measures, 43-46 of #3064 (.qf.mkt): how the same instrument disagrees
/ across venues, and how a series moves against a reference or a basket. The contract (w, p, units, the registry)
/ is volatility.q's.
/ .
/ ONE WINDOW, MANY SERIES. A cross measure's window carries the extra `venue` column, a symbol labelling which
/ series each row belongs to: a venue for 43 and 44, an instrument for 45 and 46. Every series is read on the one
/ calendar grid (vol_grid_span over the window's whole span and the `step` param), so the series are sampled at the
/ same instants. THE REFERENCE of 45 is not a second argument: its rows travel in w under their own `venue` label,
/ and p`reference names that label (the other label is the target, or p`target when there are several). The
/ [w;p] shape and the registry are therefore the same as every other measure's, and a job passes one window.
/ .
/ References: the dispersion and crossing measures are the cross-venue price discovery diagnostics of Hasbrouck
/ (1995), J. Finance 50; the beta-residual vol is the idiosyncratic volatility of a market model, Campbell, Lettau,
/ Malkiel, Xu (2001), J. Finance 56; the basket volatility is Markowitz's portfolio variance with one average
/ correlation, the index-volatility decomposition of Driessen, Maenhout, Vilkov (2009), J. Finance 64.

\d .

/ The label set of a window's venue column, refused when it is absent or not a symbol vector. An enumerated symbol
/ column - one read from an HDB - is one too, and its labels are decoded (#3401).
/ @param name the measure
/ @param w the window
/ @return the distinct labels, sorted, as plain symbols
/ @throws error when venue is not a symbol column, plain or enumerated
/ @private
.qf.mkt.vol_venues:{[name;w]
    v:w`venue;
    if[not (11h=type v) or (type v) within 20 76h; '("vol_",string[name],": column venue must be a symbol column, plain or enumerated")];
    asc distinct $[11h=type v; v; value v]};

/ Each series of a window as-of the one regular grid: label -> the value of column `col` in force at each instant (null
/ before the series' first row). The grid is the calendar grid of the params step, start and end, over the window's own
/ span by default, the same for every label. When q holds a max_age, a value older than that at an instant is null
/ there: a venue that went quiet no longer quotes, where carrying its last row forward held it in every comparison
/ to the end of the window (#3200).
/ @param w a window with time, venue and the column col
/ @param col the column to read, by name
/ @param q the measure's merged params, holding step, start and end, and max_age where the measure has one
/ @return a dictionary label -> float vector, the vectors the same length
/ @private
.qf.mkt.vol_venue_grid:{[w;col;q]
    t:w`time;
    if[0=count t; :()!()];
    a:$[null q`start; min t; q`start];
    b:$[null q`end; max t; q`end];
    max_age:$[`max_age in key q; q`max_age; 0Nn];
    one:{[w;col;a;b;step;max_age;l]
        keep:(w`venue)=l;
        s:([] time:(w`time) where keep; mid:(`float$w col) where keep);
        g:.qf.mkt.vol_grid_span[s;a;b;step];
        if[null max_age; :g`mid];
        i:(s`time) bin g`time;
        fresh:(i>=0) and ((g`time)-(s`time) 0|i)<=max_age;
        @[g`mid;where not fresh;:;0n]};
    labels:asc distinct w`venue;
    labels!one[w;col;a;b;q`step;max_age;] each labels};

/ The log returns of several series on the instants where every one has a price (vol_is_price): the grid instants without
/ all of them are left out and a return spans them, as vol_returns does for one series.
/ @param g a label -> grid-values dictionary from vol_venue_grid
/ @return a list of float vectors, one per label in g's order, all the same length
/ @private
.qf.mkt.vol_aligned_returns:{[g]
    m:value g;
    usable:(&/) .qf.mkt.vol_is_price each m;
    at:where usable;
    .qf.mkt.vol_log_returns each m@\:at};

/ Cross-venue mid dispersion: how far apart the venues' mids are, in basis points of their mean, averaged over the
/ instants of the grid at which at least two venues have a mid. Formula: mean_t 10^4 * sdev_v(mid_vt) / mean_v(mid_vt)
/ (sdev the sample standard deviation across venues). A venue whose latest mid is older than max_age at an instant
/ is not quoting there.
/ @param w quotes with time, mid and venue
/ @param p step, start and end (the common grid: 1 second, the window's own span); max_age (the oldest a venue's mid may be and still count, 5 seconds)
/ @return one float (bps), null when no instant has two venues
/ @throws error when venue is not a symbol column, or max_age is not a positive timespan
/ @eg .qf.mkt.vol_venue_dispersion[([] time:4#2026.09.17D10:00:00+1000000000*0 1;mid:99 99 101 101f;venue:`A`A`B`B);::]  -> 141.4214
.qf.mkt.vol_venue_dispersion:{[w;p]
    q:.qf.mkt.vol_params[`venue_dispersion;w;p];
    .qf.mkt.vol_clock_params[`venue_dispersion;q;`calendar];
    .qf.util.param_span[`vol;`venue_dispersion;q;`max_age];
    .qf.mkt.vol_venues[`venue_dispersion;w];
    if[.qf.mkt.vol_thin[`venue_dispersion;w]; :0n];
    g:.qf.mkt.vol_venue_grid[w;`mid;q];
    at_instant:{[v] x:v where .qf.mkt.vol_is_price v; $[2>count x; 0n; 1e4*(sdev x)%avg x]};
    bps:at_instant each flip value g;
    .qf.mkt.vol_finish[`venue_dispersion;$[all null bps; 0n; avg bps]]};

/ Does any venue's bid cross another venue's ask? One instant's answer, null when fewer than two venues quote both sides.
/ @param b the venues' bids at the instant
/ @param a the venues' asks at the instant
/ @return 1f when one venue's bid exceeds a different venue's ask, 0f when not, null when undefined
/ @private
.qf.mkt.vol_crossed_at:{[b;a]
    / a price, by the one rule (vol_is_price): a zero ask is a withdrawn side's placeholder, not a quote that every bid crosses
    quoting:(.qf.mkt.vol_is_price b) and .qf.mkt.vol_is_price a;
    if[2>sum quoting; :0n];
    bq:b where quoting;
    aq:a where quoting;
    pairs:{[bq;aq;i] (bq i)>aq (til count aq) except i}[bq;aq] each til count bq;
    `float$any raze pairs};

/ Venue disagreement: the share of grid instants at which the venues are crossed - one venue's bid above another's
/ ask, an arbitrage-shaped disagreement - among the instants at which two venues quote both sides. Formula:
/ #{t: exists v<>u, bid_vt > ask_ut} / #{t: at least two venues quote}. A venue whose latest quote is older than
/ max_age at an instant is not quoting there.
/ @param w quotes with time, bid, ask and venue
/ @param p step, start and end (the common grid); max_age (the oldest a venue's quote may be and still count, 5 seconds)
/ @return one float (ratio in [0,1]), null when no instant has two quoting venues
/ @throws error when venue is not a symbol column, or max_age is not a positive timespan
/ @eg .qf.mkt.vol_venue_crossing[([] time:4#2026.09.17D10:00:00+1000000000*0 1;bid:99.9 99.9 100.1 99.95;ask:100 100 100.2 100.05;venue:`A`A`B`B);::]  -> 0.5
.qf.mkt.vol_venue_crossing:{[w;p]
    q:.qf.mkt.vol_params[`venue_crossing;w;p];
    .qf.mkt.vol_clock_params[`venue_crossing;q;`calendar];
    .qf.util.param_span[`vol;`venue_crossing;q;`max_age];
    .qf.mkt.vol_venues[`venue_crossing;w];
    if[.qf.mkt.vol_thin[`venue_crossing;w]; :0n];
    bids:.qf.mkt.vol_venue_grid[w;`bid;q];
    asks:.qf.mkt.vol_venue_grid[w;`ask;q];
    flags:.qf.mkt.vol_crossed_at'[flip value bids;flip value asks];
    .qf.mkt.vol_finish[`venue_crossing;$[all null flags; 0n; avg flags]]};

/ The target of a two-series window, checked against the window's labels: the reference must be named and be one of them,
/ and the target (named, or the one series besides the reference) must be another. A check of params against the
/ window's labels, so it runs before any null return.
/ @param name the measure
/ @param w the window
/ @param q the merged params, holding reference and target
/ @return the target label
/ @throws error when the reference is not named or not in the window, or the target is ambiguous or absent
/ @private
.qf.mkt.vol_reference_target:{[name;w;q]
    label:"vol_",string name;
    if[null q`reference; '(label,": param reference must name the reference series in the venue column")];
    labels:.qf.mkt.vol_venues[name;w];
    if[not (q`reference) in labels; '(label,": param reference ",string[q`reference]," is not among the window's venue labels: ",", " sv string labels)];
    others:labels except q`reference;
    if[(null q`target) and 1<>count others; '(label,": param target must name the series to measure - the window holds ",string[count others]," series besides the reference")];
    target:$[null q`target; first others; q`target];
    if[not target in others; '(label,": param target ",string[target]," is not a series of the window other than the reference")];
    target};

/ The series of a two-series window: the reference's log returns and the target's, on the grid instants where both
/ have a mid.
/ @param w the window
/ @param q the merged params, holding reference and target
/ @param target the target label, from vol_reference_target
/ @return a list of the reference's returns and the target's
/ @private
.qf.mkt.vol_reference_pair:{[w;q;target]
    g:.qf.mkt.vol_venue_grid[w;`mid;q];
    .qf.mkt.vol_aligned_returns[((q`reference),target)#g]};

/ Beta-residual volatility: the volatility a series keeps once its exposure to a reference (BTC, say) is regressed out
/ - its idiosyncratic risk. Formula: sqrt(sum e_i^2), e_i = (a_i - mean a) - beta (b_i - mean b), beta = cov(a,b)/var(b),
/ a the target's and b the reference's log returns on the common grid (the OLS residuals of a market model with intercept).
/ The reference is a series of the window labelled in venue; p`reference names it. A series whose latest mid is older
/ than max_age at an instant has no mid there: one that went silent was carried at its last mid to the window's end,
/ a run of zero returns that read as a series with no idiosyncratic risk (#3265).
/ @param w the target's and the reference's mids, with time, mid and venue
/ @param p reference (the venue label of the reference series, required), target (the label of the series to measure, null when the window has exactly one other), max_age (the oldest a series' mid may be and still count, 5 seconds), step, start and end
/ @return one float (vol), null with fewer than three aligned returns or a reference that never moves
/ @throws error when the reference is not named or not in the window, the target is ambiguous or absent, or max_age is not a positive timespan - whatever the window's length
/ @eg .qf.mkt.vol_beta_residual[([] time:2026.09.17D10:00:00+1000000000*0 1 2 3 0 1 2 3;mid:100 101 102 103 100 99 98 97f;venue:`REF`REF`REF`REF`X`X`X`X);enlist[`reference]!enlist `REF]  -> 1.683718e-06
.qf.mkt.vol_beta_residual:{[w;p]
    q:.qf.mkt.vol_params[`beta_residual;w;p];
    .qf.mkt.vol_clock_params[`beta_residual;q;`calendar];
    .qf.util.param_span[`vol;`beta_residual;q;`max_age];
    target:.qf.mkt.vol_reference_target[`beta_residual;w;q];
    if[.qf.mkt.vol_thin[`beta_residual;w]; :0n];
    pair:.qf.mkt.vol_reference_pair[w;q;target];
    rb:pair 0;
    ra:pair 1;
    if[3>count ra; :0n];
    / is_flat, not var=0: a still reference's variance is float noise, of a size that differs by interpreter
    if[.qf.math.is_flat rb; :0n];
    beta:(cov[ra;rb])%var rb;
    da:ra-avg ra;
    db:rb-avg rb;
    e:da-(beta*db);
    .qf.mkt.vol_finish[`beta_residual;sqrt sum e*e]};

/ The weights of vol_basket_vol, checked: a dictionary of venue label -> finite number covering every label, or empty.
/ @param labels the window's labels
/ @param given the weights param
/ @return given
/ @throws error when weights is not a dictionary, holds a non-number, a null or an infinity (each of which passed and
/   made the basket null or infinite, #3265), or omits a label
/ @private
.qf.mkt.vol_basket_weights:{[labels;given]
    if[not 99h=type given; '"vol_basket_vol: param weights must be a dictionary of venue label -> weight"];
    if[0=count given; :given];
    if[not all (type each value given) in -5 -6 -7 -8 -9h; '"vol_basket_vol: param weights must hold numbers"];
    if[any null value given; '"vol_basket_vol: param weights must not hold a null"];
    .qf.util.param_finite[`vol;`basket_vol;`weights] each value given;
    if[not all labels in key given; '("vol_basket_vol: param weights omit ",", " sv string labels except key given)];
    given};

/ Correlation-implied basket volatility: the volatility of a weighted basket of the window's series if every pair had
/ the average pairwise correlation of the window - the basket's diversification read through one number. Formula:
/ sigma_B^2 = rho * (sum_i w_i s_i)^2 + (1-rho) * sum_i w_i^2 s_i^2, s_i = sqrt(sum r^2) of series i on the common
/ grid, rho the mean of the sample correlations over the pairs i<j; at rho = 1 it is the weighted sum of the vols, at rho = 0 their root sum of squares.
/ A series whose latest mid is older than max_age at an instant has no mid there, as in vol_beta_residual (#3265).
/ @param w the series, with time, mid and venue (the label of each constituent)
/ @param p weights (a dictionary label -> weight, equal weights when empty), max_age (5 seconds), step, start and end
/ @return one float (vol), null with fewer than two series or three aligned returns, or no defined correlation
/ @throws error when weights is not a dictionary of finite numbers or omits a label of the window, or max_age is not a positive timespan - whatever the window's length
/ @eg .qf.mkt.vol_basket_vol[([] time:2026.09.17D10:00:00+1000000000*0 1 2 3 0 1 2 3;mid:100 101 102 103 100 99 98 97f;venue:`A`A`A`A`B`B`B`B);::]  -> 0.017326
.qf.mkt.vol_basket_vol:{[w;p]
    q:.qf.mkt.vol_params[`basket_vol;w;p];
    .qf.mkt.vol_clock_params[`basket_vol;q;`calendar];
    .qf.util.param_span[`vol;`basket_vol;q;`max_age];
    labels:.qf.mkt.vol_venues[`basket_vol;w];
    given:.qf.mkt.vol_basket_weights[labels;q`weights];
    if[.qf.mkt.vol_thin[`basket_vol;w]; :0n];
    n:count labels;
    if[2>n; :0n];
    wts:$[0=count given; n#1f%n; `float$given labels];
    g:.qf.mkt.vol_venue_grid[w;`mid;q];
    lr:.qf.mkt.vol_aligned_returns g;
    if[3>count first lr; :0n];
    sig:sqrt sum each lr*lr;
    pairs:raze {[n;i] i,/:(i+1)_til n}[n] each til n;
    rhos:{[lr;pr] cor[lr pr 0;lr pr 1]}[lr] each pairs;
    rho:avg rhos where not null rhos;
    if[null rho; :0n];
    ws:wts*sig;
    spread:rho*(sum ws)*sum ws;
    own:(1f-rho)*sum (wts*wts)*sig*sig;
    / where the two terms cancel, what is left is float noise whose size depends on the interpreter, as #3265 found
    / elsewhere: a variance within 1e-12 of the terms it is the sum of is 0 (#3401)
    var_basket:spread+own;
    if[var_basket<=1e-12*((abs spread)+abs own); var_basket:0f];
    .qf.mkt.vol_finish[`basket_vol;.qf.mkt.vol_root var_basket]};

/ The registry rows of measures 43-46.
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`venue_dispersion;`cross;`time`mid`venue;.qf.mkt.vol_grid_defaults,enlist[`max_age]!enlist .qf.mkt.reference_max_age;2;`bps;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`venue_crossing;`cross;`time`bid`ask`venue;.qf.mkt.vol_grid_defaults,enlist[`max_age]!enlist .qf.mkt.reference_max_age;2;`ratio;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`beta_residual;`cross;`time`mid`venue;.qf.mkt.vol_grid_defaults,`reference`target`max_age!(`;`;.qf.mkt.reference_max_age);8;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`basket_vol;`cross;`time`mid`venue;.qf.mkt.vol_grid_defaults,`weights`max_age!(()!();.qf.mkt.reference_max_age);8;`vol;`estimator);
