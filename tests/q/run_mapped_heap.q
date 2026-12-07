/ run_mapped_heap.q - the markout twin's heap against a synthetic HDB (#2288). Run as a CHILD process by
/ test_mapped_books.q, or by hand to measure at the scale a deployment runs at:
/ .
/   q tests/q/run_mapped_heap.q build   <dir> <rows per day> <executions>
/   q tests/q/run_mapped_heap.q measure <dir> <rows per day> <executions>
/ .
/ build writes a partitioned HDB: market_data for two dates (the day before the executions' and their own), each
/ <rows per day> rows sorted by sym, source, source_time with p# on sym, the flat top, rid and clock - and NO depth
/ columns at all, so any markout that selected a ladder would fail rather than merely be slow - and an executions
/ table of <executions> fills on the second date. Written a (sym, source) group at a time by appending to the column
/ files, so building ten terabytes' worth of rows needs only one group's memory.
/ .
/ Three more modes put the same questions about a book's DEPTH and give the measurement something to fail on:
/   build_deep <dir> <rows per day>  a day of market_data WITH three-level ladders (nested columns, written whole: keep it to a few million rows)
/   measure_depth <dir> <rows> <books>  the heap `depth_at` adds reading <books> matched books' ladders through their rid
/   measure_copy <dir> <rows> <executions>  the heap the OLD way adds: the same books selected with a where clause beyond the date. It
/                                       materialises every column it names, so it grows with the rows - the control that shows the other
/                                       measurements could have failed
/ .
/ And one for a SELECT with a match and declared columns (#3000):
/   measure_match <dir> <rows> <executions>  gathers the books a `two_sided` match finds for <executions> probes, with market and time read
/                                    through their rids, and prints RESULT|rows|execs|heap added|peak added|mapped|books
/   compress <dir> <rows> <executions>  compresses every column of every market_data partition (gzip, block 17, level 6: the policy's
/                                    own for market_data) - run it between build and measure_match to measure the compressed case
/ .
/ And one for a reference price over a trailing window (#3009):
/   measure_refprice <dir> <rows> <instants>
/                                    the rows of a reference price - twap_mid of the last five seconds, one row a second for <instants>
/                                    seconds from 10:00 - read from the mapped partitions in `cap`-row chunks, held, and printed as
/                                      RESULT|rows|instants|heap added|peak added|mapped|rows produced|window rows read|resident set added
/                                    The heap and the resident set follow the instants produced; the market's rows enter only as
/                                    the window rows the bisections found (the last field), never as a copy of a column.
/ .
/ And one for the reference variants (#2289):
/   measure_variants <dir> <rows> <executions> <variants> <selects>
/                                    the batch priced under <variants> declared variants (vwap at a quantity each, three combines) whose
/                                    SELECTs are <selects> distinct offsets: gathers the books once (.qetl.variant.read), evaluates them all
/                                    and prints  RESULT|rows|execs|heap after the gather|peak|mapped|slice rows|ladder rows read|variants|
/                                    SELECT groups|gather ms|evaluate ms|heap after the evaluate
/ .
/ And one for the trades the anti_spoof combine reads (#3017):
/   build_trades <dir> <rows per day>   a partitioned demo_trades (sym, venue, source_time, price, size) sorted by sym, venue, source_time with p# on sym, rows/1000
/                                    (sym, venue) runs of 1000 trades each: a bigger table is MORE RUNS at the same density, so a window holds the same trades
/   measure_trades <dir> <rows> <probes>  the decayed traded volume for <probes> (sym, venue, instant) over a 5 minute window, read from the
/                                    mapped partition; prints
/                                    RESULT|rows|probes|heap added|0|0|probes that found trades
/   measure_trades_copy <dir> <rows> <probes>  the control: half the syms selected with a where beyond the date, the copy the combine must never make
/ .
/ And one for the snapshots the anti_spoof_persistent combine reads (#3041):
/   build_books <dir> <rows per day>   a partitioned demo_books (sym, source, source_time and three-level ladders) sorted by sym, source, source_time with p# on sym,
/                                    (sym, source) runs of 1000 snapshots each: a bigger table is MORE RUNS at the same density, so a window holds the same snapshots
/   measure_persist <dir> <rows> <probes>  the venue bid and ask of <probes> (sym, venue, instant) over a 5 minute window, read from the mapped partition; prints
/                                    RESULT|rows|probes|heap added|bytes allocated (\ts)|milliseconds|probes that priced|snapshot rows indexed
/                                    "heap added" is after a gc and can miss a copy that was freed again, so the bytes ALLOCATED by the read are reported too
/   measure_books_copy <dir> <rows> <probes>  the control: half the syms selected with a where beyond the date, the copy the combine must never make
/ .
/ measure loads that HDB (memory-mapping it), runs the hdb_fx_markouts source's query against it through a stand-in
/ handle and scores the result with the worker's transform, and prints one line:
/   RESULT|<rows per day>|<executions>|<used bytes the run added>|<peak bytes it added>|<bytes mapped>|<rows scored>
/ `used` is .Q.w[]'s heap after the run less before it, both after a garbage collection, with the run's inputs and
/ outputs still held - what the twin keeps while it holds a window.

args:.z.x;
mode:`$args 0;
dir:args 1;
rows:"J"$args 2;
execs:"J"$args 3;
day:2026.09.17;
before_day:day-1;

/ ---------------------------------------------------------------- the synthetic market
pairs:`EURUSD`GBPUSD`AUDUSD`NZDUSD`USDCAD`USDCHF`USDJPY`USDSEK`USDNOK`USDDKK;
venues:`a`b`c`d;
domain:`#asc distinct pairs,venues,`fx`venue`receipt`LPX;

/ One day of market_data written to its partition, a (sym; source) run at a time.
build_day:{[root;d;n]
    dir:` sv root,(`$string d),`market_data;
    system "mkdir -p ",1_string dir;
    groups:pairs cross venues;
    per:n div count groups;
    names:`time`sym`source`market`source_time`clock`bid`ask`rid`two_sided_rid;
    {[dir;d;per;done;g]
        sy:g 0; so:g 1;
        t:(`timestamp$d)+asc per?86400000000000;
        px:1+per?1f;
        / a quarter of the books have no bid: the condition two_sided fails there, and the pointer of such a row is the latest
        / row of its (sym; source) run - which this chunk is - at or before it that passes (null before the first)
        ok:0<per?4;
        ptr:maxs ?[ok;til per;-1];
        chunk:`time`sym`source`market`source_time`clock`bid`ask`rid`two_sided_rid!(t;per#`sym$sy;per#`sym$so;per#`sym$`fx;t;per#`sym$`venue;?[ok;px;0n];px+0.0002;done+til per;?[ptr>=0;done+ptr;0N]);
        {[dir;c;v] f:` sv dir,c; $[()~key f; f set v; f upsert v]}[dir]'[key chunk;value chunk];
        done+per}[dir;d;per]/[0;groups];
    (` sv dir,`.d) set names;
    / p# on sym: the groups were written in sym order, so the column is grouped
    sf:` sv dir,`sym;
    sf set `p#get sf;
    count get ` sv dir,`rid};

/ The executions on the second day: fills of the pairs at random times between 10:00 and 12:00.
build_executions:{[root;d;n]
    dir:` sv root,(`$string d),`executions;
    system "mkdir -p ",1_string dir;
    t:(`timestamp$d)+36000000000000+asc n?7200000000000;
    e:([] time:t; sym:n?pairs; source_time:t; venue:n#`LPX; side:n?1 -1; size:n#1e6; price:1+n?1f;
        fee:n#0f; fee_ccy:n#`; fill_id:"f",/:string til n; book:n#`; product:n#`; clock:n#`venue);
    (` sv dir,`) set .Q.ens[root;e;`sym];
    n};

/ ---------------------------------------------------------------- build
if[mode=`build;
    root:hsym `$dir;
    system "rm -rf ",dir;
    system "mkdir -p ",dir;
    (` sv root,`sym) set domain;
    `sym set domain;
    build_day[root;before_day;rows div 10];
    build_day[root;day;rows];
    / every partition holds every table, or a query across dates fails
    build_executions[root;before_day;0];
    build_executions[root;day;execs];
    -1 "BUILT|",string rows;
    exit 0];

/ A day with depth: three levels each side, the flat top the first level. Whole-table, so for sizes that fit in memory.
build_deep:{[root;n]
    system "rm -rf ",1_string root;
    system "mkdir -p ",1_string root;
    (` sv root,`sym) set domain;
    `sym set domain;
    t:(`timestamp$day)+asc n?86400000000000;
    px:1+n?1f;
    rows:([] time:t; sym:n?pairs; source:n?venues; market:n#`fx; source_time:t; bid_prices:enlist each px; bid_sizes:n#enlist 1e6 2e6 3e6;
        ask_prices:enlist each px+0.0002; ask_sizes:n#enlist 1e6 2e6 3e6; clock:n#`venue);
    rows:update bid_prices:{x,x-0.0001 0.0002}each px, ask_prices:{x,x+0.0001 0.0002}each px+0.0002 from rows;
    rows:`sym`source`source_time xasc rows;
    rows:update bid:first each bid_prices, ask:first each ask_prices, rid:til count i from rows;
    / every book is two-sided here: each row points at itself
    rows:update two_sided_rid:rid from rows;
    market_data::rows;
    .Q.dpfts[root;day;`sym;`market_data;`sym];
    / the previous day too, so every query can look back across midnight
    market_data::0#rows;
    .Q.dpfts[root;before_day;`sym;`market_data;`sym];
    n};

if[mode=`build_deep;
    build_deep[hsym `$dir;rows];
    -1 "BUILT|",string rows;
    exit 0];

/ Compress every column file of every market_data partition, as the policy does after three days (gzip, 128 KB blocks, level 6):
/ the files are no longer mapped but inflated a block at a time on access. KDB-X only: PeachQ has no -19!.
if[mode=`compress;
    root:hsym `$dir;
    days:key[root] where (string each key root) like "20*";
    one:{[t;c]
        f:` sv t,c;
        g:` sv t,`$string[c],".z";
        -19!(f;g;17;2;6);
        system "mv ",(1_string g)," ",1_string f};
    {[one;root;d] t:` sv root,d,`market_data; one[t] each (key t) except `.d}[one;root] each days;
    -1 "COMPRESSED|",dir;
    exit 0];

/ The trades of #3017: 1000 per (sym, venue) run, runs in sym order, each ascending in time.
trade_venues:`a`b`c`d;
trade_syms:{`$"s",/:string til 1|x div 4}
build_trades:{[root;n]
    nruns:1|n div 1000;
    syms:trade_syms nruns;
    domain_t:`#asc distinct syms,trade_venues;
    system "rm -rf ",1_string root;
    system "mkdir -p ",1_string root;
    (` sv root,`sym) set domain_t;
    `sym set domain_t;
    dir:` sv root,(`$string day),`demo_trades;
    system "mkdir -p ",1_string dir;
    names:`sym`venue`source_time`price`size;
    / the runs of a sym are consecutive: (sym; venue) in order
    one:{[dir;done;g]
        t:(`timestamp$day)+asc 1000?86400000000000;
        chunk:`sym`venue`source_time`price`size!(1000#`sym$g 0;1000#`sym$g 1;t;1+1000?1f;1+1000?100f);
        {[dir;c;v] f:` sv dir,c; $[()~key f; f set v; f upsert v]}[dir]'[key chunk;value chunk];
        done+1000}[dir];
    one/[0;(asc syms) cross trade_venues];
    (` sv dir,`.d) set names;
    sf:` sv dir,`sym;
    sf set `p#get sf;
    count get sf};

if[mode=`build_trades;
    build_trades[hsym `$dir;rows];
    -1 "BUILT|",string rows;
    exit 0];

/ The books of #3041: 1000 snapshots per (sym, source) run, three levels a side, the touch moving among four price points so levels rest and vanish.
build_books:{[root;n]
    nruns:1|n div 1000;
    syms:trade_syms nruns;
    domain_b:`#asc distinct syms,trade_venues;
    system "rm -rf ",1_string root;
    system "mkdir -p ",1_string root;
    (` sv root,`sym) set domain_b;
    `sym set domain_b;
    dir:` sv root,(`$string day),`demo_books;
    system "mkdir -p ",1_string dir;
    names:`sym`source`source_time`bid_prices`bid_sizes`ask_prices`ask_sizes;
    one:{[dir;done;g]
        t:(`timestamp$day)+asc 1000?86400000000000;
        base:100f+1000?4;
        chunk:`sym`source`source_time`bid_prices`bid_sizes`ask_prices`ask_sizes!(1000#`sym$g 0;1000#`sym$g 1;t;base-\:0 1 2f;1000 3#1+9?20f;(base+1f)+\:0 1 2f;1000 3#1+9?20f);
        chunk:flip chunk;
        d:` sv dir,`;
        $[()~key ` sv dir,`.d; d set chunk; d upsert chunk];
        done+1000}[dir];
    one/[0;(asc syms) cross trade_venues];
    (` sv dir,`.d) set names;
    sf:` sv dir,`sym;
    sf set `p#get sf;
    count get sf};

if[mode=`build_books;
    build_books[hsym `$dir;rows];
    -1 "BUILT|",string rows;
    exit 0];

/ ---------------------------------------------------------------- measure
/ The tree first (its paths are relative), then the HDB, which changes the working directory.
system "l src/init.q";
system "l src/etl/init.q";
system "l ",dir;

used:{`long$(.Q.w[])`used};
peak:{`long$(.Q.w[])`peak};
mapped:{`long$(.Q.w[])`mmap};
.Q.gc[];
u0:used[];
p0:peak[];

/ The heap `depth_at` adds reading some matched books' ladders through their rid.
if[mode=`measure_depth;
    probes:([] sym:execs?pairs; time:(`timestamp$day)+43200000000000+execs?3600000000000);
    books:.qetl.mapped.tob_at`order`probes`read_from`skew`venues!(`sym`source`source_time;probes;(`timestamp$day)-1D;1;`all);
    .Q.gc[];
    u0:used[];
    deep:.qetl.mapped.depth_at`books`cols!(books;`bid_prices`ask_prices);
    .Q.gc[];
    -1 "RESULT|",("|" sv string (rows;execs;used[]-u0;0;0;count deep));
    exit 0];

/ The heap a SELECT with a condition and a transform's declared columns adds (#3000): for each probe the search reads the pointer of the
/ latest book at or before it and that book's time - the latest TWO-SIDED book inside an hour - then the gather reads `market` and `time`
/ through the matched books' rids. Flat in the market's rows, and the same on a partition compressed after build/compress: only blocks
/ it indexes are inflated.
if[mode=`measure_match;
    probes:([] sym:execs?pairs; time:(`timestamp$day)+43200000000000+execs?3600000000000);
    groups:enlist (`all;0D;enlist[`two_sided]!enlist 1b;0D01:00:00);
    .Q.gc[];
    u0:used[];
    / .Q.w[]'s peak is not kept on every build, so the field is the process's resident set instead: it counts the mapped pages a
    / search touches and the blocks of a compressed column it inflates, which `used` does not
    rss:{1024*"J"$first system "ps -o rss= -p ",string .z.i};
    p0:rss[];
    r:.qetl.mapped.gather`order`probes`read_from`skew`groups`cols!(.qetl.mapped.market_order[];probes;(`timestamp$day)-1D;1;groups;`market`time);
    .Q.gc[];
    if[r[`reads]<>count r`slice; '"measure_match: read ",string[r`reads]," rows for ",string[count r`slice]," books"];
    if[not all not null r[`slice]`bid; '"measure_match: a matched book fails the condition"];
    -1 "RESULT|",("|" sv string (rows;execs;used[]-u0;rss[]-p0;mapped[];count r`slice));
    exit 0];

/ The heap the decayed volume of some (sym, venue, instant) windows adds, read from the mapped partition by two bisections per probe.
if[mode=`measure_trades;
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_trades; column:`sym`venue`source_time; att:`p``);
    ps:execs;
    syms:trade_syms 1|rows div 1000;
    sy:ps?(25 sublist syms);
    ve:ps?trade_venues;
    at:(`timestamp$day)+3600000000000+ps?72000000000000;
    .qetl.reference.add_trades[`demo_trades;day;select sym, venue, source_time, size from demo_trades where date=day];
    / the next date, empty: a window needs the date its late receipts are stored under registered too (#3342)
    .qetl.reference.add_trades[`demo_trades;day+1;0#select sym, venue, source_time, size from demo_trades where date=day];
    .Q.gc[];
    u0:used[];
    v:.qetl.reference.traded_volume[`measure;`demo_trades;0D00:05;0D00:01;sy;ve;at];
    .Q.gc[];
    -1 "RESULT|",("|" sv string (rows;execs;used[]-u0;0;0;sum v>0f));
    exit 0];

/ The control for measure_trades: the same trades selected with a where beyond the date, which copies the columns it names.
if[mode=`measure_trades_copy;
    pool:trade_syms 1|rows div 1000;
    sy:(1|(count pool) div 2) sublist pool;
    .Q.gc[];
    u0:used[];
    got:select sym, venue, source_time, size from demo_trades where date=day, sym in sy;
    .Q.gc[];
    -1 "RESULT|",("|" sv string (rows;execs;used[]-u0;0;0;count got));
    exit 0];

/ The heap, and the bytes ALLOCATED, a persistence read of some (sym, venue, instant) windows adds: two bisections per probe and the window's rows' ladders indexed.
if[mode=`measure_persist;
    `.qetl.plant.sort_rules upsert ([] table:3#`demo_books; column:`sym`source`source_time; att:`p``);
    ps:execs;
    syms:trade_syms 1|rows div 1000;
    sy:ps?(25 sublist syms);
    ve:ps?trade_venues;
    at:(`timestamp$day)+3600000000000+ps?72000000000000;
    .qetl.reference.add_books[`demo_books;day;select sym, source, source_time, bid_prices, bid_sizes, ask_prices, ask_sizes from demo_books where date=day];
    .qetl.reference.add_books[`demo_books;day+1;0#select sym, source, source_time, bid_prices, bid_sizes, ask_prices, ask_sizes from demo_books where date=day];
    par:`persist_window`tau`level_quantile`level_cap!(0D00:05;0D00:00:30;0.9;0n);
    / one probe first: what a first call allocates once (the code paths, the sym lookups) is not what a probe costs
    .qetl.reference.persist.prices[`measure;`demo_books;par;1#sy;1#ve;1#at];
    .Q.gc[];
    u0:used[];
    r0:.qetl.reference.persist.rows_read;
    ta:system "ts v:.qetl.reference.persist.prices[`measure;`demo_books;par;sy;ve;at]";
    .Q.gc[];
    -1 "RESULT|",("|" sv string (rows;execs;used[]-u0;ta 1;ta 0;sum not null v`bid;.qetl.reference.persist.rows_read-r0));
    exit 0];

/ The control for measure_persist: the same snapshots selected with a where beyond the date, which copies the columns it names - ladders included.
if[mode=`measure_books_copy;
    pool:trade_syms 1|rows div 1000;
    sy:(1|(count pool) div 2) sublist pool;
    .Q.gc[];
    u0:used[];
    ta:system "ts got:select sym, source, source_time, bid_prices, bid_sizes, ask_prices, ask_sizes from demo_books where date=day, sym in sy";
    .Q.gc[];
    -1 "RESULT|",("|" sv string (rows;execs;used[]-u0;ta 1;ta 0;count got));
    exit 0];

/ The heap the OLD way adds: the day's books for the syms selected with a where beyond the date, every column named.
if[mode=`measure_copy;
    got:select source_time, sym, source, bid, ask, clock from market_data where date=day, sym in pairs, source_time>=(`timestamp$day)+43200000000000;
    .Q.gc[];
    -1 "RESULT|",("|" sv string (rows;execs;used[]-u0;0;0;count got));
    exit 0];
/ the stand-in handle runs each query here, as the HDB would
h:{value x};

if[mode=`measure_refprice;
    .qetl.refprice.define[`heap_ref;`sym`rules!(`EURUSD;([] days:enlist `all; from:enlist 00:00; to:enlist 24:00; venues:enlist `all;
        method:enlist `twap_mid; window:enlist 0D00:00:05; every:enlist 0D00:00:01; stale:enlist 0D00:01:00))];
    .qetl.refprice.cap:20000;
    rss:{1024*"J"$first system "ps -o rss= -p ",string .z.i};
    from_t:(`timestamp$day)+36000000000000;
    .Q.gc[];
    u0:used[];
    p0:rss[];
    pk0:peak[];
    r0:.qetl.mapped.win.rows_read;
    out:.qetl.refprice.rows[`heap_ref;.qetl.refprice.hdb h;from_t;from_t+`timespan$1000000000*execs];
    .Q.gc[];
    -1 "RESULT|",("|" sv string (rows;execs;used[]-u0;peak[]-pk0;mapped[];count out;.qetl.mapped.win.rows_read-r0;rss[]-p0));
    exit 0];

/ <variants> variants over the batch: gather once, evaluate all.
if[mode=`measure_variants;
    nv:"J"$args 4;
    ns:"J"$args 5;
    probes:([] sym:execs?pairs; time:(`timestamp$day)+43200000000000+execs?3600000000000);
    reg:{[i;ns]
        n:`$"v",string i;
        qty:1e4*(1+i div 3);
        off:`timespan$1000000000*i mod ns;
        .qetl.reference.register[n;`venues`stale`offset`transform`combine`params!(`all;`spec;off;`vwap;`best`median`wmean i mod 3;enlist[`qty]!enlist qty)];
        n};
    names:reg[;ns] each til nv;
    .Q.gc[];
    u0:used[];
    t0:.z.p;
    r:.qetl.variant.read[h;probes;(`timestamp$day)-1D;1;names;0D01:00:00];
    gms:(`long$.z.p-t0) div 1000000;
    .Q.gc[];
    ug:used[]-u0;
    t1:.z.p;
    res:.qetl.variant.evaluate[names;r`slice;0D01:00:00;probes`sym;probes`time;(count probes)#`venue];
    ems:(`long$.z.p-t1) div 1000000;
    .Q.gc[];
    -1 "RESULT|",("|" sv string (rows;execs;ug;peak[]-p0;mapped[];count r`slice;r`reads;nv;r`groups;gms;ems;used[]-u0));
    exit 0];
got:.qpipe.source.hdb_fx_markouts.query[h;(`timestamp$day);(`timestamp$day)+1D];
out:.qetl.transform.apply[`hdb_fx_markouts_long;got];
m1:mapped[];
.Q.gc[];
u1:used[];
p1:peak[];
-1 "RESULT|",("|" sv string (rows;execs;u1-u0;p1-p0;m1;count out));
exit 0
