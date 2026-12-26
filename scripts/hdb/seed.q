/ seed.q - copy one runtime's HDB partitions into another's
/ (#766): `uqs data seed`.
/ .
/ Run as:  q scripts/hdb/seed.q <source hdb root> <target hdb root>
/            <target database.q> <tables, comma-separated, or "-" for all>
/            <first date or "-"> <last date or "-"> <overwrite: 0 or 1> [-holder <pid>] [-check]
/ .
/ -check: pass one alone - every partition read and checked, the target neither
/ held nor written - so a plan refuses what the copy would (`uqs data seed`'s dry run).
/ .
/ WHY. Each runtime keeps its own HDB, and a fresh one starts from the
/ starter pack's two sample partitions. Comparing torq against uqf on the
/ same history means giving torq that history: the partitions of the tables
/ both runtimes declare, copied across.
/ .
/ WHY NOT cp -r. A symbol column in a splayed table holds indices into its
/ HDB's `sym` file, not symbols. Two HDBs enumerate in different orders, so a
/ copied column decodes, in the target, to whatever its target sym file
/ holds at those indices - every value plausible, every value wrong. So each
/ column is read, decoded against the SOURCE's domain, and re-enumerated
/ against the TARGET's sym file.
/ .
/ Column by column (`.d`, then each file), each source enumeration decoded
/ against its own domain file, then enumerated against the target's.
/ .
/ TWO PASSES. Every partition to copy is read and checked first; only when
/ all of them pass is anything written. A schema mismatch is refused naming
/ the table and the column, with the target exactly as it was. The source is
/ only ever read. The second pass stages every table in the target's staging
/ area beside its root and only then swaps each in whole (io_hdb_staging.q,
/ as a backfill writes): a write that stops part way never reaches a live
/ partition.
/ .
/ What is refused: a table the target's schema does not declare, and a
/ column whose type differs from the declaration or that the declaration
/ does not have. A column the source lacks is not refused: the filler, run
/ straight after, adds it as nulls. A partition the target already holds a
/ table for is skipped, unless overwrite is 1 - an empty one, as the filler
/ writes, is not held, and is replaced. A declared general-list column
/ (`fill_id:()`, a string id since #3010) takes a string column, or any other
/ nested one: the declaration's " " matches any upper-case type, as sample.q's
/ same_ty has it.
/ .
/ A segmented HDB (par.txt) on either side is refused, as sample.q refuses it:
/ its partitions live in the segments, not under the root, so a seed that read
/ the root found none and copied nothing while reporting success.
/ .
/ THE SOURCE'S READ CLAIM. Each source partition's table is read holding a read claim on it (io_hdb_claims.q), once for the
/ check and once as it is staged, as the local transport reads one: a backfill writing the source meanwhile is waited for, and
/ the copy is never torn.
/ .
/ THE WRITE HOLD. The target is held exclusively for the whole run, as fill.q,
/ alter.q and migrate hold theirs: the root lock, then the end of every live
/ claim, then the sym mutex, waiting for nothing - a held root means something
/ is still writing, and the operator is told who. Given up on every exit. A
/ parent that already holds the root (`-holder <its pid>`) is adopted instead
/ (.qetl.io.adopt_hold), and gets it back: `uqs data seed` holds it across the
/ seed and the fill that follows, so no writer lands between the two (#3239).

args:.z.x;
if[7>count args; -2 "hdb_seed: needs 7 arguments - see the header"; exit 2];
src_root:hsym `$args 0;
dst_root:hsym `$args 1;
schema_file:hsym `$args 2;
/ Each argument is a string, so "-" is compared as one: (),"-", not the char.
none:{[a] a~(),"-"};
asked:$[none args 3; `symbol$(); `$"," vs args 3];
first_date:$[none args 4; 0Nd; "D"$args 4];
last_date:$[none args 5; 0Nd; "D"$args 5];
overwrite:(args 6)~(),"1";

fail:{[msg] -2 "hdb_seed: ",msg; exit 1};

/ A directory without symlinks, `.` or a trailing `/`: `hdb1` and `hdb1/` are one HDB (#3542 SC-12).
/ "(" first, so q's system does not read a leading `cd` as its own \cd. A directory that is not there is itself.
canon:{[d] t:1_string d; $[()~key d; t; first system "(cd '",ssr[t;"'";"'\\''"],"' && pwd -P)"]};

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


if[()~key src_root; fail "no source HDB at ",string src_root];
if[()~key dst_root; fail "no target HDB at ",string dst_root];
if[()~key schema_file; fail "no target schema at ",string schema_file];
if[(canon src_root)~canon dst_root; fail "the source and the target are the same HDB"];
if[not ()~key ` sv src_root,`par.txt; fail "the source is a segmented HDB (par.txt): not seeded yet - nothing was written"];
if[not ()~key ` sv dst_root,`par.txt; fail "the target is a segmented HDB (par.txt): not seeded yet - nothing was written"];

/ The target's exclusive hold, from the lock modules beside this script, so it
/ is found from any working directory.
script_dir:{[f] $[0=count i:where "/"=f; ""; (1+last i)#f]} string .z.f;
/ io_hdb_staging.q too: each table is staged beside the target and swapped in.
lock_modules:hsym `$script_dir,/:"../../src/etl/core/",/:("backfill_state.q";"process_name.q";"lock_wait.q";"io_hdb_whole.q";"io_hdb.q";"io_hdb_staging.q";"io_hdb_claims.q");
if[count gone:lock_modules where ()~/:key each lock_modules; fail "no ",(1_string first gone)," - the write lock and the staging need it"];
{load_file 1_string x} each lock_modules;
holder:.Q.opt[.z.x]`holder;
check_only:`check in key .Q.opt .z.x;
taken:$[check_only; 1b;count holder;
    @[{[r;h] .qetl.io.adopt_hold[r;h]; 1b}[;"J"$first holder];dst_root;{[e] e}];
    @[{[r] .qetl.io.exclusive_take[r;0D;.z.i]; 1b};dst_root;{[e] e}]];
/ One line: uqs reports the last line of a refusal.
if[not 1b~taken; fail "the target's HDB write lock is held - ",taken,
    "; stop the writers, or run it again once they have ended - nothing was written"];
if[(0=count holder) and not check_only; .z.exit:{[code] @[.qetl.io.exclusive_give[;.z.i];dst_root;{[e] -2 "hdb_seed: ",e}];}];

/ The target's declared tables, loaded at root as the filler does.
before_load:tables[];
load_file 1_string schema_file;
declared:tables[] except before_load;

wanted:$[count asked; asked; declared];
if[count undeclared:wanted except declared;
    fail "the target does not declare ",(", " sv string undeclared),
        " - only a table both runtimes declare can be seeded"];

/ What a killed write left in the target's staging area goes back BEFORE the plan is made (#2866): the only copy of a
/ partition is there when a writer died between its swap's two renames, so the target would read as holding nothing
/ and the seed would replace what it holds without overwrite.
if[not check_only; {[t] .qetl.io.restore_retired[dst_root;t]} each wanted];

/ The partition dates under a root, oldest first, within the asked range.
parts:{[root]
    entries:key root;
    d:asc "D"$string entries where entries like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]";
    / An absent bound is an infinite one, atom with atom: `vector^atom` is
    / 'nyi on KDB-X, so the d^bound this used to be refused every seed there.
    lo:-0Wd^first_date;
    hi:0Wd^last_date;
    d where (d>=lo) and d<=hi}

/ A source column's values, with an enumerated one decoded against the
/ SOURCE's domain file - loaded fresh each time, because .Q.en below
/ replaces the same global with the target's.
decoded:{[root;what;col]
    if[(type col) within 20 76; :decode_one[root;what;col]];
    if[not (type col) in 0 77h; :col];
    decode_one[root;what] each col}

/ One enumerated vector or atom decoded against the source's domain file; anything else as it is.
/ A nested column (type 77, or 0 holding enumerated lists) is decoded element by element: each holds
/ indices into the source's sym file as a flat one does, and copied as they stand they read, in the
/ target, as other symbols (#3539). A position past the end of the source's domain file is refused: it is the blank symbol.
decode_one:{[root;what;col]
    if[not (abs type col) within 20 76; :col];
    domain:key col;
    f:` sv root,domain;
    domain set get f;
    .qetl.io.require_positions[what;f;get domain;(),col];
    value col}

/ One source partition's table, decoded, as (columns;values;attributes). Called holding the source's read claim.
read_table:{[root;part;table_name]
    dir:.Q.par[root;part;table_name];
    c:get ` sv dir,`.d;
    raw:{[dir;c] get ` sv dir,c}[dir] each c;
    (c;decoded[root]'[{[t;d;c] t,".",c," on ",d}[string table_name;string part] each string c;raw];attr each raw)}

/ f . args holding a READ claim on the source's `table/date`, as the local transport reads a partition (io_hdb_claims.q): a
/ backfill appending to the source column by column would otherwise be copied torn. The claim is for the read of the files
/ alone - the target is written under the seed's own hold, a root of its own. A claim not had within the wait stops the seed
/ before it has written anything it could not take back (a refusal is the process's last line, as fail).
/ @param part the partition's date
/ @param table_name the table
/ @param f the function
/ @param args its arguments, a list
/ @return what f returns
src_read:{[part;table_name;f;args]
    / f's own error is carried out of the claim and raised past this trap, which names only a claim not had: a corrupt
    / source or a failed stage keeps its own message and its caller's handler
    / -check waits for nothing: a plan is refused at once, naming the holder, never hung on a writer
    r:.[.qetl.io.read_claimed_within;(src_root;enlist `$string[table_name],"/",string part;$[check_only;0D;.qetl.io.lock_wait[]];
            {[f;args] @[{[fa] (1b;(fa 0) . fa 1)};(f;args);{[e] (0b;e)}]};(f;args));
        {[table_name;part;e] fail "reading ",string[table_name]," on ",string[part]," of the source: ",e," - the target is as it was"}[table_name;part]];
    if[not first r; 'last r];
    last r}

/ Does a source column of type character `b` store a declared type `a`? A
/ declared general list (" ") takes any nested column - a string id among
/ them - and a nested source column a declared general list: sample.q's rule.
same_ty:{[a;b] (a=b) or ((a=" ") and b within "AZ") or (b=" ") and a within "AZ"}

/ Why `got`'s columns cannot be written as `table_name`, or "" if they can.
mismatch:{[table_name;got]
    want:exec c!t from meta value table_name;
    have:(got 0)!{.Q.ty x} each got 1;
    if[count extra:(key have) except key want;
        :"column(s) ",(", " sv string extra)," that the target does not declare"];
    bad:c where not same_ty'[want c;have c:key have];
    if[not count bad; :""];
    b:first bad;
    / a symbol id column the target declares a string is a source from before
    / #3010, which check --apply migrates (OPSSCR3-12)
    fix:$[(have[b]="s") and want[b]=" ";
        " - run `uqs data check --apply` on the source runtime to store it as strings";
        ""];
    "column ",string[b]," is ",ty_name[have b]," in the source but ",ty_name[want b],
        " in the target's declaration",fix}

/ A column's .Q.ty character, said so a reader can act on it: " " is a
/ general list, which a declared string column is (OPSSCR3-12).
/ @param t the type character
/ @return the character, or "a general list (string)" for " "
ty_name:{[t] $[t=" "; "a general list (string)"; enlist t]}

/ The rows the target holds of a table on a day: 0 when it holds none, and
/ when it holds the empty table the filler writes into every new partition.
/ @param part the partition's date
/ @param table_name the table
/ @return the row count, from its first column
held_rows:{[part;table_name]
    dir:.Q.par[dst_root;part;table_name];
    if[()~key d:` sv dir,`.d; :0];
    c:get d;
    $[count c; count get ` sv dir,first c; 0]}

/ Pass one: what to copy, every one read and checked. An empty table in the
/ target is not one it holds: `uqs data seed` runs the filler straight after,
/ which writes an empty table of every declared table into each new partition,
/ so a later seed of another table skipped it there and copied nothing
/ (OPSSCR3-5).
plan:([] part:`date$(); table_name:`symbol$());
skipped:0;
{[part]
    {[part;table_name]
        if[()~key tdir:.Q.par[src_root;part;table_name]; :()];
        / a directory with no .d is no table - a writer stopped mid-partition
        / left it - refused by name, not read into a q trace (OPSSCR3-13)
        if[()~key ` sv tdir,`.d;
            fail string[table_name]," on ",string[part],": ",(1_string tdir),
                " holds no .d, so it is not a table - remove it from the source,",
                " or seed a range without that day; nothing was written"];
        if[(not overwrite) and 0<held_rows[part;table_name];
            `skipped set skipped+1; :()];
        why:mismatch[table_name;src_read[part;table_name;read_table;(src_root;part;table_name)]];
        if[count why; fail string[table_name]," on ",string[part],": ",why,
            " - nothing was written"];
        `plan insert (part;table_name);
        }[part] each wanted;
    } each parts src_root;
/ A target whose sym file lost entries its partitions use would give their positions to the source's symbols (io_hdb_claims.q).
whole:@[{[r] .qetl.io.require_domain r; 1b};dst_root;{[e] e}];
if[not 1b~whole; fail "the target - ",whole," - nothing was written"];
if[check_only; exit 0];

/ A symbol vector enumerated against the TARGET's sym file, extending the
/ file with any symbol it lacks.
/ .
/ Through the file's own enumeration (`:root/sym?v): q appends there under
/ the file's lock, as .Q.en does, so a seed into a RUNNING target cannot lose
/ the symbols its end of day or a backfill appends meanwhile. Reading the
/ file, appending in memory and writing it all back overwrote any appended
/ between the get and the set, leaving their partitions pointing past the end
/ of sym (#799).
enumerate:{[root;v]
    if[(0h=type v) and all 11h=type each v; :enumerate[root] each v];
    $[11h=type v; (` sv root,`sym)?v; v]}

/ A staged column compressed as its source column was: a plain stage wrote every column uncompressed, so the target needed the
/ full size until housekeeping compressed it (stage_migration.q's recompress, OPSSCR3-9). The staged files are unlinked before
/ the rewrite, as a file is never truncated under its own mapping; a column the source held plain is left.
/ @param sdir the source table directory
/ @param tdir the staged table directory
/ @param c the column
recompress:{[sdir;tdir;c]
    z:@[-21!;` sv sdir,c;{[e] ()!()}];
    if[not count z; :()];
    f:` sv tdir,c;
    v:get f;
    {[p] if[not ()~key p; hdel p]} each ` sv/:tdir,/:(c;`$string[c],"#";`$string[c],"##");
    (f;z`logicalBlockSize;z`algorithm;z`zipLevel) set v;}

/ The source's attribute put back (`p# on sym, as the wdb sorts it).
with_attr:{[a;v] $[null a; v; a#v]}


/ The columns of a source table in the order the target declares them: a seed
/ that kept the source's order left partitions `uqs data alter` refuses as
/ disagreeing with the ones the target wrote (OPSSCR-4). Every source column is
/ declared (pass one refused any other), so only the order changes.
/ @param table_name the declared table
/ @param got (columns;values;attributes), as read_table gives them
/ @return the same, reordered
declared_order:{[table_name;got] i:(got 0)?(cols value table_name) inter got 0; got[;i]}

/ Every check passed. The filler `uqs data seed` runs straight after (fill.q) needs dbmaint, so kx.os: refused before a copy
/ it could not complete, which would leave a partition holding the seeded tables only.
if[not @[{use`kx.os; 1b};::;{0b}];
    fail "the filler that completes a seed needs the kx.os module (dbmaint): install KDB-X 5 or later with kx.os, or run under PeachQ - nothing was written"];

/ Pass two: stage each table, re-enumerated against the target, attributes
/ kept, in the target's staging area beside its root (io_hdb_staging.q), and
/ only once every one is staged swap each in whole. Written straight into the
/ live partition, a write that failed part way - a full disk, a file it could
/ not replace, a kill - left new columns beside old ones of another length,
/ which a query read as rows nobody wrote (OPSSCR3-4). A failure while staging
/ leaves the target as it was. Whatever a killed run left in the staging area
/ for a table is put right first, as every writer does (sweep_staging).
{[t] .qetl.io.sweep_staging[dst_root;t]} each distinct plan`table_name;
/ @[f;::;h], not .[f;();h]: a niladic function applied to () is not called.
@[{[ignored]
    {[part;table_name]
        src_read[part;table_name;{[part;table_name]
            got:declared_order[table_name;read_table[src_root;part;table_name]];
            .qetl.io.stage[dst_root;part;table_name;flip got[0]!with_attr'[got 2;enumerate[dst_root] each got 1]];
            recompress[.Q.par[src_root;part;table_name];hsym `$.qetl.io.staged[dst_root;`new;part;table_name]] each got 0};(part;table_name)];
        }'[plan`part;plan`table_name]};::;
    {[e]
        {[t] @[.qetl.io.sweep_staging[dst_root];t;{[e] (::)}]} each distinct plan`table_name;
        fail "staging a table stopped (",e,") - the target is as it was"}];
{[part;table_name]
    .[.qetl.io.swap;(dst_root;part;table_name;"any"); / overwriting was asked for
        {[part;table_name;e]
            / a retired copy whose live table is missing goes back (sweep_staging)
            @[.qetl.io.sweep_staging[dst_root];table_name;{[e] (::)}];
            fail "swapping in ",string[table_name]," on ",string[part]," stopped (",e,")"}[part;table_name]];
    -1 "  ",string[part]," ",string[table_name],": ",string[held_rows[part;table_name]]," row(s)";
    }'[plan`part;plan`table_name];

.qetl.io.record_domain dst_root;
-1 "seeded ",string[count plan]," table partition(s) from ",string[src_root]," into ",string[dst_root],
    $[skipped; "; skipped ",string[skipped]," the target already holds (overwrite to replace)"; ""];
exit 0
