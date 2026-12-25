/ refprice.q - reference prices from market data alone, by time regime (.qetl.refprice, #3009).
/ .
/ A markout computes its reference on the fly and throws it away. A REFERENCE PRICE is the same question asked for its own sake:
/ where did the market stand on this instrument, at each instant it is worth asking, under a rule that may change with the
/ clock - and the answer is kept, in its own table (`reference_price`), independent of any markout.
/ .
/ A DEFINITION names an instrument, a time zone and a RULE TABLE. Each instant falls under exactly one rule; the rule says how
/ the price is computed and when it is produced:
/ .
/   rule_id    a symbol unique in the definition. Required when there are two rules or more: it labels every row and is part of
/              the config_id, so a default by position would change both when the rules were merely reordered. A definition of
/              one rule may leave it out (r1)
/   days       `all, `weekdays, or a list of days (`mon ... `sun)
/   from, to   half-open time of day [from, to) IN THE DEFINITION'S ZONE; 24:00 is the end of the day
/   venues     `all, or the sources whose books may set the price - no other source can
/   method     a registered reference variant (reference_variant.q): the price AT the instant - or a window method
/              (twap_mid, median_mid, ewma_mid; mapped_windows.q): the price over the trailing window [t-window, t]
/   window     0D for a variant; above zero for a window method. Trailing only: a window never extends past its instant
/   every      0D: every book change on the rule's venues (events) - and a change on a FALLBACK venue only where the rule's own
/              venues give no price at it, so a fallback that ticks while the venues set the price adds no row. A duration: a
/              grid of that interval, aligned to the clock - multiples of the interval from the start of each local day in the zone
/              (a DST day runs from its start to the next one's; a day starts at the first instant whose local date is that date,
/              which is after 00:00 where the clocks spring forward at midnight)
/   throttle   optional, 0D by default. Above zero (with every 0D): events thinned to the LAST one in each interval of the
/              same aligned grid - on change, at most one row per interval
/   stale      optional, 0D00:00:10 by default: how old a venue's latest book may be at the instant
/   fallback   optional: venues a rule falls back to - and ONLY them - when its own give no price. None by default
/   combine    optional, `median by default: how a window method's per-venue prices are folded (any registered combine)
/   params     optional: a dictionary - a variant's parameters, or `halflife (a timespan, default window%2) for ewma_mid
/ .
/ THE SPEC. `sym`rules, `tz (a zone of the loaded zone table, default `UTC) and `clock (default `venue):
/ .
/ THE CLOCK. market_data's source_time is the venue's own stamp (clock `venue) or this stack's receipt time (`receipt) - a feed
/ with no exchange stamp has only the second. A definition reads books on ONE clock, its `clock: its events, its windows and its
/ variants alike, and the clock is part of its config_id. Books of the instrument that are all on another clock are refused, by
/ name, rather than priced as null at every instant.
/ .
/   .qetl.refprice.define[`btc_ref;`sym`tz`rules!(`BTC-USDT;`UTC;([]
/       days:(`sat`sun;`weekdays); from:(00:00;00:00); to:(24:00;24:00); venues:(enlist `binance_spot;`all);
/       method:(`twap_mid;`median_top); window:(0D00:00:01;0D); every:(0D00:00:01;0D)))]
/ .
/ COVERAGE IS PROVED AT DECLARATION by the reference policy engine (reference_policy.q, #2996), not rebuilt: the rule table is
/ registered as a policy named refprice.<definition>, which refuses a gap or an overlap by name. Matching an instant to its
/ rule is that engine's too, on the instant's wall clock in the definition's zone.
/ .
/ A WINDOW ACROSS A REGIME CHANGE is priced wholly by the rule of its END instant: its venues and its method. Every instant is
/ priced by one rule, found from the instant alone, so the window is never split between two methods.
/ .
/ MISSING DATA is null, never another venue's price: a rule's venue with no book within its staleness gives null, unless the rule
/ declares a fallback - and then it is the fallback's, and only the fallback's.
/ .
/ THE PRICE AT AN INSTANT is a variant evaluated by .qetl.variant (variant_run.q) under the rule's effective definition,
/ registered as the variant refprice.<definition>.<rule>. THE PRICE OVER A WINDOW is mapped_windows.q's, per (instant; venue),
/ then folded across venues by a registered combine, as variants fold - the combine is applied to the venues' bids and asks, and
/ again to their mids, so a median of mids is a median of mids.
/ .
/ OUTPUT. source_time (the instant), sym, definition, bid, ask, mid, rule (the rule that produced the row) and config_id: the
/ definition's content-addressed version (the snapshot id of its rules, its clock and what they price with), so a changed rule set
/ never shares an id with the old one. History under a new definition is recomputed by a backfill.
/ .
/ THE READER. The core asks the market three things - the book changes in a range, the window prices at instants, the variants at
/ instants - through a READER, a dictionary of three functions. `memory` reads a bounded buffer of books (the live job, and tests);
/ `hdb` reads memory-mapped partitions where they are mapped (the backfill), through the primitives of mapped_books.q and
/ mapped_windows.q. The core is the same for both, so the two produce the same rows from the same books - and the live job keeps
/ as much of the past as the rules read (reach: window, staleness, throttle and the variants' offsets), so it produces them too.

\d .

/ The window methods a rule may name.
.qetl.refprice.window_methods:`twap_mid`median_mid`ewma_mid

/ The columns a rule table must have, and may have.
.qetl.refprice.required:`days`from`to`venues`method`window`every
.qetl.refprice.optional:`rule_id`throttle`stale`fallback`combine`params

/ How old a venue's latest book may be when a rule says nothing, and the combine a window method folds venues with.
.qetl.refprice.stale_default:0D00:00:10
.qetl.refprice.combine_default:`median

/ The clock a definition reads books on when its spec names none: the venue's own.
.qetl.refprice.clock_default:`venue

/ How many window rows a read of a mapped partition holds at a time.
.qetl.refprice.cap:1000000

/ How many days either side of an instant's date its books may be stored under (the partition is the plant's receipt date).
.qetl.refprice.skew:1

/ The version of the content a definition's config_id covers: bump it with the rules' meaning.
/ 2: the effective variants are digested in full - at 1 they were cut at the console width, so two variants differing past it shared an id.
/ 3: the definition's clock is part of the content (#3146): every config_id changes, so rows stored under version 2 are re-keyed.
.qetl.refprice.version:3

/ The registered definitions: name -> a dictionary, enlisted so the dictionary stays general.
.qetl.refprice.defs:(`symbol$())!()

/ Private: refuse a definition, naming it.
/ @private
.qetl.refprice.refuse:{[name;what] '"refprice: ",string[name],": ",what}

/ ---------------------------------------------------------------- the zone

/ An instant's wall clock in a zone, as a timestamp: the identity for UTC, which needs no zone table.
/ @param tz `UTC, or a zone of the loaded zone table (.qetl.source.load_zone_table)
/ @param ts UTC instants
/ @return the wall-clock readings
/ @throws error when the zone is not loaded
/ @eg .qetl.refprice.local[`UTC;2026.09.17D10:00:00]  ->  2026.09.17D10:00:00.000000000
.qetl.refprice.local:{[tz;ts] $[tz=`UTC; ts; .qetl.source.utc_to_local[tz;ts]]}

/ The UTC instants that begin some local dates: the FIRST instant whose wall clock in the zone reads that date. That is local
/ 00:00 on most days; where the clocks spring forward at midnight (America/Havana, America/Santiago) 00:00 never happens and the
/ day begins at the transition; where they fall back at midnight 00:00 happens twice and the day begins at the first.
/ @param tz `UTC, or a zone of the loaded zone table
/ @param dates local dates
/ @return the UTC instant at which each local date begins
/ @throws error when the zone is not loaded
/ @eg .qetl.refprice.midnights[`UTC;enlist 2026.09.17]  ->  enlist 2026.09.17D00:00:00.000000000
.qetl.refprice.midnights:{[tz;dates]
    m:`timestamp$dates;
    if[tz=`UTC; :m];
    / every offset in force a day either side gives a candidate; a candidate is real when its wall clock reads 00:00 back
    off:{[tz;u] (.qetl.source.utc_to_local[tz;u])-u}[tz];
    c1:m-off m-1D;
    c2:m-off m+1D;
    v1:m=.qetl.source.utc_to_local[tz;c1];
    v2:m=.qetl.source.utc_to_local[tz;c2];
    first_real:?[v1&v2; c1&c2; ?[v1; c1; c2]];
    gap:where not v1|v2;
    if[0=count gap; :first_real];
    / 00:00 fell in a spring-forward gap: the day begins at the transition, the zone's last change at or before the later candidate
    tr:exec gmtDateTime from .qetl.source.zone_table where timezoneID=tz;
    @[first_real;gap;:;tr (tr bin (c1|c2) gap)]}

/ The latest tick of a clock-aligned grid at or before each instant: the multiples of the interval from midnight in the zone.
/ @param tz the zone
/ @param every the interval, above zero
/ @param ts UTC instants
/ @return the UTC instant of each one's tick
/ @eg .qetl.refprice.floor_tick[`UTC;0D00:00:10;enlist 2026.09.17D10:00:17]  ->  enlist 2026.09.17D10:00:10.000000000
.qetl.refprice.floor_tick:{[tz;every;ts]
    if[0=count ts; :`timestamp$()];
    ld:`date$.qetl.refprice.local[tz;ts];
    ds:distinct ld;
    start:(ds!.qetl.refprice.midnights[tz;ds]) ld;
    start+(every*("j"$ts-start) div ("j"$every))}

/ The ticks of a clock-aligned grid in [from, to): multiples of the interval from each local midnight, a day ending at the
/ next one - so on a day of 23 or 25 hours the last tick is still before the next midnight.
/ @param tz the zone
/ @param every the interval, above zero
/ @param from_t inclusive, UTC
/ @param to_t exclusive, UTC
/ @return ascending UTC instants
/ @throws error when to_t is not after from_t, or the interval is not above zero
/ @eg .qetl.refprice.ticks[`UTC;0D00:00:10;2026.09.17D10:00:05;2026.09.17D10:00:35]  ->  2026.09.17D10:00:10 2026.09.17D10:00:20 2026.09.17D10:00:30
.qetl.refprice.ticks:{[tz;every;from_t;to_t]
    if[not every>0D; '"refprice: a grid's interval must be above zero"];
    if[not to_t>from_t; '"refprice: a range is half-open [from;to) and must not be empty or reversed"];
    d0:(`date$.qetl.refprice.local[tz;from_t])-1;
    d1:(`date$.qetl.refprice.local[tz;to_t-1])+1;
    ds:d0+til 1+d1-d0;
    m:.qetl.refprice.midnights[tz;ds];
    s:-1_m;
    e:1_m;
    / the ticks k of each local day that fall in [from;to): k*every from its midnight, before the next midnight
    / whole nanoseconds: a div of timespans is a timespan in q
    ev:"j"$every;
    ceil_k:{[a;b] (a+b-1) div b};
    kmin:0|ceil_k["j"$from_t-s;ev];
    kmax:(ceil_k["j"$e-s;ev])-1;
    kmax:kmax & (("j"$to_t-s)-1) div ev;
    c:0|(kmax-kmin)+1;
    own:where c;
    k:(kmin own)+(til sum c)-((sums c)-c) own;
    (s own)+(every*k)}

/ ---------------------------------------------------------------- the definition

/ Private: a venues cell as `all or the sorted, distinct sources.
/ @private
.qetl.refprice.venues_of:{[name;rid;v;field]
    if[`all~v; :`all];
    if[-11h=type v; v:enlist v];
    if[not (11h=type v) and 0<count v; .qetl.refprice.refuse[name;string[rid]," ",string[field]," must be `all or a non-empty list of sources"]];
    if[any null v; .qetl.refprice.refuse[name;string[rid]," ",string[field]," must not hold a null venue"]];
    if[`all in v; .qetl.refprice.refuse[name;string[rid]," ",string[field]," names `all inside a list: write the atom `all to mean every one"]];
    asc distinct v}

/ Private: one rule's normalised row from a row of the rule table.
/ @private
.qetl.refprice.rule_of:{[name;t;i]
    r:t i;
    rid:$[`rule_id in cols t; r`rule_id; `$"r",string 1+i];
    if[not $[-11h=type rid; not null rid; 0b]; .qetl.refprice.refuse[name;"every rule_id must be a non-null symbol"]];
    m:r`method;
    if[not $[-11h=type m; not null m; 0b]; .qetl.refprice.refuse[name;string[rid]," method must be a symbol"]];
    win:m in .qetl.refprice.window_methods;
    if[not win or m in key .qetl.reference.variants; .qetl.refprice.refuse[name;string[rid]," method ",string[m]," is neither a registered variant nor a window method (",(", " sv string .qetl.refprice.window_methods),")"]];
    w:r`window;
    if[not $[-16h=type w; (not null w) and w>=0D; 0b]; .qetl.refprice.refuse[name;string[rid]," window must be a timespan of zero or more"]];
    if[win and w=0D; .qetl.refprice.refuse[name;string[rid]," method ",string[m]," is a window method and needs a window above zero"]];
    if[(not win) and w>0D; .qetl.refprice.refuse[name;string[rid]," method ",string[m]," is the price at an instant: its window must be 0D, not ",string w]];
    ev:r`every;
    if[not $[-16h=type ev; (not null ev) and ev>=0D; 0b]; .qetl.refprice.refuse[name;string[rid]," every must be a timespan of zero or more (0D: every book change)"]];
    th:$[`throttle in cols t; r`throttle; 0D];
    if[not $[-16h=type th; (not null th) and th>=0D; 0b]; .qetl.refprice.refuse[name;string[rid]," throttle must be a timespan of zero or more"]];
    if[(th>0D) and ev>0D; .qetl.refprice.refuse[name;string[rid]," has both every ",string[ev]," (a grid) and throttle ",string[th]," (events thinned): a rule produces by one of events, a grid or a throttle"]];
    st:$[`stale in cols t; r`stale; .qetl.refprice.stale_default];
    if[not $[-16h=type st; (not null st) and st>0D; 0b]; .qetl.refprice.refuse[name;string[rid]," stale must be a timespan above zero"]];
    fb:$[`fallback in cols t; r`fallback; `symbol$()];
    / an empty list of any type is no fallback; a general list or a dictionary holding something is a mistake, as `params` treats one
    if[(type fb) in 0 99h; if[count fb; .qetl.refprice.refuse[name;string[rid]," fallback must be a symbol or a list of sources"]]; fb:`symbol$()];
    fb:$[0=count fb; `symbol$(); .qetl.refprice.venues_of[name;rid;fb;`fallback]];
    if[`all~fb; .qetl.refprice.refuse[name;string[rid]," fallback must name sources, not `all"]];
    cb:$[`combine in cols t; r`combine; .qetl.refprice.combine_default];
    if[not cb in key .qetl.reference.combines; .qetl.refprice.refuse[name;string[rid]," combine ",string[cb]," is not registered - registered: ",", " sv string key .qetl.reference.combines]];
    / a window rule combines the per-window sides and mids by a plain combine (window_price): a parameterised one is run through
    / .qetl.reference.folded and a ladder one needs the ladders, neither of which a window's reduced prices carry, so the first run would throw
    if[win and cb in (key .qetl.reference.combine_specs),key .qetl.reference.ladder_combines; .qetl.refprice.refuse[name;string[rid]," combine ",string[cb]," is parameterised or reads ladders, which a window method does not carry: use a plain combine (",(", " sv string (key .qetl.reference.combines) except (key .qetl.reference.combine_specs),key .qetl.reference.ladder_combines),")"]];
    pr:$[`params in cols t; r`params; ()];
    if[(type pr) in 0 99h; if[0=count pr; pr:(`symbol$())!()]];
    if[not (99h=type pr) and 11h=abs type key pr; .qetl.refprice.refuse[name;string[rid]," params must be a dictionary of symbol to value"]];
    tau:0f;
    if[m=`ewma_mid;
        if[count extra:(key pr) except enlist `halflife; .qetl.refprice.refuse[name;string[rid]," ewma_mid has no parameter ",(", " sv string extra)," - it takes halflife"]];
        hl:$[`halflife in key pr; pr`halflife; w div 2];
        if[not $[-16h=type hl; (not null hl) and hl>0D; 0b]; .qetl.refprice.refuse[name;string[rid]," halflife must be a timespan above zero"]];
        / the weight of a moment u of a window ending at t is exp(-(t-u)/tau); halflife is ln 2 * tau
        tau:("f"$hl)%log 2f];
    if[win and m<>`ewma_mid; if[count pr; .qetl.refprice.refuse[name;string[rid]," ",string[m]," takes no parameters"]]];
    mode:$[th>0D; `throttled; ev>0D; `grid; `events];
    / the parameters are kept as a pair of lists: a column of same-keyed dictionaries is not a column q keeps as one
    `rule_id`method`kind`window`every`throttle`mode`stale`venues`fallback`combine`tau`params!(rid;m;$[win;`window;`variant];w;ev;th;mode;st;.qetl.refprice.venues_of[name;rid;r`venues;`venues];fb;cb;tau;(key pr;value pr))}

/ Private: a rule's parameters as the dictionary they were declared as.
/ @private
.qetl.refprice.params_of:{[p] (first p)!last p}

/ Private: the variant a rule prices with: the rule's variant under its own venues, staleness and parameters.
/ @private
.qetl.refprice.effective:{[name;r;venues]
    base:.qetl.reference.def r`method;
    bv:base`venues;
    v:$[`all~venues; bv; venues];
    if[not (`all~venues) or (`all~bv) or all venues in bv; .qetl.refprice.refuse[name;string[r`rule_id]," venues ",(", " sv string venues except bv)," are not among variant ",string[r`method],"'s venues"]];
    `venues`stale`offset`transform`combine`params`match!(v;r`stale;base`offset;base`transform;base`combine;(base`params),.qetl.refprice.params_of r`params;base`match)}

/ Private: the name a rule's variant is registered under.
/ @private
.qetl.refprice.variant_name:{[name;rid;fallback] `$"refprice.",string[name],".",string[rid],$[fallback;".fallback";""]}

/ Define a reference price: validate it, prove its rules cover every instant exactly once, and register it.
/ @param name the definition's name, a non-null symbol
/ @param spec a dictionary: sym (the instrument), rules (a table, see the file header), and optionally tz (default `UTC) and clock (default `venue)
/ @return name
/ @throws error naming the rule and what is wrong with it - a gap or an overlap in the coverage of the week included, as the reference policy engine says it
/ @eg .qetl.refprice.define[`eg_ref;`sym`rules!(`BTC;([] days:enlist `all; from:enlist 00:00; to:enlist 24:00; venues:enlist `all; method:enlist `best_top; window:enlist 0D; every:enlist 0D))]  ->  `eg_ref
.qetl.refprice.define:{[name;spec]
    if[not $[-11h=type name; not null name; 0b]; '"refprice: a definition's name must be a non-null symbol"];
    if[not (99h=type spec) and 11h=type key spec; '"refprice: ",string[name],": the spec must be a dictionary of sym, rules and optionally tz and clock"];
    .qetl.declared.refuse_unknown["refprice: ",string name;"a definition";spec;`sym`tz`rules`clock];
    if[count miss:`sym`rules except key spec; .qetl.refprice.refuse[name;"the spec needs ",", " sv string miss]];
    sy:spec`sym;
    if[not $[-11h=type sy; not null sy; 0b]; .qetl.refprice.refuse[name;"sym must be one instrument, a non-null symbol"]];
    tz:$[`tz in key spec; spec`tz; `UTC];
    if[not $[-11h=type tz; not null tz; 0b]; .qetl.refprice.refuse[name;"tz must be a zone name, a symbol"]];
    if[tz<>`UTC; .qetl.source.require_zone_table tz];
    ck:$[`clock in key spec; spec`clock; .qetl.refprice.clock_default];
    if[not $[-11h=type ck; ck in .qetl.plant.clocks; 0b]; .qetl.refprice.refuse[name;"clock must be one of ",(", " sv string .qetl.plant.clocks),", not ",-3!ck]];
    t:spec`rules;
    if[not 98h=type t; .qetl.refprice.refuse[name;"rules must be a table"]];
    if[0=count t; .qetl.refprice.refuse[name;"a definition needs at least one rule"]];
    if[count miss:.qetl.refprice.required except cols t; .qetl.refprice.refuse[name;"rules lack the column ",", " sv string miss]];
    if[count extra:(cols t) except .qetl.refprice.required,.qetl.refprice.optional; .qetl.refprice.refuse[name;"rules has the column ",(", " sv string extra),", which a rule does not take - it takes ",", " sv string .qetl.refprice.required,.qetl.refprice.optional]];
    if[(1<count t) and not `rule_id in cols t; .qetl.refprice.refuse[name;"a definition of ",string[count t]," rules names each one by rule_id: a default by position would change the rows' rule and the config_id when the rules were only reordered"]];
    rs:.qetl.refprice.rule_of[name;t] each til count t;
    / the rules as a table, one row each, however q has already turned the list of same-keyed dictionaries
    rs:$[98h=type rs; rs; flip (key first rs)!{[rs;c] rs@\:c}[rs] each key first rs];
    ids:rs`rule_id;
    if[count dup:where 1<count each group ids; .qetl.refprice.refuse[name;"duplicate rule_id ",", " sv string dup]];
    / the policy engine proves coverage and matches instants: window rules take its placeholder variant, which they never price with
    pol:([] rule_id:ids; priority:(count rs)#0; active_from:t`from; active_to:t`to; weekdays:t`days;
        instrument_selector:(count rs)#sy; sources:rs`venues;
        reference_variant:?[(rs`kind)=`window; `best_top; rs`method]; max_age:(count rs)#0Nn; parameters:(count rs)#enlist ());
    pname:`$"refprice.",string name;
    .qetl.reference.policy.register[pname;pol];
    / the rules in the policy's canonical order: by rule_id
    rs:rs iasc ids;
    reg:{[name;r;fallback]
        v:.qetl.refprice.variant_name[name;r`rule_id;fallback];
        def:.qetl.refprice.effective[name;r;$[fallback; r`fallback; r`venues]];
        .qetl.reference.register[v;def];
        v};
    vr:select from rs where kind=`variant;
    variants:(vr`rule_id)!`symbol$reg[name;;0b] each vr;
    vf:select from vr where 0<count each fallback;
    fbs:(vf`rule_id)!`symbol$reg[name;;1b] each vf;
    d:`name`sym`tz`clock`rules`policy`variants`fallbacks!(name;sy;tz;ck;rs;pname;variants;fbs);
    cid:.qetl.snapshot.id_of[`refprice;.qetl.refprice.content d];
    d[`config_id]:cid;
    .qetl.refprice.defs[name]:enlist d;
    name}

/ A definition to try things on: the instrument DEMO, every instant under one rule - variant #1 over every source, on every book change.
/ Idempotent: defining it again changes nothing.
/ @return the definition's name, `refprice_demo
/ @eg .qetl.refprice.demo[]  ->  `refprice_demo
.qetl.refprice.demo:{[]
    .qetl.refprice.define[`refprice_demo;`sym`rules!(`DEMO;([] days:enlist `all; from:enlist 00:00; to:enlist 24:00; venues:enlist `all; method:enlist `best_top; window:enlist 0D; every:enlist 0D))]}

/ A registered definition, or a refusal naming it.
/ @param name a registered definition
/ @return the definition's dictionary: name, sym, tz, clock, rules (a list of dictionaries, one per rule, by rule_id), policy, variants, fallbacks, config_id
/ @throws error when nothing is registered under that name
/ @eg (.qetl.refprice.def .qetl.refprice.demo[])`sym  ->  `DEMO
.qetl.refprice.def:{[name]
    if[not name in key .qetl.refprice.defs; '"refprice: ",string[name]," is not a defined reference price - defined: ",", " sv string key .qetl.refprice.defs];
    first .qetl.refprice.defs name}

/ The content a definition's version is the digest of: its instrument, zone and clock, the canonical rules and what each prices with
/ (the effective definition of its variant, fallback included), so a changed rule - or a changed variant under it - is a new id.
/ @param d a definition's dictionary, without config_id
/ @return a dictionary of symbol to value
/ @eg (.qetl.refprice.content .qetl.refprice.def .qetl.refprice.demo[])`kind  ->  `refprice
.qetl.refprice.content:{[d]
    rs:d`rules;
    / the variants as text, IN FULL (-3! cuts at the console width, so two variants differing past it shared a config_id): a list of same-keyed dictionaries would be a table.
    / Without attributes (plain): the text would print an `s# that PeachQ's in-place asc leaves on a 0- or 1-key dictionary and KDB-X's does not, and the id would differ by interpreter (#3319)
    eff:{[d;r] $[r[`kind]=`variant; .qf.util.full .qetl.snapshot.plain .qetl.reference.def d[`variants] r`rule_id; ""]}[d] each rs;
    fb:{[d;r] $[r[`rule_id] in key d`fallbacks; .qf.util.full .qetl.snapshot.plain .qetl.reference.def d[`fallbacks] r`rule_id; ""]}[d] each rs;
    pol:(.qetl.reference.policy.def d`policy)`rules;
    `kind`version`name`sym`tz`clock`policy`rules`effective`fallback!(`refprice;.qetl.refprice.version;d`name;d`sym;d`tz;d`clock;pol;rs;eff;fb)}

/ ---------------------------------------------------------------- the rule of an instant

/ The rule each instant falls under, from the definition's rule table on the instant's wall clock in its zone.
/ @param d a definition's dictionary
/ @param times UTC instants
/ @return the rule_id of each
/ @eg .qetl.refprice.rule_at[.qetl.refprice.def .qetl.refprice.demo[];enlist 2026.09.17D10:00:00]  ->  enlist `r1
.qetl.refprice.rule_at:{[d;times]
    p:.qetl.reference.policy.def d`policy;
    .qetl.reference.policy.match[d`policy;p`rules;(count times)#d`sym;.qetl.refprice.local[d`tz;times]]}

/ ---------------------------------------------------------------- readers

/ A reader over a bounded buffer of books: the live job's, and the one a test builds. The buffer is arranged (mapped_books.q) and
/ carries sym, source, source_time, bid, ask and clock, and every column a variant of the definition declares.
/ @param buffer the arranged books
/ @return a dictionary of four functions: events (syms; venues; clock; from; to), windows (spec; syms; times), variants (names; max_age; syms; times; clock) and last_on_clock (sym; clock), the time of the instrument's last book on the clock anywhere in the data, null for none - a clock the null symbol for books on any clock, and a window spec carrying its own
/ @eg key .qetl.refprice.memory .qetl.mapped.arrange[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())]  ->  `events`windows`variants`last_on_clock
.qetl.refprice.memory:{[buffer]
    o:.qetl.mapped.market_order[];
    ev:{[o;buffer;syms;venues;clock;f;t] .qetl.mapped.win.events`order`parts`syms`venues`clock`from`to!(o;enlist buffer;syms;venues;clock;f;t)}[o;buffer];
    wi:{[o;buffer;spec;syms;times]
        .qetl.mapped.win.windows (`order`parts`syms`times`cap!(o;enlist buffer;syms;times;.qetl.refprice.cap)),spec}[o;buffer];
    / the buffer is arranged and numbered once per reader, not once per rule's variant call (#3102 item 48)
    id:.qetl.refprice.readers+:1;
    va:{[id;buffer;names;max_age;syms;times;clock]
        .qetl.variant.live_with[.qetl.refprice.slice_of[id];names;buffer;max_age;syms;times;(count syms)#clock]}[id;buffer];
    lc:{[o;buffer;sym;clock]
        e:.qetl.mapped.win.events`order`parts`syms`venues`clock`from`to!(o;enlist buffer;enlist sym;`all;clock;2000.01.01D;2099.12.31D);
        $[count e; max e last o; 0Np]}[o;buffer];
    `events`windows`variants`last_on_clock!(ev;wi;va;lc)}

/ Private: how many memory readers were made, to tell one reader's remembered slice from another's.
/ @private
.qetl.refprice.readers:0

/ Private: the last reader's (id; slice) - one slot, so a long-running job never holds more than one buffer's arrangement.
/ @private
.qetl.refprice.slice_cache:(0N;())

/ Private: a slicer for one reader: the buffer's slice, made on the reader's first variant call and reused after.
/ @param id the reader's number
/ @return a function buffer -> slice
/ @private
.qetl.refprice.slice_of:{[id]
    {[id;buffer]
        if[not id=first .qetl.refprice.slice_cache; .qetl.refprice.slice_cache:(id;.qetl.variant.slice buffer)];
        last .qetl.refprice.slice_cache}[id]}

/ Private: the time of an instrument's last book on a clock over the HDB: the dates newest first, the first with one is read. The partition
/ values, not a date-only select, name the dates (that select reads every date's column). Null for none.
/ @param o the market order
/ @param h a handle, or the HDB's directory (as .qetl.refprice.hdb)
/ @param sym the instrument
/ @param clock the clock
/ @private
.qetl.refprice.last_on_clock_at:{[o;h;sym;clock]
    a:`order`sym`clock!(o;sym;clock);
    .qetl.source.mapped_call[h;{[a]
        o:.qetl.mapped.order_of a`order;
        ds:desc $[()~.qetl.mapped.store; $[count .Q.PV; .Q.PV; .qetl.mapped.dates[2000.01.01;2999.12.31]]; .qetl.mapped.dates[2000.01.01;2999.12.31]];
        i:0; r:0Np;
        while[(i<count ds) and null r;
            ps:.qetl.mapped.win.market_parts[o;ds i;ds i];
            if[count .qetl.mapped.win.pairs[o;ps;enlist a`sym;`all;a`clock];
                e:.qetl.mapped.win.events`order`parts`syms`venues`clock`from`to!(a`order;ps;enlist a`sym;`all;a`clock;2000.01.01D;2099.12.31D);
                r:max e last o];
            i+:1];
        r};enlist a]}

/ A reader over the partitions of market_data mapped in the process behind a handle - the HDB, over IPC - or in this one, given
/ the HDB's directory (.qetl.source.hdb_call, #3488): the primitives of mapped_books.q and mapped_windows.q run where the market
/ is mapped, and what comes back is the instants' and the venues' prices, never the rows.
/ @param h a handle to the process that maps market_data (a function, for a process that maps it itself), or the HDB's directory
/ @return a dictionary of three functions, as memory returns
/ @eg key .qetl.refprice.hdb {value x}  ->  `events`windows`variants`last_on_clock
.qetl.refprice.hdb:{[h]
    o:.qetl.mapped.market_order[];
    sk:.qetl.refprice.skew;
    ev:{[h;o;sk;syms;venues;clock;f;t]
        a:`order`syms`venues`clock`from`to`skew!(o;syms;venues;clock;f;t;sk);
        .qetl.source.mapped_call[h;{[a] .qetl.mapped.win.market_events a};enlist a]}[h;o;sk];
    wi:{[h;o;sk;spec;syms;times]
        a:(`order`syms`times`cap`skew!(o;syms;times;.qetl.refprice.cap;sk)),spec;
        .qetl.source.mapped_call[h;{[a] .qetl.mapped.win.market a};enlist a]}[h;o;sk];
    va:{[h;sk;names;max_age;syms;times;clock]
        probes:distinct ([] sym:syms; time:times);
        r:.qetl.variant.read[h;probes;(min times)-max_age;sk;names;max_age];
        .qetl.variant.evaluate[names;r`slice;max_age;syms;times;(count syms)#clock]}[h;sk];
    lc:.qetl.refprice.last_on_clock_at[o;h];
    `events`windows`variants`last_on_clock!(ev;wi;va;lc)}

/ The columns a live buffer must carry for a definition: market_data's order, the flat top and clock, and what the definition's
/ variants (fallbacks included) declare they read or match on.
/ @param name a defined reference price
/ @return a symbol list
/ @eg .qetl.refprice.columns .qetl.refprice.demo[]  ->  `sym`venue`source_time`bid`ask`clock
.qetl.refprice.columns:{[name]
    d:.qetl.refprice.def name;
    names:distinct (value d`variants),value d`fallbacks;
    defs:.qetl.reference.def each names;
    needs:raze {[x] (x`needs),.qetl.mapped.condition_reads key x`match} each defs;
    distinct (.qetl.mapped.market_order[]),(`bid`ask`clock),needs}

/ ---------------------------------------------------------------- pricing

/ Private: the table of a rule's price at instants, null where there is none.
/ @private
.qetl.refprice.nulls:{[n] ([] bid:n#0n; ask:n#0n; mid:n#0n)}

/ Private: the instrument|clock pairs already warned about: a quiet clock is said once a process.
/ @private
.qetl.refprice.warned:`symbol$()

/ Private: refuse books of the instrument that are all on another clock than the definition's - when the instrument has no book on the
/ clock anywhere in the data the reader holds, before or after the range (a clock that matches nothing). Where it has, the clock is only
/ quiet for the range: it has no price there, as any quiet window, and the range gives what that stretch of a longer one gives. That is
/ said once a process, with the last book on the clock. A live reader also says whether it has seen a book on the clock (`clocked`).
/ @private
.qetl.refprice.off_clock:{[d;r;reader]
    last_t:reader[`last_on_clock][d`sym;d`clock];
    clocked:$[`clocked in key reader; reader`clocked; 0b];
    if[null[last_t] and not clocked;
        .qetl.refprice.refuse[d`name;string[r`rule_id]," found books of ",string[d`sym]," on another clock but none on its clock ",string[d`clock],": a definition reads one clock - declare the books' clock in the spec (`clock), or name venues that are on it"]];
    k:`$string[d`sym],"|",string d`clock;
    if[not k in .qetl.refprice.warned;
        .qetl.refprice.warned,:enlist k;
        .qetl.log.ch.warn[`transform;"no price: only books on another clock - a clock that went quiet, or changed for good";
            `definition`sym`clock`last_book_on_clock!(d`name;d`sym;d`clock;$[null last_t; "none in the data held"; string last_t])]];
    }

/ Private: the price under a window method, over some venues, from books on the definition's clock. Where no venue gives a price,
/ the window is read again on any clock, and a price there is refused rather than returned as null.
/ @private
.qetl.refprice.window_price:{[reader;d;r;venues;syms;times]
    n:count times;
    spec:`method`window`tau`stale`venues`clock!(r`method;r`window;r`tau;r`stale;venues;d`clock);
    w:reader[`windows][spec;syms;times];
    if[0=count w;
        if[n and count reader[`windows][@[spec;`clock;:;`];syms;times]; .qetl.refprice.off_clock[d;r;reader]];
        :.qetl.refprice.nulls n];
    comb:.qetl.reference.combines r`combine;
    sides:comb[w`tid;([] bid:w`bid; ask:w`ask);n];
    mids:comb[w`tid;([] bid:w`mid; ask:w`mid);n];
    ([] bid:sides`bid; ask:sides`ask; mid:mids`mid)}

/ Private: the price under a variant, over the rule's venues or its fallback's, from books on the definition's clock. A variant
/ answers twice - from books on that clock and from every book - so books only on another clock are told from a gap, and refused.
/ @private
.qetl.refprice.variant_price:{[reader;d;r;fallback;syms;times]
    v:.qetl.refprice.variant_name[d`name;r`rule_id;fallback];
    a:(reader[`variants][enlist v;r`stale;syms;times;d`clock]) v;
    p:a`same;
    if[(all null p`mid) and any not null (a`any)`mid; .qetl.refprice.off_clock[d;r;reader]];
    p}

/ The price of a rule at instants: the method's, over the rule's venues; where that is null and the rule declares a fallback,
/ the fallback's over the fallback's venues - never another venue's.
/ @param d a definition
/ @param reader a reader (memory, hdb)
/ @param r the rule, one of the definition's `rules`
/ @param times the instants, all under this rule
/ @return table bid, ask, mid, one row per instant
/ @eg count .qetl.refprice.price[.qetl.refprice.def .qetl.refprice.demo[];.qetl.refprice.memory .qetl.mapped.arrange[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())];first (.qetl.refprice.def .qetl.refprice.demo[])`rules;enlist 2026.09.17D10:00:00]  ->  1
.qetl.refprice.price:{[d;reader;r;times]
    n:count times;
    syms:n#d`sym;
    one:{[d;reader;r;syms;times;fallback]
        $[r[`kind]=`window;
            .qetl.refprice.window_price[reader;d;r;$[fallback; r`fallback; r`venues];syms;times];
            .qetl.refprice.variant_price[reader;d;r;fallback;syms;times]]};
    p:one[d;reader;r;syms;times;0b];
    miss:where null p`mid;
    if[count[miss] and count r`fallback;
        q:one[d;reader;r;syms miss;times miss;1b];
        got:where not null q`mid;
        p:update bid:@[bid;miss got;:;(q`bid) got], ask:@[ask;miss got;:;(q`ask) got], mid:@[mid;miss got;:;(q`mid) got] from p];
    p}

/ ---------------------------------------------------------------- instants

/ Private: the book changes on the definition's clock in [from, to), as the distinct instants: every change of the rule's venues,
/ and a change of a fallback venue only where the rule's venues give no price at it - while they set the price, a fallback's
/ change changes nothing. Where there are none, the venues' changes on any clock are read, and books only on another clock refused.
/ @private
.qetl.refprice.changes:{[d;reader;r;from_t;to_t]
    ev:{[d;reader;f;t;v;clock] asc distinct (reader[`events][enlist d`sym;v;clock;f;t])`source_time}[d;reader;from_t;to_t];
    v:$[`all~r`venues; `all; distinct (r`venues),r`fallback];
    if[0=count ev[v;d`clock];
        if[count ev[v;`]; .qetl.refprice.off_clock[d;r;reader]];
        :`timestamp$()];
    if[(`all~r`venues) or 0=count r`fallback; :ev[v;d`clock]];
    own:ev[r`venues;d`clock];
    fb:(ev[r`fallback;d`clock]) except own;
    if[0=count fb; :own];
    n:count fb;
    p:$[r[`kind]=`window;
        .qetl.refprice.window_price[reader;d;r;r`venues;n#d`sym;fb];
        .qetl.refprice.variant_price[reader;d;r;0b;n#d`sym;fb]];
    asc own,fb where null p`mid}

/ The instants a rule produces a price for in [from, to): the rule's mode applied to the range, restricted to the instants that
/ fall under the rule.
/ - events:    every book change on the rule's venues
/ - grid:      the ticks of the clock-aligned grid of its interval
/ - throttled: the LAST book change in each interval of the aligned grid, whole intervals being read so a boundary does not split one
/ @param d a definition
/ @param reader a reader
/ @param r the rule
/ @param from_t inclusive
/ @param to_t exclusive
/ @return ascending instants
/ @throws error when to_t is not after from_t
/ @eg count .qetl.refprice.instants[.qetl.refprice.def .qetl.refprice.demo[];.qetl.refprice.memory .qetl.mapped.arrange[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())];first (.qetl.refprice.def .qetl.refprice.demo[])`rules;2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  0
.qetl.refprice.instants:{[d;reader;r;from_t;to_t]
    if[not to_t>from_t; '"refprice: a range is half-open [from;to) and must not be empty or reversed"];
    tz:d`tz;
    mine:{[d;r;t] t where (.qetl.refprice.rule_at[d;t])=r`rule_id}[d;r];
    $[r[`mode]=`grid;
        mine .qetl.refprice.ticks[tz;r`every;from_t;to_t];
      r[`mode]=`events;
        mine .qetl.refprice.changes[d;reader;r;from_t;to_t];
        [lo:first .qetl.refprice.floor_tick[tz;r`throttle;enlist from_t];
         hi:(first .qetl.refprice.floor_tick[tz;r`throttle;enlist to_t-1])+r`throttle;
         ev:mine .qetl.refprice.changes[d;reader;r;lo;hi];
         b:.qetl.refprice.floor_tick[tz;r`throttle;ev];
         last_in:ev where b<>next b;
         last_in where (last_in>=from_t) & last_in<to_t]]}

/ The shape of the rows a definition produces, empty.
/ @return table source_time, sym, definition, bid, ask, mid, rule, config_id
/ @eg cols .qetl.refprice.empty_rows[]  ->  `source_time`sym`definition`bid`ask`mid`rule`config_id
.qetl.refprice.empty_rows:{[] ([] source_time:`timestamp$(); sym:`symbol$(); definition:`symbol$(); bid:`float$(); ask:`float$(); mid:`float$(); rule:`symbol$(); config_id:`symbol$())}

/ The rows of ONE rule over [from, to): its instants, priced.
/ @param d a definition
/ @param reader a reader
/ @param r the rule
/ @param from_t inclusive
/ @param to_t exclusive
/ @return as rows
/ @eg count .qetl.refprice.rows_of[.qetl.refprice.def .qetl.refprice.demo[];.qetl.refprice.memory .qetl.mapped.arrange[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())];first (.qetl.refprice.def .qetl.refprice.demo[])`rules;2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  0
.qetl.refprice.rows_of:{[d;reader;r;from_t;to_t]
    ts:.qetl.refprice.instants[d;reader;r;from_t;to_t];
    n:count ts;
    if[0=n; :.qetl.refprice.empty_rows[]];
    p:.qetl.refprice.price[d;reader;r;ts];
    ([] source_time:ts; sym:n#d`sym; definition:n#d`name; bid:p`bid; ask:p`ask; mid:p`mid; rule:n#r`rule_id; config_id:n#d`config_id)}

/ The reference prices of a definition for [from, to): every rule's instants, priced, in time order.
/ @param name a defined reference price
/ @param reader a reader (memory, hdb)
/ @param from_t inclusive
/ @param to_t exclusive
/ @return table source_time, sym, definition, bid, ask, mid, rule, config_id
/ @throws error when the range is empty or reversed, or the definition is not defined
/ @eg count .qetl.refprice.rows[.qetl.refprice.demo[];.qetl.refprice.memory .qetl.mapped.arrange[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())];2026.09.17D00:00:00;2026.09.18D00:00:00]  ->  0
.qetl.refprice.rows:{[name;reader;from_t;to_t]
    d:.qetl.refprice.def name;
    out:raze {[d;reader;f;t;i] .qetl.refprice.rows_of[d;reader;(d`rules) i;f;t]}[d;reader;from_t;to_t] each til count d`rules;
    `source_time xasc out}

/ ---------------------------------------------------------------- live

/ The window, staleness, throttle and offset of every rule: what `reach` and `reach_finite` take the longest sum of.
/ @param name a defined reference price
/ @return four timespan vectors, one item per rule
/ @private
.qetl.refprice.reach_parts:{[name]
    d:.qetl.refprice.def name;
    rs:d`rules;
    / a rule's variant and its fallback's, each looked up by rule_id: the two dictionaries share their keys, so they are not joined
    of_rule:{[d;rid] raze {[m;rid] $[rid in key m; enlist m rid; `symbol$()]}[;rid] each d`variants`fallbacks};
    off:{[d;of_rule;rid] max 0D,{[v] (.qetl.reference.def v)`offset} each of_rule[d;rid]}[d;of_rule] each rs`rule_id;
    (rs`window;rs`stale;rs`throttle;off)}

/ How far back a definition's rules read the books: the longest window, staleness and throttle interval, and the offset of the
/ rule's variant and its fallback's (a variant prices an instant from the books before it moved earlier by its offset), of any rule.
/ @param name a defined reference price
/ @return a timespan; 0Wn when any rule's staleness is unlimited
/ @eg .qetl.refprice.reach .qetl.refprice.demo[]  ->  0D00:00:10
.qetl.refprice.reach:{[name]
    / a stale of 0Wn reads back without limit, and the sum would wrap
    parts:.qetl.refprice.reach_parts name;
    $[0Wn in raze parts; 0Wn; max sum parts]}

/ `reach` with an unlimited staleness counted as none: how far back the live buffer keeps every book. Older books are kept
/ only as each (sym, venue)'s newest, which an unlimited staleness can still price from.
/ @param name a defined reference price
/ @return a timespan
/ @eg .qetl.refprice.reach_finite .qetl.refprice.demo[]  ->  0D00:00:10
.qetl.refprice.reach_finite:{[name]
    max sum {[v] @[v;where v=0Wn;:;0D]} each .qetl.refprice.reach_parts name}

/ The state of a live definition: an empty buffer, and the instant through which each rule's output is final.
/ @param name a defined reference price
/ @param start the instant output begins at (everything before it is a backfill's)
/ @param shape a table of the books the buffer holds, with every column the definition's variants declare
/ @return a dictionary: name, buffer, done (rule_id -> instant), clocked (whether a book on the definition's clock has arrived)
/ @eg (.qetl.refprice.live.start[.qetl.refprice.demo[];2026.09.17D00:00:00;.qetl.mapped.arrange[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())]])`name  ->  `refprice_demo
.qetl.refprice.live.start:{[name;start;shape]
    d:.qetl.refprice.def name;
    `name`buffer`done`clocked!(name;shape;((d`rules)`rule_id)!(count d`rules)#start;0b)}

/ Take new books into a live state: the buffer is re-arranged and trimmed to what the rules can still read.
/ @param st the state
/ @param books market_data rows, with the buffer's columns
/ @return the state
/ @throws error when the books lack a column the buffer holds
/ @eg count (.qetl.refprice.live.add[.qetl.refprice.live.start[.qetl.refprice.demo[];2026.09.17D00:00:00;.qetl.mapped.arrange[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())]];0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())])`buffer  ->  0
.qetl.refprice.live.add:{[st;books]
    b:st`buffer;
    if[count miss:(cols b) except cols books; '"refprice: the books lack ",(", " sv string miss)," the buffer holds"];
    oldest:(min st`done)-.qetl.refprice.reach_finite st`name;
    merged:b,(cols b)#books;
    kept:select from merged where source_time>=oldest;
    / an unlimited staleness prices from a book of any age: keep each key's newest older book of each side shape, by time not by
    / arrival (a late book), so a variant that matches two_sided still finds a two-sided one; the buffer stays flat
    if[0Wn=.qetl.refprice.reach st`name;
        k:-1_.qetl.mapped.market_order[];
        older:`source_time xasc select from merged where source_time<oldest;
        kept:kept,(cols b)#0!?[older;();(k,`nb`na)!k,((null;`bid);(null;`ask));()];  / not a query: the in-memory buffer, grouped
    ];
    st[`buffer]:.qetl.mapped.arrange[.qetl.mapped.market_order[];kept];
    d:.qetl.refprice.def st`name;
    st[`clocked]:(st`clocked) or any (books[`clock]=d`clock) and books[`sym]=d`sym;
    st}

/ Produce what is final through an instant: for each rule, the rows of [its done, upto), a throttled rule only through the last
/ whole interval - an interval that has not ended may still see a later book. The state moves on.
/ @param st the state
/ @param upto the instant through which the books are complete (exclusive)
/ @return a dictionary: state, rows (as rows)
/ @eg count ((.qetl.refprice.live.step[.qetl.refprice.live.start[.qetl.refprice.demo[];2026.09.17D00:00:00;.qetl.mapped.arrange[`sym`venue`source_time;0#([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); bid:`float$(); ask:`float$(); clock:`symbol$())]];2026.09.17D00:00:10])`rows)  ->  0
.qetl.refprice.live.step:{[st;upto]
    d:.qetl.refprice.def st`name;
    reader:(.qetl.refprice.memory st`buffer),enlist[`clocked]!enlist st`clocked;
    one:{[d;reader;upto;acc;i]
        r:(d`rules) i;
        done:(acc`state)[`done] r`rule_id;
        to_t:$[r[`mode]=`throttled; first .qetl.refprice.floor_tick[d`tz;r`throttle;enlist upto]; upto];
        if[to_t<=done; :acc];
        out:.qetl.refprice.rows_of[d;reader;r;done;to_t];
        s:acc`state;
        s[`done;r`rule_id]:to_t;
        `state`rows!(s;(acc`rows),out)};
    res:one[d;reader;upto]/[`state`rows!(st;.qetl.refprice.empty_rows[]);til count d`rules];
    `state`rows!(res`state;`source_time xasc res`rows)}

\d .
