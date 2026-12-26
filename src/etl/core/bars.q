/ bars.q - the job kind that aggregates a stream into fixed-width time windows
/ (.qetl.job.stream.bars, #946): OHLC, VWAP and volume per interval.
/ .
/ WHY A KIND. Time bars are the commonest derived table on a desk, and a
/ hand-written one meets the same three problems every time: a row that
/ arrives after its window should have closed, the last window of the day
/ that nothing closes, and a restart that must neither lose the open windows
/ nor publish the closed ones again. The shell owns those; an instance
/ declares what differs - the input table, the grouping, the width, how late
/ a row may be, and the aggregation.
/ .
/ THE TRANSFORM IS THE AGGREGATION, and the only thing a backfill twin shares.
/ It is a declared .qetl.transform with ONE input: the input table's rows
/ with a `bar_start` column the shell adds (assign), one row per group per
/ window out, carrying the grouping columns and `bar_start`. Rows reach it in
/ arrival order and it must not depend on that: a late row amends a window
/ that is still open, so open/close are by event time.
/ .
/ WINDOWS ARE HALF-OPEN, [bar_start, bar_start+width), on the event time: a
/ row exactly at a boundary belongs to the window that STARTS there. A window
/ with no rows has no bar - nothing is published for an empty interval.
/ .
/ LATENESS. A window closes, and its bar is published once, when its end plus
/ the allowed lateness has passed on the process clock. A row the plant stamped
/ before that amends the still-open window; one stamped after, or whose bar is
/ already out when the job reaches it, is dropped and logged (the `dropped`
/ ledger), because the bar it belongs to is out (#2459: on the stamp, never on
/ when a job behind its queue got to the row). On
/ the plant's own `time` there is no receipt stamp to judge by, so a row is
/ dropped only when its window has actually closed (#2423), which the job
/ remembers for a day. A
/ window is also closed at end of day (on_endofday, #943), for every window of
/ the day that ended, whatever its lateness: the open window must not wait for
/ a tick that, at the day's roll, belongs to the next day. That is why a width
/ must divide an hour (#2422, #3429): windows are cut on q's epoch, a midnight,
/ and the plant rolls on a whole UTC hour (17:00 New York is 21:00 or 22:00
/ UTC, #3261), so no window straddles the roll and every window end of day
/ closes has ended. A width that divides only a day (2h, 8h) would straddle a
/ 21:00 roll; a plant rolling off the whole hour is warned of at end of day.
/ .
/ REPLAY. The job subscribes to its own output as well and replays with it
/ (restore_from, #943): a replayed bar evicts its window's rows, so a restart
/ re-buffers the windows that were open and publishes none that were closed.
/ During a replay the process clock is not consulted - the log's rows are old
/ by then. A row is late if the log already holds the window's bar, or if the
/ window had closed by the row's own receipt time (its `time` stamp, when that
/ is not the event time), as it had when the row arrived live (#993).
/ A replayed row of a window whose bar the log holds is left out but not recorded
/ as late, whichever log TorQ replays first (#3153): it was in that bar.
/ .
/ PUBLISH BEFORE EVICT. The runner's safe timer swallows an error, so a
/ publish that throws leaves the windows buffered for the next tick.
/ .
/ REGISTERED AS A STREAMING JOB: define performs .qetl.job.stream.define
/ itself, so an instance cannot declare its edges apart from its contract.

\d .

/ name -> its declaration, ENLISTED, for the reason .qetl.job.stream.jobs enlists.
.qetl.job.stream.bars.registry:(`symbol$())!();

.qetl.job.stream.registries:distinct .qetl.job.stream.registries,`.qetl.job.stream.bars.registry;
.qetl.job.stream.owning_registries:distinct .qetl.job.stream.owning_registries,`.qetl.job.stream.bars.registry;

/ What every bars job declares.
.qetl.job.stream.bars.required_keys:`events`transform`outputs`width`lateness`period

/ What it may declare besides: the grouping columns (default `sym) and the
/ column the window is read from (default `time), and when end of day closes (default `close, every window of
/ the day that ended; `lateness keeps a window open until its end plus the lateness, for a job whose rows land after the roll).
/ `owns` (column -> value) marks the job's own rows on an output table it shares
/ with another job, and is required then (#3153): the shell reads that table back as its own.
.qetl.job.stream.bars.optional_keys:`procname`by`event_time`owns`end_of_day,.qetl.job.stream.passthrough_keys

/ What define installs in .qpipe.job.<name>: pending (rows of windows still
/ open), closed (windows published, until their lateness has passed on the log clock),
/ dropped (late rows, with the reason), publish (the seam), now (the clock),
/ on_batch, close_ready[now], on_timer, on_endofday[date], open_roll (the plant's roll of a day end of day left
/ windows of open, null when none) and closed_before (the last roll end of day `close closed every window before).
.qetl.job.stream.bars.installed:`pending`closed`dropped`publish`now`on_batch`close_ready`on_timer`on_endofday`open_roll`closed_before

/ The window start of each row: its event time floored to a multiple of width.
/ The twin's transform calls this too, so a window is cut one way.
/ @param width the bar width, a timespan
/ @param tc the event-time column
/ @param x a table carrying tc
/ @return x with a bar_start column
/ @eg (.qetl.job.stream.bars.assign[0D00:01;`t;([] t:enlist 2026.10.09D10:00:59)])`bar_start  ->  ,2026.10.09D10:00:00
.qetl.job.stream.bars.assign:{[width;tc;x]
    / xbar, not `div`: PeachQ divides longs through floats, which at a
    / nanosecond timestamp's magnitude moves a row across a window boundary
    flip @[flip x;`bar_start;:;width xbar x tc]}  / not qSQL: a width or x column would shadow the parameter

/ Declare a job that aggregates a stream into time bars.
/ @param name the job's name
/ @param decl dict of procname, events (the table aggregated), transform (one
/   input, the events plus bar_start), outputs (a one-table symbol list: the bar table), width (dividing
/   an hour) and lateness (timespans, lateness may be 0D), period (the timer, how often
/   closed windows are looked for); optionally procname (default `<name>1), by (grouping columns, default
/   `sym), event_time (default `time), owns (column -> value marking its own rows
/   on an output shared with another job, #3153), and the passthrough options of
/   .qetl.job.stream.define (start_with_all, note, on_start, check with on_fail)
/ @return the name
/ @throws error naming the first problem found
.qetl.job.stream.bars.define:{[name;decl]
    .qetl.declared.require_form["bars job";name;decl];
    who:"define: bars job ",string[name];
    .qetl.job.stream.refuse_publishes[who;decl];
    decl:.qetl.job.stream.with_lateness[who;decl];
    .qetl.declared.refuse_unknown[who;"a bars job";decl;.qetl.job.stream.bars.required_keys,.qetl.job.stream.bars.optional_keys];
    / before anything is written in the job's namespace: a refused re-declaration
    / of a live job must leave its buffers and wired publish as they were (#2858)
    .qetl.job.stream.refuse_taken[who;name;decl];
    missing:.qetl.job.stream.bars.required_keys where not .qetl.job.stream.bars.required_keys in key decl;
    if[count missing; 'who," is missing ",", " sv string missing];
    if[not all -11h=type each decl`events`transform;
        'who,"'s events, transform must each be one table or transform name, a symbol"];
    if[not $[11h=type decl`outputs; 1=count decl`outputs; 0b];
        'who,"'s outputs must be a symbol list of exactly one table - the table it publishes, e.g. enlist `my_table"];
    if[not $[-16h=type decl`width; 0D<decl`width; 0b];
        'who,"'s width must be a positive timespan"];
    / windows are cut on q's epoch, a midnight, and the plant rolls on a whole UTC hour (#3261): only a width that
    / divides an hour makes a window end at the roll, which end of day closes every window by (#2422, #3429)
    if[0<>(`long$0D01) mod `long$decl`width;
        'who,"'s width ",string[decl`width]," does not divide an hour - a window would straddle the plant's roll, and end of day would close it early"];
    if[not $[-16h=type decl`lateness; 0D<=decl`lateness; 0b];
        'who,"'s lateness must be a timespan, 0D for none"];
    if[not $[-16h=type decl`period; 0D<decl`period; 0b];
        'who,"'s period must be a positive timespan"];
    t:.qetl.transform.require[who;decl`transform];
    if[1<>count t`inputs; 'who,"'s transform takes ",string[count t`inputs]," inputs - it takes one: the events plus bar_start"];
    .qetl.job.stream.refuse_output_mismatch[who;decl`outputs;t`output];
    if[`by in key decl; .qetl.declared.require_symbols[who;`by;decl`by;"the grouping columns"]];
    d:`by`event_time`end_of_day!(enlist `sym;`time;`close);
    d:d,decl,enlist[`by]!enlist (),$[`by in key decl; decl`by; `sym];
    in_cols:cols first value t`inputs;
    if[not -11h=type d`event_time; 'who,"'s event_time must be one column name, a symbol"];
    if[not d[`end_of_day] in `close`lateness; 'who,"'s end_of_day must be `close or `lateness"];
    needs:distinct d[`by],(d`event_time),`bar_start;
    if[count lacks:needs except in_cols;
        'who,"'s transform input carries no ",(", " sv string lacks)];
    / the windows are cut on it: any other type throws a bare 'type on every batch (#2855)
    .qetl.job.stream.require_timestamp[who;`event_time;d`event_time;first value t`inputs;"the transform's input"];
    if[count lacks:(d[`by],`bar_start) except cols t`output;
        'who,"'s transform output carries no ",(", " sv string lacks)," - they name the window the bar closes"];
    / last of the checks, so a malformed key is named before a shared output is refused
    .qetl.job.stream.refuse_shared_output[who;name;decl;t`output];
    d[`input]:first key t`inputs;
    ns:.qetl.job.stream.namespace name;
    ev0:0#first value t`inputs;
    (` sv ns,`pending) set ev0;
    (` sv ns,`closed) set (d[`by],`bar_start)#ev0;
    (` sv ns,`dropped) set update reason:`symbol$() from ev0;
    (` sv ns,`publish) set .qetl.job.stream.unwired name;
    (` sv ns,`open_roll) set 0Np;
    (` sv ns,`closed_before) set 0Np;
    / .z.p, as horizon.q: .u.upd stamps rows in UTC. A function, so a test can stand a time in.
    (` sv ns,`now) set {[] .z.p};
    (` sv ns,`on_batch) set .qetl.job.stream.bars.on_batch[name;;];
    (` sv ns,`close_ready) set .qetl.job.stream.bars.close_ready[name;];
    (` sv ns,`on_endofday) set .qetl.job.stream.bars.end_of_day[name;];
    (` sv ns,`on_timer) set {[ns;tick] (get ` sv ns,`close_ready) (get ` sv ns,`now)[]}[ns]; / noqa: QF016 on_timer callback signature
    / the buffers and ledgers, so `reset` empties exactly what define made (#967)
    extra:(.qetl.job.stream.passthrough decl),enlist[`state]!enlist `pending`closed`dropped`open_roll`closed_before;
    .qetl.job.stream.define[name;(`procname`subscribe_to`outputs`on_batch`period`on_timer`transform`on_endofday`replay`restore_from!(
        .qetl.job.procname_of[name;decl];
        enlist decl`events;
        decl`outputs;
        get ` sv ns,`on_batch;
        decl`period;
        get ` sv ns,`on_timer;
        decl`transform;
        get ` sv ns,`on_endofday;
        1b;
        decl`outputs)),extra];
    .qetl.job.stream.bars.registry[name]:enlist d;
    name}

/ One bars job's declaration, or a refusal naming it.
/ @param name the job
/ @return the declaration dict, with its defaults filled in
/ @throws error when nothing was defined under that name
/ @eg .qetl.job.stream.bars.def[`exec_bars]`width  ->  0D00:01:00.000000000
.qetl.job.stream.bars.def:{[name]
    .qetl.declared.require_defined["bars job";name;key .qetl.job.stream.bars.registry];
    first .qetl.job.stream.bars.registry name}

/ Every defined bars job.
/ @return a symbol vector
/ @eg `exec_bars in .qetl.job.stream.bars.defined[]  ->  1b
.qetl.job.stream.bars.defined:{[] key .qetl.job.stream.bars.registry}

/ Private: how long after its window's end the log clock refuses a row, and so how long (on
/ that clock) a closed window is remembered: the lateness. On the plant's own `time` the lateness is 0D,
/ but the plant stamps a row before the job sees it, so the clock passes a window's end
/ before its last rows land (#2423): there a row is refused only when its window is out
/ (in `closed`), which is remembered for a day, the clock refusing only a row a day late.
/ @private
.qetl.job.stream.bars.refuse_after:{[d] $[`time=d`event_time; 1D|d`lateness; d`lateness]}

/ Private: a table's key columns as a list of rows, so membership is one `in`.
/ @private
.qetl.job.stream.bars.wkey:{[cs;t] flip value flip cs#t}

/ Private: which rows of x name a window held in c (both carrying the key columns ck). Only the rows of c whose
/ bar_start is one of x's are compared as rows: a bars job on the plant's `time` remembers a day of closed windows,
/ and a general-list `in` over all of them cost ~75ns a closed row on every batch (#3429).
/ @private
.qetl.job.stream.bars.held:{[ck;x;c]
    c:c where c[`bar_start] in distinct x`bar_start;
    $[count c; .qetl.job.stream.bars.wkey[ck;x] in .qetl.job.stream.bars.wkey[ck;c]; (count x)#0b]}

/ Private: buffer one batch of events - cut to the window each row belongs to,
/ and refused when that window is already out - or, for the bar table, record
/ the windows it holds as published. A batch on any other table is ignored.
/ @private
.qetl.job.stream.bars.on_batch:{[name;t;x]
    d:.qetl.job.stream.bars.def[name];
    ns:.qetl.job.stream.namespace name;
    ck:d[`by],`bar_start;
    / only the job's own bars: a table shared with another job holds its bars too (#3153)
    if[t=first d`outputs; :.qetl.job.stream.bars.mark_published[ns;ck;.qetl.job.stream.own_rows[d;x]]];
    if[(t<>d`events) or 0=count x; :()];
    pq:` sv ns,`pending;
    now:(get ` sv ns,`now)[];
    / the clock the row met, from the shell's log clock (#994): the plant's
    / receipt stamp `time`, live and in a replay, so a row is late exactly when it
    / was live (#993, #2459). Without a distinct stamp (event_time is `time, or no
    / `time`) only the log's own bars say a window is out.
    / Read before the projection below, which drops `time` when the job does not keep it.
    rcv:.qetl.job.stream.clock_of[now;x];
    x:.qetl.job.stream.bars.assign[d`width;d`event_time;(cols[get pq] except `bar_start)#x];
    x:(cols get pq)#x;
    / a row with no event time has no window: refused by that name, never called late (#3199)
    blank:null x d`event_time;
    if[any blank;
        (` sv ns,`dropped) set -1000 sublist (get ` sv ns,`dropped),update reason:`no_event_time from x where blank;
        .qetl.log.ch.warn[`transform;"row dropped - it has no event time to window it on";(enlist[`transform]!enlist name),`rows`event_time!("j"$sum blank;d`event_time)];
        x:x where not blank; rcv:rcv where not blank];
    / a window of a day end of day `close closed is out, whether or not it had a bar (#3337)
    stale:((x[`bar_start]+(d`width)+.qetl.job.stream.bars.refuse_after[d])<=rcv) | x[`bar_start]<get ` sv ns,`closed_before;
    out:stale | .qetl.job.stream.bars.held[ck;x;get ` sv ns,`closed];
    / replaying, a row of a window whose bar the log already holds is in that bar, not late:
    / TorQ replays a day table by table, the output's log before the input's (#3153), and
    / in the other order the bar evicts the row without a word
    late:$[.qetl.job.stream.replaying; stale; out];
    if[any late;
        gone:x where late;
        (` sv ns,`dropped) set -1000 sublist (get ` sv ns,`dropped),update reason:`late from gone;
        .qetl.log.ch.warn[`transform;"late row dropped - its bar is already out";(enlist[`transform]!enlist name),`rows`first_window!(count gone;min gone`bar_start)]];
    pq insert x where not out;
    / Forget a closed window once the log clock has passed its end plus the
    / allowance: a row stamped since is refused by `stale` alone. On the log clock,
    / not the timer's `now`: a job behind its queue still holds rows stamped before
    / the timer closed their window, and must refuse them, as a replay does (#2459).
    / Rebuilt only once the oldest has aged out, not on every batch (#3429).
    if[count stamps:rcv where not null rcv;
        cq:` sv ns,`closed;
        ends:((d`width)+.qetl.job.stream.bars.refuse_after[d])+(get cq)`bar_start;
        if[$[count ends; (min ends)<=max stamps; 0b]; cq set (get cq) where ends>max stamps]];
    }

/ Private: windows the log or the plant says are published: evict their
/ rows (a restart re-buffered them) and remember them as closed.
/ @private
.qetl.job.stream.bars.mark_published:{[ns;ck;x]
    if[0=count x; :()];
    pq:` sv ns,`pending; cq:` sv ns,`closed;
    .qetl.job.stream.evict[pq;.qetl.job.stream.bars.held[ck;get pq;x]];
    new:distinct (ck#x) where not .qetl.job.stream.bars.held[ck;x;get cq];
    cq insert new;
    }

/ Private: the transform's bars for `ready`. When the batched call throws, each window is aggregated on its own: one
/ whose rows throw is dropped with reason `transform_failed` and the error logged, and the others go on - one bad
/ window must not hold every key's for ever, as horizon scores each event alone (#3149, #3337).
/ @private
.qetl.job.stream.bars.aggregate:{[name;d;ns;ready]
    f:{[d;r] (1b;.qetl.transform.apply[d`transform;enlist[d`input]!enlist r])}[d];
    r:@[f;ready;{[e] (0b;e)}];
    if[first r; :last r];
    g:value group .qetl.job.stream.bars.wkey[d[`by],`bar_start;ready];
    rs:@[f;;{[e] (0b;e)}] each ready g;
    bad:raze g where not ok:first each rs;
    (` sv ns,`dropped) set -1000 sublist (get ` sv ns,`dropped),update reason:`transform_failed from ready bad;
    .qetl.log.ch.warn[`transform;"a window's transform threw - it is dropped, the other windows are published";
        (enlist[`transform]!enlist name),`rows`first_window`error!(count bad;min ready[`bar_start] bad;300 sublist last first rs where not ok)];
    raze last each rs where ok}

/ Private: aggregate, publish and then evict the pending rows `pick` selects -
/ whole windows, so a window is never published twice - and remember them as
/ closed.
/ @private
.qetl.job.stream.bars.close_windows:{[name;pick]
    d:.qetl.job.stream.bars.def[name];
    ns:.qetl.job.stream.namespace name;
    pq:` sv ns,`pending; ck:d[`by],`bar_start;
    mask:pick get pq;
    if[not any mask; :0];
    ready:(get pq) where mask;
    out:.qetl.job.stream.bars.aggregate[name;d;ns;ready];
    w0:.qetl.metrics.total_of[name;`withheld_batches];
    if[count out; (get ` sv ns,`publish)[first d`outputs;out]];
    / the seam withholds by returning: a check that held the bars whole (on_fail `hold) leaves their windows open for
    / the next tick, as horizon does - evicted and marked closed, they could never be published (#3261)
    if[.qetl.job.stream.withheld_whole[name;w0]; :0];
    (` sv ns,`closed) insert distinct ck#ready;
    .qetl.job.stream.evict[pq;mask];
    count out}

/ Private: the UTC instant the plant began the log of the day after `dt` - its own roll, asked of the transport's
/ plant_roll (#2191), never UTC midnight, which is not the roll of a plant in another zone. The hook names the log the
/ plant is on now, which at end of day is that one. A hook that cannot say (it throws, or gives no instant) falls back on
/ the last roll it did report moved by whole days to the job's own clock: end of day fires at the roll, so the roll is
/ the last one plus the whole days nearest the clock, whatever the zone (17:00 New York is 21:00 or 22:00 UTC, Auckland
/ 11:00 or 12:00 the day before). Not on a replay, where the clock is the replaying process's own and says nothing of the
/ day: there the roll nearest dt+1's UTC midnight. A job with no hook, or one that never reported a roll, falls back to
/ that midnight, and so does a result more than two days from it (an end of day queued days late, whose clock is days past it).
/ Known limit: with the hook down AND an end of day handled over about 12h after the roll, the nearest whole day is the
/ wrong one and the roll can be 24h off; on a DST change day it is 1h off.
/ @private
.qetl.job.stream.bars.roll_of:{[name;dt]
    utc:`timestamp$dt+1;
    h:.qetl.job.stream.rolling.roll_hooks;
    if[not name in key h; :utc];
    r:@[{[f] f[]};first h name;{[e] 0Np}];
    if[$[-12h=type r; not null r; 0b];
        .qetl.job.stream.rolling.known_roll[name]:r;
        :$[2D>abs r-utc; r; utc]];
    k:.qetl.job.stream.rolling.known_roll name;
    if[null k; :utc];
    at:$[.qetl.job.stream.replaying; utc; (get ` sv (.qetl.job.stream.namespace name),`now)[]];
    c:k+(1D*"j"$(at-k)%1D);
    $[2D>abs c-utc; c; utc]}

/ After a restart's replay: the windows the catch-up closed of a day the plant has already rolled past are NOT published
/ (#3516, N05). The plant stamps a published row's `time` itself, so they would be filed in the day the restart published
/ them in, not the day they belong to: `date=D` would miss the end of D, and the twin's replace of D would leave a second
/ copy in D+1. The streaming job never writes the HDB, so they are withheld, marked closed, and the warning names the twin
/ that refills the day. Windows of the plant's current day are untouched. A plant that cannot say its roll withholds nothing.
/ The roll is also recorded as closed_before: the restarted job holds none of the earlier windows, so a late row of one is
/ refused as late, as it is in a job that ran through the roll, never opened as a partial bar.
/ @param name the job
/ @return how many rows were withheld
/ @private
.qetl.job.stream.bars.withhold_rolled:{[name]
    d:.qetl.job.stream.bars.def[name];
    ns:.qetl.job.stream.namespace name;
    roll:.qetl.job.stream.rolling.plant_roll[name;(get ` sv ns,`now)[]];
    if[null roll; :0];
    / a restart holds none of the windows before the roll, so a row of one arriving now (within the lateness, logged after the roll) would
    / open a PARTIAL bar of the closed day, which a running job refuses (closed_before) and this one, restarted, did not
    cb:` sv ns,`closed_before;
    cb set (d[`width] xbar roll)|0Np^get cb; / the bar CONTAINING the roll stays open: a log opened mid-day (an ordinary start) is not a roll
    pq:` sv ns,`pending;
    mask:(((get pq)`bar_start)+d`width)<=roll;
    if[not any mask; :0];
    gone:(get pq) where mask;
    (` sv ns,`closed) insert distinct (d[`by],`bar_start)#gone;
    .qetl.job.stream.evict[pq;mask];
    twins:.qetl.uptime.twins name;
    from_ts:min gone`bar_start; to_ts:max (gone`bar_start)+d`width;
    / a stream process loads only its own job, so a twin not loaded is not a twin that does not exist (as rolling's refill_advice)
    refill:$[count twins; "refill it with: uqs job backfill ",string first twins; "refill it with the backfill `uqs job gaps ",string[name]," --last 7d` names, if the job has a twin:"]," --from ",string[from_ts]," --to ",string to_ts;
    .qetl.log.ch.warn[`eod;"the catch-up closed windows of a day the plant had already rolled past - withheld, because a published row is filed in the day it is published in; ",refill;
        `job`day`windows`rows`from_ts`to_ts!(name;`date$from_ts;count distinct gone`bar_start;count gone;from_ts;to_ts)];
    count gone}

/ Private: after windows closed, move the day marker on for a day end of day had left windows of open, once none is.
/ @private
.qetl.job.stream.bars.settle_day:{[name;ns]
    roll:get ` sv ns,`open_roll;
    if[null roll; :()];
    if[any ((get ` sv ns,`pending)`bar_start)<roll; :()];
    (` sv ns,`open_roll) set 0Np;
    day:.qetl.job.stream.day_open name;
    .qetl.job.stream.day_open::(enlist name) _ .qetl.job.stream.day_open;
    if[(name in .qetl.job.stream.running) and .qetl.job.stream.restores name; .qetl.job.stream.mark_day_ran[name;day+1]];
    }

/ Close and publish every window whose end plus the lateness has passed by
/ `now`. The closed windows are forgotten by on_batch, on the log clock (#2459).
/ @param name the job
/ @param now the time to close by
/ @return the number of bars published
/ @eg .qpipe.job.exec_bars.close_ready 2026.10.09D10:01:30
.qetl.job.stream.bars.close_ready:{[name;now]
    d:.qetl.job.stream.bars.def[name];
    n:.qetl.job.stream.bars.close_windows[name;{[w;l;now;p] (p[`bar_start]+w+l)<=now}[d`width;d`lateness;now]];
    .qetl.job.stream.bars.settle_day[name;.qetl.job.stream.namespace name];
    n}

/ Close every window of the day that ended, whatever its lateness (#943).
/ @param name the job
/ @param dt the date that ended
/ @return the number of bars published
/ @eg .qpipe.job.exec_bars.on_endofday 2026.10.09
.qetl.job.stream.bars.end_of_day:{[name;dt]
    d:.qetl.job.stream.bars.def[name];
    / `lateness: a source-clocked job whose plant stamps a row only after its event (a trade's furthest horizon) gets
    / rows of the day's last seconds after the roll; the lateness lets them amend their window, and the timer closes it.
    hold:$[`lateness=d`end_of_day; d`lateness; 0D];
    / the plant's roll, not UTC midnight: a plant rolling at 17:00 New York ends the day at 21:00 or 22:00 UTC (#3261)
    roll:.qetl.job.stream.bars.roll_of[name;dt];
    / a roll off the width's grid (a half-hour zone, an odd rolltimeoffset) leaves a window straddling it (#3429)
    if[0<>(`long$roll) mod `long$d`width;
        .qetl.log.ch.warn[`eod;"the plant's roll is not on the bar grid - a window straddles it, and its rows after the roll are refused as late";
            (enlist[`transform]!enlist name),`roll`width!(roll;d`width)]];
    if[`close=d`end_of_day; (` sv (.qetl.job.stream.namespace name),`closed_before) set roll];
    n:.qetl.job.stream.bars.close_windows[name;{[roll;w;hold;p] (p[`bar_start]+w+hold)<=roll}[roll;d`width;hold]];
    / a window of the day still open (held by the lateness, or by a check) holds the day: its marker moves on only once
    / the timer has closed the last of them, so a restart before then still replays the day's log (#3261)
    ns:.qetl.job.stream.namespace name;
    if[any ((get ` sv ns,`pending)`bar_start)<roll;
        (` sv ns,`open_roll) set roll;
        .qetl.job.stream.day_open[name]:dt];
    n}

\d .

/ Declare a streaming job that aggregates its input into time bars.
/ @param name the job name
/ @param decl events, transform, outputs, width, lateness, period and the process declaration
/ @return the registered streaming job name
/ @throws error when the transform is not a one-input contract carrying the window
.qetl.job.stream.at_bars:{[name;decl] .qetl.job.stream.bars.define[name;decl]}

\d .
