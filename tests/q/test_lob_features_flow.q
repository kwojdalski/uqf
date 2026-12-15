/ test_lob_features_flow.q - the order-flow and activity features of src/market_data/lob_features_flow.q
/ (#3125). Every value is worked by hand above its assertion, on the demo window test_lob_features.q
/ describes. Its transitions are B1 at 10:00:03 (against the opening book B0), B2 at 10:00:06 and B3 at
/ 10:00:08.
/ .
/ The best-level order flow (Cont-Kukanov-Stoikov, bid flow minus ask flow; a side improves when its price
/ moves towards the other side, and an absent ask is priced at infinity, an absent bid below any price):
/   B0->B1  bid 99.99->99.98 worse: -1m; ask 100.01->100.02 worse: -1m;       OFI -1 - (-1) = 0
/   B1->B2  bid 99.98->99.99 better: +1m; ask 100.02->none worse: -1m;        OFI  1 - (-1) = 2m
/   B2->B3  bid 99.99->99.96 worse: -1m; ask none->99.96 better: +3m;         OFI -1 - 3    = -4m

.qt.qf.mkt.lob_features_flow.v:{[name;kind;extra]
    .qf.mkt.lob_measure[name;.qf.demo.lob_window kind;.qf.demo.lob_span,extra]}

.qt.qf.mkt.lob_features_flow.near:{[actual;expected;msg] .qt.support.assertApprox[actual;expected;1e-9*1|abs expected;msg]}

.qt.qf.mkt.lob_features_flow.test_ofi_sum__adds_the_order_flow_of_the_windows_transitions:{[t]
    v:.qt.qf.mkt.lob_features_flow.v[`ofi_sum];
    .qt.qf.mkt.lob_features_flow.near[v[`additive;()!()];-2e6;"0 + 2m - 4m"];
    .qt.qf.mkt.lob_features_flow.near[v[`full_amount;()!()];-2e6;"the best level is the same under either kind"];
    / the second level: B0->B1 bid 99.98->99.97 worse -2m, ask 100.02->100.04 worse -2m: 0; B1->B2 bid 99.97->none worse
    / -2m, ask 100.04->none worse -4m: 2m; B2->B3 bid none->99.95 better +1m, ask none->99.97 better +1m: 0. Two levels: -2m + 2m
    .qt.qf.mkt.lob_features_flow.near[v[`additive;enlist[`levels]!enlist 2];0f;"two levels"];
    / from 10:00:07 only B3 arrives
    .qt.qf.mkt.lob_features_flow.near[v[`additive;enlist[`start]!enlist 2026.09.17D10:00:07];-4e6;"one transition"];
    .qunit.assertThrows[v[`additive];enlist[`levels]!enlist 0;"lob_ofi_sum: param levels must be a whole number, at least 1";"no levels"]};

.qt.qf.mkt.lob_features_flow.test_ofi_norm__scales_the_flow_by_the_time_weighted_depth:{[t]
    / best-level depth, both sides: B0 2m, B1 3m, B2 1m, B3 4m: (2*3+3*3+1*2+4*2)/10 = 2.5m; -2m / 2.5m
    .qt.qf.mkt.lob_features_flow.near[.qt.qf.mkt.lob_features_flow.v[`ofi_norm;`additive;()!()];-0.8;"-2m over 2.5m"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_flow.v[`ofi_norm;`additive];enlist[`levels]!enlist 1.5;"lob_ofi_norm: param levels must be a whole number, at least 1";"a fractional level count"]};

.qt.qf.mkt.lob_features_flow.test_ofi_beta__regresses_the_mid_move_on_the_flow_of_each_step:{[t]
    v:.qt.qf.mkt.lob_features_flow.v[`ofi_beta];
    / step 5s: (10:00:00, 10:00:05] holds B1's flow 0 and the mid stays 100; (10:00:05, 10:00:10] holds 2m - 4m = -2m and the
    / mid goes 100 -> 99.96, -4 bps. Through (0, 0) and (-2m, -4): a slope of 2e-6 bps per unit
    .qt.qf.mkt.lob_features_flow.near[v[`additive;enlist[`step]!enlist 0D00:00:05];2e-6;"two intervals"];
    / step 1s: every interval with a mid at both ends carries no flow - nothing to regress on
    .qunit.assertTrue[null v[`additive;()!()];"no variation in the flow"];
    .qunit.assertThrows[v[`additive];enlist[`step]!enlist 0D;"lob_ofi_beta: param step must be a positive timespan";"a zero step"]};

.qt.qf.mkt.lob_features_flow.test_top_change_rate__counts_the_touch_changes_per_second:{[t]
    v:.qt.qf.mkt.lob_features_flow.v[`top_change_rate];
    / each of the three transitions moves the touch: 3 in 10 seconds
    .qt.qf.mkt.lob_features_flow.near[v[`additive;()!()];0.3;"3 per 10s"];
    / an identical book resent changes nothing: the opening book B0, then a copy of it at 10:00:05
    w:.qf.demo.lob_window`additive;
    resent:(1#w),update time:2026.09.17D10:00:05 from 1#w;
    .qunit.assertEquals[.qf.mkt.lob_top_change_rate[resent;.qf.demo.lob_span];0f;"a resend is not a change"];
    .qunit.assertThrows[v[`additive];enlist[`step]!enlist 0D00:00:01;"lob_top_change_rate: unknown option(s) step - known: *";"a param it does not take"]};

.qt.qf.mkt.lob_features_flow.test_top_lifetime_s__is_the_time_between_changes_of_a_best_price:{[t]
    v:.qt.qf.mkt.lob_features_flow.v[`top_lifetime_s];
    / the bid changes at 3, 6 and 8 (lifetimes 3 and 2); the ask at 3 (100.01->100.02), 6 (gone) and 8 (back): 3 and 2
    .qt.qf.mkt.lob_features_flow.near[v[`additive;()!()];2.5;"the median of 3 2 3 2"];
    / from 10:00:04: changes at 6 and 8 only, one whole lifetime of 2 per side
    .qt.qf.mkt.lob_features_flow.near[v[`additive;`start`stat!(2026.09.17D10:00:04;`mean)];2f;"the mean of 2 2"];
    .qunit.assertThrows[v[`additive];enlist[`stat]!enlist `max;"lob_top_lifetime_s: param stat must be one of median, mean";"an unknown stat"]};

/ #3538 QL2-5: the first transition was measured against an opening book of any age. With B0 a day old (5s max_age) only
/ B2 (10:00:06) and B3 (10:00:08) are transitions, and each changes the touch: 2 changes over the 10s window = 0.2/s,
/ not the 3/10 = 0.3 that counted B1 against the stale B0.
.qt.qf.mkt.lob_features_flow.test_a_stale_opening_book_is_no_transition_origin:{[t]
    w:.qf.demo.lob_window`additive;
    stale:update time:2026.09.16D10:00:00.000000000 from w where i=0;
    .qt.qf.mkt.lob_features_flow.near[.qf.mkt.lob_measure[`top_change_rate;stale;.qf.demo.lob_span];0.2;"two transitions in 10s"];
    .qt.qf.mkt.lob_features_flow.near[.qf.mkt.lob_measure[`top_change_rate;w;.qf.demo.lob_span];0.3;"fresh opening book: three"]};
