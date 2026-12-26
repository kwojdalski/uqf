/ test_mapped_books.q - top-of-book reads against mapped market_data (src/etl/core/mapped_books.q, .qetl.mapped, #2288).
/ .
/ A markout's as-of join runs against the memory-mapped partitions and never copies them. This file holds the module
/ to what that needs and no more: the order it demands of a table and refuses without, the runs it finds by
/ galloping, the aj against a table's own columns, the books `tob_at` returns for a set of probes - equal to a brute-force
/ aj over the whole market, across midnight and across sources - the row numbers a depth read goes through, and the
/ newest book of a market. The partitions are stood in for by an in-memory table with a `date` column, which is what
/ `select ... where date=d` reads; what the real mapping costs in heap is test_mapped_heap.q's.


/ market_data as an HDB would hold it: sorted by sym, venue, source_time, with date and rid.
/ @param n rows
/ @param seed the random seed
.qt.qetl.mapped.market:{[n;seed]
    system "S ",string seed;
    syms:`EURUSD`GBPUSD`USDJPY;
    srcs:`a`b`c;
    t:2026.09.15D00:00:00.000000000+n?259200000000000;
    rows:([] sym:n?syms; venue:n?srcs; source_time:t; market:n#`fx;
        bid:{?[x<0.1;0n;1+x]} n?1f; ask:{?[x<0.1;0n;2+x]} n?1f; clock:n#`venue);
    .qt.support.stand_in_market_data rows}

/ Run f . args with `market_data` standing in for the mapped table, and put the root back.
.qt.qetl.mapped.with_market:{[md;f;args]
    had:$[`market_data in key `.; (1b;get `market_data); (0b;::)];
    `market_data set md;
    r:.[f;args;{[e] `threw,e}];
    $[first had; `market_data set last had; ![`.;();0b;enlist `market_data]];
    if[`threw~first r; 'last r];
    r}

/ --- the order a table must be in ---------------------------------------------------------------------

.qt.qetl.mapped.test_an_arranged_table_is_accepted_and_returned_as_it_is:{[t]
    tob:.qetl.mapped.arrange[`market_data] select sym, venue, source_time, bid, ask, clock from .qt.qetl.mapped.market[200;1];
    .qunit.assertEquals[.qetl.mapped.arranged[`market_data] tob;"";"sorted by sym, venue, source_time with p# on sym"];
    .qunit.assertTrue[tob~.qetl.mapped.require_arranged[`probe;`market_data;tob];"returned unchanged: the check copies nothing"];
    .qunit.assertEquals[attr tob`sym;`p;"arrange puts p# on sym"];
    .qunit.assertEquals[.qetl.mapped.arranged[`market_data] 0#tob;"";"an empty table has no order to break"]};

.qt.qetl.mapped.test_a_table_out_of_order_or_without_the_attribute_is_refused_by_name:{[t]
    tob:.qetl.mapped.arrange[`market_data] select sym, venue, source_time, bid, ask, clock from .qt.qetl.mapped.market[200;2];
    .qunit.assertEquals[.qetl.mapped.arranged[`market_data] update `#sym from tob;"sym carries no p# attribute";"p# is part of the contract"];
    / sorted by sym alone (so p# is true of it) but with each sym's rows in reverse: source and source_time out of order
    rev:update `p#sym from `sym xasc reverse tob;
    .qunit.assertTrue[(.qetl.mapped.arranged[`market_data] rev) like "not ascending*";"source_time out of order inside a (sym, venue)"];
    .qunit.assertEquals[.qetl.mapped.arranged[`market_data] select sym, venue from tob;"lacks source_time";"a column the join keys on"];
    .qunit.assertThrows[{.qetl.mapped.require_arranged[`probe;`market_data;x]};update `#sym from tob;"probe: input is not arranged for an as-of join*";"and the core says so by name"];
    .qunit.assertTrue[(@[{.qetl.mapped.require_arranged[`probe;`market_data;x]};update `#sym from tob;{[e] e}]) like "*sym carries no p# attribute*";"and why"]};

.qt.qetl.mapped.test_a_big_table_is_judged_by_its_attribute_and_sampled_neighbours:{[t]
    keep:.qetl.mapped.full_check_rows;
    `.qetl.mapped.full_check_rows set 10;
    tob:.qetl.mapped.arrange[`market_data] select sym, venue, source_time, bid, ask, clock from .qt.qetl.mapped.market[500;3];
    ok:.qetl.mapped.arranged[`market_data] tob;
    / every adjacent pair out of order: any sample finds one
    rev:update `p#sym from reverse tob;
    bad:.qetl.mapped.arranged[`market_data] rev;
    `.qetl.mapped.full_check_rows set keep;
    .qunit.assertEquals[ok;"";"a sorted table passes a sampled check"];
    .qunit.assertTrue[bad like "not ascending*";"and a table in the wrong order does not"]};

/ #3102: inside a checking scope a table found arranged is remembered, a table that is not is still refused, and the scope closes
.qt.qetl.mapped.test_checking_remembers_an_arranged_table_and_never_a_refusal:{[t]
    good:.qetl.mapped.arrange[`market_data] select sym, venue, source_time, bid, ask, clock from .qt.qetl.mapped.market[200;8];
    bad:@[`sym xasc `source_time xdesc good;`sym;`p#];
    r:.qetl.mapped.checking[{[g;b;u]
        a:.qetl.mapped.arranged[`market_data;g];
        n1:count .qetl.mapped.checked;
        a2:.qetl.mapped.arranged[`market_data;g];
        n2:count .qetl.mapped.checked;
        w:.qetl.mapped.arranged[`market_data;b];
        (a;a2;n1;n2;count w;count .qetl.mapped.checked)}[good;bad]];
    .qunit.assertEquals[r 0 1;("";"");"an arranged table passes, twice"];
    .qunit.assertEquals[r 2 3;1 1;"and is remembered once"];
    .qunit.assertTrue[r[4]>0;"a table out of order is refused inside the scope"];
    .qunit.assertEquals[r 5;1;"and a refusal is not remembered"];
    .qunit.assertTrue[(::)~.qetl.mapped.checked;"the scope is closed on the way out"];
    e:@[.qetl.mapped.checking;{[u] 'boom};{[e] e}];
    .qunit.assertEquals[(e;(::)~.qetl.mapped.checked);("boom";1b);"an error passes through and closes it"]};

/ --- runs ----------------------------------------------------------------------------------------------

.qt.qetl.mapped.test_runs_are_found_by_galloping_and_hold_every_row_once:{[t]
    tob:.qetl.mapped.arrange[`market_data] select sym, venue, source_time, bid, ask, clock from .qt.qetl.mapped.market[400;4];
    r:.qetl.mapped.runs[`market_data;tob;`];
    .qunit.assertEquals[sum r[`hi]-r`lo;count tob;"the runs partition the table"];
    .qunit.assertEquals[r`lo;0,-1_r`hi;"each run begins where the last ended"];
    .qunit.assertEquals[{[tob;lo;hi] 1=count distinct (tob`venue) lo+til hi-lo}[tob]'[r`lo;r`hi];(count r)#1b;"one source in each, and each (sym; venue) once"];
    .qunit.assertEquals[count r;count distinct select sym, venue from tob;"as many runs as (sym; venue) pairs"];
    s:.qetl.mapped.keys_for[`market_data;tob;enlist `GBPUSD];
    .qunit.assertEquals[asc exec venue from s;asc exec distinct venue from tob where sym=`GBPUSD;"the sources of one sym"];
    .qunit.assertEquals[count .qetl.mapped.keys_for[`market_data;tob;enlist `NOPE];0;"a sym with no book has no sources"];
    .qunit.assertEquals[count .qetl.mapped.runs[`market_data;0#tob;`];0;"nor does an empty table have runs"]};

/ --- the as-of join ---------------------------------------------------------------------------------------

.qt.qetl.mapped.test_asof_is_an_aj_against_the_tables_own_columns:{[t]
    tob:.qetl.mapped.arrange[`market_data] select sym, venue, source_time, bid, ask, clock from .qt.qetl.mapped.market[600;5];
    p:([] sym:6#`EURUSD`GBPUSD; venue:6#`a`b; source_time:2026.09.16D00:00:00+(0D06*til 6));
    got:.qetl.mapped.asof[`market_data;tob;p];
    ref:aj[`sym`venue`source_time;p;select sym, venue, source_time, quoted:source_time, bid, ask, clock from tob];
    .qunit.assertEquals[got;ref;"the probe's instant is kept; the matched book's own time comes back as quoted"];
    .qunit.assertTrue[all (got`quoted)<=got`source_time;"never a book from after the instant"]};

/ --- the books a set of probes is priced against -------------------------------------------------------

/ The books by brute force: every book of the market, as-of joined in one go with the probes by (sym; venue).
.qt.qetl.mapped.brute:{[md;probes;read_from]
    all_md:`sym`venue`source_time xasc select sym, venue, source_time, quoted:source_time, bid, ask, clock, rid, date from md;
    sp:exec distinct venue by sym from all_md;
    f:ungroup update venue:sp sym from update source_time:time from probes;
    j:aj[`sym`venue`source_time;f;all_md];
    j:select from j where not null quoted, quoted>=read_from;
    `sym`venue`source_time xasc select distinct sym, venue, source_time:quoted, bid, ask, clock, rid, date from j}

.qt.qetl.mapped.test_tob_at_returns_the_books_a_brute_force_aj_finds_and_only_those:{[t]
    md:.qt.qetl.mapped.market[900;6];
    p:distinct ([] sym:60?`EURUSD`GBPUSD`USDJPY; time:2026.09.15D00:00:00+60?259200000000000);
    rf:2026.09.14D00:00:00;
    got:.qt.qetl.mapped.with_market[md;{[p;rf] .qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`venue`source_time;p;rf;1;`all)};(p;rf)];
    ref:.qt.qetl.mapped.brute[md;p;rf];
    .qunit.assertEquals[`sym`venue`source_time xasc select sym, venue, source_time, bid, ask, clock, rid, date from got;ref;"the same books, row for row, as aj over the whole market"];
    .qunit.assertEquals[.qetl.mapped.arranged[`market_data] got;"";"and it comes back arranged, ready for the core"];
    .qunit.assertTrue[(count got)<count md;"far fewer rows than the market holds"]};

.qt.qetl.mapped.test_a_book_before_midnight_prices_an_instant_after_it:{[t]
    / EURUSD on a quotes at 23:59:50 on the 15th and nothing again until the 17th: the 16th's probe is priced by the 15th's book
    md:.qt.support.stand_in_market_data ([] sym:`EURUSD`EURUSD; venue:`a`a; source_time:2026.09.15D23:59:50 2026.09.17D12:00:00; market:`fx`fx; bid:1.1 1.3; ask:1.2 1.4; clock:`venue`venue);
    p:([] sym:`EURUSD`EURUSD`EURUSD; time:2026.09.16D00:00:05 2026.09.16D12:00:00 2026.09.17D12:00:01);
    got:.qt.qetl.mapped.with_market[md;{[p] .qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`venue`source_time;p;2026.09.15D00:00:00;1;`all)};enlist p];
    .qunit.assertEquals[got`source_time;2026.09.15D23:59:50 2026.09.17D12:00:00;"the 16th's instants take the 15th's last book; the 17th's takes its own"];
    .qunit.assertEquals[got`bid;1.1 1.3;"with their own sides"];
    none:.qt.qetl.mapped.with_market[md;{[p] .qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`venue`source_time;p;2026.09.16D00:00:00;1;`all)};enlist p];
    .qunit.assertEquals[none`source_time;enlist 2026.09.17D12:00:00;"a book older than read_from is not a reference"]};

.qt.qetl.mapped.test_the_venue_set_narrows_the_books_and_no_probe_is_no_read:{[t]
    md:.qt.qetl.mapped.market[300;7];
    p:([] sym:enlist `EURUSD; time:enlist 2026.09.16D12:00:00);
    only:.qt.qetl.mapped.with_market[md;{[p] .qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`venue`source_time;p;2026.09.14D00:00:00;1;enlist `b)};enlist p];
    .qunit.assertEquals[asc distinct only`venue;enlist `b;"only the declared venues"];
    nothing:.qt.qetl.mapped.with_market[md;{[u] .qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`venue`source_time;0#([] sym:`symbol$(); time:`timestamp$());2026.09.14D00:00:00;1;`all)};enlist 0b];
    .qunit.assertEquals[(count nothing;cols nothing);(0;`sym`venue`source_time`bid`ask`clock`rid`date);"no probes, no books, and the shape the caller expects"]};

.qt.qetl.mapped.test_probes_are_each_leg_at_the_execution_and_every_horizon:{[t]
    p:.qetl.mapped.probes[(`EURUSD`EURPLN;enlist `EURUSD;`symbol$());2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:05;-0D00:00:01 0D00:00:10];
    .qunit.assertEquals[count p;6;"EURUSD and EURPLN, each at 10:00:00, 09:59:59 and 10:00:10: the second execution shares the first's instants, and the leg-less third asks for none"];
    .qunit.assertEquals[asc exec distinct time from p where sym=`EURPLN;asc 2026.09.17D09:59:59 2026.09.17D10:00:00 2026.09.17D10:00:10;"each leg is priced at the execution and at each horizon from it"];
    .qunit.assertEquals[count .qetl.mapped.probes[enlist `symbol$();enlist 2026.09.17D10:00:00;enlist 0D00:00:01];0;"an execution no route prices asks for nothing"]};

/ --- depth, through the row number --------------------------------------------------------------------------

.qt.qetl.mapped.test_depth_is_read_through_the_row_number_and_only_for_the_matched_rows:{[t]
    / market_data with ladders, the flat top being their first level, as a real partition has them
    flat:update bid:1+(0.001*i), ask:2+(0.001*i) from .qt.qetl.mapped.market[200;8];
    md:.qt.support.stand_in_market_data update bid_prices:{x,x-0.001 0.002}each bid, ask_prices:{x,x+0.001 0.002}each ask from flat;
    p:([] sym:`EURUSD`GBPUSD; time:2026.09.16D12:00:00 2026.09.17D12:00:00);
    r:.qt.qetl.mapped.with_market[md;{[p]
        b:.qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`venue`source_time;p;2026.09.14D00:00:00;1;`all);
        .qetl.mapped.depth_at`books`cols!(b;`bid_prices`ask_prices)};enlist p];
    .qunit.assertTrue[0<count r;"books matched"];
    .qunit.assertEquals[first each r`bid_prices;r`bid;"the first level of the depth read at the rid is the flat bid the aj returned"];
    .qunit.assertEquals[count each r`ask_prices;(count r)#3;"all three levels, of those rows only"];
    .qunit.assertTrue[(count r)<count md;"and not the day's"];
    wrong:.qt.qetl.mapped.with_market[md;{[p]
        b:.qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`venue`source_time;p;2026.09.14D00:00:00;1;`all);
        @[{.qetl.mapped.depth_at`books`cols!(x;`bid_prices)};update rid:rid+1 from b;{[e] e}]};enlist p];
    .qunit.assertTrue[wrong like "*depth_at: a rid does not point at the row its flat top describes*";"a rid that is not the row's position is refused, not read"]};

/ --- the books of a window, with their depth (#3051) --------------------------------------------------------------

/ market_data with ladders of three levels, the flat top being their first: what the window read's depth is checked against.
.qt.qetl.mapped.market_depth:{[n;seed]
    flat:update bid:1+(0.001*i), ask:2+(0.001*i) from .qt.qetl.mapped.market[n;seed];
    .qt.support.stand_in_market_data update bid_prices:{x,x-0.001 0.002}each bid, ask_prices:{x,x+0.001 0.002}each ask, bid_sizes:{3?10f}each i, ask_sizes:{3?10f}each i from flat}

/ The books of each probe's window by brute force: every book of the probe's (sym; venue) in [t-reach, t], and the latest before it.
.qt.qetl.mapped.window_brute:{[md;probes;reach]
    one:{[md;reach;p]
        w:select from md where sym=p`sym, venue=p`venue, source_time<=p`source_time;
        t0:p[`source_time]-reach;
        inside:select from w where source_time>=t0;
        before:select from w where source_time<t0;
        (select from before where i=last i),inside}[md;reach] each probes;
    r:select distinct sym, venue, source_time from raze one;
    `sym`venue`source_time xasc r}

.qt.qetl.mapped.test_window_books_are_the_books_a_brute_force_window_finds_and_none_after_the_probe:{[t]
    md:.qt.qetl.mapped.market_depth[500;11];
    probes:distinct ([] sym:30?`EURUSD`GBPUSD; venue:30?`a`b; source_time:2026.09.15D12:00:00+30?172800000000000);
    reach:0D00:30;
    arg:`order`probes`reach`skew`levels`cap!(`sym`venue`source_time;probes;reach;2;3;100000);
    got:.qt.qetl.mapped.with_market[md;{[a] .qetl.mapped.window_books a};enlist arg];
    want:.qt.qetl.mapped.window_brute[md;probes;reach];
    .qunit.assertEquals[`sym`venue`source_time xasc select sym, venue, source_time from got;want;"the books of every window and the one in force at its start, row for row"];
    .qunit.assertEquals[cols got;`sym`venue`source_time`bid_prices`bid_sizes`ask_prices`ask_sizes;"under the order's own names, with the ladders"];
    .qunit.assertEquals[.qetl.mapped.arranged[`market_data] got;"";"arranged by the declared sort"];
    / nothing after a probe: every book is at or before the latest probe of its own (sym; venue)
    last_probe:select last_t:max source_time by sym, venue from probes;
    j:got lj last_probe;
    .qunit.assertTrue[all (j`source_time)<=j`last_t;"no book after the last instant asked about"];
    .qunit.assertTrue[0<count got;"the windows held books"]};

.qt.qetl.mapped.test_window_books_read_the_ladders_of_the_books_they_return_and_no_others:{[t]
    md:.qt.qetl.mapped.market_depth[500;12];
    probes:distinct ([] sym:20?`EURUSD`GBPUSD; venue:20?`a`b; source_time:2026.09.15D12:00:00+20?172800000000000);
    arg:`order`probes`reach`skew`levels`cap!(`sym`venue`source_time;probes;0D00:10;2;2;100000);
    before:.qetl.mapped.depth_reads;
    got:.qt.qetl.mapped.with_market[md;{[a] .qetl.mapped.window_books a};enlist arg];
    reads:.qetl.mapped.depth_reads-before;
    .qunit.assertEquals[reads;count got;"the ladder rows read are the rows returned, however many windows overlap: a row is read once, never the day"];
    .qunit.assertTrue[(count got)<count md;"far fewer than the market holds"];
    .qunit.assertEquals[count each got`bid_prices;(count got)#2;"ladders cut to the levels asked"];
    full:select sym, venue, source_time, bid_prices, ask_sizes from md;
    same:got lj `sym`venue`source_time xkey full;
    .qunit.assertEquals[first each same`bid_prices;first each (same`bid_prices);"the first level"];
    k:`sym`venue`source_time xkey md;
    row:first got;
    src:k (row`sym;row`venue;row`source_time);
    .qunit.assertEquals[row`bid_prices;2#src`bid_prices;"the ladder of a returned book is that book's own, cut"];
    .qunit.assertEquals[row`ask_sizes;2#src`ask_sizes;"and so are its sizes"]};

.qt.qetl.mapped.test_window_books_with_a_zero_reach_are_the_book_in_force_at_each_instant:{[t]
    md:.qt.qetl.mapped.market_depth[400;13];
    probes:distinct ([] sym:15?`EURUSD`GBPUSD; venue:15?`a`b; source_time:2026.09.15D12:00:00+15?172800000000000);
    arg:`order`probes`reach`skew`levels`cap!(`sym`venue`source_time;probes;0D;2;3;100000);
    got:.qt.qetl.mapped.with_market[md;{[a] .qetl.mapped.window_books a};enlist arg];
    ref:.qt.qetl.mapped.window_brute[md;probes;0D];
    .qunit.assertEquals[`sym`venue`source_time xasc select sym, venue, source_time from got;ref;"one book per (instant; venue): the latest at or before it"]};

.qt.qetl.mapped.test_window_books_refuse_a_negative_reach_and_more_rows_than_the_cap_and_ask_nothing_of_no_probe:{[t]
    md:.qt.qetl.mapped.market_depth[300;14];
    probes:([] sym:enlist `EURUSD; venue:enlist `a; source_time:enlist 2026.09.16D12:00:00);
    base:`order`probes`reach`skew`levels`cap!(`sym`venue`source_time;probes;0D01;2;3;100000);
    neg_:.qt.qetl.mapped.with_market[md;{[a] @[{.qetl.mapped.window_books x};a;{[e] e}]};enlist @[base;`reach;:;-0D00:01]];
    .qunit.assertEquals[neg_;"window_books: reach must not be negative";"a reach below zero"];
    small:.qt.qetl.mapped.with_market[md;{[a] @[{.qetl.mapped.window_books x};a;{[e] e}]};enlist @[base;`cap;:;0]];
    .qunit.assertTrue[small like "window_books: the windows hold * books and the cap is 0";"more rows than the cap are refused, before a ladder is read"];
    none:.qt.qetl.mapped.with_market[md;{[a] .qetl.mapped.window_books a};enlist @[base;`probes;:;0#probes]];
    .qunit.assertEquals[(count none;cols none);(0;`sym`venue`source_time`bid_prices`bid_sizes`ask_prices`ask_sizes);"no probe, no book, in the shape the caller expects"]};

.qt.qetl.mapped.test_a_window_across_midnight_takes_the_newer_partitions_book_in_force:{[t]
    / EURUSD on a: a book at 23:59:50 on the 15th and one at 00:00:02 on the 16th (two partitions); the window of 00:00:10 reaching 20s back starts at 23:59:50
    / (that book is in force at the start) and holds 00:00:02; a window starting at 00:00:05 has the 00:00:02 book in force, NOT the older partition's
    rows:([] sym:3#`EURUSD; venue:3#`a; source_time:2026.09.15D23:59:50 2026.09.16D00:00:02 2026.09.16D00:00:30; market:3#`fx; bid:1 2 3f; ask:2 3 4f; clock:3#`venue;
        bid_prices:enlist each 1 2 3f; bid_sizes:enlist each 1 1 1f; ask_prices:enlist each 2 3 4f; ask_sizes:enlist each 1 1 1f);
    md:.qt.support.stand_in_market_data rows;
    ask:{[at;reach] `order`probes`reach`skew`levels`cap!(`sym`venue`source_time;enlist `sym`venue`source_time!(`EURUSD;`a;at);reach;2;1;1000)};
    early:.qt.qetl.mapped.with_market[md;{[a] .qetl.mapped.window_books a};enlist ask[2026.09.16D00:00:10;0D00:00:20]];
    .qunit.assertEquals[early`source_time;2026.09.15D23:59:50 2026.09.16D00:00:02;"the older partition's book is in force at 23:59:50, and the next partition's follows"];
    late:.qt.qetl.mapped.with_market[md;{[a] .qetl.mapped.window_books a};enlist ask[2026.09.16D00:00:10;0D00:00:05]];
    .qunit.assertEquals[late`source_time;enlist 2026.09.16D00:00:02;"from 00:00:05 the book in force is the newer partition's, and the older one's is not carried along"]};

/ --- the newest book --------------------------------------------------------------------------------------------

.qt.qetl.mapped.test_the_newest_book_of_a_market_is_read_from_the_ends_of_its_runs:{[t]
    rows:([] sym:`EURUSD`EURUSD`BTCUSD; venue:`a`b`x; source_time:2026.09.17D10:00:30 2026.09.17D10:00:20 2026.09.17D11:00:00;
        market:`fx`fx`crypto; bid:3#1f; ask:3#2f; clock:3#`venue);
    md:.qt.support.stand_in_market_data rows,update source_time:2026.09.16D23:00:00 from 1#rows;
    / no receipt skew, so the cap (#3342) is the next midnight and the newest stamps themselves are what is read
    had:.qetl.mapped.receipt_skew;
    .qetl.mapped.receipt_skew:0;
    got:@[{[md] {[md;m] .qt.qetl.mapped.with_market[md;{[m] .qetl.mapped.newest `order`market!(`sym`venue`source_time;m)};enlist m]}[md] each `fx`crypto``equity};md;{[e] e}];
    .qetl.mapped.receipt_skew:had;
    .qunit.assertEquals[3#got;(2026.09.17D10:00:30;2026.09.17D11:00:00;2026.09.17D11:00:00);"each market's newest, from the newest partition only; ` for any"];
    .qunit.assertEquals[last got;-0Wp;"a market with no book there vouches for nothing"]};

/ #3342 TIME3-4: partitions are by receipt date, so a venue's row stamped before the newest stamp held, and received after midnight, is in the next
/ date's partition, still in the RDB. Complete through the newest stamp would skip it for good: the newest partition's date caps the answer.
.qt.qetl.mapped.test_the_newest_stamp_is_capped_by_what_the_newest_partition_can_vouch_for:{[t]
    rows:([] date:2026.12.05 2026.12.05; venue:`A`B; source_time:2026.12.05D23:59:59.990 2026.12.05D23:59:58.900);
    got:.qt.qetl.mapped.with_market[rows;{[x] .qetl.mapped.newest_stamp[`market_data;`source_time]};enlist 0];
    .qunit.assertEquals[got;2026.12.05D00:00:00;"a row stamped 23:59:59.7 and received at 00:00:00.3 is in 2026.12.06's partition: only before 2026.12.05's midnight is complete"];
    early:([] date:2026.12.04 2026.12.05; venue:`A`B; source_time:2026.12.04D10:00:00 2026.12.04D23:59:00);
    got:.qt.qetl.mapped.with_market[early;{[x] .qetl.mapped.newest_stamp[`market_data;`source_time]};enlist 0];
    .qunit.assertEquals[got;2026.12.04D23:59:00;"a newest stamp before the cap is the answer"];
    md:.qt.support.stand_in_market_data ([] sym:`EURUSD`EURUSD; venue:`a`b; source_time:2026.12.05D23:59:59.990 2026.12.05D23:59:58.900;
        market:`fx`fx; bid:2#1f; ask:2#2f; clock:2#`venue);
    fx:.qt.qetl.mapped.with_market[md;{[m] .qetl.mapped.newest `order`market!(`sym`venue`source_time;m)};enlist `fx];
    .qunit.assertEquals[fx;2026.12.05D00:00:00;"the books are capped the same way"]};

/ A book stamped before midnight and received after it is in the NEXT date's partition (partitions are by receipt date): the newer
/ partition then holds an older-stamped book than the one before it. The latest book is the later stamp, not the newer partition's.
.qt.qetl.mapped.straggler_market:{[]
    rows:([] sym:4#`EURUSD; venue:4#`a; source_time:2026.11.06D20:00:00 2026.11.06D23:59:59.950 2026.11.06D23:59:59.900 2026.11.09D10:00:00;
        market:4#`fx; bid:1.10 1.15 1.12 1.20; ask:1.101 1.151 1.121 1.201; clock:4#`venue; time:4#2026.11.09D10:00:01);
    md:.qt.support.stand_in_market_data rows;
    / the third row was received at 00:00:00.05: Saturday's partition
    md:update date:2026.11.07 from md where source_time=2026.11.06D23:59:59.900;
    `sym`venue`source_time xasc update rid:til count i by date from md}

.qt.qetl.mapped.test_last_tops_takes_the_later_stamp_over_a_straggler_stored_in_a_newer_partition:{[t]
    md:.qt.qetl.mapped.straggler_market[];
    got:.qt.qetl.mapped.with_market[md;{[u] .qetl.mapped.last_tops `order`before`read_from!(`sym`venue`source_time;2026.11.09D00:00:00;2026.11.02D00:00:00)};enlist 0];
    .qunit.assertEquals[(got`source_time;got`bid);(enlist 2026.11.06D23:59:59.950;enlist 1.15);"Friday's 23:59:59.95 book, not Saturday's 23:59:59.90"]};

.qt.qetl.mapped.test_tob_at_takes_the_later_stamp_over_a_straggler_stored_in_a_newer_partition:{[t]
    md:.qt.qetl.mapped.straggler_market[];
    p:([] sym:enlist `EURUSD; time:enlist 2026.11.08D22:00:00);
    got:.qt.qetl.mapped.with_market[md;{[p] .qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`venue`source_time;p;2026.11.02D00:00:00;1;`all)};enlist p];
    .qunit.assertEquals[(got`source_time;got`bid);(enlist 2026.11.06D23:59:59.950;enlist 1.15);"Friday's 23:59:59.95 book, not Saturday's 23:59:59.90"]};

/ #3102: the newest stamp of any partitioned table walks back over empty and null partitions, and never reads one
/ with `exec` (nyi on a partitioned table in KDB-X).
.qt.qetl.mapped.test_the_newest_stamp_of_a_table_skips_empty_and_null_partitions:{[t]
    rows:([] date:2026.09.15 2026.09.16 2026.09.16 2026.09.17; source_time:2026.09.15D10:00:00 2026.09.16D09:00:00 2026.09.16D11:00:00 0Np);
    got:.qt.qetl.mapped.with_market[rows;{[x] .qetl.mapped.newest_stamp[`market_data;`source_time]};enlist 0];
    .qunit.assertEquals[got;2026.09.16D11:00:00;"the newest partition holds only a null, so the one before it answers"];
    none:.qt.qetl.mapped.with_market[0#rows;{[x] .qetl.mapped.newest_stamp[`market_data;`source_time]};enlist 0];
    .qunit.assertEquals[none;-0Wp;"no partition holds a row: -0Wp, which vouches for nothing"]};

/ #2571: a Saturday partition holds crypto alone; FX's newest is Friday's, not -0Wp.
.qt.qetl.mapped.test_the_newest_book_of_a_market_absent_from_the_newest_partition_is_an_earlier_days:{[t]
    rows:([] sym:`EURUSD`BTCUSDT; venue:`a`x; source_time:2026.11.06D21:59:00 2026.11.07D10:00:00;
        market:`fx`crypto; bid:2#1f; ask:2#2f; clock:2#`venue);
    md:.qt.support.stand_in_market_data rows;
    fx:.qt.qetl.mapped.with_market[md;{[m] .qetl.mapped.newest `order`market!(`sym`venue`source_time;m)};enlist `fx];
    .qunit.assertEquals[fx;2026.11.06D21:59:00;"Friday's FX book, the newest partition holding one"];
    none:.qt.qetl.mapped.with_market[md;{[m] .qetl.mapped.newest `order`market!(`sym`venue`source_time;m)};enlist `equity];
    .qunit.assertEquals[none;-0Wp;"a market no partition holds vouches for nothing"]};

/ runs found its empty-result template by decoding each equality key column WHOLE before taking
/ none of it - 4.2MB per call on 200,000 mapped rows, growing with the market, while the
/ heap tests (measured after a gc) saw nothing. The allocation of one call is held flat here.
.qt.qetl.mapped.test_runs_allocates_nothing_in_proportion_to_the_market:{[t]
    n:200000;
    .qt.qetl.mapped.syms:`a`b`c`EURUSD`GBPUSD;
    / enumerated keys, as a mapped partition's are: decoding one is what cost
    tob:`sym`venue`source_time xasc ([] sym:`.qt.qetl.mapped.syms$n?`EURUSD`GBPUSD; venue:`.qt.qetl.mapped.syms$n?`a`b`c;
        source_time:2026.11.28D00:00:00+n?1D; bid:n?1f; ask:n?1f; clock:n#`venue);
    .qt.qetl.mapped.big:update `p#sym from tob;
    / \ts runs in the global scope, so the table is a global of the suite's namespace
    used:(system "ts .qetl.mapped.runs[`market_data;.qt.qetl.mapped.big;enlist `EURUSD]") 1;
    .qt.qetl.mapped.big:();
    .qunit.assertTrue[used<100000;"one runs call allocated ",string[used]," bytes on ",string[n]," rows - it must not decode a key column whole"]};

/ #3147 HDB-3: the twin probes the latest top of book at each instant, so a reference that reads another book is refused, not scored unavailable over the live rows
.qt.qetl.mapped.test_the_twin_refuses_a_reference_its_probes_cannot_price:{[t]
    .qetl.reference.register[`qt_twin_offset;`venues`stale`offset`transform`combine!(`all;`spec;0D00:00:02;`top;`best)];
    .qetl.reference.register[`qt_twin_match;`venues`stale`offset`transform`combine`match!(`all;`spec;0D;`top;`best;enlist[`two_sided]!enlist 1b)];
    .qetl.reference.register[`qt_twin_venues;`venues`stale`offset`transform`combine!(`a`b;0D00:00:01;0D;`top;`best)];
    spec:{[rf] enlist[`reference]!enlist rf};
    .qunit.assertEquals[.qetl.mapped.require_probed_reference[`src;spec `qt_twin_venues];spec `qt_twin_venues;"a venue set and a staleness of its own are priced as the live job prices them"];
    .qunit.assertEquals[.qetl.mapped.require_probed_reference[`src;()!()];()!();"a spec without a reference uses variant #1"];
    .qunit.assertThrows[.qetl.mapped.require_probed_reference[`src];spec `qt_twin_offset;"src: the HDB twin reads the latest top of book at each instant it probes, so it cannot price reference qt_twin_offset - its offset of *";"an offset reads a book from before the instant"];
    .qunit.assertThrows[.qetl.mapped.require_probed_reference[`src];spec `qt_twin_match;"src: the HDB twin reads the latest top of book at each instant it probes, so it cannot price reference qt_twin_match - its match on two_sided may take an older book than the latest";"a match may pass over the latest book"];
    .qetl.reference.variants:`qt_twin_offset`qt_twin_match`qt_twin_venues _ .qetl.reference.variants};

/ #3262: any error reading a partition was reported as a missing column, with the wrong fix.
.qt.qetl.mapped.test_only_a_missing_column_is_reported_as_one:{[t]
    md:.qt.qetl.mapped.market[50;8];
    p:([] sym:enlist `EURUSD; time:enlist 2026.09.16D12:00:00);
    / trapped inside: with_market passes no error text on
    q:{[p] @[.qetl.mapped.tob_at;`order`probes`read_from`skew`venues!(`sym`venue`source_time;p;2026.09.14D00:00:00;1;`all);{[e] e}]};
    / a partition read that fails as an old partition does (the column's name), then as anything else does
    keep:.qetl.query.local;
    `.qetl.query.local set {[ch;f;x] '"bid"};
    gone:.qt.qetl.mapped.with_market[md;q;enlist p];
    `.qetl.query.local set {[ch;f;x] '"length"};
    other:.qt.qetl.mapped.with_market[md;q;enlist p];
    `.qetl.query.local set keep;
    .qunit.assertTrue[gone like "mapped: the partition of 2026.09.1? lacks the column bid, which the search reads*";"a missing column names the fix"];
    .qunit.assertTrue[other like "mapped: reading the partition of 2026.09.1? failed: length";"any other error is itself"]};
