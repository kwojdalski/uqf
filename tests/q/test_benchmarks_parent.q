// test_benchmarks_parent.q - tests for src/execution/benchmarks_parent.q: the reference prices of a parent order (#3067,
// phase 3). Values are worked by hand in the comment above each, on the scenario in test_benchmarks.q (parent_market,
// parent_fills): p1 buys 1e6 and p2 sells 5e5, both from second 10 to second 70, decided at second 0.

/ The names of the parent-level benchmarks.
.qt.qf.exec.benchmarks_parent.parent_names:{[]
    reg:0!.qf.exec.bench_measures;
    (reg where `parent=reg`level)`name}

.qt.qf.exec.benchmarks_parent.test_the_reference_prices_of_a_buy_and_a_sell_are_read_at_the_parents_own_instants:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / arrival: the mid at second 10; decision: at second 0; end: at second 70 - the same for both parents' rows
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[rows;m;::];3#1.1010;"the mid at start_time"];
    .qunit.assertEquals[.qf.exec.bench_decision_price[rows;m;::];3#1.1000;"the mid at decision_time"];
    .qunit.assertEquals[.qf.exec.bench_end_mid[rows;m;::];3#1.1040;"the mid at end_time"];
    / the touches of the book at second 10 (bid 1.10095, ask 1.10105): a buy crosses to the ask and rests at the bid, a sell the other way
    .qt.support.assertApprox[.qf.exec.bench_arrival_far[rows;m;::];1.10105 1.10105 1.10095;1e-12;"far touch: the ask for a buy, the bid for a sell"];
    .qt.support.assertApprox[.qf.exec.bench_arrival_near[rows;m;::];1.10095 1.10095 1.10105;1e-12;"near touch: the bid for a buy, the ask for a sell"];
    / the microprice weights each side by the OTHER side's size: (1.10095*300 + 1.10105*100) / 400 = 1.100975
    .qt.support.assertApprox[.qf.exec.bench_arrival_micro[rows;m;::];3#1.100975;1e-12;"leaning toward the thin side"];
    / a price benchmark becomes a cost only through bench_cost_vs: the buy's 1.1025 against the arrival mid 1.1010
    .qt.support.assertApprox[first .qf.exec.bench_cost_vs[`arrival_mid;rows;m;::];1e4*(1.1025-1.1010)%1.1010;1e-9;"the arrival cost of a child"];
    .qt.support.assertApprox[last .qf.exec.bench_cost_vs[`arrival_mid;rows;m;::];1e4*(1.1010-1.1020)%1.1010;1e-9;"a seller who got less than the arrival mid pays"]};

.qt.qf.exec.benchmarks_parent.test_the_book_is_read_no_staler_than_max_age_and_lag_reads_earlier:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / start_time 10 and a book at 10; a lag of 5s reads the book at 5, which is the one at 0 (1.1000), 5 seconds old
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[rows;m;enlist[`lag]!enlist 0D00:00:05];3#1.1000;"lag reads earlier"];
    / a parent that started at second 20, ten seconds after the book at 10: stale at the default 5 seconds
    late:update start_time:.qt.qf.exec.benchmarks.at 20 20 from m`parents;
    stale:@[m;`parents;:;late];
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[rows;stale;::];(count rows)#0n;"a book older than max_age is no arrival price"];
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[rows;stale;enlist[`max_age]!enlist 0D00:00:15];3#1.1010;"unless max_age allows it"];
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[rows;enlist[`parents]!enlist m`parents;::];(count rows)#0n;"no book"]};

.qt.qf.exec.benchmarks_parent.test_the_interval_vwap_and_median_are_over_the_tape_inside_the_window_ends_included:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / the prints in [10, 70] are at 15 (1e6, 1.1005), 25 (3e6, 1.1015), 45 (2e6, 1.1025), 70 (2e6, 1.1045); 5 and 80 are outside
    / vwap = (1.1005*1 + 1.1015*3 + 1.1025*2 + 1.1045*2) / 8 = 8.8190 / 8 = 1.102375
    .qt.support.assertApprox[.qf.exec.bench_interval_vwap[rows;m;::];3#1.102375;1e-12;"size-weighted, the print at the end included"];
    / median of the four prices, each once: (1.1015 + 1.1025) / 2 = 1.1020
    .qt.support.assertApprox[.qf.exec.bench_interval_median[rows;m;::];3#1.1020;1e-12;"the median ignores size"];
    / a print exactly at the start counts too
    with_start:enlist[`trades]!enlist .qt.qf.exec.benchmarks.rows[10 70;1.0 2.0;1e6 3e6;1 1];
    one:.qt.qf.exec.benchmarks.parent_fills[] where `p1=(.qt.qf.exec.benchmarks.parent_fills[])`parent_id;
    pm:(enlist[`parents]!enlist m`parents),with_start;
    .qt.support.assertApprox[.qf.exec.bench_interval_vwap[one;pm;::];2#1.75;1e-12;"both ends of the window: (1*1 + 2*3) / 4"];
    / a window with no print is null, and so is a missing tape
    quiet:enlist[`trades]!enlist .qt.qf.exec.benchmarks.rows[1 2;1.0 2.0;1e6 3e6;1 1];
    qm:(enlist[`parents]!enlist m`parents),quiet;
    .qunit.assertEquals[.qf.exec.bench_interval_vwap[rows;qm;::];(count rows)#0n;"nothing traded in the window"];
    .qunit.assertEquals[.qf.exec.bench_interval_median[rows;qm;::];(count rows)#0n;"nothing traded in the window"];
    .qunit.assertEquals[.qf.exec.bench_interval_vwap[rows;enlist[`parents]!enlist m`parents;::];(count rows)#0n;"no tape"];
    / another instrument's prints are not this one's
    other:enlist[`trades]!enlist update sym:`GBPUSD from (m`trades);
    .qunit.assertEquals[.qf.exec.bench_interval_vwap[rows;(enlist[`parents]!enlist m`parents),other;::];(count rows)#0n;"the tape of another instrument"]};

.qt.qf.exec.benchmarks_parent.test_the_interval_twap_is_the_time_weighted_mid_of_the_step_function_of_the_books:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / [10, 70]: 1.1010 for 20s (to 30), 1.1020 for 20s (to 50), 1.1030 for 20s (to 70), the book at 70 for no time: 1.1020
    .qt.support.assertApprox[.qf.exec.bench_interval_twap[rows;m;::];3#1.1020;1e-9;"each book's mid holds until the next"];
    / a window of 10s to 40s: 20s of 1.1010 and 10s of 1.1020: (20*1.1010 + 10*1.1020) / 30 = 1.101333
    short:update end_time:.qt.qf.exec.benchmarks.at 40 40 from m`parents;
    .qt.support.assertApprox[.qf.exec.bench_interval_twap[rows;@[m;`parents;:;short];::];3#1.101333333;1e-8;"a shorter window"];
    / a window of no length is the mid at its start
    instant:update end_time:start_time from m`parents;
    .qt.support.assertApprox[.qf.exec.bench_interval_twap[rows;@[m;`parents;:;instant];::];3#1.1010;1e-12;"start = end: the mid then"];
    / a window opening before the first book, or on a book older than max_age, is not read
    early:update start_time:.qt.qf.exec.benchmarks.at -5 -5 from m`parents;
    .qunit.assertEquals[.qf.exec.bench_interval_twap[rows;@[m;`parents;:;early];::];(count rows)#0n;"before the first book"];
    late:update start_time:.qt.qf.exec.benchmarks.at 25 25, end_time:.qt.qf.exec.benchmarks.at 60 60 from m`parents;
    .qunit.assertEquals[.qf.exec.bench_interval_twap[rows;@[m;`parents;:;late];::];(count rows)#0n;"the book at the start is 15 seconds old"];
    .qt.support.assertApprox[.qf.exec.bench_interval_twap[rows;@[m;`parents;:;late];enlist[`max_age]!enlist 0D00:00:20];3#(((5f*1.1010)+(20f*1.1020))+(10f*1.1030))%35f;1e-8;"unless max_age allows it: (5 + 20 + 10 seconds)"];
    .qunit.assertEquals[.qf.exec.bench_interval_twap[rows;enlist[`parents]!enlist m`parents;::];(count rows)#0n;"no book"]};

.qt.qf.exec.benchmarks_parent.test_the_participation_price_is_the_vwap_of_the_volume_a_participation_order_would_have_needed:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / p1 is 1e6; at a 25% rate the market must trade 4e6: the print at 15 (1e6, 1.1005) and at 25 (3e6, 1.1015) are exactly that:
    / (1.1005*1 + 1.1015*3) / 4 = 1.10125. p2 is 5e5: 2e6 of volume: 1e6 at 1.1005 and 1e6 of the 3e6 at 1.1015: 1.1010
    r:.qf.exec.bench_pov_price[rows;m;enlist[`rate]!enlist 0.25];
    .qt.support.assertApprox[r;1.10125 1.10125 1.1010;1e-12;"the volume at the rate, from the start"];
    / a 20% rate needs 5e6 for p1: the 4e6 above and 1e6 of the 2e6 print at 45 (1.1025): (1.1005 + 3.3045 + 1.1025) / 5 = 1.1015
    .qt.support.assertApprox[first .qf.exec.bench_pov_price[rows;m;enlist[`rate]!enlist 0.2];1.1015;1e-12;"the last print counts for the part needed"];
    / at 10% p1 needs 1e7 and only 8e6 traded by the end of the window: the order would not have finished
    .qunit.assertTrue[null first .qf.exec.bench_pov_price[rows;m;enlist[`rate]!enlist 0.1];"the market did not trade that much"];
    .qunit.assertEquals[.qf.exec.bench_pov_price[rows;enlist[`parents]!enlist m`parents;enlist[`rate]!enlist 0.25];(count rows)#0n;"no tape"];
    msg:"bench_pov_price: param rate must be a share of the market's volume in (0, 1] (a null is refused)";
    .qunit.assertThrows[{[x] .qf.exec.bench_pov_price[x;::;::]};rows;msg;"the rate is required"];
    .qunit.assertThrows[{[x] .qf.exec.bench_pov_price[x;::;enlist[`rate]!enlist 0f]};rows;msg;"a zero rate"];
    .qunit.assertThrows[{[x] .qf.exec.bench_pov_price[x;::;enlist[`rate]!enlist 1.5]};rows;msg;"a rate above one"]};

.qt.qf.exec.benchmarks_parent.test_every_child_of_a_parent_reads_the_parents_value_and_a_row_is_judged_by_its_parent_alone:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    names:.qt.qf.exec.benchmarks_parent.parent_names[];
    run:{[n;rows;m] .qf.exec.bench_measure[n;rows;m;.qt.qf.exec.benchmarks.rich_params n]};
    batch:run[;rows;m] each names;
    / the two children of p1 (rows 0 and 1) carry one number
    .qunit.assertEquals[(batch@\:0);batch@\:1;"the two children of p1 read the same value, for every parent benchmark"];
    / p2's rows are the same whether or not p1's are in the batch
    only_p2:run[;1_ 1_ rows;m] each names;
    .qunit.assertEquals[only_p2;enlist each batch@\:2;"p2 alone reads what it read beside p1"];
    / the benchmarks that read the parent and the market, not its fills, give a child the same value whatever else of the parent is in t
    independent:`arrival_mid`decision_price`arrival_far`arrival_near`arrival_micro`end_mid`interval_vwap`interval_median`interval_twap`pov_price`delay_cost`perm_impact;
    lone:{[n;rows;m] first .qf.exec.bench_measure[n;1#rows;m;.qt.qf.exec.benchmarks.rich_params n]}[;rows;m] each independent;
    first_of:{[batch;names;n] (batch names?n) 0}[batch;names] each independent;
    .qunit.assertEquals[lone;first_of;"a child alone reads what it read in the batch"];
    / and every one of them is still one float per row of t
    .qunit.assertEquals[distinct count each batch;enlist 3;"one value per row"];
    .qunit.assertEquals[distinct type each batch;enlist 9h;"a float each"]};

.qt.qf.exec.benchmarks_parent.test_a_trade_without_a_parent_is_null_for_every_parent_benchmark_and_judged_at_its_own_level:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    names:.qt.qf.exec.benchmarks_parent.parent_names[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    run:{[n;rows;m] .qf.exec.bench_measure[n;rows;m;.qt.qf.exec.benchmarks.rich_params n]};
    / a row of the parent level with no parent_id
    anon:update parent_id:` from rows;
    .qunit.assertEquals[names where not {all null x} each run[;anon;m] each names;`symbol$();"a null parent_id: null for all"];
    / a parent_id that m.parents does not hold
    ghost:update parent_id:`nope from rows;
    .qunit.assertEquals[names where not {all null x} each run[;ghost;m] each names;`symbol$();"a parent absent from m.parents: null for all"];
    / m.parents not given at all
    .qunit.assertEquals[names where not {all null x} each run[;rows;`book`trades#m] each names;`symbol$();"no parents in m: null for all"];
    .qunit.assertEquals[names where not {all null x} each run[;rows;::] each names;`symbol$();"no market at all: null for all"];
    / a parent that is in m.parents is not null for the fill-independent ones, so the nulls above are the parent's absence
    .qunit.assertFalse[any null .qf.exec.bench_arrival_mid[rows;m;::];"with its parent present they are values"];
    / the level gate: a row that is a fill, or a public print, is null for all of them even with a parent_id
    as_fill:update level:`fill from rows;
    as_print:delete level from rows;
    .qunit.assertEquals[names where not {all null x} each run[;as_fill;m] each names;`symbol$();"a fill is not a parent's child"];
    .qunit.assertEquals[names where not {all null x} each run[;as_print;m] each names;`symbol$();"a public print has no parent, whatever it carries"];
    / each row is judged at its own level: a fill-level benchmark prices the fill, the parent-level ones record no level
    placed:update placed_time:.qt.qf.exec.benchmarks.at 0, liquidity:`passive from as_fill;
    .qunit.assertEquals[.qf.exec.bench_judged_at[`queue_wait;placed];3#`fill;"judged at fill"];
    .qunit.assertEquals[.qf.exec.bench_judged_at[`is_total;placed];3#`;"and at no parent level"];
    .qunit.assertEquals[.qf.exec.bench_judged_at[`is_total;rows];3#`parent;"while the parent's own rows are"];
    .qunit.assertEquals[.qf.exec.bench_judged_at[`mid_at_trade;as_print];3#`market;"and a print at market"];
    .qunit.assertEquals[.qf.exec.bench_queue_wait[placed;m;enlist[`expected_wait]!enlist 0D00:00:10];3 5 5f;"the fill benchmark is computed for the same rows"]};

.qt.qf.exec.benchmarks_parent.test_a_t_that_declares_the_parent_level_needs_a_parent_id_column_but_market_rows_do_not:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    .qunit.assertThrows[{[x;m] .qf.exec.bench_arrival_mid[delete parent_id from x;m;::]}[;m];rows;"bench_arrival_mid: t is missing required column(s) parent_id";"a declared parent row without its parent_id"];
    prints:delete level, parent_id from rows;
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[prints;m;::];3#0n;"public prints need none: null, not an error"]};

.qt.qf.exec.benchmarks_parent.test_a_parents_table_that_cannot_be_read_as_one_row_per_parent_is_refused_by_name:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    with:{[m;parents] @[m;`parents;:;parents]};
    run:{[rows;m] .qf.exec.bench_arrival_far[rows;m;::]};
    .qunit.assertThrows[run[rows];with[m;(m`parents),1#m`parents];"bench_arrival_far: m.parents must have one row per parent_id, got several for p1";"a repeated parent_id"];
    .qunit.assertThrows[run[rows];with[m;update side:2 -1 from m`parents];"bench_arrival_far: m.parents: side must be 1 or -1, got 1 other";"a side that is not 1 or -1"];
    .qunit.assertThrows[run[rows];with[m;update start_time:.qt.qf.exec.benchmarks.at 80 10 from m`parents];"bench_arrival_far: m.parents has 1 parent(s) whose start_time is after its end_time";"a window that ends before it starts"];
    .qunit.assertThrows[run[rows];with[m;update side:-1 1 from m`parents];"bench_arrival_far: 3 child row(s) trade the other side from their parent*";"a child on the other side of its parent"];
    .qunit.assertThrows[run[rows];with[m;`parent_id`side`end_time#m`parents];"bench_arrival_far: m.parents is missing required column(s) start_time";"a parents table without the column the benchmark reads"];
    .qunit.assertThrows[run[rows];enlist[`parents]!enlist 5;"bench_arrival_far: m.parents must be a table";"parents that is not a table"];
    / a column the benchmark does not read need not be there
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[rows;with[m;`parent_id`start_time#m`parents];::];3#1.1010;"arrival_mid reads start_time only"];
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[rows;with[m;`parent_id`start_time#m`parents];enlist[`lag]!enlist 0D00:00:00];3#1.1010;"and a lag of nothing is no lag"]};

.qt.qf.exec.benchmarks_parent.test_the_parent_benchmarks_are_registered_at_the_parent_level_with_their_inputs:{[t]
    reg:.qf.exec.bench_measures;
    names:.qt.qf.exec.benchmarks_parent.parent_names[];
    .qunit.assertEquals[asc names;asc `arrival_mid`decision_price`delay_cost`arrival_far`arrival_near`arrival_micro`interval_vwap`interval_twap`pov_price`interval_median`end_mid`is_delay`is_timing`is_impact`is_opportunity`is_total`perm_impact`temp_impact`ac_gap`missed_fill;"the 20 parent-level benchmarks"];
    flat:0!reg;
    needs:(flat where `parent=flat`level)`needs;
    .qunit.assertTrue[all {`t.parent_id in x} each needs;"every one reads the parent_id of the row"];
    .qunit.assertTrue[all {any (string each x) like "parents.*"} each needs;"and a column of the parent"];
    .qunit.assertEquals[(reg`arrival_mid)`kind;`price;"a reference price is a price"];
    .qunit.assertEquals[(reg`is_total)`unit;`bps;"a shortfall is a cost in bps"];
    .qunit.assertEquals[(reg`pov_price)`defaults;enlist[`rate]!enlist 0n;"the participation rate is the caller's"]};

.qt.qf.exec.benchmarks_parent.test_a_parent_with_a_null_start_or_end_is_null_not_the_whole_tape_and_not_refused:{[t]
    / #3200: a null start_time is the smallest time, so the interval benchmarks read the whole tape (2.74, not null), and
    / a null end_time was refused as a start after its end. The parent rule: a parent whose time is null is null.
    rows:([] time:enlist 2026.09.17D10:00:30.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1; level:enlist `parent; parent_id:enlist `p1);
    tape:([] time:2026.09.17D10:00:10.000000000 2026.09.17D10:00:20.000000000 2026.09.17D10:05:00.000000000; sym:3#`EURUSD; price:1.1 1.2 9f; size:1e6 3e6 1e6);
    book:([] time:2026.09.17D10:00:00.000000000 2026.09.17D10:00:40.000000000; sym:2#`EURUSD; mid:1.1 1.2);
    no_start:([] parent_id:enlist `p1; side:enlist 1; start_time:enlist 0Np; end_time:enlist 2026.09.17D11:00:00.000000000; total_qty:enlist 1e6);
    no_end:update start_time:2026.09.17D10:00:00.000000000, end_time:0Np from no_start;
    rate:enlist[`rate]!enlist 0.25;
    {[rows;tape;book;rate;par;what]
        m:`trades`book`parents!(tape;book;par);
        .qunit.assertTrue[null first .qf.exec.bench_interval_vwap[rows;m;::];"interval_vwap: ",what];
        .qunit.assertTrue[null first .qf.exec.bench_interval_median[rows;m;::];"interval_median: ",what];
        .qunit.assertTrue[null first .qf.exec.bench_pov_price[rows;m;rate];"pov_price: ",what];
        .qunit.assertTrue[null first .qf.exec.bench_interval_twap[rows;m;::];"interval_twap: ",what]
        }[rows;tape;book;rate]'[(no_start;no_end);("a null start";"a null end")];
    / a start after its end is still refused
    late:update start_time:2026.09.17D10:02:00.000000000, end_time:2026.09.17D10:01:00.000000000 from no_start;
    .qunit.assertThrows[{[a] .qf.exec.bench_interval_vwap[a 0;`trades`parents!(a 1;a 2);::]};(rows;tape;late);"bench_interval_vwap: m.parents has 1 parent(s) whose start_time is after its end_time";"an inverted window"]};

/ #3266: interval_median read the tape's size without declaring it, so a tape
/ without one threw 'length; size is a need now, and the prints are the VWAP's.
.qt.qf.exec.benchmarks_parent.test_the_interval_median_declares_the_size_it_reads:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    .qunit.assertTrue[`trades.size in (.qf.exec.bench_measures`interval_median)`needs;"declared"];
    .qunit.assertThrows[.qf.exec.bench_interval_median[rows;;::];@[m;`trades;:;delete size from m`trades];
        "bench_interval_median: m.trades is missing required column(s) size*";"a tape without size is refused by name"]};

/ A book whose mid is 0 is no mid (mid_at_trade nulls it): the parents' reference prices are null, not a price of 0.
.qt.qf.exec.benchmarks_parent.test_a_zero_mid_at_the_parents_start_is_no_reference_price:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    m[`book]:update mid:0f from m[`book] where time=.qt.qf.exec.benchmarks.at 10;
    .qunit.assertEquals[.qf.exec.bench_arrival_mid[rows;m;::];(count rows)#0n;"arrival_mid is null, not 0"];
    .qunit.assertEquals[.qf.exec.bench_delay_cost[rows;m;::];(count rows)#0n;"delay_cost is null, not -10000 bps"];
    .qunit.assertEquals[.qf.exec.bench_is_delay[rows;m;::];(count rows)#0n;"is_delay is null"]};

/ interval_twap skips a book with a zero mid, as it skips one with a null mid.
.qt.qf.exec.benchmarks_parent.test_interval_twap_skips_a_zero_mid_book:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    zeroed:@[m;`book;{update mid:0f from x where time=.qt.qf.exec.benchmarks.at 30}];
    nulled:@[m;`book;{update mid:0n from x where time=.qt.qf.exec.benchmarks.at 30}];
    .qunit.assertEquals[.qf.exec.bench_interval_twap[rows;zeroed;::];.qf.exec.bench_interval_twap[rows;nulled;::];"a zero mid is read as a null one"]};

/ A zero mid at one of a parent's fills is no mid (#3538, as mid_at_trade has it): the parent's average mid is null, not
/ a zero dragged into the average.
.qt.qf.exec.benchmarks_parent.test_a_zero_mid_at_a_fill_leaves_the_parents_average_mid_null:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    q:`lag`max_age!(0D;0D00:00:05);
    .qunit.assertFalse[any null (.qf.exec.bench_parent_fills[rows;m;q])`avg_mid;"a book with a real mid at every fill"];
    zeroed:@[m;`book;{update mid:0f from x where time=.qt.qf.exec.benchmarks.at[30]}];
    got:(.qf.exec.bench_parent_fills[rows;zeroed;q])`avg_mid;
    .qunit.assertTrue[all null 2#got;"p1's fills: one has a zero mid, so no average"];
    .qunit.assertFalse[null last got;"p2's single fill is untouched"]};
