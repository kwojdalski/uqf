/ benchmarks_cost.q - the benchmarks that are themselves a cost, a ratio or a sigma (.qf.exec, #3067): the post-trade
/ reversion, the spread capture, the square-root impact estimate and the volatility-normalised cost. Level `market`,
/ kind `cost`. The contract is benchmarks.q's, and so is the sign: a cost is positive when it went against the trader.
/ .
/ These are not prices turned into costs by bench_cost_vs: each is a different object - a cost of the move after the
/ trade, a share of the quoted spread, the cost a model expects, a cost over the instrument's volatility. Where a price
/ goes into a cost the one conversion, .qf.exec.bench_cost, is the one used.
/ .
/ References: the square-root law of impact, after Almgren, Thum, Hauptmann and Li (2005), Direct Estimation of Equity
/ Market Impact, Risk 18(7), and Toth et al. (2011), Anomalous Price Impact and the Critical Nature of Liquidity in
/ Financial Markets, Phys. Rev. X 1; effective spread and its ratio to the quoted spread after Hasbrouck (2007),
/ Empirical Market Microstructure, ch. 5; post-trade reversion as the transitory part of impact after Almgren and Chriss
/ (2000), Optimal Execution of Portfolio Transactions, J. Risk 3.

\d .

/ Post-trade reversion: how much of the price paid was given back afterwards. For each horizon the cost of the trade
/ price against the mid that horizon after the trade (.qf.exec.bench_cost: positive for a buyer when the mid is then
/ below the price paid, for a seller when it is above, so the price came back); the curve of those costs is read by
/ .qf.exec.curve_shape, and the benchmark is its `end` (the cost at the last horizon) or its `peak` (the cost furthest
/ from zero, signed). A trade whose curve is missing any horizon - a mid older than max_age, or none - is null: a
/ curve with a hole is not read.
/ @param t the trades judged
/ @param m the market: needs book (time sym mid)
/ @param p horizons (timespans after the trade, default 1s, 10s, 1m); stat (end or peak, default end); max_age (default 5 seconds)
/ @return the reversion cost in bps per trade, null where any horizon is unpriced
/ @throws error when horizons is not a list of distinct positive timespans, stat is not end or peak, or for a bad t, m or param
/ @eg .qf.exec.bench_reversion[([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);enlist[`book]!enlist ([] time:2026.09.17D10:00:01.000000000 2026.09.17D10:00:10.000000000; sym:2#`EURUSD; mid:1.1000 1.1001);`horizons`stat!(0D00:00:01 0D00:00:10;`end)]  -> ,0.9090083
.qf.exec.bench_reversion:{[t;m;p]
    q:.qf.exec.bench_params[`reversion;t;m;p];
    stat:.qf.util.param_choice[`bench;`reversion;q;`stat;`end`peak];
    .qf.util.param_span[`bench;`reversion;q;`max_age];
    horizons:(),q`horizons;
    if[(not 16h=type horizons) or (0=count horizons) or not all horizons>0D; '"bench_reversion: param horizons must be a list of positive timespans, e.g. 0D00:00:01 0D00:00:10"];
    / refused here, whatever the book holds: a repeat was found only once a trade was priced, by curve_shape (#3266)
    if[(count horizons)>count distinct horizons; '"bench_reversion: param horizons must be distinct, got ",.Q.s1 horizons];
    horizons:asc horizons;
    book:.qf.exec.bench_input[m;`book];
    if[0=count book; :.qf.exec.bench_finish[`reversion;t;.qf.exec.bench_null t]];
    price:`float$t`price;
    / ONE as-of lookup over every (horizon, trade) pair, horizon-major, then cut back into one column per
    / horizon: the lookup sorts and joins the whole book, and was paid once per horizon (#3102 item 33)
    n:count t;
    pairs:t raze (count horizons)#enlist til n;
    mid:(.qf.exec.bench_asof[pairs;book;enlist `sym;raze (t`time)+/:horizons;enlist `mid;q`max_age])`mid;
    costs:{[t;price;mid] .qf.exec.bench_cost[t`side;price;mid]}[t;price;] each $[n; n cut mid; (count horizons)#enlist `float$()];
    curves:flip costs;
    whole:where all each not null curves;
    v:(count t)#0n;
    shapes:.qf.exec.curve_shape[horizons;] each curves whole;
    v[whole]:`float$shapes@\:stat;
    .qf.exec.bench_finish[`reversion;t;v]};

/ Spread capture: the share of the quoted spread the trade paid, the effective spread over the quoted one,
/ 2*side*(price-mid) / (ask-bid), at the book in force at the trade (less lag). 1 is a trade that crossed the whole
/ spread (bought at the ask, sold at the bid), 0 one done at the mid, and below 0 one done better than the mid. Null
/ when there is no fresh book or the book is locked or crossed (no positive spread to divide by).
/ @param t the trades judged
/ @param m the market: needs book (time sym bid ask)
/ @param p lag (read the book this long before the trade, default 0D); max_age (default 5 seconds)
/ @return the spread-capture ratio per trade
/ @throws error for a bad t, m or param
/ @eg .qf.exec.bench_spread_capture[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1003; size:enlist 1e6; side:enlist 1);enlist[`book]!enlist ([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; bid:enlist 1.0999; ask:enlist 1.1003);::]  -> ,1f
.qf.exec.bench_spread_capture:{[t;m;p]
    q:.qf.exec.bench_params[`spread_capture;t;m;p];
    .qf.exec.bench_book_params[`spread_capture;q];
    found:.qf.exec.bench_asof[t;.qf.exec.bench_input[m;`book];enlist `sym;(t`time)-q`lag;`bid`ask;q`max_age];
    mid:0.5*((found`bid)+found`ask);
    effective:.qf.exec.eff_spread[t`side;`float$t`price;mid;1f];
    quoted:(found`ask)-found`bid;
    .qf.exec.bench_finish[`spread_capture;t;?[quoted>0f;effective%quoted;0n]]};

/ Square-root impact: the cost a trade of this size is expected to pay, coef * sigma * sqrt(size / volume), in bps
/ (the square-root law: impact grows with the root of the share of the period's volume the trade is). sigma is the
/ instrument's volatility over the period (a fraction, 0.004 for 40 bps) and volume the volume of that period in the
/ size unit; the period is the session. coef is the fitted constant, of order one: a caller's own estimate, so it has
/ no default and a missing one is refused. Volume is a param, or the session's public volume read off the tape.
/ Sigma is a param too (an atom, or one per trade); when the volatility library lands (#3064) a measure's value
/ goes in here.
/ @param t the trades judged
/ @param m the market: needs trades (time sym size) when volume is not given
/ @param p coef (the fitted constant; required); sigma (the period's volatility, a fraction; required); volume (the period's volume, an atom or one per trade; default the session's tape volume); session_start (default 0D); session_tz (the zone session_start is read in, default UTC)
/ @return the expected cost in bps per trade, null where the volume is unknown or not positive
/ @throws error when coef or sigma is null or not positive, or for a bad t, m or param
/ @eg .qf.exec.bench_sqrt_impact[([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1e6; side:enlist 1);::;`coef`sigma`volume!(1f;0.004;1e8)]  -> ,4f
.qf.exec.bench_sqrt_impact:{[t;m;p]
    q:.qf.exec.bench_params[`sqrt_impact;t;m;p];
    n:count t;
    coef:.qf.util.param_positive[`bench;`sqrt_impact;q;`coef];
    sigma:.qf.exec.bench_per_trade[`sqrt_impact;q;`sigma;n];
    volume:.qf.exec.bench_period_volume[`sqrt_impact;t;m;q;::];
    share:(`float$t`size)%volume;
    root:sqrt share;
    impact:sigma*root;
    .qf.exec.bench_finish[`sqrt_impact;t;10000f*coef*impact]};

/ The volume of the period each trade is judged against: the volume param (an atom, or one per trade) when it is given,
/ else the public volume read off the tape. The one rule every benchmark that sizes a trade against the market's volume
/ uses. With no cutoff ((::), the square-root impact) it is the whole session the trade sits in, a hindsight volume;
/ with a cutoff per trade (the pre-trade cost estimate, at the placement) it is the volume the session the cutoff sits
/ in had printed strictly before the cutoff - what was known then (#3200: the whole session read prints after it).
/ @param name the benchmark, for the message
/ @param t the trades
/ @param m the market: needs trades (time sym size) when volume is not given
/ @param q the merged params, holding volume and session_start
/ @param cutoff (::) for the whole session, or a timestamp per trade to read the session's volume before
/ @return a float vector aligned to t, null where the volume is unknown or not positive
/ @throws error when session_start is not a time of day, or a volume vector is not one per trade
/ @private
.qf.exec.bench_period_volume:{[name;t;m;q;cutoff]
    start:.qf.exec.bench_session_start[name;q];
    given:$[0>type q`volume; not null q`volume; 1b];
    tape:.qf.exec.bench_input[m;`trades];
    $[given; .qf.exec.bench_per_trade[name;q;`volume;count t];
        (::)~cutoff; .qf.exec.bench_session_volume[t;tape;start];
        .qf.exec.bench_session_volume_before[t;tape;start;cutoff]]};

/ The public volume each trade's session had printed before a cutoff: the tape's sizes of the instrument at times in
/ [the open of the session the cutoff sits in, the cutoff). Read off the volume clock, so a print at or after the
/ cutoff never counts.
/ @param t the trades: sym
/ @param tape the public trades: time, sym and size; may be empty
/ @param start the session start and its zone (bench_session_start)
/ @param cutoff the instant to read before, one per trade
/ @return a float vector aligned to t, null where the cutoff is null or nothing printed before it in its session
/ @private
.qf.exec.bench_session_volume_before:{[t;tape;start;cutoff]
    n:count t;
    if[(0=n) or 0=count tape; :.qf.exec.bench_null t];
    opens:.qf.exec.bench_zoned_open[.qf.exec.bench_zoned_session[cutoff;start];start];
    timed:not null cutoff;
    / a null cutoff is read at any instant and nulled after, so the clock is never asked at a null time
    filler:2000.01.01D00:00:00.000000000;
    clock:last .qf.exec.bench_volume_clock[tape;(t`sym),t`sym;(filler^cutoff),filler^opens];
    volume:(n#clock)-n _ clock;
    ?[timed and volume>0f;volume;0n]};

/ The public volume of the session each trade sits in: the sum of the tape's sizes per instrument and session, over the
/ prints .qf.exec.bench_volume_prints counts - the volume clock's rule, so a correction print is not volume here either.
/ @param t the trades
/ @param tape the public trades: time, sym and size; may be empty
/ @param start the session start and its zone (bench_session_start)
/ @return a float vector aligned to t, null where the tape has nothing of that instrument and session
/ @private
.qf.exec.bench_session_volume:{[t;tape;start]
    if[(0=count t) or 0=count tape; :.qf.exec.bench_null t];
    tape:tape where .qf.exec.bench_volume_prints tape;
    tape_key:.qf.exec.bench_group_key (tape`sym;.qf.exec.bench_zoned_session[tape`time;start]);
    t_key:.qf.exec.bench_group_key (t`sym;.qf.exec.bench_zoned_session[t`time;start]);
    totals:0!select total:sum `float$size by tape_key from ([] tape_key:tape_key; size:tape`size);
    volume:.qf.exec.bench_lookup[totals`tape_key;totals`total;t_key];
    ?[volume>0f;volume;0n]};

/ Volatility-normalised cost: the cost of the trade against the mid at the trade (the half-spread and whatever else
/ it paid beyond the mid), in bps, over sigma, the instrument's volatility in bps (sigma, a fraction, times 10000).
/ A cost of 0.5 sigma is half a standard deviation of the period's price move: trades in a calm and a volatile
/ market compare. Sigma is a param (an atom, or one per trade) - the volatility library's measure (#3064) once it
/ lands - over the horizon the caller wants the cost read against.
/ @param t the trades judged
/ @param m the market: needs book (time sym mid)
/ @param p sigma (the volatility over the horizon, a fraction; required); lag (default 0D); max_age (default 5 seconds)
/ @return the cost in units of sigma per trade, null where there is no fresh mid or the sigma is not positive
/ @throws error when sigma is null or not positive, or for a bad t, m or param
/ @eg .qf.exec.bench_vol_norm_cost[([] time:enlist 2026.09.17D10:00:01.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1011; size:enlist 1e6; side:enlist 1);enlist[`book]!enlist ([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; mid:enlist 1.1);enlist[`sigma]!enlist 0.0005]  -> ,2f
.qf.exec.bench_vol_norm_cost:{[t;m;p]
    q:.qf.exec.bench_params[`vol_norm_cost;t;m;p];
    .qf.exec.bench_book_params[`vol_norm_cost;q];
    sigma:.qf.exec.bench_per_trade[`vol_norm_cost;q;`sigma;count t];
    mid:(.qf.exec.bench_asof[t;.qf.exec.bench_input[m;`book];enlist `sym;(t`time)-q`lag;enlist `mid;q`max_age])`mid;
    cost:.qf.exec.bench_cost[t`side;`float$t`price;mid];
    .qf.exec.bench_finish[`vol_norm_cost;t;cost%(10000f*sigma)]};

\d .

/ The registry rows of the benchmarks that are a cost, a ratio or a sigma.
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`reversion;`market;`book.time`book.sym`book.mid;`horizons`stat`max_age!(0D00:00:01 0D00:00:10 0D00:01;`end;.qf.mkt.reference_max_age);`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`spread_capture;`market;`book.time`book.sym`book.bid`book.ask;.qf.exec.bench_book_defaults;`ratio;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`sqrt_impact;`market;`trades.time`trades.sym`trades.size;`coef`sigma`volume`session_start`session_tz!(0n;0n;0n;0D;`UTC);`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`vol_norm_cost;`market;`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults,enlist[`sigma]!enlist 0n;`sigma;`cost);
