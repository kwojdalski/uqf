/ uqs_row_ids.q - number market_data's rows once TorQ's end-of-day sort has put them in order (#2288).
/ .
/ A market_data row's `rid` is its position in its partition AS SORTED, so a consumer can read the
/ depth of a few matched books by indexing a mapped ladder with their rids - paying those rows'
/ pages - instead of scanning it. The rid cannot be known earlier: the sort (sort.csv: sym, source,
/ source_time with p# on sym) is what fixes a row's position, and the wdb appends to a partition
/ several times a day before it sorts. So the numbers are written AFTER the sort, by wrapping the
/ vendored `.sort.sorttab` (lib/torq is never edited): the original runs, then the column is
/ rewritten as til count. The pointer columns of a table's conditions are right only when TorQ sorted the table by its declared
/ sorting[] (sort.csv rows derived from it for market_data; a bundle table needs its own rows): when it did not, the rid is
/ written and the pointers are left null, with a log line naming the table.
/ .
/ Loaded AFTER ${KDBCODE}/processes/wdb.q into every process that runs `.sort.sorttab` - the wdb,
/ the sort process, the sort workers and tpreplay1, whose replay of a day sorts it (VENDORED_LOAD_OVERLAY in
/ python/uqs/src/uqs/stack/procs.py).
/ uqf's own finish does the same for the partitions it writes (.qetl.io.assign_row_ids), and
/ `uqs data check --apply` for the partitions older than the column.
/ .
/ Which tables, and the column, are .qetl.plant.row_ids' (src/etl/plant_tables.q, a bundle's tables.q too): market_data and any
/ table a bundle declares a row-number column for.
/ .
/ THE POINTER COLUMNS (#3000). The rows' final order also fixes each declared condition's pointer column (two_sided_rid): the
/ position of the latest row of the row's run that passes. They are written here, by .qetl.mapped.pointers.write - the SAME
/ function uqf's own finish and `uqs data check --apply` call - from the plant's declarations, so this file must be loaded after
/ plant_registry.q, plant_tables.q, mapped_books.q and mapped_pointers.q (VENDORED_LOAD_OVERLAY), and refuses to load without them:
/ a sort that left the pointers null would read, in a search, as "no book passes".

if[not `write in key `.qetl.mapped.pointers; '"uqs_row_ids: load plant_registry.q, plant_tables.q, mapped_books.q and mapped_pointers.q (src/etl) before this file - market_data's pointer columns are written with its row numbers"];

/ Log a line, through TorQ's logger when the process has one.
.qtorq.row_ids.log:{[msg] $[`o in key `.lg; .lg.o[`row_ids;msg]; -1 msg]}

/ Whether the sort TorQ just applied to a table (its sort.csv rows, else `default`'s) is the table's declared sorting[]: only then
/ is a pointer column - a position inside a run of the declared sort - right.
/ @param tbl the table
/ @return 1b when the applied sort columns are the declared ones, in order
.qtorq.row_ids.sorted_as_declared:{[tbl]
    own:exec column from .sort.params where tabname=tbl, sort;
    applied:$[count own; own; exec column from .sort.params where tabname=`default, sort];
    applied~exec column from .qetl.plant.sort_rules where table=tbl}

/ Number the rows of some table directories in the order they are in now.
/ @param tbl the table
/ @param dirs the table's partition directories, file symbols
/ @return the number of directories numbered
.qtorq.row_ids.number:{[tbl;dirs]
    if[not tbl in key .qetl.plant.row_ids; :0];
    col:.qetl.plant.row_ids tbl;
    done:{[tbl;col;dloc]
        base:string dloc;
        if["/"=last base; base:-1_base];
        c:@[get;hsym `$base,"/.d";{[e] `symbol$()}];
        others:c except col;
        if[(not col in c) or 0=count others; :0b];
        (hsym `$base,"/",string col) set til count get hsym `$base,"/",string first others;
        $[.qtorq.row_ids.sorted_as_declared tbl;
            .qetl.mapped.pointers.write[hsym `$base;tbl];
            .qtorq.row_ids.log "row_ids: ",string[tbl],"'s end-of-day sort (sort.csv) is not its declared sorting[] - rid numbered, pointer columns left null; add the table's sort.csv rows (docs/guides/sidecar-bundles.md)"];
        1b}[tbl;col] each distinct (),dirs;
    sum done}

/ The vendored sort, kept; the wrapper below runs it and then numbers the rows.
if[not `uqs_sorttab in key `.sort; .sort.uqs_sorttab:.sort.sorttab];

/ TorQ's .sort.sorttab for one table (a table name, or a pair of the name and its directories),
/ then the row numbers of the tables that carry them.
/ @param d a table name or (table name; directories)
.sort.sorttab:{[d]
    .sort.uqs_sorttab d;
    if[2=count d; .qtorq.row_ids.number[first d;last d]];
    }
