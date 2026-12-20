/ benchmarks_fill.q - the benchmarks of our own fills (.qf.exec, #3067): the pre-trade cost estimate fitted on our own
/ history, and the two queue-position benchmarks of a passive fill. Level `fill`: a row is one of our fills and carries
/ the time its order was placed (placed_time) and whether it rested or crossed (liquidity, passive or aggressive); a
/ market row has neither and is null. The contract is benchmarks.q's, and so is the sign: a cost is positive when it
/ went against the trader.
/ .
/ PRE-TRADE COST, A FITTED MODEL. The cost a fill is expected to pay against the mid when its order was placed (its
/ arrival price), in bps, is a linear function of what was known at placement:
/ .
/   cost = intercept + spread * spread_bps + impact * 10000 * sigma * sqrt(size / volume)
/ .
/ spread_bps is the quoted spread at placement in bps of the mid, and the last term is the square-root impact of the
/ fill's share of the period's volume - the volume its session had printed before the placement, unless the caller
/ gives one, so the estimate reads nothing a trader placing the order could not have known. The three coefficients are not chosen: bench_pretrade_cost_fit estimates them by
/ ordinary least squares on our own history of fills (each one's realised cost against the same arrival mid), and
/ bench_pretrade_cost takes them as p`params and REFUSES to run without them. A model fitted on someone else's fills,
/ or never, is not our cost; a default can never stand in for a fit (the volatility library's fitted models, #3064,
/ refuse the same way). The fit and the estimate read the features through the one function, bench_cost_features, so
/ they cannot disagree about what a feature is.
/ .
/ QUEUE POSITION. A passive order waits behind the others at its price and is filled when the market comes to it. Two
/ benchmarks, one number each: queue_wait, the time it waited over the time a queue like it is expected to take, and
/ queue_drift, how far the mid moved between the placement and the fill - the adverse selection of resting.
/ .
/ References: the linear-in-spread and square-root-in-participation form of the expected cost after Almgren, Thum,
/ Hauptmann and Li (2005), Direct Estimation of Equity Market Impact, Risk 18(7); queue position and adverse selection
/ of passive fills after Moallemi and Yuan (2017), A Model for Queue Position Valuation in a Limit Order Book, working
/ paper, Columbia Business School.

\d .

/ The fewest usable fills a pre-trade cost model is fitted on: three coefficients from fewer is not an estimate.
.qf.exec.bench_fit_min_fills:20

/ A column of t, or a column of nulls when t has none: the columns of a higher level (a placement time, a liquidity flag)
/ are absent from a t of public prints, whose rows are null by the level gate and are not asked for them.
/ @param t the trades
/ @param col the column
/ @param null_value the null of the column's type
/ @return the column, or null_value for every row
/ @private
.qf.exec.bench_column:{[t;col;null_value] $[col in cols t; t col; (count t)#null_value]};

/ Each fill's placement time, null where it has none or where it is after the fill: an order is placed before it is
/ filled, so a later placement is a bad row, and reading the book there read the market after the fill (hunt 1220
/ execbench #6; queue_wait nulls it the same way).
/ @param t the trades
/ @return a timestamp per trade
/ @private
.qf.exec.bench_placed:{[t] p:.qf.exec.bench_column[t;`placed_time;0Np]; ?[p<=t`time;p;0Np]};

/ What the pre-trade cost model is built from at each fill: the spread at placement in bps, the impact feature
/ (10000 * sigma * sqrt(size / volume), in bps) and the mid at placement, which is also the arrival price its realised
/ cost is measured against. The one place a feature is computed, for the fit and for the estimate alike.
/ @param name the benchmark, for the message
/ @param t the fills: needs placed_time, size
/ @param m the market: needs book (time sym mid bid ask), trades (time sym size) when volume is not given (read before each placement)
/ @param q the merged params: sigma, volume, session_start, lag, max_age
/ @return a table spread_bps, impact_bps, mid aligned to t; null where a fill's inputs are absent
/ @throws error when sigma is null or not positive, or a volume vector is not one per trade, or for a bad lag or max_age
/ @private
.qf.exec.bench_cost_features:{[name;t;m;q]
    .qf.exec.bench_book_params[name;q];
    n:count t;
    sigma:.qf.exec.bench_per_trade[name;q;`sigma;n];
    placed:.qf.exec.bench_placed t;
    / the session's volume printed BEFORE the placement: the estimate is pre-trade, so a print after it is unknown (#3200)
    volume:.qf.exec.bench_period_volume[name;t;m;q;placed];
    found:.qf.exec.bench_asof[t;.qf.exec.bench_input[m;`book];enlist `sym;placed-q`lag;`mid`bid`ask;q`max_age];
    quoted:(found`ask)-found`bid;
    / a locked book (a zero spread) is a fresh book and a spread of 0 bps is an input; only a crossed book or no mid is no spread
    spread_bps:?[(quoted>=0f) and (found`mid)>0f;10000f*quoted%found`mid;0n];
    share:(`float$t`size)%volume;
    impact_bps:10000f*sigma*sqrt share;
    ([] spread_bps:spread_bps; impact_bps:impact_bps; mid:found`mid)};

/ The coefficients of a fitted model as the numbers they must be, refused by name otherwise: p`params is a dictionary
/ holding every key the model needs as a finite number.
/ @param name the benchmark
/ @param q its merged params
/ @param need the keys the model needs
/ @return the dictionary
/ @throws error naming the benchmark and what is wrong with params
/ @private
.qf.exec.bench_fitted_params:{[name;q;need]
    label:"bench_",string name;
    f:q`params;
    if[(not 99h=type f) or 0=count f;
        '(label,": param params is required - the dictionary bench_",string[name],"_fit returns, fitted on our own fills; a model is never run on defaults")];
    absent:need except key f;
    if[count absent; '(label,": param params lacks ",", " sv string absent)];
    vals:f need;
    if[not all (type each vals) in -5 -6 -7 -8 -9h; '(label,": param params must be numbers")];
    if[any (null vals) or (abs `float$vals)=0w; '(label,": param params must be finite numbers")];
    f};

/ The coefficients of the pre-trade cost model, estimated by ordinary least squares on a history of our own fills. Each
/ fill's realised cost is its price against the mid when its order was placed (.qf.exec.bench_cost, so positive is
/ worse for the trader); it is regressed on a constant, the spread at placement in bps and the impact feature
/ 10000 * sigma * sqrt(size / volume), by the normal equations. A fill without a placement time or book, a market row
/ and a row whose features cannot be formed are left out, and the fit needs at least bench_fit_min_fills of what is
/ left. Deterministic: the same fills and params give the same dictionary. A history whose features do not vary
/ independently (a constant spread, say) cannot be fitted and is refused.
/ @param t the history of fills, level fill: the trade vocabulary with placed_time
/ @param m the market: book (time sym mid bid ask), and trades when volume is not given
/ @param p sigma (the volatility over the horizon the cost is read at, a fraction; an atom or one per fill; required); volume (an atom or one per fill; default the session's tape volume printed before the placement); session_start; session_tz (default UTC); lag; max_age; a `params` key is ignored
/ @return a dictionary intercept, spread, impact (the coefficients), nobs (fills used), rmse and r2 (of the fit) - pass it as p`params of bench_pretrade_cost
/ @throws error when sigma is missing, there are too few usable fills, or the features are collinear
/ @eg .qf.exec.bench_pretrade_cost_fit[([] time:enlist 2026.09.17D10:00:05.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1e6; side:enlist 1; level:enlist `fill; placed_time:enlist 2026.09.17D10:00:00.000000000);::;enlist[`sigma]!enlist 0.004]  -> throws
.qf.exec.bench_pretrade_cost_fit:{[t;m;p]
    q:.qf.exec.bench_params_as["bench_pretrade_cost_fit";`pretrade_cost;t;m;p];
    features:.qf.exec.bench_cost_features[`pretrade_cost_fit;t;m;q];
    realised:.qf.exec.bench_cost[t`side;`float$t`price;features`mid];
    spread_bps:features`spread_bps;
    impact_bps:features`impact_bps;
    usable:(.qf.exec.bench_applies[`pretrade_cost;t]) and (not null realised) and (not null spread_bps) and not null impact_bps;
    n:`long$sum usable;
    if[n<.qf.exec.bench_fit_min_fills;
        '"bench_pretrade_cost_fit: needs at least ",string[.qf.exec.bench_fit_min_fills]," usable fills (a placement time and a book at it), got ",string n];
    design:(n#1f;spread_bps where usable;impact_bps where usable);
    y:realised where usable;
    varies:{[x] 0f<(max x)-min x} each 1_ design;
    if[not all varies; '"bench_pretrade_cost_fit: the features are collinear - the spread or the impact feature does not vary across the fills"];
    gram:design mmu flip design;
    gram_inv:inv gram;
    if[any null raze gram_inv; '"bench_pretrade_cost_fit: the features are collinear - the normal equations cannot be solved"];
    off_identity:max abs raze (gram_inv mmu gram)-3 3#1 0 0 0 1 0 0 0 1f;
    if[off_identity>1e-6; '"bench_pretrade_cost_fit: the features are collinear - the normal equations are ill-conditioned"];
    beta:gram_inv mmu (design mmu y);
    resid:y-(beta mmu design);
    sum_sq_resid:sum resid*resid;
    centred:y-avg y;
    sum_sq_total:sum centred*centred;
    `intercept`spread`impact`nobs`rmse`r2!(beta 0;beta 1;beta 2;n;sqrt sum_sq_resid%n;?[sum_sq_total>0f;1f-(sum_sq_resid%sum_sq_total);0n])};

/ The cost a fill is expected to pay against the mid when its order was placed, in bps, from a model fitted on our own
/ fills: intercept + spread * spread_bps + impact * 10000 * sigma * sqrt(size / volume). The model is
/ bench_pretrade_cost_fit's, passed as p`params; without it, or with one that is incomplete or not finite, the
/ benchmark refuses by name. Null for a fill with no placement time, no fresh book at it, or no volume.
/ @param t the fills judged, level fill: the trade vocabulary with placed_time
/ @param m the market: needs book (time sym mid bid ask), trades (time sym size) when volume is not given
/ @param p params (required: the bench_pretrade_cost_fit dictionary); sigma (required, a fraction; an atom or one per fill); volume (default the session's tape volume printed before the placement); session_start; session_tz (default UTC); lag (read the book this long before the placement); max_age
/ @return the expected cost in bps per fill
/ @throws error when params is missing, incomplete or not finite, sigma is null or not positive, or for a bad t, m or param
/ @eg .qf.exec.bench_pretrade_cost[([] time:enlist 2026.09.17D10:00:05.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1e6; side:enlist 1; level:enlist `fill; placed_time:enlist 2026.09.17D10:00:00.000000000);enlist[`book]!enlist ([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD; mid:enlist 1.1; bid:enlist 1.0999; ask:enlist 1.1001);`params`sigma`volume!(`intercept`spread`impact!0.3 0.5 1.0;0.004;1e8)]  -> ,5.209091
.qf.exec.bench_pretrade_cost:{[t;m;p]
    q:.qf.exec.bench_params[`pretrade_cost;t;m;p];
    f:.qf.exec.bench_fitted_params[`pretrade_cost;q;`intercept`spread`impact];
    features:.qf.exec.bench_cost_features[`pretrade_cost;t;m;q];
    spread_part:(f`spread)*features`spread_bps;
    impact_part:(f`impact)*features`impact_bps;
    .qf.exec.bench_finish[`pretrade_cost;t;(f`intercept)+spread_part+impact_part]};

/ The fills that rested and were hit: the passive ones. A fill with no liquidity flag is not known to be passive.
/ @param t the fills
/ @return a boolean vector aligned to t
/ @private
.qf.exec.bench_is_passive:{[t] (.qf.exec.bench_column[t;`liquidity;`])=`passive};

/ The time a passive fill waited in the queue over the time a queue like it is expected to take: (time - placed_time) /
/ expected_wait. Above 1 the order waited longer than expected - worse for a trader who wanted the fill; below 1 it
/ was filled sooner. Null for a fill that did not rest (aggressive or unflagged), one with no placement time or one
/ placed after it was filled, and where the expected wait is not positive. The expected wait is the caller's model
/ (a queue-position or fill-probability estimate); it is never defaulted.
/ @param t the fills judged, level fill: needs placed_time and liquidity
/ @param m the market: not read, (::)
/ @param p expected_wait (a positive timespan, an atom or one per fill; required)
/ @return the wait over the expected wait per fill
/ @throws error when expected_wait is null, not positive, or a vector that is not one per fill, or for a bad t or param
/ @eg .qf.exec.bench_queue_wait[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1; size:enlist 1e6; side:enlist 1; level:enlist `fill; placed_time:enlist 2026.09.17D10:00:00.000000000; liquidity:enlist `passive);::;enlist[`expected_wait]!enlist 0D00:00:20]  -> ,1.5
.qf.exec.bench_queue_wait:{[t;m;p]
    q:.qf.exec.bench_params[`queue_wait;t;m;p];
    n:count t;
    expected:q`expected_wait;
    if[not (type expected) in -16 16h; '"bench_queue_wait: param expected_wait must be a positive timespan, an atom or one per fill (a null is refused)"];
    if[$[0>type expected; not expected>0D; 0b]; '"bench_queue_wait: param expected_wait must be a positive timespan, an atom or one per fill (a null is refused)"];
    if[(0<type expected) and not n=count expected; '("bench_queue_wait: param expected_wait must be an atom or one per fill (",string[n],"), got ",string count expected)];
    expected_ns:`float$expected;
    expected_ns:?[expected_ns>0f;expected_ns;0n];
    waited:`float$(t`time)-.qf.exec.bench_column[t;`placed_time;0Np];
    ratio:?[waited>=0f;waited%expected_ns;0n];
    .qf.exec.bench_finish[`queue_wait;t;?[.qf.exec.bench_is_passive t;ratio;0n]]};

/ How far the mid moved between the placement of a passive order and its fill, in bps of the mid at the fill, signed
/ against the trader: positive when the mid fell for a buyer or rose for a seller. A passive order is filled when the
/ market comes to it, so a fill is conditioned on that move: the more positive it is, the more the resting was
/ adverse selection. (.qf.exec.bench_cost of the mid at placement against the mid at the fill.) Null for a fill that
/ did not rest, one with no placement time or one placed after it was filled, or no fresh book at either instant.
/ @param t the fills judged, level fill: needs placed_time and liquidity
/ @param m the market: needs book (time sym mid)
/ @param p lag (read the books this long before each instant, default 0D); max_age (default 5 seconds)
/ @return the adverse mid move in bps per fill
/ @throws error for a bad t, m or param
/ @eg .qf.exec.bench_queue_drift[([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.0999; size:enlist 1e6; side:enlist 1; level:enlist `fill; placed_time:enlist 2026.09.17D10:00:00.000000000; liquidity:enlist `passive);enlist[`book]!enlist ([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:30.000000000; sym:2#`EURUSD; mid:1.1000 1.0998);::]  -> ,1.818512
.qf.exec.bench_queue_drift:{[t;m;p]
    q:.qf.exec.bench_params[`queue_drift;t;m;p];
    .qf.exec.bench_book_params[`queue_drift;q];
    book:.qf.exec.bench_input[m;`book];
    at_placement:(.qf.exec.bench_asof[t;book;enlist `sym;(.qf.exec.bench_placed t)-q`lag;enlist `mid;q`max_age])`mid;
    at_fill:(.qf.exec.bench_asof[t;book;enlist `sym;(t`time)-q`lag;enlist `mid;q`max_age])`mid;
    / a zero or negative mid is no mid: null, as mid_at_trade (#3538)
    at_placement:?[at_placement>0f;at_placement;0n];
    at_fill:?[at_fill>0f;at_fill;0n];
    moved:.qf.exec.bench_cost[t`side;at_placement;at_fill];
    .qf.exec.bench_finish[`queue_drift;t;?[.qf.exec.bench_is_passive t;moved;0n]]};

\d .

/ The registry rows of the fill-level benchmarks.
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`pretrade_cost;`fill;`t.placed_time`book.time`book.sym`book.mid`book.bid`book.ask`trades.time`trades.sym`trades.size;.qf.exec.bench_book_defaults,`params`sigma`volume`session_start`session_tz!(()!();0n;0n;0D;`UTC);`bps;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`queue_wait;`fill;`t.placed_time`t.liquidity;enlist[`expected_wait]!enlist 0Nn;`ratio;`cost);
.qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`queue_drift;`fill;`t.placed_time`t.liquidity`book.time`book.sym`book.mid;.qf.exec.bench_book_defaults;`bps;`cost);
