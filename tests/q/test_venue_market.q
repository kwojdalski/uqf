/ test_venue_market.q - which market an execution belongs to (.qetl.venue, #2650).
/ Load src/init.q, src/etl/init.q, tests/lib/qunit.q and tests/lib/support.q before this file.
/ .
/ The reference values are the venues the stack carries: XNAS (equity), fx (the FX feed's one
/ venue), and the crypto exchanges, which are open-ended, so any other name is crypto.

.qt.qetl.venue.test_a_venue_has_the_market_that_claims_it_and_an_unclaimed_one_is_crypto:{[tc]
    .qunit.assertEquals[.qetl.venue.market_of `XNAS`fx`binance_spot`a;`equity`fx`crypto`crypto;"one market per venue"];
    .qunit.assertEquals[.qetl.venue.market_of `symbol$();`symbol$();"no venues, no markets"]};

.qt.qetl.venue.test_in_market_is_the_boolean_per_venue_each_dataset_keeps_by:{[tc]
    v:`XNAS`fx`binance_spot`bybit;
    .qunit.assertEquals[.qetl.venue.in_market[`crypto;v];0011b;"crypto is the remainder"];
    .qunit.assertEquals[.qetl.venue.in_market[`equity;v];1000b;"equity"];
    .qunit.assertEquals[.qetl.venue.in_market[`fx;v];0100b;"fx"];
    .qunit.assertEquals[(.qetl.venue.in_market[`crypto;v])+(.qetl.venue.in_market[`equity;v])+.qetl.venue.in_market[`fx;v];4#1i;"the markets partition the venues: each belongs to exactly one"]};

.qt.qetl.venue.test_no_venue_is_claimed_by_two_closed_markets:{[tc]
    all_v:raze value .qetl.venue.closed;
    .qunit.assertEquals[count all_v;count distinct all_v;"a venue listed under two markets would be scored by both"];
    .qunit.assertFalse[any null all_v;"a null venue is not a market's"]};

.qt.qetl.venue.test_an_unknown_market_is_refused_with_the_markets_named:{[tc]
    .qunit.assertThrows[{.qetl.venue.in_market[`bonds;`XNAS]};::;"venue: no market bonds; the markets are equity, fx, crypto";"in_market"];
    .qunit.assertThrows[{.qetl.venue.venues_of `bonds};::;"venue: no market bonds; the markets are equity, fx, crypto";"venues_of"]};

.qt.qetl.venue.test_a_closed_market_lists_its_venues_and_the_open_one_has_no_list:{[tc]
    .qunit.assertEquals[.qetl.venue.venues_of `equity;enlist `XNAS;"equity"];
    .qunit.assertThrows[{.qetl.venue.venues_of `crypto};::;"venue: crypto is open*";"crypto has no list to subtract from"]};

/ --- the datasets consult it, and only it -------------------------------------------------

.qt.qetl.venue.test_crypto_scores_no_fill_or_book_of_another_market:{[tc]
    k:.qpipe.transform.crypto_markout_outputs.keep;
    b:`$"BTC-USDT";
    t:2026.09.17D10:00:00;
    e:([] source_time:3#t; venue:`XNAS`fx`binance_spot; sym:3#b; side:3#1; size:3#1f; price:3#62000f; fee:3#0f; fee_ccy:3#`USDT; fill_id:(enlist "x";enlist "y";enlist "z"); clock:3#`venue);
    .qunit.assertEquals[k e;001b;"only the crypto exchange's fill"];
    .qunit.assertEquals[k ([] sym:3#b; source:`XNAS`fx`binance_spot);001b;"and only its book"]};

.qt.qetl.venue.test_no_crypto_declaration_names_the_equity_dataset:{[tc]
    files:`$system "ls src/etl/transforms/crypto_*.q src/etl/sources/hdb_crypto_*.q src/etl/workers/hdb_crypto_*.q src/etl/streaming/crypto_*.q";
    hits:{[f] $[any (read0 hsym f) like "*eq_markout_outputs*"; enlist f; ()]} each files;
    .qunit.assertEquals[raze hits;();"a crypto file naming the equity dataset to learn what is not crypto"]};

.qt.qetl.venue.test_a_crypto_process_does_not_load_the_equity_files:{[tc]
    plan:.qetl.load.procs `crypto_markout1;
    .qunit.assertEquals[plan where plan like "*eq_*";();"crypto_markout1's load list"];
    plan:.qetl.load.procs `hdb_crypto_markout_backfill1;
    .qunit.assertEquals[plan where plan like "*eq_*";();"hdb_crypto_markout_backfill1's load list"]};

/ The ladder kind of a market_data source (#3125): its own declaration, else its market's, else refused by name.
.qt.qetl.venue.test_a_sources_ladder_kind_is_its_own_declaration_then_its_markets:{[tc]
    .qunit.assertEquals[.qetl.venue.ladder_of[`fx`fx`crypto`equity;`UQFFX`UQFDEPTH`binance_spot`XNAS];4#`additive;"the declared sources, and a crypto venue by its market"];
    .qunit.assertEquals[.qetl.venue.ladder_of[`symbol$();`symbol$()];`symbol$();"no books, no kinds"];
    .qunit.assertEquals[.qetl.venue.ladder_kinds;.qf.mkt.lob_kinds;"the sweep's own vocabulary"]};

.qt.qetl.venue.test_a_source_declaration_wins_over_its_market:{[tc]
    found:.qetl.venue.ladder_sources;
    .qetl.venue.ladder_sources,:enlist[`otc_desk]!enlist `full_amount;
    got:@[.qetl.venue.ladder_of[`crypto`crypto;];`otc_desk`binance_spot;{x}];
    .qetl.venue.ladder_sources:found;
    .qunit.assertEquals[got;`full_amount`additive;"a named source is not its market's kind"]};

.qt.qetl.venue.test_an_undeclared_source_is_refused_by_name_never_taken_for_additive:{[tc]
    .qunit.assertThrows[.qetl.venue.ladder_of[`fx`fx`fx;];`LP_X`UQFFX`LP_Y;
        "venue: no ladder kind declared for source LP_X, LP_Y - declare it additive or full_amount in .qetl.venue.ladder_sources";"an FX source no one declared"];
    .qunit.assertThrows[.qetl.venue.ladder_of[``;];`binance_spot`UQFFX;
        "venue: no ladder kind declared for source binance_spot*";"a market the caller does not know leaves only the source's own declaration"];
    .qunit.assertThrows[.qetl.venue.ladder_of[enlist `fx;];`UQFFX`UQFDEPTH;"venue: ladder_of needs one market per source, got 1 and 2";"one market per source"]};

/ Whether a book's ladder kind is declared, without refusing (#3199): what a streaming
/ reader uses to set one undeclared book aside.
.qt.qetl.venue.test_ladder_declared_says_which_books_have_a_kind_without_refusing:{[tc]
    .qunit.assertEquals[.qetl.venue.ladder_declared[`fx`fx`crypto;`UQFDEPTH`LP_X`binance_spot];101b;"a declared source, an undeclared one, a crypto venue by its market"];
    .qunit.assertEquals[.qetl.venue.ladder_declared[`symbol$();`symbol$()];`boolean$();"no books, no answers"]};

/ #3404 CORED3-14: a null venue is in no market, and the closed lists match without regard to case.
.qt.qetl.venue.test_a_null_venue_is_in_no_market_and_case_does_not_make_crypto:{[tc]
    .qunit.assertEquals[.qetl.venue.market_of ``xnas`XNAS`FX;``equity`equity`fx;"null, then case-insensitive matches"];
    .qunit.assertEquals[.qetl.venue.in_market[`crypto;``xnas];00b;"neither is crypto"]};
