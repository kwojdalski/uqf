// test_benchmarks_cost.q - tests for src/execution/benchmarks_cost.q: the post-trade reversion, the spread capture, the
// square-root impact estimate and the volatility-normalised cost (#3067). Values are worked by hand in the comment above
// each; the shared fixtures are in test_benchmarks.q.

.qt.qf.exec.benchmarks_cost.test_reversion_is_the_cost_of_the_price_against_the_mid_after_the_trade:{[t]
    / a buy at 1.1; the mid is 1.1 one second later and 1.0 ten seconds later; costs 1e4*(1.1-m)/m: 0 and 1e4*0.1/1.0 = 1000 bps
    book:.qt.qf.exec.benchmarks.book[1 10;1.1 1.0];
    m:enlist[`book]!enlist book;
    judged:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    p:enlist[`horizons]!enlist 0D00:00:01 0D00:00:10;
    .qt.support.assertApprox[.qf.exec.bench_reversion[judged;m;p];enlist 1000f;1e-9;"the cost at the last horizon"];
    / a sell at 1.1 with the mid at 1.2 ten seconds later: -1 * 1e4*(1.1-1.2)/1.2 = 833.3333 - the seller left money on the table
    sell:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;-1];
    up:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[1 10;1.1 1.2];
    .qt.support.assertApprox[.qf.exec.bench_reversion[sell;up;p];enlist 833.3333333;1e-6;"a seller whose price was then beaten pays the same way"];
    / a buy whose price then kept rising (mid 1.2): 1e4*(1.1-1.2)/1.2 = -833.33, the trade was cheap
    .qt.support.assertApprox[.qf.exec.bench_reversion[judged;up;p];enlist -833.3333333;1e-6;"no reversion: negative, the price kept going"]};

.qt.qf.exec.benchmarks_cost.test_reversion_reads_the_end_or_the_peak_of_the_curve:{[t]
    / mids 0.5 at 1s and 1.0 at 10s for a buy at 1.1: costs 1e4*0.6/0.5 = 12000 and 1e4*0.1/1.0 = 1000
    m:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[1 10;0.5 1.0];
    judged:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    .qt.support.assertApprox[.qf.exec.bench_reversion[judged;m;`horizons`stat!(0D00:00:01 0D00:00:10;`end)];enlist 1000f;1e-9;"the end: the last horizon"];
    .qt.support.assertApprox[.qf.exec.bench_reversion[judged;m;`horizons`stat!(0D00:00:01 0D00:00:10;`peak)];enlist 12000f;1e-9;"the peak: the cost furthest from zero"];
    / the horizons are sorted, so the order given does not matter
    .qt.support.assertApprox[.qf.exec.bench_reversion[judged;m;`horizons`stat!(0D00:00:10 0D00:00:01;`end)];enlist 1000f;1e-9;"the last horizon is the longest"];
    / a curve read by curve_shape: the same peak and end it reports
    s:.qf.exec.curve_shape[0D00:00:01 0D00:00:10;12000 1000f];
    .qunit.assertEquals[(s`peak;s`end);12000 1000f;"the curve functions are the ones used"]};

/ #3102 item 33: one lookup over every (horizon, trade) pair keeps each trade on its own horizons.
.qt.qf.exec.benchmarks_cost.test_reversion_of_many_trades_stays_aligned_per_trade_and_horizon:{[t]
    / mids 1.0 at 1s, 0.5 at 10s, 2.0 at 96s, 4.0 at 105s. A buy at 1.1 at second 0 pays 1e4*0.1/1.0 = 1000 at 1s and
    / 1e4*0.6/0.5 = 12000 at 10s; the same buy at second 95 sees 96s and 105s: 1e4*(1.1-2)/2 = -4500 and 1e4*(1.1-4)/4 = -7250.
    m:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[1 10 96 105;1.0 0.5 2.0 4.0];
    two:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1],.qt.qf.exec.benchmarks.trade[95;1.1;1e6;1];
    .qt.support.assertApprox[.qf.exec.bench_reversion[two;m;`horizons`stat!(0D00:00:01 0D00:00:10;`end)];12000 -7250f;1e-9;"each trade's last horizon is its own"];
    .qt.support.assertApprox[.qf.exec.bench_reversion[two;m;`horizons`stat!(0D00:00:01 0D00:00:10;`peak)];12000 -7250f;1e-9;"and so is its peak"];
    .qt.support.assertApprox[.qf.exec.bench_reversion[reverse two;m;`horizons`stat!(0D00:00:10 0D00:00:01;`end)];-7250 12000f;1e-9;"in whatever order the trades and horizons come"];
    .qunit.assertEquals[count .qf.exec.bench_reversion[0#two;m;`horizons`stat!(0D00:00:01 0D00:00:10;`end)];0;"no trades, no values"]};

.qt.qf.exec.benchmarks_cost.test_reversion_is_null_when_any_horizon_is_unpriced:{[t]
    / a book at 1s only: the 10s horizon is 9 seconds past it, stale at the default 5 seconds
    m:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[enlist 1;enlist 1.0];
    judged:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    p:enlist[`horizons]!enlist 0D00:00:01 0D00:00:10;
    .qunit.assertTrue[null first .qf.exec.bench_reversion[judged;m;p];"a curve with a hole is not read"];
    .qunit.assertTrue[not null first .qf.exec.bench_reversion[judged;m;`horizons`max_age!(0D00:00:01 0D00:00:10;0D00:00:10)];"unless max_age allows"];
    .qunit.assertTrue[null first .qf.exec.bench_reversion[judged;::;p];"no book"];
    .qunit.assertThrows[{[x] .qf.exec.bench_reversion[x;::;enlist[`horizons]!enlist 0D]};judged;"bench_reversion: param horizons must be a list of positive timespans*";"a zero horizon"];
    .qunit.assertThrows[{[x] .qf.exec.bench_reversion[x;::;enlist[`stat]!enlist `mean]};judged;"bench_reversion: param stat must be one of end, peak";"an unknown statistic"]};

.qt.qf.exec.benchmarks_cost.test_spread_capture_is_the_effective_spread_over_the_quoted_spread:{[t]
    / bid 1.0999 ask 1.1003, mid 1.1001, quoted spread 0.0004; effective spread 2*side*(price-mid)
    m:enlist[`book]!enlist ([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; bid:enlist 1.0999; ask:enlist 1.1003);
    buy_ask:.qt.qf.exec.benchmarks.trade[1;1.1003;1e6;1];
    sell_bid:.qt.qf.exec.benchmarks.trade[1;1.0999;1e6;-1];
    at_mid:.qt.qf.exec.benchmarks.trade[1;1.1001;1e6;1];
    through:.qt.qf.exec.benchmarks.trade[1;1.1005;1e6;1];
    better:.qt.qf.exec.benchmarks.trade[1;1.1000;1e6;1];
    / buy at the ask: 2*(1.1003-1.1001)/0.0004 = 1; sell at the bid: -2*(1.0999-1.1001)/0.0004 = 1; at the mid 0
    / through the ask by a half spread: 2*(1.1005-1.1001)/0.0004 = 2; inside the mid: 2*(1.1000-1.1001)/0.0004 = -0.5
    .qt.support.assertApprox[.qf.exec.bench_spread_capture[buy_ask;m;::];enlist 1f;1e-9;"buying at the ask pays the whole spread"];
    .qt.support.assertApprox[.qf.exec.bench_spread_capture[sell_bid;m;::];enlist 1f;1e-9;"so does selling at the bid"];
    .qt.support.assertApprox[.qf.exec.bench_spread_capture[at_mid;m;::];enlist 0f;1e-9;"at the mid: nothing"];
    .qt.support.assertApprox[.qf.exec.bench_spread_capture[through;m;::];enlist 2f;1e-9;"beyond the touch: more than the spread"];
    .qt.support.assertApprox[.qf.exec.bench_spread_capture[better;m;::];enlist -0.5;1e-9;"better than the mid: negative, the trader gained"]};

.qt.qf.exec.benchmarks_cost.test_spread_capture_is_null_with_no_book_or_no_spread_to_divide_by:{[t]
    judged:.qt.qf.exec.benchmarks.trade[1;1.1003;1e6;1];
    book:{[bid;ask] enlist[`book]!enlist ([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; bid:enlist bid; ask:enlist ask)};
    .qunit.assertTrue[null first .qf.exec.bench_spread_capture[judged;book[1.1001;1.0999];::];"a crossed book"];
    .qunit.assertTrue[null first .qf.exec.bench_spread_capture[judged;book[1.1001;1.1001];::];"a locked book"];
    .qunit.assertTrue[null first .qf.exec.bench_spread_capture[judged;book[0n;1.1003];::];"a side with no quote"];
    .qunit.assertTrue[null first .qf.exec.bench_spread_capture[judged;::;::];"no book"];
    .qunit.assertTrue[null first .qf.exec.bench_spread_capture[.qt.qf.exec.benchmarks.trade[100;1.1003;1e6;1];book[1.0999;1.1003];::];"a book 99 seconds old"]};

.qt.qf.exec.benchmarks_cost.test_sqrt_impact_is_coef_sigma_root_of_the_share_of_volume_in_bps:{[t]
    / coef 1, sigma 0.004 (40 bps), a trade of 1e6 in a period of 1e8: share 0.01, root 0.1, 1e4 * 1 * 0.004 * 0.1 = 4 bps
    judged:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    p:`coef`sigma`volume!(1f;0.004;1e8);
    .qt.support.assertApprox[.qf.exec.bench_sqrt_impact[judged;::;p];enlist 4f;1e-9;"the square-root law"];
    .qt.support.assertApprox[.qf.exec.bench_sqrt_impact[judged;::;`coef`sigma`volume!(2f;0.004;1e8)];enlist 8f;1e-9;"linear in the constant"];
    / four times the size: root 0.2: 8 bps - the root, not the share
    big:.qt.qf.exec.benchmarks.trade[0;1.1;4e6;1];
    .qt.support.assertApprox[.qf.exec.bench_sqrt_impact[big;::;p];enlist 8f;1e-9;"four times the size, twice the cost"];
    / a seller is expected to pay the same
    .qt.support.assertApprox[.qf.exec.bench_sqrt_impact[.qt.qf.exec.benchmarks.trade[0;1.1;1e6;-1];::;p];enlist 4f;1e-9;"positive for either side: it is a cost"]};

.qt.qf.exec.benchmarks_cost.test_sqrt_impact_reads_the_sessions_volume_off_the_tape_or_per_trade:{[t]
    / the session's public volume is 1e8 (4e7 + 6e7); the same 4 bps; a GBPUSD print is another instrument's
    tape:([] time:.qt.qf.exec.benchmarks.at 0 1 2; sym:`EURUSD`EURUSD`GBPUSD; price:3#1.1; size:4e7 6e7 9e9);
    judged:.qt.qf.exec.benchmarks.trade[5;1.1;1e6;1];
    p:`coef`sigma!(1f;0.004);
    .qt.support.assertApprox[.qf.exec.bench_sqrt_impact[judged;enlist[`trades]!enlist tape;p];enlist 4f;1e-9;"the tape's volume for the session"];
    / one volume per trade: 1e8 and 4e8 give 4 and 2 bps
    two:.qt.qf.exec.benchmarks.rows[0 1;1.1 1.1;1e6 1e6;1 1];
    .qt.support.assertApprox[.qf.exec.bench_sqrt_impact[two;::;`coef`sigma`volume!(1f;0.004;1e8 4e8)];4 2f;1e-9;"a volume for each"];
    .qunit.assertTrue[null first .qf.exec.bench_sqrt_impact[judged;::;p];"no tape and no volume given: the volume is unknown"];
    .qt.support.assertApprox[.qf.exec.bench_sqrt_impact[two;::;`coef`sigma`volume!(1f;0.004;1e8 0f)];4 0n;1e-9;"a volume that is not positive leaves its trade null"]};

.qt.qf.exec.benchmarks_cost.test_sqrt_impact_refuses_a_missing_constant_or_sigma:{[t]
    judged:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    .qunit.assertThrows[{[x] .qf.exec.bench_sqrt_impact[x;::;enlist[`sigma]!enlist 0.004]};judged;"bench_sqrt_impact: param coef must be a positive number (a null is refused)";"the constant is the caller's"];
    .qunit.assertThrows[{[x] .qf.exec.bench_sqrt_impact[x;::;enlist[`coef]!enlist 1f]};judged;"bench_sqrt_impact: param sigma must be a positive number (a null is refused)";"so is the volatility"];
    .qunit.assertThrows[{[x] .qf.exec.bench_sqrt_impact[x;::;`coef`sigma!(1f;-0.1)]};judged;"bench_sqrt_impact: param sigma must be a positive number*";"a negative volatility"];
    .qunit.assertThrows[{[x] .qf.exec.bench_sqrt_impact[x;::;`coef`sigma!(1f;0.1 0.2)]};judged;"bench_sqrt_impact: param sigma must be one number or one per trade (1), got 2";"a sigma for the wrong number of trades"]};

.qt.qf.exec.benchmarks_cost.test_vol_norm_cost_is_the_cost_to_the_mid_over_sigma_in_bps:{[t]
    / mid 1.1; a buy at 1.1011 pays 1e4*0.0011/1.1 = 10 bps; sigma 0.0005 is 5 bps: 2 sigma
    m:enlist[`book]!enlist .qt.qf.exec.benchmarks.book[0;1.1];
    buy:.qt.qf.exec.benchmarks.trade[1;1.1011;1e6;1];
    .qt.support.assertApprox[.qf.exec.bench_vol_norm_cost[buy;m;enlist[`sigma]!enlist 0.0005];enlist 2f;1e-9;"two sigma"];
    / a sell at 1.0989: -1 * 1e4 * (1.0989-1.1)/1.1 = 10 bps: the same cost
    sell:.qt.qf.exec.benchmarks.trade[1;1.0989;1e6;-1];
    .qt.support.assertApprox[.qf.exec.bench_vol_norm_cost[sell;m;enlist[`sigma]!enlist 0.0005];enlist 2f;1e-9;"a seller below the mid: the same"];
    / a buy below the mid: negative
    .qt.support.assertApprox[.qf.exec.bench_vol_norm_cost[.qt.qf.exec.benchmarks.trade[1;1.0989;1e6;1];m;enlist[`sigma]!enlist 0.0005];enlist -2f;1e-9;"better than the mid: negative"];
    / one sigma per trade; a sigma that is null or not positive leaves its trade null
    two:.qt.qf.exec.benchmarks.rows[1 1;1.1011 1.1011;1e6 1e6;1 1];
    .qt.support.assertApprox[.qf.exec.bench_vol_norm_cost[two;m;enlist[`sigma]!enlist 0.0005 0.001];2 1f;1e-9;"a volatility for each: 2 and 1"];
    .qunit.assertTrue[null last .qf.exec.bench_vol_norm_cost[two;m;enlist[`sigma]!enlist 0.0005 0n];"a null sigma for a trade"];
    .qunit.assertTrue[null first .qf.exec.bench_vol_norm_cost[buy;::;enlist[`sigma]!enlist 0.0005];"no book"];
    .qunit.assertThrows[{[x] .qf.exec.bench_vol_norm_cost[x;::;::]};buy;"bench_vol_norm_cost: param sigma must be a positive number (a null is refused)";"sigma is required"]};

/ #3266: a repeated horizon was found only once a trade was priced, and then in curve_shape's name.
.qt.qf.exec.benchmarks_cost.test_reversion_refuses_repeated_horizons_whatever_the_book:{[t]
    judged:.qt.qf.exec.benchmarks.trade[0;1.1;1e6;1];
    p:enlist[`horizons]!enlist 0D00:00:01 0D00:00:01;
    .qunit.assertThrows[.qf.exec.bench_reversion[judged;;p];enlist[`book]!enlist .qt.qf.exec.benchmarks.book[1 10;1.1 1.0];
        "bench_reversion: param horizons must be distinct*";"with a book"];
    .qunit.assertThrows[.qf.exec.bench_reversion[judged;;p];enlist[`book]!enlist 0#.qt.qf.exec.benchmarks.book[1 10;1.1 1.0];
        "bench_reversion: param horizons must be distinct*";"and with none"]};

/ #3266: the square-root impact's session volume counted a correction print
/ (a negative size) the pre-trade volume clock drops, so one session had two volumes.
.qt.qf.exec.benchmarks_cost.test_session_volume_drops_correction_prints_as_the_clock_does:{[t]
    tape:.qt.qf.exec.benchmarks.tape[0 10 20;1.1 1.1 1.1;2e6 -1e6 1e6];
    judged:.qt.qf.exec.benchmarks.trade[7200;1.1;1e6;1];
    start:.qf.exec.bench_session_start[`sqrt_impact;`session_start`session_tz!(0D;`UTC)];
    .qunit.assertEquals[.qf.exec.bench_session_volume[judged;tape;start];enlist 3e6;"the correction is not volume"];
    .qunit.assertEquals[.qf.exec.bench_session_volume_before[judged;tape;start;judged`time];enlist 3e6;"the clock agrees"];
    / sqrt(1e6/3e6) * 0.01 * 1e4
    .qt.support.assertApprox[.qf.exec.bench_sqrt_impact[judged;enlist[`trades]!enlist tape;`coef`sigma!(1f;0.01)];enlist 100f*sqrt 1%3;1e-9;"the impact reads it"]};
