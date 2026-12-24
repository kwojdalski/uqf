// test_execution.q - tests for src/execution/execution.q. Load src/execution/execution.q,
// tests/lib/qunit.q and tests/lib/support.q before this file.


/ Four requests, two per sym, one rejected each - so a count-mode ratio is
/ 0.5 per sym and 0.5 overall, and the collapse identity is checkable by eye.
/ One buy, and the mid quotes around it at the trade and 1s and 10s after.
/ .
/ The MID-quote shape (sym/time/mid) that markout_at_horizons takes, which is
/ not the book shape (time/bid_prices/...) the forwards functions take. The @eg
/ for markout_at_horizons binds these as `markout_trades` and `mid_quotes`
/ rather than `trades` and `quotes` for exactly that reason: `quotes` already
/ names the book-shaped table in the other examples, and one name for two
/ shapes is how an example stops running.
.qt.qf.exec.execution.mk_markout_trades:{[]
    ([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:00.000000000; side:enlist 1;
        price:enlist 1.1000; pip_factor:enlist 10000)}

.qt.qf.exec.execution.mk_mid_quotes:{[]
    ([] sym:`EURUSD`EURUSD`EURUSD;
        time:2024.01.01D09:00:00.000000000 2024.01.01D09:00:01.000000000 2024.01.01D09:00:10.000000000;
        mid:1.1000 1.1010 1.1005)}

.qt.qf.exec.execution.mk_requests:{[]
    ([] time:2026.09.15D10:00:00.000000000 2026.09.15D10:30:00.000000000 2026.09.15D11:00:00.000000000 2026.09.15D11:30:00.000000000;
        sym:`EURUSD`EURUSD`GBPUSD`GBPUSD;
        reject:1001b;
        size:4#1000000f)};

.qt.qf.exec.execution.test_markout_known_single_buy:{[t] .qt.support.assertApprox[.qf.exec.markout[1;1.1000;1.1010;10000];10f;1e-6;"buy, price rallies 10 pips after -> +10 pip markout"]};
.qt.qf.exec.execution.test_markout_known_single_sell:{[t] .qt.support.assertApprox[.qf.exec.markout[-1;1.1000;1.0990;10000];10f;1e-6;"sell, price falls 10 pips after -> +10 pip markout (favourable)"]};
.qt.qf.exec.execution.test_markout_adverse_move:{[t] .qt.support.assertApprox[.qf.exec.markout[1;1.1000;1.0990;10000];-10f;1e-6;"buy, price falls after -> negative (adverse) markout"]};
.qt.qf.exec.execution.test_markout_zero_when_flat:{[t] .qt.support.assertApprox[.qf.exec.markout[1;1.1000;1.1000;10000];0f;1e-9;"no move -> zero markout"]};

.qt.qf.exec.execution.test_markout_vectorized_across_horizons:{[t]
    horizons:1.1010 1.1005 1.0995 1.1000;
    expected:10 5 -5 0;
    .qt.support.assertApprox[.qf.exec.markout[1;1.1000;horizons;10000];expected;1e-6;"markout profile across several post-trade horizons"]};

.qt.qf.exec.execution.test_markout_side_flip_is_negation:{[t]
    buy_side:.qf.exec.markout[1;1.1000;1.1010;10000];
    sell_side:.qf.exec.markout[-1;1.1000;1.1010;10000];
    .qt.support.assertApprox[sell_side;neg buy_side;1e-9;"flipping side negates markout for the same prices"]};

.qt.qf.exec.execution.test_markout_at_horizons_known_values:{[t]
    trades:.qt.qf.exec.execution.mk_markout_trades[];
    quotes:.qt.qf.exec.execution.mk_mid_quotes[];
    r:.qf.exec.markout_at_horizons[quotes;trades;0D00:00:01 0D00:00:10];
    .qunit.assertEquals[count r;2;"one row per (trade,horizon) pair"];
    .qt.support.assertApprox[r[`ref_price] 0;1.1010;1e-9;"1s horizon finds the quote at exactly +1s"];
    .qt.support.assertApprox[r[`markout_pips] 0;10f;1e-6;"markout at the 1s horizon"];
    .qt.support.assertApprox[r[`ref_price] 1;1.1005;1e-9;"10s horizon finds the quote at exactly +10s"];
    .qt.support.assertApprox[r[`markout_pips] 1;5f;1e-6;"markout at the 10s horizon"]};

/ #3088 item 1: the scalar formulas refused nothing - side 2 doubled the value, side 0 zeroed it.
.qt.qf.exec.execution.test_scalar_formulas_refuse_a_side_other_than_one_or_minus_one:{[t]
    check:{[nm;f;s] .qunit.assertThrows[f;s;(string nm),": side must be 1 or -1, got 1 other";(string nm)," side ",-3!s]};
    check[`markout;.qf.exec.markout[;1.1000;1.1010;10000]] each 0 2 0N;
    check[`slippage;.qf.exec.slippage[;1.1000;1.1003;10000]] each 0 2 0N;
    check[`eff_spread;.qf.exec.eff_spread[;1.1002;1.1000;10000]] each 0 2 0N;
    check[`markout;.qf.exec.markout[;1.1000;1.1010;10000]] enlist 1 2 -1;
    .qt.support.assertApprox[.qf.exec.markout[-1;1.1000;1.1010;10000];-10f;1e-9;"a sell still prices"]};

/ #2542: side 0 priced a 0-pip markout against a 100-pip move, side 2
/ doubled it, and a null side went unchecked.
.qt.qf.exec.execution.test_markout_at_horizons_refuses_a_side_other_than_one_or_minus_one:{[t]
    quotes:.qt.qf.exec.execution.mk_mid_quotes[];
    {[quotes;s] .qunit.assertThrows[.qf.exec.markout_at_horizons[quotes;;0D00:00:01];update side:s from .qt.qf.exec.execution.mk_markout_trades[];
        "markout_at_horizons: side must be 1 or -1, got 1 other";"side ",-3!s]}[quotes] each 0 2 0N;
    .qunit.assertEquals[count .qf.exec.markout_at_horizons[quotes;update side:-1 from .qt.qf.exec.execution.mk_markout_trades[];0D00:00:01];1;"a sell still prices"]};

.qt.qf.exec.execution.test_markout_at_horizons_carries_extra_columns_per_trade_with_shuffled_input:{[t]
    / trades deliberately out of time and sym order: rows must stay trade-major in
    / input order, and each row's carried fill_id must be its own trade's
    trades:([] sym:`USDJPY`EURUSD`EURUSD; time:2024.01.01D09:00:05.000000000 2024.01.01D09:00:00.000000000 2024.01.01D09:00:02.000000000;
        side:1 1 -1; price:150.00 1.1000 1.1010; pip_factor:100 10000 10000; fill_id:("fa";"fb";"fc"); book:`x`y`z);
    quotes:([] sym:`EURUSD`EURUSD`USDJPY; time:2024.01.01D09:00:30.000000000 2024.01.01D09:00:31.000000000 2024.01.01D09:00:30.000000000; mid:1.1005 1.1006 150.10);
    r:.qf.exec.markout_at_horizons[quotes;trades;0D00:00:20 0D00:00:40];
    .qunit.assertEquals[(cols r) til 7;.qf.exec.markout_cols;"documented columns come first, unchanged"];
    .qunit.assertEquals[(cols r) 7 8;`fill_id`book;"extra trade columns follow"];
    .qunit.assertEquals[r`fill_id;("fa";"fa";"fb";"fb";"fc";"fc");"fill_id repeats per horizon in input trade order"];
    .qunit.assertEquals[r`book;`x`x`y`y`z`z;"every extra column is carried"];
    .qunit.assertEquals[r`sym;`USDJPY`USDJPY`EURUSD`EURUSD`EURUSD`EURUSD;"each row's sym is its own trade's"];
    .qunit.assertEquals[r`price;150 150 1.1 1.1 1.101 1.101;"each row's price is its own trade's"]};

.qt.qf.exec.execution.test_markout_at_horizons_finds_most_recent_quote_before_target:{[t]
    / no quote exactly at the target time - should use the last one before it
    trades:([] sym:enlist `USDJPY; time:enlist 2024.01.01D09:00:02.000000000; side:enlist -1; price:enlist 150.00; pip_factor:enlist 100);
    quotes:([] sym:`USDJPY`USDJPY`USDJPY; time:2024.01.01D09:00:00.000000000 2024.01.01D09:00:09.000000000 2024.01.01D09:01:02.000000000; mid:150.00 150.05 149.90);
    r:.qf.exec.markout_at_horizons[quotes;trades;0D00:00:10];
    / target = 09:00:12, latest quote before that is the 09:00:09 one (150.05), 3s old
    .qt.support.assertApprox[first r`ref_price;150.05;1e-9;"picks the last quote at or before the target time, not the nearest overall"];
    .qt.support.assertApprox[first r`markout_pips;-5f;1e-6;"sell side: price rose against the seller -> negative markout"]};

.qt.qf.exec.execution.test_markout_at_horizons_matches_direct_markout_call:{[t]
    / self-consistency: whatever ref_price the join finds, markout_at_horizons's
    / markout_pips must equal a direct .qf.exec.markout call with that ref_price
    trades:([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:00.000000000; side:enlist 1; price:enlist 1.1000; pip_factor:enlist 10000);
    quotes:([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:01.000000000; mid:enlist 1.1023);
    r:.qf.exec.markout_at_horizons[quotes;trades;0D00:00:05];
    direct_result:.qf.exec.markout[1;1.1000;first r`ref_price;10000];
    .qt.support.assertApprox[first r`markout_pips;direct_result;1e-9;"table form and direct markout call agree on the same ref_price"]};

.qt.qf.exec.execution.test_markout_at_horizons_null_when_no_quote_before_target:{[t]
    trades:([] sym:enlist `EURUSD; time:enlist 2023.12.31D23:59:00.000000000; side:enlist 1; price:enlist 1.10; pip_factor:enlist 10000);
    quotes:([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:00.000000000; mid:enlist 1.10);
    r:.qf.exec.markout_at_horizons[quotes;trades;enlist 0D00:00:01];
    .qunit.assertTrue[null first r`ref_price;"no quote exists before the target time -> null ref_price"];
    .qunit.assertTrue[null first r`markout_pips;"null ref_price propagates to null markout, not an error"]};

.qt.qf.exec.execution.test_markout_at_horizons_crosses_every_trade_with_every_horizon:{[t]
    trades:([] sym:`EURUSD`USDJPY; time:2024.01.01D09:00:00.000000000 2024.01.01D09:00:00.000000000; side:1 1; price:1.10 150.0; pip_factor:10000 100);
    quotes:([] sym:`EURUSD`USDJPY; time:2024.01.01D09:00:00.000000000 2024.01.01D09:00:00.000000000; mid:1.10 150.0);
    r:.qf.exec.markout_at_horizons[quotes;trades;0D00:00:01 0D00:00:10 0D00:01:00];
    .qunit.assertEquals[count r;6;"2 trades * 3 horizons = 6 rows"];
    .qunit.assertEquals[count select from r where sym=`EURUSD;3;"3 horizon rows for the EURUSD trade"];
    .qunit.assertEquals[count select from r where sym=`USDJPY;3;"3 horizon rows for the USDJPY trade"]};

.qt.qf.exec.execution.test_markout_at_horizons_works_with_unsorted_quotes:{[t]
    / quotes deliberately out of time order - markout_at_horizons sorts its own copy
    trades:([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:00.000000000; side:enlist 1; price:enlist 1.1000; pip_factor:enlist 10000);
    shuffled_quotes:([] sym:`EURUSD`EURUSD`EURUSD; time:2024.01.01D09:00:10.000000000 2024.01.01D09:00:00.000000000 2024.01.01D09:00:01.000000000; mid:1.1005 1.1000 1.1010);
    r:.qf.exec.markout_at_horizons[shuffled_quotes;trades;0D00:00:01];
    .qt.support.assertApprox[first r`ref_price;1.1010;1e-9;"correct as-of match even though the input quotes weren't sorted"]};

.qt.qf.exec.execution.test_markout_at_horizons_agrees_with_the_cross_markout_on_a_direct_pair:{[t]
    / #625: the two horizon markouts spell their inputs differently - a trades
    / table and `sym`time`mid quotes here; scalars and depth quotes in
    / .qf.exec.cross_markout_at_horizons. On a pair quoted directly they are one
    / calculation, so a mix-up between them shows up here as a wrong number
    / rather than nowhere. Both sides, so a flipped sign convention cannot
    / agree by accident. #413: both take timespan horizons and return the
    / same columns and types, so direct and synthetic markouts join with uj.
    t0:2026.01.01D10:00:00.000000000;
    times:t0+(0D00:00:01*0 1 10);
    bids:1.1000 1.1004 1.0990;
    asks:1.1002 1.1006 1.0992;
    depth:([] time:times; sym:3#`EURUSD; bid_prices:enlist each bids; bid_sizes:3#enlist enlist 1000000f;
        ask_prices:enlist each asks; ask_sizes:3#enlist enlist 1000000f);
    mids:([] sym:3#`EURUSD; time:times; mid:0.5*(bids+asks));
    {[t0;depth;mids;side]
        trade:([] sym:enlist `EURUSD; time:enlist t0; side:enlist side; price:enlist 1.1003; pip_factor:enlist 10000);
        horizons:0D00:00:00 0D00:00:01 0D00:00:10;
        by_table:.qf.exec.markout_at_horizons[mids;trade;horizons];
        by_scalars:.qf.exec.cross_markout_at_horizons[depth;`EURUSD;t0;side;1.1003;10000;horizons;1];
        .qt.support.assertApprox[by_scalars`markout_pips;by_table`markout_pips;1e-9;
            "the same horizons over mids and over depth give the same pips"];
        .qunit.assertEquals[exec c!t from meta by_scalars;exec c!t from meta by_table;
            "the same columns, in the same order, of the same types"];
        .qunit.assertEquals[count by_table uj by_scalars;6;"so the two join with uj, no renaming"]
        }[t0;depth;mids] each 1 -1;
    }

.qt.qf.exec.execution.test_markout_at_horizons_refuses_horizons_that_are_not_timespans:{[t]
    / #413: a timestamp plus a long is a timestamp, so 500 meant as ms used
    / to become a 500ns horizon and a plausible-looking markout.
    trades:([] sym:enlist `EURUSD; time:enlist 2026.01.01D10:00:00; side:enlist 1; price:enlist 1.1; pip_factor:enlist 10000);
    quotes:([] sym:enlist `EURUSD; time:enlist 2026.01.01D10:00:00; mid:enlist 1.1);
    .qunit.assertThrows[{.qf.exec.markout_at_horizons[y;x;500 1000]}[trades];quotes;
        "markout_at_horizons: horizons must be a timespan or list of timespans*";"a long is refused, not read as nanoseconds"]};

.qt.qf.exec.execution.test_markout_at_horizons_rejects_trades_missing_a_required_column:{[t]
    / pip_factor may be left out since #3145 REF-14 (the pair's own is taken); price may not
    trades:([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:00.000000000; side:enlist 1; pip_factor:enlist 10000);
    quotes:([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:00.000000000; mid:enlist 1.1000);
    wrapper:{[tr;q] .qf.exec.markout_at_horizons[q;tr;0D00:00:01]};
    .qunit.assertThrows[wrapper[;quotes];trades;"markout_at_horizons: trades is missing required column(s) price";
        "trades missing price is rejected immediately, not left to fail deep inside the join"]};

.qt.qf.exec.execution.test_markout_at_horizons_rejects_quotes_missing_a_required_column:{[t]
    trades:([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:00.000000000; side:enlist 1; price:enlist 1.1000; pip_factor:enlist 10000);
    quotes:([] sym:enlist `EURUSD; time:enlist 2024.01.01D09:00:00.000000000; midprice:enlist 1.1000);
    wrapper:{[tr;q] .qf.exec.markout_at_horizons[q;tr;0D00:00:01]};
    .qunit.assertThrows[wrapper[trades;];quotes;"*is missing required column*";"quotes with a typo'd mid column (midprice) is rejected immediately, not left to throw a bare `domain error inside aj"]};

.qt.qf.exec.execution.test_eff_spread_known_buy_above_mid:{[t] .qt.support.assertApprox[.qf.exec.eff_spread[1;1.1002;1.1000;10000];4f;1e-6;"buy 0.2 pips above mid -> 2*0.2=0.4... scaled: 4 pip effective spread"]};
.qt.qf.exec.execution.test_eff_spread_known_sell_below_mid:{[t] .qt.support.assertApprox[.qf.exec.eff_spread[-1;1.0998;1.1000;10000];4f;1e-6;"sell 0.2 pips below mid -> same 4 pip effective spread (symmetric)"]};
.qt.qf.exec.execution.test_eff_spread_zero_at_mid:{[t] .qt.support.assertApprox[.qf.exec.eff_spread[1;1.1000;1.1000;10000];0f;1e-9;"trade exactly at mid -> zero effective spread"]};
.qt.qf.exec.execution.test_eff_spread_negative_is_price_improvement:{[t] .qt.support.assertApprox[.qf.exec.eff_spread[1;1.0999;1.1000;10000];-2f;1e-6;"buy below mid -> negative effective spread (price improvement)"]};

.qt.qf.exec.execution.test_slippage_known_cost:{[t] .qt.support.assertApprox[.qf.exec.slippage[1;1.1000;1.1003;10000];3f;1e-6;"buy fills 3 pips worse than arrival -> +3 pip slippage cost"]};
.qt.qf.exec.execution.test_slippage_zero_when_no_move:{[t] .qt.support.assertApprox[.qf.exec.slippage[1;1.1000;1.1000;10000];0f;1e-9;"execution at arrival price -> zero slippage"]};
.qt.qf.exec.execution.test_slippage_negative_is_improvement:{[t] .qt.support.assertApprox[.qf.exec.slippage[1;1.1000;1.0998;10000];-2f;1e-6;"buy fills better than arrival -> negative slippage"]};
.qt.qf.exec.execution.test_slippage_sell_side_sign:{[t] .qt.support.assertApprox[.qf.exec.slippage[-1;1.1000;1.0997;10000];3f;1e-6;"sell fills 3 pips worse (lower) than arrival -> +3 pip cost"]};

.qt.qf.exec.execution.test_fill_ratio_known:{[t] .qt.support.assertApprox[.qf.exec.fill_ratio[73;100];0.73;1e-9;"73 fills out of 100 quotes"]};
.qt.qf.exec.execution.test_fill_ratio_zero:{[t] .qt.support.assertApprox[.qf.exec.fill_ratio[0;100];0f;1e-9;"no fills"]};
.qt.qf.exec.execution.test_fill_ratio_full:{[t] .qt.support.assertApprox[.qf.exec.fill_ratio[100;100];1f;1e-9;"every quote filled"]};

.qt.qf.exec.execution.test_reject_ratio_known:{[t] .qt.support.assertApprox[.qf.exec.reject_ratio[4;100];0.04;1e-9;"4 rejects out of 100 requests"]};

/ Shared 6-row requests table for the hit_ratio_by tests: EURUSD/USDJPY,
/ 4 rows within the first hour of t0, 2 more a day later - so a time
/ window and hourly/daily bucketing all have something real to bite on.
.qt.qf.exec.execution.mk_hit_ratio_requests:{[dummy]
    t0:2026.01.01D08:00:00.000000000;
    ([] time:t0+0D00:00:00 0D00:15:00 0D01:00:00 0D01:20:00 1D00:00:00 1D00:30:00;
        sym:`EURUSD`EURUSD`EURUSD`EURUSD`USDJPY`USDJPY;
        size:100 200 300 400 500 600;
        hit:110010b)};

.qt.qf.exec.execution.test_hit_ratio_by_count_mode_grouped_by_sym:{[t]
    requests:.qt.qf.exec.execution.mk_hit_ratio_requests[::];
    t0:2026.01.01D08:00:00.000000000;
    r:.qf.exec.hit_ratio_by[requests;t0;t0+2D;0Nn;enlist `sym;`count];
    eurusd_row:first select from r where sym=`EURUSD;
    usdjpy_row:first select from r where sym=`USDJPY;
    .qt.support.assertApprox[eurusd_row`hit_ratio;0.5;1e-9;"EURUSD: 2 hits out of 4 requests"];
    .qt.support.assertApprox[usdjpy_row`hit_ratio;0.5;1e-9;"USDJPY: 1 hit out of 2 requests"]};

.qt.qf.exec.execution.test_hit_ratio_by_amount_mode_weighted_by_size:{[t]
    requests:.qt.qf.exec.execution.mk_hit_ratio_requests[::];
    t0:2026.01.01D08:00:00.000000000;
    r:.qf.exec.hit_ratio_by[requests;t0;t0+2D;0Nn;enlist `sym;`amount];
    eurusd_row:first select from r where sym=`EURUSD;
    / (100*1+200*1+300*0+400*0)/(100+200+300+400) = 300/1000
    .qt.support.assertApprox[eurusd_row`hit_ratio;0.3;1e-9;"amount mode weights by size, not just count"]};

.qt.qf.exec.execution.test_hit_ratio_by_no_grouping_gives_one_overall_row:{[t]
    requests:.qt.qf.exec.execution.mk_hit_ratio_requests[::];
    t0:2026.01.01D08:00:00.000000000;
    r:.qf.exec.hit_ratio_by[requests;t0;t0+2D;0Nn;`symbol$();`count];
    .qunit.assertEquals[count r;1;"empty group_cols and no bucketing gives a single overall row"];
    / 3 hits out of 6 requests total
    .qt.support.assertApprox[first r`hit_ratio;0.5;1e-9;"overall hit ratio across every request"]};

.qt.qf.exec.execution.test_hit_ratio_by_respects_the_time_window:{[t]
    / a window that only covers the first hour excludes the 2 EURUSD
    / rows at t0+1h/1h20 and both USDJPY rows a day later entirely.
    requests:.qt.qf.exec.execution.mk_hit_ratio_requests[::];
    t0:2026.01.01D08:00:00.000000000;
    r:.qf.exec.hit_ratio_by[requests;t0;t0+0D00:30:00;0Nn;`symbol$();`count];
    .qt.support.assertApprox[first r`hit_ratio;1f;1e-9;"only the first two (both-hit) EURUSD rows fall inside the window"]};

/ #2055: [from;to) - a request AT range_to belongs to the next window. Adjacent
/ windows partition the requests: each is counted in exactly one, so their counts
/ add up to the combined window's, at ms, us and ns alignment of the boundary.
.qt.qf.exec.execution.test_hit_ratio_by_adjacent_windows_count_the_boundary_request_once:{[t]
    b:2026.01.02D00:00:00.000000000;
    {[b;u]
        / a hit a tick before b, a miss AT b, a hit AT b, a miss at b+tick
        reqs:([] time:(b-u),b,b,b+u; sym:4#`EURUSD; size:4#100; hit:1010b);
        n:{[reqs;lo;hi] first exec hit_ratio from .qf.exec.hit_ratio_by[reqs;lo;hi;0Nn;`symbol$();`count]}[reqs;;];
        left:n[b-u;b]; right:n[b;b+u]; whole:n[b-u;b+u];
        .qt.support.assertApprox[left;1f;1e-9;"[a;b) holds only the request before b: ",string u];
        .qt.support.assertApprox[right;0.5;1e-9;"[b;c) holds both requests at b (one hit) and not the one at c: ",string u];
        .qt.support.assertApprox[whole*3;(left*1)+(right*2);1e-9;"the windows' counts add to the combined window's: ",string u]
        }[b;] each 0D00:00:00.001000000 0D00:00:00.000001000 0D00:00:00.000000001;
    }

.qt.qf.exec.execution.test_hit_ratio_by_hourly_bucket_grouped_by_sym:{[t]
    requests:.qt.qf.exec.execution.mk_hit_ratio_requests[::];
    t0:2026.01.01D08:00:00.000000000;
    r:.qf.exec.hit_ratio_by[requests;t0;t0+2D;0D01:00:00;enlist `sym;`count];
    .qunit.assertEquals[cols r;`time`sym`hit_ratio;"time (the bucket) leads, then sym, then hit_ratio"];
    hour1:first select from r where time=t0,sym=`EURUSD;
    hour2:first select from r where time=t0+0D01:00:00,sym=`EURUSD;
    .qt.support.assertApprox[hour1`hit_ratio;1f;1e-9;"08:00 EURUSD bucket: both requests hit"];
    .qt.support.assertApprox[hour2`hit_ratio;0f;1e-9;"09:00 EURUSD bucket: neither request hit"]};

.qt.qf.exec.execution.test_hit_ratio_by_daily_bucket_no_other_grouping:{[t]
    requests:.qt.qf.exec.execution.mk_hit_ratio_requests[::];
    t0:2026.01.01D08:00:00.000000000;
    r:.qf.exec.hit_ratio_by[requests;t0;t0+2D;1D;`symbol$();`amount];
    day1:first select from r where time=2026.01.01D00:00:00.000000000;
    day2:first select from r where time=2026.01.02D00:00:00.000000000;
    .qt.support.assertApprox[day1`hit_ratio;0.3;1e-9;"day 1: (100+200 hit)/(100+200+300+400) = 300/1000"];
    .qt.support.assertApprox[day2`hit_ratio;500%1100;1e-9;"day 2: 500 hit / (500+600) total"]};

.qt.qf.exec.execution.test_hit_ratio_by_rejects_bad_mode:{[t]
    requests:.qt.qf.exec.execution.mk_hit_ratio_requests[::];
    t0:2026.01.01D08:00:00.000000000;
    wrapper:{[q;t0] .qf.exec.hit_ratio_by[q;t0;t0+2D;0Nn;enlist `sym;`bogus]}[;t0];
    .qunit.assertError[wrapper;requests;"mode must be `count or `amount is rejected"]};

.qt.qf.exec.execution.test_hit_ratio_by_rejects_requests_missing_a_column:{[t]
    requests:.qt.qf.exec.execution.mk_hit_ratio_requests[::];
    bad:delete size from requests;
    t0:2026.01.01D08:00:00.000000000;
    wrapper:{[q;t0] .qf.exec.hit_ratio_by[q;t0;t0+2D;0Nn;enlist `sym;`amount]}[;t0];
    .qunit.assertThrows[wrapper;bad;"*is missing required column*";"a requests table missing a required column is rejected immediately"]};

.qt.qf.exec.execution.test_vwap_known_example:{[t] .qt.support.assertApprox[.qf.exec.vwap[1.1000 1.1010 1.1005;1000000 2000000 1000000];1.100625;1e-9;"size-weighted average across three fills"]};
.qt.qf.exec.execution.test_vwap_single_fill_equals_that_price:{[t] .qt.support.assertApprox[.qf.exec.vwap[enlist 1.1234;enlist 1000000];1.1234;1e-9;"a single fill's vwap is just its own price"]};
.qt.qf.exec.execution.test_vwap_equal_sizes_equals_simple_average:{[t]
    prices:1.1000 1.1010 1.1020 1.1030;
    sizes:1000000 1000000 1000000 1000000;
    .qt.support.assertApprox[.qf.exec.vwap[prices;sizes];avg prices;1e-9;"equal sizes -> vwap reduces to the plain average"]};

.qt.qf.exec.execution.test_sweep_price_walks_multiple_levels:{[t]
    / 1M@1.1000, 1M@1.1002, 2M@1.1005 -- sweep 3M walks all of level 1,
    / all of level 2, and 1M of the 2M available at level 3
    prices:1.1000 1.1002 1.1005;
    sizes:1000000 1000000 2000000;
    r:.qf.mkt.sweep_price[prices;sizes;3000000];
    .qt.support.assertApprox[r`avg_price;1.100233333;1e-6;"blended sweep price across three levels"];
    .qt.support.assertApprox[r`worst_price;1.1005;1e-9;"worst (marginal) price is the last level touched"];
    .qt.support.assertApprox[r`filled_size;3000000f;1e-9;"filled size matches the requested size"];
    .qunit.assertTrue[r`fully_filled;"fully filled when the book has enough depth"]};

.qt.qf.exec.execution.test_sweep_price_fits_inside_first_level:{[t]
    prices:1.1000 1.1002 1.1005;
    sizes:1000000 1000000 2000000;
    r:.qf.mkt.sweep_price[prices;sizes;500000];
    .qt.support.assertApprox[r`avg_price;1.1000;1e-9;"size smaller than top level fills entirely at the top price"];
    .qt.support.assertApprox[r`worst_price;1.1000;1e-9;"worst price equals the top price when only one level is touched"];
    .qunit.assertTrue[r`fully_filled;"fully filled"]};

.qt.qf.exec.execution.test_sweep_price_exact_level_boundary:{[t]
    prices:1.1000 1.1002 1.1005;
    sizes:1000000 1000000 2000000;
    r:.qf.mkt.sweep_price[prices;sizes;1000000];
    .qt.support.assertApprox[r`avg_price;1.1000;1e-9;"sweeping exactly one level's size stays entirely within that level"];
    .qt.support.assertApprox[r`worst_price;1.1000;1e-9;"worst price is still the top level"]};

.qt.qf.exec.execution.test_sweep_price_insufficient_liquidity:{[t]
    / total depth is 4M; asking for 5M can only get 4M filled
    prices:1.1000 1.1002 1.1005;
    sizes:1000000 1000000 2000000;
    r:.qf.mkt.sweep_price[prices;sizes;5000000];
    .qt.support.assertApprox[r`filled_size;4000000f;1e-9;"filled size caps at total available depth"];
    .qt.support.assertApprox[r`worst_price;1.1005;1e-9;"worst price is the last (deepest) level available"];
    .qunit.assertFalse[r`fully_filled;"not fully filled when requested size exceeds total depth"]};

.qt.qf.exec.execution.test_sweep_price_of_full_depth_equals_vwap:{[t]
    / sweeping exactly the book's total size is the same as vwap over the whole book
    prices:1.1000 1.1002 1.1005 1.1009;
    sizes:1000000 1000000 2000000 1500000;
    total_size:sum sizes;
    r:.qf.mkt.sweep_price[prices;sizes;total_size];
    .qt.support.assertApprox[r`avg_price;.qf.exec.vwap[prices;sizes];1e-9;"sweeping full depth = vwap of the whole book"]};

.qt.qf.exec.execution.test_sweep_price_empty_book_fills_nothing:{[t]
    r:.qf.mkt.sweep_price[`float$();`float$();1000000];
    .qt.support.assertApprox[r`filled_size;0f;1e-9;"empty book fills nothing"];
    .qunit.assertFalse[r`fully_filled;"empty book cannot be fully filled"];
    .qunit.assertTrue[null r`avg_price;"avg_price is null when nothing filled"];
    .qunit.assertTrue[null r`worst_price;"worst_price is null when nothing filled"]};

.qt.qf.exec.execution.test_sweep_price_skips_unusable_levels:{[t]
    r:.qf.mkt.sweep_price[1.10 0n 1.11;1e6 1e6 1e6;2.5e6];
    .qt.support.assertApprox[r`avg_price;1.105;1e-9;"null-price level contributes no fill and no average"];
    .qt.support.assertApprox[r`filled_size;2e6;1e-9;"only usable levels fill"];
    .qunit.assertFalse[r`fully_filled;"book short of target once the null level is skipped"];
    .qt.support.assertApprox[r`worst_price;1.11;1e-9;"worst price from usable levels"]};

.qt.qf.exec.execution.test_sweep_price_levels_used_are_original_indices:{[t]
    r:.qf.mkt.sweep_price[1.10 0n 1.11 1.12;1e6 1e6 1e6 1e6;1.5e6];
    .qunit.assertEquals[r`levels_used;0 2;"the null level at 1 is skipped, so the sweep consumed original levels 0 and 2"];
    r2:.qf.mkt.sweep_price[1.10 1.11;1e6 1e6;1e6];
    .qunit.assertEquals[r2`levels_used;enlist 0;"a fill that ends exactly on a level boundary does not touch the next"];
    r3:.qf.mkt.sweep_price[`float$();`float$();1e6];
    .qunit.assertEquals[count r3`levels_used;0;"an empty ladder consumes nothing"]};

.qt.qf.exec.execution.test_sweep_price_rejects_non_positive_size:{[t]
    wrapper:{[x] .qf.mkt.sweep_price[1.10 1.11;100 100;x]};
    .qunit.assertError[wrapper;0;"zero size is rejected"];
    .qunit.assertError[wrapper;-5;"negative size is rejected"]};

.qt.qf.exec.execution.test_sweep_price_rejects_mismatched_lengths:{[t]
    wrapper:{[x] .qf.mkt.sweep_price[1.10 1.11;enlist 100;500]};
    .qunit.assertThrows[wrapper;::;"*prices and sizes must be the same length*";"mismatched prices/sizes lengths are rejected"]};

/ The expanding VWAP's terminal value must be the flat VWAP exactly - that
/ identity is what makes it a drop-in honest replacement for the benchmark
/ use rather than a different statistic.
.qt.qf.exec.execution.test_vwap_expanding_ends_at_the_flat_vwap:{[t]
    prices:1.1000 1.1010 1.1005 1.1020;
    sizes:1000000 2000000 1000000 3000000f;
    .qt.support.assertApprox[last .qf.exec.vwap_expanding[prices;sizes];.qf.exec.vwap[prices;sizes];1e-12;"last expanding VWAP equals the flat VWAP"]};

.qt.qf.exec.execution.test_vwap_expanding_starts_at_the_first_price:{[t]
    prices:1.1000 1.1010 1.1005;
    sizes:1000000 2000000 1000000f;
    .qt.support.assertApprox[first .qf.exec.vwap_expanding[prices;sizes];first prices;1e-12;"one fill's VWAP is its own price, whatever its size"]};

/ #2426: sum skips a null, so a null price left its size in the denominator
/ alone and dragged the VWAP to 0.77, below every real fill.
.qt.qf.exec.execution.test_vwap_skips_an_unpriced_fill_in_both_sums:{[t]
    .qt.support.assertApprox[.qf.exec.vwap[1.1 0n 1.2;1 1 1];1.15;1e-12;"null price drops out of numerator and denominator"];
    .qt.support.assertApprox[.qf.exec.vwap_expanding[1.1 0n 1.2;1 1 1];1.1 1.1 1.15;1e-12;"and from the running VWAP"];
    .qunit.assertTrue[null .qf.exec.vwap[0n 0n;1 1];"no priced fill, no VWAP"]};

.qt.qf.exec.execution.test_vwap_expanding_is_row_aligned:{[t]
    prices:1.1000 1.1010 1.1005 1.1020;
    .qunit.assertEquals[count .qf.exec.vwap_expanding[prices;4#1000000f];count prices;"one VWAP per fill"]};

/ Each element must depend only on fills up to and including its own - the
/ whole point over the flat VWAP. Appending a later fill must not move it.
.qt.qf.exec.execution.test_vwap_expanding_never_looks_ahead:{[t]
    prices:1.1000 1.1010 1.1005;
    sizes:3#1000000f;
    short_run:.qf.exec.vwap_expanding[prices;sizes];
    long_run:.qf.exec.vwap_expanding[prices,1.5000;sizes,9000000f];
    .qt.support.assertApprox[3#long_run;short_run;1e-12;"a later fill cannot change an earlier element"]};

/ reject_ratio_by collapses to the flat reject_ratio when nothing is grouped
/ or bucketed - the same relationship hit_ratio_by has to fill_ratio.
.qt.qf.exec.execution.test_reject_ratio_by_no_grouping_matches_flat_reject_ratio:{[t]
    reqs:.qt.qf.exec.execution.mk_requests[];
    window:(2026.09.15D00:00:00.000000000;2026.09.16D00:00:00.000000000);
    grouped:.qf.exec.reject_ratio_by[reqs;window 0;window 1;0Nn;`symbol$();`count];
    flat:.qf.exec.reject_ratio[sum reqs`reject;count reqs];
    .qt.support.assertApprox[first exec reject_ratio from grouped;flat;1e-12;"ungrouped reject_ratio_by equals reject_ratio"]};

.qt.qf.exec.execution.test_reject_ratio_by_count_mode_grouped_by_sym:{[t]
    reqs:.qt.qf.exec.execution.mk_requests[];
    window:(2026.09.15D00:00:00.000000000;2026.09.16D00:00:00.000000000);
    r:`sym xasc .qf.exec.reject_ratio_by[reqs;window 0;window 1;0Nn;enlist `sym;`count];
    .qunit.assertEquals[count r;2;"one row per sym"];
    .qt.support.assertApprox[r`reject_ratio;0.5 0.5;1e-12;"each sym rejected one of two requests"]};

/ Amount mode weights by size, so one large reject outweighs several small
/ fills - a distinction a count-mode ratio hides entirely.
.qt.qf.exec.execution.test_reject_ratio_by_amount_mode_weights_by_size:{[t]
    reqs:([] time:4#2026.09.15D10:00:00.000000000; sym:4#`EURUSD;
            reject:1000b; size:9000000 1000000 1000000 1000000f);
    window:(2026.09.15D00:00:00.000000000;2026.09.16D00:00:00.000000000);
    by_count:first exec reject_ratio from .qf.exec.reject_ratio_by[reqs;window 0;window 1;0Nn;`symbol$();`count];
    by_amount:first exec reject_ratio from .qf.exec.reject_ratio_by[reqs;window 0;window 1;0Nn;`symbol$();`amount];
    .qt.support.assertApprox[by_count;0.25;1e-12;"one of four requests rejected"];
    .qt.support.assertApprox[by_amount;0.75;1e-12;"but three quarters of the size"]};

.qt.qf.exec.execution.test_reject_ratio_by_respects_the_time_window:{[t]
    reqs:.qt.qf.exec.execution.mk_requests[];
    early:(2026.09.15D00:00:00.000000000;2026.09.15D10:15:00.000000000);
    r:.qf.exec.reject_ratio_by[reqs;early 0;early 1;0Nn;`symbol$();`count];
    .qt.support.assertApprox[first exec reject_ratio from r;1.0;1e-12;"only the first request, which was rejected"]};

.qt.qf.exec.execution.test_reject_ratio_by_rejects_bad_mode:{[t]
    reqs:.qt.qf.exec.execution.mk_requests[];
    window:(2026.09.15D00:00:00.000000000;2026.09.16D00:00:00.000000000);
    .qunit.assertError[{.qf.exec.reject_ratio_by[x 0;x 1;x 2;0Nn;`symbol$();`sideways]};(reqs;window 0;window 1);"an unknown mode is refused"]};

.qt.qf.exec.execution.test_reject_ratio_by_rejects_requests_missing_a_column:{[t]
    window:(2026.09.15D00:00:00.000000000;2026.09.16D00:00:00.000000000);
    .qunit.assertThrows[{.qf.exec.reject_ratio_by[([] time:enlist 2026.09.15D10:00:00.000000000);x 0;x 1;0Nn;`symbol$();`count]};(window 0;window 1);"*is missing required column*";"a missing reject/size column is refused"]};


/ ---- zero denominators: null, never infinity -----------------------------
/ .
/ q divides by zero without complaint - 5%0 is 0w - so an unguarded ratio
/ over a window with no quotes returned +inf while its qDoc promised [0,1].
/ The reason that is worse than a throw is the reason these tests assert on
/ `null` rather than on a value: 0w passes every null check and survives
/ into an avg or a max, so one quiet window turns a whole series infinite.

.qt.qf.exec.execution.test_fill_ratio_with_no_quotes_is_null_not_infinity:{[t]
    .qunit.assertTrue[null .qf.exec.fill_ratio[5;0];
        "no quotes sent: the ratio is undefined, not +inf"]};

.qt.qf.exec.execution.test_reject_ratio_with_no_requests_is_null_not_infinity:{[t]
    .qunit.assertTrue[null .qf.exec.reject_ratio[5;0];
        "no requests made: the ratio is undefined, not +inf"]};

.qt.qf.exec.execution.test_a_zero_denominator_does_not_poison_an_aggregate:{[t]
    / The failure the guard exists for, stated as the consequence: an
    / average over three windows, one of them quiet.
    / `ratios` is a q reserved word (.Q.res) - assigning to it is an `assign
    / error at LOAD time, which is the trap CLAUDE.md names first.
    per_window:.qf.exec.fill_ratio[50 5 50;100 0 100];
    .qt.support.assertApprox[avg 0^per_window;0.3333333;1e-6;
        "a quiet window nulls out of the average rather than making it 0w"];
    .qunit.assertTrue[not any 0w=per_window;"no element is infinity"]};

.qt.qf.exec.execution.test_a_ratio_still_vectorises_over_rows:{[t]
    .qt.support.assertApprox[.qf.exec.fill_ratio[73 50;100 200];0.73 0.25;1e-9;
        "the guard must not break the atom-or-vector convention"]};

.qt.qf.exec.execution.test_a_zero_numerator_over_a_real_denominator_is_still_zero:{[t]
    / Distinct from the guarded case: no fills out of a hundred quotes is a
    / real 0%, not missing data.
    .qt.support.assertApprox[.qf.exec.fill_ratio[0;100];0f;1e-12;
        "zero fills over real quotes is zero, not null"]};


/ ---- fill_probability_by: empirical fill probability by horizon ----------

/ Ten fully observed EURUSD orders a minute apart, for a one-minute horizon:
/   0-3  filled completely 30s in                    any: fill     full: fill
/   4    part-filled 20s in, never completed         any: fill     full: failure
/   5    part-filled 20s in, completed at 90s        any: fill     full: failure (after the horizon)
/   6-9  never touched                               any: failure  full: failure
/ So full-fill probability is 4/10 and any-fill 6/10. Also bound as the
/ `fill_orders` @eg fixture.
.qt.qf.exec.execution.mk_fill_orders:{[]
    s:2026.01.01D10:00:00.000000000+(0D00:01:00*til 10);
    ([] sym:10#`EURUSD;
        submit_time:s;
        observed_until:10#0Np;
        first_fill_time:s+(0D00:00:01*30 30 30 30 20 20 0N 0N 0N 0N);
        full_fill_time:s+(0D00:00:01*30 30 30 30 0N 90 0N 0N 0N 0N);
        cancel_time:10#0Np)}

/ Every order resolved: the last horizon ends at 10:10.
.qt.qf.exec.execution.fill_as_of:2026.01.01D12:00:00.000000000

/ Private: the one row for a target, from an unbucketed single-horizon run.
.qt.qf.exec.execution.fill_row:{[r;tgt] first select from r where target=tgt}

.qt.qf.exec.execution.test_fill_probability_full_fill_is_four_in_ten:{[t]
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::];
    full:.qt.qf.exec.execution.fill_row[r;`full];
    .qunit.assertEquals[full`observed_count;10;"ten fully observed orders"];
    .qunit.assertEquals[full`fill_count;4;"four filled completely inside the horizon"];
    .qunit.assertEquals[full`fill_probability;0.4;"exactly 0.4"];
    .qunit.assertEquals[full`censored_count;0;"nothing censored when every horizon was observed"]};

/ #2543: a horizon given twice counted every order twice.
.qt.qf.exec.execution.test_fill_probability_counts_a_repeated_horizon_once:{[t]
    o:.qt.qf.exec.execution.mk_fill_orders[];
    as_of:.qt.qf.exec.execution.fill_as_of;
    .qunit.assertEquals[.qf.exec.fill_probability_by[o;0D00:01:00 0D00:01:00;`symbol$();as_of;::];.qf.exec.fill_probability_by[o;0D00:01:00;`symbol$();as_of;::];"the same table as one horizon"];
    one:.qf.exec.fill_probability_by[1#o;0D00:01:00 0D00:01:00;`symbol$();as_of;(enlist `min_count)!enlist 2];
    .qunit.assertEquals[one`order_count;1 1;"one order is one order"];
    .qunit.assertEquals[distinct one`status;enlist `sparse;"and one observation is still sparse"]};

.qt.qf.exec.execution.test_fill_probability_partial_fills_separate_any_from_full:{[t]
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::];
    .qunit.assertEquals[.qt.qf.exec.execution.fill_row[r;`any]`fill_count;6;"the two part-filled orders count as any-fills"];
    .qunit.assertEquals[.qt.qf.exec.execution.fill_row[r;`any]`fill_probability;0.6;"6 of 10 filled at least in part"];
    .qunit.assertEquals[.qt.qf.exec.execution.fill_row[r;`full]`fill_probability;0.4;"but only 4 of 10 completely"]};

.qt.qf.exec.execution.test_fill_probability_half_observed_order_is_censored_not_failed:{[t]
    / Order 6 (never filled) stops being observed 30s into its 60s horizon:
    / it might still have filled, so it leaves the denominator.
    o:update observed_until:submit_time+0D00:00:30 from .qt.qf.exec.execution.mk_fill_orders[] where i=6;
    full:.qt.qf.exec.execution.fill_row[.qf.exec.fill_probability_by[o;0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::];`full];
    .qunit.assertEquals[full`censored_count;1;"the half-observed order is censored"];
    .qunit.assertEquals[full`failure_count;5;"and is not among the failures"];
    .qunit.assertEquals[full`observed_count;9;"so the denominator is nine, not ten"];
    .qunit.assertEquals[full`fill_probability;4%9;"4 fills over 9 observed"]};

.qt.qf.exec.execution.test_fill_probability_ignores_everything_after_as_of:{[t]
    / as_of 10:05:30: orders 0-4 are resolved, order 5's horizon (to 10:06)
    / is still open, orders 6-9 do not exist yet.
    as_of:2026.01.01D10:05:30.000000000;
    base:.qt.qf.exec.execution.mk_fill_orders[];
    before:.qf.exec.fill_probability_by[base;0D00:01:00;`symbol$();as_of;::];
    / Rewrite every outcome that lies after as_of: fill the untouched orders,
    / move order 5's completion, cancel order 7.
    later:update first_fill_time:submit_time+0D00:00:05, full_fill_time:submit_time+0D00:00:05 from base where i within 6 9;
    later:update full_fill_time:submit_time+0D00:00:40 from later where i=5;
    later:update cancel_time:submit_time+0D00:00:01, first_fill_time:0Np, full_fill_time:0Np from later where i=7;
    after:.qf.exec.fill_probability_by[later;0D00:01:00;`symbol$();as_of;::];
    .qunit.assertEquals[after;before;"outcomes after as_of cannot move an estimate made at as_of"]};

.qt.qf.exec.execution.test_fill_probability_open_horizon_at_as_of_is_censored:{[t]
    / Order 5 was submitted at 10:05; at 10:05:30 its horizon is half over
    / and it is part-filled (20s in) but not complete.
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00;`symbol$();2026.01.01D10:05:30.000000000;::];
    .qunit.assertEquals[.qt.qf.exec.execution.fill_row[r;`any]`order_count;6;"orders submitted after as_of are not counted at all"];
    / Its first fill at 10:05:20 is already seen, but scoring it while an
    / unfilled open order is censored biases the estimate up (#2429).
    .qunit.assertEquals[.qt.qf.exec.execution.fill_row[r;`any]`censored_count;1;"order 5's horizon is open, so it is censored though it has part-filled"];
    .qunit.assertEquals[.qt.qf.exec.execution.fill_row[r;`full]`censored_count;1;"its full fill had not happened yet, and might"]};

/ #2429: 100 recent orders, same 0.3 process, 30 already filled 2s in when
/ as_of falls 5s into their 10s horizon. Scoring those 30 while censoring
/ the other 70 read 0.46.
.qt.qf.exec.execution.test_fill_probability_recent_orders_do_not_bias_it:{[t]
    mk:{[t0;n] s:t0+(0D00:01:00*til n); ([] submit_time:s; observed_until:n#0Np;
        first_fill_time:s+(0D00:00:02*n#1 1 1 0N 0N 0N 0N 0N 0N 0N);
        full_fill_time:s+(0D00:00:02*n#1 1 1 0N 0N 0N 0N 0N 0N 0N); cancel_time:n#0Np)};
    as_of:2026.01.01D12:00:00.000000000;
    recent:update submit_time:as_of-0D00:00:05,
        first_fill_time:?[null first_fill_time;0Np;as_of-0D00:00:03],
        full_fill_time:?[null full_fill_time;0Np;as_of-0D00:00:03] from mk[2026.01.01D11:00:00.000000000;100];
    r:.qf.exec.fill_probability_by[mk[2026.01.01D09:00:00.000000000;100],recent;0D00:00:10;`symbol$();as_of;::];
    .qunit.assertEquals[exec fill_probability from r where target=`any;enlist 0.3;"open horizons are censored whatever happened so far"];
    .qunit.assertEquals[exec censored_count from r where target=`any;enlist 100;"all 100 recent orders, filled or not"]};

.qt.qf.exec.execution.test_fill_probability_fill_on_the_horizon_counts:{[t]
    o:([] submit_time:enlist 2026.01.01D10:00:00.000000000; observed_until:enlist 0Np;
        first_fill_time:enlist 2026.01.01D10:01:00.000000000;
        full_fill_time:enlist 2026.01.01D10:01:00.000000000; cancel_time:enlist 0Np);
    r:.qf.exec.fill_probability_by[o;0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::];
    .qunit.assertEquals[.qt.qf.exec.execution.fill_row[r;`full]`fill_count;1;"a fill exactly at submit_time+horizon is inside the horizon"]};

/ Order 6 is cancelled 10s in, before any fill; order 4 (part-filled at 20s)
/ is cancelled 40s in, before completing.
.qt.qf.exec.execution.mk_cancelled_orders:{[]
    o:update cancel_time:submit_time+0D00:00:40 from .qt.qf.exec.execution.mk_fill_orders[] where i=4;
    update cancel_time:submit_time+0D00:00:10 from o where i=6}

.qt.qf.exec.execution.test_fill_probability_cancel_excluded_by_default:{[t]
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_cancelled_orders[];0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::];
    full:.qt.qf.exec.execution.fill_row[r;`full];
    .qunit.assertEquals[full`cancelled_count;2;"both cancels are counted as cancels"];
    .qunit.assertEquals[full`observed_count;8;"and set aside, not scored as misses"];
    .qunit.assertEquals[full`fill_probability;0.5;"4 fills over 8"];
    any_row:.qt.qf.exec.execution.fill_row[r;`any];
    .qunit.assertEquals[any_row`fill_count;6;"order 4 part-filled before its cancel, so it is still an any-fill"];
    .qunit.assertEquals[any_row`cancelled_count;1;"only order 6 was cancelled with nothing filled"]};

.qt.qf.exec.execution.test_fill_probability_cancel_as_failure_policy:{[t]
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_cancelled_orders[];0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;
        (enlist `cancel_policy)!enlist `failure];
    full:.qt.qf.exec.execution.fill_row[r;`full];
    .qunit.assertEquals[full`observed_count;10;"cancels are in the denominator"];
    .qunit.assertEquals[full`fill_probability;0.4;"4 fills over 10"]};

.qt.qf.exec.execution.test_fill_probability_cancel_on_the_horizon_is_a_failure:{[t]
    / Exposed for the whole horizon, then pulled: that is a miss, not a cancel.
    o:update cancel_time:submit_time+0D00:01:00 from .qt.qf.exec.execution.mk_fill_orders[] where i=9;
    full:.qt.qf.exec.execution.fill_row[.qf.exec.fill_probability_by[o;0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::];`full];
    .qunit.assertEquals[full`cancelled_count;0;"no cancel before the horizon ended"];
    .qunit.assertEquals[full`failure_count;6;"order 9 is still a failure"]};

.qt.qf.exec.execution.test_fill_probability_buckets_are_counted_separately:{[t]
    o:update sym:`GBPUSD from .qt.qf.exec.execution.mk_fill_orders[] where i in 0 6 7;
    r:.qf.exec.fill_probability_by[o;0D00:01:00;enlist `sym;.qt.qf.exec.execution.fill_as_of;::];
    gbp:first select from r where sym=`GBPUSD, target=`full;
    eur:first select from r where sym=`EURUSD, target=`full;
    .qunit.assertEquals[(gbp`fill_count;gbp`observed_count);1 3;"GBPUSD: order 0 filled, 6 and 7 did not"];
    .qunit.assertEquals[(eur`fill_count;eur`observed_count);3 7;"EURUSD: the other seven"]};

.qt.qf.exec.execution.test_fill_probability_one_row_per_horizon:{[t]
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00 0D00:02:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::];
    .qunit.assertEquals[count r;4;"two horizons by two targets"];
    long_full:first select from r where horizon=0D00:02:00, target=`full;
    .qunit.assertEquals[long_full`fill_count;5;"order 5 completes at 90s, inside two minutes"]};

.qt.qf.exec.execution.test_fill_probability_status_marks_sparse_and_empty:{[t]
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::];
    .qunit.assertEquals[distinct r`status;enlist `sparse;"ten observations is under the default floor of 30"];
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;(enlist `min_count)!enlist 10];
    .qunit.assertEquals[distinct r`status;enlist `ok;"and meets a floor of ten"];
    / At 10:00:10 the one existing order's horizon is open and nothing has happened.
    r:.qf.exec.fill_probability_by[.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00;`symbol$();2026.01.01D10:00:10.000000000;::];
    .qunit.assertEquals[distinct r`status;enlist `empty;"only censored orders: nothing observed"];
    .qunit.assertTrue[all null r`fill_probability;"and no probability, rather than a zero"]};

.qt.qf.exec.execution.test_fill_probability_no_orders_gives_no_rows:{[t]
    r:.qf.exec.fill_probability_by[0#.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00;enlist `sym;.qt.qf.exec.execution.fill_as_of;::];
    .qunit.assertEquals[count r;0;"nothing to count"];
    .qunit.assertEquals[cols r;`sym`horizon`target`order_count`fill_count`failure_count`cancelled_count`censored_count`observed_count`fill_probability`status;
        "but the columns are still there"]};

/ Private: call with one argument changed, for the refusal tests.
.qt.qf.exec.execution.fill_call:{[args] .qf.exec.fill_probability_by . args}
.qt.qf.exec.execution.fill_args:{[] (.qt.qf.exec.execution.mk_fill_orders[];0D00:01:00;`symbol$();.qt.qf.exec.execution.fill_as_of;::)}

.qt.qf.exec.execution.test_fill_probability_refuses_a_missing_column:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];0;{delete cancel_time from x}];
        "fill_probability_by: orders is missing required column(s) cancel_time";"names the missing column"]};

.qt.qf.exec.execution.test_fill_probability_refuses_a_datetime_column:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];0;{update submit_time:`datetime$submit_time from x}];
        "fill_probability_by: submit_time must be timestamp column(s)*";"a datetime is refused, not rounded"]};

.qt.qf.exec.execution.test_fill_probability_refuses_a_fill_before_its_order:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];0;{update first_fill_time:submit_time-0D00:00:01 from x where i=0}];
        "fill_probability_by: first_fill_time before submit_time*";"an event cannot precede its order"]};

.qt.qf.exec.execution.test_fill_probability_refuses_a_full_fill_without_a_first_fill:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];0;{update first_fill_time:0Np from x where i=0}];
        "fill_probability_by: an order has a full_fill_time with no first_fill_time*";"a full fill is a fill"]};

.qt.qf.exec.execution.test_fill_probability_refuses_a_non_positive_horizon:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];1;:;0D00:00:00];
        "fill_probability_by: every horizon must be positive";"a zero horizon measures nothing"]};

.qt.qf.exec.execution.test_fill_probability_refuses_an_unknown_cancel_policy:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];4;:;(enlist `cancel_policy)!enlist `ignore];
        "fill_probability_by: cancel_policy must be `exclude or `failure*";"the policy is named, not guessed"]};

.qt.qf.exec.execution.test_fill_probability_refuses_an_unknown_option:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];4;:;(enlist `min_obs)!enlist 5];
        "fill_probability_by: unknown option(s) min_obs*";"a misspelt option is not silently ignored"]};

.qt.qf.exec.execution.test_fill_probability_refuses_a_bucket_named_like_an_output:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];(0;2);:;(update target:`x from .qt.qf.exec.execution.mk_fill_orders[];enlist `target)];
        "fill_probability_by: group column(s) target would collide*";"an output column cannot also be a bucket"]};

.qt.qf.exec.execution.test_fill_probability_refuses_a_timespan_for_group_cols:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;@[.qt.qf.exec.execution.fill_args[];2;:;0D00:01];
        "fill_probability_by: group_cols must be a symbol*";"a timespan is named as a bad group_cols, not a bare 'type"]};

/ #3154: the consistency check read events after as_of. A full fill at 12:30
/ before a first fill at 13:00 contradicts itself, but as_of is 12:00 and
/ neither is known yet - the estimate scores both as not-yet, so it must not
/ throw on them. The same contradiction known at as_of still throws.
.qt.qf.exec.execution.test_fill_probability_judges_only_events_known_at_as_of:{[t]
    o:([] sym:`EURUSD`EURUSD; submit_time:2#2026.01.01D11:00:00; observed_until:2#0Np;
        first_fill_time:2026.01.01D11:00:30 2026.01.01D13:00:00; full_fill_time:0N 2026.01.01D12:30:00p; cancel_time:2#0Np);
    r:.qf.exec.fill_probability_by[o;0D00:01:00;`symbol$();2026.01.01D12:00:00;::];
    .qunit.assertEquals[exec fill_probability from r;0.5 0;"future events are not judged: one order filled in a minute, none fully"];
    .qunit.assertThrows[.qt.qf.exec.execution.fill_call;(o;0D00:01:00;`symbol$();2026.01.01D14:00:00;::);
        "fill_probability_by: an order has a full_fill_time with no first_fill_time*";"known by as_of, the contradiction is refused"]};

/ ---- venue_quality: the abstract scorecard (#338) ---------------------------
/ .
/ The computation is not written yet, so these pin the CONTRACT: every
/ argument is refused by name when it is wrong, and a valid call reaches the
/ "not implemented" throw rather than failing somewhere on the way. Each
/ asserts its message - assertError would pass on a typo here too.

.qt.qf.exec.execution.mk_vq_quotes:{[]
    ([] time:`timestamp$(); sym:`symbol$(); venue:`symbol$(); bid:`float$(); ask:`float$();
        bsize:`long$(); asize:`long$())}
.qt.qf.exec.execution.mk_vq_requests:{[]
    ([] time:`timestamp$(); sym:`symbol$(); venue:`symbol$(); size:`float$(); hit:`boolean$();
        reject:`boolean$())}
.qt.qf.exec.execution.mk_vq_trades:{[]
    ([] time:`timestamp$(); sym:`symbol$(); venue:`symbol$(); side:`long$(); price:`float$();
        pip_factor:`long$())}
.qt.qf.exec.execution.vq_call:{[args] .qf.exec.venue_quality . args}
.qt.qf.exec.execution.vq_args:{[] (.qt.qf.exec.execution.mk_vq_quotes[];.qt.qf.exec.execution.mk_vq_requests[];.qt.qf.exec.execution.mk_vq_trades[];0D01:00:00;2026.09.15D12:00:00.000000000;0D00:00:01 0D00:01:00;::)}

.qt.qf.exec.execution.test_venue_quality_is_abstract_for_now:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;.qt.qf.exec.execution.vq_args[];
        "venue_quality: not implemented yet (#338)*";"valid arguments reach the not-implemented throw"]};

.qt.qf.exec.execution.test_venue_quality_refuses_a_missing_column:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];1;{delete reject from x}];
        "venue_quality: requests is missing required column(s) reject";"requests need hit AND reject"];
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];0;{delete bsize from x}];
        "venue_quality: quotes is missing required column(s) bsize";"depth needs both sizes"];
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];2;{delete venue from x}];
        "venue_quality: trades is missing required column(s) venue";"a fill has to say where"]};

.qt.qf.exec.execution.test_venue_quality_refuses_a_non_table:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];0;:;`notatable];
        "venue_quality: quotes must be a table";"quotes are a table"]};

.qt.qf.exec.execution.test_venue_quality_refuses_a_bad_bucket_size:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];3;:;0D00:00:00];
        "venue_quality: bucket_size must be positive";"a zero-width bucket buckets nothing"];
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];3;:;`hourly];
        "venue_quality: bucket_size must be a timespan*";"a bucket_size is a timespan"]};

.qt.qf.exec.execution.test_venue_quality_refuses_a_null_as_of:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];4;:;0Np];
        "venue_quality: as_of is null";"no cutoff means hindsight can leak in"]};

.qt.qf.exec.execution.test_venue_quality_refuses_an_unknown_option:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];6;:;(enlist `foo)!enlist 1];
        "venue_quality: unknown option(s) foo - known: max_age, min_count, weights, normalize";"a typo in a key is not silently ignored"]};

.qt.qf.exec.execution.test_venue_quality_refuses_a_non_timestamp_as_of:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];4;:;2026.09.15];
        "venue_quality: as_of must be a timestamp*";"a date is not an instant"]};

.qt.qf.exec.execution.test_venue_quality_refuses_a_non_positive_horizon:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];5;:;-0D00:00:01];
        "venue_quality: every horizon must be positive";"a markout looks forward"]};

.qt.qf.exec.execution.test_venue_quality_refuses_weights_without_normalize:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];6;{[x] (enlist `weights)!enlist `spread_bps`fill_rate!0.5 0.5}];
        "venue_quality: weights need a normalize method*";"raw bps, rates and pips are not one scale"]};

.qt.qf.exec.execution.test_venue_quality_accepts_weights_with_normalize:{[t]
    .qunit.assertThrows[.qt.qf.exec.execution.vq_call;@[.qt.qf.exec.execution.vq_args[];6;{[x] `weights`normalize!(`spread_bps`fill_rate!0.5 0.5;`zscore)}];
        "venue_quality: not implemented yet (#338)*";"a complete opts gets as far as the computation"]};


.qt.qf.exec.execution.test_markout_at_horizons_on_no_trades_is_empty_not_an_error:{[t]
    / (til 0) cross ... is a general empty list, and indexing it threw.
    tr:([] sym:`symbol$(); time:`timestamp$(); side:`long$(); price:`float$(); pip_factor:`long$());
    qs:([] sym:enlist `EURUSD; time:enlist 2026.01.01D00:00:00.000000000; mid:enlist 1.1);
    r:.qf.exec.markout_at_horizons[qs;tr;0D00:00:01 0D00:00:10];
    .qunit.assertEquals[(count r;`markout_pips in cols r);(0;1b);"no rows, and the columns a caller selects"]};

/ #2433: a keyed fills table passed the column check, then indexing it by row
/ number looked the numbers up as keys and threw a bare 'length.
.qt.qf.exec.execution.test_markout_at_horizons_accepts_keyed_trades:{[t]
    tr:([] sym:`EURUSD`EURUSD; time:2026.01.02D10:00:00.000000000 2026.01.02D10:00:05.000000000; side:1 -1; price:1.1 1.1001; pip_factor:10000 10000; fill_id:(enlist "a";enlist "b"));
    qs:([] sym:4#`EURUSD; time:2026.01.02D10:00:00.000000000+(1000000000*0 1 5 6); mid:1.1 1.1002 1.1001 1.0999);
    r:.qf.exec.markout_at_horizons[qs;`fill_id xkey tr;0D00:00:01];
    .qunit.assertEquals[r`fill_id;(enlist "a";enlist "b");"keyed fills mark out, carrying the key"];
    .qunit.assertEquals[r;.qf.exec.markout_at_horizons[qs;tr;0D00:00:01];"the same rows as the unkeyed fills"]};

/ --- #3145: a markout's reference must be fresh and positive -----------------

.qt.qf.exec.execution.test_markout_at_horizons_nulls_a_quote_older_than_reference_max_age:{[t]
    / a day-old mid used to set a -500 pip markout with full confidence
    quotes:([] sym:`EURUSD`EURUSD; time:2026.09.16D10:00:00 2026.09.17D10:00:00; mid:1.0500 1.1000);
    trades:([] sym:enlist `EURUSD; time:enlist 2026.09.17D09:59:59; side:enlist 1; price:enlist 1.1000; pip_factor:enlist 10000);
    r:.qf.exec.markout_at_horizons[quotes;trades;0D00:00:00.5 0D00:00:01];
    .qunit.assertTrue[null first r`ref_price;"the only quote at 09:59:59.5 is a day old: no reference"];
    .qunit.assertTrue[null first r`markout_pips;"and no markout"];
    .qunit.assertEquals[last r`markout_pips;0f;"the fresh quote at 10:00:00 still prices"];
    / the limit is .qf.mkt.reference_max_age; markout_at_horizons_within takes another
    w:.qf.exec.markout_at_horizons_within[quotes;trades;0D00:00:00.5 0D00:00:01;0Wn];
    .qt.support.assertApprox[first w`markout_pips;-500f;1e-6;"with no limit the old quote is read, as asked"];
    .qunit.assertEquals[cols w;cols r;"the same shape"];
    .qunit.assertThrows[{[x] .qf.exec.markout_at_horizons_within[x 0;x 1;0D00:00:01;5]};(quotes;trades);"markout_at_horizons: max_age must be a timespan*";"a bare number is refused"];
    .qunit.assertThrows[{[x] .qf.exec.markout_at_horizons_within[x 0;x 1;0D00:00:01;neg 0D00:00:01]};(quotes;trades);"markout_at_horizons: max_age must not be negative";"a negative age is refused"]};

.qt.qf.exec.execution.test_markout_at_horizons_nulls_a_mid_that_is_not_positive:{[t]
    / a zero mid used to give -11000 pips
    quotes:([] sym:`EURUSD`EURUSD`EURUSD; time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02; mid:1.1 0 -1.1);
    trades:([] sym:enlist `EURUSD; time:enlist 2026.09.17D10:00:00; side:enlist 1; price:enlist 1.1000; pip_factor:enlist 10000);
    r:.qf.exec.markout_at_horizons[quotes;trades;0D00:00:00 0D00:00:01 0D00:00:02];
    .qunit.assertEquals[r`markout_pips;0 0n 0n;"a zero or negative mid is no reference"]};

.qt.qf.exec.execution.test_fill_probability_reads_the_as_of_argument_not_an_as_of_column_of_the_orders:{[t]
    / #3200: orders carrying their own as_of column (the decision snapshot's time) shadowed the parameter inside
    / `where submit_time<=as_of`, so an order submitted an hour after the cutoff was counted, and censored.
    cutoff:2026.01.01D12:00:00.000000000;
    o:([] sym:`EURUSD`EURUSD; submit_time:(cutoff-0D00:10;cutoff+0D01:00); observed_until:2#0Np;
        first_fill_time:(cutoff-0D00:09:30;cutoff+0D01:00:10); full_fill_time:2#0Np; cancel_time:2#0Np);
    plain:.qf.exec.fill_probability_by[o;0D00:01;`symbol$();cutoff;::];
    carried:.qf.exec.fill_probability_by[update as_of:submit_time from o;0D00:01;`symbol$();cutoff;::];
    .qunit.assertEquals[exec order_count from carried;1 1;"one order existed at the cutoff, whatever columns it carries"];
    .qunit.assertEquals[exec censored_count from carried;0 0;"the later order is not there yet, so not censored"];
    .qunit.assertEquals[`horizon`target`order_count`fill_count`censored_count#carried;`horizon`target`order_count`fill_count`censored_count#plain;"the same as without the column"]};

/ --- a missing pip factor is the pair's own, a bad one is refused (#3145 REF-14) -

.qt.qf.exec.execution.test_markout_at_horizons_takes_the_pairs_pip_factor_when_none_is_given:{[t]
    quotes:([] sym:`USDJPY`USDJPY; time:2024.01.01D09:00:00 2024.01.01D09:00:01; mid:150.00 150.10);
    trades:([] sym:enlist `USDJPY; time:enlist 2024.01.01D09:00:00; side:enlist 1; price:enlist 150.00);
    r:.qf.exec.markout_at_horizons[quotes;trades;0D00:00:01];
    .qt.support.assertApprox[r`markout_pips;enlist 10f;1e-9;"0.10 on USDJPY is 10 pips, not the 1000 a caller's 10000 gave"];
    r:.qf.exec.markout_at_horizons[quotes;update pip_factor:0N from trades;0D00:00:01];
    .qt.support.assertApprox[r`markout_pips;enlist 10f;1e-9;"a null factor is the pair's too"];
    r:.qf.exec.markout_at_horizons[quotes;update pip_factor:1 from trades;0D00:00:01];
    .qt.support.assertApprox[r`markout_pips;enlist 0.1;1e-9;"a given factor is used as given (a custom unit)"]};

.qt.qf.exec.execution.test_markout_at_horizons_refuses_a_pip_factor_that_is_not_positive:{[t]
    quotes:.qt.qf.exec.execution.mk_mid_quotes[];
    {[quotes;pf] .qunit.assertThrows[.qf.exec.markout_at_horizons[quotes;;0D00:00:01];update pip_factor:pf from .qt.qf.exec.execution.mk_markout_trades[];
        "markout_at_horizons: pip_factor must be positive and finite*";"a factor of ",string[pf]," read every markout as 0 or flipped"]}[quotes] each 0 -10000;
    .qunit.assertThrows[.qf.exec.markout_at_horizons[quotes;;0D00:00:01];update pip_factor:0w from .qt.qf.exec.execution.mk_markout_trades[];
        "markout_at_horizons: pip_factor must be positive and finite*";"an infinite factor"]};

.qt.qf.exec.execution.test_hit_and_reject_ratio_by_refuse_a_bucket_size_that_is_not_positive:{[t]
    reqs:update reject:not hit from .qt.qf.exec.execution.mk_hit_ratio_requests[];
    t0:2026.01.01D08:00:00.000000000;
    hit:{[reqs;t0;b] .qf.exec.hit_ratio_by[reqs;t0;t0+3D;b;`symbol$();`count]}[reqs;t0];
    rej:{[reqs;t0;b] .qf.exec.reject_ratio_by[reqs;t0;t0+3D;b;`symbol$();`count]}[reqs;t0];
    .qunit.assertThrows[hit;0D;"hit_ratio_by: bucket_size must be positive";"zero would put every request in a null-time bucket"];
    .qunit.assertThrows[hit;neg 0D01;"hit_ratio_by: bucket_size must be positive";"a negative one would label rows with a later time"];
    .qunit.assertThrows[rej;0D;"reject_ratio_by: bucket_size must be positive";"the reject mirror: zero"];
    .qunit.assertThrows[rej;neg 0D01;"reject_ratio_by: bucket_size must be positive";"the reject mirror: negative"];
    .qunit.assertThrows[hit;1j;"hit_ratio_by: bucket_size must be a timespan*";"not a timespan"];
    .qunit.assertEquals[count hit 0Nn;1;"a null bucket_size still means no bucketing"]};

/ A 32-bit int size sums past 2^31: vwap and the hit ratio read it as float (#3634 r3b).
.qt.qf.exec.execution.test_vwap_and_amount_ratios_do_not_overflow_on_int_sizes:{[t]
    .qunit.assertEquals[.qf.exec.vwap[1.1 1.1;2#1500000000i];1.1;"int sizes sum as float"];
    .qunit.assertEquals[(.qf.exec.vwap_expanding[1.1 1.1;2#1500000000i]) 1;1.1;"expanding too"];
    rq:([] time:2026.01.05D10:00:00+0D00:00:01*til 4; sym:`EURUSD; hit:1010b; size:4#1500000000i);
    r:.qf.exec.hit_ratio_by[rq;2026.01.05D00:00:00.000000000;2026.01.06D00:00:00.000000000;0Nn;();`amount];
    .qunit.assertEquals[r`hit_ratio;enlist 0.5;"half the size hit"]};

/ A range_from/range_to column must not shadow the window parameters (#3200 shape).
.qt.qf.exec.execution.test_window_ignores_range_columns_in_requests:{[t]
    rq:([] time:2026.01.05D10:00:00+0D00:00:01*til 4; sym:`EURUSD; hit:1100b; reject:0011b; size:4#1e6; range_to:4#2026.01.06D00:00:00.000000000);
    a:2026.01.05D00:00:00.000000000; b:2026.01.05D10:00:02.000000000;
    .qunit.assertEquals[(.qf.exec.hit_ratio_by[rq;a;b;0Nn;();`count])`hit_ratio;enlist 1f;"only the first two requests are in the window"];
    .qunit.assertEquals[(.qf.exec.reject_ratio_by[rq;a;b;0Nn;();`count])`reject_ratio;enlist 0f;"reject mirror"]};

.qt.qf.exec.execution.test_ratio_by_refuses_a_group_column_named_like_an_output:{[t]
    rq:([] time:2026.01.05D10:00:00+0D00:00:01*til 4; sym:`EURUSD; hit:1010b; reject:0101b; size:4#1e6);
    a:2026.01.05D00:00:00.000000000; b:2026.01.06D00:00:00.000000000;
    .qunit.assertThrows[.qf.exec.hit_ratio_by[rq;a;b;0D00:00:02;;`count];`time;"*group column(s) time would collide*";"time group with a bucket"];
    .qunit.assertThrows[.qf.exec.reject_ratio_by[update reject_ratio:`a from rq;a;b;0Nn;;`count];`reject_ratio;"*group column(s) reject_ratio would collide*";"output name"];
    .qunit.assertEquals[count .qf.exec.hit_ratio_by[rq;a;b;0Nn;`sym`sym;`count];1;"a repeated group column is read once"]};

.qt.qf.exec.execution.test_ratio_by_reads_a_keyed_requests_table:{[t]
    rq:([] time:2026.01.05D10:00:00+0D00:00:01*til 4; sym:`EURUSD; hit:1010b; reject:0101b; size:4#1e6; rid:til 4);
    a:2026.01.05D00:00:00.000000000; b:2026.01.06D00:00:00.000000000;
    .qunit.assertEquals[.qf.exec.hit_ratio_by[`rid xkey rq;a;b;0Nn;();`count];.qf.exec.hit_ratio_by[rq;a;b;0Nn;();`count];"keyed = unkeyed"];
    .qunit.assertEquals[.qf.exec.reject_ratio_by[`rid xkey rq;a;b;0Nn;();`count];.qf.exec.reject_ratio_by[rq;a;b;0Nn;();`count];"keyed = unkeyed, reject"]};

.qt.qf.exec.execution.test_a_keyed_quotes_table_is_read_as_its_rows_by_the_cross_markouts:{[t]
    t0:2026.01.01D10:00:00.000000000;
    q:`sym`time xasc ([] time:4#t0+0D00:00:01*0 1; sym:`EURUSD`EURUSD`GBPUSD`GBPUSD; bid_prices:enlist each 1.1000 1.1004 1.3000 1.3004; bid_sizes:4#enlist enlist 1e6; ask_prices:enlist each 1.1002 1.1006 1.3002 1.3006; ask_sizes:4#enlist enlist 1e6);
    k:`sym xkey q;
    .qunit.assertEquals[.qf.exec.cross_markout_decomp[k;`EURUSD;t0;t0+0D00:00:01;10000;1];.qf.exec.cross_markout_decomp[q;`EURUSD;t0;t0+0D00:00:01;10000;1];"cross_markout_decomp"];
    h:0D00:00:00 0D00:00:01;
    .qunit.assertEquals[.qf.exec.cross_markout_at_horizons[k;`EURUSD;t0;1;1.1003;10000;h;1];.qf.exec.cross_markout_at_horizons[q;`EURUSD;t0;1;1.1003;10000;h;1];"cross_markout_at_horizons"];
    .qunit.assertEquals[.qf.exec.cross_impact_at_horizons[k;`EURUSD;`GBPUSD;t0;1;10000;h;1];.qf.exec.cross_impact_at_horizons[q;`EURUSD;`GBPUSD;t0;1;10000;h;1];"cross_impact_at_horizons"]};

.qt.qf.exec.execution.test_fill_probability_by_reads_a_0Wn_horizon_as_open_ended:{[t]
    / submit_time+0Wn wrapped, so nothing was filled
    o:.qt.qf.exec.execution.mk_fill_orders[];
    r:.qf.exec.fill_probability_by[o;0Wn;`symbol$();2026.01.01D23:00:00.000000000;::];
    .qunit.assertEquals[(.qt.qf.exec.execution.fill_row[r;`any])`censored_count;10;"an open horizon never ends by as_of: every order is censored, none wrongly failed"];
    .qunit.assertTrue[null (.qt.qf.exec.execution.fill_row[r;`any])`probability;"so it reads as no data, not a probability of 0"]};

.qt.qf.exec.execution.test_ratio_by_buckets_with_a_column_named_bucket_size:{[t]
    / a bucket_size group column shadowed the parameter inside qSQL
    T:2026.09.17D10:00:00.000000000;
    r:([] time:T+0D00:00:01*til 6; hit:1 0 1 1 0 1f; reject:0 1 0 0 1 0f; size:6#1f; bucket_size:`a`a`b`b`a`b);
    h:.qf.exec.hit_ratio_by[r;T;T+1D;0D00:00:03;enlist `bucket_size;`count];
    .qunit.assertEquals[h`hit_ratio;0.5 1 0 1f;"hit ratio per bucket and group"];
    j:.qf.exec.reject_ratio_by[r;T;T+1D;0D00:00:03;enlist `bucket_size;`count];
    .qunit.assertEquals[j`reject_ratio;0.5 0 1 0f;"reject ratio per bucket and group"]};

.qt.qf.exec.execution.test_fill_probability_by_huge_finite_horizon_does_not_wrap:{[t]
    o:.qt.qf.exec.execution.mk_fill_orders[];
    r:.qf.exec.fill_probability_by[o;106751D;`symbol$();2026.01.01D23:00:00.000000000;::];
    .qunit.assertEquals[(.qt.qf.exec.execution.fill_row[r;`any])`censored_count;10;"a horizon past the clock is censored, not wrapped into a fail"]};

.qt.qf.exec.execution.test_int_quotes_do_not_wrap_at_32_bits:{[t]
    / 1e6 * 3000 = 3e9, past an int's 2.1e9
    .qunit.assertEquals[.qf.exec.slippage[1;16000i;19000i;1000000i];3000000000j;"slippage"];
    .qunit.assertEquals[.qf.exec.eff_spread[1;19000i;16000i;1000000i];6000000000j;"eff_spread"];
    .qunit.assertEquals[.qf.exec.markout[1;16000i;19000i;1000000i];3000000000j;"markout"]};
