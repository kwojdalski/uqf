// test_forwards.q - tests for src/pricing/forwards.q and src/pricing/cross.q
// (.qf.mkt, split out of it in #626). Load src/foundation/rates.q,
// src/pricing/forwards.q, tests/lib/qunit.q and tests/lib/support.q before this
// file.


/ The three two-level books the cross-book tests share.
/ .
/ These were written out in full inside every test that used them - eleven
/ copies of EURUSD and USDJPY, two of JPYCHF. One builder means the tests and
/ the documented @eg examples in src/pricing/forwards.q, which bind these
/ same books, read one definition rather than a copy that can quietly differ.
/ A test that needs DIFFERENT depth (a thin bridge leg, a deeper EURUSD)
/ still writes its own literal, deliberately - it is saying something.
.qt.qf.px.forwards.mk_books:{[]
    `eurusd`usdjpy`jpychf!(
        `bid_prices`bid_sizes`ask_prices`ask_sizes!(1.0998 1.0996;1000000 1000000;1.1000 1.1002;1000000 1000000);
        `bid_prices`bid_sizes`ask_prices`ask_sizes!(149.98 149.96;1000000 2000000;150.00 150.02;1000000 2000000);
        `bid_prices`bid_sizes`ask_prices`ask_sizes!(0.0065 0.0064;5000000 5000000;0.0066 0.0067;5000000 5000000))}

.qt.qf.px.forwards.test_fwd_simple_no_differential_is_spot:{[t]
    rs:0.01 0.03 0.07;
    .qt.support.assertApprox[.qf.px.fwd_simple[1.10;rs;rs;1];1.10+(0*rs);1e-9;"rd=rf -> forward=spot (simple)"]};

.qt.qf.px.forwards.test_fwd_cont_no_differential_is_spot:{[t]
    rs:0.01 0.03 0.07;
    .qt.support.assertApprox[.qf.px.fwd_cont[1.10;rs;rs;1];1.10+(0*rs);1e-9;"rd=rf -> forward=spot (continuous)"]};

.qt.qf.px.forwards.test_fwd_simple_known_example:{[t] .qt.support.assertApprox[.qf.px.fwd_simple[1.10;0.05;0.02;1];1.132353;1e-5;"EURUSD-style CIRP example, 1y"]};
.qt.qf.px.forwards.test_fwd_cont_known_example:{[t] .qt.support.assertApprox[.qf.px.fwd_cont[1.10;0.05;0.02;1];1.10*exp 0.03;1e-9;"continuous CIRP matches exp((rd-rf)*t) directly"]};

.qt.qf.px.forwards.test_fwd_points_known:{[t] .qt.support.assertApprox[.qf.px.fwd_points[1.10;1.132353;10000];323.53;1e-1;"forward points in pips for the CIRP example"]};
.qt.qf.px.forwards.test_fwd_points_zero_when_no_move:{[t] .qt.support.assertApprox[.qf.px.fwd_points[1.10;1.10;10000];0f;1e-9;"forward equals spot -> zero points"]};

.qt.qf.px.forwards.test_points_to_outright_round_trip:{[t]
    fwd:.qf.px.fwd_simple[1.10;0.05;0.02;1];
    points:.qf.px.fwd_points[1.10;fwd;10000];
    .qt.support.assertApprox[.qf.px.points_to_outright[1.10;points;10000];fwd;1e-8;"points -> outright round trip"]};

.qt.qf.px.forwards.test_implied_foreign_rate_round_trip:{[t]
    spot:1.2500; rd:0.045; rf:0.015; tt:0.5;
    fwd:.qf.px.fwd_simple[spot;rd;rf;tt];
    .qt.support.assertApprox[.qf.px.implied_foreign_rate[spot;fwd;rd;tt];rf;1e-8;"recovers rf from a forward built with fwd_simple"]};

.qt.qf.px.forwards.test_implied_domestic_rate_round_trip:{[t]
    spot:1.2500; rd:0.045; rf:0.015; tt:0.5;
    fwd:.qf.px.fwd_simple[spot;rd;rf;tt];
    .qt.support.assertApprox[.qf.px.implied_domestic_rate[spot;fwd;rf;tt];rd;1e-8;"recovers rd from a forward built with fwd_simple"]};

.qt.qf.px.forwards.test_implied_rate_round_trip_across_many_scenarios:{[t]
    spots:1.10 0.90 1.25 150.0;
    rds:0.05 0.02 0.045 0.001;
    rfs:0.02 0.05 0.015 0.05;
    tts:1 0.25 0.5 2;
    fwds:.qf.px.fwd_simple[spots;rds;rfs;tts];
    .qt.support.assertApprox[.qf.px.implied_foreign_rate[spots;fwds;rds;tts];rfs;1e-6;"implied rf recovered across several currency-pair scenarios"]};

.qt.qf.px.forwards.test_cross_rate_triangulation_known:{[t] .qt.support.assertApprox[.qf.px.cross_rate[1.10;150];165f;1e-9;"EURUSD * USDJPY = EURJPY"]};

.qt.qf.px.forwards.test_cross_rate_round_trip:{[t]
    ab:1.3427; bc:0.7231;
    ac:.qf.px.cross_rate[ab;bc];
    .qt.support.assertApprox[.qf.px.cross_rate[ac;.qf.px.invert_rate bc];ab;1e-9;"(A/B*B/C)*C/B = A/B round trip via invert_rate"]};

.qt.qf.px.forwards.test_invert_rate_round_trip:{[t]
    rates:0.5 1.10 150.25 0.7231;
    .qt.support.assertApprox[.qf.px.invert_rate .qf.px.invert_rate rates;rates;1e-9;"invert twice returns the original rate"]};

.qt.qf.px.forwards.test_invert_rate_known:{[t] .qt.support.assertApprox[.qf.px.invert_rate 2f;0.5;1e-9;"1/2=0.5"]};

.qt.qf.px.forwards.test_cross_rate_shared_base_known:{[t]
    / EURPLN=4.30, EURUSD=1.075 -> USDPLN=4.30/1.075=4.0 exactly
    .qt.support.assertApprox[.qf.px.cross_rate_shared_base[4.30;1.075];4f;1e-9;"EURPLN, EURUSD -> USDPLN"]};

.qt.qf.px.forwards.test_cross_rate_shared_base_matches_manual_composition:{[t]
    rate_ax:1.3427; rate_ay:0.7231;
    lhs:.qf.px.cross_rate_shared_base[rate_ax;rate_ay];
    rhs:.qf.px.cross_rate[rate_ax;.qf.px.invert_rate rate_ay];
    .qt.support.assertApprox[lhs;rhs;1e-9;"cross_rate_shared_base = cross_rate composed with invert_rate on the second leg"]};

.qt.qf.px.forwards.test_cross_rate_shared_base_identity_when_pairs_equal:{[t]
    / A/X and A/Y with X=Y (same rate on both legs) -> Y/X = 1
    .qt.support.assertApprox[.qf.px.cross_rate_shared_base[1.2500;1.2500];1f;1e-9;"identical shared-base rates cross to exactly 1"]};

.qt.qf.px.forwards.test_cross_rate_shared_base_anti_symmetric:{[t]
    / swapping which pair is "X" and which is "Y" inverts the result
    rate_ax:1.10; rate_ay:150.0;
    fwd:.qf.px.cross_rate_shared_base[rate_ax;rate_ay];
    back:.qf.px.cross_rate_shared_base[rate_ay;rate_ax];
    .qt.support.assertApprox[fwd*back;1f;1e-9;"swapping the two legs gives the inverse cross rate"]};

.qt.qf.px.forwards.test_invert_book_swaps_sides:{[t]
    book:`bid`ask!(1.1000;1.1002);
    inverted:.qf.mkt.invert_book book;
    expected:`bid`ask!(1%1.1002;1%1.1000);
    .qt.support.assertApprox[inverted`bid;expected`bid;1e-9;"inverted bid = 1/original ask"];
    .qt.support.assertApprox[inverted`ask;expected`ask;1e-9;"inverted ask = 1/original bid"]};

.qt.qf.px.forwards.test_invert_book_round_trip:{[t]
    book:`bid`ask!(1.2500;1.2503);
    back:.qf.mkt.invert_book .qf.mkt.invert_book book;
    .qt.support.assertApprox[back`bid;book`bid;1e-9;"invert twice restores bid"];
    .qt.support.assertApprox[back`ask;book`ask;1e-9;"invert twice restores ask"]};

.qt.qf.px.forwards.test_cross_book_direct_form:{[t]
    eurusd:`bid`ask!(1.1000;1.1002);
    usdjpy:`bid`ask!(150.00;150.02);
    r:.qf.mkt.cross_book[`EURUSD;eurusd;`USDJPY;usdjpy];
    .qunit.assertEquals[r`sym;`EURJPY;"A/B * B/C -> A/C symbol"];
    .qt.support.assertApprox[r`bid;1.10*150.00;1e-8;"synthetic bid = leg1.bid*leg2.bid"];
    .qt.support.assertApprox[r`ask;1.1002*150.02;1e-8;"synthetic ask = leg1.ask*leg2.ask"]};

.qt.qf.px.forwards.test_cross_book_invert_second_leg:{[t]
    eurusd:`bid`ask!(1.1000;1.1002);
    gbpusd:`bid`ask!(1.2500;1.2503);
    r:.qf.mkt.cross_book[`EURUSD;eurusd;`GBPUSD;gbpusd];
    .qunit.assertEquals[r`sym;`EURGBP;"A/B and C/B -> A/C symbol"];
    .qt.support.assertApprox[r`bid;1.1000%1.2503;1e-8;"EUR/GBP bid = EURUSD.bid / GBPUSD.ask"];
    .qt.support.assertApprox[r`ask;1.1002%1.2500;1e-8;"EUR/GBP ask = EURUSD.ask / GBPUSD.bid"]};

.qt.qf.px.forwards.test_cross_book_invert_first_leg:{[t]
    usdjpy:`bid`ask!(150.00;150.02);
    usdchf:`bid`ask!(0.9000;0.9003);
    r:.qf.mkt.cross_book[`USDJPY;usdjpy;`USDCHF;usdchf];
    .qunit.assertEquals[r`sym;`JPYCHF;"B/A and B/C -> A/C symbol"];
    .qt.support.assertApprox[r`bid;0.9000%150.02;1e-8;"JPY/CHF bid = USDCHF.bid / USDJPY.ask"];
    .qt.support.assertApprox[r`ask;0.9003%150.00;1e-8;"JPY/CHF ask = USDCHF.ask / USDJPY.bid"]};

.qt.qf.px.forwards.test_cross_book_never_crossed_from_valid_inputs:{[t]
    books:(`bid`ask!(1.1000;1.1002);`bid`ask!(150.00;150.02);`bid`ask!(1.2500;1.2503);`bid`ask!(0.9000;0.9003));
    syms:`EURUSD`USDJPY`GBPUSD`USDCHF;
    r1:.qf.mkt.cross_book[syms 0;books 0;syms 1;books 1];
    r2:.qf.mkt.cross_book[syms 0;books 0;syms 2;books 2];
    r3:.qf.mkt.cross_book[syms 1;books 1;syms 3;books 3];
    .qunit.assertFalse[.qf.mkt.book_crossed r1;"EUR/USD x USD/JPY synthetic book is not crossed"];
    .qunit.assertFalse[.qf.mkt.book_crossed r2;"EUR/USD x GBP/USD synthetic book is not crossed"];
    .qunit.assertFalse[.qf.mkt.book_crossed r3;"USD/JPY x USD/CHF synthetic book is not crossed"]};

.qt.qf.px.forwards.test_cross_book_rejects_no_shared_currency:{[t]
    wrapper:{[dummy] .qf.mkt.cross_book[`EURUSD;`bid`ask!(1.10;1.1002);`GBPCHF;`bid`ask!(1.20;1.2003)]};
    .qunit.assertThrows[wrapper;::;"*no shared currency*";"EURUSD and GBPCHF share no currency"]};

.qt.qf.px.forwards.test_ccy_orient_cross_chain:{[t]
    r:.qf.mkt.ccy_orient_cross[`EURUSD;`USDJPY];
    .qunit.assertEquals[r`cross_sym;`EURJPY;"A/B, B/C -> A/C"];
    .qunit.assertFalse[r`invert1;"leg1 not inverted"];
    .qunit.assertFalse[r`invert2;"leg2 not inverted"]};

.qt.qf.px.forwards.test_ccy_orient_cross_shared_quote:{[t]
    r:.qf.mkt.ccy_orient_cross[`EURUSD;`GBPUSD];
    .qunit.assertEquals[r`cross_sym;`EURGBP;"A/B, C/B -> A/C"];
    .qunit.assertFalse[r`invert1;"leg1 not inverted"];
    .qunit.assertTrue[r`invert2;"leg2 inverted (shared quote)"]};

.qt.qf.px.forwards.test_ccy_orient_cross_shared_base:{[t]
    r:.qf.mkt.ccy_orient_cross[`USDJPY;`USDCHF];
    .qunit.assertEquals[r`cross_sym;`JPYCHF;"B/A, B/C -> A/C"];
    .qunit.assertTrue[r`invert1;"leg1 inverted (shared base)"];
    .qunit.assertFalse[r`invert2;"leg2 not inverted"]};

.qt.qf.px.forwards.test_ccy_orient_cross_rejects_no_shared_currency:{[t]
    wrapper:{[dummy] .qf.mkt.ccy_orient_cross[`EURUSD;`GBPCHF]};
    .qunit.assertError[wrapper;::;"no shared currency is rejected"]};

.qt.qf.px.forwards.test_invert_book_depth_known:{[t]
    r:.qf.mkt.invert_book_depth[1.1000 1.1002;1000000 1000000];
    .qt.support.assertApprox[first r;0.9090909 0.9089256;1e-6;"prices invert elementwise, staying best-first"];
    .qt.support.assertApprox[last r;1100000 1100200;1e-6;"sizes rescale into the new base currency"]};

.qt.qf.px.forwards.test_invert_book_depth_round_trip:{[t]
    prices:1.2500 1.2503 1.2505;
    sizes:2000000 1500000 3000000;
    once:.qf.mkt.invert_book_depth[prices;sizes];
    twice:.qf.mkt.invert_book_depth[once 0;once 1];
    .qt.support.assertApprox[twice 0;prices;1e-6;"inverting twice restores prices"];
    .qt.support.assertApprox[twice 1;sizes;1e-3;"inverting twice restores sizes"]};

/ #2389: an empty sizes list built its rows with `each` into a (), which
/ 'type'd under want_cols#, instead of giving zero rows.
.qt.qf.px.forwards.test_cross_book_at_empty_sizes:{[t]
    q:`sym`time xasc ([] time:2#2026.01.01D11; sym:`EURUSD`USDJPY; bid_prices:(1.1 1.09;150 149f); bid_sizes:2#enlist 1e6 1e6; ask_prices:(1.1002 1.1004;150.1 150.2); ask_sizes:2#enlist 1e6 1e6);
    want:`size`sym`bid`bid_filled_size`bid_fully_filled`ask`ask_filled_size`ask_fully_filled;
    one:.qf.mkt.cross_book_at[q;`EURJPY;2026.01.01D12;enlist 1e6;`bid`ask];
    r:.qf.mkt.cross_book_at[q;`EURJPY;2026.01.01D12;`float$();`bid`ask];
    .qunit.assertEquals[count r;0;"no sizes -> no rows"];
    .qunit.assertEquals[cols r;want;"same columns as a priced size"];
    .qunit.assertEquals[meta r;meta one;"and the same types"];
    direct:.qf.mkt.cross_book_at[q;`EURUSD;2026.01.01D12;`float$();enlist `mid];
    .qunit.assertEquals[(count direct;cols direct);(0;`size`sym`mid);"a directly quoted pair too"];
    b:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.1 1.09;1e6 1e6;1.1002 1.1004;1e6 1e6);
    j:`bid_prices`bid_sizes`ask_prices`ask_sizes!(150 149f;1e6 1e6;150.1 150.2;1e6 1e6);
    two:.qf.mkt.cross_book_at_sizes[`EURUSD;b;`USDJPY;j;`float$();`bid`ask];
    .qunit.assertEquals[(count two;cols two);(0;want);"cross_book_at_sizes"];
    chain:.qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY;(b;j);`float$();`bid`ask];
    .qunit.assertEquals[(count chain;cols chain);(0;want);"cross_book_chain_at_sizes"];
    .qunit.assertThrows[.qf.mkt.cross_book_at_sizes[`EURUSD;b;`USDJPY;j;`float$()];enlist `last;
        "cross_book_at_sizes: side must be one of*";"sides are still validated"]};

/ #2558: long sizes kept `size` long, but no sizes typed it float - so the
/ two results did not join.
.qt.qf.px.forwards.test_cross_book_at_empty_sizes_keep_the_callers_size_type:{[t]
    q:`sym`time xasc ([] time:2#2026.01.01D11; sym:`EURUSD`USDJPY; bid_prices:(1.1 1.09;150 149f); bid_sizes:2#enlist 1e6 1e6; ask_prices:(1.1002 1.1004;150.1 150.2); ask_sizes:2#enlist 1e6 1e6);
    one:.qf.mkt.cross_book_at[q;`EURJPY;2026.01.01D12;1000 2000;`bid`mid];
    none:.qf.mkt.cross_book_at[q;`EURJPY;2026.01.01D12;`long$();`bid`mid];
    .qunit.assertEquals[meta none;meta one;"long sizes or none, the same types"];
    b:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.1 1.09;1e6 1e6;1.1002 1.1004;1e6 1e6);
    j:`bid_prices`bid_sizes`ask_prices`ask_sizes!(150 149f;1e6 1e6;150.1 150.2;1e6 1e6);
    .qunit.assertEquals[type (.qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY;(b;j);`long$();`bid])`size;7h;"the chain keeps long too"];
    .qunit.assertEquals[type (.qf.mkt.cross_book_at_sizes[`EURUSD;b;`USDJPY;j;();`bid])`size;9h;"an untyped () has no type to keep: float"]};

/ #2557: a non-pair sym anywhere in quotes threw for every pair, though no
/ path needs it.
.qt.qf.px.forwards.test_cross_book_at_ignores_syms_that_are_not_pairs:{[t]
    q:`sym`time xasc ([] time:3#2026.01.01D11; sym:`EURUSD`USDJPY`BTCUSDT; bid_prices:(1.1 1.09;150 149f;50000 49990f); bid_sizes:3#enlist 1e6 1e6; ask_prices:(1.1002 1.1004;150.1 150.2;50010 50020f); ask_sizes:3#enlist 1e6 1e6);
    with:.qf.mkt.cross_book_at[q;`EURJPY;2026.01.01D12;enlist 1000;`bid`ask];
    without:.qf.mkt.cross_book_at[delete from q where sym=`BTCUSDT;`EURJPY;2026.01.01D12;enlist 1000;`bid`ask];
    .qunit.assertEquals[with;without;"BTCUSDT is left out of the currency graph"]};

.qt.qf.px.forwards.test_cross_book_at_sizes_matches_cross_book_at_negligible_size:{[t]
    / a size far smaller than any level's depth should reduce to exactly
    / cross_book's top-of-book result - a self-consistency check that
    / needs no hand-computed magic numbers.
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    r:.qf.mkt.cross_book_at_sizes[`EURUSD;eurusd_book;`USDJPY;usdjpy_book;enlist 100;`bid`ask];
    tob:.qf.mkt.cross_book[`EURUSD;`bid`ask!(1.0998;1.1000);`USDJPY;`bid`ask!(149.98;150.00)];
    .qunit.assertEquals[first r`sym;tob`sym;"cross symbol matches cross_book"];
    .qt.support.assertApprox[first r`bid;tob`bid;1e-6;"negligible-size bid matches cross_book's top-of-book bid"];
    .qt.support.assertApprox[first r`ask;tob`ask;1e-6;"negligible-size ask matches cross_book's top-of-book ask"]};

.qt.qf.px.forwards.test_cross_book_at_sizes_shared_corner_matches_cross_book_at_negligible_size:{[t]
    / same consistency check, but for the shared-quote (invert) branch
    audusd_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(0.6498 0.6496;2000000 2000000;0.6500 0.6502;2000000 2000000);
    eurusd_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.0998 1.0996;2000000 2000000;1.1000 1.1002;2000000 2000000);
    r:.qf.mkt.cross_book_at_sizes[`AUDUSD;audusd_book;`EURUSD;eurusd_book;enlist 100;`bid`ask];
    tob:.qf.mkt.cross_book[`AUDUSD;`bid`ask!(0.6498;0.6500);`EURUSD;`bid`ask!(1.0998;1.1000)];
    .qunit.assertEquals[first r`sym;tob`sym;"cross symbol matches cross_book (AUDEUR)"];
    .qt.support.assertApprox[first r`bid;tob`bid;1e-6;"negligible-size bid matches cross_book's top-of-book bid"];
    .qt.support.assertApprox[first r`ask;tob`ask;1e-6;"negligible-size ask matches cross_book's top-of-book ask"]};

.qt.qf.px.forwards.test_cross_book_at_sizes_walks_multiple_levels:{[t]
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    r:.qf.mkt.cross_book_at_sizes[`EURUSD;eurusd_book;`USDJPY;usdjpy_book;enlist 1500000;`bid`ask`mid];
    .qt.support.assertApprox[first r`bid;164.9293;1e-3;"blended bid after walking depth on both legs"];
    .qt.support.assertApprox[first r`ask;165.0187;1e-3;"blended ask after walking depth on both legs"];
    .qt.support.assertApprox[first r`mid;164.974;1e-3;"mid is the average of the swept bid and ask"];
    .qunit.assertTrue[first r`bid_fully_filled;"enough depth to fully fill 1.5mm"];
    .qunit.assertTrue[first r`ask_fully_filled;"enough depth to fully fill 1.5mm"]};

.qt.qf.px.forwards.test_cross_book_at_sizes_insufficient_depth:{[t]
    / total depth per side is 2mm; asking for 3mm can't be fully filled
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    r:.qf.mkt.cross_book_at_sizes[`EURUSD;eurusd_book;`USDJPY;usdjpy_book;enlist 3000000;`bid`ask];
    .qt.support.assertApprox[first r`bid_filled_size;2000000f;1e-6;"bid caps at leg1's total depth"];
    .qt.support.assertApprox[first r`ask_filled_size;2000000f;1e-6;"ask caps at leg1's total depth"];
    .qunit.assertFalse[first r`bid_fully_filled;"not fully filled"];
    .qunit.assertFalse[first r`ask_fully_filled;"not fully filled"]};

.qt.qf.px.forwards.test_cross_book_at_sizes_mid_varies_with_asymmetric_depth:{[t]
    / an asymmetric book (thin ask, deep bid) should make mid genuinely
    / size-dependent, not coincidentally constant
    thin_ask_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.0998 1.0996 1.0994;3000000 3000000 3000000;1.1000 1.1010;200000 5000000);
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    r:.qf.mkt.cross_book_at_sizes[`EURUSD;thin_ask_book;`USDJPY;usdjpy_book;500000 3000000;enlist `mid];
    .qunit.assertTrue[(r[`mid] 0)<(r[`mid] 1);"mid increases with size once the thin ask level is exhausted"]};

.qt.qf.px.forwards.test_cross_book_at_sizes_sides_filtering:{[t]
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    r:.qf.mkt.cross_book_at_sizes[`EURUSD;eurusd_book;`USDJPY;usdjpy_book;enlist 1000000;enlist `mid];
    .qunit.assertEquals[cols r;`size`sym`mid;"requesting just mid returns only size, sym and mid columns"]};

.qt.qf.px.forwards.test_cross_book_at_sizes_rejects_invalid_side:{[t]
    / note: wrapper takes the whole (book1;book2) tuple as a single
    / argument rather than closing over local variables - nested q
    / lambdas do NOT see an enclosing function's locals, only globals.
    wrapper:{[books] .qf.mkt.cross_book_at_sizes[`EURUSD;books 0;`USDJPY;books 1;enlist 1000000;enlist `close]};
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    .qunit.assertThrows[wrapper;(eurusd_book;usdjpy_book);"*side must be one of*";"an unrecognised side symbol is rejected"]};

.qt.qf.px.forwards.test_cross_book_at_sizes_rejects_no_shared_currency:{[t]
    wrapper:{[books] .qf.mkt.cross_book_at_sizes[`EURUSD;books 0;`GBPCHF;books 1;enlist 1000000;`bid`ask]};
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    gbpchf_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.20 1.19;1000000 1000000;1.21 1.22;1000000 1000000);
    .qunit.assertThrows[wrapper;(eurusd_book;gbpchf_book);"*no shared currency*";"EURUSD and GBPCHF share no currency"]};

.qt.qf.px.forwards.test_ccy_orient_chain_two_legs_matches_ccy_orient_cross:{[t]
    chain:.qf.mkt.ccy_orient_chain[`EURUSD`USDJPY];
    pair:.qf.mkt.ccy_orient_cross[`EURUSD;`USDJPY];
    .qunit.assertEquals[chain`cross_sym;pair`cross_sym;"2-leg chain symbol matches ccy_orient_cross"];
    .qunit.assertEquals[chain`inverts;(pair`invert1;pair`invert2);"2-leg chain inverts match ccy_orient_cross"]};

.qt.qf.px.forwards.test_ccy_orient_chain_three_legs_forward:{[t]
    r:.qf.mkt.ccy_orient_chain[`EURUSD`USDJPY`JPYCHF];
    .qunit.assertEquals[r`cross_sym;`EURCHF;"A/B, B/C, C/D -> A/D"];
    .qunit.assertEquals[r`inverts;000b;"no leg needs inverting when the chain is already forward"]};

.qt.qf.px.forwards.test_ccy_orient_chain_three_legs_with_shared_quote_middle_leg:{[t]
    / EURUSD, GBPUSD share USD as quote -> leg 2 (GBPUSD) must invert to
    / bridge into GBPCHF's base currency.
    r:.qf.mkt.ccy_orient_chain[`EURUSD`GBPUSD`GBPCHF];
    .qunit.assertEquals[r`cross_sym;`EURCHF;"A/B, C/B, C/D -> A/D"];
    .qunit.assertEquals[r`inverts;010b;"only the shared-quote middle leg inverts"]};

.qt.qf.px.forwards.test_ccy_orient_chain_rejects_too_few_legs:{[t]
    wrapper:{[dummy] .qf.mkt.ccy_orient_chain enlist `EURUSD};
    .qunit.assertThrows[wrapper;::;"*need at least 2 legs*";"a single leg is rejected"]};

.qt.qf.px.forwards.test_ccy_orient_chain_rejects_break_in_first_pair:{[t]
    wrapper:{[dummy] .qf.mkt.ccy_orient_chain[`EURUSD`GBPCHF`JPYCAD]};
    .qunit.assertThrows[wrapper;::;"*no shared currency*";"a break between leg 0 and leg 1 is rejected"]};

.qt.qf.px.forwards.test_ccy_orient_chain_rejects_break_mid_chain:{[t]
    wrapper:{[dummy] .qf.mkt.ccy_orient_chain[`EURUSD`USDJPY`GBPCHF]};
    .qunit.assertThrows[wrapper;::;"*ccy_orient_chain: leg 2*";"a break at leg 2, after two valid legs, is rejected"]};

.qt.qf.px.forwards.test_cross_book_chain_at_sizes_matches_cross_book_at_sizes_for_two_legs:{[t]
    / a 2-leg call through the chain function must exactly reproduce the
    / existing 2-leg cross_book_at_sizes - the chain function should be a
    / strict generalization, not a different implementation.
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    r_chain:.qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY;(eurusd_book;usdjpy_book);enlist 1500000;`bid`ask`mid];
    r_pair:.qf.mkt.cross_book_at_sizes[`EURUSD;eurusd_book;`USDJPY;usdjpy_book;enlist 1500000;`bid`ask`mid];
    .qunit.assertEquals[first r_chain`sym;first r_pair`sym;"2-leg chain symbol matches cross_book_at_sizes"];
    .qt.support.assertApprox[first r_chain`bid;first r_pair`bid;1e-9;"2-leg chain bid matches cross_book_at_sizes"];
    .qt.support.assertApprox[first r_chain`ask;first r_pair`ask;1e-9;"2-leg chain ask matches cross_book_at_sizes"];
    .qt.support.assertApprox[first r_chain`mid;first r_pair`mid;1e-9;"2-leg chain mid matches cross_book_at_sizes"]};

.qt.qf.px.forwards.test_cross_book_chain_at_sizes_matches_cross_book_at_negligible_size_three_legs:{[t]
    / at a size far smaller than any level's depth, a 3-leg chain should
    / reduce to exactly triangulating the top-of-book rates by hand via
    / two chained cross_book calls - a self-consistency check that needs
    / no hand-computed magic numbers.
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    jpychf_book:.qt.qf.px.forwards.mk_books[][`jpychf];
    r:.qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY`JPYCHF;(eurusd_book;usdjpy_book;jpychf_book);enlist 100;`bid`ask];
    eurjpy_tob:.qf.mkt.cross_book[`EURUSD;`bid`ask!(1.0998;1.1000);`USDJPY;`bid`ask!(149.98;150.00)];
    eurchf_tob:.qf.mkt.cross_book[`EURJPY;eurjpy_tob;`JPYCHF;`bid`ask!(0.0065;0.0066)];
    .qunit.assertEquals[first r`sym;eurchf_tob`sym;"3-leg chain symbol matches hand-triangulated top-of-book"];
    .qt.support.assertApprox[first r`bid;eurchf_tob`bid;1e-6;"negligible-size 3-leg bid matches hand-triangulated top-of-book"];
    .qt.support.assertApprox[first r`ask;eurchf_tob`ask;1e-6;"negligible-size 3-leg ask matches hand-triangulated top-of-book"]};

.qt.qf.px.forwards.test_cross_book_chain_at_sizes_shortfall_on_middle_leg_marks_not_fully_filled:{[t]
    / leg 1 and leg 3 have plenty of depth; leg 2 (the bridge currency)
    / is thin. filled_size stays leg 1's full fill, but fully_filled must
    / still flag the shortfall that happened on the middle leg.
    big_eurusd_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.0998 1.0996;50000000 50000000;1.1000 1.1002;50000000 50000000);
    thin_usdjpy_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(enlist 149.98;enlist 300000;enlist 150.00;enlist 300000);
    big_jpychf_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(enlist 0.0065;enlist 50000000;enlist 0.0066;enlist 50000000);
    r:.qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY`JPYCHF;(big_eurusd_book;thin_usdjpy_book;big_jpychf_book);enlist 1000000;`bid`ask];
    .qt.support.assertApprox[first r`bid_filled_size;1000000f;1e-6;"reported filled_size stays leg 1's fill"];
    .qunit.assertFalse[first r`bid_fully_filled;"middle-leg shortfall marks the cross as not fully filled"];
    .qunit.assertFalse[first r`ask_fully_filled;"middle-leg shortfall marks the cross as not fully filled"]};

.qt.qf.px.forwards.test_cross_book_chain_at_sizes_recovers_via_deeper_levels_on_thin_bridge_leg:{[t]
    / leg 1 fills 1,000,000 EUR fully off its own top of book, converting
    / to a bridge notional of 1,000,000*1.1000=1,100,000 USD needed on
    / leg 2. USDJPY's own top-of-book ask (700,000) is NOT enough for
    / that on its own - unlike the shortfall test above, there IS a
    / second level (500,000 more, 1,200,000 total) deep enough to cover
    / the shortfall, so this must still fully fill by walking into it,
    / not fail the way a single-level-only thin book would.
    big_eurusd_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.0998 1.0996;50000000 50000000;1.1000 1.1002;50000000 50000000);
    two_level_usdjpy_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(149.98 149.96;700000 500000;150.00 150.02;700000 500000);
    / leg 3's notional is leg 2's fill converted through ~150 JPY/USD, so
    / its depth needs to be sized in the hundreds of millions, not the
    / tens of millions "big" was elsewhere in this file - easy to
    / underestimate by an order of magnitude and get a false shortfall.
    big_jpychf_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(0.0065 0.0064;500000000 500000000;0.0066 0.0067;500000000 500000000);
    r:.qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY`JPYCHF;(big_eurusd_book;two_level_usdjpy_book;big_jpychf_book);enlist 1000000;`bid`ask];
    .qt.support.assertApprox[first r`bid_filled_size;1000000f;1e-6;"leg 1's full 1mm EUR request is met"];
    .qunit.assertTrue[first r`bid_fully_filled;"bridge leg's thin top-of-book didn't block the fill - the deeper level covered the shortfall"];
    .qunit.assertTrue[first r`ask_fully_filled;"same recovery on the ask side"]};

.qt.qf.px.forwards.test_cross_book_chain_at_sizes_sides_filtering:{[t]
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    jpychf_book:.qt.qf.px.forwards.mk_books[][`jpychf];
    r:.qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY`JPYCHF;(eurusd_book;usdjpy_book;jpychf_book);enlist 1000000;enlist `mid];
    .qunit.assertEquals[cols r;`size`sym`mid;"requesting just mid returns only size, sym and mid columns"]};

.qt.qf.px.forwards.test_cross_book_chain_at_sizes_rejects_mismatched_syms_and_books:{[t]
    wrapper:{[books] .qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY`JPYCHF;books;enlist 1000000;`bid`ask]};
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    .qunit.assertError[wrapper;enlist (eurusd_book;usdjpy_book) 0;"fewer books than syms is rejected"]};

.qt.qf.px.forwards.test_cross_book_chain_at_sizes_rejects_no_shared_currency:{[t]
    wrapper:{[books] .qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY`GBPCHF;books;enlist 1000000;`bid`ask]};
    eurusd_book:.qt.qf.px.forwards.mk_books[][`eurusd];
    usdjpy_book:.qt.qf.px.forwards.mk_books[][`usdjpy];
    gbpchf_book:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.20 1.19;1000000 1000000;1.21 1.22;1000000 1000000);
    .qunit.assertThrows[wrapper;(eurusd_book;usdjpy_book;gbpchf_book);"*leg 2*";"a break at leg 2 is rejected"]};

.qt.qf.px.forwards.test_ccy_shortest_path_finds_multi_leg_chain:{[t]
    .qunit.assertEquals[.qf.mkt.ccy_shortest_path[`AUDUSD`EURUSD`EURPLN;`AUD;`PLN];`AUDUSD`EURUSD`EURPLN;"AUD->PLN needs both bridge legs"]};

.qt.qf.px.forwards.test_ccy_shortest_path_prefers_shorter_chain:{[t]
    .qunit.assertEquals[.qf.mkt.ccy_shortest_path[`AUDUSD`EURUSD`EURPLN;`USD;`PLN];`EURUSD`EURPLN;"USD->PLN only needs the 2 legs that actually touch USD and PLN, not the AUDUSD leg too"]};

.qt.qf.px.forwards.test_ccy_shortest_path_direct_single_leg:{[t]
    .qunit.assertEquals[.qf.mkt.ccy_shortest_path[`AUDUSD`EURUSD`EURPLN;`AUD;`USD];enlist `AUDUSD;"currencies already directly connected -> one-leg path"]};

.qt.qf.px.forwards.test_ccy_shortest_path_empty_when_unreachable:{[t]
    .qunit.assertEquals[.qf.mkt.ccy_shortest_path[`AUDUSD`EURUSD`EURPLN;`AUD;`JPY];`symbol$();"no chain of available pairs connects AUD and JPY"]};

.qt.qf.px.forwards.test_ccy_shortest_path_empty_for_same_currency:{[t]
    .qunit.assertEquals[.qf.mkt.ccy_shortest_path[`AUDUSD`EURUSD`EURPLN;`USD;`USD];`symbol$();"start and goal the same currency needs no legs at all"]};

/ #2388: no pairs at all built the edges with `each` over an empty list, a
/ () that 'type'd when indexed, instead of answering "no path".
.qt.qf.px.forwards.test_shortest_path_no_pairs:{[t]
    .qunit.assertEquals[.qf.mkt.ccy_shortest_path[`symbol$();`EUR;`USD];`symbol$();"no pairs -> no path"];
    .qunit.assertEquals[.qf.mkt.cross_decomp[`symbol$();`EURUSD];`symbol$();"no pairs -> no decomposition"];
    q0:([] time:`timestamp$(); sym:`symbol$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:());
    .qunit.assertThrows[{[q] .qf.mkt.cross_book_at[q;`EURUSD;2026.01.01D10;enlist 1e6;enlist `mid]};q0;
        "cross_book_at: no chain of available pairs in quotes connects EUR and USD";"empty quotes -> named refusal"];
    .qunit.assertThrows[.qf.mkt.cross_ref_price_at[q0;`EURUSD;;1e6];2026.01.01D10;
        "cross_ref_price_at: no chain of available pairs in quotes connects EUR and USD*";"and cross_ref_price_at names itself (#3266)"]};

.qt.qf.px.forwards.test_cross_decomp_three_leg_chain:{[t]
    .qunit.assertEquals[.qf.mkt.cross_decomp[`AUDUSD`EURUSD`EURPLN;`AUDPLN];`AUDUSD`EURUSD`EURPLN;"AUDPLN decomposes into the 3 legs bridging AUD->USD->EUR->PLN"]};

.qt.qf.px.forwards.test_cross_decomp_two_leg_chain:{[t]
    .qunit.assertEquals[.qf.mkt.cross_decomp[`EURUSD`USDRUB;`EURRUB];`EURUSD`USDRUB;"EURRUB decomposes into just the 2 legs bridging EUR->USD->RUB"]};

.qt.qf.px.forwards.test_cross_decomp_direct_quote_needs_one_leg:{[t]
    .qunit.assertEquals[.qf.mkt.cross_decomp[`AUDUSD`EURUSD`EURPLN;`AUDUSD];enlist `AUDUSD;"a directly-quoted pair decomposes to just itself"]};

.qt.qf.px.forwards.test_cross_decomp_accepts_flexible_input_formats:{[t]
    .qunit.assertEquals[.qf.mkt.cross_decomp[`AUDUSD`EURUSD`EURPLN;"aud/pln"];`AUDUSD`EURUSD`EURPLN;"lowercase, slash-separated input normalizes the same as `AUDPLN"]};

.qt.qf.px.forwards.test_cross_decomp_empty_when_unreachable:{[t]
    .qunit.assertEquals[.qf.mkt.cross_decomp[`AUDUSD`EURUSD`EURPLN;`AUDJPY];`symbol$();"no chain of available pairs connects AUD and JPY"]};

/ Shared 3-pair quotes table (AUDUSD, EURUSD, EURPLN, one row each, all at
/ the same synthetic timestamp) reused by the cross_book_at tests below.
/ cross_book_at requires `sym`time xasc sorted input (for its internal
/ as-of join) - sorted here once so every test below gets a valid table.
.qt.qf.px.forwards.mk_quotes_table:{[dummy]
    mk_book:{[spot]
        `bid_prices`bid_sizes`ask_prices`ask_sizes!(
            spot-0 0.0001;1000000 2000000;spot+0.0001 0.0002;1000000 2000000)};
    time:2026.01.01D00:00:00.000000000+0D 0D00:00:00.001 0D00:00:00.002;
    unsorted:([] time;sym:`AUDUSD`EURUSD`EURPLN),'(mk_book each 0.6550 1.0850 4.2500);
    `sym`time xasc unsorted};

.qt.qf.px.forwards.test_cross_book_at_chains_through_available_pairs:{[t]
    quotes:.qt.qf.px.forwards.mk_quotes_table[::];
    direct:.qf.mkt.cross_book_chain_at_sizes[`AUDUSD`EURUSD`EURPLN;.qf.mkt.leg_book_as_of[quotes;;2026.01.02D00:00:00.000000000] each `AUDUSD`EURUSD`EURPLN;enlist 500000;`bid`ask`mid];
    auto:.qf.mkt.cross_book_at[quotes;`AUDPLN;2026.01.02D00:00:00.000000000;enlist 500000;`bid`ask`mid];
    .qunit.assertEquals[first auto`sym;`AUDPLN;"cross_book_at resolves the chain and labels the result AUDPLN"];
    .qt.support.assertApprox[first auto`bid;first direct`bid;1e-9;"matches manually chaining the same legs through cross_book_chain_at_sizes"];
    .qt.support.assertApprox[first auto`ask;first direct`ask;1e-9;"ask side also matches the manually-chained equivalent"]};

.qt.qf.px.forwards.test_cross_book_at_direct_quote_needs_no_chaining:{[t]
    quotes:.qt.qf.px.forwards.mk_quotes_table[::];
    r:.qf.mkt.cross_book_at[quotes;`AUDUSD;2026.01.02D00:00:00.000000000;enlist 500000;`bid`ask`mid];
    .qunit.assertEquals[first r`sym;`AUDUSD;"AUDUSD is quoted directly, no chain needed"];
    .qt.support.assertApprox[first r`bid;0.655;1e-6;"top-of-book bid matches the quoted spot at negligible size"]};

.qt.qf.px.forwards.test_cross_book_at_inverse_of_a_direct_quote:{[t]
    quotes:.qt.qf.px.forwards.mk_quotes_table[::];
    r:.qf.mkt.cross_book_at[quotes;`USDAUD;2026.01.02D00:00:00.000000000;enlist 500000;`mid];
    / 500000 fits entirely inside level 0 on both sides (1000000 available
    / each), so the AUDUSD mid at this size is just the level-0 mid: (bid
    / 0.6550 + ask 0.6551)/2.
    audusd_mid:0.5*(.6550+.6551);
    .qt.support.assertApprox[first r`mid;1%audusd_mid;1e-6;"USDAUD, not directly quoted, is priced as the inverse of AUDUSD"]};

.qt.qf.px.forwards.test_cross_book_at_rejects_unreachable_pair:{[t]
    quotes:.qt.qf.px.forwards.mk_quotes_table[::];
    wrapper:{[q] .qf.mkt.cross_book_at[q;`AUDJPY;2026.01.02D00:00:00.000000000;enlist 500000;`mid]};
    .qunit.assertThrows[wrapper;quotes;"*no chain of available pairs in quotes connects AUD and JPY*";"no chain of available pairs connects AUD and JPY"]};

.qt.qf.px.forwards.test_cross_book_at_rejects_quote_after_as_of:{[t]
    quotes:.qt.qf.px.forwards.mk_quotes_table[::];
    wrapper:{[q] .qf.mkt.cross_book_at[q;`AUDUSD;2025.12.31D00:00:00.000000000;enlist 500000;`mid]};
    .qunit.assertError[wrapper;quotes;"no quote exists yet at or before the requested time"]};

/ #2391: "no row" was told by an empty bid ladder, so an offers-only book was
/ "no quote" while the bids-only mirror priced its live side.
.qt.qf.px.forwards.test_leg_book_as_of_bid_empty_book_is_a_quote:{[t]
    q:([] time:enlist 2026.01.01D11; sym:enlist `EURUSD; bid_prices:enlist `float$(); bid_sizes:enlist `float$(); ask_prices:enlist 1.1002 1.1004; ask_sizes:enlist 1e6 1e6);
    r:.qf.mkt.cross_book_at[q;`EURUSD;2026.01.01D12;enlist 1e6;enlist `ask];
    .qunit.assertEquals[first r`ask;1.1002;"offers-only book prices its ask side"];
    .qunit.assertEquals[.qf.mkt.leg_book_as_of[q;`EURUSD;2026.01.01D12]`ask_prices;1.1002 1.1004;"its row is returned, empty bid ladder and all"];
    .qunit.assertThrows[{[q] .qf.mkt.cross_book_at[q;`EURUSD;2026.01.01D10;enlist 1e6;enlist `ask]};q;
        "leg_book_as_of: no quote for*";"before the first row is still no quote"];
    .qunit.assertThrows[{[q] .qf.mkt.cross_book_at[q;`USDJPY;2026.01.01D12;enlist 1e6;enlist `ask]};update sym:`GBPUSD from q;
        "cross_book_at: no chain*";"a pair not in quotes is still refused"]};

.qt.qf.px.forwards.test_cross_book_at_rejects_unsorted_quotes:{[t]
    / mk_quotes_table already sorts `sym`time xasc; deliberately reverse the
    / row order here to prove cross_book_at catches this rather than
    / silently running its internal as-of join (aj) against unsorted
    / data, which wouldn't error - it would just quietly return the
    / wrong row.
    unsorted:reverse .qt.qf.px.forwards.mk_quotes_table[::];
    wrapper:{[q] .qf.mkt.cross_book_at[q;`AUDPLN;2026.01.02D00:00:00.000000000;enlist 500000;`mid]};
    .qunit.assertError[wrapper;unsorted;"quotes rows out of `sym`time xasc order is rejected"]};

/ A 5-level, single-snapshot quotes table with real depth (15mm total per
/ leg) - needed so the price has genuine room to worsen with size before
/ hitting total-depth exhaustion. mk_quotes_table's 2 levels (3mm total)
/ are too shallow for that: at 2.5650, sweeping their full depth still
/ satisfies the limit, so the search boundary there is "ran out of
/ liquidity", not "the price got too bad" - a different thing.
.qt.qf.px.forwards.mk_deep_quotes_table:{[dummy]
    mk_book:{[spot]
        levels:til 5;
        `bid_prices`bid_sizes`ask_prices`ask_sizes!(
            spot-(0.0001*levels);1000000*(1+levels);
            (spot+0.0001)+(0.0001*levels);1000000*(1+levels))};
    t0:2026.01.01D00:00:00.000000000;
    audusd_q:([] time:enlist t0;sym:enlist `AUDUSD),'(enlist mk_book 0.6550);
    eurusd_q:([] time:enlist t0;sym:enlist `EURUSD),'(enlist mk_book 1.0850);
    eurpln_q:([] time:enlist t0;sym:enlist `EURPLN),'(enlist mk_book 4.2500);
    `sym`time xasc (audusd_q,eurusd_q,eurpln_q)};

.qt.qf.px.forwards.test_cross_size_at_price_finds_boundary_size:{[t]
    quotes:.qt.qf.px.forwards.mk_deep_quotes_table[::];
    as_of:2026.01.01D00:00:00.000000000+0D00:00:01;
    max_sz:.qf.mkt.cross_size_at_price[quotes;`AUDPLN;as_of;`bid;2.5650];
    r_at_max:.qf.mkt.cross_book_at[quotes;`AUDPLN;as_of;enlist max_sz;enlist `bid];
    r_above:.qf.mkt.cross_book_at[quotes;`AUDPLN;as_of;enlist (max_sz*1.01);enlist `bid];
    .qunit.assertTrue[(first r_at_max`bid)>=2.5650;"price at the found max size still meets the limit"];
    .qunit.assertTrue[(first r_above`bid)<2.5650;"a slightly larger size breaches the limit"]};

.qt.qf.px.forwards.test_cross_size_at_price_rejects_bad_side:{[t]
    quotes:.qt.qf.px.forwards.mk_quotes_table[::];
    wrapper:{[q] .qf.mkt.cross_size_at_price[q;`AUDPLN;2026.01.02D00:00:00.000000000;`mid;2.5650]};
    .qunit.assertError[wrapper;quotes;"book_side must be `bid or `ask"];
    / As above: an integer side reached `string` and threw a bare 'type.
    .qunit.assertThrows[{[q] .qf.mkt.cross_size_at_price[q;`EURUSD;2026.01.01D0;1;1.0]};quotes;
        "cross_size_at_price: book_side must be `bid or `ask, got 1";
        "an integer side is named, not a bare 'type"]};

.qt.qf.px.forwards.test_cross_size_at_price_near_zero_when_even_negligible_size_breaches:{[t]
    / top-of-book bid is ~2.5654 - a limit of 10 can never be met, even
    / at a negligible size, so the search should converge to ~0.
    quotes:.qt.qf.px.forwards.mk_quotes_table[::];
    as_of:2026.01.02D00:00:00.000000000;
    max_sz:.qf.mkt.cross_size_at_price[quotes;`AUDPLN;as_of;`bid;10f];
    .qt.support.assertApprox[max_sz;0f;1e-6;"an unreachable price limit returns ~zero tradeable size"]};

/ Shared 3-pair, 2-timestamp (1s apart) quotes table for the markout
/ tests below: AUDUSD and EURPLN each drift up by 10 pips, EURUSD stays
/ flat - so a synthetic AUDPLN move should be attributable to AUDUSD and
/ EURPLN only, with EURUSD contributing exactly zero.
.qt.qf.px.forwards.mk_ts_quotes_table:{[dummy]
    mk_book:{[spot]
        levels:til 5;
        `bid_prices`bid_sizes`ask_prices`ask_sizes!(
            spot-(0.0001*levels);1000000*(1+levels);
            (spot+0.0001)+(0.0001*levels);1000000*(1+levels))};
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    audusd_q:([] time:(t0;t1);sym:`AUDUSD`AUDUSD),'(mk_book each 0.6550 0.6560);
    eurusd_q:([] time:(t0;t1);sym:`EURUSD`EURUSD),'(mk_book each 1.0850 1.0850);
    eurpln_q:([] time:(t0;t1);sym:`EURPLN`EURPLN),'(mk_book each 4.2500 4.2600);
    `sym`time xasc (audusd_q,eurusd_q,eurpln_q)};

.qt.qf.px.forwards.test_cross_markout_at_horizons_negative_horizon_looks_backward:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    trade_time:t0+0D00:00:00.500;
    r:.qf.exec.cross_markout_at_horizons[quotes;`AUDPLN;trade_time;1;2.5600;10000;0D00:00:00.001*-500 0 500;1];
    .qunit.assertEquals[count r;3;"one row per horizon"];
    .qunit.assertEquals[r[0]`time;t0;"a -500ms horizon from a t0+500ms trade lands exactly on t0"];
    .qt.support.assertApprox[r[0]`ref_price;r[1]`ref_price;1e-9;"the -500ms and 0ms horizons both land before t1, so see the same (t0) quote"];
    .qunit.assertTrue[(r[2]`ref_price)>(r[0]`ref_price);"the +500ms horizon (at t1) sees the higher price after AUDUSD/EURPLN drifted up"]};

.qt.qf.px.forwards.test_cross_markout_at_horizons_col_precedence_orders_ts_then_sym:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    trade_time:2026.01.01D00:00:00.000000000+0D00:00:00.500;
    r:.qf.exec.cross_markout_at_horizons[quotes;`AUDPLN;trade_time;1;2.5600;10000;enlist 0D00:00:00;1];
    .qunit.assertEquals[cols r;`time`sym`trade_time`horizon`price`ref_price`markout_pips;"markout_at_horizons' columns, time and sym leading"];
    .qunit.assertEquals[first r`sym;`AUDPLN;"sym is the (normalized) traded pair"]};

.qt.qf.px.forwards.test_cross_markout_at_horizons_refuses_horizons_that_are_not_timespans:{[t]
    / #413: these took milliseconds as longs. A long now would be read as
    / nanoseconds without complaint, so it is refused by name.
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    trade_time:2026.01.01D00:00:00.500;
    wrapper:{[q;trade_time] .qf.exec.cross_markout_at_horizons[q;`AUDPLN;trade_time;1;2.5600;10000;-500 0 500;1]}[;trade_time];
    .qunit.assertThrows[wrapper;quotes;"cross_markout_at_horizons: horizons must be a timespan or list of timespans*";"milliseconds as longs are refused"]};

.qt.qf.px.forwards.test_cross_impact_at_horizons_reports_its_baseline_as_trade_price:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    trade_time:2026.01.01D00:00:00.500;
    r:.qf.exec.cross_impact_at_horizons[quotes;`AUDPLN;`AUDUSD;trade_time;1;10000;0D00:00:00 0D00:00:00.5;1];
    baseline:.qf.mkt.cross_ref_price_at[quotes;`AUDUSD;trade_time;1];
    .qunit.assertEquals[r`price;2#baseline;"price is the impact pair's own price at trade_time"];
    .qunit.assertEquals[r`trade_time;2#trade_time;"and trade_time is the traded pair's trade"]};

.qt.qf.px.forwards.test_cross_markout_at_horizons_nulls_out_of_range_horizon_instead_of_erroring:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    trade_time:t0+0D00:00:00.500;
    r:.qf.exec.cross_markout_at_horizons[quotes;`AUDPLN;trade_time;1;2.5600;10000;enlist neg 0D00:00:10;1];
    .qunit.assertTrue[null first r`ref_price;"a horizon before any quote exists nulls out rather than throwing"];
    .qunit.assertTrue[null first r`markout_pips;"markout_pips is null alongside the null ref_price"]};

.qt.qf.px.forwards.test_cross_markout_decomp_sums_exactly_to_the_total_move:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    decomp:.qf.exec.cross_markout_decomp[quotes;`AUDPLN;t0;t1;10000;1];
    total_from_decomp:sum decomp`contribution_pips;
    mid_t0:.qf.mkt.cross_ref_price_at[quotes;`AUDPLN;t0;1];
    mid_t1:.qf.mkt.cross_ref_price_at[quotes;`AUDPLN;t1;1];
    actual_total:10000*(mid_t1-mid_t0);
    .qt.support.assertApprox[total_from_decomp;actual_total;1e-6;"per-leg contributions sum exactly to the actual total price move"]};

.qt.qf.px.forwards.test_cross_markout_decomp_flat_leg_contributes_zero:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    decomp:.qf.exec.cross_markout_decomp[quotes;`AUDPLN;t0;t1;10000;1];
    eurusd_row:first select from decomp where leg=`EURUSD;
    .qt.support.assertApprox[eurusd_row`contribution_pips;0f;1e-6;"EURUSD didn't move between t0 and t1, so it contributes exactly zero"]};

.qt.qf.px.forwards.test_cross_markout_decomp_reprices_bridge_depth:{[t]
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    quotes:([] time:t0,t1,t0,t1; sym:`EURUSD`EURUSD`USDJPY`USDJPY;
        bid_prices:(enlist 1.1;enlist 1.2;150 150f;150 150f);
        bid_sizes:(enlist 100f;enlist 100f;1 100f;1 100f);
        ask_prices:(enlist 1.1;enlist 1.2;150 151f;150 151f);
        ask_sizes:(enlist 100f;enlist 100f;1 100f;1 100f));
    r:.qf.exec.cross_markout_decomp[quotes;`EURJPY;t0;t1;100;1];
    / EURUSD's move increases the USDJPY sweep from 1.1 to 1.2 USD.
    / Cross bid/ask: 165/165.1 -> 180/180.2, so mid moves 15.05.
    .qt.support.assertApprox[r`contribution_pips;1505 0f;1e-9;"EURUSD's contribution includes its effect on the bridge sweep; the unchanged USDJPY book contributes zero"];
    before:.qf.mkt.cross_ref_price_at[quotes;`EURJPY;t0;1];
    after:.qf.mkt.cross_ref_price_at[quotes;`EURJPY;t1;1];
    .qt.support.assertApprox[sum r`contribution_pips;100*(after-before);1e-9;"attribution reconciles with the actual depth-aware cross move"]};

.qt.qf.px.forwards.test_cross_markout_decomp_attributes_spread_moves_with_flat_leg_mids:{[t]
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    quotes:([] time:t0,t1,t0,t1; sym:`EURUSD`EURUSD`USDJPY`USDJPY;
        bid_prices:enlist each 1.0 0.9 149 148f;
        bid_sizes:4#enlist enlist 1000000f;
        ask_prices:enlist each 1.2 1.3 151 152f;
        ask_sizes:4#enlist enlist 1000000f);
    r:.qf.exec.cross_markout_decomp[quotes;`EURJPY;t0;t1;100;1];
    .qunit.assertEquals[r`price_t0;r`price_t1;"both descriptive leg mids remain unchanged"];
    / Full-book midpoint: 165.1 -> 165.2 after EURUSD -> 165.4 after USDJPY.
    .qt.support.assertApprox[r`contribution_pips;10 20f;1e-9;"spread changes affect the cross mid despite unchanged standalone leg mids"];
    .qunit.assertEquals[r`leg;`EURUSD`USDJPY;"the waterfall follows the currency path"]};

.qt.qf.px.forwards.test_cross_markout_decomp_prices_inverted_single_leg_book:{[t]
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    quotes:([] time:t0,t1; sym:2#`EURUSD;
        bid_prices:enlist each 1.0 0.9;
        bid_sizes:2#enlist enlist 1000000f;
        ask_prices:enlist each 1.2 1.3;
        ask_sizes:2#enlist enlist 1000000f);
    r:.qf.exec.cross_markout_decomp[quotes;"usd/eur";t0;t1;10000;1];
    expected:10000*((110%117)-(11%12));
    .qt.support.assertApprox[first r`contribution_pips;expected;1e-9;"USDEUR uses the midpoint of inverted bid and ask, not the reciprocal EURUSD midpoint"];
    .qunit.assertEquals[r`invert;enlist 1b;"the direct quote is inverted for USDEUR"];
    direct:.qf.exec.cross_markout_decomp[quotes;`EURUSD;t0;t1;10000;1];
    .qt.support.assertApprox[first direct`contribution_pips;0f;1e-9;"the directly quoted EURUSD midpoint is unchanged"]};

.qt.qf.px.forwards.test_cross_markout_decomp_missing_endpoint_quotes_null_attribution:{[t]
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    quotes:delete from quotes where sym=`EURUSD,time=t0;
    r:.qf.exec.cross_markout_decomp[quotes;`AUDPLN;t0;t1;10000;1];
    .qunit.assertTrue[all null r`contribution_pips;"an unavailable t0 leg makes the cross attribution undefined"];
    .qunit.assertTrue[any null r`price_t0;"the missing historical leg retains a null descriptive price"];
    reverse_r:.qf.exec.cross_markout_decomp[quotes;`AUDPLN;t1;t0;10000;1];
    .qunit.assertTrue[all null reverse_r`contribution_pips;"an unavailable t1 leg also makes attribution undefined"]};

.qt.qf.px.forwards.test_cross_markout_decomp_rejects_unreachable_pair:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    wrapper:{[q;t0;t1] .qf.exec.cross_markout_decomp[q;`AUDJPY;t0;t1;10000;1]}[;t0;t1];
    .qunit.assertThrows[wrapper;quotes;"*no chain of available pairs in quotes connects AUD and JPY*";"no chain of available pairs connects AUD and JPY"]};

.qt.qf.px.forwards.test_cross_impact_at_horizons_reports_a_different_pairs_own_drift:{[t]
    / AUDPLN is the "traded" pair (never priced; it shares AUD with the impact pair); AUDUSD is
    / the impact pair and genuinely drifts up 10 pips between t0 and t1
    / in mk_ts_quotes_table - a buy (side=1) should show that drift as a
    / positive markout, matching cross_markout_at_horizons' own sign
    / convention.
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    trade_time:t0+0D00:00:00.500;
    r:.qf.exec.cross_impact_at_horizons[quotes;`AUDPLN;`AUDUSD;trade_time;1;10000;0D00:00:00.001*-500 0 500;1];
    .qunit.assertEquals[count r;3;"one row per horizon"];
    .qt.support.assertApprox[r[0]`markout_pips;0f;1e-6;"no drift yet at/before the trade's own baseline time"];
    .qt.support.assertApprox[r[2]`markout_pips;10f;1e-6;"AUDUSD's genuine 10-pip drift by t1 shows up as +10 for a buy"]};

.qt.qf.px.forwards.test_cross_impact_at_horizons_side_flips_the_sign:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    trade_time:t0+0D00:00:00.500;
    buy_r:.qf.exec.cross_impact_at_horizons[quotes;`AUDPLN;`AUDUSD;trade_time;1;10000;enlist 0D00:00:00.5;1];
    sell_r:.qf.exec.cross_impact_at_horizons[quotes;`AUDPLN;`AUDUSD;trade_time;-1;10000;enlist 0D00:00:00.5;1];
    .qt.support.assertApprox[first buy_r`markout_pips;neg first sell_r`markout_pips;1e-6;"selling reports the same drift with the opposite sign"]};

.qt.qf.px.forwards.test_cross_impact_at_horizons_rejects_same_pair:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    trade_time:t0+0D00:00:00.500;
    wrapper:{[q;trade_time] .qf.exec.cross_impact_at_horizons[q;`EURPLN;`EURPLN;trade_time;1;10000;enlist 0D00:00:00;1]}[;trade_time];
    .qunit.assertThrows[wrapper;quotes;"cross_impact_at_horizons: impact_sym must be different*";"impact_sym the same as traded_sym is rejected"]};

.qt.qf.px.forwards.test_cross_impact_at_horizons_rejects_the_inverse_pair:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    trade_time:t0+0D00:00:00.500;
    wrapper:{[q;trade_time] .qf.exec.cross_impact_at_horizons[q;`EURPLN;`PLNEUR;trade_time;1;10000;enlist 0D00:00:00;1]}[;trade_time];
    .qunit.assertThrows[wrapper;quotes;"cross_impact_at_horizons: impact_sym must be different*";"impact_sym the inverse of traded_sym is the same pair and is rejected"]};

.qt.qf.px.forwards.test_cross_impact_at_horizons_sym_column_is_impact_sym_not_traded_sym:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    trade_time:t0+0D00:00:00.500;
    r:.qf.exec.cross_impact_at_horizons[quotes;`AUDPLN;`AUDUSD;trade_time;1;10000;enlist 0D00:00:00;1];
    .qunit.assertEquals[first r`sym;`AUDUSD;"the sym column reports the impact pair, not the traded one"]};

.qt.qf.px.forwards.test_cross_book_at_rejects_quotes_missing_a_column:{[t]
    quotes:.qt.qf.px.forwards.mk_quotes_table[::];
    bad:delete ask_prices from quotes;
    wrapper:{[q] .qf.mkt.cross_book_at[q;`AUDUSD;2026.01.02D00:00:00.000000000;enlist 500000;`mid]};
    .qunit.assertThrows[wrapper;bad;"*is missing required column*";"a quotes table missing a required column is rejected immediately"]};

.qt.qf.px.forwards.test_cross_markout_at_horizons_rejects_quotes_missing_a_column_instead_of_nulling:{[t]
    / without this check, a typo'd/missing column doesn't error at all -
    / cross_ref_price_at's own protective error handling (meant for "no
    / quote exists yet") silently swallows it into a null instead, which
    / is exactly the confusing failure mode this check exists to prevent.
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    bad:delete ask_prices from quotes;
    trade_time:2026.01.01D00:00:00.000000000+0D00:00:00.500;
    wrapper:{[q;trade_time] .qf.exec.cross_markout_at_horizons[q;`AUDPLN;trade_time;1;2.5650;10000;enlist 0D00:00:00;1]}[;trade_time];
    .qunit.assertThrows[wrapper;bad;"*is missing required column*";"a quotes table missing a required column throws immediately, not a silent null"]};

.qt.qf.px.forwards.test_cross_markout_at_horizons_rejects_unsorted_quotes_instead_of_nulling:{[t]
    / without this check, unsorted quotes don't error at all - cross_book_at's
    / own sortedness guard fires deep inside cross_ref_price_at, but that
    / error gets caught by cross_ref_price_at's protective error handling
    / (meant only for "no quote exists yet") and silently turned into a
    / null, indistinguishable from the benign case. See issue #6.
    unsorted:reverse .qt.qf.px.forwards.mk_ts_quotes_table[::];
    trade_time:2026.01.01D00:00:00.000000000+0D00:00:00.500;
    wrapper:{[q;trade_time] .qf.exec.cross_markout_at_horizons[q;`AUDPLN;trade_time;1;2.5650;10000;enlist 0D00:00:00;1]}[;trade_time];
    .qunit.assertThrows[wrapper;unsorted;"cross_markout_at_horizons: quotes must be sorted*";"quotes rows out of `sym`time xasc order throws immediately, not a silent null"]};

.qt.qf.px.forwards.test_cross_markout_at_horizons_rejects_unreachable_pair_instead_of_nulling:{[t]
    / without this check, an unbridgeable sym (mistyped, or the bridge
    / currency's feed never subscribed at all) doesn't error at all -
    / cross_ref_price_at's own protective error handling (meant only for
    / "no quote exists yet") silently swallows cross_book_at's "no chain
    / of available pairs" error into a null too, across every horizon.
    / Same failure mode cross_markout_decomp already guards against
    / (test_cross_markout_decomp_rejects_unreachable_pair). See issue #25.
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    trade_time:2026.01.01D00:00:00.000000000+0D00:00:00.500;
    wrapper:{[q;trade_time] .qf.exec.cross_markout_at_horizons[q;`AUDJPY;trade_time;1;150.0;100;enlist 0D00:00:00;1]}[;trade_time];
    .qunit.assertThrows[wrapper;quotes;"cross_markout_at_horizons: no chain*";"no chain of available pairs connects AUD and JPY"]};

.qt.qf.px.forwards.test_cross_markout_at_horizons_rejects_a_non_positive_ref_size_instead_of_nulling:{[t]
    / ref_size 0 - a natural guess at "top of book" - used to reach
    / sweep_price's refusal inside cross_ref_price_at's guard and come back
    / as a table of null markouts, read as "no quotes at those times" (#1034).
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    trade_time:2026.01.01D00:00:00.000000000+0D00:00:00.500;
    wrapper:{[q;trade_time] .qf.exec.cross_markout_at_horizons[q;`AUDPLN;trade_time;1;2.5650;10000;enlist 0D00:00:00;0]}[;trade_time];
    .qunit.assertThrows[wrapper;quotes;"cross_markout_at_horizons: ref_size must be a positive number, got 0";"ref_size 0 is refused by name - the caller's (#3266) - not nulled"]};

.qt.qf.px.forwards.test_cross_ref_price_at_refuses_a_negative_or_non_numeric_ref_size:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.500000000;
    .qunit.assertThrows[{[q;t0] .qf.mkt.cross_ref_price_at[q;`AUDPLN;t0;-5]}[;t0];quotes;"cross_ref_price_at: ref_size must be a positive number, got -5";"a negative ref_size is refused"];
    .qunit.assertThrows[{[q;t0] .qf.mkt.cross_ref_price_at[q;`AUDPLN;t0;`big]}[;t0];quotes;"cross_ref_price_at: ref_size must be a positive number, got `big";"a symbol ref_size is refused"]};

.qt.qf.px.forwards.test_cross_ref_price_at_nulls_only_when_no_quote_exists_yet:{[t]
    / the one documented null: a leg with no quote at or before as_of
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    before:(min quotes`time)-0D00:00:01;
    .qunit.assertTrue[null .qf.mkt.cross_ref_price_at[quotes;`AUDPLN;before;1];"no quote yet for a leg is still a null"];
    / anything else surfaces: unsorted quotes reach cross_book_at's own refusal
    .qunit.assertThrows[{[q] .qf.mkt.cross_ref_price_at[q;`AUDPLN;2026.01.01D00:00:00.500000000;1]};reverse quotes;"cross_ref_price_at: quotes must be sorted*";"a failure other than no-quote-yet is re-raised, not nulled"]};

/ #3102 item 28: one as-of join per leg for every time is the per-time answer, null included.
.qt.qf.px.forwards.test_cross_ref_prices_at_equals_cross_ref_price_at_per_time:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:min quotes`time;
    times:(t0-0D00:00:01),t0+0D00:00:00.5*til 6;
    {[q;times;s] .qunit.assertEquals[.qf.mkt.cross_ref_prices_at[q;s;times;1];{[q;s;tm] .qf.mkt.cross_ref_price_at[q;s;tm;1]}[q;s;] each times;"same as a call per time"]}[quotes;times;] each `AUDPLN`AUDUSD;
    .qunit.assertTrue[null first .qf.mkt.cross_ref_prices_at[quotes;`AUDPLN;times;1];"a time before any quote is null"];
    .qunit.assertEquals[count .qf.mkt.cross_ref_prices_at[quotes;`AUDPLN;`timestamp$();1];0;"no times, no prices"];
    .qunit.assertThrows[{[q] .qf.mkt.cross_ref_prices_at[q;`AUDPLN;enlist 2026.01.01D00;0]};quotes;"cross_ref_prices_at: ref_size must be a positive number, got 0";"a zero ref_size is refused"];
    .qunit.assertThrows[{[q] .qf.mkt.cross_ref_prices_at[q;`AUDPLN;enlist 2026.01.01D00;1]};reverse quotes;"cross_ref_prices_at: quotes must be sorted*";"unsorted quotes are refused"]};

.qt.qf.px.forwards.test_cross_markout_decomp_rejects_quotes_missing_a_column:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    bad:delete ask_prices from quotes;
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    wrapper:{[q;t0;t1] .qf.exec.cross_markout_decomp[q;`AUDPLN;t0;t1;10000;1]}[;t0;t1];
    .qunit.assertThrows[wrapper;bad;"cross_markout_decomp: quotes is missing required column(s) ask_prices";"a quotes table missing a required column is rejected immediately"]};

.qt.qf.px.forwards.test_cross_markout_decomp_rejects_unsorted_quotes_instead_of_nulling:{[t]
    / same failure mode as cross_markout_at_horizons above, for the decomp
    / path (price_t0/price_t1/contribution_pips would otherwise silently
    / null out instead of erroring). See issue #6.
    unsorted:reverse .qt.qf.px.forwards.mk_ts_quotes_table[::];
    t0:2026.01.01D00:00:00.000000000;
    t1:t0+0D00:00:01;
    wrapper:{[q;t0;t1] .qf.exec.cross_markout_decomp[q;`AUDPLN;t0;t1;10000;1]}[;t0;t1];
    .qunit.assertThrows[wrapper;unsorted;"cross_markout_decomp: quotes must be sorted*";"quotes rows out of `sym`time xasc order throws immediately, not a silent null"]};


/ A leg that joins the running chain at its START, not its end, would need
/ the whole chain inverted - that flag was dropped, and JPYGBP priced at
/ 140.25 instead of 0.85/(1.1*150) = 0.00515. It is refused, and the same
/ legs in an order that does orient price correctly.
.qt.qf.px.forwards.test_a_leg_joining_the_chain_at_its_start_is_refused:{[t]
    .qunit.assertThrows[.qf.mkt.ccy_orient_chain;`EURUSD`USDJPY`EURGBP;
        "ccy_orient_chain: leg 2 (EURGBP) joins EURJPY at its start*";"refused, naming the leg"]};

.qt.qf.px.forwards.test_the_same_legs_reordered_price_the_cross_correctly:{[t]
    bk:{[px] `bid_prices`bid_sizes`ask_prices`ask_sizes!(enlist px;enlist 1e12;enlist px;enlist 1e12)};
    r:.qf.mkt.cross_book_chain_at_sizes[`EURGBP`EURUSD`USDJPY;(bk 0.85;bk 1.1;bk 150f);enlist 1f;enlist `mid];
    .qunit.assertEquals[first r`sym;`GBPJPY;"EURGBP first: GBP->EUR->USD->JPY"];
    .qt.support.assertApprox[first r`mid;1.1*150%0.85;1e-9;"1.1*150/0.85 - the inverse of the JPYGBP the old code got wrong"]};

.qt.qf.px.forwards.test_a_pair_crossed_with_itself_is_refused:{[t]
    .qunit.assertThrows[{.qf.mkt.ccy_orient_cross[`EURUSD;`EURUSD]};::;"ccy_orient_cross: EURUSD crossed with itself";
        "no EUREUR"]};

/ ------------------------------------------------ broken dates (#313)

.qt.qf.px.forwards.broken_curve:{[] ([] value_date:2026.10.01 2026.10.11; forward_points:10 30f)}

.qt.qf.px.forwards.test_broken_date_midway_interpolates_points_and_outright:{[t]
    r:.qf.px.forward_at_date[1.10;.qt.qf.px.forwards.broken_curve[];2026.10.06;10000;::];
    .qt.support.assertApprox[r`points;20f;1e-12;"halfway between 10 and 30"];
    .qt.support.assertApprox[r`outright;1.102;1e-12;"1.10 + 20 pips"];
    .qunit.assertEquals[r`lower_weight`upper_weight;0.5 0.5;"equal weights"];
    .qunit.assertEquals[r`lower`upper;2026.10.01 2026.10.11;"the bracketing nodes"]};

.qt.qf.px.forwards.test_broken_date_on_a_node_reproduces_it:{[t]
    c:.qf.px.mock_fwd_curve;
    r:.qf.px.forward_at_date[1.10;c;;10000;::] each c`value_date;
    .qunit.assertEquals[r[;`points];c`forward_points;"every node exactly"];
    .qunit.assertEquals[r[;`lower_weight];(count c)#1f;"weight 1 on the node"]};

.qt.qf.px.forwards.test_broken_date_points_and_outright_round_trip:{[t]
    r:.qf.px.forward_at_date[1.10;.qf.px.mock_fwd_curve;2026.11.02;10000;::];
    .qt.support.assertApprox[.qf.px.fwd_points[1.10;r`outright;10000];r`points;1e-9;"outright back to points"]};

.qt.qf.px.forwards.test_broken_date_outside_the_curve_is_refused_by_default:{[t]
    .qunit.assertThrows[.qf.px.forward_at_date[1.10;.qt.qf.px.forwards.broken_curve[];;10000;::];2026.10.20;
        "forward_at_date: 2026.10.20 is outside the curve*";"no silent extrapolation"]};

.qt.qf.px.forwards.test_broken_date_extrapolates_only_when_asked:{[t]
    f:{[policy] .qf.px.forward_at_date[1.10;.qt.qf.px.forwards.broken_curve[];2026.10.21;10000;(enlist `extrapolation)!enlist policy]};
    .qt.support.assertApprox[(f `flat)`points;30f;1e-12;"flat holds the end node"];
    .qt.support.assertApprox[(f `linear)`points;50f;1e-12;"linear extends the end slope"];
    .qunit.assertEquals[(f `flat)`extrapolated;1b;"and says it extrapolated"]};

.qt.qf.px.forwards.test_broken_date_duplicate_curve_dates_are_refused:{[t]
    .qunit.assertThrows[.qf.px.forward_at_date[1.10;;2026.10.06;10000;::];
        ([] value_date:2026.10.01 2026.10.01; forward_points:10 30f);
        "forward_at_date: curve has duplicate value dates";"refused"]};

/ ------------------------------------------------------- FX swaps (#314)

.qt.qf.px.forwards.test_swap_cashflows_both_currencies:{[t]
    r:.qf.px.swap_cashflows .qf.px.mock_swap;
    .qunit.assertEquals[r`ccy;`EUR`USD`EUR`USD;"base and quote per leg"];
    .qunit.assertEquals[r`amount;1000000 -1100000 -1000000 1110000f;"buy EUR near at 1.10, sell far at 1.11"]};

.qt.qf.px.forwards.test_swap_struck_at_market_is_worth_nothing:{[t]
    s:.qf.px.mock_swap;
    m:.qf.px.mock_swap_market;
    at_market:@[@[s;`near_rate;:;m`near_fwd];`far_rate;:;m`far_fwd];
    r:.qf.px.swap_value[at_market;m;2026.09.18;10000;::];
    .qt.support.assertApprox[r`pv;0f;1e-9;"contracted at the marks"]};

.qt.qf.px.forwards.test_swap_pv_is_the_sum_of_its_legs:{[t]
    r:.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.18;10000;::];
    .qt.support.assertApprox[r`pv;(r`near_pv)+r`far_pv;1e-9;"net = near + far"];
    .qt.support.assertApprox[r`pv;-1976.08;1e-6;"(1.1004-1.10)*1m*0.9998 - (1.1124-1.11)*1m*0.99"];
    .qt.support.assertApprox[r`market_points`contract_points;120 100f;1e-6;"swap points in pips"]};

.qt.qf.px.forwards.test_swap_reversed_negates_and_doubled_doubles:{[t]
    s:.qf.px.mock_swap;
    m:.qf.px.mock_swap_market;
    base:.qf.px.swap_value[s;m;2026.09.18;10000;::];
    rev:.qf.px.swap_value[@[s;`near_side;neg];m;2026.09.18;10000;::];
    dbl:.qf.px.swap_value[@[s;`notional;2*];m;2026.09.18;10000;::];
    .qt.support.assertApprox[rev`near_pv`far_pv`pv`near_pv01`far_pv01;neg base`near_pv`far_pv`pv`near_pv01`far_pv01;1e-9;"reversed"];
    .qt.support.assertApprox[dbl`near_pv`far_pv`pv;2*base`near_pv`far_pv`pv;1e-9;"doubled"];
    .qunit.assertEquals[(.qf.px.swap_cashflows @[s;`near_side;neg])`amount;neg (.qf.px.swap_cashflows s)`amount;"flows negate too"]};

.qt.qf.px.forwards.test_swap_settled_near_leg_is_worth_nothing:{[t]
    r:.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.10.01;10000;::];
    .qunit.assertEquals[r`settled;enlist `near;"the near leg settled on 22 Sep"];
    .qt.support.assertApprox[r`pv;r`far_pv;1e-12;"only the far leg remains"]};

.qt.qf.px.forwards.test_swap_value_refuses_an_unknown_option:{[t]
    / the typo that gave a PV01 of 99.98 instead of 499.9 with no error (#2113)
    .qunit.assertThrows[.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.18;10000;];(enlist `bump_pip)!enlist 5;
        "swap_value: unknown option(s) bump_pip - known: bump_pips";"a misspelt option is refused, not defaulted"]};

.qt.qf.px.forwards.test_swap_value_bump_pips_scales_the_pv01:{[t]
    r:.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.18;10000;(enlist `bump_pips)!enlist 5];
    .qt.support.assertApprox[r`near_pv01`far_pv01;499.9 -495f;1e-6;"five pips is five times the one-pip default"]};

.qt.qf.px.forwards.test_forward_at_date_refuses_an_unknown_option:{[t]
    .qunit.assertThrows[.qf.px.forward_at_date[1.10;.qf.px.mock_fwd_curve;2026.11.02;10000;];(enlist `extrapolate)!enlist `flat;
        "forward_at_date: unknown option(s) extrapolate - known: extrapolation";"a misspelt policy is refused"]};

/ ----------------------------------------- quote convention conversion (#315)

.qt.qf.px.forwards.test_convert_quotes_inverts_bid_and_ask:{[t]
    r:.qf.px.convert_quotes[([] sym:enlist `EURUSD; bid:enlist 2f; ask:enlist 2.5);(enlist `EURUSD)!enlist `USDEUR;::];
    .qt.support.assertApprox[first each r`bid`ask;0.4 0.5;1e-12;"1/2.5 and 1/2"];
    .qunit.assertEquals[first each r`sym`source_sym;`USDEUR`EURUSD;"target and source named"]};

.qt.qf.px.forwards.test_convert_quotes_rescales_sizes:{[t]
    q:([] sym:enlist `EURUSD; bid:enlist 2f; ask:enlist 2.5; bid_size:enlist 10f; ask_size:enlist 10f);
    r:.qf.px.convert_quotes[q;(enlist `EURUSD)!enlist `USDEUR;::];
    .qt.support.assertApprox[first r`ask_size;20f;1e-12;"10 base at 2 is 20 of the new base, now an offer at 0.5"]};

.qt.qf.px.forwards.test_convert_quotes_round_trips:{[t]
    q:([] sym:`EURUSD`USDJPY; bid:1.0998 148.21; ask:1.1002 148.24; bid_size:1000000 2000000f; ask_size:1500000 1000000f);
    there:`EURUSD`USDJPY!`USDEUR`JPYUSD;
    back:`USDEUR`JPYUSD!`EURUSD`USDJPY;
    r:.qf.px.convert_quotes[delete source_sym,inverted from .qf.px.convert_quotes[q;there;::];back;::];
    .qunit.assertEquals[r`sym;q`sym;"symbols back"];
    gap:max abs raze (r`bid`ask`bid_size`ask_size)-q`bid`ask`bid_size`ask_size;
    .qt.support.assertApprox[gap;0f;1e-6;"prices and sizes back"]};

.qt.qf.px.forwards.test_convert_quotes_points_go_through_the_outright:{[t]
    q:([] sym:enlist `EURUSD; spot:enlist 2f; fwd_points:enlist 2000f);
    pf:`EURUSD`USDEUR!10000 10000f;
    r:.qf.px.convert_quotes[q;(enlist `EURUSD)!enlist `USDEUR;pf];
    .qt.support.assertApprox[first r`fwd_points;10000*((1%2.2)-(1%2));1e-9;"target_pf*(1/F - 1/S), not -2000"]};

.qt.qf.px.forwards.test_convert_quotes_same_pair_passes_unchanged:{[t]
    q:([] sym:enlist `EURUSD; bid:enlist 1.1; ask:enlist 1.2);
    r:.qf.px.convert_quotes[q;(enlist `EURUSD)!enlist `EURUSD;::];
    .qunit.assertEquals[r`bid`ask;q`bid`ask;"untouched"];
    .qunit.assertEquals[first r`inverted;0b;"and not inverted"]};

.qt.qf.px.forwards.test_convert_quotes_inverts_spot_without_points:{[t]
    / A spot column with no fwd_points was relabelled USDEUR and left at
    / EURUSD's 1.10 (#806).
    r:.qf.px.convert_quotes[([] sym:enlist `EURUSD; spot:enlist 1.25);(enlist `EURUSD)!enlist `USDEUR;::];
    .qunit.assertEquals[r`sym;enlist `USDEUR;"the row is relabelled"];
    .qunit.assertEquals[r`spot;enlist 0.8;"and its spot inverted with it"]};

.qt.qf.px.forwards.test_convert_quotes_refuses_mid_on_an_inverted_row:{[t]
    q:([] sym:enlist `EURUSD; bid:enlist 2f; ask:enlist 2.5; mid:enlist 2.25);
    .qunit.assertThrows[.qf.px.convert_quotes[;(enlist `EURUSD)!enlist `USDEUR;::];q;
        "convert_quotes: mid has no rule for an inverted pair*";"mid would keep the source pair's price"];
    r:.qf.px.convert_quotes[q;(enlist `EURUSD)!enlist `EURUSD;::];
    .qunit.assertEquals[r`mid;enlist 2.25;"a row that does not invert keeps its mid"]};

.qt.qf.px.forwards.test_convert_quotes_refusals:{[t]
    q:([] sym:enlist `EURUSD; bid:enlist 2f; ask:enlist 2.5);
    .qunit.assertThrows[.qf.px.convert_quotes[q;;::];(enlist `EURUSD)!enlist `GBPUSD;
        "convert_quotes: GBPUSD is neither EURUSD nor its inverse";"an unrelated target"];
    .qunit.assertThrows[.qf.px.convert_quotes[q;;::];(enlist `GBPUSD)!enlist `USDGBP;
        "convert_quotes: no target convention for EURUSD";"a sym with no target"];
    .qunit.assertThrows[.qf.px.convert_quotes[;(enlist `EURUSD)!enlist `USDEUR;::];update bid_size:1f from q;
        "convert_quotes: bid_size and ask_size come together*";"half a size pair"];
    .qunit.assertThrows[.qf.px.convert_quotes[;(enlist `EURUSD)!enlist `USDEUR;::];update fwd_points:1f from q;
        "convert_quotes: fwd_points need a spot column*";"points without spot"]};

/ #2386: an inverted row whose price columns could not all convert was
/ relabelled USDEUR and kept EURUSD's prices.
.qt.qf.px.forwards.test_convert_quotes_refuses_half_price_columns:{[t]
    m:(enlist `EURUSD)!enlist `USDEUR;
    .qunit.assertThrows[.qf.px.convert_quotes[;m;::];([] sym:enlist `EURUSD; bid:enlist 1.10);
        "convert_quotes: bid and ask come together*";"bid without ask is refused on an inverted row"];
    .qunit.assertThrows[.qf.px.convert_quotes[;m;::];([] sym:enlist `EURUSD; bid:enlist 1.10; bid_size:enlist 1e6; ask_size:enlist 2e6);
        "convert_quotes: bid and ask come together*";"sizes beside a lone bid are refused"];
    .qunit.assertThrows[.qf.px.convert_quotes[;m;::];([] sym:enlist `EURUSD; bid_size:enlist 1e6; ask_size:enlist 2e6);
        "convert_quotes: bid_size and ask_size need bid and ask*";"sizes without prices are refused"];
    .qunit.assertThrows[.qf.px.convert_quotes[;m;::];([] sym:enlist `EURUSD; bid_prices:enlist 1.10 1.09; ask_prices:enlist 1.11 1.12);
        "convert_quotes: ladders come as all of bid_prices, bid_sizes, ask_prices, ask_sizes*";"price ladders without size ladders are refused"];
    r:.qf.px.convert_quotes[([] sym:enlist `EURUSD; bid:enlist 1.10);(enlist `EURUSD)!enlist `EURUSD;::];
    .qunit.assertEquals[r`bid;enlist 1.10;"a row that does not invert keeps a lone bid"]};

/ #2387: "same pair" and "inverse" compared raw syms, so EUR/USD could map
/ to neither EURUSD (itself) nor USD/EUR (its inverse).
.qt.qf.px.forwards.test_convert_quotes_noncanonical_source:{[t]
    q:([] sym:enlist `$"EUR/USD"; bid:enlist 1.10; ask:enlist 1.1002);
    r:.qf.px.convert_quotes[q;(enlist `$"EUR/USD")!enlist `EURUSD;::];
    .qunit.assertEquals[r`bid;enlist 1.10;"same pair, other spelling: unchanged"];
    .qunit.assertEquals[r`inverted;enlist 0b;"not an inversion"];
    .qunit.assertEquals[r`sym;enlist `EURUSD;"relabelled with the target's name"];
    flipped:.qf.px.convert_quotes[q;(enlist `$"EUR/USD")!enlist `$"USD/EUR";::];
    .qunit.assertEquals[flipped`inverted;enlist 1b;"a spelled inverse is an inversion"];
    .qt.support.assertApprox[first flipped`bid;1%1.1002;1e-12;"and its prices are inverted"];
    .qunit.assertThrows[.qf.px.convert_quotes[q;;::];(enlist `$"EUR/USD")!enlist `GBP;
        "convert_quotes: GBP is neither EUR/USD nor its inverse";"a target that is not a pair is still refused by name"]};

.qt.qf.px.forwards.test_inverse_pair_swaps_legs:{[t]
    .qunit.assertEquals[.qf.px.inverse_pair each `EURUSD`USDJPY;`USDEUR`JPYUSD;"legs swapped"]};

/ --- a pair quoted under a non-canonical sym (#1110) -------------------------
/ The one-leg path holds the sym as `quotes` spells it. Every function that
/ prices off it must answer the same whatever that spelling, as the chained
/ path always did: comparing the raw sym to the normalised pair inverted it.

/ A one-row, one-level book per pair, quoted under the syms given.
.qt.qf.px.forwards.sym_book:{[s;b;a] ([] time:enlist 2026.01.01D10:00:00; sym:enlist s; bid_prices:enlist enlist b;
    bid_sizes:enlist enlist 1e9; ask_prices:enlist enlist a; ask_sizes:enlist enlist 1e9)}
.qt.qf.px.forwards.spelled:{[eur;jpy] `sym`time xasc .qt.qf.px.forwards.sym_book[eur;1.0998;1.1002],.qt.qf.px.forwards.sym_book[jpy;149.98;150.02]}

.qt.qf.px.forwards.test_a_book_quoted_as_EUR_USD_is_not_inverted:{[t]
    at:2026.01.01D10:00:01;
    r:{[q;at] .qf.mkt.cross_book_at[q;`EURUSD;at;enlist 1e5;`bid`ask]}[;at] each
        (.qt.qf.px.forwards.spelled[`EURUSD;`USDJPY];.qt.qf.px.forwards.spelled[`$"EUR/USD";`$"USD/JPY"];.qt.qf.px.forwards.spelled[`eurusd;`usdjpy]);
    .qunit.assertEquals[r[;`bid`ask];3#enlist (enlist 1.0998;enlist 1.1002);"the book as quoted, however the sym is spelled"]};

.qt.qf.px.forwards.test_a_single_leg_reference_and_markout_ignore_the_spelling:{[t]
    q:.qt.qf.px.forwards.spelled[`$"EUR/USD";`$"USD/JPY"];
    at:2026.01.01D10:00:01;
    .qunit.assertEquals[.qf.mkt.cross_ref_price_at[q;`EURUSD;at;1e5];1.1;"the mid, not its inverse"];
    .qunit.assertEquals[.qf.mkt.cross_ref_price_at[q;`EURJPY;at;1e5];.qf.mkt.cross_ref_price_at[.qt.qf.px.forwards.spelled[`EURUSD;`USDJPY];`EURJPY;at;1e5];
        "and the chained cross exactly as under the canonical syms"];
    .qunit.assertEquals[(.qf.exec.cross_markout_at_horizons[q;`EURUSD;at;1;1.1;10000;0D;1e5])`markout_pips;enlist 0f;
        "a buy at the mid marks out at zero, not -1909 pips"]};

.qt.qf.px.forwards.test_a_single_leg_markout_decomposition_ignores_the_spelling:{[t]
    t0:2026.01.01D10:00:01; t1:2026.01.01D10:00:03;
    moved:{[eur;jpy] `sym`time xasc .qt.qf.px.forwards.spelled[eur;jpy],update time:2026.01.01D10:00:02, bid_prices:enlist enlist 1.1008,
        ask_prices:enlist enlist 1.1012 from .qt.qf.px.forwards.sym_book[eur;0n;0n]};
    a:.qf.exec.cross_markout_decomp[moved[`EURUSD;`USDJPY];`EURUSD;t0;t1;10000;1e5];
    b:.qf.exec.cross_markout_decomp[moved[`$"EUR/USD";`$"USD/JPY"];`EURUSD;t0;t1;10000;1e5];
    .qunit.assertEquals[delete leg from b;delete leg from a;"the same decomposition as under the canonical sym, legs named as quoted"];
    .qunit.assertEquals[(b`invert;b`contribution_pips);(enlist 0b;enlist 10f);"not inverted: the ten pips EURUSD rose"]};

/ #3088 item 9: the forward functions took a negative t silently.
.qt.qf.px.forwards.test_forward_and_implied_rate_functions_refuse_a_negative_year_fraction:{[t]
    .qunit.assertThrows[.qf.px.fwd_simple[1.10;0.05;0.02;];-1f;"fwd_simple: t must be >= 0";"fwd_simple"];
    .qunit.assertThrows[.qf.px.fwd_cont[1.10;0.05;0.02;];-1f;"fwd_cont: t must be >= 0";"fwd_cont"];
    .qunit.assertThrows[.qf.px.implied_foreign_rate[1.10;1.132353;0.05;];-1f;"implied_foreign_rate: t must be >= 0";"implied_foreign_rate"];
    .qunit.assertThrows[.qf.px.implied_domestic_rate[1.10;1.132353;0.02;];-1f;"implied_domestic_rate: t must be >= 0";"implied_domestic_rate"]};

/ ---- one year fraction per currency (#3154) ----
/ GBPUSD accrues GBP on ACT/365 and USD on ACT/360. One t for both mispriced
/ a 1y outright by 8.4 pips; fwd_simple_dcf takes each currency's own.
.qt.qf.px.forwards.test_fwd_simple_dcf_accrues_each_currency_on_its_own_day_count:{[t]
    d1:2026.09.22; d2:2027.09.22;
    td:.qf.px.dcf_act_360[d1;d2]; tf:.qf.px.dcf_act_365[d1;d2];
    fwd:.qf.px.fwd_simple_dcf[1.27;0.05;0.05;td;tf];
    .qt.support.assertApprox[fwd;1.27*(1+0.05*365%360)%1+0.05;1e-12;"S*(1+rd*td)/(1+rf*tf)"];
    .qunit.assertTrue[0.0008<fwd-.qf.px.fwd_simple[1.27;0.05;0.05;td];"8.4 pips away from the single-t forward at equal rates"];
    .qunit.assertEquals[.qf.px.fwd_simple_dcf[1.10;0.05;0.02;1;1];.qf.px.fwd_simple[1.10;0.05;0.02;1];"one t for both is fwd_simple"]};

.qt.qf.px.forwards.test_implied_rates_dcf_invert_fwd_simple_dcf:{[t]
    td:365%360; tf:1f;
    fwd:.qf.px.fwd_simple_dcf[1.27;0.05;0.04;td;tf];
    .qt.support.assertApprox[.qf.px.implied_foreign_rate_dcf[1.27;fwd;0.05;td;tf];0.04;1e-12;"recovers rf"];
    .qt.support.assertApprox[.qf.px.implied_domestic_rate_dcf[1.27;fwd;0.04;td;tf];0.05;1e-12;"recovers rd"];
    .qunit.assertTrue[1e-4<abs 0.04-.qf.px.implied_foreign_rate[1.27;fwd;0.05;td];"one t misreads the base rate"]};

.qt.qf.px.forwards.test_dcf_forms_refuse_a_negative_year_fraction:{[t]
    .qunit.assertThrows[.qf.px.fwd_simple_dcf[1.10;0.05;0.02;1;];-1f;"fwd_simple_dcf: t must be >= 0";"tf"];
    .qunit.assertThrows[.qf.px.fwd_simple_dcf[1.10;0.05;0.02;;1];-1f;"fwd_simple_dcf: t must be >= 0";"td"];
    .qunit.assertThrows[.qf.px.implied_foreign_rate_dcf[1.10;1.13;0.05;1;];-1f;"implied_foreign_rate_dcf: t must be >= 0";"implied_foreign_rate_dcf"];
    .qunit.assertThrows[.qf.px.implied_domestic_rate_dcf[1.10;1.13;0.02;;1];-1f;"implied_domestic_rate_dcf: t must be >= 0";"implied_domestic_rate_dcf"]};

/ --- #3145: a cross reference needs fresh, sane legs -------------------------

/ One-level depth quotes for the (sym;time;bid;ask) rows given, sorted `sym`time.
.qt.qf.px.forwards.mk_top_quotes:{[rows]
    `sym`time xasc flip `time`sym`bid_prices`bid_sizes`ask_prices`ask_sizes!flip {[r] (r 1;r 0;enlist r 2;enlist 1e9;enlist r 3;enlist 1e9)} each rows};

.qt.qf.px.forwards.test_cross_ref_price_at_nulls_a_leg_older_than_reference_max_age:{[t]
    t0:2026.09.17D10:00:00.000000000;
    / EURUSD a day old: USDJPY came out 157.14 off a stale leg instead of no price
    q:.qt.qf.px.forwards.mk_top_quotes ((`EURUSD;t0-1D;1.0500;1.0502);(`EURJPY;t0;165.00;165.03));
    .qunit.assertTrue[null .qf.mkt.cross_ref_price_at[q;`USDJPY;t0;1];"a stale leg prices nothing"];
    .qunit.assertTrue[all null .qf.mkt.cross_ref_prices_at[q;`USDJPY;t0+0D00:00:01*0 1;1];"nor over many times"];
    .qunit.assertTrue[null first .qf.exec.cross_markout_at_horizons[q;`USDJPY;t0;1;150f;100;enlist 0D;1]`markout_pips;"nor a cross markout"];
    .qt.support.assertApprox[.qf.mkt.cross_ref_price_within[q;`USDJPY;t0;1;0Wn];0.5*(165.00%1.0502)+165.03%1.0500;1e-9;"with no limit the old leg is read, as asked"];
    .qunit.assertEquals[.qf.mkt.cross_ref_prices_within[q;`USDJPY;enlist t0;1;0Wn];enlist .qf.mkt.cross_ref_price_within[q;`USDJPY;t0;1;0Wn];"the vector form agrees"];
    fresh:.qt.qf.px.forwards.mk_top_quotes ((`EURUSD;t0-0D00:00:05;1.1000;1.1002);(`EURJPY;t0;165.00;165.03));
    .qunit.assertFalse[null .qf.mkt.cross_ref_price_at[fresh;`USDJPY;t0;1];"a leg exactly reference_max_age old still prices"];
    .qunit.assertThrows[{[x] .qf.mkt.cross_ref_price_within[x;`USDJPY;2026.09.17D10;1;5]};q;"cross_ref_price_within: max_age must be a timespan*";"a bare number is refused"]};

.qt.qf.px.forwards.test_cross_ref_price_at_nulls_a_crossed_or_non_positive_book:{[t]
    t0:2026.09.17D10:00:00.000000000;
    crossed:.qt.qf.px.forwards.mk_top_quotes ((`EURUSD;t0;1.1010;1.1000);(`EURJPY;t0;165.00;165.03));
    .qunit.assertTrue[null .qf.mkt.cross_ref_price_at[crossed;`USDJPY;t0;1];"a crossed leg makes a crossed synthetic book: no reference"];
    zero:.qt.qf.px.forwards.mk_top_quotes ((`EURUSD;t0;0f;1.1002);(`EURJPY;t0;165.00;165.03));
    .qunit.assertTrue[null .qf.mkt.cross_ref_price_at[zero;`USDJPY;t0;1];"a zero bid on a leg is no reference"];
    direct:.qt.qf.px.forwards.mk_top_quotes enlist (`EURUSD;t0;1.1010;1.1000);
    .qunit.assertTrue[null .qf.mkt.cross_ref_price_at[direct;`EURUSD;t0;1];"nor a crossed direct book"];
    locked:.qt.qf.px.forwards.mk_top_quotes enlist (`EURUSD;t0;1.1000;1.1000);
    .qunit.assertEquals[.qf.mkt.cross_ref_price_at[locked;`EURUSD;t0;1];1.1;"a locked book is not crossed"]};

.qt.qf.px.forwards.test_cross_impact_sign_follows_the_shared_currency_not_the_quoting:{[t]
    t0:2026.09.17D10:00:00.000000000;
    t1:t0+0D00:00:01;
    / EUR strengthens against USD after a buy of EURPLN: EURUSD 1.1000 -> 1.1010
    q:.qt.qf.px.forwards.mk_top_quotes ((`EURUSD;t0;1.0999;1.1001);(`EURUSD;t1;1.1009;1.1011);(`EURPLN;t0;4.2999;4.3001));
    via:.qf.exec.cross_impact_at_horizons[q;`EURPLN;`EURUSD;t0;1;10000;enlist 0D00:00:01;1];
    inverted:.qf.exec.cross_impact_at_horizons[q;`EURPLN;`USDEUR;t0;1;10000;enlist 0D00:00:01;1];
    .qt.support.assertApprox[first via`markout_pips;10f;1e-6;"EUR up through EURUSD is +10"];
    .qunit.assertTrue[0<first inverted`markout_pips;"and positive through USDEUR too"];
    / the shared currency is impact_sym's quote: a buy of USDPLN should lift USD, so EURUSD falling would be the
    / spillover, and EURUSD rising (USD weakening) is against it
    usd:.qf.exec.cross_impact_at_horizons[q;`USDPLN;`EURUSD;t0;1;10000;enlist 0D00:00:01;1];
    .qt.support.assertApprox[first usd`markout_pips;-10f;1e-6;"USD weakening after a buy of USD is -10"];
    / the shared currency is the traded pair's quote: a buy of PLNEUR sells EUR, so EUR rising is against it
    eur:.qf.exec.cross_impact_at_horizons[q;`PLNEUR;`EURUSD;t0;1;10000;enlist 0D00:00:01;1];
    .qt.support.assertApprox[first eur`markout_pips;-10f;1e-6;"EUR rising after a sale of EUR is -10"];
    .qunit.assertThrows[{[x] .qf.exec.cross_impact_at_horizons[x;`GBPJPY;`EURUSD;2026.09.17D10;1;10000;enlist 0D00:00:01;1]};q;"cross_impact_at_horizons: impact_sym shares no currency with traded_sym*";"pairs that share no currency are refused"]};

/ #3201: a pair crossed with its own inverse built EUREUR, and so did a chain cycling back to its start.
.qt.qf.px.forwards.test_a_pair_crossed_with_its_inverse_is_refused:{[t]
    .qunit.assertThrows[.qf.mkt.ccy_orient_cross[`EURUSD;];`USDEUR;
        "ccy_orient_cross: EURUSD crossed with its inverse USDEUR - the cross would be one currency against itself";"a pair and its inverse"];
    .qunit.assertThrows[.qf.mkt.ccy_orient_chain;`EURUSD`USDJPY`JPYEUR;
        "ccy_orient_chain: leg 2: ccy_orient_cross: EURJPY crossed with its inverse JPYEUR*";"a chain back to EUR"]};

/ #3201: a null price_limit compared below every price: the whole book sold, nothing bought.
.qt.qf.px.forwards.test_cross_size_at_price_refuses_a_null_limit:{[t]
    b:.qt.qf.px.forwards.mk_books[];
    quotes:`sym`time xasc ([] time:enlist 2026.01.01D10:00; sym:enlist `EURUSD;
        bid_prices:enlist (b`eurusd)`bid_prices; bid_sizes:enlist "f"$(b`eurusd)`bid_sizes;
        ask_prices:enlist (b`eurusd)`ask_prices; ask_sizes:enlist "f"$(b`eurusd)`ask_sizes);
    {[quotes;s] .qunit.assertThrows[.qf.mkt.cross_size_at_price[quotes;`EURUSD;2026.01.01D10:01;s;];0n;
        "cross_size_at_price: price_limit must be a number, got 0n";"a null limit on the ",string s]}[quotes] each `bid`ask};

/ #3266: a null date compared below every date - forward_at_date priced it as
/ the first node, and a swap's null near leg passed as before far_date, was
/ then "settled" and dropped from the PV.
.qt.qf.px.forwards.test_null_dates_are_refused_not_read_as_earliest:{[t]
    c:([] value_date:2026.10.01 2026.10.11; forward_points:10 30f);
    .qunit.assertThrows[.qf.px.forward_at_date[1.10;c;;10000;enlist[`extrapolation]!enlist `flat];0Nd;
        "forward_at_date: value_date is null";"a null value date, whatever the policy"];
    .qunit.assertThrows[.qf.px.forward_at_date[1.10;;2026.10.06;10000;::];@[c;`value_date;:;0Nd,1_c`value_date];
        "forward_at_date: curve has a null value_date";"a null curve node"];
    s:@[.qf.px.mock_swap;`near_date;:;0Nd];
    .qunit.assertThrows[.qf.px.swap_value[;.qf.px.mock_swap_market;2026.09.18;10000;::];s;
        "swap: near_date and far_date must not be null";"a null near leg"];
    .qunit.assertThrows[.qf.px.swap_cashflows;s;"swap: near_date and far_date must not be null";"and in the cash flows"];
    .qunit.assertThrows[.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;;10000;::];0Nd;
        "swap_value: valuation_date is null";"a null valuation date"]};

/ #3266: at t=0 the forward is spot and implies no rate; the inverses returned +-0w.
.qt.qf.px.forwards.test_implied_rates_refuse_a_zero_horizon:{[t]
    .qunit.assertThrows[.qf.px.implied_foreign_rate[1.10;1.1001;0.05;];0f;"implied_foreign_rate: t must be positive*";"foreign"];
    .qunit.assertThrows[.qf.px.implied_domestic_rate[1.10;1.1001;0.02;];0f;"implied_domestic_rate: t must be positive*";"domestic"];
    .qunit.assertThrows[.qf.px.implied_foreign_rate_dcf[1.10;1.1001;0.05;0.5;];0f;"implied_foreign_rate_dcf: tf must be positive*";"foreign, per day count"];
    .qunit.assertThrows[.qf.px.implied_domestic_rate_dcf[1.10;1.1001;0.02;;0.5];0f;"implied_domestic_rate_dcf: td must be positive*";"domestic, per day count"];
    .qt.support.assertApprox[.qf.px.implied_domestic_rate[1.10;1.132353;0.02;1];0.05;1e-6;"a positive horizon still prices"]};

/ #3266: a null-time quote prevailed in KDB-X's aj and not in PeachQ's, so the
/ two priced the same quotes apart; a null time is no instant (#1251) and is dropped.
.qt.qf.px.forwards.test_a_null_time_quote_is_never_the_latest:{[t]
    q:([] time:0Np,2026.09.17D10:00:05; sym:`EURUSD`EURUSD; bid_prices:(enlist 1.1;enlist 1.2); bid_sizes:(enlist 1e6;enlist 1e6);
        ask_prices:(enlist 1.1001;enlist 1.2001); ask_sizes:(enlist 1e6;enlist 1e6));
    .qunit.assertThrows[.qf.mkt.leg_book_as_of[q;`EURUSD;];2026.09.17D10:00:01;"leg_book_as_of: no quote for EURUSD*";"before the first timed quote"];
    .qunit.assertEquals[(.qf.mkt.leg_book_as_of[q;`EURUSD;2026.09.17D10:00:06])`bid_prices;enlist 1.2;"the timed quote, once it exists"];
    .qunit.assertTrue[null .qf.mkt.cross_ref_price_within[q;`EURUSD;2026.09.17D10:00:01;1;0Wn];"nor does it set a reference price"]};

/ #3266: the shared side check named cross_book_at_sizes whichever function was called.
.qt.qf.px.forwards.test_a_bad_side_is_refused_in_the_callers_name:{[t]
    b:`bid_prices`bid_sizes`ask_prices`ask_sizes!(1.1 1.09;1e6 1e6;1.1002 1.1004;1e6 1e6);
    j:`bid_prices`bid_sizes`ask_prices`ask_sizes!(150 149f;1e6 1e6;150.1 150.2;1e6 1e6);
    .qunit.assertThrows[.qf.mkt.cross_book_chain_at_sizes[`EURUSD`USDJPY;(b;j);enlist 1e6;];enlist `last;
        "cross_book_chain_at_sizes: side must be one of*";"the chain names itself"];
    q:([] time:enlist 2026.01.01D11; sym:enlist `EURUSD; bid_prices:enlist 1.1 1.09; bid_sizes:enlist 1e6 1e6; ask_prices:enlist 1.1002 1.1004; ask_sizes:enlist 1e6 1e6);
    .qunit.assertThrows[.qf.mkt.cross_book_at[q;`EURUSD;2026.01.01D12;enlist 1e6;];enlist `last;
        "cross_book_at: side must be one of*";"cross_book_at names itself"];
    .qunit.assertThrows[.qf.mkt.cross_book_at[q;`EURUSD;2026.01.01D12;`float$();];enlist `last;
        "cross_book_at: side must be one of*";"with no sizes too"]};

/ #3401 QUANT3-6: only mid was refused on an inverted row; a last_price or a
/ vwap passed through with the source pair's price under the inverted sym.
.qt.qf.px.forwards.test_convert_quotes_refuses_any_unconverted_float_column_on_an_inverted_row:{[t]
    q:([] sym:enlist `EURUSD; bid:enlist 1.0998; ask:enlist 1.1002; last_price:enlist 1.1001; vwap:enlist 1.1);
    .qunit.assertThrows[.qf.px.convert_quotes[;(enlist `EURUSD)!enlist `USDEUR;::];q;
        "convert_quotes: no rule inverts column(s) last_price, vwap on an inverted pair*";"a price column would keep the source pair's price"];
    r:.qf.px.convert_quotes[q;(enlist `EURUSD)!enlist `EURUSD;::];
    .qunit.assertEquals[r`last_price;enlist 1.1001;"a row that does not invert keeps its columns"]};

/ #3401 QUANT3-15: the baseline was priced before the checks, so an unsorted
/ table or a bare long horizon was refused under cross_ref_price_at's name.
.qt.qf.px.forwards.test_cross_impact_at_horizons_refuses_under_its_own_name:{[t]
    quotes:.qt.qf.px.forwards.mk_ts_quotes_table[::];
    f:{[q;h] .qf.exec.cross_impact_at_horizons[q;`AUDPLN;`AUDUSD;2026.01.01D00:00:00.500;1;10000;h;1]};
    .qunit.assertThrows[f[;0D00:00:01];reverse quotes;"cross_impact_at_horizons: quotes must be sorted*";"an unsorted table"];
    .qunit.assertThrows[f[quotes;];1000;"cross_impact_at_horizons: horizons must be a timespan or list of timespans*";"a long horizon"]};

/ A timestamp date argument counts as its date (#3388 QUANT3-3): the near
/ leg settling on the valuation day still counts at 10:00 that day, and a
/ forward priced mid-curve or on the last node's day is not refused.
.qt.qf.px.forwards.test_timestamp_dates_count_as_their_date:{[t]
    by_date:.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.22;10000;::];
    by_ts:.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.22D10:00;10000;::];
    .qunit.assertEquals[by_ts`pv; by_date`pv; "a leg settling on the valuation day still counts"];
    curve:([] value_date:2026.10.01 2026.10.11; forward_points:10 30f);
    mid:.qf.px.forward_at_date[1.10;curve;2026.10.06D12:00;10000;::];
    .qunit.assertEquals[mid`outright; 1.102; "a timestamp mid-curve prices as its date"];
    last_node:.qf.px.forward_at_date[1.10;curve;2026.10.11D12:00;10000;::];
    .qunit.assertEquals[last_node`outright; 1.103; "the last node's day is inside the curve"]};

/ A synthetic cross routes through the market's hubs, never through a crypto book that happens to sort first (#3430):
/ BTCCAD sorts before USDCAD, and CADJPY was priced off bitcoin.
.qt.qf.px.forwards.test_ccy_shortest_path_prefers_a_currency_bridge_to_a_crypto_one:{[t]
    .qunit.assertEquals[.qf.mkt.cross_decomp[`BTCCAD`BTCJPY`USDCAD`USDJPY;`CADJPY];`USDCAD`USDJPY;"CADJPY bridges through USD"];
    .qunit.assertEquals[.qf.mkt.cross_decomp[`BTCGBP`BTCJPY`EURGBP`EURJPY;`GBPJPY];`EURGBP`EURJPY;"GBPJPY through EUR"];
    .qunit.assertEquals[.qf.mkt.cross_decomp[`BTCCAD`BTCJPY`USDCAD`EURUSD`EURJPY;`CADJPY];`USDCAD`EURUSD`EURJPY;"a longer chain of currencies beats a shorter one through bitcoin"];
    .qunit.assertEquals[.qf.mkt.cross_decomp[`BTCCAD`BTCJPY;`CADJPY];`BTCCAD`BTCJPY;"but a route is never lost: with nothing else it still chains"];
    .qunit.assertEquals[.qf.mkt.cross_decomp[`BTCUSD`BTCEUR;`BTCEUR];enlist `BTCEUR;"the ends are never restricted"]};

.qt.qf.px.forwards.test_ccy_shortest_path_prefers_usd_then_eur_on_a_tie:{[t]
    .qunit.assertEquals[.qf.mkt.cross_decomp[`CHFNOK`CHFSEK`EURNOK`EURSEK`USDNOK`USDSEK;`NOKSEK];`USDNOK`USDSEK;"USD first"];
    .qunit.assertEquals[.qf.mkt.cross_decomp[`CHFNOK`CHFSEK`EURNOK`EURSEK;`NOKSEK];`EURNOK`EURSEK;"then EUR"]};

/ The CADJPY reference price off USD books, by hand: the synthetic bid is USDJPY's bid over USDCAD's ask, 149.99 / 1.3601,
/ its ask 150.01 / 1.3599, and the mid of the two 110.294118784 - about 150 / 1.36 (the bitcoin chain gave 108.86).
.qt.qf.px.forwards.test_cross_ref_price_reads_the_fiat_chain_not_the_crypto_one:{[t]
    t0:2026.09.17D10:00:00;
    mk:{[s;t;b;a] ([] time:enlist t; sym:enlist s; bid_prices:enlist enlist b; bid_sizes:enlist enlist 1e9; ask_prices:enlist enlist a; ask_sizes:enlist enlist 1e9)};
    q:`sym`time xasc raze mk'[`USDCAD`USDJPY`BTCCAD`BTCJPY;t0;1.3599 149.99 129000 14000000;1.3601 150.01 131000 14300000f];
    .qt.support.assertApprox[.qf.mkt.cross_ref_price_at[q;`CADJPY;t0;1];0.5*(149.99%1.3601)+150.01%1.3599;1e-9;"the mid of 149.99 / 1.3601 and 150.01 / 1.3599"]};

.qt.qf.px.forwards.test_convert_quotes_takes_long_sizes_and_real_prices:{[t]
    flip_to:(1#`EURUSD)!1#`USDEUR;
    reference:.qf.px.convert_quotes[([] sym:1#`EURUSD; bid:1#1.1; ask:1#1.2; bid_size:1#1000000f; ask_size:1#1000000f);flip_to;::];
    longs:.qf.px.convert_quotes[([] sym:1#`EURUSD; bid:1#1.1; ask:1#1.2; bid_size:1#1000000; ask_size:1#1000000);flip_to;::];
    .qunit.assertEquals[longs;reference;"long sizes give what float sizes give"];
    mixed:.qf.px.convert_quotes[([] sym:`EURUSD`EURUSD; bid:1.1 1.1; ask:1.2 1.2; bid_size:1000000 2000000; ask_size:1000000 2000000);flip_to;::];
    .qunit.assertEquals[type mixed`bid_size;9h;"the size column is a float column"];
    reals:.qf.px.convert_quotes[([] sym:1#`EURUSD; bid:1#1.25e; ask:1#2e);flip_to;::];
    .qt.support.assertApprox[reals`bid;enlist 0.5;1e-6;"real prices invert: 1 % ask"]};

.qt.qf.px.forwards.test_swap_value_null_pip_factor_is_the_swaps_own_pair:{[t]
    / #3562: null derives .qf.px.pip_factor swap`pair; a given factor still wins
    a:.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.18;0N;::];
    b:.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.18;10000;::];
    .qunit.assertEquals[a;b;"EURUSD is 10000 pips per unit"];
    c:.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.18;1;::];
    .qt.support.assertApprox[c`market_points;(b`market_points)%10000;1e-9;"a given factor is kept, for a custom unit"];
    .qunit.assertThrows[.qf.px.swap_value[.qf.px.mock_swap;.qf.px.mock_swap_market;2026.09.18;;::];0;
        "swap_value: pip_factor must be positive and finite*";"zero is refused, not read as 0 points"]};

.qt.qf.px.forwards.test_cross_markouts_null_pip_factor_is_the_pairs_own:{[t]
    quotes:`sym`time xasc ([] time:2#2026.01.01D10:00:00.000000000+0D00:00:01*0 1; sym:2#`EURUSD;
        bid_prices:enlist each 1.1000 1.1010; bid_sizes:2#enlist enlist 1e6;
        ask_prices:enlist each 1.1002 1.1012; ask_sizes:2#enlist enlist 1e6);
    t0:2026.01.01D10:00:00.000000000;
    h:enlist 0D00:00:01;
    given:.qf.exec.cross_markout_at_horizons[quotes;`EURUSD;t0;1;1.1001;10000;h;1];
    derived:.qf.exec.cross_markout_at_horizons[quotes;`EURUSD;t0;1;1.1001;0n;h;1];
    .qt.support.assertApprox[derived`markout_pips;given`markout_pips;1e-9;"null is EURUSD's 10000"];
    .qt.support.assertApprox[(.qf.exec.cross_markout_at_horizons[quotes;`EURUSD;t0;1;1.1001;1;h;1])`markout_pips;(given`markout_pips)%10000;1e-9;"a given factor is kept"];
    .qunit.assertEquals[(.qf.exec.cross_markout_decomp[quotes;`EURUSD;t0;t0+0D00:00:01;0n;1])`contribution_pips;
        (.qf.exec.cross_markout_decomp[quotes;`EURUSD;t0;t0+0D00:00:01;10000;1])`contribution_pips;"decomp derives it too"];
    .qunit.assertEquals[(.qf.exec.cross_markout_attribution[quotes;`EURUSD;1;t0;t0+0D00:00:01;0n;1])`pips;
        (.qf.exec.cross_markout_attribution[quotes;`EURUSD;1;t0;t0+0D00:00:01;10000;1])`pips;"attribution derives it too"];
    .qunit.assertThrows[.qf.exec.cross_markout_at_horizons[quotes;`EURUSD;t0;1;1.1001;;h;1];0;
        "cross_markout_at_horizons: pip_factor must be positive and finite*";"zero is refused"]};

.qt.qf.px.forwards.test_swap_near_side_must_be_an_integer_one_or_minus_one:{[t]
    / a float near_side was a bare 'type
    s:`pair`notional`near_date`far_date`near_rate`far_rate`near_side!(`EURUSD;1e6;2026.01.01;2026.02.01;1.1;1.2;1f);
    .qunit.assertThrows[.qf.px.require_swap;s;"swap: near_side must be 1 (buy base) or -1 (sell base)";"1f is refused by name"]};

.qt.qf.px.forwards.test_convert_quotes_with_columns_named_after_its_locals:{[t]
    / a flip_of or target_of column shadowed the lookup inside qSQL
    q:([] sym:enlist `EURUSD; bid:enlist 2f; ask:enlist 2.5; flip_of:enlist 0b; target_of:enlist `zz);
    r:.qf.px.convert_quotes[q;(enlist `EURUSD)!enlist `USDEUR;::];
    .qunit.assertEquals[(r`sym;r`bid;r`ask);(enlist `USDEUR;enlist 0.4;enlist 0.5);"inverted and renamed by the lookups, not by the columns"]};

.qt.qf.px.forwards.test_swap_near_side_short_is_refused_by_name:{[t]
    s:`pair`notional`near_date`far_date`near_rate`far_rate`near_side!(`EURUSD;1e6;2026.01.01;2026.02.01;1.1;1.2;1h);
    .qunit.assertThrows[.qf.px.require_swap;s;"swap: near_side must be 1 (buy base) or -1 (sell base)";"1h is refused by name"]};

/ int ladders: sizes*prices and the cross product wrapped at 32 bits (3e7 * 16000 is 4.8e11)
.qt.qf.px.forwards.test_int_ladders_and_rates_do_not_wrap_at_32_bits:{[t]
    r:.qf.mkt.invert_book_depth[16000 16001i;30000000 50000000i];
    .qunit.assertEquals[r 1;4.8e11 8.00050e11;"sizes rescale to 4.8e11, not a wrapped int"];
    .qunit.assertEquals[.qf.px.cross_rate[16000i;160000i];2560000000j;"16000 * 160000"];
    .qunit.assertEquals[.qf.px.cross_rate[100000i;100000i];10000000000j;"1e10, past an int"]};
