/ rolling.q - the job kind that keeps a statistic over the last N minutes up
/ to date (.qetl.job.stream.rolling, #1224): per-key rates, volumes and
/ ratios "right now", at several window lengths at once.
/ .
/ WHY A KIND. Bars (bars.q) cut time into fixed, non-overlapping windows, each
/ published once. A desk also asks "over the last five minutes, as of now":
/ a venue's reject rate, a client's volume, a short-horizon vol. That is a
/ different lifecycle - the window slides, every publication is a fresh
/ snapshot, a row is in many of them - and each hand-written one would carry
/ the same problems: what is in the window exactly, how old a row may be and
/ still count, what a quiet key publishes, and what a restart rebuilds. The
/ shell owns those; an instance declares what differs - the input table, the
/ grouping, the window lengths, the lateness, the period and the statistic.
/ .
/ THE TRANSFORM IS THE STATISTIC, and the only thing a backfill twin shares.
/ It is a declared .qetl.transform with ONE input: the input table's rows with
/ three columns the shell adds - `window` (a timespan, the window length the
/ row is offered to), `as_of` (the instant the windows end at) and `inside`
/ (whether the row is in that window). The input holds every row of the
/ longest window once per window length, so a key that traded in the last hour
/ appears for the 1m window too, with `inside` false on its older rows. It
/ returns one row per key per window length, carrying the grouping columns,
/ `window` and `as_of`. It must read only the rows with `inside`; the others
/ are there so a key with nothing in a short window is still a row, and it
/ publishes the statistic's identity (0 for a count or a sum, null for a mean
/ or a ratio, as .qf.exec.fill_ratio does) - documented per statistic, in the
/ transform's example.
/ .
/ WINDOWS ARE (as_of-N, as_of] ON THE EVENT TIME: a row exactly N old is OUT, a
/ row exactly at as_of is IN. Half-open on the left because the windows of two
/ consecutive publications then tile - a row is in the window ending at as_of
/ or in the next, never both of two windows that abut. (Bars are the other
/ way, [start, end), because a bar is named by its start.)
/ .
/ PUBLICATION. Every `period`, at as_of = the clock floored to a multiple of
/ the period - a grid, so a restart and a backfill twin cut the same instants.
/ A tick whose grid point was already published (a second tick in the same
/ period, or a restart that finds it in the log) publishes nothing; a tick that
/ finds several grid points unpublished since the last (a late or delayed
/ timer) publishes each of them, and eviction keeps their rows (#2457). A key is
/ published only if it had a row within the LONGEST window, so the key set is
/ bounded by the buffer and never grows with the days the process has run.
/ .
/ LATENESS. A row whose receipt is more than `lateness` after its event time
/ is dropped and logged (the `dropped` ledger). A row within it is buffered
/ and is part of the next publication it falls in the window of: it AMENDS
/ the series, since nothing already published is republished. The receipt is
/ the log clock (.qetl.job.stream.clock_of): the plant's `time` stamp, live
/ and on replay, so a row is late exactly when it was live (#2459).
/ When the event time IS the plant's `time` stamp there is no distinct
/ receipt and no row can be late: it is stamped as it arrives. A row with a
/ null event time is dropped too (reason `no_event_time`), since it is in no
/ window.
/ .
/ LOOK-BACK (optional `lookback`, a timespan, default 0D). A state statistic -
/ a time-weighted book, a position - needs the state in force when the window
/ OPENED, and that is the last update before the window, which can be older
/ than the longest window. With a look-back the shell also offers the rows in
/ (as_of-reach-lookback, as_of-N] of every key that has a row within the longest
/ window, to every window length N, with `inside` false: those are the "before"
/ rows, the opening state is the newest of them by event time, and a statistic
/ that reads only `inside` rows never sees them. Rows older than the look-back
/ are not offered, so the opening state is the newest update within it and
/ unknown beyond. Retention covers the look-back, and a window length is
/ published only when the buffer is complete back to its opening less the
/ look-back. A backfill twin reads `history_span` before its first grid point.
/ A look-back of 0D offers nothing extra: every existing job is unchanged.
/ .
/ EVICTION. A row is kept while it is newer than the longest window plus the
/ look-back and the lateness (the span) behind the clock; older, it can be in no future window, and goes.
/ The buffer is therefore bounded by that span of input, however long the
/ process runs. A grid point still owed keeps its rows too, but only back to
/ one span behind the clock (CATCH-UP, below), so a replay - its clock is the
/ log's - is bounded by two spans whether or not it has seen the job's own
/ output yet (TorQ's per-table logs can replay the events before it, #2894).
/ .
/ CATCH-UP (#3372). A tick that finds grid points unpublished since the last
/ publishes those within one span of its own grid point, each as an
/ uninterrupted job would have, and SKIPS the older ones - logged as a WARNING
/ naming the first, the last and how many. A point older than the span is a
/ window that had wholly passed before the job came back; publishing it would
/ need the whole outage's input in memory and one tick per hour of outage
/ spent computing history. The backfill twin (series) writes that range from
/ the HDB. A late timer or a short restart owes fewer points than that, and
/ loses none.
/ .
/ COST. A publication re-aggregates the buffered rows once per window length:
/ O(W x R) with W window lengths and R rows in the longest window, every
/ period. That is nothing at desk volumes (thousands of rows an hour). Running
/ sums per key would make it O(rows arrived) but give up the one statistic
/ for another: a stdev, a median or a drawdown cannot be held as a sum, and a
/ transform that can be any of them is the contract here.
/ .
/ END OF DAY. A rolling window is not day-bucketed: at the plant's roll the
/ buffer is kept and the series carries on, so a 1h window at 00:30 holds the
/ previous day's last half hour. Nothing is published at the roll; there is
/ no day to close. The cost is on RESTART: the plant's log is per day, so a
/ replay after midnight holds only today's rows. The job records `covered_from`,
/ the instant the plant says its log began (the transport's plant_roll, #2191: run_stream's rolls
/ at local midnight, the TorQ STP at its own roll zone, GMT by default) or, where it cannot say,
/ the first clock it saw,
/ and publishes a window length only when its whole span is covered - a 1h
/ window restarted at 00:30 is withheld until 01:00, logged when the set of
/ withheld windows changes, rather than publishing a rate over half the hour.
/ An uninterrupted job crossing midnight has no such gap. Under-claiming, not
/ over-claiming, is the rule the coverage ledger follows too.
/ .
/ RESTART. The job replays its input and its own output (restore_from). A
/ replayed row is buffered under the same rules as a live one; a replayed
/ output row sets `last_as_of`, so the grid points already published are not
/ published again. Nothing is published during a replay. The first publication
/ after a restart is the one an uninterrupted job would make, with one
/ exception it cannot avoid: an outage longer than the span skips the points
/ older than it (CATCH-UP). A grid point reads only the rows RECEIVED by it
/ (the buffer keeps each row's receipt, the log clock, #3429), live and caught
/ up alike: a row arriving within the lateness after the point is in later
/ points only, so a replay that holds it already cuts the point as the job
/ running then did, whenever its timer fired. A row with no receipt (replayed
/ with no `time`) is offered to every point its event time is in.
/ Across an end of day it replays the earlier days' logs first (catch_up_restore,
/ day by day, and only the days whose input can reach a point it still catches up).
/ .
/ PUBLISH BEFORE ADVANCE. The runner's safe timer swallows an error, so a
/ publish that throws leaves `last_as_of` and the buffer untouched and the next
/ tick publishes the same grid point (or a later one).
/ .
/ REGISTERED AS A STREAMING JOB: define performs .qetl.job.stream.define
/ itself, so an instance cannot declare its edges apart from its contract.

\d .

/ name -> its declaration, ENLISTED, for the reason .qetl.job.stream.jobs enlists.
.qetl.job.stream.rolling.registry:(`symbol$())!();

.qetl.job.stream.registries:distinct .qetl.job.stream.registries,`.qetl.job.stream.rolling.registry;
.qetl.job.stream.owning_registries:distinct .qetl.job.stream.owning_registries,`.qetl.job.stream.rolling.registry;

/ job -> the transport's plant_roll (#2191), ENLISTED: a niladic function giving
/ the UTC instant the plant's log began, or null. Recorded by .qetl.job.stream.start.
/ The plant owns that fact - run_stream's rolls at the host's local midnight, the
/ TorQ STP at .eodtime.rolltimezone - so no zone is assumed here. A transport
/ without the key, or whose plant cannot say, leaves the job claiming only from
/ the first clock it sees. A job not started through start has no entry.
.qetl.job.stream.rolling.roll_hooks:(`symbol$())!()

/ job -> the last roll its plant_roll hook reported: what end of day falls back on when the hook cannot say (bars.q roll_of).
.qetl.job.stream.rolling.known_roll:(`symbol$())!`timestamp$()


/ What every rolling job declares.
.qetl.job.stream.rolling.required_keys:`events`transform`outputs`windows`lateness`period

/ What it may declare besides: the grouping columns (default `sym) and the
/ column the window is read from (default `time), and the look-back (default 0D).
/ `owns` (column -> value) marks the job's own rows on an output table it shares
/ with another job, and is required then (#3153): the shell reads that table back as its own.
.qetl.job.stream.rolling.optional_keys:`procname`by`event_time`owns`lookback,.qetl.job.stream.passthrough_keys

/ The column the buffer keeps each row's receipt (the log clock) in, so a grid point reads only the rows received by
/ it (#3429). Never offered to the transform; an input that carries a column of this name is refused.
.qetl.job.stream.rolling.receipt:`qetl_received

/ The columns the shell adds to the transform's input, with their types.
.qetl.job.stream.rolling.shell_columns:`window`as_of`inside!"npb"

/ What define installs in .qpipe.job.<name>: pending (the buffered rows),
/ dropped (late rows, with the reason), last_as_of (the newest grid point
/ published), covered_from (the instant the buffer is complete from),
/ withheld (the window lengths not yet covered), publish (the seam), now (the
/ clock), on_batch, evaluate[now], on_timer and on_endofday[date].
.qetl.job.stream.rolling.installed:`pending`dropped`last_as_of`covered_from`withheld`publish`now`on_batch`evaluate`on_timer`on_endofday

/ Declare a job that keeps a statistic over rolling windows.
/ @param name the job's name
/ @param decl dict of procname, events (the table read), transform (one input:
/   the events plus window, as_of and inside), outputs (a one-table symbol list: the table written),
/   windows (the window lengths, timespans), lateness (a timespan, 0D for
/   none) and period (the timer, and the grid the windows end on); optionally
/   by (grouping columns, default `sym), event_time (default `time), lookback
/   (a timespan of zero or more, default 0D: how far before the longest window
/   the "before" rows reach),
/   owns (column -> value marking its own rows on an output shared with another job, #3153),
/   the passthrough options of .qetl.job.stream.define (start_with_all, note,
/   on_start, check with on_fail)
/ @return the name
/ @throws error naming the first problem found
.qetl.job.stream.rolling.define:{[name;decl]
    .qetl.declared.require_form["rolling job";name;decl];
    who:"define: rolling job ",string[name];
    .qetl.job.stream.refuse_publishes[who;decl];
    decl:.qetl.job.stream.with_lateness[who;decl];
    .qetl.declared.refuse_unknown[who;"a rolling job";decl;.qetl.job.stream.rolling.required_keys,.qetl.job.stream.rolling.optional_keys];
    / before anything is written in the job's namespace: a refused re-declaration
    / of a live job must leave its buffers and wired publish as they were (#2858)
    .qetl.job.stream.refuse_taken[who;name;decl];
    missing:.qetl.job.stream.rolling.required_keys where not .qetl.job.stream.rolling.required_keys in key decl;
    if[count missing; 'who," is missing ",", " sv string missing];
    if[not all -11h=type each decl`events`transform;
        'who,"'s events, transform must each be one table or transform name, a symbol"];
    if[not $[11h=type decl`outputs; 1=count decl`outputs; 0b];
        'who,"'s outputs must be a symbol list of exactly one table - the table it publishes, e.g. enlist `my_table"];
    ws:(),decl`windows;
    if[not $[16h=type ws; $[count ws; all ws>0D; 0b]; 0b];
        'who,"'s windows must be timespans, each positive"];
    if[not $[-16h=type decl`lateness; 0D<=decl`lateness; 0b];
        'who,"'s lateness must be a timespan, 0D for none"];
    if[not $[-16h=type decl`period; 0D<decl`period; 0b];
        'who,"'s period must be a positive timespan"];
    t:.qetl.transform.require[who;decl`transform];
    if[1<>count t`inputs; 'who,"'s transform takes ",string[count t`inputs]," inputs - it takes one: the events plus window, as_of and inside"];
    .qetl.job.stream.refuse_output_mismatch[who;decl`outputs;t`output];
    if[not $[`lookback in key decl; $[-16h=type decl`lookback; 0D<=decl`lookback; 0b]; 1b];
        'who,"'s lookback must be a timespan of zero or more, 0D for none"];
    if[`by in key decl; .qetl.declared.require_symbols[who;`by;decl`by;"the grouping columns"]];
    d:`by`event_time`lookback!(enlist `sym;`time;0D);
    d:d,decl,`by`windows!(((),$[`by in key decl; decl`by; `sym]);asc distinct ws);
    ev0:first value t`inputs;
    types:exec c!t from 0!meta ev0;
    if[count lacks:(key .qetl.job.stream.rolling.shell_columns) where not (key .qetl.job.stream.rolling.shell_columns) in key types;
        'who,"'s transform input carries no ",(", " sv string lacks)," - the shell adds them"];
    if[count bad:(key .qetl.job.stream.rolling.shell_columns) where not (value .qetl.job.stream.rolling.shell_columns)=types key .qetl.job.stream.rolling.shell_columns;
        'who,"'s transform input types ",(", " sv string bad)," wrongly - window is a timespan, as_of a timestamp, inside a boolean"];
    if[count clash:d[`by] inter key .qetl.job.stream.rolling.shell_columns; 'who,"'s by names ",(", " sv string clash),", which the shell adds"];
    if[.qetl.job.stream.rolling.receipt in key types;
        'who,"'s transform input carries ",string[.qetl.job.stream.rolling.receipt],", the column the shell keeps each row's receipt in"];
    if[not -11h=type d`event_time; 'who,"'s event_time must be one column name, a symbol"];
    if[count lacks:(distinct d[`by],d`event_time) except key types;
        'who,"'s transform input carries no ",(", " sv string lacks)];
    / the windows are cut on it: any other type drops every row as late (#2855)
    .qetl.job.stream.require_timestamp[who;`event_time;d`event_time;ev0;"the transform's input"];
    if[count lacks:(d[`by],`window`as_of) except cols t`output;
        'who,"'s transform output carries no ",(", " sv string lacks)," - they name the window the row describes"];
    / last of the checks, so a malformed key is named before a shared output is refused
    .qetl.job.stream.refuse_shared_output[who;name;decl;t`output];
    d[`input]:first key t`inputs;
    d[`kept]:(cols ev0) except key .qetl.job.stream.rolling.shell_columns;
    ns:.qetl.job.stream.namespace name;
    (` sv ns,`pending) set .qetl.job.stream.rolling.stamped[(d`kept)#ev0;`timestamp$()];
    (` sv ns,`dropped) set update reason:`symbol$() from (d`kept)#ev0;
    (` sv ns,`last_as_of) set 0Np;
    (` sv ns,`covered_from) set 0Np;
    (` sv ns,`withheld) set `timespan$();
    (` sv ns,`publish) set .qetl.job.stream.unwired name;
    / .z.p, as bars.q: .u.upd stamps rows in UTC. A function, so a test can stand a time in.
    (` sv ns,`now) set {[] .z.p};
    (` sv ns,`on_batch) set .qetl.job.stream.rolling.on_batch[name;;];
    (` sv ns,`evaluate) set .qetl.job.stream.rolling.evaluate[name;];
    (` sv ns,`on_endofday) set .qetl.job.stream.rolling.end_of_day[name;];
    (` sv ns,`on_timer) set {[ns;tick] (get ` sv ns,`evaluate) (get ` sv ns,`now)[]}[ns]; / noqa: QF016 on_timer callback signature
    extra:(.qetl.job.stream.passthrough decl),enlist[`state]!enlist `pending`dropped`last_as_of`covered_from`withheld;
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
    .qetl.job.stream.rolling.registry[name]:enlist d;
    name}

/ One rolling job's declaration, or a refusal naming it.
/ @param name the job
/ @return the declaration dict, with its defaults filled in
/ @throws error when nothing was defined under that name
/ @eg .qetl.job.stream.rolling.def[`order_quality]`windows  ->  0D00:01:00.000000000 0D00:05:00.000000000 0D01:00:00.000000000
.qetl.job.stream.rolling.def:{[name]
    .qetl.declared.require_defined["rolling job";name;key .qetl.job.stream.rolling.registry];
    first .qetl.job.stream.rolling.registry name}

/ Every defined rolling job.
/ @return a symbol vector
/ @eg `order_quality in .qetl.job.stream.rolling.defined[]  ->  1b
.qetl.job.stream.rolling.defined:{[] key .qetl.job.stream.rolling.registry}

/ The transform's input for one evaluation: the rows of the longest window,
/ once per window length in `lengths`, each tagged with its window, the
/ instant and whether the row is inside that window. With a look-back, the
/ older rows of the keys present in the longest window are offered too, never inside.
/ @param tc the event-time column
/ @param by the grouping columns
/ @param reach the longest declared window: rows older than as_of-reach are not inside it
/ @param lookback how much older than the longest window the "before" rows reach; 0D for none
/ @param lengths the window lengths to offer them to
/ @param as_of the instant the windows end at
/ @param rows the buffered rows
/ @return the rows with window, as_of and inside appended; empty when no row is in reach
/ @private
.qetl.job.stream.rolling.tag:{[tc;by;reach;lookback;lengths;as_of;rows]
    et:rows tc;
    live:rows where (et>as_of-reach) and et<=as_of;
    if[0=count live; :live];
    if[lookback>0D;
        older:rows where (et>as_of-reach+lookback) and et<=as_of-reach;
        / an empty by is one series: every older row is its context
        if[count by; older:older where (by#older) in distinct by#live];
        live:older,live];
    one:{[tc;as_of;live;w]
        n:count live;
        live,'flip `window`as_of`inside!(n#w;n#as_of;(live tc)>as_of-w)}[tc;as_of;live];
    raze one each lengths}

/ How far before an instant the job reads: the longest window plus the look-back.
/ A backfill twin reads its context from this long before its first grid point.
/ @param name the job
/ @return a timespan
/ @eg .qetl.job.stream.rolling.history_span[`order_quality]  ->  0D01:00:00.000000000
.qetl.job.stream.rolling.history_span:{[name]
    d:.qetl.job.stream.rolling.def[name];
    d[`lookback]+last d`windows}

/ The statistic of every key over every window length, as of one instant. Pure:
/ no clock, no buffer - the live job calls it on its buffer and a backfill twin
/ on rows read from the HDB, so both cut the window one way.
/ @param name the job
/ @param rows the input rows (at least the transform's input columns)
/ @param as_of the instant the windows end at
/ @param covered_from the instant the rows are complete from; a window (and its look-back)
/   longer than as_of-covered_from is left out. Null for no limit (a twin reading history)
/ @return the transform's output: one row per key per window length, sorted by key then window
/ @throws error when rows lack a column the transform reads
/ @eg count .qetl.job.stream.rolling.compute[`order_quality;([] source_time:enlist 2026.10.09D10:00:30; oms:enlist `a; request_id:enlist "r1"; outcome:enlist `filled; book:enlist `london);2026.10.09D10:01:00;0Np]  ->  3
.qetl.job.stream.rolling.compute:{[name;rows;as_of;covered_from]
    d:.qetl.job.stream.rolling.def[name];
    t:.qetl.transform.require["rolling job ",string name;d`transform];
    reach:last d`windows;
    lengths:(d`windows) where $[null covered_from; (count d`windows)#1b; covered_from<=as_of-d[`lookback]+d`windows];
    tagged:.qetl.job.stream.rolling.tag[d`event_time;d`by;reach;d`lookback;lengths;as_of;(d`kept)#rows];
    if[$[0=count lengths; 1b; 0=count tagged]; :0#t`output];
    out:.qetl.transform.apply[d`transform;enlist[d`input]!enlist (cols first value t`inputs)#tagged];
    (d[`by],`window) xasc out}

/ The rolling series over a grid of instants: what a backfill twin writes for a
/ range, and what the live job publishes tick by tick. The live job cuts every grid point on
/ the rows RECEIVED by it and drops a row received later than the lateness after its event
/ time (see LATENESS); a twin reading the plant's own `time` stamp beside the event time
/ gets the same cut and the same drop. Rows with no `time` column (or an event time that IS
/ `time`) have no distinct receipt: nothing is cut or dropped, as a row replayed with no `time`.
/ @param name the job
/ @param rows the input rows; a `time` column, the plant's receipt stamp, is read when the event time is another column
/ @param as_ofs the instants to evaluate at
/ @return the outputs of compute at each, stacked
/ @eg count .qetl.job.stream.rolling.series[`order_quality;([] source_time:enlist 2026.10.09D10:00:30; oms:enlist `a; request_id:enlist "r1"; outcome:enlist `filled; book:enlist `london);2026.10.09D10:01:00 2026.10.09D10:02:00]  ->  6
.qetl.job.stream.rolling.series:{[name;rows;as_ofs]
    d:.qetl.job.stream.rolling.def name;
    t:.qetl.transform.require["rolling job ",string name;d`transform];
    tc:d`event_time;
    stamped:(tc<>`time) and `time in cols rows;
    rcv:$[stamped; rows`time; `timestamp$()];
    if[stamped;
        keep:not (rcv-rows tc)>d`lateness;
        rows:rows where keep;
        rcv:rcv where keep];
    outs:{[name;rows;rcv;stamped;a]
        .qetl.job.stream.rolling.compute[name;$[stamped; rows where rcv<=a; rows];a;0Np]}[name;rows;rcv;stamped] each as_ofs;
    $[count outs; raze outs; 0#t`output]}

/ Private: how far the host's clock is ahead of UTC at instant `ts`, to the minute. The plant
/ names and rolls its log by the local date (.z.D), so its day starts at local
/ midnight. Read at the instant asked about (ltime applies the zone's rules then), so
/ the day the clocks change gets its own offset (#3261). A seam: a test replaces it to
/ be a zone of its own.
/ @private
.qetl.job.stream.rolling.zone_offset:{[ts] 0D00:01*"j"$((ltime ts)-ts)%0D00:01}

/ Private: the start of the plant's day for an instant - local midnight, in UTC. The offset is the one in force AT
/ that midnight, not at `ts`: on the day the clocks change they differ by an hour, and the midnight read at the later
/ offset put the log's start an hour early, so a rolling job claimed coverage the log never held (#3261).
/ @private
.qetl.job.stream.rolling.day_start:{[ts]
    m:`timestamp$`date$ts+.qetl.job.stream.rolling.zone_offset ts;
    m-.qetl.job.stream.rolling.zone_offset m-.qetl.job.stream.rolling.zone_offset ts}

/ Private: the UTC instant the plant's log for a LOCAL date began - that date's local midnight. day_start is asked
/ about an instant, and UTC noon of the date is not in the date east of UTC+12 (noon UTC is already tomorrow there),
/ which put a whole day's roll a day late (#3506): the instant asked about is the date's own local noon.
/ @param day the plant's date, a date
/ @return a timestamp, null for a null day
/ @private
.qetl.job.stream.rolling.local_day_start:{[day]
    if[null day; :0Np];
    noon:(`timestamp$day)+0D12;
    .qetl.job.stream.rolling.day_start noon-.qetl.job.stream.rolling.zone_offset noon}

/ Private: rows with their receipt appended, the column a grid point is cut on (#3429).
/ @private
.qetl.job.stream.rolling.stamped:{[x;rcv] x,'flip (enlist .qetl.job.stream.rolling.receipt)!enlist rcv}

/ Private: buffer one batch of events - refuse the late and the unclocked, and
/ evict what no future window can hold - or, for the output table, record the
/ grid points it holds as published. A batch on any other table is ignored.
/ @private
.qetl.job.stream.rolling.on_batch:{[name;t;x]
    d:.qetl.job.stream.rolling.def[name];
    ns:.qetl.job.stream.namespace name;
    / only the job's own rows: a table shared with another job holds its grid points too (#3153)
    if[t=first d`outputs; :.qetl.job.stream.rolling.mark_published[ns;.qetl.job.stream.own_rows[d;x]]];
    if[(t<>d`events) or 0=count x; :()];
    pq:` sv ns,`pending;
    now:(get ` sv ns,`now)[];
    / the clock the row met (see the header); read before the projection drops `time`
    rcv:.qetl.job.stream.clock_of[now;x];
    x:(d`kept)#x;
    tc:d`event_time;
    et:x tc;
    / no distinct receipt stamp when the event time is the plant's own: never late
    late:$[tc=`time; (count x)#0b; (rcv-et)>d`lateness];
    out:late or null et;
    if[any out;
        why:?[null et;`no_event_time;`late];
        gone:(x where out),'flip enlist[`reason]!enlist why where out;
        (` sv ns,`dropped) set -1000 sublist (get ` sv ns,`dropped),gone;
        .qetl.log.ch.warn[`transform;"row dropped - late or without an event time";(enlist[`transform]!enlist name),`rows`first_event!(count gone;min gone tc)]];
    pq insert .qetl.job.stream.rolling.stamped[x;rcv] where not out;
    stamps:rcv where not null rcv;
    if[count stamps;
        .qetl.job.stream.rolling.mark_covered[name;ns;min stamps];
        / anchored on the grid point the next publication cuts at, as evaluate is:
        / a batch landing after a boundary but before the timer must not evict
        / rows that publication's window still holds (#1302) - nor those of an
        / earlier grid point not yet published, which the next tick catches up (#2457)
        anchor:(d`period) xbar max stamps;
        keep_from:.qetl.job.stream.rolling.keep_from[name;anchor;get ` sv ns,`last_as_of];
        .qetl.job.stream.evict[pq;((get pq) tc)<=keep_from]];
    }

/ Private: the instant the plant's log began, as the transport reports it
/ (plant_roll, #2191), never the host's zone: the TorQ STP rolls at
/ .eodtime.rolltimezone, run_stream's plant at the host's local midnight, and
/ #1250 and #2191 each broke the other by assuming one. Null when the plant
/ cannot say. A job not started through a transport (a test driving on_batch)
/ has no hook and gets the in-process plant's convention, the local midnight.
/ A failing hook is a warning and a null, never a stopped job.
/ @private
.qetl.job.stream.rolling.plant_roll:{[name;clock]
    h:.qetl.job.stream.rolling.roll_hooks;
    if[not name in key h; :.qetl.job.stream.rolling.day_start clock];
    r:@[{(1b;x[])};first h name;{(0b;x)}];
    if[not first r;
        .qetl.log.ch.warn[`transform;"the plant could not say when its log began - covering from the first message";(enlist[`transform]!enlist name),enlist[`error]!enlist last r];
        :0Np];
    if[$[-12h=type last r; not null last r; 0b]; .qetl.job.stream.rolling.known_roll[name]:last r];
    $[-12h=type last r; last r; 0Np]}

/ Private: the buffer is complete from the instant the plant's log began and
/ never earlier. Where the plant cannot say, from the first clock the job saw:
/ the first message is never before the log's start, so the claim can only
/ under-state - a window withheld longer, never one published over part of
/ its span. A roll the hook reports after the first clock is not believed.
/ @private
.qetl.job.stream.rolling.mark_covered:{[name;ns;clock]
    cf:` sv ns,`covered_from;
    if[null get cf;
        roll:.qetl.job.stream.rolling.plant_roll[name;clock];
        cf set $[null roll; clock; roll<=clock; roll; clock]];
    }

/ Private: grid points the log or the plant says are published.
/ @private
.qetl.job.stream.rolling.mark_published:{[ns;x]
    if[(0=count x) or not `as_of in cols x; :()];
    lq:` sv ns,`last_as_of;
    lq set (get lq)|max x`as_of;
    }

/ Publish the statistic as of every grid point since the last one published, up
/ to the latest, and then drop the rows no future window can hold. A timer that
/ fires late (run_stream's fires at >= period, from a 250ms wakeup) can straddle
/ a grid point; it is published by the next tick, as the twin's series cuts it
/ (#2457). Before anything is published only the latest point is.
/ @param name the job
/ @param now the time to evaluate at
/ @return the number of rows published
/ @eg .qpipe.job.order_quality.evaluate 2026.10.09D10:01:30
.qetl.job.stream.rolling.evaluate:{[name;now]
    d:.qetl.job.stream.rolling.def[name];
    ns:.qetl.job.stream.namespace name;
    pq:` sv ns,`pending; lq:` sv ns,`last_as_of;
    as_of:(d`period) xbar now;
    last_pub:get lq;
    if[$[null last_pub; 0b; as_of<=last_pub]; :0];
    .qetl.job.stream.rolling.mark_covered[name;ns;now];
    cf:get ` sv ns,`covered_from;
    owed:.qetl.job.stream.rolling.skip_stale[name;ns;as_of;.qetl.job.stream.rolling.owed[d`period;last_pub;as_of]];
    / one point at a time, publish before advance, so a throw resumes at the next; a check that holds a point
    / (on_fail `hold) stops the catch-up there, and the next tick publishes from it (#3261)
    n:0; i:0;
    while[i<count owed;
        r:.qetl.job.stream.rolling.publish_point[name;ns;d;cf;owed i];
        if[null r; i:count owed];
        if[not null r; n+:r; i+:1]];
    / from the first point still owed, not this tick's: a held point needs its rows on the next tick
    .qetl.job.stream.evict[pq;((get pq) d`event_time)<=.qetl.job.stream.rolling.keep_from[name;as_of;get lq]];
    n}

/ How far behind a grid point a rolling job reaches: the longest window, the look-back and the lateness. A row older
/ than this behind the next point published can be in no window; a grid point older than this behind the clock is not
/ caught up (#3372).
/ @param name the job
/ @return a timespan
/ @eg .qetl.job.stream.rolling.span[`order_quality]  ->  0D01:00:05.000000000
.qetl.job.stream.rolling.span:{[name] .qetl.job.stream.rolling.history_span[name]+(.qetl.job.stream.rolling.def name)`lateness}

/ Private: the event time at and below which a buffered row goes, as of grid point `at` (#3372). The rows kept are
/ those the first point still owed reads - but never a point more than one span behind `at`, which a tick skips, so
/ the buffer is bounded by two spans however long the outage. Replaying with nothing of its own output seen yet, the
/ points owed are unknown (#2894), and every point within the span is kept for.
/ @param name the job
/ @param at the grid point the clock is on
/ @param last_pub the newest grid point published, or null
/ @return a timestamp
/ @private
.qetl.job.stream.rolling.keep_from:{[name;at;last_pub]
    span:.qetl.job.stream.rolling.span name;
    oldest:at-span;
    first_pt:$[not null last_pub; at&oldest|.qetl.job.stream.rolling.next_owed[(.qetl.job.stream.rolling.def name)`period;last_pub];
        .qetl.job.stream.replaying; oldest;
        at];
    first_pt-span}

/ Private: the grid points owed that a tick still publishes - those within one span of `as_of` (#3372). The older
/ ones are skipped: logged as a WARNING, and recorded as passed in last_as_of so the next tick neither logs them
/ again nor keeps rows for them.
/ @param name the job
/ @param ns its namespace
/ @param as_of this tick's grid point
/ @param owed the grid points owed, oldest first
/ @return the points to publish
/ @private
.qetl.job.stream.rolling.skip_stale:{[name;ns;as_of;owed]
    stale:owed<as_of-.qetl.job.stream.rolling.span name;
    if[not any stale; :owed];
    gone:owed where stale;
    .qetl.log.ch.warn[`transform;"grid points older than the window span are skipped, never published - the job was down longer than its windows reach; the backfill twin writes them";
        (enlist[`transform]!enlist name),`first_as_of`last_as_of`points!(first gone;last gone;count gone)];
    (` sv ns,`last_as_of) set last gone;
    owed where not stale}

/ How many plant days before the plant's own a rolling job's catch-up reads the input of (#3372): enough to hold
/ every row a point it still catches up can read - two spans back from the clock - on days no shorter than 23 hours.
/ @param name the job
/ @return a long, at least 1
/ @eg .qetl.job.stream.rolling.catch_up_days[`order_quality]  ->  1
.qetl.job.stream.rolling.catch_up_days:{[name] 1+"j"$floor[(2*.qetl.job.stream.rolling.span name)%0D23:00]}

/ Private: the grid points owed since `last_pub` up to `as_of` (on the grid), each a multiple of period: a last point
/ published off the grid (a redeploy with a new period, whose replayed output says where the old one stopped) resumes
/ at the next grid point after it, never stepping on from it off the grid for ever (#3261). Only `as_of` before
/ anything is published.
/ @private
.qetl.job.stream.rolling.owed:{[period;last_pub;as_of]
    if[null last_pub; :enlist as_of];
    first_pt:.qetl.job.stream.rolling.next_owed[period;last_pub];
    n:1+"j"$(as_of-first_pt) div period;
    first_pt+(period*til n)}

/ Private: the first grid point after `last_pub` - null when nothing is published.
/ @private
.qetl.job.stream.rolling.next_owed:{[period;last_pub] period+period xbar last_pub}

/ Private: compute and publish the statistic as of one grid point, then record it published: its row count, or null
/ when a check held the rows whole (on_fail `hold) - the point is still owed, and stays the last one tried.
/ @private
.qetl.job.stream.rolling.publish_point:{[name;ns;d;cf;pt]
    .qetl.job.stream.rolling.note_withheld[name;ns;pt;cf];
    out:.qetl.job.stream.rolling.compute_each[name;ns;d;cf;pt];
    w0:.qetl.metrics.total_of[name;`withheld_batches];
    if[count out; (get ` sv ns,`publish)[first d`outputs;out]];
    if[.qetl.job.stream.withheld_whole[name;w0]; :0N];
    (` sv ns,`last_as_of) set pt;
    count out}

/ Private: compute at one grid point; when that throws, each key on its own, so one key whose rows throw is left out
/ of this point (its rows leave the buffer as the window passes them) and the others are published - one bad key must
/ not hold every key's series for ever, as horizon scores each event alone (#3149, #3337).
/ @private
.qetl.job.stream.rolling.compute_each:{[name;ns;d;cf;pt]
    f:{[name;cf;pt;rows] (1b;.qetl.job.stream.rolling.compute[name;rows;pt;cf])}[name;cf;pt];
    / only the rows received by the point, as the job running at it had (#3429); a null receipt is before any point
    rows:get ` sv ns,`pending;
    rows:rows where (rows .qetl.job.stream.rolling.receipt)<=pt;
    r:@[f;rows;{[e] (0b;e)}];
    if[first r; :last r];
    / an empty by is one series: nothing to split a failing statistic by
    parts:$[count d`by; rows value group flip value flip d[`by]#rows; enlist rows];
    rs:@[f;;{[e] (0b;e)}] each parts;
    ok:first each rs;
    .qetl.log.ch.warn[`transform;"a key's statistic threw - it is left out of this point, the other keys are published";
        (enlist[`transform]!enlist name),`as_of`keys`error!(pt;count where not ok;300 sublist last first rs where not ok)];
    if[not any ok; :0#(.qetl.transform.require["rolling job ",string name;d`transform])`output];
    (d[`by],`window) xasc raze last each rs where ok}

/ Private: log when the set of window lengths withheld for want of coverage
/ changes, so a restart's gap is said once and its end too.
/ @private
.qetl.job.stream.rolling.note_withheld:{[name;ns;as_of;cf]
    d:.qetl.job.stream.rolling.def[name];
    wq:` sv ns,`withheld;
    now_withheld:(d`windows) where not cf<=as_of-d[`lookback]+d`windows;
    if[now_withheld~get wq; :()];
    wq set now_withheld;
    $[count now_withheld;
        .qetl.log.ch.warn[`transform;"windows withheld until the buffer covers them - the replayed log began later than they reach";(enlist[`transform]!enlist name),`windows`covered_from!(now_withheld;cf)];
        .qetl.log.ch.info[`transform;"every window is covered";(enlist[`transform]!enlist name),enlist[`covered_from]!enlist cf]];
    }

/ Private: a timestamp as `uqs job backfill --from/--to` takes it: ISO to the second, else the q literal to the microsecond.
/ @private
.qetl.job.stream.rolling.bound:{[ts]
    $[0=(`long$ts) mod 1000000000; (ssr[string `date$ts;".";"-"]),"T",string `second$ts; (-3_string ts),"000"]}

/ Private: what refills a roll's hole. The backfill `uqs job gaps` lists must reach the first point at which the longest window is
/ covered again - covered_from + lookback + the longest window, the history_span - since every window withheld has an as_of before it,
/ and end ON the twin's grid, which refuses any other bound. A stream process loads only its own job, so the twin and its grid are
/ known here only when it happens to be loaded: otherwise the end is put on the longest window's length, the grid the bar twins are
/ aligned to. No start is named: the days to refill are the ones `uqs job gaps` lists, with the twin's own command.
/ @private
.qetl.job.stream.rolling.refill_advice:{[name;cf]
    tw:.qetl.uptime.twins name;
    a:$[count tw; `long$(.qetl.job.bounded.def first tw)`align; 0N];
    a:$[null a; `long$last (.qetl.job.stream.rolling.def name)`windows; a];
    hi:`timestamp$a*neg (neg `long$cf+.qetl.job.stream.rolling.history_span name) div a;
    "refill it: `uqs job gaps ",string[name]," --last 7d` lists the days and the backfill of its twin that refills each; its end must be ",
        .qetl.job.stream.rolling.bound[hi]," or later, on the twin's grid"}

/ After a resubscription that found the plant rolled while the job was cut off (torq_pipeline.q, sub_check_roll): the buffer has a
/ hole - the rows logged since the cut, on the days between - and covered_from, set when the job first started, still says the
/ buffer is complete from before it. Every window reaching back across the hole would be published understated, and a restart
/ would not publish it again (last_as_of comes from the job's own output). So the buffer is complete only from the plant's
/ current log: covered_from moves to its start (the clock where the plant cannot say), and the windows reaching earlier are
/ withheld, as after a restart, until the buffer covers them. The warning says what refills the span.
/ @param name the job
/ @return the instant the buffer is now covered from
/ @private
.qetl.job.stream.rolling.withhold_rolled:{[name]
    ns:.qetl.job.stream.namespace name;
    now:(get ` sv ns,`now)[];
    roll:.qetl.job.stream.rolling.plant_roll[name;now];
    cf:` sv ns,`covered_from;
    from_ts:$[null roll; now; roll]|0Np^get cf;
    cf set from_ts;
    refill:.qetl.job.stream.rolling.refill_advice[name;from_ts];
    .qetl.log.ch.warn[`eod;"the job resubscribed after the plant rolled - windows reaching before the plant's current log are withheld, because the rows between are not in its buffer; ",refill;
        (enlist[`transform]!enlist name),enlist[`covered_from]!enlist from_ts];
    from_ts}

/ The plant's day has ended. A rolling window is not day-bucketed, so nothing
/ is published and the buffer is kept; the series carries on across the roll.
/ @param name the job
/ @param dt the date that ended
/ @return the number of rows kept across the roll
/ @eg .qpipe.job.order_quality.on_endofday 2026.10.09
.qetl.job.stream.rolling.end_of_day:{[name;dt]
    n:count get ` sv (.qetl.job.stream.namespace name),`pending;
    .qetl.log.ch.info[`eod;"end of day - windows roll on across it";(enlist[`transform]!enlist name),`date`buffered!(dt;n)];
    n}

\d .

/ Declare a streaming job that keeps a statistic over rolling windows.
/ @param name the job name
/ @param decl events, transform, outputs, windows, lateness, period and the process declaration
/ @return the registered streaming job name
/ @throws error when the transform is not a one-input contract carrying window, as_of and inside
.qetl.job.stream.at_rolling:{[name;decl] .qetl.job.stream.rolling.define[name;decl]}

\d .
