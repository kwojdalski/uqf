/ test_lob_features_quality.q - the book-quality features of src/market_data/lob_features_quality.q (#3125).
/ Every value is worked by hand above its assertion. On the demo window test_lob_features.q describes, of
/ the 10 seconds B0 and B1 are two-sided for 3 each, B2 has no ask for 2 and B3 is locked for 2; none is
/ older than the 5s max_age. A share is of the whole window, so they add up: crossed, locked, one-sided,
/ the rest of the fresh time, the stale time and the time before any book.

.qt.qf.mkt.lob_features_quality.v:{[name;extra]
    .qf.mkt.lob_measure[name;.qf.demo.lob_window`additive;.qf.demo.lob_span,extra]}

/ A crossed book at 10:00:00 (bid 100.02 over ask 100.01), a normal one at 10:00:04, both 1m a side.
.qt.qf.mkt.lob_features_quality.crossed:{[]
    .qf.mkt.lob_book[.qt.qf.mkt.lob_features.books[2026.09.17D10:00:00 2026.09.17D10:00:04;100.02 99.99;100.01 100.01];`source_time;0Np;0Np]}

.qt.qf.mkt.lob_features_quality.test_crossed_share__is_the_time_the_bid_is_over_the_ask:{[t]
    .qunit.assertEquals[.qt.qf.mkt.lob_features_quality.v[`crossed_share;()!()];0f;"locked is not crossed"];
    / crossed 10:00:00-10:00:04 of 10:00:00-10:00:10, max_age 1m so nothing goes stale
    p:`start`end`max_age!(2026.09.17D10:00:00;2026.09.17D10:00:10;0D00:01);
    .qunit.assertEquals[.qf.mkt.lob_crossed_share[.qt.qf.mkt.lob_features_quality.crossed[];p];0.4;"4 of 10 seconds"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_quality.v[`crossed_share];enlist[`agg]!enlist `twa;"lob_crossed_share: unknown option(s) agg - known: *";"a window feature has no agg"]};

.qt.qf.mkt.lob_features_quality.test_locked_share__is_the_time_both_tops_share_a_price:{[t]
    .qunit.assertEquals[.qt.qf.mkt.lob_features_quality.v[`locked_share;()!()];0.2;"B3: 2 of 10 seconds"];
    .qunit.assertEquals[.qt.qf.mkt.lob_features_quality.v[`locked_share;enlist[`start]!enlist 2026.09.17D10:00:06];0.5;"2 of the last 4"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_quality.v[`locked_share];enlist[`max_age]!enlist 0D;"lob_locked_share: param max_age must be a positive timespan";"a zero max_age"]};

.qt.qf.mkt.lob_features_quality.test_one_sided_share__is_the_time_a_side_is_missing:{[t]
    v:.qt.qf.mkt.lob_features_quality.v[`one_sided_share];
    .qunit.assertEquals[v ()!();0.2;"B2: 2 of 10 seconds"];
    .qunit.assertEquals[v enlist[`book_side]!enlist `ask;0.2;"the ask is the missing side"];
    .qunit.assertEquals[v enlist[`book_side]!enlist `bid;0f;"the bid never is"];
    .qunit.assertThrows[v;enlist[`book_side]!enlist `both;"lob_one_sided_share: param book_side must be one of bid, ask, either";"both is not a missing side"]};

.qt.qf.mkt.lob_features_quality.test_two_sided_coverage__is_the_fresh_two_sided_time:{[t]
    / B0, B1 and B3: 3 + 3 + 2 of 10
    .qunit.assertEquals[.qt.qf.mkt.lob_features_quality.v[`two_sided_coverage;()!()];0.8;"8 of 10 seconds"];
    / max_age 2s: B0 is stale from the start (0), B1 fresh 10:00:03-10:00:05 (2), B3 2: 4 of 10
    .qunit.assertEquals[.qt.qf.mkt.lob_features_quality.v[`two_sided_coverage;enlist[`max_age]!enlist 0D00:00:02];0.4;"stale time does not cover"];
    .qunit.assertThrows[{.qf.mkt.lob_two_sided_coverage[x;::]};delete bid from .qf.demo.lob_window`additive;"lob_two_sided_coverage: w is missing required column(s) bid";"no bid column"]};

.qt.qf.mkt.lob_features_quality.test_stale_share__is_the_time_the_book_in_force_is_older_than_max_age:{[t]
    .qunit.assertEquals[.qt.qf.mkt.lob_features_quality.v[`stale_share;()!()];0f;"no book older than 5s"];
    / max_age 2s: B0 (09:59:58) stale for all its 3 seconds, B1 for 10:00:05-10:00:06: 4 of 10
    .qunit.assertEquals[.qt.qf.mkt.lob_features_quality.v[`stale_share;enlist[`max_age]!enlist 0D00:00:02];0.4;"3 + 1 of 10 seconds"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_quality.v[`stale_share];enlist[`max_age]!enlist 2;"lob_stale_share: param max_age has the wrong type - it must have the type of its default";"a number for an age"]};

.qt.qf.mkt.lob_features_quality.test_max_gap_s__is_the_longest_time_no_book_arrived:{[t]
    / marks 10:00:00, 03, 06, 08, 10: gaps 3, 3, 2, 2
    .qunit.assertEquals[.qt.qf.mkt.lob_features_quality.v[`max_gap_s;()!()];3f;"3 seconds"];
    / only the opening book: the whole window is one gap
    .qunit.assertEquals[.qf.mkt.lob_max_gap_s[1#.qf.demo.lob_window`additive;.qf.demo.lob_span];10f;"nothing arrived"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_quality.v[`max_gap_s];enlist[`start]!enlist 2026.09.17;"lob_max_gap_s: param start has the wrong type - it must have the type of its default";"a date for a bound"]};

.qt.qf.mkt.lob_features_quality.test_max_gap_s__is_null_for_a_window_of_no_length:{[t]
    s:2026.09.17D10:00:00.000000000;
    p:`start`end!(s;s);
    w:.qf.demo.lob_window`additive;
    .qunit.assertTrue[null .qf.mkt.lob_max_gap_s[w;p];"no length, no gap"];
    .qunit.assertTrue[null .qf.mkt.lob_crossed_share[w;p];"as the shares are"]};
