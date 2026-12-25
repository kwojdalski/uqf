/ alter.q - check, fill or change ONE table across a partitioned HDB,
/ touching only the partitions that hold it (a fill: only those that lack it),
/ with a plan first, a journal before the first write, an undo, and a final
/ check (#1755).
/ .
/ Run as (KDB-X with kx.os, or PeachQ):
/   q scripts/hdb/alter.q -hdb DIR -table T [OPERATION] [-apply] [-json]
/   q scripts/hdb/alter.q -hdb DIR -undo JOURNAL [-apply] [-json]
/ .
/ OPERATION is at most one of:
/   (none)                 the consistency check alone
/   -fill                  write an empty T into every partition that lacks it
/                          (schema: T from -schema FILE when that file defines it,
/                          else the partition -template DATE, else the latest one)
/   -reorder c1,c2,...     every existing column, in a new order (.d only)
/   -rename old:new        a column file renamed, and .d (old=new is read too)
/   -attr col:p|s|g|u|none the column's attribute (its header)
/   -map col:FROM=TO,... a symbol column's values replaced by longs through the
/                          given one-to-one map, e.g. side:buy=1,sell=-1 (#3088).
/                          A null symbol is named by an empty FROM: side:buy=1,=0
/                          Written like a -cast; a value the map does
/                          not name refuses the run, before any write. Its undo
/                          writes the symbols back, against the domain the column was enumerated against
/   -addcol col:T          a column of simple type T (a letter: j, f, s, p, ...) appended to
/                          every partition holding the table, all null of that type. Its
/                          undo deletes it (dbmaint's addCol and delCol). The earlier days of
/                          `uqs table apply --experimental --attachment` (a column added to a
/                          live table must exist in every partition, or the first end of day
/                          makes the older dates unreadable). A nested type (a string) is refused
/   -cast col:TYPE         the column's data cast, written by dbmaint to its
/                          staging area and moved over the column.
/                          A compressed column is written compressed as it was,
/                          and its attribute is kept: the plan refuses a cast
/                          whose values no longer satisfy it (u# on values the
/                          cast makes equal), before any write
/ .
/ Without -apply nothing is written, not even the journal: the run prints the
/ plan and exits 0 when it is valid, 1 when it is refused. With -apply the
/ same plan is carried out. The script never asks: a person runs `uqs data
/ alter` / `check`, which show the plan and ask before -apply.
/ .
/ DBMAINT DOES THE WRITING. The module (lib/kx-dbmaint, vendored, never edited) is
/ loaded with `use` and writes each change in its crash-safe order: reorderCols
/ and renameCol for -reorder and -rename, setAttr and rmAttr for -attr, fnCol
/ for -cast and -map, and `plan` for the preflight. It needs kx.os, which a
/ KDB-X without it lacks: the script then refuses, saying what to install.
/ What stays here is what dbmaint has no notion of: the consistency check, the
/ journal and its undo, the HDB write lock, the -map value mapping, and the
/ partition-by-partition walk - a table a backfill wrote into a few dates is
/ changed in just those, one partition at a time, so a run that stops part way
/ resumes. dbmaint's reorderCols and renameCol take every partition of a
/ root and fail on one that lacks the table, so each is handed a root holding
/ one symlink, to the partition it is changing.
/ .
/ CONSISTENCY FIRST. Every partition holding the table must agree on its
/ columns, their order and their types (attributes aside), or the run is
/ refused before any write, naming each shape and the partitions holding it.
/ A partition with a table directory but no .d is reported and never written;
/ a -fill, which could not leave it holding the table, is refused while one
/ exists.
/ .
/ JOURNAL. Before the first write, <hdb>.uqf-alter/<stamp>-<table>.json
/ (beside the HDB: `\l` would try to load a directory inside it)
/ records the operation and each touched partition's .d and attributes. A run
/ that stops part way (killed, a full disk) leaves it "started": the next run
/ of the SAME operation resumes it, skipping partitions already changed and
/ journalling any partition it changes that the first run did not; any
/ other operation on the table is refused until `-undo JOURNAL` reverses it.
/ -undo reverses a completed or an interrupted run, and is previewed unless
/ -apply; it is refused on any HDB but the one its journal names. A completed
/ -cast is reversed by casting back to the journalled type: exact when the
/ cast was lossless, which the plan reports per run. A -fill is reversed by
/ removing the tables it wrote, each only while it is still empty and of the
/ shape the fill gave it.
/ .
/ FINAL CHECK. After the last write every partition holding the table is read
/ again; the run exits 1 naming each that does not have the target shape.
/ .
/ WRITE LOCK. With -apply the run holds the HDB root's write lock - the one
/ every uqf writer of the root takes (.qetl.io.hdb_lock: a backfill, `uqs data
/ migrate`, compression) - from before it reads a journal until it exits, on
/ whichever host it runs (#2740). A second run while this one is alive is
/ refused, naming it; one killed part way leaves a lock the next run breaks
/ as stale, and only then is its "started" journal resumed. TorQ's own end of
/ day takes no such lock: `uqs` checks for that before it runs this.
/ .
/ NOT HERE: deleting columns or tables (bar a -fill's undo), re-enumerating symbols (a -cast to or
/ from symbol is refused), the end-of-day and backfill checks, and reloading
/ readers - the uqs front end does the last two. A -rename killed between
/ dbmaint's own steps leaves the new name beside the old in one partition,
/ a hard link of the old: a resume or an undo of that journal removes it (stray_files);
/ a new run, or a file under the new name that is not the old one's, stops on dbmaint's
/ EEXIST naming it - delete the file there and run again.
/ .
/ -journal PATH names the journal a new run writes (default: a timestamped
/ file in <hdb>.uqf-alter/); `uqs` passes the one its dry run showed.
/ .
/ -test_interrupt_after N stops the process (exit 3) after N partitions have
/ been written: the test suite's stand-in for a kill part way through.

opts:.Q.opt .z.x;
as_json:`json in key opts;
applying:`apply in key opts;

/ The text of option k, "" when absent.
/ @param k the option name
/ @return its value, as a string
opt_text:{[k] $[k in key opts; " " sv opts k; ""]}

/ The report, built up as the run goes and printed once (JSON with -json). The
/ null key's (::) keeps the values a general list, so any type can be added.
report:(enlist `)!enlist (::);

/ Record one field of the report.
/ @param k the field
/ @param v its value
note:{[k;v] @[`report;k;:;v];}

/ A line for a person; nothing with -json, whose stdout is the JSON alone.
say:{[s] if[not as_json; -1 s];}

/ Print the report: the JSON document with -json, nothing more otherwise
/ (each line was said as it was decided).
emit:{[] if[as_json; -1 .j.j 1_report];}

/ Refuse: say why on stderr (and in the JSON), and exit 1. A q script that
/ signals does not end the process, so a refusal must exit itself.
/ @param msg why
refuse:{[msg]
    note[`status;"refused"];
    note[`refused;msg];
    emit[];
    if[not as_json; -2 "hdb_alter: refused: ",msg];
    exit 1}

/ Stop the run with exit 1 once something was written: the JSON says how far.
/ @param msg what failed
fail:{[msg]
    note[`status;"failed"];
    note[`failed;msg];
    emit[];
    if[not as_json; -2 "hdb_alter: FAILED: ",msg];
    exit 1}

/ A text as one shell word, single-quoted: a quote inside it is closed, escaped
/ and reopened, so a path holding one (or $, a backtick, a space) reaches the
/ command whole (OPSSCR-10). The rule .qetl.job.bounded.state.shell_word has,
/ restated because this script loads src/ only to -apply.
/ @param s the text
/ @return it quoted for sh
shell_word:{[s] "'",ssr[s;"'";"'\\''"],"'"}

/ Load a q file. `\l` refuses a path holding a space ('nyi on KDB-X), even a
/ relative one, so q changes into the file's directory, loads it by name and
/ changes back (OPSSCR-3); only a file whose own name holds a space is refused.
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

/ ----------------------------------------------------------------- arguments

if[not `hdb in key opts; refuse "-hdb DIR is required"];
hdb_text:opt_text`hdb;
if[()~key hsym `$hdb_text; refuse "no HDB at ",hdb_text];
/ As given, for the write lock: the writers compute its path from the root
/ they were given, not a resolved one.
given_hdb:hsym `$hdb_text;
/ Absolute and without symlinks: the journal sits beside it, and names it.
/ "(" first, so q's system does not read a leading `cd` as its own \cd.
hdb_text:first system "(cd ",shell_word[hdb_text]," && pwd -P)";
hdb:hsym `$hdb_text;
note[`hdb;hdb_text];

operations:`fill`reorder`rename`attr`cast`map`addcol`undo;
chosen:operations inter key opts;
if[1<count chosen; refuse "one operation per run, not ",", " sv "-",/:string chosen];
op:$[count chosen; first chosen; `check];
arg:$[op in `check`fill; ""; opt_text op];
if[(op in `reorder`rename`attr`cast`map`addcol`undo) and 0=count arg; refuse "a ",string[op]," needs a value"];

/ The dbmaint module, loaded by name from lib/kx-dbmaint beside this script's
/ own path (a checkout, a release, and the temporary directory `uqs data alter
/ --attach` copies both into on a stack's host): `use` on a path is not
/ portable, so the directory is put on the module search path. It needs kx.os;
/ refused here, whole, when the engine has none. Its log goes to stderr.
script_dir:{[f] $[0=count i:where "/"=f; ""; (1+last i)#f]} string .z.f;
dbmaint_dir:script_dir,"../../lib/kx-dbmaint";
if[()~key hsym `$dbmaint_dir,"/dbmaint.q"; refuse "no dbmaint.q at ",dbmaint_dir];
if[not @[{use`kx.os; 1b};::;{0b}];
    refuse "dbmaint needs the kx.os module: install KDB-X 5 or later with kx.os, or run under PeachQ"];
.Q.m.SP,:enlist dbmaint_dir;
dbmaint:use`dbmaint;
dbmaint.setLogger `info`warn`error!({[x]};{[x] -2 x;};{[x] -2 x;});

/ ------------------------------------------------------------- write lock

/ The lock protocol and the lock's path, which need nothing else in the tree
/ (as hdb/lock.q loads them): from a checkout, a release, or the temporary
/ directory `uqs data alter --attachment` copies them into.
lock_files:hsym `$script_dir,/:("../../src/etl/core/backfill_state.q";"../../src/etl/core/io_hdb.q";"../../src/etl/core/io_hdb_staging.q";"../../src/etl/core/io_hdb_claims.q");
lock_path:"";
if[applying;
    if[count missing:lock_files where ()~/:key each lock_files; refuse "no ",1_string first missing];
    {[f] load_file 1_string f} each lock_files;
    lock_path:.qetl.io.hdb_lock given_hdb;
    / No wait: a live holder is a writer still running, and the operator is
    / told who; a dead holder's lock is broken and taken.
    / exclusively (#3076): the root lock, and no live claim of a writer or a compression
    taken:@[{[r] .qetl.io.exclusive_take[r;0D;.z.i]; 1b};given_hdb;{[e] e}];
    if[not 1b~taken; refuse "the HDB write lock is held - ",taken];
    / Given up on every exit: a refusal, a failure, a completed run.
    .z.exit:{[code] @[.qetl.io.exclusive_give[;.z.i];given_hdb;{[e] -2 "hdb_alter: ",e}];};
    / What a killed write left in the HDB's staging area goes back first (#2866): the only copy of a partition is there when a
    / writer died between its swap's two renames, and every read below would take the table for missing.
    restored:.qetl.io.restore_every_retired given_hdb;
    if[restored; -2 "hdb_alter: restored ",string[restored]," table(s) a killed write left in ",.qetl.io.staging given_hdb]];

/ The HDB's symbol domain, so enumerated columns can be read and a template
/ taken from a partition carries its enumeration.
sym_file:` sv hdb,`sym;
if[not ()~key sym_file; sym:get sym_file];

/ ---------------------------------------------------------------- partitions

/ A partition directory's name: a date, the only scheme this stack writes.
date_shaped:{[name] name like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]"}

/ The partition a table directory sits in, by name.
partition_of:{[dir] first -2#"/" vs string dir}

/ The same, as a symbol: what partitions are compared by.
part_sym:{[dir] `$partition_of dir}

/ Whether a path exists.
present:{[p] not ()~key p}

/ Whether a table directory holds a table: a .d.
has_d:{[dir] present ` sv dir,`.d}

/ A file in a table directory.
in_dir:{[dir;name] ` sv dir,name}

/ Every date partition's directory for a table, oldest first, following par.txt
/ (a segment named relatively is read against the HDB root, as q reads it). The
/ directory need not exist.
/ @param t the table
/ @return the table directories
table_dirs:{[t]
    pt:` sv hdb,`par.txt;
    segs:$[()~key pt; enlist hdb;
        {[s] hsym `$$["/"=first s; s; (1_string hdb),"/",s]} each l where 0<count each l:trim read0 pt];
    ds:raze {[t;seg] ` sv/:seg,/:(k where date_shaped each string k:key seg),\:t}[t] each segs;
    ds iasc partition_of each ds}

/ A column's type as one character: q's type letter, "s" for a symbol or an
/ enumeration, "*" for a general or nested column, "?" for a missing file,
/ "!" for a file q cannot read (a nested column without its c#).
type_char:{[t] $[t within 1 19h; .Q.t t; t within 20 76h; "s"; "*"]}

/ A column's type on disk. An unreadable one is reported as "!", never thrown:
/ a rename killed between c and c# left one, and every check, a resume and an
/ undo died on it with q's bare error (OPSSCR3-6).
col_type:{[dir;c] f:in_dir[dir;c]; $[present f; @[{[f] type_char type get f};f;"!"]; "?"]}

/ A column's attribute on disk, ` for none or a file q cannot read.
col_attr:{[dir;c] f:in_dir[dir;c]; $[present f; @[{[f] attr get f};f;`]; `]}

/ What a partition holds: its .d, and each column's type.
shape_of:{[dir] c:get in_dir[dir;`.d]; `cols`types!(c;col_type[dir] each c)}

/ A shape as text: "time:p, sym:s, px:f".
describe_shape:{[s] ", " sv (string s`cols),'":",'s`types}

/ A shape for JSON.
shape_json:{[s] `cols`types!(string s`cols;s`types)}

/ A shape from JSON.
shape_from:{[j] `cols`types!(`$j`cols;j`types)}

/ ------------------------------------------------------------------ journal

/ BESIDE the HDB, never in it: `\l` loads every entry of a database's root
/ that is not a partition as a variable, so a directory of JSON journals in
/ the root would stop every HDB process loading it ('parse). The same
/ convention as an attached backfill's <hdb>.staging and <hdb>.write.lock.
journal_dir:hsym `$hdb_text,".uqf-alter";

/ A path for a shell command, as one shell word.
shell_path:{[p] shell_word 1_string p}

/ Rename a file (or directory) in place, as `mv` does.
move:{[a;b] system "mv ",shell_path[a]," ",shell_path b;}

/ Write a JSON document whole: to a temporary file, then renamed over.
write_json:{[path;obj]
    tmp:hsym `$(1_string path),".tmp";
    tmp 0: enlist .j.j obj;
    move[tmp;path];}

/ Read a JSON document.
read_json:{[path] .j.k raze read0 path}

/ Every journal of this HDB, as (path; contents).
journals:{[]
    if[()~key journal_dir; :()];
    fs:(key journal_dir) where (key journal_dir) like "*.json";
    {(x;read_json x)} each ` sv/:journal_dir,/:fs}

/ ------------------------------------------------------------- the operation

/ Type names a -cast accepts, beside the type letters themselves. Symbol is
/ not among them: casting to or from it changes the enumeration.
cast_types:`boolean`guid`byte`short`int`long`real`float`char`timestamp`month`date`datetime`timespan`minute`second`time!"bgxhijefcpmdznuvt";

/ A "name=value" or "name:value" pair. Refusals name the operation, not a
/ flag: `uqs data alter` spells its flags --cast, --attr, --rename.
/ @param s the argument
/ @param what the operation, for a refusal
/ @return (name; value text)
pair:{[s;what]
    i:first where s in "=:";
    if[null i; refuse "a ",what," takes COLUMN:VALUE, not ",s];
    (`$i#s;(1+i)_s)}

/ A pair argument as one spelling: its first "=" or ":" is ":". A journal from
/ before #3239 records a rename as old=new; its resume is the same operation as
/ the old:new `uqs data alter` now passes.
/ @param s the argument
/ @return s, its pair separator spelled ":"
spelled:{[s] i:first where s in "=:"; $[null i; s; @[s;i;:;":"]]}

journal:();
journal_path:`;
undoing:op~`undo;

if[undoing;
    journal_path:hsym `$arg;
    if[()~key journal_path; refuse "no journal at ",arg];
    journal:read_json journal_path;
    / the journal names the HDB its run changed: on any other - a copy, a
    / restore - it would rewrite the wrong partitions and mark the real run undone
    if[not hdb_text~journal`hdb;
        refuse "the journal ",arg," is of the HDB ",journal[`hdb],", not ",hdb_text,": an undo is applied only to the HDB its run changed"];
    op:`$journal`operation;
    arg:journal`argument];

tbl:$[undoing; `$journal`table; `$opt_text`table];
if[null tbl; refuse "a table is required"];
/ a path in it (../D/t) would be joined into every partition by .Q.par: all of them the one directory
if[not {(first[x] in .Q.a,.Q.A,"_") and all x in .Q.an} string tbl; refuse string[tbl]," is not a q table name"];
note[`table;string tbl];
note[`operation;string op];
note[`argument;arg];
note[`mode;$[undoing; "undo"; "operation"]];
note[`applied;applying];

/ The operation's parameters: the column it works on and what it becomes.
target_col:`;
new_value:`;
reorder_to:`symbol$();
if[op~`reorder; reorder_to:`$"," vs arg];
if[op~`rename;
    p:pair[arg;"rename"]; target_col:p 0; new_value:`$p 1];
if[op~`attr;
    p:pair[arg;"attr"]; target_col:p 0; new_value:`$p 1;
    if[not new_value in `p`s`g`u`none; refuse "an attribute is p, s, g, u or none, not ",p 1];
    if[new_value~`none; new_value:`]];
/ -addcol: the column and its simple type letter (one lower-case letter q has a null for).
add_type:" ";
if[op~`addcol;
    p:pair[arg;"addcol"]; target_col:p 0;
    if[not (1=count p 1) and (first p 1) in "bgxhijefcpmdznuvts"; refuse "an addcol takes a simple type letter (one of bgxhijefcpmdznuvts), not ",p 1];
    add_type:first p 1];
cast_to:" ";
if[op~`cast;
    p:pair[arg;"cast"]; target_col:p 0;
    cast_to:$[(1=count p 1) and (first p 1) in value cast_types; first p 1;
              (`$p 1) in key cast_types; cast_types `$p 1;
              refuse "cannot cast to ",p[1],": ",$[(p[1]~enlist "s") or (`$p 1)~`symbol;
                  "symbol changes the enumeration"; "not a type"],"; give one of ",", " sv string key cast_types]];

/ -map: the column and its FROM=TO pairs, parsed once, each refused by name.
map_from:`symbol$();
map_to:`long$();
if[op~`map;
    p:pair[arg;"map"]; target_col:p 0;
    ps:"=" vs/: "," vs p 1;
    if[not all 2=count each ps; refuse "a map takes COLUMN:FROM=TO,FROM=TO, not ",arg];
    map_from:`$ps[;0];
    map_to:"J"$ps[;1];
    if[any null map_to; refuse "every TO of a map is a long, not ",", " sv (ps[;1]) where null map_to];
    / one-to-one, or its undo could not tell which symbol a long was
    if[(count distinct map_from)<count map_from; refuse "a map names a FROM twice: ",arg];
    if[(count distinct map_to)<count map_to; refuse "a map must be one-to-one - two FROMs become one TO, which no undo could separate: ",arg]];

/ The values a -map column holds in one partition, as symbols.
/ @param f the column's file
/ @return the symbols, read through the domain the column is enumerated against (its enum's key), not always `sym`
map_symbols:{[h;f] x:get f; (get ` sv h,key x) `long$x}[hdb]

/ The undo of a -map for one partition: the longs back to symbols, enumerated against the domain
/ the column had (the journal's), which a long column no longer names.
/ @param m the long -> symbol dictionary
/ @param h the HDB root
/ @param dom the domain
/ @param x the long column
/ @return the enumerated column
map_back:{[m;h;dom;x]
    f:` sv h,dom;
    s:m x;
    / a symbol a compact dropped from the domain is put back, as .Q.en would: dom$ cannot extend it
    d:get f;
    / the null symbol is no entry of the file: it enumerates to the enum null, as .Q.en writes it
    d:d,(distinct s except d) except `;
    @[`.;dom;:;d];
    if[(count d)>count get f; f set d];
    / by index: dom$ cannot enumerate the null, which is the enum null and not an entry of the file
    dom!@[d?s;where null s;:;0N]}

/ ---------------------------------------------------------- where the table is

dirs:table_dirs tbl;
holding:dirs where has_d each dirs;
strays:dirs where (present each dirs) and not has_d each dirs;
lacking:dirs where not present each dirs;
note[`partitions_holding;partition_of each holding];
note[`partitions_lacking;partition_of each lacking];
note[`partitions_without_d;partition_of each strays];
say "hdb:        ",hdb_text;
say "table:      ",string tbl;
say "holding:    ",string[count holding]," partition(s)",$[count holding; " (",(", " sv partition_of each holding),")"; ""];
if[count lacking; say "lacking:    ",string[count lacking]," partition(s) (",(", " sv partition_of each lacking),")"];
if[count strays; say "no .d:      ",(", " sv partition_of each strays)," - a directory named ",string[tbl]," with no .d, never written"];
if[0=count dirs; refuse "no date partition in ",hdb_text];

shapes:shape_of each holding;
distinct_shapes:distinct shapes;
note[`shapes;{[s;sh] (shape_json s),enlist[`partitions]!enlist partition_of each holding where sh~\:s}[;shapes] each distinct_shapes];

/ Each distinct shape and the partitions that hold it, for a refusal.
shape_lines:{[]
    {[s] "    ",describe_shape[s],"  <- ",", " sv partition_of each holding where shapes~\:s} each distinct_shapes}

/ ---------------------------------------------------- source and target shape

/ The interrupted run of this table, if one was left: (path; journal) or ().
open_run:{[]
    js:journals[];
    js:js where {[t;j] (t~`$j[1]`table) and (j[1]`status) in ("started";"undoing")}[tbl] each js;
    $[count js; first js; ()]}

resumed:0b;
if[not undoing;
    open:open_run[];
    if[count open;
        j:open 1;
        same:(op~`$j`operation) and (spelled arg)~spelled j`argument;
        if[(not same) or (j`status)~"undoing";
            refuse "an interrupted run on ",string[tbl]," left ",(1_string open 0)," (",j[`operation]," ",j[`argument],", ",j[`status],"): finish it with the same operation, or undo it first (uqs data alter --undo JOURNAL, the journal named here)"];
        resumed:1b; journal_path:open 0; journal:j]];
note[`resumed;resumed];

/ The rules a NEW rename's name is held to. A journalled one - its undo, or the
/ resume of an interrupted one - replays a name an earlier alter.q accepted, so
/ it is never refused by a rule added since: that left a rename stopped part
/ way with no way forward or back, and the table refused by every other
/ operation as inconsistent (ARCHFIX-1).
if[((op~`rename) or op~`addcol) and not undoing or resumed;
    / lower_snake_case, as a scaffold and an attachment require (uqs.model.qnames
    / column_name_reason, tests/lib/column_name_cases.tsv): validcolname takes Px,
    / and a renamed column would then be one no other path accepts (#3305)
    new_value:$[op~`addcol; target_col; new_value];
    if[not (first[string new_value] in .Q.a) and all string[new_value] in .Q.a,.Q.n,"_";
        refuse string[new_value]," is not lower_snake_case: a column starts with a letter and holds only lower-case letters, digits and underscores"];
    / q's own words (.Q.res, the .q context and the select words by and from; the set uqs.model.qnames.Q_WORDS holds): dbmaint's ENAME lets `by` and `from` through,
    / and a column of that name is one q-sql cannot write
    if[new_value in (key `.q),.Q.res,`by`from; refuse string[new_value]," is a q keyword: a column of that name cannot be named in a query"];
    / dbmaint lets `i` through; q's own row-number column, it shadows the stored one in a select
    if[new_value~`i; refuse "i is q's row-number column: queries would read the row numbers, not the column"];
    / a partition name is the column q adds to every partitioned table: a stored
    / column of that name is shadowed by it (TWINS-8; uqs.model.qnames' rule)
    if[new_value in `date`month`year`int;
        refuse string[new_value]," is the HDB's partition column, which q adds to every partitioned table: queries would read the partition, not the column"]];

source_shape:$[resumed or undoing; shape_from journal`source; count holding; first distinct_shapes; ()];
if[(not resumed or undoing) and 1<count distinct_shapes;
    refuse "the partitions holding ",string[tbl]," disagree on columns, order or types:\n","\n" sv shape_lines[]];

/ The shape a partition has once the operation is done.
target_of:{[s]
    c:s`cols; tys:s`types;
    $[op~`reorder; `cols`types!(reorder_to;tys c?reorder_to);
      op~`rename; `cols`types!(@[c;where c=target_col;:;new_value];tys);
      op~`cast; `cols`types!(c;@[tys;where c=target_col;:;cast_to]);
      op~`map; `cols`types!(c;@[tys;where c=target_col;:;"j"]);
      op~`addcol; `cols`types!(c,target_col;tys,add_type);
      s]}

/ --------------------------------------------------------------------- check

if[op~`check;
    note[`status;"planned"];
    say "shape:      ",$[count holding; describe_shape source_shape; "no partition holds it"];
    emit[];
    exit 0];

/ ---------------------------------------------------------------------- fill

/ An empty table enumerated against the HDB's sym file without writing it:
/ an empty symbol column adds no symbol, so the shared file is left alone.
enumerated_empty:{[t]
    sc:where 11h=type each flip t;
    $[0=count sc; t;
      / the declared attribute (`g#) is kept, as fill.q's .Q.en keeps it: `sym$ alone drops it (#3539)
      not ()~key sym_file; @[t;sc;{[c] a:attr c; $[null a; `sym$c; a#`sym$c]}];
      .Q.en[hdb;t]]}

/ The journal path a new run writes: -journal when given (the front end passes
/ the path its dry run showed, so the journal a person was told about is the
/ one written), else a timestamped file beside the HDB.
new_journal_path:{[]
    $[count opt_text`journal; hsym `$opt_text`journal;
      ` sv journal_dir,`$(ssr[;":";""] ssr[;".";""] 23#string .z.p),"-",string[tbl],".json"]}

/ A journal document, status "started".
/ @param src the source shape
/ @param tgt the target shape
/ @param ents each touched partition's entry
started_journal:{[src;tgt;ents]
    `version`hdb`table`operation`argument`status`created`source`target`partitions!(
        1;hdb_text;string tbl;string op;arg;"started";string .z.p;shape_json src;shape_json tgt;ents)}

/ The rows of the table in a table directory: 0 for an empty one.
rows_of:{[d] c:get in_dir[d;`.d]; $[count c; count get in_dir[d;first c]; 0]}

/ The undo of a fill: remove the tables it wrote, each only while it is
/ still empty and of the shape the fill gave it - anything else is data a
/ person put there since, and is never deleted.
if[undoing and op~`fill;
    gone:dirs where (part_sym each dirs) in `$journal[`partitions]`partition;
    gone:gone where present each gone;
    kept:gone where not {[d] $[has_d d; (source_shape~shape_of d) and 0=rows_of d; 0b]} each gone;
    if[count kept;
        refuse "the fill's table in ",(", " sv partition_of each kept)," is no longer the empty ",describe_shape[source_shape]," it wrote: an undo removes only that"];
    note[`steps;{[d] `partition`actions!(partition_of d;enlist "remove the empty ",string tbl)} each gone];
    note[`partitions_touched;partition_of each gone];
    say "operation:  undo of fill";
    {[d] say "  ",partition_of[d],": remove the empty ",string tbl} each gone;
    note[`journal;1_string journal_path];
    if[0=count gone; note[`status;"planned"]; say "nothing to do"; emit[]; exit 0];
    if[not applying; note[`status;"planned"]; say "dry run: nothing written"; emit[]; exit 0];
    journal[`status]:"undoing";
    write_json[journal_path;journal];
    .[{[ds] {[d] system "rm -rf ",shell_path d} each ds};enlist gone;{[e] fail "removing a filled table stopped: ",e}];
    left:gone where present each gone;
    note[`final_check;`clean`problems!(0=count left;partition_of each left)];
    if[count left;
        journal[`status]:"undo-failed"; write_json[journal_path;journal];
        fail "final check: ",(", " sv partition_of each left)," still hold ",string tbl];
    journal[`status]:"undone";
    journal[`finished]:string .z.p;
    write_json[journal_path;journal];
    note[`status;"applied"];
    say "undone in ",string[count gone]," partition(s); final check clean";
    emit[];
    exit 0];

if[op~`fill;
    / a directory named for the table with no .d is never written, so the fill
    / could not leave every partition holding it: refused in the plan, not after
    if[count strays;
        refuse "a fill cannot leave ",(", " sv partition_of each strays)," holding ",string[tbl],": each has a directory named ",string[tbl]," with no .d, which is never written - move it aside first"];
    / an empty declared table counts 0 like no table at all: say which it is apart
    is_declared:0b;
    if[count schema_text:opt_text`schema;
        before_load:tables[];
        load_file schema_text;
        if[is_declared:tbl in tables[] except before_load; declared:0#value tbl]];
    / no partition holding it is no template: -1# of an empty list is a null, not an empty one (ERRMSG-4)
    template_dir:$[count tmpl:opt_text`template; holding where (partition_of each holding)~\:tmpl; count holding; -1#holding; ()];
    if[(not is_declared) and 0=count template_dir;
        refuse $[count tmpl; "no partition ",tmpl," holds ",string tbl;
                 "no partition holds ",string[tbl]," and no schema declares it: there is no schema to fill from"]];
    if[(not is_declared) and 1<count distinct_shapes;
        refuse "the partitions holding ",string[tbl]," disagree, so none is a template:\n","\n" sv shape_lines[]];
    template:$[is_declared; declared; 0#get ` sv first[template_dir],`];
    template_shape:`cols`types!(cols template;type_char each type each value flip template);
    note[`schema_from;$[is_declared; "declaration"; "partition ",partition_of first template_dir]];
    note[`target;shape_json template_shape];
    say "schema:     ",$[is_declared; "declared in ",opt_text`schema; "partition ",partition_of first template_dir];
    say "shape:      ",describe_shape template_shape;
    if[count other:holding where not shapes~\:template_shape;
        refuse "partitions holding ",string[tbl]," differ from the template (",describe_shape[template_shape],"), which a fill never rewrites:\n","\n" sv shape_lines[]];
    note[`steps;{[d] `partition`actions!(partition_of d;enlist "write an empty ",string[tbl])} each lacking];
    / the partitions a fill writes, as every other operation notes them (#3246)
    note[`partitions_touched;partition_of each lacking];
    {[d] say "  ",partition_of[d],": write an empty ",string tbl} each lacking;
    if[0=count lacking; say "nothing to do: every partition holds ",string tbl];
    if[count lacking;
        if[not resumed; journal_path:new_journal_path[]];
        note[`journal;1_string journal_path];
        say "journal:    ",1_string journal_path];
    if[not applying;
        note[`status;"planned"];
        if[count lacking; say "dry run: nothing written"];
        emit[]; exit 0];
    / the journal, before the first write: the partitions this fill writes
    fill_entry:{[cs;d] `partition`dir`d`attrs!(partition_of d;1_string d;string cs;(count cs)#enlist "")}[cols template];
    if[count lacking;
        $[resumed;
            [new:lacking where not (part_sym each lacking) in `$journal[`partitions]`partition;
             if[count new; journal[`partitions]:journal[`partitions],fill_entry each new]];
            [system "mkdir -p ",shell_path journal_dir;
             journal:started_journal[template_shape;template_shape;fill_entry each lacking]]];
        write_json[journal_path;journal]];
    empty:enumerated_empty template;
    / Each table is written beside the HDB and renamed into its partition, so a kill mid-write leaves a stage to be
    / removed, never a table directory without .d (or with a column missing) that the resume and the undo both refuse
    stage_dir:` sv journal_dir,`$"stage-",string tbl;
    .[{[e;sd;ds]
        system "rm -rf ",shell_path sd;
        {[e;sd;d] (` sv sd,(part_sym d),`) set e; system "mv ",shell_path[` sv sd,part_sym d]," ",shell_path d}[e;sd] each ds;
        system "rm -rf ",shell_path sd};(empty;stage_dir;lacking);{[e] fail "writing an empty table stopped: ",e}];
    found:{[s;d] $[not has_d d; partition_of[d],": no table"; (shape_of d)~s; ""; partition_of[d],": ",describe_shape shape_of d]}[template_shape] each table_dirs tbl;
    found:found where 0<count each found;
    note[`final_check;`clean`problems!(0=count found;found)];
    if[count found;
        if[count journal; journal[`status]:"failed"; write_json[journal_path;journal]];
        fail "final check: ",("; " sv found)];
    if[count journal;
        journal[`status]:"completed";
        journal[`finished]:string .z.p;
        write_json[journal_path;journal]];
    note[`status;"applied"];
    say "filled ",string[count lacking]," partition(s); final check clean";
    emit[];
    exit 0];

/ ------------------------------------------------------- the per-partition state

/ Where a partition stands against the operation: `source (not yet changed),
/ `target (changed), or `other (neither: it disagrees with the run).
/ @param tgt the target shape
/ @param d the table directory

/ The attribute a -attr journal holds for a partition's column.
/ @param d the table directory
journalled_attr:{[d]
    e:journal[`partitions] (`$journal[`partitions]`partition)?part_sym d;
    `$e[`attrs] (`$e`d)?target_col}

state_of:{[tgt;d]
    s:shape_of d;
    $[op~`attr;
        $[not s~source_shape; `other;
          / an undo restores each partition to the attribute its journal holds: one that is neither that nor the
          / target (a failed run leaves such) is still to restore
          $[undoing; (part_sym d) in `$journal[`partitions]`partition; 0b];
              $[(journalled_attr d)~col_attr[d;target_col]; `source; `target];
          new_value~col_attr[d;target_col]; `target; `source];
      s~source_shape; `source;
      s~tgt; `target;
      `other]}

if[0=count holding; refuse "no partition holds ",string tbl];
target_shape:target_of source_shape;
note[`source;shape_json source_shape];
note[`target;shape_json target_shape];

/ ------------------------------------------------------------ the operation's plan

if[not undoing;
    if[op in `rename`attr`cast`map;
        if[not target_col in source_shape`cols; refuse "no column ",string[target_col]," in ",string tbl]];
    if[op~`reorder;
        if[not (asc reorder_to)~asc source_shape`cols;
            refuse "a reorder must list exactly the columns of ",string[tbl],": ",", " sv string source_shape`cols]];
    if[(op~`addcol) and target_col in source_shape`cols; refuse string[target_col]," is already a column of ",string tbl];
    if[(op~`rename) and new_value in source_shape`cols; refuse string[new_value]," is already a column of ",string tbl];
    if[op~`cast;
        was:source_shape[`types] source_shape[`cols]?target_col;
        if[was in "s*"; refuse "cannot cast ",string[target_col],", a ",$[was="s"; "symbol column: that changes the enumeration"; "nested column"]];
        if[was=cast_to; refuse string[target_col]," is already of type ",cast_to]];
    if[op~`map;
        was:source_shape[`types] source_shape[`cols]?target_col;
        if[not was="s"; refuse "a map works on a symbol column, and ",string[target_col]," is of type ",was];
        if[any not null col_attr[;target_col] each holding; refuse "clear ",string[target_col],"'s attribute first: a map does not keep one"]]];

/ The sym files a partition's enumerated columns name.
/ @param d the table directory
domains_of:{[d]
    ds:{[d;c] x:get in_dir[d;c]; $[type[x] within 20 76h; key x; `]}[d] each get in_dir[d;`.d];
    distinct ds where not null ds}

/ A symbol column is enumerated against one sym file: where the table's columns name several, which is the user's to say
/ (dbmaint refuses it as EDOMAIN, and picking one would write a column no other can be compared with)
if[(op~`addcol) and (add_type="s") and not undoing;
    named:distinct raze domains_of each holding;
    if[count opt_text`domain;
        if[(count named) and not (`$opt_text`domain) in named; refuse "-domain ",opt_text[`domain]," is not a sym file ",string[tbl]," is enumerated against (",", " sv string named,")"]];
    if[(1<count named) and not count opt_text`domain;
        refuse string[tbl]," is enumerated against several sym files (",(", " sv string named),"): name the one for ",string[target_col]," with -domain NAME"]];

states:state_of[target_shape] each holding;
/ For -undo the journal names the partitions the run touched; the rest are not its.
journalled:$[count journal; journal`partitions; ()];
journal_parts:$[count journalled; `$journalled`partition; `symbol$()];
mine:$[undoing; (part_sym each holding) in journal_parts; count[holding]#1b];
if[any mine and states=`other;
    refuse "partitions of ",string[tbl]," match neither ",describe_shape[source_shape]," nor ",describe_shape[target_shape],":\n","\n" sv shape_lines[]];
/ An undo reverses only the partitions its journal names, and its final check
/ wants every partition holding the table back in the source shape: one
/ written since in another shape (a backfill under the renamed schema) would
/ leave the partitions disagreeing, and every cross-date query failing
/ (OPSSCR3-7). Refused in the plan, before any write.
if[undoing and count since:holding where (not mine) and not shapes~\:source_shape;
    refuse "partitions of ",string[tbl]," written since the run, which its journal does not name, are not ",describe_shape[source_shape],
        ", so undoing it would leave the partitions disagreeing: ",(", " sv partition_of each since)," (",describe_shape[first shapes holding?since],
        ") - change them back to the source shape first, or leave the run done"];

/ What one partition's step does, as text.
step_of:{[st]
    c:string target_col;
    $[op~`reorder; enlist "write .d";
      op~`rename; ("rename ",c," -> ",string new_value;"write .d");
      op~`attr; enlist "set ",c,"'s attribute to ",$[null new_value; "none"; string new_value];
      op~`cast; enlist "rewrite ",c," as ",cast_to;
      op~`map; enlist "rewrite ",c," as long";
      op~`addcol; enlist "add ",c," (",add_type,"), null";
      ()]}

/ The undo of one partition, as text: what -undo would do there.
undo_step_of:{[st]
    c:string target_col;
    $[st~`source; ();
      op~`reorder; enlist "write .d as before";
      op~`rename; ("rename ",string[new_value]," -> ",c;"write .d as before");
      op~`attr; enlist "set ",c,"'s attribute back";
      op~`cast; enlist "cast ",c," back to ",source_shape[`types] source_shape[`cols]?target_col;
      op~`map; enlist "map ",c," back to its symbols";
      op~`addcol; enlist "delete ",c;
      ()]}

/ -addcol writes the column's file and then lists it in .d: a run stopped between the two leaves a file .d does not name,
/ which dbmaint refuses to write over (EEXIST) and a delete of an unlisted column never finds. A resume, and an undo of
/ the partitions its journal names (and only those), clear it first; a new run still meets dbmaint's refusal, for a file that is not ours.
/ -rename is the same shape, both ways: dbmaint hard-links the old column to the new name, rewrites .d, and only then deletes the old
/ one. Killed between the link and .d, the new name sits beside the old, .d listing the old; killed between .d and the delete, the old
/ file remains, .d listing the new. In a partition this run's journal names, whichever of the two names .d does NOT list is ours: the
/ plan refuses a run when the other name's file is there, so it is a leftover of this run - judged by .d, not by what links to what (a
/ sym compaction or an ordinary write gives the files other inodes). It is only deleted while the listed column is sound (rename_sound).
/ @param d the table directory
/ @return the files of the added (or renamed-to) column in it, when .d does not list the column; for a rename, those of the name .d does not list
stray_files:{[d]
    if[not has_d d; :`symbol$()];
    c:get in_dir[d;`.d];
    if[op~`rename;
        if[(target_col in c)=new_value in c; :`symbol$()];
        other:$[target_col in c; new_value; target_col];
        fs:other,`$string[other],/:("#";"##");
        :fs where {[d;f] present in_dir[d;f]}[d] each fs];
    if[not op~`addcol; :`symbol$()];
    if[target_col in c; :`symbol$()];
    f:target_col,`$string[target_col],/:("#";"##");
    f where {[d;f] present in_dir[d;f]}[d] each f}

/ Whether the column .d lists, of a rename killed part way, is the sound copy: its file is there and holds as many rows as every other column
/ of the partition (an append between the kill and the rerun writes the listed column), so a leftover under the other name is never the
/ only copy of any row. Refused in the plan, before anything is deleted, rather than guessing which file holds them.
/ @param d the table directory
rename_sound:{[d]
    c:get in_dir[d;`.d];
    listed:$[target_col in c; target_col; new_value];
    if[not present in_dir[d;listed]; :0b];
    n:{[d;c] count get in_dir[d;c]}[d] each c;
    1=count distinct n}
strayed:$[(op in `addcol`rename) and (undoing or resumed);
    {[c] c where 0<count each stray_files each c} holding where (part_sym each holding) in journal_parts;
    `symbol$()];
if[(op~`rename) and count strayed;
    unsound:strayed where not rename_sound each strayed;
    if[count unsound; refuse "a file under the other name of ",string[target_col]," and ",string[new_value]," is left in ",(", " sv partition_of each unsound),", and the column .d lists does not hold as many rows as the others: which file holds the rows is not settled here - nothing was deleted. Repair the partition by hand"]];
todo:$[undoing; holding where (mine and not states=`source) or holding in strayed; holding where (not states=`target) or holding in strayed];
todo_states:states holding?todo;
skipped_done:$[undoing; (); holding where states=`target];
steps:$[undoing; undo_step_of each todo_states; step_of each todo_states];
if[count strayed;
    steps:{[x;d;a] $[d in x; (enlist "remove the file .d does not list: ",", " sv string stray_files d),a; a]}[strayed]'[todo;steps]];
note[`steps;{[d;a] `partition`actions!(partition_of d;a)}'[todo;steps]];
note[`partitions_touched;partition_of each todo];
note[`partitions_already_done;partition_of each skipped_done];

say "operation:  ",$[undoing; "undo of "; ""],string[op]," ",arg;
say "shape:      ",describe_shape source_shape;
say "becomes:    ",describe_shape $[undoing; source_shape; target_shape];
{[d;a] say "  ",partition_of[d],": ",", " sv a}'[todo;steps];
if[count skipped_done; say "  already done: ",", " sv partition_of each skipped_done];

/ A -cast rewrites every touched partition's column: what that costs, and
/ whether casting back restores it exactly (what -undo does once the
/ originals are gone).
if[(op~`cast) and not undoing;
    files:in_dir[;target_col] each todo;
    note[`bytes_rewritten;sum hcount each files];
    say "rewrites:   ",string[sum hcount each files]," bytes";
    back:source_shape[`types] source_shape[`cols]?target_col;
    / (lossless; castable; keeps its attribute), as forward does it: the cast,
    / then the column's attribute applied again
    tried:{[to;back;f] v:get f;
        r:.[{[to;back;v] w:to$v; (v~back$w;1b;w)};(to;back;v);{[e] (0b;0b;())}];
        a:attr v;
        r[2]:$[(not r 1) or null a; 1b; .[{[a;w] a#w; 1b};(a;r 2);{[e] 0b}]];
        r}[cast_to;back] each files;
    if[not all tried[;1];
        refuse string[target_col]," cannot be cast to ",cast_to," in ",", " sv partition_of each todo where not tried[;1]];
    if[count broke:where not tried[;2];
        refuse "once cast to ",cast_to,", ",string[target_col]," no longer satisfies its attribute in ",
            (", " sv {[f;p] p," (`",string[attr get f],"#)"}'[files broke;partition_of each todo broke]),": clear the attribute (attr none) first"];
    lossy:todo where not first each tried;
    note[`lossy;partition_of each lossy];
    if[count lossy;
        say "WARNING:    the cast loses information in ",(", " sv partition_of each lossy),": once the run completes, -undo can only cast back"]];

/ A -map's values are read before any write: one the map does not name (a
/ typo, a vocabulary of the source's own) refuses the run, by name, rather than
/ becoming a null long. An undo checks the other direction, the same way.
if[op~`map;
    names:$[undoing; map_to; map_from];
    seen:{[d] $[undoing; distinct get in_dir[d;target_col]; distinct map_symbols in_dir[d;target_col]]} each todo;
    unnamed:{[names;v] distinct v except names}[names] each seen;
    if[count hit:where 0<count each unnamed;
        refuse string[target_col]," holds ",("; " sv {[p;v] (", " sv {$[count x; x; "(null)"]} each string v)," in ",p}'[partition_of each todo hit;unnamed hit]),", which the map does not name"]];
if[(op~`map) and not undoing;
    files:in_dir[;target_col] each todo;
    note[`bytes_rewritten;sum hcount each files];
    say "rewrites:   ",string[sum hcount each files]," bytes"];

/ An attribute is applied in memory first: one the data does not satisfy
/ (s# on unsorted values, u# on duplicates) is refused here, not part way.
if[(op~`attr) and (not undoing) and not null new_value;
    bad:todo where not {[a;f] .[{[a;f] a#get f; 1b};(a;f);{[e] 0b}]}[new_value] each in_dir[;target_col] each todo;
    if[count bad; refuse "the data in ",(", " sv partition_of each bad)," does not satisfy `",string[new_value],"#"]];

/ A column cast to a type, its attribute kept (the cast alone drops it).
/ @param to the type letter
/ @return a function of the column
cast_fn:{[to;x] w:to$x; a:attr x; $[null a; w; a#w]}

/ The compression parameters of a partition's first compressed column, as dbmaint's compparam takes them: a column added to a
/ compressed partition is written compressed, as -cast and the seeds keep theirs.
/ @param d the table directory
/ @return (logical block size; algorithm; zip level), 0 0 0i for an uncompressed column
comp_of:{[d]
    zs:{[d;c] -21!in_dir[d;c]}[d] each get in_dir[d;`.d];
    z:first zs where 0<count each zs;
    $[count z; "i"$z`logicalBlockSize`algorithm`zipLevel; 0 0 0i]}

/ The domain a symbol column added to a partition is enumerated against: -domain when given, else the one its enumerated
/ columns name (several are refused in the plan), else sym.
/ @param d the table directory
dom_of:{[d] $[count opt_text`domain; `$opt_text`domain; first domains_of[d],`sym]}

/ What a column added with this type holds in every row: its null. A symbol column's is the enum null, written
/ already enumerated, so dbmaint enumerates nothing: through the temporary one-partition root it writes sym into, a
/ new symbol would be lost with it, and the domain of an HDB with no sym file named a file that is not there.
/ @param d the table directory
add_default:{[d]
    if[not add_type="s"; :first add_type$()];
    dom:dom_of d;
    dom_f:` sv hdb,dom;
    @[`.;dom;:;$[present dom_f; get dom_f; `symbol$()]];
    v:dom!0N;
    / dbmaint decodes an enumeration whose domain is a variable here: it would enumerate the null again
    ![`.;();0b;enlist dom];
    v}

/ The dbmaint call that changes one partition, or puts it back: (function; arguments).
/ @param d the table directory
/ @param root the root dbmaint's reorderCols and renameCol are handed
/ @param back whether it is the undo
call_of:{[d;root;back]
    c:target_col;
    dt:"D"$partition_of d;
    $[op~`reorder; (`reorderCols;(root;tbl;$[back; `$entry_of[d]`d; reorder_to]));
      op~`rename; (`renameCol;(root;tbl),$[back; (new_value;c); (c;new_value)]);
      op~`addcol; $[back; (`delCol;(root;tbl;c)); (`addCol;(root;tbl;c;add_default[d];enlist[`compparam]!enlist comp_of d))];
      op~`attr; [a:$[back; `$entry_of[d][`attrs] (`$entry_of[d]`d)?c; new_value];
                 $[null a; (`rmAttr;(hdb;tbl;c;dt)); (`setAttr;(hdb;tbl;c;a;dt))]];
      op~`cast; (`fnCol;(hdb;tbl;c;cast_fn[$[back; source_shape[`types] source_shape[`cols]?c; cast_to]];dt));
      (`fnCol;(hdb;tbl;c;$[back; map_back[map_to!map_from;hdb;$[`domain in key e:entry_of d; `$e`domain; `sym]]; {[m;h;x] m (get ` sv h,key x) `long$x}[map_from!map_to;hdb]];dt))]}

/ Run a function over a root holding only one partition, as a symlink to it: dbmaint's
/ reorderCols and renameCol take every partition of a root and fail on one that lacks
/ the table, which a backfilled table is missing from.
/ @param d the table directory
/ @param f a function of the root
alone:{[d;f]
    v:first system "mktemp -d";
    system "ln -s ",shell_word[1_string first ` vs d]," ",shell_word v,"/",partition_of d;
    r:@[{(`ok;x y)}[f];hsym `$v;{(`err;x)}];
    system "rm -rf ",shell_word v;
    if[`err~first r; 'r 1];
    r 1}

/ dbmaint's own preflight, over what it is about to change: a conflict it finds refuses the run before any write.
if[(not undoing) and count todo;
    conflicts:raze {[d] r:alone[d;{[d;root] c:call_of[d;root;0b]; dbmaint.plan[c 0;c 1]}[d]]; r where `conflict=r`status} each todo where not todo in strayed;
    if[count conflicts; refuse "dbmaint refuses it: ",first conflicts`detail]];

/ A run killed after its last partition and before it closed the journal has nothing left to change - and a journal left "started" or
/ "undoing" refuses every other operation on the table, so a rerun that said "nothing to do" and exited could never finish it.
/ With -apply it goes on to the final check and closes the journal.
open_journal:applying and $[resumed or undoing; (journal`status) in ("started";"undoing"); 0b];
if[(0=count todo) and not open_journal;
    note[`status;"planned"];
    say "nothing to do";
    emit[];
    exit 0];

if[not undoing;
    journal_path:$[resumed; journal_path; new_journal_path[]]];
note[`journal;1_string journal_path];
say "journal:    ",1_string journal_path;

if[not applying;
    note[`status;"planned"];
    say "dry run: nothing written";
    emit[];
    exit 0];

/ An offline compression killed mid-install leaves the table's original columns in its backup, and its recovery puts them back over the
/ partition: a change made to the partition meanwhile would be undone, or the columns it names would be gone. Refused, naming the dates.
pending:todo where {[d] 0<count .qetl.io.compress_pending[hdb;"D"$partition_of d;tbl]} each todo;
if[count pending; refuse "an offline compression of ",string[tbl]," is unfinished in ",(", " sv partition_of each pending),": put its originals back first (the commands a refused write logs: the compression's journal names them)"];
/ A date whose columns already differ in length (a torn append nobody repaired) would be altered along with the rest and the run end `failed`: refused before the first write.
torn:holding where {[d] 1<count distinct {[d;c] count get in_dir[d;c]}[d] each get in_dir[d;`.d]} each holding;
if[count torn; refuse "the columns of ",string[tbl]," differ in length in ",(", " sv partition_of each torn),": repair it first (the writer's recover cuts a killed append; otherwise restore the short columns)"];

/ -------------------------------------------------------------------- writing

/ The journal, written before the first write: each touched partition's .d
/ and attributes, so -undo can put them back. A resumed run adds each
/ partition it will change that the first run's journal does not name (one
/ written since), or -undo would leave it changed.
entry:{[d] c:get in_dir[d;`.d];
    e:`partition`dir`d`attrs!(partition_of d;1_string d;string c;string col_attr[d] each c);
    / a -map's column is a long once mapped, so its undo needs the domain it was enumerated against
    $[op~`map; e,(enlist `domain)!enlist string key get in_dir[d;target_col]; e]};
if[not undoing;
    $[resumed;
        [new:todo where not (part_sym each todo) in journal_parts;
         if[count new;
             journal[`partitions]:journal[`partitions],entry each new;
             write_json[journal_path;journal];
             journalled:journal`partitions;
             journal_parts:`$journalled`partition]];
        [system "mkdir -p ",shell_path journal_dir;
         journal:started_journal[source_shape;target_shape;entry each todo];
         write_json[journal_path;journal]]]];
if[undoing;
    journal[`status]:"undoing";
    write_json[journal_path;journal]];

interrupt_after:$[count t:opt_text`test_interrupt_after; "J"$t; 0N];
written:0;

/ After each partition: the test suite's stand-in for a kill.
tick:{[]
    written::written+1;
    if[(not null interrupt_after) and written>=interrupt_after;
        -2 "hdb_alter: stopped after ",string[written]," partition(s) (-test_interrupt_after)";
        exit 3];}

/ The journal's entry for a partition.
entry_of:{[d] journalled journal_parts?part_sym d}

/ A symbol column's domain file, empty when the HDB has none: the null enum it is written as names a domain that exists.
/ A file this run creates is named in the journal, so the undo removes it again (while it is still empty).
ensure_domain:{[dom]
    f:` sv hdb,dom;
    if[present f; :()];
    f set `symbol$();
    journal::journal,enlist[`created_domain]!enlist string dom;
    write_json[journal_path;journal]}

/ One partition, forwards or back, through dbmaint.
step:{[back;d]
    if[d in strayed;
        {[d;f] hdel in_dir[d;f]}[d] each stray_files d];
    if[$[back; `source; `target]~state_of[target_shape;d]; tick[]; :()];
    if[(not back) and (op~`addcol) and add_type="s"; ensure_domain dom_of d];
    alone[d;{[d;back;root] c:call_of[d;root;back]; dbmaint[c 0] . c 1}[d;back]];
    tick[];}

.[{[ds] step[undoing] each ds};enlist todo;
    {[e] fail "the run stopped part way (",e,"): the journal ",(1_string journal_path)," holds what an undo needs (uqs data alter --undo JOURNAL)"}];

/ ---------------------------------------------------------------- final check

/ Every partition holding the table, read again, against what it should now be.
/ @return one line per partition that is not as it should be
problems:{[]
    now:table_dirs tbl;
    hold:now where has_d each now;
    want:$[undoing; source_shape; target_shape];
    bad:{[want;d] s:shape_of d; $[s~want; ""; partition_of[d],": ",describe_shape s]}[want] each hold;
    / every column of a partition holds as many rows as the first (not as many as before the run: a backfill may add rows meanwhile)
    bad:bad,{[d] n:{[d;c] count get in_dir[d;c]}[d] each get in_dir[d;`.d];
        $[1<count distinct n; partition_of[d],": its columns hold ",(", " sv string n)," rows"; ""]} each hold;
    if[op~`attr;
        bad:bad,{[d]
            mine:(part_sym d) in journal_parts;
            if[undoing and not mine; :""];
            e:$[undoing; entry_of d; ()];
            want:$[undoing; `$e[`attrs] (`$e`d)?target_col; new_value];
            $[want~col_attr[d;target_col]; "";
              partition_of[d],": ",string[target_col],"'s attribute is `",string col_attr[d;target_col]]} each hold];
    bad where 0<count each bad}

/ A kill while dbmaint rewrites a column (-cast, -map, -attr) leaves its run directory in <root>/dbmaint.staging$, and `uqs data sym
/ compact` refuses a root that holds one. What is cleared is what this run wrote: under a run id at or after the journal's creation
/ (an id is its start time), the table directory of a partition the journal names, holding only files of the column. Another table's, or
/ a run's with other files in it, is left, and so is every directory that is not empty after.
clear_staging:{[]
    ck:`$(journal`created) except ".:";
    own:target_col,`$string[target_col],/:("#";"##");
    ps:holding where (part_sym each holding) in journal_parts;
    g:group {` sv (first ` vs first ` vs x),`$"dbmaint.staging$"} each ps;
    {[ck;own;ps;a;ix]
        ids:key a;
        ids:ids where ck<=ids;
        {[a;own;ds;i]
            {[a;own;i;d]
                p:` sv a,i,(part_sym d),tbl;
                if[(present p) and all (key p) in own; system "rm -rf ",shell_path p];
                system "rmdir ",shell_path[` sv a,i,part_sym d]," 2>/dev/null; true"}[a;own;i] each ds;
            system "rmdir ",shell_path[` sv a,i]," 2>/dev/null; true"}[a;own;ps ix] each ids;
        system "rmdir ",shell_path[a]," 2>/dev/null; true"}[ck;own;ps]'[key g;value g];}
if[op in `cast`map`attr; clear_staging[]];

found:problems[];
note[`final_check;`clean`problems!(0=count found;found)];
if[count found;
    journal[`status]:$[undoing; "undo-failed"; "failed"];
    write_json[journal_path;journal];
    fail "final check:\n  ","\n  " sv found];

/ the empty sym file this addcol created goes with it, while nothing is enumerated against it
if[undoing and (op~`addcol) and `created_domain in key journal;
    f:` sv hdb,`$journal`created_domain;
    if[(present f) and 0=count get f; hdel f]];
journal[`status]:$[undoing; "undone"; "completed"];
journal[`finished]:string .z.p;
write_json[journal_path;journal];
note[`status;"applied"];
say $[undoing; "undone"; "applied"]," in ",string[count todo]," partition(s); final check clean";
emit[];
exit 0
