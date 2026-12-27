/ io_hdb_window.q - the append fast path of a `replace window (#3102).
/ .
/ A `replace rewrote every date it visited whole - copy every column, resolve,
/ stage, swap - for each window, so a day filled hour by hour was rewritten 24
/ times (6.4 s for a 1M-row day, against 0.5 s as one write). resolve's replace
/ removes a partition's rows that lie inside [range_from, range_to) on the
/ window column and appends the batch folded to its last row per key. When the
/ partition holds NO row inside the window the removal is empty, so the result
/ is the partition plus the fold - an append. That is decidable from the window
/ column alone, without reading the other columns, which is what is tested here.
/ .
/ Rows that ARE in the window - a withdrawn row the batch no longer carries,
/ or a restated one - send the write the slow way, unchanged.

/ Private: the partition holds no row a `replace of [range_from, range_to) could clear (window_rows).
/ Only the window column is read, and the life columns when the write names them. True for a date with no partition. False when
/ the column is not there, so the full path reports it as it always has.
/ @param root the HDB root
/ @param target the table
/ @param o the write's options: time_column, range_from, range_to, and any life_columns
/ @param d the date
/ @return a boolean
/ @private
.qetl.io.window_empty:{[root;target;o;d]
    part:hsym `$(string .Q.par[root;d;target]),"/";
    if[()~key part; :1b];
    tbl:get part;
    if[not o[`time_column] in cols tbl; :0b];
    not any last .qetl.io.window_rows[tbl;o]}

/ Private: the rows a `replace window appends when no date holds a row of its window, else 0b.
/ Every date the write visits must be clear of the window, and a date the batch
/ writes into must have the batch's column types. The batch is folded per date,
/ one row per key (the last), as resolve folds it. Nothing is written here.
/ @param root the HDB root
/ @param target the table
/ @param data the window's rows, enumerated
/ @param days the date of each row of data
/ @param dates the dates the write visits
/ @param o the write's options, with target
/ @return the folded rows, or 0b when the full path must run
/ @private
.qetl.io.window_append:{[root;target;data;days;dates;o]
    clean:{[root;target;data;days;o;d]
        if[not .qetl.io.window_empty[root;target;o;d]; :0b];
        rows:data where days=d;
        part:hsym `$(string .Q.par[root;d;target]),"/";
        $[(0=count rows) or ()~key part; 1b; (exec t from meta rows)~exec t from meta get part]}[root;target;data;days;o] each dates;
    if[not all clean; :0b];
    raze {[o;data;days;d] .qetl.io.resolve[`replace;0#data;data where days=d;o]}[o;data;days] each distinct days}
