/ test_mapped_windows.q - trailing-window reads against mapped books (src/etl/core/mapped_windows.q, .qetl.mapped.win, #3009).
/ .
/ What is held here:
/ .
/   the three window methods   twap_mid, median_mid and ewma_mid equal a brute force written in this file in the plainest way: for each
/                              probe and venue, the book in force at each moment a window's value can change, weighted by how
/                              long it lasted - no bisection, no anchor, no chunk
/   the parts                  a window across two parts (two date partitions) is the window of one part holding both; a window
/                              never reads a book after its instant
/   the chunks                 the rows read a chunk at a time, however small the chunk, give the same prices
/   the cost                   what is read is the rows of the windows: the counter agrees with the rows each window holds, and a
/                              market ten times the size, its extra books outside every window, reads the same rows
/   staleness                  a venue whose latest book is older than `stale` has no price; a book in force at a window's start
/                              older than `stale` there is not in force
/   events                     the book changes in [from, to), half-open

/ ---------------------------------------------------------------- books and the brute force

.qt.qetl.mapped.win.order:`sym`source`source_time

/ n books of sym `a on venues x y z across ten minutes from 10:00, a tenth with no bid and a tenth with no ask; arranged.
.qt.qetl.mapped.win.books:{[seed;n]
    system "S ",string seed;
    t:2026.09.17D10:00:00+"n"$1000000*asc n?600000;
    px:100+"f"$n?10;
    rows:([] sym:n#`a; source:n?`x`y`z; source_time:t; bid:?[0=n?10;0n;px]; ask:?[0=n?10;0n;px+1+"f"$n?3]; clock:n#`venue);
    .qetl.mapped.arrange[.qt.qetl.mapped.win.order;rows]}

/ The book of a venue in force at t: bid, ask and the book's own time, null when there is none.
.qt.qetl.mapped.win.in_force:{[b;v;t]
    r:select from b where source=v, source_time<=t;
    $[count r; (last r`bid;last r`ask;last r`source_time); (0n;0n;0Np)]}

/ One series of a window by the plain definition: starts and ends of the segments, the series' value in each (null carries no weight).
.qt.qetl.mapped.win.brute_one:{[method;tau;t;starts;ends;v]
    ok:where not null v;
    if[0=count ok; :0n];
    s:starts ok;
    e:ends ok;
    x:v ok;
    dur:"f"$e-s;
    wt:(exp neg ("f"$t-e)%tau)-exp neg ("f"$t-s)%tau;
    $[method=`twap_mid; $[0<sum dur; (sum dur*x)%sum dur; last x];
      method=`median_mid; med x;
      0<sum wt; (sum wt*x)%sum wt; last x]}

/ The window price of one venue at one instant by the plain definition: bid, ask, mid, or three nulls when the venue has no price.
.qt.qetl.mapped.win.brute:{[b;v;t;w;stale;method;tau]
    b:`source_time xasc b;
    cur:.qt.qetl.mapped.win.in_force[b;v;t];
    if[null cur 2; :3#0n];
    if[stale<t-cur 2; :3#0n];
    t0:t-w;
    at0:.qt.qetl.mapped.win.in_force[b;v;t0];
    anchor:$[(not null at0 2) and (t0-at0 2)<=stale; enlist t0; `timestamp$()];
    inner:exec source_time from b where source=v, source_time>t0, source_time<=t;
    starts:distinct anchor,inner;
    ends:(1_starts),t;
    sides:.qt.qetl.mapped.win.in_force[b;v;] each starts;
    bids:sides[;0];
    asks:sides[;1];
    mids:0.5*bids+asks;
    .qt.qetl.mapped.win.brute_one[method;tau;t;starts;ends;] each (bids;asks;mids)}

/ The rows the windows of some instants hold, counted by the plain definition: for each venue with a book at or before the instant, the books
/ after the window's start and up to the instant, and the one book in force at the start if there is one.
.qt.qetl.mapped.win.held:{[b;times;w]
    n:0;
    k:0;
    while[k<count times;
        t:times k;
        j:0;
        while[j<3;
            r:select from b where source=`x`y`z j;
            if[0<count select from r where source_time<=t;
                n+:count select from r where source_time>t-w, source_time<=t;
                n+:0<count select from r where source_time<=t-w];
            j+:1];
        k+:1];
    n}

/ How many of the expected (instant; venue) prices the windows got wrong: a missing row, an extra one, or a number that differs.
.qt.qetl.mapped.win.wrong:{[got;b;times;w;stale;method;tau]
    wrong:0;
    k:0;
    while[k<count times;
        j:0;
        while[j<3;
            v:`x`y`z j;
            want:.qt.qetl.mapped.win.brute[b;v;times k;w;stale;method;tau];
            row:select from got where tid=k, source=v;
            has:not all null want;
            if[has<>count row; wrong+:1];
            if[has & count row;
                have:first flip (row`bid;row`ask;row`mid);
                same:all {[x;y] $[(null x) and null y; 1b; (null x) or null y; 0b; 1e-9>abs x-y]}'[have;want];
                if[not same; wrong+:1]];
            j+:1];
        k+:1];
    wrong}

.qt.qetl.mapped.win.arg:{[parts;times;method;w;stale;tau;cap]
    `order`parts`syms`times`method`window`tau`stale`venues`cap!(.qt.qetl.mapped.win.order;parts;(count times)#`a;times;method;w;tau;stale;`all;cap)}

.qt.qetl.mapped.win.probes:{[seed;n]
    system "S ",string seed;
    2026.09.17D10:00:00+"n"$1000000*n?600000}

/ ---------------------------------------------------------------- the methods

.qt.qetl.mapped.win.test_each_window_method_equals_the_plain_definition:{[t]
    b:.qt.qetl.mapped.win.books[7;300];
    tm:.qt.qetl.mapped.win.probes[8;40];
    m:`twap_mid`median_mid`ewma_mid;
    w:{[b;tm;m] .qt.qetl.mapped.win.wrong[.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;tm;m;0D00:00:30;0D00:00:20;10e9;100000];b;tm;0D00:00:30;0D00:00:20;m;10e9]}[b;tm] each m;
    .qunit.assertEquals[w;0 0 0;"twap, median and ewma agree with the brute force at 40 instants over three venues"];
    ng:count .qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;tm;`twap_mid;0D00:00:30;0D00:00:20;0f;100000];
    .qunit.assertTrue[ng>60;"and the comparison was not vacuous: ",string[ng]," prices"];
    short:.qt.qetl.mapped.win.wrong[.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;tm;`twap_mid;0D00:00:02;0D00:00:20;0f;100000];b;tm;0D00:00:02;0D00:00:20;`twap_mid;0f];
    .qunit.assertEquals[short;0;"a window shorter than the books' spacing too, where one book fills it"]};

.qt.qetl.mapped.win.test_a_window_worked_by_hand:{[t]
    / venue x: bid 1 from 10:00:00, 3 from 10:00:02, 7 from 10:00:03 (ask 1 more each)
    b:.qetl.mapped.arrange[.qt.qetl.mapped.win.order;([] sym:3#`a; source:3#`x; source_time:2026.09.17D10:00:00+0D00:00:01*0 2 3; bid:1 3 7f; ask:2 4 8f; clock:3#`venue)];
    one:{[b;m;tau] first .qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;enlist 2026.09.17D10:00:04;m;0D00:00:04;0D00:00:10;tau;10]}[b];
    tw:one[`twap_mid;0f];
    md:one[`median_mid;0f];
    ew:one[`ewma_mid;1e9%log 2];
    / [10:00:00, 10:00:04]: the book at 0 for 2s, 3 for 1s, 7 for 1s: (2+3+7)/4 = 3
    .qunit.assertEquals[(tw`bid;tw`ask;tw`mid);(3f;4f;3.5);"twap: the books weighted by the time each was in force"];
    .qunit.assertEquals[(md`bid;md`mid);(3f;3.5);"median: of the three books in force, each once"];
    / halflife 1s: weights of the segments [0,2],[2,3],[3,4] at t=4 are e^-2 - e^-4 ... in halflife units 2^-k
    w:(0.25-0.0625;0.5-0.25;1-0.5);
    .qt.support.assertApprox[ew`bid;((w[0]*1)+(w[1]*3)+w[2]*7)%sum w;1e-12;"ewma: each book weighted by e^-(t-u)/tau over the time it was in force"]};

/ A run's null-time row sorts first and is no book: it must not start a window that has no book in force at its start (#3197).
.qt.qetl.mapped.win.test_a_null_time_row_is_no_book_in_a_window:{[t]
    rows:([] sym:3#`a; source:3#`x; source_time:0N,2026.09.17D10:00:00+0D00:00:05*0 1; bid:100 1 1f; ask:102 2 2f; clock:3#`venue);
    one:{[rows;m] first .qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist .qetl.mapped.arrange[.qt.qetl.mapped.win.order;rows];enlist 2026.09.17D10:00:10;m;0D00:00:20;0D00:01;0f;1000]};
    tw:one[rows;`twap_mid];
    .qunit.assertEquals[tw`bid`ask`mid;1 2 1.5;"twap: the null-time row carries no weight from the window's start"];
    .qunit.assertEquals[tw;one[1_rows;`twap_mid];"the same window as without the row"]};

/ ---------------------------------------------------------------- the parts, the chunks

.qt.qetl.mapped.win.test_a_window_across_two_parts_is_the_window_of_one_part_holding_both:{[t]
    b:.qt.qetl.mapped.win.books[11;300];
    edge:2026.09.17D10:05:00;
    lo:.qetl.mapped.arrange[.qt.qetl.mapped.win.order;select from b where source_time<edge];
    hi:.qetl.mapped.arrange[.qt.qetl.mapped.win.order;select from b where source_time>=edge];
    tm:.qt.qetl.mapped.win.probes[12;60],edge+0D00:00:00 0D00:00:05 -0D00:00:05;
    m:`twap_mid`median_mid`ewma_mid;
    r:{[b;lo;hi;tm;m]
        one:.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;tm;m;0D00:01:00;0D00:00:30;2e10;100000];
        two:.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[(lo;hi);tm;m;0D00:01:00;0D00:00:30;2e10;100000];
        (one;two)}[b;lo;hi;tm] each m;
    .qunit.assertTrue[all {x[0]~x[1]} each r;"split at 10:05, the same prices, for every method, across the cut and a minute either side"];
    .qunit.assertTrue[all 0<count each r[;0];"and there were prices to compare"]};

.qt.qetl.mapped.win.test_a_book_after_the_instant_is_never_read:{[t]
    b:.qt.qetl.mapped.win.books[13;200];
    tm:.qt.qetl.mapped.win.probes[14;30];
    edge:2026.09.17D10:05:00;
    / books of the second half removed; probes before the cut see the same market either way
    early:tm where tm<edge;
    full:.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;early;`twap_mid;0D00:00:30;0D00:00:20;0f;1000];
    trimmed:.qetl.mapped.arrange[.qt.qetl.mapped.win.order;select from b where source_time<=max early];
    part:.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist trimmed;early;`twap_mid;0D00:00:30;0D00:00:20;0f;1000];
    .qunit.assertEquals[full;part;"removing every book after the last instant changes no price: a window ends at its instant"]};

.qt.qetl.mapped.win.test_the_chunk_a_read_is_cut_into_changes_no_price:{[t]
    b:.qt.qetl.mapped.win.books[15;400];
    tm:.qt.qetl.mapped.win.probes[16;50];
    big:.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;tm;`median_mid;0D00:00:30;0D00:00:20;0f;1000000];
    tiny:.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;tm;`median_mid;0D00:00:30;0D00:00:20;0f;1];
    .qunit.assertEquals[tiny;big;"a cap of one row a chunk - one probe a read - gives the same prices as one chunk"]};

/ ---------------------------------------------------------------- the cost

.qt.qetl.mapped.win.test_a_read_costs_the_rows_of_its_windows_and_not_the_market:{[t]
    b:.qt.qetl.mapped.win.books[17;300];
    tm:2026.09.17D10:05:00+0D00:00:01*til 20;
    arg:.qt.qetl.mapped.win.arg[;tm;`twap_mid;0D00:00:05;0D00:00:20;0f;1000];
    before:.qetl.mapped.win.rows_read;
    r:.qetl.mapped.win.windows arg enlist b;
    cost:.qetl.mapped.win.rows_read-before;
    / what the windows hold: for each of the 20 instants and 3 venues, the book in force at the start and every book after it, up to the instant
    held:.qt.qetl.mapped.win.held[b;tm;0D00:00:05];
    .qunit.assertEquals[cost;held;"the rows indexed are exactly the rows in the windows (and each window's anchor)"];
    / a market ten times the size: the same venue's runs, with a long history before and after the windows - far outside them
    extra:([] sym:50000#`a; source:50000#`x; source_time:(2026.09.16D00:00:00+"n"$1000000*asc 50000?20000000); bid:50000#99f; ask:50000#100f; clock:50000#`venue);
    after:([] sym:50000#`a; source:50000#`x; source_time:(2026.09.17D12:00:00+"n"$1000000*asc 50000?20000000); bid:50000#99f; ask:50000#100f; clock:50000#`venue);
    bigger:.qetl.mapped.arrange[.qt.qetl.mapped.win.order;b,extra,after];
    before:.qetl.mapped.win.rows_read;
    r2:.qetl.mapped.win.windows arg enlist bigger;
    cost2:.qetl.mapped.win.rows_read-before;
    .qunit.assertEquals[cost2;cost;"with 100000 more books outside every window, the same rows are read"];
    .qunit.assertEquals[r2;r;"and the same prices come back"]};

/ ---------------------------------------------------------------- staleness

.qt.qetl.mapped.win.test_a_venue_with_no_recent_book_has_no_price_and_an_old_book_is_not_in_force:{[t]
    b:.qetl.mapped.arrange[.qt.qetl.mapped.win.order;([] sym:4#`a; source:`x`x`y`y; source_time:2026.09.17D10:00:00+0D00:00:01*0 50 0 58; bid:1 2 10 20f; ask:2 3 11 21f; clock:4#`venue)];
    r:.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;enlist 2026.09.17D10:01:00;`twap_mid;0D00:00:20;0D00:00:05;0f;100];
    .qunit.assertEquals[exec source from r;enlist `y;"at 10:01:00 venue x's latest book is 10s old, past a 5s stale: no price from x"];
    / y's book at 10:00:00 is 60s old at the window's start (10:00:40): not in force, so the window starts at its first book, 10:00:58
    .qunit.assertEquals[first exec bid from r;20f;"and y's old book is not in force at the window's start: its price is the 20 that has been"];
    r2:.qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;enlist 2026.09.17D10:01:00;`twap_mid;0D00:00:20;0D00:01:00;0f;100];
    / with a stale of a minute the book of 10:00:00 is 40s old at the start of the window: in force until y's 10:00:58 book
    .qt.support.assertApprox[(exec bid from r2 where source=`y)0;((18f*10)+2*20)%20;1e-12;"a longer stale puts the old book in force at the start"]};

/ ---------------------------------------------------------------- the changes

.qt.qetl.mapped.win.test_the_changes_in_a_range_are_half_open:{[t]
    b:.qetl.mapped.arrange[.qt.qetl.mapped.win.order;([] sym:5#`a; source:`x`x`x`y`y; source_time:2026.09.17D10:00:00+0D00:00:01*0 1 2 1 5; bid:5#1f; ask:5#2f; clock:5#`venue)];
    arg:`order`parts`syms`venues`from`to!(.qt.qetl.mapped.win.order;enlist b;enlist `a;`all;2026.09.17D10:00:01;2026.09.17D10:00:02);
    e:.qetl.mapped.win.events arg;
    .qunit.assertEquals[asc exec source_time from e;2#2026.09.17D10:00:01;"[10:00:01, 10:00:02): both venues' book at 10:00:01, neither the one at :02 nor the one at :00"];
    only:.qetl.mapped.win.events @[arg;`venues;:;enlist `y];
    .qunit.assertEquals[exec source from only;enlist `y;"a venue list restricts the changes"];
    .qunit.assertThrows[.qetl.mapped.win.events;@[arg;`to;:;2026.09.17D10:00:01];"*end after its start*";"an empty range is refused, not an empty result"]};

.qt.qetl.mapped.win.test_a_window_method_needs_a_window_and_a_known_name:{[t]
    b:.qt.qetl.mapped.win.books[19;20];
    .qunit.assertThrows[.qetl.mapped.win.windows;.qt.qetl.mapped.win.arg[enlist b;enlist 2026.09.17D10:05:00;`twap_mid;0D;0D00:00:20;0f;10];"*needs a window above zero*";"a zero window is the price at an instant, which is a variant"];
    .qunit.assertThrows[{[a] .qetl.mapped.win.reduce . a};(`vwap_mid;0f;([] pid:`long$(); source_time:`timestamp$(); bid:`float$(); ask:`float$());`timestamp$();`timestamp$());"*is not a window method*";"an unknown method"]};

.qt.qetl.mapped.win.test_a_book_replaced_at_its_own_instant_is_no_book_of_the_median:{[t]
    / mid 100 from 10:00:00, then 500 and 101 both stamped 10:00:05: the 500 was in force at no moment, so the median is of 100 and 101
    t0:2026.09.17D10:00:00.000000000;
    b:.qetl.mapped.arrange[.qt.qetl.mapped.win.order;([] sym:3#`a; source:3#`v; source_time:t0+0D00:00:01*0 5 5; bid:99 499 100f; ask:101 501 102f; clock:3#`venue)];
    one:{[b;m] first .qetl.mapped.win.windows .qt.qetl.mapped.win.arg[enlist b;enlist 2026.09.17D10:00:08;m;0D00:00:08;0D00:00:20;5e9;1000]}[b];
    .qunit.assertEquals[(one`median_mid)`mid;100.5;"the median of the two books that were in force"];
    .qt.support.assertApprox[enlist (one`twap_mid)`mid;enlist 100.375;1e-9;"the twap already ignores the replaced book"]};
