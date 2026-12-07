/ sort_order.q - the HDB partitions that are not in their declared sort order (#2288).
/ .
/ Run as:  q scripts/hdb/sort_order.q <hdb root> <partitions file>
/ .
/ The root holds the sym file the enumerated columns are read against. The partitions file names the partitions to read, one directory per line - what
/ scripts/hdb/layout.q found, as stack/hdb_layout.py writes it. Reads, writes nothing:
/ it is the DRY half of the sort migration `uqs data check --apply` runs (hdb/fill.q).
/ .
/ A table that declares a sort rule (src/etl/plant_tables.q `sorting`) is stored sorted by its
/ columns with their attributes, and holds its row numbers if it declares a column for them. A
/ partition written before the rule, or by something that did not follow it, is listed here
/ with what is wrong, because a markout's as-of join against it would be wrong or would scan.
/ .
/ One line per finding - unsorted|<partition directory>|<table>|<why> - then DONE. A table sorted sym, venue, time (crypto_book) also gets
/ stamp|<partition directory>|<table>|<checked>|<backwards>|<null pairs>: how its source_time runs within each (sym, venue), sampled; a report, not a finding. q exits 0
/ whatever happens while a script runs, so the caller believes DONE, never the exit code.
/ Load a q file. `\l` refuses a path holding a space ('nyi on KDB-X), even a
/ relative one, so q changes into the file's directory, loads it by name and
/ changes back (OPSSCR-3, #3392); only a file whose own name holds a space is refused.
/ The same function as scripts/hdb/fill.q's: each script stands alone.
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
parts_file:hsym `$.z.x 1;
if[()~key parts_file; '"hdb_sort_order: no partitions file at ",string parts_file];
/ a database with no enumerated column has no sym file, and nothing to decode
if[not ()~key ` sv hdb_root,`sym; `sym set get ` sv hdb_root,`sym];

/ src/etl, found from this script's own path (scripts/gates/ is two levels below the tree).
script_dir:{[f] $[0=count i:where "/"=f; ""; (1+last i)#f]} string .z.f;
load_file script_dir,"sort_lib.q";
load_etl[script_dir,"../../src/etl/"];

rules:sort_rules[];

/ A partition directory that is not there is refused, never read as one holding
/ no table: a relative segment once reached this as a path from the wrong
/ directory, and every partition in it was skipped without a word (OPSSCR-1).
parts:read0 parts_file;
if[count gone:parts where ()~/:key each hsym each `$parts;
    '"hdb_sort_order: no partition directory at ",", " sv gone];

/ Each partition directory's own table directories, judged against their rules.
{[part]
    {[part;tbl]
        dir:` sv (hsym `$part),tbl;
        if[()~key ` sv dir,`.d; :()];
        why:unsorted_reason[dir;tbl;rules tbl];
        if[count why; -1 "|" sv ("unsorted";part;string tbl;why)];
        / a report, never a finding: whether source_time ascends within each (sym, venue) run (#3006)
        r:stamp_report[dir;rules tbl];
        if[count r; -1 "|" sv ("stamp";part;string tbl;"|" sv string r`checked`backwards`null_pairs)]}[part] each key rules} each parts;
-1 "DONE";
exit 0
