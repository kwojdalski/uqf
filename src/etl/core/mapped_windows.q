/ mapped_windows.q - trailing-window reads against memory-mapped market_data (.qetl.mapped.win, #3009).
/ .
/ A reference price over a window - the time-weighted mid of the last second, the median of the last minute - asks of each
/ (sym; venue) run not for the book at an instant but for the books of a RANGE: [t-w, t]. This file reads the range with the
/ search #3000 built (mapped_books.q) and reduces it where the partitions are mapped, so what comes back is one price per
/ (instant; venue), never the rows.
/ .
/ WHAT A WINDOW READ COSTS. Two bisections per (probe; part) over the run's as-of column - the first book after the window's
/ end, and the first after its start, each O(log run) elements of the mapped column - and then the rows between them, indexed,
/ not selected: no where beyond the date, no copy of a column. The cost of a probe is the rows in its window and nothing else;
/ the market's size does not enter. The rows are read a CHUNK of probes at a time, cut by the row counts the bisections already
/ gave (`cap` rows a chunk), so a day of one-second instants over a dense book does not hold the day's windows at once: the
/ memory is the chunk's rows and the answer, whatever the market's size.
/ .
/ WHAT A WINDOW IS. [t0, t1] with t0 = t1 less the window, over the books in force: the book in force at t0 (the latest at or
/ before it, if it is no older than `stale` at t0) then every book after it up to t1. A window never extends past its instant
/ - a book after t1 is not read. A book is in force until the next arrives, so a window is a step function of time:
/   twap_mid    the time-weighted mean: each book weighted by how long it was in force inside the window
/   median_mid  the median of the books in force at some moment of the window, each counted once
/   ewma_mid    the exponentially weighted mean over the same step function, a weight e^-(t1-u)/tau at moment u
/ Each is taken of the bid, the ask and the mid (null when either side is null) separately; a null is not a price, so it carries
/ no weight and is not counted. The latest book at t1 must be no older than `stale`, or the venue gives null.
/ .
/ The table's order is its declared sort (.qetl.plant.sorting), as mapped_books.q takes it: every column but the last is an
/ equality key, the last the as-of column. A PART is one arranged table - a mapped partition, or a live job's bounded buffer - and
/ a window may span several: the date partition is the plant's receipt date, the time the source's stamp, so a window near
/ midnight reads the neighbouring dates too.
/ .
/ Standalone, as mapped_books.q is: the HDB process loads it with mapped_books.q (VENDORED_LOAD_OVERLAY).

\d .

/ The window methods, in the order they are documented.
.qetl.mapped.win.methods:`twap_mid`median_mid`ewma_mid

/ How many rows of the table's columns the window reads have indexed in this process: the proof that a probe costs the rows in its
/ window, as .qetl.mapped.depth_reads is for a ladder. A test reads it before and after.
.qetl.mapped.win.rows_read:0

/ Private: the rows of each probe's window in ONE part, found by two bisections: where its rows start, and how many.
/ @param o the table's order
/ @param tob the part, arranged
/ @param probes table of the order's equality keys, t0 and t1
/ @return table from_ix, rows (a count, 0 where the run has no book at or before t1) and quoted (the time of the latest book at or before t1)
/ @private
.qetl.mapped.win.plan:{[o;tob;probes]
    n:count probes;
    ks:-1_o;
    ac:last o;
    none:([] from_ix:n#0; rows:n#0; quoted:n#0Np);
    if[(0=n) or 0=count tob; :none];
    r:.qetl.mapped.runs[o;tob;distinct probes first ks];
    run:(ks xkey r) ks#probes;
    lo:0^run`lo;
    hi:0^run`hi;
    col:tob ac;
    / a run's null times sort first and are no book: the run's books start after them, so neither the window's start nor its
    / book in force at t0 can be one (#3197)
    lo:.qetl.mapped.after[col;lo;hi;n#0Np];
    e:(.qetl.mapped.after[col;lo;hi;probes`t1])-1;
    s:(.qetl.mapped.after[col;lo;hi;probes`t0])-1;
    has:(hi>lo) & e>=lo;
    at:where has;
    / a run's null time sorts first and is no book
    has[at]:not null col e at;
    at:where has;
    / the book in force at t0 starts the window when the run has one; else the run's first book after it
    from_ix:?[s>=lo;s;lo];
    quoted:@[n#0Np;at;:;col e at];
    ([] from_ix:from_ix; rows:?[has;(e-from_ix)+1;0]; quoted:quoted)}

/ Private: the rows of the probes `ix` of a plan, read by index from a part.
/ @param o the table's order
/ @param tob the part
/ @param pl the part's plan
/ @param ix the probes to read, ascending
/ @return table pid (the probe's index), source_time, bid, ask
/ @private
.qetl.mapped.win.take:{[o;tob;pl;ix]
    c:(pl`rows) ix;
    tot:sum c;
    if[0=tot; :([] pid:`long$(); source_time:`timestamp$(); bid:`float$(); ask:`float$())];
    .qetl.mapped.win.rows_read+:tot;
    own:where c;
    off:(sums c)-c;
    pos:(((pl`from_ix) ix) own)+(til tot)-off own;
    ([] pid:ix own; source_time:(tob last o) pos; bid:(tob`bid) pos; ask:(tob`ask) pos)}

/ Private: one series of a window reduced, per probe, by a method.
/ @param method a window method
/ @param tau the ewma's time constant in nanoseconds
/ @param n the number of probes
/ @param pid the probe of each row
/ @param st the start of each row's segment inside its window
/ @param en the end of each row's segment
/ @param t1 the end of each row's window
/ @param v the series
/ @return a float per probe, null where the series has no value in the window
/ @private
.qetl.mapped.win.series:{[method;tau;n;pid;st;en;t1;v]
    ok:not null v;
    lastv:@[n#0n;pid where ok;:;v where ok];
    if[method=`median_mid;
        / a book replaced at its own stamp (en=st) was in force at no moment of the window: it is no book to count, unless it
        / is the probe's last (a book stamped at the window's end, or a window of no length)
        counted:ok and (en>st) or pid<>next pid;
        g:0!select m:med v by pid from ([] pid:pid where counted; v:v where counted);
        :@[n#0n;g`pid;:;g`m]];
    w:$[method=`twap_mid;
        "f"$en-st;
        (exp neg ("f"$t1-en)%tau)-(exp neg ("f"$t1-st)%tau)];
    w:?[ok;w;0f];
    den:@[n#0f;pid;+;w];
    num:@[n#0f;pid;+;w*0f^v];
    / no weight at all - a window of no length - is the value of the latest book that had one
    ?[den>0;num%den;lastv]}

/ A window method over the rows of probes.
/ @param method a window method
/ @param tau the ewma's time constant in nanoseconds (ignored by the others)
/ @param rows table pid, source_time, bid, ask sorted by pid and source_time: the books in force in each window
/ @param t0 the start of each window
/ @param t1 the end of each window
/ @return table bid, ask, mid, one row per window
/ @throws error for a method that is not a window method
/ @eg (.qetl.mapped.win.reduce[`twap_mid;0f;([] pid:0 0; source_time:2026.09.17D10:00:00 2026.09.17D10:00:01; bid:1 3f; ask:2 4f);enlist 2026.09.17D10:00:00;enlist 2026.09.17D10:00:02])`mid  ->  enlist 2.5
.qetl.mapped.win.reduce:{[method;tau;rows;t0;t1]
    if[not method in .qetl.mapped.win.methods; '"mapped_windows: ",string[method]," is not a window method - ",", " sv string .qetl.mapped.win.methods];
    n:count t0;
    pid:rows`pid;
    tm:rows`source_time;
    mid:?[(null rows`bid)|null rows`ask;0n;0.5*((rows`bid)+rows`ask)];
    st:tm|t0 pid;
    en:?[pid=next pid;next tm;t1 pid];
    one:.qetl.mapped.win.series[method;tau;n;pid;st;en;t1 pid];
    ([] bid:one rows`bid; ask:one rows`ask; mid:one mid)}

/ Private: the rows a window keeps, from the books of all its parts: ascending by time, and of those at or before the window's
/ start only the latest, if it is no older than stale there.
/ @param rows table pid, source_time, bid, ask
/ @param t0 the start of each window
/ @param stale how old the book in force at the start may be
/ @return the rows, sorted by pid and source_time, with the early ones cut
/ @private
.qetl.mapped.win.cut:{[rows;t0;stale]
    r:`pid`source_time xasc rows;
    pid:r`pid;
    tm:r`source_time;
    early:tm<=t0 pid;
    drop:early & (((pid=next pid) & (next tm)<=t0 pid) | (t0[pid]-tm)>stale);
    r where not drop}

/ The sources a set of syms has in a list of parts, restricted to some venues and, optionally, to one clock.
/ shortcut: a run is taken to be on its first book's clock, though one source can file unstamped books on `receipt (mapped_books.q);
/ judge the clock row by row in `take` and `events` when a definition must price a source that mixes them.
/ @param o the table's order
/ @param parts a list of arranged tables
/ @param syms the instruments
/ @param venues `all, or the sources that count
/ @param clock a clock the books must be on (`venue, `receipt), or the null symbol for books on any clock
/ @return table of the order's equality keys, distinct
/ @throws error when a clock is asked for and a part has no clock column
/ @eg count .qetl.mapped.win.pairs[`sym`venue`source_time;enlist .qetl.mapped.arrange[`sym`venue`source_time;([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:00; bid:enlist 1f; ask:enlist 2f)];enlist `a;`all;`]  ->  1
.qetl.mapped.win.pairs:{[o;parts;syms;venues;clock]
    ks:-1_o;
    one:{[o;ks;syms;clock;part]
        r:.qetl.mapped.runs[o;part;syms];
        if[null clock; :ks#r];
        if[not `clock in cols part; '"mapped_windows: the books have no clock column, so none can be read on the clock ",string clock];
        ks#r where clock=.qetl.mapped.plain (part`clock) r`lo};
    p:distinct raze one[o;ks;distinct syms;clock] each parts;
    if[not `all~venues; p:p where (p ks 1) in venues];
    p}

/ How many rows `last_on` reads at a time.
.qetl.mapped.win.block:65536

/ The latest row on a clock that passes a condition, for each of some ranges of rows of one table: the ranges of a block are read as one
/ slice of the clock and the condition's pointer, so ranges that overlap - probes of one busy source - read a row once between them, and
/ the heap holds a block and the longest range, whatever the table's size.
/ @param tob an arranged table with a clock
/ @param ck the clock
/ @param pc the condition's pointer column
/ @param at each range's last row
/ @param from each range's first row, inside the same run
/ @return a row per range, null when none is on the clock and passes
/ @eg .qetl.mapped.last_on[([] clock:`venue`receipt`receipt; two_sided_rid:0 1 2);`venue;`two_sided_rid;2 2;0 1]  ->  0 0N
.qetl.mapped.last_on:{[tob;ck;pc;at;from]
    out:count[at]#0N;
    one:{[tob;ck;pc;at;from;i]
        s:min from i;
        r:s+til 1+(max at i)-s;
        good:(ck=.qetl.mapped.plain (tob`clock) r) & r=(tob pc) r;
        last_good:(maxs ?[good;r;-1]) (at i)-s;
        ?[last_good>=from i;last_good;0N]}[tob;ck;pc;at;from];
    todo:where from<=at;
    g:value group (at todo) div .qetl.mapped.win.block;
    {[out;one;i] @[out;i;:;one i]}/[out;count[g]#enlist one;todo g]}

/ Private: the clock an argument dictionary asks for, the null symbol (any clock) when it names none.
/ @private
.qetl.mapped.win.clock_of:{[arg] $[`clock in key arg; arg`clock; `]}

/ The price of each instant under a window method, one row per (instant; venue) with a book in force.
/ @param arg a dictionary: order (the declared sort), parts (arranged tables), syms (an instrument per instant), times (the instants), method, window, tau (ewma, nanoseconds), stale (a timespan), venues (`all or sources), cap (rows read at a time), and optionally clock (only books on it count; any clock without it)
/ @return table tid (the instant's index), the order's venue column, bid, ask, mid - only (instant; venue) pairs whose latest book is no older than stale, and with a price
/ @throws error for a window method not in .qetl.mapped.win.methods, or a window that is not positive
/ @eg count .qetl.mapped.win.windows`order`parts`syms`times`method`window`tau`stale`venues`cap!(`sym`venue`source_time;enlist .qetl.mapped.arrange[`sym`venue`source_time;([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:00; bid:enlist 1f; ask:enlist 2f)];enlist `a;enlist 2026.09.17D10:00:05;`twap_mid;0D00:00:10;0f;0D00:00:10;`all;1000)  ->  1
.qetl.mapped.win.windows:{[arg]
    o:.qetl.mapped.order_of arg`order;
    ks:-1_o;
    method:arg`method;
    w:arg`window;
    if[not w>0D; '"mapped_windows: a window method needs a window above zero, not ",string w];
    syms:arg`syms;
    times:arg`times;
    parts:arg`parts;
    stale:arg`stale;
    pairs:.qetl.mapped.win.pairs[o;parts;syms;arg`venues;.qetl.mapped.win.clock_of arg];
    g:group pairs ks 0;
    sp:(key g)!{[v;i] v i}[pairs ks 1] each value g;
    f:ungroup update s:sp sym from select from ([] tid:til count syms; sym:syms; t1:times) where sym in key sp;
    if[0=count f; :flip (`tid,(ks 1),`bid`ask`mid)!(`long$();`symbol$();`float$();`float$();`float$())];
    probes:(ks,`t0`t1)!(f`sym;f`s;(f`t1)-w;f`t1);
    probes:flip probes;
    pls:.qetl.mapped.win.plan[o;;probes] each parts;
    cnt:sum {x`rows} each pls;
    chunk:0|((sums cnt)-1) div arg`cap;
    quoted:max {x`quoted} each pls;
    one:{[o;parts;pls;probes;method;tau;stale;ix]
        rows:raze {[o;ix;tob;pl] .qetl.mapped.win.take[o;tob;pl;ix]}[o;ix]'[parts;pls];
        t0:(probes`t0) ix;
        t1:(probes`t1) ix;
        kept:.qetl.mapped.win.cut[update pid:ix?pid from rows;t0;stale];
        .qetl.mapped.win.reduce[method;tau;kept;t0;t1]}[o;parts;pls;probes;method;arg`tau;stale];
    ids:distinct chunk;
    res:raze {[chunk;one;c] ix:where chunk=c; ([] ix:ix),'one ix}[chunk;one] each ids;
    res:`ix xasc res;
    out:([] tid:f`tid; venue:f`s; bid:res`bid; ask:res`ask; mid:res`mid; quoted:quoted; t1:f`t1);
    out:select from out where not null quoted, stale>=t1-quoted, not (null bid) & (null ask) & null mid;
    flip (`tid,(ks 1),`bid`ask`mid)!(out`tid;out`venue;out`bid;out`ask;out`mid)}

/ The books' own times in [from, to) of each (sym; venue) run - every change of a book - in each part, read by two bisections
/ per run and indexed.
/ @param arg a dictionary: order, parts, syms, venues (`all or sources), from (inclusive), to (exclusive), and optionally clock (only books on it count)
/ @return table sym, venue, source_time (under the order's column names): one row per book
/ @throws error when to is not after from
/ @eg count .qetl.mapped.win.events`order`parts`syms`venues`from`to!(`sym`venue`source_time;enlist .qetl.mapped.arrange[`sym`venue`source_time;([] sym:enlist `a; venue:enlist `x; source_time:enlist 2026.09.17D10:00:00; bid:enlist 1f; ask:enlist 2f)];enlist `a;`all;2026.09.17D00:00:00;2026.09.18D00:00:00)  ->  1
.qetl.mapped.win.events:{[arg]
    o:.qetl.mapped.order_of arg`order;
    ks:-1_o;
    ac:last o;
    from_t:arg`from;
    to_t:arg`to;
    if[not to_t>from_t; '"mapped_windows: events needs a window with an end after its start"];
    one:{[o;ks;ac;arg;tob]
        p:.qetl.mapped.win.pairs[o;enlist tob;arg`syms;arg`venues;.qetl.mapped.win.clock_of arg];
        empty:flip (ks,ac)!({[tob;c] 0#.qetl.mapped.plain tob c}[tob] each ks,ac);
        if[(0=count p) or 0=count tob; :empty];
        r:.qetl.mapped.runs[o;tob;distinct p first ks];
        r:(ks#p),'(ks xkey r) ks#p;
        r:update lo:0^lo, hi:0^hi from r;
        col:tob ac;
        a:.qetl.mapped.after[col;r`lo;r`hi;(count r)#(arg`from)-1];
        b:.qetl.mapped.after[col;r`lo;r`hi;(count r)#(arg`to)-1];
        c:b-a;
        own:where c;
        pos:(a own)+(til sum c)-((sums c)-c) own;
        flip (ks,ac)!({[r;own;k] r[k] own}[r;own] each ks),enlist col pos}[o;ks;ac;arg];
    raze one each arg`parts}

/ Private: the date partitions of market_data in a range, as the arranged tables the search reads: one date-only select each, so
/ every column stays memory-mapped. The order's own column names come back, with the flat top and the clock.
/ @private
.qetl.mapped.win.market_parts:{[o;lo_d;hi_d]
    have:.qetl.mapped.dates[lo_d;hi_d];
    c:o,`bid`ask,$[`clock in .qetl.mapped.market_columns[]; enlist `clock; `symbol$()];
    sel:c!c;
    .qetl.mapped.part[sel] each have}

/ The window prices of instants, read from the global `market_data`: .qetl.mapped.win.windows over the partitions the windows can
/ touch, which are the dates from the oldest a book in force at a window's start may be (window and stale back) to the last
/ instant's, a skew either side. Run where the market is mapped (the HDB).
/ @param arg as windows, without parts, and with skew: how many days either side of a time's date its books may be stored
/ @return as windows
/ @eg count .qetl.mapped.win.market`order`syms`times`method`window`tau`stale`venues`cap`skew!(`sym`venue`source_time;0#`;0#0Np;`twap_mid;0D00:00:01;0f;0D00:00:10;`all;1000;1)  ->  0
.qetl.mapped.win.market:{[arg]
    o:.qetl.mapped.order_of arg`order;
    if[0=count arg`times; :flip (`tid,(o 1),`bid`ask`mid)!(`long$();`symbol$();`float$();`float$();`float$())];
    skew:arg`skew;
    lo_d:(`date$(min arg`times)-(arg`window)+arg`stale)-skew;
    hi_d:(`date$max arg`times)+skew;
    parts:.qetl.mapped.win.market_parts[o;lo_d;hi_d];
    if[0=count parts; :flip (`tid,(o 1),`bid`ask`mid)!(`long$();`symbol$();`float$();`float$();`float$())];
    .qetl.mapped.win.windows[(`parts _ arg),enlist[`parts]!enlist parts]}

/ The book changes of instruments in a range, read from the global `market_data`: .qetl.mapped.win.events over the partitions the
/ range can touch, a skew either side. Run where the market is mapped (the HDB).
/ @param arg as events, without parts, and with skew
/ @return as events
/ @eg count .qetl.mapped.win.market_events`order`syms`venues`from`to`skew!(`sym`venue`source_time;0#`;`all;2026.09.17D00:00:00;2026.09.18D00:00:00;1)  ->  0
.qetl.mapped.win.market_events:{[arg]
    o:.qetl.mapped.order_of arg`order;
    empty:flip ((-1_o),last o)!(`symbol$();`symbol$();`timestamp$());
    if[0=count arg`syms; :empty];
    skew:arg`skew;
    parts:.qetl.mapped.win.market_parts[o;(`date$arg`from)-skew;(`date$arg`to)+skew];
    if[0=count parts; :empty];
    .qetl.mapped.win.events[(`skew _ arg),enlist[`parts]!enlist parts]}

\d .
