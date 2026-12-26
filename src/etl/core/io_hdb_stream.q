/ io_hdb_stream.q - one date of a table written a sym at a time into the staging area, then swapped in once (.qetl.io.stream_*, #3566).
/ .
/ A rebuild of a canonical date (normalizer_rebuild.q) must not hold the date in memory. The writer's own paths do: a keyed write resolves
/ the whole date, and finish sorts it. A STREAM is the third way, for a source already read in sorted order:
/ .
/   open     takes the table's write claim (io_hdb_claims.q: `table/*`, as every writer of it does) and keeps it - the date is
/            written, and committed, under one claim - then, under it, puts right and empties THAT date's staging only. A second
/            stream of the table in this process shares the claim, and it goes with the last. The stream's publish (write_keyed)
/            runs under this claim (stream_covers), never a second one;
/   append   one sym's rows, sorted by the rest of the table's declared sort, enumerated against the HDB's sym file under the sym mutex
/            (a leaf, taken only around .Q.en) and appended to the staged splay; the caller then drops the chunk;
/   commit   puts p# on sym and the row numbers on the staged splay (what finish does after its sort, none of the sort: the syms came
/            in order), swaps it in by the writer's own two renames, and gives the claim up;
/   abort    removes the staging and gives the claim up. A stream that fails at any point is aborted by its caller, and a process
/            that dies leaves a claim the next claimant finds dead and removes, and staging the next write sweeps.
/ .
/ So the live date is untouched until the swap, and a reader sees the old date or the new, never a half. Syms must come in ascending
/ order: p# needs each sym in one run. A table whose declared sort does not start with sym, or puts an attribute other than p# on
/ sym, needs a whole-partition sort and is refused. Not compressed: appending to a compressed column is not possible, so a streamed
/ partition is as a finished one is without a write-time policy; compress it with the housekeeping.

\d .

/ (.qetl.io.streams, the open streams' state, is in io_hdb_claims.q: its stream_covers reads it, and tools that load only
/ the claims do not load this file.)
.qetl.io.stream_count:0

/ The dates committed by a stream and not yet reported finished to the deployment: what flush and finish count, so its on_ready (the HDB reload) is told.
.qetl.io.streamed:([] hdb_root:`symbol$(); dt:`date$(); tbl:`symbol$())

/ The open stream of one date of a table, or ` when none.
/ @param root the HDB root
/ @param target the table
/ @param day the date
/ @return the stream's id, or `
/ @eg .qetl.io.stream_for[`:/tmp/uqf_eg_stream;`market_data;2026.01.02]  ->  `
.qetl.io.stream_for:{[root;target;day]
    ids:key .qetl.io.streams;
    ids:ids where {[r;t;d;i] s:first .qetl.io.streams i; (r~s`root) and (t=s`target) and d=s`day}[root;target;day] each ids;
    $[count ids; first ids; `]}

/ The streams committed since the last report, counted and forgotten: those wholly before `upto` (0Wd for all).
/ @param root the HDB root
/ @param upto a date
/ @return how many
/ @eg .qetl.io.stream_settle[`:/tmp/uqf_eg_stream;0Wd]  ->  0
.qetl.io.stream_settle:{[root;upto]
    n:count select from .qetl.io.streamed where hdb_root=root, dt<upto;
    `.qetl.io.streamed set delete from .qetl.io.streamed where hdb_root=root, dt<upto;
    n}

/ Refuse an exclusive hold of a root while this process has a stream open on it: the stream holds its table's claim, and taking
/ the root inside a claim can deadlock against another process's exclusive take that waits for that claim.
/ @param root the HDB root
/ @param what the operation, for the message
/ @return 1b when none is open
/ @throws error naming the operation when a stream is open on the root
/ @eg .qetl.io.stream_refuse[`:/tmp/uqf_eg_stream;"flush"]  ->  1b
.qetl.io.stream_refuse:{[root;what]
    if[any {[r;i] r~(first .qetl.io.streams i)`root}[root] each key .qetl.io.streams;
        '"stream: ",what," would take the root inside the claim an open stream holds - commit or abort the stream first"];
    1b}

/ Abort every stream still open on a root - what a run that failed between fetch and publish left.
/ @param root the HDB root
/ @return 1b
/ @eg .qetl.io.stream_drop `:/tmp/uqf_eg_stream  ->  1b
.qetl.io.stream_drop:{[root]
    .qetl.io.stream_abort each key[.qetl.io.streams] where {[r;i] r~(first .qetl.io.streams i)`root}[root] each key .qetl.io.streams;
    1b}

/ Open a stream for one date of a table.
/ @param root the HDB root, a file symbol
/ @param target the table
/ @param day the date
/ @return the stream's id
/ @throws error when the table's declared sort cannot be streamed, or the table's claim is not had within the wait
/ @eg .qetl.io.stream_abort .qetl.io.stream_open[`:/tmp/uqf_eg_stream;`market_data;2026.01.02]
.qetl.io.stream_open:{[root;target;day]
    rule:.qetl.io.sort_rule[target;cols .qetl.plant.shape target];
    if[not (first key rule)=`sym; '"stream: ",string[target]," is not sorted by sym first, so it cannot be written a sym at a time"];
    if[any not null 1_value rule; '"stream: ",string[target],"'s declared sort puts an attribute beyond sym's p# on a column: it needs a whole-partition sort"];
    / a stream of this date that was never committed (its publish failed) is replaced
    if[not null o:.qetl.io.stream_for[root;target;day]; .qetl.io.stream_abort o];
    / the claim FIRST: staging is touched only under it. A stream of another date of this table, open in this process, shares its claim.
    mate:.qetl.io.stream_mate[root;target];
    e:$[count mate; mate; .qetl.io.locks_lifted[]; ""; .qetl.io.claim_take[root;enlist `$string[target],"/*";.qetl.io.lock_wait[];.z.i]];
    p:.qetl.io.staged[root;`new;day;target];
    / only this date's staging is put right: another date's belongs to a writer that may be mid-swap
    r:.[{[root;target;day;p] .qetl.io.restore_retired_day[root;target;day]; .qetl.io.sh["rm -rf";p]; .qetl.io.sh["mkdir -p";p]; 1b};(root;target;day;p);{[e] e}];
    if[not 1b~r; if[0=count mate; .qetl.io.claim_give e]; 'r];
    id:`$"stream",string .qetl.io.stream_count+:1;
    / as the date stands before its spared rows are read: what another process adds to it since would go with it
    .qetl.io.streams[id]:enlist `root`target`day`claim`path`rows`largest`last`rule`was!(root;target;day;e;p;0;0;`;rule;.qetl.io.stands[root;day;target]);
    id}

/ Private: the claim entry another open stream of this root and table holds, "" when none - a second stream of the
/ table shares it, so the process takes one claim per table, never a second inside the first (io_hdb_claims.q, THE PROTOCOL).
/ @private
.qetl.io.stream_mate:{[root;target]
    es:{[r;t;i] s:first .qetl.io.streams i; $[(r~s`root) and t=s`target; s`claim; ""]}[root;target] each key .qetl.io.streams;
    first (es where 0<count each es),enlist ""}

/ The state of a stream, or a refusal.
/ @private
.qetl.io.stream_of:{[id]
    if[not id in key .qetl.io.streams; '"stream: ",string[id]," is not open"];
    first .qetl.io.streams id}

/ Append one sym's rows to a stream.
/ @param id the stream
/ @param rows the sym's rows, sorted by the rest of the declared sort, with plain symbols, `time` first, one sym, above the last
/ @return the rows appended
/ @throws error when the rows are of two syms, of a sym not above the last, or of another date
/ @eg @[.qetl.io.stream_append[;0#.qetl.plant.shape `market_data];`streamnone;{x}]  ->  "stream: streamnone is not open"
.qetl.io.stream_append:{[id;rows]
    s:.qetl.io.stream_of id;
    if[0=count rows; :0];
    sy:distinct rows`sym;
    if[1<count sy; '"stream: a chunk holds one sym, this one holds ",string count sy];
    / the first chunk may be the null sym (it sorts first); `last` is null before any chunk, so only a later chunk is compared
    if[(0<s`rows) and not first[sy]>s`last; '"stream: syms must come in ascending order, ",string[first sy]," follows ",string s`last];
    if[any (.qetl.io.days_of[s`root;rows`time])<>s`day; '"stream: rows of ",string[first sy]," are not all of ",string s`day];
    data:.qetl.io.sym_locked[s`root;.qetl.io.enum_rows;(s`root;rows)];
    d:hsym `$(s`path),"/";
    $[0=s`rows; d set data; d upsert data];
    s[`rows]+:count rows;
    s[`largest]|:count rows;
    s[`last]:first sy;
    .qetl.io.streams[id]:enlist s;
    count rows}

/ Commit a stream: attribute, number and swap in the date, and give the claim up.
/ @param id the stream
/ @return the rows of the date
/ @throws error when the swap fails, or another process wrote to the date since the stream opened; the stream is
/   aborted first, so the live date is as it was
/ @eg @[.qetl.io.stream_commit;`streamnone;{x}]  ->  "stream: streamnone is not open"
.qetl.io.stream_commit:{[id]
    s:.qetl.io.stream_of id;
    r:.[{[s]
        / a date with no row is an empty table in the plant's shape, as a replace of an emptied day writes one
        if[0=s`rows; (hsym `$(s`path),"/") set .qetl.io.sym_locked[s`root;.qetl.io.enum_rows;(s`root;0#.qetl.plant.shape s`target)]];
        .qetl.io.attribute_columns[hsym `$(s`path),"/";s`rule];
        .qetl.io.assign_row_ids[hsym `$(s`path),"/";s`target];
        .qetl.io.step`streamed;
        .qetl.io.swap[s`root;s`day;s`target;s`was];
        / finished, not touched: finish would sort it again. It is counted as finished for the deployment's reload (stream_settle).
        `.qetl.io.streamed upsert (s`root;s`day;s`target);
        s`rows};enlist s;{[e] e}];
    if[10h=type r; .qetl.io.stream_abort id; 'r];
    .qetl.io.stream_close id;
    r}

/ Abort a stream: remove its staging and give its claim up. A stream already closed is no error.
/ @param id the stream
/ @return 1b
/ @eg .qetl.io.stream_abort `streamnone  ->  1b
.qetl.io.stream_abort:{[id]
    if[not id in key .qetl.io.streams; :1b];
    s:first .qetl.io.streams id;
    @[.qetl.io.sh["rm -rf";];s`path;{[e] (::)}];
    .qetl.io.stream_close id;
    1b}

/ Private: forget a stream and give its claim up.
/ @private
.qetl.io.stream_close:{[id]
    s:first .qetl.io.streams id;
    .qetl.io.streams:id _ .qetl.io.streams;
    / a claim another open stream shares stays until the last of them goes
    if[0=count .qetl.io.stream_mate[s`root;s`target]; .qetl.io.claim_give s`claim];
    1b}

/ The rows of a date the table already holds for ONE sym, of the partitions in `spare` - what a rebuild carries over. Plain symbols.
/ @param id the stream
/ @param col the column that holds a partition (venue)
/ @param spare the partition values spared
/ @param sym the sym
/ @return those rows, as the live partition has them
/ @eg @[.qetl.io.stream_spared[;`venue;enlist `XNAS;`AAPL];`streamnone;{x}]  ->  "stream: streamnone is not open"
.qetl.io.stream_spared:{[id;col;spare;sym]
    s:.qetl.io.stream_of id;
    part:hsym `$(.qetl.io.part_path[s`root;s`day;s`target]),"/";
    if[()~key part; :0#.qetl.plant.shape s`target];
    .qetl.io.with_domains[s`root;enlist part;{[col;spare;sym;part] .qetl.io.desym .qetl.query.local[`storage;{[part;c] ?[get part;c;0b;()]};(part;((=;`sym;enlist sym);(in;col;enlist (),spare)))]}[col;spare;sym];enlist part]}

/ A table read from a partition, copied out: plain columns, enumerated symbols as the symbols they stand for.
/ @param t a table, mapped or not
/ @return the same rows, unmapped, with no enumeration
/ @eg .qetl.io.desym ([] a:1 2)  ->  ([] a:1 2)
.qetl.io.desym:{[t]
    d:{x til count x} each flip t;
    c:where 20<=abs type each d;
    .qetl.io.plain flip d,c!value each d c}

/ The partitions a date of the table already holds rows of: the distinct values of a column.
/ @param id the stream
/ @param col the column that holds a partition (venue)
/ @return the values, plain symbols
/ @throws error when the date holds rows and has no such column: whose they are cannot be told
/ @eg @[.qetl.io.stream_held[;`venue];`streamnone;{x}]  ->  "stream: streamnone is not open"
.qetl.io.stream_held:{[id;col]
    s:.qetl.io.stream_of id;
    part:hsym `$(.qetl.io.part_path[s`root;s`day;s`target]),"/";
    if[()~key part; :`symbol$()];
    .qetl.io.with_domains[s`root;enlist part;{[s;col;part]
        t:get part;
        if[not col in cols t;
            if[0=count t; :`symbol$()];
            '"stream: ",string[s`day]," of ",string[s`target]," has no column ",string[col],", so whose rows it holds cannot be told - rename the column it was stored under with `uqs data alter --table TABLE --rename OLD:NEW`, or add it with `uqs data check --apply`, then run again"];
        {[v] $[20<=abs type v; value v; v]} distinct t col}[s;col];enlist part]}

/ The syms of a date the table already holds in the partitions `spare` names.
/ @param id the stream
/ @param col the column that holds a partition
/ @param spare the partition values spared
/ @return the syms, ascending
/ @eg @[.qetl.io.stream_spared_syms[;`venue;enlist `XNAS];`streamnone;{x}]  ->  "stream: streamnone is not open"
.qetl.io.stream_spared_syms:{[id;col;spare]
    s:.qetl.io.stream_of id;
    part:hsym `$(.qetl.io.part_path[s`root;s`day;s`target]),"/";
    if[()~key part; :`symbol$()];
    asc distinct .qetl.io.with_domains[s`root;enlist part;{[col;spare;part] value exec distinct sym from .qetl.query.local[`storage;{[part;c] ?[get part;c;0b;()]};(part;enlist (in;col;enlist (),spare))]}[col;spare];enlist part]}

\d .
