/ attached_forced.q - the --any-writer writer of an attached backfill (#1650, split out for #1866).
/ .
/ Loaded by scripts/jobs/attached_backfill.q, and by its test, so the forced manager can be run without
/ running a backfill. NOTHING is checked on the writer's side, but the manager itself refuses a batch
/ with a row after the completed history (-max_date), with .qetl.io.scoped_check_date - the check the
/ scoped writer makes, which no waiver lifts - before any row is sent.

\d .

/ -force: the process at -writer is the stack's own (a wdb) and runs nothing of ours, so what it
/ does is sent with every call. These lambdas are what it evaluates; they name only q and,
/ for an _own_ root, the TorQ wdb's .wdb.hdbdir - never a name of ours, which the writer does not
/ have (forced_append carries its type check as a bound argument). They stay in the root context so
/ they serialize as plain lambdas.

/ Evaluated BY THE WRITER: the staging area beside its HDB root, as .qetl.io.staging names it, spelled out so it
/ serializes as a plain lambda (the writer runs none of our code).
/ @param db the writer's HDB root, a file symbol
/ @return the path, as a string
/ @eg .qdev.attached.forced_staging `:/data/x/../hdb/  ->  "/data/hdb.staging"
.qdev.attached.forced_staging:{[db]
    p:1_string db;
    if[not "/"=first p; p:(system"cd"),"/",p];
    s:"/" vs p;
    s:s where not (s~\:"") or s~\:enlist ".";
    s:{[k;x] $[x~".."; -1_k; k,enlist x]}/[();s];
    "/",("/" sv s),".staging"}

/ Evaluated BY THE WRITER, before anything is written: where a uqf write killed between its two renames - or still between
/ them - left the only copy of this date's table, "" when the date has its table or uqf parked none. Written as a new
/ partition, the date's rows in staging were deleted by the next uqf write, which took them for ones already replaced.
/ It is named, not put back: this path takes no claim, so nothing here can tell a dead writer's copy from one whose
/ owner is about to move the new partition in, and a native writer may be at the date too.
/ @param db the writer's HDB root, a file symbol
/ @param d the date
/ @param t the table
/ @return the parked copy's path, or ""
/ @eg .qdev.attached.forced_parked[`:/no/such/hdb;2026.09.01;`fx]  ->  ""
.qdev.attached.forced_parked:{[staging;db;d;t]
    if[not ()~key .Q.par[db;d;t]; :""];
    old:staging[db],"/old/",string[d],"/",string t;
    $[()~key hsym `$old; ""; old]}[.qdev.attached.forced_staging]

/ Evaluated BY THE WRITER, before anything is written: the journal entry of an unfinished offline compression of this date and table,
/ "" when there is none. The marker is in the root's staging area, as .qetl.io.compress_marker names it.
/ @param db the writer's HDB root, a file symbol
/ @param d the date
/ @param t the table
/ @return the journal entry's path, or ""
.qdev.attached.forced_pending:{[staging;db;d;t]
    m:staging[db],"/compress/",string[d],".",string t;
    if[()~key hsym `$m; :""];
    j:first read0 hsym `$m;
    $[()~key hsym `$j; ""; 0<count ss[raze read0 hsym `$j;"\"state\":\"installed\""]; ""; j]}[.qdev.attached.forced_staging]

/ Evaluated BY THE WRITER, before anything is written: refuse rows whose columns or column types are not
/ the partition's own (#2194). upsert onto a splayed table appends column by column, so a batch with one
/ column of another type fails part-way, leaving ragged columns - and a fallback that rewrote the
/ table whole retyped the native rows too. The check reads the partition's column files and the batch,
/ so it runs before .Q.en (which would extend the sym file) and before the first column file is
/ touched. It reads types from the files themselves rather than `meta` of the directory, which not
/ every interpreter accepts, treats an enumerated column as the symbol column it is, and a mapped nested
/ column - a string id (#3010) among them - as the general list it is.
/ @param base the partition's directory, without a trailing slash (.Q.par)
/ @param rows the date's rows
/ @return 1b when the partition is absent or agrees with the rows
/ @throws error naming every column whose type differs or which only one side has, with both types
/ @eg .qdev.attached.forced_require_types[`:/nonexistent/2026.09.01/fx;([] sym:enlist `EURUSD; px:enlist 1.1)] -> 1b
.qdev.attached.forced_require_types:{[base;rows]
    if[()~key ` sv base,`.d; :1b];
    / a nested column read off disk is mapped (77h on KDB-X, 77+its element type on PeachQ): the general list it is
    kind:{[v] t:type v; $[t within 20 76; 11h; t within 77 97; 0h; t]};
    ncols:get ` sv base,`.d;
    native:ncols!{[b;kind;c] kind get ` sv b,c}[base;kind] each ncols;
    batch:(cols rows)!kind each value flip rows;
    if[(ncols~cols rows) and native~batch; :1b];
    / only the columns that differ are named (OPSSCR-7): a wide table's agreeing columns would bury them
    names:distinct ncols,cols rows;
    names:names where {[n;b;c] not (c in key n) and (c in key b) and n[c]~b c}[native;batch] each names;
    tname:{[d;c] $[not c in key d; "(absent)"; 0h=d c; "general list"; string .Q.t abs d c]};
    show1:{[tname;n;b;c] string[c],": native ",tname[n;c],", batch ",tname[b;c]}[tname;native;batch];
    why:$[count names; "; " sv show1 each names;
        "the column order differs: native ",(" " sv string ncols),", batch "," " sv string cols rows];
    / the table's path last: KDB-X cuts an error at 254 characters, and the columns are what the reader needs
    '"attached_forced: the batch does not match the native table - nothing was written; ",why," (table ",(1_string base),")"}

/ Evaluated BY THE WRITER: append one date's rows to <root>/<date>/<target>/ and return how many.
/ `p# comes off sym first, as io_hdb.q's append does; forced_sort puts it back. Nothing is written
/ unless forced_require_types accepts the batch, and there is no fallback after a failed upsert:
/ with matching types upsert cannot fail part-way, and any other failure leaves the error to the caller.
/ @param root the HDB root, or ` for the writer's own .wdb.hdbdir
/ @param d the partition date
/ @param target the table
/ @param rows the date's rows, with a time column and no date column
/ @return the rows appended
/ @throws error when the date's only copy is parked in staging or an offline compression of it is unfinished, when
/   the batch's columns or types differ from the partition's, or the date is one the
/   writer's HDB has no partition for while it holds other tables (.qetl.io.scoped_require_partitions, #3315)
/ The writer runs none of our code, so the checks travel with the call (GH2-11): forced_append is a
/ projection that carries forced_require_types, scoped_native, scoped_require_partitions, and the two staging checks
/ (one argument: a lambda takes eight) as its first arguments, and serializes with them. The native tables are read on each call: a forced run writes one table.
.qdev.attached.forced_append:{[check;native;require;staged;root;d;target;rows]
    db:$[null root; hsym .wdb.hdbdir; root];
    if[count p:staged[0][db;d;target];
        '"refused: ",string[target]," on ",string[d]," is only in staging, where a killed uqf write left it: a partition written now would replace its rows - put it back first with uqs data check --attachment NAME --apply; it is at ",p];
    if[count j:staged[1][db;d;target]; '"refused: an offline compression of ",string[target]," on ",string[d]," is unfinished - its original columns are in a backup, and its recovery would put them back over these rows: ",j];
    part:` sv .Q.par[db;d;target],`;
    require[db;native db;target;`$1_string db;enlist d];
    check[.Q.par[db;d;target];rows];
    data:.Q.en[db;rows];
    have:key part;
    if[`sym in have; @[{@[x;`sym;`#]};part;::]];
    $[()~have; part set data; part upsert data];
    count data}[.qdev.attached.forced_require_types;.qetl.io.scoped_native;.qetl.io.scoped_require_partitions;(.qdev.attached.forced_parked;.qdev.attached.forced_pending)]

/ Evaluated BY THE WRITER at the end: sort each date's partition by the table's declared sort order and
/ put `p# on sym (where the interpreter can), as a finished partition is left. Returns how many it sorted.
/ @param root as forced_append's
/ @param target the table
/ @param order the declared sort columns (sort.csv), sent by the manager: the writer has no plant
/ @param dates the dates written; one a uqf write has parked in staging since is skipped - its rows are written, and
/   an error here would have the run made again, and appended twice
/ @return the partitions sorted
.qdev.attached.forced_sort:{[root;target;order;dates]
    db:$[null root; hsym .wdb.hdbdir; root];
    sum {[db;target;order;d]
        base:.Q.par[db;d;target];
        part:` sv base,`;
        if[()~key part; :0];
        (order inter get ` sv base,`.d) xasc part;
        if[`sym in key part; @[{@[x;`sym;`p#]};part;::]];
        1}[db;target;order] each dates}

/ The client's manager: each window's rows go out a date at a time, through forced_append.
/ Refuses every strategy but append - anything else would need to read what the writer holds.
/ Refuses a batch with a row after bounds`max_date before sending any of it: .qetl.io.scoped_check_date.
/ @param call the writer, as a function of one message
/ @param root the HDB root, or ` for the writer's own
/ @param partition_col the column `time copies when the batch has none (the source's time column)
/ @param bounds dict with max_date (the last completed date) and destination (for the message), and optionally
/   calendar (the stack's, .qetl.io.use_calendar): rows are then sent to the partition the stack files them in
/ @return a manager with write, write_keyed and finish
.qdev.attached.forced_manager:{[call;root;partition_col;bounds]
    if[`calendar in key bounds; .qetl.io.use_calendar bounds`calendar];
    write:{[call;root;bounds;pc;target;batch;opts]
        if[not `append~opts`on_conflict;
            '"attached_backfill: -force only appends - pass --on-conflict append (this run: ",string[opts`on_conflict],")"];
        if[target=`market_data;
            '"attached_backfill: -force cannot write market_data - it numbers rid and the pointer columns by row, which the writer's sort would break; use the scoped writer"];
        if[0=count batch; :0];
        .qetl.io.scoped_check_date[bounds;pc;target;batch;0Np];
        data:$[`time in cols batch; batch; `time xcols ![batch;();0b;enlist[`time]!enlist pc]];
        data:(cols[data] except `date)#data;
        days:.qetl.io.scoped_day_of data`time;
        `.qdev.attached.forced_dates set distinct .qdev.attached.forced_dates,distinct days;
        n:sum {[call;root;target;data;days;d] call (.qdev.attached.forced_append;root;d;target;data where days=d)}[call;root;target;data;days] each distinct days;
        / the window's claim records the dates written, as the HDB writer's does (.qetl.io.touched_since). Under no root of this
        / process: forced_sort finishes them on the writer
        `.qetl.io.touched upsert ([] hdb_root:count[distinct days]#`; dt:distinct days; tbl:count[distinct days]#target);
        n}[call;root;bounds;partition_col];
    `write`write_keyed`finish!(
        {[w;target;batch] w[target;batch;enlist[`on_conflict]!enlist `append]}[write];
        write;
        {[call;root;x] / noqa: QF016 niladic
            order:$[`sort_rules in key `.qetl.plant; exec column from .qetl.plant.sort_rules where table=.qdev.attached.dataset; `symbol$()];
            n:call (.qdev.attached.forced_sort;root;.qdev.attached.dataset;$[count order; order; `sym`time];.qdev.attached.forced_dates);
            `.qdev.attached.forced_dates set `date$();
            n}[call;root])}

/ The completed-history bound a forced run was given.
/ @param opts the parsed command line
/ @return the date
/ @throws error when -max_date is not a date: a null one would refuse nothing
.qdev.attached.forced_max_date:{[opts]
    d:"D"$first opts`max_date;
    if[null d; '"attached_backfill: -max_date ",(first opts`max_date)," is not a date"];
    d}

/ The dates this run has sent, for the end-of-run sort.
.qdev.attached.forced_dates:`date$()

\d .
