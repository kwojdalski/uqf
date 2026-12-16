/ markout_core.q - the cross-asset markout core (.qpipe.transform.markout_core, #1929).
/ .
/ WHAT THIS IS. One function of two canonical inputs - `executions` and
/ `market_data` - that scores every execution at every declared horizon: where
/ the reference stood at the execution and at the horizon, how far the market
/ moved in the fill's favour in price units, what that is worth in the
/ instrument's quote currency, and what it is worth in a reporting currency.
/ It is the contract docs/architecture/markout-contract.md fixes (#1923), and
/ every domain (FX, crypto, equity) plugs into it rather than copying it.
/ .
/ WHAT IT DOES NOT KNOW. No source, no vendor, no table and no asset class.
/ How an instrument is priced - its quote currency and the market_data legs its
/ reference is chained from - is a DOMAIN's: the core calls the domain's
/ resolver and never parses a symbol. tests/q/test_markout_core.q refuses this
/ file if a name from an implementation appears in it.
/ .
/ A DOMAIN is a dictionary of functions (open question 15: an argument, so the
/ spec stays plain data a job can declare and serialise):
/ .
/   resolve    required  {[spec;syms]} -> table sym, ok, quote_ccy, legs, invert,
/                        one row per sym, in order. legs is the market_data syms
/                        the reference is chained from, in chain order; invert
/                        aligns with legs. Pure: a function of the instrument and
/                        the spec, never of which books exist, so readiness and
/                        scoring agree.
/   convert    required  {[spec;quote_ccys;report_ccy]} -> table ok, leg, invert,
/                        one row per quote currency: the market_data sym whose
/                        book gives report_ccy per quote_ccy, and whether it is
/                        inverted to do so.
/   keys       required  the spec keys the domain owns (symbols, possibly none).
/   optional   optional  the subset of keys a spec may leave out. The configuration
/                        snapshot records only the optional keys a spec states, so a
/                        spec that never uses a later-added key keeps the snapshot id
/                        it had before the key existed (config_markout.content_of).
/   resolve_at optional  {[spec;syms;venues]} -> the resolve table, with a venue column
/                        after sym, one row per (sym; venue) pair given, in order. For a
/                        domain whose route depends on WHERE an instrument is dealt (a
/                        crypto cross is priced from the dealing venue's own quote
/                        currency): the core then resolves each distinct (sym; venue) of
/                        the executions instead of each distinct sym. Still pure: the
/                        venue is a column of the execution, never a fact about the books.
/   name       optional  the domain's name, a symbol, recorded in the configuration
/                        snapshot (default `unnamed).
/   revision   optional  the revision of the rules that price an instrument - its
/                        quote currency, legs and inversion, its conversion pairs -
/                        a symbol, bumped by whoever changes those rules, and
/                        recorded in the configuration snapshot so a result can
/                        be tied to the rules it was priced under (default
/                        `unversioned, which a reader of a snapshot sees as such).
/   datasets   optional  the datasets the domain's spec produces, a symbol list, recorded
/                        in the snapshot so a reader can list the snapshots of one
/                        dataset (default none).
/   validate   optional  {[spec]} -> spec, throwing on a domain key it refuses.
/   available  optional  {[spec;frame]} -> a boolean per (execution, horizon):
/                        0b marks the pair unpriced for a domain reason.
/   cap        optional  {[spec;frame]} -> per frame row the latest instant a horizon is read at (0Wp: none), as an equity session's close (#3573)
/   attribute  optional  {[spec;frame;legs;books]} -> table ri, kind, step, move
/                        and optionally status: extra component rows (FX's legs
/                        and residual). Any other column it returns is a domain
/                        column: it rides on those rows, null on the core's, and
/                        follows the core's columns in the result. ri indexes the frame; books is the dict
/                        at0, at1 of per-leg tables bid, ask (oriented), mid
/                        (the leg's own) at the execution and at the horizon. The
/                        core adds the money, the conversion and the statuses.
/   flag_crossed  optional  a symbol: the name of a boolean column the core appends after the core's and
/                        the attribute's columns, set on every row of an (execution, horizon) when the
/                        reference it read at t0 or at the horizon was crossed (best bid above best ask).
/                        The row's status is unchanged: a caveat, not a disposition (#3476). Absent, the
/                        domain's result has no such column (FX and equity, whose references are one
/                        chain, do not declare it).
/ .
/ ROUTES. A resolution row may carry three more columns, all or none: routes (a list of
/ routes, each a list of market_data syms chained as legs is), route_invert (the matching
/ invert flags) and route_unit (the quote currency each route is priced in, null for a
/ route already in the instrument's own quote currency). legs is then the union of every
/ route's syms, which readiness and the bounded source's symbol filter read. Every route is
/ priced as a chain; a route in another currency is converted to the instrument's quote
/ currency through the report currency (rate of its unit over rate of the quote currency,
/ each the spec's own - fixed, or a live book); and the reference is the best bid and best
/ ask across the routes that have one: a route with no book simply does not set the price.
/ The horizon is priced over the routes that priced the execution, and a route that quotes
/ but cannot be converted voids the instant (markout_routes.q, #3144).
/ Without these columns the one route is legs, exactly as before.
/ .
/ THE RESULT. One long table, one row per (execution, horizon, component), with
/ the contract's core columns in the contract's order (result below) and kind and
/ step after horizon. The core's own components are `total` (side*(ref_t1-price))
/ and `execution` (side*(ref_t0-price)); a domain adds more through attribute.
/ (venue; sym; fill_id; horizon; kind; step) is the key, with no nulls in it.
/ .
/ CLOCKS. An execution is scored only against references on its own clock; there
/ is no override. A leg whose only book within max_age is on another clock makes
/ the row `clock_mismatch`; an execution whose clock is null, `unknown or not a
/ clock at all is excluded with the reason no_clock.
/ .
/ PROPOSED, NOT APPROVED. The contract's open questions are not decided. Every
/ choice that depends on one lives in exactly one name below, so a different
/ answer is a change to that name and nowhere else:
/ .
/   1 2 3  core_cols and long_key_cols (the column list is `result`)
/   5      contract_version (config_markout.q): a field of the snapshot the row's config_id names (#1999)
/   6      the report_amount line of `finish`
/   7      the rates spec key (core_keys)
/   8 9 10 required_keys, rate_max_age, rate_same_clock
/   11     legs_of (the conversion leg joins the readiness legs)
/   12     mismatch_status
/   13     decided: a null size is the row status no_size (finish); zero, negative and infinite sizes are bad_size
/   14     refuse_undeclared
/   15     the domain argument of calc and declare
/ .
/ The transform is verified by its examples (worked by hand) in the suite.

\d .

/ The executions columns the core reads. clock is #1925's: `venue or `receipt.
.qpipe.transform.markout_core.executions_in:([] source_time:`timestamp$(); venue:`symbol$(); sym:`symbol$(); side:`long$(); size:`float$(); price:`float$(); fill_id:(); clock:`symbol$())

/ The market_data columns the core reads (#2288): each source's TOP OF BOOK, one row per snapshot, flat - the
/ level-0 bid and ask as floats - and the clock each is stamped on. No ladder: the core scores against the best
/ bid and ask only, and a ladder is a nested column a select would copy into the heap. The table must arrive
/ ARRANGED for an as-of join - sorted by sym, source, source_time with p# on sym - which the storage layer
/ guarantees and the core checks (.qetl.mapped.require_arranged); it never sorts or copies it.
.qpipe.transform.markout_core.market_data_in:([] source_time:`timestamp$(); sym:`symbol$(); source:`symbol$(); bid:`float$(); ask:`float$(); clock:`symbol$())

/ The names a declared markout transform reads its two inputs under. They are not
/ `executions` and `market_data` yet: an input with a plant table's name is held
/ to that table's columns (tests/q/test_plant_tables.q), and clock is #1925's.
/ Once the plant carries clock these can take the plant's names; the transform
/ takes its inputs positionally, so nothing else changes.
.qpipe.transform.markout_core.input_names:`markout_executions`markout_market_data

/ The clocks a row may be on. Anything else - null, `unknown, a typo - is never scored.
.qpipe.transform.markout_core.clocks:`venue`receipt

/ The contract's core columns, in the contract's order (open question 1: a
/ subsequence, with domain columns between them). kind and step are
/ long_key_cols: required in every long dataset, not core (open question 3).
.qpipe.transform.markout_core.core_cols:`time`source_time`clock`venue`fill_id`sym`side`size`horizon`price`quote_ccy`ref_t0`ref_t1`move`quote_amount`rate`rate_source`rate_sym`rate_time`report_amount`markout_mid`markout_spread`markout_vol`measure_status`status`config_id

/ The long layout's two extra columns, placed after horizon.
.qpipe.transform.markout_core.long_key_cols:`kind`step

/ The core's result: one row per (execution, horizon, component).
.qpipe.transform.markout_core.result:([] time:`timestamp$(); source_time:`timestamp$(); clock:`symbol$(); venue:`symbol$(); fill_id:(); sym:`symbol$(); side:`long$(); size:`float$();
    horizon:`timespan$(); kind:`symbol$(); step:`long$(); price:`float$(); quote_ccy:`symbol$(); ref_t0:`float$(); ref_t1:`float$(); move:`float$(); quote_amount:`float$();
    rate:`float$(); rate_source:`symbol$(); rate_sym:`symbol$(); rate_time:`timestamp$(); report_amount:`float$();
    markout_mid:`float$(); markout_spread:`float$(); markout_vol:`float$(); measure_status:`symbol$(); status:`symbol$(); config_id:`symbol$())

/ The status a row takes when its only reference is on another clock (open
/ question 12). Set it to `unavailable to count the mismatch in the run's facts
/ instead of naming it on the row.
.qpipe.transform.markout_core.mismatch_status:`clock_mismatch

/ Refuse a spec key neither the core nor the domain declares (open question 14).
.qpipe.transform.markout_core.refuse_undeclared:1b

/ Must the conversion book be on the execution's clock too (open question 10)?
/ Yes: a missing same-clock rate is `no_rate.
.qpipe.transform.markout_core.rate_same_clock:1b

/ The oldest a conversion book may be and still set a rate (open question 9).
/ @param spec the validated spec
/ @return a timespan: the spec's max_age; a separate rate age would be another spec key
/ @eg .qpipe.transform.markout_core.rate_max_age[enlist[`max_age]!enlist 0D00:00:05]  ->  0D00:00:05
.qpipe.transform.markout_core.rate_max_age:{[spec] spec`max_age}

/ The source name a rate carries when it is declared, not read from a book.
.qpipe.transform.markout_core.fixed_source:`fixed

/ ------------------------------------------------------------------- SPEC

/ The keys the core owns, and the ones a spec must carry (open questions 7, 8).
.qpipe.transform.markout_core.core_keys:`horizons`max_age`report_ccy`rates`rate_timing`reference`vol_lookback
.qpipe.transform.markout_core.required_keys:`horizons`report_ccy`rate_timing

/ What a spec leaves out: max_age is the shared .qf.mkt.reference_max_age (#1410),
/ and no rates means every quote currency but the reporting one is `no_rate.
.qpipe.transform.markout_core.spec_defaults:`max_age`rates`reference!(.qf.mkt.reference_max_age;(`symbol$())!();.qetl.reference.default)

/ A rate source: one declared in the spec's rates, as `source`sym (read from market_data) or a float (fixed).
/ @param entry a value of the spec's rates
/ @return `market, `fixed or ` for neither
/ @eg .qpipe.transform.markout_core.rate_kind[`a`USDJPY]  ->  `market
.qpipe.transform.markout_core.rate_kind:{[entry]
    $[11h=type entry; $[(2=count entry) and not any null entry; `market; `];
      -9h=type entry; $[(entry>0f) and entry<0w; `fixed; `];
      `]}

/ ------------------------------------------------------------ THE HORIZON GRID
/ .
/ A job's horizons are declared once, in its spec, and everything that depends on
/ them reads that one list through the functions below: the reference fetch
/ (reach, lookback), the calculation (frame), the configuration snapshot (its
/ content), the output naming (horizon_labels, horizon_columns) and the live holdback
/ (wait). A second copy of the grid, or a column name typed by hand, is a copy that
/ drifts from it; the contract refuses a grid it cannot name before any of them runs.
/ .
/ A horizon is an exact whole number of milliseconds, signed: the label is that count,
/ with `neg_` for a negative one (-1s is neg_1000, 0 is 0, +500ms is 500). Finer than a
/ millisecond is refused rather than rounded, because two horizons a microsecond
/ apart would otherwise share a column.

/ Refuse a horizon grid that cannot be scored or named, naming the first problem.
/ @param hs the horizons
/ @return the horizons, unchanged
/ @throws error when hs is not a non-empty timespan list, holds a null or infinite horizon, a sub-millisecond offset, or a duplicate
/ @eg .qpipe.transform.markout_core.require_horizons[-0D00:00:01 0D 0D00:00:00.500]  ->  -0D00:00:01 0D 0D00:00:00.500
.qpipe.transform.markout_core.require_horizons:{[hs]
    if[not (16h=type hs) and 0<count hs; '"markout_core: horizons must be a non-empty list of timespans, e.g. 0D00:00:01 0D00:00:10"];
    if[any null hs; '"markout_core: horizons must not contain a null timespan"];
    if[any (hs=0Wn) or hs=-0Wn; '"markout_core: horizons must be finite, not an infinite timespan"];
    if[any 0<>(abs "j"$hs) mod 1000000; '"markout_core: horizons must be whole milliseconds, got a sub-millisecond offset"];
    if[not (count hs)=count distinct hs; '"markout_core: horizons must be distinct"];
    hs}

/ The validated horizons of a spec: what every consumer of the grid reads.
/ @param spec dict with a `horizons` key
/ @return the horizons in the spec's order
/ @throws error when the spec has no horizons or the grid is refused by require_horizons
/ @eg .qpipe.transform.markout_core.horizons_of[enlist[`horizons]!enlist 0D00:00:01 0D00:00:10]  ->  0D00:00:01 0D00:00:10
.qpipe.transform.markout_core.horizons_of:{[spec]
    if[not (99h=type spec) and `horizons in key spec; '"markout_core: spec is missing horizons"];
    .qpipe.transform.markout_core.require_horizons[spec`horizons]}

/ The label of each horizon: its exact milliseconds, `neg_` before a negative one.
/ @param horizons the horizons, a timespan list
/ @return a dictionary from each horizon to its label symbol, in input order
/ @throws error when the grid is refused by require_horizons
/ @eg .qpipe.transform.markout_core.horizon_labels[-0D00:00:01 0D 0D00:00:00.500]  ->  (-0D00:00:01;0D;0D00:00:00.500)!`neg_1000`0`500
.qpipe.transform.markout_core.horizon_labels:{[horizons]
    hs:.qpipe.transform.markout_core.require_horizons[horizons];
    ms:("j"$hs) div 1000000;
    hs!`$?[ms<0;"neg_",/:string abs ms;string ms]}

/ The output column of a stem at each horizon: stem_label, e.g. markout_neg_1000.
/ @param stem a symbol
/ @param horizons the horizons, a timespan list
/ @return a dictionary from each horizon to its column name, in input order
/ @throws error when stem is not a non-null symbol atom or the grid is refused
/ @eg .qpipe.transform.markout_core.horizon_columns[`pips;-0D00:00:01 0D00:00:00.500]  ->  (-0D00:00:01;0D00:00:00.500)!`pips_neg_1000`pips_500
.qpipe.transform.markout_core.horizon_columns:{[stem;horizons]
    if[not $[-11h=type stem; not null stem; 0b]; '"markout_core: stem must be a non-null symbol"];
    named:.qpipe.transform.markout_core.horizon_labels[horizons];
    key[named]!`$(string[stem],"_"),/:string value named}

/ How long a job waits before scoring: the furthest horizon, but never less than settle.
/ @param spec the spec
/ @param settle the least wait, a timespan
/ @return the wait the horizon kind declares
/ @eg .qpipe.transform.markout_core.wait[enlist[`horizons]!enlist -0D00:00:01 0D00:00:10;0D00:00:01]  ->  0D00:00:10
.qpipe.transform.markout_core.wait:{[spec;settle] settle|max .qpipe.transform.markout_core.horizons_of spec}

/ How far BEFORE an execution the reference is read: the most negative horizon, or the nanosecond t0's book is read
/ before the fill (#3477), or the volatility lookback and that nanosecond when the spec sets vol_lookback, whichever is more.
/ @param spec the spec
/ @return a timespan of at least the t0 lag
/ @eg .qpipe.transform.markout_core.lookback[enlist[`horizons]!enlist -0D00:00:30 0D00:00:01]  ->  0D00:00:30
.qpipe.transform.markout_core.lookback:{[spec] lag:.qpipe.transform.markout_routes.t0_lag; (lag|neg min .qpipe.transform.markout_core.horizons_of spec)|$[`vol_lookback in key spec; lag+spec`vol_lookback; 0D]}

/ How far AFTER an execution the reference is read: the furthest horizon, or none.
/ @param spec the spec
/ @return a timespan of zero or more
/ @eg .qpipe.transform.markout_core.reach[enlist[`horizons]!enlist -0D00:00:30 0D00:00:01]  ->  0D00:00:01
.qpipe.transform.markout_core.reach:{[spec] 0D|max .qpipe.transform.markout_core.horizons_of spec}

/ Refuse a spec the core cannot honour, naming the first problem, and complete it.
/ .
/ The core's keys are checked here and the domain's by its own validate; the domain's
/ methods by key and arity. A conversion sym its convert refuses is a spec error,
/ so a misspelt pair fails at declaration instead of becoming `no_rate on every row.
/ @param domain the domain dictionary
/ @param spec dict horizons, report_ccy, rate_timing and optionally max_age, rates and the domain's keys
/ @return the spec with the defaults filled in
/ @throws error naming what is wrong
/ @eg .qpipe.transform.markout_core.validate[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec]`report_ccy  ->  `USD
.qpipe.transform.markout_core.validate:{[domain;spec]
    if[not 99h=type spec; '"markout_core: spec must be a dictionary"]; if[not (99h=type domain) and `keys in key domain; '"markout_core: a domain must carry keys"];
    ms:`resolve`convert`resolve_at`validate`available`attribute`cap!2 3 3 1 2 4 2; / the arity the core calls each method with
    .qetl.declared.require_methods["markout_core: a domain";domain;k!ms k:(key ms) where (key ms) in `resolve`convert,key domain];
    miss:.qpipe.transform.markout_core.required_keys except key spec;
    if[count miss; '"markout_core: spec is missing ",", " sv string miss];
    extra:(key spec) except .qpipe.transform.markout_core.core_keys,domain`keys;
    if[.qpipe.transform.markout_core.refuse_undeclared and count extra;
        '"markout_core: spec has undeclared key(s) ",", " sv string extra];
    spec:.qpipe.transform.markout_core.spec_defaults,spec;
    / the domain completes its own keys first: its conversion reads them (an FX convention) when the rates are checked below
    if[`validate in key domain; spec:domain[`validate] spec];
    .qpipe.transform.markout_core.require_horizons[spec`horizons]; if[`vol_lookback in key spec; .qpipe.transform.markout_measures.require_vol_lookback spec`vol_lookback];
    if[not (-16h=type spec`max_age) and spec[`max_age]>0D; '"markout_core: max_age must be a positive timespan, 0Wn for as of however old"];
    if[not (-11h=type spec`report_ccy) and not null spec`report_ccy; '"markout_core: report_ccy must be a non-null symbol"];
    if[not (-11h=type spec`rate_timing) and spec[`rate_timing] in `execution`horizon; '"markout_core: rate_timing must be `execution or `horizon"];
    / the reference is a registered variant, or a reference policy choosing one per instant (#2996) - never both
    rf:spec`reference;
    if[not $[-11h=type rf; (rf in key .qetl.reference.variants) or .qetl.reference.policy.is rf; 0b];
        '"markout_core: reference must be a registered variant or reference policy (",(", " sv string (key .qetl.reference.variants),key .qetl.reference.policies),")"];
    if[(rf in key .qetl.reference.variants) and .qetl.reference.policy.is rf; '"markout_core: reference ",string[rf]," names both a variant and a reference policy"];
    / a rule's staleness the job's read cannot honour is refused here, where the spec and its policy meet
    if[.qetl.reference.policy.is rf; .qetl.reference.policy.require_max_age[rf;spec`max_age]];
    / a variant's own stale is held to the same limit (#3005): the job reads no book older than max_age, so a longer stale would price one path and not another
    if[rf in key .qetl.reference.variants;
        var_stale:(.qetl.reference.def rf)`stale;
        if[$[-16h=type var_stale; var_stale>spec`max_age; 0b];
            '"markout_core: ",string[rf],": stale ",string[var_stale]," is longer than the spec's max_age ",string[spec`max_age]," - the job reads no book older than the spec's limit, so raise the spec's max_age or lower the variant's stale"]];
    rt:spec`rates;
    if[not (99h=type rt) and (11h=type key rt) or 0=count rt; '"markout_core: rates must be a dictionary from quote currency to rate source"];
    / the reporting currency is worth 1 of itself: an entry for it would be ignored, so it is refused (#3143)
    if[spec[`report_ccy] in key rt; '"markout_core: rates must not hold the reporting currency ",string[spec`report_ccy],": its rate is 1 - check report_ccy"];
    kinds:.qpipe.transform.markout_core.rate_kind each value rt;
    bad:where null kinds;
    if[count bad; '"markout_core: rates[",string[(key rt) first bad],"] must be `source`sym or a positive, finite float"];
    mk:where kinds=`market;
    {[domain;spec;q;sym]
        c:domain[`convert][spec;enlist q;spec`report_ccy];
        if[not (first c`ok) and sym=first c`leg;
            '"markout_core: rates[",string[q],"]: the domain's conversion does not accept ",string sym]
      }[domain;spec] ./: flip ((key rt) mk;last each (value rt) mk);
    spec}

/ ------------------------------------------------------------- RESOLVER

/ Private: the domain's resolution of some instruments, checked for shape and
/ with `usable` added: ok, a quote currency and at least one leg.
/ @private
.qpipe.transform.markout_core.resolution:{[domain;spec;syms]
    r:domain[`resolve][spec;syms];
    if[not (98h=type r) and all `sym`ok`quote_ccy`legs`invert in cols r; '"markout_core: resolve must return a table sym, ok, quote_ccy, legs, invert"];
    if[not (r`sym)~syms; '"markout_core: resolve must return one row per instrument, in order"];
    update usable:ok and (not null quote_ccy) and 0<count each legs from r}

/ Private: the market_data a quote currency's rate is read from - `source`sym -
/ or an empty list: none when it is the reporting currency, undeclared, or fixed.
/ @private
.qpipe.transform.markout_core.market_rate:{[rt;rep;q]
    $[(q<>rep) and (q in key rt) and `market=.qpipe.transform.markout_core.rate_kind[rt q]; rt q; `symbol$()]}

/ The conversion pairs a set of executions is converted through: the market_data
/ sym of every rate read from a book, for the quote currencies the executions
/ are quoted in. A fixed rate, a quote currency equal to the reporting one and
/ one with no declared rate have none. The ONE list the live job's legs callback,
/ the bounded source's symbol filter (#1926's extension point) and the readiness
/ gate (unmet) all draw on.
/ @param domain the domain dictionary
/ @param spec the spec
/ @param pending executions, at least sym
/ @return table quote_ccy, source, sym: one row per rate book the executions need
/ @eg .qpipe.transform.markout_core.conversion_pairs[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;([] sym:enlist `USDJPY)]  ->  ([] quote_ccy:enlist `JPY; source:enlist `a; sym:enlist `USDJPY)
.qpipe.transform.markout_core.conversion_pairs:{[domain;spec;pending]
    spec:.qpipe.transform.markout_core.validate[domain;spec];
    r:.qpipe.transform.markout_routes.resolution_rows[domain;spec;pending];
    qs:distinct raze (.qpipe.transform.markout_routes.needed_quotes r) where r`usable;
    m:.qpipe.transform.markout_core.market_rate[spec`rates;spec`report_ccy;] each qs;
    has:2=count each m;
    ([] quote_ccy:qs where has; source:`symbol$(m[;0]) where has; sym:`symbol$(m[;1]) where has)}

/ The legs readiness waits on, per execution: the resolver's legs, plus the
/ conversion leg when the rate is read from market_data (open question 11). The
/ same list serves the live job's legs callback and keep filter and a bounded
/ source's symbol filter.
/ @param domain the domain dictionary
/ @param spec the spec
/ @param pending executions, at least sym
/ @return a list of symbol lists, one per execution; an unpriceable instrument has none
/ @eg .qpipe.transform.markout_core.legs_of[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;([] sym:enlist `USDJPY)]  ->  enlist enlist `USDJPY
.qpipe.transform.markout_core.legs_of:{[domain;spec;pending]
    spec:.qpipe.transform.markout_core.validate[domain;spec];
    r:.qpipe.transform.markout_routes.resolution_rows[domain;spec;pending];
    rt:spec`rates;
    conv:{[rt;rep;q] 1_ .qpipe.transform.markout_core.market_rate[rt;rep;q]}[rt;spec`report_ccy];
    / a row's conversion legs: those of its own quote currency and of every route's unit
    convs:{[conv;qs] `symbol$distinct raze conv each qs}[conv] each .qpipe.transform.markout_routes.needed_quotes r;
    {[usable;l;c] $[usable; distinct l,c; `symbol$()]}'[r`usable;r`legs;convs]}

/ What a window still lacks before it can be scored, for a source's `ready` hook
/ (#1927): a list of strings, () when ready.
/ .
/ A route leg with no book is a legitimate `unavailable row, so one leg is not
/ held to anything: but a window whose books hold NONE of its executions'
/ instrument legs (only a conversion book, say) is unmet (#3143). A conversion
/ pair is held to more. With no book of the declared source for the pair, every
/ row quoted in that currency would be `no_rate, and a window claimed as covered
/ would keep them for good; so each rate book the window needs must exist - on
/ every clock its executions are on, when rate_same_clock, since a book on
/ another clock sets no rate (open question 11: the gate asks for the book, not
/ that it reaches the horizon). A leg with no current book is held while its window is recent (#3570).
/ @param domain the domain dictionary
/ @param spec the spec
/ @param exe the window's executions
/ @param md the window's market_data, at least sym and source
/ @return a list of strings, one per unmet requirement
/ @eg .qpipe.transform.markout_core.unmet[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;0#.qpipe.transform.markout_core.executions_in;0#.qpipe.transform.markout_core.market_data_in]  ->  ()
.qpipe.transform.markout_core.unmet:{[domain;spec;exe;md]
    spec:.qpipe.transform.markout_core.validate[domain;spec];
    exe:.qpipe.transform.markout_core.scoreable[domain;spec;exe];
    if[0=count exe; :()];
    legs:distinct raze .qpipe.transform.markout_core.legs_of[domain;spec;exe];
    nomd:enlist "market_data holds no books for the ",string[count legs]," pair(s) the window's ",string[count exe]," execution(s) are scored against";
    if[0=count md; :nomd];
    r:.qpipe.transform.markout_routes.resolution_rows[domain;spec;exe];
    inst:`symbol$distinct raze r`legs;
    if[not any md[`sym] in inst; :enlist "market_data holds no book for any of the ",string[count inst]," instrument leg(s) the window's ",string[count exe]," execution(s) are priced from"];
    cp:.qpipe.transform.markout_core.conversion_pairs[domain;spec;exe]; lag:.qpipe.transform.markout_routes.lagging[domain;spec;exe;md];
    if[0=count cp; :lag];
    / the clocks each pair must be held on: those of the executions that need its rate, or any clock
    needs:.qpipe.transform.markout_routes.needed_quotes r;
    clk:{[exe;needs;q] $[.qpipe.transform.markout_core.rate_same_clock; distinct (exe`clock) where q in/: needs; enlist `]}[exe;needs] each cp`quote_ccy;
    gone:raze {[md;g;cs]
        held:{[md;g;c] any (md[`source]=g`source) and (md[`sym]=g`sym) and $[null c; count[md]#1b; md[`clock]=c]}[md;g] each cs;
        {[g;c] "market_data holds no book of ",string[g`source]," for conversion pair ",string[g`sym]," (the rate of ",string[g`quote_ccy],")",$[null c; ""; " on the ",string[c]," clock"]}[g] each cs where not held}[md]'[cp;clk];
    lag,gone}

/ ------------------------------------------------------------- SCORING

/ Why each execution cannot be scored, or null where it can: no route (the
/ resolver cannot price it), no identity (a null venue, or a fill_id that is not a
/ non-empty string), no time, no clock, a side other than 1 or -1, a price that is
/ not positive and finite, a size that is zero, negative or infinite (the side
/ carries the sign). A null size is not refused: finish scores it no_size.
/ @param domain the domain dictionary
/ @param spec the validated spec
/ @param exe executions
/ @return a symbol per execution, null when it can be scored
/ @eg last .qpipe.transform.markout_core.why[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;([] source_time:2#2026.09.17D10:00:00; venue:`a`a; sym:`USDJPY`NOPE; side:1 1; size:2#1f; price:2#150f; fill_id:(enlist "x";enlist "y"); clock:2#`venue)]  ->  `no_route
.qpipe.transform.markout_core.why:{[domain;spec;exe]
    n:count exe;
    routable:(.qpipe.transform.markout_routes.resolution_rows[domain;spec;exe])`usable;
    / the reasons, last to first, so the earliest that applies is the one left
    masks:(
        (`no_route; not routable);
        (`no_identity; (not 10h=type each exe`fill_id) or (0=count each exe`fill_id) or null exe`venue);
        (`no_time; null exe`source_time);
        (`no_clock; not (exe`clock) in .qpipe.transform.markout_core.clocks);
        (`bad_side; not (exe`side) in 1 -1);
        (`bad_price; not (exe[`price]>0f) and exe[`price]<0w);
        (`bad_size; .qpipe.transform.markout_core.not_price[exe`size]));
    f:{[why;m] @[why;where m 1;:;m 0]};
    f/[n#`;reverse masks]}

/ The executions scoring keeps: the LAST delivery of each identity, and only when that delivery can be scored. Dedup
/ comes first (#3143): a venue's correction that is refused excludes the identity, it never lets the delivery it
/ replaced be scored. What a domain reads to pick the same deliveries the core scored (crypto's fees).
/ @param domain the domain dictionary
/ @param spec the validated spec
/ @param exe executions
/ @return executions, one per scored identity, in the order their last deliveries arrived
/ @eg count .qpipe.transform.markout_core.scoreable[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;([] source_time:2#2026.09.17D10:00:00; venue:`a`a; sym:`USDJPY`USDJPY; side:1 1; size:2#1f; price:150 0f; fill_id:(enlist "x";enlist "x"); clock:2#`venue)]  ->  0
.qpipe.transform.markout_core.scoreable:{[domain;spec;exe]
    d:.qpipe.transform.markout_core.last_delivery[exe];
    d where null .qpipe.transform.markout_core.why[domain;spec;d]}

/ The executions scoring would exclude, with the reason, so a bounded run can
/ count them and a live one can log them: the last delivery of each identity
/ that cannot be scored (a superseded delivery is neither scored nor counted).
/ @param domain the domain dictionary
/ @param spec the spec
/ @param exe executions
/ @return table fill_id, venue, reason
/ @eg .qpipe.transform.markout_core.unscoreable[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;([] source_time:enlist 2026.09.17D10:00:00; venue:`a; sym:`NOPE; side:1; size:1f; price:150f; fill_id:enlist enlist "x"; clock:`venue)]  ->  ([] fill_id:enlist enlist "x"; venue:enlist `a; reason:enlist `no_route)
.qpipe.transform.markout_core.unscoreable:{[domain;spec;exe]
    spec:.qpipe.transform.markout_core.validate[domain;spec];
    exe:.qpipe.transform.markout_core.last_delivery[exe];
    w:.qpipe.transform.markout_core.why[domain;spec;exe];
    bad:where not null w;
    ([] fill_id:(exe`fill_id) bad; venue:(exe`venue) bad; reason:w bad)}

/ The last delivery of each identity, in the order those deliveries arrived. An identity is (venue; sym; fill_id): a
/ venue may number its trades per symbol (a public trade id is), so the same id on two symbols is two events (#3149).
/ @param exe executions
/ @return executions, one per (venue; sym; fill_id)
/ @eg count .qpipe.transform.markout_core.last_delivery[([] venue:`a`a`b`a; sym:`x`x`x`y; fill_id:(enlist "x";enlist "x";enlist "x";enlist "x"))]  ->  3
.qpipe.transform.markout_core.last_delivery:{[exe]
    $[0=count exe; exe; exe asc last each value group flip exe`venue`sym`fill_id]}

/ One leg's price at each instant, oriented: the reference variant's answer for the leg's sym, flipped when the
/ route inverts it. An absent leg (a route shorter than the longest) is the identity: bid and ask 1, no mid.
/ .
/ A variant's price is its combine's declared mid (#3004). cbid and cask are what the chain multiplies: the oriented bid and
/ ask where the declared mid IS the midpoint of the variant's bid and ask (best, so the chain keeps the midpoint of the
/ chain's synthetic bid and ask), and the oriented declared mid on both sides where it is not (the median, say), so the
/ reference is the mid the variant declared and the leg row reports - 1%mid on an inverted leg.
/ .
/ A price that is not positive and finite is not a quote (#3143): a vendor's empty side written as 0, or a -1 sentinel,
/ would otherwise set a mid of half the market and a 1%0 rate. Such a leg is priced as one with no book.
/ @param syms the leg per row, null where the route has no such leg
/ @param inverted whether the route inverts that leg, per row
/ @param r the variant's price per row: table bid, ask, mid
/ @return table bid, ask (oriented), cbid, cask (what the chain multiplies) and mid (the leg's own, un-oriented)
/ @eg .qpipe.transform.markout_core.orient[enlist `EURUSD;enlist 1b;([] bid:enlist 1.25; ask:enlist 1.5; mid:enlist 1.375)]`bid  ->  enlist 0.6666666666666666
/ @eg .qpipe.transform.markout_core.orient[enlist `EURUSD;enlist 0b;([] bid:enlist 0f; ask:enlist 1.5; mid:enlist 0.75)]`mid  ->  enlist 0n
.qpipe.transform.markout_core.orient:{[syms;inverted;r]
    live:not null syms;
    / a side or mid that is present but not a price voids the leg's book: every one of its prices is null
    bad:live & .qpipe.transform.markout_core.not_price[r`bid] or .qpipe.transform.markout_core.not_price[r`ask] or .qpipe.transform.markout_core.not_price[r`mid];
    r:update bid:?[bad;0n;bid], ask:?[bad;0n;ask], mid:?[bad;0n;mid] from r;
    ob:?[live;?[inverted;1f%r`ask;r`bid];1f];
    oa:?[live;?[inverted;1f%r`bid;r`ask];1f];
    / the declared mid, oriented; where it is not the midpoint of the variant's own bid and ask both chain sides are it
    om:?[inverted;1f%r`mid;r`mid];
    midpoint:0.5*((r`bid)+r`ask);
    declared:live & not (r`mid)=midpoint;
    ([] bid:ob; ask:oa; cbid:?[declared;om;ob]; cask:?[declared;om;oa]; mid:?[live;r`mid;0n])}

/ Whether each value is present but not a price - zero, negative or infinite. A null is absent, not this.
/ @param x floats
/ @return a boolean per value
/ @eg .qpipe.transform.markout_core.not_price[0 -1 0w 0n 1.5]  ->  11100b
.qpipe.transform.markout_core.not_price:{[x] (not null x) & not (x>0f) & x<0w}

/ The mid of a chain of oriented legs: half the sum of the products of their chain sides, cbid and cask where a leg has
/ them (orient: a variant whose mid is not the midpoint of its bid and ask is chained at that mid), else bid and ask.
/ For one leg of a variant that declares another mid the chain is that mid; for any leg of a midpoint variant it is
/ half the sum of the products of the bids and of the asks.
/ @param books a list of tables bid, ask and optionally cbid, cask, one per leg
/ @return the chain's mid, a float per row; null when any leg has no book
/ @eg .qpipe.transform.markout_core.chain_mid[enlist ([] bid:1.1 1.2; ask:1.3 1.4)]  ->  1.2 1.3
.qpipe.transform.markout_core.chain_mid:{[books]
    bids:{$[`cbid in cols x; x`cbid; x`bid]} each books;
    asks:{$[`cask in cols x; x`cask; x`ask]} each books;
    total:(prd bids)+prd asks;
    0.5*total}

/ Private: how the legs are priced at some instants - a function of (syms; times; clocks). Under a variant it is
/ .qetl.reference.at with that variant; under a reference policy (#2996) each row's rule is selected from its
/ INSTRUMENT and the instant, and every leg of the row is priced under that rule, so a row has one rule per instant.
/ @private
.qpipe.transform.markout_core.pricer:{[ref;tob;max_age;syms;times]
    if[not .qetl.reference.policy.is ref; :.qetl.reference.at[ref;tob;max_age;;;]];
    .qetl.reference.policy.at[ref;.qetl.reference.policy.select[ref;syms;times];tob;max_age;;;]}

/ Private: every leg's oriented book at the given instants, priced by pr (pricer): `same`, from books on each row's
/ own clock, and `any`, from every book - how a mismatch is told from a gap.
/ @private
.qpipe.transform.markout_core.leg_books:{[pr;lg;times;clk]
    per:{[pr;lg;times;clk;k]
        syms:(lg`legs) k;
        flips:(lg`invs) k;
        r:pr[syms;times;clk];
        `same`any!(.qpipe.transform.markout_core.orient[syms;flips;r`same];.qpipe.transform.markout_core.orient[syms;flips;r`any])}[pr;lg;times;clk] each til count lg`legs;
    `same`any!(per[;`same];per[;`any])}

/ Private: one row per (execution, horizon), execution-major: the execution, its
/ resolution, the horizon and the two instants.
/ @private
.qpipe.transform.markout_core.frame:{[domain;spec;exe]
    hs:.qpipe.transform.markout_core.horizons_of[spec];
    n:count exe;
    m:count hs;
    src:"j"$raze m#'til n;
    rows:exe src;
    / one resolution per execution (a domain with resolve_at resolves by instrument AND venue), repeated for its horizons
    r:(.qpipe.transform.markout_routes.resolution_rows[domain;spec;exe]) src;
    hz:hs (n*m)#til m;
    t0:rows`source_time;
    fr:([] ri:til n*m; time:t0+0D|max hs; source_time:t0; clock:rows`clock; venue:rows`venue; fill_id:rows`fill_id; sym:rows`sym;
        side:rows`side; size:rows`size; horizon:hz; price:rows`price; quote_ccy:r`quote_ccy;
        legs:r`legs; invs:r`invert; t0:t0; t1:t0+hz);
    fr:$[`routes in cols r; fr,'([] routes:r`routes; route_invert:r`route_invert; route_unit:r`route_unit); fr];
    $[`cap in key domain; update t1:t1&domain[`cap][spec;fr] from fr; fr]}

/ Private: why a row's reference is missing - `ok when present, the mismatch
/ status when only another clock has a book, `unavailable otherwise.
/ @private
.qpipe.transform.markout_core.cause:{[ref;ref_any;avail]
    ?[not avail; `unavailable;
      ?[not null ref; `ok;
        ?[not null ref_any; .qpipe.transform.markout_core.mismatch_status; `unavailable]]]}

/ Private: the money, the conversion and the status of every component row.
/ @private
.qpipe.transform.markout_core.finish:{[cid;fr;rt;c]
    f:fr c`ri;
    r:(key rt)!(value rt)@\:c`ri;
    qa:(f`size)*c`move;
    priced:((c`cause)=`ok) and not null r`rate;
    / open question 6: only report_amount is null without a rate; quote_amount needs none
    ra:?[priced; qa*r`rate; 0n];
    / a null size is scored, not refused (open question 13, decided): the move is kept and the money is null, so the
    / row says no_size rather than reading as an ok row that contributes nothing. unavailable > clock_mismatch >
    / no_size > no_rate > ok.
    st:?[(c`cause)<>`ok; c`cause; ?[null f`size; `no_size; ?[null r`rate; `no_rate; c`dstatus]]];
    ([] time:f`time; source_time:f`source_time; clock:f`clock; venue:f`venue; fill_id:f`fill_id; sym:f`sym; side:f`side; size:f`size;
        horizon:f`horizon; kind:c`kind; step:c`step; price:f`price; quote_ccy:f`quote_ccy; ref_t0:f`ref_t0; ref_t1:f`ref_t1;
        move:c`move; quote_amount:qa; rate:r`rate; rate_source:r`rate_source;
        rate_sym:r`rate_sym; rate_time:r`rate_time; report_amount:ra; markout_mid:f`markout_mid; markout_spread:f`markout_spread; markout_vol:f`markout_vol; measure_status:f`measure_status;
        status:st; config_id:(count c)#cid)}

/ Score executions against market_data at every horizon of the spec.
/ .
/ Pure: a function of its four arguments. The same call serves a live job and a
/ bounded window, so the two cannot score differently.
/ @param domain the domain dictionary (resolve, convert, keys and optionally validate, available, attribute)
/ @param spec dict horizons, report_ccy, rate_timing and optionally max_age, rates and the domain's keys
/ @param exe executions: source_time, venue, sym, side, size, price, fill_id, clock
/ @param md the top of book (market_data_in): source_time, sym, source, bid, ask and clock, ARRANGED - sorted by sym, source, source_time with p# on sym; read as it is, never sorted or copied
/ @return the core's result, in execution order then horizon order then component order
/ @throws error when the spec or the domain is malformed, an input lacks a column or md is not arranged
/ @eg count .qpipe.transform.markout_core.calc[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;0#.qpipe.transform.markout_core.executions_in;0#.qpipe.transform.markout_core.market_data_in]  ->  0
.qpipe.transform.markout_core.calc:{[domain;spec;exe;md]
    .qetl.mapped.checking[{[domain;spec;exe;md;unused_arg]
        spec:.qpipe.transform.markout_core.validate[domain;spec];
        .qpipe.transform.markout_core.score_prepared[domain;spec;.qpipe.transform.markout_core.prepare[domain;spec;exe;md]]}[domain;spec;exe;md]]}

/ Private: what a calculation holds the same whatever reference variant scores it: the executions, frame, legs, books and
/ conversion rates. Nothing here reads the spec's `reference`, so one preparation serves every variant (#3102).
/ @private
.qpipe.transform.markout_core.prepare:{[domain;spec;exe;md]
    .qf.util.require_cols[`markout_core;`executions;exe;cols .qpipe.transform.markout_core.executions_in];
    .qf.util.require_cols[`markout_core;`market_data;md;cols .qpipe.transform.markout_core.market_data_in];
    exe:.qpipe.transform.markout_core.last_delivery[exe]; w:.qpipe.transform.markout_core.why[domain;spec;exe];
    .qetl.metrics.count_items[`markout_excluded;w]; exe:exe where null w; / each reason a fill was left out, counted (#3571)
    if[0=count exe; :enlist[`exe]!enlist exe];
    fr:.qpipe.transform.markout_core.frame[domain;spec;exe];
    lg:.qpipe.transform.markout_routes.chain_legs[fr];
    / the input is read as it is - checked, never sorted or copied (a mapped partition must stay mapped)
    tob:.qetl.mapped.require_arranged[`markout_core;.qetl.mapped.market_order[];md];
    / execution-major, m rows each: the first row of each execution, and each row's execution
    m:(count fr) div count exe; i:m*til count exe; ex:(til count fr) div m;
    rt:$[spec[`rate_timing]=`execution; .qpipe.transform.markout_routes.expand[ex;] .qpipe.transform.markout_rates.rates_at[domain;spec;tob;fr[`quote_ccy] i;fr[`clock] i;fr[`t0] i];
        .qpipe.transform.markout_rates.rates_at[domain;spec;tob;fr`quote_ccy;fr`clock;fr`t1]];
    `exe`fr`lg`tob`rt!(exe;fr;lg;tob;rt)}

/ Private: a prepared calculation scored under one validated spec (one variant), inside calc's checking scope.
/ @private
.qpipe.transform.markout_core.score_prepared:{[domain;spec;p]
    if[0=count p`exe; :.qpipe.transform.markout_routes.flagged[domain;0#.qpipe.transform.markout_core.result;`long$();()]];
    exe:p`exe; fr:p`fr; lg:p`lg; tob:p`tob; rt:p`rt; ma:spec`max_age; vr:spec`reference;
    / t0 and t1 are priced independently (a policy selects a rule per instant); t0 once per execution, expanded (#3102)
    r0:.qpipe.transform.markout_routes.t0_refs[domain;spec;tob;fr;lg;count exe;ma;vr];
    pr1:.qpipe.transform.markout_core.pricer[vr;tob;ma;fr`sym;fr`t1];
    rf:$[`routes in cols fr;
        .qpipe.transform.markout_routes.routed_refs[domain;spec;tob;fr;pr1;r0];
        .qpipe.transform.markout_routes.single_refs[fr;lg;pr1;r0]];
    ref0:rf`ref0; ref1:rf`ref1;
    fr:update ref_t0:ref0, ref_t1:ref1 from fr;
    xc:`symbol$();
    avail:$[`available in key domain; domain[`available][spec;fr]; (count fr)#1b];
    k0:.qpipe.transform.markout_core.cause[ref0;rf`any0;avail];
    k1:.qpipe.transform.markout_core.cause[ref1;rf`any1;avail];
    side:`float$fr`side;
    mv:{[cause;m] ?[cause=`ok; m; 0n]};
    n:count fr;
    c:([] ri:til n; ord:n#0; kind:n#`total; step:n#0; move:mv[k1;side*(ref1-fr`price)]; cause:k1; dstatus:n#`ok),
      ([] ri:til n; ord:n#1; kind:n#`execution; step:n#0; move:mv[k0;side*(ref0-fr`price)]; cause:k0; dstatus:n#`ok);
    if[`attribute in key domain;
        a:domain[`attribute][spec;fr;lg;`at0`at1!(rf`bk0;rf`bk1)];
        if[not (98h=type a) and all `ri`kind`step`move in cols a; '"markout_core: attribute must return a table ri, kind, step, move"];
        / an attributed row the reference could not price takes its pair's cause
        ca:?[(k1 a`ri)<>`ok; k1 a`ri; ?[null a`move; `unavailable; `ok]];
        ds:$[`status in cols a; a`status; (count a)#`ok];
        / any other column the domain returns rides along on its own rows (null on the core's)
        xc:(cols a) except `ri`kind`step`move`status;
        arows:([] ri:a`ri; ord:(count a)#2; kind:a`kind; step:"j"$a`step; move:?[ca=`ok;"f"$a`move;0n]; cause:ca; dstatus:ds);
        c:c uj $[count xc; arows,'xc#a; arows]];
    c:`ri`ord xasc c;
    fr:flip (flip fr),.qpipe.transform.markout_measures.measures[fr;ref0;ref1;rf`bid0;rf`ask0;k0;k1;
        $[`vol_lookback in key spec; .qpipe.transform.markout_measures.vol_sigma[domain;spec;tob;fr;count exe;ma;vr]; (::)]];
    out:.qpipe.transform.markout_core.finish[.qpipe.transform.config_markout.id[domain;spec];fr;rt;c];
    out:(cols .qpipe.transform.markout_core.result)#out;
    out:$[count xc; out,'xc#c; out];
    / a domain's flag column: set when the reference at either instant of the row's pair was crossed (#3476)
    .qpipe.transform.markout_routes.flagged[domain;out;c`ri;(rf`crossed0) or rf`crossed1]}

/ The top of book in the order the core requires, for an INPUT THAT IS NOT ALREADY IN IT: a live job's buffer
/ (rows in arrival order) or a hand-built example. A table that is arranged - what a twin's source reads from the
/ mapped HDB - is returned untouched, so nothing a partition holds is ever copied here.
/ @param md a top-of-book table
/ @return md itself when arranged, else its rows sorted by sym, source, source_time with p# on sym
/ @eg attr .qpipe.transform.markout_core.arranged[([] source_time:2#2026.09.17D10:00:00.000000000; sym:`GBPUSD`EURUSD; source:2#`a; bid:2#1f; ask:2#2f; clock:2#`venue)]`sym  ->  `p
.qpipe.transform.markout_core.arranged:{[md]
    $[count .qetl.mapped.arranged[.qetl.mapped.market_order[];md]; .qetl.mapped.arrange[.qetl.mapped.market_order[];md]; md]}

/ Score executions against a top of book that may arrive in any order: `calc` after `arranged`. What a domain's
/ transform calls, so a live buffer and a twin's read take the same road; `calc` stays the strict core.
/ @param domain the domain dictionary
/ @param spec the spec
/ @param exe executions
/ @param md the top of book, in any order
/ @return the core's result, as calc
/ @throws error as calc
/ @eg count .qpipe.transform.markout_core.score[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;0#.qpipe.transform.markout_core.executions_in;0#.qpipe.transform.markout_core.market_data_in]  ->  0
.qpipe.transform.markout_core.score:{[domain;spec;exe;md]
    .qpipe.transform.markout_core.calc[domain;spec;exe;.qpipe.transform.markout_core.arranged md]}

/ Declare a markout transform of a domain under a spec.
/ .
/ The spec is validated here, so a misspelt key or a refused conversion pair
/ fails when the job is declared, not when its first window runs.
/ @param name the transform's name
/ @param domain the domain dictionary
/ @param spec the spec
/ @param examples hand-worked examples (`inputs`expected dicts) of executions and market_data
/ @return name
/ @throws error naming what is wrong with the spec or the declaration
/ @eg .qpipe.transform.markout_core.declare[`markout_core_eg;.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;.qpipe.transform.markout_core.fixture_examples[]]  ->  `markout_core_eg
.qpipe.transform.markout_core.declare:{[name;domain;spec;examples]
    spec:.qpipe.transform.markout_core.validate[domain;spec];
    .qetl.transform.define[name;`inputs`output`fn`examples!(
        (.qpipe.transform.markout_core.input_names)!(.qpipe.transform.markout_core.executions_in;.qpipe.transform.markout_core.market_data_in);
        .qpipe.transform.markout_core.result;
        .qpipe.transform.markout_core.score[domain;spec;;];
        examples)]}

/ ------------------------------------------------------ A TABLE-DRIVEN DOMAIN

/ A domain declared as data: every instrument's quote currency, legs and
/ inversion, and every conversion pair's leg, in two tables. It is how an
/ instrument whose symbol does not spell its currency - an equity - is priced
/ (the contract: declared per instrument), and how the examples below run
/ without the core knowing any asset class.
/ @param inst table sym, quote_ccy, legs, invert
/ @param conv table quote_ccy, report_ccy, leg, invert
/ @return a domain dictionary with resolve, convert, no keys, the name `table and a revision that is the digest of the two tables
/ @eg .qpipe.transform.markout_core.table_domain[([] sym:enlist `ACME; quote_ccy:enlist `USD; legs:enlist enlist `ACME; invert:enlist enlist 0b);0#([] quote_ccy:`symbol$(); report_ccy:`symbol$(); leg:`symbol$(); invert:`boolean$())][`resolve][()!();enlist `ACME]`quote_ccy  ->  enlist `USD
.qpipe.transform.markout_core.table_domain:{[inst;conv]
    resolve:{[inst;unused_spec;syms]
        pick:{[inst;s] i:(inst`sym)?s; $[i<count inst; (1b;(inst`quote_ccy) i;(inst`legs) i;(inst`invert) i); (0b;`;`symbol$();`boolean$())]}[inst];
        rows:pick each syms;
        ([] sym:syms; ok:`boolean$rows[;0]; quote_ccy:`symbol$rows[;1]; legs:rows[;2]; invert:rows[;3])}[inst];
    convert:{[conv;unused_spec;qs;rep]
        pick:{[conv;rep;q]
            r:select from conv where quote_ccy=q, report_ccy=rep;
            $[count r; (1b;first r`leg;first r`invert); (0b;`;0b)]}[conv;rep];
        rows:pick each qs;
        ([] ok:`boolean$rows[;0]; leg:`symbol$rows[;1]; invert:`boolean$rows[;2])}[conv];
    / the rules ARE the two tables, so their digest is their revision
    rev:.qpipe.transform.config_markout.table_revision[inst;conv];
    `resolve`convert`keys`name`revision`datasets!(resolve;convert;`symbol$();`table;rev;`symbol$())}

/ ------------------------------------------------------------- THE EXAMPLES

/ The fixture instruments and conversions of the examples: a currency pair, a
/ crypto pair and an equity, declared as data. Nothing in the core is told
/ which is which.
.qpipe.transform.markout_core.fixture_domain:.qpipe.transform.markout_core.table_domain[
    ([] sym:`USDJPY,`$("BTC-USDT";"ACME");
        quote_ccy:`JPY`USDT`USD;
        legs:(enlist `USDJPY;enlist `$"BTC-USDT";enlist `ACME);
        invert:(enlist 0b;enlist 0b;enlist 0b));
    ([] quote_ccy:enlist `JPY; report_ccy:enlist `USD; leg:enlist `USDJPY; invert:enlist 1b)]

/ The fixture spec: report in USD; JPY is converted at the book of USDJPY on
/ source a at the execution, and USDT is declared worth exactly 1 USD.
.qpipe.transform.markout_core.fixture_spec:`horizons`report_ccy`rate_timing`rates!(enlist 0D00:00:10;`USD;`execution;`JPY`USDT!(`a`USDJPY;1f))

/ The fixture examples, see the arithmetic above the declaration below.
/ @return the declared transform's examples
/ @eg count .qpipe.transform.markout_core.fixture_examples[]  ->  3
.qpipe.transform.markout_core.fixture_examples:{[]
    t:2026.09.17D10:00:00;
    bk:{[tm;sym;src;clk;bid;ask] ([] source_time:enlist tm; sym:enlist sym; source:enlist src; bid:enlist bid; ask:enlist ask; clock:enlist clk)};
    fx_e:([] source_time:enlist t; venue:enlist `a; sym:enlist `USDJPY; side:enlist 1; size:enlist 1e6; price:enlist 150f; fill_id:enlist "fx1"; clock:enlist `venue);
    fx_m:(bk[t-0D00:00:01;`USDJPY;`a;`venue;150f;150f]),(bk[t+0D00:00:09;`USDJPY;`a;`venue;150.05;150.05]);
    cr_e:([] source_time:enlist t; venue:enlist `x; sym:enlist `$"BTC-USDT"; side:enlist 1; size:enlist 0.5; price:enlist 61998f; fill_id:enlist "cr1"; clock:enlist `venue);
    cr_m:raze (bk[t-0D00:00:01;`$"BTC-USDT";`a;`venue;61990f;62010f];bk[t-0D00:00:01;`$"BTC-USDT";`b;`venue;61995f;62005f];
        bk[t+0D00:00:09;`$"BTC-USDT";`a;`venue;62010f;62030f];bk[t+0D00:00:09;`$"BTC-USDT";`b;`venue;62015f;62025f]);
    eq_e:([] source_time:enlist t; venue:enlist `n; sym:enlist `ACME; side:enlist -1; size:enlist 100f; price:enlist 50.5; fill_id:enlist "eq1"; clock:enlist `receipt);
    eq_m:(bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25]),(bk[t+0D00:00:09;`ACME;`q;`receipt;50.5;51f]);
    / the expected rows share their columns; only the numbers differ
    row:{[d]
        ([] time:2#d[`t]+0D00:00:10; source_time:2#d`t; clock:2#d`clock; venue:2#d`venue; fill_id:2#enlist string d`id; sym:2#d`sym; side:2#d`side; size:2#d`size;
            horizon:2#0D00:00:10; kind:`total`execution; step:2#0; price:2#d`price; quote_ccy:2#d`qccy; ref_t0:2#d`r0; ref_t1:2#d`r1;
            move:d`moves; quote_amount:(d`size)*d`moves; rate:2#d`rate; rate_source:2#d`rsrc; rate_sym:2#d`rsym; rate_time:2#d`rtime;
            report_amount:(d`rate)*(d`size)*d`moves; markout_mid:2#d`mid; markout_spread:2#d`spr; markout_vol:2#0n; measure_status:2#d`mst; status:2#`ok; config_id:2#.qpipe.transform.config_markout.id[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.validate[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec]])};
    / USDJPY buy of 1,000,000 at 150.00; the reference is 150.00 at the execution and 150.05 at +10s
    / (the book of +9s is within max_age): total move 0.05 JPY, 50,000 JPY, at 1/150.00 USD per JPY.
    / The move is written as 150.05-150 because 0.05 is not what that subtraction yields in a float.
    fx_x:row`t`clock`venue`id`sym`side`size`price`qccy`r0`r1`moves`rate`rsrc`rsym`rtime`mid`spr`mst!(t;`venue;`a;`fx1;`USDJPY;1;1e6;150f;`JPY;150f;150.05;(150.05-150f),0f;1f%150f;`a;`USDJPY;t-0D00:00:01;150.05-150f;0n;`no_spread);
    / BTC-USDT buy of 0.5 at 61998: best bid 61995 and best ask 62005 across a and b give 62000 at the
    / execution; 62015 and 62025 give 62020 at +10s. Moves 22 and 2 USDT; USDT is declared 1 USD.
    cr_x:row`t`clock`venue`id`sym`side`size`price`qccy`r0`r1`moves`rate`rsrc`rsym`rtime`mid`spr`mst!(t;`venue;`x;`cr1;`$"BTC-USDT";1;0.5;61998f;`USDT;62000f;62020f;22 2f;1f;`fixed;`;0Np;20f;4.4;`ok);
    / ACME sell of 100 at 50.5 on the receipt clock: mid 50.00 at the execution and 50.75 at +10s. Moves
    / -(50.75-50.5) = -0.25 and -(50-50.5) = 0.5; USD is the reporting currency, so the rate is 1.
    eq_x:row`t`clock`venue`id`sym`side`size`price`qccy`r0`r1`moves`rate`rsrc`rsym`rtime`mid`spr`mst!(t;`receipt;`n;`eq1;`ACME;-1;100f;50.5;`USD;50f;50.75;-0.25 0.5;1f;`fixed;`;0Np;-0.75;-1f;`ok);
    (`inputs`expected!(.qpipe.transform.markout_core.input_names!(fx_e;fx_m);fx_x);
     `inputs`expected!(.qpipe.transform.markout_core.input_names!(cr_e;cr_m);cr_x);
     `inputs`expected!(.qpipe.transform.markout_core.input_names!(eq_e;eq_m);eq_x))}

\d .

/ The core as a declared transform over the fixture domain and spec, so its
/ examples are verified on every run of the suite. A domain's job declares its
/ own with the same function.
/ .
/ Worked by hand, each at the single horizon of 10s with max_age 5s.
/ .
/ A USDJPY buy of 1,000,000 at 150.00 (the contract's worked example). The
/ reference is 150.00 at the execution (a locked book 1s earlier) and 150.05 at
/ +10s (a locked book 9s on). The move is 0.05 JPY and the money 50,000 JPY; the
/ execution's own move is 0. JPY converts through the inverted USDJPY book of
/ source a at the execution, 1/150.00 USD per JPY, so the total is 333.33 USD.
/ .
/ A BTC-USDT buy of 0.5 at 61998 across venues a and b. At the execution the best
/ bid is 61995 (b) and the best ask 62005 (b): mid 62000. At +10s 62015 and
/ 62025: mid 62020. The total move is 22 and the execution's 2 USDT; the money 11
/ and 1 USDT, and USDT is declared worth 1 USD.
/ .
/ An ACME sell of 100 at 50.5, a fixture equity on the receipt clock. The mid is
/ 50.00 at the execution and 50.75 at +10s: the total move is -(50.75-50.5) =
/ -0.25 and the execution's +0.5, worth -25 and +50 USD. Its quote currency is the
/ reporting one, so the rate is 1: the core assumes nothing about currency pairs.
.qpipe.transform.markout_core.declare[`markout_core;.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;.qpipe.transform.markout_core.fixture_examples[]];
