// test_benchmarks_shortfall.q - tests for src/execution/benchmarks_shortfall.q: the delay cost, the implementation
// shortfall and its four parts, the permanent and temporary impact, the missed-fill cost and the Almgren-Chriss
// trajectory gap (#3067, phase 3). Values are worked by hand in the comment above each, on the scenario in
// test_benchmarks.q (parent_market, parent_fills): p1 buys 1e6 and is filled 8e5, p2 sells 5e5 and is filled in full.

/ The cost in bps of a price against the decision price 1.1000 for a buyer: 1e4 * (x - 1.1) / 1.1.
.qt.qf.exec.benchmarks_shortfall.c:{[x] 1e4*(x-1.1)%1.1}

/ The five parts of the shortfall, one benchmark each, for the rows of t.
.qt.qf.exec.benchmarks_shortfall.parts:{[rows;m]
    names:`is_delay`is_timing`is_impact`is_opportunity`is_total;
    names!{[rows;m;n] .qf.exec.bench_measure[n;rows;m;::]}[rows;m] each names}

.qt.qf.exec.benchmarks_shortfall.test_the_shortfall_of_a_buy_is_its_four_parts_in_bps_of_the_decision_value:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    c:.qt.qf.exec.benchmarks_shortfall.c;
    / p1: decision 1.1000, arrival 1.1010, the fills' mids 1.1020 and 1.1030 (average 1.1025), their prices 1.1025 and 1.1035
    / (average 1.1030), the end 1.1040; 8e5 of 1e6 filled. Each part is over the whole order's value at 1.1000.
    r:.qt.qf.exec.benchmarks_shortfall.parts[rows;m];
    .qt.support.assertApprox[2#first r`is_delay;2#0.8*c 1.1010;1e-9;"delay: 0.8 of the order moved from the decision to the arrival"];
    .qt.support.assertApprox[2#first r`is_timing;2#0.8*(c 1.1025)-c 1.1010;1e-9;"timing: from the arrival to the mid of the fills' moments"];
    .qt.support.assertApprox[2#first r`is_impact;2#0.8*(c 1.1030)-c 1.1025;1e-9;"impact: from the mid of the fills' moments to the price paid"];
    .qt.support.assertApprox[2#first r`is_opportunity;2#0.2*c 1.1040;1e-9;"opportunity: the 0.2 not filled, at the end mid"];
    / the numbers themselves: 7.2727273, 10.9090909, 3.6363636, 7.2727273
    .qt.support.assertApprox[(r`is_delay;r`is_timing;r`is_impact;r`is_opportunity)@\:0;7.272727273 10.90909091 3.636363636 7.272727273;1e-8;"in bps"];
    / and the total is the filled share at its price and the unfilled at the end, each against the decision price
    expected:(0.8*c 1.1030)+0.2*c 1.1040;
    .qt.support.assertApprox[first r`is_total;expected;1e-9;"the total, worked directly: 0.8*c(P) + 0.2*c(E)"];
    .qt.support.assertApprox[first r`is_total;29.09090909;1e-8;"29.09 bps"]};

.qt.qf.exec.benchmarks_shortfall.test_the_four_parts_add_to_the_total_for_a_buy_and_for_a_sell:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    r:.qt.qf.exec.benchmarks_shortfall.parts[rows;m];
    parts_sum:(((r`is_delay)+r`is_timing)+r`is_impact)+r`is_opportunity;
    .qt.support.assertApprox[parts_sum;r`is_total;1e-9;"delay + timing + impact + opportunity = total, for every row"];
    / p2 sells 5e5 and is filled in full at 1.1020 (the mid then 1.1030): a seller is the other sign.
    / delay -c(1.1010) = -9.0909; timing -(c(1.1030)-c(1.1010)) = -18.1818; impact -(c(1.1020)-c(1.1030)) = +9.0909;
    / no opportunity; total -c(1.1020) = -18.1818
    c:.qt.qf.exec.benchmarks_shortfall.c;
    .qt.support.assertApprox[last each (r`is_delay;r`is_timing;r`is_impact;r`is_opportunity;r`is_total);(neg c 1.1010;neg (c 1.1030)-c 1.1010;neg (c 1.1020)-c 1.1030;0f;neg c 1.1020);1e-9;"a seller's parts"];
    .qt.support.assertApprox[last each (r`is_delay;r`is_timing;r`is_impact;r`is_opportunity;r`is_total);-9.090909091 -18.18181818 9.090909091 0 -18.18181818;1e-8;"in bps"]};

.qt.qf.exec.benchmarks_shortfall.test_the_delay_cost_is_the_whole_orders_and_the_shortfalls_delay_is_that_over_the_filled_share:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    c:.qt.qf.exec.benchmarks_shortfall.c;
    / p1: the market rose from 1.1000 to 1.1010 between the decision and the arrival: 9.0909 bps against a buyer, for the whole order
    dc:.qf.exec.bench_delay_cost[rows;m;::];
    .qt.support.assertApprox[dc 0 1;2#c 1.1010;1e-9;"the delay cost"];
    / the same rise is in the seller's favour: negative
    .qt.support.assertApprox[dc 2;neg c 1.1010;1e-9;"for a seller, a rising market is a gain"];
    / the shortfall's part is the filled share of it: 0.8 for p1, 1 for p2
    r:.qt.qf.exec.benchmarks_shortfall.parts[rows;m];
    .qt.support.assertApprox[(r`is_delay)%dc;0.8 0.8 1f;1e-9;"is_delay = delay_cost * filled share"]};

.qt.qf.exec.benchmarks_shortfall.test_every_child_of_a_parent_reads_the_parents_shortfall_from_the_fills_in_t:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    c:.qt.qf.exec.benchmarks_shortfall.c;
    r:.qt.qf.exec.benchmarks_shortfall.parts[rows;m];
    .qunit.assertEquals[r[`is_total] 0;r[`is_total] 1;"the two children of p1 read the same shortfall"];
    / t holds p1's first fill only (4e5 at second 30, 1.1025, the mid then 1.1020): 0.4 filled, 0.6 not
    first_only:1#rows;
    s:.qt.qf.exec.benchmarks_shortfall.parts[first_only;m];
    .qt.support.assertApprox[raze (s`is_delay;s`is_timing;s`is_impact;s`is_opportunity);(0.4*c 1.1010;0.4*(c 1.1020)-c 1.1010;0.4*(c 1.1025)-c 1.1020;0.6*c 1.1040);1e-9;"a batch that holds some of a parent's fills is the shortfall of those"];
    .qt.support.assertApprox[first s`is_total;(0.4*c 1.1025)+0.6*c 1.1040;1e-9;"still the parts' sum"];
    / p2's number does not depend on p1's rows being in t
    .qt.support.assertApprox[(.qt.qf.exec.benchmarks_shortfall.parts[2_ rows;m])`is_total;1#last r`is_total;1e-12;"another parent's fills do not move it"]};

.qt.qf.exec.benchmarks_shortfall.test_a_filled_order_has_no_opportunity_cost_even_where_the_end_is_unpriced:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / books only up to second 50: the book at the end (70) is 20 seconds old and stale
    early:@[m;`book;:;select from (m`book) where time<=.qt.qf.exec.benchmarks.at 50];
    o:.qf.exec.bench_is_opportunity[rows;early;::];
    .qunit.assertTrue[null first o;"p1 has 0.2 unfilled and no end price: its opportunity cost is unknown"];
    .qunit.assertEquals[last o;0f;"p2 was filled in full: nothing to price, zero"];
    .qunit.assertFalse[null last .qf.exec.bench_is_total[rows;early;::];"and its total stands"];
    .qunit.assertTrue[null first .qf.exec.bench_is_total[rows;early;::];"while p1's total, which needs it, is null"];
    .qunit.assertEquals[.qf.exec.bench_missed_fill[rows;early;::] 2;0f;"the missed fill of a filled order is zero"]};

.qt.qf.exec.benchmarks_shortfall.test_a_parents_fills_that_do_not_add_up_leave_it_null_rather_than_guessed:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / the value of every part at one row of t
    at_row:{[r;i] (value r)@\:i};
    / p2 filled for 6e5 of 5e5: not this order's fills
    overfilled:update size:6e5 from rows where parent_id=`p2;
    r:.qt.qf.exec.benchmarks_shortfall.parts[overfilled;m];
    .qunit.assertTrue[all null at_row[r;2];"an over-filled parent is null in every part"];
    .qunit.assertFalse[any null at_row[r;0];"and the other parent is not"];
    .qunit.assertTrue[null (.qf.exec.bench_missed_fill[overfilled;m;::]) 2;"nor is its missed fill"];
    / a fill with no price leaves its whole parent null: some of the fills are not the parent's
    holed:update price:0n from rows where i=0;
    h:.qt.qf.exec.benchmarks_shortfall.parts[holed;m];
    .qunit.assertTrue[all null at_row[h;0];"a fill without a price: p1 is null"];
    .qunit.assertTrue[all null at_row[h;1];"on every one of its rows"];
    .qunit.assertFalse[any null at_row[h;2];"and p2 is not"];
    / a fill with no mid at its moment leaves the parts that read it null, not the delay: a fill at second 40 has a book 10s old
    stale:update time:.qt.qf.exec.benchmarks.at 40 from rows where i=0;
    sr:.qt.qf.exec.benchmarks_shortfall.parts[stale;m];
    .qunit.assertFalse[null first sr`is_delay;"the delay does not read the fills' mids"];
    .qunit.assertTrue[null first sr`is_timing;"the timing does"];
    .qunit.assertTrue[null first sr`is_impact;"and so does the impact"];
    .qunit.assertTrue[null first sr`is_total;"and so the total"]};

.qt.qf.exec.benchmarks_shortfall.test_the_permanent_and_temporary_impact_add_to_the_cost_of_the_fills_against_the_arrival:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / p1: arrival 1.1010, five minutes after the end (second 370) the mid is 1.1100, the fills' average price is 1.1030
    / permanent: 1e4*(1.1100-1.1010)/1.1010 = 81.74387; whole cost: 1e4*(1.1030-1.1010)/1.1010 = 18.16530; temporary: the difference, -63.57857
    perm:.qf.exec.bench_perm_impact[rows;m;::];
    temp:.qf.exec.bench_temp_impact[rows;m;::];
    .qt.support.assertApprox[perm 0 1;2#81.74386921;1e-6;"the lasting move"];
    .qt.support.assertApprox[temp 0 1;2#-63.57856494;1e-6;"what the fills paid beyond it: negative, they paid less than the settled price"];
    .qt.support.assertApprox[(perm 0)+temp 0;1e4*(1.1030-1.1010)%1.1010;1e-9;"together the cost of the average price against the arrival mid"];
    / a seller: the same move helps her; her fill at 1.1020 against arrival 1.1010 gained 9.083, and the settled price 1.1100 cost her
    .qt.support.assertApprox[perm 2;neg 1e4*(1.1100-1.1010)%1.1010;1e-9;"for a seller the rise is against the order's direction"];
    .qt.support.assertApprox[(perm 2)+temp 2;neg 1e4*(1.1020-1.1010)%1.1010;1e-9;"and the identity holds for a sell"];
    / a settling horizon of a minute reaches the book at 70 only (1.1040), 60s after the end: second 130 is 60s past it - stale at 5s,
    / fresh at max_age 1m, when it is 1.1040
    p:`after`max_age!(0D00:01;0D00:01);
    .qt.support.assertApprox[.qf.exec.bench_perm_impact[rows;m;p] 0;1e4*(1.1040-1.1010)%1.1010;1e-9;"after is a parameter"];
    .qunit.assertTrue[null first .qf.exec.bench_perm_impact[rows;m;enlist[`after]!enlist 0D00:01];"a settled price older than max_age is not read"]};

.qt.qf.exec.benchmarks_shortfall.test_the_missed_fill_is_the_unfilled_share_times_the_move_after_the_end:{[t]
    m:.qt.qf.exec.benchmarks.parent_market[];
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    / p1: 0.2 unfilled; the mid was 1.1040 at the end and 1.1100 five minutes later: 0.2 * 1e4*(1.1100-1.1040)/1.1040 = 10.869565 bps
    mf:.qf.exec.bench_missed_fill[rows;m;::];
    .qt.support.assertApprox[mf 0 1;2#0.2*1e4*(1.1100-1.1040)%1.1040;1e-9;"the part that got away, priced at the move after the end"];
    .qt.support.assertApprox[mf 0;10.86956522;1e-7;"10.87 bps"];
    .qunit.assertEquals[mf 2;0f;"p2 was filled in full: nothing missed"];
    / a price that fell after the end is a gain for a buyer who did not get it: negative
    fell:@[m;`book;:;update mid:1.0900 from (m`book) where time=.qt.qf.exec.benchmarks.at 370];
    .qunit.assertTrue[(first .qf.exec.bench_missed_fill[rows;fell;::])<0f;"missing a fill in a falling market was no cost"]};

.qt.qf.exec.benchmarks_shortfall.test_the_impact_benchmarks_refuse_a_settling_horizon_that_is_not_positive:{[t]
    rows:.qt.qf.exec.benchmarks.parent_fills[];
    m:.qt.qf.exec.benchmarks.parent_market[];
    .qunit.assertThrows[{[x;m] .qf.exec.bench_perm_impact[x;m;enlist[`after]!enlist 0D]}[;m];rows;"bench_perm_impact: param after must be a positive timespan";"a zero horizon"];
    .qunit.assertThrows[{[x;m] .qf.exec.bench_temp_impact[x;m;enlist[`after]!enlist -0D00:01]}[;m];rows;"bench_temp_impact: param after must be a positive timespan";"a negative one"];
    .qunit.assertThrows[{[x;m] .qf.exec.bench_missed_fill[x;m;enlist[`after]!enlist 5]}[;m];rows;"bench_missed_fill: param after has the wrong type*";"a number"]};

/ A parent of 1e6 working from second 0 to second 100, and fills of `sizes` at the `secs` seconds.
.qt.qf.exec.benchmarks_shortfall.ac_rows:{[secs;sizes]
    n:count secs;
    update level:`parent, parent_id:`ac from .qt.qf.exec.benchmarks.rows[secs;n#1.1;sizes;n#1]}

.qt.qf.exec.benchmarks_shortfall.ac_market:{[]
    enlist[`parents]!enlist ([] parent_id:enlist `ac; start_time:enlist .qt.qf.exec.benchmarks.at 0; end_time:enlist .qt.qf.exec.benchmarks.at 100; total_qty:enlist 1e6)}

.qt.qf.exec.benchmarks_shortfall.test_the_trajectory_gap_is_the_difference_of_the_almgren_chriss_objectives_in_bps:{[t]
    m:.qt.qf.exec.benchmarks_shortfall.ac_market[];
    p:`risk_aversion`sigma`eta`slices!(1000f;0.004;0.002;2);
    / two slices; risk 1000, sigma 0.004, eta 0.002: kappa_tilde^2 = 1000*0.004^2/0.002 = 8, tau = 0.5, cosh(kappa tau) = 1 + 8*0.25/2 = 2,
    / kappa tau = ln(2 + sqrt 3), and the holdings are 1, 0.25, 0: sell 75% first, 25% after.
    / the order that went 50/50 (second 25 and 75): impact 0.002*(0.25+0.25)/0.5 = 0.002, risk 1000*0.004^2*0.5*(0.25+0) = 0.002, U = 0.004
    / the optimal one: impact 0.002*(0.5625+0.0625)/0.5 = 0.0025, risk 1000*0.004^2*0.5*(0.0625+0) = 0.0005, U = 0.003
    / the gap is 0.001 of the order's value: 10 bps
    half:.qt.qf.exec.benchmarks_shortfall.ac_rows[25 75;5e5 5e5];
    .qt.support.assertApprox[.qf.exec.bench_ac_gap[half;m;p];2#10f;1e-9;"50/50 against the optimal 75/25: 10 bps"];
    .qt.support.assertApprox[.qf.exec.bench_ac_holdings[1000f;0.004;0.002;2];1 0.25 0f;1e-12;"the optimal holdings"];
    / the optimal schedule has no gap
    optimal:.qt.qf.exec.benchmarks_shortfall.ac_rows[25 75;7.5e5 2.5e5];
    .qt.support.assertApprox[.qf.exec.bench_ac_gap[optimal;m;p];2#0f;1e-9;"the efficient schedule is no worse than itself"];
    / risk-neutral: the optimal schedule is even, so selling it all at once is 0.002*(1 - 0.5)/0.5 = 0.002 of the value, 20 bps
    at_once:.qt.qf.exec.benchmarks_shortfall.ac_rows[enlist 25;enlist 1e6];
    neutral:`risk_aversion`sigma`eta`slices!(0f;0.004;0.002;2);
    .qt.support.assertApprox[.qf.exec.bench_ac_gap[at_once;m;neutral];enlist 20f;1e-9;"everything at once, against an even schedule"];
    / the permanent impact is net of: eta_net = eta - gamma*tau/2 = 0.002 - 0.002*0.25 = 0.0015, so 15 bps
    .qt.support.assertApprox[.qf.exec.bench_ac_gap[at_once;m;neutral,enlist[`gamma]!enlist 0.002];enlist 15f;1e-9;"the temporary impact is net of half the permanent one over a slice"]};

.qt.qf.exec.benchmarks_shortfall.test_the_trajectory_gap_is_never_negative_and_the_holdings_never_overflow:{[t]
    m:.qt.qf.exec.benchmarks_shortfall.ac_market[];
    p:`risk_aversion`sigma`eta`slices!(2000f;0.005;0.003;4);
    schedules:((25 50 75 100;4#250000f);(10 20 60 90;4e5 3e5 2e5 1e5);(0 0 0 100;1e5 1e5 1e5 7e5);(80 90 95 99;1e5 1e5 1e5 7e5));
    gaps:{[m;p;s] first .qf.exec.bench_ac_gap[.qt.qf.exec.benchmarks_shortfall.ac_rows[s 0;s 1];m;p]}[m;p] each schedules;
    .qunit.assertTrue[all gaps>=-1e-9;"no schedule beats the optimal one"];
    .qunit.assertTrue[any gaps>1e-3;"and some are worse"];
    h:.qf.exec.bench_ac_holdings[1e12;0.004;0.002;10];
    .qunit.assertTrue[(not any null h) and all h>=0f;"a huge risk aversion does not overflow"];
    .qunit.assertEquals[(first h;last h);1 0f;"from the whole order to nothing"];
    .qunit.assertTrue[all (1_h)<-1_h;"selling off, front-loaded"];
    .qt.support.assertApprox[.qf.exec.bench_ac_holdings[0f;0.004;0.002;4];1 0.75 0.5 0.25 0f;1e-12;"no risk aversion: an even schedule"]};

.qt.qf.exec.benchmarks_shortfall.test_the_trajectory_gap_is_null_unless_the_order_completed_inside_its_window:{[t]
    m:.qt.qf.exec.benchmarks_shortfall.ac_market[];
    p:`risk_aversion`sigma`eta`slices!(1000f;0.004;0.002;2);
    .qunit.assertEquals[.qf.exec.bench_ac_gap[.qt.qf.exec.benchmarks_shortfall.ac_rows[25 75;4e5 4e5];m;p];2#0n;"8e5 of 1e6 filled: not a complete schedule"];
    .qunit.assertEquals[.qf.exec.bench_ac_gap[.qt.qf.exec.benchmarks_shortfall.ac_rows[25 105;5e5 5e5];m;p];2#0n;"a fill after the end"];
    .qunit.assertEquals[.qf.exec.bench_ac_gap[.qt.qf.exec.benchmarks_shortfall.ac_rows[25 75;5e5 5e5];enlist[`parents]!enlist ([] parent_id:enlist `ac; start_time:enlist .qt.qf.exec.benchmarks.at 100; end_time:enlist .qt.qf.exec.benchmarks.at 100; total_qty:enlist 1e6);p];2#0n;"a window of no length has no schedule"];
    .qunit.assertEquals[.qf.exec.bench_ac_gap[.qt.qf.exec.benchmarks_shortfall.ac_rows[25 75;5e5 5e5];::;p];2#0n;"no parent"];
    .qunit.assertFalse[any null .qf.exec.bench_ac_gap[.qt.qf.exec.benchmarks_shortfall.ac_rows[0 100;5e5 5e5];m;p];"both ends of the window count"]};

.qt.qf.exec.benchmarks_shortfall.test_the_trajectory_gap_refuses_parameters_it_cannot_use:{[t]
    m:.qt.qf.exec.benchmarks_shortfall.ac_market[];
    rows:.qt.qf.exec.benchmarks_shortfall.ac_rows[25 75;5e5 5e5];
    ok:`risk_aversion`sigma`eta`slices!(1000f;0.004;0.002;2);
    run:{[rows;m;p] .qf.exec.bench_ac_gap[rows;m;p]};
    .qunit.assertThrows[run[rows;m];enlist[`sigma]!enlist 0.004;"bench_ac_gap: param risk_aversion must be a number, zero or more (a null is refused)";"the risk aversion is the trader's own"];
    .qunit.assertThrows[run[rows;m];ok,enlist[`risk_aversion]!enlist -1f;"bench_ac_gap: param risk_aversion must be a number, zero or more (a null is refused)";"a negative risk aversion"];
    .qunit.assertThrows[run[rows;m];ok,enlist[`sigma]!enlist 0n;"bench_ac_gap: param sigma must be a positive number (a null is refused)";"a null sigma"];
    .qunit.assertThrows[run[rows;m];ok,enlist[`eta]!enlist 0f;"bench_ac_gap: param eta must be a positive number (a null is refused)";"a zero eta"];
    .qunit.assertThrows[run[rows;m];ok,enlist[`gamma]!enlist -0.1;"bench_ac_gap: param gamma must be a number, zero or more";"a negative gamma"];
    .qunit.assertThrows[run[rows;m];ok,enlist[`slices]!enlist 0;"bench_ac_gap: param slices must be a whole number, at least 1";"no slices"];
    .qunit.assertThrows[run[rows;m];ok,enlist[`slices]!enlist 2.5;"bench_ac_gap: param slices must be a whole number, at least 1";"half a slice"];
    .qunit.assertThrows[run[rows;m];ok,enlist[`gamma]!enlist 0.008;"bench_ac_gap: param eta must exceed gamma over twice the slices*";"a permanent impact that eats the temporary one"]};

.qt.qf.exec.benchmarks_shortfall.test_slices_takes_an_integral_float_as_bench_type_ok_does_and_refuses_a_fraction:{[t]
    m:.qt.qf.exec.benchmarks_shortfall.ac_market[];
    half:.qt.qf.exec.benchmarks_shortfall.ac_rows[25 75;5e5 5e5];
    p:`risk_aversion`sigma`eta`slices!(1000f;0.004;0.002;2);
    .qunit.assertEquals[.qf.exec.bench_ac_gap[half;m;@[p;`slices;:;2f]];.qf.exec.bench_ac_gap[half;m;p];"2f slices are 2"];
    .qt.support.assertApprox[.qf.exec.bench_ac_gap[half;m;@[p;`slices;:;2f]];2#10f;1e-9;"and the gap is the worked 10 bps"];
    .qunit.assertThrows[{[a] .qf.exec.bench_ac_gap[a 0;a 1;a 2]};(half;m;@[p;`slices;:;2.5f]);"bench_ac_gap: param slices must be a whole number, at least 1";"a fractional float"]};

/ One parent of two 1e6 fills of a 2e6 order, as symbol or string ids; the market around it (#3500).
.qt.qf.exec.benchmarks_shortfall.small_parent:{[pid_of]
    d:2026.09.17D10:00:00.000000000;
    t:([] time:d+0D00:00:01*1 2; sym:2#`EURUSD; venue:2#`a; price:1.1002 1.1002; size:1e6 1e6; side:1 1; level:2#`parent; parent_id:2#enlist pid_of "p1");
    par:([] parent_id:enlist pid_of "p1"; side:1#1; decision_time:1#d; start_time:1#d; end_time:1#d+0D00:00:20; total_qty:1#2e6);
    bk:([] time:d+0D00:00:01*til 21; sym:21#`EURUSD; mid:21#1.1; bid:21#1.0999; ask:21#1.1001);
    (t;`book`parents!(bk;par))}

.qt.qf.exec.benchmarks_shortfall.test_the_parent_costs_read_string_parent_ids_as_they_read_symbols:{[t]
    as_sym:.qt.qf.exec.benchmarks_shortfall.small_parent {`$x};
    as_str:.qt.qf.exec.benchmarks_shortfall.small_parent {x};
    names:`is_delay`is_timing`is_impact`is_opportunity`is_total`missed_fill`temp_impact;
    {[as_sym;as_str;n]
        want:.qf.exec.bench_measure[n;as_sym 0;as_sym 1;::];
        got:.qf.exec.bench_measure[n;as_str 0;as_str 1;::];
        .qunit.assertEquals[got;want;"string ids: ",string n]}[as_sym;as_str] each names;
    .qt.support.assertApprox[.qf.exec.bench_is_total[as_str 0;as_str 1;::];2#1.818181818;1e-6;"the worked shortfall"];
    p:`risk_aversion`sigma`eta`slices!(1000f;0.004;0.002;2);
    .qunit.assertEquals[.qf.exec.bench_ac_gap[as_str 0;as_str 1;p];.qf.exec.bench_ac_gap[as_sym 0;as_sym 1;p];"the trajectory gap reads string ids"];
    other:update parent_id:("p1";"p10") from as_str 0;
    .qunit.assertEquals[.qf.exec.bench_ac_gap[other;as_str 1;p];2#0n;"an id that is only a prefix of another is not that parent"]};

.qt.qf.exec.benchmarks_shortfall.test_an_order_filled_in_full_in_fractional_sizes_has_no_opportunity_cost:{[t]
    d:2026.09.17D10:00:00.000000000;
    par:([] parent_id:1#`p1; side:1#1; decision_time:1#d; start_time:1#d; end_time:1#d+0D00:00:20; total_qty:1#1f);
    bk:([] time:d+0D00:00:01*til 5; sym:5#`EURUSD; mid:5#1.1);
    ten:([] time:d+0D00:00:00.1*til 10; sym:10#`EURUSD; venue:10#`a; price:10#1.1002; size:10#0.1; side:10#1; level:10#`parent; parent_id:10#`p1);
    m:`book`parents!(bk;par);
    .qt.support.assertApprox[.qf.exec.bench_is_total[ten;m;::];10#1.818181818;1e-6;"ten fills of 0.1 fill an order of 1"];
    .qunit.assertEquals[.qf.exec.bench_missed_fill[ten;m;::];10#0f;"and nothing is missed"];
    / only a share within a part in a million of the whole is the whole
    .qunit.assertEquals[(.qf.exec.bench_shares[enlist sum 10#0.1;enlist 1f])`unfilled_share;enlist 0f;"0.9999999999999999 of the order is all of it"];
    .qt.support.assertApprox[(.qf.exec.bench_shares[enlist 0.9999;enlist 1f])`unfilled_share;enlist 1e-4;1e-12;"0.9999 of it is not"]};

.qt.qf.exec.benchmarks_shortfall.test_a_fill_at_a_price_that_is_not_positive_leaves_its_parent_null:{[t]
    s:.qt.qf.exec.benchmarks_shortfall.small_parent {`$x};
    .qunit.assertEquals[.qf.exec.bench_is_total[update price:1.1002 0f from s 0;s 1;::];2#0n;"a zero price"];
    .qunit.assertEquals[.qf.exec.bench_is_total[update price:1.1002 -1.1 from s 0;s 1;::];2#0n;"a negative price"]};

.qt.qf.exec.benchmarks_shortfall.test_a_keyed_t_or_market_table_is_refused_by_name:{[t]
    s:.qt.qf.exec.benchmarks_shortfall.small_parent {`$x};
    .qunit.assertThrows[{[s] .qf.exec.bench_arrival_mid[`time xkey s 0;s 1;::]};s;"bench_arrival_mid: t must be an unkeyed table*";"a keyed t"];
    keyed:@[s 1;`parents;`parent_id xkey];
    .qunit.assertThrows[{[s;k] .qf.exec.bench_arrival_mid[s 0;k;::]}[s];keyed;"bench_arrival_mid: m.parents must be an unkeyed table*";"a keyed parents table"]};
