/ cross.q - synthetic cross pricing: currency-chain discovery, leg-book
/ lookup, synthetic book construction and reference pricing (.qf.mkt).
/ .
/ A pair nobody quotes - AUDPLN - is priced by chaining the pairs that are
/ quoted: find the path through the currency graph (ccy_shortest_path), take
/ each leg's book as of an instant (leg_book_as_of), orient the legs and sweep
/ them at size (cross_book_chain_at_sizes), or price the one leg directly when
/ the pair, or its inverse, is quoted. cross_book_at does all of it from a
/ quotes table; cross_ref_price_at is its one-number reference price.
/ .
/ Split out of forwards.q (#626), which keeps forward points, outright
/ forwards and broken-date interpolation. What depends on what, held to it by
/ scripts/gates/policy/module_deps.py:
/   execution.q (cross markouts)  ->  cross.q  ->  book.q (sweep_price, book inversion)
/   all of them                   ->  foundation (schema, ccy, ...)
/ Nothing here reads execution, so execution analytics can build on it.

\d .

/ Invert an order book: BASE/QUOTE -> QUOTE/BASE. Inverting flips which
/ side is more favourable, so the new bid comes from the old ask and vice
/ versa.
/ @param book a dict `bid`ask!(bidPx;askPx) quoted BASE/QUOTE
/ @return the same book quoted QUOTE/BASE
/ @eg .qf.mkt.invert_book[`bid`ask!(1.1000;1.1002)]  -> `bid`ask!0.9089256 0.9090909
.qf.mkt.invert_book:{[book] `bid`ask!(1%book`ask;1%book`bid)};

/ Combine two order books that are already oriented A/B and B/C (i.e. the
/ quote currency of the first leg matches the base currency of the
/ second) into a top-of-book A/C book. Private building block for
/ cross_book; call directly if you've already oriented the legs yourself.
/ @param book_ab dict `bid`ask!(bidPx;askPx) quoted A/B
/ @param book_bc dict `bid`ask!(bidPx;askPx) quoted B/C
/ @return dict `bid`ask!(bidPx;askPx) quoted A/C
/ @eg .qf.mkt.combine_oriented_books[`bid`ask!(1.1000;1.1002);`bid`ask!(150.00;150.02)]  -> `bid`ask!165 165.052
.qf.mkt.combine_oriented_books:{[book_ab;book_bc]
    bid:(book_ab`bid)*(book_bc`bid);
    ask:(book_ab`ask)*(book_bc`ask);
    `bid`ask!(bid;ask)};

/ True if a book is crossed - a sanity check for synthetic books built from
/ cross_book/combine_oriented_books. The rule is .qf.mkt.crossed_top's (#1176):
/ bid strictly above ask; a locked book (bid = ask) or a side with no usable
/ price is not crossed. A book dict carries no sizes, so this is the price-only form of the rule.
/ @param book a dict `bid`ask!(bidPx;askPx)
/ @return 1b if bid>ask, else 0b
/ @eg .qf.mkt.book_crossed[`bid`ask!(1.1000;1.1002)]  -> 0b
.qf.mkt.book_crossed:{[book] first .qf.mkt.crossed_top ([] bid_prices:enlist enlist book`bid; ask_prices:enlist enlist book`ask)};

/ Private: work out how two currency pairs relate - which currency they
/ share, what the resulting cross pair's symbol is, and whether either
/ leg needs inverting before combining - without touching any prices.
/ Shared by cross_book and cross_book_at_sizes so the two can never disagree
/ about orientation.
/ @param sym1 currency pair for leg 1, any format ccy.q's normalize_ccy_pair accepts
/ @param sym2 currency pair for leg 2, any format ccy.q's normalize_ccy_pair accepts
/ @return dict `cross_sym`invert1`invert2 - cross_sym is the resulting pair
/   symbol; invert1/invert2 say whether that leg's quote convention needs
/   flipping (BASE/QUOTE -> QUOTE/BASE) before combining
/ @throws error if sym1 and sym2 share no common currency, or share both (the
/   same pair, or a pair and its inverse - the cross would be EUREUR)
/ @eg .qf.mkt.ccy_orient_cross[`EURUSD;`USDJPY]  -> `cross_sym`invert1`invert2!(`EURJPY;0b;0b)
/ @private
.qf.mkt.ccy_orient_cross:{[sym1;sym2]
    legs1:.qf.px.ccy_pair_legs sym1; base1:string legs1`base; quote1:string legs1`quote;
    legs2:.qf.px.ccy_pair_legs sym2; base2:string legs2`base; quote2:string legs2`quote;
    / The same pair twice shares BOTH currencies, and crossing it with itself
    / made a pair of one currency (EUREUR). So does crossing it with its
    / inverse (EURUSD with USDEUR), which a chain that cycles back to its
    / start currency reaches on its last leg (#3201).
    if[(base1,quote1)~base2,quote2; '"ccy_orient_cross: ",base1,quote1," crossed with itself"];
    if[(base1,quote1)~quote2,base2; '"ccy_orient_cross: ",base1,quote1," crossed with its inverse ",base2,quote2," - the cross would be one currency against itself"];
    if[quote1~base2; :`cross_sym`invert1`invert2!(.qf.px.ccy_pair_symbol[base1;quote2];0b;0b)];
    if[quote1~quote2; :`cross_sym`invert1`invert2!(.qf.px.ccy_pair_symbol[base1;base2];0b;1b)];
    if[base1~base2; :`cross_sym`invert1`invert2!(.qf.px.ccy_pair_symbol[quote1;quote2];1b;0b)];
    if[base1~quote2; :`cross_sym`invert1`invert2!(.qf.px.ccy_pair_symbol[quote1;base2];1b;1b)];
    '"ccy_orient_cross: no shared currency between ",base1,quote1," and ",base2,quote2};

/ Build a synthetic top-of-book cross rate from two live order books on
/ pairs that share a common currency, e.g. cross_book[`EURUSD;eurusd_book;
/ `USDJPY;usdjpy_book] -> a synthetic EURJPY book. The shared currency is
/ detected automatically and either leg is inverted as needed - the
/ caller does not need to pre-orient anything. sym1/sym2 are normalized
/ via ccy.q's ccy_pair_legs, so `eurusd, "eur/usd" etc. work too, not just
/ canonical `EURUSD. Combines top-of-book only; it does not walk/net
/ multiple depth levels of the underlying books - see cross_book_at_sizes
/ for that.
/ @param sym1 currency pair for book1, any format ccy.q's normalize_ccy_pair accepts
/ @param book1 dict `bid`ask!(bidPx;askPx) quoted in sym1's own convention
/ @param sym2 currency pair for book2, any format ccy.q's normalize_ccy_pair accepts
/ @param book2 dict `bid`ask!(bidPx;askPx) quoted in sym2's own convention
/ @return dict `sym`bid`ask!(cross_sym;bidPx;askPx) for the synthetic cross
/ @throws error if sym1 and sym2 share no common currency
/ @eg .qf.mkt.cross_book[`EURUSD;`bid`ask!(1.1000;1.1002);`USDJPY;`bid`ask!(150.00;150.02)]  -> `sym`bid`ask!(`EURJPY;165f;165.052)
.qf.mkt.cross_book:{[sym1;book1;sym2;book2]
    orient:.qf.mkt.ccy_orient_cross[sym1;sym2];
    oriented1:$[orient`invert1; .qf.mkt.invert_book[book1]; book1];
    oriented2:$[orient`invert2; .qf.mkt.invert_book[book2]; book2];
    combined:.qf.mkt.combine_oriented_books[oriented1;oriented2];
    `sym`bid`ask!(orient`cross_sym;combined`bid;combined`ask)};

/ Private: the (prices;sizes) to sweep for one leg, for one side of the
/ final cross. If this leg doesn't need inverting, that's just its own
/ same-named side; if it does, it's the *other* original side, inverted
/ (an inverted bid becomes an ask, and vice versa).
/ @param book_side `bid or `ask - the side of the final cross being priced
/ @param book dict `bid_prices`bid_sizes`ask_prices`ask_sizes for this leg
/ @param invert 1b if this leg's convention needs flipping
/ @return (prices;sizes), plus the per-level kinds when book carries them - to pass to sweep_levels
/ @private
.qf.mkt.oriented_levels:{[book_side;book;invert]
    lvl:$[book_side=`ask;
        $[invert; .qf.mkt.invert_book_depth[book`bid_prices;book`bid_sizes]; (book`ask_prices;book`ask_sizes)];
        $[invert; .qf.mkt.invert_book_depth[book`ask_prices;book`ask_sizes]; (book`bid_prices;book`bid_sizes)]];
    / a book that carries its levels' kinds (a superbook row) keeps them with the levels
    kind_col:$[(book_side=`ask)<>invert; `ask_kinds; `bid_kinds];
    $[kind_col in key book; lvl,enlist book kind_col; lvl]};

/ Private: sweep one side of a 2-leg cross at one size, converting the
/ notional hop-by-hop - leg 2 is swept at the amount of the shared/bridge
/ currency that leg 1's sweep actually produced, not at the raw input size.
/ @param book1 dict `bid_prices`bid_sizes`ask_prices`ask_sizes for leg 1
/ @param book2 dict `bid_prices`bid_sizes`ask_prices`ask_sizes for leg 2
/ @param book_side `bid or `ask - the side of the final cross being priced
/ @param size the size to sweep, in leg 1's relevant currency
/ @param invert1 1b if leg 1 needs its convention flipped
/ @param invert2 1b if leg 2 needs its convention flipped
/ @return dict `price`filled_size`fully_filled for this side of the cross
/ @private
.qf.mkt.cross_sweep_side:{[book1;book2;book_side;size;invert1;invert2]
    lvl1:.qf.mkt.oriented_levels[book_side;book1;invert1];
    sweep1:.qf.mkt.sweep_levels[book_side;lvl1;size];
    bridge_notional:sweep1[`filled_size]*sweep1[`avg_price];
    lvl2:.qf.mkt.oriented_levels[book_side;book2;invert2];
    empty_sweep:`avg_price`worst_price`filled_size`fully_filled!(0n;0n;0f;0b);
    sweep2:$[bridge_notional>0; .qf.mkt.sweep_levels[book_side;lvl2;bridge_notional]; empty_sweep];
    price:sweep1[`avg_price]*sweep2[`avg_price];
    fully_filled:sweep1[`fully_filled] and sweep2[`fully_filled];
    `price`filled_size`fully_filled!(price;sweep1[`filled_size];fully_filled)};

/ Private: bid, ask and mid for a 2-leg cross at a single size. mid is the
/ average of the swept cross bid and the swept cross ask at that size
/ (not a separate sweep of its own).
/ @param sym1 currency pair for leg 1
/ @param book1 dict `bid_prices`bid_sizes`ask_prices`ask_sizes for leg 1
/ @param sym2 currency pair for leg 2
/ @param book2 dict `bid_prices`bid_sizes`ask_prices`ask_sizes for leg 2
/ @param size the size to sweep, in leg 1's relevant currency
/ @return one row: dict `size`sym`bid`bid_filled_size`bid_fully_filled`ask`ask_filled_size`ask_fully_filled`mid
/ @private
.qf.mkt.cross_book_at_one_size:{[sym1;book1;sym2;book2;size]
    orient:.qf.mkt.ccy_orient_cross[sym1;sym2];
    bid_r:.qf.mkt.cross_sweep_side[book1;book2;`bid;size;orient`invert1;orient`invert2];
    ask_r:.qf.mkt.cross_sweep_side[book1;book2;`ask;size;orient`invert1;orient`invert2];
    mid_price:0.5*(bid_r[`price]+ask_r[`price]);
    `size`sym`bid`bid_filled_size`bid_fully_filled`ask`ask_filled_size`ask_fully_filled`mid!
      (size;orient`cross_sym;bid_r`price;bid_r`filled_size;bid_r`fully_filled;ask_r`price;ask_r`filled_size;ask_r`fully_filled;mid_price)};

/ Private: the result columns contributed by one requested side, refusing
/ any other side in the name of the public function that was called - every
/ depth-pricing function shares this, and it named cross_book_at_sizes
/ whichever of them a caller had used (#3266).
/ @param who the public caller's name, for the refusal
/ @param s one requested side
/ @private
.qf.mkt.side_cols:{[who;s]
    $[s=`bid; `bid`bid_filled_size`bid_fully_filled;
      s=`ask; `ask`ask_filled_size`ask_fully_filled;
      s=`mid; enlist `mid;
      '(string who),": side must be one of `bid`ask`mid, got ",string s]};

/ Private: the zero-row result of a *_at_sizes call for an empty sizes list,
/ with the columns and types one size gives. Their `each sizes` builds a ()
/ there, not a table, and want_cols# threw 'type on it (#2389). `size` keeps
/ the caller's type, as each size does in a row; only an untyped () has none
/ to keep, and is float (#2558).
/ @private
.qf.mkt.no_sizes_result:{[who;sizes;book_sides]
    want_cols:`size`sym , raze .qf.mkt.side_cols[who] each book_sides;
    all_cols:`size`sym`bid`bid_filled_size`bid_fully_filled`ask`ask_filled_size`ask_fully_filled`mid;
    want_cols#flip all_cols!($[0h=type sizes; `float$(); sizes];`symbol$();`float$();`float$();`boolean$();`float$();`float$();`boolean$();`float$())};

/ Depth-aware synthetic cross rate: like cross_book, but walks multi-level
/ order book depth on both legs for each requested size, converting the
/ notional hop-by-hop (leg 2 is swept at the bridge-currency amount leg
/ 1's sweep actually produced), and returns only the sides you ask for.
/ Each leg's book must supply real depth, not just top-of-book - see
/ sweep_price's book shape.
/ @param sym1 currency pair for leg 1, any format ccy.q's normalize_ccy_pair accepts
/ @param book1 dict `bid_prices`bid_sizes`ask_prices`ask_sizes for leg 1, each level best-first
/ @param sym2 currency pair for leg 2, any format ccy.q's normalize_ccy_pair accepts
/ @param book2 dict `bid_prices`bid_sizes`ask_prices`ask_sizes for leg 2, each level best-first
/ @param sizes list of sizes to price, e.g. 1000000 2000000 5000000
/ @param book_sides subset of `bid`ask`mid to include in the result
/ @return a table, one row per size (none for no sizes), columns `size`sym
/   plus whichever of bid/bid_filled_size/bid_fully_filled,
/   ask/ask_filled_size/ask_fully_filled, mid were requested via book_sides
/ @throws error if sym1 and sym2 share no common currency, or book_sides has
/   anything other than `bid`ask`mid
/ @eg .qf.mkt.cross_book_at_sizes[`EURUSD;eurusd_book;`USDJPY;usdjpy_book;1000000 3000000;`bid`ask`mid]
.qf.mkt.cross_book_at_sizes:{[sym1;book1;sym2;book2;sizes;book_sides]
    if[0=count sizes; :.qf.mkt.no_sizes_result[`cross_book_at_sizes;sizes;book_sides]];
    rows:.qf.mkt.cross_book_at_one_size[sym1;book1;sym2;book2;] each sizes;
    want_cols:`size`sym , raze .qf.mkt.side_cols[`cross_book_at_sizes] each book_sides;
    want_cols#rows};

/ Like ccy_orient_cross, but resolves orientation across an
/ arbitrary chain of N>=2 currency pairs instead of just two - walks the
/ legs in order, threading the running cross symbol forward via repeated
/ calls to ccy_orient_cross. Each leg after the first must join the chain
/ at its END currency. A leg that joins at the START - EURGBP after
/ EURUSD,USDJPY, which shares EUR, not JPY - would need the whole running
/ chain inverted, and the hop-by-hop sweep cannot invert a chain it has
/ already walked: that flag used to be dropped, pricing JPYGBP at 140.25
/ instead of 0.00515. It is refused instead, naming the leg; put that leg
/ first, and the chain orients.
/ @param syms list of currency pair syms, one per leg, in traversal
/   order, any format ccy.q's normalize_ccy_pair accepts
/ @return dict `cross_sym`inverts - cross_sym is the resulting end-to-end
/   pair symbol; inverts is a boolean list, one per leg, same semantics
/   as invert1/invert2 in ccy_orient_cross
/ @throws error if syms has fewer than 2 legs, or if two consecutive legs
/   share no common currency (names the leg index and the two symbols)
/ @eg .qf.mkt.ccy_orient_chain[`EURUSD`USDJPY`JPYCHF]  -> `cross_sym`inverts!(`EURCHF;000b)
.qf.mkt.ccy_orient_chain:{[syms]
    syms:syms,();
    if[(count syms)<2; '"ccy_orient_chain: need at least 2 legs"];
    orient01:.qf.mkt.ccy_orient_cross[syms 0;syms 1];
    running_sym:orient01`cross_sym;
    inverts:(orient01`invert1;orient01`invert2);
    i:2;
    while[i<count syms;
        orient_i:.[.qf.mkt.ccy_orient_cross;(running_sym;syms i);{[i;x] '"ccy_orient_chain: leg ",(string i),": ",x}[i]];
        if[orient_i`invert1;
            '"ccy_orient_chain: leg ",(string i)," (",(string syms i),") joins ",(string running_sym),
             " at its start, not its end - put it first, or reverse the legs"];
        running_sym:orient_i`cross_sym;
        inverts,:orient_i`invert2;
        i+:1];
    `cross_sym`inverts!(running_sym;inverts)};

/ Private: sweep one side of an N-leg cross at one size, folding the
/ notional hop-by-hop across every leg - leg i+1 is swept at the bridge
/ notional leg i's sweep actually produced, exactly generalizing
/ cross_sweep_side's 2-leg logic to an arbitrary chain length. The
/ reported filled_size is always leg 1's filled_size (the constraint is
/ expressed in leg 1's units, same as the 2-leg version); fully_filled is
/ the AND of every leg's fully_filled, so a shortfall on any leg -
/ including a middle leg - shows up even though leg 1 itself filled
/ completely.
/ @param books list of dicts `bid_prices`bid_sizes`ask_prices`ask_sizes,
/   one per leg
/ @param book_side `bid or `ask - the side of the final cross being priced
/ @param size the size to sweep, in leg 1's relevant currency
/ @param inverts boolean list, one per leg, from ccy_orient_chain
/ @return dict `price`filled_size`fully_filled`legs for this side of the
/   cross; legs is a table, one row (`notional`levels_used) per leg - the size that leg
/   was swept at (leg 0: size; later legs: the previous bridge notional, 0 if
/   none) and the indices into that leg's ORIGINAL oriented ladder it consumed
/ @private
.qf.mkt.cross_sweep_chain:{[books;book_side;size;inverts]
    n:count books;
    lvl0:.qf.mkt.oriented_levels[book_side;books 0;inverts 0];
    sweep0:.qf.mkt.sweep_levels[book_side;lvl0;size];
    empty_sweep:`avg_price`worst_price`filled_size`fully_filled`levels_used!(0n;0n;0f;0b;`long$());
    acc:sweep0;
    legs:enlist `notional`levels_used!("f"$size;sweep0`levels_used);
    price:sweep0[`avg_price];
    fully_filled:sweep0[`fully_filled];
    filled_size:sweep0[`filled_size];
    i:1;
    while[i<n;
        bridge_notional:acc[`filled_size]*acc[`avg_price];
        lvl:.qf.mkt.oriented_levels[book_side;books i;inverts i];
        sweep_i:$[bridge_notional>0; .qf.mkt.sweep_levels[book_side;lvl;bridge_notional]; empty_sweep];
        legs,:enlist `notional`levels_used!(0f|bridge_notional;sweep_i`levels_used);
        price*:sweep_i[`avg_price];
        fully_filled:fully_filled and sweep_i[`fully_filled];
        acc:sweep_i;
        i+:1];
    `price`filled_size`fully_filled`legs!(price;filled_size;fully_filled;legs)};

/ Bid, ask and mid for an N-leg cross at a single size. mid is
/ the average of the swept cross bid and the swept cross ask at that
/ size (not a separate sweep of its own) - same convention as
/ cross_book_at_one_size.
/ @param syms list of currency pair syms, one per leg, in traversal order
/ @param books list of dicts `bid_prices`bid_sizes`ask_prices`ask_sizes,
/   one per leg
/ @param size the size to sweep, in leg 1's relevant currency
/ @return one row: dict `size`sym`bid`bid_filled_size`bid_fully_filled`ask`ask_filled_size`ask_fully_filled`mid
.qf.mkt.cross_book_chain_at_one_size:{[syms;books;size]
    orient:.qf.mkt.ccy_orient_chain[syms];
    bid_r:.qf.mkt.cross_sweep_chain[books;`bid;size;orient`inverts];
    ask_r:.qf.mkt.cross_sweep_chain[books;`ask;size;orient`inverts];
    mid_price:0.5*(bid_r[`price]+ask_r[`price]);
    `size`sym`bid`bid_filled_size`bid_fully_filled`ask`ask_filled_size`ask_fully_filled`mid!
      (size;orient`cross_sym;bid_r`price;bid_r`filled_size;bid_r`fully_filled;ask_r`price;ask_r`filled_size;ask_r`fully_filled;mid_price)};

/ Depth-aware synthetic cross rate across an arbitrary chain of N>=2
/ legs: generalizes cross_book_at_sizes from exactly 2 legs to N, e.g.
/ EURUSD -> USDJPY -> JPYCHF -> EURCHF. Walks multi-level order book
/ depth on every leg for each requested size, converting the notional
/ hop-by-hop (leg i+1 is swept at the bridge-currency amount leg i's
/ sweep actually produced), and returns only the sides you ask for. Each
/ leg's book must supply real depth, not just top-of-book - see
/ sweep_price's book shape. Consecutive legs must share a currency (in
/ either position); syms/books are matched by position, not re-sorted or
/ re-oriented for you. Note: since every leg's book dict shares the same
/ keys, passing books as (book1;book2;...) commonly auto-flips into a
/ kdb+ table (type 98h) rather than staying a generic list - this is
/ harmless here, since positional indexing (books i) returns the same
/ dict either way.
/ @param syms list of currency pair syms, one per leg, in traversal
/   order, any format ccy.q's normalize_ccy_pair accepts
/ @param books list of dicts `bid_prices`bid_sizes`ask_prices`ask_sizes,
/   one per leg, each level best-first
/ @param sizes list of sizes to price, e.g. 1000000 2000000 5000000
/ @param book_sides subset of `bid`ask`mid to include in the result
/ @return a table, one row per size (none for no sizes), columns `size`sym
/   plus whichever of bid/bid_filled_size/bid_fully_filled,
/   ask/ask_filled_size/ask_fully_filled, mid were requested via book_sides
/ @throws error if syms has fewer than 2 legs, if syms and books aren't
/   the same length, if two consecutive legs share no common currency,
/   or if book_sides has anything other than `bid`ask`mid
/ @eg .qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY`JPYCHF;(eurusd_book;usdjpy_book;jpychf_book);1000000 3000000;`bid`ask`mid]
.qf.mkt.cross_book_chain_at_sizes:{[syms;books;sizes;book_sides]
    .qf.mkt.chain_at_sizes_for[`cross_book_chain_at_sizes;syms;books;sizes;book_sides]};

/ Private: cross_book_chain_at_sizes, refusing in the name of the public
/ function a caller used - cross_book_at prices its chains through this.
/ @param who the public caller's name, for the refusals
/ @private
.qf.mkt.chain_at_sizes_for:{[who;syms;books;sizes;book_sides]
    syms:syms,();
    books:books,();
    if[(count syms)<>count books; '(string who),": syms and books must be the same length"];
    if[0=count sizes; :.qf.mkt.no_sizes_result[who;sizes;book_sides]];
    rows:.qf.mkt.cross_book_chain_at_one_size[syms;books;] each sizes;
    want_cols:`size`sym , raze .qf.mkt.side_cols[who] each book_sides;
    want_cols#rows};

/ Private: an undirected currency graph, one edge per direction per
/ available quoted pair - e.g. `EURUSD contributes both EUR->USD and
/ USD->EUR, both tagged with the symbol `EURUSD (the direction it needs
/ inverting, if any, is worked out later by ccy_orient_chain, not here).
/ @param avail_syms currency pair symbols known to be quotable; one that is
/   not a currency pair (BTCUSDT) is left out of the graph - it threw in
/   ccy_pair_legs, failing every pair priced off quotes that held it (#2557)
/ @return table `src`dst`via, one row per direction per pair - empty, typed,
/   for no pairs: `each` over none gives a () that 'type'd when indexed (#2388)
/ @private
.qf.mkt.ccy_graph_edges:{[avail_syms]
    avail_syms:avail_syms where {[s] @[{[s] .qf.px.normalize_ccy_pair s; 1b};s;{[e] 0b}]} each avail_syms;
    if[0=count avail_syms; :([] src:`symbol$(); dst:`symbol$(); via:`symbol$())];
    legs:.qf.px.ccy_pair_legs each avail_syms;
    src_ccy:legs[`base],legs[`quote];
    dst_ccy:legs[`quote],legs[`base];
    via_sym:avail_syms,avail_syms;
    ([] src:src_ccy; dst:dst_ccy; via:via_sym)};

/ Breadth-first search for the shortest chain of available quoted pairs
/ connecting two currencies - e.g. given `AUDUSD`EURUSD`EURPLN available,
/ finds that AUD->PLN needs `AUDUSD`EURUSD`EURPLN (via the shared USD and
/ EUR legs), while USD->PLN only needs `EURUSD`EURPLN. Returned symbols
/ are in their own original (unoriented) form - pass the result straight
/ to ccy_orient_chain/cross_book_chain_at_sizes, which work out which legs
/ need inverting.
/ @param avail_syms currency pair symbols known to be quotable
/ @param start_ccy the starting 3-letter currency code
/ @param goal_ccy the target 3-letter currency code
/ @return ordered list of pair symbols to chain, or an empty symbol list
/   if start_ccy and goal_ccy aren't connected by avail_syms at all
/ .
/ WHICH CURRENCIES A CHAIN MAY PASS THROUGH (#3430). Any six-letter pair parses
/ as a currency pair, crypto included (a BTC-EUR book normalizes to BTCEUR),
/ and the search used to take the first path in sym order: BTCCAD sorts
/ before USDCAD, so CADJPY was priced off bitcoin books. So a chain is first
/ sought through bridges that are currencies of the attribution convention
/ (attribution_routes.q) only, and through any currency only when no such
/ chain exists - a route is never lost, only a better one preferred; the two
/ ends are never restricted. Among chains of equal length, USD is tried first
/ as a bridge and EUR next, the market's own hubs, then the rest in the order
/ the pairs are given.
/ @eg .qf.mkt.ccy_shortest_path[`AUDUSD`EURUSD`EURPLN;`AUD;`PLN]  -> `AUDUSD`EURUSD`EURPLN
/ @eg .qf.mkt.ccy_shortest_path[`AUDUSD`EURUSD;`AUD;`JPY]  -> `symbol$() (JPY isn't reachable from the available pairs)
/ @eg .qf.mkt.ccy_shortest_path[`BTCCAD`BTCJPY`USDCAD`USDJPY;`CAD;`JPY]  -> `USDCAD`USDJPY
.qf.mkt.ccy_shortest_path:{[avail_syms;start_ccy;goal_ccy]
    if[start_ccy~goal_ccy; :`symbol$()];
    edges:.qf.mkt.ccy_graph_edges[avail_syms];
    / USD then EUR first among a currency's neighbours; iasc is stable, so the rest keep their order
    edges:edges iasc `USD`EUR?edges`dst;
    listed:.qf.mkt.attribution_convention[`currencies]`ccy;
    path:.qf.mkt.ccy_bfs[edges where (edges[`src]=start_ccy) or edges[`src] in listed;start_ccy;goal_ccy];
    $[count path; path; .qf.mkt.ccy_bfs[edges;start_ccy;goal_ccy]]};

/ Private: ccy_shortest_path's breadth-first search over a given edge table,
/ trying each currency's edges in the table's order.
/ @param edges table `src`dst`via, as ccy_graph_edges builds it
/ @param start_ccy the starting currency
/ @param goal_ccy the target currency
/ @return the chain of pair symbols, or an empty symbol list
/ @private
.qf.mkt.ccy_bfs:{[edges;start_ccy;goal_ccy]
    visited:enlist start_ccy;
    frontier:enlist start_ccy;
    parent:(enlist start_ccy)!(enlist (`;`));
    found:0b;
    while[(not found) and count frontier;
        next_frontier:`symbol$();
        i:0;
        while[i<count frontier;
            cur:frontier i;
            out_edges:select dst,via from edges where src=cur;
            j:0;
            while[j<count out_edges;
                nbr:out_edges[j]`dst;
                if[not nbr in visited;
                    visited,:nbr;
                    parent[nbr]:(cur;out_edges[j]`via);
                    next_frontier,:nbr;
                    if[nbr~goal_ccy; found:1b]];
                j+:1];
            i+:1];
        frontier:next_frontier];
    if[not found; :`symbol$()];
    path_syms:`symbol$();
    cur:goal_ccy;
    while[not cur~start_ccy;
        step:parent cur;
        path_syms:(enlist step 1),path_syms;
        cur:step 0];
    path_syms};

/ Work out which quoted pairs are needed to build a synthetic cross rate
/ for sym, and in what order - the "recipe" cross_book_at follows
/ automatically, exposed on its own for inspection (or for feeding into
/ something other than a depth-aware book, e.g. ccy_orient_chain
/ directly). A thin wrapper around ccy_shortest_path: parses sym into its
/ two currencies and BFS-searches avail_syms for the shortest chain
/ connecting them.
/ @param avail_syms currency pair symbols known to be quotable
/ @param sym the pair to decompose, any format ccy.q's normalize_ccy_pair accepts
/ @return ordered list of pair symbols to chain (their own original,
/   unoriented form - see ccy_shortest_path) - a single-element list if
/   sym (or its inverse) is already directly quoted, or an empty symbol
/   list if sym's two currencies aren't connected by avail_syms at all
/ @eg .qf.mkt.cross_decomp[`AUDUSD`EURUSD`EURPLN;`AUDPLN]  -> `AUDUSD`EURUSD`EURPLN
/ @eg .qf.mkt.cross_decomp[`EURUSD`USDRUB;`EURRUB]  -> `EURUSD`USDRUB
.qf.mkt.cross_decomp:{[avail_syms;sym]
    legs:.qf.px.ccy_pair_legs .qf.px.normalize_ccy_pair sym;
    .qf.mkt.ccy_shortest_path[avail_syms;legs`base;legs`quote]};

/ Private: the as-of lookup table of a quotes table - sym, time and the row
/ index - for its rows WITH a time. A null time is no instant, so it is never
/ the latest quote at or before one (#1251): KDB-X's aj let a null-time row
/ prevail where PeachQ's did not, and the two priced the same quotes apart
/ (#3266). Dropping rows keeps quotes' `sym`time order, nulls sorting first.
/ @param quotes table with sym and time, sorted `sym`time xasc
/ @return a table sym, time, row - row indexes quotes
/ @private
.qf.mkt.timed_rows:{[quotes]
    keep:where not null quotes`time;
    ([] sym:(quotes`sym) keep; time:(quotes`time) keep; row:keep)}

/ One symbol's book, as of a given time, pulled out of a quotes
/ table via an as-of join (aj) - the most recent row at or before as_of.
/ Requires quotes already sorted `sym`time xasc - cross_book_at checks that
/ once up front (aj on unsorted data doesn't error, it silently returns
/ wrong rows), not repeated here on every leg lookup.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair whose book to read
/ @param as_of the instant: the most recent row at or before it
/ @return the dictionary of that row's four ladders
/ @throws error if quotes has no row for sym at or before as_of
.qf.mkt.leg_book_as_of:{[quotes;sym;as_of]
    lookup:([] sym:enlist sym; time:enlist as_of);
    / aj a row index, not the ladders: "no row" was told by an empty bid
    / ladder (KDB-X fills a miss with one, PeachQ with a null, #1034), which
    / called an offers-only book no quote (#2391). Either side may be empty.
    row:first aj[`sym`time;lookup;.qf.mkt.timed_rows quotes]`row;
    if[null row; '"leg_book_as_of: no quote for ",(string sym)," at or before ",string as_of];
    `bid_prices`bid_sizes`ask_prices`ask_sizes#quotes row};

/ Bid, ask and mid for a single already-available leg at one
/ size - the 1-leg-chain analogue of cross_book_at_one_size, used by
/ cross_book_at when the requested pair (or its inverse) is quoted
/ directly, with no chaining needed.
.qf.mkt.single_leg_at_one_size:{[cross_sym;leg_book;invert;size]
    bid_lvl:.qf.mkt.oriented_levels[`bid;leg_book;invert];
    ask_lvl:.qf.mkt.oriented_levels[`ask;leg_book;invert];
    bid_r:.qf.mkt.sweep_levels[`bid;bid_lvl;size];
    ask_r:.qf.mkt.sweep_levels[`ask;ask_lvl;size];
    mid_price:0.5*(bid_r[`avg_price]+ask_r[`avg_price]);
    `size`sym`bid`bid_filled_size`bid_fully_filled`ask`ask_filled_size`ask_fully_filled`mid!
      (size;cross_sym;bid_r`avg_price;bid_r`filled_size;bid_r`fully_filled;ask_r`avg_price;ask_r`filled_size;ask_r`fully_filled;mid_price)};

/ Does a one-leg path quote the inverse of cross_sym? The leg is the sym as
/ `quotes` spells it - EUR/USD, eurusd - and cross_sym is normalised, so the
/ two are compared normalised: a raw `~` called every such book inverted and
/ priced EURUSD at 1/1.1 (#1110).
/ @param leg the path's one leg, as quoted
/ @param cross_sym the normalised pair being priced
/ @return 1b when the leg is the pair's inverse
/ @eg .qf.mkt.leg_inverts[`$"EUR/USD";`EURUSD]  ->  0b
/ @eg .qf.mkt.leg_inverts[`USDEUR;`EURUSD]  ->  1b
.qf.mkt.leg_inverts:{[leg;cross_sym] not (.qf.px.normalize_ccy_pair leg)~cross_sym}

/ Private: like cross_book_chain_at_sizes, but for exactly one leg.
/ @param who the public caller's name, for the refusals
/ @private
.qf.mkt.single_leg_at_sizes:{[who;cross_sym;leg_book;invert;sizes;book_sides]
    if[0=count sizes; :.qf.mkt.no_sizes_result[who;sizes;book_sides]];
    rows:.qf.mkt.single_leg_at_one_size[cross_sym;leg_book;invert;] each sizes;
    want_cols:`size`sym , raze .qf.mkt.side_cols[who] each book_sides;
    want_cols#rows};

/ Depth-aware synthetic book for any pair, found automatically by chaining
/ together whatever quoted pairs are available in `quotes` - unlike
/ cross_book_chain_at_sizes, you don't need to know or supply the leg
/ chain yourself. Finds the shortest currency-graph path (ccy_shortest_path)
/ from sym's base to its quote currency using quotes' own distinct `sym`
/ column as the available quoted pairs, looks up each leg's most recent
/ quote at or before as_of (leg_book_as_of), then delegates the actual
/ depth-aware pricing to cross_book_chain_at_sizes - or, if sym (or its
/ inverse) is quoted directly and no chaining is needed at all, prices
/ that single leg directly.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes,
/   sorted `sym`time xasc (required for the as-of leg lookup - see
/   leg_book_as_of), any number of rows per sym (the most recent one at
/   or before as_of is used for each leg) - see the shape
/   reshape_wide_order_book_*.q's `out` and book_from_wide_levels produce
/ @param sym the pair to price, any format ccy.q's normalize_ccy_pair accepts
/ @param as_of only consider quotes at or before this time
/ @param sizes list of sizes to price, e.g. 1000000 3000000
/ @param book_sides subset of `bid`ask`mid to include in the result
/ @return a table, one row per size - see cross_book_chain_at_sizes
/ @throws error if quotes is missing a required column, isn't sorted
/   `sym`time xasc, if no chain of pairs currently in quotes connects
/   sym's two currencies, or if some required leg has no quote at or
/   before as_of
/ @eg .qf.mkt.cross_book_at[`sym`time xasc quotes;`AUDPLN;.z.p;1000000 3000000;`bid`ask`mid]
/ @eg .qf.mkt.cross_book_at[`sym`time xasc quotes;`EURUSD;.z.p;enlist 1000000;enlist `mid]  -> EURUSD is quoted directly in this quotes table, so no chaining is needed
.qf.mkt.cross_book_at:{[quotes;sym;as_of;sizes;book_sides]
    quotes:$[.Q.qt quotes;0!quotes;quotes];  / a keyed table read as its rows
    path:.qf.mkt.cross_path[`cross_book_at;quotes;sym];
    .qf.mkt.price_leg_books[`cross_book_at;.qf.px.normalize_ccy_pair sym;path;.qf.mkt.leg_book_as_of[quotes;;as_of] each path;sizes;book_sides]};

/ Private: the validated half of cross_book_at - the quotes' shape, their
/ `sym`time order and the chain of legs, each checked ONCE so a caller that
/ prices many times (a size search, a markout curve) does not repeat the O(n)
/ order check and the graph search per call (#3102 item 28).
/ @param who the caller's name, for the refusals
/ @param quotes the depth quotes
/ @param sym the pair, any format normalize_ccy_pair accepts
/ @return the chain of leg symbols
/ @throws error when quotes is not a depth table, is not sorted `sym`time xasc, or no chain connects sym's currencies
/ @private
.qf.mkt.cross_path:{[who;quotes;sym]
    .qf.util.require_depth_quotes[who;quotes];
    if[not quotes~`sym`time xasc quotes;
        '(string who),": quotes must be sorted `sym`time xasc for an as-of lookup - try `sym`time xasc quotes first"];
    path:.qf.mkt.cross_decomp[distinct quotes`sym;.qf.px.normalize_ccy_pair sym];
    if[0=count path;
        legs:.qf.px.ccy_pair_legs .qf.px.normalize_ccy_pair sym;
        '(string who),": no chain of available pairs in quotes connects ",string[legs`base]," and ",string legs`quote];
    path};

/ Private: price the legs' books at some sizes - cross_book_at's second half,
/ the one that needs no quotes.
/ @param who the public caller's name, for the refusals
/ @param cross_sym the normalised pair
/ @param path the chain of leg symbols
/ @param books one book dict per leg, in path order
/ @param sizes sizes to price
/ @param book_sides subset of `bid`ask`mid
/ @return the table cross_book_at returns
/ @private
.qf.mkt.price_leg_books:{[who;cross_sym;path;books;sizes;book_sides]
    $[1=count path;
        .qf.mkt.single_leg_at_sizes[who;cross_sym;books 0;.qf.mkt.leg_inverts[path 0;cross_sym];sizes;book_sides];
        .qf.mkt.chain_at_sizes_for[who;path;books;sizes;book_sides]]};

/ Private: cross_ref_price_at for many times, the checks done and the chain
/ resolved by the caller: ONE as-of join per leg over every time, then the
/ same pricing per time. A time is null when some leg has no quote at or
/ before it, or only one older than max_age (#3145), or when the synthetic
/ book at ref_size is not a usable reference: a side empty or not positive,
/ an infinite price, crossed (bid above ask, which a crossed leg makes),
/ or a side the book cannot fill at ref_size (a part-filled sweep is not a mid).
/ Refusals name `who`, the public function called: they named
/ cross_ref_price_at whichever of the five callers it was (#3266).
/ @param who the public caller's name, for the refusals
/ @private
.qf.mkt.cross_ref_prices_on_path:{[who;quotes;cross_sym;path;times;ref_size;max_age]
    if[not $[(type ref_size) within -9 -5h; ref_size>0; 0b];
        '(string who),": ref_size must be a positive number, got ",.Q.s1 ref_size];
    .qf.mkt.require_max_age[who;max_age];
    n:count times;
    rt:.qf.mkt.timed_rows quotes;
    rows:{[rt;times;leg] (aj[`sym`time;([] sym:(count times)#leg; time:times);rt])`row}[rt;times;] each path;
    / a leg whose latest book is older than max_age prices nothing: a day-old
    / leg would set a confident, wrong cross (#3145)
    fresh:{[quotes;times;max_age;r] .qf.mkt.fresh[(quotes`time) r;times;max_age]}[quotes;times;max_age;] each rows;
    ok:all fresh;
    out:n#0n;
    if[any ok;
        i:where ok;
        out[i]:{[who;quotes;cross_sym;path;ref_size;r]
            books:{[quotes;r] `bid_prices`bid_sizes`ask_prices`ask_sizes#quotes r}[quotes;] each r;
            b:first .qf.mkt.price_leg_books[who;cross_sym;path;books;enlist ref_size;`bid`ask`mid];
            $[(b[`bid_fully_filled]) and (b[`ask_fully_filled]) and (b[`bid]>0f) and (b[`ask]<0w) and b[`bid]<=b`ask; b`mid; 0n]
            }[who;quotes;cross_sym;path;ref_size;] each flip rows[;i]];
    out}

/ cross_ref_price_at over many times: the mids a synthetic pair had at each
/ time, the quotes checked and the leg chain found ONCE and one as-of join per
/ leg for all the times, where a call per time re-sorts the quotes, searches
/ the graph and joins each time (#3102 item 28). Identical to calling
/ cross_ref_price_at per time, null where it is null. Every leg's book must be
/ at most .qf.mkt.reference_max_age old, read when called (#3145);
/ cross_ref_prices_within takes the limit as an argument.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair, any format normalize_ccy_pair accepts
/ @param times the instants to price at
/ @param ref_size a positive size in the pair's base currency
/ @return a float per time, null where a leg has no quote at or before it, or
/   none within .qf.mkt.reference_max_age, or the synthetic book is crossed, not positive or too thin to fill ref_size
/ @throws error when ref_size is not a positive number, quotes is unsorted, or no chain connects sym's currencies
/ @eg .qf.mkt.cross_ref_prices_at[quotes;`AUDPLN;t0+0D00:00:01*0 1 2;1]
.qf.mkt.cross_ref_prices_at:{[quotes;sym;times;ref_size]
    .qf.mkt.cross_ref_prices_for[`cross_ref_prices_at;quotes;sym;times;ref_size;.qf.mkt.reference_max_age]}

/ cross_ref_prices_at with the staleness limit as an argument: a leg whose
/ latest book at or before a time is older than max_age leaves that time null.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair, any format normalize_ccy_pair accepts
/ @param times the instants to price at
/ @param ref_size a positive size in the pair's base currency
/ @param max_age the oldest a leg's book may be, a timespan; 0Wn for no limit
/ @return a float per time, null where cross_ref_prices_at's rules say so under this max_age
/ @throws error when ref_size is not a positive number, max_age is not a non-negative timespan, quotes is unsorted, or no chain connects sym's currencies
/ @eg .qf.mkt.cross_ref_prices_within[quotes;`AUDPLN;t0+0D00:00:01*0 1 2;1;0D00:00:01]
.qf.mkt.cross_ref_prices_within:{[quotes;sym;times;ref_size;max_age]
    .qf.mkt.cross_ref_prices_for[`cross_ref_prices_within;quotes;sym;times;ref_size;max_age]}

/ Private: the four cross_ref_price* functions' one body, refusing in the
/ name of the one called - each named cross_book_at or cross_ref_price_at (#3266).
/ @param who the public caller's name, for the refusals
/ @private
.qf.mkt.cross_ref_prices_for:{[who;quotes;sym;times;ref_size;max_age]
    quotes:$[.Q.qt quotes;0!quotes;quotes];  / a keyed table read as its rows
    .qf.mkt.cross_ref_prices_on_path[who;quotes;.qf.px.normalize_ccy_pair sym;.qf.mkt.cross_path[who;quotes;sym];times,();ref_size;max_age]}

/ Private: true if sweeping `size` on `book_side` over already-fetched leg
/ books still lands at an average price at least as good as price_limit, and
/ the sweep is fully filled. `bid` side: good means avg_price>=price_limit
/ (selling at proceeds no worse than wanted); `ask` side: good means
/ avg_price<=price_limit (buying at cost no worse than wanted).
/ @private
.qf.mkt.cross_price_ok_on_books:{[cross_sym;path;books;book_side;price_limit;size]
    if[size<=0; :1b];
    r:.qf.mkt.price_leg_books[`cross_size_at_price;cross_sym;path;books;enlist size;enlist book_side];
    px:first r book_side;
    fully_col:`$(string book_side),"_fully_filled";
    fully:first r fully_col;
    fully and $[book_side=`bid; px>=price_limit; px<=price_limit]};

/ Configurable search tuning for cross_size_at_price's two-phase binary
/ search - max_doublings bounds the initial upper-bound search (a hi of
/ 2^60 base-currency units is past any realistic tradeable size, so this
/ is a worst-case cap, not an expected one); rel_tol/max_halvings bound
/ the bisection phase once a bracket is found (relative, not absolute,
/ since "close enough" scales with the size itself - 2.5mm needs a much
/ coarser absolute tolerance than 2.5). Override before calling if your
/ instrument universe needs a coarser/finer size resolution, e.g.
/ .qf.mkt.CROSS_SIZE_REL_TOL:1e-4 for faster, coarser sizing.
.qf.mkt.CROSS_SIZE_MAX_DOUBLINGS:60;
.qf.mkt.CROSS_SIZE_REL_TOL:1e-7;
.qf.mkt.CROSS_SIZE_MAX_HALVINGS:200;

/ Largest size (in sym's base currency) tradeable on one side without the
/ average swept price crossing price_limit - the inverse question to
/ cross_book_at's "at this size, what's the price". There is no closed
/ form for this: the swept average price compounds across every leg's
/ own depth (see cross_sweep_chain), so it can only be evaluated
/ forward, size -> price, not inverted directly. This binary-searches
/ size instead, using cross_book_at itself as the price oracle at each
/ candidate (first doubling to find an upper bound, since sym's total
/ tradeable depth isn't known up front either).
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair to price, any format ccy.q's normalize_ccy_pair accepts
/ @param as_of only consider quotes at or before this time
/ @param book_side `bid (how much can be SOLD at avg price at least price_limit) or
/   `ask (how much can be BOUGHT at avg price at most price_limit)
/ @param price_limit the price boundary
/ @return the largest size tradeable without the average price crossing
/   price_limit; 0 if even a negligible size already breaches it
/ @throws error if book_side isn't `bid or `ask, if price_limit is not a
/   non-null number, or anything cross_book_at itself throws
/ @eg .qf.mkt.cross_size_at_price[quotes;`AUDPLN;.z.p;`bid;2.5650]
/ @eg .qf.mkt.cross_size_at_price[quotes;`AUDPLN;.z.p;`ask;2.5700]  -> the ask-side (buy) boundary at a different price limit
.qf.mkt.cross_size_at_price:{[quotes;sym;as_of;book_side;price_limit]
    if[not $[-11h=type book_side; book_side in `bid`ask; 0b];
        '"cross_size_at_price: book_side must be `bid or `ask, got ",.Q.s1 book_side];
    / A null limit compares below every price, so every bid cleared it and no
    / ask did: the whole book sold, nothing bought (#3201).
    if[not $[(type price_limit) within -9 -5h; not null price_limit; 0b];
        '"cross_size_at_price: price_limit must be a number, got ",.Q.s1 price_limit];
    / the order check, the chain and the legs' books are the same for every
    / probe: found once, not per probe (#3102 item 28)
    quotes:$[.Q.qt quotes;0!quotes;quotes];  / a keyed table read as its rows
    path:.qf.mkt.cross_path[`cross_size_at_price;quotes;sym];
    cross_sym:.qf.px.normalize_ccy_pair sym;
    books:.qf.mkt.leg_book_as_of[quotes;;as_of] each path;
    ok:.qf.mkt.cross_price_ok_on_books[cross_sym;path;books;book_side;price_limit;];
    lo:0f;
    hi:1f;
    doublings:0;
    while[(ok hi) and doublings<.qf.mkt.CROSS_SIZE_MAX_DOUBLINGS;
        hi*:2;
        doublings+:1];
    tol:hi*.qf.mkt.CROSS_SIZE_REL_TOL;
    halvings:0;
    while[((hi-lo)>tol) and halvings<.qf.mkt.CROSS_SIZE_MAX_HALVINGS;
        probe:0.5*(lo+hi);
        $[ok probe; lo:probe; hi:probe];
        halvings+:1];
    lo};

/ Cross_book_at's mid for sym at as_of, at a caller-chosen
/ (typically negligible, top-of-book-ish) size - used wherever a "price
/ at a point in time" is needed for a synthetic pair with no quoted mid
/ of its own. Nulls out rather than throwing when it has no reference, so a
/ caller sweeping many timestamps (cross_markout_at_horizons,
/ cross_markout_decomp) can null one bad lookup instead of failing the whole
/ batch. No reference is: some required leg has no quote at or before as_of,
/ or only one older than .qf.mkt.reference_max_age (read when called, #3145;
/ cross_ref_price_within takes the limit as an argument), or the synthetic
/ book is crossed, has a side that is empty or not positive, or an infinite
/ price. Any other failure is raised, and a ref_size that is not a positive
/ number is refused up front - a size of 0 used to come back as a column of
/ nulls that read as "no quotes at those times" (#1034).
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair, any format normalize_ccy_pair accepts
/ @param as_of the instant to price at
/ @param ref_size a positive size in the pair's base currency
/ @return the mid, a float; null when there is no reference as above
/ @throws error if ref_size is not a positive number, quotes is unsorted, or no chain connects sym's currencies
/ @eg .qf.mkt.cross_ref_price_at[quotes;`AUDPLN;t0;1]
.qf.mkt.cross_ref_price_at:{[quotes;sym;as_of;ref_size]
    first .qf.mkt.cross_ref_prices_for[`cross_ref_price_at;quotes;sym;enlist as_of;ref_size;.qf.mkt.reference_max_age]}

/ cross_ref_price_at with the staleness limit as an argument.
/ @param quotes table `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes, sorted `sym`time xasc
/ @param sym the pair, any format normalize_ccy_pair accepts
/ @param as_of the instant to price at
/ @param ref_size a positive size in the pair's base currency
/ @param max_age the oldest a leg's book may be, a timespan; 0Wn for no limit
/ @return the mid, a float; null when there is no reference under this max_age
/ @throws error as cross_ref_price_at, or when max_age is not a non-negative timespan
/ @eg .qf.mkt.cross_ref_price_within[quotes;`AUDPLN;t0;1;0Wn]
.qf.mkt.cross_ref_price_within:{[quotes;sym;as_of;ref_size;max_age]
    first .qf.mkt.cross_ref_prices_for[`cross_ref_price_within;quotes;sym;enlist as_of;ref_size;max_age]}

\d .
