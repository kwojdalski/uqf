/ fill.q - make every HDB partition hold every declared
/ table, so a query that spans them can run at all.
/ .
/ Run as:  q scripts/hdb/fill.q <hdb root> <generated database.q>
/ .
/ A THIN, SCHEMA-DRIVEN WRAPPER AROUND KX's dbmaint (#1423, #3600). This script
/ decides WHAT is missing, from database.q; dbmaint does the writing.
/ lib/kx-dbmaint/dbmaint.q is KX's own database maintenance module, vendored
/ byte-for-byte at a pinned release (lib/kx-dbmaint/NOTICE.md) and loaded below
/ with `use`; it needs kx.os, and without it this script refuses, saying what to
/ install. Used from it:
/ .
/   addCol    a column into a table in every partition: the column file is
/             written, then `.d`, the latest partition last, so a run that stops
/             part way leaves a loadable database. Used for the declared null of
/             a column every partition of a table lacks.
/ .
/ WHAT IS NOT dbmaint's, AND WHY. Everything that decides rather than writes:
/ .
/   - Which objects are missing. dbmaint knows no schema; it adds to a table
/     that exists, so it cannot repair a table that no partition holds - which
/     is exactly the bootstrap case (#348: the vendored sample holds `quote` and
/     `trade`, and no partition anywhere holds a uqf table yet). The declaration
/     is the authority here, the same file the tickerplant loads. A directory
/     this script has just found to hold no table is written with `set`, the
/     form wdb.q's `inittable` uses, enumerated against the HDB's sym file.
/   - A column only some partitions lack, or whose default is not one null
/     (a derived value, a string, a nested column): dbmaint's addCol goes to
/     every partition with one value, so those are written here, per directory,
/     column file first and `.d` after.
/   - The declared default. A column the partition lacks is written as the
/     declared type's null; a symbol default is enumerated here, with .Q.en,
/     against the HDB's sym file.
/   - Checking the result. dbmaint reports what it did, not whether the
/     database is now whole. The last step re-reads every partition and exits
/     1 naming anything still missing.
/ .
/ A DERIVED DEFAULT, FOR ONE COLUMN (#1925). A column the partition lacks is
/ written as the declared type's null EXCEPT `clock` on `executions` and
/ `market_data`, which is attributed from the rows' own columns by the rules
/ in scripts/hdb/clock_rules.csv: whose clock a stored source_time is
/ depends on which feed wrote the row, and the feed is recoverable from
/ (market, venue) for a book and from venue for a fill. Anything the rules
/ do not name is `unknown - never a guess, and never null, because null is
/ what a mapping that forgot to stamp looks like. The core refuses both. The
/ rule file is read only when such a column is actually missing, so a copy of
/ this script without it still repairs every other column.
/ .
/ A COLUMN THAT IS DELIBERATELY NOT DERIVED: crypto_trades.source_time (#1936). It
/ is the VENUE's own time for a fill, which the recorder began sending after the
/ table was first written. A partition older than that has no venue time to give,
/ and the only value to hand is the plant's receipt `time` - exactly what must not
/ be written into a venue-time column, because the markout core would then score a
/ receipt stamp against venue-clock books as if they shared a clock (#1923). So it
/ is filled with the declared null like any other column, by the default and not by
/ a rule, and the executions normalizer reads a null as "no venue stamp" and puts
/ the fill on the `receipt clock (src/etl/streaming/executions.q). The test that
/ pins it is test_fill_hdb_partitions.q's; `clock` above is the only derived column.
/ .
/ TWO LEVELS, THE SAME FAULT. A missing TABLE fails a query naming whichever
/ table sorts first; a missing COLUMN fails it naming that column in the
/ partition that lacks it - "./2026.01.01/book/venue. OS reports: No such
/ file or directory". Same cause (the schema grew after the partition was
/ written), same repair, so both happen here in one pass.
/ .
/ ONE MIGRATION, ONLY WHEN ASKED (#1999). A third argument, `migrate`, folds the three
/ configuration columns a markout row used to repeat (contract_version, rate_timing,
/ report_ccy) into configuration snapshots: per partition, one LEGACY snapshot for each
/ distinct triple found (recorded in the snapshot store, in $UQF_STATUS_DIR, as the
/ markout jobs record theirs), a `config_id` column naming each row's, and then the three
/ columns dropped. In that order, so an interruption leaves the old columns beside a good
/ config_id (the next run only drops them) and never a row without its configuration.
/ Without `migrate` an existing markout partition gets no config_id at all and is left as it
/ was - the bootstrap fill never deletes a column; `uqs data check` reports the gap. A partition older
/ than the columns has none to read: its rows are the contract's first version, with the
/ rate timing and reporting currency unknown.
/ .
/ TWO MORE THINGS ARE MIGRATED, ONLY WHEN ASKED (#2288), for market_data. A markout runs its
/ as-of join against the memory-mapped partitions and never copies them, which needs three things
/ of a partition the older ones lack, and `migrate` brings them:
/ .
/   bid, ask   the flat level-0 top of each book, derived from the stored ladders by the plant's
/              own rule (top_sides: a price someone could deal at, else null), a chunk of rows
/              at a time so the ladders stay mapped. Held back without `migrate`, like config_id:
/              a null there would read as a withdrawn book, and the bootstrap runs on every command
/   the order  rows sorted by sym, venue, source_time with p# on sym (the plant's declared
/              `sorting`). A rewrite, so it is done in staging and swapped in whole under the HDB
/              write lock (hdb/sort_lib.q) - stop the stack first, as for any migration
/   rid        each row's position in that order, assigned with the sort (an older partition that
/              is already in order only gets the column)
/   <name>_rid the pointer column of each condition market_data declares (two_sided_rid, #3000): the position of the
/              latest row of the row's (sym; venue) run at or before it that passes. Written with the rid by the same
/              rewrite (.qetl.mapped.pointers), so a partition older than the column is refused by the search until this runs
/ .
/ `uqs data check` (dry) lists the partitions that lack the columns or are not in order
/ (scripts/hdb/sort_order.q); `uqs data check --apply` asks, then runs this with `migrate`.
/ .
/ ONE MORE MIGRATION, ONLY WHEN ASKED (#3010): fill_id, exchange_fill_id and request_id were
/ symbol columns and are strings now (a unique id interned in the sym file grows it for ever).
/ A partition that still stores one as an enumerated symbol column has it rewritten as the
/ strings of the same names: the column's rows are read through the sym file (read, never
/ written - its entries stay), written beside the old file under another name, and moved over it,
/ the `#` data file first. A kill between the two moves leaves the old column readable and a stray
/ file beside it, and the next run does it again; no state has a half-converted column. The
/ conversion is checked by reading the new column back before the old one is replaced, and a
/ column that is already strings is not touched. Without `migrate` it is only reported (hdb/
/ column_types.q), like every change of a declared type.
/ .
/ ADDITIVE, ALWAYS - but for those migrations. A table directory that holds a `.d` is never emptied and a
/ column that exists is never rewritten, whatever is in it. A table or a
/ column a partition holds and database.q no longer declares is left alone:
/ that is history, and deleting history is not this script's business. A
/ column whose declared TYPE changed is reported by `uqs data check`
/ and not touched here - "the declaration changed" and "the bytes on disk are
/ wrong" are different claims, and only a person can tell which. dbmaint's
/ castcol, renamecol, deletecol and rentable load with the file and are called
/ by nothing here. A directory that exists but holds no `.d` is not a table this
/ script may write into: it is reported and left alone, and the check fails.
/ Running it twice changes nothing the second time.
/ .
/ WHAT THIS DOES NOT CLAIM. No transaction: a kill between two columns leaves
/ the partitions written so far repaired and the rest not, and the next run
/ finishes the job. Concurrent writers are held off, not tolerated (#3106): once there is
/ something to write - always, with `migrate` - the run takes the HDB root exclusively
/ (.qetl.io.exclusive_take, the lock migrate, alter and sample take, wait 0), and a root
/ a writer or a compression holds is refused naming the holder, with nothing written.
/ A whole database takes no lock. And no reload: a running
/ HDB process must be told to \l . by whoever runs this.
/ .
/ A refusal: said on stderr, and exit 1. A script q loads that signals does not
/ end the process - q prints the error and waits on stdin, which is closed, and
/ exits 0 - so the caller (hdb_fill.fill_hdb_partitions, which reads the exit
/ code) would be told a repair that never ran had succeeded.
die:{[msg] -2 "hdb_fill: ",msg; exit 1}

/ Load a q file. `\l` refuses a path holding a space ('nyi on KDB-X), even a
/ relative one, so q changes into the file's directory, loads it by name and
/ changes back (OPSSCR-3); only a file whose own name holds a space is refused.
/ The same function as scripts/hdb/alter.q's: each script stands alone.
/ @param f the file, a path string
load_file:{[f]
    i:last where "/"=f;
    if[null i; :system "l ",f];
    if[" " in name:(1+i)_f; '"cannot load ",f,": q's \\l refuses a file name holding a space"];
    here:system "cd";
    system "cd ",$[i=0; "/"; i#f];
    r:@[{[n] system "l ",n; ""};name;{[e] e}];
    system "cd ",here;
    if[count r; 'r];}

hdb_root:hsym `$first .z.x;
schema_file:hsym `$.z.x 1;
/ the markout configuration migration (#1999) and the market_data one (#2288) run only when asked
migrate:(2<count .z.x) and "migrate"~.z.x 2;

if[()~key hdb_root; die "no HDB at ",string hdb_root];
if[()~key schema_file; die "no schema at ",string schema_file];

/ The dbmaint module, loaded by name from lib/kx-dbmaint, found from this script's own path:
/ scripts/hdb/ is two levels below the tree that holds lib/, in a checkout and in a release
/ alike. .z.f is the script as it was named on the command line, so a bare name resolves
/ against the directory q was started in. Never the working directory's lib/: a script run
/ from one tree must load the dbmaint that tree ships. `use` on a path is not portable, so
/ the directory is put on the module search path. Its log goes to stderr.
script_dir:{[f] $[0=count i:where "/"=f; ""; (1+last i)#f]} string .z.f;
dbmaint_dir:script_dir,"../../lib/kx-dbmaint";
if[()~key hsym `$dbmaint_dir,"/dbmaint.q"; die "no dbmaint.q at ",dbmaint_dir," - lib/kx-dbmaint ships with every release"];
if[not @[{use`kx.os; 1b};::;{0b}];
    die "dbmaint needs the kx.os module: install KDB-X 5 or later with kx.os, or run under PeachQ"];
.Q.m.SP,:enlist dbmaint_dir;
dbmaint:use`dbmaint;
dbmaint.setLogger `info`warn`error!({[x]};{[x] -2 x;};{[x] -2 x;});

/ The sort migration's functions and what it reads of src/etl (the plant's sort rules and row-number
/ columns, the HDB writer's staging and swap). Only a migration needs them.
sorted_tables:(`symbol$())!();
if[migrate;
    load_file script_dir,"sort_lib.q";
    load_etl[script_dir,"../../src/etl/"];
    sorted_tables:sort_rules[]];

/ Load the definitions at ROOT and take the difference, rather than into a
/ namespace of their own. `\d .hdbfill` would be tidier to read and does
/ not work: inside it, the root-level `schema_file` this script just
/ assigned does not resolve, which is invariant 5's trap in
/ scripts/processes/torq_pipeline.q wearing a different hat. Diffing
/ `tables[]` across the load names exactly what the file declares, with no
/ namespace to get lost in.
before_load:tables[];
load_file 1_string schema_file;
declared:tables[] except before_load;

/ A partition directory's name: a date, the only scheme this stack writes.
/ allpaths accepts anything starting with a digit; a stray `2026.01.01.bak`
/ or a file called `1` is not a partition and must not get a table written
/ into it.
date_shaped:{[name] name like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]"}

/ The partition a table directory sits in.
/ @param dir a table directory, `:<root>/<partition>/<table>
/ @return the partition's directory name, a string
partition_name:{[dir] first -2#"/" vs string dir}

/ Every date-partitioned directory for a table, in partition order, following par.txt in a
/ segmented database. A table directory need not exist yet: this builds the path a partition
/ WOULD hold it at, which is what lets a table absent from every partition be written without
/ a reference partition. A segment par.txt names relatively is read against the root, as q
/ reads it (OPSSCR3-2).
/ @param root the HDB root
/ @param table_name the table name
/ @return table directories, oldest partition first
table_dirs:{[root;table_name]
    pt:` sv root,`par.txt;
    segs:$[()~key pt; enlist root;
        {[root;s] hsym `$$["/"=first s; s; (1_string root),"/",s]}[root] each l where 0<count each l:trim read0 pt];
    dirs:raze {[t;seg] ` sv/:seg,/:(k where date_shaped each string k:key seg),\:t}[table_name] each segs;
    dirs iasc partition_name each dirs}

/ The declared default for one column: the empty typed list, which add_col
/ repeats to the partition's own row count, so it is the declared type's null
/ for every row. A symbol column must point into root/sym or the database
/ cannot be mapped, so it is enumerated here. A string id (#3010, id_text_cols)
/ is declared a general list (`fill_id:()`), with no typed empty to repeat:
/ () repeated is a column of empty general lists, which `like` and every string
/ function refuse. Its null is the empty string, so that is its default. Any
/ other general list keeps empty lists: database.q does not say what a nested
/ column holds, and a string in a column of float ladders would be as wrong.
/ @param root the HDB root, whose sym file a symbol column enumerates against
/ @param table_name the table whose root-level value carries the declared shape
/ @param col the column
/ @return an empty typed list, enumerated if symbol; one empty string for a string id
declared_default:{[root;table_name;col]
    empty:0#(value table_name)col;
    el:$[0h=type empty; nested_element[table_name;col]; " "];
    $[11h=abs type empty; (.Q.en[root] flip enlist[`v]!enlist empty)`v;
      (0h=type empty) and col in id_text_cols; enlist "";
      (0h=type empty) and not el=" "; enlist 0#(lower el)$();
      empty]}

/ The element type this tree declares for a nested column (.qetl.plant.nested, exported to src/etl/generated/plant_schema.json beside this
/ script's tree): an old partition's empty row is an empty list of that type, as the plant pads a live add with. " " when the tree declares
/ none, or this script runs without it, and the column stays as it was.
/ @param table_name the table
/ @param col the nested column
/ @return the type character, upper case, or " "
nested_element:{[table_name;col]
    f:hsym `$script_dir,"../../src/etl/generated/plant_schema.json";
    if[()~key f; :" "];
    t:(.j.k raze read0 f)`tables;
    if[not table_name in key t; :" "];
    n:t[table_name]`nested;
    $[col in key n; first n col; " "]}

/ The history-fill rules for `clock` (#1925): one row per (table, market, name)
/ in scripts/hdb/clock_rules.csv, found from this script's own path. Read
/ only when a clock column has to be filled.
/ @return the rules, columns tbl, market, name, clock
clock_rules:{[]
    f:hsym `$script_dir,"clock_rules.csv";
    if[()~key f; die "no hdb/clock_rules.csv beside this script - the clock history fill needs it (#1925)"];
    ("SSSS";enlist ",") 0: f}

/ The columns the FX markout tables gained with the markout contract (#1935) whose
/ missing values are DERIVED from the columns the stored rows already hold, not null:
/ the contract's move, quote_ccy, quote_amount, price, ref_t0 and ref_t1, FX's
/ pip_value, and the clock. What a stored row cannot say stays the declared null: rate and
/ report_amount, because no rate was ever declared for a stored row. The wide table already
/ held price, ref_t0 and ref_t1. config_id is derived too, but from a different place
/ (derived_config below): the snapshot store.
fx_derived:`fx_markout`fx_markout_wide!(`clock`quote_ccy`move`pip_value`quote_amount`price`ref_t0`ref_t1;`clock`quote_ccy`move`pip_value`quote_amount)

/ The markout datasets whose rows used to repeat their configuration (#1999), and the three
/ columns that were: the migration's inputs, dropped once config_id names the snapshot.
markout_tables:`fx_markout`fx_markout_wide`crypto_markout
legacy_config_cols:`contract_version`rate_timing`report_ccy

/ Is this column one whose missing values are derived, not null (#1925, #1935)?
/ @param table_name the table
/ @param col the column
/ @return 1b for `clock on executions and market_data (attributed by rule), and for a
/   derived contract column of the FX markout tables
/ A table's pointer columns (#3000), by the convention the plant's conditions give them: `<name>_rid`, in the declared schema this
/ script loaded - the bootstrap fill loads no plant, and must hold these back exactly as it holds back rid.
/ @param table_name the table
/ @return the declared columns named `*_rid` other than rid, for market_data; none for any other table
pointer_cols:{[table_name]
    $[table_name=`market_data; [c:cols value table_name; c where (string[c] like "*_rid") and not c=`rid]; `symbol$()]}

derived_column:{[table_name;col]
    $[(table_name in markout_tables) and col=`config_id; 1b;
      table_name=`market_data; col in `clock`bid`ask`rid,pointer_cols[table_name];
      table_name=`executions; col=`clock;
      table_name in key fx_derived; col in fx_derived table_name;
      0b]}

/ The columns an EXISTING partition of a table gets only when the migration is asked for, because they are
/ derived from the partition's stored columns and the bootstrap runs on every command: a markout table's
/ config_id (derived from the old configuration columns, which only the migration drops, #1999) and
/ market_data's flat top and row number (#2288).
/ @param table_name the table
/ @return the held-back columns
held_cols:{[table_name]
    $[table_name in markout_tables; enlist `config_id;
      table_name=`market_data; `bid`ask`rid,pointer_cols[table_name];
      `symbol$()]}

/ One of market_data's flat columns, derived from the columns beside it. A partition that lacks the
/ ladders keeps the declared null: nothing is guessed.
/ @param root the HDB root
/ @param dir a table directory that holds a `.d`
/ @param col bid, ask or rid
/ @return the column, one value per row
derived_flat:{[root;dir;col]
    have:disk_cols dir;
    n:count get ` sv dir,first have;
    if[col=`rid; :til n];
    side:$[col=`bid; `bid_prices`bid_sizes; `ask_prices`ask_sizes];
    if[not all side in have; :declared_default[root;`market_data;col]];
    derived_side[dir;side 0;side 1]}

/ The stored columns the derivation of an FX markout column reads.
/ @param table_name fx_markout or fx_markout_wide
/ @param col the column to derive
/ @return the columns it needs, none for a constant
fx_needs:{[table_name;col]
    pf:$[table_name=`fx_markout; `pips; `total_pips];
    $[col=`clock; `$();
      col=`quote_ccy; enlist `sym;
      col=`move; `pip_factor,pf;
      col=`pip_value; `size`pip_factor;
      col=`quote_amount; `size`pip_factor,pf;
      col=`price; `venue`sym`fill_id`horizon`kind`price_t0;
      `venue`sym`fill_id`horizon`kind`price_t1]}

/ The value of column c on the rows whose kind is knd, looked up for every row of its
/ (venue; sym; fill_id; horizon) - a venue numbers its fills per symbol (#3312) - a long table repeats the execution's facts on each component.
/ @param d the stored columns, as a dictionary
/ @param knd the component to read
/ @param c the column to read
/ @return a float per row, null where the (execution, horizon) has no such component
by_component:{[d;knd;c]
    k:flip d`venue`sym`fill_id`horizon;
    w:where (d`kind)=knd;
    (d[c] w) (k w)?k}

/ One FX markout column, derived from the columns beside it. A partition that lacks a
/ column the derivation reads keeps the declared null: nothing is guessed.
/ @param root the HDB root, whose sym file a symbol column enumerates against
/ @param table_name fx_markout or fx_markout_wide
/ @param dir a table directory that holds a `.d`
/ @param col the column to derive
/ @return the column, one value per row, enumerated if symbol
derived_fx:{[root;table_name;dir;col]
    n:count get ` sv dir,first disk_cols dir;
    need:fx_needs[table_name;col];
    if[not all need in disk_cols dir; :declared_default[root;table_name;col]];
    `sym set get ` sv root,`sym;
    d:$[count need; need!{[dir;c] v:get ` sv dir,c; $[type[v] within 20 76h; value v; v]}[dir] each need; ()!()];
    pips_col:$[table_name=`fx_markout; `pips; `total_pips];
    v:$[col=`clock; n#`unknown;
        col=`quote_ccy; [u:distinct d`sym; q:{`$-3#string x} each u; q u?d`sym];
        col=`move; (`float$d pips_col)%`float$d`pip_factor;
        col=`pip_value; (`float$d`size)%`float$d`pip_factor;
        col=`quote_amount; (`float$d`size)*(`float$d pips_col)%`float$d`pip_factor;
        col=`price; by_component[d;`total;`price_t0];
        col=`ref_t0; by_component[d;`execution;`price_t1];
        by_component[d;`total;`price_t1]];
    $[11h=abs type v; (.Q.en[root] flip enlist[`v]!enlist v)`v; v]}

/ Load the snapshot store and the markout configuration's legacy pin, once, from this script's own
/ tree (scripts/gates/ is two levels below src/), and refuse to go on if the status directory the
/ store lives in is not named: a migration that cannot record its snapshots must not drop the
/ columns they replace.
load_snapshot_store:{[]
    if[not ()~key `.qetl.snapshot; :1b];
    f:{[d;n] hsym `$d,"../../src/etl/",n} script_dir;
    needed:f each ("core/status.q";"core/backfill_state.q";"core/config_snapshot.q";"transforms/config_markout.q");
    if[any ()~/:key each needed; die "no src/etl beside this script - the markout configuration migration needs its snapshot store (#1999)"];
    load_file each 1_/:string needed;
    / the status directory is status.q's to name; with neither of its variables set it refuses
    @[.qetl.status.status_dir;::;{[e] die "the markout configuration migration records snapshots in the status directory: set UQF_STATUS_DIR (or TORQDATA) first"}];
    1b}

/ A markout partition's config_id: the legacy snapshot each row's old configuration columns name.
/ .
/ One snapshot per DISTINCT (contract_version, rate_timing, report_ccy) in the partition,
/ recorded in the store (idempotently: the id is the triple's digest, so the same triple in
/ another partition, or on a second run, is the same snapshot). A column the partition lacks
/ reads as the old rows' own answer: contract_version 1, the rate timing and reporting
/ currency unknown.
/ @param root the HDB root, whose sym file a symbol column enumerates against
/ @param table_name a markout table
/ @param dir a table directory that holds a `.d`
/ @return the config_id column, enumerated
derived_config:{[root;table_name;dir]
    load_snapshot_store[];
    n:count get ` sv dir,first disk_cols dir;
    have:disk_cols dir;
    `sym set get ` sv root,`sym;
    read:{[dir;c] v:get ` sv dir,c; $[type[v] within 20 76h; value v; v]}[dir];
    cv:$[`contract_version in have; `long$read `contract_version; n#1];
    rt:$[`rate_timing in have; `symbol$read `rate_timing; n#`];
    rc:$[`report_ccy in have; `symbol$read `report_ccy; n#`];
    trip:flip `cv`rt`rc!(cv;rt;rc);
    u:distinct trip;
    ids:{[table_name;p] .qpipe.transform.config_markout.legacy_pin[table_name;p`cv;p`rt;p`rc]}[table_name] each u;
    v:`symbol$ids u?trip;
    -1 "  ",partition_name[dir],"/",string[table_name],": config_id from ",string[count u]," legacy snapshot(s) - ",
        ", " sv string distinct v;
    (.Q.en[root] flip enlist[`v]!enlist v)`v}

/ Drop one column from one table directory: out of `.d` first, so the table stops listing it
/ before its file goes, then the file. A kill between the two leaves an orphan file and a
/ table that is already right.
/ @param dir a table directory that holds a `.d`
/ @param col the column
drop_col:{[dir;col]
    (` sv dir,`.d) set (disk_cols dir) except col;
    @[hdel;` sv dir,col;{[e] (::)}];}

/ After a markout partition holds a config_id, the configuration columns it replaces go.
/ Only when config_id is there and as long as the table is, so nothing is dropped that the
/ snapshot does not already name.
/ @param table_name a markout table
/ @param dir a table directory that holds a `.d`
/ @return the columns dropped
drop_legacy:{[table_name;dir]
    d:disk_cols dir;
    old:legacy_config_cols inter d;
    if[(not `config_id in d) or 0=count old; :`$()];
    n:count get ` sv dir,first d except `config_id,old;
    if[n<>count get ` sv dir,`config_id; die "config_id is shorter than ",string[table_name]," in ",(1_string dir)," - the legacy columns are kept"];
    drop_col[dir;] each old;
    -1 "  ",partition_name[dir],"/",string[table_name],": dropped ",", " sv string old;
    old}

/ The clock of each (market, name) pair, by the rules: an exact market-and-name
/ rule wins over a `*` rule for that market, and a pair no rule names is
/ `unknown. Executions have no market, so both sides are null for them.
/ @param rules the rules of ONE table
/ @param m the pair's market, or null
/ @param nm the pair's source (market_data) or venue (executions)
/ @return the clock symbol
clock_of:{[rules;m;nm]
    hits:(exec clock from rules where market=m, name=nm),exec clock from rules where market=m, name=`$"*";
    $[count hits; first hits; `unknown]}

/ One partition's clock column, attributed from the columns beside it. A column
/ the partition lacks (a book older than `market`) leaves its rows `unknown.
/ @param root the HDB root, whose sym file the key columns enumerate against
/ @param table_name executions or market_data
/ @param dir a table directory that holds a `.d`
/ @return a symbol vector, one clock per row
derived_clock:{[root;table_name;dir]
    n:count get ` sv dir,first disk_cols dir;
    key_cols:$[table_name=`market_data; `market`venue; enlist `venue];
    if[not all key_cols in disk_cols dir; :n#`unknown];
    `sym set get ` sv root,`sym;
    cols_read:{[dir;c] value get ` sv dir,c}[dir] each key_cols;
    pairs:$[table_name=`market_data; flip `market`name!cols_read; flip `market`name!(n#`;first cols_read)];
    rules:select from clock_rules[] where tbl=table_name;
    seen:distinct pairs;
    found:{[rules;p] clock_of[rules;p`market;p`name]}[rules] each seen;
    out:found seen?pairs;
    tally:count each group out;
    -1 "  ",partition_name[dir],"/",string[table_name],": clock from the rules - ",
        ", " sv {string[x]," ",string y}'[key tally;value tally];
    out}

/ The columns a table directory holds, from its `.d`: the authority for what a
/ splayed table holds, not the directory listing, because a nested column
/ writes TWO files (`bids` and `bids#`) and appears in `.d` once.
/ @param dir a table directory that holds a `.d`
/ @return the column names
disk_cols:{[dir] get ` sv dir,`.d}

/ The declared columns a table directory lacks.
/ @param table_name the table name
/ @param dir a table directory that holds a `.d`
/ @return the missing columns, in declared order
missing_cols:{[table_name;dir] (cols value table_name) except disk_cols dir}

/ Does a column have a file in a table directory - its own, or a nested column's `#`?
/ @param dir a table directory
/ @param col the column name
/ @return 1b when either file is there
has_col_file:{[dir;col] any not ()~/:key each (` sv dir,col;`$(string ` sv dir,col),"#")}

/ The declared columns `.d` does not name but whose file is there: a write that stopped between a
/ column and its `.d` (alter.q's `partial`). The rule `uqs data check` reads by (hdb_shape.table_shape):
/ such a file is no column to q, and no gap to fill - a write would put declared nulls over it (#3339).
/ @param table_name the table name
/ @param dir a table directory that holds a `.d`
/ @return those columns, in declared order
unlisted_cols:{[table_name;dir] c:missing_cols[table_name;dir]; c where has_col_file[dir] each c}

/ Write a column file compressed as a sibling was: a plain set left it uncompressed in a compressed partition (OPSSCR3-9;
/ stage_migration.q and alter -cast keep compression the same way). A plain sibling leaves it plain.
/ @param sib a column file of the same partition
/ @param f the file to write
/ @param v the values
set_like:{[sib;f;v]
    z:@[-21!;sib;{[e] ()!()}];
    $[count z; (f;z`logicalBlockSize;z`algorithm;z`zipLevel) set v; f set v];}

/ A column named in a table directory's `.d` at its declared place among the columns the directory holds (never past a
/ later declared one), so every partition ends in one order whichever columns each lacked, and whether dbmaint added
/ a common one first (it appends).
/ @param table_name the table name, for the declared order
/ @param dir a table directory
/ @param col the column, its file already there
place_col:{[table_name;dir;col]
    c:disk_cols[dir] except col;
    pos:(cols value table_name)?;
    at:1+max -1,where (pos each c)<pos col;
    (` sv dir,`.d) set (at#c),col,at _ c;}

/ A column into one table directory: its file first, then `.d` (a stop between them leaves a file
/ `.d` does not name, which q ignores), refused where the column's file is already there - the real
/ column would be nulled (#3339).
/ @param table_name the table name, for the declared order
/ @param dir a table directory
/ @param col the column to add
/ @param v its default, repeated to the directory's row count
add_col:{[table_name;dir;col;v]
    if[has_col_file[dir;col];
        '"refusing to add ",string[col]," to ",(1_string dir),": its file is there though .d does not name it"];
    c:first disk_cols dir;
    set_like[` sv dir,c;` sv dir,col;(count get ` sv dir,c)#v];
    place_col[table_name;dir;col]}

/ The declared columns a table directory lacks and this run should add: those .d does not name and no
/ file holds, bar the ones the migration alone derives from stored columns.
/ @param table_name the table name
/ @param dir a table directory that holds a `.d`
/ @return the columns, in declared order
absent_of:{[table_name;dir]
    absent:missing_cols[table_name;dir] except unlisted_cols[table_name;dir];
    $[migrate; absent; absent except held_cols table_name]}

/ The declared nulls dbmaint adds to a table in every partition at once: the columns every
/ partition of the table lacks, whose default is one simple null (no derived value, string
/ or nested column), when every date partition holds the table. A refusal by dbmaint, which
/ checks before it writes - a stray directory it takes for a partition - leaves the columns
/ to repair_dir.
/ @param root the HDB root
/ @param table_name the table
/ @return the columns added
bulk_add:{[root;table_name]
    ds:table_dirs[root;table_name];
    if[(0=count ds) or any ()~/:key each ` sv/:ds,\:`.d; :`$()];
    c:(inter/) absent_of[table_name] each ds;
    c:c where {[t;c] (not derived_column[t;c]) and (type 0#(value t) c) within 1 19h}[table_name] each c;
    done:c where {[r;t;c] .[{[r;t;c] dbmaint.addCol[r;t;c;first 0#(value t) c]; 1b};(r;t;c);{[e] 0b}]}[root;table_name] each c;
    / dbmaint appends: each column goes back to its declared place, as add_col puts it
    {[t;ds;c] place_col[t;;c] each ds}[table_name;ds] each done;
    done}

/ The id columns that became strings (#3010): a declared general-list column of one of these
/ names that a partition still holds as symbols is converted.
id_text_cols:`fill_id`exchange_fill_id`request_id

/ Is this type on disk a symbol column - enumerated against the sym file, or plain symbols?
/ @param t a type number
/ @return 1b for a symbol column
is_symbol_col:{[t] (t=11h) or t within 20 76h}

/ Move a splayed column's files over another's: the `#` data file first, so the old column
/ stays readable until the one move that matters.
/ @param dir a table directory
/ @param src the column file to move
/ @param dst the column file it replaces
move_col:{[dir;src;dst]
    / each path one single-quoted shell word: in double quotes a $ or a backtick in it is expanded (OPSSCR-10)
    word:{[p] "'",ssr[1_string p;"'";"'\\''"],"'"};
    mv:{[word;a;b] system "mv -f ",word[a]," ",word b}[word];
    f:` sv dir,src; t:` sv dir,dst;
    if[not ()~key `$(string f),"#"; mv[`$(string f),"#";`$(string t),"#"]];
    mv[f;t]}

/ Convert the id columns of one table directory that are stored as symbols into strings.
/ @param root the HDB root, whose sym file the old column enumerates against
/ @param table_name the table
/ @param dir a table directory that holds a `.d`
/ @return the columns converted
retype_ids:{[root;table_name;dir]
    c:id_text_cols inter cols value table_name;
    want:$[count c; c where 0h=abs type each (value table_name) c; `$()];
    have:want inter disk_cols dir;
    old:have where {is_symbol_col type get ` sv x,y}[dir] each have;
    if[0=count old; :`$()];
    `sym set get ` sv root,`sym;
    {[dir;c]
        v:get ` sv dir,c;
        text:string v;
        tmp:`$"zz_text_",string c;
        set_like[` sv dir,c;` sv dir,tmp;text];
        / the new column read back before it replaces the old one
        if[not text~get ` sv dir,tmp; die "the strings of ",string[c]," read back different in ",1_string dir];
        move_col[dir;tmp;c];
        -1 "  ",partition_name[dir],": ",string[c]," converted from symbols to strings (",string[count text]," rows)"}[dir] each old;
    old}

/ Repair one table directory.
/ @return `table if it wrote an empty table, `skipped for a directory that
/   exists with no .d, else the columns it added (empty when none was missing)
repair_dir:{[root;table_name;dir]
    if[()~key ` sv dir,`.d;
        / a directory that exists with no .d is not ours to write into
        if[not ()~key dir; :`skipped];
        / staged beside the root and renamed in, so a kill mid-write leaves a stage the next run replaces, never a
        / table directory without .d for every later run to leave alone (the HDB writer's own stage-and-swap, #2185)
        / into dir itself, the segment that holds the date: .Q.par picks a par.txt segment by date, not by where the partition is
        .qetl.io.sh["mv";(.qetl.io.stage[root;"D"$partition_name dir;table_name;.Q.en[root;0#value table_name]];1_string dir)];
        :`table];
    / a file .d does not name is left alone, never written over: problems_in names it (#3339); an
    / existing partition gets the columns derived from its stored ones only when the migration is asked for
    absent:absent_of[table_name;dir];
    {[root;table_name;dir;col]
        v:$[not derived_column[table_name;col]; declared_default[root;table_name;col];
            col=`config_id; derived_config[root;table_name;dir];
            table_name in key fx_derived; derived_fx[root;table_name;dir;col];
            (table_name=`market_data) and col in `bid`ask`rid; derived_flat[root;dir;col];
            (table_name=`market_data) and col in pointer_cols[table_name]; (count get ` sv dir,first disk_cols dir)#0N;
            (.Q.en[root] flip enlist[`v]!enlist derived_clock[root;table_name;dir])`v];
        add_col[table_name;dir;col;v]}[root;table_name;dir] each absent except bulked table_name;
    if[migrate and table_name in markout_tables; drop_legacy[table_name;dir]];
    if[migrate; if[count retype_ids[root;table_name;dir]; `retyped set retyped+1]];
    / the declared order of a table that has one, and its row numbers (#2288): a rewrite, in staging
    if[migrate and table_name in key sorted_tables;
        dt:"D"$partition_name dir;
        if[sort_partition[root;dt;table_name;sorted_tables table_name];
            -1 "  ",partition_name[dir],"/",string[table_name],": rewritten in ",(", " sv string key sorted_tables table_name)," order, rows numbered"]];
    absent,bulked table_name}

/ What is still wrong, read back from disk rather than taken from what the
/ repair says it did: every declared table must hold a .d that names every
/ declared column, and a file for each.
/ @return one line per problem, empty if the database is whole
problems_in:{[table_name;dir]
    if[()~key ` sv dir,`.d; :enlist "no table at ",1_string dir];
    / not migrating, an existing partition lacks the columns the migration derives, by design
    held:$[not migrate; held_cols table_name; `$()];
    / before anything else: these are the one thing no rerun of the fill will mend (#3339)
    orphans:unlisted_cols[table_name;dir];
    if[count orphans;
        :enlist "column file(s) .d does not name in ",(1_string dir),": ",(", " sv string orphans),
            " - a write stopped half-way; check each file, then add it to .d or delete it by hand"];
    lacks:missing_cols[table_name;dir] except held;
    if[count lacks; :enlist "columns not in .d of ",(1_string dir),": ",", " sv string lacks];
    declared_cols:(cols value table_name) except held;
    files:` sv/:dir,/:declared_cols;
    gone:declared_cols where {()~key x} each files;
    $[count gone; enlist "column files missing in ",(1_string dir),": ",", " sv string gone; ()]}

-1 "hdb:        ", string hdb_root;
-1 "declared:   ", string[count declared], " table(s) in ", string schema_file;

/ One row per (table, partition): the directory the table lives or would live in.
dirs:raze {[root;table_name] table_dirs[root;table_name]}[hdb_root] each declared;
tabs:raze {[root;table_name] count[table_dirs[root;table_name]]#table_name}[hdb_root] each declared;
parts:partition_name each dirs;
partitions:asc distinct parts;
-1 "partitions: ", string[count partitions], " (", (", " sv partitions), ")";

/ No partition at all - an empty HDB, the state of a fresh install - is
/ already whole: there is nothing a declared table could be missing from, and
/ this script never creates a partition (#1513).
if[0=count partitions; -1 ""; -1 "already rectangular - nothing to do"; exit 0];

/ THE WRITE HOLD (#3106). Everything below writes partitions and enumerates against the sym file, so it holds the root exclusively
/ like migrate, alter and sample: wait 0 (a held root means something is still writing, and the operator is told who),
/ the root lock then the end of every live claim, then the sym mutex. Taken only when there is something to write - the
/ bootstrap runs this on every command, and a whole database must not be refused because a backfill is running. A parent
/ that already holds the root (`-holder <its pid>`, last on the line) is adopted instead (.qetl.io.adopt_hold), so a q
/ child works under its uqs parent's hold; this process then gives back nothing. Given up on every exit, a refusal too.
/ io_hdb_staging.q too: what a killed write left in the staging area is put back before anything is decided to be missing.
lock_modules:hsym `$script_dir,/:"../../src/etl/core/",/:("backfill_state.q";"process_name.q";"lock_wait.q";"io_hdb.q";"io_hdb_staging.q";"io_hdb_claims.q");

/ Take, or adopt, the root's exclusive hold for the rest of this run, and put back every table a killed write left in the staging
/ area (.qetl.io.restore_every_retired, #2866): the only copy of a partition a writer killed between its swap's two renames left
/ is there, so the partition reads as missing a table, and an empty one written over it would be taken by the next write for
/ the replacement - and the retired rows deleted.
/ @return the root lock's path
take_root:{[]
    if[not all `exclusive_take`restore_every_retired in key `.qetl.io;
        if[count gone:lock_modules where ()~/:key each lock_modules; die "no ",1_string first gone," - the write lock needs it"];
        {load_file 1_string x} each lock_modules];
    g:$[count h:.Q.opt[.z.x]`holder;
        `$.qetl.io.adopt_hold[hdb_root;"J"$first h];
        [.qetl.io.exclusive_take[hdb_root;0D;.z.i];
         .qetl.io.holding,:g:`$.qetl.io.hdb_lock hdb_root;
         .z.exit:{[code] @[.qetl.io.exclusive_give[hdb_root;];.z.i;{[e] -2 "hdb_fill: ",e}];};
         g]];
    n:.qetl.io.restore_every_retired hdb_root;
    if[n; -1 "restored ",string[n]," table(s) a killed write left in ",.qetl.io.staging hdb_root];
    string g}

/ What an unmigrated run would still have to write: a missing table or column, or a directory left alone.
need_write:migrate or 0<count .[{[tb;dr] raze problems_in'[tb;dr]};(tabs;dirs);{[e] die "could not check the database: ",e}];
if[need_write;
    @[take_root;::;{[e] die "the HDB write lock is held - ",e,"\nhdb_fill: stop the writers, or run it again once they have ended"}]];

retyped:0
/ the columns dbmaint adds to a whole table first, which the pass over its directories then reports as it does its own
bulked:declared!bulk_add[hdb_root] each declared;
outcomes:.[{[tb;dr] repair_dir[hdb_root]'[tb;dr]};(tabs;dirs);{[e] die "repair stopped: ",e}];
/ Cast to boolean and long: `each` over an empty general list returns an
/ empty general list, and `sum` of that is () rather than 0, which would make
/ the report's `$[...]` condition a list and signal 'type (#1513).
wrote:"b"${x~`table} each outcomes;
skipped:"b"${x~`skipped} each outcomes;
added:not wrote or skipped;
written:sum wrote;
patched:sum "j"$count each outcomes where added;
{[parts;outcomes;wrote;added;part]
    here:parts~\:part;
    n:sum wrote and here;
    if[n>0; -1 "  ",part,": wrote ",string[n]," missing table(s)"];
    grew:raze outcomes where added and here;
    if[count grew;
        -1 "  ",part,": added ",string[count grew]," column(s) - ", ", " sv string grew];
    }[parts;outcomes;wrote;added] each partitions;
if[any skipped;
    -2 "hdb_fill: left alone, no .d in: ",", " sv 1_'string dirs where skipped];

/ Check the result.
found:.[{[tb;dr] raze problems_in'[tb;dr]};(tabs;dirs);{[e] die "could not check the result: ",e}];
if[count found;
    -2 "hdb_fill: the database is still not whole:";
    -2 each "  ",/:found;
    exit 1];

-1 "";
-1 $[(written=0) and (patched=0) and retyped=0;
    "already rectangular - nothing to do";
    "filled ",string[written]," table directory(ies) and ",
      string[patched]," column(s)",$[retyped; ", and converted the id columns of ",string[retyped]," table directory(ies) to strings"; ""]];
exit 0
