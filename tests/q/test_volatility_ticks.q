// test_volatility_ticks.q - tests for src/market_data/volatility_ticks.q, measures 21-27 of #3064. Values are worked by
// hand in the comment above each; the shared fixtures are in test_volatility.q.

.qt.qf.mkt.volatility_ticks.test_tick_balance_is_up_less_down_over_the_pairs:{[t]
    / mids 100 101 101 100.5: moves +1, 0, -0.5; one up, one down, three pairs: (1-1)/3 = 0
    .qunit.assertEquals[.qf.mkt.vol_tick_balance[.qt.qf.mkt.volatility.book 100 101 101 100.5;::];0f;"balanced"];
    / 100 101 102 102: moves +1 +1 0: (2-0)/3
    .qt.support.assertApprox[enlist .qf.mkt.vol_tick_balance[.qt.qf.mkt.volatility.book 100 101 102 102f;::];enlist 2f%3f;1e-15;"two thirds up"];
    .qunit.assertEquals[.qf.mkt.vol_tick_balance[.qt.qf.mkt.volatility.book 102 101 100f;::];-1f;"all down"];
    / a null mid is skipped, the move spans it: 100 null 101 is one pair
    .qunit.assertEquals[.qf.mkt.vol_tick_balance[.qt.qf.mkt.volatility.book 100 0n 101f;::];1f;"the null mid is left out"]};

.qt.qf.mkt.volatility_ticks.test_tick_reversal_is_the_share_of_nonzero_moves_that_change_direction:{[t]
    / 100 101 100 101: moves +1 -1 +1: two of two consecutive pairs flip: 1
    .qunit.assertEquals[.qf.mkt.vol_tick_reversal[.qt.qf.mkt.volatility.book 100 101 100 101f;::];1f;"a bounce"];
    / 100 101 102 101 100: +1 +1 -1 -1: pairs (+,+) (+,-) (-,-): one flip of three
    .qt.support.assertApprox[enlist .qf.mkt.vol_tick_reversal[.qt.qf.mkt.volatility.book 100 101 102 101 100f;::];enlist 1f%3f;1e-15;"a tent"];
    / zero moves are not moves: 100 101 101 100: +1 0 -1: nonzero +1 -1: one pair, one flip
    .qunit.assertEquals[.qf.mkt.vol_tick_reversal[.qt.qf.mkt.volatility.book 100 101 101 100f;::];1f;"flat stretches skipped"];
    .qunit.assertEquals[.qf.mkt.vol_tick_reversal[.qt.qf.mkt.volatility.book 100 101 102f;::];0f;"a trend: two moves, one pair, no flip"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_reversal[.qt.qf.mkt.volatility.book 100 101 101f;::];"one nonzero move has no pair"]};

.qt.qf.mkt.volatility_ticks.test_tick_intensity_is_moves_per_second_of_the_span:{[t]
    / 10:00:00 .. 10:00:04, mids 100 101 101 102 102: two moves in 4 seconds: 0.5
    .qunit.assertEquals[.qf.mkt.vol_tick_intensity[.qt.qf.mkt.volatility.book 100 101 101 102 102f;::];0.5;"two moves in four seconds"];
    .qunit.assertEquals[.qf.mkt.vol_tick_intensity[.qt.qf.mkt.volatility.book 100 100 100f;::];0f;"a still mid"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_intensity[([] time:2#2026.09.17D10:00:00.000000000;mid:100 101f);::];"two books at one instant: no span"]};

.qt.qf.mkt.volatility_ticks.test_tick_intensity_spans_to_the_windows_last_row:{[t]
    / #3376: mids 100 101 102 at 0, 1 and 2 s, then one-sided books (null mid) at 3 s and 10 s. Two moves over the
    / window's 10 s is 0.2/s, the span Hawkes measures; to the last priced row (2 s) it read 1/s.
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*0 1 2 3 10; mid:100 101 102 0n 0n);
    .qunit.assertEquals[.qf.mkt.vol_tick_intensity[w;::];0.2;"two moves in the window's ten seconds"];
    .qunit.assertEquals[.qf.mkt.vol_mid_events[w]`span;10f;"the Hawkes span agrees"];
    / one priced mid and a one-sided tail: no move could be seen, null as with one mid
    .qunit.assertTrue[null .qf.mkt.vol_tick_intensity[([] time:2026.09.17D10:00:00.000000000+1000000000*0 5; mid:100 0n);::];"one priced mid"]};

.qt.qf.mkt.volatility_ticks.test_tick_move_is_the_mean_absolute_nonzero_move_in_ticks:{[t]
    / mids 100 100.5 100.5 99.5, tick 0.25: moves +0.5 0 -1: nonzero |0.5| |1| mean 0.75; /0.25 = 3 ticks
    .qunit.assertEquals[.qf.mkt.vol_tick_move[.qt.qf.mkt.volatility.book 100 100.5 100.5 99.5;enlist[`tick]!enlist 0.25];3f;"three ticks"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_move[.qt.qf.mkt.volatility.book 100 100f;enlist[`tick]!enlist 0.25];"never moves: no move to average"];
    .qunit.assertThrows[{.qf.mkt.vol_tick_move[.qt.qf.mkt.volatility.book 100 101f;::]};();"vol_tick_move: param tick must be the positive price increment*";"the tick is required"];
    .qunit.assertThrows[{.qf.mkt.vol_tick_move[.qt.qf.mkt.volatility.book 100 101f;enlist[`tick]!enlist 0f]};();"vol_tick_move: param tick must be the positive price increment*";"and positive"]};

.qt.qf.mkt.volatility_ticks.test_tick_levels_counts_the_distinct_mids_or_the_distinct_ticks:{[t]
    w:.qt.qf.mkt.volatility.book 100 100.5 100 100.5 101;
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[w;::];3f;"three exact levels: 100, 100.5, 101"];
    / jitter below a tick: 100.01 and 100.02 are one level at tick 0.1 (round 1000), 100.5 another (1005)
    j:.qt.qf.mkt.volatility.book 100.01 100.02 100.5;
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[j;::];3f;"jitter is three levels without a tick"];
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[j;enlist[`tick]!enlist 0.1];2f;"two with it"]};

.qt.qf.mkt.volatility_ticks.test_tick_run_is_the_longest_streak_of_one_sign:{[t]
    / 100 101 102 103 102 103: moves + + + - +: the longest streak is three
    .qunit.assertEquals[.qf.mkt.vol_tick_run[.qt.qf.mkt.volatility.book 100 101 102 103 102 103f;::];3f;"three up moves"];
    / a flat stretch does not break a streak: 100 101 101 102: + 0 + -> one streak of two
    .qunit.assertEquals[.qf.mkt.vol_tick_run[.qt.qf.mkt.volatility.book 100 101 101 102f;::];2f;"zero moves are skipped"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_run[.qt.qf.mkt.volatility.book 100 100 100f;::];"never moves"]};

.qt.qf.mkt.volatility_ticks.test_trade_rate_is_trades_per_second_over_the_span_or_the_stated_window:{[t]
    / 4 trades from 10:00:00 to 10:00:03: 3 gaps over 3 s (#3154: was 4 / 3)
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*0 1 2 3;price:100 100 100 100f);
    .qt.support.assertApprox[enlist .qf.mkt.vol_trade_rate[w;::];enlist 1f;1e-15;"over the span"];
    / over a stated window of 8 seconds: 4 / 8
    .qunit.assertEquals[.qf.mkt.vol_trade_rate[w;enlist[`window]!enlist 0D00:00:08];0.5;"over the window"];
    .qunit.assertTrue[null .qf.mkt.vol_trade_rate[([] time:2#2026.09.17D10:00:00.000000000;price:100 100f);::];"two trades at one instant: no span"]};

/ ---- params out of range throw, whatever the window's length ----

.qt.qf.mkt.volatility_ticks.test_tick_levels_and_trade_rate_refuse_an_out_of_range_param_instead_of_ignoring_it:{[t]
    short:.qt.qf.mkt.volatility.book enlist 100f;
    long:.qt.qf.mkt.volatility.rich_book[];
    levels:{[w] .qf.mkt.vol_tick_levels[w;enlist[`tick]!enlist -0.25]};
    .qunit.assertThrows[levels;short;"vol_tick_levels: param tick must be the positive price increment*";"a negative tick, one row"];
    .qunit.assertThrows[levels;long;"vol_tick_levels: param tick must be the positive price increment*";"a negative tick, forty rows (was exact mids)"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_tick_levels[w;enlist[`tick]!enlist 0f]};long;"vol_tick_levels: param tick must be the positive price increment*";"a zero tick"];
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[long;::];.qf.mkt.vol_tick_levels[long;enlist[`tick]!enlist 0n];"a null tick still means exact mids"];
    / tick_move throws for the same value, with the same words
    .qunit.assertThrows[{[w] .qf.mkt.vol_tick_move[w;enlist[`tick]!enlist -0.25]};long;"vol_tick_move: param tick must be the positive price increment*";"tick_move agrees"];
    rate:{[w] .qf.mkt.vol_trade_rate[w;enlist[`window]!enlist 0D]};
    trades:.qt.qf.mkt.volatility.rich_trades[];
    .qunit.assertThrows[rate;1#trades;"vol_trade_rate: param window must be a positive timespan";"a zero window, one trade"];
    .qunit.assertThrows[rate;trades;"vol_trade_rate: param window must be a positive timespan";"a zero window, forty trades (was null)"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_trade_rate[w;enlist[`window]!enlist -0D00:00:10]};trades;"vol_trade_rate: param window must be a positive timespan";"a negative window"];
    .qunit.assertEquals[.qf.mkt.vol_trade_rate[trades;enlist[`window]!enlist 0D00:00:40];1f;"a stated window of the span's length counts the same seconds"]};

/ #3154: the measure read n/span and trade_arrival_rate (n-1)/span, 1.5 and 1.0
/ for the same three trades a second apart. One rule, span_arrival_rate.
.qt.qf.mkt.volatility_ticks.test_trade_rate_over_the_span_is_trade_arrival_rate:{[t]
    tape:([] time:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:02; sym:3#`EURUSD; action:3#`trade; side:1 1 1; size:3#1f; price:3#100f);
    .qunit.assertEquals[.qf.mkt.vol_trade_rate[select time, price from tape;::];.qf.mkt.trade_arrival_rate tape;"the same rate"];
    .qunit.assertEquals[.qf.mkt.trade_arrival_rate tape;1f;"two gaps of a second"]};

.qt.qf.mkt.volatility_ticks.test_a_mid_that_is_not_a_price_is_left_out_of_the_tick_proxies:{[t]
    / #3200: a zero mid (a withdrawn book's placeholder) was read as a price - a move to 0 and back, 668 ticks of 0.1
    w:.qt.qf.mkt.volatility.book 100 100.1 0 100.2;
    clean:.qt.qf.mkt.volatility.book 100 100.1 100.2;
    .qt.support.assertApprox[enlist .qf.mkt.vol_tick_move[w;enlist[`tick]!enlist 0.1];enlist 1f;1e-9;"two moves of one tick, the zero left out"];
    .qunit.assertEquals[.qf.mkt.vol_tick_reversal[w;::];.qf.mkt.vol_tick_reversal[clean;::];"no reversal through the zero"];
    .qunit.assertEquals[.qf.mkt.vol_tick_balance[w;::];1f;"two up moves out of two"];
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[w;::];3f;"three levels, the zero not one of them"];
    .qunit.assertEquals[.qf.mkt.vol_tick_run[w;::];2f;"one run of two"];
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[.qt.qf.mkt.volatility.book 100 0w -1 100;::];1f;"infinite and negative mids too"]};

.qt.qf.mkt.volatility_ticks.test_trade_rate_over_a_stated_window_counts_one_trade_and_none:{[t]
    / #3200: over a stated window the rate is n / window whatever n is - one trade in 60s is 1/60, none is 0 - where the
    / two-row minimum nulled both
    t0:2026.09.17D10:00:00.000000000;
    win:enlist[`window]!enlist 0D00:01;
    .qt.support.assertApprox[enlist .qf.mkt.vol_trade_rate[([] time:enlist t0;price:enlist 100f);win];enlist 1%60;1e-15;"one trade"];
    .qunit.assertEquals[.qf.mkt.vol_trade_rate[([] time:`timestamp$();price:`float$());win];0f;"no trade"];
    .qt.support.assertApprox[enlist .qf.mkt.vol_trade_rate[([] time:t0+0 1000000000;price:100 100f);win];enlist 2%60;1e-15;"two trades"];
    .qunit.assertTrue[null .qf.mkt.vol_trade_rate[([] time:enlist t0;price:enlist 100f);::];"over the trades' own span one trade is still no span"]};

.qt.qf.mkt.volatility_ticks.test_tick_levels_round_a_half_tick_the_same_on_every_interpreter:{[t]
    / #3265: 1.10005 is 11000.5 ticks of 0.0001; `long$ made it 11001 on KDB-X and 11000 on PeachQ. Half away from zero:
    / 11000.5 11001.5 11002.5 11003.5 are 11001 11002 11003 11004, four levels. Until #3340 1.10015%0.0001 landed a hair
    / below 11001.5 and rounded down to 11001, merging the first two.
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 4; mid:1.10005 1.10015 1.10025 1.10035);
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[w;enlist[`tick]!enlist 0.0001];4f;"four levels on both interpreters"]};

.qt.qf.mkt.volatility_ticks.test_an_infinite_tick_is_refused:{[t]
    / #3265: tick 0w passed the positive check and read every move as zero ticks.
    w:([] time:2026.09.17D10:00:00.000000000+1000000000*til 3; mid:100 100.5 100.5);
    .qunit.assertThrows[{[w] .qf.mkt.vol_tick_move[w;enlist[`tick]!enlist 0w]};w;"vol_tick_move: param tick must be finite";"tick_move"];
    .qunit.assertThrows[{[w] .qf.mkt.vol_tick_levels[w;enlist[`tick]!enlist 0w]};w;"vol_tick_levels: param tick must be finite";"tick_levels"]};

.qt.qf.mkt.volatility_ticks.test_a_symmetric_spread_change_is_no_move:{[t]
    / #3340: bids 1.00002/1.00001 against asks 1.00004/1.00005 keep the mid at 1.00003 throughout. The mids differ by an ulp,
    / which the tick measures counted as moves (balance 1/3, reversal 1, intensity 1/s, run 1, 2.2e-11 ticks, 2 levels).
    bk:([] t:2026.09.17D10:00:00+1000000000*til 4; bid_prices:enlist each 1.00002 1.00001 1.00002 1.00001;
        bid_sizes:4#enlist enlist 1e6; ask_prices:enlist each 1.00004 1.00005 1.00004 1.00005; ask_sizes:4#enlist enlist 1e6);
    w:.qf.mkt.vol_book[bk;`t];
    .qunit.assertEquals[.qf.mkt.vol_tick_balance[w;::];0f;"balance: three zero moves"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_reversal[w;::];"reversal: no non-zero move"];
    .qunit.assertEquals[.qf.mkt.vol_tick_intensity[w;::];0f;"intensity: no move in 3 s"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_run[w;::];"run: the mid never moves"];
    .qunit.assertTrue[null .qf.mkt.vol_tick_move[w;enlist[`tick]!enlist 0.00001];"tick_move: the mid never moves"];
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[w;::];1f;"one level without a tick"];
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[w;enlist[`tick]!enlist 0.00001];1f;"one level with one"];
    / the Hawkes events read the same rule: no change
    .qunit.assertEquals[(.qf.mkt.vol_mid_events w)`events;`float$();"no Hawkes event"]};

.qt.qf.mkt.volatility_ticks.test_tick_levels_keeps_half_tick_mids_a_tick_apart_distinct:{[t]
    / #3340: mids 1.100035 and 1.100045 (one-pip spreads) are 110003.5 and 110004.5 ticks, so 110004 and 110005: two levels.
    / The mids are built as the job builds them, 0.5*(bid+ask) of decimal-parsed prices, which put 1.100045 a hair below the half.
    b:"F"$("1.10003";"1.10004"); a:"F"$("1.10004";"1.10005");
    w:([] time:2026.09.17D10:00:00 2026.09.17D10:00:01; mid:0.5*b+a);
    .qunit.assertEquals[.qf.mkt.vol_tick_levels[w;enlist[`tick]!enlist 0.00001];2f;"two levels"]};
