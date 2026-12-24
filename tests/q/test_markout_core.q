/ test_markout_core.q - the cross-asset markout core
/ (src/etl/transforms/markout_core.q, .qpipe.transform.markout_core, #1929).
/ .
/ Every expected number is worked by hand from the books written in the test,
/ not read back from the function. The core is held to the contract
/ (docs/architecture/markout-contract.md): an FX direct pair, a crypto pair and a
/ fixture equity through one function, the clock rule, the statuses, the money
/ and the conversion, spec validation at declaration, and an empty input.

.qt.qpipe.transform.markout_core.t:2026.09.17D10:00:00.000000000

.qt.qpipe.transform.markout_core.near:{[a;b] ((count a)=count b) and (all (null a)=null b) and all (null a) or 1e-6>=abs a-b}

/ one source's book for one sym at one instant on one clock: a single level each side
.qt.qpipe.transform.markout_core.bk:{[tm;sym;src;clk;bid;ask]
    ([] source_time:enlist tm; sym:enlist sym; venue:enlist src; bid:enlist bid; ask:enlist ask; clock:enlist clk)}

/ one execution
.qt.qpipe.transform.markout_core.fill:{[sym;side;size;px;id;clk]
    ([] source_time:enlist .qt.qpipe.transform.markout_core.t; venue:enlist `a; sym:enlist sym; side:enlist side; size:enlist size; price:enlist px; fill_id:enlist string id; clock:enlist clk)}

/ the test domain, declared as data: a currency pair, a cross routed over two
/ legs, two crypto pairs (one with a declared rate, one without), tickers (one
/ quoted in JPY), and one with no books at all
.qt.qpipe.transform.markout_core.domain:{[]
    inst:([] sym:`USDJPY`USDPLN,(`$"BTC-USDT"),`$("ETH-USDC";"ACME";"ABCJ";"NOBK");
        quote_ccy:`JPY`PLN`USDT`USDC`USD`JPY`USD;
        legs:(enlist `USDJPY;`EURUSD`EURPLN;enlist `$"BTC-USDT";enlist `$"ETH-USDC";enlist `ACME;enlist `ABCJ;enlist `NOBK);
        invert:(enlist 0b;10b;enlist 0b;enlist 0b;enlist 0b;enlist 0b;enlist 0b));
    conv:([] quote_ccy:enlist `JPY; report_ccy:enlist `USD; leg:enlist `USDJPY; invert:enlist 1b);
    .qpipe.transform.markout_core.table_domain[inst;conv]}

/ the fixture spec with changes
.qt.qpipe.transform.markout_core.sp:{[changes] .qpipe.transform.markout_core.fixture_spec,changes}

/ the books are built in time order, as a live buffer holds them: score arranges them, calc (the strict core) is tested on its own below
.qt.qpipe.transform.markout_core.calc:{[spec;e;m] .qpipe.transform.markout_core.score[.qt.qpipe.transform.markout_core.domain[];spec;e;m]}

/ one component's column at one horizon
.qt.qpipe.transform.markout_core.at:{[r;knd;hz;col] first (r col) where ((r`kind)=knd) and (r`horizon)=hz}

.qt.qpipe.transform.markout_core.ten_s:0D00:00:10

/ --- the core is independent of any source ---------------------------------

.qt.qpipe.transform.markout_core.test_the_core_names_no_source_vendor_table_or_implementation:{[tc]
    src:" " sv read0 `:src/etl/transforms/markout_core.q;
    forbidden:("marketwarehouse";"mkt_order_book";"FULL_AMOUNT";"security_code";"last_qty";"deal_tape";"book_events";"demo_deals";"fx_orderbook";
        "crypto_book";"cryptorust";"kafka";"singlestore";"hdb_";"fx_markout";"crypto_markout";"torq";".qtorq";"duckdb";"odbc");
    found:forbidden where {[s;w] 0<count ss[s;w]}[src] each forbidden;
    .qunit.assertEquals[found;();"no source, vendor, table or implementation appears in the core"]};

.qt.qpipe.transform.markout_core.test_the_core_makes_no_fx_assumption:{[tc]
    src:" " sv read0 `:src/etl/transforms/markout_core.q;
    found:("pip_factor";".qf.px";".qf.exec";"ccy_pair") where {[s;w] 0<count ss[s;w]}[src] each ("pip_factor";".qf.px";".qf.exec";"ccy_pair");
    .qunit.assertEquals[found;();"no pip, currency-pair parsing or FX library call"];
    / a symbol that spells a currency pair is priced as the resolver says, not as it reads
    inst:([] sym:enlist `EURUSD; quote_ccy:enlist `XYZ; legs:enlist enlist `EURUSD; invert:enlist enlist 0b);
    dom:.qpipe.transform.markout_core.table_domain[inst;0#([] quote_ccy:`symbol$(); report_ccy:`symbol$(); leg:`symbol$(); invert:`boolean$())];
    sp:`horizons`report_ccy`rate_timing`rates!(enlist .qt.qpipe.transform.markout_core.ten_s;`USD;`execution;(enlist `XYZ)!enlist 2f);
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`EURUSD;`a;`venue;1.5;1.5],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`EURUSD;`a;`venue;1.75;1.75];
    r:.qpipe.transform.markout_core.score[dom;sp;.qt.qpipe.transform.markout_core.fill[`EURUSD;1;100f;1.5;`x;`venue];m];
    / the quote currency is XYZ, declared worth 2 USD: 100*(1.75-1.5) = 25 XYZ = 50 USD
    .qunit.assertEquals[first r`quote_ccy;`XYZ;"the quote currency is the resolver's"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[.qt.qpipe.transform.markout_core.at[r;`total;.qt.qpipe.transform.markout_core.ten_s;`quote_amount];25f];"25 XYZ"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[.qt.qpipe.transform.markout_core.at[r;`total;.qt.qpipe.transform.markout_core.ten_s;`report_amount];50f];"50 USD"]};

/ --- the declared transform and its worked examples ----------------------------

.qt.qpipe.transform.markout_core.test_the_declared_transform_is_verified_on_all_three_examples:{[tc]
    r:.qetl.transform.verify `markout_core;
    .qunit.assertEquals[count r;4;"an FX direct pair, a crypto pair, a fixture equity, and the empty case"];
    .qunit.assertTrue[all exec passed from r;"every example reproduces its expected table: ",.Q.s1 r]};

.qt.qpipe.transform.markout_core.test_an_fx_direct_pair_by_hand:{[tc]
    / USDJPY buy of 1,000,000 at 150.00, reference 150.05 at +10s; report in USD at 1/150.00
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`USDJPY;`a;`venue;150f;150f],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`USDJPY;`a;`venue;150.05;150.05];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`f1;`venue];m];
    at:.qt.qpipe.transform.markout_core.at[r;;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`move];0.05];"150.05-150.00 in price units"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`quote_amount];50000f];"50,000 JPY"];
    .qunit.assertEquals[at[`total;`quote_ccy];`JPY;"in the quote currency"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`report_amount];50000%150f];"333.33 USD at the execution's rate"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`execution;`move];0f];"filled at the reference"]};

.qt.qpipe.transform.markout_core.test_horizon_timing_adds_the_translation_effect:{[tc]
    / the contract's worked example: 333.33 USD at the execution's rate, 333.22 at the horizon's
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`USDJPY;`a;`venue;150f;150f],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`USDJPY;`a;`venue;150.05;150.05];
    e:.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`f1;`venue];
    ex:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];e;m];
    h:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[enlist[`rate_timing]!enlist `horizon];e;m];
    hx:.qt.qpipe.transform.markout_core.at[h;`total;.qt.qpipe.transform.markout_core.ten_s;];
    xx:.qt.qpipe.transform.markout_core.at[ex;`total;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[hx`report_amount;50000%150.05];"333.22 USD at 1/150.05"];
    d:.qt.qpipe.transform.markout_core.domain[];
    .qunit.assertEquals[(.qpipe.transform.config_markout.content[d;.qt.qpipe.transform.markout_core.sp[enlist[`rate_timing]!enlist `horizon]])`rate_timing;`horizon;"the timing is in the configuration the row names"];
    .qunit.assertTrue[not (hx`config_id)~xx`config_id;"and the two timings are two configurations"];
    .qunit.assertEquals[hx`rate_time;t+0D00:00:09;"the rate's book is the horizon's"];
    .qunit.assertEquals[xx`rate_time;t-0D00:00:01;"and the execution's book under execution timing"];
    translation:(xx`report_amount)-hx`report_amount;
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[translation;50000*((1%150f)-(1%150.05))];"the difference is quote_amount*(rate_0-rate_h)"];
    .qunit.assertTrue[(translation>0.11) and translation<0.12;"about 0.11 USD"]};

.qt.qpipe.transform.markout_core.test_a_crypto_pair_ignores_a_stale_venue_and_converts_at_a_declared_rate:{[tc]
    / venue b's book is 9s old at the execution, past max_age 5s, so it cannot set the best ask
    t:.qt.qpipe.transform.markout_core.t;
    s:`$"BTC-USDT";
    m:raze (.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;s;`a;`venue;61990f;62010f];
        .qt.qpipe.transform.markout_core.bk[t-0D00:00:09;s;`b;`venue;61900f;61920f];
        .qt.qpipe.transform.markout_core.bk[t+0D00:00:09;s;`a;`venue;62010f;62030f]);
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[s;1;0.5;61998f;`c1;`venue];m];
    at:.qt.qpipe.transform.markout_core.at[r;;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`ref_t0];62000f];"mid of 61990/62010 alone"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`ref_t1];62020f];"mid of 62010/62030"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`quote_amount];0.5*(62020-61998)];"0.5 * 22 USDT"];
    .qunit.assertEquals[at[`total;`rate_source];`fixed;"USDT is declared, never assumed"];
    .qunit.assertTrue[null at[`total;`rate_sym];"a fixed rate has no pair"];
    .qunit.assertTrue[null at[`total;`rate_time];"and no book time"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`report_amount];11f];"11 USD"]};

.qt.qpipe.transform.markout_core.test_a_fixture_equity_is_priced_in_its_declared_currency:{[tc]
    / ACME sell of 100 at 50.5: mid 50 then 50.75; a ticker in the reporting currency has rate 1
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;50.5;51f];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ACME;-1;100f;50.5;`e1;`receipt];m];
    at:.qt.qpipe.transform.markout_core.at[r;;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`move];-0.25];"-(50.75-50.5)"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`execution;`move];0.5];"-(50-50.5)"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`report_amount];-25f];"-25 USD"];
    .qunit.assertEquals[at[`total;`rate];1f;"the quote currency is the reporting one"]};

.qt.qpipe.transform.markout_core.test_a_ticker_in_another_currency_converts_through_a_market_rate:{[tc]
    / ABCJ buy of 10 at 7500 JPY, mid 7500 -> 7600; USDJPY 149.5/150.5 at the execution. USD per JPY is the
    / inverted book, bid 1/150.5 and ask 1/149.5, and the rate is its mid - not 1/150 (the mid inverted), not the
    / bid, not 1/149.5 (#3318: a one-price book cannot tell these apart)
    t:.qt.qpipe.transform.markout_core.t;
    m:raze (.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ABCJ;`q;`venue;7500f;7500f];.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ABCJ;`q;`venue;7600f;7600f];
        .qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`USDJPY;`a;`venue;149.5;150.5]);
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ABCJ;1;10f;7500f;`j1;`venue];m];
    at:.qt.qpipe.transform.markout_core.at[r;`total;.qt.qpipe.transform.markout_core.ten_s;];
    rate:0.5*(1%150.5)+1%149.5;
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at`quote_amount;1000f];"10 * 100 JPY"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at`rate;rate];"the mid of 1/150.5 and 1/149.5"];
    .qunit.assertTrue[1e-9>abs (at`report_amount)-1000*rate;"6.6667 USD, at that rate exactly"];
    .qunit.assertEquals[at`rate_sym;`USDJPY;"read from the conversion pair"]};

/ --- cross legs, horizons -----------------------------------------------------

.qt.qpipe.transform.markout_core.test_a_reference_is_chained_over_the_resolvers_legs_with_inversion:{[tc]
    / USDPLN = (1/EURUSD) * EURPLN: 0.8*5 = 4 at the execution, 1*5.5 = 5.5 at +10s; a sell at 4.5
    t:.qt.qpipe.transform.markout_core.t;
    lk:{[tm;sym;px] .qt.qpipe.transform.markout_core.bk[tm;sym;`a;`venue;px;px]};
    m:raze (lk[t-0D00:00:01;`EURUSD;1.25];lk[t-0D00:00:01;`EURPLN;5f];lk[t+0D00:00:09;`EURUSD;1f];lk[t+0D00:00:09;`EURPLN;5.5]);
    sp:.qt.qpipe.transform.markout_core.sp[`report_ccy`rates!(`PLN;(`symbol$())!())];
    r:.qt.qpipe.transform.markout_core.calc[sp;.qt.qpipe.transform.markout_core.fill[`USDPLN;-1;1000f;4.5;`x1;`venue];m];
    at:.qt.qpipe.transform.markout_core.at[r;;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`ref_t0];4f];"(1/1.25)*5"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`ref_t1];5.5];"(1/1)*5.5"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`total;`move];-1f];"a sell loses the rise"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[at[`execution;`quote_amount];500f];"sold 0.5 above the reference"];
    .qunit.assertEquals[at[`total;`quote_ccy];`PLN;"the resolver's quote currency"]};

.qt.qpipe.transform.markout_core.test_a_missing_leg_makes_the_whole_chain_unavailable:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    lk:{[tm;sym;px] .qt.qpipe.transform.markout_core.bk[tm;sym;`a;`venue;px;px]};
    m:raze (lk[t-0D00:00:01;`EURUSD;1.25];lk[t+0D00:00:09;`EURUSD;1f]);
    sp:.qt.qpipe.transform.markout_core.sp[`report_ccy`rates!(`PLN;(`symbol$())!())];
    r:.qt.qpipe.transform.markout_core.calc[sp;.qt.qpipe.transform.markout_core.fill[`USDPLN;1;1000f;4.5;`x1;`venue];m];
    .qunit.assertEquals[r`status;`unavailable`unavailable;"no EURPLN book at either instant"];
    .qunit.assertTrue[all null r`move;"no move"];
    .qunit.assertTrue[all null r`report_amount;"no money"];
    .qunit.assertEquals[count r;2;"the rows are kept so the gap shows"]};

.qt.qpipe.transform.markout_core.test_horizons_expand_signed_and_zero_allowed:{[tc]
    / ACME buy of 10 at 100; mids 99 (9s and 1s before), 101 (at), 105 (9s after); t0 reads the 99, strictly before the fill
    t:.qt.qpipe.transform.markout_core.t;
    m:raze (.qt.qpipe.transform.markout_core.bk[t-0D00:00:09;`ACME;`q;`receipt;98f;100f];.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;98f;100f];.qt.qpipe.transform.markout_core.bk[t;`ACME;`q;`receipt;100f;102f];
        .qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;104f;106f]);
    hs:(neg 0D00:00:05;0D;0D00:00:10);
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[enlist[`horizons]!enlist hs];.qt.qpipe.transform.markout_core.fill[`ACME;1;10f;100f;`h1;`receipt];m];
    .qunit.assertEquals[r`horizon;raze 2#/:hs;"horizon-major, total then execution"];
    .qunit.assertEquals[r`kind;6#`total`execution;"two components per horizon"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[exec move from r where kind=`total;-1 1 5f];"99, 101 and 105 less the price"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[exec move from r where kind=`execution;3#-1f];"the reference at the execution is 99, the book strictly before it, at every horizon (#3477)"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[exec quote_amount from r where kind=`total;-10 10 50f];"size times the move"];
    .qunit.assertEquals[distinct r`time;enlist t+0D00:00:10;"a backfill stamps source_time plus the furthest horizon"]};

/ --- clocks ------------------------------------------------------------------------

.qt.qpipe.transform.markout_core.test_a_reference_on_another_clock_is_a_clock_mismatch_not_a_price:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`venue;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`venue;50.5;51f];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ACME;-1;100f;50.5;`e1;`receipt];m];
    .qunit.assertEquals[r`status;`clock_mismatch`clock_mismatch;"only venue-clock books exist for a receipt-clock fill"];
    .qunit.assertTrue[all null r`ref_t0;"the other clock's book is not a reference"];
    .qunit.assertTrue[all null r`move;"no move"];
    .qunit.assertTrue[all null r`quote_amount;"no money"];
    .qunit.assertEquals[r`clock;`receipt`receipt;"the row keeps the execution's clock"]};

.qt.qpipe.transform.markout_core.test_a_mismatch_at_one_instant_leaves_the_other_priced:{[tc]
    / receipt book at the execution, venue book only at the horizon
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`venue;50.5;51f];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ACME;-1;100f;50.5;`e1;`receipt];m];
    .qunit.assertEquals[r`status;`clock_mismatch`ok;"the total needs the horizon's book, the execution only its own"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[exec move from r where kind=`execution;enlist 0.5];"the execution still scores"]};

.qt.qpipe.transform.markout_core.test_two_clocks_in_one_call_each_read_their_own_books:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:raze (.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25];.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;50.5;51f];
        .qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`v;`venue;99f;101f];.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`v;`venue;109f;111f]);
    e:.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;100f;`r1;`receipt],.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;100f;`v1;`venue];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];e;m];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[exec ref_t1 from r where kind=`total;50.75 110f];"the receipt fill reads 50.75, the venue fill 110"];
    .qunit.assertEquals[distinct r`status;enlist `ok;"neither sees the other's book"]};

.qt.qpipe.transform.markout_core.test_an_execution_with_no_usable_clock_is_excluded_by_name:{[tc]
    dom:.qt.qpipe.transform.markout_core.domain[];
    sp:.qpipe.transform.markout_core.validate[dom;.qt.qpipe.transform.markout_core.sp[()!()]];
    e:raze (.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`u;`unknown];.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`n;`];.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`z;`wallclock]);
    u:.qpipe.transform.markout_core.unscoreable[dom;sp;e];
    .qunit.assertEquals[u`reason;3#`no_clock;"unknown, null and anything else"];
    .qunit.assertEquals[u`fill_id;(enlist "u";enlist "n";enlist "z");"named by identity"];
    .qunit.assertEquals[count .qpipe.transform.markout_core.score[dom;sp;e;0#.qpipe.transform.markout_core.market_data_in];0;"and produce no rows"]};

.qt.qpipe.transform.markout_core.test_each_exclusion_reason_is_counted_as_an_item_of_the_job:{[tc]
    dom:.qt.qpipe.transform.markout_core.domain[];
    sp:.qpipe.transform.markout_core.validate[dom;.qt.qpipe.transform.markout_core.sp[()!()]];
    e:raze (.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`u;`unknown];.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`n;`];.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`z;`venue]);
    saved:.qetl.metrics.state;
    delete from `.qetl.metrics.state;
    .qetl.log.with_context[enlist[`worker]!enlist `eg_markout;.qpipe.transform.markout_core.score;(dom;sp;e;0#.qpipe.transform.markout_core.market_data_in)];
    got:select job,item,total from .qetl.metrics.state where name=`markout_excluded;
    `.qetl.metrics.state set saved;
    .qunit.assertEquals[got;([] job:enlist `eg_markout; item:enlist `no_clock; total:enlist 2f);"two fills with no clock, under the job's name, item = reason"]};

/ --- statuses and money -----------------------------------------------------------

.qt.qpipe.transform.markout_core.test_a_quote_currency_without_a_rate_is_no_rate_but_keeps_the_price_measures:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    s:`$"ETH-USDC";
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;s;`a;`venue;1999.5;2000.5],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;s;`a;`venue;2009.5;2010.5];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[s;1;2f;1999f;`n1;`venue];m];
    .qunit.assertEquals[r`status;`no_rate`no_rate;"USDC has no entry in rates"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[r`move;11 1f];"the move is kept"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[r`quote_amount;22 2f];"and the quote-currency amount, which needs no rate"];
    .qunit.assertTrue[all null r`report_amount;"only the reporting amount is null"];
    .qunit.assertTrue[all null r`rate;"no rate"];
    .qunit.assertTrue[all null r`rate_source;"and no source for it"]};

.qt.qpipe.transform.markout_core.test_a_conversion_book_on_another_clock_is_no_rate:{[tc]
    / the reference is on the receipt clock (source b); the only USDJPY rate book is venue-clock
    t:.qt.qpipe.transform.markout_core.t;
    m:raze (.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`USDJPY;`b;`receipt;150f;150f];.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`USDJPY;`b;`receipt;150.5;150.5];
        .qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`USDJPY;`a;`venue;150f;150f]);
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`f1;`receipt];m];
    .qunit.assertEquals[r`status;`no_rate`no_rate;"the same clock rule applies to the rate"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[exec quote_amount from r where kind=`total;enlist 500000f];"1e6 * 0.5 JPY"]};

.qt.qpipe.transform.markout_core.test_unavailable_outranks_no_rate:{[tc]
    s:`$"ETH-USDC";
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[s;1;2f;1999f;`n1;`venue];0#.qpipe.transform.markout_core.market_data_in];
    .qunit.assertEquals[r`status;`unavailable`unavailable;"no book is unavailable even when no rate exists either"];
    .qunit.assertTrue[all null r`report_amount;"no money"]};

.qt.qpipe.transform.markout_core.test_a_null_size_is_no_size_with_null_money:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;50.5;51f];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ACME;-1;0n;50.5;`e1;`receipt];m];
    .qunit.assertEquals[r`status;`no_size`no_size;"a null size is no_size, not an ok row that contributes nothing"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[exec move from r where kind=`total;enlist -0.25];"the move is priced"];
    .qunit.assertTrue[not any null (r`ref_t0),r`ref_t1;"and so are its references"];
    .qunit.assertTrue[all null (r`quote_amount),r`report_amount;"but there is no money"]};

.qt.qpipe.transform.markout_core.test_a_size_that_is_not_a_size_is_still_excluded_as_bad_size:{[tc]
    exe:.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`z1;`receipt],.qt.qpipe.transform.markout_core.fill[`ACME;1;0f;50f;`z2;`receipt],.qt.qpipe.transform.markout_core.fill[`ACME;1;-1f;50f;`z3;`receipt],.qt.qpipe.transform.markout_core.fill[`ACME;1;0w;50f;`z4;`receipt],.qt.qpipe.transform.markout_core.fill[`ACME;1;0n;50f;`z5;`receipt];
    w:.qpipe.transform.markout_core.why[.qt.qpipe.transform.markout_core.domain[];.qt.qpipe.transform.markout_core.sp[()!()];exe];
    .qunit.assertEquals[w;``bad_size`bad_size`bad_size`;"zero, negative and infinite are bad_size; a null size is scored"]};

.qt.qpipe.transform.markout_core.test_unavailable_and_clock_mismatch_outrank_no_size_which_outranks_no_rate:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    sp:.qt.qpipe.transform.markout_core.sp[()!()];
    own:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;50.5;51f];
    other:update clock:`venue from own;
    nosz:.qt.qpipe.transform.markout_core.fill[`ACME;1;0n;50f;`n1;`receipt];
    .qunit.assertEquals[distinct (.qt.qpipe.transform.markout_core.calc[sp;nosz;0#.qpipe.transform.markout_core.market_data_in])`status;enlist `unavailable;"no book: unavailable outranks no_size"];
    .qunit.assertEquals[distinct (.qt.qpipe.transform.markout_core.calc[sp;nosz;other])`status;enlist `clock_mismatch;"another clock: clock_mismatch outranks no_size"]};

.qt.qpipe.transform.markout_core.test_the_last_delivery_of_an_identity_wins:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;50.5;51f];
    e:.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;40f;`d1;`receipt],.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`d1;`receipt];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];e;m];
    .qunit.assertEquals[r`price;2#50f;"one execution, the corrected one"]};

.qt.qpipe.transform.markout_core.test_money_is_size_times_move_and_report_is_quote_times_rate:{[tc]
    ex:.qpipe.transform.markout_core.fixture_examples[];
    r:raze {[e] .qpipe.transform.markout_core.score[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec;(e`inputs) first .qpipe.transform.markout_core.input_names;(e`inputs) last .qpipe.transform.markout_core.input_names]} each ex;
    .qunit.assertEquals[count r;6;"three executions, two components"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[r`quote_amount;(r`size)*r`move];"quote_amount = size * move"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[r`report_amount;(r`quote_amount)*r`rate];"report_amount = quote_amount * rate"];
    .qunit.assertEquals[distinct r`config_id;enlist .qpipe.transform.config_markout.id[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.validate[.qpipe.transform.markout_core.fixture_domain;.qpipe.transform.markout_core.fixture_spec]];"every row names the one configuration the fixture spec is"]};

/ --- the optional domain components --------------------------------------------------

.qt.qpipe.transform.markout_core.attributing:{[]
    d:.qt.qpipe.transform.markout_core.domain[];
    d,`attribute`keys!({[spec;fr;lg;books]
        ([] ri:fr`ri; kind:`half; step:1; move:0.5*(fr`side)*((fr`ref_t1)-fr`price); status:`reconciled)};`symbol$())}

.qt.qpipe.transform.markout_core.test_attribution_rows_get_money_and_the_domains_status_from_the_core:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;50.5;51f];
    e:.qt.qpipe.transform.markout_core.fill[`ACME;-1;100f;50.5;`e1;`receipt],.qt.qpipe.transform.markout_core.fill[`NOBK;1;100f;50f;`e2;`receipt];
    r:.qpipe.transform.markout_core.score[.qt.qpipe.transform.markout_core.attributing[];.qt.qpipe.transform.markout_core.sp[()!()];e;m];
    a:select from r where fill_id~\:"e1";
    .qunit.assertEquals[a`kind;`total`execution`half;"the core's components, then the domain's"];
    .qunit.assertEquals[a`step;0 0 1;"step is the domain's"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[a`quote_amount;-25 50 -12.5];"size times each move"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[a`report_amount;-25 50 -12.5];"converted by the same rate"];
    .qunit.assertEquals[a`status;`ok`ok`reconciled;"the domain's status replaces ok"];
    u:select from r where fill_id~\:"e2";
    .qunit.assertEquals[u`status;`unavailable`unavailable`unavailable;"an unpriced pair is unavailable whatever the domain says"];
    .qunit.assertTrue[all null u`move;"with no move"]};

.qt.qpipe.transform.markout_core.test_a_domain_can_mark_a_pair_unpriced:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;50.5;51f];
    d:.qt.qpipe.transform.markout_core.domain[],enlist[`available]!enlist {[spec;fr] (count fr)#0b};
    r:.qpipe.transform.markout_core.score[d;.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ACME;1;1f;50f;`a1;`receipt];m];
    .qunit.assertEquals[r`status;`unavailable`unavailable;"books exist, the domain says no"];
    .qunit.assertTrue[all null r`move;"no move"]};

/ --- readiness legs, exclusions ---------------------------------------------------------

.qt.qpipe.transform.markout_core.test_the_readiness_legs_are_the_resolvers_plus_the_conversion_leg:{[tc]
    d:.qt.qpipe.transform.markout_core.domain[];
    lg:.qpipe.transform.markout_core.legs_of[d;.qt.qpipe.transform.markout_core.sp[()!()];([] sym:`ABCJ`USDPLN`NOPE`ACME)];
    .qunit.assertEquals[lg 0;`ABCJ`USDJPY;"a JPY ticker is read with the pair that converts it"];
    .qunit.assertEquals[lg 1;`EURUSD`EURPLN;"the resolver's chain, in order"];
    .qunit.assertEquals[lg 2;`symbol$();"an instrument the resolver cannot price has none"];
    .qunit.assertEquals[lg 3;enlist `ACME;"a ticker in the reporting currency needs no conversion leg"];
    / a fixed rate adds no leg
    l2:.qpipe.transform.markout_core.legs_of[d;.qt.qpipe.transform.markout_core.sp[()!()];([] sym:enlist `$"BTC-USDT")];
    .qunit.assertEquals[l2 0;enlist `$"BTC-USDT";"USDT is declared, not read"]};

/ #3010: a fill id is a string, and the result is the same rows under the same key whatever the ids are called.
.qt.qpipe.transform.markout_core.test_string_ids_key_the_result_and_the_last_delivery_wins:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`venue;49.75;50.25],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`venue;50.5;51f];
    f:.qt.qpipe.transform.markout_core.fill[`ACME;1;100f;50.5;;`venue];
    / two ids of one character, which a column built from literals would collapse to a char vector, and a longer one
    e:raze (f[`a];f[`b];f[`$"fx-1700000000000000000-7"]);
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];e;m];
    .qunit.assertEquals[type r`fill_id;0h;"a list of strings"];
    .qunit.assertEquals[distinct r`fill_id;(enlist "a";enlist "b";"fx-1700000000000000000-7");"the ids come back as the text they went in as"];
    k:r`venue`fill_id`horizon`kind`step;
    .qunit.assertEquals[count r;count distinct flip k;"(venue; fill_id; horizon; kind; step) is a key"];
    / the same fills under other names: every column but the id is the same
    r2:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];update fill_id:(enlist "p";enlist "q";"zzz-9") from e;m];
    .qunit.assertEquals[delete fill_id from r;delete fill_id from r2;"the markout does not depend on what the id is called"];
    / a redelivery: the same text built twice is one identity, and the last delivery is the one kept
    d:raze (update price:50f from f[`a];update price:51f from f[`a];f[`b]);
    kept:.qpipe.transform.markout_core.last_delivery d;
    .qunit.assertEquals[(kept`fill_id;kept`price);((enlist "a";enlist "b");51 50.5f);"one row per (venue; id): the last delivery of a, then b, in the order those arrived"]};

.qt.qpipe.transform.markout_core.test_exclusions_are_named_in_precedence_order:{[tc]
    d:.qt.qpipe.transform.markout_core.domain[];
    sp:.qpipe.transform.markout_core.validate[d;.qt.qpipe.transform.markout_core.sp[()!()]];
    t:.qt.qpipe.transform.markout_core.t;
    e:([] source_time:(t;t;0Np;t;t;t;t); venue:`a`a`a`a`a``a; sym:`NOPE`ACME`ACME`ACME`ACME`ACME`ACME; side:1 1 1 0 1 1 1;
        size:7#1f; price:(1f;1f;1f;1f;0f;1f;1f); fill_id:(enlist "a";enlist "b";enlist "c";enlist "d";enlist "e";enlist "f";enlist "g"); clock:7#`venue);
    u:.qpipe.transform.markout_core.unscoreable[d;sp;e];
    .qunit.assertEquals[u`reason;`no_route`no_time`bad_side`bad_price`no_identity;"route, time, side, price, identity"];
    .qunit.assertEquals[u`fill_id;(enlist "a";enlist "c";enlist "d";enlist "e";enlist "f");"by identity"]};

/ --- the schema -----------------------------------------------------------------------------

.qt.qpipe.transform.markout_core.test_an_empty_input_gives_an_empty_result_with_the_declared_schema:{[tc]
    d:.qt.qpipe.transform.markout_core.domain[];
    r:.qpipe.transform.markout_core.score[d;.qt.qpipe.transform.markout_core.sp[()!()];0#.qpipe.transform.markout_core.executions_in;0#.qpipe.transform.markout_core.market_data_in];
    .qunit.assertEquals[count r;0;"no rows"];
    .qunit.assertEquals[meta r;meta .qpipe.transform.markout_core.result;"the declared schema"];
    / every execution excluded is the same thing
    e:.qt.qpipe.transform.markout_core.fill[`ACME;0;1f;50f;`b1;`receipt];
    r2:.qpipe.transform.markout_core.score[d;.qt.qpipe.transform.markout_core.sp[()!()];e;0#.qpipe.transform.markout_core.market_data_in];
    .qunit.assertEquals[meta r2;meta .qpipe.transform.markout_core.result;"an input that is all excluded"]};

.qt.qpipe.transform.markout_core.test_the_result_carries_the_contracts_core_columns_in_the_contracts_order:{[tc]
    c:cols .qpipe.transform.markout_core.result;
    core:.qpipe.transform.markout_core.core_cols;
    .qunit.assertEquals[count core;26;"the contract lists 26 core columns"];
    .qunit.assertTrue[not any `report_ccy`rate_timing`contract_version in c;"the configuration's three fields are the snapshot's, not the row's (#1999)"];
    .qunit.assertEquals[c except .qpipe.transform.markout_core.long_key_cols;core;"the core columns in the contract's order, and only kind and step besides"];
    .qunit.assertEquals[c?.qpipe.transform.markout_core.long_key_cols;(1+c?`horizon),2+c?`horizon;"kind and step sit right after horizon"];
    t:exec c!t from meta .qpipe.transform.markout_core.result;
    .qunit.assertEquals[t`config_id`side`horizon`move`rate_time`clock;"sjnfps";"types"]};

/ --- spec validation, at declaration -----------------------------------------------------

.qt.qpipe.transform.markout_core.test_a_bad_spec_is_refused_by_name:{[tc]
    d:.qt.qpipe.transform.markout_core.domain[];
    v:.qpipe.transform.markout_core.validate[d;];
    sp:.qpipe.transform.markout_core.fixture_spec;
    .qunit.assertThrows[v;`horizons _ sp;"*spec is missing horizons*";"a required key"];
    .qunit.assertThrows[v;`report_ccy`rate_timing _ sp;"*spec is missing report_ccy, rate_timing*";"all the missing keys at once"];
    .qunit.assertThrows[v;sp,enlist[`rate_timng]!enlist `horizon;"*undeclared key(s) rate_timng*";"a misspelt key is not ignored"];
    .qunit.assertThrows[v;sp,enlist[`horizons]!enlist 0#0D;"*horizons must be a non-empty list of timespans*";"no horizons"];
    .qunit.assertThrows[v;sp,enlist[`horizons]!enlist 1 2;"*horizons must be a non-empty list of timespans*";"bare numbers are nanoseconds"];
    .qunit.assertThrows[v;sp,enlist[`horizons]!enlist 2#.qt.qpipe.transform.markout_core.ten_s;"*horizons must be distinct*";"duplicates"];
    .qunit.assertThrows[v;sp,enlist[`horizons]!enlist (0D00:00:01;0Nn);"*must not contain a null*";"a null"];
    .qunit.assertThrows[v;sp,enlist[`max_age]!enlist 0D;"*max_age must be a positive timespan*";"zero max_age"];
    .qunit.assertThrows[v;sp,enlist[`report_ccy]!enlist `;"*report_ccy must be a non-null symbol*";"null reporting currency"];
    .qunit.assertThrows[v;sp,enlist[`rate_timing]!enlist `later;"*rate_timing must be `execution or `horizon*";"unknown timing"];
    .qunit.assertThrows[v;sp,enlist[`rates]!enlist (enlist `USDT)!enlist -1f;"*rates?USDT? must be*";"a negative fixed rate"];
    .qunit.assertThrows[v;sp,enlist[`rates]!enlist (enlist `USDT)!enlist 0w;"*rates?USDT? must be*";"an infinite fixed rate"];
    .qunit.assertThrows[v;sp,enlist[`rates]!enlist (enlist `USDT)!enlist `a`;"*rates?USDT? must be*";"a null rate sym"];
    .qunit.assertThrows[v;sp,enlist[`rates]!enlist (enlist `JPY)!enlist `a`EURJPY;"*does not accept EURJPY*";"a pair the resolver's conversion refuses"];
    .qunit.assertThrows[v;5;"*spec must be a dictionary*";"not a spec"];
    .qunit.assertEquals[(v sp)`max_age;.qf.mkt.reference_max_age;"max_age defaults to the shared reference age"]};

.qt.qpipe.transform.markout_core.test_a_domain_validates_its_own_keys:{[tc]
    d:.qt.qpipe.transform.markout_core.domain[];
    d,:`keys`validate!(enlist `tolerance;{[spec] if[spec[`tolerance]<0f; '"tolerance must be non-negative"]; spec});
    v:.qpipe.transform.markout_core.validate[d;];
    .qunit.assertEquals[(v .qt.qpipe.transform.markout_core.sp[enlist[`tolerance]!enlist 1e-6])`tolerance;1e-6;"a key the domain declares is accepted"];
    .qunit.assertThrows[v;.qt.qpipe.transform.markout_core.sp[enlist[`tolerance]!enlist -1f];"*tolerance must be non-negative*";"and checked by the domain"]};

.qt.qpipe.transform.markout_core.test_declaring_a_transform_validates_its_spec_first:{[tc]
    d:.qt.qpipe.transform.markout_core.domain[];
    bad:.qt.qpipe.transform.markout_core.sp[enlist[`rate_timing]!enlist `never];
    f:{[d;bad] .qpipe.transform.markout_core.declare[`markout_core_bad;d;bad;.qpipe.transform.markout_core.fixture_examples[]]}[d;];
    .qunit.assertThrows[f;bad;"*rate_timing must be*";"refused when declared"];
    .qunit.assertFalse[`markout_core_bad in .qetl.transform.defined[];"and nothing is registered"]};

/ --- the horizon grid: one validated spec, read by every consumer (#2080) -----------------

/ a signed, sub-second grid, deliberately out of order
.qt.qpipe.transform.markout_core.grid:{[] -0D00:00:00.250 0D 0D00:00:00.500 0D00:00:02}

.qt.qpipe.transform.markout_core.test_horizon_labels_are_exact_signed_milliseconds_in_input_order:{[tc]
    lab:.qpipe.transform.markout_core.horizon_labels[-0D00:00:01 0D 0D00:00:00.500];
    .qunit.assertEquals[key lab;-0D00:00:01 0D 0D00:00:00.500;"keyed by the horizons, in input order"];
    .qunit.assertEquals[value lab;`neg_1000`0`500;"-1s is neg_1000, 0 is 0, +500ms is 500"];
    g:.qt.qpipe.transform.markout_core.grid[];
    .qunit.assertEquals[value .qpipe.transform.markout_core.horizon_labels g;`neg_250`0`500`2000;"a signed sub-second grid, unsorted"];
    .qunit.assertEquals[value .qpipe.transform.markout_core.horizon_labels reverse g;reverse `neg_250`0`500`2000;"the order is the caller's"];
    .qunit.assertEquals[value .qpipe.transform.markout_core.horizon_labels enlist 0D00:01;enlist `60000;"one horizon is still a dictionary"];
    c:.qpipe.transform.markout_core.horizon_columns[`pips;g];
    .qunit.assertEquals[value c;`pips_neg_250`pips_0`pips_500`pips_2000;"output naming reads the same labels"]};

.qt.qpipe.transform.markout_core.test_a_horizon_grid_that_cannot_be_named_is_refused_by_name:{[tc]
    f:.qpipe.transform.markout_core.horizon_labels;
    .qunit.assertThrows[f;1000 2000;"*horizons must be a non-empty list of timespans*";"bare longs"];
    .qunit.assertThrows[f;0D00:00:01;"*horizons must be a non-empty list of timespans*";"an atom is not a grid"];
    .qunit.assertThrows[f;(0D00:00:01;1000);"*horizons must be a non-empty list of timespans*";"a mixed list"];
    .qunit.assertThrows[f;0#0D;"*horizons must be a non-empty list of timespans*";"an empty grid"];
    .qunit.assertThrows[f;0D00:00:01 0D00:00:01;"*horizons must be distinct*";"duplicates"];
    .qunit.assertThrows[f;(0D00:00:01;0Nn);"*horizons must not contain a null timespan*";"a null"];
    .qunit.assertThrows[f;(0D00:00:01;0Wn);"*horizons must be finite*";"+infinity"];
    .qunit.assertThrows[f;(0D00:00:01;-0Wn);"*horizons must be finite*";"-infinity"];
    .qunit.assertThrows[f;0D00:00:01 0D00:00:00.000500;"*horizons must be whole milliseconds*";"half a millisecond"];
    .qunit.assertThrows[f;enlist -0D00:00:00.000000001;"*horizons must be whole milliseconds*";"a nanosecond before"];
    .qunit.assertThrows[.qpipe.transform.markout_core.horizon_columns[;enlist 0D00:00:01];"pips";"*stem must be a non-null symbol*";"a string stem"]};

.qt.qpipe.transform.markout_core.test_a_custom_grid_is_read_alike_by_every_consumer:{[tc]
    g:.qt.qpipe.transform.markout_core.grid[];
    t:.qt.qpipe.transform.markout_core.t;
    sp:.qt.qpipe.transform.markout_core.sp[enlist[`horizons]!enlist g];
    d:.qt.qpipe.transform.markout_core.domain[];
    / reference fetching and live holdback
    .qunit.assertEquals[.qpipe.transform.markout_core.reach sp;0D00:00:02;"the read reaches to the furthest horizon"];
    .qunit.assertEquals[.qpipe.transform.markout_core.lookback sp;0D00:00:00.250;"and back by the most negative"];
    .qunit.assertEquals[.qpipe.transform.markout_core.wait[sp;0D00:00:01];0D00:00:02;"the holdback waits for the furthest horizon"];
    .qunit.assertEquals[.qpipe.transform.markout_core.wait[sp,enlist[`horizons]!enlist enlist -0D00:00:05;0D00:00:01];0D00:00:01;"never less than settle"];
    .qunit.assertEquals[.qpipe.transform.fx_markout.wait[sp;0D00:00:01];0D00:00:02;"a domain's wait is the core's"];
    .qunit.assertEquals[.qpipe.transform.fx_markout.lookback sp;0D00:00:00.250;"a domain's lookback is the core's"];
    / scoring: a row per horizon, each against the book that stood at that instant
    m:raze (.qt.qpipe.transform.markout_core.bk[t-0D00:00:00.300;`USDJPY;`a;`venue;150f;150f];
        .qt.qpipe.transform.markout_core.bk[t-0D00:00:00.100;`USDJPY;`a;`venue;150.01;150.01];
        .qt.qpipe.transform.markout_core.bk[t+0D00:00:00.400;`USDJPY;`a;`venue;150.02;150.02];
        .qt.qpipe.transform.markout_core.bk[t+0D00:00:01.900;`USDJPY;`a;`venue;150.03;150.03]);
    r:.qpipe.transform.markout_core.score[d;sp;.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`f1;`venue];m];
    tot:select from r where kind=`total;
    .qunit.assertEquals[tot`horizon;g;"one scored row per horizon, in the grid's order"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[tot`ref_t1;150 150.01 150.02 150.03];"each read at its own instant"];
    / output naming: the scored horizons name exactly the columns the labels declare
    cols_:.qpipe.transform.markout_core.horizon_columns[`ref;g];
    named:(value cols_)!{[tot;h] first exec ref_t1 from tot where horizon=h}[tot;] each key cols_;
    .qunit.assertEquals[key named;`ref_neg_250`ref_0`ref_500`ref_2000;"the columns come from the grid"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[value named;150 150.01 150.02 150.03];"and carry that horizon's figure"];
    / configuration identity
    cid:{[d;sp] .qpipe.transform.config_markout.id[d;.qpipe.transform.markout_core.validate[d;sp]]}[d;];
    c:.qpipe.transform.config_markout.content[d;sp];
    .qunit.assertEquals[c`horizons;asc g;"the snapshot records the validated grid"];
    .qunit.assertEquals[tot`config_id;(count tot)#cid sp;"and the rows name that snapshot"];
    .qunit.assertTrue[not (cid sp)~cid .qt.qpipe.transform.markout_core.sp[enlist[`horizons]!enlist g,0D00:00:03];"a longer grid is another configuration"];
    .qunit.assertTrue[not (cid sp)~cid .qt.qpipe.transform.markout_core.sp[enlist[`horizons]!enlist (-0D00:00:00.250;0D;0D00:00:00.501;0D00:00:02)];"one millisecond moved is another configuration"];
    / an unnameable grid is refused by the same validation at declaration
    .qunit.assertThrows[.qpipe.transform.markout_core.validate[d;];sp,enlist[`horizons]!enlist (0D;0Wn);"*horizons must be finite*";"infinite"];
    .qunit.assertThrows[.qpipe.transform.markout_core.validate[d;];sp,enlist[`horizons]!enlist 0D00:00:01 0D00:00:00.000500;"*whole milliseconds*";"sub-millisecond"]};

/ --- a variant's price is its combine's declared mid (#3003, #3004) and its stale fits the spec (#3005) -----

/ EURUSD priced by `median_top`: venues a 1.0/1.1, b no bid / 1.15, c 1.2/1.3 at 10:00:00, a buy at 1.10 at 10:00:00.5
.qt.qpipe.transform.markout_core.median_run:{[]
    t:.qt.qpipe.transform.markout_core.t;
    dom:.qpipe.transform.markout_core.table_domain[([] sym:enlist `EURUSD; quote_ccy:enlist `USD; legs:enlist enlist `EURUSD; invert:enlist enlist 0b);0#([] quote_ccy:`symbol$(); report_ccy:`symbol$(); leg:`symbol$(); invert:`boolean$())];
    spec:`horizons`report_ccy`rate_timing`max_age`reference!(enlist 0D00:00:01;`USD;`execution;0D00:00:05;`median_top);
    md:([] source_time:3#t; sym:3#`EURUSD; venue:`a`b`c; bid:1.0 0n 1.2; ask:1.1 1.15 1.3; clock:3#`venue);
    exe:([] source_time:enlist t+0D00:00:00.5; venue:enlist `v; sym:enlist `EURUSD; side:enlist 1; size:enlist 1e6; price:enlist 1.10; fill_id:enlist "f1"; clock:enlist `venue);
    .qpipe.transform.markout_core.score[dom;spec;exe;md]}

.qt.qpipe.transform.markout_core.test_a_median_reference_skips_the_venues_with_no_side_and_flips_no_sign:{[tc]
    r:.qt.qpipe.transform.markout_core.median_run[];
    tot:first select from r where kind=`total;
    / live bids 1.0 1.2 -> 1.1; live asks 1.1 1.15 1.3 -> 1.15; mids of the two-sided books 1.05 and 1.25 -> 1.15 (the null bid is not a 0n in the middle)
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist tot`ref_t0;enlist 1.15];"the reference is the median of the live mids, not the midpoint of the medians"];
    / a buy at 1.10 against 1.15 gained 0.05 on 1,000,000
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist tot`move;enlist 0.05];"the move is positive: the null venue did not drag the median down"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist tot`quote_amount;enlist 50000f];"quote_amount +50000, as 1e6 x 0.05"];
    .qunit.assertEquals[tot`status;`ok;"and the row is ok"]};

.qt.qpipe.transform.markout_core.test_a_direct_pairs_leg_price_and_reference_are_the_combines_mid_not_the_midpoint:{[tc]
    r:.qt.qpipe.transform.markout_core.median_run[];
    / the median of the bids and of the asks is 1.1 and 1.15, whose midpoint 1.125 is NOT the median mid 1.15
    v:(.qetl.reference.at[`median_top;.qetl.mapped.arrange[`market_data] ([] source_time:3#.qt.qpipe.transform.markout_core.t; sym:3#`EURUSD; venue:`a`b`c; bid:1.0 0n 1.2; ask:1.1 1.15 1.3; clock:3#`venue);0D00:00:05;enlist `EURUSD;enlist .qt.qpipe.transform.markout_core.t+0D00:00:00.5;enlist `venue])`same;
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[v`bid;enlist 1.1] and .qt.qpipe.transform.markout_core.near[v`ask;enlist 1.15];"the variant's own bid and ask"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[v`mid;enlist 1.15];"its declared mid"];
    ref:first exec ref_t0 from r where kind=`total;
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist ref;v`mid];"the markout reference is the variant's mid"]};

.qt.qpipe.transform.markout_core.test_chain_mid_uses_a_declared_mid_and_keeps_the_midpoint_chain_for_a_midpoint_variant:{[tc]
    near:.qt.qpipe.transform.markout_core.near;
    / a midpoint variant (best): mid 1.25 is 0.5*(1.0+1.5), so the leg chains as before - half the products of bids and asks, inverted too
    o:.qpipe.transform.markout_core.orient[`EURUSD`EURUSD;01b;([] bid:1.0 1.0; ask:1.5 1.5; mid:1.25 1.25)];
    .qunit.assertTrue[near[o`cbid;o`bid] and near[o`cask;o`ask];"a midpoint variant is chained on its bids and asks, bit for bit as before"];
    .qunit.assertTrue[near[.qpipe.transform.markout_core.chain_mid[enlist o];(0.5*1.0+1.5),0.5*(1f%1.5)+1f%1.0];"the midpoint of the oriented book, inverted leg included"];
    / a median variant: mid 1.4 is not the midpoint 1.25, so it is the chain's mid itself, 1%1.4 inverted
    o:.qpipe.transform.markout_core.orient[`EURUSD`EURUSD;01b;([] bid:1.0 1.0; ask:1.5 1.5; mid:1.4 1.4)];
    .qunit.assertTrue[near[.qpipe.transform.markout_core.chain_mid[enlist o];1.4,1f%1.4];"one leg: the declared mid, and 1%mid when inverted"];
    two:(([] bid:enlist 1.0; ask:enlist 1.5; cbid:enlist 1.4; cask:enlist 1.4); ([] bid:enlist 2f; ask:enlist 3f; cbid:enlist 2f; cask:enlist 2f));
    .qunit.assertTrue[near[.qpipe.transform.markout_core.chain_mid[two];enlist 2.8];"a chain of declared mids is their product"];
    .qunit.assertTrue[near[.qpipe.transform.markout_core.chain_mid[enlist ([] bid:1.1 1.2; ask:1.3 1.4)];1.2 1.3];"legs without chain sides are the midpoint"]};

.qt.qpipe.transform.markout_core.test_a_variant_staler_than_the_specs_max_age_is_refused_with_the_policys_words:{[tc]
    .qetl.reference.register[`eg_best_1m;`venues`stale`offset`transform`combine!(`all;0D00:01:00;0D;`top;`best)];
    d:.qt.qpipe.transform.markout_core.domain[];
    sp:.qt.qpipe.transform.markout_core.sp[`reference`max_age!(`eg_best_1m;0D00:00:05)];
    r:@[.qpipe.transform.markout_core.validate[d;];sp;{[e] e}];
    .qetl.reference.variants:(enlist `eg_best_1m) _ .qetl.reference.variants;
    .qunit.assertTrue[(10h=type r) and r like "markout_core: eg_best_1m: stale 0D00:01:00.000000000 is longer than the spec's max_age 0D00:00:05.000000000 - the job reads no book older*raise the spec's max_age or lower the variant's stale";"refused, naming both limits and the fix"];
    / a stale within the limit, and `spec, are accepted
    .qetl.reference.register[`eg_best_2s;`venues`stale`offset`transform`combine!(`all;0D00:00:02;0D;`top;`best)];
    ok:(.qpipe.transform.markout_core.validate[d;sp,enlist[`reference]!enlist `eg_best_2s])`reference;
    .qetl.reference.variants:(enlist `eg_best_2s) _ .qetl.reference.variants;
    .qunit.assertEquals[ok;`eg_best_2s;"a stale inside max_age is accepted"];
    .qunit.assertEquals[(.qpipe.transform.markout_core.validate[d;sp,enlist[`reference]!enlist .qetl.reference.default])`reference;.qetl.reference.default;"a variant on `spec is accepted"]};

.qt.qpipe.transform.markout_core.test_chain_legs_picks_each_position_with_a_fill_past_a_shorter_chain:{[tc]
    r:.qpipe.transform.markout_routes.chain_legs[([] legs:(`a`b`c;enlist `d;`symbol$();`e`f); invs:(101b;enlist 1b;`boolean$();01b))];
    .qunit.assertEquals[r`legs;(`a`d``e;`b```f;`c```);"each position takes the row's leg, null past the chain's end"];
    .qunit.assertEquals[r`invs;(1100b;0001b;1000b);"inversions follow, unflipped past the end"];
    e:.qpipe.transform.markout_routes.chain_legs[([] legs:(2#enlist `symbol$()); invs:2#enlist `boolean$())];
    .qunit.assertEquals[count e`legs;0;"no leg anywhere is no position"];
    o:.qpipe.transform.markout_routes.chain_legs[([] legs:enlist enlist `x; invs:enlist enlist 1b)];
    .qunit.assertEquals[o;`legs`invs!(enlist enlist `x;enlist enlist 1b);"one row, one leg"]};

.qt.qpipe.transform.markout_core.test_references_at_t0_do_not_depend_on_how_many_horizons_are_scored:{[tc]
    d:.qpipe.transform.markout_core.fixture_domain;
    ex:flip `source_time`venue`sym`side`size`price`fill_id`clock!flip ((2026.09.17D10:00:00;`a;`USDJPY;1;1e6;150f;"x1";`venue);(2026.09.17D10:00:02;`a;`USDJPY;-1;1e6;150f;"x2";`venue));
    md:flip `source_time`sym`venue`bid`ask`clock!flip ((2026.09.17D09:59:59;`USDJPY;`a;149.9;150.1;`venue);(2026.09.17D10:00:01;`USDJPY;`a;150.0;150.2;`venue);(2026.09.17D10:00:12;`USDJPY;`a;150.3;150.5;`venue));
    md:.qpipe.transform.markout_core.arranged md;
    sp1:.qt.qpipe.transform.markout_core.sp[enlist[`horizons]!enlist enlist 0D00:00:05];
    sp3:.qt.qpipe.transform.markout_core.sp[enlist[`horizons]!enlist 0D00:00:05 0D00:00:07 0D00:00:10];
    r1:.qpipe.transform.markout_core.calc[d;sp1;ex;md];
    r3:.qpipe.transform.markout_core.calc[d;sp3;ex;md];
    h:select from r3 where horizon=0D00:00:05;
    .qunit.assertEquals[count r3;3*count r1;"three horizons give three times the rows"];
    .qunit.assertEquals[(cols[r1] except `config_id`time)#h;(cols[r1] except `config_id`time)#r1;"the 5s rows of three horizons are the rows of one horizon, t0 references included"];
    .qunit.assertEquals[count distinct select source_time,fill_id,ref_t0,rate from r3;count distinct select source_time,fill_id,ref_t0,rate from r1;"t0 carries one reference per execution"]};

.qt.qpipe.transform.markout_core.test_a_domain_method_of_the_wrong_arity_is_refused_by_key:{[tc]
    d:.qt.qpipe.transform.markout_core.domain[];
    sp:.qpipe.transform.markout_core.fixture_spec;
    v:.qpipe.transform.markout_core.validate;
    .qunit.assertThrows[v[;sp];`resolve _ d;"markout_core: a domain is missing resolve";"a domain without resolve"];
    .qunit.assertThrows[v[;sp];@[d;`convert;:;{[a;b] a}];"markout_core: a domain's convert takes 2 parameter(s) - it must take 3";"convert at the wrong arity"];
    .qunit.assertThrows[v[;sp];@[d;`validate;:;{[a;b] a}];"markout_core: a domain's validate takes 2 parameter(s) - it must take 1";"an optional method is held to its arity too"]};

/ --- input hygiene, dedup and readiness (#3143) -------------------------------------------

/ The fixture USDJPY scored against a t0 book of the given sides and a locked 150.05 at +9s.
.qt.qpipe.transform.markout_core.usdjpy_at:{[bid;ask]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`USDJPY;`a;`venue;bid;ask],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`USDJPY;`a;`venue;150.05;150.05];
    .qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`f1;`venue];m]}

.qt.qpipe.transform.markout_core.test_a_zero_or_negative_side_is_not_a_quote:{[tc]
    / a vendor's empty bid written as 0 (or a -1 sentinel) once gave ref_t0 75 (or 74.5) and a 1%0 = 0w rate, all `ok
    {[bid]
        r:.qt.qpipe.transform.markout_core.usdjpy_at[bid;150f];
        .qunit.assertEquals[exec status from r where kind=`execution;enlist `unavailable;"no reference at the execution with bid ",string bid];
        .qunit.assertTrue[all null r`ref_t0;"ref_t0 is null, not the midpoint of ",string[bid]," and 150"];
        / the same book is the JPY conversion at the execution: it sets no rate either
        .qunit.assertTrue[all null r`rate;"no 0w or negative rate"];
        .qunit.assertEquals[exec status from r where kind=`total;enlist `no_rate;"the markout keeps its move but has no rate"];
        .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[exec move from r where kind=`total;enlist 150.05-150f];"the horizon still prices the move"]
      } each 0 -1f;
    / a null side (a one-sided book) was already unpriced, and stays so
    .qunit.assertEquals[exec status from .qt.qpipe.transform.markout_core.usdjpy_at[0n;150f] where kind=`execution;enlist `unavailable;"a null side is unpriced too"]};

.qt.qpipe.transform.markout_core.test_a_refused_redelivery_excludes_the_identity_it_does_not_revive_the_old_one:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`USDJPY;`a;`venue;150f;150f],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`USDJPY;`a;`venue;150.05;150.05];
    f:.qt.qpipe.transform.markout_core.fill;
    dom:.qt.qpipe.transform.markout_core.domain[];
    sp:.qt.qpipe.transform.markout_core.sp[()!()];
    / the venue replaces f1 with a delivery the core refuses: f1 is not scored at its old price, and is excluded once
    e:f[`USDJPY;1;1e6;150f;`f1;`venue],f[`USDJPY;1;1e6;0f;`f1;`venue];
    .qunit.assertEquals[count .qt.qpipe.transform.markout_core.calc[sp;e;m];0;"the replaced delivery is not scored"];
    u:.qpipe.transform.markout_core.unscoreable[dom;sp;e];
    .qunit.assertEquals[(u`fill_id;u`reason);(enlist "f1";enlist `bad_price);"excluded for its last delivery's reason, once"];
    / the other way round: a refused delivery replaced by a good one is scored and not counted as excluded
    g:f[`USDJPY;1;1e6;0f;`f2;`venue],f[`USDJPY;1;1e6;150f;`f2;`venue];
    .qunit.assertEquals[exec distinct price from .qt.qpipe.transform.markout_core.calc[sp;g;m];enlist 150f;"the good last delivery is scored"];
    .qunit.assertEquals[count .qpipe.transform.markout_core.unscoreable[dom;sp;g];0;"and nothing is excluded"]};

.qt.qpipe.transform.markout_core.test_a_size_that_is_not_positive_and_finite_is_excluded_as_bad_size:{[tc]
    dom:.qt.qpipe.transform.markout_core.domain[];
    sp:.qt.qpipe.transform.markout_core.sp[()!()];
    f:.qt.qpipe.transform.markout_core.fill;
    / a signed-quantity tape: side -1 AND size -1e6 once double-negated the money; the side carries the sign
    e:f[`USDJPY;-1;-1e6;150f;`n1;`venue],f[`USDJPY;1;0f;150f;`n2;`venue],f[`USDJPY;1;0w;150f;`n3;`venue],f[`USDJPY;1;1e6;150f;`n4;`venue];
    u:.qpipe.transform.markout_core.unscoreable[dom;sp;e];
    .qunit.assertEquals[(u`fill_id;u`reason);(("n1";"n2";"n3");3#`bad_size);"negative, zero and infinite sizes are bad_size"]};

.qt.qpipe.transform.markout_core.test_a_fill_id_that_is_not_a_non_empty_string_has_no_identity:{[tc]
    dom:.qt.qpipe.transform.markout_core.domain[];
    sp:.qt.qpipe.transform.markout_core.sp[()!()];
    e:.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`ok1;`venue];
    / a null symbol (count 1, so not "empty") and a one-character id built as a char atom
    bad:(update fill_id:enlist ` from e),update fill_id:enlist "c" from e;
    .qunit.assertEquals[type each bad`fill_id;-11 -10h;"the two ids are a symbol and a char atom"];
    u:.qpipe.transform.markout_core.unscoreable[dom;sp;bad];
    .qunit.assertEquals[u`reason;2#`no_identity;"neither is a string id"];
    .qunit.assertEquals[count .qpipe.transform.markout_core.unscoreable[dom;sp;update fill_id:enlist enlist "c" from e];0;"a one-character string is"]};

/ BTC-USDT whose USDT rate is read from source a's USDTUSD book, as a bounded window holds it.
.qt.qpipe.transform.markout_core.usdt_domain:{[]
    .qpipe.transform.markout_core.table_domain[([] sym:enlist `$"BTC-USDT"; quote_ccy:enlist `USDT; legs:enlist enlist `$"BTC-USDT"; invert:enlist enlist 0b);
        ([] quote_ccy:enlist `USDT; report_ccy:enlist `USD; leg:enlist `USDTUSD; invert:enlist 0b)]}
.qt.qpipe.transform.markout_core.usdt_spec:{[] `horizons`report_ccy`rate_timing`rates!(enlist 0D00:00:10;`USD;`execution;(enlist `USDT)!enlist `a`USDTUSD)}
.qt.qpipe.transform.markout_core.usdt_fill:{[] update sym:`$"BTC-USDT" from .qt.qpipe.transform.markout_core.fill[`USDJPY;1;1f;100f;`u1;`venue]}

.qt.qpipe.transform.markout_core.test_readiness_needs_a_book_of_an_instrument_leg_not_only_the_conversion:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    bk:.qt.qpipe.transform.markout_core.bk;
    un:.qpipe.transform.markout_core.unmet[.qt.qpipe.transform.markout_core.usdt_domain[];.qt.qpipe.transform.markout_core.usdt_spec[];.qt.qpipe.transform.markout_core.usdt_fill[]];
    / only the USDTUSD rate book landed: every row would be `unavailable and the window covered for good
    .qunit.assertEquals[un bk[t-0D00:00:01;`USDTUSD;`a;`venue;1f;1f];enlist "market_data holds no book for any of the 1 instrument leg(s) the window's 1 execution(s) are priced from";"a conversion book alone is not the window's data"];
    .qunit.assertEquals[un bk[t-0D00:00:01;`USDTUSD;`a;`venue;1f;1f],bk[t-0D00:00:01;`$"BTC-USDT";`a;`venue;99f;101f];();"with the instrument's book the window is ready"]};

.qt.qpipe.transform.markout_core.test_readiness_needs_the_conversion_book_on_the_executions_clock:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    bk:.qt.qpipe.transform.markout_core.bk;
    un:.qpipe.transform.markout_core.unmet[.qt.qpipe.transform.markout_core.usdt_domain[];.qt.qpipe.transform.markout_core.usdt_spec[];.qt.qpipe.transform.markout_core.usdt_fill[]];
    inst:bk[t-0D00:00:01;`$"BTC-USDT";`a;`venue;99f;101f];
    / a receipt-clock rate book can never price a venue-clock execution (rate_same_clock): every row would be `no_rate
    .qunit.assertEquals[un inst,bk[t-0D00:00:01;`USDTUSD;`a;`receipt;1f;1f];enlist "market_data holds no book of a for conversion pair USDTUSD (the rate of USDT) on the venue clock";"the clock is named"];
    .qunit.assertEquals[un inst,bk[t-0D00:00:01;`USDTUSD;`a;`venue;1f;1f];();"on the execution's clock it is held"]};

/ #3570 HDB-2: a leg whose recorder lags is pending while its window is recent, then scored once its books land
.qt.qpipe.transform.markout_core.test_a_lagging_leg_holds_a_recent_window_until_its_books_land:{[tc]
    bk:.qt.qpipe.transform.markout_core.bk;
    d:.qt.qpipe.transform.markout_core.usdt_domain[]; sp:.qt.qpipe.transform.markout_core.usdt_spec[];
    t0:.z.p-0D00:30:00;
    e:update source_time:t0 from .qt.qpipe.transform.markout_core.usdt_fill[];
    rate:bk[t0+0D00:00:10;`USDTUSD;`a;`venue;1f;1f];
    / the market has moved on (the rate book is current) but BTC-USDT's recorder stopped 20 minutes before the fill
    lag:rate,bk[t0-0D00:20:00;`$"BTC-USDT";`a;`venue;99f;101f];
    u:.qpipe.transform.markout_core.unmet[d;sp;e;lag];
    .qunit.assertEquals[count u;1;"the lagging leg is one unmet requirement, not an unavailable row"];
    .qunit.assertTrue[0<count ss[first u;"BTC-USDT"];"and it names the leg"];
    / its books land: the next run is ready
    .qunit.assertEquals[.qpipe.transform.markout_core.unmet[d;sp;e;rate,bk[t0+0D00:00:10;`$"BTC-USDT";`a;`venue;99f;101f]];();"the books landed, the window is ready"];
    / the same stale leg in an old window is a legitimate unavailable row, as before
    old:update source_time:2026.09.17D10:00:00 from e;
    .qunit.assertEquals[.qpipe.transform.markout_core.unmet[d;sp;old;rate,bk[2026.09.17D09:40:00;`$"BTC-USDT";`a;`venue;99f;101f]];();"past the grace a quiet pair is not held"]};

/ #3573: a horizon the domain caps (an equity session's close) is needed only at the cap, so a recent window whose books reach the cap is ready
.qt.qpipe.transform.markout_core.test_lagging_judges_the_books_at_the_domains_cap_not_the_uncapped_horizon:{[tc]
    bk:.qt.qpipe.transform.markout_core.bk;
    d:.qt.qpipe.transform.markout_core.usdt_domain[]; sp:.qt.qpipe.transform.markout_core.usdt_spec[];
    t0:.z.p-0D00:30:00;
    e:update source_time:t0 from .qt.qpipe.transform.markout_core.usdt_fill[];
    m:bk[t0+0D00:00:10;`USDTUSD;`a;`venue;1f;1f],bk[t0;`$"BTC-USDT";`a;`venue;99f;101f];
    .qunit.assertEquals[count .qpipe.transform.markout_routes.lagging[d;sp;e;m];1;"uncapped: the book at t0 is short of the 10s horizon, the window is held"];
    capped:d,enlist[`cap]!enlist {[spec;fr] fr`t0};
    .qunit.assertEquals[.qpipe.transform.markout_routes.lagging[capped;sp;e;m];();"capped at t0: the book at t0 covers it, the window is ready"]};

.qt.qpipe.transform.markout_core.test_resolve_at_keys_each_pair_by_the_pair_not_a_joined_string:{[tc]
    d:`resolve`resolve_at`convert`keys!(
        {[spec;syms] ([] sym:syms; ok:(count syms)#1b; quote_ccy:(count syms)#`USD; legs:enlist each syms; invert:(count syms)#enlist enlist 0b)};
        {[spec;syms;venues] ([] sym:syms; venue:venues; ok:(count syms)#1b; quote_ccy:(count syms)#`USD; legs:enlist each syms; invert:(count syms)#enlist enlist 0b)};
        {[spec;qs;rep] ([] ok:(count qs)#0b; leg:(count qs)#`; invert:(count qs)#0b)};
        `symbol$());
    / (A|B; C) and (A; B|C) both joined to "A|B|C": the second was priced from the first's legs
    r:.qpipe.transform.markout_routes.resolution_rows[d;()!();([] sym:`$("A|B";"A"); venue:`$("C";"B|C"))];
    .qunit.assertEquals[r`legs;(enlist `$"A|B";enlist `A);"each pair keeps its own resolution"]};

.qt.qpipe.transform.markout_core.test_a_rate_for_the_reporting_currency_is_refused:{[tc]
    v:.qpipe.transform.markout_core.validate[.qt.qpipe.transform.markout_core.domain[];];
    .qunit.assertThrows[v;.qt.qpipe.transform.markout_core.sp[enlist[`rates]!enlist `JPY`USDT`USD!(`a`USDJPY;1f;2f)];"markout_core: rates must not hold the reporting currency USD*";"an ignored entry is refused, naming the currency"]};

/ --- routes: the reference does not move when a route or a rate goes quiet (#3144) ----------------

/ ETH-USDC priced from its own book and from ETH-USDT converted through USDT, whose rate is source a's USDT-USD book;
/ USDC is a declared 1 USD.
.qt.qpipe.transform.markout_core.routed_domain:{[]
    eu:`$"ETH-USDC"; et:`$"ETH-USDT"; uu:`$"USDT-USD";
    `resolve`convert`keys!(
        {[eu;et;spec;syms] n:count syms; ([] sym:syms; ok:n#1b; quote_ccy:n#`USDC; legs:n#enlist eu,et; invert:n#enlist 00b;
            routes:n#enlist (enlist eu;enlist et); route_invert:n#enlist (enlist 0b;enlist 0b); route_unit:n#enlist ``USDT)}[eu;et];
        {[uu;spec;qs;rep] ([] ok:qs=`USDT; leg:?[qs=`USDT;uu;`]; invert:(count qs)#0b)}[uu];
        `symbol$())}
.qt.qpipe.transform.markout_core.routed_spec:{[rates] `horizons`report_ccy`rate_timing`rates!(enlist 0D00:00:10;`USD;`execution;rates)}
.qt.qpipe.transform.markout_core.routed_rates:{[] `USDC`USDT!(1f;`a,`$"USDT-USD")}

/ Score an ETH-USDC buy of 1 at 100 against (offset; sym; bid; ask; clock) books, all from source a.
.qt.qpipe.transform.markout_core.routed:{[rates;books]
    t:.qt.qpipe.transform.markout_core.t;
    md:raze {[t;b] .qt.qpipe.transform.markout_core.bk[t+b 0;b 1;`a;b 4;b 2;b 3]}[t] each books;
    e:update sym:`$"ETH-USDC" from .qt.qpipe.transform.markout_core.fill[`USDJPY;1;1f;100f;`r1;`venue];
    .qpipe.transform.markout_core.score[.qt.qpipe.transform.markout_core.routed_domain[];.qt.qpipe.transform.markout_core.routed_spec rates;e;md]}

/ native ETH-USDC 99/101 and ETH-USDT 100/102 at USDT 1: best bid 100, best ask 101, mid 100.5 - at t-1s and at +9s
.qt.qpipe.transform.markout_core.routed_books:{[]
    ((-0D00:00:01;`$"ETH-USDC";99f;101f;`venue);(0D00:00:09;`$"ETH-USDC";99f;101f;`venue);
     (-0D00:00:01;`$"ETH-USDT";100f;102f;`venue);(0D00:00:09;`$"ETH-USDT";100f;102f;`venue);
     (-0D00:00:01;`$"USDT-USD";1f;1f;`venue);(0D00:00:09;`$"USDT-USD";1f;1f;`venue))}

.qt.qpipe.transform.markout_core.test_a_routed_reference_on_an_unchanged_market_does_not_move:{[tc]
    r:.qt.qpipe.transform.markout_core.routed[.qt.qpipe.transform.markout_core.routed_rates[];.qt.qpipe.transform.markout_core.routed_books[]];
    at:.qt.qpipe.transform.markout_core.at[r;;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[(at[`total;`ref_t0];at[`total;`ref_t1];at[`total;`move]);100.5 100.5 0.5];"100.5 at both instants: the move is the fill's own 0.5"];
    .qunit.assertEquals[r`status;`ok`ok;"priced"]};

.qt.qpipe.transform.markout_core.test_a_missing_route_unit_rate_at_the_horizon_is_unavailable_not_a_move:{[tc]
    / the USDT-USD book is quiet at +10s: ETH-USDT cannot be converted then. It once fell out, and the native route alone
    / (mid 100) priced the horizon: a fake move of -0.5 with status ok
    md:.qt.qpipe.transform.markout_core.routed_books[] except enlist (0D00:00:09;`$"USDT-USD";1f;1f;`venue);
    r:.qt.qpipe.transform.markout_core.routed[.qt.qpipe.transform.markout_core.routed_rates[];md];
    at:.qt.qpipe.transform.markout_core.at[r;;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertEquals[at[`total;`status];`unavailable;"the horizon reference is void"];
    .qunit.assertTrue[null at[`total;`ref_t1];"no ref_t1 from the native route alone"];
    .qunit.assertEquals[at[`execution;`status];`ok;"the execution, priced over both routes, is unaffected"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist at[`execution;`ref_t0];enlist 100.5];"at 100.5"]};

.qt.qpipe.transform.markout_core.test_a_route_that_goes_quiet_at_the_horizon_is_unavailable_not_a_move:{[tc]
    / ETH-USDT's last book is the one at t-1s, older than max_age at +10s: the native route alone would say 100
    md:.qt.qpipe.transform.markout_core.routed_books[] except enlist (0D00:00:09;`$"ETH-USDT";100f;102f;`venue);
    r:.qt.qpipe.transform.markout_core.routed[.qt.qpipe.transform.markout_core.routed_rates[];md];
    .qunit.assertEquals[.qt.qpipe.transform.markout_core.at[r;`total;.qt.qpipe.transform.markout_core.ten_s;`status];`unavailable;"a route that set ref_t0 has no book at the horizon"]};

.qt.qpipe.transform.markout_core.test_a_route_that_starts_quoting_after_the_execution_does_not_join_the_horizon:{[tc]
    / ETH-USDT quotes only at +9s (100.4/100.6): t0 is the native route alone, 100, and so is t1 - not 100.5
    md:(.qt.qpipe.transform.markout_core.routed_books[] except ((-0D00:00:01;`$"ETH-USDT";100f;102f;`venue);(0D00:00:09;`$"ETH-USDT";100f;102f;`venue))),
        enlist (0D00:00:09;`$"ETH-USDT";100.4;100.6;`venue);
    r:.qt.qpipe.transform.markout_core.routed[.qt.qpipe.transform.markout_core.routed_rates[];md];
    at:.qt.qpipe.transform.markout_core.at[r;;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[(at[`total;`ref_t0];at[`total;`ref_t1]);100 100f];"both instants over the native route"];
    .qunit.assertEquals[at[`total;`status];`ok;"priced"]};

.qt.qpipe.transform.markout_core.test_a_route_that_cannot_be_converted_to_the_quote_currency_voids_the_reference:{[tc]
    / no rate for USDC, the instrument's quote: ETH-USDT quotes but cannot be brought to USDC. It once dropped out, so the
    / reference (and the `no_rate row's move) depended on whether a reporting rate was declared
    r:.qt.qpipe.transform.markout_core.routed[(enlist `USDT)!enlist `a,`$"USDT-USD";.qt.qpipe.transform.markout_core.routed_books[]];
    .qunit.assertEquals[r`status;`unavailable`unavailable;"unpriced, not re-priced from the native route"];
    .qunit.assertTrue[all null r`ref_t0;"no reference from the native route alone"]};

.qt.qpipe.transform.markout_core.test_a_route_unit_rate_only_on_another_clock_is_a_clock_mismatch:{[tc]
    / ETH-USDT on the venue clock, its USDT-USD rate only on receipt, no native book: the cause is the clock, and is named
    md:((-0D00:00:01;`$"ETH-USDT";100f;102f;`venue);(0D00:00:09;`$"ETH-USDT";100f;102f;`venue);
        (-0D00:00:01;`$"USDT-USD";1f;1f;`receipt);(0D00:00:09;`$"USDT-USD";1f;1f;`receipt));
    r:.qt.qpipe.transform.markout_core.routed[.qt.qpipe.transform.markout_core.routed_rates[];md];
    .qunit.assertEquals[r`status;`clock_mismatch`clock_mismatch;"clock_mismatch, not unavailable"]};

/ #3149: a venue may number its trades per symbol (a public trade id is): the same id on two symbols is two events
.qt.qpipe.transform.markout_core.test_the_same_id_on_two_symbols_is_two_identities:{[tc]
    d:([] venue:`a`a`a; sym:`x`y`x; fill_id:("42";"42";"42"); price:1 2 3f);
    kept:.qpipe.transform.markout_core.last_delivery d;
    .qunit.assertEquals[(kept`sym;kept`price);(`y`x;2 3f);"one per (venue; sym; id): y's trade, and x's last delivery"]};

/ CORE-17 (#3477): t0 reads the book STRICTLY BEFORE the fill, so a book stamped at the fill's own nanosecond - even one
/ the fill itself caused - never sets ref_t0: the previous book does. The horizon reads at t+h as before, so a zero horizon
/ still sees the book at the fill's instant.
.qt.qpipe.transform.markout_core.test_a_book_at_the_fills_own_nanosecond_does_not_set_ref_t0:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`USDJPY;`a;`venue;149.9;149.9],
        .qt.qpipe.transform.markout_core.bk[t;`USDJPY;`a;`venue;150.2;150.2],
        .qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`USDJPY;`a;`venue;150.3;150.3];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`f1;`venue];m];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist .qt.qpipe.transform.markout_core.at[r;`total;.qt.qpipe.transform.markout_core.ten_s;`ref_t0];enlist 149.9];
        "the book a second before the fill, not the one at its instant"];
    only:.qt.qpipe.transform.markout_core.bk[t;`USDJPY;`a;`venue;150.2;150.2],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`USDJPY;`a;`venue;150.3;150.3];
    r2:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`f1;`venue];only];
    .qunit.assertTrue[all null r2`ref_t0;"a book only at the fill's instant leaves t0 with no reference"];
    .qunit.assertEquals[exec first status from r2 where kind=`execution;`unavailable;"and the execution component says so"];
    one:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[enlist[`horizons]!enlist enlist 0D];.qt.qpipe.transform.markout_core.fill[`USDJPY;1;1e6;150f;`f1;`venue];m];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist .qt.qpipe.transform.markout_core.at[one;`total;0D;`ref_t1];enlist 150.2];"a zero horizon still reads the book at the fill's instant"]};

/ --- the measures: markout_mid, markout_spread, markout_vol (#3135, #3136, #3137) ------------------------------------

/ ACME buy of 10 at 101 against a 98/102 book (mid 100, half-spread 2) a second before it and a 104/106 book (mid 105) at +10s.
/ Total move 105-101 = 4, execution move 100-101 = -1.
.qt.qpipe.transform.markout_core.test_markout_mid_is_the_total_less_the_execution_and_spread_is_in_half_spreads:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;98f;102f],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;104f;106f];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ACME;1;10f;101f;`m1;`receipt];m];
    at:.qt.qpipe.transform.markout_core.at[r;;.qt.qpipe.transform.markout_core.ten_s;];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist at[`total;`markout_mid];enlist 5f];"105 less the mid at the fill, 100: the move without the spread paid"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist at[`total;`move]-at[`total;`markout_mid];enlist at[`execution;`move]];"markout less mid-to-mid markout is the execution move: -(price-mid) = -1"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist at[`total;`markout_spread];enlist 2f];"a move of 4 over a half-spread of 2"];
    .qunit.assertEquals[(r`markout_mid)~r`markout_mid;1b;"present on every row"];
    .qunit.assertTrue[all null r`markout_vol;"no vol_lookback: the column is null"];
    .qunit.assertEquals[distinct r`measure_status;enlist `ok;"and nothing is wrong with it"]};

/ A buy at the ask against a book that does not change: the markout is exactly minus the half-spread.
.qt.qpipe.transform.markout_core.test_an_unchanged_book_gives_exactly_minus_one_half_spread:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;98f;102f];
    r:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[enlist[`horizons]!enlist enlist 0D00:00:01];.qt.qpipe.transform.markout_core.fill[`ACME;1;10f;102f;`m2;`receipt];m];
    .qunit.assertEquals[first r`markout_spread;-1f;"lost exactly the half-spread"];
    .qunit.assertEquals[first r`markout_mid;0f;"and the mid did not move"]};

.qt.qpipe.transform.markout_core.test_a_zero_or_crossed_half_spread_is_null_with_a_status_never_a_division:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    run:{[t;bid;ask]
        m:.qt.qpipe.transform.markout_core.bk[t-0D00:00:01;`ACME;`q;`receipt;bid;ask],.qt.qpipe.transform.markout_core.bk[t+0D00:00:09;`ACME;`q;`receipt;104f;106f];
        .qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ACME;1;10f;101f;`m3;`receipt];m]};
    locked:run[t;100f;100f];
    crossed:run[t;102f;98f];
    .qunit.assertTrue[all null locked`markout_spread;"a locked book has no half-spread to measure in"];
    .qunit.assertEquals[distinct locked`measure_status;enlist `no_spread;"and says why"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist first locked`markout_mid;enlist 5f];"the mid-to-mid markout is still there"];
    .qunit.assertTrue[all null crossed`markout_spread;"a crossed book too"];
    .qunit.assertEquals[distinct crossed`measure_status;enlist `no_spread;"with the same status"];
    none:.qt.qpipe.transform.markout_core.calc[.qt.qpipe.transform.markout_core.sp[()!()];.qt.qpipe.transform.markout_core.fill[`ACME;1;10f;101f;`m4;`receipt];0#.qt.qpipe.transform.markout_core.bk[t;`ACME;`q;`receipt;1f;2f]];
    .qunit.assertTrue[all null none`markout_mid;"no book at all: no measure"];
    .qunit.assertEquals[distinct none`measure_status;enlist `unavailable;"named as the markout is"]};

/ Books at the grid t-1ns-k seconds, k=0..4, mids 100 101 100 101 100, half-spread 1. The log returns of the grid are
/ a, -a, a, -a with a = log(100/101): their sum is 0 and their squares 4a^2, so sigma = |a|*sqrt(4/3) = 0.011489652393204873
/ per square root of a second. A 4s horizon with a book of mid 102 moves a buy at 100 by 2: (2/100)/(sigma*sqrt 4) = 0.8703483497824641.
.qt.qpipe.transform.markout_core.vol_books:{[]
    t:.qt.qpipe.transform.markout_core.t;
    g:{[t;k] t-0D00:00:00.000000001+k*0D00:00:01}[t] each til 5;
    mids:100 101 100 101 100f;
    raze {[g;mid] .qt.qpipe.transform.markout_core.bk[g;`ACME;`q;`receipt;mid-1;mid+1]}'[g;mids]}

.qt.qpipe.transform.markout_core.test_markout_vol_scales_by_the_sigma_of_the_grid_before_the_fill:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    sp:.qt.qpipe.transform.markout_core.sp[`horizons`vol_lookback!(enlist 0D00:00:04;0D00:00:04)];
    fill:.qt.qpipe.transform.markout_core.fill[`ACME;1;10f;100f;`v1;`receipt];
    h:.qt.qpipe.transform.markout_core.bk[t+0D00:00:04;`ACME;`q;`receipt;101f;103f];
    r:.qt.qpipe.transform.markout_core.calc[sp;fill;.qt.qpipe.transform.markout_core.vol_books[],h];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[enlist first r`markout_vol;enlist 0.8703483497824641];"(2/100)/(0.011489652393204873*2), worked by hand"];
    .qunit.assertEquals[distinct r`measure_status;enlist `ok;"a priced sigma is ok"];
    / look-ahead: books at the fill's own instant and after it, but before the horizon's, with a wild mid, change nothing
    wild:.qt.qpipe.transform.markout_core.bk[t;`ACME;`q;`receipt;999f;1001f],.qt.qpipe.transform.markout_core.bk[t+0D00:00:01;`ACME;`q;`receipt;1f;3f],.qt.qpipe.transform.markout_core.bk[t+0D00:00:02;`ACME;`q;`receipt;9f;11f];
    r2:.qt.qpipe.transform.markout_core.calc[sp;fill;.qt.qpipe.transform.markout_core.vol_books[],wild,h];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[r2`markout_vol;r`markout_vol];"no book at or after the fill is in the lookback"];
    .qunit.assertTrue[.qt.qpipe.transform.markout_core.near[r2`ref_t0;r`ref_t0];"nor in t0"]};

.qt.qpipe.transform.markout_core.test_a_thin_lookback_is_null_with_thin_vol:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    sp:.qt.qpipe.transform.markout_core.sp[`horizons`vol_lookback!(enlist 0D00:00:04;0D00:00:04)];
    fill:.qt.qpipe.transform.markout_core.fill[`ACME;1;10f;100f;`v2;`receipt];
    h:.qt.qpipe.transform.markout_core.bk[t+0D00:00:04;`ACME;`q;`receipt;101f;103f];
    thin:.qt.qpipe.transform.markout_core.calc[sp;fill;(2#.qt.qpipe.transform.markout_core.vol_books[]),h];
    .qunit.assertTrue[all null thin`markout_vol;"one return of four is no sigma"];
    .qunit.assertEquals[distinct thin`measure_status;enlist `thin_vol;"named"];
    .qunit.assertTrue[not any null thin`markout_mid;"the other measures stand"];
    flat:raze {[g] .qt.qpipe.transform.markout_core.bk[g;`ACME;`q;`receipt;99f;101f]} each .qt.qpipe.transform.markout_core.t-0D00:00:00.000000001+0D00:00:01*til 5;
    constant:.qt.qpipe.transform.markout_core.calc[sp;fill;flat,h];
    .qunit.assertEquals[distinct constant`measure_status;enlist `thin_vol;"a mid that never moved carries no volatility to scale by"]};

/ A mid that did not move can still sit an ulp away (0.5*(bid+ask) of a symmetric widening): that noise is no volatility, so
/ the sigma is null with thin_vol, not 1e11; a real move a hundred times smaller than a pip is still measured.
.qt.qpipe.transform.markout_core.test_a_mid_one_ulp_off_is_not_volatility:{[tc]
    t:.qt.qpipe.transform.markout_core.t;
    sp:.qt.qpipe.transform.markout_core.sp[`horizons`vol_lookback!(enlist 0D00:00:04;0D00:00:20)];
    fill:.qt.qpipe.transform.markout_core.fill[`ACME;1;10f;100f;`v;`receipt];
    h:.qt.qpipe.transform.markout_core.bk[t+0D00:00:04;`ACME;`q;`receipt;101f;103f];
    g:t-0D00:00:00.000000001+0D00:00:01*til 21;
    widen:raze {[g;j] .qt.qpipe.transform.markout_core.bk[g;`ACME;`q;`receipt;(109994-1+j)%1e5;(109994+1+j)%1e5]}'[g;21#0 1 0 0 1 2];
    r:.qt.qpipe.transform.markout_core.calc[sp;fill;widen,h];
    .qunit.assertEquals[distinct r`measure_status;enlist `thin_vol;"an unmoved mid is thin_vol"];
    .qunit.assertTrue[all null r`markout_vol;"and has no sigma"];
    tiny:raze {[g;m] .qt.qpipe.transform.markout_core.bk[g;`ACME;`q;`receipt;m-1e-9;m+1e-9]}'[g;100f*exp 1e-7*21#0 1 0 1 1 0 0 1 0 1 0 1 1 0 0 1 0 1 1 0];
    r2:.qt.qpipe.transform.markout_core.calc[sp;fill;tiny,h];
    .qunit.assertTrue[not any null r2`markout_vol;"a real move of 1e-7 is measured"]};

/ til of 0W / step hung the call on both engines: an infinite look-back is refused by name.
.qt.qpipe.transform.markout_core.test_vol_offsets_refuses_an_infinite_lookback:{[tc]
    .qunit.assertThrows[.qpipe.transform.markout_measures.vol_offsets;enlist[`vol_lookback]!enlist 0Wn;"markout_core: vol_lookback must be a timespan*";"0Wn"]};

.qt.qpipe.transform.markout_core.test_vol_lookback_is_read_only_when_set_and_changes_only_its_own_id:{[tc]
    d:.qt.qpipe.transform.markout_core.domain[];
    sp:.qt.qpipe.transform.markout_core.sp[()!()];
    with_vol:sp,enlist[`vol_lookback]!enlist 0D00:00:04;
    off:enlist[`horizons]!enlist enlist 0D00:00:10;
    .qunit.assertEquals[.qpipe.transform.markout_routes.probe_offsets off;(neg .qpipe.transform.markout_routes.t0_lag),0D00:00:10;"unset: the probes are the horizons and t0, nothing more"];
    .qunit.assertEquals[count .qpipe.transform.markout_routes.probe_offsets off,enlist[`vol_lookback]!enlist 0D00:00:04;7;"set: the grid's five instants join them"];
    .qunit.assertEquals[.qpipe.transform.markout_core.lookback off;.qpipe.transform.markout_routes.t0_lag;"unset: the lookback is t0's nanosecond"];
    .qunit.assertEquals[.qpipe.transform.markout_core.lookback off,enlist[`vol_lookback]!enlist 0D00:00:04;0D00:00:04.000000001;"set: the span and the nanosecond"];
    .qunit.assertTrue[not `vol_lookback in key .qpipe.transform.config_markout.content[d;sp];"unset: not in the snapshot, so existing ids stand"];
    .qunit.assertTrue[`vol_lookback in key .qpipe.transform.config_markout.content[d;with_vol];"set: recorded"];
    .qunit.assertTrue[not (.qpipe.transform.config_markout.id[d;.qpipe.transform.markout_core.validate[d;sp]])~.qpipe.transform.config_markout.id[d;.qpipe.transform.markout_core.validate[d;with_vol]];"another configuration"];
    .qunit.assertThrows[.qpipe.transform.markout_core.validate[d;];sp,enlist[`vol_lookback]!enlist 0D00:00:00.500;"*vol_lookback must be a timespan of at least two*";"shorter than two steps"];
    .qunit.assertThrows[.qpipe.transform.markout_core.validate[d;];sp,enlist[`vol_lookback]!enlist 0D00:00:02.500;"*vol_lookback must be a whole number*";"not a whole number of steps"]};
