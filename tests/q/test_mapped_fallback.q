/ test_mapped_fallback.q - the opt-in whole-window fallback (.qetl.mapped.window_fallback, #3553).
/ .
/ A book lookup runs the mapped search or refuses; the fallback is the one place a whole window may be read into the heap, and only
/ when asked: the option is off by default, its cap optional, and it logs what it read.

.qt.qetl.mapped.fallback.reads:0

/ The window's rows - the caller's whole-window read, counted so a test can see whether it ran.
.qt.qetl.mapped.fallback.read:{[lo;hi]
    `.qt.qetl.mapped.fallback.reads set .qt.qetl.mapped.fallback.reads+1;
    select sym, source, source_time, qt:source_time, bid, ask from .qt.qetl.mapped.fallback.books where date within (lo;hi)}

.qt.qetl.mapped.fallback.setup:{[]
    system "S 31";
    n:600;
    t:2026.09.17D10:00:00+400000000*(neg n)?n;
    b:([] date:`date$t; sym:n?`a`b; source:n?`x`y`z; source_time:t; bid:1+n?1f; ask:2+n?1f);
    `.qt.qetl.mapped.fallback.books set b;
    `.qt.qetl.mapped.fallback.reads set 0;
    ([] sym:80?`a`b; source:80?`x`y`z; source_time:2026.09.17D10:00:00+80?240000000000)}

.qt.qetl.mapped.fallback.arg:{[probes;allow;cap]
    `table`order`probes`lo`hi`read`allow`max_rows!(`.qt.qetl.mapped.fallback.books;`sym`source`source_time;probes;2026.09.17;2026.09.17;.qt.qetl.mapped.fallback.read;allow;cap)}

.qt.qetl.mapped.fallback.test_the_options_default_to_off_and_no_cap:{[t]
    .qunit.assertEquals[.qetl.cfg.window_fallback[];`allow`max_rows!(0b;0W);"opt-in only, and no cap unless one is set"]}

.qt.qetl.mapped.fallback.test_without_the_opt_in_it_refuses_naming_the_mapped_route_and_reads_nothing:{[t]
    p:.qt.qetl.mapped.fallback.setup[];
    m:.qunit.assertThrows[{[a] .qetl.mapped.window_fallback a};.qt.qetl.mapped.fallback.arg[p;0b;0W];"window_fallback: refused - run the .qetl.mapped search*";"refused"];
    .qunit.assertTrue[(m like "*.qetl.source.hdb_call*") and m like "*allow_window_fallback*";"naming the mapped route and the option"];
    .qunit.assertEquals[.qt.qetl.mapped.fallback.reads;0;"and no rows were read"];
    `.qt.qetl.mapped.fallback.books set 0#.qt.qetl.mapped.fallback.books}

.qt.qetl.mapped.fallback.test_with_the_opt_in_it_gives_what_the_mapped_search_gives_and_logs_a_warning:{[t]
    p:.qt.qetl.mapped.fallback.setup[];
    mapped:.qetl.mapped.asof[`sym`source`source_time;.qetl.mapped.arrange[`sym`source`source_time;select sym, source, source_time, bid, ask, clock:`venue from .qt.qetl.mapped.fallback.books];p];
    `.qt.qetl.mapped.fallback.real set .qetl.log.emit;
    real:.qt.qetl.mapped.fallback.real;
    `.qt.qetl.mapped.fallback.logged set ();
    `.qetl.log.emit set {[level;id;msg] `.qt.qetl.mapped.fallback.logged set .qt.qetl.mapped.fallback.logged,enlist (level;msg)};
    got:@[.qetl.mapped.window_fallback;.qt.qetl.mapped.fallback.arg[p;1b;0W];{[e] `.qetl.log.emit set .qt.qetl.mapped.fallback.real; 'e}];
    `.qetl.log.emit set real;
    .qunit.assertEquals[got`qt;mapped`quoted;"the same books as the mapped search"];
    .qunit.assertEquals[got`bid;mapped`bid;"and their bids"];
    .qunit.assertEquals[.qt.qetl.mapped.fallback.reads;1;"the window was read once"];
    .qunit.assertEquals[first first .qt.qetl.mapped.fallback.logged;`WARNING;"a warning was logged"];
    .qunit.assertTrue[(last first .qt.qetl.mapped.fallback.logged) like "*window_fallback*";"naming the candidate rows"];
    `.qt.qetl.mapped.fallback.books set 0#.qt.qetl.mapped.fallback.books}

.qt.qetl.mapped.fallback.test_a_cap_that_is_exceeded_refuses_before_any_row_is_read:{[t]
    p:.qt.qetl.mapped.fallback.setup[];
    m:.qunit.assertThrows[{[a] .qetl.mapped.window_fallback a};.qt.qetl.mapped.fallback.arg[p;1b;100];"window_fallback: refused - the window of *";"refused"];
    .qunit.assertTrue[m like "*holds 600 rows over 1 dates*";"with the counts"];
    .qunit.assertEquals[.qt.qetl.mapped.fallback.reads;0;"nothing was read"];
    `.qt.qetl.mapped.fallback.books set 0#.qt.qetl.mapped.fallback.books}
