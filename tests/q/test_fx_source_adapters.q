/ test_fx_source_adapters.q - the two source adapters
/ (src/etl/transforms/fx_source_adapters.q, .qpipe.transform.fx_source_adapters,
/ #1395) and the claim they exist to make: two differently named and shaped
/ sources, normalized, are the same inputs to the markout calculation and give
/ the same markouts, with no change to the calculation.
/ .
/ The calculation and the stack's existing mappings (executions_from_trades,
/ market_data_from_quote) are used as they are.


/ The jobs this suite defines are process-global; leave the registries as found.
.qt.qpipe.transform.fx_source_adapters.beforeNamespace_save_jobs:{[] .qt.support.save_stream_jobs[`.qt.qpipe.transform.fx_source_adapters]}
.qt.qpipe.transform.fx_source_adapters.afterNamespace_restore_jobs:{[] .qt.support.restore_stream_jobs[`.qt.qpipe.transform.fx_source_adapters]}

.qt.qpipe.transform.fx_source_adapters.t:2026.09.17D10:00:00.000000000

.qt.qpipe.transform.fx_source_adapters.tape:{[] .qpipe.transform.fx_source_adapters.deal_tape}
.qt.qpipe.transform.fx_source_adapters.levels:{[] .qpipe.transform.fx_source_adapters.book_levels}

/ one deal-tape row
.qt.qpipe.transform.fx_source_adapters.deal:{[id;oid;tm;code;ex;sd;px;qtys]
    ([] id:enlist id; order_id:enlist oid; deal_time:enlist tm; security_code:enlist code;
        venue_code:enlist `fx; exec_type:enlist ex; side:enlist sd; price:enlist px;
        last_qty:enlist qtys 0; cum_qty:enlist qtys 1)}

/ one book-level row
.qt.qpipe.transform.fx_source_adapters.lvl:{[tm;inst;feed;cat;stl;sd;n;pq]
    ([] time:enlist tm; ts:enlist tm; instrument:enlist inst; venue:enlist feed; category:enlist cat; settle:enlist stl;
        side:enlist sd; lvl:enlist n; px:enlist pq 0; qty:enlist pq 1)}

.qt.qpipe.transform.fx_source_adapters.from_tape:{[b] .qetl.transform.apply[`executions_from_deal_tape;enlist[`deal_tape]!enlist b]}
.qt.qpipe.transform.fx_source_adapters.from_levels:{[b] .qetl.transform.apply[`market_data_from_book_levels;enlist[`book_levels]!enlist $[`time in cols b; b; update time:ts from b]]}

.qt.qpipe.transform.fx_source_adapters.eurusd:`$"EUR/USD"

/ --- the declared transforms ------------------------------------------------

.qt.qpipe.transform.fx_source_adapters.test_both_adapters_are_verified_transforms:{[tc]
    .qunit.assertTrue[all exec passed from .qetl.transform.verify `executions_from_deal_tape;"the deal tape's worked examples and its empty case"];
    .qunit.assertTrue[all exec passed from .qetl.transform.verify `market_data_from_book_levels;"the book levels' worked examples and their empty case"]};

/ The stack's own mappings beside the adapters, in normalizers of this suite's own:
/ define refuses a mapping whose output drifts by a column or a type, so defining
/ them is the check that each adapter produces the canonical table.
.qt.qpipe.transform.fx_source_adapters.ensure_normalizers:{[]
    if[not `fxa_exec in .qetl.job.stream.normalizer.defined[];
        .qetl.job.stream.normalize[`fxa_exec;`procname`output`input!(`fxaexec1;.qpipe.job.executions.executions;
            `deal_tape`trades!`executions_from_deal_tape`executions_from_trades)]];
    if[not `fxa_md in .qetl.job.stream.normalizer.defined[];
        .qetl.job.stream.normalize[`fxa_md;`procname`output`input!(`fxamd1;.qpipe.job.market_data.market_data;
            `book_levels`quote!`market_data_from_book_levels`market_data_from_quote)]];
    }

.qt.qpipe.transform.fx_source_adapters.test_the_shell_holds_each_adapter_to_the_canonical_table:{[tc]
    .qt.qpipe.transform.fx_source_adapters.ensure_normalizers[];
    .qunit.assertTrue[`fxa_exec in .qetl.job.stream.normalizer.defined[];"executions, beside the stack's own trades mapping"];
    .qunit.assertTrue[`fxa_md in .qetl.job.stream.normalizer.defined[];"market_data, beside the stack's own quote mapping"]};

/ --- eligibility -----------------------------------------------------------------

/ one order, 1,000,000 EUR in three events: two fills of 600k and 400k, and the
/ order-status rows that carry the running total
.qt.qpipe.transform.fx_source_adapters.order_events:{[]
    raze (.qt.qpipe.transform.fx_source_adapters.deal[1001;7;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:00;.qt.qpipe.transform.fx_source_adapters.eurusd;`status;`B;1.1001;(0n;0f)];
          .qt.qpipe.transform.fx_source_adapters.deal[1002;7;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:01;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1001;(6e5;6e5)];
          .qt.qpipe.transform.fx_source_adapters.deal[1003;7;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:01;.qt.qpipe.transform.fx_source_adapters.eurusd;`status;`B;1.1001;(0n;6e5)];
          .qt.qpipe.transform.fx_source_adapters.deal[1004;7;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:02;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1002;(4e5;1e6)];
          .qt.qpipe.transform.fx_source_adapters.deal[1005;7;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:02;.qt.qpipe.transform.fx_source_adapters.eurusd;`status;`B;1.1002;(0n;1e6)])}

.qt.qpipe.transform.fx_source_adapters.test_only_individual_fills_are_executions_not_cumulative_order_updates:{[tc]
    r:.qt.qpipe.transform.fx_source_adapters.from_tape[.qt.qpipe.transform.fx_source_adapters.order_events[]];
    .qunit.assertEquals[r`fill_id;("1002";"1004");"the two fills, not the three status rows"];
    .qunit.assertEquals[r`size;6e5 4e5;"each at its own last_qty"]};

.qt.qpipe.transform.fx_source_adapters.test_an_orders_fills_sum_to_its_final_cumulative_quantity:{[tc]
    e:.qt.qpipe.transform.fx_source_adapters.order_events[];
    final:exec max cum_qty from e where order_id=7;
    .qunit.assertEquals[sum (.qt.qpipe.transform.fx_source_adapters.from_tape[e])`size;final;"summing fills counts the order once; summing cum_qty rows would not"]};

.qt.qpipe.transform.fx_source_adapters.test_cancels_and_other_instruments_are_dropped_not_refused:{[tc]
    e:raze (.qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`cancel;`B;1.1;(1e6;0f)];.qt.qpipe.transform.fx_source_adapters.deal[2;1;.qt.qpipe.transform.fx_source_adapters.t;`AAPL;`fill;`B;190f;(100f;100f)];.qt.qpipe.transform.fx_source_adapters.deal[3;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`S;1.1;(1e5;1e5)]);
    .qunit.assertEquals[(.qt.qpipe.transform.fx_source_adapters.from_tape[e])`fill_id;enlist enlist "3";"a cancel and an equity are not executions"]};

.qt.qpipe.transform.fx_source_adapters.test_book_levels_of_another_category_or_settlement_are_not_reference_liquidity:{[tc]
    b:raze (.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.0999;1e6)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;0;(1.1001;1e6)];
            .qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`PARTIAL;`SP;`bid;0;(1.0500;9e6)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`1W;`ask;0;(1.0900;9e6)];
            .qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`T2;`ask;1;(1.1003;2e6)]);
    r:.qt.qpipe.transform.fx_source_adapters.from_levels[b];
    .qunit.assertEquals[(count r;first r`bid_prices;first r`ask_prices);(1;enlist 1.0999;1.1001 1.1003);
        "the partial-amount bid and the forward ask are not levels; the T2 spot ask is"]};

.qt.qpipe.transform.fx_source_adapters.test_a_snapshot_with_no_eligible_level_is_not_published:{[tc]
    b:.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`PARTIAL;`SP;`bid;0;(1.05;1e6)];
    .qunit.assertEquals[count .qt.qpipe.transform.fx_source_adapters.from_levels[b];0;"nothing eligible, nothing published"]};

/ --- sides and instruments --------------------------------------------------------

.qt.qpipe.transform.fx_source_adapters.test_sides_are_signed_the_way_the_stack_signs_them:{[tc]
    e:raze (.qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1;(1e5;1e5)];.qt.qpipe.transform.fx_source_adapters.deal[2;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`S;1.1;(1e5;1e5)]);
    .qunit.assertEquals[(.qt.qpipe.transform.fx_source_adapters.from_tape[e])`side;1 -1;"B is +1 (buy), S is -1 (sell)"]};

.qt.qpipe.transform.fx_source_adapters.test_instrument_spellings_become_the_canonical_pair:{[tc]
    codes:(`$"EUR/USD";`$"eur-usd";`EURUSD;`$"usd_jpy";`$"JPY USD");
    e:raze {[c] .qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t;c;`fill;`B;1.1;(1e5;1e5)]} each codes;
    .qunit.assertEquals[(.qt.qpipe.transform.fx_source_adapters.from_tape[e])`sym;`EURUSD`EURUSD`EURUSD`USDJPY`JPYUSD;"separators and case are the source's spelling; direction is kept as the source gave it"]};

/ --- times and identifiers ---------------------------------------------------------

.qt.qpipe.transform.fx_source_adapters.test_the_source_time_is_the_sources_own_and_the_plant_stamp_is_not_read:{[tc]
    .qt.qpipe.transform.fx_source_adapters.ensure_normalizers[];
    e:.qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:07;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1;(1e5;1e5)];
    later:.qt.qpipe.transform.fx_source_adapters.t+1D;
    r:.qetl.job.stream.normalizer.normalize[`fxa_exec;`deal_tape;update time:later from e];
    .qunit.assertEquals[r`source_time;enlist .qt.qpipe.transform.fx_source_adapters.t+0D00:00:07;"deal_time, even when the plant's receipt time says otherwise"]};

.qt.qpipe.transform.fx_source_adapters.test_both_adapters_stamp_the_venue_clock:{[tc]
    / The only timestamp either source delivers is its own, so source_time is on the
    / venue's clock (#1925) - and a row the shell would publish passes the clock check.
    e:.qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1;(1e5;1e5)];
    .qunit.assertEquals[(.qt.qpipe.transform.fx_source_adapters.from_tape[e])`clock;enlist `venue;"the deal tape's fills"];
    lv:raze (.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.0998;2e6)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;0;(1.1002;2e6)]);
    .qunit.assertEquals[(.qt.qpipe.transform.fx_source_adapters.from_levels[lv])`clock;enlist `venue;"the book levels' snapshots"];
    .qunit.assertEquals[count .qpipe.job.market_data.check .qt.qpipe.transform.fx_source_adapters.from_levels[lv];0;"and the market_data check lets it through"]};

.qt.qpipe.transform.fx_source_adapters.test_many_snapshots_each_get_their_own_best_first_ladders:{[tc]
    / three snapshots interleaved in arrival order: one with both sides, one with only an ask, one pair/feed apart
    t0:2026.09.17D10:00:00;
    b:([] ts:t0+0D00:00:00 0D00:00:01 0D00:00:00 0D00:00:01 0D00:00:00 0D00:00:00 0D00:00:01;
        instrument:(`$"EUR/USD";`$"EUR/USD";`$"EUR/USD";`$"EUR/USD";`$"USD/JPY";`$"EUR/USD";`$"EUR/USD");
        venue:`LPA`LPA`LPA`LPA`LPA`LPB`LPA; category:7#`FULL_AMOUNT; settle:7#`SP;
        side:`bid`ask`bid`ask`bid`ask`ask; lvl:7#0;
        px:1.0998 1.1003 1.0999 1.1002 150.0 1.1005 1.1001; qty:2e6 1e6 1e6 2e6 5e5 3e6 4e6);
    r:`source_time`sym`venue xasc .qpipe.transform.fx_source_adapters.from_book_levels b;
    .qunit.assertEquals[r`sym;`EURUSD`EURUSD`USDJPY`EURUSD;"one snapshot per (pair, feed, time)"];
    .qunit.assertEquals[r`bid_prices;(1.0999 1.0998;`float$();enlist 150.0;`float$());"bids by falling price; a side with no level is empty"];
    .qunit.assertEquals[r`ask_prices;(`float$();enlist 1.1005;`float$();1.1001 1.1002 1.1003);"asks by rising price"];
    .qunit.assertEquals[r`ask_sizes;(`float$();enlist 3e6;`float$();4e6 2e6 1e6);"sizes stay aligned with their prices"]};

.qt.qpipe.transform.fx_source_adapters.test_a_level_redelivered_with_no_quantity_is_withdrawn:{[tc]
    t0:2026.09.17D10:00:00;
    b:([] ts:7#t0; instrument:7#`$"EUR/USD"; venue:7#`LPA; category:7#`FULL_AMOUNT; settle:7#`SP;
        side:`bid`bid`ask`bid`ask`bid`ask; lvl:7#0;
        px:1.0999 1.0998 1.1001 1.0999 1.1002 1.0997 1.1002; qty:1e6 2e6 1e6 0.0 3e6 1e6 0.0);
    r:.qpipe.transform.fx_source_adapters.from_book_levels b;
    .qunit.assertEquals[r`bid_prices;enlist 1.0998 1.0997;"the withdrawn 1.0999 is no level, so 1.0998 is the top"];
    .qunit.assertEquals[r`bid_sizes;enlist 2e6 1e6;"sizes stay aligned"];
    .qunit.assertEquals[r`ask_prices;enlist enlist 1.1001;"an ask withdrawn by its last row is gone too"]};

.qt.qpipe.transform.fx_source_adapters.test_a_nineteen_digit_id_is_kept_exactly_and_neighbours_stay_distinct:{[tc]
    e:raze (.qt.qpipe.transform.fx_source_adapters.deal[1234567890123456789;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1;(1e5;1e5)];.qt.qpipe.transform.fx_source_adapters.deal[1234567890123456790;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1;(1e5;1e5)]);
    r:.qt.qpipe.transform.fx_source_adapters.from_tape[e];
    .qunit.assertEquals[r`fill_id;("1234567890123456789";"1234567890123456790");"every digit"];
    .qunit.assertEquals[1234567890123456789f;1234567890123456790f;"(as floats, these would be one id)"]};

/ --- reshaping the book -----------------------------------------------------------

.qt.qpipe.transform.fx_source_adapters.test_levels_become_a_snapshot_best_first_whatever_order_they_arrive_in:{[tc]
    b:raze (.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;1;(1.0998;2e6)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;1;(1.1002;2e6)];
            .qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.0999;1e6)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;0;(1.1001;1e6)]);
    r:first .qt.qpipe.transform.fx_source_adapters.from_levels[b];
    .qunit.assertEquals[(r`bid_prices;r`bid_sizes;r`ask_prices;r`ask_sizes);(1.0999 1.0998;1e6 2e6;1.1001 1.1002;1e6 2e6);"bids falling, asks rising, sizes with their prices"];
    .qunit.assertEquals[(r`venue;r`market;r`source_time);(`LPA;`fx;.qt.qpipe.transform.fx_source_adapters.t);"the feed is the source; the time is the feed's own"]};

.qt.qpipe.transform.fx_source_adapters.test_an_emptied_side_is_an_empty_ladder_not_a_price:{[tc]
    b:raze (.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(0n;0f)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;0;(1.1005;1e6)]);
    r:first .qt.qpipe.transform.fx_source_adapters.from_levels[b];
    .qunit.assertEquals[(count r`bid_prices;r`ask_prices);(0;enlist 1.1005);"the marker row empties the bid side and is not a level"];
    .qunit.assertTrue[null first (.qf.mkt.top_sides enlist r)`bid;"and top-of-book reads no bid"]};

.qt.qpipe.transform.fx_source_adapters.test_a_side_the_snapshot_does_not_list_is_empty_too:{[tc]
    r:first .qt.qpipe.transform.fx_source_adapters.from_levels[.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;0;(1.1005;1e6)]];
    .qunit.assertEquals[count r`bid_prices;0;"an absent side is a withdrawn side"]};

.qt.qpipe.transform.fx_source_adapters.test_two_feeds_and_two_instants_are_separate_snapshots:{[tc]
    b:raze (.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.0999;1e6)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPB;`FULL_AMOUNT;`SP;`bid;0;(1.0998;1e6)];
            .qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t+0D00:00:01;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.1000;1e6)]);
    r:.qt.qpipe.transform.fx_source_adapters.from_levels[b];
    .qunit.assertEquals[(r`venue;r`source_time);(`LPA`LPA`LPB;.qt.qpipe.transform.fx_source_adapters.t,(.qt.qpipe.transform.fx_source_adapters.t+0D00:00:01),.qt.qpipe.transform.fx_source_adapters.t);"one snapshot per (pair, feed, time)"]};

/ --- empty and malformed inputs -----------------------------------------------------

.qt.qpipe.transform.fx_source_adapters.test_empty_inputs_give_the_empty_canonical_table:{[tc]
    .qunit.assertEquals[.qt.qpipe.transform.fx_source_adapters.from_tape[.qt.qpipe.transform.fx_source_adapters.tape[]];0#.qpipe.job.executions.executions;"no deals"];
    .qunit.assertEquals[.qt.qpipe.transform.fx_source_adapters.from_levels[.qt.qpipe.transform.fx_source_adapters.levels[]];0#.qpipe.job.market_data.market_data;"no levels"]};

.qt.qpipe.transform.fx_source_adapters.test_a_fill_that_cannot_be_represented_is_refused_by_name_and_count:{[tc]
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_tape;.qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`X;1.1;(1e5;1e5)];
        "*1 fill/level row(s) with a side other than B or S - first: `X*";"an unknown side code"];
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_tape;.qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;0f;(1e5;1e5)];
        "*with a price that is not positive and finite - first: 0f*";"a zero price"];
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_tape;.qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1;(0n;1e5)];
        "*with a last_qty that is not positive and finite*";"a fill with no quantity"];
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_tape;.qt.qpipe.transform.fx_source_adapters.deal[0N;9;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1;(1e5;1e5)];
        "*with no id - first: 9*";"a fill with no id, shown by its order"];
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_tape;raze (.qt.qpipe.transform.fx_source_adapters.deal[1;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`X;1.1;(1e5;1e5)];.qt.qpipe.transform.fx_source_adapters.deal[2;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`Y;1.1;(1e5;1e5)]);
        "*2 fill/level row(s) with a side*";"every offender is counted"]};

.qt.qpipe.transform.fx_source_adapters.test_a_level_that_cannot_be_represented_is_refused:{[tc]
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_levels;.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`mid;0;(1.1;1e6)];
        "*with a side other than bid or ask*";"an unknown side"];
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_levels;.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(-1.1;1e6)];
        "*with a price that is not positive and finite*";"a negative price"];
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_levels;.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.1;-5f)];
        "*with a negative quantity*";"a negative size"];
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_levels;.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.1;0w)];
        "*with an infinite quantity*";"an infinite size is no liquidity to quote (#3537 ETL-10)"]};

.qt.qpipe.transform.fx_source_adapters.test_a_null_price_null_quantity_marker_empties_the_side_it_is_not_a_negative_size:{[tc]
    / q sorts a null below zero (0n<0f is 1b), so the null-size marker must not reach the negative-quantity check
    b:raze (.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(0n;0n)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;0;(1.1012;1e6)]);
    r:.qt.qpipe.transform.fx_source_adapters.from_levels[b];
    .qunit.assertEquals[count r;1;"one snapshot"];
    .qunit.assertEquals[count first r`bid_prices;0;"the bid ladder is empty"];
    .qunit.assertEquals[first r`ask_prices;enlist 1.1012;"the ask survives"];
    .qunit.assertThrows[.qt.qpipe.transform.fx_source_adapters.from_levels;.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.1;0n)];
        "*with a price but no quantity*";"a priced level with no size is still refused, under its own message"]};

.qt.qpipe.transform.fx_source_adapters.test_a_priced_zero_quantity_level_is_withdrawn_not_top_of_book:{[tc]
    / #1502: 1.1003 with no size must not be the best bid nor move the mid
    b:raze (.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.1003;0f)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;1;(1.1001;1e6)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;0;(1.1012;1e6)]);
    r:.qt.qpipe.transform.fx_source_adapters.from_levels[b];
    .qunit.assertEquals[(first r`bid_prices;first r`bid_sizes);(enlist 1.1001;enlist 1e6);"only the sized bid is a level"];
    c:.qt.qpipe.transform.fx_source_adapters.from_levels[.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.1003;0f)]];
    .qunit.assertEquals[(count c;count first c`bid_prices);(1;0);"a snapshot of only withdrawn levels has an empty ladder"]};

.qt.qpipe.transform.fx_source_adapters.test_an_ineligible_row_is_not_judged_malformed:{[tc]
    / a forward with no price at all is not this contract's business, so it is not an error either
    b:raze (.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`1W;`bid;0;(0n;0n)];.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(1.0999;1e6)]);
    .qunit.assertEquals[count .qt.qpipe.transform.fx_source_adapters.from_levels[b];1;"dropped before it is checked"]};


/ --- two differently shaped sources, one set of inputs, one set of markouts ---------
/ .
/ The same market, written twice. Fixture A is a deal tape and a level-per-row book:
/ slash-spelled instruments, B/S codes, a 19-digit-style id, order-status rows beside
/ the fills, cancelled and equity rows, other categories and forwards in the book.
/ Fixture B is the stack's own demo tape - trades and quote - which normalize through
/ mappings that already exist. Neither knows the other.

.qt.qpipe.transform.fx_source_adapters.eq_exec_a:{[]
    raze (.qt.qpipe.transform.fx_source_adapters.deal[9001;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`status;`B;1.1001;(0n;0f)];
          .qt.qpipe.transform.fx_source_adapters.deal[9001;1;.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`B;1.1001;(1e6;1e6)];
          .qt.qpipe.transform.fx_source_adapters.deal[9002;2;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:02;.qt.qpipe.transform.fx_source_adapters.eurusd;`fill;`S;1.1002;(5e5;5e5)];
          .qt.qpipe.transform.fx_source_adapters.deal[9003;2;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:02;.qt.qpipe.transform.fx_source_adapters.eurusd;`cancel;`S;1.1002;(5e5;5e5)];
          .qt.qpipe.transform.fx_source_adapters.deal[9004;3;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:02;`AAPL;`fill;`B;190f;(10f;10f)];
          .qt.qpipe.transform.fx_source_adapters.deal[9002;2;.qt.qpipe.transform.fx_source_adapters.t+0D00:00:02;.qt.qpipe.transform.fx_source_adapters.eurusd;`status;`S;1.1002;(0n;5e5)])}

.qt.qpipe.transform.fx_source_adapters.eq_exec_b:{[]
    ([] time:.qt.qpipe.transform.fx_source_adapters.t,.qt.qpipe.transform.fx_source_adapters.t+0D00:00:02; sym:`EURUSD`EURUSD; side:1 -1; price:1.1001 1.1002; size:1e6 5e5;
        pip_factor:10000 10000; fill_id:("9001";"9002"))}

/ (instant seconds after t; source; bid; ask)
.qt.qpipe.transform.fx_source_adapters.eq_books:{[]
    ((-1f;`LPA;1.0999;1.1001);(0.5;`LPA;1.1004;1.1006);(5f;`LPA;1.1009;1.1011);(0.5;`LPB;1.1003;1.1007);(8f;`LPB;1.1008;1.1010))}

.qt.qpipe.transform.fx_source_adapters.eq_book_a:{[]
    one:{[b]
        tm:.qt.qpipe.transform.fx_source_adapters.t+(`long$1e9*b 0);
        raze (.qt.qpipe.transform.fx_source_adapters.lvl[tm;.qt.qpipe.transform.fx_source_adapters.eurusd;b 1;`FULL_AMOUNT;`SP;`bid;0;(b 2;1e6)];.qt.qpipe.transform.fx_source_adapters.lvl[tm;.qt.qpipe.transform.fx_source_adapters.eurusd;b 1;`FULL_AMOUNT;`SP;`ask;0;(b 3;1e6)];
              .qt.qpipe.transform.fx_source_adapters.lvl[tm;.qt.qpipe.transform.fx_source_adapters.eurusd;b 1;`PARTIAL;`SP;`bid;0;(b[2]-0.01;9e6)];.qt.qpipe.transform.fx_source_adapters.lvl[tm;.qt.qpipe.transform.fx_source_adapters.eurusd;b 1;`FULL_AMOUNT;`1M;`ask;0;(b[3]-0.01;9e6)])};
    (raze one each .qt.qpipe.transform.fx_source_adapters.eq_books[]),.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;`AAPL;`LPA;`FULL_AMOUNT;`SP;`bid;0;(190f;1f)]}

.qt.qpipe.transform.fx_source_adapters.eq_quote_b:{[]
    b:.qt.qpipe.transform.fx_source_adapters.eq_books[];
    ([] time:.qt.qpipe.transform.fx_source_adapters.t+(`long$1e9*b[;0]); sym:(count b)#`EURUSD; bid:b[;2]; ask:b[;3]; bsize:(count b)#1000000; asize:(count b)#1000000; src:b[;1])}

.qt.qpipe.transform.fx_source_adapters.norm_a:{[] .qt.qpipe.transform.fx_source_adapters.ensure_normalizers[]; (.qetl.job.stream.normalizer.normalize[`fxa_exec;`deal_tape;.qt.qpipe.transform.fx_source_adapters.eq_exec_a[]];.qetl.job.stream.normalizer.normalize[`fxa_md;`book_levels;.qt.qpipe.transform.fx_source_adapters.eq_book_a[]])}
.qt.qpipe.transform.fx_source_adapters.norm_b:{[] .qt.qpipe.transform.fx_source_adapters.ensure_normalizers[]; (.qetl.job.stream.normalizer.normalize[`fxa_exec;`trades;.qt.qpipe.transform.fx_source_adapters.eq_exec_b[]];.qetl.job.stream.normalizer.normalize[`fxa_md;`quote;.qt.qpipe.transform.fx_source_adapters.eq_quote_b[]])}

/ the scoring columns, in a canonical order
.qt.qpipe.transform.fx_source_adapters.scored_cols:{[e] `source_time`venue`sym`side`size`price`fill_id`clock#e}
.qt.qpipe.transform.fx_source_adapters.by_key:{[m] `sym`venue`source_time xasc m}

.qt.qpipe.transform.fx_source_adapters.test_two_sources_normalize_to_equivalent_executions:{[tc]
    a:.qt.qpipe.transform.fx_source_adapters.norm_a[];
    b:.qt.qpipe.transform.fx_source_adapters.norm_b[];
    .qunit.assertEquals[count a 0;2;"two executions: the fills, not the status, cancelled or equity rows"];
    / equivalent in everything but the clock: the deal tape stamps the venue's time and
    / trades the plant's receipt time, which is the difference `clock` exists to record (#1925)
    .qunit.assertEquals[`source_time xasc delete clock from a 0;`source_time xasc delete clock from b 0;"the same canonical executions, row for row and column for column"];
    .qunit.assertEquals[(distinct (a 0)`clock;distinct (b 0)`clock);(enlist `venue;enlist `receipt);"and each says whose clock its source_time is"]};

.qt.qpipe.transform.fx_source_adapters.test_two_sources_normalize_to_equivalent_market_data:{[tc]
    a:.qt.qpipe.transform.fx_source_adapters.norm_a[];
    b:.qt.qpipe.transform.fx_source_adapters.norm_b[];
    .qunit.assertEquals[count a 1;5;"five snapshots: the partial, forward and equity levels are not among them"];
    .qunit.assertEquals[delete clock from .qt.qpipe.transform.fx_source_adapters.by_key[a 1];delete clock from .qt.qpipe.transform.fx_source_adapters.by_key[b 1];"the same snapshots, whatever clock their times are on"];
    .qunit.assertEquals[(distinct (a 1)`clock;distinct (b 1)`clock);(enlist `venue;enlist `receipt);"each says whose clock its source_time is (#1925)"]};

.qt.qpipe.transform.fx_source_adapters.test_two_sources_give_the_same_markouts_with_the_one_calculation:{[tc]
    a:.qt.qpipe.transform.fx_source_adapters.norm_a[];
    b:.qt.qpipe.transform.fx_source_adapters.norm_b[];
    sp:.qpipe.transform.fx_markout.default_spec;
    ra:.qpipe.transform.fx_markout.calc[sp;a 0;a 1];
    rb:.qpipe.transform.fx_markout.calc[sp;b 0;b 1];
    .qunit.assertTrue[0<count ra;"scored"];
    / each scores against books on its own clock; the clock column is the only difference between the two
    .qunit.assertEquals[distinct (ra`clock),rb`clock;`venue`receipt;"a fixture per clock"];
    .qunit.assertEquals[delete clock from ra;delete clock from rb;"identical results from the same function"];
    / and the numbers are the hand-worked ones: e1 bought at 1.1001, +1s best mid 1.1005 -> 4 pips
    .qunit.assertEquals[first exec pips from ra where fill_id~\:"9001", horizon=0D00:00:01, kind=`total;4f;"10000*(1.1005-1.1001)"]};

.qt.qpipe.transform.fx_source_adapters.test_a_withdrawn_side_reads_the_same_through_both_shapes:{[tc]
    / LPA withdraws its bid at t+3s: fixture A as an emptied-side marker, fixture B as a quote with no bid
    .qt.qpipe.transform.fx_source_adapters.ensure_normalizers[];
    tm:.qt.qpipe.transform.fx_source_adapters.t+0D00:00:03;
    a:.qetl.job.stream.normalizer.normalize[`fxa_md;`book_levels;raze (.qt.qpipe.transform.fx_source_adapters.lvl[tm;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`bid;0;(0n;0f)];.qt.qpipe.transform.fx_source_adapters.lvl[tm;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP;`ask;0;(1.1012;1e6)])];
    b:.qetl.job.stream.normalizer.normalize[`fxa_md;`quote;([] time:enlist tm; sym:`EURUSD; bid:enlist 0n; ask:enlist 1.1012; bsize:enlist 0; asize:enlist 1000000; src:`LPA)];
    / the flat top the mapping writes (.qetl.plant.with_flat): what the markout core reads
    ta:select time:source_time, sym, venue:venue, bid, ask from a;
    tb:select time:source_time, sym, venue:venue, bid, ask from b;
    .qunit.assertEquals[ta;tb;"no bid, an ask of 1.1012, from both"];
    .qunit.assertTrue[null first ta`bid;"and the missing bid is null, not a price"]};

/ A best bid level delivered twice is one level, as book_liquidity's levels adapter
/ reads it - not two of one price summed into a ladder (#3199).
.qt.qpipe.transform.fx_source_adapters.test_a_repeated_level_is_one_level:{[tc]
    lv:.qt.qpipe.transform.fx_source_adapters.lvl[.qt.qpipe.transform.fx_source_adapters.t;.qt.qpipe.transform.fx_source_adapters.eurusd;`LPA;`FULL_AMOUNT;`SP];
    b:raze (lv[`bid;0;(1.0999;1e6)];lv[`bid;0;(1.0999;1e6)];lv[`ask;0;(1.1001;1e6)]);
    r:first .qt.qpipe.transform.fx_source_adapters.from_levels[b];
    .qunit.assertEquals[(r`bid_prices;r`bid_sizes);(enlist 1.0999;enlist 1e6);"one level, its quantity once"]};

/ #3581: the adapter's levels are full-amount quotes, so a feed must be declared full_amount - no default.
.qt.qpipe.transform.fx_source_adapters.test_a_feed_not_declared_full_amount_is_refused_by_name:{[t]
    t0:2026.09.17D10:00:00;
    b:{[t0;f] ([] ts:2#t0; instrument:2#`$"EUR/USD"; venue:2#f; category:2#`FULL_AMOUNT; settle:2#`SP; side:`bid`ask; lvl:0 0; px:1.0999 1.1001; qty:1e6 1e6)}[t0;];
    .qunit.assertEquals[count .qpipe.transform.fx_source_adapters.from_book_levels b `LPA;1;"a feed declared full_amount ingests"];
    .qunit.assertThrows[.qpipe.transform.fx_source_adapters.from_book_levels;b `UNDECLARED;"book_levels: venue UNDECLARED is not declared full_amount*";"a feed nobody declared"];
    .qunit.assertThrows[.qpipe.transform.fx_source_adapters.from_book_levels;b `UQFDEPTH;"book_levels: venue UQFDEPTH is not declared full_amount*";"a feed declared additive"]};

/ #3581: a book_levels batch reaches market_data through the normalizer the way quote and fx_orderbook do.
.qt.qpipe.transform.fx_source_adapters.test_the_market_data_normalizer_takes_book_levels_and_refuses_an_undeclared_feed:{[tc]
    tm:.qt.qpipe.transform.fx_source_adapters.t;
    lv:.qt.qpipe.transform.fx_source_adapters.lvl;
    mk:{[lv;tm;feed] raze (lv[tm;`$"EUR/USD";feed;`FULL_AMOUNT;`SP;`bid;0;(1.0999;1e6)];lv[tm;`$"EUR/USD";feed;`FULL_AMOUNT;`SP;`ask;0;(1.1001;1e6)])}[lv;tm;];
    .qunit.assertEquals[((.qetl.job.stream.normalizer.registry`market_data) 0)[`input]`book_levels;`market_data_from_book_levels;"the line in the normalizer's input dictionary"];
    r:.qetl.job.stream.normalizer.normalize[`market_data;`book_levels;mk `LPA];
    .qunit.assertEquals[(r`sym;r`venue;r`market;r`bid_prices;r`ask_prices);(enlist `EURUSD;enlist `LPA;enlist `fx;enlist enlist 1.0999;enlist enlist 1.1001);"the adapter's snapshot, through the shell"];
    .qunit.assertThrows[.qetl.job.stream.normalizer.normalize[`market_data;`book_levels;];mk `NOTDECLARED;"book_levels: venue NOTDECLARED is not declared full_amount*";"an undeclared feed is refused there"]};

.qt.qpipe.transform.fx_source_adapters.fed:()
.qt.qpipe.transform.fx_source_adapters.got:()

/ One LP's bad level costs only its own snapshot when the batch holds another's good one (hunt 1220 streaming2 #2).
.qt.qpipe.transform.fx_source_adapters.test_one_feeds_bad_level_drops_only_its_snapshot:{[t]
    t0:2026.09.17D10:00:00;
    b:{[t0;f;q] ([] ts:2#t0; instrument:2#`$"EUR/USD"; venue:2#f; category:2#`FULL_AMOUNT; settle:2#`SP; side:`bid`ask; lvl:0 0; px:1.0999 1.1001; qty:1e6,q)}[t0];
    `.qt.qpipe.transform.fx_source_adapters.fed set b[`LPA;1e6],b[`LPB;-1e6];
    lines:.qt.support.captured_log[0b;{`.qt.qpipe.transform.fx_source_adapters.got set .qpipe.transform.fx_source_adapters.from_book_levels .qt.qpipe.transform.fx_source_adapters.fed}];
    .qunit.assertEquals[.qt.qpipe.transform.fx_source_adapters.got`venue;enlist `LPA;"LPA's snapshot is published, LPB's is not"];
    .qunit.assertEquals[(last first lines)`venues;enlist `LPB;"and the refusal is logged, naming the feed"];
    .qunit.assertEquals[(.qpipe.transform.fx_source_adapters.from_book_levels b[`LPA;1e6],b[`UNDECLARED;1e6])`venue;enlist `LPA;"so is an undeclared feed's"];
    .qunit.assertThrows[.qpipe.transform.fx_source_adapters.from_book_levels;b[`LPB;-1e6];"*with a negative quantity*";"a batch with no good snapshot is still refused by name"]};

/ The feeds a rebuild refuses for: only those nobody declared, and only for a book that would be published.
.qt.qpipe.transform.fx_source_adapters.test_only_an_undeclared_feed_with_a_usable_book_is_named:{[t]
    t0:2026.09.17D10:00:00;
    b:{[t0;f;q;c] ([] time:2#t0; ts:2#t0; instrument:2#`$"EUR/USD"; venue:2#f; category:2#c; settle:2#`SP; side:`bid`ask; lvl:0 0; px:1.0999 1.1001; qty:1e6,q)}[t0];
    .qunit.assertEquals[.qpipe.transform.fx_source_adapters.undeclared_feeds raze b[;1e6;`FULL_AMOUNT] each `NEW2`LPA`NEW1;`s#`NEW1`NEW2;"the undeclared, not LPA"];
    .qunit.assertEquals[count .qpipe.transform.fx_source_adapters.undeclared_feeds b[`NEW1;-1e6;`FULL_AMOUNT],b[`NEW1;1e6;`PARTIAL],b[`;1e6;`FULL_AMOUNT],b[`UQFDEPTH;1e6;`FULL_AMOUNT];0;
        "not for a malformed book, another category, a level naming no feed, or a feed declared additive"]};
