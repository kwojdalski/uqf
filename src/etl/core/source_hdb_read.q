/ source_hdb_read.q - one query for a source over the stack's HDB, whichever transport serves it
/ (.qetl.source.hdb_read, #3488).
/ .
/ A source that runs over `ipc` and `local` (its declared `transports`) cannot select from `market_data`
/ on the far side of a handle when it is reading files, nor call the local reader when it holds a
/ handle. It describes the read once, in read_spec's vocabulary - the table, the columns, the window
/ column, the symbols, the dates either side - and hdb_read serves it:
/ .
/   local  a file symbol, the HDB's root: the mapped, claimed reader (source_local_hdb.q)
/   ipc    a handle to the HDB process: the same select, run there, through .qetl.source.ipc so a
/          --trace shows it
/ .
/ Both return exactly the columns named, in that order, and nothing else: no partition date unless it
/ is named. Neither promises an order: a query that needs one sorts what comes back. `finished` is the
/ local reader's alone - an HDB process maps what its last reload saw.

\d .

/ Private: the select an HDB process runs for a read, sent as a projection over the handle. It calls
/ nothing of this tree's: the far side is a plain HDB.
/ @private
.qetl.source.hdb_select:{[spec;span;from_ts;to_ts]
    k:"j"$spec`date_skew;
    c:enlist (within;`date;((first span)-k;k+last span));
    if[not null spec`time; c,:((>=;spec`time;from_ts);(<;spec`time;to_ts))];
    if[count spec`syms; c,:enlist (in;spec`sym_column;enlist spec`syms)];
    ?[spec`table;c;0b;(spec`columns)!spec`columns]}  / not a query: the lambda .qetl.source.ipc sends and logs

/ Read the stack's HDB for a source's query, over whichever transport the source's handle is.
/ @param h the source's handle: the HDB root as a file symbol (local), or a handle to the HDB process
/ @param spec what to read, as .qetl.source.read_spec takes it; columns must be named
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the rows, exactly the columns named
/ @throws error when no columns are named, or what the transport throws
/ @eg .qetl.source.hdb_read[{`hdbreadeg set ([] date:2026.01.02 2026.01.02; time:2026.01.02D01 2026.01.03D01; px:1 2f); value x};`table`columns`time!(`hdbreadeg;`time`px;`time);2026.01.02D;2026.01.03D]  ->  ([] time:enlist 2026.01.02D01; px:enlist 1f)
.qetl.source.hdb_read:{[h;spec;range_from;range_to]
    s:.qetl.source.read_spec spec;
    if[0=count s`columns;
        '"hdb_read: name the columns - a query reads the same columns whichever transport serves it"];
    if[-11h=type h; :(s`columns)#.qetl.source.local[h;{[s;read;a;b] read[s;a;b]}[s];range_from;range_to]];
    r:.qetl.source.ipc[h;.qetl.source.hdb_select[`table`columns`time`syms`sym_column`date_skew#s;.qetl.io.partition_span[range_from;range_to]];range_from;range_to];
    / limit is the vocabulary's, whichever transport serves it: applied here, as the local reader applies it (#3499)
    $[null s`limit; r; (s`limit) sublist r]}
