/ crypto_markout.q - the crypto domain module of the markout contract (.qpipe.transform.crypto_markout, #1934).
/ .
/ WHAT THIS IS. What the markout core (markout_core.q, #1929) needs to know
/ about a CRYPTO instrument and nothing else: a domain dictionary (resolve,
/ convert, keys) and the crypto presentation measures (bps, and bps net of the
/ fee). It owns no queue, no clock rule, no horizon expansion and no dataset:
/ those are the core's, and the dataset and job are #1936.
/ .
/ THE RESOLVER, per instrument (the contract's outputs):
/ .
/   ok         the symbol parses as BASE-QUOTE
/   quote_ccy  the QUOTE half, parsed from the symbol: BTC-USDT gives USDT
/   legs       the market_data syms the reference is read from: the one sym
/              itself, crypto being single-leg
/   invert     one flag a leg, always false: a venue's book is never inverted
/ .
/ THE TWO OPTIONAL SPEC KEYS (#3052). A spec that names neither is priced exactly as
/ above, and its configuration snapshot is the one it always had.
/ .
/   cross_quote   venue -> that venue's stable quote (binance_spot:USDT, coinbase_spot:USD).
/                 A BASE-QUOTE fill on a venue whose stable is another quote is priced as a
/                 SYNTHETIC CROSS from BASE-Q and QUOTE-Q on the venue's own Q: ETH-BTC on
/                 binance_spot is ETH-USDT chained with BTC-USDT inverted. Declared, never
/                 guessed.
/   cross_listed  venue -> the market_data syms that venue lists. It is what tells the
/                 resolver, without reading a book, which way each leg is quoted and
/                 whether it exists: BASE-Q listed is a direct leg, Q-BASE listed is that
/                 leg inverted, neither is no_route - a missing leg is never a fallback
/                 to a different pair. Required for every venue in cross_quote.
/   quote_group   equivalent quote currencies (USDT, USD, USDC). A fill quoted in one of them
/                 is referenced from BASE against EVERY quote of the group, each converted
/                 to the fill's quote currency through the report currency (the markout
/                 core's route machinery) before the best bid and ask are taken across them:
/                 BTC-USDT, BTC-USD and BTC-USDC are one instrument. The conversion is the
/                 spec's own rates - a live QUOTE-REPORT book (`a`USDC-USD) or a fixed rate -
/                 and a quote with neither (the report currency itself apart) is refused when
/                 the spec is validated: an equivalence is never assumed to be 1.
/ .
/ HOW THE VENUE ENTERS. The core resolved by symbol alone; a cross is priced from the DEALING
/ venue's quote, so the resolver is called per (symbol; venue) - the domain's resolve_at,
/ which the core calls with each distinct pair of the executions. The venue is a column of the
/ execution, so the resolver is still a function of the instrument and the spec and never of
/ which books exist. resolve (per symbol) stays the venue-blind pair, which asks only whether a
/ symbol is BASE-QUOTE (a book's symbol has no dealing venue). A cross's legs are market-wide
/ references like any single pair's: the venue picks WHICH quote the legs are in, and the
/ legs' books are the best across every venue, exactly as BTC-USDT's are.
/ .
/ A symbol that is not BASE-QUOTE is not `ok`: the core excludes it as
/ `no_route`, rather than guessing a currency. The resolver is pure - it reads
/ the symbol and never which books exist.
/ .
/ THE REFERENCE is the core's: the best mid across venues within max_age,
/ built by .qf.mkt.best_across_venues on the execution's own clock. This module
/ does not restate it; a single leg with no inversion is exactly that mid.
/ .
/ THE CONVERSION. A quote currency is worth report_ccy through the market_data
/ sym QUOTE-REPORT (USDT-USD), never inverted, when a spec's rates names a
/ source for it. A fixed rate (USDT = 1 USD) is the spec's, never assumed here.
/ .
/ THE CAVEAT, a domain column on the core's rows (#3476).
/ .
/   crossed_ref      1b when the reference was crossed - best bid above best ask - at t0 or at the horizon. With
/                    quote_group the best bid and best ask are taken independently across routes, so the combined
/                    book can be crossed; a single book, or a cross's chain of them, is flagged the same way
/                    when it is crossed itself. The row is still priced and its status unchanged: it is a caveat, not a
/                    disposition. The core computes it (flag_crossed in the domain dictionary, markout_core.q).
/ .
/ THE MEASURES, domain columns on the core's rows. move is the core's
/ side*(ref-price).
/ .
/   markout_bps      10000*move%price: positive when the market moved in the
/                    fill's favour. crypto_markout's own figure.
/   fee_quote        the fee in the QUOTE currency. A fee is a cost when
/                    positive and a rebate when negative. In the quote currency
/                    it is taken as is; in the BASE currency it is fee*price,
/                    valued at the fill. A zero fee is zero in any currency. Any
/                    other fee_ccy (an exchange token, say) cannot be valued
/                    without a rate this module does not have, so it is null
/                    rather than an under-count.
/   fee_bps          10000*fee_quote%(size*price): the fee as a share of notional
/   markout_net_bps  on `total rows, markout_bps - fee_bps: what the fill earned
/                    after the fee. Null whenever fee_bps is, so an unvalued fee
/                    never reads as a free one, and null on every other component
/                    (a fee is charged once per fill, not once per component).
/ .
/ Clocks are the core's to enforce; the examples in tests/q/test_crypto_domain.q
/ carry `clock` on both inputs.

\d .

/ ------------------------------------------------------------ THE RESOLVER

/ A crypto symbol split into its base and quote currencies. Exactly one "-"
/ with both sides non-empty is BASE-QUOTE; anything else has neither.
/ @param syms symbol list
/ @return table base, quote aligned with syms; both null where the symbol is not BASE-QUOTE
/ @eg exec quote from .qpipe.transform.crypto_markout.split_sym `$("BTC-USDT";"BTCUSDT")  ->  `USDT`
.qpipe.transform.crypto_markout.split_sym:{[syms]
    if[0=count syms; :([] base:`symbol$(); quote:`symbol$())];
    parts:{"-" vs string x} each syms;
    good:{(2=count x) and all 0<count each x} each parts;
    base:?[good;`$first each parts;`];
    quote:?[good;`$last each parts;`];
    ([] base:base; quote:quote)}

/ The currency a crypto symbol is quoted in, parsed from the symbol.
/ @param syms symbol list
/ @return symbol list aligned with syms; null where the symbol is not BASE-QUOTE
/ @eg .qpipe.transform.crypto_markout.quote_ccy `$("BTC-USDT";"ETH-BTC")  ->  `USDT`BTC
.qpipe.transform.crypto_markout.quote_ccy:{[syms] (.qpipe.transform.crypto_markout.split_sym[syms])`quote}

/ The resolver contract for crypto: how each instrument is priced.
/ @param spec the markout spec, a dictionary; crypto declares no key of its own yet
/ @param syms the distinct instruments being scored
/ @return table sym, ok, quote_ccy, legs, invert, one row per sym, in order
/ @throws error when spec is not a dictionary
/ @eg exec ok from .qpipe.transform.crypto_markout.resolve[()!();`$("BTC-USDT";"junk")]  ->  10b
.qpipe.transform.crypto_markout.resolve:{[spec;syms]
    / typed, whatever the caller handed over: a join with () is general on PeachQ, and the core matches syms exactly
    syms:`symbol$syms,();
    if[not 99h=type spec; '"crypto_markout: spec must be a dictionary"];
    q:.qpipe.transform.crypto_markout.quote_ccy[syms];
    ([] sym:syms; ok:not null q; quote_ccy:q; legs:enlist each syms; invert:(count syms)#enlist enlist 0b)}

/ ----------------------------------------------------------- THE MEASURES

/ The fee in the quote currency (see the header for the cases).
/ @param sym instrument symbols, BASE-QUOTE
/ @param price fill prices
/ @param fee fees as the executions carry them
/ @param fee_ccy the currency each fee is in
/ @return float vector; null where the fee is null or cannot be valued
/ @eg .qpipe.transform.crypto_markout.fee_quote[enlist `$"BTC-USDT";enlist 62000f;enlist 0.0001;enlist `BTC]  ->  ,6.2
.qpipe.transform.crypto_markout.fee_quote:{[sym;price;fee;fee_ccy]
    s:.qpipe.transform.crypto_markout.split_sym[sym,()];
    inq:fee_ccy=s`quote;
    inb:fee_ccy=s`base;
    ?[null fee;0n;?[0f=fee;0f;?[inq;fee;?[inb;fee*price;0n]]]]}

/ The conversion leg of each quote currency: the market_data sym QUOTE-REPORT,
/ never inverted. A quote currency equal to the reporting one needs none, and
/ the core never asks.
/ @param spec the spec
/ @param quote_ccys symbol list
/ @param report_ccy the reporting currency
/ @return table ok, leg, invert, one row per quote currency
/ @eg .qpipe.transform.crypto_markout.convert[()!();enlist `USDT;`USD]`leg  ->  enlist `$"USDT-USD"
.qpipe.transform.crypto_markout.convert:{[spec;quote_ccys;report_ccy]
    if[not 99h=type spec; '"crypto_markout: spec must be a dictionary"];
    ok:(not null quote_ccys) and not null report_ccy;
    leg:?[ok;`$(string quote_ccys),\:"-",string report_ccy;`];
    ([] ok:ok; leg:leg; invert:(count quote_ccys)#0b)}

/ ----------------------------------------------- THE OPTIONAL KEYS: CROSS AND GROUP

/ The spec keys of this domain, none of them required.
.qpipe.transform.crypto_markout.optional_keys:`cross_quote`cross_listed`quote_group

/ Refuse a malformed cross_quote / cross_listed pair of keys.
/ @private
.qpipe.transform.crypto_markout.validate_cross:{[spec]
    stable:spec`cross_quote;
    if[not (99h=type stable) and (11h=type key stable) and (11h=type value stable) and 0<count stable; '"crypto_markout: cross_quote must map each venue to its stable quote currency, e.g. `binance_spot`coinbase_spot!`USDT`USD"];
    if[any null (key stable),value stable; '"crypto_markout: cross_quote must not hold a null venue or quote"];
    listing:spec`cross_listed;
    if[not (99h=type listing) and 11h=type key listing; '"crypto_markout: cross_listed must map each venue to the symbols it lists"];
    if[not all 11h=type each value listing; '"crypto_markout: cross_listed must map each venue to a symbol list"];
    miss:(key stable) except key listing;
    if[count miss; '"crypto_markout: cross_listed has no entry for cross_quote venue(s) ",", " sv string miss];
    listed:raze value listing;
    bad:listed where null (.qpipe.transform.crypto_markout.split_sym listed)`quote;
    if[count bad; '"crypto_markout: cross_listed holds a symbol that is not BASE-QUOTE: ",", " sv string bad];
    spec}

/ Refuse a malformed quote_group: every member must be the report currency or have a declared rate.
/ @private
.qpipe.transform.crypto_markout.validate_group:{[spec]
    g:spec`quote_group;
    if[not (11h=type g) and 2<=count g; '"crypto_markout: quote_group must be a list of at least two equivalent quote currencies"];
    if[(any null g) or not (count g)=count distinct g; '"crypto_markout: quote_group must hold distinct, non-null quote currencies"];
    priced:(g=spec`report_ccy) or g in key spec`rates;
    unpriced:g where not priced;
    if[count unpriced; '"crypto_markout: quote_group member(s) ",(", " sv string unpriced)," have no rate to ",string[spec`report_ccy],": declare each in rates (a source and sym, or a fixed rate) - equivalent quotes are never assumed to be worth 1"];
    spec}

/ Refuse the optional keys a spec states when they are malformed, and complete nothing: a spec that
/ states none is returned as it is. Checked here so a misspelt venue or a quote with no declared rate
/ fails when the job is declared, not as a silent no_rate on every row.
/ @param spec the spec, with the core's defaults
/ @return the spec
/ @throws error naming the key and what is wrong
/ @eg .qpipe.transform.crypto_markout.validate[`report_ccy`rates!(`USD;(enlist `USDT)!enlist 1f)]`report_ccy  ->  `USD
.qpipe.transform.crypto_markout.validate:{[spec]
    cq:`cross_quote in key spec;
    cl:`cross_listed in key spec;
    if[cq<>cl; '"crypto_markout: cross_quote and cross_listed go together: a cross is only priced from legs the venue is declared to list"];
    if[cq; .qpipe.transform.crypto_markout.validate_cross spec];
    if[`quote_group in key spec; .qpipe.transform.crypto_markout.validate_group spec];
    spec}

/ The leg that prices one currency in another on a venue, from the symbols the venue lists.
/ @param listed the market_data syms the venue lists
/ @param ccy the currency to price
/ @param in_ccy the currency to price it in
/ @return a pair (sym; inverted): CCY-IN_CCY direct, IN_CCY-CCY inverted, or (null; 0b) when the venue lists neither
/ @eg .qpipe.transform.crypto_markout.leg_for[`$("ETH-USDT";"USDT-BRL");`BRL;`USDT]  ->  (`$"USDT-BRL";1b)
.qpipe.transform.crypto_markout.leg_for:{[listed;ccy;in_ccy]
    direct:`$(string ccy),"-",string in_ccy;
    swapped:`$(string in_ccy),"-",string ccy;
    $[direct in listed; (direct;0b); swapped in listed; (swapped;1b); (`;0b)]}

/ The synthetic cross of BASE-QUOTE through a stable Q: BASE-Q chained with QUOTE-Q inverted, each leg the
/ way the venue lists it. A base or quote that IS Q has no leg of its own (it is worth 1 Q).
/ @param listed the market_data syms the venue lists
/ @param base the base currency
/ @param quote the quote currency
/ @param stable the venue's stable quote currency
/ @return table ok, legs, invert: not ok, with no legs, when a leg is not listed
/ @eg exec legs from .qpipe.transform.crypto_markout.cross_route[`$("ETH-USDT";"BTC-USDT");`ETH;`BTC;`USDT]  ->  enlist `$("ETH-USDT";"BTC-USDT")
.qpipe.transform.crypto_markout.cross_route:{[listed;base;quote;stable]
    needb:base<>stable;
    needx:quote<>stable;
    b:$[needb; .qpipe.transform.crypto_markout.leg_for[listed;base;stable]; (`;0b)];
    x:$[needx; .qpipe.transform.crypto_markout.leg_for[listed;quote;stable]; (`;0b)];
    okb:$[needb; not null b 0; 1b];
    okx:$[needx; not null x 0; 1b];
    good:(base<>quote) and okb and okx;
    legs:`symbol$();
    flips:`boolean$();
    / the price is BASE in Q over QUOTE in Q, so QUOTE's leg is divided by: inverted relative to how it reads as a price of QUOTE
    if[good and needb; legs,:enlist b 0; flips,:enlist b 1];
    if[good and needx; legs,:enlist x 0; flips,:enlist not x 1];
    ([] ok:enlist good; legs:enlist legs; invert:enlist flips)}

/ The routes of one (symbol; venue), as a dictionary: see the header.
/ @private
.qpipe.transform.crypto_markout.route_row:{[spec;sym;venue]
    s:first .qpipe.transform.crypto_markout.split_sym enlist sym;
    quote:s`quote;
    base:s`base;
    none:`ok`quote_ccy`legs`invert`routes`route_invert`route_unit!(0b;`;`symbol$();`boolean$();();();`symbol$());
    if[null quote; :none];
    grp:$[`quote_group in key spec; spec`quote_group; `symbol$()];
    cq:$[`cross_quote in key spec; spec`cross_quote; (`symbol$())!`symbol$()];
    stable:$[venue in key cq; cq venue; `];
    / native: the venue declares no stable, the quote is it, or the quote is its equivalent in the declared group
    equivalent:(quote in grp) and stable in grp;
    native:(null stable) or (quote=stable) or equivalent;
    if[not native;
        c:.qpipe.transform.crypto_markout.cross_route[(spec`cross_listed) venue;base;quote;stable];
        if[not first c`ok; :@[none;`quote_ccy;:;quote]];
        lg:first c`legs;
        iv:first c`invert;
        :`ok`quote_ccy`legs`invert`routes`route_invert`route_unit!(1b;quote;lg;iv;enlist lg;enlist iv;enlist `)];
    / consolidated across the group, the fill's own quote first; the one route otherwise
    grouped:quote in grp;
    members:$[grouped; quote,grp except quote; enlist quote];
    syms:{[b;m] `$(string b),"-",string m}[base] each members;
    units:$[grouped; members; enlist `];
    `ok`quote_ccy`legs`invert`routes`route_invert`route_unit!(1b;quote;syms;(count syms)#0b;enlist each syms;(count syms)#enlist enlist 0b;units)}

/ The resolver per (symbol; venue): the pair a fill is priced from where it was dealt (see the header). With
/ neither optional key in the spec it is resolve, row for row, and carries no route columns.
/ @param spec the markout spec
/ @param syms the instruments
/ @param venues the venue each was dealt on, aligned with syms
/ @return table sym, venue, ok, quote_ccy, legs, invert, one row per pair, in order; routes, route_invert and route_unit too when the spec names cross_quote or quote_group
/ @throws error when spec is not a dictionary
/ @eg exec legs from .qpipe.transform.crypto_markout.resolve_at[`cross_quote`cross_listed!(enlist[`a]!enlist `USDT;enlist[`a]!enlist `$("ETH-USDT";"BTC-USDT"));enlist `$"ETH-BTC";enlist `a]  ->  enlist `$("ETH-USDT";"BTC-USDT")
.qpipe.transform.crypto_markout.resolve_at:{[spec;syms;venues]
    if[not 99h=type spec; '"crypto_markout: spec must be a dictionary"];
    syms:`symbol$syms,();
    venues:`symbol$venues,();
    if[0=count .qpipe.transform.crypto_markout.optional_keys inter key spec;
        :update venue:venues from .qpipe.transform.crypto_markout.resolve[spec;syms]];
    rows:.qpipe.transform.crypto_markout.route_row[spec;;]'[syms;venues];
    k:`ok`quote_ccy`legs`invert`routes`route_invert`route_unit;
    flip (`sym`venue!(syms;venues)),k!{[rows;c] rows@\:c}[rows] each k}

/ The crypto measures for the core's rows: markout_bps, fee_quote, fee_bps and
/ markout_net_bps (see the header), joined to the fills' fees by the fill's
/ identity (venue; sym; fill_id): a venue numbers its fills per symbol, so
/ another symbol's fill with the same id must not lend its fee (#3312).
/ @param rows the core's result rows
/ @param fees table venue, sym, fill_id, fee, fee_ccy
/ @return the rows with markout_bps, fee_quote, fee_bps, markout_net_bps appended
/ @eg cols .qpipe.transform.crypto_markout.measures[0#.qpipe.transform.markout_core.result;([] venue:`symbol$(); sym:`symbol$(); fill_id:(); fee:`float$(); fee_ccy:`symbol$())]  ->  (cols .qpipe.transform.markout_core.result),`markout_bps`fee_quote`fee_bps`markout_net_bps
.qpipe.transform.crypto_markout.measures:{[rows;fees]
    / the empty case joins the column dictionaries: `,'` of two empty tables is () on PeachQ
    if[0=count rows; :flip (flip rows),flip ([] markout_bps:`float$(); fee_quote:`float$(); fee_bps:`float$(); markout_net_bps:`float$())];
    f:3!select venue, sym, fill_id, fee, fee_ccy from fees;
    j:f flip rows .qf.port.fill_identity;
    fq:.qpipe.transform.crypto_markout.fee_quote[rows`sym;rows`price;j`fee;j`fee_ccy];
    bps:10000*(rows`move)%rows`price;
    fbps:10000*fq%(rows`size)*rows`price;
    net:?[(rows`kind)=`total;bps-fbps;0n];
    rows,'([] markout_bps:bps; fee_quote:fq; fee_bps:fbps; markout_net_bps:net)}

/ Score executions through the core under the crypto domain, with the crypto
/ measures appended.
/ @param spec the markout spec (horizons, report_ccy, rate_timing, optionally max_age and rates)
/ @param exe executions: the core's columns and fee, fee_ccy
/ @param md market_data, with clock
/ @return the core's rows, then markout_bps, fee_quote, fee_bps, markout_net_bps
/ @throws error when the spec is refused by the core
/ @eg count .qpipe.transform.crypto_markout.score[`horizons`report_ccy`rate_timing!(enlist 0D00:00:10;`USD;`execution);([] source_time:`timestamp$(); venue:`symbol$(); sym:`symbol$(); side:`long$(); size:`float$(); price:`float$(); fill_id:(); clock:`symbol$(); fee:`float$(); fee_ccy:`symbol$());0#.qpipe.transform.markout_core.market_data_in]  ->  0
.qpipe.transform.crypto_markout.score:{[spec;exe;md]
    spec:.qpipe.transform.markout_core.validate[.qpipe.transform.crypto_markout.domain;spec];
    r:.qpipe.transform.markout_core.score[.qpipe.transform.crypto_markout.domain;spec;exe;md];
    / Match the core's chosen deliveries: a correction's fee comes from its last delivery, and an
    / identity whose last delivery is refused is not scored at all (#3143).
    fees:.qpipe.transform.markout_core.scoreable[.qpipe.transform.crypto_markout.domain;spec;exe];
    .qpipe.transform.crypto_markout.measures[r;select venue, sym, fill_id, fee, fee_ccy from fees]}

/ The crypto domain, as the core takes it (the way .qpipe.transform.fx_domain.domain
/ is): resolve (per symbol), resolve_at (per symbol and venue), convert, and the three optional spec keys
/ (cross_quote, cross_listed, quote_group; see the header) and flag_crossed (the crossed_ref column). A fee-adjusted measure is a
/ presentation column, so there is no attribute and no availability rule.
/ revision is the rules that price a pair - BASE-QUOTE parsed from the symbol, the
/ conversion pair BASE-REPORT - recorded by the configuration snapshot (#1999); bump
/ it with a change to resolve or convert. The optional keys did not bump it: a spec that states none is priced and
/ snapshotted as before, and a spec that states one has it in its snapshot's domain_spec, so its id differs.
.qpipe.transform.crypto_markout.revision:`crypto_r1

/ datasets: crypto_markout (our own fills) and crypto_trade_markout (public trades, #3013) are scored under this one
/ domain and the same spec, so one configuration snapshot explains both and each is listed under it.
.qpipe.transform.crypto_markout.domain:`resolve`resolve_at`convert`keys`optional`validate`name`revision`datasets`flag_crossed!(.qpipe.transform.crypto_markout.resolve;.qpipe.transform.crypto_markout.resolve_at;.qpipe.transform.crypto_markout.convert;.qpipe.transform.crypto_markout.optional_keys;.qpipe.transform.crypto_markout.optional_keys;.qpipe.transform.crypto_markout.validate;`crypto;.qpipe.transform.crypto_markout.revision;`crypto_markout`crypto_trade_markout;`crossed_ref)

\d .
