/ sym.q - check and compact an HDB's enumeration domains: its sym file and any other (#3494, #3498).
/ .
/ Run as:
/   q scripts/hdb/sym.q -hdb DIR [-wdb DIR | -no_wdb] [-compact] [-apply] [-planned SPEC] [-json] -q
/ .
/ An enumerated column holds positions into a domain file at the HDB's root - `sym`, usually - and a
/ domain is only ever appended to, so a position, once given, names one symbol for good. Nothing else
/ in kdb+ or this tree looks after the domain: dbmaint changes columns, .Q.chk adds empty tables. So:
/ .
/ WHAT IT SEES. A compaction changes a domain's positions, so every column enumerated against it must be
/ seen and rewritten, and one it cannot see is scrambled. It walks everything that can be enumerated:
/   - every partition (a date, a month, a year or an int) of the root, or of each segment par.txt names;
/   - every splayed table at the root, and every flat table file there (counted, never rewritten);
/   - every column of every table, nested ones too, grouped by the domain each names.
/ and it REFUSES, before changing anything, whatever it cannot see or cannot read - a PROBLEM when the HDB
/ itself is not whole, a BLOCKER when the question is only whether this tool can see enough:
/   problems  a par.txt segment that does not exist or cannot be listed; a table whose .d or a column file
/             cannot be read by this q (a nested column on PeachQ, say: it is never "not enumerated");
/             staging (<root>.staging) holding a table a killed write left in `old` or `new`; a domain file
/             missing or not a symbol list; a position past a domain's end; a compaction stopped part way.
/   blockers  a flat table enumerated against a domain (counted, but this tool rewrites splayed tables
/             only); a directory it cannot classify (not a partition, a table, or a segment);
/             an unfinished offline compression, or a copy in <root>.staging/quarantine, enumerated against this domain;
/             and the WDB.
/ THE WDB. A running WDB enumerates its intraday splays against this HDB's sym file and keeps them in its
/ own save directory, OUTSIDE the root: this tool cannot see them, and a compaction would turn their symbols
/ into other symbols, which end of day then moves into the HDB. Nothing else outside the root is seen either.
/ So the rule, the smallest honest one: the caller names the WDB save directory (-wdb DIR) or says there is
/ none (-no_wdb); a directory that holds anything is refused, and so is a compaction told neither. `uqs data
/ sym` names this runtime's own. Whatever else could enumerate against the domain, a second process saving
/ into the root's sym from elsewhere say, is a writer, and the hold below stops it.
/ .
/ CHECK (the default; reads only). Per domain: its entries and bytes, the entries some column uses and the
/ share none does, duplicate symbols; then the problems, and the blockers - what a compaction would refuse
/ that is not a defect of the HDB. Exit 1 when there is a problem.
/ .
/ COMPACT (-compact): a domain some column names that holds what no column uses, or a symbol twice, is rewritten to hold each
/ used symbol once, in the order it first held them - so a column's order by its enumeration is
/ unchanged, and p# and s# stay true - and every column enumerated against it is re-enumerated. Without
/ -apply it is the plan alone, and writes nothing. Any problem or blocker refuses it: a broken HDB is
/ never compacted. With -apply:
/   0. the HDB is held exclusively (io_hdb_claims.q) BEFORE anything is scanned, and kept until the run ends:
/      the columns and the domain are read under the hold, so no write lands between the scan and the rewrite;
/   1. each domain file is copied beside the root, to <root>.sym-backup-<timestamp>/;
/   2. every re-enumerated column and each new domain is written BESIDE its live file (<file>.uqf-symnew,
/      its attribute and compression as before), then read back and decoded: it must give the symbols the live
/      column does. Nothing live is changed;
/   3. the journal, <root>.sym-compact.json, records every file to move, with a checksum of its live file and
/      of its side file, by paths relative to the root: a copied or moved HDB's journal is finished where it is;
/   4. each side file is renamed over its live file, the domains last; then everything is read again - every
/      problem refused, every compacted domain without an unused entry or a duplicate - and only then the
/      journal is removed and the run is "applied".
/ -planned SPEC is what the caller confirmed (`uqs data sym compact` passes the plan it showed): the plan the
/ scan under the hold gives must equal it, or nothing is written.
/ .
/ A STOPPED RUN. A run stopped in step 4 left the journal. While it exists EVERY writer is refused - a claim, an
/ exclusive take, the sym mutex (.qetl.io.compaction_refusal) - so nothing writes to a half-renamed root. The
/ next -compact -apply finishes it, and nothing else: it first checks every file against the journal - a side
/ file still the one made, a live file still the one it was made from, or already the renamed side file - and
/ refuses, moving nothing, when anything changed since the plan. A run stopped before the journal changed
/ nothing live; its side files are swept by the next.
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
/ a trailing slash would put the backup (root,".sym-backup-...") inside the root (H6)
root_text:{while[(1<count x) and "/"=last x; x:-1_x]; x} " " sv opts`hdb;
root:hsym `$root_text;
if[()~key root; refuse root_text," does not exist"];
if[-11h=type key root; refuse root_text," is a file, not an HDB directory"];
note[`hdb;root_text];

/ The lock protocol, which needs nothing else of the tree (as hdb/lock.q loads it).
/ Load a q file. `\l` refuses a path holding a space ('nyi), so q changes into the file's directory,
/ loads it by name and changes back (as hdb/sort_order.q does); only a file name with a space is refused.
load_file:{[f]
    i:last where "/"=f;
    if[null i; :system "l ",f];
    if[" " in name:(1+i)_f; '"cannot load ",f,": q's \\l refuses a file name holding a space"];
    here:system "cd";
    system "cd ",$[i=0; "/"; i#f];
    r:@[{[n] system "l ",n; ""};name;{[e] e}];
    system "cd ",here;
    if[count r; 'r];}
load_lock:{[] load_file each script_dir,/:("../../src/etl/core/backfill_state.q";"../../src/etl/core/io_hdb.q";"../../src/etl/core/io_hdb_staging.q";"../../src/etl/core/io_hdb_claims.q");}
load_lock[];
/ one shell word: a root may hold a space (#1168, #2187)
sh:{[s] .qetl.job.bounded.state.shell_word s}

/ ---------------------------------------------------------------- the hold

/ This process is the compaction: the one writer the root's journal does not stop (io_hdb_claims.q).
journal_path:.qetl.io.compaction_journal root;
journal:hsym `$journal_path;
interrupted:not ()~key journal;

hold:{[]
    .qetl.io.compacting,:`$journal_path;
    taken:@[{[r] .qetl.io.exclusive_take[r;0D;.z.i]; 1b};root;{[e] e}];
    if[not 1b~taken; refuse "the HDB write lock is held - ",taken];
    .z.exit:{[code] @[.qetl.io.exclusive_give[;.z.i];root;{[e] -2 "hdb_sym: ",e}];};}

/ Before anything is scanned, so the scan that decides what is unused is made under the hold.
if[compacting and applying; hold[]];

/ ---------------------------------------------------------------- the layout

/ What the scan found that is wrong with the HDB (problems) or that this tool cannot see (blockers).
scan_problems:()
scan_blockers:()
addp:{[s] `scan_problems set scan_problems,enlist s;}
addb:{[s] `scan_blockers set scan_blockers,enlist s;}

/ (1b; value) or (0b; the error text)
try_get:{[f] @[{(1b;get x)};f;{(0b;x)}]}

/ A directory's entries, without the hidden ones; a symbol list, or () when it cannot be listed.
visible:{[p]
    ns:key p;
    if[not 11h=type ns; :()];
    $[count ns; ns where not {[n] "."=first string n} each ns; ns]}

/ Is this a partition's name: a date, a month, a year or an int?
/ The coordinator's own rule, so this check and the one before a write look at the same partitions.
is_part:.qetl.io.is_partition

/ The directories holding the partitions: the root, or each segment par.txt names (a relative one read against the
/ root, as q reads it). One that does not exist or cannot be listed is a PROBLEM: its columns are unseen.
segments:{[]
    pt:` sv root,`par.txt;
    if[()~key pt; :enlist root];
    r:try_get_lines pt;
    if[not first r; addp "par.txt cannot be read: ",last r; :()];
    lns:trim last r;
    ls:lns where 0<count each lns;
    segs:{[s] hsym `$$["/"=first s; s; root_text,"/",s]} each ls;
    ok:{[s] k:key s; $[11h=type k; 1b; [addp "segment ",1_string[s]," named in par.txt does not exist or cannot be listed"; 0b]]} each segs;
    segs where ok}

try_get_lines:{[f] @[{(1b;read0 x)};f;{(0b;x)}]}

/ Is this directory one of the segments?
is_segment:{[segs;p] (norm 1_string p) in {[s] norm 1_string s} each segs}

/ A path without its trailing slash.
norm:{[s] $["/"=last s; -1_s; s]}

/ The domain a column's value names, ` when it is not enumerated: an enumeration's own, or a nested column's first
/ enumerated row's. A link (a foreign key, `ref!1 2 3) is enumerated against a TABLE, not a symbol file: its
/ positions are rows, a compaction never changes them, so it is not a sym-domain column (#3539).
dom_of:{[v]
    d1:{[x] $[(type x) within 20 76h; key x; `]};
    k:$[(type v) within 20 76h; key v;
      (type v) in 0 77h; [k:$[count v; d1 first v; `]; if[null[k] and 1<count v; ds:d1 each v; k:first ds where not null ds]; k];
      `];
    $[is_link k; `; k]}

/ Does this name a table rather than a domain file: a splayed or flat table at the root, or - when the root holds
/ no such entry - a table of some partition (not looked for in a par.txt segment)? A missing domain file stays missing (a problem) unless a table is there.
is_link:{[k]
    if[null k; :0b];
    f:` sv root,k;
    e:key f;
    if[11h=type e; :not ()~key ` sv f,`.d];
    / a file's third byte is its type: a symbol list is 0x0b, a flat table 0x62 (a keyed one 0x63) - read, not got
    if[not ()~e; :@[{[f] (first read1 (f;2;1)) in 0x6263};f;{[x] 0b}]];
    0<count where {[k;n] (is_part n) and not ()~key ` sv root,n,k}[k] each visible root}

/ The columns of one table, as rows (date; table; column; file; domain; nested; flat), each read as its file maps it.
/ A column that cannot be read is a problem, never "not enumerated".
table_rows:{[date;t;d]
    w:$[date=`root; "root table ",string t; "partition ",string[date]," ",string t];
    r:try_get ` sv d,`.d;
    if[not first r; addp w,": its .d cannot be read: ",last r; :()];
    cs:last r;
    if[not 11h=type cs; addp w,": its .d is not a list of column names"; :()];
    raze {[date;t;d;w;c]
        f:` sv d,c;
        v:try_get f;
        if[not first v; addp w,", column ",string[c]," cannot be read by this q: ",last v; :()];
        dom:dom_of last v;
        $[null dom; (); enlist (date;t;c;f;dom;(type last v) in 0 77h;0b)]}[date;t;d;w] each cs}

/ A flat table's columns, as rows (flat = 1b): counted against their domain, never rewritten.
flat_rows:{[n;f]
    r:try_get f;
    if[not first r; addb "the root's file ",string[n]," cannot be read by this q: ",last r,"; if it is not an HDB table, move it away"; :()];
    tb:last r;
    if[99h=type tb; addb "the root's file ",string[n]," is a keyed table: this tool cannot say what it is enumerated against"; :()];
    if[not 98h=type tb; :()];
    raze {[n;f;tb;c]
        v:tb c;
        dom:dom_of v;
        $[null dom; (); enlist (`root;n;c;f;dom;(type v) in 0 77h;1b)]}[n;f;tb] each cols tb}

/ The partitions of a directory.
parts_of:{[seg] ns:visible seg; $[count ns; ns where is_part each ns; ns]}

/ A segment other than the root holding a directory that is not a partition: not understood.
seg_strays:{[seg]
    {[seg;n] if[(11h=type key ` sv seg,n) and not is_part n;
        addb "segment ",1_string[seg]," holds ",string[n],", which is not a partition: this tool cannot say what it is enumerated against"]}[seg] each visible seg;}

/ Every table of one partition directory.
part_rows:{[seg;n]
    p:` sv seg,n;
    if[not 11h=type key p; addp "partition ",1_string[p]," cannot be listed"; :()];
    raze {[p;n;t]
        tp:` sv p,t;
        k:key tp;
        $[-11h=type k; ();
          not ()~key ` sv tp,`.d; table_rows[n;t;tp];
          [addb "partition ",string[n]," holds ",string[t],", a directory with no .d: this tool cannot say what it is enumerated against"; ()]]}[p;n] each visible p}

/ One entry of the root: a flat table file, a splayed table, a partition (when the root is itself the segment), or something
/ it cannot classify.
root_entry:{[segs;n]
    p:` sv root,n;
    k:key p;
    nm:string n;
    $[-11h=type k; $["." in nm; (); flat_rows[n;p]];
      not 11h=type k; [addp "the root's ",nm," cannot be listed"; ()];
      not ()~key ` sv p,`.d; table_rows[`root;n;p];
      is_segment[segs;p]; ();
      (is_part n) and root in segs; ();
      [addb "the root holds ",nm,", a directory that is not a partition, a table or a segment: this tool cannot say what it is enumerated against"; ()]]}

/ The tables the staging area holds from a killed write: `old` is the only copy of a partition when its writer died
/ between the swap's two renames; `new` one that never reached its swap.
staged_tables:{[kind]
    kp:hsym `$(.qetl.io.staging root),"/",string kind;
    ds:key kp;
    if[not 11h=type ds; :()];
    raze {[kp;kind;d]
        ts:key ` sv kp,d;
        $[11h=type ts; {[kind;d;t] string[kind],"/",string[d],"/",string t}[kind;d] each ts; ()]}[kp;kind] each ds}

/ Whether a path is a file, a directory holding one at any depth, or a directory that cannot be listed.
holds_file:{[p]
    k:key p;
    $[-11h=type k; 1b; not 11h=type k; 1b; any 0b,holds_file each ` sv/: p,/:k]}

/ The copies the staging area keeps in quarantine (<date>/<table>.late.<ts>, .torn, .compress.<ts>, .replayed.<ts>, or the table's own
/ name), whole or not: each is enumerated against the present domain, and is kept so its rows can be put back.
quarantined_copies:{[]
    q:hsym `$(.qetl.io.staging root),"/quarantine";
    raze {[q;d]
        dp:` sv q,d;
        if[not 11h=type key dp; :enlist string d];
        ts:visible dp;
        {[d;t] string[d],"/",string t}[d] each ts where holds_file each {[dp;t] ` sv dp,t}[dp] each ts}[q] each visible q}

/ Whether a WDB save directory entry holds a row: a splay (.d) whose first column is not empty, any file that is not
/ part of one, or a directory holding either.
wdb_held:{[p]
    k:key p;
    if[not 11h=type k; :1b];
    if[`.d in k; c:get ` sv p,`.d; :$[count c; 0<count get ` sv p,first c; 0b]];
    any wdb_held each ` sv/: p,/:visible p}

/ The WDB save directory (-wdb), or that there is none (-no_wdb). Anything it holds is a symbol this tool cannot rewrite.
wdb_blockers:{[]
    if[`no_wdb in key opts; :()];
    if[not `wdb in key opts;
        addb "the WDB save directory is not named: a running WDB keeps today's splays, enumerated against this domain, outside the root, where this tool cannot see them - name it (uqs: --wdb DIR; q: -wdb DIR) or say there is none (uqs: --no-wdb; q: -no_wdb)";
        :()];
    w:" " sv opts`wdb;
    k:key hsym `$w;
    if[()~k; addb "the WDB save directory ",w,": no such directory - a typo would clear this blocker with the real WDB's splays still enumerated against this domain (say there is none with uqs: --no-wdb; q: -no_wdb)"; :()];
    if[-11h=type k; addb "the WDB save directory ",w," is a file"; :()];
    / only what holds a row: TorQ's end of day and the WDB's start-up write an empty splay of every table there at
    / once, which references no symbol, and neither remedy below would ever clear it
    n:sum 0b,wdb_held each {[w;e] ` sv w,e}[hsym `$w] each visible hsym `$w;
    if[n; addb "the WDB save directory ",w," holds ",string[n]," entr",$[n=1;"y";"ies"],": they are enumerated against this domain and a compaction would change what they read - end the day, or stop the WDB and save its rows down, first"];}

/ Every enumerated column of the HDB: a table of date, table, column, file, domain, nested, flat. Sets scan_problems and
/ scan_blockers.
scan_hdb:{[]
    `scan_problems set ();
    `scan_blockers set ();
    segs:segments[];
    rows:raze {[seg] raze {[seg;n] part_rows[seg;n]}[seg] each parts_of seg} each segs;
    rows,:raze root_entry[segs] each visible root;
    seg_strays each segs where not segs~\:root;
    left:(staged_tables `old),staged_tables `new;
    if[count left;
        addp "the staging area ",(.qetl.io.staging root)," holds ",string[count left]," table(s) a killed write left (",(", " sv (3&count left)#left),$[3<count left; ", ..."; ""],
            "): the next write of each restores or discards it - run `uqs data check --apply`, or a backfill of that table, first"];
    cdir:(.qetl.io.staging root),"/compress";
    unfinished:$[()~key hsym `$cdir; (); {[x] x where 0<count each {[n] .qetl.io.compress_unfinished[root;"D"$10#n;`$11_n]} each x} string key hsym `$cdir];
    if[count unfinished;
        addb "an offline compression is unfinished (",(", " sv 3 sublist unfinished),"): its backup holds columns enumerated against the present domain, and a compaction would change what they read - put its originals back first"];
    kept:quarantined_copies[];
    if[count kept;
        addb "the staging area ",(.qetl.io.staging root)," keeps ",string[count kept]," cop",$[1=count kept;"y";"ies"]," in quarantine (",(", " sv (3&count kept)#kept),$[3<count kept; ", ..."; ""],
            "): enumerated against the present domain, and a compaction would change what they read - put the rows you want back into the HDB, then delete the copies under ",(.qetl.io.staging root),"/quarantine (moving them elsewhere does not help: they still need this domain)"];
    wdb_blockers[];
    if[0=count rows; rows:()];
    cs:flip `date`table`column`file`domain`nested`flat!$[count rows; flip rows; (`symbol$();`symbol$();`symbol$();`symbol$();`symbol$();`boolean$();`boolean$())];
    {[cs;t] addb "the root's flat table ",string[t]," is enumerated against ",(", " sv string exec distinct domain from cs where table=t,flat),": this tool rewrites splayed tables only"}[cs] each exec distinct table from cs where flat;
    cs}

/ A column's positions in its domain, as longs: what it holds, read without its domain.
positions:{[r]
    v:get r`file;
    if[r`flat; v:v r`column];
    $[r`nested; "j"$raze v; "j"$v]}

/ ---------------------------------------------------------------- the journal

side:{[f] hsym `$(1_string f),".uqf-symnew"}

/ The checksum and size of a file, as `cksum` prints them; "-" when it is not there.
fingerprint:{[f] $[()~key f; "-"; first system "cksum < ",sh 1_string f]}

/ One journal entry's state: `pending (the side file is the one made, the live file the one it was made from), `done
/ (renamed already: the live file is the side file), or why it is neither.
move_state:{[side;live;sfp;lfp]
    s:hsym `$side; lv:hsym `$live;
    $[not ()~key s;
        $[not sfp~fingerprint s; `side_changed;
          not lfp~fingerprint lv; `live_changed;
          `pending];
      sfp~fingerprint lv; `done;
      `live_changed]}

/ A file as the journal keeps it: relative to the root when it lies in it, so that a journal copied or moved with its HDB names
/ the files there and not the original's (`located` gives the path back). A par.txt segment elsewhere stays absolute.
journaled:{[p] n:1+count root_text; $[(root_text,"/")~n sublist p; n _ p; p]}
located:{[p] $["/"=first p; p; root_text,"/",p]}

/ The journal, its paths those of this HDB, or a refusal - moving nothing - when finishing it here would rename files of another
/ place: one an older version wrote names every file absolutely, and one with segments outside the root names those so. `root` is
/ where the HDB was; an older journal's is the directory of the domain file it moves last.
read_journal:{[]
    j:.j.k raze read0 journal;
    if[not all `side`live`sidefp`livefp`domains`columns in key j; refuse journal_path," was not written by this version of the tool, so it cannot be checked: remove it and the .uqf-symnew files only when no rename was made"];
    old:not `root in key j;
    was:$[old; "/" sv -1_"/" vs last j`live; j`root];
    there:not ()~key hsym `$was;
    here:.qetl.job.bounded.state.same_dir[was;root_text];
    if[old or there and any "/"=first each j`live;
        if[not here;
            refuse journal_path," lists files of the HDB at ",was," by their full paths",$[old; " (an older version wrote it)"; ""],", so finishing it here would rename files there, not in ",root_text,". Nothing was moved. ",
                $[there; "This HDB is a copy made part way: finish the compaction in ",was," (`uqs data sym compact --apply` there), then copy it again";
                  "The HDB was moved part way: put it back at ",was,", or make that path a link to ",root_text,", and run this again"]]];
    if[not here;
        / a par.txt that still names, by full path, segments of the place the journal was written in: the renames would be made here and
        / checked there. One that is gone (a move) is that too
        ls:trim $[()~key pt:` sv root,`par.txt; (); read0 pt];
        segs:ls where "/"=first each ls;
        bad:segs where {[was;s] (()~key hsym `$s) or (was,"/")~(1+count was) sublist .qetl.job.bounded.state.real_path s}[was] each segs;
        if[count bad; refuse "this HDB is a copy of the one at ",was,", or was moved from there, and its par.txt names ",first[bad],$[()~key hsym `$first bad; ", which is not there"; ", a segment of that HDB"],
            ". Nothing was moved. Name this HDB's own segments in ",(1_string pt)," (a path relative to the HDB holds in every copy) and run this again"]];
    $[old; j; @[j;`side`live;{located each x}]]}

/ Every file the journal lists, checked: its state, or a refusal - moving nothing - when any is neither pending nor done.
check_journal:{[j]
    states:move_state'[j`side;j`live;j`sidefp;j`livefp];
    bad:where not states in `pending`done;
    if[count bad;
        refuse "the HDB changed since the compaction was planned, so it will not be finished - nothing was moved: ",
            ("; " sv {[j;s;i] (j[`live] i),": ",string s i}[j;states] each (5&count bad)#bad),$[5<count bad; "; ..."; ""],
            ". Restore those files from before the compaction, or from the backup beside the root, then remove ",journal_path," and the .uqf-symnew files"];
    states}

/ Rename what the journal lists, each side file over its live file - those already moved are passed by - once every file has
/ been checked against it. @return how many were moved
finish_journal:{[]
    j:read_journal[];
    states:check_journal j;
    {[side;live;state] if[state=`pending; system "mv ",sh[side]," ",sh live]}'[j`side;j`live;states];
    count where states=`pending}

/ ---------------------------------------------------------------- check

/ Which of a domain's n entries the columns use, and the columns holding a position past its end.
/ @return (used flags; problems)
used_in:{[cs;n]
    used:n#0b;
    bad:();
    i:0;
    while[i<count cs;
        p:positions cs i;
        p:p where not null p;
        if[count p;
            if[(m:max p)>=n; bad,:enlist $[(cs[`date] i)=`root; "root table "; "partition ",string[cs[`date] i]," "],string[cs[`table] i],".",string[cs[`column] i]," holds position ",string[m],", past the end (",string[n]," entries)"];
            used[p where p<n]:1b];
        i+:1];
    (used;bad)}

/ One domain's report: its file, entries, bytes, used, duplicates and problems, and the old -> new positions a compaction gives. Every
/ report has the same keys, whether or not the domain can be read.
domain_report:{[cols_;dom]
    f:` sv root,dom;
    r:`domain`file`entries`bytes`used`unused`duplicates`columns`problems`oldvals`newvals`map!(dom;1_string f;0N;0N;0N;0N;0N;0;();`symbol$();`symbol$();`long$());
    cs:select from cols_ where domain=dom;
    r[`columns]:count cs;
    if[()~key f; :@[r;`problems;:;enlist "the domain file ",(1_string f)," is missing: ",string[count cs]," column(s) are enumerated against it"]];
    vals:@[get;f;{[e] `$()}];
    if[11h<>type vals; :@[r;`problems;:;enlist (1_string f)," is not a symbol list"]];
    n:count vals;
    r[`entries`bytes]:(n;hcount f);
    ub:used_in[cs;n];
    used:ub 0;
    bad:ub 1;
    keep:where used;
    newvals:distinct vals keep;
    r[`used`unused`duplicates`problems]:(count keep;n-count keep;(count keep)-count newvals;bad);
    r[`oldvals]:vals;
    r[`newvals]:newvals;
    r[`map]:@[n#-1;keep;:;newvals?vals keep];
    if[0<r`duplicates; attr_blockers[r`map;cs]];
    r}

/ A column whose attribute the new positions would not keep: merging the duplicates of a domain can put one symbol's
/ rows apart (`p#), out of order (`s#) or twice (`u#), and -apply would stop at the first such column, with the
/ backup already made (#3539). Refused when planned, as a blocker: the HDB itself is whole. A nested column is
/ written without an attribute.
/ @param m the old position -> new position map
/ @param cs the domain's columns, as scan_hdb gives them
attr_blockers:{[m;cs]
    cs:select from cs where not nested,not flat;
    {[m;c]
        a:attr get c`file;
        if[null a; :()];
        v:`int$m "j"$get c`file;
        r:.[{[a;v] a#v; 1b};(a;v);{[e] 0b}];
        if[not r; addb "column ",string[c`column]," of ",string[c`table]," on ",string[c`date]," has the `",string[a],
            "# attribute, which merging the duplicate symbols of ",string[c`domain]," would break: a compaction would stop on it"]}[m] each cs;}

/ The symbol-list files at the root: the domains, whether or not a column still names one. A file whose header says it holds a
/ symbol list (0xff010b), as dbmaint's symFiles reads it - a flat table (0x62) and a splayed table's directory are not.
/ @return the domain names
root_domains:{[]
    fs:key root;
    fs:fs where {[f] -11h=type key ` sv root,f} each fs;
    fs where {[f] 0xff010b~@[read1;(` sv root,f;0;3);{[e] 0x}]} each fs}

/ The whole read: (columns; per-domain reports; problems; blockers). Nothing in it depends on a journal.
analyze:{[]
    cols_:scan_hdb[];
    reps:domain_report[cols_] each distinct (cols_`domain),root_domains[];
    pr:scan_problems,raze {x`problems} each reps;
    (cols_;reps;pr;scan_blockers)}

/ The domains among doms that still hold an entry nobody uses or a symbol twice.
unclean:{[reps;doms]
    raze {[doms;r] $[((r`domain) in doms) and 0<(r`unused)+r`duplicates; enlist r`domain; `symbol$()]}[doms] each reps}

/ The plan's spec, as -planned is given it: "interrupted", or each step as domain:entries:after:columns.
spec_of:{[steps] $[0=count steps; "nothing"; "," sv {[s] ":" sv (string s`domain;string "j"$s`entries;string "j"$s`after;string "j"$s`columns)} each steps]}

/ -planned, checked: the plan found under the hold is the one the caller confirmed.
check_planned:{[spec]
    if[`planned in key opts;
        want:" " sv opts`planned;
        if[not want~spec; refuse "the HDB is not as it was when the plan was made - planned ",want,", now ",spec,"; nothing was written. Run the plan again"]]}

/ ---------------------------------------------------------------- finishing a stopped run

if[compacting and applying and interrupted;
    check_planned "interrupted";
    note[`journal;journal_path];
    j:read_journal[];
    n:@[finish_journal;::;{[e] fail "finishing the journal: ",e}];
    / read it all again, as a run that was not stopped does: every compacted domain whole before the journal goes
    a:analyze[];
    if[count a 2; fail "the re-check after the renames found: ",first a 2];
    stale:unclean[a 1;`$j`domains];
    if[count stale; fail "the re-check after the renames found a domain with entries nobody uses or twice: ",", " sv string stale];
    if[not (count a 0)="j"$j`columns; fail "the re-check after the renames found ",string[count a 0]," enumerated columns, the compaction began with ",string "j"$j`columns];
    hdel journal;
    .qetl.io.record_domain[root;""];
    note[`status;"applied"]; note[`finished;n]; emit[]; exit 0];

/ ---------------------------------------------------------------- check and plan

a:analyze[];
cols_:a 0; reps:a 1;
problems:a 2;
blockers:a 3;
if[interrupted; problems,:enlist "a compaction was stopped part way: ",journal_path," lists the renames left, and every writer waits for it - `uqs data sym compact --apply` finishes them"];
shown:{[r] `domain`file`entries`bytes`used`unused`duplicates`columns`problems#r} each reps;
note[`domains;shown];
note[`problems;problems];
note[`blockers;blockers];
{[r] say string[r`domain],": ",string[r`entries]," entries, ",string[r`used]," used, ",string[r`unused]," unused, ",string[r`duplicates]," duplicate(s), ",
    string[r`columns]," column(s)"} each shown;
{[p] say "  problem: ",p} each problems;
{[b] say "  a compaction would refuse: ",b} each blockers;

if[not compacting;
    note[`status;$[count problems; "problems"; "ok"]];
    emit[];
    exit $[count problems; 1; 0]];

/ ---------------------------------------------------------------- compact

/ A journal left by a stopped run, without -apply: finishing it is all -apply does.
if[interrupted;
    read_journal[];
    note[`status;"interrupted"]; note[`steps;()]; emit[]; exit 0];

if[count problems; refuse "the HDB has problems a compaction would carry into its new domain - ",first problems];
if[count blockers; refuse "this tool cannot see everything a compaction must change - ",first blockers];
/ A domain no column names is reported, not compacted: emptying it would drop symbols that a writer this tool cannot see
/ (a process holding the domain in memory, a root another HDB shares it with) still enumerates against.
todo:reps where ((0<{x`columns} each reps) and 0<{x`unused} each reps) or 0<{x`duplicates} each reps;
steps:{[r] `domain`entries`after`columns!(r`domain;r`entries;count r`newvals;r`columns)} each todo;
note[`steps;steps];
{[s] say "compact ",string[s`domain],": ",string[s`entries]," -> ",string[s`after]," entries, ",string[s`columns]," column(s) re-enumerated"} each steps;
if[not applying; note[`status;"planned"]; emit[]; exit 0];
check_planned spec_of steps;
if[0=count todo; note[`status;"applied"]; emit[]; exit 0];

/ What an earlier run stopped before its journal left: side files that were never moved.
system "find ",sh[root_text]," -name '*.uqf-symnew*' -exec rm -rf {} + 2>/dev/null; true";

/ 1. the domains copied beside the root
backup:hsym `$root_text,".sym-backup-",ssr[ssr[string .z.p;".";""];":";""];
system "mkdir -p ",sh 1_string backup;
{[r] system "cp ",sh[r`file]," ",sh[1_string backup],"/"} each todo;
note[`backup;1_string backup];

/ The parameters a column file was compressed with, () when it was not.
compression:{[f] c:@[-21!;f;{[e] ()!()}]; $[count c; c`logicalBlockSize`algorithm`zipLevel; ()]}

/ Write one column re-enumerated beside its live file: positions mapped, enumerated against the new domain (bound to its
/ name while written), its attribute and compression as before; then read the side file back, decoded through the new
/ domain, and require the symbols the live column decodes to through the old one. Returns the moves it needs, (side;live)
/ for the file and the # and ## companions a nested column is written with.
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
    back:get side f;
    was:{[v;x] v "j"$x}[r`oldvals];
    now:{[v;x] v "j"$x}[r`newvals];
    same:$[nested; (was raze old)~now raze back; (was old)~now back];
    if[not same; '"the re-enumerated column ",(1_string f)," does not decode to what the live one does"];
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
moves,:{[r] f:` sv root,r`domain; (1_string side f;1_string f)} each todo;

/ 3. the journal, every move it takes, the domains last, each side and live file's checksum
fps:@[{[ms] {[m] (fingerprint hsym `$m 0;fingerprint hsym `$m 1)} each ms};moves;{[e] fail "reading a file back: ",e}];
doc:`root`side`live`sidefp`livefp`domains`columns!(.qetl.job.bounded.state.real_path root_text;journaled each moves[;0];journaled each moves[;1];fps[;0];fps[;1];string todo`domain;count cols_);
@[{journal 0: enlist .j.j x};doc;{[e] fail "writing the journal: ",e}];
note[`journal;journal_path];

/ 4. the moves, the re-check, then the journal goes
n:@[finish_journal;::;{[e] fail "moving the files: ",e}];
b:analyze[];
stale:unclean[b 1;todo`domain];
if[count b 2; fail "the re-check after the renames found: ",first b 2];
if[count stale; fail "the re-check after the renames found a domain with entries nobody uses or twice: ",", " sv string stale];
if[not (count b 0)=count cols_; fail "the re-check after the renames found ",string[count b 0]," enumerated columns, the compaction began with ",string count cols_];
hdel journal;
/ the smaller sym file is what the next write finds, and has just been judged whole
.qetl.io.record_domain[root;""];
note[`status;"applied"];
note[`moved;n];
say "compacted: ",string[n]," file(s) moved; the old domain(s) are in ",1_string backup;
emit[];
exit 0
