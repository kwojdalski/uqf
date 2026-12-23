// test_book.q - tests for src/market_data/book.q. Load src/market_data/book.q, tests/lib/qunit.q
// and tests/lib/support.q before this file.


.qt.qf.mkt.book.wide_book_table:{[dummy]
    ([] bid1:1.2 1.3; bid0:1.1 1.15; bidSize1:200 210; bidSize0:100 110;
        ask0:1.11 1.16; ask1:1.21 1.31; askSize0:90 95; askSize1:190 195;
        sym:("EURUSD";"EURUSD"))};

.qt.qf.mkt.book.level_prefix_targets:(("bid";`bid_prices);("bidSize";`bid_sizes);("ask";`ask_prices);("askSize";`ask_sizes));

.qt.qf.mkt.book.test_fold_level_columns_orders_level_zero_first_regardless_of_source_column_order:{[t]
    src:.qt.qf.mkt.book.wide_book_table[::];
    lg:.qf.mkt.derive_level_groups[cols src;.qt.qf.mkt.book.level_prefix_targets];
    folded:.qf.mkt.fold_level_columns[src;lg];
    .qunit.assertEquals[(folded 0)`bid_prices;1.1 1.2;"row0 bid_prices level-0-first despite bid1 defined before bid0 in the source"];
    .qunit.assertEquals[(folded 1)`bid_prices;1.15 1.3;"row1 bid_prices level-0-first"];
    .qunit.assertEquals[(folded 0)`bid_sizes;100 200;"row0 bid_sizes level-0-first"];
    .qunit.assertEquals[(folded 0)`ask_prices;1.11 1.21;"row0 ask_prices level-0-first"];
    .qunit.assertEquals[(folded 0)`ask_sizes;90 190;"row0 ask_sizes level-0-first"]};

.qt.qf.mkt.book.test_derive_level_groups_with_a_single_prefix_target:{[t]
    / a level_groups spec built from exactly one (prefix;target_col) pair
    / must still come back as a genuine dict, not e.g. a table.
    lg:.qf.mkt.derive_level_groups[`bid_px_00`bid_px_01`bid_px_02`sym;enlist ("bid_px_";`bid_prices)];
    .qunit.assertEquals[lg`bid_prices;`bid_px_00`bid_px_01`bid_px_02;"single-prefix group is level-0-first"]};

.qt.qf.mkt.book.test_derive_level_groups_bid_and_bidsize_prefixes_dont_collide:{[t]
    src:.qt.qf.mkt.book.wide_book_table[::];
    lg:.qf.mkt.derive_level_groups[cols src;.qt.qf.mkt.book.level_prefix_targets];
    .qunit.assertEquals[lg`bid_prices;`bid0`bid1;"bid group picks only bid0/bid1, not bidSize0/bidSize1"];
    .qunit.assertEquals[lg`bid_sizes;`bidSize0`bidSize1;"bidSize group picks only bidSize0/bidSize1"]};

.qt.qf.mkt.book.test_fold_level_columns_passthrough_columns_unchanged:{[t]
    src:.qt.qf.mkt.book.wide_book_table[::];
    lg:.qf.mkt.derive_level_groups[cols src;.qt.qf.mkt.book.level_prefix_targets];
    folded:.qf.mkt.fold_level_columns[src;lg];
    .qunit.assertEquals[folded`sym;src`sym;"sym column, outside any level group, passes through unchanged"]};

.qt.qf.mkt.book.test_derive_level_groups_rejects_non_contiguous_levels:{[t]
    bad_cols:`bid0`bid2;
    wrapper:{[cn] .qf.mkt.derive_level_groups[cn;enlist ("bid";`bid_prices)]};
    .qunit.assertError[wrapper;bad_cols;"levels 0,2 (missing 1) are rejected as non-contiguous"]};

/ #2546: a typo'd prefix gave an empty group, and book_from_wide_levels then
/ died on a bare 'length naming neither prefix nor target.
.qt.qf.mkt.book.test_derive_level_groups_refuses_a_prefix_that_matches_nothing:{[t]
    .qunit.assertThrows[.qf.mkt.derive_level_groups[`bid_px_00`bid_px_01`ask_px_00`ask_px_01;];(("bid_px_";`bid_prices);("ask_pz_";`ask_prices));
        "derive_level_groups: prefix 'ask_pz_' matches no column";"the typo is named"]};

.qt.qf.mkt.book.test_symbolize_columns_casts_string_to_symbol:{[t]
    src:([] sym:("EURUSD";"GBPUSD"); side:("buy";"sell"); n:1 2);
    out:.qf.mkt.symbolize_columns[src;`sym`side];
    .qunit.assertEquals[type out`sym;11h;"sym column is now type 11h"];
    .qunit.assertEquals[out`sym;`EURUSD`GBPUSD;"symbol values match the original strings"];
    .qunit.assertEquals[out`side;`buy`sell;"side values match the original strings"]};

/ A one-char-per-row column is a flat char vector (10h), not a list of strings:
/ `$ on it is ONE symbol that the amend broadcast to every row.
.qt.qf.mkt.book.test_symbolize_columns_casts_flat_char_column_one_symbol_per_row:{[t]
    src:([] sym:("EURUSD";"GBPUSD";"EURUSD"); side:"BSB");
    out:.qf.mkt.symbolize_columns[src;`sym`side];
    .qunit.assertEquals[out`side;`B`S`B;"each char becomes its own symbol, not `BSB on every row"]};

.qt.qf.mkt.book.test_symbolize_columns_casts_flat_char_column_in_one_row_table:{[t]
    src:([] side:enlist "B"; n:enlist 1);
    out:.qf.mkt.symbolize_columns[src;enlist `side];
    .qunit.assertEquals[out`side;enlist `B;"a 1-row flat char column casts to one symbol"]};

.qt.qf.mkt.book.test_symbolize_columns_leaves_symbol_column_unchanged:{[t]
    src:([] side:`B`S`B);
    .qunit.assertEquals[.qf.mkt.symbolize_columns[src;enlist `side];src;"an already-symbol column is untouched"]};

/ An absent column is refused by name. Before, the same mistake gave a bare
/ 'type here and NOTHING AT ALL through book_from_wide_levels - q returns a
/ different placeholder for a missing column depending on the table's shape,
/ and on the folded table the cast assignment silently did nothing.
.qt.qf.mkt.book.test_symbolize_columns_refuses_an_absent_column_by_name:{[t]
    r:@[{.qf.mkt.symbolize_columns[x;`sym`side]; ""};.qt.qf.mkt.book.wide_book_table[::];{x}];
    .qunit.assertTrue[r like "*side*";"the refusal names the missing column rather than saying 'type"]};

.qt.qf.mkt.book.test_book_from_wide_levels_no_longer_ignores_an_absent_column:{[t]
    src:.qt.qf.mkt.book.wide_book_table[::];
    lg:.qf.mkt.derive_level_groups[cols src;.qt.qf.mkt.book.level_prefix_targets];
    r:@[{.qf.mkt.book_from_wide_levels[x;y;`sym`side]; ""}[src];lg;{x}];
    .qunit.assertTrue[r like "*tbl is missing required column(s)*";
        "a requested cast on a column that is not there is an error, not a table quietly missing it"]};

.qt.qf.mkt.book.test_symbolize_columns_is_idempotent_on_already_symbol_column:{[t]
    src:([] sym:("EURUSD";"GBPUSD"));
    once:.qf.mkt.symbolize_columns[src;enlist `sym];
    wrapper:{[tbl] .qf.mkt.symbolize_columns[tbl;enlist `sym]};
    twice:wrapper once;
    .qunit.assertEquals[twice;once;"re-running the symbol cast on an already-symbol column is a no-op"]};

.qt.qf.mkt.book.test_candidate_symbol_columns_flags_allowlisted_and_low_cardinality:{[t]
    / sym is allowlisted and as distinct as free text, so only the allowlist flags it; side is
    / left off the allowlist, so only its ratio can (#3270): 2 distinct of 3 rows is 0.67
    src:([] sym:("EURUSD";"GBPUSD";"USDJPY"); side:("buy";"sell";"buy");
            note:("alpha trade one";"totally different free text";"yet another unique note");
            n:1 2 3);
    .qunit.assertEquals[.qf.mkt.candidate_symbol_columns[src;enlist `sym;0.7];`sym`side;
        "sym by the allowlist, side by its ratio below 0.7; note's ratio is 1 and n is not a string"];
    .qunit.assertEquals[.qf.mkt.candidate_symbol_columns[src;enlist `sym;0.5];enlist `sym;
        "a ratio of 0.67 is not below 0.5: side is no longer flagged"]};

.qt.qf.mkt.book.test_book_from_wide_levels_composes_fold_then_symbolize:{[t]
    src:.qt.qf.mkt.book.wide_book_table[::];
    lg:.qf.mkt.derive_level_groups[cols src;.qt.qf.mkt.book.level_prefix_targets];
    out:.qf.mkt.book_from_wide_levels[src;lg;enlist `sym];
    .qunit.assertEquals[(out 0)`bid_prices;1.1 1.2;"folds level columns"];
    .qunit.assertEquals[type out`sym;11h;"then casts sym_cols to symbol"]};

/ #1020: an infinite level is no more a price than a zero one - superbook
/ already refuses it (price<0w), so the one top-of-book rule must too.
.qt.qf.mkt.book.test_top_sides_takes_no_infinite_level_as_a_price:{[t]
    bk:([] bid_prices:(enlist 0w;enlist 1.10;enlist -0w;enlist 1.10);
        ask_prices:(enlist 1.12;enlist 0w;enlist 1.12;enlist 1.12));
    r:.qf.mkt.top_sides bk;
    .qunit.assertEquals[r`bid;0n 1.10 0n 1.10;"an infinite bid, either sign, is a null side"];
    .qunit.assertEquals[r`ask;1.12 0n 1.12 1.12;"and so is an infinite ask"]};

/ #1021: one rule for "this level is a price", shared by top_sides,
/ superbook and market_data's publish check.
.qt.qf.mkt.book.test_a_level_is_a_price_when_price_and_size_are_positive_and_finite:{[t]
    .qunit.assertEquals[.qf.mkt.level_ok[1.1 0 -1 0w 1.1 1.1 1.1 0n;1e6 1e6 1e6 1e6 0 -1 0w 1e6];10000000b;
        "zero, negative, infinite or null - in price or in size - is not a price"]};

.qt.qf.mkt.book.test_top_sides_takes_no_zero_size_level_as_a_price:{[t]
    bk:([] bid_prices:(enlist 1.10;enlist 1.10); bid_sizes:(enlist 1e6;enlist 0f);
        ask_prices:(enlist 1.12;enlist 1.12); ask_sizes:(enlist 0w;enlist 1e6));
    r:.qf.mkt.top_sides bk;
    .qunit.assertEquals[(r`bid;r`ask);(1.10 0n;0n 1.12);"a level with no usable size is a null side, as superbook drops it"]};

.qt.qf.mkt.book.test_top_sides_reads_level_0_across_empty_one_sided_and_untyped_rows:{[t]
    / typed-empty, untyped-empty (), one-sided, one-level, null/zero/infinite and size-less rows in one batch
    bk:([] bid_prices:(1.1 1.0;`float$();();0n 1f;enlist 1.2;1.3 1.2;0w 1f;enlist 1.4);
        bid_sizes:(1e6 1e6;`float$();();1e6 1e6;enlist 1e6;0 1e6;1e6 1e6;enlist 1e6);
        ask_prices:(1.2 1.3;enlist 1.2;();1.2 1.3;`float$();1.4 1.5;1.2 1.3;enlist 1.5);
        ask_sizes:(1e6 1e6;enlist 1e6;();1e6 1e6;`float$();1e6 1e6;1e6 1e6;enlist 0n));
    r:.qf.mkt.top_sides bk;
    .qunit.assertEquals[r`bid;1.1 0n 0n 0n 1.2 0n 0n 1.4;"level 0 only when it is a price with a size, null otherwise"];
    .qunit.assertEquals[r`ask;1.2 1.2 0n 1.2 0n 1.4 1.2 0n;"the ask side likewise"];
    .qunit.assertEquals[.qf.mkt.top_sides ([] bid_prices:(1.1 1.0;`float$()); ask_prices:(1.2 1.3;enlist 1.2));([] bid:1.1 0n; ask:1.2 1.2);"without size columns the price alone decides"];
    .qunit.assertEquals[count .qf.mkt.top_sides 0#bk;0;"no rows, no tops"]};

.qt.qf.mkt.book.test_top_sides_and_crossed_top_read_a_keyed_book_by_its_rows:{[t]
    bk:([] id:`a`b; bid_prices:(enlist 1.0849;`float$()); ask_prices:(enlist 1.0851;enlist 1.27));
    .qunit.assertEquals[.qf.mkt.top_sides `id xkey bk;.qf.mkt.top_sides bk;"a keyed book gives the unkeyed one's tops"];
    .qunit.assertEquals[.qf.mkt.crossed_top `id xkey bk;00b;"and crossed_top reads it too, not a bare 'rank"]};

.qt.qf.mkt.book.test_superbook_and_top_sides_agree_on_level_0:{[t]
    px:(1.10;0w;1.10;0f;1.10);
    sz:(1e6;1e6;0f;1e6;0w);
    bk:([] bid_prices:enlist each px; bid_sizes:enlist each sz; ask_prices:5#enlist enlist 1.12; ask_sizes:5#enlist enlist 1e6);
    sb:{first .qpipe.job.superbook.levels[enlist x;enlist y]`price}'[px;sz];
    .qunit.assertEquals[sb;(.qf.mkt.top_sides bk)`bid;"superbook keeps exactly the level-0 prices top_sides does"]};

.qt.qf.mkt.book.test_a_withdrawn_side_stored_as_an_untyped_empty_list_prices_null_through_the_cross_functions:{[t]
    .qunit.assertEquals[(.qf.mkt.sweep_price[();();1f])`fully_filled;0b;"an untyped empty ladder fills nothing"];
    .qunit.assertEquals[(.qf.mkt.sweep_price[();();1f])`avg_price;0n;"and has no price"];
    t0:2026.09.17D10:00:00.000000000;
    q:([] time:t0+0D00:00:01*til 2; sym:2#`EURUSD; bid_prices:(enlist 1.1;()); bid_sizes:(enlist 1e6;()); ask_prices:2#enlist enlist 1.2; ask_sizes:2#enlist enlist 1e6);
    .qunit.assertEquals[.qf.mkt.cross_ref_price_at[q;`EURUSD;t0;1];1.15;"a quote with its bid in force prices"];
    .qunit.assertEquals[.qf.mkt.cross_ref_price_at[q;`EURUSD;t0+0D00:00:01;1];0n;"the withdrawn bid is null, not a type error"]};


.qt.qf.mkt.book.test_a_sweep_that_float_residue_leaves_one_ulp_short_touches_no_next_level:{[t]
    r:.qf.mkt.sweep_price[1.1 1.2 1.3;0.7 0.1 0.4;0.8];
    .qunit.assertEquals[(r`worst_price;r`levels_used;r`fully_filled);(1.2;0 1;1b);"0.7+0.1 fills 0.8 at level 1 (#3519)"];
    r2:.qf.mkt.sweep_price[1.1 1.2 1.3;0.7 0.1 0.4;0.9];
    .qunit.assertEquals[r2`levels_used;0 1 2;"a real slice of the next level still counts"]};

.qt.qf.mkt.book.test_sweep_widens_int_depth_before_accumulating:{[t]
    r:.qf.mkt.sweep_price[1 2f;2000000000 2000000000i;3000000000];
    .qunit.assertTrue[r`fully_filled;"two int levels together cover a long target"];
    .qunit.assertEquals[r`filled_size;3000000000;"consume one billion at the second level"];
    .qt.support.assertApprox[r`avg_price;4%3;1e-12;"both levels price the fill"]};

.qt.qf.mkt.book.test_sweep_skips_integral_infinities_before_casting:{[t]
    {[ladder]
        r:.qf.mkt.sweep_price[1 2;ladder;20];
        .qunit.assertTrue[20=r`filled_size;"an infinite size is padding"];
        .qunit.assertEquals[r`levels_used;enlist 1;"the second level alone prices the fill"];
        p:.qf.mkt.sweep_price[ladder;100 100;20];
        .qunit.assertEquals[p`levels_used;enlist 1;"an infinite price is padding too"]} each (0W 100h;0W 100i;0W 100;(0W;100f))};

.qt.qf.mkt.book.test_sweep_handles_orders_and_levels_of_different_magnitudes:{[t]
    r:.qf.mkt.sweep_price[1 2f;1 1e18;2];
    .qunit.assertEquals[r`filled_size;2f;"the large level cannot erase the first fill and overfill the order"];
    .qunit.assertEquals[r`avg_price;1.5;"one unit from each level"];
    p:.qf.mkt.sweep_price[enlist 1f;enlist 1f;1e18];
    .qunit.assertEquals[p`worst_price;1f;"a small real fill has a marginal price even on a huge order"];
    .qunit.assertEquals[p`levels_used;enlist 0;"the real fill names its level"]};

.qt.qf.mkt.book.test_wide_from_book_levels_is_the_inverse_of_book_from_wide_levels:{[t]
    / #3138
    lists:([] sym:`A`B; bid_prices:(1.1 1.0;2.2 2.1); bid_sizes:(5 6f;7 8f));
    w:.qf.mkt.wide_from_book_levels[lists;`bid_prices`bid_sizes;0N];
    .qunit.assertEquals[cols w;`sym`bid_prices_0`bid_prices_1`bid_sizes_0`bid_sizes_1;"one float column per level, level 0 first"];
    back:.qf.mkt.book_from_wide_levels[w;.qf.mkt.derive_level_groups[cols w;(("bid_prices_";`bid_prices);("bid_sizes_";`bid_sizes))];`$()];
    .qunit.assertEquals[`sym`bid_prices`bid_sizes#back;lists;"folding the wide columns gives the original lists"]};

.qt.qf.mkt.book.test_wide_from_book_levels_pads_cuts_and_types_an_empty_table:{[t]
    tbl:([] sym:`A`B`C; bid_prices:(1.1 1.0;enlist 2.2;`float$()));
    .qunit.assertEquals[(.qf.mkt.wide_from_book_levels[tbl;`bid_prices;0N])`bid_prices_1;1f,2#0n;"a shorter book is padded with nulls; n defaults to the deepest"];
    r:.qf.mkt.wide_from_book_levels[tbl;`bid_prices;1];
    .qunit.assertEquals[cols r;`sym`bid_prices_0;"a deeper book is cut at n"];
    e:.qf.mkt.wide_from_book_levels[0#tbl;`bid_prices;2];
    .qunit.assertEquals[(exec c!t from meta e)`bid_prices_0`bid_prices_1;"ff";"an empty table still has typed float columns"];
    .qunit.assertThrows[.qf.mkt.wide_from_book_levels[tbl;;1];`nope;"wide_from_book_levels: tbl is missing required column(s) nope";"a missing column is named"]};

.qt.qf.mkt.book.test_level0_is_the_first_item_as_a_float_null_for_an_empty_list:{[t]
    .qunit.assertEquals[.qf.mkt.level0 (1.10 1.09;`float$();();enlist 1.08;3 4i);1.1,0n,0n,1.08,3f;"first of each, a float, null when empty"];
    .qunit.assertEquals[.qf.mkt.level0 ();`float$();"no rows, no floats"]};

.qt.qf.mkt.book.test_sweep_price_kinds_never_mixes_additive_and_full_levels:{[t]
    / #3580. An ask ladder: lower is better.
    px:1.1000 1.1001 1.1002;
    / additive only: exactly sweep_price
    a:.qf.mkt.sweep_price_kinds[`ask;px;1e6 1e6 1e6;3#`additive;2e6];
    .qunit.assertEquals[a;.qf.mkt.sweep_price[px;1e6 1e6 1e6;2e6];"additive only is unchanged"];
    / full only: the best single level that holds the size
    f:.qf.mkt.sweep_price_kinds[`ask;px;1e6 3e6 5e6;3#`full;2e6];
    .qunit.assertEquals[(f`avg_price;f`levels_used);(1.1001;enlist 1);"the best full level of at least the size, not a blend"];
    / mixed, full wins: the additive blend is dearer than a single full level
    w:.qf.mkt.sweep_price_kinds[`ask;1.1000 1.1010 1.1001;1e6 1e6 5e6;`additive`additive`full;2e6];
    .qunit.assertEquals[(w`avg_price;w`levels_used);(1.1001;enlist 2);"full wins"];
    / mixed, additive wins
    d:.qf.mkt.sweep_price_kinds[`ask;1.1000 1.1001 1.1010;1e6 1e6 5e6;`additive`additive`full;2e6];
    .qt.support.assertApprox[d`avg_price;1.10005;1e-12;"additive wins"];
    .qunit.assertEquals[d`levels_used;0 1;"on the original ladder's indices"];
    / neither holds it
    n:.qf.mkt.sweep_price_kinds[`ask;px;1e6 1e6 1e6;`additive`full`full;5e6];
    .qunit.assertEquals[n`fully_filled;0b;"no price at the size: the additive shortfall, as sweep_price gives it"];
    / a bid takes the higher price
    b:.qf.mkt.sweep_price_kinds[`bid;1.1002 1.1001 1.1000;1e6 1e6 5e6;`additive`additive`full;3e6];
    .qunit.assertEquals[b`avg_price;1.1000;"only the full level holds 3mm"];
    .qunit.assertThrows[.qf.mkt.sweep_price_kinds[`ask;px;1e6 1e6 1e6;;1e6];`additive`full;"sweep_price_kinds: kinds must be one per level";"misaligned kinds"]};

.qt.qf.mkt.book.test_oriented_levels_carry_the_kinds_of_the_side_they_read:{[t]
    bk:`bid_prices`bid_sizes`ask_prices`ask_sizes`bid_kinds`ask_kinds!(enlist 1.1;enlist 1e6;enlist 1.2;enlist 2e6;enlist `additive;enlist `full);
    .qunit.assertEquals[(.qf.mkt.oriented_levels[`ask;bk;0b]) 2;enlist `full;"an ask read straight keeps ask_kinds"];
    .qunit.assertEquals[(.qf.mkt.oriented_levels[`ask;bk;1b]) 2;enlist `additive;"an inverted ask reads the bids, so bid_kinds"];
    .qunit.assertEquals[count .qf.mkt.oriented_levels[`bid;(4#key bk)#bk;0b];2;"a book with no kinds is (prices;sizes) as before"];
    f:`bid_prices`bid_sizes`ask_prices`ask_sizes`bid_kinds`ask_kinds!(1.1 1.0;1e6 9e6;1.2 1.3;1e6 9e6;`additive`full;`additive`full);
    r:.qf.mkt.single_leg_at_one_size[`EURUSD;f;0b;5e6];
    .qunit.assertEquals[(r`bid;r`ask);(1.0;1.3);"5mm is held only by the single full level each side, never blended with the additive 1mm"]};

/ Q3: n=0 asked for no levels and failed with a bare 'rank.
.qt.qf.mkt.book.test_wide_from_book_levels_with_no_levels_keeps_only_the_other_columns:{[t]
    r:.qf.mkt.wide_from_book_levels[([] sym:enlist `a; bid_prices:enlist 1.1 1.2);`bid_prices;0];
    .qunit.assertEquals[r;([] sym:enlist `a);"zero levels leave the other columns, not an error"]};

.qt.qf.mkt.book.test_a_reference_at_a_size_a_side_only_part_fills_is_null:{[t]
    q:([] time:enlist 2026.01.01D10:00:00.000000000; sym:enlist `EURUSD; bid_prices:enlist 1.1 1.09; bid_sizes:enlist 1e6 1e6; ask_prices:enlist enlist 1.1002; ask_sizes:enlist enlist 1e6);
    .qunit.assertEquals[.qf.mkt.cross_ref_price_at[q;`EURUSD;2026.01.01D10:00:01.000000000;2e6];0n;"the ask holds only 1m of the 2m asked: no reference"];
    .qunit.assertEquals[.qf.mkt.cross_ref_price_at[q;`EURUSD;2026.01.01D10:00:01.000000000;5e5];1.10010;"a size both sides fill still prices"]};

.qt.qf.mkt.book.test_a_keyed_table_is_read_as_its_rows_by_the_reshapers:{[t]
    w:([] sym:enlist `EURUSD; bid_prices:enlist 1.10 1.09);
    .qunit.assertEquals[cols .qf.mkt.wide_from_book_levels[`sym xkey w;`bid_prices;2];`sym`bid_prices_0`bid_prices_1;"wide_from_book_levels"];
    src:.qt.qf.mkt.book.wide_book_table[::];
    lg:(enlist `bid_prices)!enlist `bid0`bid1;
    .qunit.assertEquals[.qf.mkt.fold_level_columns[`sym xkey src;lg];`sym xcols .qf.mkt.fold_level_columns[src;lg];"fold_level_columns"];
    s:([] sym:enlist "EURUSD"; px:enlist 1f);
    .qunit.assertEquals[(.qf.mkt.symbolize_columns[`px xkey s;enlist `sym])`sym;enlist `EURUSD;"symbolize_columns"];
    big:([] sym:20#enlist "EURUSD"; side:20#enlist "buy");
    .qunit.assertEquals[.qf.mkt.candidate_symbol_columns[`sym xkey big;`sym`side;0.1];`sym`side;"the key column counts as a column"]};

.qt.qf.mkt.book.test_wide_from_book_levels_with_no_level_and_no_other_column_is_refused:{[t]
    / keep#tbl on an empty keep was a bare 'rank on KDB-X, a column-less table on PeachQ
    .qunit.assertThrows[.qf.mkt.wide_from_book_levels[;`bid_prices;0N];([] bid_prices:(`float$();`float$()));"wide_from_book_levels: no level to unfold*";"named, on both engines"]};
