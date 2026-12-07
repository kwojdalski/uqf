/ test_reference_combines.q - the venue-weighted and the anti-spoof reference mids (src/etl/core/reference_library.q, #3017).
/ .
/ Both are PARAMETERISED combines (reference_variant.q, add_combine): they read each book's venue through what the combine declares,
/ so a variant that names one prices through the same road a plain combine does. Every expected number is worked by hand in the
/ assertion's message. The trades anti_spoof reads are a stand-in table, `demo_trades`, declared sorted (sym, venue, source_time) for the
/ test only, so these tests are self-contained and can declare a WRONG sort too. The real one (crypto_public_trades, #3013) is declared
/ the same way, and one test below proves its declaration is accepted.

.qt.qetl.reference.combines.t0:2026.09.17D10:10:00

/ The books of one sym on four venues at 10:09:59, each mid a round number, bid and ask half a unit either side.
.qt.qetl.reference.combines.books:{[]
    s:([] sym:4#`EURUSD; source:`binance_spot`okx_spot`bybit_spot`kraken_spot; source_time:4#.qt.qetl.reference.combines.t0-0D00:00:01;
        bid:99.5 101.5 109.5 89.5; ask:100.5 102.5 110.5 90.5; clock:4#`venue;
        bid_prices:4#enlist enlist 0n; ask_prices:4#enlist enlist 0n; bid_sizes:(enlist 1f;enlist 1f;enlist 1f;enlist 5000f); ask_sizes:(enlist 1f;enlist 1f;enlist 1f;enlist 5000f));
    .qetl.variant.slice s}

/ The same four books under the names a, b, c, d - alphabetical, so a slice keeps the order: mids 100, 102, 110, 90 and c showing 5000 each side.
.qt.qetl.reference.combines.abcd:{[]
    .qetl.variant.slice ([] sym:4#`EURUSD; source:`a`b`c`d; source_time:4#.qt.qetl.reference.combines.t0-0D00:00:01;
        bid:99.5 101.5 109.5 89.5; ask:100.5 102.5 110.5 90.5; clock:4#`venue;
        bid_prices:4#enlist enlist 0n; ask_prices:4#enlist enlist 0n; bid_sizes:(enlist 1f;enlist 1f;enlist 5000f;enlist 1f); ask_sizes:(enlist 1f;enlist 1f;enlist 5000f;enlist 1f))}

/ Register a variant named for the test, price it at the instant, and take it out again.
.qt.qetl.reference.combines.price:{[books;transform;combine;params]
    nm:`t_combine;
    .qetl.reference.register[nm;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;transform;combine;params)];
    r:.qetl.reference.at[nm;books;0Wn;enlist `EURUSD;enlist .qt.qetl.reference.combines.t0;enlist `venue];
    .qetl.reference.variants:(enlist nm) _ .qetl.reference.variants;
    `bid`ask`mid!first each (r`same)`bid`ask`mid}

.qt.qetl.reference.combines.near:{[got;want] .qt.support.approx[1e-9;got;want]}

.qt.qetl.reference.combines.weights:{[] (`binance_spot`okx_spot`other)!0.7 0.2 0.1}

/ A (sym; venue; source_time) stand-in for the trades, with the declared sort the combine reads, and the rows given - and the next date's
/ partition, empty, as a window needs the date its late receipts are stored under registered too (#3342).
.qt.qetl.reference.combines.declare:{[trades]
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    .qetl.reference.add_trades[`demo_trades;2026.09.17;.qetl.mapped.arrange[`demo_trades;trades]];
    .qetl.reference.add_trades[`demo_trades;2026.09.18;.qetl.mapped.arrange[`demo_trades;0#trades]]}

.qt.qetl.reference.combines.forget:{[]
    delete from `.qetl.plant.sort_rules where table=`demo_trades;
    .qetl.reference.drop_trades `demo_trades}

.qt.qetl.reference.combines.trades:{[venues;ago;size]
    ([] sym:(count venues)#`EURUSD; venue:venues; source_time:.qt.qetl.reference.combines.t0-ago; size:size; price:(count venues)#1f; side:(count venues)#`buy; trade_id:til count venues)}

.qt.qetl.reference.combines.spoof:`trades`window`half_life!(`demo_trades;0D00:05:00;0D00:01:00)

/ --- venue_wmean ---------------------------------------------------------------------------------------

.qt.qetl.reference.combines.test_the_70_20_10_example_is_the_hand_computed_price:{[t]
    / binance 100 x 0.7, okx 102 x 0.2, and `other` 0.1 split between bybit (110) and kraken (90): 0.05 each
    / 70 + 20.4 + 5.5 + 4.5 = 100.4; the sides the same way: bid 99.9, ask 100.9
    r:.qt.qetl.reference.combines.price[.qt.qetl.reference.combines.books[];`top;`venue_wmean;`weights`min_weight!(.qt.qetl.reference.combines.weights[];0.7)];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`mid;100.4];"mid 70 + 20.4 + 5.5 + 4.5"];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`bid;99.9];"bid 99.9"];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`ask;100.9];"ask 100.9"]};

.qt.qetl.reference.combines.test_a_one_sided_venue_leaves_the_mid_and_is_renormalised_while_enough_weight_is_live:{[t]
    b:.qt.qetl.reference.combines.books[];
    / binance withdraws its ask: it has no mid; okx 0.2 + other 0.1 = 0.3 is live, so with min_weight 0.3
    / mid (0.2 x 102 + 0.05 x 110 + 0.05 x 90) / 0.3 = 30.4 / 0.3; ask (0.2 x 102.5 + 0.05 x 110.5 + 0.05 x 90.5) / 0.3 = 30.55 / 0.3
    / and its bid still counts in full: 99.9
    one:update ask:0n from b where source=`binance_spot;
    r:.qt.qetl.reference.combines.price[one;`top;`venue_wmean;`weights`min_weight!(.qt.qetl.reference.combines.weights[];0.3)];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`mid;30.4%0.3];"mid renormalised over the 0.3 that is live"];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`ask;30.55%0.3];"ask renormalised"];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`bid;99.9];"the bid has every venue"];
    / the same books under min_weight 0.7: 0.3 live is not enough, so no mid and no ask - and still a bid
    s:.qt.qetl.reference.combines.price[one;`top;`venue_wmean;`weights`min_weight!(.qt.qetl.reference.combines.weights[];0.7)];
    .qunit.assertTrue[(null s`mid) and null s`ask;"below min_weight the price is null"];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[s`bid;99.9];"a side every venue quotes is still priced"]};

.qt.qetl.reference.combines.test_binance_down_never_becomes_an_okx_price:{[t]
    b:.qt.qetl.reference.combines.books[];
    gone:select from b where source<>`binance_spot;
    r:.qt.qetl.reference.combines.price[.qetl.variant.slice gone;`top;`venue_wmean;`weights`min_weight!(.qt.qetl.reference.combines.weights[];0.7)];
    .qunit.assertTrue[null r`mid;"live declared weight 0.3 < 0.7: null, not okx's 102"];
    / and a venue the weights do not name, with `other` live, still prices when the floor allows
    ok:.qt.qetl.reference.combines.price[.qetl.variant.slice gone;`top;`venue_wmean;`weights`min_weight!(.qt.qetl.reference.combines.weights[];0.3)];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[ok`mid;30.4%0.3];"floor 0.3 allows it"]};

.qt.qetl.reference.combines.test_other_counts_only_when_an_unnamed_venue_is_live:{[t]
    / only binance and okx quote: the 0.1 for `other` has no one to go to, so live weight is 0.9
    / (0.7 x 100 + 0.2 x 102) / 0.9 = 90.4 / 0.9
    two:select from .qt.qetl.reference.combines.books[] where source in `binance_spot`okx_spot;
    r:.qt.qetl.reference.combines.price[.qetl.variant.slice two;`top;`venue_wmean;`weights`min_weight!(.qt.qetl.reference.combines.weights[];0.7)];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`mid;90.4%0.9];"90.4 / 0.9"]};

.qt.qetl.reference.combines.test_the_default_weights_are_an_equal_mean_and_a_book_without_a_price_adds_nothing:{[t]
    / 100, 102, 110, 90: 402 / 4 = 100.5
    r:.qt.qetl.reference.combines.price[.qt.qetl.reference.combines.books[];`top;`venue_wmean;(`symbol$())!()];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`mid;100.5];"every venue equal"]};

.qt.qetl.reference.combines.refuses:{[params;pattern;msg]
    .qetl.reference.variants:(enlist `t_refused) _ .qetl.reference.variants;
    .qunit.assertThrows[{.qetl.reference.register[x 0;x 1]};(`t_refused;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`venue_wmean;params));pattern;msg];
    .qunit.assertTrue[not `t_refused in key .qetl.reference.variants;"a refused variant is not registered: ",msg]}

.qt.qetl.reference.combines.test_registration_refuses_weights_that_are_not_positive_or_do_not_sum_to_one_and_a_floor_outside_the_range:{[t]
    f:.qt.qetl.reference.combines.refuses;
    f[`weights`min_weight!((`a`other)!0.5 0.4;0.5);"*must sum to 1, not 0.9";"weights summing to 0.9"];
    f[`weights`min_weight!((`a`b`other)!1.2 -0.4 0.2;0.5);"*must all be positive*";"a negative weight"];
    f[`weights`min_weight!((`a`b)!1 0f;0.5);"*must all be positive*";"a zero weight"];
    f[`weights`min_weight!((`a`b)!0.5 0.5;0f);"*min_weight must be above 0 and at most 1, not 0";"a floor of 0"];
    f[`weights`min_weight!((`a`b)!0.5 0.5;1.5);"*min_weight must be above 0 and at most 1, not 1.5";"a floor above 1"];
    f[`weights`min_weight!((`a`b)!1 1;0.5);"*must be a dictionary of venue to a float weight";"integer weights"];
    f[`weights`min_weight!(`a`b;0.5);"*parameter weights must have the type of the transform's default";"weights that are not a dictionary"];
    f[enlist[`qty]!enlist 5f;"*has no parameter qty";"a parameter neither the transform nor the combine has"]}

.qt.qetl.reference.combines.test_an_existing_variants_definition_is_unchanged_by_parameterised_combines:{[t]
    .qunit.assertEquals[(.qetl.reference.def `best_top)`params;(`symbol$())!();"variant #1 has no parameters, as before"];
    .qunit.assertEquals[(.qetl.reference.def `vwap_1m_best)`params;enlist[`qty]!enlist 1000000f;"a variant of a plain combine stores the transform's parameters alone"];
    .qunit.assertEquals[key (.qetl.reference.def `best_top);`venues`stale`offset`transform`combine`params`needs`match;"and the same keys"]};

/ --- anti_spoof ----------------------------------------------------------------------------------------

.qt.qetl.reference.combines.test_a_venue_that_shows_size_and_trades_nothing_gets_no_weight:{[t]
    / kraken shows 5000 on each side and has no trade: a mid_sized book would weigh it 10000, anti_spoof weighs it 0.
    / a traded 10, 1 minute ago: 10 x e^-1; b traded 10, 3 minutes ago: 10 x e^-3. mids 100 and 102.
    .qt.qetl.reference.combines.declare .qt.qetl.reference.combines.trades[`a`b;0D00:01:00 0D00:03:00;10 10f];
    named:.qt.qetl.reference.combines.abcd[];
    r:.qt.qetl.reference.combines.price[named;`mid_sized;`anti_spoof;.qt.qetl.reference.combines.spoof];
    sized:.qt.qetl.reference.combines.price[named;`mid_sized;`wmean;(`symbol$())!()];
    .qt.qetl.reference.combines.forget[];
    va:10*exp -1f;
    vb:10*exp -3f;
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`mid;((va*100)+vb*102)%va+vb];"(10e^-1 x 100 + 10e^-3 x 102) / (10e^-1 + 10e^-3)"];
    .qunit.assertTrue[(sized`mid)>r`mid;"the displayed size, were it the weight, would have moved the price to the venue that shows most: ",string sized`mid]};

.qt.qetl.reference.combines.test_decay_moves_the_weight_to_the_venue_that_traded_recently:{[t]
    / a traded 100 four minutes ago: 100 e^-4 = 1.83; b traded 10, ten seconds ago: 10 e^-(1/6) = 8.46. b is the larger weight though the smaller volume.
    .qt.qetl.reference.combines.declare .qt.qetl.reference.combines.trades[`a`b;0D00:04:00 0D00:00:10;100 10f];
    named:.qt.qetl.reference.combines.abcd[];
    r:.qt.qetl.reference.combines.price[named;`top;`anti_spoof;.qt.qetl.reference.combines.spoof];
    .qt.qetl.reference.combines.forget[];
    va:100*exp -4f;
    vb:10*exp neg 1f%6f;
    .qunit.assertTrue[vb>va;"the fixture: the recent small trade outweighs the old large one"];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`mid;((va*100)+vb*102)%va+vb];"weighted by decayed volume"];
    .qunit.assertTrue[(r`mid)>101;"nearer b's 102 than a's 100"]};

.qt.qetl.reference.combines.test_the_window_is_trailing_and_closed_at_both_ends:{[t]
    / a: a trade 6 minutes ago (outside), one exactly 5 minutes ago (in, 1 x e^-5), one exactly at the instant (in, 1), one 1 second after (out)
    / b: 1 at the instant. a's weight 1 + e^-5, b's 1.
    tr:.qt.qetl.reference.combines.trades[`a`a`a`a`b;0D00:06:00 0D00:05:00 0D00:00:00 -0D00:00:01 0D00:00:00;1 1 1 100 1f];
    .qt.qetl.reference.combines.declare tr;
    named:.qt.qetl.reference.combines.abcd[];
    r:.qt.qetl.reference.combines.price[named;`top;`anti_spoof;.qt.qetl.reference.combines.spoof];
    .qt.qetl.reference.combines.forget[];
    va:1+exp -5f;
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`mid;((va*100)+102)%va+1];"(1 + e^-5) x 100 + 1 x 102 over 2 + e^-5"]};

.qt.qetl.reference.combines.test_the_price_is_null_below_min_volume_and_never_falls_back_to_displayed_size:{[t]
    .qt.qetl.reference.combines.declare .qt.qetl.reference.combines.trades[`a`b;0D00:01:00 0D00:03:00;10 10f];
    named:.qt.qetl.reference.combines.abcd[];
    / 10 e^-1 + 10 e^-3 = 3.679 + 0.498 = 4.177
    low:.qt.qetl.reference.combines.price[named;`mid_sized;`anti_spoof;.qt.qetl.reference.combines.spoof,enlist[`min_volume]!enlist 4.2];
    enough:.qt.qetl.reference.combines.price[named;`mid_sized;`anti_spoof;.qt.qetl.reference.combines.spoof,enlist[`min_volume]!enlist 4.1];
    .qt.qetl.reference.combines.forget[];
    .qunit.assertTrue[(null low`mid) and (null low`bid) and null low`ask;"decayed volume 4.177 < 4.2: null, though c shows 10000"];
    .qunit.assertTrue[not null enough`mid;"4.177 >= 4.1 prices"];
    / no trades at all
    .qt.qetl.reference.combines.declare 0#.qt.qetl.reference.combines.trades[`a;0D00:01:00;1f];
    none:.qt.qetl.reference.combines.price[named;`mid_sized;`anti_spoof;.qt.qetl.reference.combines.spoof];
    .qt.qetl.reference.combines.forget[];
    .qunit.assertTrue[null none`mid;"a table with no trades prices nothing, even at min_volume 0"]};

.qt.qetl.reference.combines.test_a_cap_limits_one_venues_share_and_gives_the_excess_to_the_rest:{[t]
    / shares 3/5, 1/5, 1/5 capped at 0.5: the first holds 0.5, the others split the other 0.5 by weight: 0.25 each
    .qunit.assertEquals[.qetl.reference.capped[0 0 0;3 1 1f;0.5];0.5 0.25 0.25;"capped at one half"];
    .qunit.assertEquals[.qetl.reference.capped[0 0 0;3 1 1f;1f];0.6 0.2 0.2;"no cap, plain shares"];
    / 6 4 1 1 at 0.4: 0.5 0.333 0.083 0.083 -> 0.4, then 4/(4+1+1) x 0.6 = 0.4 -> 0.4 0.4 0.1 0.1
    .qunit.assertTrue[(1e-12>max abs .qetl.reference.capped[0 0 0 0;6 4 1 1f;0.4]-0.4 0.4 0.1 0.1);"a second venue reaches the cap once the first has been capped"];
    .qunit.assertTrue[all null .qetl.reference.capped[0 0;1 0f;0.5];"one venue that traded cannot be held to a half"]};

/ One book per (sym, venue), the venue's mid being mids[venue], all before the instants priced.
.qt.qetl.reference.combines.grid:{[sy;vns;mids;t0]
    n:(count sy)*count vns;
    m:raze (count sy)#enlist mids vns;
    .qetl.variant.slice ([] sym:raze (count vns)#/:sy; source:raze (count sy)#enlist vns; source_time:n#t0-0D00:40:00;
        bid:m-0.5; ask:m+0.5; clock:n#`venue;
        bid_prices:n#enlist enlist 0n; ask_prices:n#enlist enlist 0n; bid_sizes:n#enlist enlist 1f; ask_sizes:n#enlist enlist 1f)}

/ The anti-spoof mid of one sym at one instant, row by row over the whole trades table: each trade in [at - win, at] counts size x exp(-age / hl).
.qt.qetl.reference.combines.brute:{[tr;mids;vns;win;hl;sy;at]
    in_w:select from tr where sym=sy, source_time>=at-win, source_time<=at;
    v:{[w;hl;at;ve] exec sum size*exp neg (at-source_time)%hl from w where venue=ve}[in_w;hl;at] each vns;
    $[0f<sum v; (sum v*mids vns)%sum v; 0n]}

.qt.qetl.reference.combines.test_it_equals_a_brute_force_over_the_window:{[t]
    system "S 17";
    n:3000;
    sy:`EURUSD`GBPUSD;
    vns:`a`b`c`d;
    t0:.qt.qetl.reference.combines.t0;
    tr:([] sym:n?sy; venue:n?vns; source_time:(t0-0D00:30:00)+n?0D00:40:00; size:1+n?50f; price:n#1f; side:n#`buy; trade_id:til n);
    .qt.qetl.reference.combines.declare tr;
    mids:`a`b`c`d!101 102 103.5 99f;
    books:.qt.qetl.reference.combines.grid[sy;vns;mids;t0];
    k:60;
    at:(t0-0D00:25:00)+k?0D00:30:00;
    sm:k?sy;
    win:0D00:07:00;
    hl:0D00:02:00;
    nm:`t_brute;
    .qetl.reference.register[nm;`venues`stale`offset`transform`combine`params!(`all;0Wn;0D;`top;`anti_spoof;`trades`window`half_life!(`demo_trades;win;hl))];
    got:((.qetl.reference.at[nm;books;0Wn;sm;at;k#`venue])`same)`mid;
    .qetl.reference.variants:(enlist nm) _ .qetl.reference.variants;
    .qt.qetl.reference.combines.forget[];
    want:.qt.qetl.reference.combines.brute[tr;mids;vns;win;hl]'[sm;at];
    .qunit.assertTrue[(any not null want) and any 0f<want;"the fixture priced"];
    .qunit.assertTrue[(null got)~null want;"priced exactly where the brute force prices"];
    .qunit.assertTrue[all 1e-9>abs (got where not null got)-want where not null want;"and to the same price at all 60 instants"]};

/ --- both reach a variant or a rule through the one registry -------------------------------------------

.qt.qetl.reference.combines.test_a_rule_prices_a_parameterised_combine_by_the_road_a_variant_does:{[t]
    / reference_policy builds a rule's definition with .qetl.reference.complete, its parameters laid over the variant's: the combine's included
    .qetl.reference.register[`t_base;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`venue_wmean;`weights`min_weight!(.qt.qetl.reference.combines.weights[];0.7))];
    base:.qetl.reference.def `t_base;
    ruled:`venues`stale`offset`transform`combine`params`match!(base`venues;base`stale;base`offset;base`transform;base`combine;(base`params),enlist[`min_weight]!enlist 0.3;base`match);
    d:.qetl.reference.complete[`rule;ruled];
    one:update ask:0n from .qt.qetl.reference.combines.books[] where source=`binance_spot;
    r:(.qetl.reference.priced[`rule;d;one;0Wn;enlist `EURUSD;enlist .qt.qetl.reference.combines.t0;enlist `venue]`same)`mid;
    .qetl.reference.variants:(enlist `t_base) _ .qetl.reference.variants;
    .qunit.assertTrue[.qt.qetl.reference.combines.near[first r;30.4%0.3];"a rule's min_weight 0.3 overrides the variant's 0.7, on the same road"];
    .qunit.assertThrows[{.qetl.reference.complete[x 0;x 1]};(`rule;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`venue_wmean;enlist[`min_weight]!enlist 2f));"*min_weight must be above 0 and at most 1, not 2";"a rule's bad parameter is refused with the variant's words"]};

.qt.qetl.reference.combines.test_the_trades_table_is_a_declared_parameter_and_a_missing_one_is_named:{[t]
    named:.qt.qetl.reference.combines.abcd[];
    .qunit.assertThrows[{.qt.qetl.reference.combines.price[x 0;x 1;x 2;x 3]};(named;`top;`anti_spoof;`trades`window`half_life!(`absent_trades;0D00:05;0D00:01));"*reads the trades table absent_trades, but no partition of it is registered*";"a trades table that is not loaded"];
    .qunit.assertEquals[(.qetl.reference.combine_defaults `anti_spoof)`trades;`crypto_public_trades;"the default is the public trades table"]};

.qt.qetl.reference.combines.test_a_cap_in_the_variant_limits_the_heavy_venue_and_the_rest_share_the_excess:{[t]
    / volumes a 10 e^-1 = 3.68, b 10 e^-1 = 3.68, c 0.5 e^-1 = 0.18: a, b hold 0.4796 each uncapped; capped at 0.45, c takes the excess (0.1)
    / mids 100, 102, 110: 0.45 x 100 + 0.45 x 102 + 0.1 x 110 = 45 + 45.9 + 11 = 101.9
    .qt.qetl.reference.combines.declare .qt.qetl.reference.combines.trades[`a`b`c;3#0D00:01:00;10 10 0.5f];
    r:.qt.qetl.reference.combines.price[.qt.qetl.reference.combines.abcd[];`top;`anti_spoof;.qt.qetl.reference.combines.spoof,enlist[`cap]!enlist 0.45];
    free:.qt.qetl.reference.combines.price[.qt.qetl.reference.combines.abcd[];`top;`anti_spoof;.qt.qetl.reference.combines.spoof];
    .qt.qetl.reference.combines.forget[];
    .qunit.assertTrue[.qt.qetl.reference.combines.near[r`mid;101.9];"0.45 x 100 + 0.45 x 102 + 0.1 x 110"];
    .qunit.assertTrue[(r`mid)>free`mid;"uncapped, the heavy venues weigh more and the price is lower"]};

/ Trades on both sides of midnight: a window of 20 minutes at 00:10 reaches back to 23:50 the day before.
.qt.qetl.reference.combines.midnight:{[]
    t1:2026.09.18D00:10:00;
    mk:{[venue;at;size] ([] sym:enlist `EURUSD; venue:enlist venue; source_time:enlist at; size:enlist size; price:enlist 1f)};
    yesterday:.qetl.mapped.arrange[`demo_trades;mk[`a;2026.09.17D23:55:00;10f],mk[`b;2026.09.17D23:50:00;10f]];
    today:.qetl.mapped.arrange[`demo_trades;mk[`a;2026.09.18D00:05:00;10f],mk[`b;2026.09.18D00:08:00;10f]];
    `t1`prev`today!(t1;yesterday;today)}

.qt.qetl.reference.combines.midnight_price:{[m;params]
    nm:`t_midnight;
    .qetl.reference.register[nm;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`anti_spoof;params)];
    b:.qetl.variant.slice ([] sym:4#`EURUSD; source:`a`b`c`d; source_time:4#(m`t1)-0D00:00:01; bid:99.5 101.5 109.5 89.5; ask:100.5 102.5 110.5 90.5; clock:4#`venue;
        bid_prices:4#enlist enlist 0n; ask_prices:4#enlist enlist 0n; bid_sizes:4#enlist enlist 1f; ask_sizes:4#enlist enlist 1f);
    r:(.qetl.reference.at[nm;b;0Wn;enlist `EURUSD;enlist m`t1;enlist `venue]`same)`mid;
    .qetl.reference.variants:(enlist nm) _ .qetl.reference.variants;
    first r}

.qt.qetl.reference.combines.test_a_window_across_midnight_reads_both_days_and_is_null_when_only_one_is_held:{[t]
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    m:.qt.qetl.reference.combines.midnight[];
    p:`trades`window`half_life!(`demo_trades;0D00:20:00;0D00:10:00);
    .qetl.reference.add_trades[`demo_trades;2026.09.17;m`prev];
    .qetl.reference.add_trades[`demo_trades;2026.09.18;m`today];
    .qetl.reference.add_trades[`demo_trades;2026.09.19;0#m`today];
    both:.qt.qetl.reference.combines.midnight_price[m;p];
    / by hand, ages at 00:10: a 15 min and 5 min, b 20 min and 2 min; mids a 100, b 102; decay 10 min
    va:10*(exp -1.5)+exp -0.5;
    vb:10*(exp -2f)+exp -0.2;
    .qunit.assertTrue[.qt.qetl.reference.combines.near[both;((va*100)+vb*102)%va+vb];"both days: every trade in [23:50, 00:10] counts, the one at exactly 23:50 included"];
    .qt.qetl.reference.combines.forget[];
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    .qetl.reference.add_trades[`demo_trades;2026.09.18;m`today];
    .qetl.reference.add_trades[`demo_trades;2026.09.19;0#m`today];
    one:.qt.qetl.reference.combines.midnight_price[m;p];
    why:.qetl.reference.unpriced;
    .qt.qetl.reference.combines.forget[];
    .qunit.assertTrue[null one;"only today held: the window starts at 23:50 yesterday, so it is not priced - not priced from the part that is held"];
    .qunit.assertTrue[(1<=count why) and (why[0;`reason]) like "*a date the window needs is not registered for demo_trades*";"and the run says why"]}

/ A partition is the plant's receipt date, a window is cut on the venue's clock: a trade at 23:59:58 received after midnight is stored
/ in the next date's partition and still counts in a window that ends before midnight (#3197).
.qt.qetl.reference.combines.test_a_trade_received_after_midnight_counts_in_its_venue_times_window:{[t]
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    mk:{[at] ([] sym:enlist `EURUSD; venue:enlist `a; source_time:enlist at; size:enlist 10f; price:enlist 1f)};
    .qetl.reference.add_trades[`demo_trades;2026.09.17;.qetl.mapped.arrange[`demo_trades;mk 2026.09.17D23:58:00]];
    .qetl.reference.add_trades[`demo_trades;2026.09.18;.qetl.mapped.arrange[`demo_trades;mk[2026.09.17D23:59:58],mk 2026.09.18D00:00:30]];
    .qetl.reference.add_trades[`demo_trades;2026.09.19;.qetl.mapped.arrange[`demo_trades;0#mk 2026.09.18D00:00:30]];
    v:.qetl.reference.traded_volume[`eg;`demo_trades;0D00:05;0Wn;2#`EURUSD;2#`a;2026.09.17D23:59:59 2026.09.18D00:01:00];
    .qt.qetl.reference.combines.forget[];
    .qunit.assertTrue[all 1e-6>abs v-20 30f;"before midnight both trades of the 17th by the venue's clock count, the one stored on the 18th included; after it all three"]};

/ #3342 TIME3-3: a window ending just before midnight, with the next date's partition NOT registered, read the venue's late receipts as nothing
/ traded - a quiet venue. It is not priced until the date its late receipts are stored under is registered.
.qt.qetl.reference.combines.test_a_window_before_midnight_is_null_until_the_next_dates_partition_is_registered:{[t]
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    mk:{[at] ([] sym:enlist `EURUSD; venue:enlist `a; source_time:enlist at; size:enlist 10f; price:enlist 1f)};
    .qetl.reference.add_trades[`demo_trades;2026.09.17;.qetl.mapped.arrange[`demo_trades;0#mk 2026.09.17D23:59:00]];
    v:{.qetl.reference.traded_volume[`eg;`demo_trades;0D00:01;0Wn;enlist `EURUSD;enlist `a;enlist 2026.09.17D23:59:59]};
    alone:v[];
    .qetl.reference.add_trades[`demo_trades;2026.09.18;.qetl.mapped.arrange[`demo_trades;mk 2026.09.17D23:59:58]];
    both:v[];
    .qt.qetl.reference.combines.forget[];
    .qunit.assertTrue[all null alone;"only the window's own date registered: null, not the 0 of a venue that traded nothing"];
    .qunit.assertTrue[all 1e-6>abs both-10f;"with the next date's partition registered, the trade received after midnight counts"]};

.qt.qetl.reference.combines.test_trades_on_another_clock_than_the_instant_are_refused_by_name:{[t]
    / sorted on the plant's receipt time, not the venue's source_time the books are priced on
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`time; att:`p``);
    .qunit.assertThrows[{.qetl.reference.register[`t_clock;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`anti_spoof;enlist[`trades]!enlist `demo_trades)]};::;"*prices on the clock source_time and reads the trades on the same clock, but demo_trades is sorted by sym, venue, time - declare it sorted (sym, venue, source_time)*";"a declared sort on another clock is refused at registration"];
    .qetl.reference.variants:(enlist `t_clock) _ .qetl.reference.variants;
    delete from `.qetl.plant.sort_rules where table=`demo_trades;
    / and one declared on the right clock registers and prices
    .qt.qetl.reference.combines.declare .qt.qetl.reference.combines.trades[enlist `a;enlist 0D00:01:00;enlist 10f];
    .qetl.reference.register[`t_clock_ok;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`anti_spoof;enlist[`trades]!enlist `demo_trades)];
    .qetl.reference.variants:(enlist `t_clock_ok) _ .qetl.reference.variants;
    .qt.qetl.reference.combines.forget[]}

.qt.qetl.reference.combines.test_the_plants_public_trades_are_declared_on_the_clock_anti_spoof_reads:{[t]
    / the real table, not the stand-in: its declared sort (sym, venue, source_time) passes the registration check
    .qunit.assertEquals[exec column from .qetl.plant.sort_rules where table=`crypto_public_trades;`sym`venue`source_time;"declared sorted on the venue clock"];
    .qetl.reference.register[`t_public;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`anti_spoof;enlist[`trades]!enlist `crypto_public_trades)];
    .qetl.reference.variants:(enlist `t_public) _ .qetl.reference.variants}

.qt.qetl.reference.combines.test_across_midnight_it_equals_a_brute_force_when_both_days_are_held:{[t]
    system "S 23";
    n:2000;
    mid0:2026.09.18D00:00:00;
    vns:`a`b`c`d;
    mids:vns!101 102 103.5 99f;
    tr:([] sym:n#`EURUSD; venue:n?vns; source_time:(mid0-0D00:30:00)+n?0D01:00:00; size:1+n?50f; price:n#1f);
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    day:{[tr;d] .qetl.mapped.arrange[`demo_trades;select from tr where d=`date$source_time]}[tr];
    .qetl.reference.add_trades[`demo_trades;2026.09.17;day 2026.09.17];
    .qetl.reference.add_trades[`demo_trades;2026.09.18;day 2026.09.18];
    .qetl.reference.add_trades[`demo_trades;2026.09.19;day 2026.09.19];
    books:.qt.qetl.reference.combines.grid[enlist `EURUSD;vns;mids;mid0];
    k:40;
    at:(mid0-0D00:05:00)+asc k?0D00:20:00;
    win:0D00:15:00;
    hl:0D00:05:00;
    nm:`t_brute_mid;
    .qetl.reference.register[nm;`venues`stale`offset`transform`combine`params!(`all;0Wn;0D;`top;`anti_spoof;`trades`window`half_life!(`demo_trades;win;hl))];
    got:((.qetl.reference.at[nm;books;0Wn;k#`EURUSD;at;k#`venue])`same)`mid;
    .qetl.reference.variants:(enlist nm) _ .qetl.reference.variants;
    .qt.qetl.reference.combines.forget[];
    want:.qt.qetl.reference.combines.brute[tr;mids;vns;win;hl;`EURUSD]'[at];
    .qunit.assertTrue[(any at<mid0) and any at>=mid0;"the instants fall on both sides of midnight"];
    .qunit.assertTrue[(null got)~null want;"priced where the brute force prices"];
    .qunit.assertTrue[all 1e-9>abs (got where not null got)-want where not null want;"and to the same price, the windows crossing midnight included"]}

/ #3261: add_combine, add_ladder_combine and add_transform replaced a registered definition without a word, so variant
/ #1 (best over top) changed what it computes under the same content id. The same definition again is accepted.
.qt.qetl.reference.combines.test_a_registered_combine_or_transform_is_not_replaced:{[t]
    f:{[tid;px;n;params] ([] bid:n#0n; ask:n#0n; mid:n#0n)};
    .qunit.assertThrows[.qetl.reference.add_combine[`best;`symbol$();(`symbol$())!();{[who;params] ::};];f;
        "reference: combine best is already registered*";"a built-in plain combine"];
    .qunit.assertThrows[.qetl.reference.add_ladder_combine[`best;{[nm;d] ::};];f;
        "reference: combine best is already registered*";"nor as a ladder combine"];
    .qunit.assertThrows[.qetl.reference.add_transform[`top;`bid`ask;(`symbol$())!();];{[rows;params] ([] bid:rows`ask; ask:rows`bid)};
        "reference: transform top is already registered with another definition*";"a built-in transform"];
    top:first .qetl.reference.transforms`top;
    .qunit.assertEquals[.qetl.reference.add_transform[`top;top`needs;top`defaults;top`fn];`top;"the same definition again is accepted"]};

/ #3261: a variant's venue list is a set: its order changed the content id, and a null venue was accepted.
.qt.qetl.reference.combines.test_a_variants_venues_are_canonical_and_never_null:{[t]
    d:{`venues`stale`offset`transform`combine!(x;`spec;0D;`top;`best)};
    .qetl.reference.register[`qt_v_ab;d `binance`okx];
    .qetl.reference.register[`qt_v_ba;d `okx`binance`okx];
    same:(.qetl.reference.def`qt_v_ab)~.qetl.reference.def`qt_v_ba;
    `.qetl.reference.variants set `qt_v_ab`qt_v_ba _ .qetl.reference.variants;
    .qunit.assertTrue[same;"the order and a repeat change nothing"];
    .qunit.assertThrows[.qetl.reference.register[`qt_v_null;];d `binance`;"reference: qt_v_null's venues must not hold a null symbol";"a null venue is refused"]};

/ #3337: the vwap and topn_w ladder helpers summed a null price as 0 while counting its size, halving the price, and
/ a ragged ladder threw a bare 'length. They skip what .qf.mkt.level_ok says is no level, as sweep_price does.
.qt.qetl.reference.combines.test_the_ladder_helpers_skip_levels_that_are_no_price:{[t]
    .qunit.assertEquals[.qetl.reference.level_price[2;100 0n;100 100f];100f;"the null-priced level is skipped, not priced at 0"];
    .qt.support.assertApprox[.qetl.reference.fill_price[150f;100 0n 102f;100 100 100f];(.qf.mkt.sweep_price[100 0n 102f;100 100 100f;150f])`avg_price;1e-9;
        "fill_price agrees with sweep_price: 100 at 100 and 50 at 102 is 100.667"];
    .qunit.assertThrows[{.[.qetl.reference.fill_price[150f];x]};(100 101 102f;100 100f);"reference: fill_price - the ladder's prices and sizes must be the same length";"a ragged ladder is refused by name"];
    .qunit.assertThrows[{.[.qetl.reference.level_price[3];x]};(100 101 102f;100 100f);"reference: level_price - the ladder's prices and sizes must be the same length";"in level_price too"]};
