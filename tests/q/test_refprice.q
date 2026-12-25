/ test_refprice.q - reference prices from market data, by time regime (src/etl/core/refprice.q, .qetl.refprice, #3009).
/ .
/ What is held here, against the issue's acceptance list:
/ .
/   coverage                  a gap and an overlap are refused at declaration, by name, with the reference policy engine's message; so are a
/                             rule table that does not make sense
/   regime switch             the weekend rule (the first venue's twap) on Saturday and the weekday rule (every venue's median) on
/                             Friday, switching at 00:00 UTC; a window straddling the switch is priced by the rule of its END instant
/   every                     events, a clock-aligned grid (null when stale) and throttled, each against a brute force written here
/                             in the plainest way
/   missing data              a venue without a recent book gives null, never another venue's price - unless a fallback is declared
/   time zones                the rule table is read on the zone's wall clock, DST included; the grid restarts at each local midnight
/   config_id                 content-addressed: a changed rule is a new id
/   live and backfill         the live job's steps, the memory reader and the HDB's reader give the same rows from the same books
/ .
/ The weekday rule prices off the CONSOLIDATED book (#3002, #3019): variant `consolidated_micro`, transform `ladders` and the combine of
/ the same name, registered below (registering is the user's: none ships). The books therefore carry their ladders, and the live buffer
/ does too - .qetl.refprice.columns takes the columns a variant declares as its needs, so the buffer holds exactly them.

.qt.qetl.refprice.setUp_fresh:{[]
    .qt.qetl.refprice.forget[];
    .qetl.reference.register[`consolidated_micro;`venues`stale`offset`transform`combine!(`all;`spec;0D;`ladders;`consolidated_micro)]}

.qt.qetl.refprice.tearDown_fresh:{[] .qt.qetl.refprice.forget[]}

/ Take every definition this suite made, and what each registered, back out of the registries.
.qt.qetl.refprice.forget:{[]
    names:key .qetl.refprice.defs;
    `.qetl.refprice.defs set (`symbol$())!();
    ps:`$"refprice.",/:string names;
    `.qetl.reference.policies set (key[.qetl.reference.policies] except ps)#.qetl.reference.policies;
    gone:key[.qetl.reference.variants] where string[key .qetl.reference.variants] like "refprice.*";
    `.qetl.reference.variants set (key[.qetl.reference.variants] except gone,`consolidated_micro`refprice_test_lagged)#.qetl.reference.variants;}

.qt.qetl.refprice.order:`sym`venue`source_time

/ One rule row: every day, all day, every venue, variant #1 on every book change - with the overrides given.
.qt.qetl.refprice.rule_row:{[i;ov]
    r:`rule_id`days`from`to`venues`method`window`every`throttle`stale`fallback`params!(`$"r",string 1+i;`all;00:00;24:00;`all;`best_top;0D;0D;0D;0D00:00:10;`symbol$();());
    / key by key: joining dictionaries whose values are a mix of lists and atoms is not implemented on every q
    @[r;key ov;:;value ov]}

/ A rule table of one row: the i'th rule's.
.qt.qetl.refprice.rule_at:{[i;ov]
    r:.qt.qetl.refprice.rule_row[i;ov];
    flip (key r)!enlist each value r}

/ A rule table of one rule.
.qt.qetl.refprice.rule:{[ov] .qt.qetl.refprice.rule_at[0;ov]}

/ A rule table from a list of rules, each a dictionary of overrides: their rows in order, default rule_ids by position.
.qt.qetl.refprice.rules:{[overs]
    raze {[overs;i] .qt.qetl.refprice.rule_at[i;overs i]}[overs] each til count overs}

/ Books of the arranged table a reader reads, as (venue; time; bid; ask) rows for BTC, or with the size of the bid and of the ask after
/ them (one each by default). Each book is a one-level ladder, which is what the consolidated variant reads.
.qt.qetl.refprice.books:{[rows]
    n:count rows;
    bs:$[6=count first rows; rows[;4]; n#1f];
    as_:$[6=count first rows; rows[;5]; n#1f];
    .qetl.mapped.arrange[.qt.qetl.refprice.order;([] sym:n#`BTC; venue:rows[;0]; source_time:rows[;1]; market:.qetl.venue.market_of rows[;0]; bid:rows[;2]; ask:rows[;3]; clock:n#`venue;
        bid_prices:enlist each rows[;2]; bid_sizes:enlist each bs; ask_prices:enlist each rows[;3]; ask_sizes:enlist each as_)]}

.qt.qetl.refprice.at:{[d;sec] d+"n"$1000000000*sec}

/ The rows of a definition over a range, from a buffer.
.qt.qetl.refprice.over:{[name;b;from_t;to_t] .qetl.refprice.rows[name;.qetl.refprice.memory b;from_t;to_t]}

/ ---------------------------------------------------------------- one slice per reader

/ #3102 item 48: a reader arranges its buffer once for all the variant calls it is asked, and never serves one reader's
/ slice to another.
.qt.qetl.refprice.test_a_reader_remembers_its_slice_and_another_reader_does_not_inherit_it:{[t]
    t0:2026.09.17D10:00:00;
    one:.qt.qetl.refprice.books ((`a;t0;1.0;2.0);(`b;t0+0D00:00:01;1.5;2.5));
    two:.qt.qetl.refprice.books enlist (`a;t0;7.0;8.0);
    args:{(enlist `best_top;0D00:00:10;enlist `BTC;enlist x)};
    call:{[r;a] ((r`variants) . a)`best_top};
    ra:.qetl.refprice.memory one;
    first_call:call[ra;args t0+0D00:00:05];
    again:call[ra;args t0+0D00:00:05];
    rb:.qetl.refprice.memory two;
    other:call[rb;args t0+0D00:00:05];
    .qunit.assertEquals[again~first_call;1b;"the second call on a reader reads the same slice"];
    .qunit.assertEquals[first_call~call[.qetl.refprice.memory one;args t0+0D00:00:05];1b;"and a fresh reader over the same buffer agrees"];
    .qunit.assertEquals[other~first_call;0b;"a reader over another buffer is not served the first reader's slice"];
    .qunit.assertEquals[call[ra;args t0+0D00:00:05]~first_call;1b;"and the first still answers after, from a slice it rebuilds"]};

/ ---------------------------------------------------------------- coverage, refused at declaration

.qt.qetl.refprice.test_a_gap_in_the_week_is_refused_by_name:{[t]
    wk:.qt.qetl.refprice.rule `days`rule_id!(`weekdays;`weekday);
    .qunit.assertThrows[.qetl.refprice.define[`gap];`sym`rules!(`BTC;wk);"reference_policy: refprice.gap: no rule covers BTC on sat 00:00-24:00";"a definition with no rule for the weekend"];
    part:.qt.qetl.refprice.rules (`days`rule_id`to!(`all;`morning;12:00);`days`rule_id`from!(`all;`afternoon;12:30));
    .qunit.assertThrows[.qetl.refprice.define[`gap];`sym`rules!(`BTC;part);"reference_policy: refprice.gap: no rule covers BTC on sat 12:00-12:30";"and a half hour in every day is found"];
    .qunit.assertFalse[`gap in key .qetl.refprice.defs;"nothing is registered"]};

.qt.qetl.refprice.test_an_overlap_in_the_week_is_refused_by_name:{[t]
    two:.qt.qetl.refprice.rules (`rule_id`days!(`alpha;`all);`rule_id`days`from!(`beta;`weekdays;12:00));
    .qunit.assertThrows[.qetl.refprice.define[`clash];`sym`rules!(`BTC;two);"reference_policy: refprice.clash: rules alpha, beta tie at priority 0 for BTC on mon 12:00-24:00";"two rules matching Monday afternoon"];
    .qunit.assertFalse[`clash in key .qetl.refprice.defs;"nothing is registered"]};

.qt.qetl.refprice.test_a_rule_table_that_does_not_make_sense_is_refused_with_the_rule_named:{[t]
    r:.qt.qetl.refprice.rule;
    spec:{[x] `sym`rules!(`BTC;x)};
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r enlist[`method]!enlist `nope;"refprice: refused: r1 method nope is neither a registered variant nor a window method*";"an unknown method"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r `method`window!(`twap_mid;0D);"refprice: refused: r1 method twap_mid is a window method and needs a window above zero";"a window method with no window"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r enlist[`window]!enlist 0D00:00:05;"refprice: refused: r1 method best_top is the price at an instant: its window must be 0D*";"a variant with a window"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r `every`throttle!(0D00:00:01;0D00:00:05);"refprice: refused: r1 has both every*";"a grid and a throttle at once"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r enlist[`venues]!enlist `all`a;"refprice: refused: r1 venues names `all inside a list*";"`all inside a list of venues"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r `method`window`params!(`twap_mid;0D00:00:05;enlist[`qty]!enlist 1f);"refprice: refused: r1 twap_mid takes no parameters";"a parameter a window method does not take"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r `method`window`combine!(`twap_mid;0D00:00:05;`consolidated_micro);"refprice: refused: r1 combine consolidated_micro is parameterised or reads ladders*";"a window rule's combine that reads ladders is refused at declaration, not on its first run"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r `method`window`combine!(`twap_mid;0D00:00:05;`venue_wmean);"refprice: refused: r1 combine venue_wmean is parameterised or reads ladders*";"and so is a parameterised one"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec update bogus:1 from r ()!();"refprice: refused: rules has the column bogus*";"a column a rule does not take"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec delete window from r ()!();"refprice: refused: rules lack the column window";"a missing column"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];`sym`tz`rules!(`BTC;`$"Europe/London";r ()!());"*no zone table loaded, and Europe/London needs one*";"a zone with no zone table is refused, not approximated"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r enlist[`rule_id]!enlist `;"refprice: refused: every rule_id must be a non-null symbol";"a null rule_id"];
    .qunit.assertThrows[.qetl.refprice.define[`refused];spec r `days`from!(`funday;00:00);"reference_policy: refprice.refused.r1: unknown weekday funday*";"an unknown weekday, in the policy engine's words"]};

/ ---------------------------------------------------------------- the regime switch

/ A Binance-like first venue and two others, around the Friday-Saturday midnight of 2026.09.18/19: the books and the definition.
.qt.qetl.refprice.switch_books:{[]
    f:2026.09.18D23:59:58;
    .qt.qetl.refprice.books (
        (`binance_spot;f;100f;102f;1f;3f);(`venue_b;.qt.qetl.refprice.at[f;0.5];101f;103f;2f;1f);
        (`binance_spot;.qt.qetl.refprice.at[f;1];102f;104f;1f;3f);(`venue_b;.qt.qetl.refprice.at[f;1.5];103f;105f;2f;1f);
        (`binance_spot;.qt.qetl.refprice.at[f;2];104f;106f;1f;3f);(`binance_spot;.qt.qetl.refprice.at[f;3];106f;108f;1f;3f);
        (`venue_b;.qt.qetl.refprice.at[f;3];107f;109f;2f;1f);(`binance_spot;.qt.qetl.refprice.at[f;4];108f;110f;1f;3f))}

.qt.qetl.refprice.switch_rules:{[]
    .qt.qetl.refprice.rules (
        `rule_id`days`venues`method`window`every!(`weekend;`sat`sun;`binance_spot;`twap_mid;0D00:00:02;0D00:00:01);
        `rule_id`days`method!(`weekday;`weekdays;`consolidated_micro))}

.qt.qetl.refprice.test_the_weekend_is_one_venues_twap_and_the_weekday_every_venues_median_and_a_window_across_the_switch_is_priced_by_its_end:{[t]
    .qetl.refprice.define[`btc_ref;`sym`rules!(`BTC;.qt.qetl.refprice.switch_rules[])];
    r:.qt.qetl.refprice.over[`btc_ref;.qt.qetl.refprice.switch_books[];2026.09.18D23:59:58;2026.09.19D00:00:05];
    sat:select from r where source_time>=2026.09.19D00:00:00;
    .qunit.assertEquals[(select from r where source_time<2026.09.19D00:00:00)`rule;4#`weekday;"Friday's rows are the weekday rule's: every venue's book changes"];
    / one row a second from midnight, each the twap of its two seconds of the first venue alone
    .qunit.assertEquals[sat`source_time;.qt.qetl.refprice.at[2026.09.19D00:00:00;0 1 2 3 4];"a grid of one second from midnight"];
    .qunit.assertEquals[sat`rule;5#`weekend;"under the weekend rule"];
    / 00:00:00 straddles the switch: its window [Fri 23:59:58, 00:00:00] holds binance's 100/102 then 102/104 for a second each - venue_b's Friday books do not enter
    .qunit.assertEquals[sat`bid;101 103 105 107 108f;"twap of binance's last two seconds: 100,102 | 102,104 | 104,106 ..."];
    .qunit.assertEquals[sat`ask;103 105 107 109 110f;"the asks the same"];
    .qunit.assertEquals[sat`mid;102 104 106 108 109f;"and the mids"]};

.qt.qetl.refprice.test_the_weekday_rule_prices_each_instant_by_every_venue_in_force:{[t]
    .qetl.refprice.define[`btc_ref;`sym`rules!(`BTC;.qt.qetl.refprice.switch_rules[])];
    r:.qt.qetl.refprice.over[`btc_ref;.qt.qetl.refprice.switch_books[];2026.09.18D23:59:58;2026.09.19D00:00:00];
    / the micro-price of the cross-venue touch: (best bid x ask size + best ask x bid size) / (both sizes), sizes summed at the best price.
    / 23:59:58.0 binance alone 100/102 (sizes 1/3): (100*3+102*1)/4 = 100.5
    / .5 venue_b 101/103 (2/1): best bid 101 (size 2), best ask 102 (size 3): (101*3+102*2)/5 = 101.4
    / 59.0 binance 102/104: best bid 102 (1), best ask 103 (venue_b, 1): 102.5
    / 59.5 venue_b 103/105 (2/1): best bid 103 (2), best ask 104 (3): (103*3+104*2)/5 = 103.4
    want:100.5 101.4 102.5 103.4;
    .qt.support.assertApprox[r`bid;want;1e-9;"the micro-price is the bid"];
    .qt.support.assertApprox[r`ask;want;1e-9;"and the ask"];
    .qt.support.assertApprox[r`mid;want;1e-9;"and the mid: one number, inside the touch"]};

.qt.qetl.refprice.test_the_rule_and_the_config_id_are_on_every_row:{[t]
    id:.qetl.refprice.define[`btc_ref;`sym`rules!(`BTC;.qt.qetl.refprice.switch_rules[])];
    r:.qt.qetl.refprice.over[id;.qt.qetl.refprice.switch_books[];2026.09.18D23:59:58;2026.09.19D00:00:05];
    .qunit.assertEquals[cols r;`source_time`sym`definition`bid`ask`mid`rule`config_id;"the output's columns"];
    .qunit.assertEquals[distinct r`definition;enlist `btc_ref;"the definition's name"];
    .qunit.assertEquals[distinct r`config_id;enlist (.qetl.refprice.def id)`config_id;"the definition's version"];
    .qunit.assertEquals[distinct r`rule;`weekday`weekend;"the rules that produced them"]};

/ ---------------------------------------------------------------- every, against a brute force

/ Two venues' books across two minutes of 2026.09.17, quoted irregularly; no null side.
.qt.qetl.refprice.every_books:{[]
    s:2026.09.17D10:00:00;
    .qt.qetl.refprice.books (
        (`x;.qt.qetl.refprice.at[s;0.5];100f;102f);(`y;.qt.qetl.refprice.at[s;1];101f;103f);(`x;.qt.qetl.refprice.at[s;3];100.5;102.5);
        (`x;.qt.qetl.refprice.at[s;9];99f;101f);(`y;.qt.qetl.refprice.at[s;9];98f;100f);(`y;.qt.qetl.refprice.at[s;14];99f;101f);
        (`x;.qt.qetl.refprice.at[s;21];100f;102f);(`y;.qt.qetl.refprice.at[s;22];100.5;102.5);(`x;.qt.qetl.refprice.at[s;24];100.5;102.5);
        (`y;.qt.qetl.refprice.at[s;31];97f;99f);(`x;.qt.qetl.refprice.at[s;38];97.5;99.5);(`x;.qt.qetl.refprice.at[s;75];96f;98f))}

/ The best price across the venues at t by the plain definition: the highest bid and lowest ask of the latest book of each venue no older
/ than stale, and their mid; three nulls when no venue qualifies.
.qt.qetl.refprice.brute_best:{[b;venues;t;stale]
    bids:();
    asks:();
    k:0;
    while[k<count venues;
        r:select from b where venue=venues k, source_time<=t;
        if[count r; if[stale>=t-last r`source_time; bids,:last r`bid; asks,:last r`ask]];
        k+:1];
    $[count bids; (max bids;min asks;0.5*(max bids)+min asks); 3#0n]}

/ The instants of each mode over [from, to) by the plain definition. Events: the venues' book times. Grid: every multiple of the interval
/ from midnight. Throttled: the last book time in each interval of that grid.
.qt.qetl.refprice.brute_instants:{[b;venues;mode;iv;from_t;to_t]
    ev:asc distinct exec source_time from b where venue in venues, source_time>=from_t, source_time<to_t;
    if[mode=`events; :ev];
    midnight:`timestamp$`date$from_t;
    if[mode=`grid; :{[m;iv;f;t] ts:m+iv*til 1+("j"$t-m) div "j"$iv; ts where (ts>=f) and ts<t}[midnight;iv;from_t;to_t]];
    bucket:{[m;iv;x] m+iv*("j"$x-m) div "j"$iv}[midnight;iv] each ev;
    ev where bucket<>next bucket}

.qt.qetl.refprice.test_events_are_every_book_change_on_the_rules_venues:{[t]
    b:.qt.qetl.refprice.every_books[];
    f:2026.09.17D10:00:00;
    to:2026.09.17D10:01:30;
    .qetl.refprice.define[`ev_all;`sym`rules!(`BTC;.qt.qetl.refprice.rule[()!()])];
    r:.qt.qetl.refprice.over[`ev_all;b;f;to];
    want:.qt.qetl.refprice.brute_instants[b;`x`y;`events;0D;f;to];
    .qunit.assertEquals[r`source_time;want;"one row at each change of any venue's book, a time two venues share once"];
    px:{[b;t] last .qt.qetl.refprice.brute_best[b;`x`y;t;0D00:00:10]}[b] each want;
    .qunit.assertEquals[r`mid;px;"each the best price across the venues in force"];
    .qetl.refprice.define[`ev_x;`sym`rules!(`BTC;.qt.qetl.refprice.rule[`venues`method`stale!(`x;`best_top;0D00:00:10)])];
    rx:.qt.qetl.refprice.over[`ev_x;b;f;to];
    .qunit.assertEquals[rx`source_time;.qt.qetl.refprice.brute_instants[b;enlist `x;`events;0D;f;to];"a rule's venues are the changes that count"];
    .qunit.assertEquals[rx`mid;{[b;t] last .qt.qetl.refprice.brute_best[b;enlist `x;t;0D00:00:10]}[b] each rx`source_time;"and the prices are the venue's alone"]};

.qt.qetl.refprice.test_a_grid_is_the_clock_aligned_ticks_with_null_where_the_venues_are_stale:{[t]
    b:.qt.qetl.refprice.every_books[];
    f:2026.09.17D10:00:00;
    to:2026.09.17D10:01:30;
    .qetl.refprice.define[`grid;`sym`rules!(`BTC;.qt.qetl.refprice.rule[`every`stale!(0D00:00:10;0D00:00:07)])];
    r:.qt.qetl.refprice.over[`grid;b;f;to];
    want:.qt.qetl.refprice.brute_instants[b;`x`y;`grid;0D00:00:10;f;to];
    .qunit.assertEquals[r`source_time;want;"a row at every multiple of ten seconds from midnight, 9 of them in 90s"];
    px:{[b;t] last .qt.qetl.refprice.brute_best[b;`x`y;t;0D00:00:07]}[b] each want;
    .qunit.assertEquals[r`mid;px;"each the state at or before the tick"];
    .qunit.assertTrue[any null r`mid;"and the ticks after the last book have no price: the books are stale, and there is still a row"];
    .qunit.assertEquals[(r`source_time) where null r`mid;.qt.qetl.refprice.at[2026.09.17D10:00:00;0 50 60 70];"no book at 10:00:00, and from 10:00:50 the last (10:00:38) is more than seven seconds old; at 10:01:20 x has quoted again"]};

.qt.qetl.refprice.test_a_throttle_is_the_last_change_in_each_interval:{[t]
    b:.qt.qetl.refprice.every_books[];
    f:2026.09.17D10:00:00;
    to:2026.09.17D10:01:30;
    .qetl.refprice.define[`thr;`sym`rules!(`BTC;.qt.qetl.refprice.rule[`throttle`stale!(0D00:00:10;0D00:00:10)])];
    r:.qt.qetl.refprice.over[`thr;b;f;to];
    want:.qt.qetl.refprice.brute_instants[b;`x`y;`throttled;0D00:00:10;f;to];
    .qunit.assertEquals[r`source_time;want;"one row an interval that saw a change: its last"];
    .qunit.assertEquals[r`source_time;.qt.qetl.refprice.at[f;9 14 24 38 75];"changes at 0.5 1 3 9 | 14 | 21 22 24 | 31 38 | 75: the last of each of the five intervals that saw one"]};

.qt.qetl.refprice.test_a_throttled_range_cut_anywhere_is_the_same_rows:{[t]
    b:.qt.qetl.refprice.every_books[];
    f:2026.09.17D10:00:00;
    .qetl.refprice.define[`thr;`sym`rules!(`BTC;.qt.qetl.refprice.rule[`throttle`stale!(0D00:00:10;0D00:00:10)])];
    whole:.qt.qetl.refprice.over[`thr;b;f;f+0D00:01:30];
    / cut in the middle of an interval, the second piece read from the cut: no interval is split
    cut1:.qt.qetl.refprice.over[`thr;b;f;f+0D00:00:25];
    cut2:.qt.qetl.refprice.over[`thr;b;f+0D00:00:25;f+0D00:01:30];
    .qunit.assertEquals[cut1,cut2;whole;"a range cut at 10:00:25 gives the whole range's rows, the interval around the cut produced once"]};

.qt.qetl.refprice.test_each_rule_of_a_definition_has_its_own_every:{[t]
    b:.qt.qetl.refprice.every_books[];
    f:2026.09.17D10:00:00;
    / events until 10:00:30, then a grid of ten seconds, by time of day
    rules:.qt.qetl.refprice.rules (`rule_id`to`stale!(`early;10:00:30;0D00:00:10);`rule_id`from`every`stale!(`late;10:00:30;0D00:00:10;0D00:00:10));
    .qetl.refprice.define[`mixed;`sym`rules!(`BTC;rules)];
    r:.qt.qetl.refprice.over[`mixed;b;f;f+0D00:01:00];
    early:select from r where rule=`early;
    late:select from r where rule=`late;
    .qunit.assertEquals[early`source_time;.qt.qetl.refprice.brute_instants[b;`x`y;`events;0D;f;f+0D00:00:30];"events before the switch"];
    .qunit.assertEquals[late`source_time;.qt.qetl.refprice.at[f;30 40 50];"and the grid's ticks from it"]};

/ ---------------------------------------------------------------- missing data

/ A fallback given as a general list or a dictionary was read as no fallback, silently: the rule then priced null where its own venues were quiet.
.qt.qetl.refprice.test_a_fallback_that_is_a_general_list_or_a_dictionary_is_refused:{[t]
    rule:.qt.qetl.refprice.rule[`venues`every`stale!(`x;0D00:00:10;0D00:00:05)];
    .qunit.assertThrows[.qetl.refprice.define[`fb_general];`sym`rules!(`BTC;update fallback:enlist (`y;enlist `z) from rule);"*fallback must be a symbol or a list of sources*";"a general list"];
    .qunit.assertThrows[.qetl.refprice.define[`fb_dict];`sym`rules!(`BTC;update fallback:enlist (enlist `y)!enlist 1 from rule);"*fallback must be a symbol or a list of sources*";"a dictionary"];
    .qunit.assertEquals[.qetl.refprice.define[`fb_empty;`sym`rules!(`BTC;update fallback:enlist () from rule)];`fb_empty;"an empty one is still no fallback"]};

.qt.qetl.refprice.test_a_venue_without_a_recent_book_is_null_and_never_another_venues_price:{[t]
    / x quotes at 10:00:00 and nothing after; y quotes at 10:00:00 and 10:00:20
    s:2026.09.17D10:00:00;
    b:.qt.qetl.refprice.books ((`x;s;100f;102f);(`y;s;200f;202f);(`y;.qt.qetl.refprice.at[s;20];201f;203f));
    rule:.qt.qetl.refprice.rule[`venues`every`stale!(`x;0D00:00:10;0D00:00:05)];
    .qetl.refprice.define[`only_x;`sym`rules!(`BTC;rule)];
    r:.qt.qetl.refprice.over[`only_x;b;s;s+0D00:00:30];
    .qunit.assertEquals[r`mid;enlist[101f],2#0n;"x's own book at 10:00:00; then null - y is quoting, and is not x"];
    .qetl.refprice.define[`with_fallback;`sym`rules!(`BTC;update fallback:enlist `y from rule)];
    f:.qt.qetl.refprice.over[`with_fallback;b;s;s+0D00:00:30];
    .qunit.assertEquals[f`mid;101 0n 202f;"with y declared as the fallback: x while it quotes, y's price when x has none (10:00:10 y is stale too)"];
    w:.qt.qetl.refprice.rule[`venues`method`window`every`stale!(`x;`twap_mid;0D00:00:04;0D00:00:10;0D00:00:05)];
    .qetl.refprice.define[`only_x_twap;`sym`rules!(`BTC;w)];
    tw:.qt.qetl.refprice.over[`only_x_twap;b;s;s+0D00:00:30];
    .qunit.assertEquals[tw`mid;enlist[101f],2#0n;"a window method is the same: x's window price, then null, never y's"]};

.qt.qetl.refprice.test_a_window_method_over_no_books_is_a_null_price_at_every_instant:{[t]
    / a reader whose windows read answers with no rows: the price is three nulls per instant, never a borrowed one
    reader:enlist[`windows]!enlist {[spec;syms;times] ([] tid:`long$(); bid:`float$(); ask:`float$(); mid:`float$())};
    r:`rule_id`method`window`tau`stale`combine!(`r1;`twap_mid;0D00:00:02;0f;0D00:00:10;`median);
    d:`name`sym`clock!(`none;`BTC;`venue);
    .qunit.assertEquals[.qetl.refprice.window_price[reader;d;r;`all;2#`BTC;2#2026.09.17D10:00:00];([] bid:2#0n; ask:2#0n; mid:2#0n);"nulls, one row per instant"]}

/ ---------------------------------------------------------------- time zones

.qt.qetl.refprice.with_zones:{[f;args]
    had:.qetl.source.zone_table;
    hadn:.qetl.source.zone_names;
    .qetl.source.load_zone_table "lib/torq/config/tzinfo";
    r:@[f;args;{[e] `threw,e}];
    .qetl.source.zone_table:had;
    .qetl.source.zone_names:hadn;
    if[`threw~first r; 'last r];
    r}

.qt.qetl.refprice.test_the_rule_table_is_read_on_the_zones_wall_clock_dst_included:{[t]
    .qt.qetl.refprice.with_zones[{[x]
        rules:.qt.qetl.refprice.rules (`rule_id`to!(`day;17:00);`rule_id`from!(`evening;17:00));
        ny:`$"America/New_York";
        .qetl.refprice.define[`ny_ref;`sym`tz`rules!(`BTC;ny;rules)];
        d:.qetl.refprice.def `ny_ref;
        / 17:00 in New York is 22:00 UTC in winter (EST, UTC-5) and 21:00 UTC in summer (EDT, UTC-4)
        winter:.qetl.refprice.rule_at[d;2026.01.15D21:59:59 2026.01.15D22:00:00];
        summer:.qetl.refprice.rule_at[d;2026.07.15D20:59:59 2026.07.15D21:00:00];
        .qunit.assertEquals[winter;`day`evening;"winter: the evening begins at 22:00 UTC"];
        .qunit.assertEquals[summer;`day`evening;"summer: at 21:00 UTC"]};::]};

.qt.qetl.refprice.test_a_grid_restarts_at_each_local_midnight_and_a_dst_day_keeps_its_spacing:{[t]
    .qt.qetl.refprice.with_zones[{[x]
        ny:`$"America/New_York";
        / 2026.03.08 is the day clocks went forward in New York: it begins at 05:00 UTC and is 23 hours long, the next begins at 04:00 UTC
        ticks:.qetl.refprice.ticks[ny;0D06;2026.03.08D00:00:00;2026.03.09D12:00:00];
        .qunit.assertEquals[ticks;2026.03.08D05:00:00 2026.03.08D11:00:00 2026.03.08D17:00:00 2026.03.08D23:00:00 2026.03.09D04:00:00 2026.03.09D10:00:00;
            "six hours apart from each local midnight, the 23-hour day's last tick at 23:00 UTC and the next day's first at its own midnight"];
        .qunit.assertEquals[.qetl.refprice.floor_tick[ny;0D06;enlist 2026.03.09D09:59:59];enlist 2026.03.09D04:00:00;"the tick at or before an instant is on that local day's grid"];
        utc:.qetl.refprice.ticks[`UTC;0D00:15;2026.09.17D10:07:00;2026.09.17D11:00:00];
        .qunit.assertEquals[utc;2026.09.17D10:15:00 2026.09.17D10:30:00 2026.09.17D10:45:00;"in UTC the multiples of the interval from 00:00"]};::]};

/ ---------------------------------------------------------------- config_id

.qt.qetl.refprice.test_the_config_id_is_content_addressed:{[t]
    base:.qt.qetl.refprice.switch_rules[];
    a:.qetl.refprice.define[`cfg;`sym`rules!(`BTC;base)];
    id:(.qetl.refprice.def a)`config_id;
    .qetl.refprice.define[`cfg;`sym`rules!(`BTC;reverse base)];
    .qunit.assertEquals[(.qetl.refprice.def `cfg)`config_id;id;"the order the rules are declared in changes nothing, nor does declaring again"];
    .qunit.assertTrue[(string id) like "refprice_*";"the id names its kind"];
    wider:update window:0D00:00:03 from base where method=`twap_mid;
    .qetl.refprice.define[`cfg;`sym`rules!(`BTC;wider)];
    .qunit.assertTrue[((.qetl.refprice.def `cfg)`config_id)<>id;"a changed window is another id"];
    venues:.qt.qetl.refprice.rules (
        `rule_id`days`venues`method`window`every!(`weekend;`sat`sun;`binance_spot`venue_b;`twap_mid;0D00:00:02;0D00:00:01);
        `rule_id`days`method!(`weekday;`weekdays;`consolidated_micro));
    .qetl.refprice.define[`cfg;`sym`rules!(`BTC;venues)];
    .qunit.assertTrue[((.qetl.refprice.def `cfg)`config_id)<>id;"and a changed venue"];
    .qetl.refprice.define[`cfg2;`sym`rules!(`BTC;base)];
    .qunit.assertTrue[((.qetl.refprice.def `cfg2)`config_id)<>id;"and the name is part of it: two definitions never share an id"]};

/ #3319: PeachQ's asc left an `s# on a variant's empty or one-key params, the recorded text printed it, and
/ the demo's config_id differed by interpreter. The id below is the one KDB-X has always given it.
.qt.qetl.refprice.test_the_config_id_is_the_same_on_every_interpreter:{[t]
    d:.qetl.refprice.def .qetl.refprice.demo[];
    .qunit.assertEquals[d`config_id;`refprice_479e06ab74781092;"the demo's id"];
    eff:raze (.qetl.refprice.content d)`effective;
    .qunit.assertEquals[0;count ss[eff;"`s#"];"none at all"];
    p:(.qetl.reference.def first value d`variants)`params;
    .qunit.assertEquals[attr key p;`;"and the variant's params are not a step dictionary"]};

/ The effective variant is recorded as text: -3! cut it at the console width, so a change past the cut-off kept the id.
/ The default width is set while the ids are made, and the process's put back.
.qt.qetl.refprice.test_a_variant_changed_past_the_console_width_is_another_config_id:{[t]
    .qetl.refprice.define[`wide;`sym`rules!(`BTC;.qt.qetl.refprice.switch_rules[])];
    d:.qetl.refprice.def `wide;
    id:{.qetl.snapshot.id_of[`refprice;.qetl.refprice.content x]};
    v:d[`variants] `weekday;
    full:.qetl.reference.def v;
    cw:system "c";
    system "c 25 80";
    before:id d;
    same:(-3!full)~-3!@[full;`needs;:;`never`seen`column];
    .qetl.reference.variants[v]:enlist @[full;`needs;:;`never`seen`column];
    after:id d;
    system "c ",.Q.s1[cw 0]," ",.Q.s1 cw 1;
    .qunit.assertTrue[same;"-3! reads the two variants alike at the default width: they differ only past its cut"];
    .qunit.assertTrue[after<>before;"the effective variant is digested in full, so the changed one is another id"]};

/ ---------------------------------------------------------------- live and backfill

/ Run f . args with `market_data` standing in for the mapped table, and put the root back.
.qt.qetl.refprice.with_market:{[md;f;args]
    had:$[`market_data in key `.; (1b;get `market_data); (0b;::)];
    `market_data set md;
    r:.[f;args;{[e] `threw,e}];
    $[first had; `market_data set last had; ![`.;();0b;enlist `market_data]];
    if[`threw~first r; 'last r];
    r}

/ The ten minutes of 2026.09.19 (a Saturday) the equivalence test reads: two venues' books every few seconds.
.qt.qetl.refprice.sat_books:{[]
    system "S 3";
    n:400;
    t:2026.09.19D10:00:00+"n"$1000000*asc n?180000;
    / the touch is never crossed (every bid below every ask), so the consolidated price is a number at each instant
    px:100+0.1*"f"$n?3;
    ([] sym:n#`BTC; venue:n?`x`y; source_time:t; market:n#`crypto; bid:px; ask:px+1; clock:n#`venue;
        bid_prices:enlist each px; bid_sizes:enlist each 1+"f"$n?3; ask_prices:enlist each px+1; ask_sizes:enlist each 1+"f"$n?3)}

.qt.qetl.refprice.sat_rules:{[]
    .qt.qetl.refprice.rules (
        `rule_id`to`stale!(`events;10:01;0D00:00:20);
        `rule_id`from`to`method`window`every`stale!(`grid;10:01;10:02;`twap_mid;0D00:00:05;0D00:00:05;0D00:00:20);
        `rule_id`from`to`method`window`every`stale`params!(`ewma;10:02;10:02:30;`ewma_mid;0D00:00:10;0D00:00:05;0D00:00:20;enlist[`halflife]!enlist 0D00:00:03);
        `rule_id`from`method`throttle`stale!(`throttled;10:02:30;`consolidated_micro;0D00:00:10;0D00:00:20))}

.qt.qetl.refprice.test_the_memory_reader_the_hdb_reader_and_the_live_steps_give_the_same_rows:{[t]
    rows:.qt.qetl.refprice.sat_books[];
    .qetl.refprice.define[`eq_ref;`sym`rules!(`BTC;.qt.qetl.refprice.sat_rules[])];
    f:2026.09.19D10:00:00;
    to:2026.09.19D10:03:00;
    buffer:.qetl.mapped.arrange[.qt.qetl.refprice.order;rows];
    mem:.qetl.refprice.rows[`eq_ref;.qetl.refprice.memory buffer;f;to];
    hdb:.qt.qetl.refprice.with_market[.qt.support.stand_in_market_data rows;{[f;to] .qetl.refprice.rows[`eq_ref;.qetl.refprice.hdb {value x};f;to]};(f;to)];
    .qunit.assertEquals[distinct mem`rule;`events`grid`ewma`throttled;"every rule produced rows"];
    .qunit.assertTrue[all not null (select from mem where rule=`throttled)`mid;"the consolidated rule priced every instant it produced: the books never cross"];
    .qunit.assertTrue[100<count mem;"enough of them to mean something: ",string count mem];
    .qunit.assertEquals[hdb;mem;"the HDB's reader, over mapped partitions, gives the memory reader's rows"];
    / live: the same books in three batches, final through 10:01:00, 10:02:00 and 10:03:00
    cols_:.qetl.refprice.columns `eq_ref;
    st:.qetl.refprice.live.start[`eq_ref;f;.qetl.mapped.arrange[.qt.qetl.refprice.order;0#cols_#rows]];
    cuts:2026.09.19D10:01:00 2026.09.19D10:02:00 2026.09.19D10:03:00;
    got:0#mem;
    since:f;
    k:0;
    while[k<3;
        st:.qetl.refprice.live.add[st;cols_#select from rows where source_time>=since, source_time<cuts k];
        res:.qetl.refprice.live.step[st;cuts k];
        st:res`state;
        got,:res`rows;
        since:cuts k;
        k+:1];
    .qunit.assertEquals[got;mem;"the live steps, a batch of books at a time, give the same rows"]};

.qt.qetl.refprice.test_a_live_step_never_produces_an_instant_twice_and_holds_a_throttled_interval_back:{[t]
    b:.qt.qetl.refprice.every_books[];
    f:2026.09.17D10:00:00;
    .qetl.refprice.define[`thr;`sym`rules!(`BTC;.qt.qetl.refprice.rule[`throttle`stale!(0D00:00:10;0D00:00:10)])];
    cols_:.qetl.refprice.columns `thr;
    st:.qetl.refprice.live.start[`thr;f;.qetl.mapped.arrange[.qt.qetl.refprice.order;0#cols_#b]];
    st:.qetl.refprice.live.add[st;cols_#b];
    a:.qetl.refprice.live.step[st;f+0D00:00:25];
    / 10:00:25 is inside [20,30): that interval has not ended, so only [0,10) and [10,20) are produced
    .qunit.assertEquals[a[`rows]`source_time;.qt.qetl.refprice.at[f;9 14];"the intervals that have ended: the last change in [0,10) and in [10,20)"];
    / the next step, through 10:00:35, produces [20,30) and nothing it produced before
    c:.qetl.refprice.live.step[a`state;f+0D00:00:35];
    .qunit.assertEquals[c[`rows]`source_time;enlist .qt.qetl.refprice.at[f;24];"[20,30) now: its last change is 24"];
    d:.qetl.refprice.live.step[c`state;f+0D00:00:35];
    .qunit.assertEquals[count d`rows;0;"a step to an instant already reached produces nothing"]};

/ A stale of 0Wn (a rule with no staleness limit) is a reach without limit: the sum wrapped to a negative span and the live
/ buffer was trimmed of the very books the backfill reader still prices from. It is trimmed now to the finite reach, keeping each
/ key's newest older book - the buffer stays flat, and the prices are the untrimmed reader's.
.qt.qetl.refprice.test_an_unlimited_staleness_is_an_unlimited_reach_and_the_live_buffer_stays_flat_and_right:{[t]
    s:2026.09.17D10:00:00;
    .qetl.refprice.define[`unl;`sym`rules!(`BTC;.qt.qetl.refprice.rule[`method`stale!(`best_top;0Wn)])];
    .qunit.assertEquals[.qetl.refprice.reach `unl;0Wn;"no staleness limit: no limit to the reach"];
    old:((`x;s-1D;100f;102f);(`y;s-2D;110f;112f));
    new:{[s;i] (`x;s+i*0D00:01;100f+i;102f+i)}[s] each 1+til 40;
    b:.qt.qetl.refprice.books old,new;
    cols_:.qetl.refprice.columns `unl;
    st:.qetl.refprice.live.start[`unl;s-3D;.qetl.mapped.arrange[.qt.qetl.refprice.order;0#cols_#b]];
    st:.qetl.refprice.live.add[st;cols_#select from b where source_time<=s];
    rows:();
    i:0;
    while[i<40;
        i+:1;
        st:.qetl.refprice.live.add[st;cols_#select from b where source_time>s+(i-1)*0D00:01, source_time<=s+i*0D00:01];
        o:.qetl.refprice.live.step[st;s+i*0D00:01+0D00:00:30];
        rows,:enlist o`rows; st:o`state];
    .qunit.assertTrue[(count st`buffer)<5;"the buffer stays flat: the newest book of each key and the few within the finite reach"];
    mem:.qt.qetl.refprice.over[`unl;b;s-3D;s+41*0D00:01];
    got:raze rows;
    .qunit.assertEquals[select source_time, mid from got where source_time>s;select source_time, mid from mem where source_time>s;"and the prices are the untrimmed answer, the old venue's book included"]};

/ The books of the two-sided test: random x books (a third one-sided), y's three older ones; (all; the older books; y0).
.qt.qetl.refprice.two_sided_books:{[s]
    n:1080;
    px:100f+n?10f;
    bid:@[px;where 0.3>n?1f;:;0nf];
    ask:@[px+1f;where 0.3>(n?1f)&0.5;:;0nf];
    xs:flip (n#`x;s+0D00:00:10*1+til n;bid;ask);
    / y quotes only before the window: its price is always an older book. y1 is the newer two-sided one, y2 the one-sided newest
    y1:(`y;(s-2D)+0D01;110f;112f);
    y0:(`y;s-2D;120f;122f);
    y2:(`y;(s-2D)+0D02;130f;0nf);
    old:(`x;s-1D;100f;102f);
    all_:.qt.qetl.refprice.books (old;y1;y2),xs;
    first_:.qt.qetl.refprice.books (old;y1;y2);
    (all_;first_;y0)}

/ The books the buffer keeps older than its reach are each key's newest by TIME and by side shape: a variant that matches `two_sided`
/ must still find a two-sided one when the newest older book is one-sided, and a late-arriving older book must not hide a newer one.
/ Three hours of random books, a third of them one-sided, against the untrimmed reader.
.qt.qetl.refprice.test_the_trimmed_buffer_prices_a_two_sided_variant_like_the_untrimmed_reader:{[t]
    system "S 7";
    s:2026.09.17D10:00:00;
    .qetl.reference.register[`refprice_test_two;`venues`stale`offset`transform`combine`match!(`all;`spec;0D;`top;`best;enlist[`two_sided]!enlist 1b)];
    .qetl.refprice.define[`two;`sym`rules!(`BTC;.qt.qetl.refprice.rule[`method`stale`every!(`refprice_test_two;0Wn;0D00:01:00)])];
    b:.qt.qetl.refprice.two_sided_books s;
    all_:b 0; first_:b 1; y0:b 2;
    cols_:.qetl.refprice.columns `two;
    st:.qetl.refprice.live.start[`two;s-3D;.qetl.mapped.arrange[.qt.qetl.refprice.order;0#cols_#all_]];
    / y0 arrives LAST though it is the oldest: arrival order must not decide
    st:.qetl.refprice.live.add[st;cols_#first_];
    rows:(); i:0;
    while[i<36;
        i+:1;
        lo:s+(i-1)*0D00:05; hi:s+i*0D00:05;
        got_:select from all_ where source_time>=lo, source_time<hi, venue=`x;
        got_:got_ (neg c)?c:count got_;
        if[i=30; got_:got_,.qt.qetl.refprice.books enlist y0];
        st:.qetl.refprice.live.add[st;cols_#got_];
        o:.qetl.refprice.live.step[st;hi];
        rows,:enlist o`rows; st:o`state;
        if[i>2; .qunit.assertTrue[(count st`buffer)<80;"the buffer stays flat (a batch and the kept older books, not the 1000 books of the window)"]]];
    mem:.qt.qetl.refprice.over[`two;.qetl.mapped.arrange[.qt.qetl.refprice.order;all_,.qt.qetl.refprice.books enlist y0];s-3D;s+0D03];
    got:raze rows;
    .qunit.assertTrue[0<count got;"it priced"];
    .qunit.assertEquals[select source_time, mid from got where source_time>=s;select source_time, mid from mem where source_time>=s, source_time<s+0D03;"the untrimmed reader's prices"]};

/ ---------------------------------------------------------------- #3146

/ REF-7: a variant with an offset prices an instant from the books before it moved earlier, so the live buffer must keep them: the
/ reach is the offset more, and the live steps give the memory reader's rows.
.qt.qetl.refprice.test_the_live_reach_holds_a_variants_offset_and_the_live_rows_are_the_backfills:{[t]
    s:2026.09.17D10:00:00;
    at:.qt.qetl.refprice.at[s];
    .qetl.reference.register[`refprice_test_lagged;`venues`stale`offset`transform`combine!(`all;`spec;0D00:00:30;`top;`best)];
    rule:.qt.qetl.refprice.rule[`venues`method`every`stale`fallback!(`x;`refprice_test_lagged;0D00:00:05;0D00:00:10;`y)];
    .qetl.refprice.define[`lag;`sym`rules!(`BTC;rule)];
    .qunit.assertEquals[.qetl.refprice.reach `lag;0D00:00:40;"the staleness and the offset of the variant (the fallback's included)"];
    b:.qt.qetl.refprice.books ((`x;s;100f;102f);(`x;at 38;110f;112f));
    mem:.qt.qetl.refprice.over[`lag;b;s;at 40];
    cols_:.qetl.refprice.columns `lag;
    st:.qetl.refprice.live.start[`lag;s;.qetl.mapped.arrange[.qt.qetl.refprice.order;0#cols_#b]];
    st:.qetl.refprice.live.add[st;cols_#select from b where source_time<at 20];
    o1:.qetl.refprice.live.step[st;at 20];
    st:.qetl.refprice.live.add[o1`state;cols_#select from b where source_time>=at 20];
    o2:.qetl.refprice.live.step[st;at 40];
    .qunit.assertEquals[(mem`source_time) where not null mem`mid;at 30 35;"the book of 10:00:00 is in force 30 seconds later"];
    .qunit.assertEquals[(o1`rows),o2`rows;mem;"and the live steps keep it, so they give the same rows"]}

/ REF-8: a definition reads one clock, part of its config_id; books only on another clock are refused, not priced as null.
.qt.qetl.refprice.test_a_definition_reads_one_clock_and_books_only_on_another_are_refused:{[t]
    s:2026.09.17D10:00:00;
    at:.qt.qetl.refprice.at[s];
    b:update clock:`receipt from .qt.qetl.refprice.books ((`x;s;100f;102f);(`x;at 1;101f;103f));
    rule:.qt.qetl.refprice.rule[()!()];
    .qetl.refprice.define[`on_venue;`sym`rules!(`BTC;rule)];
    msg:"refprice: on_venue: r1 found books of BTC on another clock but none on its clock venue*";
    .qunit.assertThrows[.qt.qetl.refprice.over[`on_venue;b;s];at 5;msg;"events over receipt-clock books, on the venue clock"];
    .qetl.refprice.define[`on_venue;`sym`rules!(`BTC;update every:0D00:00:01 from rule)];
    .qunit.assertThrows[.qt.qetl.refprice.over[`on_venue;b;s];at 5;msg;"a grid of a variant"];
    .qetl.refprice.define[`on_venue;`sym`rules!(`BTC;update every:0D00:00:01, method:`twap_mid, window:0D00:00:01 from rule)];
    .qunit.assertThrows[.qt.qetl.refprice.over[`on_venue;b;s];at 5;msg;"and a grid of a window method"];
    .qetl.refprice.define[`on_receipt;`sym`clock`rules!(`BTC;`receipt;rule)];
    r:.qt.qetl.refprice.over[`on_receipt;b;s;at 5];
    .qunit.assertEquals[r`mid;101 102f;"declared on the receipt clock, the same books are priced"];
    .qetl.refprice.define[`clk;`sym`rules!(`BTC;rule)];
    v:(.qetl.refprice.def `clk)`config_id;
    .qetl.refprice.define[`clk;`sym`clock`rules!(`BTC;`receipt;rule)];
    .qunit.assertTrue[v<>(.qetl.refprice.def `clk)`config_id;"the clock is part of the config_id"];
    .qunit.assertThrows[.qetl.refprice.define[`clk];`sym`clock`rules!(`BTC;`unknown;rule);"refprice: clk: clock must be one of venue, receipt, not `unknown";"a clock that is not a plant clock"]}

/ The refusal is the instrument's, not the window's: a clock whose only venue is quiet for a window has no price there, as any quiet window,
/ and the window gives what that stretch of a longer one gives. A clock no book of the instrument was ever on is still refused.
.qt.qetl.refprice.test_a_quiet_clock_in_one_window_is_no_refusal_while_a_clock_never_matched_is:{[t]
    s:2026.09.17D10:00:00;
    at:.qt.qetl.refprice.at[s];
    b:.qt.qetl.refprice.books ((`x;s;99f;101f);(`x;at 40;100f;102f);(`y;at 50;101f;103f));
    b:update clock:`receipt from b where source_time>=at 40;
    rule:.qt.qetl.refprice.rule[()!()];
    msgs:("events";"a grid of a variant";"a grid of a window method");
    defs:(rule;update every:0D00:00:01 from rule;update every:0D00:00:01, method:`twap_mid, window:0D00:00:01 from rule);
    {[s;at;b;msg;rule]
        .qetl.refprice.define[`quiet;`sym`rules!(`BTC;rule)];
        whole:.qt.qetl.refprice.over[`quiet;b;s;at 90];
        halves:(.qt.qetl.refprice.over[`quiet;b;s;at 30]),.qt.qetl.refprice.over[`quiet;b;at 30;at 90];
        .qunit.assertEquals[halves;whole;"the same rows as one window, for ",msg];
        .qunit.assertEquals[count .qt.qetl.refprice.over[`quiet;b;at 30;at 90];0 + count select from whole where source_time>=at 30;"and none made up where the clock is quiet: ",msg]}[s;at;b]'[msgs;defs];
    / and before its first book on the clock is no refusal either: the clock is in the data, later
    later:.qt.qetl.refprice.books ((`y;at 1;100f;102f);(`x;at 60;99f;101f));
    later:update clock:`receipt from later where source_time<at 60;
    .qetl.refprice.define[`quiet;`sym`rules!(`BTC;rule)];
    .qunit.assertEquals[count .qt.qetl.refprice.over[`quiet;later;s;at 30];0;"a window before the clock's first book has no price, not a refusal"];
    .qunit.assertEquals[(.qt.qetl.refprice.over[`quiet;later;s;at 90])`source_time;enlist at 60;"and the longer window prices from the first book"];
    .qetl.refprice.define[`never;`sym`rules!(`BTC;rule)];
    r:update clock:`receipt from .qt.qetl.refprice.books ((`x;s;100f;102f);(`x;at 1;101f;103f));
    .qunit.assertThrows[.qt.qetl.refprice.over[`never;r;s];at 5;"refprice: never: r1 found books of BTC on another clock but none on its clock venue*";"a clock that matched nothing is refused"]}

/ REF-9: a window rule reads only the books on the definition's clock: a venue on another clock never enters its window.
.qt.qetl.refprice.test_a_window_rule_reads_only_books_on_the_definitions_clock:{[t]
    s:2026.09.17D10:00:00;
    at:.qt.qetl.refprice.at[s];
    b:.qt.qetl.refprice.books ((`x;s;100f;102f);(`y;s;200f;202f));
    b:update clock:`receipt from b where venue=`y;
    rule:.qt.qetl.refprice.rule[`method`window`every!(`twap_mid;0D00:00:01;0D00:00:01)];
    .qetl.refprice.define[`win_clock;`sym`rules!(`BTC;rule)];
    .qunit.assertEquals[(.qt.qetl.refprice.over[`win_clock;b;s;at 2])`mid;101 101f;"venue x alone: y's receipt-clock book is not in the window"];
    .qetl.refprice.define[`win_clock;`sym`clock`rules!(`BTC;`receipt;rule)];
    .qunit.assertEquals[(.qt.qetl.refprice.over[`win_clock;b;s;at 2])`mid;201 201f;"and on the receipt clock, y alone"]}

/ REF-10: where the clocks spring forward at midnight (America/Havana, 2026.03.08 00:00 -> 01:00) local 00:00 never happens; the
/ day begins at the first instant of its date, and where they fall back at midnight (2026.11.01 01:00 -> 00:00), at the first 00:00.
.qt.qetl.refprice.test_a_day_begins_at_the_first_instant_of_its_date_when_the_clocks_change_at_midnight:{[t]
    .qt.qetl.refprice.with_zones[{[x]
        h:`$"America/Havana";
        .qunit.assertEquals[.qetl.refprice.midnights[h;2026.03.07 2026.03.08 2026.03.09 2026.11.01 2026.11.02];
            2026.03.07D05:00:00 2026.03.08D05:00:00 2026.03.09D04:00:00 2026.11.01D04:00:00 2026.11.02D05:00:00;
            "2026.03.08 begins at the transition (local 01:00), 2026.11.01 at its first 00:00 (UTC-4)"];
        .qunit.assertEquals[.qetl.refprice.ticks[h;0D06;2026.03.07D12:00:00;2026.03.09D06:00:00];
            2026.03.07D17:00:00 2026.03.07D23:00:00 2026.03.08D05:00:00 2026.03.08D11:00:00 2026.03.08D17:00:00 2026.03.08D23:00:00 2026.03.09D04:00:00;
            "the day before and the 23-hour day each run to the next one's start"];
        .qunit.assertEquals[.qetl.refprice.floor_tick[h;0D01;enlist 2026.03.08D16:30:00];enlist 2026.03.08D16:00:00;"an instant on the day of the change"];
        .qetl.refprice.define[`hav;`sym`tz`rules!(`BTC;h;.qt.qetl.refprice.rule[enlist[`every]!enlist 0D01])];
        r:.qt.qetl.refprice.over[`hav;.qt.qetl.refprice.books enlist (`x;2026.03.08D12:00:00;100f;102f);2026.03.08D12:00:00;2026.03.08D18:00:00];
        .qunit.assertEquals[count r;6;"a definition in the zone produces its grid over the day"]};::]}

/ REF-11: on every book change, a fallback venue's change is an instant only where the rule's own venues give no price.
.qt.qetl.refprice.test_a_fallbacks_change_is_an_event_only_where_the_venues_give_no_price:{[t]
    s:2026.09.17D10:00:00;
    at:.qt.qetl.refprice.at[s];
    b:.qt.qetl.refprice.books ((`x;s;100f;102f);(`y;at 1;200f;202f);(`y;at 2;201f;203f);(`y;at 12;202f;204f));
    .qetl.refprice.define[`fb;`sym`rules!(`BTC;.qt.qetl.refprice.rule[`venues`stale`fallback!(`x;0D00:00:10;`y)])];
    r:.qt.qetl.refprice.over[`fb;b;s;at 20];
    .qunit.assertEquals[r`source_time;at 0 12;"x's change, and y's at 10:00:12 when x is stale - not y's while x set the price"];
    .qunit.assertEquals[r`mid;101 203f;"each priced by the rule"]}

/ REF-12: two rules or more name each one: a default rule_id by position would follow the order the rules were written in.
.qt.qetl.refprice.test_two_rules_or_more_need_a_rule_id:{[t]
    two:delete rule_id from .qt.qetl.refprice.switch_rules[];
    .qunit.assertThrows[.qetl.refprice.define[`unnamed];`sym`rules!(`BTC;two);"refprice: unnamed: a definition of 2 rules names each one by rule_id*";"two rules without rule_id"];
    .qetl.refprice.define[`one;`sym`rules!(`BTC;delete rule_id from .qt.qetl.refprice.rule[()!()])];
    .qunit.assertEquals[((.qetl.refprice.def `one)`rules)`rule_id;enlist `r1;"one rule may leave it out"]}
