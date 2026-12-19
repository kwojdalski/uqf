/ lob_features_price.q - the order-book features of spread, price, shape and impact (.qf.mkt, #3125).
/ The contract (w, p, the registry, the time weighting) is lob.q's; these read the touch through
/ microstructure.q's primitives (spread_bps, microprice_divergence, book_slope) on the window's touch or
/ clean ladders, and every sweep through lob.q's one sweep (lob_sweep), so an additive and a full-amount
/ ladder are priced by one rule.
/ .
/ Every value is in basis points of a price unless its registry row says otherwise. A one-sided book has no
/ mid, so every feature here that divides by the mid is null on it, and the book's time counts against the
/ window's cover instead.

\d .

/ ---- spread and price ----

/ Private: spread_bps per book: microstructure.q's spread_bps on the window's touch. A crossed book's (bid over
/ ask) spread is null, as vol_quoted_spread leaves it out: weighed in, its negative spread pulled the window's spread
/ below every valid book's (#3340). A locked book's 0 stands.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_spread_bps_series:{[w;q] / noqa: QF016 the series signature every state feature shares
    t:.qf.mkt.lob_touch w;
    .qf.mkt.lob_uncrossed .qf.mkt.spread_bps[t 0;t 2]};

/ Private: a per-book spread with the crossed books' (negative) spreads nulled, so a crossed book counts against the
/ window's cover like a one-sided one rather than into its spread (#3340).
/ @param s a float per book
/ @return s, null where it is negative
/ @private
.qf.mkt.lob_uncrossed:{[s] f:`float$s; @[f;where f<0f;:;0n]};

/ The quoted spread, weighted by how long it stood. Formula: 1e4*(a0-b0)/mid of each
/ book's touch (0 when locked, null when one-sided or crossed - a crossed book is a bad book, #3340), reduced by agg.
/ @param w the window
/ @param p agg (twa), start, end, max_age
/ @return one float (bps), null below the feature's cover
/ @throws error when w lacks a column or a param is unknown, of the wrong type or out of range
/ @eg .qf.mkt.lob_spread_bps[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 2.25
.qf.mkt.lob_spread_bps:{[w;p] .qf.mkt.lob_state[`spread_bps;w;p]};

/ Private: sweep_spread_bps per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_sweep_spread_bps_series:{[w;q]
    size:.qf.mkt.lob_size_param[`sweep_spread_bps;q;`size];
    ask:.qf.mkt.lob_vwap[w;`ask;size];
    bid:.qf.mkt.lob_vwap[w;`bid;size];
    .qf.mkt.lob_uncrossed 1e4*(ask-bid)%w`mid};

/ The round-trip cost of a clip: 1e4*(VWAP_ask(size)-VWAP_bid(size))/mid, null when
/ either side cannot fill size (a full-amount ladder deals size at its first level that
/ covers it) or the sweep is crossed (a negative cost, #3340).
/ @param w the window
/ @param p size (1e6), agg (twa), start, end, max_age
/ @return one float (bps)
/ @throws error when size is not positive and finite, or as lob_params
/ @eg .qf.mkt.lob_sweep_spread_bps[.qf.demo.lob_window`full_amount;.qf.demo.lob_span,enlist[`size]!enlist 2e6]  -> 5f
.qf.mkt.lob_sweep_spread_bps:{[w;p] .qf.mkt.lob_state[`sweep_spread_bps;w;p]};

/ Private: the one-way cost of sweeping size from the mid, per book, in bps.
/ @param w the window
/ @param direction buy (lift the ask) or sell (hit the bid)
/ @param size the size
/ @return a float per book
/ @private
.qf.mkt.lob_cost_from_mid:{[w;direction;size]
    mid:w`mid;
    cost:$[direction=`buy; 1e4*((.qf.mkt.lob_vwap[w;`ask;size])-mid)%mid; 1e4*(mid-.qf.mkt.lob_vwap[w;`bid;size])%mid];
    / a crossed book's mid is no fair price to cost from (its cost came out negative and was averaged in, #3340)
    ?[(w`bid)>w`ask; 0n; cost]};

/ Private: sweep_cost_bps per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_sweep_cost_bps_series:{[w;q]
    size:.qf.mkt.lob_size_param[`sweep_cost_bps;q;`size];
    direction:.qf.util.param_choice[`lob;`sweep_cost_bps;q;`direction;`buy`sell];
    .qf.mkt.lob_cost_from_mid[w;direction;size]};

/ The one-way cost of a clip from the mid: buy 1e4*(VWAP_ask(size)-mid)/mid, sell
/ 1e4*(mid-VWAP_bid(size))/mid; null when the side cannot fill size or the book is crossed.
/ @param w the window
/ @param p size (1e6), direction (buy or sell, buy), agg (twa), start, end, max_age
/ @return one float (bps)
/ @throws error when size is not positive and finite, direction not buy or sell, or as lob_params
/ @eg .qf.mkt.lob_sweep_cost_bps[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`size]!enlist 2e6]  -> 1.6875
.qf.mkt.lob_sweep_cost_bps:{[w;p] .qf.mkt.lob_state[`sweep_cost_bps;w;p]};

/ Private: microprice_offset_bps per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_microprice_offset_bps_series:{[w;q] / noqa: QF016 the series signature every state feature shares
    t:.qf.mkt.lob_touch w;
    1e4*(.qf.mkt.microprice_divergence[t 0;t 1;t 2;t 3])%w`mid};

/ How far the touch sizes pull the fair price from the mid: 1e4*(microprice-mid)/mid,
/ the microprice (Va0*Pb0+Vb0*Pa0)/(Vb0+Va0) of microstructure.q on the touch. Signed:
/ positive when the bid queue is the larger.
/ @param w the window
/ @param p agg (twa), start, end, max_age
/ @return one float (bps)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_microprice_offset_bps[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 0.25
.qf.mkt.lob_microprice_offset_bps:{[w;p] .qf.mkt.lob_state[`microprice_offset_bps;w;p]};

/ Private: mid_last per book: the mid.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_mid_last_series:{[w;q] "f"$w`mid}; / noqa: QF016 the series signature every state feature shares

/ The mid in force at the window's end: the anchor other features are joined
/ against. Only the agg last; null when that book is one-sided.
/ @param w the window
/ @param p agg (last), start, end, max_age
/ @return one float (price)
/ @throws error as lob_params, and for an agg other than last
/ @eg .qf.mkt.lob_mid_last[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> 99.96
.qf.mkt.lob_mid_last:{[w;p] .qf.mkt.lob_state[`mid_last;w;p]};

/ The window's direction: 1e4*ln(mid_end/mid_start), the mids of the books in force
/ at start and at end. Null when there is no book at start or either is one-sided.
/ @param w the window
/ @param p start, end, max_age
/ @return one float (bps)
/ @throws error as lob_params
/ @eg .qf.mkt.lob_mid_return_bps[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> -4.0008
.qf.mkt.lob_mid_return_bps:{[w;p]
    q:.qf.mkt.lob_params[`mid_return_bps;w;p];
    if[.qf.mkt.lob_thin[`mid_return_bps;w;q]; :0n];
    t:w`time;
    m:"f"$w`mid;
    at_start:where t<=q`start;
    at_end:where t<=q`end;
    if[(0=count at_start) or 0=count at_end; :0n];
    / the opening book must be fresh at start: a day-old book is no mid to measure from (#3538)
    if[(q[`start]-t last at_start)>q`max_age; :0n];
    / and the closing book, whose mid is the end of the move: mid_last is null when it is stale, so is the move
    if[(q[`end]-t last at_end)>q`max_age; :0n];
    .qf.mkt.lob_finish[`mid_return_bps;1e4*log (m last at_end)%m last at_start]};

/ ---- shape and impact ----

/ Private: 1e4*|book_slope|/mid of one side per book, over its best `levels` usable
/ levels with full-amount sizes made marginal (lob_clean).
/ @param w the window
/ @param book_side bid or ask
/ @param levels how many levels
/ @return a float per book, null with fewer than two levels that add size
/ @private
.qf.mkt.lob_slope_side:{[w;book_side;levels]
    c:.qf.mkt.lob_clean[(.qf.mkt.lob_sides w) book_side;levels];
    1e4*(abs .qf.mkt.book_slope[c 0;c 1])%w`mid};

/ Private: slope_bps per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_slope_bps_series:{[w;q]
    levels:.qf.util.param_whole[`lob;`slope_bps;q;`levels;2];
    book_side:.qf.util.param_choice[`lob;`slope_bps;q;`book_side;`bid`ask];
    .qf.mkt.lob_slope_side[w;book_side;levels]};

/ The price given up per unit of depth on one side: 1e4*|P0-P_last|/(mid*sum size)
/ over the best `levels` usable levels (microstructure.q's book_slope on the truncated
/ ladder). On a full-amount ladder a level counts by the size it adds, and one that adds
/ none is left out. Null with fewer than two levels.
/ @param w the window
/ @param p levels (5, at least 2), book_side (bid or ask, bid), agg (twa), start, end, max_age
/ @return one float (bps per unit size)
/ @throws error when levels is not a whole number of at least 2, book_side not bid or ask, or as lob_params
/ @eg .qf.mkt.lob_slope_bps[.qf.demo.lob_window`full_amount;.qf.demo.lob_span]  -> 6.666667e-07
.qf.mkt.lob_slope_bps:{[w;p] .qf.mkt.lob_state[`slope_bps;w;p]};

/ Private: slope_asymmetry per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_slope_asymmetry_series:{[w;q]
    levels:.qf.util.param_whole[`lob;`slope_asymmetry;q;`levels;2];
    bid:.qf.mkt.lob_slope_side[w;`bid;levels];
    ask:.qf.mkt.lob_slope_side[w;`ask;levels];
    ?[(bid>0f) and ask>0f;log bid%ask;0n]};

/ Which side of the book is thin: ln(slope_bid/slope_ask) of slope_bps, positive when
/ the bid is the steeper (thinner) side. Null when either slope is zero or null.
/ @param w the window
/ @param p levels (5, at least 2), agg (twa), start, end, max_age
/ @return one float (ratio, a log)
/ @throws error when levels is not a whole number of at least 2, or as lob_params
/ @eg .qf.mkt.lob_slope_asymmetry[.qf.demo.lob_window`additive;.qf.demo.lob_span]  -> -0.002964566
.qf.mkt.lob_slope_asymmetry:{[w;p] .qf.mkt.lob_state[`slope_asymmetry;w;p]};

/ Private: the cost of sweeping size measured from the touch, per book, in bps:
/ buy 1e4*(VWAP_ask-a0)/a0, sell 1e4*(b0-VWAP_bid)/b0. A sweep that stays on the touch costs
/ exactly zero: its VWAP, (size*p)%size, can land an ulp off p, and that residue (1e-12 bps)
/ is not a cost, so a distance within 1e-12 of the touch's own price is zero.
/ @param w the window
/ @param direction buy or sell
/ @param size the size
/ @return a float per book
/ @private
.qf.mkt.lob_cost_from_touch:{[w;direction;size]
    t:$[direction=`buy; "f"$w`ask; "f"$w`bid];
    d:$[direction=`buy; (.qf.mkt.lob_vwap[w;`ask;size])-t; t-.qf.mkt.lob_vwap[w;`bid;size]];
    1e4*(?[(abs d)<=1e-12*abs t;0f*d;d])%t};

/ Private: book_lambda per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_book_lambda_series:{[w;q]
    size:.qf.mkt.lob_size_param[`book_lambda;q;`size];
    direction:.qf.util.param_choice[`lob;`book_lambda;q;`direction;`buy`sell];
    (.qf.mkt.lob_cost_from_touch[w;direction;size])%size};

/ The book's own price impact, read without trades: the cost of size from the touch
/ per unit of size, buy 1e4*(VWAP_ask(size)-a0)/a0/size (not sweep_cost_bps, which
/ adds the half-spread). Null when the side cannot fill size.
/ @param w the window
/ @param p size (1e6), direction (buy or sell, buy), agg (twa), start, end, max_age
/ @return one float (bps per unit size)
/ @throws error when size is not positive and finite, direction not buy or sell, or as lob_params
/ @eg .qf.mkt.lob_book_lambda[.qf.demo.lob_window`additive;.qf.demo.lob_span,enlist[`size]!enlist 2e6]  -> 2.812031e-07
.qf.mkt.lob_book_lambda:{[w;p] .qf.mkt.lob_state[`book_lambda;w;p]};

/ Private: impact_convexity per book.
/ @param w the window
/ @param q merged params
/ @return a float per book
/ @private
.qf.mkt.lob_impact_convexity_series:{[w;q]
    size1:.qf.mkt.lob_size_param[`impact_convexity;q;`size1];
    size2:.qf.mkt.lob_size_param[`impact_convexity;q;`size2];
    if[not size2>size1; '"lob_impact_convexity: param size2 must be larger than size1"];
    direction:.qf.util.param_choice[`lob;`impact_convexity;q;`direction;`buy`sell];
    c1:.qf.mkt.lob_cost_from_touch[w;direction;size1];
    c2:.qf.mkt.lob_cost_from_touch[w;direction;size2];
    ?[c1>0f;(c2%c1)%size2%size1;0n]};

/ Whether impact grows faster or slower than size: (cost(size2)/cost(size1)) /
/ (size2/size1), each cost from the touch as in book_lambda; 1 is linear, above 1
/ convex. Null when cost(size1) is zero (size1 fills at the touch) or either side
/ cannot fill.
/ @param w the window
/ @param p size1 (1e6), size2 (1e7, larger than size1), direction (buy or sell, buy), agg (twa), start, end, max_age
/ @return one float (ratio)
/ @throws error when a size is not positive and finite, size2 is not larger than size1, direction not buy or sell, or as lob_params
/ @eg .qf.mkt.lob_impact_convexity[.qf.demo.lob_window`additive;.qf.demo.lob_span,`size1`size2!2e6 4e6]  -> 0.875
.qf.mkt.lob_impact_convexity:{[w;p] .qf.mkt.lob_state[`impact_convexity;w;p]};

/ ---- the registry rows ----

.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`spread_bps;`state;`time`bid`ask`mid;()!();1;0.5;`bps);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`sweep_spread_bps;`state;`time`mid`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;enlist[`size]!enlist 1e6;1;0.5;`bps);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`sweep_cost_bps;`state;`time`mid`bid`ask`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`size`direction!(1e6;`buy);1;0.5;`bps);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`microprice_offset_bps;`state;`time`mid`bid`ask`bid_size`ask_size;()!();1;0.5;`bps);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit`agg`aggs!(`mid_last;`state;`time`mid;()!();1;0.5;`price;`last;enlist `last);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`mid_return_bps;`window;`time`mid;()!();1;0f;`bps);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`slope_bps;`state;`time`mid`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`levels`book_side!(5;`bid);1;0.5;`bps_per_size);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`slope_asymmetry;`state;`time`mid`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;enlist[`levels]!enlist 5;1;0.5;`ratio);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`book_lambda;`state;`time`bid`ask`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`size`direction!(1e6;`buy);1;0.5;`bps_per_size);
.qf.mkt.lob_register`name`kind`needs`defaults`min_obs`min_cover`unit!(`impact_convexity;`state;`time`bid`ask`bid_prices`bid_sizes`ask_prices`ask_sizes`ladder;`size1`size2`direction!(1e6;1e7;`buy);1;0.5;`ratio);

\d .
