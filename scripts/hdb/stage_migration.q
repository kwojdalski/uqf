/ Stage one HDB table partition using the current database.q declaration.
/ .
/ Called by uqs.stack.hdb_migrate. The caller checks STAGED before exchanging
/ directories; q exits with status zero even after some script errors.
/ Arguments: root schema date table stage old_names new_names cast_names.
/ Names are comma-separated or "-". A rename maps old_names[i] to new_names[i].
/ A type change must name its target column in cast_names and round-trip
/ exactly through the original type. Existing columns are never guessed away.
/ .
/ An optional ninth argument selects the mode:
/   migrate      the default: check, then stage the renamed and cast table
/   check        every check migrate makes, casts round-tripped, and stage
/                nothing; print CHECKED|rows - the dry run's plan (#2463)
/   reset-check  verify every stored column is empty; print PLAN|old|new; write nothing
/   reset        the same check, then stage the declaration's empty table (#2251)
/ Both ignore the rename/cast lists (the caller passes "-"). A reset never
/ guesses: one populated, unreadable or unaccounted-for file refuses it.
/ .
/ Every mode refuses a table whose offline compression is unfinished in this
/ date, as the q writers and alter.q do: the compression's recovery puts the
/ columns it backed up over the partition, so it would undo the migration.
/ Run from the repository root: that check is src/etl/core's own.

\l src/etl/core/backfill_state.q
\l src/etl/core/lock_wait.q
\l src/etl/core/io_hdb_whole.q
\l src/etl/core/io_hdb.q
\l src/etl/core/io_hdb_staging.q
\l src/etl/core/io_hdb_claims.q

args:.z.x;
if[8>count args; -2 "hdb_stage_migration: needs 8 arguments"; exit 2];
root:hsym `$args 0;
schema_file:hsym `$args 1;
part:"D"$args 2;
table_name:`$args 3;
stage_dir:args 4;
names:{[s] $[s~(),"-";`symbol$();`$"," vs s]};
old_names:names args 5;
new_names:names args 6;
cast_names:names args 7;
mode:$[9>count args;"migrate";args 8];
if[not mode in ("migrate";"check";"reset-check";"reset"); -2 "hdb_stage_migration: unknown mode ",mode; exit 2];

fail:{[msg] -2 "hdb_stage_migration: ",msg; exit 1};
if[()~key root; fail "no HDB at ",string root];
if[()~key schema_file; fail "no schema at ",string schema_file];
if[(count old_names)<>(count new_names); fail "rename lists have different lengths"];
if[(count distinct old_names)<>(count old_names); fail "a source column is renamed twice"];
if[(count distinct new_names)<>(count new_names); fail "two columns rename to the same target"];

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

before_load:tables[];
load_file 1_string schema_file;
if[not table_name in tables[] except before_load;
    fail "schema does not declare ",string table_name];
decl:value table_name;
want:flip decl;
target_cols:cols decl;
if[count new_names except target_cols;
    fail "rename target is not declared: ","," sv string new_names except target_cols];
if[count cast_names except target_cols;
    fail "cast target is not declared: ","," sv string cast_names except target_cols];

source_dir:.Q.par[root;part;table_name];
dfile:` sv source_dir,`.d;
if[()~key dfile; fail "no table at ",string source_dir];
if[count entry:.qetl.io.compress_unfinished[root;part;table_name];
    fail "an offline compression of ",string[table_name]," is unfinished in ",string[part],": put its originals back first (the compression's journal, ",entry,", names them; `uqs data compress --offline --apply` prints the commands)"];
source_cols:get dfile;

/ Reset: every stored column file must be readable and hold no rows. A file
/ in .d that is missing or unreadable, or a file .d does not account for, is
/ an inconsistent table and is refused rather than discarded.
spec:{[names;t] "," sv {string[x],":",string y}'[names;t]};
if[mode like "reset*";
    if[count (names args 5),(names args 6),(names args 7); fail "--reset-empty takes no rename or cast"];
    companions:raze {(x;`$string[x],"#";`$string[x],"##")} each source_cols;
    stray:(key source_dir) except `.d,companions;
    if[count stray; fail "table holds files .d does not list: ","," sv string stray];
    rows_in:{[dir;c] @[{count get x};` sv dir,c;{-1}]}[source_dir] each source_cols;
    if[any unreadable:rows_in<0; fail "unreadable column(s): ","," sv string source_cols where unreadable];
    if[any populated:rows_in>0; fail "populated column(s): ","," sv string source_cols where populated];
    old_types:{[dir;c] @[{type get x};` sv dir,c;{0Nh}]}[source_dir] each source_cols;
    new_types:{type x} each want target_cols;
    if[mode~"reset-check";
        -1 "PLAN|",spec[source_cols;old_types],"|",spec[target_cols;new_types];
        exit 0];
    rebuilt:flip target_cols!{[w;c] a:attr w c; $[null a;0#w c;a#0#w c]}[want] each target_cols;
    (hsym `$stage_dir,"/") set .Q.en[root;rebuilt];
    staged:select from get hsym `$stage_dir,"/";
    if[not target_cols~cols staged; fail "staged columns differ from the declaration"];
    if[0<>count staged; fail "staged table is not empty"];
    -1 "STAGED|0|",1_string source_dir;
    exit 0];
source_for:{[to;sources;c] $[c in to;sources to?c;c]}[new_names;old_names] each target_cols;
if[(count distinct source_for)<>count source_for;
    fail "two target columns read the same source column"];
if[count missing:source_for except source_cols;
    fail "source is missing ","," sv string missing];
if[count extra:source_cols except source_for;
    fail "source holds unmapped column(s) ","," sv string extra];

/ An enumerated column's indices have meaning only against root/sym: one past its end is refused, not staged as the blank symbol.
decoded:{[root;c;v]
    if[not type[v] within 20 76h; :v];
    domain:key v;
    f:` sv root,domain;
    domain set get f;
    .[.qetl.io.require_positions;(string[c]," on ",string part;f;get domain;v);{[e] fail e}];
    value v};

/ Enumerate a rebuilt table: each column that was enumerated against a domain other than sym goes back to that
/ domain (extended with the symbols it gained), the rest against sym as .Q.en does. A re-enumeration of everything
/ against sym would turn a venue column into a sym one.
/ @param root the HDB root
/ @param t the rebuilt table, symbols decoded
/ @param doms each column's source domain, ` for none
/ @return the table, enumerated
enumerated:{[root;t;doms]
    odd:(cols t) where (not doms in ``sym) and 11h=type each value flip t;
    plain:cols[t] except odd;
    d:$[count plain; flip .Q.en[root;plain#t]; ()!()];
    d,:odd!{[root;dom;v]
        f:` sv root,dom;
        have:get f;
        new:(distinct v) except have,`;
        if[count new; f set have,new; have:have,new];
        dom set have;
        dom!@[have?v;where null v;:;0N]}[root]'[doms (cols t)?odd;(flip t) odd];
    flip (cols t)#d}

/ A cast is explicit and lossless; a changed declaration alone never
/ authorises a conversion or a truncated value.
converted:{[want;casts;c;v]
    target_type:type want c;
    original_type:type v;
    / a general-list declaration stands for nested data: a typed vector is not that, and no cast reaches it (H8). Refused
    / for a column being renamed or cast; one left alone (an id column the fill still holds as symbols) is carried as it is
    if[target_type=0h; if[(original_type within 1 19h) and (c in casts) or c in new_names; fail string[c]," is declared as a general list, but the partition holds a ",string[original_type],"h vector: change the declaration"]; :v];
    if[target_type=original_type; :v];
    if[not c in casts; fail "type change on ",string[c]," needs --cast ",string c];
    if[target_type=11h;
        fail "cast of ",string[c]," to symbol is unsupported: it could change root/sym before the swap"];
    out:target_type$v;
    if[not v~original_type$out;
        fail "cast of ",string[c]," loses values; leave this partition untouched"];
    out};

/ Put the source column's own attribute back after conversion: the one the
/ partition holds on disk (market_data's p# on sym, from its sort rule), not
/ the declaration's - database.q declares the tickerplant's in-memory g#, so
/ a migration swapped the p# a mapped as-of join relies on for g#, or for
/ nothing on PeachQ (OPSSCR3-3). A sorted attribute the rows no longer
/ satisfy fails before staging.
/ @param c the target column
/ @param a the source column's attribute
/ @param v its values, converted
/ @return the values with the attribute applied
with_attr:{[c;a;v]
    if[null a; :v];
    @[{[a;v] a#v}[a];v;{[c;a;e] fail string[c],": its `",string[a],"# attribute does not hold on the migrated values (",e,"); leave this partition untouched"}[c;a]]};

raw:{[dir;c] get ` sv dir,c}[source_dir] each source_for;
source_attrs:attr each raw;
doms:{$[type[x] within 20 76h; key x; `]} each raw;
values:decoded[root]'[source_for;raw];
values:converted[want;cast_names]'[target_cols;values];
values:with_attr'[target_cols;source_attrs;values];
rows:count first values;
rebuilt:flip target_cols!values;
if[rows<>count rebuilt; fail "rebuilt table changed its row count"];
if[mode~"check"; -1 "CHECKED|",string rows; exit 0];

/ Stage outside the mapped HDB and enumerate symbols against its own sym
/ file. The caller keeps the original table until an atomic directory swap.
(hsym `$stage_dir,"/") set enumerated[root;rebuilt;doms];
/ PeachQ writes the enumerated column without its attribute: each one the
/ source held is set on the staged file itself, as KDB-X already wrote it.
{[dir;c;a] if[(not null a) and not a~attr get ` sv dir,c; @[dir;c;a#]]}[hsym `$stage_dir]'[target_cols;source_attrs];
/ Compress a staged column as its source column was: a plain set wrote every
/ staged column uncompressed, roughly ten times the disk until housekeeping
/ recompressed it (OPSSCR3-9; alter -cast keeps compression the same way).
/ Its files are unlinked before the write: the values read from them stay
/ mapped, and a file is never truncated under its own mapping.
/ @param sdir the source table directory
/ @param tdir the staged table directory
/ @param s the source column
/ @param c the staged column
/ @return nothing; the staged column is rewritten when the source is compressed
recompress:{[sdir;tdir;s;c]
    z:-21!` sv sdir,s;
    if[not count z; :()];
    f:` sv tdir,c;
    v:get f;
    {[p] if[not ()~key p; hdel p]} each {[tdir;n] ` sv tdir,n}[tdir] each (c;`$string[c],"#";`$string[c],"##");
    (f;z`logicalBlockSize;z`algorithm;z`zipLevel) set v;}
recompress[source_dir;hsym `$stage_dir]'[source_for;target_cols];
if[count lost:target_cols where not source_attrs~'{[dir;c] attr get ` sv dir,c}[hsym `$stage_dir] each target_cols;
    fail "the staged ",(","sv string lost)," lost the source's attribute"];
staged:select from get hsym `$stage_dir,"/";
if[not target_cols~cols staged; fail "staged columns differ from the declaration"];
if[rows<>count staged; fail "staged row count differs from the source"];
check:decoded[root]'[target_cols;value flip staged];
same:{x~y}'[values;check];
if[not all same;
    fail "staged values differ on ","," sv string target_cols where not same];
-1 "STAGED|",string[rows],"|",1_string source_dir;
exit 0
