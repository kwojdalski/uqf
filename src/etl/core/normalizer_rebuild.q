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
/ A mapping is ROW-WISE: each output row comes from one input row, in order, and a row may be dropped (a filter) but not multiplied.
/ rows_with_time finds which rows survive by mapping the batch, then halves of it where the count differs, so a mapping that drops nothing
/ costs one call. A mapping that returns more rows than it was given is refused.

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
    r:.qetl.job.stream.normalizer.survivors[name;src;batch;til count batch];
    out:r 0;
    `time xcols update time:(batch`time) r 1 from out}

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

/ ------------------------------------------------------------------ STREAMED

/ The streams a fetch has opened and its publish has not committed: (normalizer; date) -> the stream's functions, id and rows.
.qetl.job.stream.normalizer.opened:(`symbol$())!()

/ Private: the key of one date of one normalizer's open stream.
/ @private
.qetl.job.stream.normalizer.open_key:{[name;day] `$string[name],"/",string day}

/ Private: a source's declared inputs, read per sym: (the table; its mapping's columns).
/ @private
.qetl.job.stream.normalizer.sources_of:{[name]
    d:.qetl.job.stream.normalizer.def name;
    {[src;xf] (src;distinct `time,cols first value .qetl.transform.require["rebuild";xf]`inputs)}'[key d`input;value d`input]}

/ The canonical rows of ONE sym of a date: every source's rows for it, mapped, with their plant times, and the rows the table already holds
/ in the partitions a rebuild spares, by the rest of the declared sort.
/ @param c the rebuild's context: name, h, from_ts, to_ts, srcs, st (the stream's functions), id, pc (partition column) and spare
/ @param s the sym
/ @private
.qetl.job.stream.normalizer.sym_chunk:{[c;s]
    rows:raze {[c;s;sc]
        .qetl.job.stream.normalizer.rows_with_time[c`name;sc 0;
            .qetl.job.stream.normalizer.read[c`h;`table`columns`time`syms!(sc 0;sc 1;`time;enlist s);c`from_ts;c`to_ts]]}[c;s] each c`srcs;
    if[count c`spare; rows:rows,(cols rows)#((c`st)`spared)[c`id;c`pc;c`spare;s]];
    (1_key .qetl.io.sort_rule[c`name;cols .qetl.plant.shape c`name]) xasc rows}

/ Private: every sym the date's sources (and the spared rows) hold, ascending, and the chunks appended: one per sym.
/ @private
.qetl.job.stream.normalizer.stream_syms:{[c]
    syms:asc distinct raze {[c;sc] (.qetl.job.stream.normalizer.read[c`h;`table`columns`time!(sc 0;enlist `sym;`time);c`from_ts;c`to_ts])`sym}[c] each c`srcs;
    if[count c`spare; syms:asc distinct syms,((c`st)`spared_syms)[c`id;c`pc;c`spare]];
    {[c;s] ((c`st)`append)[c`id;.qetl.job.stream.normalizer.sym_chunk[c;s]]}[c] each syms;
    1b}

/ One date of a normalizer's canonical table, written into a stream of the process's io manager a sym at a time. Nothing is committed here: the
/ stream holds the table's claim until the publish phase commits it (rebuild_io) or the run aborts it, so the framework's coverage, version and
/ run facts wrap the commit.
/ @param name the normalizer
/ @param worker the rebuild worker, whose declared spare_by column names the rows of other workers to spare
/ @param h the HDB the sources are read from
/ @param range_from the date's midnight
/ @param range_to the next midnight
/ @return a one-row table the publish phase takes as the date's marker
/ @throws error as rebuild_date, and when the io manager cannot stream; a stream already opened is aborted first
/ @eg .qetl.job.stream.normalizer.open_key[`executions;2026.10.09]  ->  `$"executions/2026.10.09"
.qetl.job.stream.normalizer.rebuild_stream:{[name;worker;h;range_from;range_to]
    .qetl.job.stream.normalizer.require_rebuildable name;
    day:`date$range_from;
    if[not (range_from=`timestamp$day) and range_to=`timestamp$day+1;
        '"rebuild: ",string[name],"'s window is one date, [midnight; the next midnight) - got ",string[range_from]," to ",string range_to];
    mgr:.qetl.io.default;
    if[not `stream in key mgr; '"rebuild: ",string[name],"'s rebuild writes a sym at a time, which needs a local HDB writer; this process's io manager cannot"];
    srcs:.qetl.job.stream.normalizer.sources_of name;
    {[name;h;day;sc] if[not .qetl.job.stream.normalizer.holds[h;sc 0;day];
        '"rebuild: source table ",string[sc 0]," of normalizer ",string[name]," has no partition for ",string[day]," in the HDB - refusing to replace the date without it"]}[name;h;day] each srcs;
    k:.qetl.job.stream.normalizer.open_key[name;day];
    if[k in key .qetl.job.stream.normalizer.opened; .qetl.job.stream.normalizer.abort_stream k];
    cfg:.qetl.job.bounded.def worker;
    pc:cfg`spare_by;
    spare:$[null pc; `symbol$(); .qetl.job.bounded.runtime.other_partitions worker];
    st:mgr`stream;
    id:(st`open)[name;day];
    .qetl.job.stream.normalizer.opened[k]:enlist `st`id`rows!(st;id;0);
    c:`name`h`from_ts`to_ts`srcs`st`id`pc`spare!(name;h;range_from;range_to;srcs;st;id;pc;spare);
    r:.[.qetl.job.stream.normalizer.stream_syms;enlist c;{[e] e}];
    if[10h=type r; .qetl.job.stream.normalizer.abort_stream k; 'r];
    shape:.qetl.plant.shape name;
    m:flip (cols shape)!{$[0h=type x; enlist (); enlist first x]} each value flip shape;
    update time:enlist range_from from m}

/ Abort an open stream of a rebuild: remove its staging, give its claim up.
/ @param k the stream's key (open_key)
/ @return 1b
/ @eg .qetl.job.stream.normalizer.abort_stream `$"executions/2026.10.09"  ->  1b
.qetl.job.stream.normalizer.abort_stream:{[k]
    if[k in key .qetl.job.stream.normalizer.opened;
        o:first .qetl.job.stream.normalizer.opened k;
        @[(o[`st]`abort);o`id;{[e] (::)}];
        .qetl.job.stream.normalizer.opened:(enlist k) _ .qetl.job.stream.normalizer.opened];
    1b}

/ The io manager of a rebuild worker: its publish phase commits the date its fetch streamed. With no stream open for the window - a fixture run, a
/ memory writer - the batch goes to the process's own manager as any worker's does.
/ @param name the normalizer
/ @return an io manager dictionary
/ @eg `write in key .qetl.job.stream.normalizer.rebuild_io `executions  ->  1b
.qetl.job.stream.normalizer.rebuild_io:{[name]
    `write`write_keyed`days_of`finish!(
        {[name;target;batch] .qetl.io.write[.qetl.io.default;target;batch]}[name];
        {[name;target;batch;opts]
            k:.qetl.job.stream.normalizer.open_key[name;`date$opts`range_from];
            if[not k in key .qetl.job.stream.normalizer.opened;
                :$[`write_keyed in key .qetl.io.default; (.qetl.io.default`write_keyed)[target;batch;opts]; .qetl.io.write[.qetl.io.default;target;batch]]];
            o:first .qetl.job.stream.normalizer.opened k;
            n:(o[`st]`commit) o`id;
            .qetl.job.stream.normalizer.opened:(enlist k) _ .qetl.job.stream.normalizer.opened;
            n}[name];
        {[x] $[`days_of in key .qetl.io.default; (.qetl.io.default`days_of) x; `date$x]};
        {[] .qetl.job.stream.normalizer.abort_stream each key .qetl.job.stream.normalizer.opened; (::)})}

\d .
