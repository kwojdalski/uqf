/ execution_attribution.q - markout attribution along a CONVENTION route
/ (.qf.exec, #1213). Shares the namespace of execution.q.
/ .
/ cross_markout_decomp attributes along whatever chain the available books
/ happen to form (cross_decomp). This does the same exact waterfall along the
/ route .qf.mkt.attribution_route_with generates from the convention instead,
/ so a pair's attribution does not change when an unrelated or a direct-cross
/ book appears. A prescribed book that is missing makes that leg
/ `unavailable`, with null allocations - it never selects another route.
/ The route policy is a PROPOSED, unapproved default (see
/ src/pricing/attribution_routes.q); every output records its version.
/ .
/ The TOTAL is the signed markout of the pair's own reference price
/ (cross_ref_price_at, which chooses its path from the books - reference-price
/ selection is deliberately separate from attribution). Leg allocations come
/ from the prescribed route, so the two can differ (a USDPLN book quoted away
/ from EURUSD*EURPLN) and that difference is the explicit RESIDUAL row:
/ allocations + residual = total, always.
/ .
/ It also holds trade_pip_factors, the pip factor rule markout_at_horizons
/ (execution.q) reads, to keep execution.q under the module size cap.

\d .

/ Private: each trade's pip factor, as a float. A null one, or every one when
/ trades has no pip_factor column, is the pair's .qf.px.pip_factor; one that is
/ given must be positive and finite, since 0 read every markout as 0 pips and a
/ negative one flipped its sign (#3145 REF-14).
/ @param fn_name the caller, for the message
/ @param trades an unkeyed table with at least sym
/ @return a float per trade
/ @throws error naming fn_name for a given factor that is not positive and finite
/ @private
.qf.exec.trade_pip_factors:{[fn_name;trades]
    pf:$[`pip_factor in cols trades; `float$trades`pip_factor; (count trades)#0n];
    if[count gap:where null pf; pf[gap]:`float$.qf.px.pip_factor trades[`sym] gap];
    if[any (pf<=0) or pf=0w;
        '(string fn_name),": pip_factor must be positive and finite - leave it null for the pair's own .qf.px.pip_factor"];
    pf}

/ Private: one pair's pip factor for a cross markout. A null one is the pair's
/ own .qf.px.pip_factor, as in markout_at_horizons; a given one (crypto, a
/ custom unit) must be positive and finite (#3562, #3582).
/ @param fn_name the caller, for the message
/ @param sym the pair, any format normalize_ccy_pair accepts
/ @param pip_factor a number, or null for the pair's own
/ @return the factor, as a float atom
/ @throws error naming fn_name for a given factor that is not positive and finite
/ @private
.qf.exec.pair_pip_factor:{[fn_name;sym;pip_factor]
    first .qf.exec.trade_pip_factors[fn_name;([] sym:enlist .qf.px.normalize_ccy_pair sym; pip_factor:enlist `float$pip_factor)]}

/ Private: the waterfall behind cross_markout_decomp (execution.q) and
/ cross_markout_attribution - revalue the legs of path one at a time, in
/ order, from their t0 books to their t1 books, and return each step's change
/ in the cross mid (price units, not pips).
/ @param path the leg pair symbols, in order
/ @return dict `price_t0`price_t1`contribution, one value per leg; contribution
/   is all null if any leg's t0 or t1 mid is unavailable
/ @private
.qf.exec.decomp_legs:{[quotes;cross_sym;path;t0;t1;ref_size]
    n:count path;
    price_t0:.qf.mkt.cross_ref_price_at[quotes;;t0;ref_size] each path;
    price_t1:.qf.mkt.cross_ref_price_at[quotes;;t1;ref_size] each path;
    contributions:n#0n;
    if[not any null price_t0,price_t1;
        price_books:{[cross_sym;path;ref_size;books]
            $[1=count path;
                (.qf.mkt.single_leg_at_one_size[cross_sym;books 0;.qf.mkt.leg_inverts[path 0;cross_sym];ref_size])`mid;
                (.qf.mkt.cross_book_chain_at_one_size[path;books;ref_size])`mid]};
        running:.qf.mkt.leg_book_as_of[quotes;;t0] each path;
        end_books:.qf.mkt.leg_book_as_of[quotes;;t1] each path;
        before:price_books[cross_sym;path;ref_size;running];
        i:0;
        while[i<n;
            running[i]:end_books i;
            after:price_books[cross_sym;path;ref_size;running];
            contributions[i]:after-before;
            before:after;
            i+:1]];
    `price_t0`price_t1`contribution!(price_t0;price_t1;contributions)};

/ Attribute a signed cross markout between two times to the legs of the
/ convention route, with an explicit residual.
/ @param conv a convention dict, e.g. .qf.mkt.attribution_convention
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair, any format ccy.q's normalize_ccy_pair accepts
/ @param side 1 for a buy, -1 for a sell
/ @param t0 the earlier reference time
/ @param t1 the later reference time
/ @param pip_factor the pair's pips per unit of price (EURUSD 10000, USDJPY 100, EURCZK 1000, USDIDR 1); null is the pair's own .qf.px.pip_factor, a given one must be positive and finite
/ @param ref_size the size swept for every price
/ @return table `time`sym`kind`step`leg`invert`price_t0`price_t1`pips`status`version.
/   time is t1. kind `leg rows follow the route: pips is that leg's signed
/   allocation, status `ok or `unavailable (a leg whose own latest book at t0 or t1
/   is older than .qf.mkt.reference_max_age is unavailable; null pips for every leg if any leg
/   is unavailable, or if the pair has no total: the total's path is chosen from
/   all books, so a direct book with no quote yet at t0 leaves it null while
/   the route legs still price). One kind `residual row (pips = total less allocations,
/   status `reconciled, or `unallocated when a leg is unavailable, or
/   `unavailable when there is no total) and one kind `total row (the signed
/   markout of the pair's reference price, null if it has no price at t0 or t1).
/ @throws error if a currency is not in the convention, if quotes is missing
/   a required column, or is not sorted `sym`time xasc
/ @eg .qf.exec.cross_markout_attribution_with[.qf.mkt.attribution_convention;quotes;`USDPLN;1;t0;t1;10000;1]`kind  -> `leg`leg`residual`total
.qf.exec.cross_markout_attribution_with:{[conv;quotes;sym;side;t0;t1;pip_factor;ref_size]
    .qf.util.require_depth_quotes[`cross_markout_attribution;quotes]; quotes:0!quotes;
    if[not quotes~`sym`time xasc quotes;
        '"cross_markout_attribution: quotes must be sorted `sym`time xasc for an as-of lookup - try `sym`time xasc quotes first"];
    cross_sym:.qf.px.normalize_ccy_pair sym;
    route:.qf.mkt.attribution_route_with[conv;cross_sym];
    n:count route;
    / quotes may spell a sym EUR/USD or eurusd (#1110): match each canonical route leg
    / to the spelling quotes uses, as cross_markout_decomp's path does (#1475). A leg
    / with no book keeps its canonical name, which has_book then finds empty.
    spelled:(.qf.px.normalize_ccy_pair each us)!us:distinct quotes`sym;
    quote_legs:{[spelled;leg] $[leg in key spelled;spelled leg;leg]}[spelled;] each route`leg;
    / a leg is available only if ITS OWN book exists at both times: cross_ref_price_at
    / would happily price a missing leg by another path, which is the very thing refused here.
    / Its own book must also be young enough to be a reference at each time: the latest
    / row at or before t at most .qf.mkt.reference_max_age old, the age cross_ref_price_at
    / allows - a day-old leg is unavailable, not ok/reconciled (#3145)
    max_age:.qf.mkt.reference_max_age;
    has_book:{[quotes;max_age;t;leg]
        tm:quotes`time;
        last_time:last tm where (quotes[`sym]=leg)&tm<=t;
        first .qf.mkt.fresh[enlist last_time;enlist t;max_age]};
    leg_books:(has_book[quotes;max_age;t0;] each quote_legs) and has_book[quotes;max_age;t1;] each quote_legs;
    leg_price:{[quotes;ref_size;t;leg;ok] $[ok;.qf.mkt.cross_ref_price_at[quotes;leg;t;ref_size];0n]};
    d:$[all leg_books;
        .qf.exec.decomp_legs[quotes;cross_sym;quote_legs;t0;t1;ref_size];
        `price_t0`price_t1`contribution!(leg_price[quotes;ref_size;t0;;]'[quote_legs;leg_books];leg_price[quotes;ref_size;t1;;]'[quote_legs;leg_books];n#0n)];
    ref_0:.qf.mkt.cross_ref_price_at[quotes;cross_sym;t0;ref_size];
    ref_1:.qf.mkt.cross_ref_price_at[quotes;cross_sym;t1;ref_size];
    pip_factor:.qf.exec.pair_pip_factor[`cross_markout_attribution;sym;pip_factor];
    total:.qf.exec.markout[side;ref_0;ref_1;pip_factor];
    / no total means no allocation to reconcile: legs go null/unavailable too, so a
    / review sums only trades that have a total (#1249)
    has_total:not null total;
    alloc:$[has_total;side*pip_factor*d`contribution;n#0n];
    leg_ok:$[has_total;not null (d`price_t0)+d`price_t1;n#0b];
    residual:total-sum alloc;
    residual_status:$[null total;`unavailable;all leg_ok;`reconciled;`unallocated];
    total_status:$[null total;`unavailable;`ok];
    ([] time:(n+2)#t1; sym:(n+2)#cross_sym;
        kind:(n#`leg),`residual`total;
        step:(route`step),0N 0N;
        leg:(route`leg),``;
        invert:(route`invert),00b;
        price_t0:(d`price_t0),0n 0n;
        price_t1:(d`price_t1),0n 0n;
        pips:alloc,residual,total;
        status:(?[leg_ok;`ok;`unavailable]),residual_status,total_status;
        version:(n+2)#conv`version)};

/ cross_markout_attribution_with under the proposed default convention.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair, any format ccy.q's normalize_ccy_pair accepts
/ @param side 1 for a buy, -1 for a sell
/ @param t0 the earlier reference time
/ @param t1 the later reference time
/ @param pip_factor the pair's pips per unit of price (EURUSD 10000, USDJPY 100, EURCZK 1000, USDIDR 1); null is the pair's own .qf.px.pip_factor, a given one must be positive and finite
/ @param ref_size the size swept for every price
/ @return table, see cross_markout_attribution_with
/ @throws error as cross_markout_attribution_with does
/ @eg .qf.exec.cross_markout_attribution[quotes;`USDPLN;1;t0;t1;10000;1]`leg  -> `EURUSD`EURPLN``
.qf.exec.cross_markout_attribution:{[quotes;sym;side;t0;t1;pip_factor;ref_size]
    .qf.exec.cross_markout_attribution_with[.qf.mkt.attribution_convention;quotes;sym;side;t0;t1;pip_factor;ref_size]};

/ Private: the sum of the non-null values, null if there are none (q's own sum
/ of all-null is 0, which would read as a priced zero).
/ @private
.qf.exec.sum_or_null:{$[any not null x;sum x;0n]};

/ Desk review of an attribution convention against real trades: for each pair,
/ horizon and route leg, how much of the markout the convention attributes
/ where, and how often a leg could not be attributed. Runs
/ cross_markout_attribution_with for every trade at every horizon (t0 is the
/ trade time, t1 is t0 plus the horizon), so it is as expensive as that.
/ Pure: reads its arguments, writes nothing.
/ @param conv a convention dict, e.g. .qf.mkt.attribution_convention
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param trades table with at least `time`sym`side (side 1 buy, -1 sell)
/ @param horizons non-empty list of positive timespans
/ @param pip_factor one factor for every pair, or a dict pair->factor
/ @param ref_size the size swept for every price
/ @return table `pair`horizon`kind`step`leg`invert`n_trades`n_unavailable`total_pips`mean_pips`share`route`version,
/   one row per pair, horizon and route leg, then that pair's `residual and
/   `total rows. total_pips and mean_pips skip null allocations (both null if none was priced). share is
/   total_pips over the pair-horizon's total row (leg shares plus the residual
/   share sum to 1, the total row is 1). n_unavailable counts trades whose row
/   was neither `ok nor `reconciled: a missing prescribed book, never rerouted.
/ @throws error if trades lacks a column or has a side other than 1 or -1, horizons is not timespans, is empty or not positive,
/   trades is empty, a pip_factor dict has no factor for a traded pair, or
/   cross_markout_attribution_with throws
/ @eg .qf.exec.attribution_review_with[.qf.mkt.attribution_convention;.qt.qf.exec.attribution.review_fixture_quotes[];.qt.qf.exec.attribution.review_fixture_trades[];enlist 0D00:00:01;10000;1]`share
.qf.exec.attribution_review_with:{[conv;quotes;trades;horizons;pip_factor;ref_size]
    / cols reads a keyed table's key columns too, but trades i looks a row
    / number up as a key: a bare 'type, as markout_at_horizons had (#2433, #2541)
    trades:0!trades;
    miss:`time`sym`side except cols trades;
    if[count miss; '"attribution_review: trades is missing column ",string first miss];
    if[0=count trades; '"attribution_review: no trades"];
    .qf.util.require_sides[`attribution_review;trades`side];
    / A long passed <=0D and read as nanoseconds: 1000 meant as ms, total_pips 0 (#2537).
    .qf.exec.require_horizons[`attribution_review;horizons];
    horizons:(),horizons;
    if[(0=count horizons) or any horizons<=0D; '"attribution_review: horizons must be a non-empty list of positive timespans"];
    / A missing factor is a caller error, not a missing book: unrefused, every
    / trade in that pair read as n_unavailable (#2432). Keys are normalized as
    / the trades' pairs are, so `EUR/USD finds EURUSD.
    if[99h=type pip_factor;
        pip_factor:(.qf.px.normalize_ccy_pair each key pip_factor)!value pip_factor;
        traded:distinct .qf.px.normalize_ccy_pair each trades`sym;
        if[count gone:traded where not traded in key pip_factor;
            '"attribution_review: no pip factor for ",", " sv string gone]];
    one:{[conv;quotes;pf;rs;trades;i;h]
        tr:trades i;
        pair:.qf.px.normalize_ccy_pair tr`sym;
        f:$[99h=type pf;pf pair;pf];
        r:.qf.exec.cross_markout_attribution_with[conv;quotes;pair;tr`side;tr`time;tr[`time]+h;f;rs];
        update pair:pair,horizon:h from r};
    n:count trades;
    m:count horizons;
    ii:(m*n)#til n;
    hh:raze n#'horizons;
    rows:raze one[conv;quotes;pip_factor;ref_size;trades;]'[ii;hh];
    agg:select n_trades:count i,n_unavailable:sum `long$not status in `ok`reconciled,
        total_pips:.qf.exec.sum_or_null[pips],mean_pips:avg pips
        by pair,horizon,kind,step,leg,invert,version from rows;
    agg:0!agg;
    / a pair-horizon whose total is zero has no share to give: null, as fill_ratio's is, not 0w
    agg:update pair_total:sum total_pips where kind=`total by pair,horizon from agg;
    agg:delete pair_total from update share:?[0f=pair_total;0n;total_pips%pair_total] from agg;
    agg:update ord:`leg`residual`total?kind from agg;
    agg:`pair`horizon`ord`step xasc agg;
    route_txt:(distinct exec pair from agg)!{[conv;p] .qf.mkt.attribution_route_text .qf.mkt.attribution_route_with[conv;p]}[conv;] each distinct exec pair from agg;
    agg:update route:route_txt pair from agg;
    `pair`horizon`kind`step`leg`invert`n_trades`n_unavailable`total_pips`mean_pips`share`route`version#agg};

/ attribution_review_with under the proposed default convention.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param trades table with at least `time`sym`side
/ @param horizons non-empty list of positive timespans
/ @param pip_factor one factor for every pair, or a dict pair->factor
/ @param ref_size the size swept for every price
/ @return table, see attribution_review_with
/ @throws error as attribution_review_with does
/ @eg .qf.exec.attribution_review[.qt.qf.exec.attribution.review_fixture_quotes[];.qt.qf.exec.attribution.review_fixture_trades[];enlist 0D00:00:01;10000;1]`pair
.qf.exec.attribution_review:{[quotes;trades;horizons;pip_factor;ref_size]
    .qf.exec.attribution_review_with[.qf.mkt.attribution_convention;quotes;trades;horizons;pip_factor;ref_size]};
