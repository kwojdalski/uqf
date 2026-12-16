/ test_crypto_markout_routes.q - the crypto markout's two optional spec keys (#3052): a synthetic cross
/ priced per venue (cross_quote and cross_listed) and one reference across equivalent stable quotes
/ (quote_group), through the shared crypto domain, for both datasets (crypto_markout and
/ crypto_trade_markout).
/ .
/ Every expected number is worked by hand in the comment above the test that checks it. The books and
/ the fills are on one clock, as the markout contract requires of a scored pair.

.qt.qpipe.transform.crypto_markout.routes.t0:2026.09.17D10:00:00.000000000

/ One book: sym, source, bid and ask at an offset from the fill, on the venue clock.
.qt.qpipe.transform.crypto_markout.routes.bk:{[off;sym;src;bid;ask]
    ([] source_time:enlist .qt.qpipe.transform.crypto_markout.routes.t0+off; sym:enlist sym; source:enlist src; bid:enlist bid; ask:enlist ask; clock:enlist `venue)}

/ Books a second before the fill (t0 reads strictly before it, #3477) and nine seconds after (the 10s horizon reads the second set), from (sym; source; bid at t0; ask at t0; bid at t1; ask at t1) rows.
.qt.qpipe.transform.crypto_markout.routes.books:{[rows]
    raze {[r] (.qt.qpipe.transform.crypto_markout.routes.bk[neg 0D00:00:01;r 0;r 1;r 2;r 3]),.qt.qpipe.transform.crypto_markout.routes.bk[0D00:00:09;r 0;r 1;r 4;r 5]} each rows}

/ One buy of size at price on a venue, with no fee.
.qt.qpipe.transform.crypto_markout.routes.fill:{[venue;sym;size;price]
    ([] source_time:enlist .qt.qpipe.transform.crypto_markout.routes.t0; venue:enlist venue; sym:enlist `$sym; side:enlist 1;
        size:enlist size; price:enlist price; fill_id:enlist "f1"; clock:enlist `venue; fee:enlist 0f; fee_ccy:enlist `)}

/ A spec: one 10s horizon, USD reporting, and the keys given.
.qt.qpipe.transform.crypto_markout.routes.spec:{[extra]
    (`horizons`report_ccy`rate_timing!(enlist 0D00:00:10;`USD;`execution)),extra}

/ The value of a column on the `total row.
.qt.qpipe.transform.crypto_markout.routes.total:{[r;col] first (r col) where (r`kind)=`total}

.qt.qpipe.transform.crypto_markout.routes.scored:{[spec;exe;md]
    .qpipe.transform.crypto_markout.score[spec;exe;.qt.qpipe.transform.crypto_markout.routes.books md]}

/ A cross spec: binance_spot's stable is USDT and it lists ETH-USDT, BTC-USDT; BTC is worth a fixed 60000 USD.
.qt.qpipe.transform.crypto_markout.routes.cross_spec:{[]
    .qt.qpipe.transform.crypto_markout.routes.spec[`rates`cross_quote`cross_listed!(
        (enlist `BTC)!enlist 60000f; (enlist `binance_spot)!enlist `USDT; (enlist `binance_spot)!enlist `$("ETH-USDT";"BTC-USDT"))]}

/ The books of the cross: ETH-USDT 3000 then 3030, BTC-USDT 60000 both times, locked so the mid is the price.
.qt.qpipe.transform.crypto_markout.routes.cross_books:{[]
    ((`$"ETH-USDT";`x;3000f;3000f;3030f;3030f);(`$"BTC-USDT";`x;60000f;60000f;60000f;60000f))}

/ ------------------------------------------------------------ THE RESOLVER

.qt.qpipe.transform.crypto_markout.routes.test_a_cross_is_priced_from_the_venues_stable_with_the_quote_inverted:{[t]
    r:.qpipe.transform.crypto_markout.resolve_at[.qt.qpipe.transform.crypto_markout.routes.cross_spec[];enlist `$"ETH-BTC";enlist `binance_spot];
    .qunit.assertEquals[first r`ok;1b;"ETH-BTC on binance_spot is priceable"];
    .qunit.assertEquals[first r`legs;`$("ETH-USDT";"BTC-USDT");"ETH over BTC, each in the venue's USDT"];
    .qunit.assertEquals[first r`invert;01b;"the quote leg is divided by, the base leg is not"];
    .qunit.assertEquals[first r`quote_ccy;`BTC;"the fill is still quoted in BTC"];
    .qunit.assertEquals[first r`route_unit;enlist `;"a ratio of two legs in one currency needs no conversion"]};

.qt.qpipe.transform.crypto_markout.routes.test_the_venue_decides_which_quote_the_cross_goes_through:{[t]
    s:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`cross_quote`cross_listed!(
        (enlist `BTC)!enlist 60000f; `binance_spot`coinbase_spot!`USDT`USD;
        `binance_spot`coinbase_spot!(`$("ETH-USDT";"BTC-USDT");`$("ETH-USD";"BTC-USD")))];
    r:.qpipe.transform.crypto_markout.resolve_at[s;2#`$"ETH-BTC";`binance_spot`coinbase_spot];
    .qunit.assertEquals[r[0]`legs;`$("ETH-USDT";"BTC-USDT");"binance prices it through USDT"];
    .qunit.assertEquals[r[1]`legs;`$("ETH-USD";"BTC-USD");"coinbase prices the same symbol through USD"];
    u:.qpipe.transform.crypto_markout.resolve_at[s;enlist `$"ETH-BTC";enlist `kraken_spot];
    .qunit.assertEquals[first u`legs;enlist `$"ETH-BTC";"a venue the spec does not name keeps the single pair"]};

.qt.qpipe.transform.crypto_markout.routes.test_a_leg_the_venue_lists_the_other_way_is_inverted:{[t]
    / the venue lists USDT-ETH (ETH per USDT): ETH in USDT is its inverse. And USDT-EUR (EUR per USDT): EUR in USDT is 1/it, so dividing by EUR in USDT is multiplying by USDT-EUR
    s:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`cross_quote`cross_listed!(
        (enlist `BTC)!enlist 60000f; (enlist `binance_spot)!enlist `USDT; (enlist `binance_spot)!enlist `$("USDT-ETH";"BTC-USDT";"USDT-EUR";"ETH-USDT"))];
    a:.qpipe.transform.crypto_markout.resolve_at[s;enlist `$"ETH-BTC";enlist `binance_spot];
    .qunit.assertEquals[first a`legs;`$("ETH-USDT";"BTC-USDT");"a direct listing wins over a reversed one"];
    s2:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`cross_quote`cross_listed!(
        (enlist `BTC)!enlist 60000f; (enlist `binance_spot)!enlist `USDT; (enlist `binance_spot)!enlist `$("USDT-ETH";"BTC-USDT"))];
    b:.qpipe.transform.crypto_markout.resolve_at[s2;enlist `$"ETH-BTC";enlist `binance_spot];
    .qunit.assertEquals[first b`legs;`$("USDT-ETH";"BTC-USDT");"ETH is read from USDT-ETH"];
    .qunit.assertEquals[first b`invert;11b;"USDT-ETH is inverted to give ETH in USDT, and BTC-USDT is inverted to divide by BTC in USDT"];
    s3:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`cross_quote`cross_listed!(
        (enlist `EUR)!enlist 1.1; (enlist `binance_spot)!enlist `USDT; (enlist `binance_spot)!enlist `$("ETH-USDT";"USDT-EUR"))];
    c:.qpipe.transform.crypto_markout.resolve_at[s3;enlist `$"ETH-EUR";enlist `binance_spot];
    .qunit.assertEquals[(first c`legs;first c`invert);(`$("ETH-USDT";"USDT-EUR");00b);"EUR is divided out by multiplying USDT-EUR"]};

.qt.qpipe.transform.crypto_markout.routes.test_a_missing_leg_is_no_route_not_a_fallback:{[t]
    s:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`cross_quote`cross_listed!(
        (enlist `BTC)!enlist 60000f; (enlist `binance_spot)!enlist `USDT; (enlist `binance_spot)!enlist enlist `$"ETH-USDT")];
    r:.qpipe.transform.crypto_markout.resolve_at[s;enlist `$"ETH-BTC";enlist `binance_spot];
    .qunit.assertEquals[(first r`ok;count first r`legs);(0b;0);"BTC-USDT is not listed: not ok, no legs"];
    e:.qt.qpipe.transform.crypto_markout.routes.fill[`binance_spot;"ETH-BTC";1f;0.05];
    u:.qpipe.transform.markout_core.unscoreable[.qpipe.transform.crypto_markout.domain;s;e];
    .qunit.assertEquals[u`reason;enlist `no_route;"the core excludes it by name"];
    md:.qt.qpipe.transform.crypto_markout.routes.books .qt.qpipe.transform.crypto_markout.routes.cross_books[];
    .qunit.assertEquals[count .qpipe.transform.crypto_markout.score[s;e;md];0;"and scores nothing, though ETH-BTC's legs are in the books of other venues"]};

.qt.qpipe.transform.crypto_markout.routes.test_the_resolver_never_reads_a_book:{[t]
    s:.qt.qpipe.transform.crypto_markout.routes.cross_spec[];
    a:.qpipe.transform.crypto_markout.resolve_at[s;`$("ETH-BTC";"BTC-USDT");`binance_spot`binance_spot];
    b:.qpipe.transform.crypto_markout.resolve_at[s;`$("ETH-BTC";"BTC-USDT");`binance_spot`binance_spot];
    .qunit.assertEquals[a;b;"a function of the spec and the symbols"];
    .qunit.assertEquals[(a`ok;a`quote_ccy);(11b;`BTC`USDT);"BTC-USDT is native on its venue's own stable"]};

.qt.qpipe.transform.crypto_markout.routes.test_a_group_quote_is_native_and_a_non_group_quote_is_crossed:{[t]
    s:.qt.qpipe.transform.crypto_markout.routes.cross_spec[],`quote_group`rates!(`USDT`USD`USDC;`BTC`USDT`USDC!(60000f;1f;1f));
    r:.qpipe.transform.crypto_markout.resolve_at[s;`$("BTC-USD";"ETH-BTC");2#`binance_spot];
    .qunit.assertEquals[first r`legs;`$("BTC-USD";"BTC-USDT";"BTC-USDC");"BTC-USD on a USDT venue is not a cross: USD is equivalent to the stable"];
    .qunit.assertEquals[last r`legs;`$("ETH-USDT";"BTC-USDT");"ETH-BTC is still a cross"]};

/ ------------------------------------------------------------ THE CROSS, SCORED

/ ETH-BTC buy of 2 at 0.049 on binance_spot. ETH-USDT is 3000 at the fill and 3030 at +10s, BTC-USDT 60000 on both:
/ the cross is 3000/60000 = 0.05 at the fill and 3030/60000 = 0.0505 at +10s. Total move 0.0505-0.049 = 0.0015, the
/ execution move 0.05-0.049 = 0.001. Quote amount 2*0.0015 = 0.003 BTC, and BTC is declared worth 60000 USD: 180 USD.
.qt.qpipe.transform.crypto_markout.routes.test_a_cross_is_scored_from_its_two_legs:{[t]
    e:.qt.qpipe.transform.crypto_markout.routes.fill[`binance_spot;"ETH-BTC";2f;0.049];
    r:.qt.qpipe.transform.crypto_markout.routes.scored[.qt.qpipe.transform.crypto_markout.routes.cross_spec[];e;.qt.qpipe.transform.crypto_markout.routes.cross_books[]];
    f:.qt.qpipe.transform.crypto_markout.routes.total;
    .qt.support.assertApprox[f[r;`ref_t0];0.05;1e-12;"3000 over 60000"];
    .qt.support.assertApprox[f[r;`ref_t1];0.0505;1e-12;"3030 over 60000"];
    .qt.support.assertApprox[f[r;`move];0.0015;1e-12;"0.0505 - 0.049"];
    .qt.support.assertApprox[f[r;`quote_amount];0.003;1e-12;"2 * 0.0015 BTC"];
    .qt.support.assertApprox[f[r;`report_amount];180f;1e-9;"at 60000 USD per BTC"];
    .qunit.assertEquals[(f[r;`quote_ccy];f[r;`status]);(`BTC;`ok);"quoted in BTC, scored"];
    .qt.support.assertApprox[(first r where (r`kind)=`execution)`move;0.001;1e-12;"the execution component reads the fill-time cross"]};

/ The same fill on a venue the spec does not name is priced against ETH-BTC's own books, as before: there are none here, so it is unavailable.
.qt.qpipe.transform.crypto_markout.routes.test_a_venue_without_a_declared_stable_is_priced_from_its_own_pair:{[t]
    e:.qt.qpipe.transform.crypto_markout.routes.fill[`kraken_spot;"ETH-BTC";2f;0.049];
    r:.qt.qpipe.transform.crypto_markout.routes.scored[.qt.qpipe.transform.crypto_markout.routes.cross_spec[];e;.qt.qpipe.transform.crypto_markout.routes.cross_books[]];
    .qunit.assertEquals[distinct r`status;enlist `unavailable;"no ETH-BTC book, and the USDT legs are not its legs"]};

/ ETH-EUR buy of 1 at 2690 on a USDT venue listing ETH-USDT and USDT-EUR: ETH-USDT 3000, USDT-EUR 0.9 (EUR per USDT) at
/ the fill: 3000*0.9 = 2700 EUR per ETH. At +10s 3030*0.9 = 2727. Move 2727-2690 = 37, execution 2700-2690 = 10.
.qt.qpipe.transform.crypto_markout.routes.test_an_inverted_listing_is_chained_through_the_inversion:{[t]
    s:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`cross_quote`cross_listed!(
        (enlist `EUR)!enlist 1.1; (enlist `binance_spot)!enlist `USDT; (enlist `binance_spot)!enlist `$("ETH-USDT";"USDT-EUR"))];
    md:((`$"ETH-USDT";`x;3000f;3000f;3030f;3030f);(`$"USDT-EUR";`x;0.9;0.9;0.9;0.9));
    r:.qt.qpipe.transform.crypto_markout.routes.scored[s;.qt.qpipe.transform.crypto_markout.routes.fill[`binance_spot;"ETH-EUR";1f;2690f];md];
    f:.qt.qpipe.transform.crypto_markout.routes.total;
    .qt.support.assertApprox[(f[r;`ref_t0];f[r;`ref_t1]);2700 2727f;1e-9;"3000*0.9 and 3030*0.9"];
    .qt.support.assertApprox[f[r;`move];37f;1e-9;"2727 - 2690"]};

/ ----------------------------------------------- ONE REFERENCE ACROSS STABLE QUOTES

/ The USDT-USD book the group conversions read, locked at the given rates.
.qt.qpipe.transform.crypto_markout.routes.group_books:{[]
    (
        (`$"BTC-USDT";`a;59990f;60010f;59990f;60010f);
        (`$"BTC-USD";`b;58800f;58850f;58800f;58850f);
        (`$"BTC-USDC";`c;59300f;59400f;59300f;59400f);
        (`$"USDT-USD";`x;0.98;0.98;0.98;0.98))}

/ The spec of the group tests: USDT is read live from source x's USDT-USD book, USDC is a declared fixed 0.99 USD, USD is the report currency.
.qt.qpipe.transform.crypto_markout.routes.group_spec:{[]
    .qt.qpipe.transform.crypto_markout.routes.spec[`rates`quote_group!((`USDT`USDC)!((`x,`$"USDT-USD");0.99f);`USDT`USD`USDC)]}

/ A BTC-USDT buy of 1 at 60000. The rates: USDT 0.98 USD (live), USD 1, USDC 0.99 (fixed). Each member is brought to
/ USDT through the report currency: USDT x1, USD x(1/0.98), USDC x(0.99/0.98).
/ bids: 59990 (USDT), 58800*1/0.98 = 60000 (USD), 59300*0.99/0.98 = 59905.4 (USDC): best 60000
/ asks: 60010 (USDT), 58850/0.98 = 60051.02 (USD), 59400*0.99/0.98 = 60006.12245 (USDC): best 60006.12245
/ mid 60003.06122; the move is that less 60000.
.qt.qpipe.transform.crypto_markout.routes.test_the_reference_is_the_best_across_usdt_usd_and_usdc:{[t]
    e:.qt.qpipe.transform.crypto_markout.routes.fill[`a;"BTC-USDT";1f;60000f];
    r:.qt.qpipe.transform.crypto_markout.routes.scored[.qt.qpipe.transform.crypto_markout.routes.group_spec[];e;.qt.qpipe.transform.crypto_markout.routes.group_books[]];
    f:.qt.qpipe.transform.crypto_markout.routes.total;
    mid:0.5*60000+59400*0.99%0.98;
    .qt.support.assertApprox[f[r;`ref_t0];mid;1e-6;"best bid from BTC-USD, best ask from BTC-USDC, in USDT"];
    .qt.support.assertApprox[f[r;`ref_t1];mid;1e-6;"the books and rate are unchanged at +10s"];
    .qt.support.assertApprox[f[r;`move];mid-60000;1e-6;"the move is in the fill's quote"];
    .qunit.assertEquals[f[r;`quote_ccy];`USDT;"the fill is still USDT"];
    / what the legacy single pair says: 0.5*59990+60010
    alone:.qt.qpipe.transform.crypto_markout.routes.scored[.qt.qpipe.transform.crypto_markout.routes.spec[(enlist `rates)!enlist (enlist `USDT)!enlist 1f];e;.qt.qpipe.transform.crypto_markout.routes.group_books[]];
    .qt.support.assertApprox[.qt.qpipe.transform.crypto_markout.routes.total[alone;`ref_t0];60000f;1e-9;"without the group: BTC-USDT alone, 59990/60010"]};

/ A quote with no book does not set the price: without BTC-USDC the best ask is 60010 (USDT) against 60051.02 (USD): mid 0.5*60000+60010.
.qt.qpipe.transform.crypto_markout.routes.test_a_member_without_a_book_is_absent_not_zero:{[t]
    e:.qt.qpipe.transform.crypto_markout.routes.fill[`a;"BTC-USDT";1f;60000f];
    md:.qt.qpipe.transform.crypto_markout.routes.group_books[] except enlist (`$"BTC-USDC";`c;59300f;59400f;59300f;59400f);
    r:.qt.qpipe.transform.crypto_markout.routes.scored[.qt.qpipe.transform.crypto_markout.routes.group_spec[];e;md];
    .qt.support.assertApprox[.qt.qpipe.transform.crypto_markout.routes.total[r;`ref_t0];60005f;1e-6;"0.5*(60000 + 60010)"]};

/ A BTC-USD buy of 1 at 58800 (the report currency's own quote) with no BTC-USD book at all: the reference is BTC-USDT
/ converted by the LIVE USDT-USD book at each instant. BTC-USDT 60000; USDT-USD 0.98 at the fill, 0.99 at +10s:
/ 60000*0.98 = 58800 and 60000*0.99 = 59400. The rate of a quote is the one at the reference's own instant.
.qt.qpipe.transform.crypto_markout.routes.test_a_live_conversion_is_read_at_each_instant:{[t]
    s:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`quote_group!((enlist `USDT)!enlist (`x,`$"USDT-USD");`USDT`USD)];
    md:((`$"BTC-USDT";`a;60000f;60000f;60000f;60000f);(`$"USDT-USD";`x;0.98;0.98;0.99;0.99));
    r:.qt.qpipe.transform.crypto_markout.routes.scored[s;.qt.qpipe.transform.crypto_markout.routes.fill[`b;"BTC-USD";1f;58800f];md];
    f:.qt.qpipe.transform.crypto_markout.routes.total;
    .qt.support.assertApprox[(f[r;`ref_t0];f[r;`ref_t1]);58800 59400f;1e-6;"60000 at 0.98 and at 0.99"];
    .qt.support.assertApprox[f[r;`move];600f;1e-6;"59400 - 58800"];
    .qunit.assertEquals[f[r;`status];`ok;"scored"]};

/ The same with USDT declared worth a fixed 0.99 USD: 60000*0.99 = 59400 at both instants, whatever a book says.
.qt.qpipe.transform.crypto_markout.routes.test_a_fixed_conversion_is_the_specs_rate_never_one:{[t]
    s:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`quote_group!((enlist `USDT)!enlist 0.99f;`USDT`USD)];
    md:enlist (`$"BTC-USDT";`a;60000f;60000f;60000f;60000f);
    r:.qt.qpipe.transform.crypto_markout.routes.scored[s;.qt.qpipe.transform.crypto_markout.routes.fill[`b;"BTC-USD";1f;58800f];md];
    f:.qt.qpipe.transform.crypto_markout.routes.total;
    .qt.support.assertApprox[(f[r;`ref_t0];f[r;`ref_t1]);59400 59400f;1e-6;"60000 * 0.99, not 60000"]};

.qt.qpipe.transform.crypto_markout.routes.test_a_group_quote_with_no_declared_rate_is_refused:{[t]
    f:{.qpipe.transform.markout_core.validate[.qpipe.transform.crypto_markout.domain;x]};
    s:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`quote_group!((enlist `USDT)!enlist 1f;`USDT`USD`USDC)];
    .qunit.assertThrows[f;s;"*quote_group member(s) USDC*";"USDC is named as the quote with no rate"];
    .qunit.assertThrows[f;s;"*never assumed to be worth 1";"and the refusal says why: an equivalence is not assumed to be 1"];
    ok:f .qt.qpipe.transform.crypto_markout.routes.group_spec[];
    .qunit.assertEquals[ok`quote_group;`USDT`USD`USDC;"a spec that declares each quote (the report currency apart) passes"]};

.qt.qpipe.transform.crypto_markout.routes.test_malformed_keys_are_refused_when_the_spec_is_validated:{[t]
    f:{.qpipe.transform.markout_core.validate[.qpipe.transform.crypto_markout.domain;x]};
    r:`rates`cross_quote!((enlist `BTC)!enlist 60000f;(enlist `binance_spot)!enlist `USDT);
    .qunit.assertThrows[f;.qt.qpipe.transform.crypto_markout.routes.spec[r];"*cross_quote and cross_listed go together*";"a stable with no listing could only be guessed"];
    r2:`rates`cross_quote`cross_listed!((enlist `BTC)!enlist 60000f;`binance_spot`coinbase_spot!`USDT`USD;(enlist `binance_spot)!enlist enlist `$"ETH-USDT");
    .qunit.assertThrows[f;.qt.qpipe.transform.crypto_markout.routes.spec[r2];"*no entry for cross_quote venue(s) coinbase_spot*";"every venue with a stable declares what it lists"];
    r3:`rates`quote_group!((enlist `USDT)!enlist 1f;enlist `USDT);
    .qunit.assertThrows[f;.qt.qpipe.transform.crypto_markout.routes.spec[r3];"*at least two equivalent quote*";"a group of one is not a group"]};

/ ------------------------------------------------------------ LEGACY IS UNCHANGED

/ The domain as it stood before the optional keys: resolve and convert only.
.qt.qpipe.transform.crypto_markout.routes.legacy_domain:{[]
    d:.qpipe.transform.crypto_markout.domain;
    `resolve`convert`keys`name`revision`datasets!(d`resolve;d`convert;`symbol$();d`name;d`revision;d`datasets)}

.qt.qpipe.transform.crypto_markout.routes.test_a_spec_without_the_keys_scores_exactly_as_before:{[t]
    s:.qpipe.transform.crypto_markout_outputs.job_spec;
    exe:.qpipe.transform.crypto_markout_outputs.sample_executions[];
    md:.qpipe.transform.crypto_markout_outputs.sample_books[];
    a:.qpipe.transform.markout_core.score[.qpipe.transform.crypto_markout.domain;s;exe;md];
    b:.qpipe.transform.markout_core.score[.qt.qpipe.transform.crypto_markout.routes.legacy_domain[];s;exe;md];
    .qunit.assertTrue[0<count a;"it scored something"];
    .qunit.assertEquals[(cols a) except `crossed_ref;cols b;"the flag column is the only difference between the domains"];
    .qunit.assertEquals[(`crossed_ref) _ flip a;flip b;"every value and the config_id equal the domain without the keys"];
    .qunit.assertEquals[distinct a`config_id;enlist .qpipe.transform.crypto_markout_outputs.config_id;"under the shipped snapshot"]};

/ markout_f2eda6ca38ac2f06 is the id of the job spec under contract_version 4 (#3135-#3137; was markout_303f79d7f4a4572d under version 3 (#3476, #3477), markout_72054757aedb06ab under version 2, markout_12a851c81274afdd under
/ version 1, the id it had on master before #3052). The id moves with the contract, not with an optional key.
.qt.qpipe.transform.crypto_markout.routes.test_the_shipped_specs_config_id_has_not_moved:{[t]
    .qunit.assertEquals[.qpipe.transform.crypto_markout_outputs.config_id;`markout_f2eda6ca38ac2f06;"the id the job spec has under contract 4: no optional key, no vol_lookback, none recorded"];
    c:.qpipe.transform.config_markout.content[.qpipe.transform.crypto_markout.domain;.qpipe.transform.crypto_markout_outputs.job_spec];
    .qunit.assertEquals[c`domain_spec;(`symbol$())!();"no optional key stated, none recorded"];
    s:.qpipe.transform.crypto_markout_outputs.job_spec,(enlist `quote_group)!enlist `USDT`USD;
    .qunit.assertFalse[.qpipe.transform.config_markout.id[.qpipe.transform.crypto_markout.domain;.qpipe.transform.markout_core.validate[.qpipe.transform.crypto_markout.domain;s]]=.qpipe.transform.crypto_markout_outputs.config_id;"a spec that states a key is another configuration"]};

/ ------------------------------------------------------------ BOTH DATASETS

/ The job spec both datasets share, extended with the keys for a test, and put back.
.qt.qpipe.transform.crypto_markout.routes.datasets.saved:()

.qt.qpipe.transform.crypto_markout.routes.datasets.setUp_job_spec:{[]
    `.qt.qpipe.transform.crypto_markout.routes.datasets.saved set .qpipe.transform.crypto_markout_outputs.job_spec;
    s:.qpipe.transform.crypto_markout_outputs.job_spec;
    s:@[s;`rates;:;(s`rates),(enlist `BTC)!enlist 60000f];
    s:s,`cross_quote`cross_listed!((enlist `binance_spot)!enlist `USDT;(enlist `binance_spot)!enlist `$("ETH-USDT";"BTC-USDT"));
    `.qpipe.transform.crypto_markout_outputs.job_spec set s;
    }

.qt.qpipe.transform.crypto_markout.routes.datasets.tearDown_job_spec:{[]
    `.qpipe.transform.crypto_markout_outputs.job_spec set .qt.qpipe.transform.crypto_markout.routes.datasets.saved;
    }

/ crypto_markout (our fills) under the same cross: the 10s rows of the worked cross above.
.qt.qpipe.transform.crypto_markout.routes.datasets.test_the_fills_dataset_prices_the_cross:{[t]
    e:select source_time, venue, sym, side, size, price, fee, fee_ccy, fill_id, clock from .qt.qpipe.transform.crypto_markout.routes.fill[`binance_spot;"ETH-BTC";2f;0.049];
    md:.qt.qpipe.transform.crypto_markout.routes.books .qt.qpipe.transform.crypto_markout.routes.cross_books[];
    r:.qpipe.transform.crypto_markout_outputs.rows[e;md];
    t10:select from r where horizon=0D00:00:10, kind=`total;
    .qunit.assertEquals[count t10;1;"one total row at 10s"];
    .qt.support.assertApprox[first t10`ref_t1;0.0505;1e-12;"3030 over 60000"];
    .qt.support.assertApprox[first t10`report_amount;180f;1e-9;"2 * 0.0015 BTC at 60000"];
    .qunit.assertEquals[first t10`config_id;.qpipe.transform.config_markout.id[.qpipe.transform.crypto_markout.domain;.qpipe.transform.markout_core.validate[.qpipe.transform.crypto_markout.domain;.qpipe.transform.crypto_markout_outputs.job_spec]];"stamped with the extended spec's own snapshot"];
    .qunit.assertTrue[(first t10`config_id)<>`markout_f2eda6ca38ac2f06;"which is not the shipped one"]};

/ crypto_trade_markout (public trades): the same trade, the same books, the same numbers; the aggressor's side is the buy.
.qt.qpipe.transform.crypto_markout.routes.datasets.test_the_public_trades_dataset_prices_the_same_cross:{[t]
    tr:([] source_time:enlist .qt.qpipe.transform.crypto_markout.routes.t0; venue:enlist `binance_spot; sym:enlist `$"ETH-BTC"; side:enlist 1;
        price:enlist 0.049; size:enlist 2f; trade_id:enlist "t1");
    md:.qt.qpipe.transform.crypto_markout.routes.books .qt.qpipe.transform.crypto_markout.routes.cross_books[];
    r:.qpipe.transform.crypto_trade_markout_outputs.rows[tr;md];
    t10:select from r where horizon=0D00:00:10, kind=`total;
    .qt.support.assertApprox[(first t10`ref_t0;first t10`ref_t1);0.05 0.0505;1e-12;"3000 and 3030 over 60000"];
    .qt.support.assertApprox[first t10`report_amount;180f;1e-9;"the fills dataset's figure"];
    .qunit.assertEquals[first t10`status;`ok;"scored"]};

/ The readiness callbacks of both datasets wait on the cross's legs, and the books kept are the legs' books.
.qt.qpipe.transform.crypto_markout.routes.datasets.test_both_datasets_wait_on_the_legs_and_keep_their_books:{[t]
    p:([] sym:enlist `$"ETH-BTC"; venue:enlist `binance_spot);
    .qunit.assertEquals[first .qpipe.transform.crypto_markout_outputs.legs p;`$("ETH-USDT";"BTC-USDT");"crypto_markout waits on the two legs, not ETH-BTC"];
    pt:([] source_time:enlist .qt.qpipe.transform.crypto_markout.routes.t0; venue:enlist `binance_spot; sym:enlist `$"ETH-BTC"; side:enlist 1; price:enlist 0.049; size:enlist 2f; trade_id:enlist "t1");
    .qunit.assertEquals[first .qpipe.transform.crypto_trade_markout_outputs.legs pt;`$("ETH-USDT";"BTC-USDT");"crypto_trade_markout waits on the same two"];
    .qunit.assertEquals[.qpipe.transform.crypto_markout_outputs.keep ([] sym:`$("ETH-USDT";"BTC-USDT";"EURUSD"); source:3#`binance_spot);110b;"the legs' books are kept"]};

/ #3572: with a quote_group a fill is ready on ANY member's book: the members are alternatives, not legs.
.qt.qpipe.transform.crypto_markout.routes.datasets.test_a_quote_group_offers_its_members_as_alternatives:{[t]
    sp:.qpipe.transform.crypto_markout_outputs.job_spec;
    `.qpipe.transform.crypto_markout_outputs.job_spec set sp,(enlist `quote_group)!enlist `USDT`USD;
    p:([] sym:enlist `$"BTC-USDT"; venue:enlist `a);
    .qunit.assertEquals[first .qpipe.transform.crypto_markout_outputs.any_of p;(enlist `$"BTC-USDT";enlist `$"BTC-USD");"one list per member, the fill's own quote first"];
    .qunit.assertEquals[first .qpipe.transform.crypto_markout_outputs.legs p;`symbol$();"nothing is required whichever member answers"];
    `.qpipe.transform.crypto_markout_outputs.job_spec set sp;
    .qunit.assertEquals[first .qpipe.transform.crypto_markout_outputs.any_of p;();"without a group there are no alternatives"];
    .qunit.assertEquals[first .qpipe.transform.crypto_markout_outputs.legs p;enlist `$"BTC-USDT";"and the one pair is a leg"]};

/ CORE-12 (#3476): the best bid and the best ask are taken across the routes independently, so the synthetic book
/ may cross; its mid is still the reference and the row stays `ok, but crossed_ref says so.
/ USDT 59990/60010; BTC-USD 58900/58950 at USDT-USD 0.98 is 60102.04/60153.06 in USDT: best bid 60102.04 above best
/ ask 60010, and the mid 0.5*(58900%0.98)+60010.
.qt.qpipe.transform.crypto_markout.routes.test_a_crossed_synthetic_book_across_routes_is_scored_at_its_mid_and_flagged:{[t]
    s:.qt.qpipe.transform.crypto_markout.routes.spec[`rates`quote_group!((enlist `USDT)!enlist (`x,`$"USDT-USD");`USDT`USD)];
    md:((`$"BTC-USDT";`a;59990f;60010f;59990f;60010f);(`$"BTC-USD";`b;58900f;58950f;58900f;58950f);(`$"USDT-USD";`x;0.98;0.98;0.98;0.98));
    r:.qt.qpipe.transform.crypto_markout.routes.scored[s;.qt.qpipe.transform.crypto_markout.routes.fill[`a;"BTC-USDT";1f;60000f];md];
    f:.qt.qpipe.transform.crypto_markout.routes.total;
    .qt.support.assertApprox[f[r;`ref_t0];0.5*(58900%0.98)+60010;1e-6;"the crossed book's mid is the reference"];
    .qunit.assertEquals[f[r;`status];`ok;"the status is untouched: a caveat, not a disposition"];
    .qunit.assertEquals[r`crossed_ref;(count r)#1b;"every component of the crossed pair carries the flag"]};

/ An uncrossed group: the books of the worked group above, best bid 60000 below best ask 60006.12.
.qt.qpipe.transform.crypto_markout.routes.test_an_uncrossed_group_reference_is_not_flagged:{[t]
    e:.qt.qpipe.transform.crypto_markout.routes.fill[`a;"BTC-USDT";1f;60000f];
    r:.qt.qpipe.transform.crypto_markout.routes.scored[.qt.qpipe.transform.crypto_markout.routes.group_spec[];e;.qt.qpipe.transform.crypto_markout.routes.group_books[]];
    .qunit.assertEquals[r`crossed_ref;(count r)#0b;"best bid below best ask at both instants"]};

/ Crossed at the horizon only: a row is flagged when EITHER instant is crossed. BTC-USDT is a normal 59990/60010 a second
/ before the fill and a crossed 60020/60010 nine seconds after it (a single book, no group).
.qt.qpipe.transform.crypto_markout.routes.test_a_single_book_crossed_at_the_horizon_only_is_flagged:{[t]
    md:enlist (`$"BTC-USDT";`a;59990f;60010f;60020f;60010f);
    e:.qt.qpipe.transform.crypto_markout.routes.fill[`a;"BTC-USDT";1f;60000f];
    r:.qt.qpipe.transform.crypto_markout.routes.scored[.qt.qpipe.transform.crypto_markout.routes.spec[(enlist `rates)!enlist (enlist `USDT)!enlist 1f];e;md];
    .qunit.assertEquals[r`crossed_ref;(count r)#1b;"a crossed single book at t1 flags the row"];
    .qunit.assertEquals[.qt.qpipe.transform.crypto_markout.routes.total[r;`status];`ok;"and it is still priced"]};

/ Crossed at t0 only, on a single book (a spec with no routes at all).
.qt.qpipe.transform.crypto_markout.routes.test_a_single_book_crossed_at_t0_is_flagged_and_an_uncrossed_one_is_not:{[t]
    sp:.qt.qpipe.transform.crypto_markout.routes.spec[(enlist `rates)!enlist (enlist `USDT)!enlist 1f];
    e:.qt.qpipe.transform.crypto_markout.routes.fill[`a;"BTC-USDT";1f;60000f];
    crossed:.qt.qpipe.transform.crypto_markout.routes.scored[sp;e;enlist (`$"BTC-USDT";`a;60020f;60010f;59990f;60010f)];
    .qunit.assertEquals[crossed`crossed_ref;(count crossed)#1b;"crossed at t0"];
    plain:.qt.qpipe.transform.crypto_markout.routes.scored[sp;e;enlist (`$"BTC-USDT";`a;59990f;60010f;59990f;60010f)];
    .qunit.assertEquals[plain`crossed_ref;(count plain)#0b;"an ordinary book is not"]};
