/ normalizer_rebuild.q - one canonical date of a normalizer, re-derived from its source tables (.qetl.job.stream.normalizer, #3566).
/ .
/ A normalizer does not replay: what its sources sent while it was down is never normalized. A rebuild worker refills a whole date of its canonical
/ table from the HDB's source tables, through the normalizer's OWN mappings (normalize), never a second copy of them:
/ .
/   - every declared source is read for the date by a date-only select, one SYM at a time (rebuild_stream), so the heap holds one sym's rows of
/     each source and what has been mapped of that sym - never the date;
/   - a chunk is mapped by normalize, and the plant's `time` of each source row, which a mapping drops, is carried back to the row it produced
/     (rows_with_time);
/   - the sym's canonical rows (and the rows of partitions another worker fills, which are spared) are sorted and appended to a STREAM of the HDB
/     writer (io_hdb_stream.q) that holds the table's claim; the worker's publish phase commits the date once, atomically (rebuild_io).
/ .
/ A declared source with no partition for the date is refused by name: replacing the date without it would delete that source's rows from the
/ canonical table. A normalizer that declares replay keys (carry, state) is refused by refuse_replay.
/ .
/ WHAT A REBUILD LEAVES. A canonical table can have producers no declaration here knows (a bundle's live job publishing market_data beside the
/ normalizer), and a venue whose source rows are gone cannot be made again. So a worker with a spare_by replaces only the partitions (venues)
/ its sources make for the date; a venue the date holds and they made no row of is carried over as it was, and named in the log. The cost: the
/ rows of a venue that a changed mapping renamed or dropped stay beside the new ones, for the operator to remove.
/ .
/ A source keyed by `sym` is read a sym at a time, and its mapping must be ROW-WISE: each output row comes from one input row, in order, and a
/ row may be dropped (a filter) but not multiplied. rows_with_time finds which rows survive by mapping the batch, then halves of it where the
/ count differs, so a mapping that drops nothing costs one call. A mapping that returns more rows than it was given is refused.
/ A source with no `sym` (book_levels: its mapping derives the sym, and folds a snapshot's level rows into one book) is read once for the
/ date and mapped a plant batch at a time - the rows sharing one `time`, as the live normalizer was handed them - each output row taking
/ that `time`.
/ .
/ What is kept of the mapped rows is what the normalizer's publish check lets through (passing), as its live publish does: a rebuild must
/ not store a book live withheld. A dry run (mode dry_run) maps and checks the date and writes nothing: no claim, staging or sym file.

\d .

/ The read a rebuild makes of the HDB: (handle; spec; from; to) as .qetl.source.hdb_read takes it. A name of its own so a test can count the reads.
.qetl.job.stream.normalizer.read:{[h;spec;range_from;range_to] .qetl.source.hdb_read[h;spec;range_from;range_to]}

/ The rows `batch` maps to, each with the `time` of the source row it came from, as the canonical table has it.
/ @param name the normalizer
/ @param src the source table the batch is of
/ @param batch the source rows, the mapping's declared columns and `time`
/ @return the canonical rows, `time` first, in the batch's order
/ @throws error when the mapping returns more rows than it was given
/ @eg count .qetl.job.stream.normalizer.rows_with_time[`executions;`trades;0#.qetl.plant.shape `trades]  ->  0
.qetl.job.stream.normalizer.rows_with_time:{[name;src;batch]
    r:$[.qetl.job.stream.normalizer.by_sym src;
        {[name;src;batch] s:.qetl.job.stream.normalizer.survivors[name;src;batch;til count batch]; (s 0;(batch`time) s 1)}[name;src;batch];
        .qetl.job.stream.normalizer.per_batch[name;src;batch]];
    keep:.qetl.job.stream.normalizer.passing[name;src;`time xcols update time:r 1 from r 0];
    `time xcols update time:(r 1) keep from (r 0) keep}

/ Is a source read a sym at a time? Only one whose plant table has `sym`.
/ @param src the source table
/ @return a boolean
/ @eg .qetl.job.stream.normalizer.by_sym `book_levels  ->  0b
.qetl.job.stream.normalizer.by_sym:{[src] `sym in cols .qetl.plant.shape src}

/ Private: (the mapped rows of batch; the `time` of each) - mapped one plant batch (one `time`) at a time.
/ @private
.qetl.job.stream.normalizer.per_batch:{[name;src;batch]
    if[0=count batch; :(.qetl.job.stream.normalizer.normalize[name;src;batch];batch`time)];
    g:group batch`time;
    / a batch the mapping refuses is dropped, logged, as live's guarded on_batch drops it - not the whole date
    outs:{[name;src;batch;i] @[.qetl.job.stream.normalizer.normalize[name;src;];batch i;{[name;src;batch;i;e]
        .qetl.log.ch.warn[`lifecycle;"rebuild: the mapping refused a batch - dropped, as live drops it";`normalizer`source`time`rows`error!(name;src;first batch[`time] i;count i;e)];
        .qetl.job.stream.normalizer.normalize[name;src;0#batch]}[name;src;batch;i]]}[name;src;batch] each value g;
    (raze outs;raze (count each outs)#'key g)}

/ The positions of the mapped rows the normalizer's publish check lets through, as its live publish (.qetl.job.stream.checked) does: under
/ on_fail `drop the rows a failure names are withheld; a failure naming no row or one outside the rows, a check that throws or returns no
/ table, and any failure under `hold withhold them all. A withheld row is logged. The rows carry their plant `time`, the moment live had
/ them: a check that judges against the clock (market_data's bad_time) reads it instead of now.
/ @param name the normalizer
/ @param src the source table, for the log
/ @param rows the mapped rows, as the live publish is handed them, with each row's plant `time`
/ @return the positions kept
/ @eg .qetl.job.stream.normalizer.passing[`executions;`trades;0#.qpipe.job.executions.executions]  ->  `long$()
.qetl.job.stream.normalizer.passing:{[name;src;rows]
    d:.qetl.job.stream.normalizer.def name;
    n:count rows;
    if[(0=n) or not `check in key d; :til n];
    f:@[{[c;x] (1b;c x)}[d`check];rows;{[e] (0b;e)}];
    f:$[first f; last f; ()];
    keep:$[not .Q.qt f; `long$();
        0=count f; til n;
        not (`drop~d`on_fail) and `row in cols f; `long$();
        any null f`row; `long$();
        any not ("j"$f`row) within (0;n-1); `long$();
        where not (til n) in "j"$f`row];
    if[n>count keep; .qetl.log.ch.warn[`lifecycle;"rebuild: the publish check withheld rows, as live publishing does";`normalizer`source`rows`withheld!(name;src;n;n-count keep)]];
    keep}

/ Private: (the mapped rows of batch at idx; the positions of idx they came from).
/ @private
.qetl.job.stream.normalizer.survivors:{[name;src;batch;idx]
    out:$[0=count idx; .qetl.job.stream.normalizer.normalize[name;src;0#batch]; .qetl.job.stream.normalizer.normalize[name;src;batch idx]];
    n:count idx;
    c:count out;
    if[c>n; '"rebuild: the mapping of ",string[src]," into ",string[name]," returned ",string[c]," rows for ",string[n]," - a rebuild needs a row-wise mapping"];
    if[(c=n) or c=0; :(out;$[c=n; idx; `long$()])];
    h:n div 2;
    l:.qetl.job.stream.normalizer.survivors[name;src;batch;h#idx];
    r:.qetl.job.stream.normalizer.survivors[name;src;batch;h _ idx];
    (raze (l 0;r 0);raze (l 1;r 1))}

/ The date partitions an HDB process holds: its own `date` list, which a partitioned HDB defines. A name of its own so a test can stand in for the process.
/ @param h a handle to the HDB process
/ @return the dates
/ @eg .qetl.job.stream.normalizer.partition_dates
.qetl.job.stream.normalizer.partition_dates:{[h] .qetl.source.ipc_call[h;{[x] date};enlist 0b]}

/ Does the HDB hold a partition for `day`? A directory test of the table on a local HDB; over IPC, whether the date is among the partitions the HDB
/ lists - so a source with no rows that day is not mistaken for a missing one.
/ @param h the HDB: its root as a file symbol, or a handle
/ @param table the source table
/ @param day the date
/ @return a boolean
/ @eg .qetl.job.stream.normalizer.holds[`:/no/such/hdb;`trades;2026.01.02]  ->  0b
.qetl.job.stream.normalizer.holds:{[h;table;day]
    if[-11h=type h; :any {[t;d] not ()~key ` sv d,t}[table] each exec dir from .qetl.source.local_parts[h;day;day]];
    day in .qetl.job.stream.normalizer.partition_dates h}

/ Refuse a normalizer a rebuild cannot honour: one that declares a replay key (carry, state, ...), by name.
/ @param name the normalizer
/ @return 1b
/ @throws error naming the normalizer and the keys
/ @eg .qetl.job.stream.normalizer.require_rebuildable[`executions]  ->  1b
.qetl.job.stream.normalizer.require_rebuildable:{[name]
    .qetl.job.stream.normalizer.refuse_replay["rebuild: normalizer ",string name;.qetl.job.stream.normalizer.def name];
    1b}

/ A rebuild worker's plan: the framework's, refused on a stack whose day rolls off UTC midnight (-calendar). The window is one plant day,
/ which the worker's 1D grid of UTC days cannot cut there - a rebuild off UTC needs a plant-day grain the framework does not have.
/ @param worker the rebuild worker
/ @return the windows to do, as .qetl.job.bounded.plan
/ @throws error naming the worker and the calendar on such a stack
/ @eg .qetl.job.stream.normalizer.plan
.qetl.job.stream.normalizer.plan:{[worker]
    if[count .qetl.io.calendar;
        '"rebuild: ",string[worker]," cannot run here: this stack's day rolls off UTC midnight (",.qetl.io.calendar,"), and a rebuild's 1D windows are UTC days, not plant days"];
    .qetl.job.bounded.plan worker}

/ ------------------------------------------------------------------ STREAMED

/ Private: a source's declared inputs, read per sym: (the table; its mapping's columns).
/ @private
.qetl.job.stream.normalizer.sources_of:{[name]
    d:.qetl.job.stream.normalizer.def name;
    {[src;xf] (src;distinct `time,cols first value .qetl.transform.require["rebuild";xf]`inputs)}'[key d`input;value d`input]}

/ The canonical rows of ONE sym of a date: every source's rows for it, mapped, with their plant times, and the rows the table already holds
/ in the partitions a rebuild leaves, by the rest of the declared sort.
/ @param c the rebuild's context: name, h, from_ts, to_ts, srcs (those read by sym), loose (the mapped rows of the sources with no sym),
/   st (the stream's functions), id, pc (partition column), spare (the partitions always carried over) and held (the others the date holds)
/ @param made the partitions the sources have made a row of so far
/ @param s the sym
/ @return (the rows; made, with this sym's; the partitions carried over here, those of spare not among them; the columns that keep their rows from being carried:
/   absent from the stored date or of another type there - such rows are left out here, all their partitions named, and rebuild_stream refuses the date)
/ @private
.qetl.job.stream.normalizer.sym_chunk:{[c;made;s]
    rows:raze {[c;s;sc]
        .qetl.job.stream.normalizer.rows_with_time[c`name;sc 0;
            .qetl.job.stream.normalizer.read[c`h;`table`columns`time`syms!(sc 0;sc 1;`time;enlist s);c`from_ts;c`to_ts]]}[c;s] each c`srcs;
    if[count c`loose; rows:rows,(cols rows)#(c`loose) where s=(c`loose)`sym];
    if[count c`held; made:distinct made,rows c`pc];
    keep:(c`held) except made;
    kept:short:`symbol$();
    old:$[count keep,c`spare; ((c`st)`spared)[c`id;c`pc;keep,c`spare;s]; ()];
    if[count old;
        kept:keep inter old c`pc;
        short:(cols rows) where {[rows;old;x] $[x in cols old; not (type rows x)=type old x; 1b]}[rows;old] each cols rows;
        $[count short; kept:distinct old c`pc; rows:rows,(cols rows)#old]];
    ((1_key .qetl.io.sort_rule[c`name;cols .qetl.plant.shape c`name]) xasc rows;made;kept;short)}

/ Private: every sym the date's sources (and the rows carried over) hold, ascending, and the chunks appended: one per sym.
/ @return (the partitions the sources made; the partitions of held carried over; the columns that stopped a carrying over)
/ @private
.qetl.job.stream.normalizer.stream_syms:{[c;made]
    if[not null c`pc; c[`held]:((c`st)`held)[c`id;c`pc] except c`spare];
    syms:c`syms;
    left:(c`spare),(c`held) except made;
    if[count left; syms:asc distinct syms,((c`st)`spared_syms)[c`id;c`pc;left]];
    {[c;acc;s]
        r:.qetl.job.stream.normalizer.sym_chunk[c;acc 0;s];
        ((c`st)`append)[c`id;r 0];
        (r 1;distinct acc[1],r 2;distinct acc[2],r 3)}[c]/[(made;`symbol$();`symbol$());syms]}

/ Private: one pass over the date into a new stream, which replaces an uncommitted one of the date (stream_open), aborted when it fails.
/ @return what stream_syms does, and the stream's id
/ @private
.qetl.job.stream.normalizer.stream_pass:{[c;made]
    c[`id]:((c`st)`open)[c`name;c`day];
    .[.qetl.job.stream.normalizer.stream_syms;(c;made);{[c;e] ((c`st)`abort) c`id; 'e}[c]],c`id}

/ Private: what the date's sources hold - refusing a source with no partition for it: srcs (those read a sym at a time), loose (the mapped
/ rows of those with no sym), syms (every sym, ascending) and fetched (the source rows read).
/ @private
.qetl.job.stream.normalizer.date_sources:{[name;h;day;range_from;range_to]
    all_srcs:.qetl.job.stream.normalizer.sources_of name;
    {[name;h;day;sc] if[not .qetl.job.stream.normalizer.holds[h;sc 0;day];
        '"rebuild: source table ",string[sc 0]," of normalizer ",string[name]," has no partition for ",string[day]," in the HDB - refusing to replace the date without it"]}[name;h;day] each all_srcs;
    keyed:.qetl.job.stream.normalizer.by_sym each first each all_srcs;
    srcs:all_srcs where keyed;
    held:{[h;a;b;sc] (.qetl.job.stream.normalizer.read[h;`table`columns`time!(sc 0;enlist `sym;`time);a;b])`sym}[h;range_from;range_to] each srcs;
    raw:.qetl.job.stream.normalizer.read_whole[h;range_from;range_to] each all_srcs where not keyed;
    loose:raze {[name;sc;t] .qetl.job.stream.normalizer.rows_with_time[name;sc 0;t]}[name]'[all_srcs where not keyed;raw];
    syms:asc distinct (raze held),$[count loose; loose`sym; `symbol$()];
    fetched:sum (count each held),count each raw;
    `srcs`loose`syms`fetched!(srcs;loose;syms;fetched)}

/ Private: a source with no sym, read whole for the date (its declared columns).
/ shortcut: the date's rows of such a source, and their mapped rows, are held until the stream ends; read it in time slices if one outgrows memory
/ @private
.qetl.job.stream.normalizer.read_whole:{[h;range_from;range_to;sc] .qetl.job.stream.normalizer.read[h;`table`columns`time!(sc 0;sc 1;`time);range_from;range_to]}

/ One date of a normalizer's canonical table, written into a stream of the process's io manager a sym at a time. Nothing is committed here: the
/ stream holds the table's claim until the publish phase commits it (the writer's write_keyed) or the run's finish aborts it, so the framework's coverage, version and
/ run facts wrap the commit.
/ The normalizer and the worker come from the source: the worker that reads it names the dataset (the normalizer's output) and its spare_by.
/ @param src the rebuild source's name, whose worker is the rebuild worker
/ @param h the HDB the sources are read from
/ @param range_from the date's first instant (.qetl.io.plant_day_start)
/ @param range_to the next date's first instant
/ @return the date's marker for the publish phase: one row, or none when the sources held no row for the date (an empty fetch)
/ @throws error when the window is not one date, a source has no partition for it, or the io manager cannot stream
/ @eg .[.qetl.job.stream.normalizer.rebuild_stream;(`nosuchsource;0i;2026.10.09D00:00;2026.10.10D00:00);{x}]  ->  "rebuild: no worker reads source nosuchsource"
.qetl.job.stream.normalizer.rebuild_stream:{[src;h;range_from;range_to]
    worker:exec first name from .qetl.job.bounded.worker_cfg where source=src;
    if[null worker; '"rebuild: no worker reads source ",string src];
    cfg:.qetl.job.bounded.def worker;
    name:cfg`dataset;
    .qetl.job.stream.normalizer.require_rebuildable name;
    day:.qetl.io.scoped_day_of range_from; / the plant's day, on the stack's calendar (io_hdb_eod.q), not UTC midnight
    if[not (range_from=.qetl.io.plant_day_start day) and range_to=.qetl.io.plant_day_start day+1;
        '"rebuild: ",string[name],"'s window is one date, [the day's start; the next day's start) - got ",string[range_from]," to ",string range_to];
    mgr:.qetl.io.default;
    if[not `stream in key mgr; '"rebuild: ",string[name],"'s rebuild writes a sym at a time, which needs a local HDB writer; this process's io manager cannot"];
    ds:.qetl.job.stream.normalizer.date_sources[name;h;day;range_from;range_to];
    srcs:ds`srcs; loose:ds`loose; syms:ds`syms;
    / a dry run writes nothing (source_credentials.q): the date is mapped and checked a sym at a time, and no stream is opened
    dry:.qetl.job.bounded.runtime.is_dry_run[];
    pc:$[dry; `; cfg`spare_by];
    spare:$[null pc; `symbol$(); .qetl.job.bounded.runtime.other_partitions worker];
    st:$[dry; `open`append`abort!({[unused_n;unused_d] `dry};{[unused_id;rows] count rows};{[unused_id] 1b}); mgr`stream];
    c:`name`day`h`from_ts`to_ts`srcs`loose`st`id`pc`spare`held`syms!(name;day;h;range_from;range_to;srcs;loose;st;`;pc;spare;`symbol$();syms);
    r:.qetl.job.stream.normalizer.stream_pass[c;`symbol$()];
    / which partitions the sources make is known only when every sym is mapped: one whose old rows were carried over before its first new row
    / came is replaced after all, by a second pass that knows them
    if[count (r 0) inter r 1; r:.qetl.job.stream.normalizer.stream_pass[c;r 0]];
    / only now is a row left out known to be another's: the date is refused, never written without it
    if[count r 2;
        ((c`st)`abort) r 3;
        '"rebuild: ",string[day]," of ",string[name]," holds rows of ",(", " sv string asc r 1),", which its sources do not make, in an older layout (column ",(", " sv string r 2),") - run `uqs data check --apply`, then run again"];
    if[count r 1;
        .qetl.log.ch.warn[`lifecycle;"rebuild: the date holds rows of partitions its sources made none of - carried over as they were, not replaced";`normalizer`day`column`partitions!(name;day;pc;asc r 1)]];
    m:.qetl.job.stream.normalizer.marker[src;name;range_from];
    $[ds`fetched; m; 0#m]}

/ Private: the one-row marker of a date, typed as the source declares so the source contract's validate takes it - a nested column of
/ chars is a list of strings, not a generic list.
/ @private
.qetl.job.stream.normalizer.marker:{[src;name;range_from]
    shape:.qetl.plant.shape name;
    ty:(.qetl.source.def src)`types;
    m:flip (cols shape)!{[t;x] enlist $[t in .Q.A; (lower t)$(); 0h=type x; (); first x]}'[ty;value flip shape];
    update time:enlist range_from from m}

\d .
