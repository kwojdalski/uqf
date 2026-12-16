/ normalizer_rebuild.q - one canonical date of a normalizer, re-derived from its source tables (.qetl.job.stream.normalizer, #3566).
/ .
/ A normalizer does not replay: what its sources sent while it was down is never normalized. A rebuild worker refills a whole date
/ of its canonical table from the HDB's source tables, through the normalizer's OWN mappings (normalize), never a second copy of them:
/ .
/   - every declared source is read for the date by a date-only select, one SYM at a time (a chunk), so the heap holds one
/     sym-day of one source plus what has been mapped;
/   - a chunk is mapped by normalize, and the plant's `time` of each source row, which a mapping drops, is carried back to the
/     row it produced (rows_with_time);
/   - the date's rows are the union of the sources', and the worker REPLACES the canonical date with them - no key, so an empty fill_id
/     does not matter and nothing is left of what a source no longer holds.
/ .
/ A declared source with no data in the HDB for the date is refused by name: replacing the date without it would delete that source's
/ rows from the canonical table. A normalizer that declares replay keys (carry, state) is refused by refuse_replay.
/ .
/ A mapping is ROW-WISE: each output row comes from one input row, in order, and a row may be dropped (a filter) but not multiplied.
/ rows_with_time finds which rows survive by mapping the batch, then halves of it where the count differs, so a mapping that
/ drops nothing costs one call. A mapping that returns more rows than it was given is refused.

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

/ One date of a normalizer's canonical table, rebuilt from its source tables in the HDB.
/ @param name the normalizer
/ @param h the HDB: its root as a file symbol, or a handle
/ @param range_from the date's start, midnight
/ @param range_to the next midnight
/ @return the canonical rows of the date, in the plant's columns, by time
/ @throws error when the window is not one date, the normalizer declares a replay key, or a source table has no partition for the date
/ @eg .qetl.job.stream.normalizer.require_rebuildable[`executions]  ->  1b
.qetl.job.stream.normalizer.rebuild_date:{[name;h;range_from;range_to]
    .qetl.job.stream.normalizer.require_rebuildable name;
    day:`date$range_from;
    if[not (range_from=`timestamp$day) and range_to=`timestamp$day+1;
        '"rebuild: ",string[name],"'s window is one date, [midnight; the next midnight) - got ",string[range_from]," to ",string range_to];
    d:.qetl.job.stream.normalizer.def name;
    parts:{[name;h;day;from_ts;to_ts;src;xf]
        if[not .qetl.job.stream.normalizer.holds[h;src;day];
            '"rebuild: source table ",string[src]," of normalizer ",string[name]," has no partition for ",string[day]," in the HDB - refusing to replace the date without it"];
        want:distinct `time,cols first value .qetl.transform.require["rebuild";xf]`inputs;
        syms:distinct (.qetl.job.stream.normalizer.read[h;`table`columns`time!(src;enlist `sym;`time);from_ts;to_ts])`sym;
        raze {[name;h;src;want;from_ts;to_ts;s]
            .qetl.job.stream.normalizer.rows_with_time[name;src;
                .qetl.job.stream.normalizer.read[h;`table`columns`time`syms!(src;want;`time;enlist s);from_ts;to_ts]]}[name;h;src;want;from_ts;to_ts] each syms}[name;h;day;range_from;range_to]'[key d`input;value d`input];
    cols[.qetl.plant.shape name] xcols `time xasc raze parts}

/ Refuse a normalizer a rebuild cannot honour: one that declares a replay key (carry, state, ...), by name.
/ @param name the normalizer
/ @return 1b
/ @throws error naming the normalizer and the keys
/ @eg .qetl.job.stream.normalizer.require_rebuildable[`executions]  ->  1b
.qetl.job.stream.normalizer.require_rebuildable:{[name]
    .qetl.job.stream.normalizer.refuse_replay["rebuild: normalizer ",string name;.qetl.job.stream.normalizer.def name];
    1b}

\d .
