// test_benchmarks_venues.q - tests for src/execution/benchmarks_venues.q: the best venue, the consolidated mid, the
// peer-flow and the same-flow-segment benchmarks (#3067). Values are worked by hand in the comment above each; the
// shared fixtures are in test_benchmarks.q.

/ Two venues' books of EURUSD at second 0: a bid 1.0999 ask 1.1003, b bid 1.1001 ask 1.1002.
.qt.qf.exec.benchmarks_venues.two_venues:{[]
    ([] time:2#.qt.qf.exec.benchmarks.at 0; sym:2#`EURUSD; venue:`a`b; bid:1.0999 1.1001; ask:1.1003 1.1002)}

.qt.qf.exec.benchmarks_venues.test_best_venue_is_the_best_price_for_the_trades_own_side:{[t]
    m:enlist[`book]!enlist .qt.qf.exec.benchmarks_venues.two_venues[];
    judged:.qt.qf.exec.benchmarks.rows[1 1;1.1 1.1;1e6 1e6;1 -1];
    / a buy takes the lowest ask over the venues (1.1002, venue b), a sell the highest bid (1.1001, venue b)
    .qunit.assertEquals[.qf.exec.bench_best_venue[judged;m;::];1.1002 1.1001;"the lowest ask, the highest bid"];
    / venue b's book is 10 seconds old when the trade comes at second 10 while a's is fresh: only a counts
    two:2#.qt.qf.exec.benchmarks_venues.two_venues[];
    mixed:enlist[`book]!enlist (update time:.qt.qf.exec.benchmarks.at 8 from 1#two),1_ two;
    late:.qt.qf.exec.benchmarks.rows[10 10;1.1 1.1;1e6 1e6;1 -1];
    .qunit.assertEquals[.qf.exec.bench_best_venue[late;mixed;::];1.1003 1.0999;"a venue older than max_age sets no price: venue a's only"];
    .qunit.assertEquals[.qf.exec.bench_best_venue[judged;::;::];(count judged)#0n;"no book, no best price"];
    .qunit.assertEquals[.qf.exec.bench_best_venue[judged;m;enlist[`lag]!enlist 0D00:00:05];(count judged)#0n;"nothing before the lagged instant"]};

.qt.qf.exec.benchmarks_venues.test_consolidated_mid_is_the_middle_of_the_best_bid_and_best_ask:{[t]
    m:enlist[`book]!enlist .qt.qf.exec.benchmarks_venues.two_venues[];
    judged:.qt.qf.exec.benchmarks.rows[1;1.1;1e6;1];
    / best bid 1.1001 (b), best ask 1.1002 (b): the mid 1.10015
    .qt.support.assertApprox[.qf.exec.bench_consolidated_mid[judged;m;::];enlist 1.10015;1e-12;"the cross-venue touch's mid"];
    / with venue b's book stale at second 10, only a: bid 1.0999, ask 1.1003, mid 1.1001
    two:.qt.qf.exec.benchmarks_venues.two_venues[];
    mixed:enlist[`book]!enlist (update time:.qt.qf.exec.benchmarks.at 8 from 1#two),1_ two;
    late:.qt.qf.exec.benchmarks.rows[10;1.1;1e6;1];
    .qt.support.assertApprox[.qf.exec.bench_consolidated_mid[late;mixed;::];enlist 1.1001;1e-12;"the stale venue does not set the price"];};

.qt.qf.exec.benchmarks_venues.test_the_venue_benchmarks_need_a_venue_column:{[t]
    book:([] time:enlist .qt.qf.exec.benchmarks.at 0; sym:enlist `EURUSD; bid:enlist 1.0999; ask:enlist 1.1003);
    judged:.qt.qf.exec.benchmarks.trade[1;1.1;1e6;1];
    .qunit.assertThrows[{[x;b] .qf.exec.bench_best_venue[x;enlist[`book]!enlist b;::]}[judged];book;"bench_best_venue: m.book is missing required column(s) venue";"a best price across venues needs to know the venues"]};

.qt.qf.exec.benchmarks_venues.test_peer_flow_is_the_vwap_of_the_recent_trades_of_the_same_kind:{[t]
    / the peers of a 2e6 buy at second 10: same instrument, side and size bucket [1e6,5e6), the 60 seconds before
    tape:([] time:.qt.qf.exec.benchmarks.at 1 2 3 4 5 6 10; sym:7#`EURUSD; venue:7#`a; price:1.0 2.0 9.0 8.0 7.0 6.0 5.0; size:1e6 3e6 2e6 6e6 2e6 2e6 2e6; side:1 1 -1 1 1 1 1);
    m:enlist[`trades]!enlist tape;
    judged:.qt.qf.exec.benchmarks.trade[10;1.1;2e6;1];
    p:`min_peers`window!(2;0D00:01);
    / second 1 (1e6, 1.0) and 2 (3e6, 2.0) and 5 (2e6, 7.0) and 6 (2e6, 6.0) are peers; second 3 is a sell, second 4 is 6e6 (another bucket),
    / second 10 is the trade itself (not strictly before): (1*1 + 2*3 + 7*2 + 6*2) / (1+3+2+2) = 33/8 = 4.125
    .qunit.assertEquals[.qf.exec.bench_peer_flow[judged;m;p];enlist 4.125;"same side, same size bucket, strictly before"];
    / a window of 5s from second 10 reaches second 5: peers at 5 and 6: (7*2 + 6*2)/4 = 6.5
    .qunit.assertEquals[.qf.exec.bench_peer_flow[judged;m;`min_peers`window!(2;0D00:00:05)];enlist 6.5;"the window is a parameter"];
    / three peers asked for: with a 1s window there are none
    .qunit.assertTrue[null first .qf.exec.bench_peer_flow[judged;m;`min_peers`window!(1;0D00:00:01)];"nothing in the window"];
    .qunit.assertTrue[null first .qf.exec.bench_peer_flow[judged;m;`min_peers`window!(5;0D00:01)];"fewer than min_peers is no benchmark"];
    .qunit.assertTrue[null first .qf.exec.bench_peer_flow[judged;::;p];"no tape"];
    / a sell sees only the one sell
    sell:.qt.qf.exec.benchmarks.trade[10;1.1;2e6;-1];
    .qunit.assertEquals[.qf.exec.bench_peer_flow[sell;m;`min_peers`window!(1;0D00:01)];enlist 9f;"the other side's flow"]};

.qt.qf.exec.benchmarks_venues.test_peer_flow_refuses_a_bad_window_bucket_or_peer_count:{[t]
    judged:.qt.qf.exec.benchmarks.trade[10;1.1;2e6;1];
    .qunit.assertThrows[{[x] .qf.exec.bench_peer_flow[x;::;enlist[`window]!enlist 0D]};judged;"bench_peer_flow: param window must be a positive timespan";"a zero window"];
    .qunit.assertThrows[{[x] .qf.exec.bench_peer_flow[x;::;enlist[`min_peers]!enlist 0]};judged;"bench_peer_flow: param min_peers must be a whole number, one or more";"no peers is no benchmark"];
    .qunit.assertThrows[{[x] .qf.exec.bench_peer_flow[x;::;enlist[`size_edges]!enlist 5 1f]};judged;"bench_peer_flow: param size_edges must be a strictly ascending list of sizes";"edges that do not ascend"]};

.qt.qf.exec.benchmarks_venues.test_segment_flow_is_the_vwap_of_the_recent_trades_of_the_same_segment:{[t]
    tape:([] time:.qt.qf.exec.benchmarks.at 1 2 3 4; sym:4#`EURUSD; venue:4#`a; price:1.0 2.0 9.0 5.0; size:1e6 3e6 1e6 1e6; fill_id:`t1`t2`t3`t4);
    / t1 and t2 are segment 1, t3 segment 2, t4 (the trade judged) segment 1, each stamped when it traded
    segments:([] time:.qt.qf.exec.benchmarks.at 1 2 3 4; sym:4#`EURUSD; venue:4#`a; fill_id:`t1`t2`t3`t4; segment:1 1 2 1);
    m:`trades`segments!(tape;segments);
    judged:update fill_id:enlist `t4 from .qt.qf.exec.benchmarks.trade[4;5.0;1e6;1];
    p:`min_peers`window!(2;0D00:01);
    / the peers are t1 and t2 (t3 is another segment; t4 is the trade itself): (1*1 + 2*3)/4 = 1.75
    .qunit.assertEquals[.qf.exec.bench_segment_flow[judged;m;p];enlist 1.75;"the same segment, strictly before"];
    / a trade of segment 2 has no peer but t3 itself: nothing before it of its segment
    seg2:update fill_id:enlist `t3, time:enlist .qt.qf.exec.benchmarks.at 3 from judged;
    .qunit.assertTrue[null first .qf.exec.bench_segment_flow[seg2;m;`min_peers`window!(1;0D00:01)];"no peer of its segment"];
    / without segment rows the benchmark does not exist yet: null, not an error
    .qunit.assertTrue[null first .qf.exec.bench_segment_flow[judged;enlist[`trades]!enlist tape;p];"no segments input"];
    .qunit.assertTrue[null first .qf.exec.bench_segment_flow[judged;`trades`segments!(tape;0#segments);p];"an empty segments input"];
    / a trade the segmentation did not label has none
    unlabelled:update fill_id:enlist `unknown from judged;
    .qunit.assertTrue[null first .qf.exec.bench_segment_flow[unlabelled;m;p];"a trade with no segment row"]};

.qt.qf.exec.benchmarks_venues.test_segment_flow_reads_each_peers_segment_as_known_at_the_judged_trade:{[t]
    / #3145: the segments come from post-trade curves, so a segment row stamped after the judged trade - or a
    / re-segmentation later - is information the trade could not be judged against
    tape:([] time:.qt.qf.exec.benchmarks.at 1 2 3; sym:3#`EURUSD; venue:3#`a; price:1.0 2.0 9.0; size:3#1e6; fill_id:`t1`t2`t3);
    judged:update fill_id:enlist `t4 from .qt.qf.exec.benchmarks.trade[10;1.1;1e6;1];
    p:`min_peers`window!(2;0D00:01);
    later:([] time:4#.qt.qf.exec.benchmarks.at 3600; sym:4#`EURUSD; venue:4#`a; fill_id:`t1`t2`t3`t4; segment:1 1 2 1);
    .qunit.assertTrue[null first .qf.exec.bench_segment_flow[judged;`trades`segments!(tape;later);p];"peers segmented an hour after the trade are not its peers"];
    known:([] time:.qt.qf.exec.benchmarks.at 5 5 5 20; sym:4#`EURUSD; venue:4#`a; fill_id:`t1`t2`t3`t4; segment:1 1 2 1);
    .qunit.assertEquals[.qf.exec.bench_segment_flow[judged;`trades`segments!(tape;known);p];enlist 1.5;"peers segmented before it count: t1 and t2"];
    / the next day t2 is re-segmented to 2: the trade judged at second 10 keeps the benchmark it had
    resegmented:known,([] time:enlist .qt.qf.exec.benchmarks.at 86400; sym:enlist `EURUSD; venue:enlist `a; fill_id:enlist `t2; segment:enlist 2);
    p1:`min_peers`window!(1;0D00:01);
    .qunit.assertEquals[.qf.exec.bench_segment_flow[judged;`trades`segments!(tape;resegmented);p1];.qf.exec.bench_segment_flow[judged;`trades`segments!(tape;known);p1];"a later re-segmentation does not rewrite the past"]};

.qt.qf.exec.benchmarks_venues.test_a_fill_that_was_reassigned_counts_in_its_latest_segment:{[t]
    / t1 was segment 2 at 09:00 and segment 1 at 10:00 (the live job republishes); the latest row wins
    segments:([] time:2026.09.17D09:00:00.000000000 2026.09.17D10:00:00.000000000 2026.09.17D09:00:00.000000000; sym:3#`EURUSD; venue:3#`a; fill_id:`t1`t1`t2; segment:2 1 2);
    by_id:.qf.exec.bench_segment_map segments;
    got:.qf.exec.bench_lookup[key by_id;value by_id;`$("a|EURUSD|t1";"a|EURUSD|t2";"a|EURUSD|t9")];
    .qunit.assertEquals[got 0 1;1 2;"the later row, and a fill with one row"];
    .qunit.assertTrue[null got 2;"a fill with none"]};

.qt.qf.exec.benchmarks_venues.test_a_fill_is_keyed_by_venue_sym_and_id:{[t]
    / #3383: a venue may number its fills per symbol (#3312), so a GBPUSD fill t1 is not the EURUSD fill t1 - its
    / segment row must not relabel the EURUSD peer. Keyed by (venue; fill_id) alone, t1 read segment 2 and the
    / benchmark was t2's price alone
    tape:([] time:.qt.qf.exec.benchmarks.at 1 2 3 4; sym:4#`EURUSD; venue:4#`a; price:1.0 2.0 9.0 5.0; size:1e6 3e6 1e6 1e6; fill_id:`t1`t2`t3`t4);
    segments:([] time:.qt.qf.exec.benchmarks.at 1 2 3 4 3; sym:`EURUSD`EURUSD`EURUSD`EURUSD`GBPUSD; venue:5#`a; fill_id:`t1`t2`t3`t4`t1; segment:1 1 2 1 2);
    judged:update fill_id:enlist `t4 from .qt.qf.exec.benchmarks.trade[4;5.0;1e6;1];
    .qunit.assertEquals[.qf.exec.bench_segment_flow[judged;`trades`segments!(tape;segments);`min_peers`window!(1;0D00:01)];enlist 1.75;"t1 and t2, as with no GBPUSD row"];
    by_id:.qf.exec.bench_segment_map segments;
    .qunit.assertEquals[.qf.exec.bench_lookup[key by_id;value by_id;`$("a|EURUSD|t1";"a|GBPUSD|t1")];1 2;"one id, two symbols, two segments"]};

.qt.qf.exec.benchmarks_venues.test_min_peers_takes_an_integral_float_as_bench_type_ok_does_and_refuses_a_fraction:{[t]
    tape:([] time:.qt.qf.exec.benchmarks.at 1 2 5 6 10; sym:5#`EURUSD; venue:5#`a; price:1.0 2.0 7.0 6.0 5.0; size:1e6 3e6 2e6 2e6 2e6; side:5#1);
    m:enlist[`trades]!enlist tape;
    judged:.qt.qf.exec.benchmarks.trade[10;1.1;2e6;1];
    .qunit.assertEquals[.qf.exec.bench_peer_flow[judged;m;`min_peers`window!(2f;0D00:01)];.qf.exec.bench_peer_flow[judged;m;`min_peers`window!(2;0D00:01)];"2f is 2, not a refusal"];
    .qunit.assertEquals[.qf.exec.bench_peer_flow[judged;m;`min_peers`window!(2f;0D00:01)];enlist 4.125;"and the value is the same"];
    .qunit.assertThrows[{[x] .qf.exec.bench_peer_flow[x;::;enlist[`min_peers]!enlist 1.5]};judged;"bench_peer_flow: param min_peers must be a whole number, one or more";"a fraction"];
    .qunit.assertThrows[{[x] .qf.exec.bench_peer_flow[x;::;enlist[`min_peers]!enlist 0f]};judged;"bench_peer_flow: param min_peers must be a whole number, one or more";"zero as a float"]};

.qt.qf.exec.benchmarks_venues.test_a_crossed_consolidated_book_has_no_mid_but_keeps_each_touch:{[t]
    / venue a bids 1.1005 while venue b offers 1.1002: crossed across venues (#3145 REF-18)
    book:([] time:2#2026.09.17D10:00:00.000000000; sym:2#`EURUSD; venue:`a`b; bid:1.1005 1.1000; ask:1.1008 1.1002);
    m:enlist[`book]!enlist book;
    judged:([] time:2#2026.09.17D10:00:01.000000000; sym:2#`EURUSD; venue:`a`a; price:2#1.1003; size:2#1e6; side:1 -1);
    .qunit.assertEquals[.qf.exec.bench_consolidated_mid[judged;m;::];2#0n;"the middle of a crossed book is no market mid"];
    .qunit.assertEquals[.qf.exec.bench_best_venue[judged;m;::];1.1002 1.1005;"each side's touch could still be traded"]};
