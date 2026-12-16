/ markout_rates.q - the markout core's conversion rates: the rate of each row's quote currency to the reporting one.
/ .
/ Its own namespace (.qpipe.transform.markout_rates), for the reason markout_routes.q gives: a process's load plan
/ resolves a namespace to the one file that defines it. markout_core.q declares what a rate is (the spec's `rates`,
/ rate_kind, rate_same_clock, rate_max_age, fixed_source); this file reads one at each instant:
/ .
/   rates_at   the rate of each row, on the execution's clock when rate_same_clock
/   rates_on   the same with the clock rule given, so a route can tell a rate on another clock from none
/ .
/ A rate is 1 for the reporting currency itself, the declared float for a fixed rate, and the mid of the oriented
/ conversion book of the declared source for a market rate; a book with a side that is not a price sets none (#3143).
/ Everything here is called at run time, never at load, so the load order of the files does not matter.

\d .

/ Private: apply one patch - the rows, rates, sources, syms and times a group
/ of rows found - to the rate columns.
/ @private
.qpipe.transform.markout_rates.patch:{[b;p]
    ix:p 0;
    `rate`rate_source`rate_sym`rate_time!(@[b`rate;ix;:;p 1];@[b`rate_source;ix;:;p 2];@[b`rate_sym;ix;:;p 3];@[b`rate_time;ix;:;p 4])}

/ Private: the patches for the rows whose quote currency is c: a declared fixed
/ rate is one patch; a market rate is one per clock group, from the mid of the
/ oriented conversion book of the declared source at the group's instants, on the group's clock when same.
/ @private
.qpipe.transform.markout_rates.rate_patches:{[domain;spec;tob;q;clk;times;same;c]
    rt:spec`rates;
    idx:where q=c;
    kind:$[c in key rt; .qpipe.transform.markout_core.rate_kind[rt c]; `];
    k:count idx;
    if[kind=`fixed; :enlist (idx;k#`float$rt c;k#.qpipe.transform.markout_core.fixed_source;k#`;k#0Np)];
    if[not kind=`market; :()];
    cv:domain[`convert][spec;enlist c;spec`report_ccy];
    if[not first cv`ok; :()];
    gs:$[same; value group clk idx; enlist til k];
    .qpipe.transform.markout_rates.market_patch[spec;tob;((rt c) 0;(rt c) 1;first cv`invert);clk;times;same;idx] each gs}

/ Private: one clock group's market rate patch.
/ @private
.qpipe.transform.markout_rates.market_patch:{[spec;tob;def;clk;times;same;idx;g]
    venue:def 0;
    sy:def 1;
    inverted:def 2;
    ix:idx g;
    clocks:$[same; (count ix)#clk first ix; ()];
    b:.qetl.reference.book_at[tob;.qpipe.transform.markout_core.rate_max_age[spec];venue;sy;times ix;clocks];
    / a conversion book with a side that is not a price (0, a negative sentinel) sets no rate (#3143)
    live:(b`live) & not .qpipe.transform.markout_core.not_price[b`bid] or .qpipe.transform.markout_core.not_price[b`ask];
    ob:?[inverted;1f%b`ask;b`bid];
    oa:?[inverted;1f%b`bid;b`ask];
    mid:0.5*(ob+oa);
    (ix where live;mid where live;(sum live)#venue;(sum live)#sy;(b`quoted) where live)}

/ Private: the conversion rate of each row at the given instants, with where it
/ came from. A quote currency equal to the reporting one has rate 1; a declared
/ fixed rate is itself; a market rate is the mid of the oriented conversion
/ book of the declared source, on the execution's clock when rate_same_clock.
/ @private
.qpipe.transform.markout_rates.rates_at:{[domain;spec;tob;q;clk;times]
    .qpipe.transform.markout_rates.rates_on[domain;spec;tob;q;clk;times;.qpipe.transform.markout_core.rate_same_clock]}

/ Private: rates_at with the clock rule given: same 1b reads each row's own clock, 0b a book on any clock (how a route
/ tells a conversion book on another clock from none at all).
/ @private
.qpipe.transform.markout_rates.rates_on:{[domain;spec;tob;q;clk;times;same]
    n:count q;
    b:`rate`rate_source`rate_sym`rate_time!(n#0n;n#`;n#`;n#0Np);
    own:where q=spec`report_ccy;
    k:count own;
    b:.qpipe.transform.markout_rates.patch[b;(own;k#1f;k#.qpipe.transform.markout_core.fixed_source;k#`;k#0Np)];
    us:distinct q where not q=spec`report_ccy;
    ps:raze .qpipe.transform.markout_rates.rate_patches[domain;spec;tob;q;clk;times;same;] each us;
    .qpipe.transform.markout_rates.patch/[b;ps]}

\d .
