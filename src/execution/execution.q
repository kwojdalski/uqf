/ execution.q - eFX execution-quality analytics: markouts, effective
/ spread, slippage and quoting/fill statistics.
/ .
/ Sign convention used throughout: side is 1 for a client/algo buy (long
/ base currency) and -1 for a sell. Every *cost* style metric (eff_spread,
/ slippage) is positive when it went against the side taking the trade;
/ markout is positive when the market moved in that side's favour after
/ the trade (i.e. positive markout received by a client is "toxic flow"
/ from a liquidity provider's point of view - flip side to view it from
/ the LP's side of the same trade).

\d .

/ Post-trade price movement: how far the reference/mid price has moved,
/ in pips, from the trade price by the time ref_price was observed.
/ ref_price may be a single price or a vector of prices at several
/ horizons (t+1s, t+10s, t+60s, ...) - the function vectorises naturally.
/ @param side 1 for a buy, -1 for a sell
/ @param price the execution price
/ @param ref_price the reference/mid price at the markout horizon (atom or vector)
/ @param pip_factor the pair's pips per unit of price - .qf.px.pip_factor pair (EURUSD 10000, USDJPY 100, EURCZK 1000, USDIDR 1)
/ @return the markout, in pips
/ @throws error naming markout when a side is not 1 or -1
/ @eg .qf.exec.markout[1;1.1000;1.1010;10000]  -> 10f
.qf.exec.markout:{[side;price;ref_price;pip_factor] .qf.util.require_sides[`markout;side]; if[(abs type ref_price) in 5 6h; ref_price:"j"$ref_price]; side*pip_factor*(ref_price-price)};

/ The columns every markout-at-horizons result has, in order: `time` is the
/ instant the reference price was read (trade_time + horizon), then the pair.
/ One fixed shape (#626), so direct and synthetic markouts join with uj and
/ no library-wide setting can reorder or rename them; a caller that needs
/ another name renames at its own boundary.
.qf.exec.markout_cols:`time`sym`trade_time`horizon`price`ref_price`markout_pips

/ Markout at one or more time horizons after each trade, looking up the
/ reference mid itself via an as-of join against a quote table - the
/ table-native companion to markout, for when you have trades and quotes
/ as tables rather than an already-aligned ref_price vector. For each
/ trade and each horizon, finds the most recent quote at or before
/ trade_time+horizon (same semantics as kdb+'s aj) and computes markout
/ against its mid. A trade/horizon pair with no quote at or before the
/ target time gets a null ref_price and a null markout_pips - filter with
/ `where not null markout_pips` if you want to drop those rather than see
/ them. A quote older than .qf.mkt.reference_max_age at the target time, or
/ a mid that is not positive, is no reference and gives nulls too (#3145).
/ @param quotes table with columns `sym`time`mid - need not be
/   pre-sorted, this sorts its own copy before joining
/ @param trades table with columns `sym`time`side`price, and pip_factor:
/   a null or absent one is the pair's .qf.px.pip_factor (#3145 REF-14), a given
/   one is used as given, so a crypto or custom unit keeps its own
/ @param horizons a timespan, or list of timespans, to look ahead from
/   each trade's time, e.g. 0D00:00:01 0D00:00:10 0D00:01:00 for 1s/10s/1m
/ @return a table with one row per (trade, horizon), in markout_cols:
/   `time`sym`trade_time`horizon`price`ref_price`markout_pips, `time
/   being trade_time+horizon. cross_markout_at_horizons and
/   cross_impact_at_horizons below return the same columns, so direct and
/   synthetic markouts join with uj. Rows are trade-major in the input order of
/   trades. Any other column of trades (anything beyond `sym`time`side`price`pip_factor,
/   e.g. a fill_id or book) is carried through AFTER those columns, repeated per
/   horizon, so a consumer reads it from the row instead of pairing by position.
/   A keyed trades table (fills keyed on fill_id) is unkeyed first, its key
/   carried through the same way (#2433)
/ @throws error naming every column missing from trades (`sym`time`side`price)
/   or quotes (`sym`time`mid) - checked explicitly up front so a malformed/mistyped
/   table fails loudly here rather than surfacing as a bare `domain error deep inside aj;
/   or if horizons is not a timespan or list of timespans (a bare long would be read
/   as nanoseconds without complaint), a side is not 1 or -1, or a given
/   pip_factor is not positive and finite
/ @eg .qf.exec.markout_at_horizons[mid_quotes;markout_trades;0D00:00:01 0D00:00:10]
.qf.exec.markout_at_horizons:{[quotes;trades;horizons]
    .qf.exec.markout_at_horizons_within[quotes;trades;horizons;.qf.mkt.reference_max_age]};

/ markout_at_horizons with the staleness limit as an argument.
/ @param quotes table with columns `sym`time`mid, in any order
/ @param trades table with columns `sym`time`side`price, and pip_factor (null
/   or absent: the pair's .qf.px.pip_factor)
/ @param horizons a timespan, or list of timespans
/ @param max_age the oldest a quote may be at the target time, a timespan; 0Wn for no limit
/ @return the table markout_at_horizons returns
/ @throws error as markout_at_horizons does, or when max_age is not a non-negative timespan
/ @eg .qf.exec.markout_at_horizons_within[mid_quotes;markout_trades;0D00:00:01 0D00:00:10;0D00:01]
.qf.exec.markout_at_horizons_within:{[quotes;trades;horizons;max_age]
    .qf.exec.require_horizons[`markout_at_horizons;horizons];
    .qf.mkt.require_max_age[`markout_at_horizons;max_age];
    .qf.util.require_cols[`markout_at_horizons;`trades;trades;`sym`time`side`price];
    .qf.util.require_cols[`markout_at_horizons;`quotes;quotes;`sym`time`mid];
    / require_cols reads a keyed table's key columns too, but indexing one by
    / row number looks the numbers up as keys: a bare 'length (#2433)
    trades:0!trades;
    .qf.util.require_sides[`markout_at_horizons;trades`side];
    pip_factors:.qf.exec.trade_pip_factors[`markout_at_horizons;trades];
    horizon_list:$[0>type horizons; enlist horizons; horizons];
    num_trades:count trades;
    num_horizons:count horizon_list;
    / Built from typed vectors, not `cross` - (til 0) cross ... is a general
    / empty list, and indexing it threw on zero trades. Trade-major order,
    / as cross gave: trade 0 at every horizon, then trade 1.
    trade_idx:"j"$raze num_horizons#'til num_trades;
    horizon_idx:(num_trades*num_horizons)#til num_horizons;
    exp_trades:trades trade_idx;
    exp_horizons:horizon_list horizon_idx;
    target_time:exp_trades[`time]+exp_horizons;
    lookup_tbl:([] sym:exp_trades`sym; time:target_time);
    / The prevailing quote at each target time: the shared as-of rule (.qf.mkt,
    / #1223), sorting its own copy of quotes; stale, missing or non-positive is none.
    joined:.qf.mkt.lookup[quotes;lookup_tbl;`keys`ref_time`event_time`attach`tolerance!(enlist `sym;`time;`time;enlist[`mid]!enlist `mid;max_age)];
    ref_price:joined`mid;
    ref_price:@[ref_price;where not (`ok=joined`status) and ref_price>0;:;first 0#ref_price];
    markout_pips:.qf.exec.markout[exp_trades`side;exp_trades`price;ref_price;pip_factors trade_idx];
    base:flip .qf.exec.markout_cols!(target_time;exp_trades`sym;exp_trades`time;exp_horizons;exp_trades`price;ref_price;markout_pips);
    extra_cols:(cols trades) except `sym`time`side`price`pip_factor,.qf.exec.markout_cols;
    $[count extra_cols; base,'extra_cols#exp_trades; base]};

/ ------------------------------------------------ CROSS-PAIR MARKOUTS (#626)
/ .
/ Markouts and impact on synthetic cross pairs: execution measurements
/ built on .qf.mkt's reference pricing, which is why they live here and not
/ in pricing - pricing does not depend on execution.

/ Private: refuse horizons that are not a timespan or list of timespans.
/ A timestamp plus a long is a timestamp, so 500 meant as milliseconds
/ would silently become a 500-nanosecond horizon and a plausible markout.
/ Shared by markout_at_horizons and the cross markouts below.
/ @throws error naming the caller and the type it was given
/ @private
.qf.exec.require_horizons:{[fn_name;horizons]
    if[not (abs type horizons)=16h;
        '(string fn_name),": horizons must be a timespan or list of timespans, e.g. 0D00:00:01, got type ",string type horizons];
    }

/ Markout at one or more horizons around a single trade on a synthetic
/ cross pair - the cross_book_at-based analogue of execution.q's
/ markout_at_horizons, for pairs with no quoted mid of their own to as-of
/ join against (a synthetic AUDPLN, priced by chaining whatever's in
/ `quotes`, rather than a plain pair already sitting in a `sym`time`mid
/ quote table). Horizons are timespans, as markout_at_horizons' are, and
/ the result has its columns, so a direct pair's markouts and a synthetic
/ pair's join with uj. A horizon may be negative (looking backward from
/ the trade, e.g. neg 0D00:00:00.5 for "500ms before"); markout sign
/ convention matches execution.q's markout.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair traded, any format ccy.q's normalize_ccy_pair accepts
/ @param trade_time the trade's own timestamp
/ @param side 1 for a buy, -1 for a sell
/ @param price the execution price
/ @param pip_factor the pair's pips per unit of price (EURUSD 10000, USDJPY 100, EURCZK 1000, USDIDR 1); null is the pair's own .qf.px.pip_factor, a given one must be positive and finite
/ @param horizons a timespan, or list of timespans, offset from
/   trade_time - negative looks backward, 0D00:00:00 is at the trade itself,
/   positive looks forward
/ @param ref_size the (typically negligible) size to sweep for the
/   reference price at each horizon - a synthetic pair has no single
/   quoted mid, so this is priced the same way any other cross_book_at
/   call is, not looked up directly
/ @return a table, one row per horizon, in markout_at_horizons' shape:
/   `time`sym`trade_time`horizon`price`ref_price`markout_pips  -
/   ref_price/markout_pips are null, rather than throwing, for a horizon at
/   which cross_ref_price_at has no reference (a leg with no quote yet or a stale one, #3145)
/ @throws error if horizons is not a timespan or list of timespans (a bare
/   long would add nanoseconds to trade_time without complaint), if quotes
/   is missing a required column, isn't sorted
/   `sym`time xasc (checked explicitly here rather than left to leak out of
/   cross_ref_price_at's protective error handling as a misleading null -
/   see cross_ref_price_at's own comment), or if no chain of pairs
/   currently in quotes connects sym's two currencies (same check
/   cross_markout_decomp does, for the same reason - a permanently
/   unbridgeable sym is a structural problem, not "no quote yet")
/ @eg .qf.exec.cross_markout_at_horizons[quotes;`AUDPLN;trade_time;1;2.5650;10000;0D00:00:00.001*-500 -300 0 100 300;1]
/ @eg .qf.exec.cross_markout_at_horizons[quotes;`AUDPLN;trade_time;1;2.5650;10000;neg 0D00:00:00.5;1]  -> a single backward-looking horizon, 500ms before the trade
.qf.exec.cross_markout_at_horizons:{[quotes;sym;trade_time;side;price;pip_factor;horizons;ref_size]
    .qf.exec.require_horizons[`cross_markout_at_horizons;horizons];
    .qf.util.require_depth_quotes[`cross_markout_at_horizons;quotes]; quotes:0!quotes;
    if[not quotes~`sym`time xasc quotes;
        '"cross_markout_at_horizons: quotes must be sorted `sym`time xasc for an as-of lookup - try `sym`time xasc quotes first"];
    horizons:horizons,();
    cross_sym:.qf.px.normalize_ccy_pair sym;
    path:.qf.mkt.cross_decomp[distinct quotes`sym;cross_sym];
    if[0=count path;
        legs:.qf.px.ccy_pair_legs cross_sym;
        '"cross_markout_at_horizons: no chain of available pairs in quotes connects ",string[legs`base]," and ",string legs`quote];
    target_time:trade_time+horizons;
    ref_price:.qf.mkt.cross_ref_prices_on_path[`cross_markout_at_horizons;quotes;cross_sym;path;target_time;ref_size;.qf.mkt.reference_max_age];
    markout_pips:.qf.exec.markout[side;price;ref_price;.qf.exec.pair_pip_factor[`cross_markout_at_horizons;cross_sym;pip_factor]];
    n:count horizons;
    flip .qf.exec.markout_cols!(target_time;n#cross_sym;n#trade_time;horizons;n#price;ref_price;markout_pips)};

/ Decompose a synthetic cross pair's price move between two times into
/ exact per-leg contributions, by revaluing one leg at a time - in the
/ chain's own order (cross_decomp) - from its t0 book to its t1 book,
/ and attributing each step's resulting cross-mid change to that leg. Each
/ step reprices the full cross book, including bid/ask inversion and
/ bridge-currency depth, with the same primitives as cross_book_at. This
/ is exact (contribution_pips sums exactly to
/ pip_factor*(cross_mid[t1]-cross_mid[t0]), not an approximation), but it
/ is ORDER-DEPENDENT: attributing leg 2's move happens with leg 1 already
/ held at its t1 book, so which leg "gets credit" for a move that
/ happens to coincide with another leg's move depends on chain order -
/ a well-known property of any sequential/waterfall-style attribution,
/ not a bug.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair, any format ccy.q's normalize_ccy_pair accepts
/ @param t0 the earlier reference time
/ @param t1 the later reference time
/ @param pip_factor the pair's pips per unit of price (EURUSD 10000, USDJPY 100, EURCZK 1000, USDIDR 1); null is the pair's own .qf.px.pip_factor, a given one must be positive and finite
/ @param ref_size the size to sweep in the cross pair's base currency;
/   also used for the standalone leg mids reported in price_t0/price_t1
/ @return a table, one row per leg in chain order: `leg`invert`price_t0`price_t1`contribution_pips
/   price_t0/price_t1 are standalone leg mids in their original quote
/   convention. Contributions are all null if any endpoint leg mid is
/   unavailable, because the complete cross cannot then be attributed.
/ @throws error if quotes is missing a required column, isn't sorted
/   `sym`time xasc (checked explicitly here rather than left to leak out of
/   cross_ref_price_at's protective error handling as a misleading null -
/   see cross_ref_price_at's own comment), or if no chain of pairs
/   currently in quotes connects sym's two currencies
/ @eg .qf.exec.cross_markout_decomp[quotes;`AUDPLN;t0;t1;10000;1]
.qf.exec.cross_markout_decomp:{[quotes;sym;t0;t1;pip_factor;ref_size]
    .qf.util.require_depth_quotes[`cross_markout_decomp;quotes]; quotes:0!quotes;
    if[not quotes~`sym`time xasc quotes;
        '"cross_markout_decomp: quotes must be sorted `sym`time xasc for an as-of lookup - try `sym`time xasc quotes first"];
    cross_sym:.qf.px.normalize_ccy_pair sym;
    path:.qf.mkt.cross_decomp[distinct quotes`sym;cross_sym];
    if[0=count path;
        legs:.qf.px.ccy_pair_legs cross_sym;
        '"cross_markout_decomp: no chain of available pairs in quotes connects ",string[legs`base]," and ",string legs`quote];
    inverts:$[1=count path; enlist .qf.mkt.leg_inverts[path 0;cross_sym]; (.qf.mkt.ccy_orient_chain path)`inverts];
    d:.qf.exec.decomp_legs[quotes;cross_sym;path;t0;t1;ref_size];
    ([] leg:path; invert:inverts; price_t0:d`price_t0; price_t1:d`price_t1; contribution_pips:(.qf.exec.pair_pip_factor[`cross_markout_decomp;cross_sym;pip_factor])*d`contribution)};

/ Market-impact check: did a trade in traded_sym coincide with a price
/ move in a DIFFERENT, related pair (impact_sym) around the same time?
/ Unlike cross_markout_at_horizons (which measures the traded pair's own
/ price drift after its own trade), this measures a sibling pair's price
/ drift instead - signed so a positive markout_pips means impact_sym moved
/ the way you'd expect if the traded pair's flow spilled over into it
/ (e.g. buying EURPLN lifts EUR; a positive number here means EURUSD moved
/ the same way, i.e. EUR strengthened against USD too). The sign follows the
/ currency the pairs share, not impact_sym's quoting (#3145): EURUSD and
/ USDEUR report EUR strengthening alike. There's no real trade in impact_sym, so
/ its "price" is its own reference price at trade_time
/ (cross_ref_price_at), not a supplied execution price - this is a thin
/ wrapper around cross_markout_at_horizons using that as the baseline.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param traded_sym the pair actually traded, any format ccy.q's normalize_ccy_pair accepts - sets the direction, not priced
/ @param impact_sym the different pair to check for impact, same format rules
/ @param trade_time the traded pair's own trade timestamp
/ @param side 1 for a buy, -1 for a sell of traded_sym - with the shared currency's place in each pair, sets impact_sym's markout sign
/ @param pip_factor the pips per unit of price of impact_sym - .qf.px.pip_factor impact_sym (EURUSD 10000, USDJPY 100, EURCZK 1000, USDIDR 1)
/ @param horizons a timespan, or list of timespans, offset from
/   trade_time - negative looks backward, 0D00:00:00 is at trade_time itself,
/   positive looks forward
/ @param ref_size the (typically negligible) size to sweep for
/   impact_sym's reference price at trade_time and at each horizon
/ @return a table, one row per horizon, in markout_at_horizons' shape:
/   markout_cols (sym here is impact_sym, not traded_sym, and price
/   is impact_sym's baseline at trade_time) - impact_sym's own price drift, signed by traded_sym's side.
/   When impact_sym has no quote for some leg at trade_time the baseline is
/   null, and EVERY markout_pips is null with it - no error: the baseline
/   comes from cross_ref_price_at, which returns 0n rather than throwing.
/   ref_price is still filled for each horizon that has a quote
/ @throws error if impact_sym is the same pair as traded_sym, or its inverse
/   (EURUSD vs USDEUR - same two currencies), if they share none (no direction), or for cross_markout_at_horizons' own
/   checks on impact_sym: horizons not timespans, quotes missing a required column, quotes not
/   sorted `sym`time xasc, or no chain of pairs in quotes connecting
/   impact_sym's two currencies
/ @eg .qf.exec.cross_impact_at_horizons[quotes;`EURPLN;`EURUSD;trade_time;1;10000;0D00:00:00.001*-500 -300 0 100 300;1]
/ @eg .qf.exec.cross_impact_at_horizons[quotes;`EURPLN;`EURUSD;trade_time;-1;10000;0D00:00:00.3;1]  -> a sell reports the impact pair's own drift with the opposite sign
.qf.exec.cross_impact_at_horizons:{[quotes;traded_sym;impact_sym;trade_time;side;pip_factor;horizons;ref_size]
    traded_legs:.qf.px.ccy_pair_legs traded_sym;
    impact_legs:.qf.px.ccy_pair_legs impact_sym;
    if[(asc value traded_legs)~asc value impact_legs;
        '"cross_impact_at_horizons: impact_sym must be different from traded_sym"];
    if[null ccy:first (value traded_legs) inter value impact_legs;
        '"cross_impact_at_horizons: impact_sym shares no currency with traded_sym, so the trade's flow gives it no direction"];
    / a buy lifts the traded base; impact_sym rises with the shared currency when it is impact_sym's base
    direction:$[ccy=traded_legs`base;1;-1]*$[ccy=impact_legs`base;1;-1];
    .qf.util.require_sides[`cross_impact_at_horizons;side];
    / Checked here, before the baseline is priced, so a refusal names this
    / function rather than cross_ref_price_at or the delegate.
    .qf.exec.require_horizons[`cross_impact_at_horizons;horizons];
    .qf.util.require_depth_quotes[`cross_impact_at_horizons;quotes]; quotes:0!quotes;
    if[not quotes~`sym`time xasc quotes;
        '"cross_impact_at_horizons: quotes must be sorted `sym`time xasc for an as-of lookup - try `sym`time xasc quotes first"];
    baseline:.qf.mkt.cross_ref_price_at[quotes;impact_sym;trade_time;ref_size];
    .qf.exec.cross_markout_at_horizons[quotes;impact_sym;trade_time;direction*side;baseline;pip_factor;horizons;ref_size]};

/ Effective spread paid/received relative to the prevailing mid at the
/ moment of execution, in pips. Positive = cost to the side that traded.
/ @param side 1 for a buy, -1 for a sell
/ @param price the execution price
/ @param mid_at_trade the mid price at the moment of execution
/ @param pip_factor the pair's pips per unit of price - .qf.px.pip_factor pair (EURUSD 10000, USDJPY 100, EURCZK 1000, USDIDR 1)
/ @return the effective spread, in pips
/ @throws error naming eff_spread when a side is not 1 or -1
/ @eg .qf.exec.eff_spread[1;1.1002;1.1000;10000]  -> 4f
.qf.exec.eff_spread:{[side;price;mid_at_trade;pip_factor] .qf.util.require_sides[`eff_spread;side]; if[(abs type price) in 5 6h; price:"j"$price]; 2*side*pip_factor*(price-mid_at_trade)};

/ Slippage between a decision/arrival price and the actual execution
/ price, in pips. Positive = cost to the side that traded.
/ @param side 1 for a buy, -1 for a sell
/ @param arrival_price the decision/arrival price
/ @param exec_price the actual execution price
/ @param pip_factor the pair's pips per unit of price - .qf.px.pip_factor pair (EURUSD 10000, USDJPY 100, EURCZK 1000, USDIDR 1)
/ @return the slippage, in pips
/ @throws error naming slippage when a side is not 1 or -1
/ @eg .qf.exec.slippage[1;1.1000;1.1003;10000]  -> 3f
.qf.exec.slippage:{[side;arrival_price;exec_price;pip_factor] .qf.util.require_sides[`slippage;side]; if[(abs type exec_price) in 5 6h; exec_price:"j"$exec_price]; side*pip_factor*(exec_price-arrival_price)};

/ Fraction of quotes/orders that resulted in a fill.
/ .
/ NO QUOTES IS NULL, NOT ZERO, and not infinity. q divides by zero without
/ complaint: 5%0 is 0w, so an unguarded ratio over a window with no quotes
/ returned +inf while promising [0,1]. 0w is worse than a throw because it
/ is NOT null - it passes every `null` check and survives into an avg or a
/ max, where one quiet window turns a whole series infinite.
/ .
/ Null rather than 0f, which is the other answer this library gives (see
/ .qf.mkt.book_pressure_at_level). The distinction is whether zero is a
/ MEANINGFUL value for the metric: a signed imbalance centred on zero really
/ is neutral when both sides are empty, but a 0% fill rate is a claim about
/ quotes that were never sent.
/ @param num_fills number of filled orders
/ @param num_quotes number of quotes/orders sent
/ @return the fill ratio in [0,1], or null when no quotes were sent
/ @eg .qf.exec.fill_ratio[73;100]  -> 0.73
/ @eg .qf.exec.fill_ratio[0;0]  -> 0n
.qf.exec.fill_ratio:{[num_fills;num_quotes] ?[num_quotes=0;0n;num_fills%num_quotes]};

/ Fraction of trade requests rejected (e.g. under last look).
/ .
/ No requests is null, not zero - see fill_ratio above for why 0w was the
/ old answer and why null rather than 0f is the right one.
/ @param num_rejects number of rejected requests
/ @param num_requests total number of requests
/ @return the reject ratio in [0,1], or null when no requests were made
/ @eg .qf.exec.reject_ratio[4;100]  -> 0.04
/ @eg .qf.exec.reject_ratio[0;0]  -> 0n
.qf.exec.reject_ratio:{[num_rejects;num_requests] ?[num_requests=0;0n;num_rejects%num_requests]};

/ Hit ratio (fraction of requests that resulted in a fill/hit), windowed
/ by time, optionally time-bucketed (hourly, daily, ...), and grouped by
/ arbitrary columns - the table-native, group-by-aware companion to the
/ simple fill_ratio above. Named hit_ratio_by rather than get_hit_ratio
/ to match this file's existing fill_ratio/reject_ratio naming (no
/ function in this library uses a get_ prefix) while still reading
/ clearly as "hit ratio, grouped by ...". Two modes: `count (unweighted -
/ number of hits / number of requests) and `amount (size-weighted - sum
/ of hit size / sum of total size, so one large hit counts more than
/ many small misses, and one huge miss can swamp the ratio the way it
/ wouldn't in `count mode).
/ @param requests table with at least `time`hit`size, plus whatever columns group_cols names
/ @param range_from inclusive start: requests at or after this time are considered
/ @param range_to exclusive end: a request AT this time belongs to the next window, so adjacent windows [a;b) and [b;c) count it once
/ @param bucket_size a timespan to floor time into buckets by (xbar) and
/   group by alongside group_cols, e.g. 0D01:00:00 for hourly, 1D for
/   daily - a null timespan (0Nn) disables time-bucketing entirely (no
/   time column in the result, group_cols alone decide the grouping)
/ @param group_cols column names to group by in addition to any time
/   bucket, e.g. `sym or `sym`side - empty () for no additional grouping
/ @param mode `count (hit ratio by number of requests) or `amount (hit ratio weighted by size)
/ @return a table, time (if bucket_size isn't null) then group_cols columns
/   (if any) then hit_ratio - one row per distinct combination, or a
/   single row if bucket_size is null and group_cols is empty
/ @throws error if requests is missing a required column (time, hit, size,
/   or any column named in group_cols), or if mode isn't `count or `amount
/ @eg .qf.exec.hit_ratio_by[requests;range_from;range_to;0D01:00:00;enlist `sym;`amount]
/ @eg .qf.exec.hit_ratio_by[requests;range_from;range_to;0Nn;`symbol$();`count]  -> one overall count-mode ratio, no time-bucketing or grouping
.qf.exec.hit_ratio_by:{[requests;range_from;range_to;bucket_size;group_cols;mode]
    group_cols:distinct group_cols,(); requests:0!requests;
    .qf.util.require_cols[`hit_ratio_by;`requests;requests;distinct `time`hit`size,group_cols]; .qf.util.require_bucket_size[`hit_ratio_by;bucket_size]; .qf.util.require_group_clash[`hit_ratio_by;group_cols;$[null bucket_size;enlist `hit_ratio;`hit_ratio`time]];
    if[not mode in `count`amount; '"hit_ratio_by: mode must be `count or `amount, got ",string mode];
    windowed:update size:"f"$size from (requests where ((requests`time)>=range_from) and (requests`time)<range_to);  / by index, not `where time>=range_from`: a range_from column would shadow the parameter (#3200); float size cannot overflow
    windowed:$[null bucket_size; windowed; flip @[flip windowed;`time;bucket_size xbar]];  / not `update time:bucket_size xbar time`: a bucket_size column would shadow the parameter (#3200)
    time_group:$[null bucket_size; `symbol$(); enlist `time];
    effective_group_cols:time_group,group_cols;
    / an empty group-by dict is not a reliable way to say "no grouping".
    / 0b is the explicit "no group by at all" functional-select argument on
    / both.
    by_arg:$[0=count effective_group_cols; 0b; effective_group_cols!effective_group_cols];
    select_dict:$[mode=`count;
        (enlist `hit_ratio)!enlist (avg;`hit);
        (enlist `hit_ratio)!enlist (%;(sum;(*;`size;`hit));(sum;`size))];
    0!?[windowed;();by_arg;select_dict]};

/ Fraction of trade requests rejected, windowed by time, optionally
/ time-bucketed and grouped by arbitrary columns - the table-native,
/ group-by-aware companion to the flat reject_ratio above, and the
/ reject-side mirror of hit_ratio_by.
/ .
/ Exists because a flat reject ratio hides exactly what an LP needs to see:
/ whether rejects cluster in the minutes after a spread widening, or on one
/ counterparty, or on one pair. Same two modes as hit_ratio_by - `count
/ (number rejected / number of requests) and `amount (size-weighted, so one
/ large reject counts for more than several small ones).
/ @param requests table with at least `time`reject`size, plus whatever columns group_cols names
/ @param range_from inclusive start: requests at or after this time are considered
/ @param range_to exclusive end: a request AT this time belongs to the next window, so adjacent windows [a;b) and [b;c) count it once
/ @param bucket_size a timespan to floor time into buckets by (xbar) and group
/   by alongside group_cols, e.g. 0D01:00:00 for hourly - a null timespan
/   (0Nn) disables time-bucketing entirely
/ @param group_cols column names to group by in addition to any time bucket,
/   e.g. `sym or `sym`counterparty - empty () for no additional grouping
/ @param mode `count (by number of requests) or `amount (weighted by size)
/ @return a table, time (if bucket_size isn't null) then group_cols columns
/   (if any) then reject_ratio - one row per distinct combination, or a
/   single row if bucket_size is null and group_cols is empty
/ @throws error if requests is missing a required column (time, reject, size,
/   or any column named in group_cols), or if mode isn't `count or `amount
/ @eg .qf.exec.reject_ratio_by[reject_requests;range_from;range_to;0D01:00:00;enlist `sym;`amount]
/ @eg .qf.exec.reject_ratio_by[reject_requests;range_from;range_to;0Nn;`symbol$();`count]  -> one overall count-mode ratio
.qf.exec.reject_ratio_by:{[requests;range_from;range_to;bucket_size;group_cols;mode]
    group_cols:distinct group_cols,(); requests:0!requests;
    .qf.util.require_cols[`reject_ratio_by;`requests;requests;distinct `time`reject`size,group_cols]; .qf.util.require_bucket_size[`reject_ratio_by;bucket_size]; .qf.util.require_group_clash[`reject_ratio_by;group_cols;$[null bucket_size;enlist `reject_ratio;`reject_ratio`time]];
    if[not mode in `count`amount; '"reject_ratio_by: mode must be `count or `amount, got ",string mode];
    windowed:update size:"f"$size from (requests where ((requests`time)>=range_from) and (requests`time)<range_to);  / by index, not `where time>=range_from`: a range_from column would shadow the parameter (#3200); float size cannot overflow
    windowed:$[null bucket_size; windowed; flip @[flip windowed;`time;bucket_size xbar]];  / not `update time:bucket_size xbar time`: a bucket_size column would shadow the parameter (#3200)
    time_group:$[null bucket_size; `symbol$(); enlist `time];
    effective_group_cols:time_group,group_cols;
    / 0b, not an empty dict - see hit_ratio_by's own comment on why an empty
    / group-by dict is not portable across kdb+-family interpreters.
    by_arg:$[0=count effective_group_cols; 0b; effective_group_cols!effective_group_cols];
    select_dict:$[mode=`count;
        (enlist `reject_ratio)!enlist (avg;`reject);
        (enlist `reject_ratio)!enlist (%;(sum;(*;`size;`reject));(sum;`size))];
    0!?[windowed;();by_arg;select_dict]};

/ ---- empirical fill probability by horizon --------------------------------
/ .
/ "If I rest this order here, what is the chance it fills within 10s?" -
/ answered by counting what happened to comparable orders before. Each
/ order is one row of our OWN order lifecycle, supplied by the caller: the
/ market's add/cancel/trade tape says nothing about whether OUR order
/ filled. Comparable means same values in the caller's group columns -
/ distance from touch, visible depth, a volatility regime - which the caller
/ computes at decision time, so no feature can see the outcome it predicts.
/ .
/ WHAT EACH ORDER CONTRIBUTES, per target (`any = any part filled, `full =
/ all of it) and per horizon h:
/ .
/   fill       the whole horizon was observed, and the target's fill time
/              is within [submit_time; submit_time+h]
/   cancelled  observed, not that, and cancelled before submit_time+h
/   failure    observed, and neither
/   censored   observation ended before the horizon did - whatever has
/              happened so far, it is NOT a failure, and not a fill either
/ .
/ The estimate is fill / observed, where observed is fill + failure, plus
/ cancelled under cancel_policy `failure. Counting a censored order as a
/ failure is the classic bias here: every order still resting when the data
/ stops would pull the probability down. Censoring is decided by the
/ window alone: scoring an open horizon's early fills while censoring its
/ not-yet-fills would push it up instead (#2429).
/ .
/ AS OF, AND NOTHING LATER. An order counts only if submitted at or before
/ as_of, and an event counts only if it happened at or before
/ min(observed_until; as_of). So the same call gives the same answer however
/ the orders' futures turn out, which is what makes it usable as a
/ decision-time estimate rather than a hindsight one.

/ The timestamp columns fill_probability_by reads: one row per order.
/ submit_time is required; the rest are null when the event did not happen
/ (observed_until null means "still observed", i.e. up to as_of).
.qf.exec.fill_order_time_cols:`submit_time`observed_until`first_fill_time`full_fill_time`cancel_time

/ What fill_probability_by does when opts does not say.
/ .
/ cancel_policy `exclude by default: an order cancelled after 3s of a 10s
/ horizon was never exposed for the horizon, which is the same missing
/ information as censoring, so it is set aside rather than scored as a miss.
/ `failure scores it as a miss, for when cancelling IS the outcome being
/ measured. min_count is the observed count below which a bucket's status is
/ `sparse - 30 by default, a conventional floor rather than a derived one.
.qf.exec.fill_probability_defaults:`cancel_policy`min_count!(`exclude;30)

/ Output column names, which a group column may not reuse.
.qf.exec.fill_probability_cols:`horizon`target`order_count`fill_count`failure_count`cancelled_count`censored_count`observed_count`fill_probability`status

/ Empirical probability that a resting order fills within a horizon,
/ bucketed by the caller's decision-time features, with separate any-fill
/ and full-fill targets and censoring kept apart from failure. See the
/ section header above for how each order is scored.
/ .
/ Boundaries: a fill exactly at submit_time+h counts as a fill; a cancel
/ exactly at submit_time+h does not count as cancelled (the order was
/ exposed for the whole horizon); events after observed_until are ignored.
/ @param orders table, one row per order, with the timestamp columns in
/   fill_order_time_cols plus every column named in group_cols
/ @param horizons a positive timespan, or a vector of them, e.g. 0D00:00:10
/ @param group_cols columns to group comparable orders by, e.g. `sym`dist_bucket
/   - empty for one bucket over every order
/ @param as_of timestamp the estimate is made at; nothing later is used
/ @param opts (::) for the defaults, or a dict of any of cancel_policy
/   (`exclude or `failure) and min_count (an integer) - see fill_probability_defaults
/ @return a table sorted by group_cols, horizon, target, one row per
/   combination present: group_cols, horizon, target (`any or `full),
/   order_count, fill_count, failure_count, cancelled_count, censored_count,
/   observed_count, fill_probability (fill_count % observed_count, a float
/   in [0,1], null when observed_count is 0), status (`ok, `sparse when
/   observed_count < min_count, `empty when it is 0)
/ @throws error naming what is wrong: a group_cols that is not symbols (a
/   timespan there is the bucket_size slot of the other *_by functions), a missing column, a non-timestamp time
/   column, a group column named like an output column, a non-positive
/   horizon, a non-timestamp as_of, an unknown option or policy, an event
/   before its order's submit_time, or a full_fill_time with no first_fill_time
/   at or before it
/ @eg .qf.exec.fill_probability_by[fill_orders;0D00:01:00 0D00:02:00;enlist `sym;2026.01.01D12:00:00.000000000;::]
/ @eg exec fill_probability from .qf.exec.fill_probability_by[fill_orders;0D00:01:00;`symbol$();2026.01.01D12:00:00.000000000;::] where target=`full  -> ,0.4
/ @eg .qf.exec.fill_probability_by[fill_orders;0D00:01:00;`symbol$();2026.01.01D12:00:00.000000000;(enlist `cancel_policy)!enlist `ignore]  -> throws
.qf.exec.fill_probability_by:{[orders;horizons;group_cols;as_of;opts]
    group_cols:(),group_cols;
    / distinct: a repeated horizon expanded each order twice into one group,
    / doubling every count and turning a `sparse bucket `ok (#2543)
    hs:distinct (),horizons;
    .qf.exec.fill_probability_require_args[orders;hs;group_cols;as_of];
    o:.qf.exec.fill_probability_opts[opts];
    orders:0!orders;
    / Orders that existed at as_of. A later order is not censored, it is
    / not there yet. Compared by index, never `where submit_time<=as_of`: an
    / orders table carrying its own as_of column (a decision snapshot's time)
    / shadows the parameter inside a where clause, so each order was compared
    / with its own as_of instead of the cutoff (#3200).
    existing:orders where (orders`submit_time)<=as_of;
    .qf.exec.fill_probability_require_consistent[existing;as_of];
    / One row per (order, horizon), order-major.
    n:count existing;
    m:count hs;
    idx:til n*m;
    expanded:existing idx div m;
    h:hs idx mod m;
    / What was knowable about each order: up to its observed_until, and never
    / past as_of. ^ first, because a null timestamp is the smallest one and
    / would win the & outright.
    known_by:as_of&as_of^expanded`observed_until;
    horizon_end:?[h>0Wp-expanded`submit_time;0Wp;(expanded`submit_time)+h];  / an open or huge horizon: the sum would wrap
    any_outcome:.qf.exec.fill_outcome[expanded`first_fill_time;expanded`cancel_time;horizon_end;known_by];
    full_outcome:.qf.exec.fill_outcome[expanded`full_fill_time;expanded`cancel_time;horizon_end;known_by];
    / Column by column, rather than `expanded group_cols`: with no bucket
    / columns that would index the table by an empty list.
    grouping:(group_cols!{[tbl;c] tbl c}[expanded] each group_cols),(enlist `horizon)!enlist h;
    scored:.qf.exec.fill_outcome_rows[grouping;`any;any_outcome],.qf.exec.fill_outcome_rows[grouping;`full;full_outcome];
    by_names:group_cols,`horizon`target;
    agg:`order_count`fill_count`failure_count`cancelled_count`censored_count!(
        (count;`i);(sum;`fill_count);(sum;`failure_count);(sum;`cancelled_count);(sum;`censored_count));
    r:0!?[scored;();by_names!by_names;agg];
    counted:$[`failure=o`cancel_policy; r`cancelled_count; 0];
    mc:o`min_count;
    r:update observed_count:fill_count+failure_count+counted from r;
    r:update fill_probability:?[observed_count=0;0n;fill_count%observed_count],
        status:?[observed_count=0;`empty;?[observed_count<mc;`sparse;`ok]] from r;
    by_names xasc r};

/ Private: refuse fill_probability_by's arguments, naming what is wrong.
/ @private
.qf.exec.fill_probability_require_args:{[orders;hs;group_cols;as_of]
    if[not .Q.qt orders; '"fill_probability_by: orders must be a table"];
    if[(0<count group_cols) and not 11h=type group_cols;
        '"fill_probability_by: group_cols must be a symbol or symbol list of column names, got type ",string type group_cols];
    .qf.util.require_cols[`fill_probability_by;`orders;0!orders;distinct .qf.exec.fill_order_time_cols,group_cols];
    clash:group_cols where group_cols in .qf.exec.fill_probability_cols;
    if[count clash;
        '"fill_probability_by: group column(s) ",(", " sv string clash)," would collide with an output column of the same name"];
    if[not 16h=type hs;
        '"fill_probability_by: horizons must be a timespan or timespan vector, e.g. 0D00:00:10"];
    if[0=count hs; '"fill_probability_by: horizons is empty"];
    if[not all hs>0D00:00:00; '"fill_probability_by: every horizon must be positive"];
    if[not -12h=type as_of;
        '"fill_probability_by: as_of must be a timestamp - the instant the estimate is made at"];
    if[null as_of; '"fill_probability_by: as_of is null"];
    col_types:exec c!t from meta 0!orders;
    not_ts:.qf.exec.fill_order_time_cols where not "p"=col_types .qf.exec.fill_order_time_cols;
    if[count not_ts;
        '"fill_probability_by: ",(", " sv string not_ts)," must be timestamp column(s) - a datetime rounds sub-second times silently"];
    };

/ Private: each (order, horizon)'s outcome for one target, as a symbol:
/ `fill, `cancelled, `failure or `censored - see the section header.
/ .
/ Every "seen" test masks nulls first: a null timestamp is the smallest one,
/ so `null<=known_by` is TRUE and an order that never filled would otherwise
/ read as filled at the dawn of time.
/ @param event_time when the target was reached (first or full fill), null if never
/ @param cancel_time when the order was cancelled, null if never
/ @param horizon_end submit_time + horizon
/ @param known_by the last instant this order's state is known at
/ @return a symbol vector, one per row
/ @private
.qf.exec.fill_outcome:{[event_time;cancel_time;horizon_end;known_by]
    / An open horizon is censored whatever it has seen so far (#2429), so
    / every outcome needs the horizon closed by known_by - and then any event
    / inside it was seen too.
    observed:horizon_end<=known_by;
    filled:observed and (not null event_time) and event_time<=horizon_end;
    cancelled:observed and (not filled) and (not null cancel_time) and cancel_time<horizon_end;
    failed:observed and (not filled) and not cancelled;
    ?[filled;`fill;?[cancelled;`cancelled;?[failed;`failure;`censored]]]};

/ Private: one target's outcomes as rows to be counted - the grouping
/ columns, the target, and a 0/1 long per outcome, so a grouped sum of each
/ is its count.
/ @private
.qf.exec.fill_outcome_rows:{[grouping;tgt;outcome]
    flip grouping,`target`fill_count`failure_count`cancelled_count`censored_count!(
        (count outcome)#tgt;
        `long$outcome=`fill;
        `long$outcome=`failure;
        `long$outcome=`cancelled;
        `long$outcome=`censored)};

/ Private: fill_probability_by's opts, resolved against the defaults.
/ @throws error naming an unknown key, an unknown cancel_policy or a bad min_count
/ @private
.qf.exec.fill_probability_opts:{[opts]
    o:.qf.util.resolve_opts[`fill_probability_by;opts;.qf.exec.fill_probability_defaults];
    if[not (o`cancel_policy) in `exclude`failure;
        '"fill_probability_by: cancel_policy must be `exclude or `failure, got ",-3!o`cancel_policy];
    if[not (type o`min_count) in -5 -6 -7h;
        '"fill_probability_by: min_count must be an integer"];
    if[0>o`min_count; '"fill_probability_by: min_count must not be negative"];
    o};

/ Private: refuse order rows whose timestamps contradict each other.
/ .
/ Refused rather than scored, because each of these is a data bug upstream
/ and any estimate built over it would be quietly wrong: a fill before its
/ order existed, or a full fill with no first fill.
/ .
/ Only what was known at as_of is judged: an event after as_of is not there
/ yet, so it is read as null, as the scoring reads it. Judging it threw on a
/ contradiction among future events the estimate never sees (#3154).
/ @private
.qf.exec.fill_probability_require_consistent:{[orders;as_of]
    s:orders`submit_time;
    if[any null s; '"fill_probability_by: every order needs a submit_time"];
    event_cols:1_.qf.exec.fill_order_time_cols;
    orders:![orders;();0b;event_cols!{[as_of;c] (?;(>;c;as_of);0Np;c)}[as_of] each event_cols];
    early:{[s;e] (not null e) and e<s}[s] each orders event_cols;
    bad:event_cols where any each early;
    if[count bad;
        '"fill_probability_by: ",(", " sv string bad)," before submit_time on some order - an event cannot precede its order"];
    ff:orders`first_fill_time;
    fu:orders`full_fill_time;
    if[any (not null fu) and (null ff) or ff>fu;
        '"fill_probability_by: an order has a full_fill_time with no first_fill_time at or before it - a full fill is a fill"];
    };

/ ---- venue_quality: a per-venue execution-quality scorecard (#338) -------
/ .
/ ABSTRACT FOR NOW. The signature, inputs, opts and output below are the
/ contract; the computation is not written yet. venue_quality validates
/ everything it is given - that part is real and tested - and then throws
/ "not implemented". Implementing #338 means replacing its last line, not
/ changing what it takes or returns.
/ .
/ WHAT IT IS FOR. Comparing liquidity providers on what can be observed of
/ them: how fresh and tight their quotes are, how often a request to them
/ fills or is rejected, and where the market went after they filled. Each
/ component is reported raw, with the sample count behind it, so a ranking
/ can always be taken apart into what drove it.
/ .
/ A MISSING MEASURE IS NEVER ZERO. A venue with no fills has no markout, not
/ a markout of 0 - which would read as "no adverse selection", the best
/ possible result. Such a row is `incomplete and names the component in
/ `missing`, and a composite score over it is null.

/ What venue_quality uses when opts does not say.
/ .
/ max_age: a quote older than this at the end of its bucket counts as
/ stale - 5s by default, a convention rather than a derived number.
/ min_count: the sample count below which a component is `sparse - 30, as
/ fill_probability_by uses. weights: (::) for no composite score, or a dict
/ of component -> weight. normalize: how components are put on one scale
/ before weighting - required with weights, because a composite over raw
/ bps, rates and pips compares nothing.
.qf.exec.venue_quality_defaults:`max_age`min_count`weights`normalize!(0D00:00:05;30;::;`)

/ Venue-quality scorecard: per time bucket, venue and pair, the observable
/ execution-quality components a desk compares liquidity providers on, each
/ with its sample count. See the section header above.
/ .
/ ABSTRACT: validates its arguments, then throws "not implemented" until
/ #338 is built. The contract below does not change when it is.
/ .
/ OUTPUT - one row per (time; venue; sym), sorted by those three, so the
/ result does not depend on input row order:
/ .
/   time venue sym     bucket start (bucket_size xbar time), venue, pair
/   n_quotes           quotes in the bucket
/   stale_share        fraction of the venue's pairs whose latest quote is
/                      older than max_age at the bucket end
/   spread_bps         mean quoted spread, in basis points of mid (spread_bps)
/   depth              mean top-of-book size, (bsize+asize)%2
/   n_requests         requests sent in the bucket
/   fill_rate          fills % requests; fill_rate_size weights by size
/   reject_rate        rejects % requests; reject_rate_size weights by size
/   n_fills            fills in the bucket
/   markout_pips       mean post-fill markout per horizon, a float vector
/                      aligned with the horizons argument - positive when the market
/                      moved in the fill's favour, as markout
/   status             `complete, `sparse (a component under min_count) or
/                      `incomplete (a component with no observations)
/   missing            the components with no observations
/   score              the weighted composite, null without opts`weights
/                      and null for an `incomplete row
/ .
/ Nothing after as_of is used, from any input.
/ @param quotes table, one row per quote update: `time`sym`venue`bid`ask`bsize`asize
/ @param requests table, one row per request: `time`sym`venue`size`hit`reject
/   - hit and reject are booleans, as hit_ratio_by and reject_ratio_by take
/ @param trades table, one row per fill: `time`sym`venue`side`price`pip_factor
/   - the shape markout_at_horizons takes, plus venue
/ @param bucket_size a positive timespan to bucket time by, e.g. 0D01:00:00
/ @param as_of the timestamp the scorecard is made at; nothing later is used
/ @param horizons a timespan, or timespans, for the post-fill markouts
/ @param opts (::) for the defaults, or a dict of any of max_age,
/   min_count, weights and normalize - see venue_quality_defaults; an
/   unknown key is refused
/ @return the scorecard table described above
/ @throws error naming what is wrong with an argument; otherwise
/   "not implemented" until #338 is built
.qf.exec.venue_quality:{[quotes;requests;trades;bucket_size;as_of;horizons;opts]
    .qf.exec.venue_quality_require_args[quotes;requests;trades;bucket_size];
    .qf.exec.venue_quality_opts[as_of;horizons;opts];
    '"venue_quality: not implemented yet (#338) - the contract is fixed, the computation is not"};

/ Private: refuse venue_quality's tables and bucket_size, naming what is wrong.
/ @private
.qf.exec.venue_quality_require_args:{[quotes;requests;trades;bucket_size]
    if[not .Q.qt quotes; '"venue_quality: quotes must be a table"];
    if[not .Q.qt requests; '"venue_quality: requests must be a table"];
    if[not .Q.qt trades; '"venue_quality: trades must be a table"];
    .qf.util.require_cols[`venue_quality;`quotes;0!quotes;`time`sym`venue`bid`ask`bsize`asize];
    .qf.util.require_cols[`venue_quality;`requests;0!requests;`time`sym`venue`size`hit`reject];
    .qf.util.require_cols[`venue_quality;`trades;0!trades;`time`sym`venue`side`price`pip_factor];
    if[not -16h=type bucket_size; '"venue_quality: bucket_size must be a timespan, e.g. 0D01:00:00"];
    if[not bucket_size>0D00:00:00; '"venue_quality: bucket_size must be positive"];
    };

/ Private: venue_quality's as_of, horizons and opts, checked and resolved
/ against the defaults.
/ @throws error naming an unknown option, or a value of the wrong kind
/ @private
.qf.exec.venue_quality_opts:{[as_of;horizons;opts]
    c:.qf.util.resolve_opts[`venue_quality;opts;.qf.exec.venue_quality_defaults];
    if[not -12h=type as_of;
        '"venue_quality: as_of must be a timestamp - nothing after it is used"];
    if[null as_of; '"venue_quality: as_of is null"];
    hs:(),horizons;
    if[not 16h=type hs;
        '"venue_quality: horizons must be a timespan or timespan vector, e.g. 0D00:00:01 0D00:01:00"];
    if[0=count hs; '"venue_quality: horizons is empty"];
    if[not all hs>0D00:00:00; '"venue_quality: every horizon must be positive"];
    if[not -16h=type c`max_age; '"venue_quality: max_age must be a timespan"];
    if[not (type c`min_count) in -5 -6 -7h; '"venue_quality: min_count must be an integer"];
    if[0>c`min_count; '"venue_quality: min_count must not be negative"];
    if[not (::)~c`weights;
        if[not 99h=type c`weights;
            '"venue_quality: weights must be (::) or a dictionary of component -> weight"];
        if[null c`normalize;
            '"venue_quality: weights need a normalize method - a composite over raw bps, rates and pips compares nothing"]];
    c};

/ Size-weighted average execution price across a set of fills.
/ .
/ A fill with a null price or size drops out of numerator and denominator
/ together. sum skips a null, so a null price used to leave its size in
/ the denominator alone and drag the VWAP below every real fill (#2426).
/ @param prices list of fill prices
/ @param sizes list of fill sizes, same length as prices
/ @return the size-weighted average price of the fills with both, null if none has
/ @eg .qf.exec.vwap[1.1000 1.1010 1.1005;1000000 2000000 1000000]  -> 1.100625
/ @eg .qf.exec.vwap[1.1 0n 1.2;1 1 1]  -> 1.15
.qf.exec.vwap:{[prices;sizes]
    sizes:"f"$sizes; notional:prices*sizes;  / float: an int size overflows its sum
    priced:not null notional;
    weighted_sum:sum 0f^notional;
    total_size:sum sizes*priced;
    weighted_sum%total_size};

/ Size-weighted average execution price as of each fill, rather than for
/ the whole set: element i is the VWAP of fills 0..i inclusive.
/ .
/ The point of this over `vwap` is honesty about what was knowable when.
/ A single full-window VWAP is a fine summary of fills that already
/ happened, but used as a *benchmark* - comparing fill i against a VWAP
/ computed over a window extending past it - it is look-ahead, and every
/ "beat VWAP" figure built on it flatters or punishes by hindsight. The
/ expanding form only ever sees fills up to and including the one being
/ judged.
/ @param prices list of fill prices, in execution order
/ @param sizes list of fill sizes, same length as prices, aligned to it
/ @return a vector the same length as prices - the VWAP as of each fill,
/   skipping a fill with a null price or size as vwap does
/ @eg .qf.exec.vwap_expanding[1.1000 1.1010 1.1005;1000000 2000000 1000000]  -> 1.1 1.100667 1.100625
/ @eg .qf.exec.vwap_expanding[1.1 0n 1.2;1 1 1]  -> 1.1 1.1 1.15
.qf.exec.vwap_expanding:{[prices;sizes]
    sizes:"f"$sizes; notional:prices*sizes;  / float: an int size overflows its sum
    priced:not null notional;
    weighted_sums:sums 0f^notional;
    total_sizes:sums sizes*priced;
    weighted_sums%total_sizes};

\d .
