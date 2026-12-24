/ markout_measures.q - the measures the markout core adds to every (execution, horizon): markout_mid, markout_spread and
/ markout_vol, with the measure_status that says why one is null (.qpipe.transform.markout_measures, #3135, #3136, #3137).
/ .
/ Its own namespace, as markout_routes is: markout_core.q is held to one responsibility and a line budget, and a process's
/ load plan resolves a namespace to the one file that defines it. Everything here is called by markout_core.q at run time,
/ never at load, so the load order of the files does not matter.

\d .

/ THE VOLATILITY LOOKBACK (#3137)
/ .
/ markout_vol scales a markout by the recent volatility of the reference mid. It exists only when the spec sets `vol_lookback`,
/ a timespan: the mid is priced on a fixed grid (vol_step) over that span BEFORE the fill - every grid point is strictly before
/ source_time, the same nanosecond t0 reads at, so no later book is ever seen - and sigma is the sample standard deviation of the
/ grid's log returns, per square root of a second. Without the key nothing is read and the column is null. The grid points are
/ priced by the same references as t0 (t0_refs), so a routed or policy-priced domain is scaled by the mid it is marked against.

/ The spacing of the volatility grid. Fixed, not a spec key: one more knob would be one more way for two runs to differ.
.qpipe.transform.markout_measures.vol_step:0D00:00:01

/ The least share of the grid's returns that must be priced for sigma to count: half of them, and never fewer than two.
/ @param intervals the number of grid intervals in the lookback
/ @return the fewest priced returns that make sigma
/ @eg .qpipe.transform.markout_measures.vol_min_returns 300  ->  150
.qpipe.transform.markout_measures.vol_min_returns:{[intervals] 2|intervals div 2}

/ Refuse a volatility lookback that is not a whole number of grid steps, two or more.
/ @param vl the vol_lookback
/ @return vl
/ @throws error when vl is not a timespan atom, is shorter than two steps, or is not a multiple of the step
/ @eg .qpipe.transform.markout_measures.require_vol_lookback 0D00:05:00  ->  0D00:05:00
.qpipe.transform.markout_measures.require_vol_lookback:{[vl]
    st:.qpipe.transform.markout_measures.vol_step;
    if[not (-16h=type vl) and (vl>=2*st) and vl<0Wn; '"markout_core: vol_lookback must be a timespan of at least two ",string[st]," steps"];
    if[0<(`long$vl) mod `long$st; '"markout_core: vol_lookback must be a whole number of ",string[st]," steps"];
    vl}

/ The offsets from an execution at which the volatility grid is priced: t0's own nanosecond before the fill, then each step
/ further back. None without vol_lookback. What probe_offsets adds, so a twin reads the books the core asks for.
/ @param spec the spec
/ @return a timespan list, negative offsets, nearest the fill first; empty without vol_lookback
/ @throws error when vol_lookback is not a finite whole number of steps (require_vol_lookback): 0Wn built a grid of 2^63 offsets
/ @eg .qpipe.transform.markout_measures.vol_offsets[enlist[`vol_lookback]!enlist 0D00:00:02]  ->  -0D00:00:00.000000001 -0D00:00:01.000000001 -0D00:00:02.000000001
.qpipe.transform.markout_measures.vol_offsets:{[spec]
    if[not `vol_lookback in key spec; :`timespan$()];
    k:`long$.qpipe.transform.markout_measures.require_vol_lookback[spec`vol_lookback]%.qpipe.transform.markout_measures.vol_step;
    steps:.qpipe.transform.markout_measures.vol_step*(til (k+1));
    neg .qpipe.transform.markout_routes.t0_lag+steps}

/ Private: sigma of each frame row's execution: the sample standard deviation of the log returns of its mid on the grid
/ before the fill, per square root of a second; null where fewer than vol_min_returns returns were priced or the mid never moved.
/ @private
.qpipe.transform.markout_measures.vol_sigma:{[domain;spec;tob;fr;n;ma;vr]
    st:.qpipe.transform.markout_measures.vol_step;
    k:`long$spec[`vol_lookback]%st;
    m:(count fr) div n;
    / each execution once per grid point, execution-major, its instant moved back so t0_refs (which reads one nanosecond before) lands on the grid
    g:(fr m*til n) raze (k+1)#'til n;
    back:st*((count g)#til (k+1));
    g:update t0:t0-back from g;
    r:.qpipe.transform.markout_routes.t0_refs[domain;spec;tob;g;.qpipe.transform.markout_routes.chain_legs g;count g;ma;vr];
    mids:(k+1) cut r`ref0;
    / a pair of mids q's tolerant = calls equal is no move (mid_moves' rule): an ulp of float noise is not volatility
    lr:{[k;x] a:x til k; b:x 1+til k; y:?[(a=b) and not null a;0f;log a%b]; ?[(y>-0w) and y<0w;y;0n]}[k] each mids;
    cnt:{sum not null x} each lr;
    s1:sum each lr;
    s2:{sum x*x} each lr;
    mean_sq:(s1*s1)%cnt;
    v:(s2-mean_sq)%(cnt-1);
    ok:(cnt>=.qpipe.transform.markout_measures.vol_min_returns k) and v>0f;
    per:?[ok;(sqrt v)%sqrt (`float$st)%1e9;0n];
    per ((til count fr) div m)}

/ Private: the measures of every frame row: markout_mid, markout_spread, markout_vol and measure_status. All are null where the
/ reference is missing (the status names the cause), markout_spread where the half-spread at the fill is null, zero or crossed
/ (`no_spread, never a division by zero) and markout_vol where sigma is thin or the horizon has no length (`thin_vol); the
/ status names the FIRST reason a measure is null. markout_vol is null, and never asked for, without vol_lookback.
/ @param sigma vol_sigma's per-row value, or :: without vol_lookback
/ @private
.qpipe.transform.markout_measures.measures:{[fr;ref0;ref1;bid0;ask0;k0;k1;sigma]
    side:`float$fr`side;
    seen:(k0=`ok) and k1=`ok;
    half:0.5*(ask0-bid0);
    tm:side*(ref1-fr`price);
    secs:abs ((`float$fr`horizon)%1e9);
    mid:?[seen;side*(ref1-ref0);0n];
    spread:?[seen and half>0f;tm%half;0n];
    volon:not sigma~(::);
    sg:$[volon; sigma; (count fr)#0n];
    scale:sg*sqrt secs;
    vol:?[seen and scale>0f;(tm%fr`price)%scale;0n];
    thin:volon and not scale>0f;
    st:?[k1<>`ok;k1;?[k0<>`ok;k0;?[not half>0f;`no_spread;?[thin;`thin_vol;`ok]]]];
    `markout_mid`markout_spread`markout_vol`measure_status!(mid;spread;vol;st)}

\d .
