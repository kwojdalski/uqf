/ test_reference_persistent.q - anti_spoof_persistent: the anti-spoof mid weighted by how long a level has rested (src/etl/core/reference_persistent.q, #3041).
/ .
/ Every expected number is worked by hand in the assertion's message, and the whole combine is held to a brute force of plain loops over the
/ snapshots. The books are a stand-in table, `demo_books`, declared sorted (sym, source, source_time), and the trades `demo_trades`, so the tests
/ are self-contained. anti_spoof (v1) is held bit for bit to the prices it gave before this combine existed.

.qt.qetl.reference.persistent.t0:2026.09.17D10:10:00

/ A table of snapshots from (venue; ago; bid prices; bid sizes; ask prices; ask sizes) rows, `ago` before t0.
.qt.qetl.reference.persistent.snaps:{[specs]
    n:count specs;
    ([] sym:n#`EURUSD; source:specs[;0]; source_time:.qt.qetl.reference.persistent.t0-specs[;1]; bid_prices:specs[;2]; bid_sizes:specs[;3]; ask_prices:specs[;4]; ask_sizes:specs[;5])}

/ Declare the stand-ins' sorts and register the snapshots (and the trades) as today's partitions.
.qt.qetl.reference.persistent.load:{[snaps;trades]
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_books; column:`sym`source`source_time; att:`p``);
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    .qetl.reference.add_books[`demo_books;2026.09.17;.qetl.mapped.arrange[`demo_books;snaps]];
    .qetl.reference.add_trades[`demo_trades;2026.09.17;.qetl.mapped.arrange[`demo_trades;trades]];
    / the next date's partitions, empty: a window needs the date its late receipts are stored under registered too (#3342)
    .qetl.reference.add_books[`demo_books;2026.09.18;.qetl.mapped.arrange[`demo_books;0#snaps]];
    .qetl.reference.add_trades[`demo_trades;2026.09.18;.qetl.mapped.arrange[`demo_trades;0#trades]]}

.qt.qetl.reference.persistent.forget:{[]
    delete from `.qetl.plant.sort_rules where table in `demo_books`demo_trades;
    .qetl.reference.drop_books `demo_books;
    .qetl.reference.drop_trades `demo_trades}

/ A trade of 5 on each venue given, ten seconds before t0: every venue weighs the same, so a venue's weight is not what a test is about.
.qt.qetl.reference.persistent.trades:{[venues]
    n:count venues;
    ([] sym:n#`EURUSD; venue:venues; source_time:n#.qt.qetl.reference.persistent.t0-0D00:00:10; size:n#5f; price:n#1f)}

/ The books the variant is matched to at `at`: one flat top per venue, a second before it.
.qt.qetl.reference.persistent.matched:{[venues;at]
    n:count venues;
    .qetl.variant.slice ([] sym:n#`EURUSD; source:venues; source_time:n#at-0D00:00:01; bid:n#99f; ask:n#101f; clock:n#`venue;
        bid_prices:n#enlist enlist 0n; ask_prices:n#enlist enlist 0n; bid_sizes:n#enlist enlist 1f; ask_sizes:n#enlist enlist 1f)}

/ The parameters a test names beside the stand-in tables.
.qt.qetl.reference.persistent.base:`trades`books`tau`persist_window`level_quantile`level_cap!(`demo_trades;`demo_books;0D00:00:30;0D00:05:00;1f;0n)

/ Price one sym at an instant under the combine, from the registered tables: bid, ask, mid.
.qt.qetl.reference.persistent.price:{[venues;params;at]
    nm:`t_persist;
    .qetl.reference.register[nm;`venues`stale`offset`transform`combine`params!(`all;0Wn;0D;`top;`anti_spoof_persistent;.qt.qetl.reference.persistent.base,params)];
    / a refusal while pricing must not leave the variant registered for the next suite
    r:@[{.qetl.reference.at[`t_persist;x 0;0Wn;enlist `EURUSD;enlist x 1;enlist `venue]};(.qt.qetl.reference.persistent.matched[venues;at];at);{.qetl.reference.variants:(enlist `t_persist) _ .qetl.reference.variants; 'x}];
    .qetl.reference.variants:(enlist nm) _ .qetl.reference.variants;
    `bid`ask`mid!first each (r`same)`bid`ask`mid}

.qt.qetl.reference.persistent.near:{[got;want] .qt.support.approx[1e-9;got;want]}

/ --- persistence ----------------------------------------------------------------------------------------

.qt.qetl.reference.persistent.test_a_level_that_appears_and_vanishes_within_tau_gets_no_weight:{[t]
    / a rests the whole window: 100 bid 10, 101 ask 10. At 20s ago a 1000-lot bid at 120 appears, and at 10s ago it is gone.
    / a trades 30s ago as well as 10s ago: priced 15s before t0, a venue with no trade yet has no weight, and the
    / instant priced nothing - which the null-tolerant check this test once made passed (#3193).
    tr:.qt.qetl.reference.persistent.trades enlist `a;
    tr:(update source_time:.qt.qetl.reference.persistent.t0-0D00:00:30 from tr),tr;
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps (
        (`a;0D00:04:00;enlist 100f;enlist 10f;enlist 101f;enlist 10f);
        (`a;0D00:00:20;100 120f;10 1000f;enlist 101f;enlist 10f);
        (`a;0D00:00:10;enlist 100f;enlist 10f;enlist 101f;enlist 10f));tr];
    gone:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[gone`bid;100f];"the 120 bid is not in the book in force at t0: no weight, the bid is the resting 100"];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[gone`mid;100.5];"and the mid is (100 + 101) / 2"];
    / 5s into its life (tau 30s) the same level is in the latest snapshot: it counts 5/30 of its 1000 = 166.67
    mid:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0-0D00:00:15];
    e:1000f%6f;
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[mid`bid;((100*10)+120*e)%10+e];"aged 5s of 30s: 1000 x 1/6 of weight beside the resting 10, bid (1000 + 120 x 166.67) / 176.67"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.test_a_resting_level_has_full_weight_from_tau_and_a_proportion_before:{[t]
    / bid 100 has rested since 4 minutes ago; bid 99 appeared exactly tau (30s) ago, bid 98 15s ago: weights 1, 1, 0.5 of sizes 10 each
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps (
        (`a;0D00:04:00;enlist 100f;enlist 10f;enlist 101f;enlist 10f);
        (`a;0D00:00:30;100 99f;10 10f;enlist 101f;enlist 10f);
        (`a;0D00:00:15;100 99 98f;10 10 10f;enlist 101f;enlist 10f));.qt.qetl.reference.persistent.trades enlist `a];
    r:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`bid;((100*10)+(99*10)+98*5)%25];"weights 10, 10 and 10 x 15/30 = 5: (1000 + 990 + 490) / 25"];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`ask;101f];"the ask level rested the whole window"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.test_a_level_that_left_and_came_back_starts_again:{[t]
    / 99 was there 4 minutes ago, absent 2 minutes ago, back 10s ago: its run is 10s, not 4 minutes
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps (
        (`a;0D00:04:00;100 99f;10 10f;enlist 101f;enlist 10f);
        (`a;0D00:02:00;enlist 100f;enlist 10f;enlist 101f;enlist 10f);
        (`a;0D00:00:10;100 99f;10 10f;enlist 101f;enlist 10f));.qt.qetl.reference.persistent.trades enlist `a];
    r:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`bid;((100*10)+99*10%3)%10+10%3];"99 counts 10s / 30s = 1/3: (1000 + 99 x 3.33) / 13.33"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.test_the_window_starts_the_age_of_a_level_already_resting_there:{[t]
    / the only snapshot is an hour old: in force at the window's start, so it counts from there - 5 minutes, full weight - and a window of
    / 10s (shorter than tau 30s) would be refused, so a window of tau is the shortest a level can fully count in
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps enlist (`a;0D01:00:00;100 99f;10 30f;enlist 101f;enlist 10f);.qt.qetl.reference.persistent.trades enlist `a];
    r:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`bid;((100*10)+99*30)%40];"an hour-old book is in force for the whole window: full weight, (1000 + 2970) / 40"];
    .qt.qetl.reference.persistent.forget[]}

/ --- the cap --------------------------------------------------------------------------------------------

.qt.qetl.reference.persistent.test_an_absolute_cap_bounds_one_level_however_large_it_was_shown:{[t]
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps enlist (`a;0D00:04:00;100 99f;10 100000f;enlist 101f;enlist 10f);.qt.qetl.reference.persistent.trades enlist `a];
    r:.qt.qetl.reference.persistent.price[enlist `a;enlist[`level_cap]!enlist 20f;.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`bid;((100*10)+99*20)%30];"100000 shown at 99 counts 20: (1000 + 1980) / 30"];
    u:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[(u`bid)<99.001;"with no cap (quantile 1) the huge level is the price: it is why a cap exists"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.test_a_quantile_cap_is_the_nearest_rank_of_the_venues_own_weights:{[t]
    / bids 1 2 3 4 10 and asks 2 and 6, all fully rested: the pool is 1 2 2 3 4 6 10, n = 7. q 0.5: ceiling(3.5) = 4th = 3, so cap 3
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps enlist (`a;0D00:04:00;100 99 98 97 96f;1 2 3 4 10f;101 102f;2 6f);.qt.qetl.reference.persistent.trades enlist `a];
    r:.qt.qetl.reference.persistent.price[enlist `a;enlist[`level_quantile]!enlist 0.5;.qt.qetl.reference.persistent.t0];
    / bid weights 1 2 3 3 3 = 12; ask weights 2 3 = 5
    bid:((100*1)+(99*2)+(98*3)+(97*3)+96*3)%12;
    ask:((101*2)+102*3)%5;
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`bid;bid];"bid weights 1 2 3 3 3: capped at the 4th smallest of 7, 3"];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`ask;ask];"ask weights 2 3: the 6 is capped to 3 too"];
    .qt.qetl.reference.persistent.forget[]}

/ --- nulls, never a fallback ----------------------------------------------------------------------------

.qt.qetl.reference.persistent.test_nothing_that_has_rested_is_null_not_the_displayed_top:{[t]
    / a book that only just arrived: every level has age 0
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps enlist (`a;0D00:00:00;enlist 100f;enlist 10f;enlist 101f;enlist 10f);.qt.qetl.reference.persistent.trades enlist `a];
    r:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[all null r`bid`ask`mid;"age 0 is no persistent liquidity: null, though the book quotes 100 / 101"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.test_a_venue_with_nothing_rested_on_one_side_has_no_mid_and_is_left_out_of_the_mid:{[t]
    / a's asks only just appeared (bid rested): a has a bid, no ask, no mid; b is whole. The mid is b's alone; the bid blends both.
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps (
        (`a;0D00:04:00;enlist 100f;enlist 10f;`float$();`float$());
        (`a;0D00:00:00;enlist 100f;enlist 10f;enlist 105f;enlist 10f);
        (`b;0D00:04:00;enlist 102f;enlist 10f;enlist 103f;enlist 10f));.qt.qetl.reference.persistent.trades `a`b];
    r:.qt.qetl.reference.persistent.price[`a`b;()!();.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`mid;102.5];"only b has a mid: (102 + 103) / 2"];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`bid;101f];"both venues' bids, equal weights: (100 + 102) / 2"];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`ask;103f];"the ask is b's alone"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.test_a_venue_without_snapshots_in_the_window_and_one_below_min_volume_are_null:{[t]
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps enlist (`a;0D00:04:00;enlist 100f;enlist 10f;enlist 101f;enlist 10f);.qt.qetl.reference.persistent.trades enlist `a];
    after:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0-0D00:10:00];
    .qunit.assertTrue[all null after`bid`ask`mid;"the instant is before the venue's first snapshot: nothing to read, null"];
    / a traded 5 ten seconds ago: decayed volume 5 x exp(-1/6) = 4.2326; a floor of 4.3 is not met, 4.2 is
    low:.qt.qetl.reference.persistent.price[enlist `a;enlist[`min_volume]!enlist 4.3;.qt.qetl.reference.persistent.t0];
    ok:.qt.qetl.reference.persistent.price[enlist `a;enlist[`min_volume]!enlist 4.2;.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[null low`mid;"below min_volume the price is null"];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[ok`mid;100.5];"at 4.2 it prices"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.test_a_venue_that_shows_persistent_size_and_traded_nothing_gets_no_weight:{[t]
    / b rests a 5000 lot at 90 and has no trade: the volume weights are anti_spoof's, so b weighs nothing
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps (
        (`a;0D00:04:00;enlist 100f;enlist 10f;enlist 102f;enlist 10f);
        (`b;0D00:04:00;enlist 90f;enlist 5000f;enlist 92f;enlist 5000f));.qt.qetl.reference.persistent.trades enlist `a];
    r:.qt.qetl.reference.persistent.price[`a`b;()!();.qt.qetl.reference.persistent.t0];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`mid;101f];"the price is a's: persistence does not give b the weight it never traded"];
    .qt.qetl.reference.persistent.forget[]}

/ --- weights are anti_spoof's, and anti_spoof is unchanged ----------------------------------------------

.qt.qetl.reference.persistent.test_the_venues_are_weighted_by_traded_volume_as_anti_spoof_does:{[t]
    sn:.qt.qetl.reference.persistent.snaps (
        (`a;0D00:04:00;enlist 100f;enlist 10f;enlist 102f;enlist 10f);
        (`b;0D00:04:00;enlist 110f;enlist 7f;enlist 112f;enlist 7f));
    tr:([] sym:2#`EURUSD; venue:`a`b; source_time:.qt.qetl.reference.persistent.t0-0D00:00:10 0D00:03:00; size:10 30f; price:2#1f);
    .qt.qetl.reference.persistent.load[sn;tr];
    got:.qt.qetl.reference.persistent.price[`a`b;()!();.qt.qetl.reference.persistent.t0];
    / decayed volumes: a 10 x exp(-1/6), b 30 x exp(-3); mids 101 and 111
    va:10*exp neg 1f%6;
    vb:30*exp -3f;
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[got`mid;((va*101)+vb*111)%va+vb];"the venue mids blended by the decayed traded volume"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.expected_v1:{[]
    `mid`bid`ask!(
        "F"$" " vs "101.45984350299362 101.52337655234351 101.41314238947245 101.36714935866098 101.36142333700144 101.28722396487058 101.44786609727531 101.32819281812597 101.27748128604478 101.51103485704384 101.41322927967846 101.37380645199023 101.36142333700144 101.31050063652161 101.44786609727531 101.30370205227013 101.2566387519271 101.51199085921802 101.45707965996623 101.37380645199023";
        "F"$" " vs "100.95984350299361 101.02337655234351 100.91314238947245 100.86714935866098 100.86142333700145 100.78722396487059 100.94786609727529 100.82819281812597 100.77748128604478 101.01103485704385 100.91322927967848 100.87380645199023 100.86142333700144 100.81050063652161 100.94786609727531 100.80370205227014 100.75663875192708 101.01199085921802 100.95707965996624 100.87380645199025";
        "F"$" " vs "101.95984350299362 102.02337655234351 101.91314238947245 101.867149358661 101.86142333700145 101.78722396487061 101.94786609727529 101.828192818126 101.77748128604476 102.01103485704385 101.91322927967846 101.87380645199025 101.86142333700144 101.8105006365216 101.94786609727532 101.80370205227013 101.7566387519271 102.01199085921802 101.95707965996624 101.87380645199022")}

.qt.qetl.reference.persistent.test_anti_spoof_v1_prices_bit_for_bit_what_it_did_before_this_combine_existed:{[t]
    / the prices below were taken from the code as it stood before #3041, to 17 digits, over arithmetic data (no random numbers)
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    t0:.qt.qetl.reference.persistent.t0;
    vns:`a`b`c`d;
    n:240;
    tr:([] sym:n#`EURUSD; venue:vns (til n) mod 4; source_time:(t0-0D00:30:00)+(`long$til n)*7000000000j; size:`float$1+(til n) mod 17; price:n#1f);
    .qetl.reference.add_trades[`demo_trades;2026.09.17;.qetl.mapped.arrange[`demo_trades;tr]];
    .qetl.reference.add_trades[`demo_trades;2026.09.18;.qetl.mapped.arrange[`demo_trades;0#tr]];
    mids:`a`b`c`d!101 102 103.5 99f;
    books:.qetl.variant.slice ([] sym:4#`EURUSD; source:vns; source_time:4#t0-0D00:40:00; bid:(mids vns)-0.5; ask:(mids vns)+0.5; clock:4#`venue;
        bid_prices:4#enlist enlist 0n; ask_prices:4#enlist enlist 0n; bid_sizes:4#enlist enlist 1f; ask_sizes:4#enlist enlist 1f);
    at:(t0-0D00:25:00)+(`long$til 20)*60000000000j;
    .qetl.reference.register[`t_v1;`venues`stale`offset`transform`combine`params!(`all;0Wn;0D;`top;`anti_spoof;`trades`window`half_life`cap!(`demo_trades;0D00:07;0D00:02;0.6))];
    r:.qetl.reference.at[`t_v1;books;0Wn;20#`EURUSD;at;20#`venue];
    .qetl.reference.variants:(enlist `t_v1) _ .qetl.reference.variants;
    delete from `.qetl.plant.sort_rules where table=`demo_trades;
    .qetl.reference.drop_trades `demo_trades;
    e:.qt.qetl.reference.persistent.expected_v1[];
    .qunit.assertTrue[((r`same)`mid)~e`mid;"the mids are the very floats the old code gave"];
    .qunit.assertTrue[((r`any)`bid)~e`bid;"and the bids"];
    .qunit.assertTrue[((r`same)`ask)~e`ask;"and the asks"];
    .qunit.assertEquals[(.qetl.reference.combine_defaults `anti_spoof);`trades`window`half_life`min_volume`cap!(`crypto_public_trades;0D00:05:00;0D00:01:00;0f;1f);"v1's parameters are what they were"]}

/ --- brute force ----------------------------------------------------------------------------------------

/ The price of one sym at one instant by plain loops over the snapshots and the trades, written from the definition.
/ rows: the (venue; time; bid prices; bid sizes; ask prices; ask sizes) tuples of the sym, any order.
.qt.qetl.reference.persistent.brute_side:{[tau;qtl;at;t0;rows]
    / rows ascending; the latest is the last. Returns (prices; eff) of its levels, before the cap.
    m:count rows;
    last_p:rows[m-1;0];
    last_s:rows[m-1;1];
    eff:();
    pr:();
    i:0;
    while[i<count last_p;
        p:last_p i; s:last_s i;
        if[(not null p) and (not null s) and s>0f;
            j:m-1;
            / walk back while the previous snapshot holds the price
            while[(j>0) and any (rows[j-1;0]=p) and (rows[j-1;1]>0f);
                j-:1];
            st:rows[j;2];
            w:1f&(("f"$at-st))%"f"$tau;
            pr,:p;
            eff,:s*w];
        i+:1];
    (pr;eff)}

.qt.qetl.reference.persistent.brute_venue:{[par;snaps;sy;ve;at]
    t0:at-par`persist_window;
    mine:`t xasc select t:source_time, bp:bid_prices, bs:bid_sizes, ap:ask_prices, as_:ask_sizes from snaps where sym=sy, source=ve, source_time<=at;
    if[0=count mine; :0n 0n];
    / the latest at or before t0 stays, those before it go
    inside:select from mine where t>t0;
    before:select from mine where t<=t0;
    keep:$[count before; (-1#before),inside; inside];
    nk:count keep;
    brows:{[k;i] (k[`bp] i;k[`bs] i;k[`t] i)}[keep] each til nk;
    arows:{[k;i] (k[`ap] i;k[`as_] i;k[`t] i)}[keep] each til nk;
    b:.qt.qetl.reference.persistent.brute_side[par`tau;par`level_quantile;at;t0;brows];
    a:.qt.qetl.reference.persistent.brute_side[par`tau;par`level_quantile;at;t0;arows];
    pool:asc (b 1),a 1;
    pool:pool where pool>0f;
    cap:$[not null par`level_cap; par`level_cap; count pool; pool -1+ceiling (par`level_quantile)*count pool; 0w];
    side:{[cap;pr;eff] w:eff;k:0; num:0f; den:0f; while[k<count pr; c:cap&w k; num+:c*pr k; den+:c; k+:1]; $[den>0f; num%den; 0n]};
    (side[cap;b 0;b 1];side[cap;a 0;a 1])}

.qt.qetl.reference.persistent.brute:{[par;snaps;trs;vns;sy;at]
    px:.qt.qetl.reference.persistent.brute_venue[par;snaps;sy;;at] each vns;
    vol:{[trs;sy;win;hl;at;ve]
        s:0f; i:0;
        while[i<count trs;
            r:trs i;
            if[(r[`sym]=sy) and (r[`venue]=ve) and (r[`source_time]>=at-win) and r[`source_time]<=at;
                s+:(r`size)*exp neg ("f"$at-r`source_time)%"f"$hl];
            i+:1];
        s}[trs;sy;par`window;par`half_life;at] each vns;
    one:{[v;x] ok:not null x; $[0f<sum v where ok; (sum (v*x) where ok)%sum v where ok; 0n]};
    bid:one[vol;px[;0]];
    ask:one[vol;px[;1]];
    mid:one[vol;?[(null px[;0])|null px[;1];0n;0.5*(px[;0])+px[;1]]];
    `bid`ask`mid!(bid;ask;mid)}

/ Random snapshots and trades of two syms on three venues: ladders drawn from a small set of price points so that levels persist, vanish and
/ return, some sizes zero.
.qt.qetl.reference.persistent.fixture:{[]
    system "S 41";
    vns:`a`b`c;
    sy:`EURUSD`GBPUSD;
    ns:900;
    pool:100+til 8;
    mk:{[pool;i] k:2+i mod 4; `bp`bs!(`float$(neg k)?pool;`float$(k?0 1 2 5 20))};
    bidl:mk[pool] each til ns;
    askl:mk[pool+10] each til ns;
    snaps:([] sym:ns?sy; source:ns?vns; source_time:(.qt.qetl.reference.persistent.t0-0D00:40:00)+ns?0D00:40:00; bid_prices:bidl`bp; bid_sizes:bidl`bs; ask_prices:askl`bp; ask_sizes:askl`bs);
    nt:1200;
    trs:([] sym:nt?sy; venue:nt?vns; source_time:(.qt.qetl.reference.persistent.t0-0D00:40:00)+nt?0D00:40:00; size:1+nt?50f; price:nt#1f);
    `snaps`trs!(snaps;trs)}

/ Price many (sym, instant) at once under the combine, from the registered tables, over every venue of the given list.
.qt.qetl.reference.persistent.price_many:{[par;vns;sy;sm;at]
    k:count at;
    nm:`t_brute_p;
    .qetl.reference.register[nm;`venues`stale`offset`transform`combine`params!(`all;0Wn;0D;`top;`anti_spoof_persistent;par)];
    n:(count vns)*count sy;
    books:.qetl.variant.slice ([] sym:raze (count vns)#/:sy; source:raze (count sy)#enlist vns; source_time:n#.qt.qetl.reference.persistent.t0-1D;
        bid:n#99f; ask:n#101f; clock:n#`venue; bid_prices:n#enlist enlist 0n; ask_prices:n#enlist enlist 0n; bid_sizes:n#enlist enlist 1f; ask_sizes:n#enlist enlist 1f);
    got:(.qetl.reference.at[nm;books;0Wn;sm;at;k#`venue])`same;
    .qetl.reference.variants:(enlist nm) _ .qetl.reference.variants;
    got}

.qt.qetl.reference.persistent.test_it_equals_a_brute_force_over_the_snapshots:{[t]
    vns:`a`b`c;
    sy:`EURUSD`GBPUSD;
    f:.qt.qetl.reference.persistent.fixture[];
    snaps:f`snaps;
    trs:f`trs;
    .qt.qetl.reference.persistent.load[snaps;trs];
    par:`trades`books`window`half_life`tau`persist_window`level_quantile`level_cap`min_volume`cap!(`demo_trades;`demo_books;0D00:06:00;0D00:02:00;0D00:00:45;0D00:07:00;0.8;0n;0f;1f);
    k:40;
    at:(.qt.qetl.reference.persistent.t0-0D00:45:00)+k?0D00:45:00;
    sm:k?sy;
    got:.qt.qetl.reference.persistent.price_many[par;vns;sy;sm;at];
    want:.qt.qetl.reference.persistent.brute[par;snaps;trs;vns]'[sm;at];
    .qt.qetl.reference.persistent.forget[];
    wb:want@\:`bid;
    wa:want@\:`ask;
    wm:want@\:`mid;
    .qunit.assertTrue[(any not null wm) and any null wm;"the fixture prices some instants and leaves some null"];
    .qunit.assertTrue[(null got`mid)~null wm;"mid: priced exactly where the brute force prices"];
    .qunit.assertTrue[all 1e-9>abs (got[`mid] where not null wm)-wm where not null wm;"mid: and to the same price at all 40 instants"];
    .qunit.assertTrue[((null got`bid)~null wb) and (null got`ask)~null wa;"bid and ask: null where the brute force's are"];
    .qunit.assertTrue[(all 1e-9>abs (got[`bid] where not null wb)-wb where not null wb) and all 1e-9>abs (got[`ask] where not null wa)-wa where not null wa;"bid and ask: and the same prices"]}

/ --- the read costs the window's rows, and the days it touches ----------------------------------------

.qt.qetl.reference.persistent.test_a_read_indexes_the_windows_rows_and_nothing_else:{[t]
    / 300 snapshots of venue a over 30 minutes (one every 6s), 300 of b: a window of 5 minutes holds 50 of a's, the one in force at its start
    / and none of b's the combine does not price (only a is asked)
    ns:300;
    tm:(.qt.qetl.reference.persistent.t0-0D00:30:00)+(`long$til ns)*6000000000j;
    sn:([] sym:(2*ns)#`EURUSD; source:raze (ns#`a;ns#`b); source_time:tm,tm; bid_prices:(2*ns)#enlist 100 99f; bid_sizes:(2*ns)#enlist 10 10f; ask_prices:(2*ns)#enlist enlist 101f; ask_sizes:(2*ns)#enlist enlist 10f);
    .qt.qetl.reference.persistent.load[sn;.qt.qetl.reference.persistent.trades enlist `a];
    before:.qetl.reference.persist.rows_read;
    r:.qt.qetl.reference.persistent.price[enlist `a;()!();.qt.qetl.reference.persistent.t0-0D00:00:01];
    read:.qetl.reference.persist.rows_read-before;
    / the window is [t-5m, t] with t 1s before t0: the 6s grid gives 50 snapshots strictly after t-5m (10:04:59 -> 10:05:00 .. 10:09:54 is 50) and one in force at its start
    expected:count select from sn where source=`a, source_time<=.qt.qetl.reference.persistent.t0-0D00:00:01, source_time>.qt.qetl.reference.persistent.t0-0D00:05:01;
    / the variant prices the books on the target's own clock (`same`) and on any (`any`); every book here is on the target's clock, so
    / `any` is `same` and the combine, with its read, runs once (#3102)
    .qunit.assertEquals[read;expected+1;"the one evaluation indexes the window's snapshots plus the one in force at its start, of the one venue asked: ",string read];
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[r`bid;99.5];"the venue's book rested the whole window: (100 + 99) / 2"];
    .qt.qetl.reference.persistent.forget[]}

.qt.qetl.reference.persistent.midnight:{[]
    / a rests 100 from 23:55 through the night; 90 appears at 00:05. At 00:10 with tau 10 minutes, 100 has rested 15 minutes, 90 5.
    y:([] sym:enlist `EURUSD; source:enlist `a; source_time:enlist 2026.09.17D23:55:00; bid_prices:enlist enlist 100f; bid_sizes:enlist enlist 10f; ask_prices:enlist enlist 101f; ask_sizes:enlist enlist 10f);
    d:([] sym:enlist `EURUSD; source:enlist `a; source_time:enlist 2026.09.18D00:05:00; bid_prices:enlist 100 90f; bid_sizes:enlist 10 10f; ask_prices:enlist enlist 101f; ask_sizes:enlist enlist 10f);
    `yesterday`today!(y;d)}

.qt.qetl.reference.persistent.midnight_price:{[params]
    nm:`t_night_p;
    .qetl.reference.register[nm;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`anti_spoof_persistent;.qt.qetl.reference.persistent.base,params)];
    at:2026.09.18D00:10:00;
    r:(.qetl.reference.at[nm;.qt.qetl.reference.persistent.matched[enlist `a;at];0Wn;enlist `EURUSD;enlist at;enlist `venue]`same)`bid;
    .qetl.reference.variants:(enlist nm) _ .qetl.reference.variants;
    first r}

.qt.qetl.reference.persistent.test_a_window_across_midnight_needs_both_days_and_says_why_when_it_has_one:{[t]
    m:.qt.qetl.reference.persistent.midnight[];
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_books; column:`sym`source`source_time; att:`p``);
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    tr:([] sym:enlist `EURUSD; venue:enlist `a; source_time:enlist 2026.09.18D00:09:00; size:enlist 5f; price:enlist 1f);
    .qetl.reference.add_trades[`demo_trades;2026.09.18;.qetl.mapped.arrange[`demo_trades;tr]];
    .qetl.reference.add_trades[`demo_trades;2026.09.19;.qetl.mapped.arrange[`demo_trades;0#tr]];
    par:`tau`persist_window!(0D00:10:00;0D00:20:00);
    .qetl.reference.add_books[`demo_books;2026.09.17;.qetl.mapped.arrange[`demo_books;m`yesterday]];
    .qetl.reference.add_books[`demo_books;2026.09.18;.qetl.mapped.arrange[`demo_books;m`today]];
    .qetl.reference.add_books[`demo_books;2026.09.19;.qetl.mapped.arrange[`demo_books;0#m`today]];
    both:.qt.qetl.reference.persistent.midnight_price par;
    / 100 rested from 23:55 (15 min >= tau 10: weight 1), 90 from 00:05 (5 / 10 = 0.5): (100 x 10 + 90 x 5) / 15
    .qunit.assertTrue[.qt.qetl.reference.persistent.near[both;((100*10)+90*5)%15];"both days held: the run of 100 began yesterday, so it counts in full"];
    .qetl.reference.drop_books `demo_books;
    .qetl.reference.add_books[`demo_books;2026.09.18;.qetl.mapped.arrange[`demo_books;m`today]];
    .qetl.reference.add_books[`demo_books;2026.09.19;.qetl.mapped.arrange[`demo_books;0#m`today]];
    one:.qt.qetl.reference.persistent.midnight_price par;
    why:.qetl.reference.unpriced;
    delete from `.qetl.plant.sort_rules where table in `demo_books`demo_trades;
    .qetl.reference.drop_books `demo_books;
    .qetl.reference.drop_trades `demo_trades;
    .qunit.assertTrue[null one;"only today held: the window starts at 23:50 yesterday - null, never priced from the part that is held"];
    .qunit.assertTrue[any (why`reason) like "*a date the window needs is not registered for demo_books*";"and the run says why"]}

/ --- registration refuses by name ---------------------------------------------------------------------

.qt.qetl.reference.persistent.refuses:{[params;pattern;msg]
    .qetl.reference.variants:(enlist `t_refused_p) _ .qetl.reference.variants;
    .qunit.assertThrows[{.qetl.reference.register[x 0;x 1]};(`t_refused_p;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`anti_spoof_persistent;params));pattern;msg];
    .qunit.assertTrue[not `t_refused_p in key .qetl.reference.variants;"a refused variant is not registered: ",msg]}

.qt.qetl.reference.persistent.test_registration_refuses_each_parameter_by_name:{[t]
    f:.qt.qetl.reference.persistent.refuses;
    f[enlist[`tau]!enlist 0D;"*t_refused_p's tau must be a timespan above zero*";"tau of zero"];
    f[enlist[`tau]!enlist 30f;"*t_refused_p's parameter tau must have the type of the transform's default*";"tau that is not a timespan"];
    f[enlist[`persist_window]!enlist 0D;"*t_refused_p's persist_window must be a timespan above zero*";"a zero window"];
    f[`tau`persist_window!(0D00:10:00;0D00:05:00);"*persist_window must be at least tau*";"a window shorter than tau"];
    f[enlist[`level_quantile]!enlist 0f;"*level_quantile must be above 0 and at most 1, not 0*";"a quantile of 0"];
    f[enlist[`level_quantile]!enlist 1.5;"*level_quantile must be above 0 and at most 1, not 1.5*";"a quantile above 1"];
    f[enlist[`level_cap]!enlist -1f;"*level_cap must be a float above zero, or null for the level_quantile to govern, not -1*";"a negative cap"];
    f[enlist[`level_cap]!enlist 5;"*t_refused_p's parameter level_cap must have the type of the transform's default*";"an integer cap"];
    f[enlist[`books]!enlist "demo";"*t_refused_p's parameter books must have the type of the transform's default*";"books that is not a name"];
    f[enlist[`window]!enlist 0D;"*t_refused_p's window must be a timespan above zero*";"anti_spoof's own parameters are checked too"];
    f[enlist[`cap]!enlist 2f;"*t_refused_p's cap must be above 0 and at most 1, not 2*";"and its cap"];
    f[enlist[`nothing]!enlist 1f;"*has no parameter nothing*";"a parameter the combine does not have"]}

.qt.qetl.reference.persistent.test_books_on_another_clock_are_refused_by_name_and_the_markets_own_passes:{[t]
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_books; column:`sym`source`time; att:`p``);
    .qt.qetl.reference.persistent.refuses[enlist[`books]!enlist `demo_books;"*prices on the clock source_time and reads the books on the same clock, but demo_books is sorted by sym, source, time - declare it sorted (sym, venue, source_time)*";"books sorted on the receipt time"];
    delete from `.qetl.plant.sort_rules where table=`demo_books;
    / the defaults: the market's own table, declared on the clock
    .qetl.reference.register[`t_market_p;`venues`stale`offset`transform`combine`params!(`all;`spec;0D;`top;`anti_spoof_persistent;()!())];
    .qunit.assertEquals[((.qetl.reference.def `t_market_p)`params)`books;`market_data;"the default books are the market"];
    .qetl.reference.variants:(enlist `t_market_p) _ .qetl.reference.variants}

.qt.qetl.reference.persistent.test_unregistered_books_and_a_snapshot_table_without_ladders_are_named:{[t]
    .qt.qetl.reference.persistent.load[.qt.qetl.reference.persistent.snaps enlist (`a;0D00:04:00;enlist 100f;enlist 10f;enlist 101f;enlist 10f);.qt.qetl.reference.persistent.trades enlist `a];
    .qunit.assertThrows[{.qt.qetl.reference.persistent.price[enlist `a;enlist[`books]!enlist `absent_books;x]};.qt.qetl.reference.persistent.t0;"*reads the books table absent_books, but no partition of it is registered*";"books that are not loaded"];
    .qunit.assertThrows[{.qetl.reference.add_books[`demo_flat;2026.09.17;x]};([] sym:enlist `a; source:enlist `x; source_time:enlist 2026.09.17D10:00:00);"*the books of demo_flat need the ladders bid_prices, bid_sizes, ask_prices, ask_sizes, and the partition of 2026.09.17 lacks bid_prices, bid_sizes, ask_prices, ask_sizes*";"a partition without ladders"];
    .qt.qetl.reference.persistent.forget[]}
