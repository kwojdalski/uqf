/ stranded_fills.q - the rows no markout window reads: received later than their source's date_skew (.qetl.stranded, #3471).
/ .
/ A markout source reads its executions where `date` is within date_skew days of the window's own dates, and the
/ window is on `source_time`. A row the plant received MORE than date_skew days after its source_time (a Friday fill
/ redelivered on Monday) sits in a partition no window of its source_time day reads: never scored, never counted
/ (docs/architecture/markout-contract.md, Date skew). Widening date_skew would make every window pay for the rare
/ row, so the contract is to REPORT them, on demand, and refill them with a run that reads further back
/ (-date_skew, .qetl.source.widen_skew).
/ .
/ A row in partition P is stranded when P > skew + `date$source_time. This reads only `source_time` of each asked
/ partition, one partition at a time, mapped and never selected whole, so the check costs a column and not a table.
/ The sources that declare a reference_read are the ones it answers for; their table and date_skew are the source's own.
/ .
/ It counts every row of the table, not only the venues a source filters in or out of its own query: a source that
/ leaves some venues to another worker (the claimed ones) is over-counted by their rows, which is the cheap side
/ to err on for a report.

\d .

/ The sources a stranded-fill check can ask about: those that declare a reference_read, hence a date_skew.
/ @return the source names, a symbol list
/ @eg `hdb_fx_markouts in .qetl.stranded.sources[]  ->  1b
.qetl.stranded.sources:{[] exec name from .qetl.source.sources where 99h=type each reference_read}

/ The date partitions an HDB root holds, within the arrival dates asked.
/ @param root the HDB root, a file symbol
/ @param from_date the first arrival date, inclusive
/ @param to_date the last arrival date, inclusive
/ @return the dates, ascending
/ @throws error for a segmented HDB (par.txt), whose partitions live elsewhere
.qetl.stranded.partitions:{[root;from_date;to_date]
    if[not ()~key ` sv root,`par.txt; '"stranded: ",string[root]," is a segmented HDB (par.txt) - not read yet"];
    names:string key root;
    d:"D"$names where names like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]";
    asc d where d within (from_date;to_date)}

/ The stranded rows of one table's date partitions, per arrival date and source_time date.
/ @param root the HDB root, a file symbol
/ @param table the table, a symbol
/ @param skew the date_skew its reader declares, in days
/ @param from_date the first arrival date, inclusive
/ @param to_date the last arrival date, inclusive
/ @return a table: arrival, source_date, lag (the days between), n, min_time, max_time - empty when nothing is stranded
/ @eg count .qetl.stranded.of_table[`:/nonexistent/hdb;`executions;1;2026.09.01;2026.09.03]  ->  0
.qetl.stranded.of_table:{[root;table;skew;from_date;to_date]
    empty:flip `arrival`source_date`lag`n`min_time`max_time!(`date$();`date$();`long$();`long$();`timestamp$();`timestamp$());
    parts:$[()~key root; `date$(); .qetl.stranded.partitions[root;from_date;to_date]];
    raze (enlist empty),.qetl.stranded.of_partition[root;table;skew] each parts}

/ Private: is a table directory without a source_time file one whose rows cannot be judged? Not when it is not there, nor when
/ it holds no row of a shape that never had the column.
/ @private
.qetl.stranded.lacks_column:{[dir]
    if[()~key dir; :0b];
    c:@[get;` sv dir,`.d;{[e] `source_time}];
    $[`source_time in c; 1b; 0<count get ` sv dir,first c]}

/ One partition's stranded rows.
/ @param root the HDB root, a file symbol
/ @param table the table, a symbol
/ @param skew the declared date_skew, in days
/ @param d the partition's date
/ @return the same table as of_table
/ @private
.qetl.stranded.of_partition:{[root;table;skew;d]
    f:` sv root,(`$string d),table,`source_time;
    if[()~key f; if[.qetl.stranded.lacks_column[` sv root,(`$string d),table];
        '"stranded: ",string[table]," on ",string[d]," cannot be read: it has no source_time file, so its fills cannot be judged - restore that partition"]];
    st:$[()~key f; `timestamp$(); get f];
    sd:`date$st;
    / a null source_time is on no day, so no window can miss it: the sources filter it out, and nulls sort below every date
    late:(not null sd) and d>skew+sd;
    if[not any late; :flip `arrival`source_date`lag`n`min_time`max_time!(`date$();`date$();`long$();`long$();`timestamp$();`timestamp$())];
    t:select n:count i, min_time:min st, max_time:max st by source_date:sd from ([] st:st where late; sd:sd where late);
    t:0!t;
    ([] arrival:(count t)#d; source_date:t`source_date; lag:"j"$d-t`source_date; n:t`n; min_time:t`min_time; max_time:t`max_time)}

/ A source's stranded rows: its own table and its declared date_skew (not this run's widened one).
/ @param root the HDB root, a file symbol
/ @param source a registered source that declares reference_read
/ @param from_date the first arrival date, inclusive
/ @param to_date the last arrival date, inclusive
/ @return the same table as of_table, with the source and its declared skew in front
/ @throws error when the source declares no reference_read
.qetl.stranded.of_source:{[root;source;from_date;to_date]
    skew:(.qetl.source.declared_read source)`date_skew;
    t:.qetl.stranded.of_table[root;(.qetl.source.def source)`table_name;skew;from_date;to_date];
    ([] source:(count t)#source; skew:(count t)#skew),'t}

/ The stranded rows of each worker's source.
/ @param root the HDB root, a file symbol
/ @param workers the bounded workers to ask about
/ @param from_date the first arrival date, inclusive
/ @param to_date the last arrival date, inclusive
/ @return a table of worker, source, skew, arrival, source_date, lag, n, min_time, max_time
/ @throws error naming a worker whose source declares no reference_read
.qetl.stranded.report:{[root;workers;from_date;to_date]
    src:{(.qetl.job.bounded.def x)`source} each workers;
    bad:workers where not src in .qetl.stranded.sources[];
    if[count bad; '"stranded: ",(", " sv string bad)," read no date_skew - only a markout source's workers can have stranded fills"];
    one:{[root;from_date;to_date;w;s] ([] worker:(count t)#w),'t:.qetl.stranded.of_source[root;s;from_date;to_date]}[root;from_date;to_date];
    raze one'[workers;src]}

/ The bounded workers whose source declares a date_skew, among those loaded.
/ @return the worker names, a symbol list
.qetl.stranded.workers:{[]
    w:.qetl.job.bounded.defined[];
    w where {(.qetl.job.bounded.def x)[`source] in .qetl.stranded.sources[]} each w}
