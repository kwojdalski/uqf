/ cross_arbitrage.q - synthetic-versus-direct cross-currency opportunities
/ (.qpipe.job.cross_arbitrage).
/ .
/ A DIFFERENT QUESTION FROM arbitrage.q, which is why it is a different job
/ and a different process. That one asks "are two sources crossed on the
/ same pair". This one asks "is the direct market for EURJPY out of line
/ with EURUSD times USDJPY" - one pair against a route through others.
/ .
/ The arithmetic is not the hard part and is not written here: src/pricing/
/ forwards.q already walks depth across an arbitrary chain of legs,
/ converting the notional hop by hop, and marks a shortfall when a middle
/ leg cannot carry it. This job finds the route, checks the legs are
/ contemporaneous, and compares. The whole algorithm is one idea:
/ .
/     the shortest path EXCLUDING the direct leg is the synthetic route
/ .
/ WHAT IT DOES NOT CLAIM. Gross quoted edge only - no fees, no credit
/ eligibility, no settlement-date matching, no execution. A route whose
/ legs cannot all carry the notional is reported with fully_filled=0b
/ rather than at a price nobody can trade, because an unfillable "profit"
/ is the main way a detector like this lies: its gross_profit is null, never
/ the notional times an edge only part of it can earn (#3199), and it is
/ INACTIVE. `active` claims an edge at the row's size; the row still carries
/ the edge and fully_filled says why it is not active (#3218 JOBS2-3).
/ .
/ FULL-AMOUNT LIQUIDITY IS NEVER ADDED UP. superbook merges every source into
/ one ladder and marks each level additive or full (a source declared
/ full_amount in .qetl.venue.ladder_sources quotes each level for its whole
/ size). A sweep never mixes the two in one fill: it takes the better of the
/ additive levels' blended price, if they hold the size, and the best single
/ full level that does (.qf.mkt.sweep_price_kinds, #3580).
/ .
/ STALENESS IS PART OF THE ANSWER. A synthetic price mixes legs quoted at
/ different moments, and superbook's own expiry does not stop a two-second
/ old EURUSD being multiplied by a fresh USDJPY, nor a stale direct EURJPY
/ being compared with fresh legs. The spread between the oldest and newest
/ book compared - every leg and the direct pair - is published as `skew`,
/ and an opportunity whose books are further apart than max_skew is
/ reported inactive - present in the output, so it can be seen, rather
/ than silently dropped. So is one whose oldest book is older than superbook's
/ max_age, as of the evaluation: a book held from before a superbook restart is
/ never cleared by it, and would otherwise be re-published active on every batch.

\d .

.qpipe.job.cross_arbitrage.publish:.qetl.job.stream.unwired `cross_arbitrage;

/ The notional every edge is quoted at, in the cross pair's BASE currency.
/ One size rather than a ladder: an edge is only meaningful at a size, and
/ a detector that reports several invites reading the best one.
.qpipe.job.cross_arbitrage.notional:1000000f

/ How far apart the legs of one synthetic route may be quoted and still be
/ treated as one price - a route is only as fresh as its stalest leg.
/ .
/ A RELATIVE bound, independent of superbook's max_age, which is an
/ ABSOLUTE one: max_age drops any level older than itself, max_skew limits
/ how far apart the surviving legs are. This comment used to call two
/ seconds "superbook's own expiry window" while max_age was five: nothing
/ ties the two values together, and neither should be read as the other
/ (#730).
.qpipe.job.cross_arbitrage.max_skew:0D00:00:02

/ Latest superbook snapshot per pair. Keyed, so a new snapshot replaces
/ rather than accumulates - and never published directly (invariant 2).
/ From the plant, not from .qpipe.job.superbook, so this file does not have
/ to load after superbook.q (#731).
.qpipe.job.cross_arbitrage.books:`sym xkey .qetl.plant.published `superbook

.qpipe.job.cross_arbitrage.cross_arbitrage:.qetl.plant.published `cross_arbitrage

/ The pairs the last publish reported active. A pair that loses its route,
/ or its own book, is not evaluated at all, so without this nothing ever
/ said its opportunity ended and a last-value consumer kept it (#2325).
.qpipe.job.cross_arbitrage.active:`symbol$()

/ The pairs the last evaluation could not evaluate, so each is warned about once, not every tick.
.qpipe.job.cross_arbitrage.refused:`symbol$()

/ (the notional as last read; the size it gave): what size_now compares and falls back to. Seeded with the shipped size, never with
/ `notional` itself, so a value edited into this file is cast and checked like one set over IPC.
.qpipe.job.cross_arbitrage.used:2#1000000f

/ The size this batch is judged at: the notional as a float, whatever number it was set to. An operator sets it over IPC with no
/ setter to check it (docs/guides/config-audit.md), and a long 5000000 threw 'type on every batch from then on, leaving an active
/ pair's last row standing. A value that is not one positive number is said once and the last usable size kept.
/ @return a float
/ @eg .qpipe.job.cross_arbitrage.size_now[]  ->  1000000f
.qpipe.job.cross_arbitrage.size_now:{[]
    as_set:.qpipe.job.cross_arbitrage.notional;
    last_used:.qpipe.job.cross_arbitrage.used;
    if[as_set~first last_used; :last last_used];
    ok:$[(type as_set) in -5 -6 -7 -8 -9h; (as_set>0) and ("f"$as_set)<0w; 0b];
    if[not ok;
        .qetl.log.ch.warn[`config;"the notional set is not a positive number - the last usable one is kept";`job`notional`used!(`cross_arbitrage;as_set;last last_used)]];
    size:$[ok; "f"$as_set; last last_used];
    `.qpipe.job.cross_arbitrage.used set (as_set;size);
    size}

/ The four vectors forwards.q's sweep functions want, out of a superbook row.
/ @param row one superbook snapshot
/ @return dict `bid_prices`bid_sizes`ask_prices`ask_sizes
/ @eg .qpipe.job.cross_arbitrage.leg_book[`bid_prices`bid_sizes`ask_prices`ask_sizes`sym!(enlist 1.1;enlist 1e6;enlist 1.2;enlist 1e6;`EURUSD)] -> `bid_prices`bid_sizes`ask_prices`ask_sizes!(enlist 1.1;enlist 1e6;enlist 1.2;enlist 1e6)
.qpipe.job.cross_arbitrage.leg_book:{[row]
    book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(row`bid_prices;row`bid_sizes;row`ask_prices;row`ask_sizes);
    / the levels' kinds travel with them, so every sweep of this book keeps additive and full apart
    $[`bid_kinds in key row; book,`bid_kinds`ask_kinds!(row`bid_kinds;row`ask_kinds); book]}

/ Pairs currently quotable on both sides. A one-sided book cannot price a
/ leg, and letting it into the graph would produce a route that then throws
/ deep inside a sweep rather than being skipped here.
/ @param state the keyed book state
/ @return the quotable pair symbols
/ @eg .qpipe.job.cross_arbitrage.quotable[`sym xkey 0#.qpipe.job.superbook.superbook] -> `symbol$()
.qpipe.job.cross_arbitrage.quotable:{[state]
    rows:0!state;
    / The empty case needs its own arm. `bid_prices` is an untyped empty
    / list on an empty table, so `0<count each bid_prices` is a 'type
    / rather than an empty boolean - which makes the whole job throw on the
    / first snapshot, before it has ever held a book.
    if[0=count rows; :`symbol$()];
    exec sym from rows where 0<count each bid_prices, 0<count each ask_prices}

/ The synthetic route for one pair: the shortest chain of OTHER quotable
/ pairs connecting its two currencies.
/ .
/ Excluding the pair itself is the whole trick - with it in the graph the
/ shortest path is always the pair, and the comparison would be a rate
/ against itself.
/ @param avail quotable pair symbols
/ @param sym the pair to find a synthetic route for
/ @return the route's legs in traversal order, empty when none exists
/ @eg .qpipe.job.cross_arbitrage.route_for[`EURUSD`USDJPY`EURJPY;`EURJPY] -> `EURUSD`USDJPY
.qpipe.job.cross_arbitrage.route_for:{[avail;sym]
    legs:.qf.px.ccy_pair_legs sym;
    @[{.qf.mkt.ccy_shortest_path[x;y;z]}[avail except sym;legs`base];legs`quote;`symbol$()]}

/ The oldest level time among the levels a sweep consumed, given the
/ levels_used indices .qf.mkt.sweep_price returned for it (into the ORIGINAL
/ ladder, after its level_ok filter). Nothing consumed is 0Wp, the identity
/ for `min`. Timing reads the pricing's own answer rather than re-deriving
/ which levels it took (#1181).
/ @param times the ladder's level times, best-first, aligned to the ladder swept
/ @param used indices into times of the consumed levels
/ @return the oldest consumed level time, 0Wp if none
/ @eg .qpipe.job.cross_arbitrage.used_time[`timestamp$1 2;enlist 1] -> 2000.01.01D00:00:00.000000002
/ @private
.qpipe.job.cross_arbitrage.used_time:{[times;used] $[count used; min times used; 0Wp]}

/ The oldest level time each leg of a chain sweep consumed, from the legs
/ .qf.mkt.cross_sweep_chain reports: each leg's own levels_used indexes the
/ time column of the ladder that leg read (an inverted leg reads the other
/ side's ladder).
/ @param books the route's superbook rows, in traversal order
/ @param inverts per-leg inversion flags from .qf.mkt.ccy_orient_chain
/ @param side `bid or `ask - the side of the synthetic being priced
/ @param size the notional, in leg 0's currency
/ @return one oldest-consumed time per leg
/ @private
.qpipe.job.cross_arbitrage.chain_times:{[books;inverts;side;size]
    r:.qf.mkt.cross_sweep_chain[.qpipe.job.cross_arbitrage.leg_book each books;side;size;inverts];
    leg_ladder_times:{[side;bk;iv] $[iv; $[side=`bid; bk`ask_times; bk`bid_times]; $[side=`ask; bk`ask_times; bk`bid_times]]}[side]'[books;inverts];
    .qpipe.job.cross_arbitrage.used_time'[leg_ladder_times;r[`legs]`levels_used]}

/ When each of a set of books was last quoted, and how far apart those
/ moments are. A leg is as old as the OLDEST level its sweep consumes, not
/ its top of book: a superbook ladder mixes sources, so a sweep that runs
/ past a fresh top level into a deeper one is priced partly off that older
/ quote (#1147). The direct pair is timed too, since every price compared
/ counts.
/ @param state the keyed book state
/ @param sym the direct pair
/ @param route the synthetic route's legs, in traversal order (empty: no legs)
/ @param size the notional, in the direct pair's base currency
/ @param route_sides sides of the synthetic that are priced, `bid`ask or one
/ @param direct_sides sides of the direct book that are priced
/ @return dict `as_of`skew - the OLDEST leg time, and oldest-to-newest
/ @eg .qpipe.job.cross_arbitrage.leg_times[`sym xkey 0#.qpipe.job.superbook.superbook;`EURJPY;`symbol$();1e6;`bid`ask;`bid`ask] -> `as_of`skew!(0Np;0Nn)
.qpipe.job.cross_arbitrage.leg_times:{[state;sym;route;size;route_sides;direct_sides]
    if[0=count route; :`as_of`skew!(0Np;0Nn)];
    inverts:(.qf.mkt.ccy_orient_chain route)`inverts;
    books:state ([] sym:route);
    rt:{[books;inverts;size;side] .qpipe.job.cross_arbitrage.chain_times[books;inverts;side;size]}[books;inverts;size] each (),route_sides;
    d:state sym;
    dt:{[d;size;side]
        swept:.qpipe.job.cross_arbitrage.sweep_side[d;side;size];
        .qpipe.job.cross_arbitrage.used_time[$[side=`bid; d`bid_times; d`ask_times];swept`levels_used]}[d;size] each (),direct_sides;
    ts:(min each flip rt),min dt;
    `as_of`skew!(min ts;(max ts)-min ts)}

/ Private: sweep one side of a pair's own book, by kind when the row carries kinds.
/ @param row the pair's superbook snapshot
/ @param side `bid or `ask
/ @param size the notional
/ @return sweep_price's dict
/ @private
.qpipe.job.cross_arbitrage.sweep_side:{[row;side;size]
    lvl:$[side=`bid; (row`bid_prices;row`bid_sizes); (row`ask_prices;row`ask_sizes)];
    kinds:$[side=`bid; `bid_kinds; `ask_kinds];
    .qf.mkt.sweep_levels[side;$[kinds in key row; lvl,enlist row kinds; lvl];size]}

/ Sweep one side of the direct book at the notional.
/ @param row the pair's own superbook snapshot
/ @param side `bid or `ask
/ @param size the notional
/ @return dict `price`fully_filled
/ @throws error if side isn't `bid or `ask
/ @eg (.qpipe.job.cross_arbitrage.direct_side[`bid_prices`bid_sizes`ask_prices`ask_sizes!(enlist 1.1;enlist 1e6;enlist 1.2;enlist 1e6);`bid;1e6])`price -> 1.1
.qpipe.job.cross_arbitrage.direct_side:{[row;side;size]
    if[not $[-11h=type side; side in `bid`ask; 0b];
        '"direct_side: side must be `bid or `ask, got ",.Q.s1 side];
    swept:.qpipe.job.cross_arbitrage.sweep_side[row;side;size];
    `price`fully_filled!(swept`avg_price;swept`fully_filled)}

/ Private: an inactive row with no route - a pair with nothing to compare.
/ @private
.qpipe.job.cross_arbitrage.cleared:{[sym;size;as_of] (sym;as_of;0b;`;`symbol$();0n;0n;size;0n;0n;0b;0Nn)}

/ Private: the status row of one direction, judged on the levels THAT direction consumes.
/ @param syn the synthetic's prices and fills, a row of .qf.mkt.cross_book_chain_at_sizes
/ @param direct the direct_side of the book this direction trades
/ @param dir `buy_direct (synthetic bid against direct ask) or `buy_synthetic (the reverse)
/ @return one cross_arbitrage status row
/ @private
.qpipe.job.cross_arbitrage.direction_row:{[state;sym;route;size;as_of;syn;direct;dir]
    buying:dir=`buy_direct;
    syn_px:syn $[buying;`bid;`ask];
    edge:$[buying; syn_px-direct`price; (direct`price)-syn_px];
    filled:(direct`fully_filled) and syn $[buying;`bid_fully_filled;`ask_fully_filled];
    times:.qpipe.job.cross_arbitrage.leg_times[state;sym;route;size;$[buying;`bid;`ask];$[buying;`ask;`bid]];
    / and an absolute bound: books held from before a superbook restart are never cleared by it, so a route whose
    / oldest book is older than superbook's max_age is no market now, however close its legs are to each other
    fresh:((times`skew)<=.qpipe.job.cross_arbitrage.max_skew) and (as_of-times`as_of)<=.qpipe.job.superbook.max_age;
    / the notional cannot be worked through every leg: no profit at this size to claim
    profit:$[filled; size*edge; 0n];
    / an edge the notional cannot be worked through is not an opportunity at this size (JOBS2-3)
    (sym;times`as_of;fresh and filled;dir;route;direct`price;syn_px;size;edge;profit;filled;times`skew)}

/ One pair's status row: the direct book against its synthetic route.
/ .
/ Two directions: either the synthetic bid is above the direct ask (buy the
/ pair, sell the route) or the direct bid is above the synthetic ask (the
/ reverse). A book crossed both ways still yields one row: the larger edge,
/ unless only the smaller one can be worked - a stale or thin quote on one
/ side must not hide a genuine opportunity on the other.
/ @param state the keyed book state
/ @param avail quotable pair symbols
/ @param sym the pair to evaluate
/ @param size the notional
/ @param as_of the evaluation timestamp
/ @return one cross_arbitrage status row
.qpipe.job.cross_arbitrage.opportunity:{[state;avail;sym;size;as_of]
    idle:.qpipe.job.cross_arbitrage.cleared[sym;size;as_of];
    route:.qpipe.job.cross_arbitrage.route_for[avail;sym];
    / one leg is not a synthetic: it is the pair's own inverse, a market the direct book already is (#3263)
    if[2>count route; :idle];
    / The direct book is timed with the route: it is one side of the
    / comparison, so a stale direct quote against fresh legs is the same
    / two-moments price as one stale leg. Timing the route alone published a
    / direct book seconds old as an active edge with skew 0 (#727).
    / Timed at the levels each sweep consumes, not the top of book (#1147).
    both:`bid`ask;
    times:.qpipe.job.cross_arbitrage.leg_times[state;sym;route;size;both;both];
    / `state ([] sym:route)`, not `state route`: a keyed table indexed by a
    / symbol VECTOR is a 'length, even though the same table indexed by one
    / symbol is the row you expect. Indexing by a table of keys is the form
    / that takes several, and it preserves the route's order - which matters,
    / because the legs are matched to syms by position.
    syn:first .qf.mkt.cross_book_chain_at_sizes[route;
        .qpipe.job.cross_arbitrage.leg_book each state ([] sym:route);enlist size;`bid`ask];
    / A route whose ends do not spell this pair is a routing bug, not an
    / opportunity - refuse rather than compare two different markets.
    if[not (syn`sym)~sym;
        '"cross_arbitrage: route ",(", " sv string route)," orients to ",
            (string syn`sym),", not ",string sym];
    direct_bid:.qpipe.job.cross_arbitrage.direct_side[state sym;`bid;size];
    direct_ask:.qpipe.job.cross_arbitrage.direct_side[state sym;`ask;size];
    buy_direct:(syn`bid)-direct_ask`price;
    buy_synthetic:(direct_bid`price)-syn`ask;
    if[not (buy_direct|buy_synthetic)>0f; :(sym;times`as_of;0b;`;route;0n;0n;size;0n;0n;0b;times`skew)];
    row_of:{[f;asked;bidden;dir] f[$[dir=`buy_direct;asked;bidden];dir]}[
        .qpipe.job.cross_arbitrage.direction_row[state;sym;route;size;as_of;syn];direct_ask;direct_bid];
    larger:row_of $[buy_direct>=buy_synthetic;`buy_direct;`buy_synthetic];
    if[(larger 2) or not (buy_direct&buy_synthetic)>0f; :larger];
    smaller:row_of $[buy_direct>=buy_synthetic;`buy_synthetic;`buy_direct];
    $[smaller 2; smaller; larger]}

/ Status for every pair that has both a direct book and a synthetic route.
/ @param state the keyed book state
/ @param size the notional
/ @param as_of the evaluation timestamp
/ @return the cross_arbitrage status table
.qpipe.job.cross_arbitrage.evaluate:{[state;size;as_of]
    avail:.qpipe.job.cross_arbitrage.quotable[state];
    result:0#.qpipe.job.cross_arbitrage.cross_arbitrage;
    i:0;
    / One pair that cannot be evaluated (a route that orients to another pair) is logged and
    / left out: it threw for the whole batch, every tick, and no pair was published (#3263).
    / A WARNING when a pair is first refused, DEBUG on every tick after.
    refused:`symbol$();
    while[i<count avail;
        r:.[.qpipe.job.cross_arbitrage.opportunity;(state;avail;avail i;size;as_of);{[e] e}];
        $[10h=type r;
            [refused,:avail i;
             $[(avail i) in .qpipe.job.cross_arbitrage.refused; .qetl.log.ch.dbg; .qetl.log.ch.warn][
                `transform;"pair left out of cross_arbitrage - it could not be evaluated";`job`sym`error!(`cross_arbitrage;avail i;r)]];
            result:result upsert r];
        i+:1];
    .qpipe.job.cross_arbitrage.refused:refused;
    / A pair with no route contributes an all-null row with no route, which
    / is noise on every snapshot rather than news - drop those, and keep the
    / cleared ones, which say an opportunity ENDED.
    select from result where 0<count each route}

/ Replace the snapshots this batch carries, then republish every status.
/ @param t incoming table name
/ @param x superbook rows
/ @return nothing
/ @eg .qpipe.job.cross_arbitrage.on_batch[`unrelated;()]
.qpipe.job.cross_arbitrage.on_batch:{[t;x]
    if[not t=`superbook; :()];
    if[0=count x; :()];
    / `![...;enlist `time]`, not `` `time _ batch ``: `_` drops a key from a
    / DICT, and on a table it is a 'type - which TorQ traps into the error
    / log, so the process stays up and drops every batch (shown only as
    / `failing` in uqs status's Batches column, #832). Guarded on presence because the same job
    / runs under run_stream.q, where the plant has not stamped a `time`.
    rows:$[`time in cols x; ![x;();0b;enlist `time]; x];  / not a query: drops a column from a batch in hand
    `.qpipe.job.cross_arbitrage.books upsert `sym xkey rows;
    now:.z.p;
    size:.qpipe.job.cross_arbitrage.size_now[];
    rows:.qpipe.job.cross_arbitrage.evaluate[.qpipe.job.cross_arbitrage.books;size;now];
    / an active pair that can no longer be evaluated is reported cleared,
    / or its last row would say it is still there to trade (#2325)
    gone:.qpipe.job.cross_arbitrage.active except exec sym from rows;
    rows:upsert/[rows;.qpipe.job.cross_arbitrage.cleared[;size;now] each gone];
    if[count rows; .qpipe.job.cross_arbitrage.publish[`cross_arbitrage;rows]];
    `.qpipe.job.cross_arbitrage.active set exec sym from rows where active;
    }

\d .

/ The two numbers that change what this job reports, declared so a change
/ to either is recorded rather than inferred later from a shift in the
/ output (#295). `books` is deliberately absent: it is state, and large.
.qetl.cfg.audit.watch[`cross_arbitrage;
    `.qpipe.job.cross_arbitrage.notional`.qpipe.job.cross_arbitrage.max_skew];

.qetl.job.stream.define[`cross_arbitrage;`procname`subscribe_to`outputs`on_batch`note`state`ephemeral!(
    `crossarb1;
    enlist `superbook;
    `cross_arbitrage`config_change;
    .qpipe.job.cross_arbitrage.on_batch;
    "the direct book against a synthetic route through other pairs (EURJPY against EURUSD x USDJPY), where arbitrage1 compares two sources on the SAME pair. Reads superbook like arbitrage1, so it is the second consumer of the marketdata1 chain rather than a fifth link - see there. startwithall:0 for that chain's reason (#285), and note that the chain plus this one is four more plant connections than the default start holds: start `--profile arbitrage`, which is that set, rather than adding them to a running default";
    `books`active`refused`used;
    "each source's next book replaces the one held, so a restart is current again within one feed cycle; until then that pair's opportunities are not reported, and one active before the restart that cannot be evaluated after it is not reported cleared")];
