/ test_lob_features_depth.q - the depth and imbalance features of src/market_data/lob_features_depth.q
/ (#3125). Every value is worked by hand above its assertion, on the demo window test_lob_features.q
/ describes (B0-B3 in force 3, 3, 2 and 2 seconds of 10; B2 has no ask, B3 is locked at 99.96). On a
/ full-amount ladder a level counts the size it adds over the largest level before it: B0's 1 2 3m add
/ 1m each, B1's bid 2 2m adds 2 then 0, its ask 1 4m adds 1 then 3, B3's bid 1 1m adds 1 then 0 and its ask
/ 3 1m adds 3 then 0.

.qt.qf.mkt.lob_features_depth.v:{[name;kind;extra]
    .qf.mkt.lob_measure[name;.qf.demo.lob_window kind;.qf.demo.lob_span,extra]}

.qt.qf.mkt.lob_features_depth.near:{[actual;expected;msg] .qt.support.assertApprox[actual;expected;1e-9*1|abs expected;msg]}

.qt.qf.mkt.lob_features_depth.test_depth_size__sums_additive_levels_and_takes_the_largest_full_amount_level:{[t]
    v:.qt.qf.mkt.lob_features_depth.v[`depth_size];
    / both sides, 5 levels, additive: B0 6+6, B1 4+5, B2 1 (an absent side is zero, not null), B3 2+4: (12*3+9*3+1*2+6*2)/10
    .qt.qf.mkt.lob_features_depth.near[v[`additive;()!()];1e6*((12*3)+(9*3)+(1*2)+6*2)%10;"additive"];
    / full amount: B0 3+3, B1 2+4, B2 1, B3 1+3
    .qt.qf.mkt.lob_features_depth.near[v[`full_amount;()!()];1e6*((6*3)+(6*3)+(1*2)+4*2)%10;"full amount"];
    / the bid's best level: 1, 2, 1, 1
    .qt.qf.mkt.lob_features_depth.near[v[`additive;`levels`book_side!(1;`bid)];1e6*((1*3)+(2*3)+(1*2)+1*2)%10;"one level of the bid"];
    .qunit.assertThrows[v[`additive];enlist[`book_side]!enlist `either;"lob_depth_size: param book_side must be one of bid, ask, both";"an unknown side"];
    .qunit.assertThrows[v[`additive];enlist[`levels]!enlist 0;"lob_depth_size: param levels must be a whole number, at least 1";"no levels"]};

.qt.qf.mkt.lob_features_depth.test_depth_within_bps__counts_the_levels_near_the_mid:{[t]
    v:.qt.qf.mkt.lob_features_depth.v[`depth_within_bps];
    / 2.5 bps of 100 is 0.025: B0 99.99 99.98 and 100.01 100.02: 3+3; B1 99.98 and 100.02: 2+1; B2 no mid: null;
    / B3 mid 99.96: 99.96 99.95 (1 bp) and 99.96 99.97: 2+4
    .qt.qf.mkt.lob_features_depth.near[v[`additive;enlist[`bps]!enlist 2.5];1e6*((6*3)+(3*3)+6*2)%8;"additive"];
    / full amount, the same levels: B0 2+2, B1 2+1, B3 1+3
    .qt.qf.mkt.lob_features_depth.near[v[`full_amount;enlist[`bps]!enlist 2.5];1e6*((4*3)+(3*3)+4*2)%8;"full amount"];
    .qunit.assertThrows[v[`additive];enlist[`bps]!enlist 0f;"lob_depth_within_bps: param bps must be a positive number (a null is refused)";"a zero distance"]};

.qt.qf.mkt.lob_features_depth.test_levels_quoted__counts_the_usable_levels:{[t]
    v:.qt.qf.mkt.lob_features_depth.v[`levels_quoted];
    / both: 6, 4, 1, 4; the bid: 3, 2, 1, 2
    .qt.qf.mkt.lob_features_depth.near[v[`additive;()!()];((6*3)+(4*3)+(1*2)+4*2)%10;"both sides"];
    .qt.qf.mkt.lob_features_depth.near[v[`additive;enlist[`book_side]!enlist `bid];((3*3)+(2*3)+(1*2)+2*2)%10;"the bid"];
    .qunit.assertEquals[v[`additive;enlist[`agg]!enlist `min];1f;"the one-sided book"];
    .qunit.assertThrows[v[`additive];enlist[`book_side]!enlist 1;"lob_levels_quoted: param book_side has the wrong type - it must have the type of its default";"a number for a side"]};

.qt.qf.mkt.lob_features_depth.test_unfillable_share__is_the_time_a_clip_cannot_be_priced:{[t]
    v:.qt.qf.mkt.lob_features_depth.v[`unfillable_share];
    / 2m, additive: only B2 (no ask) cannot: 2 of 10 seconds
    .qt.qf.mkt.lob_features_depth.near[v[`additive;enlist[`size]!enlist 2e6];0.2;"additive"];
    / full amount: B3's bid of two 1m levels has no 2m level too: 4 of 10
    .qt.qf.mkt.lob_features_depth.near[v[`full_amount;enlist[`size]!enlist 2e6];0.4;"full amount"];
    / the bid alone: B2's single 1m level and B3's two 1m levels both fall short: 4 of 10
    .qt.qf.mkt.lob_features_depth.near[v[`full_amount;`size`book_side!(2e6;`bid)];0.4;"the bid alone: B2 and B3"];
    .qt.qf.mkt.lob_features_depth.near[v[`additive;`size`book_side!(2e6;`bid)];0.2;"the bid alone, additive: B2"];
    / 7m is more than any book holds
    .qt.qf.mkt.lob_features_depth.near[v[`additive;enlist[`size]!enlist 7e6];1f;"always"];
    .qunit.assertThrows[v[`additive];enlist[`size]!enlist 0n;"lob_unfillable_share: param size must be a positive number (a null is refused)";"a null size"]};

.qt.qf.mkt.lob_features_depth.test_size_at_cost__solves_the_largest_size_within_the_budget:{[t]
    v:.qt.qf.mkt.lob_features_depth.v[`size_at_cost];
    / buy within 1.5 bps, limit mid*1.00015. B0 limit 100.015: the 1m at 100.01 is inside, the next level passes it, so
    / (100.02*1m - 100.01m)/(100.02-100.015) = 2m (VWAP(2m) = 100.015). B1 limit 100.015: the touch 100.02 is already
    / above: 0. B2 no mid: null. B3 limit 99.974994: all 4m average 99.9625: the whole depth
    .qt.qf.mkt.lob_features_depth.near[v[`additive;enlist[`bps]!enlist 1.5];1e6*((2*3)+(0*3)+4*2)%8;"buy, additive"];
    / sell, limit mid*0.99985: B0 99.985: 2m as for the buy; B1 99.985 above the touch 99.98: 0; B3 99.945006: both levels, 2m
    .qt.qf.mkt.lob_features_depth.near[v[`additive;`bps`direction!(1.5;`sell)];1e6*((2*3)+(0*3)+2*2)%8;"sell, additive"];
    / full amount, buy: the largest level priced within the limit: B0 the 1m at 100.01; B1 none; B3 the 3m at 99.96
    .qt.qf.mkt.lob_features_depth.near[v[`full_amount;enlist[`bps]!enlist 1.5];1e6*((1*3)+(0*3)+3*2)%8;"buy, full amount"];
    .qunit.assertThrows[v[`additive];enlist[`direction]!enlist `bid;"lob_size_at_cost: param direction must be one of buy, sell";"a side, not a direction"]};

.qt.qf.mkt.lob_features_depth.test_obi_l1__is_the_touch_imbalance_with_an_absent_side_zero:{[t]
    / B0 (1-1)/2 = 0, B1 (2-1)/3, B2 (1-0)/1 = 1, B3 (1-3)/4 = -0.5
    want:((0f*3)+(3%3)+(1f*2)+(-0.5*2))%10;
    .qt.qf.mkt.lob_features_depth.near[.qt.qf.mkt.lob_features_depth.v[`obi_l1;`additive;()!()];want;"additive"];
    .qt.qf.mkt.lob_features_depth.near[.qt.qf.mkt.lob_features_depth.v[`obi_l1;`full_amount;()!()];want;"the best level is the same under either kind"];
    .qunit.assertThrows[.qt.qf.mkt.lob_features_depth.v[`obi_l1;`additive];enlist[`levels]!enlist 2;"lob_obi_l1: unknown option(s) levels - known: *";"no levels param"]};

.qt.qf.mkt.lob_features_depth.test_obi__weighs_every_level_a_shallow_book_has:{[t]
    v:.qt.qf.mkt.lob_features_depth.v[`obi];
    / 5 levels, additive: B0 0, B1 (4-5)/9, B2 1, B3 (2-4)/6: (0 - 3/9 + 2 - 2/3)/10
    .qt.qf.mkt.lob_features_depth.near[v[`additive;()!()];((3*(4-5)%9)+(1f*2)+2*(2-4)%6)%10;"additive"];
    / full amount: B0 (3-3), B1 (2-4)/6, B2 1, B3 (1-3)/4
    .qt.qf.mkt.lob_features_depth.near[v[`full_amount;()!()];((3*(2-4)%6)+(1f*2)+2*(1-3)%4)%10;"full amount"];
    .qunit.assertThrows[v[`additive];enlist[`levels]!enlist -1;"lob_obi: param levels must be a whole number, at least 1";"negative levels"]};

.qt.qf.mkt.lob_features_depth.test_obi_decay__weighs_near_levels_more:{[t]
    v:.qt.qf.mkt.lob_features_depth.v[`obi_decay];
    / decay ln 2: weights 1, 1/2, 1/4. Additive: B0 2.75 against 2.75: 0; B1 2+1 against 1+2: 0; B2 1; B3 1.5 against 3.5: -0.4
    .qt.qf.mkt.lob_features_depth.near[v[`additive;enlist[`decay]!enlist log 2];((1f*2)+2*-0.4)%10;"additive"];
    / full amount: B0 1.75 each: 0; B1 2 against 1+1.5: -0.5/4.5; B2 1; B3 1 against 3: -0.5
    .qt.qf.mkt.lob_features_depth.near[v[`full_amount;enlist[`decay]!enlist log 2];((3*-0.5%4.5)+(1f*2)+2*-0.5)%10;"full amount"];
    / no decay is obi over the same levels
    .qt.qf.mkt.lob_features_depth.near[v[`additive;enlist[`decay]!enlist 0];.qt.qf.mkt.lob_features_depth.v[`obi;`additive;enlist[`levels]!enlist 10];"decay 0 is obi"];
    .qunit.assertThrows[v[`additive];enlist[`decay]!enlist -0.1;"lob_obi_decay: param decay must be at least 0";"a negative decay"]};

.qt.qf.mkt.lob_features_depth.test_obi_within_bps__is_the_imbalance_of_the_depth_near_the_mid:{[t]
    v:.qt.qf.mkt.lob_features_depth.v[`obi_within_bps];
    / 2.5 bps, additive: B0 (3-3) = 0, B1 (2-1)/3, B2 no mid: null, B3 (2-4)/6
    .qt.qf.mkt.lob_features_depth.near[v[`additive;enlist[`bps]!enlist 2.5];((3*1%3)+2*(2-4)%6)%8;"additive"];
    / full amount: B0 (2-2), B1 (2-1)/3, B3 (1-3)/4
    .qt.qf.mkt.lob_features_depth.near[v[`full_amount;enlist[`bps]!enlist 2.5];((3*1%3)+2*(1-3)%4)%8;"full amount"];
    .qunit.assertThrows[v[`additive];enlist[`bps]!enlist `ten;"lob_obi_within_bps: param bps has the wrong type - it must have the type of its default";"a symbol for a distance"]};

/ A bid whose level 0 is withdrawn is a missing side (one_sided_share counts it): it cannot fill, though level 1 holds the size.
.qt.qf.mkt.lob_features_depth.test_unfillable_share_counts_a_withdrawn_touch_as_a_missing_side:{[t]
    s:2026.09.17D10:00:00.000000000;
    x:([] t:enlist s; bid_prices:enlist 99.99 99.98; bid_sizes:enlist 0 1e6; ask_prices:enlist 100.01 100.02; ask_sizes:enlist 1e6 1e6; ladder:enlist `additive);
    p:`start`end!(s;s+0D00:00:01);
    w:.qf.mkt.lob_book[x;`t;p`start;p`end];
    .qunit.assertEquals[.qf.mkt.lob_one_sided_share[w;p];1f;"one-sided the whole window"];
    .qunit.assertEquals[.qf.mkt.lob_unfillable_share[w;p,`book_side`size!(`bid;1e6)];1f;"so the bid fills nothing"];
    .qunit.assertEquals[.qf.mkt.lob_unfillable_share[w;p,`book_side`size!(`ask;1e6)];0f;"the ask still fills"]};
