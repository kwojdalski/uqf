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
/ THE REFERENCE IS A FUNCTION OF THE MARKET, NOT OF WHICH ROUTES SPOKE (#3144). Two rules keep a route going quiet,
/ or a conversion rate going missing, from reading as a market move:
/   - a route that quotes but whose unit cannot be converted (no rate for its unit, or for the instrument's quote
/     currency) is not dropped: the reference at that instant is null, so the row is `unavailable, never re-priced
/     from the other routes;
/   - the reference at the horizon is taken over the routes that set it at the execution, and only those: one of
/     them with no book (or no conversion) at the horizon leaves the horizon reference null, and a route that only
/     starts quoting after the execution does not join it. Where no route priced the execution there is no set to
/     keep, and the horizon is priced over the routes that have a book then.
/ Best bid and best ask are still taken independently across the routes, so the synthetic book can be crossed and its
/ mid is used as it is.
/ .
/ .
/ A CROSSED REFERENCE IS FLAGGED, NOT REFUSED (#3476). `crossed` says whether a side pair is crossed (bid above ask), and the refs
/ carry crossed0 and crossed1: whether the reference that priced each instant was. A domain that names a flag column
/ (markout_core.q, flag_crossed) gets one boolean per row, set when either instant's reference is crossed - the row stays
/ priced, the flag is the caveat. A single chain is held to the same test as the routed book: one crossed venue book
/ crosses it just as the independent best bid and best ask across routes can.
/ .
/ THE t0 REFERENCE IS THE BOOK STRICTLY BEFORE THE FILL (#3477): t0_refs reads at source_time less one nanosecond, so a book
/ stamped at the fill's own instant - often the fill's own impact - never sets it. Horizons are read at t0+h as before.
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
    / one key per (sym; venue): the pair itself, a table row, never a joined string a "|" in a name could collide (#3143)
    k:([] s:syms; v:venues);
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

/ The books a fill can be priced from ALTERNATIVELY, for a live job's readiness (#3572): where the domain resolves several
/ routes for it (a crypto quote group), one list per route - its legs and the conversion legs of its unit - and the fill is
/ ready once any one list is covered. A fill with a single route, or none usable, has no alternatives: its legs are all required.
/ @param domain the domain dictionary
/ @param spec the spec
/ @param pending the executions
/ @return per execution, a list of symbol lists (empty when it has no alternatives)
/ @eg .qpipe.transform.markout_routes.alternatives_of[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;([] sym:enlist `USDJPY)]  ->  enlist ()
.qpipe.transform.markout_routes.alternatives_of:{[domain;spec;pending]
    spec:.qpipe.transform.markout_core.validate[domain;spec];
    r:.qpipe.transform.markout_routes.resolution_rows[domain;spec;pending];
    if[not `routes in cols r; :(count r)#enlist ()];
    rt:spec`rates;
    conv:{[rt;rep;u] $[null u; `symbol$(); 1_ .qpipe.transform.markout_core.market_rate[rt;rep;u]]}[rt;spec`report_ccy];
    {[conv;usable;routes;units] $[usable and 1<count routes; {[conv;l;u] distinct l,conv u}[conv]'[routes;units]; ()]}[conv]'[r`usable;r`routes;r`route_unit]}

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

/ Whether a pair of sides is crossed: a bid above its ask. Null sides (a book that is missing or a voided instant) are
/ not crossed - there is no book to be crossed.
/ @param bid best bids, a float per row
/ @param ask best asks, a float per row
/ @return a boolean per row
/ @eg .qpipe.transform.markout_routes.crossed[1.2 1.0 0n 1.0;1.1 1.0 1.0 0n]  ->  1000b
.qpipe.transform.markout_routes.crossed:{[bid;ask]
    (not null bid) and (not null ask) and bid>ask}

/ How far before the fill t0 reads: one nanosecond, so the as-of lands on the book strictly before source_time (#3477).
.qpipe.transform.markout_routes.t0_lag:0D00:00:00.000000001

/ The offsets from an execution at which the core asks the market a question, beyond the execution's own instant (which
/ rates read): t0's reference one nanosecond before it (#3477), then every horizon. What a twin's source hands
/ .qetl.mapped.probes as its horizons, so it reads the book the core reads and no other - live and backfill price one set.
/ @param spec dict with a `horizons` key
/ @return a timespan list: the t0 lag, negated, then the horizons, then the volatility grid's offsets when the spec sets vol_lookback
/ @throws error when the spec has no horizons or the grid is refused by require_horizons
/ @eg .qpipe.transform.markout_routes.probe_offsets[enlist[`horizons]!enlist enlist 0D00:00:10]  ->  -0D00:00:00.000000001 0D00:00:10
.qpipe.transform.markout_routes.probe_offsets:{[spec]
    (neg .qpipe.transform.markout_routes.t0_lag),(.qpipe.transform.markout_core.horizons_of spec),.qpipe.transform.markout_measures.vol_offsets spec}

/ Private: the domain's flag column, appended after the core's and the attribute's columns when the domain names one
/ (flag_crossed): a boolean per row, the value of its (execution, horizon) frame row. A domain without it is unchanged.
/ @private
.qpipe.transform.markout_routes.flagged:{[domain;out;ri;crossed]
    if[not `flag_crossed in key domain; :out];
    nm:domain`flag_crossed;
    / dictionaries joined, not `,'` of two tables: that is () on PeachQ when empty
    flip (flip out),enlist[nm]!enlist $[count out; `boolean$crossed ri; `boolean$()]}

/ Private: the t0 references of a frame, priced ONCE PER EXECUTION and expanded to every horizon row. t0 is the same
/ for all of an execution's horizons (the frame is execution-major, m rows each), so the variant SELECT, the route rates
/ and the leg orientation run over n rows, not n*m (#3102).
/ @return dict i (the first row of each execution), ex (each frame row's execution), ref0, any0, bk0, crossed0, bid0 and ask0 (the sides of the reference at t0) at frame length
/ @private
.qpipe.transform.markout_routes.t0_refs:{[domain;spec;tob;fr;lg;n;ma;vr]
    m:(count fr) div n;
    i:m*til n;
    ex:(til count fr) div m;
    f0:fr i;
    / strictly before the fill: every book the reference reads - a route's, and the rate converting it - is as-of 1ns earlier
    tb:f0[`t0]-.qpipe.transform.markout_routes.t0_lag;
    / a policy's rule is selected at the fill's own instant - it is the rule in force when the fill happened - and applied to the books before it
    pr:.qpipe.transform.markout_core.pricer[vr;tob;ma;f0`sym;f0`t0];
    r:$[`routes in cols f0;
        .qpipe.transform.markout_routes.route_refs[domain;spec;tob;f0;pr;tb;::];
        .qpipe.transform.markout_routes.single_t0[f0;(lg`legs)@\:i;(lg`invs)@\:i;pr;tb]];
    out:`i`ex`ref0`any0`bk0`crossed0`bid0`ask0!(i;ex;((r`same)`mid) ex;((r`any)`mid) ex;.qpipe.transform.markout_routes.expand[ex;r`books];
        (.qpipe.transform.markout_routes.crossed[(r`same)`bid;(r`same)`ask]) ex;((r`same)`bid) ex;((r`same)`ask) ex);
    / a routed frame also carries which routes set each t0 reference, so the horizon is priced over the same ones
    $[`used in key r; out,enlist[`used0]!enlist .qpipe.transform.markout_routes.expand[ex;r`used]; out]}

/ Private: one chain's sides at t0 in route_refs' shape: same and any (each a table with mid) and the leg books.
/ @private
.qpipe.transform.markout_routes.single_t0:{[f0;legs;invs;pr;tb]
    b:.qpipe.transform.markout_core.leg_books[pr;`legs`invs!(legs;invs);tb;f0`clock];
    s:.qpipe.transform.markout_routes.chain_sides[b`same];
    `same`any`books!(([] bid:s`bid; ask:s`ask; mid:.qpipe.transform.markout_core.chain_mid[b`same]);([] mid:.qpipe.transform.markout_core.chain_mid[b`any]);b`same)}

/ Private: the references of a route-less domain: the one chain of the legs, at t1 (priced here) and t0 (r0, priced once
/ per execution by t0_refs).
/ @private
.qpipe.transform.markout_routes.single_refs:{[fr;lg;pr1;r0]
    b1:.qpipe.transform.markout_core.leg_books[pr1;lg;fr`t1;fr`clock];
    s1:.qpipe.transform.markout_routes.chain_sides[b1`same];
    `ref0`ref1`any0`any1`bk0`bk1`crossed0`crossed1`bid0`ask0!(r0`ref0;.qpipe.transform.markout_core.chain_mid[b1`same];
        r0`any0;.qpipe.transform.markout_core.chain_mid[b1`any];r0`bk0;b1`same;r0`crossed0;.qpipe.transform.markout_routes.crossed[s1`bid;s1`ask];r0`bid0;r0`ask0)}

/ Private: one route's two sides at an instant, `same` and `any`, in the instrument's own quote currency: the chain of
/ the route's legs, times the conversion of the route's unit to that quote currency (rate of the unit over rate of the
/ quote currency, the spec's own, at this instant; `any` converts at rates on any clock, so a conversion book on another
/ clock is told from none). A row without this route, or whose conversion has no rate, is null; `broken` marks a row
/ whose route quotes but cannot be converted, per mode.
/ @private
.qpipe.transform.markout_routes.route_sides:{[domain;spec;tob;fr;pr;times;rfs;j]
    has:j<count each fr`routes;
    pickj:{[j;fill;x] $[j<count x; x j; fill]};
    sub:([] legs:pickj[j;`symbol$()] each fr`routes; invs:pickj[j;`boolean$()] each fr`route_invert);
    unit:pickj[j;`] each fr`route_unit;
    none:([] bid:count[fr]#0n; ask:count[fr]#0n);
    if[0=max count each sub`legs; :`same`any`books`broken!(none;none;();`same`any!2#enlist count[fr]#0b)];
    lg:.qpipe.transform.markout_routes.chain_legs[sub];
    bk:.qpipe.transform.markout_core.leg_books[pr;lg;times;fr`clock];
    need:has and (not null unit) and not unit=fr`quote_ccy;
    uq:?[need;unit;spec`report_ccy];
    ru:{[domain;spec;tob;fr;times;uq;same] (.qpipe.transform.markout_rates.rates_on[domain;spec;tob;uq;fr`clock;times;same])`rate}[domain;spec;tob;fr;times;uq];
    fs:?[need;ru[.qpipe.transform.markout_core.rate_same_clock]%rfs`same;1f];
    fa:?[need;ru[0b]%rfs`any;1f];
    side:{[has;fac;b] ([] bid:?[has;fac*b`bid;0n]; ask:?[has;fac*b`ask;0n])}[has];
    cs:.qpipe.transform.markout_routes.chain_sides[bk`same];
    ca:.qpipe.transform.markout_routes.chain_sides[bk`any];
    broken:{[has;fac;c] has & (not null c`bid) & (not null c`ask) & null fac}[has];
    `same`any`books`broken!(side[fs;cs];side[fa;ca];bk`same;`same`any!(broken[fs;cs];broken[fa;ca]))}

/ Private: the references of a domain with routes, at t0 or at t1: each route priced in the instrument's own quote
/ currency (route_sides), then the best bid and the best ask across the contributing routes, and their mid. At t0 (held0
/ is ::) the routes that have a book contribute - a route with no book does not set the price. At t1, held0 is t0's
/ `used`: exactly those routes contribute, and one of them with no priced book voids the instant (#3144); a row no
/ route priced at t0 is priced over the routes that have a book at t1, as at t0. At either, a
/ route that quotes but cannot be converted voids the instant. Best bid and best ask are taken independently, so the
/ synthetic book may be crossed; its mid is still the reference.
/ @return dict same, any (tables bid, ask, mid), books (the first route's leg books) and used (per mode, a boolean
/ vector per route: the routes that set the reference)
/ @private
.qpipe.transform.markout_routes.route_refs:{[domain;spec;tob;fr;pr;times;held0]
    rfs:`same`any!{[domain;spec;tob;fr;times;same]
        (.qpipe.transform.markout_rates.rates_on[domain;spec;tob;fr`quote_ccy;fr`clock;times;same])`rate}[domain;spec;tob;fr;times] each (.qpipe.transform.markout_core.rate_same_clock;0b);
    per:.qpipe.transform.markout_routes.route_sides[domain;spec;tob;fr;pr;times;rfs] each til max count each fr`routes;
    best:{[per;held0;k]
        t:{[k;p] p k}[k] each per;
        priced:{(not null x`bid) & not null x`ask} each t;
        broken:{[k;p] (p`broken) k}[k] each per;
        / a row no route priced at t0 has no set to keep: its horizon is priced over the routes that have a book then
        kept:$[held0~(::); count[first priced]#0b; any held0 k];
        void:(any broken) or $[held0~(::); kept; kept & any (held0 k) & not priced];
        on:$[held0~(::); priced; {[kept;h;p] ?[kept;h;p]}[kept]'[held0 k;priced]];
        bid:max ?'[on;{x`bid} each t;0n];
        ask:min 0w^?'[on;{x`ask} each t;0n];
        ask:?[ask=0w;0n;ask];
        void:void or (null bid) or null ask;
        `book`on!(([] bid:?[void;0n;bid]; ask:?[void;0n;ask]; mid:?[void;0n;0.5*(bid+ask)]);on)}[per;held0];
    sm:best`same; an:best`any;
    `same`any`books`used!(sm`book;an`book;(first per)`books;`same`any!(sm`on;an`on))}

/ Private: the references of a routed domain, in single_refs' shape: t1 priced here across the routes, t0 as t0_refs did.
/ @private
.qpipe.transform.markout_routes.routed_refs:{[domain;spec;tob;fr;pr1;r0]
    r1:.qpipe.transform.markout_routes.route_refs[domain;spec;tob;fr;pr1;fr`t1;r0`used0];
    `ref0`ref1`any0`any1`bk0`bk1`crossed0`crossed1`bid0`ask0!(r0`ref0;(r1`same)`mid;r0`any0;(r1`any)`mid;r0`bk0;r1`books;
        r0`crossed0;.qpipe.transform.markout_routes.crossed[(r1`same)`bid;(r1`same)`ask];r0`bid0;r0`ask0)}

/ How long after the last instant a leg is needed at a window is still recent enough for a stale leg to be a recorder
/ that has not caught up rather than a pair that stopped quoting (#3570). Past it, a leg with no current book is a
/ legitimate `unavailable row, as it always was.
.qpipe.transform.markout_routes.recent_grace:0D04:00:00

/ The instrument and conversion legs a RECENT window may be waiting on (#3570): a leg with no book within max_age of
/ the last instant an execution needs it, while that instant is within recent_grace of now. A lagging recorder looks
/ the same as a quiet pair from the books alone, so a stale leg is held only while the window is recent: the next run
/ finds the books landed, or, once the grace is past, scores the leg `unavailable and covers it. Judged per leg, not
/ against the market's newest book, so one quiet pair holds back only its own window and only for the grace.
/ @param domain the domain dictionary
/ @param spec the spec
/ @param exe the window's scoreable executions
/ @param md the window's market_data (the matched books), at least sym and source_time
/ @return a list of strings, one per lagging leg; () when every leg is current or the window is old
/ @eg .qpipe.transform.markout_routes.lagging[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;0#.qpipe.transform.markout_core.executions_in;0#.qpipe.transform.markout_core.market_data_in]  ->  ()
.qpipe.transform.markout_routes.lagging:{[domain;spec;exe;md]
    spec:.qpipe.transform.markout_core.validate[domain;spec];
    ma:spec`max_age;
    if[(ma=0Wn) or (0=count exe) or not `source_time in cols md; :()];
    / the instant each execution's furthest horizon is read at, held back to the domain's cap (an equity session's close, #3573)
    due:(exe`source_time)+.qpipe.transform.markout_core.reach spec;
    if[`cap in key domain; due:due&domain[`cap][spec;update t0:source_time from exe]];
    per:ungroup ([] sym:.qpipe.transform.markout_core.legs_of[domain;spec;exe]; due:due);
    need:exec max due by sym from per;
    have:exec max source_time by sym from md;
    stale:where (.z.p<(need[key need])+.qpipe.transform.markout_routes.recent_grace) and not (have key need)>=(need[key need])-ma;
    {[s] "market_data holds no book of ",string[s]," within the max_age of the last instant a recent execution needs it - its recorder may lag, so the window is held for the next run"} each (key need) stale}

\d .
