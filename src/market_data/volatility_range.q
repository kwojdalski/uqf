/ volatility_range.q - the range estimators, measures 15-20 of #3064 (.qf.mkt): volatility from the open, high,
/ low and close of bars, which use more of a bar's information than its close alone. Input is a bars table,
/ bar_start open high low close, built by volatility.q's vol_bars from a book or trade window; the contract
/ (w, p, units, the registry) is that file's.
/ .
/ Each estimator is a per-bar variance, and the measure returns the window's: the per-bar sum over the n bars
/ (the same scale as vol_rv's sum of squared returns), rooted for a vol. References: P = Parkinson (1980), J.
/ Business 53; GK = Garman and Klass (1980), J. Business 53; RS = Rogers and Satchell (1991), Ann. Appl.
/ Probab. 1; YZ = Yang and Zhang (2000), J. Business 73; W = Wilder (1978), New Concepts in Technical Trading.

\d .


/ The bars whose open, high, low and close are all prices (vol_is_price: null, non-positive and infinite are not). A bar
/ without them is a missing bar, not a bar of no range: a sum over nulls is 0, and a 0f-padded gap would count it into
/ the mean as a calm one. Dropped before any estimator reads the window; the measure is null when too few are left.
/ @param w a bars table
/ @return w without the bars that hold a price vol_is_price refuses
/ @private
.qf.mkt.vol_priced_bars:{[w]
    ok:(.qf.mkt.vol_is_price w`open) and (.qf.mkt.vol_is_price w`high) and (.qf.mkt.vol_is_price w`low) and .qf.mkt.vol_is_price w`close;
    w where ok};

/ The per-bar log ranges the estimators are built from, as one dictionary of vectors.
/ @param w a bars table
/ @return hl (ln high/low), co (ln close/open), ho, hc, lo, lc (ln of the first over the second)
/ @private
.qf.mkt.vol_bar_logs:{[w]
    op:`float$w`open; hi:`float$w`high; lw:`float$w`low; cl:`float$w`close;
    `hl`co`ho`hc`lo`lc!(log hi%lw;log cl%op;log hi%op;log hi%cl;log lw%op;log lw%cl)};

/ Parkinson volatility: the high-low range's variance, 4 ln 2 times a squared log range, summed over the bars.
/ Formula: sqrt( sum_i (ln(H_i/L_i))^2 / (4 ln 2) ) (P 1980). Unbiased for a driftless diffusion without gaps.
/ @param w bars: bar_start, open, high, low, close
/ @param p (::) - the estimator takes no param
/ @return one float, the window's volatility, null with no bar
/ @eg .qf.mkt.vol_parkinson[([] bar_start:enlist 2026.09.17D10:00:00;open:enlist 100f;high:enlist 101f;low:enlist 99f;close:enlist 100.5);::]  -> 0.01201162
.qf.mkt.vol_parkinson:{[w;p]
    if[.qf.mkt.vol_skip[`parkinson;w;p]; :0n];
    w:.qf.mkt.vol_priced_bars w;
    if[.qf.mkt.vol_thin[`parkinson;w]; :0n];
    b:.qf.mkt.vol_bar_logs w;
    .qf.mkt.vol_finish[`parkinson;.qf.mkt.vol_root (sum (b`hl)*b`hl)%4f*log 2f]};

/ Garman-Klass volatility: adds the open-to-close move to the range. Formula: sqrt( sum_i [ (1/2)(ln(H_i/L_i))^2 -
/ (2 ln 2 - 1)(ln(C_i/O_i))^2 ] ) (GK 1980).
/ @param w bars: bar_start, open, high, low, close
/ @param p (::)
/ @return one float, null with no bar
/ @eg .qf.mkt.vol_garman_klass[([] bar_start:enlist 2026.09.17D10:00:00;open:enlist 100f;high:enlist 101f;low:enlist 99f;close:enlist 100.5);::]  -> 0.0137987
.qf.mkt.vol_garman_klass:{[w;p]
    if[.qf.mkt.vol_skip[`garman_klass;w;p]; :0n];
    w:.qf.mkt.vol_priced_bars w;
    if[.qf.mkt.vol_thin[`garman_klass;w]; :0n];
    b:.qf.mkt.vol_bar_logs w;
    half:0.5*(b`hl)*b`hl;
    drift:((2f*log 2f)-1f)*(b`co)*b`co;
    .qf.mkt.vol_finish[`garman_klass;.qf.mkt.vol_root sum half-drift]};

/ Rogers-Satchell volatility: allows a drift. Formula: sqrt( sum_i [ ln(H_i/C_i) ln(H_i/O_i) + ln(L_i/C_i) ln(L_i/O_i) ] ) (RS 1991).
/ @param w bars: bar_start, open, high, low, close
/ @param p (::)
/ @return one float, null with no bar
/ @eg .qf.mkt.vol_rogers_satchell[([] bar_start:enlist 2026.09.17D10:00:00;open:enlist 100f;high:enlist 101f;low:enlist 99f;close:enlist 100.5);::]  -> 0.01416041
.qf.mkt.vol_rogers_satchell:{[w;p]
    if[.qf.mkt.vol_skip[`rogers_satchell;w;p]; :0n];
    w:.qf.mkt.vol_priced_bars w;
    if[.qf.mkt.vol_thin[`rogers_satchell;w]; :0n];
    b:.qf.mkt.vol_bar_logs w;
    up:(b`hc)*b`ho;
    down:(b`lc)*b`lo;
    .qf.mkt.vol_finish[`rogers_satchell;.qf.mkt.vol_root sum up+down]};

/ Yang-Zhang volatility: independent of drift and of opening jumps, combining the overnight (close to open) variance,
/ the open-to-close variance and the Rogers-Satchell variance. With m = n-1 bars that have a previous close,
/ o_i = ln(O_i/C_(i-1)), c_i = ln(C_i/O_i), k = 0.34/(1.34+(m+1)/(m-1)), sample variances s_o^2, s_c^2 (divisor m-1)
/ and s_rs^2 the mean Rogers-Satchell term: sqrt( m * (s_o^2 + k s_c^2 + (1-k) s_rs^2) ) (YZ 2000).
/ @param w bars: bar_start, open, high, low, close
/ @param p (::)
/ @return one float, null with fewer than three bars
/ @eg .qf.mkt.vol_yang_zhang[([] bar_start:2026.09.17D10:00:00 2026.09.17D10:01:00 2026.09.17D10:02:00;open:100 100.5 101.5;high:101 102 102.5;low:99 100 100.8;close:100.5 101 102f);::]  -> 0.01800899
.qf.mkt.vol_yang_zhang:{[w;p]
    if[.qf.mkt.vol_skip[`yang_zhang;w;p]; :0n];
    w:.qf.mkt.vol_priced_bars w;
    if[.qf.mkt.vol_thin[`yang_zhang;w]; :0n];
    b:.qf.mkt.vol_bar_logs w;
    m:(count w)-1;
    o:log (1 _ `float$w`open)%(-1 _ `float$w`close);
    c:1 _ b`co;
    rs:1 _ ((b`hc)*b`ho)+((b`lc)*b`lo);
    k:0.34%(1.34+((m+1)%(m-1)));
    so:(m%(m-1))*var o;
    sc:(m%(m-1))*var c;
    srs:avg rs;
    .qf.mkt.vol_finish[`yang_zhang;.qf.mkt.vol_root m*((so+(k*sc))+((1f-k)*srs))]};

/ Average true range, in log terms: the mean of each bar's largest of its own range and its gaps from the previous
/ close (W 1978), the first bar having only its own range. Formula: mean_i max(ln(H_i/L_i), |ln(H_i/C_(i-1))|,
/ |ln(L_i/C_(i-1))|). A simple mean over the window's bars; per bar, not per window.
/ @param w bars: bar_start, open, high, low, close
/ @param p (::)
/ @return one float (a log return), null with no bar
/ @eg .qf.mkt.vol_atr[([] bar_start:2026.09.17D10:00:00 2026.09.17D10:01:00 2026.09.17D10:02:00;open:100 100.5 101.5;high:101 102 102.5;low:99 100 100.8;close:100.5 101 102f);::]  -> 0.01884258
.qf.mkt.vol_atr:{[w;p]
    if[.qf.mkt.vol_skip[`atr;w;p]; :0n];
    w:.qf.mkt.vol_priced_bars w;
    if[.qf.mkt.vol_thin[`atr;w]; :0n];
    hi:`float$w`high; lw:`float$w`low; cl:`float$w`close;
    pc:prev cl;
    own:log hi%lw;
    up:abs log hi%pc;
    down:abs log lw%pc;
    gaps:$[1<count w; (0f,(1_ up))|(0f,(1_ down)); 0f*own];
    .qf.mkt.vol_finish[`atr;avg own|gaps]};

/ The high-low range of the window in basis points: the log of the highest high over the lowest low, times 10000.
/ Formula: 10000 * ln(max_i H_i / min_i L_i).
/ @param w bars: bar_start, open, high, low, close
/ @param p (::)
/ @return one float (bps), null with no bar
/ @eg .qf.mkt.vol_hl_range_bps[([] bar_start:2026.09.17D10:00:00 2026.09.17D10:01:00 2026.09.17D10:02:00;open:100 100.5 101.5;high:101 102 102.5;low:99 100 100.8;close:100.5 101 102f);::]  -> 347.4295
.qf.mkt.vol_hl_range_bps:{[w;p]
    if[.qf.mkt.vol_skip[`hl_range_bps;w;p]; :0n];
    w:.qf.mkt.vol_priced_bars w;
    if[.qf.mkt.vol_thin[`hl_range_bps;w]; :0n];
    .qf.mkt.vol_finish[`hl_range_bps;1e4*log (max `float$w`high)%(min `float$w`low)]};

/ The registry rows of measures 15-20.
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`parkinson;`bars;`bar_start`open`high`low`close;()!();1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`garman_klass;`bars;`bar_start`open`high`low`close;()!();1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`rogers_satchell;`bars;`bar_start`open`high`low`close;()!();1;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`yang_zhang;`bars;`bar_start`open`high`low`close;()!();3;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`atr;`bars;`bar_start`open`high`low`close;()!();1;`ret;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`hl_range_bps;`bars;`bar_start`open`high`low`close;()!();1;`bps;`estimator);
