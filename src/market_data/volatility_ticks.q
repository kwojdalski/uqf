/ volatility_ticks.q - the tick proxies, measures 21-27 of #3064 (.qf.mkt): volatility read off the SHAPE of the
/ price path - how often and how far the mid moves, whether it reverses - rather than off a sum of squared
/ returns. They need no regular grid: each reads the mid of every row (a mid that is not a price - null, zero, negative
/ or infinite - is left out, #3200), the moves being
/ the differences of consecutive mids, a zero move one that did not happen. Whether the mid moved is decided by one
/ rule, microstructure.q's mid_moves (q's tolerant =), and a price in ticks by its price_ticks, so these measures and
/ the Hawkes events agree on what a move is (#3340). The contract is volatility.q's.
/ .
/ References: tick balance and reversal after Hasbrouck (1991), J. Finance 46 (the trade-by-trade sign of
/ price moves); the reversal rate is the first-order negative autocorrelation of moves Roll (1984), J. Finance
/ 39 reads as the bid-ask bounce; arrival rate after Engle and Russell (1998), Econometrica 66.

\d .

/ Which rows of a window carry a mid that is a price: not null, positive and finite. A zero mid (a withdrawn book's
/ placeholder) read as a price was a move of the whole price to 0 and back (#3200).
/ @param w a window with mid
/ @return a boolean vector aligned to w
/ @private
.qf.mkt.vol_mid_priced:{[w] .qf.mkt.vol_is_price w`mid};

/ The successive moves of a window's mid, the mids that are not prices left out and zero moves kept: mid_moves'
/ rule, so a mid one ulp away from the last (a spread widening symmetrically) is a zero move, not a 2.2e-16 one (#3340).
/ @param w a window with mid
/ @return the differences of the priced mids, a float vector
/ @private
.qf.mkt.vol_mid_moves:{[w]
    .qf.mkt.mid_moves (`float$w`mid) where .qf.mkt.vol_mid_priced w};

/ The tick size a measure needs, refused when it is missing: a null tick would read every move as zero ticks.
/ @param name the measure
/ @param q its merged params
/ @return the tick size
/ @throws error when tick is not positive, or is infinite (an infinite tick read every move as zero ticks, #3265)
/ @private
.qf.mkt.vol_need_tick:{[name;q]
    if[not (q`tick)>0f; '("vol_",string[name],": param tick must be the positive price increment, e.g. 0.00001")];
    .qf.util.param_finite[`vol;name;`tick;q`tick];
    `float$q`tick};

/ Tick balance: the share of up moves less the share of down moves among all consecutive mid pairs, a signed
/ drift proxy in [-1,1]. Formula: (#up - #down) / n, n the number of consecutive pairs, zero moves included.
/ @param w a window with time and mid
/ @param p (::)
/ @return one float (a ratio), null with fewer than two mids
/ @eg .qf.mkt.vol_tick_balance[([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02 2026.09.17D10:00:03;mid:100 101 101 100.5);::]  -> 0f
.qf.mkt.vol_tick_balance:{[w;p]
    if[.qf.mkt.vol_skip[`tick_balance;w;p]; :0n];
    d:.qf.mkt.vol_mid_moves w;
    .qf.mkt.vol_finish[`tick_balance;$[0=count d; 0n; ((sum d>0f)-(sum d<0f))%count d]]};

/ Reversal rate: the share of consecutive non-zero moves that change direction - near 1 when the mid bounces
/ between two levels (noise), near 0 when it trends. Formula: #{i: sign d_i <> sign d_(i-1)} / (m-1) over the m non-zero moves.
/ @param w a window with time and mid
/ @param p (::)
/ @return one float (a ratio), null with fewer than two non-zero moves
/ @eg .qf.mkt.vol_tick_reversal[([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02 2026.09.17D10:00:03;mid:100 101 100 101f);::]  -> 1f
.qf.mkt.vol_tick_reversal:{[w;p]
    if[.qf.mkt.vol_skip[`tick_reversal;w;p]; :0n];
    d:.qf.mkt.vol_mid_moves w;
    s:signum d where d<>0f;
    .qf.mkt.vol_finish[`tick_reversal;$[2>count s; 0n; (sum (1_ s)<>(-1_ s))%((count s)-1)]]};

/ Mid-change intensity: how often the mid moves, in moves per second of the window's span. Formula:
/ #{d_i <> 0} / (t_end - t_first in seconds): the moves are counted over the priced rows, t_first is the first priced
/ row and t_end the window's last row, priced or not - the span Hawkes' vol_mid_events measures. A window that ends on
/ one-sided books still ends there: measured to the last priced row, the quiet tail was left out and the rate
/ overstated (#3376).
/ @param w a window with time and mid
/ @param p (::)
/ @return one float (moves per second), null with fewer than two priced mids or when the span is not positive
/ @eg .qf.mkt.vol_tick_intensity[([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02;mid:100 101 101f);::]  -> 0.5
.qf.mkt.vol_tick_intensity:{[w;p]
    if[.qf.mkt.vol_skip[`tick_intensity;w;p]; :0n];
    t:(w`time) where .qf.mkt.vol_mid_priced w;
    if[2>count t; :.qf.mkt.vol_finish[`tick_intensity;0n]];
    d:.qf.mkt.vol_mid_moves w;
    span:(`float$(last w`time)-first t)%1e9;
    .qf.mkt.vol_finish[`tick_intensity;$[span>0f; (sum d<>0f)%span; 0n]]};

/ Mean absolute move in ticks: how far the mid goes when it moves. Formula: mean_{d_i<>0} |d_i| / tick.
/ @param w a window with time and mid
/ @param p tick (the price increment; required)
/ @return one float (ticks), null when the mid never moves
/ @throws error when tick is not a positive increment
/ @eg .qf.mkt.vol_tick_move[([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02;mid:100 100.5 100.5);enlist[`tick]!enlist 0.25]  -> 2f
.qf.mkt.vol_tick_move:{[w;p]
    q:.qf.mkt.vol_params[`tick_move;w;p];
    tick:.qf.mkt.vol_need_tick[`tick_move;q];
    if[.qf.mkt.vol_thin[`tick_move;w]; :0n];
    d:.qf.mkt.vol_mid_moves w;
    moves:abs d where d<>0f;
    .qf.mkt.vol_finish[`tick_move;$[0=count moves; 0n; (avg moves)%tick]]};

/ Distinct levels touched: how many different mid prices the window visited, a range-in-ticks proxy. With a
/ tick, mids are first rounded to it by price_ticks (a half tick away from zero, the half judged tolerantly: a one-tick
/ spread's mid sits on one, #3340), so jitter below a tick is one level. Without a tick, two mids are one level when
/ mid_moves' rule says the mid did not move between them. Formula: #distinct round(mid/tick), or #distinct mid.
/ @param w a window with time and mid
/ @param p tick (the price increment, null for exact mids; a negative or zero tick is refused)
/ @return one float (a count), null with no mid
/ @eg .qf.mkt.vol_tick_levels[([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02;mid:100 100.5 100f);::]  -> 2f
.qf.mkt.vol_tick_levels:{[w;p]
    q:.qf.mkt.vol_params[`tick_levels;w;p];
    if[not null q`tick; .qf.mkt.vol_need_tick[`tick_levels;q]];
    if[.qf.mkt.vol_thin[`tick_levels;w]; :0n];
    m:(`float$w`mid) where .qf.mkt.vol_mid_priced w;
    if[0=count m; :0n];
    / exact distinct kept two mids one ulp apart as two levels; sorted, a level is where the mid moves (#3340)
    n:$[(q`tick)>0f; count distinct .qf.mkt.price_ticks[m;q`tick]; 1+sum 0f<>.qf.mkt.mid_moves asc m];
    .qf.mkt.vol_finish[`tick_levels;`float$n]};

/ Longest same-direction run: the most consecutive non-zero moves of one sign - a momentum burst, the longest
/ run of upticks or downticks. Zero moves are skipped, not counted. Formula: max length of a run of equal sign d_i, d_i<>0.
/ @param w a window with time and mid
/ @param p (::)
/ @return one float (a count), null when the mid never moves
/ @eg .qf.mkt.vol_tick_run[([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02 2026.09.17D10:00:03 2026.09.17D10:00:04;mid:100 101 102 101 102f);::]  -> 2f
.qf.mkt.vol_tick_run:{[w;p]
    if[.qf.mkt.vol_skip[`tick_run;w;p]; :0n];
    d:.qf.mkt.vol_mid_moves w;
    s:signum d where d<>0f;
    if[0=count s; :0n];
    run_id:sums 1,(1_ s)<>(-1_ s);
    .qf.mkt.vol_finish[`tick_run;`float$max count each group run_id]};

/ Trade arrival rate: trades per second over the window. Over the trades' own span (no `window`) it is (n-1) / seconds
/ from the first trade to the last - .qf.mkt.span_arrival_rate, the rule trade_arrival_rate uses, since n trades hold
/ n-1 gaps (#3154). Over a `window` the caller states it is n / window seconds: every trade arrived inside that window,
/ and a window quiet at its ends counts those seconds - so one trade is 1 / window and none is 0, not null: a stated
/ window has a length whatever traded in it (#3200).
/ @param w trades with time
/ @param p window (a positive timespan; null: the span of the trades themselves)
/ @throws error when window is set and is not a positive timespan
/ @return one float (trades per second), null when the trades' own span is not positive
/ @eg .qf.mkt.vol_trade_rate[([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02;price:100 100 100f);::]  -> 1f
.qf.mkt.vol_trade_rate:{[w;p]
    q:.qf.mkt.vol_params[`trade_rate;w;p];
    t:w`time;
    if[not null q`window;
        .qf.util.param_span[`vol;`trade_rate;q;`window];
        :.qf.mkt.vol_finish[`trade_rate;(sum not null t)%(`float$q`window)%1e9]];
    if[.qf.mkt.vol_thin[`trade_rate;w]; :0n];
    .qf.mkt.vol_finish[`trade_rate;.qf.mkt.span_arrival_rate t]};

/ The registry rows of measures 21-27.
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`tick_balance;`book;`time`mid;()!();2;`ratio;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`tick_reversal;`book;`time`mid;()!();3;`ratio;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`tick_intensity;`book;`time`mid;()!();2;`rate_per_s;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`tick_move;`book;`time`mid;enlist[`tick]!enlist 0n;2;`ticks;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`tick_levels;`book;`time`mid;enlist[`tick]!enlist 0n;1;`count;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`tick_run;`book;`time`mid;()!();2;`count;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`trade_rate;`trade;enlist`time;enlist[`window]!enlist 0Nn;2;`rate_per_s;`proxy);
