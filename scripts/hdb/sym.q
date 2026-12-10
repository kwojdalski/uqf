/ sym.q - check and compact an HDB's enumeration domains: its sym file and any other (#3494).
/ .
/ Run as:
/   q scripts/hdb/sym.q -hdb DIR [-compact] [-apply] [-json] -q
/ .
/ An enumerated column holds positions into a domain file at the HDB's root - `sym`, usually - and a
/ domain is only ever appended to, so a position, once given, names one symbol for good. Nothing else
/ in kdb+ or this tree looks after the domain: dbmaint changes columns, .Q.chk adds empty tables. So:
/ .
/ CHECK (the default; reads only). Every partition, following par.txt, every table, every enumerated
/ column, nested ones too, grouped by the domain each names. Per domain: its entries and bytes, the
/ entries some column uses and the share none does, duplicate symbols, and its problems: a missing
/ domain file, one that is not a symbol list, a column holding a position past its end - those rows read
/ as blank symbols, with no error anywhere. Exit 1 when there is a problem. A compaction that was stopped
/ part way is a problem too, and says how to finish it.
/ .
/ COMPACT (-compact): a domain that holds what no column uses, or a symbol twice, is rewritten to hold each
/ used symbol once, in the order it first held them - so a column's order by its enumeration is
/ unchanged, and p# and s# stay true - and every column enumerated against it is re-enumerated. Without
/ -apply it is the plan alone, and writes nothing. A domain with a problem is refused: a broken HDB is
/ never compacted. With -apply, holding the HDB exclusively (io_hdb_claims.q):
/   1. each domain file is copied beside the root, to <root>.sym-backup-<timestamp>/;
/   2. every re-enumerated column and each new domain is written BESIDE its live file (<file>.uqf-symnew,
/      its attribute and compression as before) - nothing live is changed;
/   3. the journal, <root>.sym-compact.json, records every file to move;
/   4. each side file is renamed over its live file, the domains last; then the journal is removed.
/ A run stopped in step 4 left the journal: the next -compact -apply finishes the renames it lists, and does
/ nothing else. A run stopped before it changed nothing live, and its side files are swept by the next.
/ The HDB processes serving the root map the old files until they reload (`uqs data sym compact` asks them).

opts:.Q.opt .z.x;
as_json:`json in key opts;
applying:`apply in key opts;
compacting:`compact in key opts;
/ the directory this script is in, with its slash: "" when q was started in it
script_dir:{[f] $[count w:where "/"=f; (1+last w)#f; ""]} string .z.f;

report:(enlist `)!enlist (::);
note:{[k;v] @[`report;k;:;v];}
say:{[s] if[not as_json; -1 s];}
emit:{[] if[as_json; -1 .j.j 1_report];}
refuse:{[msg] note[`status;"refused"]; note[`refused;msg]; emit[]; if[not as_json; -2 "hdb_sym: refused: ",msg]; exit 1}
fail:{[msg] note[`status;"failed"]; note[`failed;msg]; emit[]; if[not as_json; -2 "hdb_sym: FAILED: ",msg]; exit 1}

if[not `hdb in key opts; refuse "name the HDB: -hdb DIR"];
root_text:" " sv opts`hdb;
root:hsym `$root_text;
if[()~key root; refuse root_text," does not exist"];
if[-11h=type key root; refuse root_text," is a file, not an HDB directory"];
note[`hdb;root_text];

/ ---------------------------------------------------------------- the layout

/ The directories holding the partitions: the root, or each segment par.txt names (a relative one read
/ against the root, as q reads it).
segments:{[]
    pt:` sv root,`par.txt;
    if[()~key pt; :enlist root];
    ls:l where 0<count each l:trim read0 pt;
    {hsym `$$["/"=first x; x; root_text,"/",x]} each ls}

date_shaped:{[name] name like "[0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]"}

/ Every table directory of every date partition: (date; table; directory).
table_dirs:{[]
    parts:raze {[seg] ds:k where date_shaped each string k:key seg; {[seg;d] ` sv seg,d}[seg] each ds} each segments[];
    raze {[p] ts:t where {[p;t] not ()~key ` sv p,t,`.d}[p] each t:key p;
        {[p;t] (`$last "/" vs string p;t;` sv p,t)}[p] each ts} each parts}

/ The enumerated columns of one table directory: (column; file; domain; nested), each read as its file maps it.
enumerated:{[d]
    cs:get ` sv d,`.d;
    {[d;c]
        f:` sv d,c;
        v:@[get;f;{[e] ()}];
        / a nested column reads as a general list, or mapped as one (77h): its rows are the enumerations
        nested:(type v) in 0 77h;
        dom:$[(type v) within 20 76h; key v; nested and (count v) and (type first v) within 20 76h; key first v; `];
        $[null dom; (); enlist (c;f;dom;nested)]}[d] each cs}

/ Every enumerated column: a table of date, table, column, file, domain, nested.
columns:{[]
    rows:raze {[r] {[r;e] (r 0;r 1;e 0;e 1;e 2;e 3)}[r] each raze enumerated r 2} each table_dirs[];
    flip `date`table`column`file`domain`nested!$[count rows; flip rows; (`symbol$();`symbol$();`symbol$();`symbol$();`symbol$();`boolean$())]}

/ A column's positions in its domain, as longs: what it holds, read without its domain.
positions:{[f;nested] v:get f; $[nested; "j"$raze v; "j"$v]}

/ The lock protocol, which needs nothing else of the tree (as hdb/lock.q loads it): loaded only to -apply.
load_lock:{[] {[f] system "l ",f} each script_dir,/:("../../src/etl/core/backfill_state.q";"../../src/etl/core/io_hdb.q";"../../src/etl/core/io_hdb_claims.q");}

/ ---------------------------------------------------------------- the journal

journal:hsym `$root_text,".sym-compact.json";
side:{[f] hsym `$(1_string f),".uqf-symnew"}

/ The files a nested column is kept in: the file, and its # and ## companions where they exist.
companions:{[f] fs:(f;hsym `$(1_string f),"#";hsym `$(1_string f),"##"); fs where not ()~/:key each fs}

/ Rename what the journal lists, each side file over its live file - those already moved are passed by - then remove the journal.
finish_journal:{[]
    j:.j.k raze read0 journal;
    moves:j`moves;
    {[m] src:hsym `$m 0; dst:hsym `$m 1;
        if[not ()~key src; system "mv ",(1_string src)," ",1_string dst]} each moves;
    hdel journal;
    count moves}

/ ---------------------------------------------------------------- check

cols_:columns[];
doms:distinct cols_`domain;

/ One domain's report: its file, entries, bytes, used, duplicates and problems, and the old -> new positions a compaction gives.
domain_report:{[dom]
    f:` sv root,dom;
    r:`domain`file`entries`bytes`used`unused`duplicates`columns`problems!(dom;1_string f;0N;0N;0N;0N;0N;0;());
    cs:select from cols_ where domain=dom;
    r[`columns]:count cs;
    if[()~key f; :@[r;`problems;:;enlist "the domain file ",(1_string f)," is missing: ",string[count cs]," column(s) are enumerated against it"]];
    vals:@[get;f;{[e] `$()}];
    if[11h<>type vals; :@[r;`problems;:;enlist (1_string f)," is not a symbol list"]];
    n:count vals;
    r[`entries`bytes]:(n;hcount f);
    used:n#0b;
    bad:();
    i:0;
    while[i<count cs;
        p:positions[cs[`file] i;cs[`nested] i];
        p:p where not null p;
        if[count p;
            if[(m:max p)>=n; bad,:enlist "partition ",string[cs[`date] i]," ",string[cs[`table] i],".",string[cs[`column] i]," holds position ",string[m],", past the end (",string[n]," entries)"];
            used[p where p<n]:1b];
        i+:1];
    keep:where used;
    newvals:distinct vals keep;
    r[`used`unused`duplicates`problems]:(count keep;n-count keep;(count keep)-count newvals;bad);
    r,`newvals`map!(newvals;@[n#-1;keep;:;newvals?vals keep])}

reps:domain_report each doms;
problems:raze reps`problems;
interrupted:not ()~key journal;
if[interrupted; problems,:enlist "a compaction was stopped part way: ",(1_string journal)," lists the renames left - `uqs data sym compact --apply` finishes them"];
shown:{[r] `domain`file`entries`bytes`used`unused`duplicates`columns`problems#r} each reps;
note[`domains;shown];
note[`problems;problems];
{[r] say string[r`domain],": ",string[r`entries]," entries, ",string[r`used]," used, ",string[r`unused]," unused, ",string[r`duplicates]," duplicate(s), ",
    string[r`columns]," column(s)"} each shown;
{[p] say "  problem: ",p} each problems;

if[not compacting;
    note[`status;$[count problems; "problems"; "ok"]];
    emit[];
    exit $[count problems; 1; 0]];

/ ---------------------------------------------------------------- compact

/ A journal left by a stopped run: finishing it is all -apply does.
if[interrupted;
    if[not applying; note[`status;"interrupted"]; note[`steps;()]; emit[]; exit 0];
    load_lock[];
    taken:@[{[r] .qetl.io.exclusive_take[r;0D;.z.i]; 1b};root;{[e] e}];
    if[not 1b~taken; refuse "the HDB write lock is held - ",taken];
    n:@[finish_journal;::;{[e] fail "finishing the journal: ",e}];
    .qetl.io.exclusive_give[root;.z.i];
    note[`status;"applied"]; note[`finished;n]; emit[]; exit 0];

if[count problems; refuse "the HDB has problems a compaction would carry into its new domain - ",first problems];
todo:reps where (0<reps`unused) or 0<reps`duplicates;
steps:{[r] `domain`entries`after`columns!(r`domain;r`entries;count r`newvals;r`columns)} each todo;
note[`steps;steps];
{[s] say "compact ",string[s`domain],": ",string[s`entries]," -> ",string[s`after]," entries, ",string[s`columns]," column(s) re-enumerated"} each steps;
if[not applying; note[`status;"planned"]; emit[]; exit 0];
if[0=count todo; note[`status;"applied"]; emit[]; exit 0];

load_lock[];
taken:@[{[r] .qetl.io.exclusive_take[r;0D;.z.i]; 1b};root;{[e] e}];
if[not 1b~taken; refuse "the HDB write lock is held - ",taken];
.z.exit:{[code] @[.qetl.io.exclusive_give[;.z.i];root;{[e] -2 "hdb_sym: ",e}];};

/ 1. the domains copied beside the root
backup:hsym `$root_text,".sym-backup-",ssr[ssr[string .z.p;".";""];":";""];
system "mkdir -p ",1_string backup;
{[r] system "cp ",(r`file)," ",(1_string backup),"/"} each todo;
note[`backup;1_string backup];

/ The parameters a column file was compressed with, () when it was not.
compression:{[f] c:@[-21!;f;{[e] ()!()}]; $[count c; c`logicalBlockSize`algorithm`zipLevel; ()]}

/ Write one column re-enumerated beside its live file: positions mapped, enumerated against the new domain (bound to its
/ name while written), its attribute and compression as before. Returns the moves it needs, (side;live) for the file and the
/ # and ## companions a nested column is written with.
rewrite:{[r;f;nested]
    dom:r`domain;
    old:get f;
    a:$[nested; `; attr old];
    m:r`map;
    dom set r`newvals;
    newcol:$[nested; {[dom;m;x] dom!`int$m "j"$x}[dom;m] each old; dom!`int$m "j"$old];
    if[not null a; newcol:a#newcol];
    z:compression f;
    $[count z; (side[f],z) set newcol; side[f] set newcol];
    {[f;sfx] (1_string[side f],sfx;(1_string f),sfx)}[f] each sfx where {[f;x] not ()~key hsym `$(1_string side f),x}[f] each sfx:("";"#";"##")}

/ 2. every column re-enumerated, and each new domain, beside its live file
moves:();
i:0;
cs:select from cols_ where domain in todo`domain;
while[i<count cs;
    r:first todo where (todo`domain)=cs[`domain] i;
    moves,:@[{[a] rewrite . a};(r;cs[`file] i;cs[`nested] i);{[e] fail "writing a column: ",e}];
    i+:1];
{[r] f:` sv root,r`domain; side[f] set r`newvals} each todo;
dom_moves:{[r] f:` sv root,r`domain; (1_string side f;1_string f)} each todo;

/ 3. the journal, every move it takes, the domains last
@[{journal 0: enlist .j.j enlist[`moves]!enlist x};moves,dom_moves;{[e] fail "writing the journal: ",e}];
note[`journal;1_string journal];

/ 4. the moves, then the journal goes
n:@[finish_journal;::;{[e] fail "moving the files: ",e}];
note[`status;"applied"];
note[`moved;n];
say "compacted: ",string[n]," file(s) moved; the old domain(s) are in ",1_string backup;
emit[];
exit 0
