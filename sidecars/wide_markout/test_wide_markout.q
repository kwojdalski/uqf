/ test_wide_markout.q - the wide_markout bundle: the widening, the markouts, strict mode, the source and the worker
/ (.qt.qpipe.job.wide_markout_backfill, #3131).
/ .
/ The markouts are held to values worked by hand (the transform's example), strict mode to the message it fails with - asserted with
/ assertThrows and the text, never assertError, which any typo would pass - and the worker is run over the fixture's hour both ways.

.qt.qpipe.job.wide_markout_backfill.dir:"build/test-status-wide-markout"
.qt.qpipe.job.wide_markout_backfill.strict_was:""

.qt.qpipe.job.wide_markout_backfill.spec_for:{[from_ts;to_ts] `source_version`range_from`range_to!(`v1;from_ts;to_ts)}

/ One book of X on V at t: level-0 bid b and ask a, the ask side's ladder replaced by `asks` when it is given.
.qt.qpipe.job.wide_markout_backfill.book:{[t;b;asks]
    ([] time:enlist t; venue:enlist `V; sym:enlist `X; bid_prices:enlist (b;b-0.1); bid_sizes:enlist 1 2f; ask_prices:enlist asks; ask_sizes:enlist (count asks)#3f)}

/ ------------------------------------------------------------------------------------------------------------------------- the widening

/ The library's widening at the deepest book's depth, as top_of_wide reads it.
.qt.qpipe.job.wide_markout_backfill.widen:{[b] .qf.mkt.wide_from_book_levels[b;.qpipe.transform.wide_markout.level_columns;.qpipe.transform.wide_markout.depth b]}

.qt.qpipe.job.wide_markout_backfill.test_widening_gives_one_float_column_per_level_padded_with_nulls:{[t]
    b:([] sym:`X`X; bid_prices:(100 99.9 99.8;enlist 100.1); bid_sizes:(1 2 3f;enlist 4f); ask_prices:(100.2 100.3;100.4 100.5 100.6); ask_sizes:(5 6f;7 8 9f));
    w:.qt.qpipe.job.wide_markout_backfill.widen b;
    lv:`$raze {[c] string[c],/:"_",/:string til 3} each .qpipe.transform.wide_markout.level_columns;
    .qunit.assertEquals[cols w;`sym,lv;"three levels for every list column: the deepest book's"];
    .qunit.assertEquals[w`bid_prices_0;100 100.1;"level 0 of each book"];
    .qunit.assertEquals[w`bid_prices_2;99.8 0n;"a shallower book's missing level is null"];
    .qunit.assertEquals[w`ask_sizes_2;0n 9f;"on every column"];
    .qunit.assertTrue[all 9h=type each w lv;"every level column is float"]};

.qt.qpipe.job.wide_markout_backfill.test_the_wide_levels_round_trip_to_the_nested_lists:{[t]
    b:.qpipe.transform.wide_markout.books[2026.09.22D10:00:00;0D00:00:01;50;`X;`V;0];
    w:.qt.qpipe.job.wide_markout_backfill.widen b;
    back:{[w;c] flip w `$string[c],/:"_",/:string til 2}[w] each .qpipe.transform.wide_markout.level_columns;
    .qunit.assertEquals[back;b .qpipe.transform.wide_markout.level_columns;"each book's levels, read back across the columns"]};

.qt.qpipe.job.wide_markout_backfill.test_an_empty_batch_widens_to_one_level_of_typed_columns:{[t]
    w:.qt.qpipe.job.wide_markout_backfill.widen 0#.qpipe.transform.wide_markout.books[2026.09.22D10:00:00;0D00:00:01;1;`X;`V;0];
    .qunit.assertEquals[count w;0;"no rows"];
    .qunit.assertEquals[type w`ask_prices_0;9h;"a float column, not an untyped list"]};

/ ------------------------------------------------------------------------------------------------------------------------- the markouts

.qt.qpipe.job.wide_markout_backfill.test_the_markouts_are_the_ones_worked_by_hand:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    r:.qpipe.transform.wide_markout.markouts[i`crypto_book;i`books_context];
    .qunit.assertEquals[r;.qpipe.transform.wide_markout.example_expected[];"two priced fills, four horizons each, two stale; 58 unpriced grid points"];
    .qunit.assertEquals[8#r`side;1 1 1 1 -1 -1 -1 -1;"the grid's fills alternate buy and sell"];
    .qunit.assertEquals[r[`markout_bps] 1;1e4*(100.0-100.1)%100.1;"a buy at the ask, marked a second later against an unchanged mid, has lost half the spread"];
    .qunit.assertEquals[r[`horizon] 0;-0D00:00:00.5;"the first mark is the pre-trade one"];
    .qunit.assertEquals[8#r`status;`ok`ok`ok`ok`stale`ok`ok`stale;"the sell's pre-trade mark finds a 29.5s old book, its minute mark a 52s old one"];
    .qunit.assertTrue[all null r[`markout_bps] 4 7;"neither has a markout"];
    .qunit.assertEquals[r[`ref_time] 4 7;2026.09.22D10:00:30 2026.09.22D10:01:08;"but each names the stale book it found"]};

.qt.qpipe.job.wide_markout_backfill.test_a_grid_point_without_a_fresh_book_is_published_unpriced:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    r:.qpipe.transform.wide_markout.markouts[i`crypto_book;i`books_context];
    .qunit.assertEquals[exec distinct fill_time from r where status<>`unpriced;2026.09.22D10:00 2026.09.22D10:01;"10:02 and later find only a book 52 seconds old or older"];
    u:select from r where status=`unpriced;
    .qunit.assertEquals[count distinct u`fill_time;58;"every one of them is still a row, not skipped"];
    .qunit.assertTrue[all raze null u`price`ref_time`ref_mid`markout_bps;"with no price, reference or markout"];
    .qunit.assertEquals[.qpipe.transform.wide_markout.markouts[0#i`crypto_book;i`books_context];.qpipe.transform.wide_markout.empty[];"no book in the window, no row"]};

.qt.qpipe.job.wide_markout_backfill.test_a_book_with_no_venue_makes_no_series:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    b:update venue:` from i`crypto_book where i=0;
    r:.qpipe.transform.wide_markout.markouts[b;i`books_context];
    .qunit.assertFalse[any null r`venue;"no phantom series of unpriced fills for a venue-less book"]};

.qt.qpipe.job.wide_markout_backfill.test_a_book_with_no_level_zero_ask_is_one_sided:{[t]
    bk:.qt.qpipe.job.wide_markout_backfill.book;
    w:bk[2026.09.22D10:00:00;100.0;100.2 100.3],bk[2026.09.22D10:00:01;100.0;0#0f];
    r:.qpipe.transform.wide_markout.markouts[w;0#w];
    .qunit.assertEquals[exec status from r where fill_time=2026.09.22D10:00,horizon=0D00:00:01;enlist `one_sided;"the book a second later has an empty ask side, widened to a null"];
    .qunit.assertTrue[all null exec markout_bps from r where status<>`ok;"no markout without a two-sided book"]};

.qt.qpipe.job.wide_markout_backfill.test_a_crossed_book_neither_prices_a_fill_nor_marks_one:{[t]
    bk:.qt.qpipe.job.wide_markout_backfill.book;
    / crossed at 10:00 (bid 100.5 over ask 100.0), normal from 10:00:00.9, crossed again at 10:01:00.5
    w:bk[2026.09.22D10:00:00;100.5;enlist 100.0],bk[2026.09.22D10:00:00.9;100.0;enlist 100.2],bk[2026.09.22D10:01:00;100.0;enlist 100.2],bk[2026.09.22D10:01:00.5;100.5;enlist 100.0];
    r:.qpipe.transform.wide_markout.markouts[w;0#w];
    .qunit.assertEquals[exec distinct status from r where fill_time=2026.09.22D10:00;enlist `unpriced;"the 10:00 grid point's book is crossed: no fill is priced off it"];
    .qunit.assertTrue[all null exec price from r where fill_time=2026.09.22D10:00;"and it has no price"];
    .qunit.assertEquals[exec status from r where fill_time=2026.09.22D10:01,horizon=0D00:00:01;enlist `crossed;"the 10:01 fill's 1s mark finds the crossed 10:01:00.5 book"];
    .qunit.assertTrue[all null exec markout_bps from r where status=`crossed;"with no markout"];
    .qunit.assertEquals[exec ref_bid from r where fill_time=2026.09.22D10:01,horizon=0D00:00:01;enlist 100.5;"but naming the book it found"];
    .qunit.assertEquals[count .qpipe.transform.wide_markout.quality_check r;0;"lenient: a crossed row is a row the transform can make"];
    .qunit.assertThrows[.qpipe.transform.wide_markout.require_market_data;select from r where status<>`unpriced;"wide_markout: 4 markout(s) found no market data (crossed 1, stale 3); first: *";"strict mode counts it as no market data"]};

.qt.qpipe.job.wide_markout_backfill.test_a_horizon_with_no_book_at_or_before_it_is_stale_with_no_reference:{[t]
    w:.qt.qpipe.job.wide_markout_backfill.book[2026.09.22D10:00:00;100.0;enlist 100.2];
    r:.qpipe.transform.wide_markout.markouts[w;0#w];
    x:select from r where fill_time=2026.09.22D10:00,horizon=-0D00:00:00.5;
    .qunit.assertEquals[x`status;enlist `stale;"500ms before the only book there is none at all"];
    .qunit.assertTrue[all raze null x`ref_time`ref_mid`markout_bps;"and nothing to name"]};

.qt.qpipe.job.wide_markout_backfill.test_a_fills_side_depends_only_on_its_own_pair:{[t]
    x:.qpipe.transform.wide_markout.books[2026.09.22D10:00:00.5;0D00:00:01;3600;`X;`binance_spot;0];
    z:.qpipe.transform.wide_markout.books[2026.09.22D10:00:00.1;0D00:00:01;3600;`Z;`bybit_spot;0];
    alone:.qpipe.transform.wide_markout.markouts[x;0#x];
    both:.qpipe.transform.wide_markout.markouts[`time xasc x,z;0#x];
    k:`fill_id`side`price`horizon`markout_bps`status;
    .qunit.assertEquals[k#select from both where sym=`X;k#alone;"X's fills are the same rows whether or not Z, whose first book is earlier, is in the window"];
    .qunit.assertEquals[exec side from both where sym=`Z,horizon=0D00:00:01;exec side from alone where horizon=0D00:00:01;"and every pair's k-th grid point has the same side"]};

.qt.qpipe.job.wide_markout_backfill.test_a_fill_id_is_a_string_naming_its_venue_sym_and_time:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    r:.qpipe.transform.wide_markout.markouts[i`crypto_book;i`books_context];
    .qunit.assertEquals[type r`fill_id;0h;"a list of strings, never a symbol column (#3010)"];
    .qunit.assertEquals[first r`fill_id;"synth-V-X-2026.09.22D10:00:00.000000000";"its venue, sym and grid point"]};

/ ------------------------------------------------------------------------------------------------------------------------- strict mode

.qt.qpipe.job.wide_markout_backfill.test_require_market_data_names_what_it_did_not_find:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    r:.qpipe.transform.wide_markout.markouts[i`crypto_book;i`books_context];
    .qunit.assertThrows[.qpipe.transform.wide_markout.require_market_data;r;"wide_markout: 234 markout(s) found no market data (stale 2, unpriced 232); first: *";"the unpriced grid points count too"];
    r:select from r where status<>`unpriced;
    .qunit.assertThrows[.qpipe.transform.wide_markout.require_market_data;r;"wide_markout: 2 markout(s) found no market data (stale 2); first: synth-V-X-2026.09.22D10:01:00.000000000 at -0D00:00:00.500000000 (stale), synth-V-X-2026.09.22D10:01:00.000000000 at 0D00:01:00.000000000 (stale)";"both stale markouts, named"];
    ok:select from r where status=`ok;
    .qunit.assertEquals[.qpipe.transform.wide_markout.require_market_data ok;ok;"every markout found its book: the rows come back"]};

.qt.qpipe.job.wide_markout_backfill.test_strict_mode_fails_the_quality_check_on_any_missing_market_data:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    r:.qpipe.transform.wide_markout.markouts[i`crypto_book;i`books_context];
    setenv[`UQF_WIDE_MARKOUT_STRICT;""];
    .qunit.assertEquals[count .qpipe.transform.wide_markout.quality_check r;0;"lenient: a stale row is published with its status"];
    setenv[`UQF_WIDE_MARKOUT_STRICT;enlist "1"];
    d:first (.qpipe.transform.wide_markout.quality_check r)`detail;
    / two checks, not one "prefix*mid*" pattern: KDB-X refuses that like ('nyi).
    .qunit.assertTrue[(d like "strict mode: 234 markout(s)*") and d like "*unpriced 232*";"strict: the unpriced grid points fail it"];
    r:select from r where status<>`unpriced;
    f:.qpipe.transform.wide_markout.quality_check r;
    .qunit.assertEquals[f`check;enlist `market_data_found;"strict: the window fails"];
    .qunit.assertEquals[first f`detail;"strict mode: 2 markout(s) found no market data (stale 2); first: synth-V-X-2026.09.22D10:01:00.000000000 at -0D00:00:00.500000000 (stale), synth-V-X-2026.09.22D10:01:00.000000000 at 0D00:01:00.000000000 (stale)";"naming the markout"];
    .qunit.assertEquals[count .qpipe.transform.wide_markout.quality_check select from r where status=`ok;0;"strict, and every markout found its book: it passes"];
    setenv[`UQF_WIDE_MARKOUT_STRICT;""]};

.qt.qpipe.job.wide_markout_backfill.test_the_quality_check_refuses_rows_the_transform_cannot_have_made:{[t]
    setenv[`UQF_WIDE_MARKOUT_STRICT;""];
    i:.qpipe.transform.wide_markout.example_inputs[];
    r:.qpipe.transform.wide_markout.markouts[i`crypto_book;i`books_context];
    f:{[r] first (.qpipe.transform.wide_markout.quality_check r)`check};
    .qunit.assertEquals[f update side:0 from r;`consistent_rows;"a side that is neither buy nor sell"];
    .qunit.assertEquals[f update markout_bps:0n from r;`consistent_rows;"an ok row with no markout"];
    .qunit.assertEquals[f update markout_bps:1f from r;`consistent_rows;"a stale row with one"];
    .qunit.assertEquals[f update price:1f from r;`consistent_rows;"an unpriced row with a price"];
    .qunit.assertEquals[f update price:0n from r where status=`ok;`consistent_rows;"a priced row without one"]};

/ ------------------------------------------------------------------------------------------------------------------------- the source

.qt.qpipe.job.wide_markout_backfill.test_the_source_reads_the_window_and_the_books_around_it:{[t]
    f:.qpipe.source.hdb_wide_book.fixture[];
    b:`time xasc (f`books_context),f`crypto_book;
    `crypto_book set update date:`date$time from b;
    lo:2026.09.22D10:00:00;
    hi:2026.09.22D10:10:00;
    q:.qpipe.source.hdb_wide_book.query[{value x};lo;hi];
    .qunit.assertEquals[key q;`crypto_book`books_context;"the window and its context"];
    .qunit.assertEquals[cols q`crypto_book;.qpipe.source.hdb_wide_book.columns;"the declared columns, without the partition's date"];
    .qunit.assertEquals[q`crypto_book;select from b where time>=lo, time<hi;"the window's books, half-open"];
    .qunit.assertEquals[q`books_context;select from b where ((time>=lo-0D00:00:05.5)&time<lo) or (time>=hi)&time<hi+0D00:01;"max_age past the pre-trade horizon before it, the longest horizon after it"];
    / the stamp logic, without the receipt-date cap (#3342) that test_mapped_books.q holds
    .qunit.assertEquals[.qt.support.without_receipt_skew {.qpipe.source.hdb_wide_book.complete_through[{value x}]};(max b`time)-0D00:01;"the newest book less the longest horizon"];
    .qunit.assertEquals[.qpipe.source.hdb_wide_book.complete_through[{value x}];((max b`time)&.qetl.mapped.held_cap `date$max b`time)-0D00:01;"capped by the newest partition's date"];
    `crypto_book set 0#update date:`date$time from b;
    .qunit.assertEquals[.qpipe.source.hdb_wide_book.complete_through[{value x}];-0Wp;"an HDB with an empty crypto_book is complete through nothing"];
    delete crypto_book from `.;
    .qunit.assertEquals[.qpipe.source.hdb_wide_book.complete_through[{0Np}];-0Wp;"an HDB with no book is complete through nothing"]};

.qt.qpipe.job.wide_markout_backfill.test_complete_through_reads_the_newest_partition_through_newest_stamp:{[t]
    was:.qetl.mapped.newest_stamp;
    `.qt.qpipe.job.wide_markout_backfill.asked set ();
    .qetl.mapped.newest_stamp:{[tbl;col] `.qt.qpipe.job.wide_markout_backfill.asked set (tbl;col); 2026.09.22D10:30:00};
    r:@[.qpipe.source.hdb_wide_book.complete_through;{value x};{[e] `threw,e}];
    .qetl.mapped.newest_stamp:was;
    .qunit.assertEquals[.qt.qpipe.job.wide_markout_backfill.asked;(`crypto_book;`time);"asks the newest partition holding a book, not max time over every partition"];
    .qunit.assertEquals[r;2026.09.22D10:29:00;"less the longest horizon"]};

.qt.qpipe.job.wide_markout_backfill.test_the_source_reads_a_window_across_midnight_one_partition_at_a_time:{[t]
    b:.qpipe.transform.wide_markout.books[2026.09.21D23:59:00;0D00:00:01;120;`X;`binance_spot;0];
    `crypto_book set update date:`date$time from b;
    r:.qpipe.source.hdb_wide_book.rows[2026.09.21D23:59:30;2026.09.22D00:00:30;.qetl.io.partition_span[2026.09.21D23:59:30;2026.09.22D00:00:30];.qetl.io.hdb_dates];
    .qunit.assertEquals[r;`time xasc select time, venue, sym, bid_prices, bid_sizes, ask_prices, ask_sizes from b where time>=2026.09.21D23:59:30, time<2026.09.22D00:00:30;"both days' books in the window, half-open"];
    .qunit.assertEquals[count .qpipe.source.hdb_wide_book.rows[2026.09.23D10:00;2026.09.23D11:00;.qetl.io.partition_span[2026.09.23D10:00;2026.09.23D11:00];.qetl.io.hdb_dates];0;"a window on a day the HDB does not hold: no rows"];
    .qunit.assertEquals[cols .qpipe.source.hdb_wide_book.rows[2026.09.23D10:00;2026.09.23D11:00;.qetl.io.partition_span[2026.09.23D10:00;2026.09.23D11:00];.qetl.io.hdb_dates];.qpipe.source.hdb_wide_book.columns;"but the declared columns"];
    delete crypto_book from `.};

.qt.qpipe.job.wide_markout_backfill.test_the_source_reads_the_partitions_the_stack_calendar_files_a_window_under:{[t]
    / a stack rolling at 22:00 UTC files 22:00-24:00 UTC under the next date
    b:update date:`date$time+0D02 from .qpipe.transform.wide_markout.books[2026.01.05D21:30;0D00:00:10;360;`X;`V;0];
    `crypto_book set b;
    .qetl.io.use_calendar "off=-7200000000000,adj=0";
    r:@[{count .qpipe.source.hdb_wide_book.rows[2026.01.05D22:00;2026.01.05D23:00;.qetl.io.partition_span[2026.01.05D22:00;2026.01.05D23:00];.qetl.io.hdb_dates]};::;{[e] .qetl.io.use_calendar ""; 'e}];
    .qetl.io.use_calendar "";
    delete crypto_book from `.;
    .qunit.assertEquals[r;count select from b where time>=2026.01.05D22:00, time<2026.01.05D23:00;"the books filed under the next date are read"]};

/ ------------------------------------------------------------------------------------------------------------------------- the nested layout

/ Books with a three-level side, a one-level side and an empty ask side, so the two reads of level 0 are compared where they could differ.
.qt.qpipe.job.wide_markout_backfill.mixed_books:{[]
    b:.qpipe.transform.wide_markout.books[2026.09.22D10:00:00;0D00:00:01;6;`X;`V;0];
    update ask_prices:@[ask_prices;4;:;0#0f], ask_sizes:@[ask_sizes;4;:;0#0f], bid_prices:@[bid_prices;2;:;100 99.9 99.8], bid_sizes:@[bid_sizes;2;:;1 2 3f] from b}

.qt.qpipe.job.wide_markout_backfill.test_both_layouts_read_the_same_level_zero_quotes:{[t]
    b:.qt.qpipe.job.wide_markout_backfill.mixed_books[];
    w:.qpipe.transform.wide_markout.top_of_wide b;
    n:.qpipe.transform.wide_markout.top_of_nested b;
    .qunit.assertEquals[n;w;"the first item of each list is the level-0 column"];
    .qunit.assertTrue[null (n`ask) 4;"an empty side is a null either way"];
    .qunit.assertEquals[(n`bid) 2;100f;"a deeper book's level 0"]};

.qt.qpipe.job.wide_markout_backfill.test_the_nested_markouts_are_the_ones_worked_by_hand:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    .qunit.assertEquals[.qpipe.transform.wide_markout.nested_markouts[i`crypto_book;i`books_context];.qpipe.transform.wide_markout.example_expected[];"the same rows as the wide read"]};

.qt.qpipe.job.wide_markout_backfill.test_both_layouts_give_the_same_markouts_over_the_fixtures_hour:{[t]
    f:.qpipe.source.hdb_wide_book.fixture[];
    w:.qpipe.transform.wide_markout.markouts[f`crypto_book;f`books_context];
    n:.qpipe.transform.wide_markout.nested_markouts[f`crypto_book;f`books_context];
    .qunit.assertEquals[count w;480;"a real hour: two pairs, sixty fills each, four horizons"];
    .qunit.assertEquals[n;w;"row for row"]};

/ ------------------------------------------------------------------------------------------------------------------------- the worker

.qt.qpipe.job.wide_markout_backfill.beforeNamespace_isolate:{[]
    `.qt.qpipe.job.wide_markout_backfill.strict_was set getenv `UQF_WIDE_MARKOUT_STRICT;
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.wide_markout_backfill.dir];
    system"mkdir -p ",.qt.qpipe.job.wide_markout_backfill.dir;
    }

.qt.qpipe.job.wide_markout_backfill.setUp_fresh:{[]
    setenv[`UQF_STATUS_DIR;.qt.qpipe.job.wide_markout_backfill.dir];
    setenv[`UQF_WIDE_MARKOUT_STRICT;""];
    .qt.support.reset_coverage_ledger[];
    .qetl.cfg.reset[];
    .qetl.cfg.set_layers[(enlist `on_conflict)!enlist "replace";()!();()!()];
    setenv[`UQF_DRY_RUN;""];
    setenv[`UQF_SOURCE_CRED_HDB_WIDE_BOOK;""];
    {[w] .qetl.job.bounded.state.release_lock w; .qetl.job.bounded.state.clear_checkpoint w} each `wide_markout_backfill`nested_markout_backfill;
    `wide_book_marks set 0#.qetl.plant.shape `wide_book_marks;
    `nested_book_marks set 0#.qetl.plant.shape `nested_book_marks;
    }

.qt.qpipe.job.wide_markout_backfill.tearDown_release:{[]
    .qpipe.job.wide_markout_backfill.cleanup[];
    .qpipe.job.nested_markout_backfill.cleanup[];
    setenv[`UQF_WIDE_MARKOUT_STRICT;.qt.qpipe.job.wide_markout_backfill.strict_was];
    }

/ The wide worker over the fixture's hour, and what it wrote.
.qt.qpipe.job.wide_markout_backfill.run_hour:{[]
    .qpipe.job.wide_markout_backfill.init[.qt.qpipe.job.wide_markout_backfill.spec_for[2026.09.22D10:00;2026.09.22D11:00]];
    r:.qpipe.job.wide_markout_backfill.run[];
    (r;get `wide_book_marks)}

/ The nested worker over the fixture's hour, and what it wrote.
.qt.qpipe.job.wide_markout_backfill.run_nested_hour:{[]
    .qpipe.job.nested_markout_backfill.init[.qt.qpipe.job.wide_markout_backfill.spec_for[2026.09.22D10:00;2026.09.22D11:00]];
    r:.qpipe.job.nested_markout_backfill.run[];
    (r;get `nested_book_marks)}

.qt.qpipe.job.wide_markout_backfill.test_lenient_the_worker_publishes_every_markout_with_its_status:{[t]
    o:.qt.qpipe.job.wide_markout_backfill.run_hour[];
    .qunit.assertEquals[(o 0)`state;`completed;"the worker ran"];
    w:o 1;
    .qunit.assertEquals[count distinct w`fill_id;120;"a fill every minute for each pair"];
    .qunit.assertEquals[count w;480;"four horizons per fill"];
    .qunit.assertEquals[exec distinct fill_time from w where status=`unpriced;2026.09.22D10:31 2026.09.22D10:32;"Y's grid points whose newest book is 10:29:59's are unpriced"];
    .qunit.assertEquals[exec distinct sym from w where status<>`ok;enlist `Y;"only Y's markouts run into its silence"];
    .qunit.assertEquals[exec horizon from w where fill_time=2026.09.22D10:30, status=`stale;0D00:00:10 0D00:01;"Y's 10:30 fill, priced off the 10:29:59 book: its 1s mark finds that book 2s old, its 10s and 1m marks 11s and 61s old"];
    .qunit.assertEquals[exec horizon from w where fill_time=2026.09.22D10:33, status=`stale;enlist -0D00:00:00.5;"Y's 10:33 fill, the first after the silence: 500ms before it the newest book is 10:29:59's"];
    .qunit.assertEquals[exec distinct fill_time from w where status=`stale;2026.09.22D10:30 2026.09.22D10:33;"and no other fill"];
    .qunit.assertTrue[all not null exec markout_bps from w where status=`ok;"every ok row has a markout"]};

.qt.qpipe.job.wide_markout_backfill.test_strict_the_worker_fails_a_window_with_missing_market_data_and_writes_nothing:{[t]
    setenv[`UQF_WIDE_MARKOUT_STRICT;enlist "1"];
    o:.qt.qpipe.job.wide_markout_backfill.run_hour[];
    .qunit.assertTrue[not `completed~(o 0)`state;"the window fails"];
    .qunit.assertEquals[count o 1;0;"and publishes nothing"]};

.qt.qpipe.job.wide_markout_backfill.test_the_nested_worker_writes_the_wide_workers_rows:{[t]
    w:.qt.qpipe.job.wide_markout_backfill.run_hour[];
    n:.qt.qpipe.job.wide_markout_backfill.run_nested_hour[];
    .qunit.assertEquals[(n 0)`state;`completed;"the nested worker ran"];
    .qunit.assertEquals[count n 1;480;"its hour"];
    .qunit.assertEquals[n 1;w 1;"and wrote the same rows as the wide one"]};

.qt.qpipe.job.wide_markout_backfill.test_strict_the_nested_worker_fails_the_same_window:{[t]
    setenv[`UQF_WIDE_MARKOUT_STRICT;enlist "1"];
    o:.qt.qpipe.job.wide_markout_backfill.run_nested_hour[];
    .qunit.assertTrue[not `completed~(o 0)`state;"the window fails"];
    .qunit.assertEquals[count o 1;0;"and publishes nothing"]};

/ ------------------------------------------------------------------------------------------------------------------------- one row per fill

.qt.qpipe.job.wide_markout_backfill.test_by_fill_has_one_row_per_fill_and_each_horizons_columns:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    w:.qpipe.transform.wide_markout.by_fill_markouts[i`crypto_book;i`books_context];
    .qunit.assertEquals[count w;60;"every grid point of the hour, once"];
    .qunit.assertEquals[cols w;cols .qetl.plant.shape `book_marks_by_fill;"the declared columns"];
    .qunit.assertEquals[w[`markout_1000] 0;1e4*((0.5*(99.9+100.1))-100.1)%100.1;"the 10:00 buy, a second later, in bps"];
    .qunit.assertEquals[w[`ref_time_10000] 0;2026.09.22D10:00:05;"its 10 second reference book"];
    .qunit.assertEquals[w[`ref_time_neg_500] 0;2026.09.22D09:59:58;"its pre-trade reference book"];
    .qunit.assertEquals[(w 1)`status_neg_500`status_60000;`stale`stale;"the 10:01 sell's pre-trade and minute marks are stale"];
    .qunit.assertTrue[all null (w 1)`markout_neg_500`markout_60000;"with no markout"];
    .qunit.assertEquals[distinct raze w[2+til 58]`status_neg_500`status_1000`status_10000`status_60000;enlist `unpriced;"the grid points without a fresh book"]};

.qt.qpipe.job.wide_markout_backfill.test_by_fill_holds_the_long_rows_values:{[t]
    f:.qpipe.source.hdb_wide_book.fixture[];
    lng:.qpipe.transform.wide_markout.markouts[f`crypto_book;f`books_context];
    w:.qpipe.transform.wide_markout.by_fill .qpipe.transform.wide_markout.markouts[f`crypto_book;f`books_context];
    .qunit.assertEquals[count w;120;"one row per fill"];
    .qunit.assertEquals[exec markout_bps from lng where horizon=0D00:01;w`markout_60000;"the minute column is the long rows' minute markouts"];
    .qunit.assertEquals[exec markout_bps from lng where horizon=-0D00:00:00.5;w`markout_neg_500;"and the pre-trade column theirs"];
    .qunit.assertEquals[exec status from lng where horizon=0D00:00:10;w`status_10000;"and the statuses"]};

.qt.qpipe.job.wide_markout_backfill.test_by_fill_strict_names_what_it_did_not_find:{[t]
    i:.qpipe.transform.wide_markout.example_inputs[];
    w:2#.qpipe.transform.wide_markout.by_fill_markouts[i`crypto_book;i`books_context];
    setenv[`UQF_WIDE_MARKOUT_STRICT;""];
    .qunit.assertEquals[count .qpipe.transform.wide_markout.by_fill_quality_check w;0;"lenient: published"];
    setenv[`UQF_WIDE_MARKOUT_STRICT;enlist "1"];
    .qunit.assertEquals[first (.qpipe.transform.wide_markout.by_fill_quality_check w)`detail;"strict mode: 2 markout(s) found no market data (stale 2); first: synth-V-X-2026.09.22D10:01:00.000000000 at -0D00:00:00.500000000 (stale), synth-V-X-2026.09.22D10:01:00.000000000 at 0D00:01:00.000000000 (stale)";"the same message as the long layout's"];
    setenv[`UQF_WIDE_MARKOUT_STRICT;""];
    .qunit.assertEquals[first (.qpipe.transform.wide_markout.by_fill_quality_check update markout_60000:1f from w)`check;`consistent_rows;"a stale horizon with a markout"]};

.qt.qpipe.job.wide_markout_backfill.test_the_by_fill_worker_writes_the_long_workers_markouts_by_fill:{[t]
    `book_marks_by_fill set 0#.qetl.plant.shape `book_marks_by_fill;
    {[w] .qetl.job.bounded.state.release_lock w; .qetl.job.bounded.state.clear_checkpoint w} `book_marks_by_fill_backfill;
    lng:.qt.qpipe.job.wide_markout_backfill.run_hour[];
    .qpipe.job.book_marks_by_fill_backfill.init[.qt.qpipe.job.wide_markout_backfill.spec_for[2026.09.22D10:00;2026.09.22D11:00]];
    r:.qpipe.job.book_marks_by_fill_backfill.run[];
    .qpipe.job.book_marks_by_fill_backfill.cleanup[];
    .qunit.assertEquals[r`state;`completed;"the by-fill worker ran"];
    .qunit.assertEquals[get `book_marks_by_fill;.qpipe.transform.wide_markout.by_fill lng 1;"one row per fill of the long worker's rows"]};
