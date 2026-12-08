// test_ccy.q - tests for src/foundation/ccy.q (currency pair symbol conventions).
// Load src/foundation/ccy.q, tests/lib/qunit.q and tests/lib/support.q before this
// file.


.qt.qf.px.ccy.test_ccy_to_str_symbol:{[t] .qunit.assertEquals[.qf.px.ccy_to_str `EURUSD;"EURUSD";"symbol -> string"]};
.qt.qf.px.ccy.test_ccy_to_str_already_string:{[t] .qunit.assertEquals[.qf.px.ccy_to_str "EURUSD";"EURUSD";"string stays a single string, not exploded into chars"]};

.qt.qf.px.ccy.test_is_ccy_pair_canonical_symbol:{[t] .qunit.assertTrue[.qf.px.is_ccy_pair `EURUSD;"canonical symbol is valid"]};
.qt.qf.px.ccy.test_is_ccy_pair_canonical_string:{[t] .qunit.assertTrue[.qf.px.is_ccy_pair "EURUSD";"canonical string is valid"]};
.qt.qf.px.ccy.test_is_ccy_pair_rejects_lowercase:{[t] .qunit.assertFalse[.qf.px.is_ccy_pair `eurusd;"lowercase symbol is rejected"]};
.qt.qf.px.ccy.test_is_ccy_pair_rejects_mixed_case:{[t] .qunit.assertFalse[.qf.px.is_ccy_pair "EurUsd";"mixed case is rejected"]};
.qt.qf.px.ccy.test_is_ccy_pair_rejects_slash:{[t] .qunit.assertFalse[.qf.px.is_ccy_pair "EUR/USD";"separator is rejected"]};
.qt.qf.px.ccy.test_is_ccy_pair_rejects_wrong_length:{[t] .qunit.assertFalse[.qf.px.is_ccy_pair "EURUS";"5 chars is rejected"]};
.qt.qf.px.ccy.test_is_ccy_pair_rejects_digits:{[t] .qunit.assertFalse[.qf.px.is_ccy_pair "EUR123";"digits are rejected"]};
.qt.qf.px.ccy.test_is_ccy_pair_rejects_empty:{[t] .qunit.assertFalse[.qf.px.is_ccy_pair "";"empty string is rejected"]};

.qt.qf.px.ccy.test_normalize_ccy_pair_lowercase_symbol:{[t] .qunit.assertEquals[.qf.px.normalize_ccy_pair `eurusd;`EURUSD;"lowercase symbol normalizes"]};
.qt.qf.px.ccy.test_normalize_ccy_pair_slash:{[t] .qunit.assertEquals[.qf.px.normalize_ccy_pair "EUR/USD";`EURUSD;"slash separator stripped"]};
.qt.qf.px.ccy.test_normalize_ccy_pair_lowercase_slash:{[t] .qunit.assertEquals[.qf.px.normalize_ccy_pair "eur/usd";`EURUSD;"lowercase + slash normalizes"]};
.qt.qf.px.ccy.test_normalize_ccy_pair_dash:{[t] .qunit.assertEquals[.qf.px.normalize_ccy_pair "eur-usd";`EURUSD;"dash separator stripped"]};
.qt.qf.px.ccy.test_normalize_ccy_pair_underscore:{[t] .qunit.assertEquals[.qf.px.normalize_ccy_pair "eur_usd";`EURUSD;"underscore separator stripped"]};
.qt.qf.px.ccy.test_normalize_ccy_pair_space:{[t] .qunit.assertEquals[.qf.px.normalize_ccy_pair "eur usd";`EURUSD;"space separator stripped"]};
.qt.qf.px.ccy.test_normalize_ccy_pair_already_canonical:{[t] .qunit.assertEquals[.qf.px.normalize_ccy_pair `EURUSD;`EURUSD;"already-canonical input is a no-op"]};
.qt.qf.px.ccy.test_normalize_ccy_pair_rejects_unrecoverable:{[t]
    wrapper:{[x] .qf.px.normalize_ccy_pair "EURUSDX"};
    .qunit.assertError[wrapper;::;"cannot normalize a 7-letter mess into CURCUR"]};

.qt.qf.px.ccy.test_ccy_pair_symbol_known:{[t] .qunit.assertEquals[.qf.px.ccy_pair_symbol[`EUR;`USD];`EURUSD;"builds EURUSD from EUR, USD"]};
.qt.qf.px.ccy.test_ccy_pair_symbol_lowercase_inputs:{[t] .qunit.assertEquals[.qf.px.ccy_pair_symbol["eur";"usd"];`EURUSD;"lowercase inputs still build canonical output"]};
.qt.qf.px.ccy.test_ccy_pair_symbol_rejects_wrong_length_base:{[t]
    wrapper:{[x] .qf.px.ccy_pair_symbol[`EU;`USD]};
    .qunit.assertError[wrapper;::;"2-letter base is rejected"]};
.qt.qf.px.ccy.test_ccy_pair_symbol_rejects_wrong_length_quote:{[t]
    wrapper:{[x] .qf.px.ccy_pair_symbol[`EUR;`USDX]};
    .qunit.assertError[wrapper;::;"4-letter quote is rejected"]};
.qt.qf.px.ccy.test_ccy_pair_symbol_rejects_non_alpha:{[t]
    wrapper:{[x] .qf.px.ccy_pair_symbol[`EUR;`123]};
    .qunit.assertError[wrapper;::;"non-alphabetic quote is rejected"]};

.qt.qf.px.ccy.test_ccy_pair_legs_known:{[t]
    legs:.qf.px.ccy_pair_legs `EURUSD;
    .qunit.assertEquals[legs`base;`EUR;"base leg"];
    .qunit.assertEquals[legs`quote;`USD;"quote leg"]};
.qt.qf.px.ccy.test_ccy_pair_legs_accepts_loose_format:{[t]
    legs:.qf.px.ccy_pair_legs "eur/usd";
    .qunit.assertEquals[legs`base;`EUR;"base leg from loose format"];
    .qunit.assertEquals[legs`quote;`USD;"quote leg from loose format"]};

.qt.qf.px.ccy.test_ccy_pair_symbol_and_legs_round_trip:{[t]
    pairs:`EURUSD`GBPJPY`AUDNZD`USDCHF;
    legs_list:.qf.px.ccy_pair_legs each pairs;
    rebuilt:{.qf.px.ccy_pair_symbol[x`base;x`quote]} each legs_list;
    .qunit.assertEquals[rebuilt;pairs;"split then rebuild returns the original pairs"]};

.qt.qf.px.ccy.test_normalize_ccy_pair_idempotent:{[t]
    once:.qf.px.normalize_ccy_pair "eur/usd";
    twice:.qf.px.normalize_ccy_pair once;
    .qunit.assertEquals[once;twice;"normalizing an already-normalized pair is a no-op"]};


/ --- pips: one rule (#623) -------------------------------------------------

.qt.qf.px.ccy.test_pip_factor_by_quote_currency:{[t]
    .qunit.assertEquals[.qf.px.pip_factor `EURUSD`USDJPY`EURJPY`GBPUSD`AUDUSD;10000 100 100 10000 10000;
        "100 for a JPY quote, 10000 otherwise"]};

.qt.qf.px.ccy.test_pip_factor_for_the_em_quote_currencies:{[t]
    .qunit.assertEquals[.qf.px.pip_factor `USDHUF`EURCZK`USDKRW`USDIDR`USDCLP`USDCOP`USDINR`USDPHP`USDTWD;
        100 1000 100 1 100 1 100 100 1000;"market pip sizes, not 0.0001 (#1525)"];
    .qunit.assertEquals[.qf.px.pip_size `USDIDR`EURCZK;1 0.001;"the pip size is the inverse"]};

.qt.qf.px.ccy.test_every_attribution_currency_has_a_pip_size_decision:{[t]
    ccys:.qf.mkt.attribution_convention[`currencies]`ccy;
    decided:(key .qf.px.pip_size_by_quote),.qf.px.pip_size_default_quotes;
    .qunit.assertEquals[ccys except decided;`symbol$();
        "a currency in the attribution convention needs a pip_size_by_quote entry or a place in pip_size_default_quotes"];
    .qunit.assertEquals[(key .qf.px.pip_size_by_quote) inter .qf.px.pip_size_default_quotes;`symbol$();
        "a currency is not both an exception and a default"]};

.qt.qf.px.ccy.test_pip_factor_takes_an_atom_and_any_pair_spelling:{[t]
    .qunit.assertEquals[(.qf.px.pip_factor `USDJPY;.qf.px.pip_factor "usd/jpy");100 100;
        "an atom in, an atom out, however the pair is written"]};

.qt.qf.px.ccy.test_pip_size_is_the_factors_inverse:{[t]
    .qunit.assertEquals[.qf.px.pip_size `EURUSD`USDJPY;0.0001 0.01;"one pip, as a price"]};

/ --- an undecided quote currency is refused, not given 0.0001 (#3145 REF-15) -

.qt.qf.px.ccy.test_a_quote_currency_with_no_pip_decision_is_refused_by_name:{[t]
    .qunit.assertThrows[.qf.px.pip_size;`USDRUB;"pip_size: no pip size is decided for quote currency RUB - add it to*";
        "USDRUB used to get 0.0001 and read 100x too many pips"];
    .qunit.assertThrows[.qf.px.pip_factor;`EURUSD`USDXAU`USDRUB;"pip_size: no pip size is decided for quote currency XAU, RUB*";
        "every undecided quote currency is named, through pip_factor too"];
    .qunit.assertEquals[.qf.px.pip_factor `XAUUSD;10000;"a metal BASE with a decided quote is still priced"]};

.qt.qf.px.ccy.test_pip_decided_says_which_pairs_pip_size_takes:{[t]
    .qunit.assertEquals[.qf.px.pip_decided `EURUSD`USDRUB`USDJPY`USDXAU;1010b;"decided by the quote currency"];
    .qunit.assertEquals[.qf.px.pip_decided "usd/jpy";1b;"an atom in, an atom out"];
    .qunit.assertEquals[.qf.px.pip_decided `symbol$();`boolean$();"no pairs, no answers"]};
