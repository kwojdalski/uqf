// test_attribution.q - tests for markout attribution routes
// (src/pricing/attribution_routes.q, .qf.mkt) and cross_markout_attribution
// (src/execution/execution_attribution.q, .qf.exec), #1213. The default
// convention is a PROPOSED, unapproved one; these tests pin what it does, not
// that it is right.


.qt.qf.exec.attribution.tm_zero:2026.01.01D00:00:00.000000000;
.qt.qf.exec.attribution.tm_one:2026.01.01D00:00:01.000000000;

/ One top-of-book row: a mid with a 2-pip spread around it.
.qt.qf.exec.attribution.mk_row:{[tm;sym;mid]
    `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes!(tm;sym;enlist mid-0.0001;enlist 1e9;enlist mid+0.0001;enlist 1e9)};

/ Quotes for the (sym;mid_t0;mid_t1) triples given, sorted `sym`time.
.qt.qf.exec.attribution.mk_quotes:{[specs]
    rows:raze {[s] (.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_zero;s 0;s 1];.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_one;s 0;s 2])} each specs;
    `sym`time xasc flip flip rows};

.qt.qf.exec.attribution.specs_route:{((`EURUSD;1.10;1.12);(`EURPLN;4.30;4.35))};
.qt.qf.exec.attribution.specs_with_direct:{.qt.qf.exec.attribution.specs_route[],enlist (`USDPLN;3.9;3.8)};

.qt.qf.exec.attribution.conv:.qf.mkt.attribution_convention;

.qt.qf.exec.attribution.tm_two:2026.01.01D00:00:02.000000000;

/ --- desk review fixture (#1213) ---------------------------------------
/ Mids at 0s, 1s, 2s. EURUSD is a G10 direct; USDPLN bridges via EUR with an
/ inverted first leg; AUDPLN is EURAUD(inv)+EURPLN; EURMXN is EURUSD+USDMXN
/ (EM via USD). GBPPLN has a direct book but its prescribed EURGBP leg has
/ none, so it is unavailable, never rerouted.
.qt.qf.exec.attribution.review_fixture_specs:{(
    (`EURUSD;1.10;1.12;1.13);(`EURPLN;4.30;4.35;4.34);(`EURAUD;1.60;1.62;1.61);
    (`USDMXN;17.0;17.1;17.2);(`GBPPLN;5.40;5.45;5.48))};

.qt.qf.exec.attribution.review_fixture_quotes:{
    rows:raze {[s] (.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_zero;s 0;s 1];.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_one;s 0;s 2];.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_two;s 0;s 3])} each .qt.qf.exec.attribution.review_fixture_specs[];
    `sym`time xasc flip flip rows};

/ A buy at 0s and a sell at 1s in each of five pairs.
.qt.qf.exec.attribution.review_fixture_trades:{
    pairs:`EURUSD`USDPLN`AUDPLN`EURMXN`GBPPLN;
    ([] time:(2*count pairs)#.qt.qf.exec.attribution.tm_zero,.qt.qf.exec.attribution.tm_one; sym:raze pairs,'pairs; side:(2*count pairs)#1 -1)};

.qt.qf.exec.attribution.legs_of:{[pair] (.qf.mkt.attribution_route pair)`leg};

/ --- routes ------------------------------------------------------------

.qt.qf.exec.attribution.test_g10_pairs_are_direct:{[t]
    pairs:`EURUSD`USDJPY`GBPUSD`AUDUSD`USDCAD`USDCHF`EURGBP`AUDNZD`EURJPY`NOKSEK;
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of each pairs;enlist each pairs;"every G10 pair is a one-leg route of itself"];
    .qunit.assertEquals[(.qf.mkt.attribution_route `EURUSD)`invert;enlist 0b;"EURUSD is not inverted"]};

.qt.qf.exec.attribution.test_eurusd_is_direct_usdpln_goes_via_eur:{[t]
    r:.qf.mkt.attribution_route `USDPLN;
    .qunit.assertEquals[r`leg;`EURUSD`EURPLN;"USDPLN -> EURUSD + EURPLN"];
    .qunit.assertEquals[r`invert;10b;"with EURUSD inverted (USD -> EUR) and EURPLN as quoted"];
    .qunit.assertEquals[r`step;1 2;"steps are in chain order"]};

.qt.qf.exec.attribution.test_em_bridge_rules:{[t]
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of[`EURPLN];enlist `EURPLN;"PLN against its bridge is direct"];
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of[`USDZAR];enlist `USDZAR;"ZAR against its USD bridge is direct"];
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of[`PLNHUF];`EURPLN`EURHUF;"two EUR-bridged EM currencies meet at EUR"];
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of[`GBPPLN];`EURGBP`EURPLN;"a G10 currency to PLN goes via EUR"];
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of[`PLNZAR];`EURPLN`EURUSD`USDZAR;"EUR-bridged and USD-bridged EM join through EUR/USD"];
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of[`EURZAR];enlist `EURZAR;"a designated direct pair stays direct"];
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of[`AUDZAR];`AUDUSD`USDZAR;"G10 to a USD-bridged EM currency goes via USD"]};

.qt.qf.exec.attribution.test_inverse_pairs_reverse_and_flip:{[t]
    r:.qf.mkt.attribution_route `PLNUSD;
    .qunit.assertEquals[r`leg;`EURPLN`EURUSD;"PLNUSD is USDPLN's legs reversed"];
    .qunit.assertEquals[r`invert;10b;"with every flag flipped"];
    r2:.qf.mkt.attribution_route `USDEUR;
    .qunit.assertEquals[(r2`leg;r2`invert);(enlist `EURUSD;enlist 1b);"an inverse direct pair is one inverted leg"]};

.qt.qf.exec.attribution.test_exception_overrides_the_rules:{[t]
    c:.qt.qf.exec.attribution.conv;
    c[`exceptions]:([] pair:enlist `GBPPLN; legs:enlist `GBPUSD`USDPLN);
    c[`version]:`desk_override;
    r:.qf.mkt.attribution_route_with[c;`GBPPLN];
    .qunit.assertEquals[r`leg;`GBPUSD`USDPLN;"the exception's legs win over the EUR bridge rule"];
    .qunit.assertEquals[r`invert;00b;"orientation is derived from the legs"];
    .qunit.assertEquals[r`version;2#`desk_override;"and the route carries that convention's version"];
    .qunit.assertEquals[.qt.qf.exec.attribution.legs_of[`GBPPLN];`EURGBP`EURPLN;"the default convention is untouched"];
    bad:c;
    bad[`exceptions]:([] pair:enlist `GBPPLN; legs:enlist `EURUSD`USDPLN);
    .qunit.assertThrows[{.qf.mkt.attribution_route_with[x;`GBPPLN]};bad;"*does not continue from GBP*";"an exception that does not start at the base is refused"]};

.qt.qf.exec.attribution.test_unsupported_and_degenerate_pairs_are_refused:{[t]
    .qunit.assertThrows[{.qf.mkt.attribution_route x};`USDXYZ;"*unsupported currency XYZ in USDXYZ*";"unknown currency named"];
    .qunit.assertThrows[{.qf.mkt.attribution_route x};`EURRUB;"*not in convention proposed_v1";"unknown currency names the convention"];
    .qunit.assertThrows[{.qf.mkt.attribution_route x};`EUREUR;"*same currency on both sides*";"a pair of one currency"]};

.qt.qf.exec.attribution.test_convention_check_refuses_malformed_conventions:{[t]
    .qunit.assertTrue[(.qf.mkt.attribution_convention_check .qt.qf.exec.attribution.conv)~.qt.qf.exec.attribution.conv;"the default convention passes its own check"];
    bad:.qt.qf.exec.attribution.conv;
    bad[`currencies]:update bridge:`PLN from .qt.qf.exec.attribution.conv`currencies where ccy=`HUF;
    .qunit.assertThrows[.qf.mkt.attribution_convention_check;bad;"*must be its own bridge*";"a bridge that is itself bridged is refused"];
    bad2:.qt.qf.exec.attribution.conv;
    bad2[`direct]:enlist `USDEUR;
    .qunit.assertThrows[.qf.mkt.attribution_convention_check;bad2;"*must be canonical*";"a non-canonical direct pair is refused"]};

/ #2553: an exception keyed by a non-canonical pair passed the check and then
/ never applied for either spelling; so did a pair outside the convention, and
/ of two rows for one pair only the first ever did.
.qt.qf.exec.attribution.test_convention_check_refuses_exceptions_that_would_never_apply:{[t]
    c:.qt.qf.exec.attribution.conv;
    f:{[c;ex] c[`exceptions]:ex; .qf.mkt.attribution_convention_check c}[c];
    .qunit.assertThrows[f;([] pair:enlist `PLNUSD; legs:enlist `USDPLN);
        "attribution_convention: exception pairs must be canonical (base ranks before quote) and in the convention, not PLNUSD";
        "an exception keyed PLNUSD is refused"];
    .qunit.assertThrows[f;([] pair:enlist `EURRUB; legs:enlist `EURRUB);
        "attribution_convention: exception pairs must be canonical*";"so is one on a pair outside the convention"];
    .qunit.assertThrows[f;([] pair:`USDPLN`USDPLN; legs:(enlist `USDPLN;`EURUSD`EURPLN));
        "attribution_convention: duplicate exception pair USDPLN";"and a pair listed twice"];
    ok:f ([] pair:enlist `USDPLN; legs:enlist enlist `USDPLN);
    .qunit.assertEquals[.qf.mkt.attribution_route_with[ok;`USDPLN]`leg;enlist `USDPLN;"a canonical exception still passes and applies"]};

/ Walk a route currency by currency: returns (start;end;ccy list, no repeats?).
.qt.qf.exec.attribution.walk:{[r]
    ends:{[leg;flipped] l:.qf.px.ccy_pair_legs leg; $[flipped;reverse l`base`quote;l`base`quote]}'[r`leg;r`invert];
    chained:all (1_ends[;0])=-1_ends[;1];
    ccys:(first first ends),ends[;1];
    `starts`finish`chained`acyclic!(first first ends;last last ends;chained;(count ccys)=count distinct ccys)};

.qt.qf.exec.attribution.test_every_supported_pair_routes_acyclic_and_oriented:{[t]
    pairs:.qf.mkt.attribution_pairs .qt.qf.exec.attribution.conv;
    .qunit.assertEquals[count pairs;435;"30 currencies give 435 pairs"];
    routes:.qf.mkt.attribution_route each pairs;
    ws:.qt.qf.exec.attribution.walk each routes;
    ends:.qf.px.ccy_pair_legs each pairs;
    .qunit.assertTrue[all ws`chained;"every route chains leg to leg"];
    .qunit.assertTrue[all ws`acyclic;"no route visits a currency twice"];
    .qunit.assertTrue[all (ws`starts)=ends@\:`base;"every route starts at its pair's base currency"] ;
    .qunit.assertTrue[all (ws`finish)=ends@\:`quote;"and ends at its quote currency"];
    .qunit.assertTrue[all 4>count each routes;"no route is longer than 3 legs"];
    multi:routes where 1<count each routes;
    agree:{[r] ((.qf.mkt.ccy_orient_chain r`leg)`inverts)~r`invert} each multi;
    .qunit.assertTrue[all agree;"the library's own chain orientation agrees with every generated flag"];
    .qunit.assertEquals[.qf.mkt.attribution_route each pairs;routes;"deterministic"];
    direct:.qt.qf.exec.attribution.conv`direct;
    .qunit.assertTrue[all 1=count each .qf.mkt.attribution_route each direct;"designated direct pairs stay direct"]};

.qt.qf.exec.attribution.test_inverse_of_every_pair_is_the_reverse_route:{[t]
    pairs:.qf.mkt.attribution_pairs .qt.qf.exec.attribution.conv;
    inv_pairs:{.qf.px.ccy_pair_symbol[x`quote;x`base]} each .qf.px.ccy_pair_legs each pairs;
    fwd:.qf.mkt.attribution_route each pairs;
    bwd:.qf.mkt.attribution_route each inv_pairs;
    ok:all {[f;b] ((reverse f`leg)~b`leg) and (not reverse f`invert)~b`invert}'[fwd;bwd];
    .qunit.assertTrue[ok;"the inverse pair's route is the reversed route with flipped flags, for all pairs"]};

.qt.qf.exec.attribution.test_generic_shortest_path_pricing_is_unchanged:{[t]
    .qunit.assertEquals[.qf.mkt.cross_decomp[`EURUSD`EURPLN`USDPLN;`USDPLN];enlist `USDPLN;"pricing still prefers the direct book"];
    .qunit.assertEquals[.qf.mkt.cross_decomp[`EURUSD`EURPLN;`USDPLN];`EURUSD`EURPLN;"and chains when only those exist"]};

/ --- markout attribution -------------------------------------------------

.qt.qf.exec.attribution.attribute:{[specs] .qf.exec.cross_markout_attribution[.qt.qf.exec.attribution.mk_quotes[specs];`USDPLN;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1]};

.qt.qf.exec.attribution.test_attribution_reconciles_to_total:{[t]
    r:.qt.qf.exec.attribution.attribute[.qt.qf.exec.attribution.specs_route[]];
    legs:select from r where kind=`leg;
    res:first exec pips from r where kind=`residual;
    total:first exec pips from r where kind=`total;
    q:.qt.qf.exec.attribution.mk_quotes[.qt.qf.exec.attribution.specs_route[]];
    expected:.qf.exec.markout[1;.qf.mkt.cross_ref_price_at[q;`USDPLN;.qt.qf.exec.attribution.tm_zero;1];.qf.mkt.cross_ref_price_at[q;`USDPLN;.qt.qf.exec.attribution.tm_one;1];10000];
    .qt.support.assertApprox[total;expected;1e-9;"total is the signed markout of the pair's own reference price"];
    .qt.support.assertApprox[(sum legs`pips)+res;total;1e-9;"legs plus residual reconcile to the total"];
    .qt.support.assertApprox[res;0f;1e-6;"with no direct book the reference IS the route, so the residual is zero"];
    .qunit.assertEquals[legs`status;`ok`ok;"both legs available"];
    .qunit.assertEquals[first exec status from r where kind=`residual;`reconciled;"reconciled status"]};

.qt.qf.exec.attribution.test_attribution_ignores_a_direct_book_but_reports_the_difference_as_residual:{[t]
    base:.qt.qf.exec.attribution.attribute[.qt.qf.exec.attribution.specs_route[]];
    with:.qt.qf.exec.attribution.attribute[.qt.qf.exec.attribution.specs_with_direct[]];
    .qunit.assertEquals[(base`leg);(with`leg);"the legs do not change when a USDPLN book appears"];
    legs_b:select leg,pips from base where kind=`leg;
    legs_w:select leg,pips from with where kind=`leg;
    .qunit.assertEquals[legs_w;legs_b;"leg allocations are identical with or without the direct book"];
    unrelated:.qt.qf.exec.attribution.attribute[.qt.qf.exec.attribution.specs_route[],enlist (`AUDUSD;0.65;0.66)];
    .qunit.assertEquals[select leg,pips from unrelated where kind=`leg;legs_b;"an unrelated book changes nothing"];
    res_w:first exec pips from with where kind=`residual;
    total_w:first exec pips from with where kind=`total;
    .qt.support.assertApprox[(sum exec pips from with where kind=`leg)+res_w;total_w;1e-9;"still reconciles"];
    .qunit.assertTrue[1<abs res_w;"the direct book's disagreement with EURUSD*EURPLN lands in the residual"]};

.qt.qf.exec.attribution.test_missing_prescribed_leg_is_unavailable_not_rerouted:{[t]
    / USDPLN is quoted directly and AUDUSD exists, but the prescribed EURPLN book does not
    r:.qt.qf.exec.attribution.attribute[((`EURUSD;1.10;1.12);(`USDPLN;3.9;3.8))];
    .qunit.assertEquals[(select from r where kind=`leg)`leg;`EURUSD`EURPLN;"the prescribed route is reported unchanged"];
    .qunit.assertEquals[(select from r where kind=`leg)`status;`ok`unavailable;"the missing leg is flagged"];
    .qunit.assertTrue[all null (select from r where kind=`leg)`pips;"every allocation is null"];
    .qunit.assertEquals[first exec status from r where kind=`residual;`unallocated;"nothing was allocated"];
    total:first exec pips from r where kind=`total;
    .qt.support.assertApprox[first exec pips from r where kind=`residual;total;1e-9;"the whole total is residual"];
    .qunit.assertTrue[not null total;"the total still comes from the reference price"]};

/ #1475: the same books spelled EUR/USD or eurusd must allocate identically.
.qt.qf.exec.attribution.test_non_canonical_quote_spelling_allocates_like_canonical:{[t]
    base:.qt.qf.exec.attribution.attribute[.qt.qf.exec.attribution.specs_route[]];
    {[t;base;spell]
        q:.qt.qf.exec.attribution.mk_quotes[.qt.qf.exec.attribution.specs_route[]];
        q:`sym`time xasc update sym:spell each sym from q;
        r:.qf.exec.cross_markout_attribution[q;`USDPLN;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1];
        .qunit.assertEquals[r`status;base`status;"every leg is available whatever the spelling"];
        .qt.support.assertApprox[r`pips;base`pips;1e-9;"allocations, residual and total match the canonical spelling"]}[t;base;] each (
        {`$ssr[string x;"USD";"/USD"]}; {`$ssr[string x;"PLN";"/PLN"]}; {lower x});
    / the per-leg decomposition agrees with the first test's reference values
    q:`sym`time xasc update sym:{s:string x; `$(3#s),"/",3_s} each sym from .qt.qf.exec.attribution.mk_quotes[.qt.qf.exec.attribution.specs_route[]];
    r:.qf.exec.cross_markout_attribution[q;`USDPLN;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1];
    .qunit.assertEquals[(select from r where kind=`leg)`status;`ok`ok;"slash spelling: both legs ok"];
    .qt.support.assertApprox[first exec pips from r where kind=`leg;-698.052;1e-2;"EURUSD leg"];
    .qt.support.assertApprox[first exec pips from r where kind=`residual;0f;1e-6;"reconciled"]};

.qt.qf.exec.attribution.test_attribution_records_the_convention_version:{[t]
    r:.qt.qf.exec.attribution.attribute[.qt.qf.exec.attribution.specs_route[]];
    .qunit.assertEquals[distinct r`version;enlist `proposed_v1;"every row records the version"];
    c:.qt.qf.exec.attribution.conv;
    c[`version]:`v_test;
    r2:.qf.exec.cross_markout_attribution_with[c;.qt.qf.exec.attribution.mk_quotes[.qt.qf.exec.attribution.specs_route[]];`USDPLN;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1];
    .qunit.assertEquals[distinct r2`version;enlist `v_test;"a replacement convention's version is what is recorded"];
    .qunit.assertEquals[r`time;(count r)#.qt.qf.exec.attribution.tm_one;"time leads and is t1"];
    .qunit.assertEquals[first cols r;`time;"time is the leading column"]};

.qt.qf.exec.attribution.test_attribution_sell_side_flips_sign:{[t]
    buy:.qt.qf.exec.attribution.attribute[.qt.qf.exec.attribution.specs_route[]];
    sell:.qf.exec.cross_markout_attribution[.qt.qf.exec.attribution.mk_quotes[.qt.qf.exec.attribution.specs_route[]];`USDPLN;-1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1];
    .qt.support.assertApprox[sell`pips;neg buy`pips;1e-9;"a sell is the buy with every sign flipped"]};

.qt.qf.exec.attribution.test_attribution_refuses_unsupported_currency_and_unsorted_quotes:{[t]
    q:.qt.qf.exec.attribution.mk_quotes[.qt.qf.exec.attribution.specs_route[]];
    .qunit.assertThrows[{.qf.exec.cross_markout_attribution[x;`USDXYZ;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1]};q;"*unsupported currency XYZ*";"unsupported currency"];
    .qunit.assertThrows[{.qf.exec.cross_markout_attribution[x;`USDPLN;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1]};reverse q;"*must be sorted*";"unsorted quotes"]};

/ --- desk review (#1213) ---------------------------------------------------

.qt.qf.exec.attribution.review:{[] .qf.exec.attribution_review[.qt.qf.exec.attribution.review_fixture_quotes[];.qt.qf.exec.attribution.review_fixture_trades[];enlist 0D00:00:01;10000;1]};

.qt.qf.exec.attribution.test_review_matches_hand_computed_totals:{[t]
    r:.qt.qf.exec.attribution.review[];
    / EURUSD: buy 1.10->1.12 = +200 pips, sell 1.12->1.13 = -100 pips
    e:first select from r where pair=`EURUSD,kind=`total;
    .qt.support.assertApprox[e`total_pips;100f;1e-6;"EURUSD total"];
    .qt.support.assertApprox[e`mean_pips;50f;1e-6;"EURUSD mean"];
    .qunit.assertEquals[e`n_trades;2;"two trades"];
    .qunit.assertEquals[count select from r where pair=`EURUSD,kind=`leg;1;"a direct pair has one leg row"];
    / EURMXN = EURUSD*USDMXN: buy 18.7->19.152 = +4520, sell 19.152->19.436 = -2840
    m:first select from r where pair=`EURMXN,kind=`total;
    .qt.support.assertApprox[m`total_pips;1680f;1e-6;"EURMXN total"];
    legs:select from r where pair=`EURMXN,kind=`leg;
    .qunit.assertEquals[legs`leg;`EURUSD`USDMXN;"EM via USD legs"];
    .qunit.assertEquals[distinct r`horizon;enlist 0D00:00:01;"one horizon"];
    .qunit.assertEquals[distinct r`version;enlist `proposed_v1;"version on every row"]};

.qt.qf.exec.attribution.test_review_shares_sum_to_one_with_residual:{[t]
    r:.qt.qf.exec.attribution.review[];
    parts:select s:sum share by pair from r where kind in `leg`residual;
    .qt.support.assertApprox[exec s from parts;(count parts)#1f;1e-9;"leg shares plus residual share are 1 for every pair"];
    tot:select from r where kind=`total;
    .qt.support.assertApprox[tot`share;(count tot)#1f;1e-12;"total share is 1"];
    / the legs and residual add up to the total in pips too
    pair_sums:exec s:sum total_pips by pair from r where kind in `leg`residual;
    totals:exec total_pips by pair from tot;
    .qt.support.assertApprox[pair_sums[`GBPPLN;`s];sum totals`GBPPLN;1e-9;"GBPPLN: all of it is residual"];
    .qt.support.assertApprox[pair_sums[`USDPLN;`s];sum totals`USDPLN;1e-6;"USDPLN reconciles"]};

.qt.qf.exec.attribution.test_review_counts_unavailable_legs_and_never_reroutes:{[t]
    r:.qt.qf.exec.attribution.review[];
    g:select from r where pair=`GBPPLN;
    .qunit.assertEquals[(select from g where kind=`leg)`leg;`EURGBP`EURPLN;"GBPPLN keeps its prescribed route though a GBPPLN book exists"];
    .qunit.assertEquals[(select from g where kind=`leg)`n_unavailable;2 0;"EURGBP unavailable for both trades, EURPLN never"];
    .qunit.assertEquals[first exec n_unavailable from g where kind=`residual;2;"the residual is unallocated for both trades"];
    .qunit.assertTrue[all null (select from g where kind=`leg)`total_pips;"a leg never priced has a null total, not a 0"];
    .qunit.assertEquals[first exec n_unavailable from g where kind=`total;0;"the total itself is available"];
    .qt.support.assertApprox[first exec total_pips from g where kind=`residual;200f;1e-6;"buy 5.40->5.45 +500, sell 5.45->5.48 -300, all residual"];
    .qunit.assertEquals[first exec route from g;`$"EURGBP(inv)+EURPLN";"route text shows the inversion"];
    .qunit.assertEquals[sum exec n_unavailable from r where pair<>`GBPPLN,kind in `leg`total;0;"no other pair has an unavailable leg"]};

/ #1249: USDPLN is quoted only from the second trade's time, so the first trade
/ has no total though its route legs price; it must not enter the leg sums.
.qt.qf.exec.attribution.test_review_skips_trades_without_a_total:{[t]
    t5:2026.01.01D00:00:00.500000000;
    rows:(.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_zero;`EURUSD;1.10];.qt.qf.exec.attribution.mk_row[t5;`EURUSD;1.11];.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_one;`EURUSD;1.12];
        .qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_zero;`EURPLN;4.30];.qt.qf.exec.attribution.mk_row[t5;`EURPLN;4.32];.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_one;`EURPLN;4.35];
        .qt.qf.exec.attribution.mk_row[t5;`USDPLN;3.8919];.qt.qf.exec.attribution.mk_row[.qt.qf.exec.attribution.tm_one;`USDPLN;3.8839]);
    q:`sym`time xasc flip flip rows;
    one:.qf.exec.cross_markout_attribution[q;`USDPLN;1;.qt.qf.exec.attribution.tm_zero;t5;10000;1];
    .qunit.assertTrue[all null (select from one where kind=`leg)`pips;"no total: leg pips are null"];
    .qunit.assertEquals[(select from one where kind=`leg)`status;`unavailable`unavailable;"no total: legs unavailable"];
    .qunit.assertEquals[first exec status from one where kind=`residual;`unavailable;"no total: residual unavailable"];
    tr:([] time:.qt.qf.exec.attribution.tm_zero,t5; sym:`USDPLN`USDPLN; side:1 1);
    r:.qf.exec.attribution_review[q;tr;enlist 0D00:00:00.500000000;10000;1];
    .qt.support.assertApprox[sum exec share from r where kind<>`total;1f;1e-9;"shares over the trades with a total sum to 1"];
    .qunit.assertEquals[exec n_unavailable from r where kind=`leg;1 1;"the trade without a total counts as unavailable on each leg"];
    .qunit.assertEquals[first exec n_unavailable from r where kind=`total;1;"and on the total"]};

.qt.qf.exec.attribution.test_review_horizons_and_pip_factor_dict:{[t]
    q:.qt.qf.exec.attribution.review_fixture_quotes[];
    t_zero:.qt.qf.exec.attribution.tm_zero;
    tr:select from .qt.qf.exec.attribution.review_fixture_trades[] where sym=`EURUSD,time=t_zero;
    r:.qf.exec.attribution_review[q;tr;0D00:00:01 0D00:00:02;(enlist `EURUSD)!enlist 100f;1];
    t_row:select from r where kind=`total;
    .qunit.assertEquals[t_row`horizon;0D00:00:01 0D00:00:02;"one total row per horizon"];
    .qt.support.assertApprox[t_row`total_pips;2 3f;1e-9;"pip_factor 100: 0.02 and 0.03 of price"]};

.qt.qf.exec.attribution.test_review_refuses_bad_input:{[t]
    q:.qt.qf.exec.attribution.review_fixture_quotes[];
    tr:.qt.qf.exec.attribution.review_fixture_trades[];
    .qunit.assertThrows[{.qf.exec.attribution_review[x 0;delete side from x 1;enlist 0D00:00:01;10000;1]};(q;tr);"*missing column side*";"trades without side"];
    .qunit.assertThrows[{.qf.exec.attribution_review[x 0;x 1;`timespan$();10000;1]};(q;tr);"*non-empty list of positive timespans*";"no horizons"];
    / #2537: a long horizon read as nanoseconds, a 1 ns markout of 0 pips
    .qunit.assertThrows[{.qf.exec.attribution_review[x 0;x 1;1000;10000;1]};(q;tr);"attribution_review: horizons must be a timespan or list of timespans*";"a long horizon"];
    / #2542: side 2 doubled every pip, side 0 reported a priced 0
    {[q;tr;s] .qunit.assertThrows[{.qf.exec.attribution_review[x 0;x 1;enlist 0D00:00:01;10000;1]};(q;update side:s from tr where i=0);
        "attribution_review: side must be 1 or -1, got 1 other";"side ",-3!s]}[q;tr] each 2 0 0N}

/ #2541: a keyed trades table (fills keyed on fill_id) threw a bare 'type.
.qt.qf.exec.attribution.test_review_reads_a_keyed_trades_table:{[t]
    q:.qt.qf.exec.attribution.review_fixture_quotes[];
    tr:update fill_id:string 100+i from .qt.qf.exec.attribution.review_fixture_trades[];
    .qunit.assertEquals[.qf.exec.attribution_review[q;`fill_id xkey tr;enlist 0D00:00:01;10000;1];.qf.exec.attribution_review[q;tr;enlist 0D00:00:01;10000;1];"keyed or not, the same review"]};

/ #2432: a pair missing from the pip_factor dict got a null factor, so every
/ trade in it read as n_unavailable - the signal for a missing book.
.qt.qf.exec.attribution.test_review_refuses_a_pair_with_no_pip_factor:{[t]
    pf:`EURUSD`EURPLN`AUDPLN`EURMXN`GBPPLN!5#10000;
    .qunit.assertThrows[.qf.exec.attribution_review[.qt.qf.exec.attribution.review_fixture_quotes[];.qt.qf.exec.attribution.review_fixture_trades[];enlist 0D00:00:01;;1];
        pf;"attribution_review: no pip factor for USDPLN";"a missing factor is not a missing book"]};

.qt.qf.exec.attribution.test_review_pip_factor_keys_are_normalized:{[t]
    q:.qt.qf.exec.attribution.review_fixture_quotes[];
    tr:select from .qt.qf.exec.attribution.review_fixture_trades[] where sym=`EURUSD;
    plain:.qf.exec.attribution_review[q;tr;enlist 0D00:00:01;(enlist `EURUSD)!enlist 100f;1];
    slashed:.qf.exec.attribution_review[q;tr;enlist 0D00:00:01;(enlist `$"EUR/USD")!enlist 100f;1];
    .qunit.assertEquals[slashed;plain;"a key spelt EUR/USD finds the EURUSD trades"]};

/ --- route table -------------------------------------------------------------

.qt.qf.exec.attribution.test_route_table_covers_every_pair_with_inversion_text:{[t]
    rt:.qf.mkt.attribution_route_table .qt.qf.exec.attribution.conv;
    .qunit.assertEquals[rt`pair;.qf.mkt.attribution_pairs .qt.qf.exec.attribution.conv;"one row per supported pair, canonical order"];
    .qunit.assertEquals[first exec route from rt where pair=`AUDPLN;`$"EURAUD(inv)+EURPLN";"AUDPLN bridges via EUR with an inverted first leg"];
    .qunit.assertEquals[first exec usd_route from rt where pair=`AUDPLN;`$"AUDUSD+USDPLN";"the USD baseline for AUDPLN"];
    .qunit.assertEquals[rt`n_legs;count each .qf.mkt.attribution_route each rt`pair;"n_legs matches the route"]};

.qt.qf.exec.attribution.test_route_differences_list_non_usd_hubs_not_g10_directs:{[t]
    d:(.qf.mkt.attribution_route_differences .qt.qf.exec.attribution.conv)`pair;
    .qunit.assertTrue[`AUDPLN in d;"AUDPLN differs from via-USD"];
    .qunit.assertTrue[`USDPLN in d;"USDPLN differs from via-USD"];
    .qunit.assertTrue[`GBPHUF in d;"GBPHUF differs from via-USD"];
    g10:exec ccy from .qt.qf.exec.attribution.conv[`currencies] where tier=`G10;
    all_pairs:.qf.mkt.attribution_pairs .qt.qf.exec.attribution.conv;
    ends:.qf.px.ccy_pair_legs each all_pairs;
    g10_only:all_pairs where {[g;e] (e[`base] in g) and e[`quote] in g}[g10;] each ends;
    .qunit.assertTrue[45=count g10_only;"45 G10 pairs"];
    .qunit.assertEquals[d inter g10_only;`symbol$();"no G10 pair is a difference"];
    .qunit.assertTrue[not any `EURTRY`EURZAR`EURCNH`USDMXN`USDTRY in d;"designated directs and EM-via-USD pairs match the baseline"];
    pln_like:all_pairs where {[e] (e[`base] in `PLN`HUF`CZK`RON) or e[`quote] in `PLN`HUF`CZK`RON} each ends;
    .qunit.assertTrue[all d in pln_like;"every difference involves a EUR-bridged currency"]};

/ #3154: JPY ranked among the G10 made it the base of 22 pairs no market quotes
/ (JPYNOK, JPYZAR ...), whose routes were a leg with no book.
.qt.qf.exec.attribution.test_jpy_is_the_quote_currency_of_every_pair:{[t]
    p:.qf.mkt.attribution_pairs .qf.mkt.attribution_convention;
    .qunit.assertEquals[p where (string p) like "JPY*";`symbol$();"no JPYxxx pair"];
    .qunit.assertEquals[exec leg from .qf.mkt.attribution_route `NOKJPY;enlist `NOKJPY;"NOKJPY is quoted as such"];
    .qunit.assertEquals[exec leg from .qf.mkt.attribution_route `ZARJPY;`USDZAR`USDJPY;"ZARJPY bridges through USD"];
    .qunit.assertEquals[exec leg from .qf.mkt.attribution_route `USDJPY;enlist `USDJPY;"USDJPY unchanged"]};

.qt.qf.exec.attribution.test_a_leg_whose_book_is_older_than_reference_max_age_is_unavailable:{[t]
    / #3145: a day-old EURUSD book used to price the USDPLN route's leg, status ok and reconciled
    mk:{[tm;sym;mid] .qt.qf.exec.attribution.mk_row[tm;sym;mid]};
    t0:.qt.qf.exec.attribution.tm_zero;
    t1:.qt.qf.exec.attribution.tm_one;
    q:`sym`time xasc flip flip (mk[t0-1D;`EURUSD;1.05];mk[t0;`EURPLN;4.30];mk[t1;`EURPLN;4.301]);
    r:.qf.exec.cross_markout_attribution[q;`USDPLN;1;t0;t1;10000;1];
    .qunit.assertEquals[exec status from r where leg=`EURUSD;enlist `unavailable;"the stale leg is unavailable"];
    .qunit.assertEquals[exec status from r where kind=`total;enlist `unavailable;"and the pair has no total"];
    .qunit.assertTrue[all null exec pips from r;"nothing is allocated"]};

/ attribution_route_with holds a caller's convention to the check, rather than
/ applying a malformed one silently under its own version (#3388 QUANT3-12).
.qt.qf.exec.attribution.test_a_route_refuses_a_malformed_convention:{[t]
    c:.qt.qf.exec.attribution.conv;
    c[`version]:`desk_v2;
    c[`exceptions]:([] pair:enlist `PLNUSD; legs:enlist enlist `USDPLN);
    .qunit.assertThrows[.qf.mkt.attribution_route_with[;`USDPLN];c;
        "attribution_convention: exception pairs must be canonical*";"an exception keyed as quoted is refused, not ignored"];
    c2:.qt.qf.exec.attribution.conv;
    c2[`currencies]:c2[`currencies],([] ccy:enlist `PLN; tier:enlist `EM; bridge:enlist `USD);
    .qunit.assertThrows[.qf.mkt.attribution_route_with[;`AUDPLN];c2;
        "attribution_convention: duplicate currency";"a duplicated currency is refused, not resolved by its first bridge"];
    .qunit.assertEquals[.qf.mkt.attribution_route_with[.qt.qf.exec.attribution.conv;`USDPLN]`leg;`EURUSD`EURPLN;"a sound convention still routes"]};

.qt.qf.exec.attribution.test_a_keyed_quotes_table_and_a_leg_column_do_not_break_the_attribution:{[t]
    q:.qt.qf.exec.attribution.mk_quotes[.qt.qf.exec.attribution.specs_route[]];
    base:.qf.exec.cross_markout_attribution[q;`USDPLN;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1];
    keyed:.qf.exec.cross_markout_attribution[`sym xkey q;`USDPLN;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1];
    .qunit.assertEquals[keyed;base;"a keyed quotes table reads as its rows"];
    shadowed:.qf.exec.cross_markout_attribution[update leg:`XXX,t:0Np from q;`USDPLN;1;.qt.qf.exec.attribution.tm_zero;.qt.qf.exec.attribution.tm_one;10000;1];
    .qunit.assertEquals[shadowed;base;"quotes columns named leg and t shadow nothing"]};

.qt.qf.exec.attribution.test_a_zero_total_has_null_shares:{[t]
    / USDPLN did not move while its legs did: legs and residual are not zero over a total that is, which gave 0w and -0w
    q:.qt.qf.exec.attribution.mk_quotes[.qt.qf.exec.attribution.specs_route[],enlist (`USDPLN;3.9;3.9)];
    tr:([] time:enlist .qt.qf.exec.attribution.tm_zero; sym:enlist `USDPLN; side:enlist 1);
    r:.qf.exec.attribution_review[q;tr;enlist 0D00:00:01;10000;1];
    .qunit.assertEquals[first exec total_pips from r where kind=`total;0f;"the pair did not move: total 0"];
    .qunit.assertTrue[any not null exec total_pips from r where kind<>`total;"while a leg did"];
    .qunit.assertTrue[all null r`share;"no share of a zero total: null, never infinite"]};
