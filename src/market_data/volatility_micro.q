/ volatility_micro.q - the microstructure measures, 28-36 of #3064 (.qf.mkt): the cost and noise of trading read off
/ the quotes and the trade tape rather than off a price path. The contract (w, p, units, the registry) is
/ volatility.q's. The book measures read the depth ladders (bid_prices bid_sizes ask_prices ask_sizes) through
/ microstructure.q's own primitives (spread_bps, microprice, order_book_imbalance, ofi, queue_depletion_rate) and
/ never re-derive them; the trade measures read time, price, size, side.
/ .
/ References: Roll (1984), J. Finance 39 (the effective spread from the serial covariance of price changes); Kyle
/ (1985), Econometrica 53 (lambda, the price impact of signed order flow); Amihud (2002), J. Financial Markets 5
/ (illiquidity as return per unit traded); Cont, Kukanov, Stoikov (2014), J. Financial Econometrics 12 (order flow
/ imbalance).

\d .

/ A vector with its nulls and infinities left out: sdev, var and dev of an infinite element are 0w on KDB-X and 0n on
/ PeachQ, and an infinity is no observation either way (#3401).
/ @param x a float vector
/ @return x without its nulls and infinities
/ @private
.qf.mkt.vol_present:{[x] x where (not null x) and 0w>abs x};

/ The sample standard deviation of a vector, nulls left out, null with fewer than two values.
/ @param x a float vector
/ @return its sample standard deviation
/ @private
.qf.mkt.vol_sample_dev:{[x]
    v:.qf.mkt.vol_present x;
    $[2>count v; 0n; sdev v]};

/ The windows' quotes in the shape microstructure.q's Tier 2 functions read: the four ladders and a constant sym.
/ @param w a window with time and the four depth ladders
/ @return a quotes table
/ @private
.qf.mkt.vol_as_quotes:{[w]
    ([] time:w`time; sym:(count w)#`vol; bid_prices:w`bid_prices; bid_sizes:w`bid_sizes; ask_prices:w`ask_prices; ask_sizes:w`ask_sizes)};

/ Roll's spread: the effective bid-ask spread implied by the bounce of trade prices, in basis points of the mean price.
/ Formula: 2 * sqrt(-cov(d_t, d_(t-1))) / mean(price) * 10^4, d the price changes between consecutive trades (Roll
/ 1984). The model needs a negative serial covariance; a window whose covariance is not negative (a trend, no bounce)
/ has no Roll spread and is null. A covariance within 1e-10 of the mean squared change of zero is not negative: a steady
/ trend's is zero up to float noise, whose sign differed between interpreters and read as a spread of 4e-8 bps (#3265).
/ @param w trades with time and price
/ @param p (::)
/ @return one float (bps), null with fewer than three price changes or a non-negative serial covariance
/ @eg .qf.mkt.vol_roll_spread[([] time:2026.09.17D10:00:00+1000000000*til 5;price:100 101 100 101 100f);::]  -> 187.8106
.qf.mkt.vol_roll_spread:{[w;p]
    if[.qf.mkt.vol_skip[`roll_spread;w;p]; :0n];
    px:(`float$w`price) where .qf.mkt.vol_is_price w`price;
    d:1_ deltas px;
    if[3>count d; :0n];
    c:cov[1_ d;-1_ d];
    .qf.mkt.vol_finish[`roll_spread;$[c<neg 1e-10*avg d*d; 1e4*(2f*sqrt neg c)%avg px; 0n]]};

/ Quoted spread: the mean top-of-book spread in basis points of the mid, over the window's books. Formula:
/ mean_t 10^4 (ask0_t - bid0_t) / mid_t, by microstructure.q's spread_bps; a row without a price at the touch is left
/ out, and so is a withdrawn one (size 0 at the touch, when the book carries sizes) and a crossed one (bid above ask): its negative spread is a bad book, and averaged in it pulled the mean
/ below every real spread (#3200). A locked book (spread 0) counts.
/ @param w a book with bid_prices and ask_prices
/ @param p (::)
/ @return one float (bps), null when no row has an uncrossed touch
/ @eg .qf.mkt.vol_quoted_spread[([] time:2026.09.17D10:00:00+1000000000*til 2;bid_prices:(enlist 99.5;enlist 99f);ask_prices:(enlist 100.5;enlist 101f));::]  -> 150f
.qf.mkt.vol_quoted_spread:{[w;p]
    if[.qf.mkt.vol_skip[`quoted_spread;w;p]; :0n];
    s:.qf.mkt.vol_uncrossed_spreads w;
    .qf.mkt.vol_finish[`quoted_spread;$[0=count s; 0n; avg s]]};

/ The quoted spreads of a window's books in bps, the rows without a touch or with a crossed one left out.
/ @param w a book with bid_prices and ask_prices
/ @return a float vector
/ @private
.qf.mkt.vol_uncrossed_spreads:{[w]
    s:.qf.mkt.spread_bps[w`bid_prices;w`ask_prices];
    / a withdrawn touch (size 0, #1210) is no quote: vol_book's own mid and bid/ask are null there, so is its spread
    if[all `bid_sizes`ask_sizes in cols w; ts:.qf.mkt.top_sides w; s:?[(not null ts`bid) and not null ts`ask;s;0n]];
    s:.qf.mkt.vol_present s;
    s where s>=0f};

/ Spread volatility: the sample standard deviation of the quoted spread across the window's books, in basis points -
/ how unsteadily the market is quoted. Formula: sdev_t(spread_bps_t), over the books with an uncrossed touch (as
/ vol_quoted_spread).
/ @param w a book with bid_prices and ask_prices
/ @param p (::)
/ @return one float (bps), null with fewer than two priced, uncrossed books
/ @eg .qf.mkt.vol_spread_vol[([] time:2026.09.17D10:00:00+1000000000*til 4;bid_prices:(enlist 99.5;enlist 99f;enlist 99.5;enlist 99f);ask_prices:(enlist 100.5;enlist 101f;enlist 100.5;enlist 101f));::]  -> 57.73503
.qf.mkt.vol_spread_vol:{[w;p]
    if[.qf.mkt.vol_skip[`spread_vol;w;p]; :0n];
    .qf.mkt.vol_finish[`spread_vol;.qf.mkt.vol_sample_dev .qf.mkt.vol_uncrossed_spreads w]};

/ Microprice volatility: the realised volatility of the size-weighted microprice, sampled on the same calendar grid
/ and with the same formula as vol_rv, so it compares directly with the mid's. Formula: sqrt(sum r_i^2), r_i the log
/ returns of microstructure.q's microprice on the grid.
/ @param w a book with the four depth ladders
/ @param p step, start and end as for vol_rv
/ @throws error when step is not a positive timespan
/ @return one float (vol), null with fewer than two grid microprices
/ @eg .qf.mkt.vol_microprice_vol[([] time:2026.09.17D10:00:00+1000000000*til 3;bid_prices:(enlist 99.5;enlist 100.5;enlist 99.5);bid_sizes:3#enlist enlist 1f;ask_prices:(enlist 100.5;enlist 101.5;enlist 100.5);ask_sizes:3#enlist enlist 1f);::]  -> 0.01407189
.qf.mkt.vol_microprice_vol:{[w;p]
    q:.qf.mkt.vol_params[`microprice_vol;w;p];
    .qf.mkt.vol_clock_params[`microprice_vol;q;`calendar];
    if[.qf.mkt.vol_thin[`microprice_vol;w]; :0n];
    micro:.qf.mkt.microprice[w`bid_prices;w`bid_sizes;w`ask_prices;w`ask_sizes];
    r:.qf.mkt.vol_returns_for[([] time:w`time; mid:micro);q;`calendar];
    .qf.mkt.vol_finish[`microprice_vol;.qf.mkt.vol_root .qf.mkt.vol_rv_var r]};

/ Imbalance volatility: the sample standard deviation of the multi-level order book imbalance across the window's
/ books, a ratio in [-1,1] - how violently the queue pressure swings. Formula: sdev_t(OBI_t), OBI = (sum bid - sum
/ ask)/(sum bid + sum ask) over the first `levels` levels (microstructure.q's order_book_imbalance). A book with no
/ size left over those levels - a withdrawal, as superbook publishes one - has no imbalance and is left out, not
/ scored as a perfectly balanced 0 (#3388).
/ @param w a book with bid_sizes and ask_sizes
/ @param p levels (how many levels to aggregate, 3)
/ @throws error when levels is not a whole number of at least 1, whatever the window's length
/ @return one float (ratio), null with fewer than two books
/ @eg .qf.mkt.vol_imbalance_vol[([] time:2026.09.17D10:00:00+1000000000*til 4;bid_sizes:(enlist 3f;enlist 1f;enlist 3f;enlist 1f);ask_sizes:(enlist 1f;enlist 3f;enlist 1f;enlist 3f));enlist[`levels]!enlist 1]  -> 0.5773503
.qf.mkt.vol_imbalance_vol:{[w;p]
    q:.qf.mkt.vol_params[`imbalance_vol;w;p];
    .qf.util.param_whole[`vol;`imbalance_vol;q;`levels;1];
    if[.qf.mkt.vol_thin[`imbalance_vol;w]; :0n];
    n:`long$q`levels;
    obi:.qf.mkt.order_book_imbalance[w`bid_sizes;w`ask_sizes;n];
    withdrawn:0f=.qf.mkt.sum_levels[w`bid_sizes;n]+.qf.mkt.sum_levels[w`ask_sizes;n];
    obi:.qf.mkt.vol_present ?[withdrawn;0n;obi];
    / a constant imbalance has an sdev of float noise whose size depends on the interpreter; it is 0 (#3265, #3401)
    .qf.mkt.vol_finish[`imbalance_vol;$[2>count obi; 0n; .qf.math.is_flat obi; 0f; sdev obi]]};

/ Depth depletion rate: the mean share of the top queue that drains between consecutive books, both sides pooled -
/ a high rate is a book being hit or pulled. Formula: mean over sides and books t>=1 of queue_depletion_rate
/ (microstructure.q: max(V_prev-V,0)/V_prev with the price held, 0 when the price improves, 1 when it worsens).
/ @param w a book with time and the four depth ladders
/ @param p (::)
/ @return one float (ratio), null with fewer than two books
/ @eg .qf.mkt.vol_depth_depletion[([] time:2026.09.17D10:00:00+1000000000*til 3;bid_prices:3#enlist enlist 99.5;bid_sizes:(enlist 10f;enlist 5f;enlist 5f);ask_prices:3#enlist enlist 100.5;ask_sizes:(enlist 10f;enlist 10f;enlist 0f));::]  -> 0.375
.qf.mkt.vol_depth_depletion:{[w;p]
    if[.qf.mkt.vol_skip[`depth_depletion;w;p]; :0n];
    quotes:.qf.mkt.vol_as_quotes w;
    bid:.qf.mkt.queue_depletion_rate[quotes;`vol;`bid];
    ask:.qf.mkt.queue_depletion_rate[quotes;`vol;`ask];
    s:.qf.mkt.vol_present bid,ask;
    .qf.mkt.vol_finish[`depth_depletion;$[0=count s; 0n; avg s]]};

/ OFI variance: the sample variance of the top-of-book order flow imbalance across the window's books, in size
/ units squared - how much net queue pressure the window carried, whichever way. Formula: svar_t(OFI_t), OFI the
/ Cont-Kukanov-Stoikov flow of microstructure.q's ofi (the first book has no predecessor and is left out).
/ @param w a book with time and the four depth ladders
/ @param p (::)
/ @return one float (size squared), null with fewer than two OFI values or books that hold no level at all
/ @eg .qf.mkt.vol_ofi_var[([] time:2026.09.17D10:00:00+1000000000*til 3;bid_prices:3#enlist enlist 99.5;bid_sizes:(enlist 10f;enlist 12f;enlist 9f);ask_prices:3#enlist enlist 100.5;ask_sizes:3#enlist enlist 10f);::]  -> 12.5
.qf.mkt.vol_ofi_var:{[w;p]
    if[.qf.mkt.vol_skip[`ofi_var;w;p]; :0n];
    / books with no level at all measure nothing: ofi reads two absent snapshots as a flow of zero, which is not a variance of zero
    if[not any 0<(count each w`bid_prices)|count each w`ask_prices; :.qf.mkt.vol_finish[`ofi_var;0n]];
    flow:.qf.mkt.vol_present .qf.mkt.ofi[.qf.mkt.vol_as_quotes w;`vol];
    .qf.mkt.vol_finish[`ofi_var;$[2>count flow; 0n; svar flow]]};

/ Kyle's lambda: the price impact of order flow, the slope of the log price change on the signed volume that caused
/ it (Kyle 1985; estimated by OLS as in Hasbrouck 2009). Formula: lambda = cov(r_i, q_i) / var(q_i), r_i the log
/ return from trade i-1 to trade i, q_i = side_i * size_i (side 1 buy, -1 sell, 0 unknown counts as no flow).
/ @param w trades with time, price, size and side
/ @param p (::)
/ @return one float (impact: log return per unit of size), null with fewer than two trades after the first or no variation in signed volume
/   (.qf.math.is_flat: a constant flow's variance is float noise, and dividing by it gave up to 1e13 on PeachQ, #3265)
/ @eg .qf.mkt.vol_kyle_lambda[([] time:2026.09.17D10:00:00+1000000000*til 4;price:100f*exp 0 0.001 -0.001 0.002;size:1 1 2 3f;side:1 1 -1 1);::]  -> 0.001
.qf.mkt.vol_kyle_lambda:{[w;p]
    if[.qf.mkt.vol_skip[`kyle_lambda;w;p]; :0n];
    px:`float$w`price;
    flow:(`float$w`side)*`float$w`size;
    ok:(.qf.mkt.vol_is_price px) and not null flow;
    r:.qf.mkt.vol_log_returns px where ok;
    signed:1_ flow where ok;
    if[2>count r; :0n];
    if[.qf.math.is_flat signed; :0n];
    .qf.mkt.vol_finish[`kyle_lambda;(cov[r;signed])%var signed]};

/ Amihud illiquidity: the average absolute return per unit traded, over the window's bars - how far a unit of
/ volume moves the price (Amihud 2002, there with daily close-to-close returns and dollar volume; here the window is
/ cut into `step` bars and the volume is the traded size). The return of a bar is close to close: from the last price
/ of the previous bar that traded to its own last price, as Amihud's daily return is. Formula: mean_k |ln(close_k /
/ close_(k-1))| / V_k over the bars k after the first with V_k > 0. A bar's own first-to-last move missed every move
/ between bars, so a price stepping 1% each bar on one trade a bar read as perfectly liquid (#3200).
/ @param w trades with time, price and size
/ @param p step (the bar width, 1 minute)
/ @return one float (impact: log return per unit of size), null when fewer than two bars traded or none after the first has volume
/ @throws error when step is not a positive timespan
/ @eg .qf.mkt.vol_amihud[([] time:2026.09.17D10:00:00+30000000000*til 4;price:100 101 101 100f;size:5 5 4 6f);::]  -> 0.0009950331
.qf.mkt.vol_amihud:{[w;p]
    q:.qf.mkt.vol_params[`amihud;w;p];
    step:.qf.util.param_span[`vol;`amihud;q;`step];
    if[.qf.mkt.vol_thin[`amihud;w]; :0n];
    px:`float$w`price;
    sz:`float$w`size;
    ok:(.qf.mkt.vol_is_price px) and (not null sz) and sz>=0f;
    d:([] time:(w`time) where ok; px:px where ok; sz:sz where ok);
    b:`bar xasc 0!select close:last px, vol:sum sz by bar:step xbar time from d;
    b:update ret:log close%prev close from b;
    e:select from b where not null ret, vol>0f;
    .qf.mkt.vol_finish[`amihud;$[0=count e; 0n; avg (abs e`ret)%e`vol]]};

/ The registry rows of measures 28-36.
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`roll_spread;`trade;`time`price;()!();4;`bps;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`quoted_spread;`book;`time`bid_prices`ask_prices;()!();1;`bps;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`spread_vol;`book;`time`bid_prices`ask_prices;()!();2;`bps;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`microprice_vol;`book;`time`bid_prices`bid_sizes`ask_prices`ask_sizes;.qf.mkt.vol_grid_defaults;2;`vol;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`imbalance_vol;`book;`time`bid_sizes`ask_sizes;enlist[`levels]!enlist 3;2;`ratio;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`depth_depletion;`book;`time`bid_prices`bid_sizes`ask_prices`ask_sizes;()!();2;`ratio;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`ofi_var;`book;`time`bid_prices`bid_sizes`ask_prices`ask_sizes;()!();3;`size2;`proxy);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`kyle_lambda;`trade;`time`price`size`side;()!();3;`impact;`estimator);
.qf.mkt.vol_register`name`input`needs`defaults`min_obs`unit`kind!(`amihud;`trade;`time`price`size;enlist[`step]!enlist 0D00:01;2;`impact;`proxy);
