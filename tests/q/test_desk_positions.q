// test_desk_positions.q - tests for src/portfolio/desk_positions.q. Load
// src/foundation/ccy.q, src/portfolio/risk.q, src/portfolio/positions.q,
// src/portfolio/desk_positions.q, tests/lib/qunit.q and tests/lib/support.q
// before this file.


/ A three-dimension book and a batch that touches two pairs on one book
/ and a third on another. Prices are round so every expected figure is
/ exact and the assertions can use = rather than a tolerance.
.qt.qf.port.desk_positions.mk_fills:{[]
    ([] sym:`EURUSD`EURUSD`EURGBP`USDJPY; book:`london`london`london`newyork;
        product:`spot`spot`spot`fwd; side:1 -1 -1 1;
        size:1000000 400000 500000 2000000f; price:1.0850 1.0860 0.8600 149.50)}

/ ---------------------------------------------------------------- SHAPES

.qt.qf.port.desk_positions.test_an_empty_book_is_keyed_on_its_dimensions:{[t]
    b:.qf.port.empty_desk_book[`sym`book`product];
    .qunit.assertEmpty[b;"a new book holds nothing"];
    .qunit.assertEquals[.qf.port.dimensions b;`sym`book`product;
        "and remembers its dimensions in its own key, so a book and the dimensions it is keyed on cannot come apart"]};

.qt.qf.port.desk_positions.test_a_book_needs_at_least_one_dimension:{[t]
    .qunit.assertThrows[.qf.port.empty_desk_book;`symbol$();"*at least one dimension*";
        "a book with no dimensions is one row and says nothing"];
    .qunit.assertThrows[.qf.port.empty_desk_book;"sym";"*as symbols*";
        "dimensions are column names"]};

.qt.qf.port.desk_positions.test_a_single_dimension_need_not_be_enlisted:{[t]
    .qunit.assertEquals[.qf.port.dimensions .qf.port.empty_desk_book[`sym];enlist `sym;
        "a bare symbol is normalised to a one-element vector, so no caller has to decide whether to enlist"]};

/ --------------------------------------------------------------- NETTING

.qt.qf.port.desk_positions.test_fills_net_within_a_dimension_combination:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    row:b[`EURUSD`london`spot];
    .qt.support.assertApprox[row`base_qty;600000f;1e-9;"buy 1mm, sell 400k, net long 600k EUR"];
    .qt.support.assertApprox[row`quote_qty;-650600f;1e-9;
        "paid 1,085,000 and received 434,400, so 650,600 USD went out"];
    .qunit.assertEquals[row`fill_count;2;"two fills went into it"]};

.qt.qf.port.desk_positions.test_the_dimensions_keep_positions_apart:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    .qunit.assertEquals[count b;3;
        "three distinct (sym, book, product) combinations, not one netted heap"];
    .qt.support.assertApprox[b[`USDJPY`newyork`fwd]`base_qty;2000000f;1e-9;
        "newyork's USDJPY is its own row, not folded into london's"]};

.qt.qf.port.desk_positions.test_a_batch_is_added_to_the_book_not_substituted_for_it:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    b:.qf.port.apply_desk_fills[b;([] sym:enlist `EURUSD; book:enlist `london; product:enlist `spot;
        side:enlist 1; size:enlist 400000f; price:enlist 1.0870)];
    .qt.support.assertApprox[b[`EURUSD`london`spot]`base_qty;1000000f;1e-9;
        "600k plus another 400k bought is 1mm, not 400k"];
    .qunit.assertEquals[b[`EURUSD`london`spot]`fill_count;3;"and three fills, not one"]};

.qt.qf.port.desk_positions.test_a_combination_the_book_has_never_seen_opens_a_row:{[t]
    / The case a plus-join would silently drop: pj keeps only keys the
    / left table already has, so a first fill in a new product would
    / vanish - and a first fill in a new product is entirely ordinary.
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    b:.qf.port.apply_desk_fills[b;([] sym:enlist `AUDUSD; book:enlist `tokyo; product:enlist `ndf;
        side:enlist 1; size:enlist 750000f; price:enlist 0.6550)];
    .qunit.assertEquals[count b;4;"the new combination is a row of its own"];
    .qt.support.assertApprox[b[`AUDUSD`tokyo`ndf]`base_qty;750000f;1e-9;"carrying its own fill"]};

.qt.qf.port.desk_positions.test_an_empty_batch_leaves_the_book_alone:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    .qunit.assertEquals[.qf.port.apply_desk_fills[b;0#.qt.qf.port.desk_positions.mk_fills[]];b;
        "a window with no fills is not a reason to change anything"]};

.qt.qf.port.desk_positions.test_netting_does_not_depend_on_batch_order:{[t]
    / Sums commute, which is exactly why this module nets a batch before
    / touching the book. .qf.port cannot do this - average cost is
    / path-dependent - and the difference is worth asserting rather than
    / assuming.
    f:.qt.qf.port.desk_positions.mk_fills[];
    .qunit.assertEquals[
        .qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];f];
        .qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];reverse f];
        "the same fills in the other order net to the same book"]};

.qt.qf.port.desk_positions.test_one_batch_equals_two_halves:{[t]
    f:.qt.qf.port.desk_positions.mk_fills[];
    whole:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];f];
    halves:.qf.port.apply_desk_fills[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];2#f];2_f];
    .qunit.assertEquals[whole;halves;
        "how the stream happened to be cut into batches cannot change the book"]};

.qt.qf.port.desk_positions.test_base_qty_agrees_with_the_position_book:{[t]
    / On one dimension this is .qf.port's question, and the two must agree
    / about the quantity even though only .qf.port knows the average cost.
    trades:([] time:2026.01.01D09:00:00 2026.01.01D09:00:01; sym:2#`EURUSD;
        side:1 -1; size:1000000 400000f; price:1.0850 1.0860);
    netted:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];trades];
    tracked:.qf.port.apply_fills[.qf.port.empty_book[];trades];
    .qt.support.assertApprox[netted[`EURUSD]`base_qty;(tracked`EURUSD)`qty;1e-9;
        "the netted base quantity is the position book's qty"]};

.qt.qf.port.desk_positions.test_a_missing_column_is_named:{[t]
    .qunit.assertThrows[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book];];
        ([] sym:enlist `EURUSD; side:enlist 1; size:enlist 1f; price:enlist 1f);
        "*missing required column(s) book*"; "the dimensions have to arrive with the fill"];
    .qunit.assertThrows[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];];
        ([] sym:enlist `EURUSD; side:enlist 1);
        "*missing required column(s)*"; "and so do size and price"];
    .qunit.assertThrows[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];];
        enlist[`sym]!enlist `EURUSD;
        "*must be a table*"; "one fill is a one-row table, not a dict"]};

/ ------------------------------------------------------------ BREAK EVEN

.qt.qf.port.desk_positions.test_break_even_is_the_price_paid_when_nothing_has_been_sold:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];
        ([] sym:enlist `EURUSD; side:enlist 1; size:enlist 1000000f; price:enlist 1.0850)];
    .qt.support.assertApprox[(.qf.port.break_even[b])[`EURUSD]`break_even;1.0850;1e-9;
        "a book that has only bought breaks even at what it paid"]};

.qt.qf.port.desk_positions.test_break_even_moves_with_a_profitable_round_trip:{[t]
    / Bought 1mm at 1.0850 and sold 400k at 1.0860: the 400 taken means
    / the 600k still open costs less than 1.0850 to break even on.
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];
        ([] sym:2#`EURUSD; side:1 -1; size:1000000 400000f; price:1.0850 1.0860)];
    be:(.qf.port.break_even[b])[`EURUSD]`break_even;
    .qt.support.assertApprox[be;650600%600000;1e-12;"650,600 USD out over 600k EUR held"];
    .qunit.assertTrue[be<1.0850;
        "and it is below the purchase price, because the round trip banked quote currency"]};

.qt.qf.port.desk_positions.test_a_flat_position_has_no_break_even_rate:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];
        ([] sym:2#`EURUSD; side:1 -1; size:2#1000000f; price:1.0850 1.0860)];
    .qunit.assertTrue[null (.qf.port.break_even[b])[`EURUSD]`break_even;
        "nothing is held, so there is no rate to break even at - a null, not a zero that reads as a price"]};

.qt.qf.port.desk_positions.test_a_position_flat_but_for_float_residue_has_no_break_even_rate:{[t]
    / 0.1 + 0.2 - 0.3 nets to 5.6e-17, not 0 - and was divided into the
    / quote cash, publishing -7.2e17 for a closed position (#811).
    / apply_desk_fills now snaps that residue to 0f (#3266), so break_even's
    / own tolerance is tested on a book that still carries it.
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];
        ([] sym:3#`BTCUSD; side:1 1 -1; size:0.1 0.2 0.3; price:60000 60100 60200f)];
    .qunit.assertEquals[(b`BTCUSD)`base_qty;0f;"the netting leaves no residue"];
    residue:`sym xkey ([] sym:enlist `BTCUSD; base_qty:enlist (0.1+0.2)-0.3; quote_qty:enlist -10f; fill_count:enlist 3);
    .qunit.assertTrue[0f<>(residue`BTCUSD)`base_qty;"the residue this test is about is really there"];
    .qunit.assertTrue[null (.qf.port.break_even[residue])[`BTCUSD]`break_even;"a book flat to within float error has no rate"]};

.qt.qf.port.desk_positions.test_a_small_real_position_still_has_a_break_even_rate:{[t]
    / The tolerance is below any tradeable size, so a genuine millionth is held.
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];
        ([] sym:enlist `BTCUSD; side:enlist 1; size:enlist 1e-6; price:enlist 60000f)];
    .qt.support.assertApprox[(.qf.port.break_even[b])[`BTCUSD]`break_even;60000f;1e-6;"1e-6 BTC bought at 60000 breaks even at 60000"]};

/ ------------------------------------------------------ CURRENCY NETTING

.qt.qf.port.desk_positions.test_a_currency_nets_across_the_pairs_that_touch_it:{[t]
    / Long 1mm EURUSD and short 500k EURGBP is not two positions in EUR,
    / it is 500k of EUR. Only a per-currency netting says so, and this is
    / the number a risk desk actually runs on.
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];
        ([] sym:`EURUSD`EURGBP; side:1 -1; size:1000000 500000f; price:1.0850 0.8600)];
    e:.qf.port.desk_ccy_exposure[b;()];
    amounts:(exec ccy from e)!exec amount from e;
    .qt.support.assertApprox[amounts`EUR;500000f;1e-9;"+1mm from EURUSD and -500k from EURGBP is 500k EUR"];
    .qt.support.assertApprox[amounts`USD;-1085000f;1e-9;"the EURUSD quote leg"];
    .qt.support.assertApprox[amounts`GBP;430000f;1e-9;"and the EURGBP quote leg, received rather than paid"]};

.qt.qf.port.desk_positions.test_currency_exposure_can_be_reported_within_a_dimension:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book];
        ([] sym:2#`EURUSD; book:`london`newyork; side:1 -1; size:2#1000000f; price:1.0850 1.0860)];
    e:.qf.port.desk_ccy_exposure[b;enlist `book];
    .qunit.assertEquals[count e;4;"two books, two currencies each, reported apart"];
    .qt.support.assertApprox[first exec amount from e where book=`london, ccy=`EUR;1000000f;1e-9;
        "london is long the EUR that newyork is short"];
    .qt.support.assertApprox[first exec amount from e where book=`newyork, ccy=`EUR;-1000000f;1e-9;
        "and the two do not net unless asked to"]};

.qt.qf.port.desk_positions.test_an_empty_book_has_no_exposure:{[t]
    .qunit.assertEmpty[.qf.port.desk_ccy_exposure[.qf.port.empty_desk_book[`sym];()];
        "no positions, no currency exposure - and an empty result rather than a throw"]};

/ ---------------------------------------------------------------- ROLLUP

.qt.qf.port.desk_positions.test_rollup_nets_away_the_dimensions_not_asked_for:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    r:.qf.port.rollup[b;enlist `book];
    .qunit.assertEquals[.qf.port.dimensions r;enlist `book;"the result is keyed on what was asked for"];
    .qt.support.assertApprox[r[`london]`base_qty;100000f;1e-9;
        "london's EURUSD +600k and EURGBP -500k net to 100k, summed over its products"];
    .qunit.assertEquals[r[`london]`fill_count;3;"over all three of its fills"]};

.qt.qf.port.desk_positions.test_apply_fills_refuses_a_fill_it_cannot_net_on_both_sides:{[t]
    b:.qf.port.empty_desk_book[`sym];
    f:([] sym:2#`EURUSD; side:1 1; size:1000000 400000f; price:1.085 0n);
    .qunit.assertThrows[.qf.port.apply_desk_fills[b];f;"*1 fill(s) have a null side, size or price*";
        "a null price would net into base_qty but not quote_qty, and publish break_even 0.775 (#1309)"];
    .qunit.assertThrows[.qf.port.apply_desk_fills[b];update size:0n from f;"*null side, size or price*";
        "a null size is refused too, not counted in fill_count alone"];
    .qunit.assertThrows[.qf.port.apply_desk_fills[b];update side:0N from f;"*null side, size or price*";
        "and so is a null side"]};

/ #2622: a side of 2 doubled both legs and a side of 0 still counted a fill.
.qt.qf.port.desk_positions.test_apply_fills_refuses_a_side_outside_plus_minus_one:{[t]
    f:([] sym:2#`EURUSD; side:2 0; size:1000000 1000000f; price:1.1 1.1);
    .qunit.assertThrows[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym]];f;"apply_desk_fills: side must be 1 or -1, got 2 other";
        "sides 2 and 0 are refused, not netted as 2e6 and a fill of nothing"]};

/ #2533: a negative size netted as the opposite side.
.qt.qf.port.desk_positions.test_apply_fills_refuses_a_negative_size:{[t]
    f:([] sym:2#`EURUSD; side:1 1; size:1000000 -1000000f; price:1.085 1.086);
    .qunit.assertThrows[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym]];f;"apply_desk_fills: 1 fill(s) have a negative size*";
        "a buy of -1e6 is refused, not booked as base -1e6"]};

.qt.qf.port.desk_positions.test_rolling_up_to_every_dimension_changes_nothing:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    .qunit.assertEquals[.qf.port.rollup[b;`sym`book`product];b;
        "a rollup that nets nothing away is the book it started with"]};

.qt.qf.port.desk_positions.test_rollup_refuses_a_column_that_is_not_a_dimension:{[t]
    .qunit.assertThrows[.qf.port.rollup[.qf.port.empty_desk_book[`sym`book];];enlist `venue;
        "*is not a dimension of this book*";
        "rolling up onto a column the book is not keyed on cannot mean anything, and naming the mistake beats returning one row"]};


.qt.qf.port.desk_positions.test_ccy_exposure_of_an_empty_book_has_the_non_empty_shape:{[t]
    / It came back unkeyed and without the group columns.
    e:.qf.port.desk_ccy_exposure[.qf.port.empty_desk_book enlist `desk;`desk];
    .qunit.assertEquals[(keys e;cols e);(`desk`ccy;`desk`ccy`amount);"keyed on the group columns plus ccy"]};

/ #2383: sym in group_cols put sym twice in the long form's select - 'dup on
/ PeachQ, a duplicate-column table on KDB-X - so per-pair exposure failed.
.qt.qf.port.desk_positions.test_ccy_exposure_refuses_a_group_column_that_is_not_a_dimension_empty_book_or_not:{[t]
    msg:"desk_ccy_exposure: desk is not a dimension of this book - it is keyed on sym, book";
    full:.qf.port.apply_desk_fills[.qf.port.empty_desk_book`sym`book;([] sym:`EURUSD`GBPUSD; book:`b1`b2; side:1 -1; size:1e6 2e6; price:1.1 1.27)];
    .qunit.assertThrows[.qf.port.desk_ccy_exposure[full;];`desk;msg;"a typo of book, on a filled book"];
    .qunit.assertThrows[.qf.port.desk_ccy_exposure[.qf.port.empty_desk_book`sym`book;];`desk;msg;"and on an empty one: no made-up column"]};

.qt.qf.port.desk_positions.test_ccy_exposure_can_be_reported_per_sym:{[t]
    bk:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book];([] sym:`EURUSD`EURGBP; book:`a`a; side:1 -1; size:1e6 4e5; price:1.085 0.85)];
    e:.qf.port.desk_ccy_exposure[bk;`sym];
    .qunit.assertEquals[keys e;`sym`ccy;"keyed on sym and ccy"];
    .qunit.assertEquals[exec amount from 0!e where sym=`EURUSD;1e6 -1085000f;"EURUSD's two legs"];
    both:.qf.port.desk_ccy_exposure[bk;`sym`book];
    .qunit.assertEquals[exec amount from 0!both where sym=`EURGBP;-4e5 3.4e5;"EURGBP's two legs, per book too"]};

/ #3201: netting sym away summed base_qty across EUR and GBP, and quote_qty
/ across USD and GBP - a number in no currency. Such a sum is null now.
.qt.qf.port.desk_positions.test_rollup_does_not_add_currencies:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    r:.qf.port.rollup[b;enlist `book];
    .qunit.assertTrue[null r[`london]`quote_qty;"london's EURUSD and EURGBP quote legs are USD and GBP: no one total"];
    .qt.support.assertApprox[r[`newyork]`quote_qty;-299000000f;1e-6;"newyork holds one pair, so its JPY still sums"];
    w:.qf.port.rollup[b;()];
    .qunit.assertTrue[null first w`base_qty;"the whole desk's base legs are EUR and USD"];
    .qunit.assertEquals[first w`fill_count;4;"a count of fills is in no currency, and still sums"];
    .qunit.assertThrows[.qf.port.evaluate[.qf.port.measure[r;`quote_qty]];([] book:enlist `london; metric:enlist `quote_qty; cap:enlist 1e6);
        "evaluate: 1 limited scope(s) have a null observed value*";"a cap on a total across currencies is refused, not policed"]};

/ #3266 (#811): netting desk-size fractional fills left -6e-8 of base, over the
/ absolute floor, and break_even divided the cash by it: -8.4e13.
.qt.qf.port.desk_positions.test_a_book_closed_at_desk_size_is_flat:{[t]
    f:([] sym:3#`EURUSD; side:1 1 -1; size:100000000.1 200000000.2 300000000.3; price:1.1 1.2 1.15);
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];f];
    .qunit.assertEquals[exec base_qty from b;enlist 0f;"the residue of the netting is snapped flat"];
    .qunit.assertTrue[all null exec break_even from .qf.port.break_even b;"a flat book has no break-even rate"];
    .qunit.assertEquals[exec base_qty from .qf.port.apply_desk_fills[b;1#f];enlist 100000000.1;"and later fills net from a clean zero"]};

/ #3266: a book keyed without sym added a EURUSD buy's EUR to a GBPUSD buy's GBP.
.qt.qf.port.desk_positions.test_a_book_not_keyed_on_sym_is_refused:{[t]
    f:([] book:`b1`b1; sym:`EURUSD`GBPUSD; side:1 1; size:1e6 1e6; price:1.10 1.30);
    .qunit.assertThrows[.qf.port.apply_desk_fills[.qf.port.empty_desk_book enlist `book;];f;
        "apply_desk_fills: the book is keyed on book without sym*";"a book that cannot keep pairs apart takes no fills"];
    r:.qf.port.rollup[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book];f];enlist `book];
    .qunit.assertThrows[.qf.port.desk_ccy_exposure[;()];r;
        "desk_ccy_exposure: the book is not keyed on sym*";"exposure of a book rolled past sym is refused by name, not a bare 'type"]};

/ Two books that net flat at sym level roll up flat, not to float residue
/ that break_even divides cash by (#3388 QUANT3-8).
.qt.qf.port.desk_positions.test_rollup_snaps_a_group_that_nets_flat:{[t]
    fl:([] sym:3#`EURUSD; book:`A`A`B; side:1 1 -1; size:100000000.1 200000000.2 300000000.3; price:1.085 1.086 1.087);
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book];fl];
    r:.qf.port.rollup[b;enlist `sym];
    .qunit.assertEquals[exec base_qty from r; enlist 0f; "the netted group is flat"];
    .qunit.assertTrue[all null exec break_even from .qf.port.break_even r; "a flat group has no break-even"];
    .qunit.assertEquals[cols r; `sym`base_qty`quote_qty`fill_count; "no helper column leaks"]};

.qt.qf.port.desk_positions.test_apply_desk_fills_names_a_tape_that_spells_price_the_other_way:{[t]
    tape:([] sym:`EURUSD`EURUSD; side:1 -1; size:2#1e6; trade_price:1.0 2.0);
    .qunit.assertThrows[.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym]];tape;
        "apply_desk_fills: the fills carry trade_price but not price*";"the other spelling named (#3201 QUANT2-18)"]};


.qt.qf.port.desk_positions.test_a_whole_number_size_in_a_new_pair_nets_to_the_books_float_column:{[t]
    b1:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];([] sym:enlist `EURUSD; side:enlist 1; size:enlist 1000000f; price:enlist 1.085)];
    b2:.qf.port.apply_desk_fills[b1;([] sym:enlist `GBPUSD; side:enlist 1; size:enlist 400000; price:enlist 1.27)];
    .qunit.assertEquals[(exec t from meta b2) where (cols b2) in `base_qty`quote_qty;"ff";"base_qty and quote_qty stay float (#3519)"];
    .qunit.assertEquals[(0!b2)`base_qty;1000000 400000f;"the long size is netted as float"]};

.qt.qf.port.desk_positions.test_break_even_ignores_a_book_column_named_tol:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym];
        ([] sym:enlist `EURUSD; side:enlist 1; size:enlist 1000000f; price:enlist 1.0850)];
    .qt.support.assertApprox[(.qf.port.break_even[update tol:1e9 from b])[`EURUSD]`break_even;1.0850;1e-9;"the flat tolerance is the library's, not the column"]};

.qt.qf.port.desk_positions.test_rollup_with_a_book_column_named_legs:{[t]
    b:.qf.port.apply_desk_fills[.qf.port.empty_desk_book[`sym`book`product];.qt.qf.port.desk_positions.mk_fills[]];
    r:.qf.port.rollup[b;enlist `book];
    w:.qf.port.rollup[2!update legs:1 from 0!b;enlist `book];
    .qunit.assertEquals[w`base_qty;r`base_qty;"a legs column shadows nothing"]};
