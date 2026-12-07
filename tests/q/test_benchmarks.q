// test_benchmarks.q - tests for src/execution/benchmarks.q: the registry, the dispatcher, the params resolver, the
// levels, the one cost function and the shared blocks every execution benchmark uses (#3067). The benchmarks' own values
// are in test_benchmarks_market.q, test_benchmarks_venues.q and test_benchmarks_cost.q; the fixtures below are shared.

/ The instant `s` seconds after 10:00:00 on 2026.09.17 (s a long or a vector of them).
.qt.qf.exec.benchmarks.at:{[s] 2026.09.17D10:00:00.000000000+1000000000*`long$s}

/ Trades of EURUSD on venue a, `secs` seconds after 10:00:00.
.qt.qf.exec.benchmarks.rows:{[secs;prices;sizes;sides]
    secs:(),secs;
    ([] time:.qt.qf.exec.benchmarks.at secs; sym:(count secs)#`EURUSD; venue:(count secs)#`a; price:`float$(),prices; size:`float$(),sizes; side:`long$(),sides)}

/ One trade of EURUSD on venue a.
.qt.qf.exec.benchmarks.trade:{[sec;price;size;side] .qt.qf.exec.benchmarks.rows[enlist sec;enlist price;enlist size;enlist side]}

/ A tape of EURUSD on venue a (the public trades), `secs` seconds after 10:00:00.
.qt.qf.exec.benchmarks.tape:{[secs;prices;sizes] .qt.qf.exec.benchmarks.rows[secs;prices;sizes;(count secs)#1]}

/ A book stream of EURUSD, one row per second given, with a bid and an ask half a pip either side of the mid.
.qt.qf.exec.benchmarks.book:{[secs;mids]
    secs:(),secs;
    mids:`float$(),mids;
    ([] time:.qt.qf.exec.benchmarks.at secs; sym:(count secs)#`EURUSD; mid:mids; bid:mids-0.00005; ask:mids+0.00005)}

/ A richer market every benchmark can run on: 20 public trades a second apart, books of two venues every 5 seconds,
/ one trade on the next day, and a segment for every public trade, stamped when the trade is (a segment stamped
/ later is not known to a trade judged before it, #3145).
.qt.qf.exec.benchmarks.rich_market:{[]
    n:20;
    steps:(til n) mod 5;
    tape:([] time:.qt.qf.exec.benchmarks.at til n; sym:n#`EURUSD; venue:n#`a; price:1.1+0.0001*steps; size:1000000f*1+(til n) mod 3; side:n#1 -1; fill_id:`$"f",/:string til n);
    tape,:([] time:enlist 2026.09.18D00:00:02.000000000; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.2; size:enlist 1000000f; side:enlist 1; fill_id:enlist `next_day);
    secs:0 5 10 15 20 25;
    book:raze {[secs;v] ([] time:.qt.qf.exec.benchmarks.at secs; sym:(count secs)#`EURUSD; venue:(count secs)#v; mid:1.1+0.0001*(til count secs) mod 3; bid:(count secs)#0n; ask:(count secs)#0n; bid_size:(count secs)#100f; ask_size:(count secs)#300f)}[secs] each `a`b;
    book:update bid:mid-0.00005, ask:mid+0.00005 from book;
    segments:([] time:tape`time; sym:(count tape)#`EURUSD; venue:(count tape)#`a; fill_id:tape`fill_id; segment:(count tape)#1 2);
    parents:([] parent_id:enlist `p1; side:enlist 1; decision_time:enlist .qt.qf.exec.benchmarks.at 0; start_time:enlist .qt.qf.exec.benchmarks.at 5; end_time:enlist .qt.qf.exec.benchmarks.at 15; total_qty:enlist 5e6; limit_price:enlist 1.2);
    `book`trades`segments`parents!(book;tape;segments;parents)}

/ The trades the rich market is judged with: three of its own public trades, with the id the segments carry.
.qt.qf.exec.benchmarks.rich_trades:{[]
    tape:(.qt.qf.exec.benchmarks.rich_market[])`trades;
    select from tape where i in 10 12 14}

/ The params that make a benchmark run on the rich market, by name.
.qt.qf.exec.benchmarks.rich_params:{[name]
    $[name=`bucket_vwap; enlist[`bucket]!enlist 3e6;
      name=`fixing; enlist[`fixing]!enlist 0D10:00:05;
      name=`reversion; enlist[`horizons]!enlist 0D00:00:01 0D00:00:03;
      name=`sqrt_impact; `coef`sigma!(1f;0.004);
      name=`vol_norm_cost; enlist[`sigma]!enlist 0.0005;
      name in `peer_flow`segment_flow; enlist[`min_peers]!enlist 1;
      name=`pretrade_cost; `params`sigma`volume!(`intercept`spread`impact!0.3 0.5 1f;0.004;1e8);
      name=`queue_wait; enlist[`expected_wait]!enlist 0D00:00:10;
      name=`pov_price; enlist[`rate]!enlist 0.5;
      name=`ac_gap; `risk_aversion`sigma`eta!(1000f;0.004;0.002);
      (::)]}

/ A scenario for the parent level, worked by hand in test_benchmarks_parent.q and test_benchmarks_shortfall.q. Two parents
/ of EURUSD working from second 10 to second 70, decided at second 0: p1 buys 1e6 and is filled 8e5 (4e5 at second 30,
/ 1.1025, and 4e5 at second 50, 1.1035); p2 sells 5e5 and is filled in full (5e5 at second 50, 1.1020). The books step the
/ mid 1.1000 (0), 1.1010 (10), 1.1020 (30), 1.1030 (50), 1.1040 (70), 1.1100 (370) with a half-pip either side and 100
/ against 300 of size; the tape has six public prints, four of them (15, 25, 45, 70) inside the window.
.qt.qf.exec.benchmarks.parent_market:{[]
    secs:0 10 30 50 70 370;
    mids:1.1000 1.1010 1.1020 1.1030 1.1040 1.1100;
    book:([] time:.qt.qf.exec.benchmarks.at secs; sym:(count secs)#`EURUSD; mid:mids; bid:mids-0.00005; ask:mids+0.00005; bid_size:(count secs)#100f; ask_size:(count secs)#300f);
    tape:.qt.qf.exec.benchmarks.rows[5 15 25 45 70 80;1.0999 1.1005 1.1015 1.1025 1.1045 1.2;1e6 1e6 3e6 2e6 2e6 1e6;6#1];
    parents:([] parent_id:`p1`p2; side:1 -1; decision_time:.qt.qf.exec.benchmarks.at 0 0; start_time:.qt.qf.exec.benchmarks.at 10 10; end_time:.qt.qf.exec.benchmarks.at 70 70; total_qty:1e6 5e5; limit_price:1.2 1.0);
    `book`trades`parents!(book;tape;parents)}

/ The children of those parents: the fills, at the level parent.
.qt.qf.exec.benchmarks.parent_fills:{[]
    update level:`parent, parent_id:`p1`p1`p2 from .qt.qf.exec.benchmarks.rows[30 50 50;1.1025 1.1035 1.1020;4e5 4e5 5e5;1 1 -1]}

/ ---- the registry ----

.qt.qf.exec.benchmarks.test_the_registry_holds_the_declared_columns_and_the_market_benchmarks:{[t]
    .qunit.assertEquals[cols .qf.exec.bench_measures;`name`level`needs`defaults`unit`kind`fn;"the declared columns"];
    want:`prev_trade`mid_at_trade`session_vwap`bucket_vwap`fixing`reversion`next_open`spread_capture`sqrt_impact`vol_norm_cost,
         `best_venue`consolidated_mid`peer_flow`segment_flow;
    .qunit.assertEquals[14;count want;"the list names the 14 market-level benchmarks"];
    reg:0!.qf.exec.bench_measures;
    .qunit.assertEquals[asc want;asc (reg where `market=reg`level)`name;"the market level is exactly those, and no other"];
    .qunit.assertEquals[asc `pretrade_cost`queue_wait`queue_drift;asc (reg where `fill=reg`level)`name;"the fill level (phase 2)"];
    .qunit.assertEquals[20;count reg where `parent=reg`level;"the parent level (phase 3)"];
    .qunit.assertEquals[distinct reg`level;`market`fill`parent;"every level is held"]};

.qt.qf.exec.benchmarks.test_every_registry_row_is_consistent:{[t]
    names:(key .qf.exec.bench_measures)`name;
    problems:names!.qf.exec.bench_problems each names;
    .qunit.assertEquals[where 0<count each problems;`symbol$();"no row has a missing fn, a need outside the vocabulary, a bad level/kind/unit"];
    reg:0!.qf.exec.bench_measures;
    .qunit.assertEquals[reg`fn;`$".qf.exec.bench_",/:string names;"the fn of a benchmark is .qf.exec.bench_<name>"];
    .qunit.assertTrue[all (reg`level) in .qf.exec.bench_levels;"every level is allowed"];
    .qunit.assertTrue[all (reg`unit) in .qf.exec.bench_units;"every unit is allowed"];
    .qunit.assertTrue[all (reg`kind) in .qf.exec.bench_kinds;"every kind is allowed"];
    .qunit.assertTrue[all {all x in .qf.exec.bench_columns} each reg`needs;"every need is in the vocabulary"];
    .qunit.assertTrue[all {(11h=type key x) or 0=count x} each reg`defaults;"every defaults dictionary is keyed by symbols"];
    / a price benchmark is in price, a cost benchmark in bps, a ratio or a sigma
    .qunit.assertEquals[distinct (reg`unit) where `price=reg`kind;enlist `price;"a price benchmark returns a price"];
    .qunit.assertTrue[all (distinct (reg`unit) where `cost=reg`kind) in `bps`ratio`sigma;"a cost benchmark returns a cost, a ratio or a sigma"]};

.qt.qf.exec.benchmarks.test_the_needs_vocabulary_is_each_input_qualified_by_its_name:{[t]
    .qunit.assertTrue[`t.price in .qf.exec.bench_columns;"a column of the trades judged"];
    .qunit.assertTrue[`book.mid in .qf.exec.bench_columns;"a column of the book"];
    .qunit.assertTrue[`segments.segment in .qf.exec.bench_columns;"a column of the segments"];
    .qunit.assertFalse[`price in .qf.exec.bench_columns;"never a bare name"];
    .qunit.assertEquals[.qf.exec.bench_needed[.qf.exec.bench_row[`test;`peer_flow];`trades];`time`sym`price`size`side;"a row's needs of one input"];
    .qunit.assertEquals[.qf.exec.bench_needed[.qf.exec.bench_row[`test;`peer_flow];`book];`symbol$();"none of an input it does not read"]};

.qt.qf.exec.benchmarks.test_the_registry_refuses_a_row_of_the_wrong_shape:{[t]
    / each case is the one valid spec with one field replaced; the argument is the (field; value) pair
    bad:{[kv]
        ok:`name`level`needs`defaults`unit`kind!(`shape_eg;`market;`book.time`book.mid;()!();`price;`price);
        .qf.exec.bench_register ok,enlist[kv 0]!enlist kv 1};
    .qunit.assertThrows[bad;(`level;`desk);"bench_register: shape_eg: level must be one of*";"an unknown level"];
    .qunit.assertThrows[bad;(`kind;`oracle);"bench_register: shape_eg: kind must be one of*";"an unknown kind"];
    .qunit.assertThrows[bad;(`unit;`pips);"bench_register: shape_eg: unit must be one of*";"an unknown unit"];
    .qunit.assertThrows[bad;(`unit;`bps);"bench_register: shape_eg: a price benchmark's unit is price";"a price in bps"];
    .qunit.assertThrows[bad;(`kind;`cost);"bench_register: shape_eg: a cost benchmark's unit is bps, ratio or sigma";"a cost in price"];
    .qunit.assertThrows[bad;(`needs;`book.time`book.vwap);"bench_register: shape_eg: needs outside the vocabulary: book.vwap";"a column outside the vocabulary"];
    .qunit.assertThrows[bad;(`needs;`time`mid);"bench_register: shape_eg: needs outside the vocabulary: time, mid";"a need that is not qualified"];
    .qunit.assertThrows[bad;(`defaults;`a`b);"bench_register: shape_eg: defaults must be a dictionary";"defaults that are not a dictionary"];
    .qunit.assertThrows[{.qf.exec.bench_register enlist[`name]!enlist `x};();"bench_register: spec lacks*";"a spec with fields missing"];
    .qunit.assertThrows[{.qf.exec.bench_register 5};();"bench_register: spec must be a dictionary";"not a dictionary"];
    .qunit.assertFalse[`shape_eg in (key .qf.exec.bench_measures)`name;"nothing refused was added"]};

.qt.qf.exec.benchmarks.test_a_registration_is_idempotent_and_leaves_the_registry_as_it_was:{[t]
    saved:.qf.exec.bench_measures;
    spec:`name`level`needs`defaults`unit`kind!(`prev_trade;`market;`trades.time`trades.sym`trades.venue`trades.price;`max_age`same_venue!(.qf.mkt.reference_max_age;0b);`price;`price);
    .qf.exec.bench_register spec;
    .qunit.assertEquals[.qf.exec.bench_measures;saved;"registering a row again changes nothing"]};

/ ---- the dispatcher and the params resolver ----

.qt.qf.exec.benchmarks.test_the_dispatcher_refuses_an_unknown_benchmark_by_name:{[t]
    .qunit.assertThrows[{.qf.exec.bench_measure[`nope;.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];::;::]};();"bench_measure: unknown benchmark `nope - registered: *";"an unknown benchmark"]};

.qt.qf.exec.benchmarks.test_a_trade_table_lacking_a_column_or_with_a_bad_side_or_level_is_refused_by_name:{[t]
    one:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    .qunit.assertThrows[{.qf.exec.bench_measure[`mid_at_trade;([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD);::;::]};();"bench_mid_at_trade: t is missing required column(s) venue, price, size, side";"a thin t"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;::]};1 2 3;"bench_mid_at_trade: t must be a table";"not a table"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;::]};update side:2 from one;"bench_mid_at_trade: side must be 1 or -1, got 1 other";"a side that is not 1 or -1"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;::]};update level:`desk from one;"bench_mid_at_trade: t level must be one of market, fill, parent, got desk";"a level outside the vocabulary"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`segment_flow;x;::;::]};one;"bench_segment_flow: t is missing required column(s) fill_id";"a benchmark that reads the trade's id says so"]};

.qt.qf.exec.benchmarks.test_a_market_input_with_a_wrong_shape_is_refused_by_name_but_an_absent_one_is_not:{[t]
    one:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;enlist[`book]!enlist ([] time:enlist 2026.09.17D10:00:00.000000000; sym:enlist `EURUSD);::]};one;"bench_mid_at_trade: m.book is missing required column(s) mid";"a book without a mid"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;enlist[`tape]!enlist 1;::]};one;"bench_mid_at_trade: m has unknown input(s) tape - known: book, trades, segments, parents";"an input m does not know"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;enlist[`book]!enlist 1 2 3;::]};one;"bench_mid_at_trade: m.book must be a table";"an input that is not a table"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;5;::]};one;"bench_mid_at_trade: m must be (::) or a dictionary of book, trades, segments, parents";"an m that is not a dictionary"];
    .qunit.assertEquals[.qf.exec.bench_measure[`mid_at_trade;one;::;::];enlist 0n;"no m at all is absent data: a null"];
    .qunit.assertEquals[.qf.exec.bench_measure[`mid_at_trade;one;()!();::];enlist 0n;"so is an empty dictionary"];
    .qunit.assertEquals[.qf.exec.bench_measure[`mid_at_trade;one;enlist[`book]!enlist 0#.qt.qf.exec.benchmarks.book[0;1.1];::];enlist 0n;"and an empty book"];
    .qunit.assertEquals[.qf.exec.bench_measure[`mid_at_trade;one;enlist[`trades]!enlist .qt.qf.exec.benchmarks.tape[0;1.1;1e6];::];enlist 0n;"a trades input a benchmark does not read is ignored"]};

.qt.qf.exec.benchmarks.test_the_dispatcher_refuses_an_unknown_or_ill_typed_param_by_name:{[t]
    one:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;enlist[`max_agee]!enlist 0D00:00:01]};one;"bench_mid_at_trade: unknown option(s) max_agee*";"a misspelt param"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;enlist[`max_age]!enlist 5f]};one;"bench_mid_at_trade: param max_age has the wrong type*";"a max_age that is not a timespan"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;5]};one;"bench_mid_at_trade: opts must be (::) for the defaults, or a dictionary of*";"params that are not a dictionary"];
    .qunit.assertThrows[{[x] .qf.exec.bench_mid_at_trade[x;::;enlist[`bandwidth]!enlist 3]};one;"bench_mid_at_trade: unknown option(s) bandwidth*";"a direct call is held to it too"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;enlist[`max_age]!enlist 0D]};one;"bench_mid_at_trade: param max_age must be a positive timespan";"a zero max_age"];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;enlist[`lag]!enlist -0D00:00:01]};one;"bench_mid_at_trade: param lag must be a timespan, zero or more";"a negative lag"]};

.qt.qf.exec.benchmarks.test_defaults_are_laid_under_the_callers_params_and_any_numeric_fits_a_numeric_default:{[t]
    one:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    m:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[0;1.1];
    .qunit.assertEquals[.qf.exec.bench_measure[`mid_at_trade;one;m;::];.qf.exec.bench_measure[`mid_at_trade;one;m;()!()];"(::) and an empty dictionary are the defaults"];
    q:.qf.exec.bench_params[`mid_at_trade;one;m;enlist[`lag]!enlist 0D00:00:01];
    .qunit.assertEquals[q`lag;0D00:00:01;"the caller's value"];
    .qunit.assertEquals[q`max_age;.qf.mkt.reference_max_age;"the default under it"];
    .qunit.assertEquals[count .qf.exec.bench_measure[`sqrt_impact;one;::;`coef`sigma`volume!(1;1i;100000000)];1;"a long, an int and a long stand for numeric defaults"]};

.qt.qf.exec.benchmarks.test_the_dispatcher_and_a_direct_call_agree_and_every_benchmark_returns_one_float_per_trade:{[t]
    names:(key .qf.exec.bench_measures)`name;
    m:.qt.qf.exec.benchmarks.rich_market[];
    trades:.qt.qf.exec.benchmarks.rich_trades[];
    via:{[n;trades;m] .qf.exec.bench_measure[n;trades;m;.qt.qf.exec.benchmarks.rich_params n]}[;trades;m] each names;
    direct:{[n;trades;m] value[(.qf.exec.bench_measures n)`fn][trades;m;.qt.qf.exec.benchmarks.rich_params n]}[;trades;m] each names;
    .qunit.assertEquals[via;direct;"the dispatcher and a direct call agree"];
    .qunit.assertEquals[distinct type each via;enlist 9h;"a float vector each"];
    .qunit.assertEquals[distinct count each via;enlist 3;"one value per trade"];
    is_market:`market=(0!.qf.exec.bench_measures)`level;
    .qunit.assertEquals[names where is_market and {any null x} each via;`symbol$();"no market-level benchmark is null on a market that supports it"];
    .qunit.assertTrue[all {all null x} each via where not is_market;"a fill or a parent benchmark is null for a row that is a public print"]};

.qt.qf.exec.benchmarks.test_a_trade_is_judged_alone_the_same_whatever_else_is_in_the_batch:{[t]
    names:(key .qf.exec.bench_measures)`name;
    m:.qt.qf.exec.benchmarks.rich_market[];
    trades:.qt.qf.exec.benchmarks.rich_trades[];
    batch:{[n;trades;m] .qf.exec.bench_measure[n;trades;m;.qt.qf.exec.benchmarks.rich_params n]}[;trades;m] each names;
    alone:{[n;trades;m] raze {[n;m;r] .qf.exec.bench_measure[n;enlist r;m;.qt.qf.exec.benchmarks.rich_params n]}[n;m] each trades}[;trades;m] each names;
    .qunit.assertEquals[batch;alone;"one at a time, the same values as in a batch"];
    reversed:{[n;trades;m] .qf.exec.bench_measure[n;reverse trades;m;.qt.qf.exec.benchmarks.rich_params n]}[;trades;m] each names;
    .qunit.assertEquals[reversed;reverse each batch;"reordering the trades reorders the values"]};

.qt.qf.exec.benchmarks.test_with_no_trades_every_benchmark_returns_an_empty_float_vector_and_with_no_market_every_input_is_null:{[t]
    names:(key .qf.exec.bench_measures)`name;
    empty:0#.qt.qf.exec.benchmarks.rich_trades[];
    r:{[n;e] .qf.exec.bench_measure[n;e;(.qt.qf.exec.benchmarks.rich_market[]);.qt.qf.exec.benchmarks.rich_params n]}[;empty] each names;
    .qunit.assertEquals[distinct type each r;enlist 9h;"a float vector each"];
    .qunit.assertEquals[distinct count each r;enlist 0;"an empty one"];
    trades:.qt.qf.exec.benchmarks.rich_trades[];
    / with no market a benchmark has nothing to read: every one is null - sqrt_impact too, its volume being the tape's
    bare:{[n;x] .qf.exec.bench_measure[n;x;::;.qt.qf.exec.benchmarks.rich_params n]}[;trades] each names;
    .qunit.assertEquals[names where {not all null x} each bare;`symbol$();"nothing absent is guessed"];
    .qunit.assertEquals[distinct count each bare;enlist 3;"still one per trade"]};

/ ---- the cost: one function, one sign ----

.qt.qf.exec.benchmarks.test_a_cost_is_positive_when_it_went_against_the_trader_whichever_the_side:{[t]
    / buy at 1.1002 against 1.1: 1e4*(1.1002-1.1)/1.1 = 1.8181818 bps worse
    .qt.support.assertApprox[.qf.exec.bench_cost[1 -1;1.1002 1.0998;1.1 1.1];2#1.818181818;1e-6;"a buyer who paid up, a seller who gave down: the same cost"];
    / a buyer who paid less than the benchmark, a seller who got more: negative, better than the benchmark
    .qt.support.assertApprox[.qf.exec.bench_cost[1 -1;1.0998 1.1002;1.1 1.1];2#-1.818181818;1e-6;"better than the benchmark is negative"];
    .qunit.assertEquals[.qf.exec.bench_cost[1 -1;1.1 1.1;1.1 1.1];0 0f;"at the benchmark, nothing"];
    .qunit.assertTrue[all null .qf.exec.bench_cost[1 -1;1.1 1.1;0n 0f];"a null or zero benchmark gives a null, never infinity"];
    .qunit.assertTrue[null .qf.exec.bench_cost[1;0n;1.1];"a null price is a null cost"]};

.qt.qf.exec.benchmarks.test_a_price_benchmark_is_a_cost_only_through_bench_cost_vs:{[t]
    one:.qt.qf.exec.benchmarks.trade[1;1.1002;1e6;1];
    m:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[0;1.1];
    .qunit.assertEquals[.qf.exec.bench_measure[`mid_at_trade;one;m;::];enlist 1.1;"the benchmark is the price"];
    .qt.support.assertApprox[.qf.exec.bench_cost_vs[`mid_at_trade;one;m;(::)];enlist 1.818181818;1e-6;"and the cost is bench_cost of it"];
    sell:.qt.qf.exec.benchmarks.trade[1;1.0998;1e6;-1];
    .qt.support.assertApprox[.qf.exec.bench_cost_vs[`mid_at_trade;sell;m;(::)];enlist 1.818181818;1e-6;"a seller below the mid pays the same"];
    .qunit.assertTrue[null first .qf.exec.bench_cost_vs[`mid_at_trade;one;(::);(::)];"a null benchmark is a null cost"];
    .qunit.assertThrows[{[x] .qf.exec.bench_cost_vs[`spread_capture;x;::;::]};one;"bench_cost_vs: spread_capture is not a price benchmark - its kind is cost";"a cost benchmark is not converted twice"];
    .qunit.assertThrows[{[x] .qf.exec.bench_cost_vs[`nope;x;::;::]};one;"bench_cost_vs: unknown benchmark `nope*";"an unknown name"]};

/ ---- levels ----

.qt.qf.exec.benchmarks.test_a_row_carries_the_level_it_declares_market_when_it_declares_none:{[t]
    two:.qt.qf.exec.benchmarks.rows[0 1;1.1 1.2;1e6 1e6;1 -1];
    .qunit.assertEquals[.qf.exec.bench_row_level two;`market`market;"no level column: market"];
    .qunit.assertEquals[.qf.exec.bench_row_level update level:`fill`parent from two;`fill`parent;"the column when there is one"];
    .qunit.assertEquals[.qf.exec.bench_judged_at[`mid_at_trade;update level:`fill`parent from two];`market`market;"a market benchmark is judged at market on any row"];
    .qunit.assertEquals[.qf.exec.bench_levels;`market`fill`parent;"the vocabulary, lowest first"]};

.qt.qf.exec.benchmarks.test_a_benchmark_above_a_rows_level_is_null_for_that_row_and_records_no_level:{[t]
    saved:.qf.exec.bench_measures;
    .qf.exec.bench_register `name`level`needs`defaults`unit`kind!(`level_eg;`fill;`book.time;()!();`price;`price);
    rows:update level:`market`fill`parent from .qt.qf.exec.benchmarks.rows[0 1 2;1.1 1.2 1.3;1e6 1e6 1e6;1 1 1];
    finished:.qf.exec.bench_finish[`level_eg;rows;1.5 2.5 3.5];
    judged:.qf.exec.bench_judged_at[`level_eg;rows];
    `.qf.exec.bench_measures set saved;
    .qunit.assertTrue[null first finished;"a market row cannot be judged against a fill-level benchmark"];
    .qunit.assertEquals[1_ finished;2.5 3.5;"a fill row and a parent row can"];
    .qunit.assertEquals[judged;``fill`fill;"the level a row was judged at; none where it was not"];
    .qunit.assertEquals[.qf.exec.bench_level_rank`parent;2;"a parent knows the most"]};

.qt.qf.exec.benchmarks.test_a_benchmark_that_returns_the_wrong_count_is_refused:{[t]
    .qunit.assertThrows[{.qf.exec.bench_finish[`mid_at_trade;.qt.qf.exec.benchmarks.rows[0 1;1.1 1.2;1e6 1e6;1 1];1.1]};();"bench_mid_at_trade: returned 1 values for 2 trades";"one value for two trades"]};

/ ---- the shared blocks ----

.qt.qf.exec.benchmarks.test_the_as_of_read_is_the_latest_row_at_or_before_and_null_when_stale_or_absent:{[t]
    refs:([] time:.qt.qf.exec.benchmarks.at 0 4; sym:2#`EURUSD; mid:1.1 1.2);
    rows:.qt.qf.exec.benchmarks.rows[0 3 4 5 20;5#1.1;5#1e6;5#1];
    r:(.qf.exec.bench_asof[rows;refs;enlist `sym;rows`time;enlist `mid;0D00:00:05])`mid;
    / at 0: 1.1 (exactly at); at 3: 1.1 (3s old); at 4: 1.2 (exactly at); at 5: 1.2; at 20: the 4s row is 16s old, stale
    .qunit.assertEquals[r;1.1 1.1 1.2 1.2 0n;"the prevailing row, null when older than max_age"];
    .qunit.assertEquals[(.qf.exec.bench_asof[rows;refs;enlist `sym;rows`time;enlist `mid;0Nn])`mid;1.1 1.1 1.2 1.2 1.2;"a null max_age is no limit"];
    other:update sym:`GBPUSD from rows;
    .qunit.assertTrue[all null (.qf.exec.bench_asof[other;refs;enlist `sym;other`time;enlist `mid;0Nn])`mid;"another instrument's book is not this one's"];
    .qunit.assertTrue[all null (.qf.exec.bench_asof[rows;0#refs;enlist `sym;rows`time;enlist `mid;0Nn])`mid;"no rows, no value"]};

.qt.qf.exec.benchmarks.test_the_group_key_is_one_symbol_per_row_of_the_columns:{[t]
    .qunit.assertEquals[.qf.exec.bench_group_key (`a`b;1 2);`$("a|1";"b|2");"a symbol and a long"];
    .qunit.assertEquals[.qf.exec.bench_group_key (`a`b;(`x;7));`$("a|x";"b|7");"a general column: the id of a fill may be a symbol or a number"];
    .qunit.assertEquals[.qf.exec.bench_group_key (enlist `a;enlist 2026.09.17);enlist `$"a|2026.09.17";"a date"]};

.qt.qf.exec.benchmarks.test_a_peer_vwap_is_over_the_window_strictly_before_the_query_and_by_key:{[t]
    tape:.qt.qf.exec.benchmarks.tape[0 1 2 3;1 2 3 9f;1 3 1 1f];
    key_of:`x`x`x`y;
    / the query at second 3, window 3s: the trades of key x at seconds 0 1 2 (the one at 3 is another key, and none at 3 is its own)
    r:.qf.exec.bench_peer_vwap[key_of;tape;enlist `x;enlist .qt.qf.exec.benchmarks.at 3;0D00:00:03];
    / (1*1 + 2*3 + 3*1) / (1+3+1) = 10/5 = 2
    .qunit.assertEquals[(r`vwap;r`peers);(enlist 2f;enlist 3);"size-weighted over three peers"];
    / window 2s reaches back to second 1: trades at 1 and 2: (2*3+3*1)/4 = 2.25
    r:.qf.exec.bench_peer_vwap[key_of;tape;enlist `x;enlist .qt.qf.exec.benchmarks.at 3;0D00:00:02];
    .qunit.assertEquals[(r`vwap;r`peers);(enlist 2.25;enlist 2);"the window's start is inclusive"];
    / a query AT the time of a trade does not count that trade
    r:.qf.exec.bench_peer_vwap[key_of;tape;enlist `x;enlist .qt.qf.exec.benchmarks.at 1;0D00:00:03];
    .qunit.assertEquals[(r`vwap;r`peers);(enlist 1f;enlist 1);"strictly before: only the trade at second 0"];
    r:.qf.exec.bench_peer_vwap[key_of;tape;enlist `z;enlist .qt.qf.exec.benchmarks.at 3;0D00:00:03];
    .qunit.assertTrue[null first r`vwap;"a key with no tape has no peers"];
    .qunit.assertEquals[first r`peers;0;"zero of them"]};

/ #3102 item 29: one grouping of the tape serves every key, interleaved keys included.
.qt.qf.exec.benchmarks.test_peer_vwap_and_volume_clock_group_interleaved_keys_once:{[t]
    tape:.qt.qf.exec.benchmarks.tape[0 1 2 3 4;1 2 3 4 5f;1 3 1 2 4f];
    tape:update sym:`x`y`x`y`x from tape;
    key_of:tape`sym;
    r:.qf.exec.bench_peer_vwap[key_of;tape;`y`x`z`x;.qt.qf.exec.benchmarks.at each 4 4 4 2;0D00:00:10];
    / y has trades at seconds 1 and 3 (prices 2 4, sizes 3 2); x at 0 2 4 (1 3 5, sizes 1 1 4), only 0 and 2 before second 4
    .qunit.assertEquals[r`peers;2 2 0 1;"peers per query, whatever the key's position"];
    .qunit.assertEquals[r`vwap;2.8 2f,0n,1f;"vwap per query, null for the key with no tape"];
    c:.qf.exec.bench_volume_clock[tape;`y`x`z;.qt.qf.exec.benchmarks.at each 4 4 4];
    .qunit.assertEquals[c 0;0 0 1 3 2f;"volume before each tape trade, within its own key"];
    .qunit.assertEquals[c 1;5 2f,0n;"volume before each query, null for the key with no tape"]};

.qt.qf.exec.benchmarks.test_the_group_key_joins_a_string_column_and_nothing_else:{[t]
    .qunit.assertEquals[.qf.exec.bench_group_key (("f1";"f2");`a`b;1 2);`$("f1|a|1";"f2|b|2");"a column of strings is kept as text"];
    .qunit.assertEquals[.qf.exec.bench_group_key enlist `a`b;`a`b;"one column is its own key"]};

.qt.qf.exec.benchmarks.test_a_lookup_is_null_for_a_key_that_is_not_there:{[t]
    .qunit.assertEquals[.qf.exec.bench_lookup[`a`b;1.5 2.5;`b`z`a];2.5 0n 1.5;"floats: null for the missing"];
    .qunit.assertEquals[.qf.exec.bench_lookup[`a`b;1 2;`z`a];0N 1;"longs: a long null"];
    .qunit.assertEquals[.qf.exec.bench_lookup[`symbol$();`float$();`a`b];0n 0n;"no keys at all"];
    .qunit.assertEquals[.qf.exec.bench_lookup[`a`b;1.5 2.5;`symbol$()];`float$();"no query"]};

.qt.qf.exec.benchmarks.test_a_session_is_the_date_it_ends_on:{[t]
    .qunit.assertEquals[.qf.exec.bench_session[2026.09.17D16:59:59.000000000 2026.09.17D17:00:00.000000000;0D17:00];2026.09.17 2026.09.18;"a session rolling at 17:00 labelled by the date it ends"];
    .qunit.assertEquals[.qf.exec.bench_session[2026.09.17D00:00:00.000000000 2026.09.17D23:59:59.000000000;0D];2#2026.09.17;"midnight is the calendar date"];
    .qunit.assertEquals[.qf.exec.bench_session_open[2026.09.18;0D17:00];2026.09.17D17:00:00.000000000;"a session opens at its start, the evening before its label"];
    .qunit.assertEquals[.qf.exec.bench_session_open[2026.09.17;0D];2026.09.17D00:00:00.000000000;"or at midnight"]};

/ The two measure families are one API (#3064, #3067): a registry `<f>_measures`, its dispatcher `<f>_measure`, and the same named parts
/ around them, each measure (the registry's fn) holding the family's one signature. A part added to one family and not the other fails here.
/ The param value checks are not a part: they are shared, .qf.util.param_* (#3125).
.qt.qf.exec.benchmarks.test_the_benchmark_family_has_the_volatility_familys_parts_and_shape:{[t]
    parts:`measure`register`params`row`problems;
    has:{[ns;f;p] (`$string[f],"_",string p) in key ns};
    .qunit.assertTrue[all has[`.qf.mkt;`vol] each parts;"volatility has every part"];
    .qunit.assertTrue[all has[`.qf.exec;`bench] each parts;"and so does benchmarks"];
    .qunit.assertTrue[99h=type .qf.mkt.vol_measures;"volatility's registry is keyed by name"];
    .qunit.assertTrue[99h=type .qf.exec.bench_measures;"and so is benchmarks'"];
    .qunit.assertEquals[keys .qf.mkt.vol_measures;enlist `name;"volatility's key is the name"];
    .qunit.assertEquals[keys .qf.exec.bench_measures;enlist `name;"and so is benchmarks'"];
    vargs:{[f] (value value f) 1} each exec fn from .qf.mkt.vol_measures;
    bargs:{[f] (value value f) 1} each exec fn from .qf.exec.bench_measures;
    .qunit.assertEquals[distinct vargs;enlist `w`p;"every volatility measure takes (window; params)"];
    .qunit.assertEquals[distinct bargs;enlist `t`m`p;"every benchmark takes (trades; market; params)"];
    .qunit.assertEquals[(value .qf.mkt.vol_measure) 1;`name,first distinct vargs;"the dispatcher takes the name, then a measure's arguments"];
    .qunit.assertEquals[(value .qf.exec.bench_measure) 1;`name,first distinct bargs;"in both families"]};

/ ---- the contract every benchmark obeys: every param is checked before the null, and a refusal names the benchmark ----

/ The (benchmark; param; invalid value) triples of the registry: every positive number or timespan default, once at zero
/ and once negative. Read from the registry, so a benchmark added tomorrow is held to the contract without a new line here.
.qt.qf.exec.benchmarks.bad_param_cases:{[]
    one:{[name]
        d:(.qf.exec.bench_measures name)`defaults;
        positive:{[v] $[(type v) in -5 -6 -7 -8 -9h; v>0f; (type v)=-16h; v>0D; 0b]} each value d;
        ks:(key d) where positive;
        raze {[name;d;k] ((name;k;0*d k);(name;k;neg d k))}[name;d] each ks};
    raze one each (key .qf.exec.bench_measures)`name}

.qt.qf.exec.benchmarks.test_a_nonpositive_param_throws_by_benchmark_name_even_with_no_trades_and_no_market:{[t]
    cases:.qt.qf.exec.benchmarks.bad_param_cases[];
    .qunit.assertTrue[(count cases)>=20;"the registry holds enough positive defaults for the test to mean something"];
    empty:0#.qt.qf.exec.benchmarks.rich_trades[];
    {[empty;c]
        name:c 0;
        base:.qt.qf.exec.benchmarks.rich_params name;
        p:$[99h=type base; base; ()!()],enlist[c 1]!enlist c 2;
        .qunit.assertThrows[{[a] .qf.exec.bench_measure[a 0;a 1;a 2;a 3]};(name;empty;::;p);"bench_",string[name],": param ",string[c 1]," *";string[name]," param ",string[c 1]," = ",.Q.s1 c 2]}[empty] each cases};

/ #3401 QUANT3-17: a null level was refused with an empty "got".
.qt.qf.exec.benchmarks.test_a_null_level_is_refused_with_its_row_count:{[t]
    two:update level:(`fill;`) from .qt.qf.exec.benchmarks.rows[0 1;1.1 1.1;1e6 1e6;1 1];
    .qunit.assertThrows[{[x] .qf.exec.bench_measure[`mid_at_trade;x;::;::]};two;"bench_mid_at_trade: t level is null in 1 row(s) - each row's level must be one of market, fill, parent";"a null level names the rows"]};

/ A benchmark's max_age default is the one staleness policy as it is when the benchmark runs, not the value it
/ held at load: a desk that widens .qf.mkt.reference_max_age widens the benchmarks with the markouts (#3388 QUANT3-4).
.qt.qf.exec.benchmarks.test_max_age_follows_the_policy_set_after_load:{[t]
    was:.qf.mkt.reference_max_age;
    t0:2026.09.17D10:00:00;
    bk:([] time:enlist t0; sym:enlist `EURUSD; mid:enlist 1.1);
    tr:([] time:enlist t0+0D00:00:10; sym:enlist `EURUSD; venue:enlist `a; price:enlist 1.1002; size:enlist 1e6; side:enlist 1);
    .qunit.assertTrue[all null .qf.exec.bench_mid_at_trade[tr;enlist[`book]!enlist bk;::];"a 10s-old book is stale under 5s"];
    `.qf.mkt.reference_max_age set 0D00:00:30;
    r:@[{[tr;bk] .qf.exec.bench_mid_at_trade[tr;enlist[`book]!enlist bk;::]}[tr];bk;{x}];
    `.qf.mkt.reference_max_age set was;
    .qunit.assertEquals[r;enlist 1.1;"and fresh once the policy is widened to 30s"]};
