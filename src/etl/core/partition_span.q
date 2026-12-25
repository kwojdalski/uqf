/ partition_span.q - which date partitions an HDB read touches (.qetl.io.partition_span, .qetl.io.hdb_dates, #3550).
/ .
/ A reader of an HDB used to send a blanket day either side of the window's UTC dates, so a window of a few hours scanned three
/ partitions, two of them for nothing, and mapped instants to dates by UTC midnight whatever roll the stack files by. Now:
/ .
/   1. the caller maps the window through the stack's calendar (partition_span): the first and last date a row IN the window can
/      sit under if the filter column is the one the HDB is partitioned by;
/   2. the HDB, which runs none of this tree's code, keeps those dates, drops no interior one, and keeps the one partition either side
/      only if its own min and max of the filter column overlap the window (hdb_dates, a self-contained lambda sent as an argument).
/ .
/ No lag is assumed or configured: a venue stamp that the plant filed under the next date (a positive lag) or the previous one (a
/ negative lag) is found because that neighbor's filter column reaches into the window. The query that follows is the old one over
/ fewer dates, so it returns the rows it did: only a partition with no matching row is dropped. What it still cannot see is a lag
/ beyond one day (a row filed two partitions from where its filter column puts it): the old blanket day missed that too.
/ .
/ A file of its own, so no core file depends on the HDB writer for the calendar: only the sources and segment_tools.q call it.

\d .

/ The first and last date a row whose filter time is in [lo;hi) can be filed under when the filter column is the partition column.
/ Instants go through the stack's calendar (scoped_day_of: its shifted roll and DST, or UTC midnight when none is adopted), never
/ `date$, since a stack rolling at 17:00 files 17:30 under the next day. The exclusive end is hi-1: a window ending on a roll does not
/ reach the next date. day_of is monotone, so the two ends are enough. An empty or inverted window answers a pair no date is
/ within, so it reads nothing, never everything. Not covered: an HDB whose calendar is not the stack's in force (every reader
/ of this tree reads the stack's own); the result is still right then while the roll is within a day, hdb_dates reading the neighbors.
/ @param lo inclusive lower bound of the filter column, a finite timestamp
/ @param hi exclusive upper bound, a finite timestamp
/ @return (first date; last date), or (0Wd;-0Wd) for an empty window
/ @throws error when a bound is not a finite timestamp
/ @eg .qetl.io.partition_span[2026.01.02D10:00;2026.01.02D11:00]  ->  2026.01.02 2026.01.02
.qetl.io.partition_span:{[lo;hi]
    if[not (-12h=type lo) and -12h=type hi; '"partition_span: the bounds are timestamps"];
    if[any (null lo,hi) or (lo,hi) in -0W 0Wp; '"partition_span: a window needs two finite bounds - an unbounded read is refused"];
    if[hi<=lo; :(0Wd;-0Wd)];
    .qetl.io.scoped_day_of (lo;hi-1)}

/ The dates of `tbl` to read for a window: partition_span's, and the one date either side of them only when its partition holds
/ a `col` value in [lo;hi). SELF-CONTAINED on purpose - it names no global of this tree, because it is sent to the HDB as an argument
/ (.qetl.source.ipc_span) and runs there, where only plain q exists. min and max ignore nulls, so a null filter value is never
/ the reason a neighbor is kept (the predicate never matched it either); a table or column absent from a neighbor partition keeps nothing of it, and any other error of a neighbor
/ is the window's: it is thrown.
/ @param tbl the table, a symbol
/ @param col the filter column, a symbol
/ @param lo inclusive lower bound
/ @param hi exclusive upper bound
/ @param span partition_span[lo;hi]
/ @return the dates to read, ascending
/ @throws error when a neighbor partition cannot be read (not merely absent)
/ @eg .qetl.io.hdb_dates[`nosuchtable;`time;2026.01.02D10:00;2026.01.02D11:00;2026.01.02 2026.01.02]  ->  ,2026.01.02
.qetl.io.hdb_dates:{[tbl;col;lo;hi;span]
    if[span[0]>span 1; :`date$()];
    cand:(span[0]-1)+til 3+span[1]-span 0;
    edge:cand in (first cand;last cand);
    reach:{[tbl;col;lo;hi;d]
        / not a query: it runs on the HDB inside the logged query this prunes (ipc_span), as a part of it
        go:{[tbl;col;d] ?[tbl;enlist (=;`date;d);0b;`a`b!((min;col);(max;col))]};  / not a query: a part of the logged query this prunes
        r:.[go;(tbl;col;d);{[e] e}];
        n:0;
        / only an ABSENT table or column holds no row: the OS's no such file in that partition, or a name q does not know (the
        / table, `date, the column). Anything else - permission, a corrupt file - is an error of the window, never a short read. A partition being swapped is absent for a
        / moment: a writer's retired copy under <root>.staging says so, and it is waited for (the window fails past two seconds);
        / with no staging area at all nothing swaps, and the absence stands at once.
        while[10h=type r;
            if[r in (string tbl;"date";string col); :0b];  / no such table, not a partitioned one, no such column: no partition holds a row
            if[not r like "*No such file or directory"; 'r];
            / the staging area is a sibling of the root; no area, no swap, and a process that refuses `system` (q -u: a client's
            / call runs under reval) cannot say - either way the absence stands at once, as it did before this looked
            if[not @[{any (string each key `:..) like "*.staging"};::;{[e] 0b}]; :0b];  / no staging beside the root (the usual case), or a q -u that cannot look: no process to start
            stg:@[{(first system "pwd"),".staging"};::;{[e] ""}];
            if[(0=count stg) or ()~key hsym `$stg; :0b];
            n+:1;
            swapping:not ()~key hsym `$stg,"/old/",(string d),"/",string tbl;
            if[(n>=3) and not swapping; :0b];
            if[n>=40; 'r];
            @[system;"sleep 0.05";{[e] ::}];
            r:.[go;(tbl;col;d);{[e] e}]];
        $[0=count r; 0b; [lo_d:first r`a; hi_d:first r`b; (not null lo_d) and (hi_d>=lo) and lo_d<hi]]}[tbl;col;lo;hi];
    ok:not edge;
    ok[where edge]:reach each cand where edge;
    cand where ok}

/ .qetl.source.ipc for a read of a date-partitioned table: `f` also takes the date span the window maps to and hdb_dates to prune the
/ neighbors with, both computed or carried HERE because the far side runs none of this tree's code. The bounds and the span are
/ logged as the window.
/ @param h the handle to the source process
/ @param f the function the source process runs, taking (from_ts;to_ts;span;prune), then calling prune[table;column;from_ts;to_ts;span]
/ @param range_from the inclusive lower bound
/ @param range_to the exclusive upper bound
/ @return what `f` returns on the far side
/ @eg .qetl.source.ipc_span[{value x};{[a;b;s;p] s};2026.01.02D10:00;2026.01.02D11:00]  ->  2026.01.02 2026.01.02
.qetl.source.ipc_span:{[h;f;range_from;range_to]
    span:.qetl.io.partition_span[range_from;range_to];
    .qetl.source.traced_ipc[h;f;(range_from;range_to;span;.qetl.io.hdb_dates);`range_from`range_to`span!(range_from;range_to;span)]}

\d .
