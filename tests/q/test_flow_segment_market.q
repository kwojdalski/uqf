/ test_flow_segment_market.q - the market's state at a trade, as flow segmentation's features (src/etl/core/segment_market.q, .qetl.segment.market, #3051).
/ .
/ WHAT IS HELD HERE, each as a hand computation or an identity rather than "it ran":
/   every feature - book imbalance, spread, microprice gap, the two realised volatilities, the order flow imbalance - equals the value worked by
/     hand from a book the test writes down;
/   the books a trade is given are those at or before it and no others: attach equals a brute-force as-of over a random tape, and a book written
/     AFTER every trade changes no coordinate;
/   a book too old, an absent book and an empty book are NULL - never the older state, never a fill, and an empty book is not the 0 the primitive says;
/   the second shipped segmentation reads the market and public_trade_curve does not, and its config_id is the one it had before any of this;
/   a trade with no book is set aside as incomplete, a function that takes no books refuses a segmentation that needs them;
/   the live buffer of books is bounded in time and rows and keeps a quiet run's last book.
/ .
/ The HDB-side read (.qetl.mapped.window_books) and the realised volatility have their tests in test_mapped_books.q and test_microstructure.q: they are
/ generic. The live job's use of the books is in test_flow_segment_live.q.

.qt.qetl.segment.market.dir:"build/test-status-flow-segment-market"

.qt.qetl.segment.market.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;.qt.qetl.segment.market.dir];
    system"mkdir -p ",.qt.qetl.segment.market.dir;
    }

.qt.qetl.segment.market.setUp_fresh:{[] .qt.support.reset_snapshots[];}

.qt.qetl.segment.market.tearDown_forget:{[]
    keep:(key .qetl.segment.segmentations) where not (key .qetl.segment.segmentations) like "eg_*";
    .qetl.segment.segmentations:keep#.qetl.segment.segmentations;
    own:(key .qetl.segment.features) where not (key .qetl.segment.features) like "eg_*";
    .qetl.segment.features:own#.qetl.segment.features;
    .qetl.segment.ml.root:"lib/ml";
    }

/ --- builders --------------------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.market.t0:2026.09.17D10:00:00

/ A tape from books written down: sym, source, source_time and the four ladders.
/ @param rows a table of the tape's columns
/ @return the tape, arranged
.qt.qetl.segment.market.tape:{[rows] .qetl.mapped.arrange[.qetl.segment.market.order[];rows]}

/ One book: a bid and an ask at several levels, sizes alongside.
.qt.qetl.segment.market.book:{[sym;src;at;bp;bs;ap;sz]
    ([] sym:enlist sym; venue:enlist src; source_time:enlist at; bid_prices:enlist bp; bid_sizes:enlist bs; ask_prices:enlist ap; ask_sizes:enlist sz)}

/ The hand book: bid 100 99 98 97 96 sized 5 4 3 2 1, ask 101 102 103 104 105 sized 1 1 1 1 1.
.qt.qetl.segment.market.hand:{[sym;src;at]
    .qt.qetl.segment.market.book[sym;src;at;100 99 98 97 96f;5 4 3 2 1f;101 102 103 104 105f;5#1f]}

/ One trade on (A; x) at an instant and price: the columns the features and attach read.
.qt.qetl.segment.market.trade:{[at;price]
    ([] sym:enlist `A; venue:enlist `x; fill_id:enlist enlist "t"; source_time:enlist at; side:enlist 1; size:enlist 1f; price:enlist price; notional:enlist price)}

/ A feature's columns over trades, from a tape, by its registered function and its defaults, optionally changed.
/ @param name the feature
/ @param trades trades
/ @param tape the tape
/ @param reach how far the windows reach
/ @param params the params to change
.qt.qetl.segment.market.feature:{[name;trades;tape;reach;params]
    fd:.qetl.segment.part_def["feature";.qetl.segment.features;name];
    t:.qetl.segment.market.attach[trades;tape;reach];
    (fd`fn)[t;enlist[`tape]!enlist tape;(fd`defaults),params]}

.qt.qetl.segment.market.value:{[name;trades;tape;reach;params] first first value flip .qt.qetl.segment.market.feature[name;trades;tape;reach;params]}

/ --- the features, by hand ----------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.market.test_the_book_imbalance_is_the_hand_ratio_over_five_levels:{[t]
    tape:.qt.qetl.segment.market.tape .qt.qetl.segment.market.hand[`A;`x;.qt.qetl.segment.market.t0];
    tr:.qt.qetl.segment.market.trade[.qt.qetl.segment.market.t0+0D00:00:02;100.8];
    / (5+4+3+2+1 - 5) / (15+5) = 10/20
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`book_imbalance;tr;tape;0D;()!()];enlist 0.5;1e-12;"(15 - 5) / (15 + 5)"];
    / two levels: (9 - 2) / (9 + 2)
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`book_imbalance;tr;tape;0D;enlist[`levels]!enlist 2];enlist 7f%11f;1e-12;"overridden to two levels: (9 - 2) / 11"];
    .qunit.assertEquals[.qf.mkt.order_book_imbalance[enlist 5 4 3 2 1f;enlist 5#1f;5];enlist 0.5;"and it is the library's own function, not a second formula"]};

.qt.qetl.segment.market.test_the_spread_and_the_microprice_gap_are_the_hand_values:{[t]
    tape:.qt.qetl.segment.market.tape .qt.qetl.segment.market.hand[`A;`x;.qt.qetl.segment.market.t0];
    tr:.qt.qetl.segment.market.trade[.qt.qetl.segment.market.t0+0D00:00:02;100.8];
    / (101 - 100) / 100.5 in bps
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`spread_bps;tr;tape;0D;()!()];enlist 1e4%100.5;1e-9;"1 over the mid, in bps"];
    / the microprice weights each side by the OTHER side's size: (1 x 100 + 5 x 101) / 6; the trade at 100.8 is below it
    mp:605f%6f;
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`microprice_gap;tr;tape;0D;()!()];enlist 1e4*(100.8-mp)%mp;1e-9;"1e4 x (price - microprice) / microprice"];
    .qunit.assertTrue[0>.qt.qetl.segment.market.value[`microprice_gap;tr;tape;0D;()!()];"a trade below the microprice has a negative gap"]};

.qt.qetl.segment.market.test_the_realised_vol_features_are_the_root_sum_of_squares_of_the_grids_returns_in_bps:{[t]
    t0:.qt.qetl.segment.market.t0;
    / mid 100 from 09:59:50 (5s old at the 30s window's start), 101 from 10:00:10, 100.5 from 10:00:20; the trade is at 10:00:25
    bk:{[at;px] .qt.qetl.segment.market.book[`A;`x;at;enlist px-0.5;enlist 1f;enlist px+0.5;enlist 1f]};
    tape:.qt.qetl.segment.market.tape raze (bk[t0-0D00:00:10;100f];bk[t0+0D00:00:10;101f];bk[t0+0D00:00:20;100.5f]);
    tr:.qt.qetl.segment.market.trade[t0+0D00:00:25;100.5];
    / the 30 s grid from 09:59:55 reads 100 until 10:00:09, 101 until 10:00:19, then 100.5: two moves
    want:1e4*sqrt ((log 101%100) xexp 2)+((log 100.5%101) xexp 2);
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`realised_vol_30s;tr;tape;0D00:05;()!()];enlist want;1e-9;"30 seconds: sqrt of (ln 1.01)^2 + (ln 100.5/101)^2, in bps"];
    / the 5 minute grid has the same two moves (nothing before 09:59:50 to read, so the grid's earlier instants have no mid)
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`realised_vol_5m;tr;tape;0D00:05;()!()];enlist want;1e-9;"5 minutes: the same moves"];
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`realised_vol_30s;tr;tape;0D00:05;enlist[`window]!enlist 0D00:00:10];enlist 1e4*abs log 100.5%101;1e-9;"overridden to 10 seconds: only the move to 100.5 is inside it"]};

.qt.qetl.segment.market.test_the_order_flow_imbalance_sums_the_changes_from_the_book_in_force_at_the_windows_start:{[t]
    t0:.qt.qetl.segment.market.t0;
    bk:{[at;bp;bs;ap;sz] .qt.qetl.segment.market.book[`A;`x;at;enlist bp;enlist bs;enlist ap;enlist sz]};
    / the base at 09:59:55 (3 s before the 10 s window's start), then +3 on the bid, then the bid improves and the ask worsens; a book AFTER the trade is ignored
    tape:.qt.qetl.segment.market.tape raze (
        bk[t0-0D00:00:05;100f;5f;101f;5f];
        bk[t0+0D00:00:02;100f;8f;101f;5f];
        bk[t0+0D00:00:05;101f;4f;102f;5f];
        bk[t0+0D00:00:20;50f;999f;60f;999f]);
    tr:.qt.qetl.segment.market.trade[t0+0D00:00:08;101f];
    / change 1: the bid size held, +3, and the ask held, 0 -> 3. change 2: the bid improved, its new size 4 counts; the ask worsened, minus its prior size 5
    / -> e_bid - e_ask = 4 - (-5) = 9. Total 12
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`ofi_10s;tr;tape;0D00:00:10;()!()];enlist 12f;1e-12;"3 + 9"];
    / a window of 3 seconds starts at 10:00:05, the book at 10:00:05 being its first: no change inside it, and it is the base: zero flow
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`ofi_10s;tr;tape;0D00:00:10;enlist[`window]!enlist 0D00:00:03];enlist 0f;1e-12;"one book in the window, no change"]};

/ --- the as-of, and nothing after ----------------------------------------------------------------------------------------------------------

/ A random tape of five-level books for (A, B) on (x, y) over ten minutes, and trades among them.
.qt.qetl.segment.market.random:{[n;seed]
    system "S ",string seed;
    t0:.qt.qetl.segment.market.t0;
    syms:n?`A`B;
    srcs:n?`x`y;
    at:t0+n?600000000000;
    mid:100f+n?2f;
    bp:{[m] m-0.1*1+til 5}each mid;
    ap:{[m] m+0.1*1+til 5}each mid;
    bs:{[k] 1+5?10f}each til n;
    sz:{[k] 1+5?10f}each til n;
    .qt.qetl.segment.market.tape distinct ([] sym:syms; venue:srcs; source_time:at; bid_prices:bp; bid_sizes:bs; ask_prices:ap; ask_sizes:sz)}

.qt.qetl.segment.market.random_trades:{[n]
    t0:.qt.qetl.segment.market.t0;
    ([] sym:n?`A`B; venue:n?`x`y; fill_id:string til n; source_time:t0+120000000000+n?480000000000; side:n#1; size:n#1f; price:n#100f; notional:n#100f)}

.qt.qetl.segment.market.test_a_trade_gets_the_latest_book_at_or_before_it_and_a_window_holds_none_after:{[t]
    tape:.qt.qetl.segment.market.random[400;21];
    tr:.qt.qetl.segment.market.random_trades 60;
    reach:0D00:00:30;
    a:.qetl.segment.market.attach[tr;tape;reach];
    brute:{[tape;reach;r]
        w:select source_time from tape where sym=r`sym, venue=r`venue, source_time<=r`source_time;
        t0:r[`source_time]-reach;
        inside:select from w where source_time>=t0;
        before:select from w where source_time<t0;
        (select from before where i=last i),inside}[tape;reach];
    ok:{[a;tape;brute;i]
        r:a i;
        b:brute r;
        rows:tape (r`tape_lo)+til (r`tape_hi)-r`tape_lo;
        same:(rows`source_time)~b`source_time;
        newest:$[0<count b; last b`source_time; 0Np];
        age:$[null newest; 0Nn; (r`source_time)-newest];
        before_trade:all (rows`source_time)<=r`source_time;
        keyed:all ((rows`sym)=r`sym) and (rows`venue)=r`venue;
        same and (age~r`book_age) and before_trade and keyed}[a;tape;brute] each til count a;
    .qunit.assertEquals[ok;(count a)#1b;"every trade's window is the brute force's books, its book_age the distance to the latest, none after the trade"];
    .qunit.assertTrue[any not null a`book_age;"and trades had books: the comparison is not between empties"]};

.qt.qetl.segment.market.test_a_book_written_after_a_trade_changes_none_of_its_coordinates:{[t]
    tape:.qt.qetl.segment.market.random[400;22];
    all_tr:.qt.qetl.segment.market.random_trades 12;
    names:`book_imbalance`spread_bps`microprice_gap`realised_vol_30s`realised_vol_5m`ofi_10s;
    / each trade alone, over the tape and over the tape with a wild book of its own (sym; venue) one second AFTER it
    one:{[tape;names;tr;later]
        feats:{[tr;tape;n] first value flip .qt.qetl.segment.market.feature[n;tr;tape;0D00:05;()!()]}[tr];
        wild:.qt.qetl.segment.market.book[first tr`sym;first tr`venue;(first tr`source_time)+0D00:00:01;enlist 1f;enlist 1e6;enlist 2f;enlist 1f];
        plain:feats[tape] each names;
        after:feats[$[later; .qt.qetl.segment.market.tape (0!tape),wild; tape]] each names;
        (plain;after)}[tape;names];
    rows:{[tr;i] tr enlist i}[all_tr] each til count all_tr;
    same:{[one;tr] r:one[tr;1b]; (r 0)~r 1}[one] each rows;
    .qunit.assertEquals[same;(count all_tr)#1b;"a trade's six features over a tape with a wild book after it equal those without it: a coordinate is a function of what was known"];
    base:{[one;tr] (one[tr;0b]) 0}[one] each rows;
    .qunit.assertTrue[0<sum raze raze {not null x} each base;"and they were not null throughout"]};

/ --- nothing, stale and empty are null --------------------------------------------------------------------------------------------------------

.qt.qetl.segment.market.test_a_trade_with_no_book_has_no_state_and_a_stale_book_is_not_filled:{[t]
    t0:.qt.qetl.segment.market.t0;
    tape:.qt.qetl.segment.market.tape .qt.qetl.segment.market.hand[`A;`x;t0];
    absent:update venue:`z from .qt.qetl.segment.market.trade[t0+0D00:00:02;100.8];
    a:.qetl.segment.market.attach[absent;tape;0D00:05];
    .qunit.assertEquals[(first a`book_age;first a`tape_lo;first a`tape_hi);(0Nn;0;0);"a (sym; venue) with no book has no age and an empty window"];
    .qunit.assertEquals[count first a`bid_prices;0;"and an empty ladder"];
    names:`book_imbalance`spread_bps`microprice_gap`realised_vol_30s`realised_vol_5m`ofi_10s;
    vals:{[tr;tape;n] .qt.qetl.segment.market.value[n;tr;tape;0D00:05;()!()]}[absent;tape] each names;
    .qunit.assertEquals[null vals;6#1b;"every market feature of a trade with no book is null"];
    / a trade 11 s after the only book: older than the 10 s default
    old:.qt.qetl.segment.market.trade[t0+0D00:00:11;100.8];
    .qunit.assertTrue[null .qt.qetl.segment.market.value[`book_imbalance;old;tape;0D;()!()];"11 seconds old: null, not the older state"];
    .qunit.assertTrue[null .qt.qetl.segment.market.value[`ofi_10s;old;tape;0D00:00:10;()!()];"the order flow too"];
    .qt.support.assertApprox[enlist .qt.qetl.segment.market.value[`book_imbalance;old;tape;0D;enlist[`max_age]!enlist 0D00:00:15];enlist 0.5;1e-12;"and the same book is the state when the segmentation allows 15 s"]};

.qt.qetl.segment.market.test_a_book_with_no_size_has_no_imbalance_though_the_primitive_says_zero:{[t]
    t0:.qt.qetl.segment.market.t0;
    empty:.qt.qetl.segment.market.book[`A;`x;t0;`float$();`float$();`float$();`float$()];
    zero:.qt.qetl.segment.market.book[`A;`x;t0;100 99f;0 0f;101 102f;0 0f];
    tr:.qt.qetl.segment.market.trade[t0+0D00:00:01;100.5];
    .qunit.assertEquals[.qf.mkt.order_book_imbalance[enlist 5#0f;enlist 5#0f;5];enlist 0f;"the primitive calls a book whose every size is withdrawn balanced: 0, which is a value"];
    .qunit.assertTrue[null .qt.qetl.segment.market.value[`book_imbalance;tr;.qt.qetl.segment.market.tape empty;0D;()!()];"the feature: an empty book is no state"];
    .qunit.assertTrue[null .qt.qetl.segment.market.value[`book_imbalance;tr;.qt.qetl.segment.market.tape zero;0D;()!()];"and so is one whose every size is withdrawn"];
    .qunit.assertTrue[null .qt.qetl.segment.market.value[`spread_bps;tr;.qt.qetl.segment.market.tape empty;0D;()!()];"an empty book has no spread"]};

/ --- the declaration ---------------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.market.test_the_shipped_segmentations_one_reads_the_market_and_the_other_is_the_id_it_always_was:{[t]
    .qunit.assertEquals[.qetl.segment.market.needed each `public_trade_curve`public_trade_market_state;01b;"public_trade_market_state reads the market; public_trade_curve does not"];
    .qunit.assertEquals[.qetl.segment.market.reach `public_trade_curve;0D;"no reach for a segmentation that reads none"];
    .qunit.assertEquals[.qetl.segment.market.reach `public_trade_market_state;0D00:05;"the longest of its features': five minutes"];
    .qunit.assertEquals[.qetl.segment.config_id `public_trade_curve;`flow_segmentation_12932d4c9b6fdcf6;"public_trade_curve's id is the one it had before the market features existed: nothing it declares changed"];
    .qunit.assertTrue[(.qetl.segment.config_id `public_trade_market_state)<>.qetl.segment.config_id `public_trade_curve;"the second segmentation is its own id"];
    fl:(((.qetl.segment.def `public_trade_curve)`spec)`features)[;0];
    .qunit.assertTrue[0=count fl inter `book_imbalance`spread_bps`microprice_gap`realised_vol_30s`realised_vol_5m`ofi_10s;"none of the new features is in the default"]};

.qt.qetl.segment.market.test_a_feature_may_leave_out_its_reach_and_a_reach_must_be_a_function:{[t]
    base:`needs`defaults`role`level`many`revision`check`fn!(enlist `size;(`symbol$())!();`distance;`trade;0b;1;(::);{[t;ctx;p] ([] eg:t`size)});
    .qetl.segment.add_feature[`eg_no_reach;base];
    .qunit.assertEquals[((.qetl.segment.part_def["feature";.qetl.segment.features;`eg_no_reach])`reach) ()!();0D;"left out, it is zero"];
    .qunit.assertThrows[{.qetl.segment.add_feature[`eg_bad_reach;x]};base,enlist[`reach]!enlist 5;"segment: feature eg_bad_reach's reach must be a function of the params";"a reach that is not a function"];
    .qunit.assertThrows[{.qetl.segment.add_feature[`eg_extra;x]};base,enlist[`other]!enlist 1;"segment: feature eg_extra must define exactly*";"and no other key"]};

/ --- the segmentation runs on the market ---------------------------------------------------------------------------------------------------------

/ The demo flow of a day, and the invented books around it.
.qt.qetl.segment.market.flow:{[per;seed;t0] .qf.demo.flow_markouts[per;seed;t0]}

.qt.qetl.segment.market.test_a_function_that_takes_no_books_refuses_a_segmentation_that_needs_them:{[t]
    rows:.qt.qetl.segment.market.flow[10;31;2026.09.16D00:00:00];
    refused:{[r;f] @[f;r;{[e] e}]};
    p:refused[rows;{.qetl.segment.prepare[`public_trade_market_state;x;2026.09.17D00:00:00;0Wp]}];
    .qunit.assertEquals[p;"segment: public_trade_market_state reads the market's state, so prepare cannot run it without the books - call prepare_with and give it the tape";"prepare names the function that takes the tape"];
    r:refused[rows;{.qetl.segment.run[`public_trade_market_state;x;x;2026.09.17D00:00:00;2026.09.18D00:00:00]}];
    .qunit.assertTrue[r like "segment: public_trade_market_state reads the market's state, so run cannot*";"run too"];
    ok:.qetl.segment.prepare[`public_trade_curve;rows;2026.09.17D00:00:00;0Wp];
    .qunit.assertEquals[ok`kept;30;"and a segmentation that reads none is prepared as before"]};

.qt.qetl.segment.market.test_prepare_with_gives_each_trade_the_six_coordinates_and_sets_aside_a_trade_with_no_book:{[t]
    rows:.qt.qetl.segment.market.flow[40;32;2026.09.16D00:00:00];
    tape:.qf.demo.flow_market[rows;.qetl.segment.market.reach `public_trade_market_state;5];
    p:.qetl.segment.prepare_with[`public_trade_market_state;rows;2026.09.17D00:00:00;0Wp;tape];
    .qunit.assertEquals[(p`kept;count p`entities;p`incomplete);(120;120;0);"every trade has books, so every trade is an entity"];
    market:`book_imbalance`spread_bps`microprice_gap`realised_vol_30s`realised_vol_5m`ofi_10s;
    .qunit.assertTrue[all market in p`columns;"the six market coordinates are among the measured columns"];
    .qunit.assertTrue[0=sum null raze flip (p`entities) market;"and none is null"];
    / the venue b's books taken away: its trades are incomplete, counted and not entities
    nb:count distinct (select venue, fill_id from rows where venue=`b)`fill_id;
    thin:.qetl.segment.prepare_with[`public_trade_market_state;rows;2026.09.17D00:00:00;0Wp;select from tape where venue<>`b];
    .qunit.assertEquals[(thin`incomplete;thin`kept;count thin`entities);(nb;120;120-nb);"the trades of the venue with no books are set aside, and counted"]};

.qt.qetl.segment.market.test_a_run_on_the_market_fits_and_assigns_with_the_books_of_both_windows:{[t]
    fit_rows:.qt.qetl.segment.market.flow[60;33;2026.09.16D00:00:00];
    apply_rows:.qt.qetl.segment.market.flow[60;34;2026.09.17D00:00:00];
    reach:.qetl.segment.market.reach `public_trade_market_state;
    tape:.qf.demo.flow_market[fit_rows,apply_rows;reach;6];
    r:.qetl.segment.run_with[`public_trade_market_state;fit_rows;apply_rows;2026.09.17D00:00:00;2026.09.18D00:00:00;tape];
    .qunit.assertEquals[count r`rows;180;"a row for every trade of the window"];
    .qunit.assertEquals[cols r`rows;cols .qetl.plant.shape `flow_segment;"in flow_segment's columns"];
    .qunit.assertTrue[all (`book_imbalance`ofi_10s`realised_vol_5m) in (r`model)`columns;"the model was fitted on the market's coordinates"];
    .qunit.assertEquals[(r`rows)`config_id;180#.qetl.segment.config_id `public_trade_market_state;"under the second segmentation's id"];
    .qunit.assertTrue[(r`model_id) like "flow_model_*";"and a fitted model"];
    / the same run again is the same model: nothing in the market features is random
    r2:.qetl.segment.run_with[`public_trade_market_state;fit_rows;apply_rows;2026.09.17D00:00:00;2026.09.18D00:00:00;tape];
    .qunit.assertEquals[r2`model_id;r`model_id;"a refit of the same trades and books is the same model"]};

.qt.qetl.segment.market.test_a_market_feature_on_an_entity_of_many_trades_is_refused:{[t]
    d:`entity`features`window`model`label`input`min_fit!(`venue;`book_imbalance`size;`trailing;`name`params!(`kmeans;enlist[`k]!enlist 2);`name`params!(`curve_shape;()!());`crypto_trade_markout;1);
    msg:@[{.qetl.segment.define[`eg_many_market;x]};d;{[e] e}];
    .qunit.assertTrue[msg like "*feature book_imbalance reads the market's state at a trade, and venue is many trades*";"a venue's mean would average past a trade with no book: refused by name"]};

/ --- the live buffer of books ---------------------------------------------------------------------------------------------------------------

.qt.qetl.segment.market.test_the_live_books_are_bounded_in_time_and_rows_and_keep_a_quiet_runs_last_book:{[t]
    t0:.qt.qetl.segment.market.t0;
    bk:{[sym;src;at] .qt.qetl.segment.market.book[sym;src;at;enlist 100f;enlist 1f;enlist 101f;enlist 1f]};
    / (A; x): ten books a minute apart; (A; y): one, an hour before them all
    rows:raze (bk[`A;`x]'[t0+0D00:01*til 10]),enlist bk[`A;`y;t0-0D01];
    now:t0+0D00:09;
    kept:.qetl.segment.market.keep[rows;now;0D00:03;100];
    ax:exec source_time from kept where sym=`A, venue=`x;
    .qunit.assertEquals[ax;t0+0D00:01*5 6 7 8 9;"three minutes back from 10:09: from 10:06 on, and the book in force before it (10:05)"];
    .qunit.assertEquals[exec source_time from kept where sym=`A, venue=`y;enlist t0-0D01;"a quiet run's last book is kept however old it is: it is the book in force"];
    capped:.qetl.segment.market.keep[rows;now;0D00:03;2];
    .qunit.assertEquals[exec source_time from capped where sym=`A, venue=`x;t0+0D00:01*8 9;"never more than the cap of a run, the newest"];
    .qunit.assertEquals[.qetl.mapped.arranged[`market_data] kept;"";"and arranged, so a window is found in it"];
    .qunit.assertEquals[count .qetl.segment.market.keep[.qetl.segment.market.empty_tape[];now;0D00:03;2];0;"an empty buffer stays empty"]};

/ #3102: trim sorts once; the books it keeps are what arranging them again gives, p# on the first column included, whatever order they came in.
.qt.qetl.segment.market.test_the_books_a_trim_keeps_need_no_second_arranging:{[t]
    t0:.qt.qetl.segment.market.t0;
    bk:{[sym;src;at] .qt.qetl.segment.market.book[sym;src;at;enlist 100f;enlist 1f;enlist 101f;enlist 1f]};
    rows:raze (bk[`B;`y]'[t0+0D00:01*til 6]),(bk[`A;`x]'[t0+0D00:01*til 10]),(bk[`A;`y]'[t0+0D00:01*2 0 1]),(bk[`B;`x]'[t0+0D00:01*5 3 3]);
    r:.qetl.segment.market.trim[rows;t0+0D00:09;0D00:03;4];
    again:.qetl.mapped.arrange[.qetl.segment.market.order[];r`kept];
    .qunit.assertEquals[r`kept;again;"the kept books are already arranged"];
    .qunit.assertEquals[attr (r`kept)first .qetl.segment.market.order[];`p;"with p# on the first sort column"]};

/ #3102: trim finds its order on the sort columns and gathers only what it keeps; the result is what trimming the arranged books gives, lost included.
.qt.qetl.segment.market.test_a_trim_of_any_order_is_the_trim_of_the_arranged_books:{[t]
    t0:.qt.qetl.segment.market.t0;
    bk:{[sym;src;at] .qt.qetl.segment.market.book[sym;src;at;enlist 100f;enlist 1f;enlist 101f;enlist 1f]};
    rows:raze (bk[`B;`y]'[t0+0D00:01*til 6]),(bk[`A;`x]'[t0+0D00:01*til 10]),(bk[`A;`y]'[t0+0D00:01*2 0 1]),(bk[`B;`x]'[t0+0D00:01*5 3 4]);
    shuffled:rows 3 17 0 11 5 8 1 14 19 2 9 20 6 12 4 18 10 21 7 15 13 16;
    a:.qetl.segment.market.trim[.qetl.mapped.arrange[.qetl.segment.market.order[];rows];t0+0D00:09;0D00:03;4];
    b:.qetl.segment.market.trim[shuffled;t0+0D00:09;0D00:03;4];
    .qunit.assertEquals[(count shuffled;count rows;(asc shuffled[`source_time])~asc rows[`source_time]);(22;22;1b);"a permutation of every row"];
    .qunit.assertEquals[b;a;"the same books kept and the same runs reported lost"];
    .qunit.assertEquals[attr (b`kept)first .qetl.segment.market.order[];`p;"arranged, p# on the first column"]};

/ #3102: the realised volatility of a trade's window is read by rv_of; it is what .qf.mkt.vol_measure gives for the same window and grid, on every edge of it.
.qt.qetl.segment.market.test_rv_of_is_what_the_measure_gives_for_the_same_window:{[t]
    t0:.qt.qetl.segment.market.t0;
    ts:t0+0D00:00:01*0 1 2 5 6 9 12 13;
    mids:100 101 0n 99 -1 102 100 100.5f;
    at:t0+0D00:00:13;
    w:0D00:00:10;
    s:0D00:00:01;
    / (first row; rows) of each window
    cases:(0 8;0 2;1 1;2 1;3 2;0 3;7 1;4 1;0 0);
    got:{[ts;mids;at;w;s;c] .qetl.segment.market.rv_of[ts;mids;w;s;at;c[0]+til c 1]}[ts;mids;at;w;s] each cases;
    want:{[ts;mids;at;w;s;c] ix:c[0]+til c 1; $[0=count ix; 0n; .qf.mkt.vol_measure[`rv;([] time:ts ix;mid:mids ix);`step`start`end!(s;at-w;at)]]}[ts;mids;at;w;s] each cases;
    .qunit.assertEquals[got;want;"windows of every shape: empty, one book, null and non-positive mids, a short grid"];
    .qunit.assertEquals[.qetl.segment.market.rv_of[2026.09.17D10:00:00 2026.09.17D10:00:02;100 101f;0D00:00:02;0D00:00:01;2026.09.17D10:00:02;0 1];.qf.mkt.vol_measure[`rv;([] time:2026.09.17D10:00:00 2026.09.17D10:00:02;mid:100 101f);`step`start`end!(0D00:00:01;2026.09.17D10:00:00;2026.09.17D10:00:02)];"a hand-sized window: the measure's own number"]};

.qt.qetl.segment.market.test_a_trim_says_which_run_lost_books_and_the_newest_it_lost:{[t]
    t0:.qt.qetl.segment.market.t0;
    bk:{[sym;src;at] .qt.qetl.segment.market.book[sym;src;at;enlist 100f;enlist 1f;enlist 101f;enlist 1f]};
    rows:raze (bk[`A;`x]'[t0+0D00:01*til 10]),(bk[`A;`y]'[t0+0D00:01*til 2]);
    r:.qetl.segment.market.trim[rows;t0+0D00:09;0D00:03;4];
    .qunit.assertEquals[exec source_time from r[`kept] where sym=`A, venue=`x;t0+0D00:01*6 7 8 9;"the four newest of the run that was over the cap"];
    .qunit.assertEquals[r`kept;.qetl.segment.market.keep[rows;t0+0D00:09;0D00:03;4];"keep is the books of trim"];
    .qunit.assertEquals[(r`lost)`venue`lost;(`x`y;(t0+0D00:05;t0));"each run that lost books is named with the newest it lost: x to the cap, y to age (the book before the cutoff stays as the base)"];
    quiet:.qetl.segment.market.trim[raze bk[`A;`z]'[t0+0D00:01*til 2];t0+0D00:09;0D01;4];
    .qunit.assertEquals[count quiet`lost;0;"a run that lost nothing is not named"];
    .qunit.assertEquals[count (.qetl.segment.market.trim[.qetl.segment.market.empty_tape[];t0;0D00:03;4])`lost;0;"an empty buffer lost nothing"];
    both:.qetl.segment.market.merge_lost[r`lost;update lost:t0+0D00:07 from r`lost];
    .qunit.assertEquals[both`lost;2#t0+0D00:07;"a run's lost is the newest of what it lost, one row a run"]};

.qt.qetl.segment.market.test_a_window_the_buffer_no_longer_reaches_is_not_whole:{[t]
    t0:.qt.qetl.segment.market.t0;
    seg:`public_trade_market_state;
    reach:.qetl.segment.market.reach seg;
    .qunit.assertEquals[reach;0D00:05;"the longest feature looks back five minutes"];
    bk:{[sym;src;at] .qt.qetl.segment.market.book[sym;src;at;enlist 100f;enlist 1f;enlist 101f;enlist 1f]};
    trade:{[t0;at] ([] sym:enlist `A; venue:enlist `x; source_time:enlist at)};
    nothing:.qetl.segment.market.trim[.qetl.segment.market.empty_tape[];t0;0D00:03;4];
    rows:bk[`A;`x]'[t0+0D00:00:30*til 21];
    / 21 books half a minute apart to t0+10m, the newest ten kept: from t0+5m30s on, t0+5m the newest lost
    held:.qetl.segment.market.trim[raze rows;t0+0D00:10;0D01;10];
    at:t0+0D00:10;
    .qunit.assertEquals[.qetl.segment.market.whole[seg;trade[t0;at];held`kept;held`lost];enlist 0b;"the window starts at t0+5m, the first book held is at 5m30s, one was lost: shorter than the batch's"];
    .qunit.assertEquals[.qetl.segment.market.whole[seg;trade[t0;at];(.qetl.segment.market.trim[raze rows;t0+0D00:10;0D01;12])`kept;(.qetl.segment.market.trim[raze rows;t0+0D00:10;0D01;12])`lost];enlist 1b;"with the book in force at the start held, it is the batch's window"];
    .qunit.assertEquals[.qetl.segment.market.whole[seg;trade[t0;at];held`kept;nothing`lost];enlist 1b;"a buffer that lost nothing holds the market's whole history: the batch reads no more"];
    .qunit.assertEquals[.qetl.segment.market.whole[seg;trade[t0;at];held`kept;held`lost];enlist 0b;"unchanged by being asked twice"];
    / a book lost long before the window is, in the batch, a base older than max_age there, which makes the feature null: a buffer that dropped it cannot say so (#3080)
    gap:.qetl.segment.market.trim[raze (bk[`A;`x;t0];bk[`A;`x;t0+0D00:20]);t0+0D00:20;0D01;1];
    .qunit.assertEquals[.qetl.segment.market.whole[seg;trade[t0;t0+0D00:20];gap`kept;gap`lost];enlist 0b;"the one dropped is 15 minutes before the window's start, past max_age: the batch has it as a stale base, so the trade is not assigned here"];
    .qunit.assertEquals[.qetl.segment.market.whole[`public_trade_curve;trade[t0;at];held`kept;held`lost];enlist 1b;"a segmentation that reads no market has no window to lose"]};

.qt.qetl.segment.market.test_market_data_rows_become_a_tape_cut_to_the_levels_a_tape_keeps:{[t]
    x:update bid:100f, ask:101f from ([] sym:enlist `A; venue:enlist `x; source_time:enlist .qt.qetl.segment.market.t0; market:enlist `crypto; clock:enlist `venue;
        bid_prices:enlist 100 99 98 97 96 95 94f; bid_sizes:enlist 7#1f; ask_prices:enlist 101 102 103 104 105 106 107f; ask_sizes:enlist 7#2f);
    r:.qetl.segment.market.rows_of x;
    .qunit.assertEquals[cols r;`sym`venue`source_time`bid_prices`bid_sizes`ask_prices`ask_sizes;"the declared columns and the ladders, nothing else"];
    .qunit.assertEquals[(first r`bid_prices;first r`ask_sizes);(100 99 98 97 96f;5#2f);"cut to five levels"];
    .qunit.assertThrows[{.qetl.segment.market.rows_of x};delete bid_sizes from x;"segment: the books lack bid_sizes";"a book without a ladder is refused by name"]};

/ A mid one ulp off between grid points did not move: its realized vol is 0, not 1e-16 noise.
.qt.qetl.segment.market.test_rv_of_an_unmoved_mid_is_zero:{[t]
    ts:2026.09.17D10:00:00+1000000000*til 31;
    j:31#0 1 0 0 1 2;
    / bid 109994-(1+j), ask 109994+(1+j): a symmetric widening, the mid is 1.09994 give or take an ulp
    m:0.5*(((109994-1+j)%1e5)+(109994+1+j)%1e5);
    .qunit.assertEquals[.qetl.segment.market.rv_of[ts;m;0D00:00:30;0D00:00:01;last ts;til 31];0f;"no move, no vol"]};
