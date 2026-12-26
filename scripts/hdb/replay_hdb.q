/ replay_hdb.q - the engine of `uqs data replay --into-tickerplant`: read a range of an
/ HDB's tables, merge them in event-time order and publish them to a tickerplant
/ at a chosen speed, from this one q process.
/ .
/ Loaded by replay_hdb_main.q, which runs it; a test may load it first and
/ replace a name. Run from the repository root: the two libraries it reuses are
/ loaded by relative path.
/ .
/ WHAT IS REUSED. Publishing is `.qtorq.publish` (scripts/processes/torq_pipeline.q),
/ so the TorQ invariants hold here as they do for a job: the rows go as `.u.upd`
/ takes them, never with a `time` (the plant stamps its own - so on the target
/ `time` is when the row was REPLAYED, and `source_time` is what the venue said),
/ the plant's error text is kept rather than swallowed, and
/ `.qtorq.assert_publishable` refuses a table the target does not define.
/ .
/ THE ORDER. An event's time is its `source_time`, or its plant `time` where the
/ table has none or the row's is null. Within one date partition the tables are
/ merged by that time, ties in the order the tables were named, then in row order
/ (a stable sort). Across partitions the order is partition order: a row belongs
/ to the partition of its plant `time`, and a source_time just across midnight is
/ not moved. A partition is the PLANT's day, which a stack rolling off UTC midnight (17:00 New
/ York is 21:00 or 22:00 UTC) cuts elsewhere than at the UTC date: an event of the range can be
/ filed one partition either side of the UTC dates of its ends, and the HDB does not say what its
/ stack's roll was. So the partitions read are those of the range's dates and one beyond each
/ end, and the event bounds (from, to) cut EVERY partition read: the rows in range are
/ replayed whatever the roll, none is dropped for being filed in a partition the UTC dates
/ do not name, and none outside the range is sent.
/ .
/ MEMORY. A day of books is never loaded. Per partition and table only the event
/ time and the row number of the rows in range are held (16 bytes a row), read
/ a chunk at a time; the rows themselves are read a batch at a time by number.
/ .
/ PACING. Event i is due at  w0 + (e_i - e0) / speed,  where e0 is the first
/ event sent and w0 the wall clock when it was. Speed 0 never waits. A batch is
/ sent once it is due and never early; when the process is behind it does not
/ slip the schedule, it sends at once and the lag is reported (maximum, in ms).
/ .
/ STOP AND RESUME. A stop (file exists, or the stop time has come) is taken
/ between batches and only where the next event is in a LATER microsecond than every
/ one sent (an earlier partition can have sent a later one: a row filed the day before
/ with a source_time past midnight), so a run never stops inside a tie or below an event
/ a resumed run would read again, and only where that event's own
/ date is the partition it is filed in: a --from reads from the partition of its date,
/ so a stop at a row filed the day before (a source_time just past midnight) would
/ lose it, and one filed the day after would send that day's earlier rows twice
/ (GH2-7). A stop asked for there is taken at the next such boundary. The result then names
/ `resume_from`, the first event not sent rounded down to the microsecond (the finest
/ a --from can say): running again with --from resume_from
/ sends exactly the rest, nothing twice and nothing missed. A connection lost in
/ a send fails the run with the same resume point, where a stop would be allowed there,
/ and that batch may have been stored (reported, because it may then be sent twice): an
/ under-claim. A failure where no --from resumes exactly names no resume point, and says why.
/ .
/ Output on stdout: PLAN|json (plan), PROGRESS|json every so often, RESULT|json.
/ A refusal goes to stderr, exit 1.

\l src/etl/core/log.q
\l src/etl/core/io_hdb_whole.q
\l scripts/processes/torq_pipeline.q
\l scripts/hdb/stop_signal.q


/ Events per read of the key columns: the most rows of keys in memory at once.
.qrph.chunk:2000000
/ A batch spans at most this much WALL time (its event span is this times the speed).
.qrph.batch_wall_ns:10000000
/ A wait is cut into slices of this many seconds, so a stop is noticed within one;
/ the last margin_ns before a batch is due is spun, not slept.
.qrph.slice_s:0.2
.qrph.margin_ns:20000000
/ A stop is looked for at most this often (ns), unless the run is waiting anyway.
.qrph.check_ns:50000000

.qrph.root:`
.qrph.halt:`
.qrph.reason:""
.qrph.resume:0Np
.qrph.lastek:-0Wp
.qrph.firstek:0Np
.qrph.e0:0Np
.qrph.w0:0Np
.qrph.rows:(`symbol$())!`long$()
.qrph.drops:(`symbol$())!`long$()
.qrph.batches:0
.qrph.maxlag:0
.qrph.nextcheck:0Np
.qrph.nextprogress:0Wp

.qrph.say:{[tag;doc] -1 tag,"|",.j.j doc;}
.qrph.refuse:{[msg] -2 "replay_hdb: ",msg; exit 1}
.qrph.stamp:{[ts] $[null ts; ""; string ts]}

/ Forget a run's counters, so a second run in one process starts clean.
.qrph.reset:{[]
    .qrph.halt:`; .qrph.reason:""; .qrph.resume:0Np; .qrph.lastek:-0Wp; .qrph.firstek:0Np;
    .qrph.e0:0Np; .qrph.w0:0Np; .qrph.batches:0; .qrph.maxlag:0; .qrph.nextcheck:0Np;
    .qrph.rows:(`symbol$())!`long$(); .qrph.drops:(`symbol$())!`long$();
    .qrph.nextprogress:0Wp; .qrph.ds:`date$(); .qrph.laterc:(`date$())!`timestamp$();}

/ Open the HDB in this process: its tables become globals, mapped lazily.
/ @param root the HDB directory, a path string
.qrph.open:{[root]
    / `cd` first: `\l` refuses a path holding a space ('nyi on KDB-X), as layout.q does (OPSSCR-3)
    system "cd ",root;
    / the root as an absolute path: a relative one, kept as given, named a directory
    / under the root once q is in it, so no partition was found (OPSSCR3-14)
    .qrph.root:hsym `$raze system "cd";
    system "l .";
    .qrph.root}

/ The partitions to read for a range whose end dates are first_day and last_day: those dates and one beyond each end, because
/ the plant's day is cut at its roll, not at the UTC dates the range's ends fall on. A null bound is open.
.qrph.reach:{[first_day;last_day]
    .qrph.partitions[$[null first_day; first_day; first_day-1]; $[null last_day; last_day; last_day+1]]}

/ The partitions on disk, ascending, within [first_day; last_day]; a null bound is open.
.qrph.partitions:{[first_day;last_day]
    k:string key .qrph.root;
    d:asc "D"$k where k like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]";
    d where (d>=$[null first_day;-0Wd;first_day]) and d<=$[null last_day;0Wd;last_day]}

/ A timestamp rounded down to the microsecond: the finest a --from can say (uqs refuses finer).
.qrph.floor_us:{[ts] `timestamp$1000*(`long$ts) div 1000}

/ Whether partition d holds table tn.
.qrph.present:{[tn;d] not ()~key .Q.par[.qrph.root;d;tn]}

/ The column that orders tn's rows: source_time where the table has one, else time.
.qrph.evcol:{[tn] $[`source_time in cols tn; `source_time; `time]}

/ Rows of tn in partition d. Counted by its `time`, never by `i`: KDB-X answers a count of `i` from the table's rows in
/ EVERY partition, and throws at the first that lacks the table.
.qrph.count_rows:{[tn;d]
    r:?[tn;enlist (=;`date;d);0b;(enlist `n)!enlist (count;`time)];
    first r`n}

/ The event times and row numbers of the rows of tn in partition d that lie in
/ [lo; hi), read a chunk at a time. A null lo, or a hi of 0Wp, is open.
/ @return (event times; row numbers), both in row order
.qrph.keys:{[tn;d;lo;hi]
    n:.qrph.count_rows[tn;d];
    ec:.qrph.evcol tn;
    cs:distinct ec,`time;
    ek:`timestamp$(); rw:`long$();
    s:0;
    while[s<n;
        e:(s+.qrph.chunk)&n;
        r:?[tn;((=;`date;d);(within;`i;(enlist;s;e-1)));0b;cs!cs];
        k:$[ec=`time; r`time; ?[null r ec; r`time; r ec]];
        in_range:(k>=lo) and k<hi;
        ek,:k where in_range;
        rw,:s+where in_range;
        s:e];
    (ek;rw)}

/ One partition's events, merged and ordered by event time, ties in table order and then row
/ order (iasc is stable over the tables joined in the order named).
/ @return (event times; table ranks; row numbers)
.qrph.events:{[tabs;d;lo;hi]
    ks:{[d;lo;hi;tn] $[.qrph.present[tn;d]; .qrph.keys[tn;d;lo;hi]; (`timestamp$();`long$())]}[d;lo;hi] each tabs;
    ek:raze ks[;0];
    rw:raze ks[;1];
    tb:raze {[i;k] (count k 0)#i}'[til count ks;ks];
    p:iasc ek;
    (ek p;tb p;rw p)}

/ Rows of tn's partition d numbered rws, in that order, as a table with the columns in `order`. A symbol whose position is past
/ the end of the HDB's domain file is refused, not published as the blank symbol.
.qrph.fetch:{[tn;d;rws;order]
    sr:asc rws;
    r:?[tn;((=;`date;d);(in;`i;sr));0b;order!order];
    {[tn;d;c;v]
        if[(type v) in 0 77h; v:raze v];
        if[(type v) within 20 76h; .qetl.io.require_positions[string[tn],".",string[c]," on ",string d;key v;get key v;v]]
        }[tn;d]'[order;value flip r];
    r sr?rws}

/ The handle to the tickerplant, or null when it cannot be opened.
.qrph.connect:{[host;port;user;secret]
    addr:`$":",host,":",string[port],$[count user; ":",user,":",secret; ""];
    .[{[a] hopen (a;5000)};enlist addr;{[e] 0Ni}]}

/ The columns of tn that a row carries: all but the partition's `date` and the plant's `time`.
.qrph.carried:{[cs] cs except `date`time}

/ The order in which the plant on h takes each table's columns (`.u.upd` is positional).
/ @return a dictionary, table to its columns without `time`
.qrph.order:{[h;tabs] tabs!{[h;tn] .qrph.carried h(cols;tn)}[h] each tabs}

/ What is wrong with publishing the tables into the plant on h: tables it does not define,
/ and column names or types that differ (the order may: it is read off the plant). Empty when
/ nothing is.
/ @return a list of strings
.qrph.preflight:{[h;tabs]
    missing:tabs except h"tables[]";
    if[count missing; :enlist "the tickerplant defines no table ",", " sv string missing];
    raze {[h;tn]
        mine:.qrph.carried cols tn;
        theirs:.qrph.carried h(cols;tn);
        if[not (asc mine)~asc theirs;
            :enlist string[tn],": columns differ - the HDB has ",(" " sv string mine),
                ", the tickerplant ",(" " sv string theirs)];
        mt:exec c!t from 0!meta tn;
        tt:exec c!t from 0!h(meta;tn);
        unequal:{[a;b] (not a=" ") and (not b=" ") and not a=b}'[mt theirs;tt theirs];
        $[any unequal; enlist string[tn],": column types differ at ",", " sv string theirs where unequal; ()]}[h] each tabs}

/ One table's slice of the plan, for a partition.
.qrph.part_rows:{[d;lo;hi;tn]
    if[not .qrph.present[tn;d]; :()];
    k:.qrph.keys[tn;d;lo;hi];
    / min and max of no event are infinities, which are no stamp
    span:$[count k 0; .qrph.stamp each (min;max)@\:k 0; ("";"")];
    enlist `partition`table`rows`first`last!(string d;string tn;count k 0;span 0;span 1)}

/ The partitions of the range's own dates that lack one of the tables, which a run skips: named, so a day a table was
/ never recorded on is not read as a day it was empty. One read only for its reach is not the range's, and is not named.
/ @param c the request
/ @return a list of dictionaries: partition, table
.qrph.absent:{[c]
    raze {[c;d] lacks:(c`tabs) where not .qrph.present[;d] each c`tabs;
        {[d;tn] `partition`table!(string d;string tn)}[d] each lacks}[c] each .qrph.partitions[c`first;c`last]}

/ The plan: per partition and table, the rows in range and their event span, and the tables a partition lacks. Reads the
/ key columns only, and publishes nothing.
/ @param c the request
/ @return the PLAN document
.qrph.report:{[c]
    ds:.qrph.reach[c`first;c`last];
    rows:();
    nd:count ds;
    i:0;
    while[i<nd;
        rows,:raze .qrph.part_rows[ds i;.qrph.lower c;c`hi] each c`tabs;
        i+:1];
    / a partition read only for reach, with nothing in range, is no row: the plan names where the range's rows are
    if[count rows; rows:rows where (0<rows`rows) or ("D"$rows`partition) within (-0Wd^c`first;0Wd^c`last)];
    / no partition or no table in range is no row: rows is then the empty list, which has no `rows (OPSSCR-5)
    `hdb`speed`partitions`rows`absent`total_rows!(1_string .qrph.root;c`speed;string ds;rows;.qrph.absent c;$[count rows; sum rows`rows; 0])}

/ Why the run should stop before the next batch: uqs was signalled or is gone (stop_signal.q; c`signal, which a wait
/ that cannot be resumed from clears), the stop file exists, or the stop time has come. "" otherwise.
.qrph.stop_reason:{[c]
    if[c`signal; if[count why:.qstop.reason[]; :why]];
    if[count c`stopfile; if[not ()~key hsym `$c`stopfile; :"the stop file ",(c`stopfile)," exists"]];
    if[not null c`stopat; if[.z.p>=c`stopat; :"the stop time has passed"]];
    ""}

/ Wait until `due`, in slices so that a stop is noticed.
/ @return the reason to stop, or "" once due
.qrph.wait:{[c;due]
    while[due>.z.p;
        why:.qrph.stop_reason c;
        if[count why; :why];
        rem:due-.z.p;
        slice:`long$.qrph.slice_s*1e9;
        $[rem>slice+.qrph.margin_ns; system "sleep ",string .qrph.slice_s;
          rem>.qrph.margin_ns; system "sleep ",string 1e-9*(rem-.qrph.margin_ns);
          ::]];
    ""}

/ Send one batch: rows rws of table rank ti in partition d. A batch the plant refuses is
/ counted as dropped and the run goes on; a connection that is gone ends it.
/ @return 1b to go on, 0b when the connection is gone
.qrph.send:{[c;d;ti;rws]
    tn:(c`tabs) ti;
    r:.[{(1b;.qrph.fetch[x;y;z 0;z 1])};(tn;d;(rws;(c`order) tn));{[e] (0b;e)}];
    if[not first r; .qrph.reason:"a batch could not be read: ",last r; :0b];
    r:last r;
    o:.[{[h;tn;r] (1b;.qtorq.publish[h;tn;r])};(c`h;tn;r);{[e] (0b;e)}];
    if[first o; .qrph.rows[tn]:(0j^.qrph.rows tn)+count rws; :1b];
    if[not (c`h) in key .z.W; .qrph.reason:"the connection to the tickerplant was lost (that batch may have been stored): ",last o; :0b];
    .qrph.drops[tn]:(0j^.qrph.drops tn)+count rws;
    -2 "replay_hdb: the tickerplant refused ",string[count rws]," ",string[tn]," rows: ",last o;
    1b}

/ The instant `every` seconds from now, 0Wp when that is past q's last instant (it would wrap to the 1700s and be due at once).
/ @param every seconds, a float
/ @return a timestamp
.qrph.after:{[every] $[(1e9*every)>=`float$0Wp-.z.p; 0Wp; .z.p+`long$1e9*every]}

/ A progress line, and the time of the next.
.qrph.progress:{[c;at]
    .qrph.say["PROGRESS";`event_time`rows`drops`max_lag_ms!(.qrph.stamp at;.qrph.rows;.qrph.drops;.qrph.maxlag%1000000)];
    .qrph.nextprogress:.qrph.after c`every;}

/ The earliest event of the partitions this run still has to play after d, from the run's lower cut (0Wp when none).
/ Read once per partition, and only when a stop asks for it.
/ @return a timestamp
.qrph.later:{[c;d]
    if[not d in key .qrph.laterc;
        rest:.qrph.ds where .qrph.ds>d;
        .qrph.laterc[d]:min 0Wp,{[c;p] $[count e:(.qrph.events[c`tabs;p;.qrph.lower c;c`hi]) 0; first e; 0Wp]}[c] each rest];
    .qrph.laterc d}

/ One batch, events [s; e) of the ordered partition: stop check, pace, send, account.
/ A stop is taken only where the next event is later than the last one sent.
.qrph.step:{[c;d;ek;tb;rw;s;e]
    / lastek is the latest event sent, not the last: partitions overlap at their edges
    boundary:.qrph.lastek<.qrph.floor_us ek s;
    / a --from resumes exactly only from an event filed in the partition of its own date (GH2-7)
    own:d=`date$ek s;
    stoppable:boundary and own;
    why:"";
    if[stoppable and .z.p>.qrph.nextcheck; why:.qrph.stop_reason c; .qrph.nextcheck:.z.p+.qrph.check_ns];
    / a stop is also taken only where no partition still to come holds an event before this one: a --from
    / cuts every partition at its time, so those rows would be skipped by the resumed run (Q2)
    if[(0<count why) and own; if[.qrph.later[c;d]<ek s; why:""]];
    if[null .qrph.w0; .qrph.e0:ek s; .qrph.w0:.z.p; .qrph.firstek:ek s];
    due:$[0<c`speed; .qrph.w0+(`long$(ek[s]-.qrph.e0)%c`speed); .z.p];
    / paced either way; only a boundary that can be resumed from - own, and no later partition holding an earlier
    / event (Q2) - is waited out with an eye on a stop
    if[(0=count why) and boundary and 0<c`speed;
        asked:(0<count getenv`UQF_STOP_FILE) or (0<count c`stopfile) or not null c`stopat;
        why:.qrph.wait[$[own and asked and not .qrph.later[c;d]<ek s; c; @[c;`stopfile`stopat`signal;:;("";0Np;0b)]];due]];
    if[count why; .qrph.halt:`stopped; .qrph.reason:why; .qrph.resume:.qrph.floor_us ek s; :()];
    if[0<c`speed; .qrph.maxlag|:0|.z.p-due];
    if[not .qrph.send[c;d;tb s;rw s+til e-s];
        .qrph.halt:`failed;
        / resumable only where a stop would be: its rules, in the same order
        no:$[not own; "the next event, ",string[ek s],", is filed in partition ",string d;
            not boundary; "the batch starts in the microsecond of an event already sent, ",string ek s;
            .qrph.later[c;d]<ek s; "a partition still to come holds an event before ",string ek s;
            ""];
        $[count no; .qrph.reason,:"; no --from resumes it exactly: ",no; .qrph.resume:.qrph.floor_us ek s];
        :()];
    .qrph.lastek|:ek e-1;
    .qrph.batches+:1;
    if[.z.p>.qrph.nextprogress; .qrph.progress[c;ek e-1]];}

/ Publish one partition's events in batches: of one table, at most maxrows, and (when paced) at
/ most batch_wall_ns of wall time. Sets .qrph.halt when the run stops.
.qrph.play:{[c;d;lo;hi]
    ev:.qrph.events[c`tabs;d;lo;hi];
    ek:ev 0; tb:ev 1; rw:ev 2;
    n:count ek;
    if[0=n; :()];
    rs:where tb<>prev tb;
    re:(1_rs),n;
    span:`long$.qrph.batch_wall_ns*c`speed;
    k:0;
    while[(k<count rs) and null .qrph.halt;
        s:rs k;
        while[(s<re k) and null .qrph.halt;
            e:(re k)&s+c`maxrows;
            if[0<c`speed; e:(e&1+ek bin ek[s]+span)|s+1];
            .qrph.step[c;d;ek;tb;rw;s;e];
            s:e];
        k+:1];}

/ The lower event-time cut of every partition of a run: the range's start or the start offset, whichever is later (a start offset
/ is seconds of EVENT time skipped from the range's start, whatever days they span). Every partition, not only the first: the
/ plant's day is cut at its roll, so a partition a run reaches into can hold events before the range (see the header).
/ @param c the request
/ @return a timestamp
.qrph.lower:{[c] c[`lo]|c`thr}

/ Run the replay of the request c over every partition in its range.
/ @return the RESULT document
.qrph.apply:{[c]
    .qrph.reset[];
    c[`signal]:1b;
    ds:.qrph.reach[c`first;c`last];
    .qrph.ds:ds;
    .qrph.nextprogress:$[0<c`every; .qrph.after c`every; 0Wp];
    t0:.z.p;
    nd:count ds;
    i:0;
    while[(i<nd) and null .qrph.halt;
        .qrph.play[c;ds i;.qrph.lower c;c`hi];
        i+:1];
    state:$[null .qrph.halt; `completed; .qrph.halt];
    `state`reason`rows`drops`batches`max_lag_ms`wall_seconds`first_event`last_event`resume_from!(
        state;.qrph.reason;.qrph.rows;.qrph.drops;.qrph.batches;.qrph.maxlag%1000000;1e-9*(.z.p-t0);
        .qrph.stamp .qrph.firstek;$[.qrph.lastek=-0Wp; ""; .qrph.stamp .qrph.lastek];.qrph.stamp .qrph.resume)}
