/ markout_routes.q - the markout core's routes: pricing an instrument from SEVERAL chains (#3052).
/ .
/ Its own namespace (.qpipe.transform.markout_routes), not markout_core's: a process's load plan resolves a
/ namespace to the one file that defines it, so functions added to markout_core's namespace from here would
/ never be loaded by a process that selects only its jobs (#3052). markout_core.q says what a domain's
/ resolution may carry (resolve_at, and routes, route_invert, route_unit); this file is the machinery that
/ reads it:
/ .
/   resolution_rows   the domain's resolution of each execution - by (sym; venue) where the domain has resolve_at
/   needed_quotes     the quote currencies whose rate an execution needs: its own, and each route's unit
/   chain_sides       the bid and ask products of a chain of legs (chain_mid is half their sum)
/   single_refs       the references of a domain with no routes: one chain, as the core always priced
/   route_sides       one route's sides at an instant, converted to the instrument's own quote currency
/   route_refs        every route's sides combined: the best bid and best ask across the routes that have one
/ .
/ Everything here is called by markout_core.q at run time, never at load, so the load order of the two files
/ does not matter.

\d .

/ Private: the domain's resolution of each EXECUTION, one row per execution, in order: the domain's resolve_at over each
/ distinct (sym; venue) when it has one, else resolve over each distinct sym. An input with no venue column (a
/ readiness callback handed bare syms) is resolved with a null venue.
/ @private
.qpipe.transform.markout_routes.resolution_rows:{[domain;spec;exe]
    / an HDB's sym is enumerated, and `symbol$ of an enumeration is a 'type: .qetl.mapped.plain decodes it first; the `symbol$ makes a
    / general list of symbols (an empty one among them) a symbol vector
    syms:`symbol$.qetl.mapped.plain exe`sym;
    if[0=count syms; :.qpipe.transform.markout_core.resolution[domain;spec;syms]];
    if[not `resolve_at in key domain;
        u:distinct syms;
        :.qpipe.transform.markout_core.resolution[domain;spec;u] u?syms];
    venues:$[`venue in cols exe; `symbol$.qetl.mapped.plain exe`venue; (count syms)#`];
    / one key per (sym; venue), a symbol, so the pairs are found with a plain find
    k:`$(string syms),'"|",'string venues;
    i:(k?distinct k);
    r:domain[`resolve_at][spec;syms i;venues i];
    if[not (98h=type r) and all `sym`ok`quote_ccy`legs`invert in cols r; '"markout_core: resolve_at must return a table sym, ok, quote_ccy, legs, invert"];
    if[not (r`sym)~syms i; '"markout_core: resolve_at must return one row per (sym; venue) pair, in order"];
    r:update usable:ok and (not null quote_ccy) and 0<count each legs from r;
    r (distinct k)?k}

/ Private: the quote currencies whose rate a resolved execution needs: its own and, where it carries routes, each
/ route's unit.
/ @private
.qpipe.transform.markout_routes.needed_quotes:{[r]
    own:enlist each r`quote_ccy;
    $[`route_unit in cols r; {x except `} each distinct each own,'r`route_unit; own]}

/ The two sides of a chain of oriented legs, before the mid: the product of the bids and the product of the asks
/ (cbid and cask where a leg has them, as chain_mid). chain_mid is half their sum.
/ @param books a list of tables bid, ask and optionally cbid, cask, one per leg
/ @return table bid, ask: the chain's sides, a float per row; null where any leg has no book
/ @eg .qpipe.transform.markout_routes.chain_sides[enlist ([] bid:1.1 1.2; ask:1.3 1.4)]  ->  ([] bid:1.1 1.2; ask:1.3 1.4)
.qpipe.transform.markout_routes.chain_sides:{[books]
    bids:{$[`cbid in cols x; x`cbid; x`bid]} each books;
    asks:{$[`cask in cols x; x`cask; x`ask]} each books;
    ([] bid:prd bids; ask:prd asks)}

/ Private: the k-th leg of each row and whether it is inverted, for every k up to the longest chain; null and unflipped
/ past a shorter chain's end. One vectorized pick per k over the flattened chains, not a lambda per row (#3102).
/ @private
.qpipe.transform.markout_routes.chain_legs:{[fr]
    depth:max count each fr`legs;
    pick:{[fr;col;fill;k]
        c:count each fr col;
        flat:raze fr col;
        ok:k<c;
        $[any ok; ?[ok;flat (sums[c]-c)+k;fill]; (count c)#fill]}[fr];
    `legs`invs!(pick[`legs;`;] each til depth;pick[`invs;0b;] each til depth)}

/ Private: one table's rows at an index, for each table of a list of leg books.
/ @private
.qpipe.transform.markout_routes.expand:{[ex;x]
    $[99h=type x; (key x)!.qpipe.transform.markout_routes.expand[ex;] each value x; 98h=type x; x ex; 0h=type x; .qpipe.transform.markout_routes.expand[ex;] each x; x ex]}

/ Private: the t0 references of a frame, priced ONCE PER EXECUTION and expanded to every horizon row. t0 is the same
/ for all of an execution's horizons (the frame is execution-major, m rows each), so the variant SELECT, the route rates
/ and the leg orientation run over n rows, not n*m (#3102).
/ @return dict i (the first row of each execution), ex (each frame row's execution), ref0, any0, bk0 at frame length
/ @private
.qpipe.transform.markout_routes.t0_refs:{[domain;spec;tob;fr;lg;n;ma;vr]
    m:(count fr) div n;
    i:m*til n;
    ex:(til count fr) div m;
    f0:fr i;
    pr:.qpipe.transform.markout_core.pricer[vr;tob;ma;f0`sym;f0`t0];
    r:$[`routes in cols f0;
        .qpipe.transform.markout_routes.route_refs[domain;spec;tob;f0;pr;f0`t0];
        .qpipe.transform.markout_routes.single_t0[f0;(lg`legs)@\:i;(lg`invs)@\:i;pr]];
    `i`ex`ref0`any0`bk0!(i;ex;((r`same)`mid) ex;((r`any)`mid) ex;.qpipe.transform.markout_routes.expand[ex;r`books])}

/ Private: one chain's sides at t0 in route_refs' shape: same and any (each a table with mid) and the leg books.
/ @private
.qpipe.transform.markout_routes.single_t0:{[f0;legs;invs;pr]
    b:.qpipe.transform.markout_core.leg_books[pr;`legs`invs!(legs;invs);f0`t0;f0`clock];
    `same`any`books!(([] mid:.qpipe.transform.markout_core.chain_mid[b`same]);([] mid:.qpipe.transform.markout_core.chain_mid[b`any]);b`same)}

/ Private: the references of a route-less domain: the one chain of the legs, at t1 (priced here) and t0 (r0, priced once
/ per execution by t0_refs).
/ @private
.qpipe.transform.markout_routes.single_refs:{[fr;lg;pr1;r0]
    b1:.qpipe.transform.markout_core.leg_books[pr1;lg;fr`t1;fr`clock];
    `ref0`ref1`any0`any1`bk0`bk1!(r0`ref0;.qpipe.transform.markout_core.chain_mid[b1`same];
        r0`any0;.qpipe.transform.markout_core.chain_mid[b1`any];r0`bk0;b1`same)}

/ Private: one route's two sides at an instant, `same` and `any`, in the instrument's own quote currency: the chain of
/ the route's legs, times the conversion of the route's unit to that quote currency (rate of the unit over rate of the
/ quote currency, the spec's own, at this instant). A row without this route, or whose conversion has no rate, is null.
/ @private
.qpipe.transform.markout_routes.route_sides:{[domain;spec;tob;fr;pr;times;rf;j]
    has:j<count each fr`routes;
    pickj:{[j;fill;x] $[j<count x; x j; fill]};
    sub:([] legs:pickj[j;`symbol$()] each fr`routes; invs:pickj[j;`boolean$()] each fr`route_invert);
    unit:pickj[j;`] each fr`route_unit;
    none:([] bid:count[fr]#0n; ask:count[fr]#0n);
    if[0=max count each sub`legs; :`same`any`books!(none;none;())];
    lg:.qpipe.transform.markout_routes.chain_legs[sub];
    bk:.qpipe.transform.markout_core.leg_books[pr;lg;times;fr`clock];
    need:has and (not null unit) and not unit=fr`quote_ccy;
    ru:(.qpipe.transform.markout_core.rates_at[domain;spec;tob;?[need;unit;spec`report_ccy];fr`clock;times])`rate;
    fac:?[need;ru%rf;1f];
    side:{[has;fac;b] ([] bid:?[has;fac*b`bid;0n]; ask:?[has;fac*b`ask;0n])}[has;fac];
    `same`any`books!(side .qpipe.transform.markout_routes.chain_sides[bk`same];side .qpipe.transform.markout_routes.chain_sides[bk`any];bk`same)}

/ Private: the references of a domain with routes, at t0 or at t1: each route priced in the instrument's own quote
/ currency (route_sides), then the best bid and the best ask across the routes that have one, and their mid. A route with no
/ book does not set the price, as a venue gone quiet does not; where no route has a side that side, and the mid, is null.
/ @private
.qpipe.transform.markout_routes.route_refs:{[domain;spec;tob;fr;pr;times]
    rf:(.qpipe.transform.markout_core.rates_at[domain;spec;tob;fr`quote_ccy;fr`clock;times])`rate;
    per:.qpipe.transform.markout_routes.route_sides[domain;spec;tob;fr;pr;times;rf] each til max count each fr`routes;
    best:{[per;k]
        t:{[k;p] p k}[k] each per;
        bid:max {x`bid} each t;
        ask:min 0w^{x`ask} each t;
        ask:?[ask=0w;0n;ask];
        ([] bid:bid; ask:ask; mid:?[(null bid) or null ask;0n;0.5*(bid+ask)])}[per];
    `same`any`books!(best`same;best`any;(first per)`books)}

/ Private: the references of a routed domain, in single_refs' shape: t1 priced here across the routes, t0 as t0_refs did.
/ @private
.qpipe.transform.markout_routes.routed_refs:{[domain;spec;tob;fr;pr1;r0]
    r1:.qpipe.transform.markout_routes.route_refs[domain;spec;tob;fr;pr1;fr`t1];
    `ref0`ref1`any0`any1`bk0`bk1!(r0`ref0;(r1`same)`mid;r0`any0;(r1`any)`mid;r0`bk0;r1`books)}

\d .
