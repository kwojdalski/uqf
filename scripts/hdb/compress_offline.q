/ compress_offline.q - the engine of `uqs data compress --offline`: compress an
/ HDB's partitions column by column, in this one q process, with no
/ housekeeping, no IPC and no reload.
/ .
/ Loaded by compress_offline_main.q, which runs it; a test loads it and replaces a
/ hook (.qcmpo.hook) to interrupt or disturb one step. Run from the repository
/ root: the lock modules are loaded by relative path, as lock.q does.
/ .
/ ONE COLUMN, IN ORDER (.qcmpo.column), and every step leaves an under-claim:
/   1  (the caller) stop file / stop time checked before the column
/   2  free space on the scratch and HDB filesystems: its size + the reserve
/   3  journal `started`, durably (temp file, fsync, rename): the source files'
/      size and mtime
/   4  the compressed copy, written into the scratch directory
/   5  the copy verified against the source: content, type, attribute, and -21!
/      saying the requested algorithm, block size and level
/   6  the source's size and mtime re-read: changed -> the column is abandoned
/      (copy deleted, state failed), the source never touched
/   7  the partition is still not the newest
/   8  journal `installing` BEFORE the first move; source -> backup, copy ->
/      live, per file; the installed files verified
/   9  journal `installed`, then the backups removed, then the journal entry
/ A column already at the target is skipped: that is how a rerun resumes.
/ .
/ THE POLICY (#3374) is managed compression's: scripts/torqconfig/compressionconfig.csv,
/ scoped by .qtorq.compress.scope and read per column by .qtorq.compress.policy_row
/ (scripts/processes/torq_compress_survey.q), so each column takes its own row's
/ algorithm, block size and level, unless --algo, --blocksize or --gzip-level replace
/ them for this run. A column is held - listed, never touched - when the policy leaves
/ it uncompressed (algorithm 0, whatever --algo says: a hold is why, an override only
/ how), when no row reaches it, or when its partition is younger than its minimum age:
/ the policy's, at least --older-than, as TorQ ages a partition (.z.D minus its date).
/ A run that names its days sets the policy's minimum age aside, as managed
/ compression does, and holds only what is younger than --older-than; one that names
/ none takes every partition but the newest, by age alone.
/ .
/ THE INSTALL IS NOT ATOMIC for a column of several files (a nested column is c,
/ c#): between the first move and the last the column is half converted, which is
/ why `installing` is journaled first. A run that finds `installing` refuses
/ (state recovery-required) and repairs nothing: the original is whole in the
/ backup, and the fix is a mv, named in the message.
/ .
/ THE JOURNAL is one JSON file per column under <scratch>/journal, each
/ rewritten by temp file + fsync + rename. Backups are removed as soon as their
/ column is journaled installed - the scratch holds one column at a time - and
/ then the entry itself: the journal holds only unfinished columns.
/ .
/ Output, on stdout: COLUMN|<json> as each column ends, then PLAN|<json> or RESULT|<json>.

\l src/etl/core/backfill_state.q
\l src/etl/core/lock_wait.q
\l src/etl/core/io_hdb.q
\l src/etl/core/io_hdb_claims.q
\l scripts/processes/torq_compress_survey.q
\l scripts/hdb/stop_signal.q

.qcmpo.sw:{[path] .qetl.job.bounded.state.shell_word path}
/ Test seam: each hook is called with the column's context dict, at the step it names.
.qcmpo.hook:`copied`installing`moved!3#enlist {[ctx] ::}
.qcmpo.fsyncpy:"none"
.qcmpo.halt:`
.qcmpo.rr:`$"recovery-required"
.qcmpo.reason:""
.qcmpo.rows:()

.qcmpo.hp:{[path] hsym `$path}
.qcmpo.say:{[tag;doc] -1 tag,"|",.j.j doc;}
.qcmpo.refuse:{[msg] -2 "compress_offline: ",msg; exit 1}
.qcmpo.try:{[f;a] .[{[g;b] (1b;g . b)};(f;a);{[e] (0b;e)}]}
.qcmpo.mv:{[src;dst] system "mv -f ",.qcmpo.sw[src]," ",.qcmpo.sw dst;}
/ Move a file to where there is none: 0b, both as they were, when one is there by then - ln never replaces, mv would. On a
/ filesystem with no hard links it is a mv after a look, with an instant between the two.
.qcmpo.place:{[src;dst]
    if[@[{[c] system c; 1b};"ln ",.qcmpo.sw[src]," ",.qcmpo.sw[dst]," 2>/dev/null";{[e] 0b}]; .qcmpo.rm src; :1b];
    if[.qcmpo.exists dst; :0b];
    .qcmpo.mv[src;dst]; 1b}
.qcmpo.rm:{[path] system "rm -rf ",.qcmpo.sw path;}
.qcmpo.mkdir:{[path] system "mkdir -p ",.qcmpo.sw path;}
/ removes `path` only when it is empty: the date directory a finished table's backup leaves behind (H7)
.qcmpo.rmdir_empty:{[path] system "rmdir ",.qcmpo.sw[path]," 2>/dev/null; true";}
.qcmpo.exists:{[path] not ()~key .qcmpo.hp path}
.qcmpo.mtime:{[path] first system "stat -c %.9Y ",.qcmpo.sw[path]," 2>/dev/null || stat -f %Fm ",.qcmpo.sw path}
.qcmpo.device:{[path] first system "stat -c %d ",.qcmpo.sw[path]," 2>/dev/null || stat -f %d ",.qcmpo.sw path}
/ The size on disk by stat, not hcount: q keeps what it mapped, so hcount reports a replaced file as it was.
.qcmpo.bytes:{[path] "J"$first system "stat -c %s ",.qcmpo.sw[path]," 2>/dev/null || stat -f %z ",.qcmpo.sw path}
.qcmpo.fingerprint:{[path] (string .qcmpo.bytes path),":",.qcmpo.mtime path}

/ Free bytes on the filesystem holding path: POSIX df's Available column, in KB.
.qcmpo.free_bytes:{[path] 1024*"J"$((" " vs last system "df -Pk ",.qcmpo.sw path) except enlist "") 3}

/ Flush a file or directory to disk through the Python that started this run, else
/ everything through sync(1): q cannot fsync.
.qcmpo.fsync:{[path]
    $[.qcmpo.fsyncpy~"none";
        system "sync";
        system .qcmpo.sw[.qcmpo.fsyncpy]," -I -c ",.qcmpo.sw["import os,sys;fd=os.open(sys.argv[1],os.O_RDONLY);os.fsync(fd);os.close(fd)"]," ",.qcmpo.sw path];}

/ Write text to path so that a reader sees all of it or none: temp file, fsync, rename, then the directory.
.qcmpo.atomic:{[path;text]
    tmp:path,".tmp";
    (.qcmpo.hp tmp) 0: enlist text;
    .qcmpo.fsync tmp;
    .qcmpo.mv[tmp;path];
    .qcmpo.fsync "/" sv -1_"/" vs path;}

/ The path of one directory from another, both absolute and without links: it holds where both were copied or moved together.
.qcmpo.relative:{[from;to]
    a:"/" vs from; b:"/" vs to; m:min count each (a;b);
    n:sum mins (m#a)~'m#b;
    "/" sv ((count[a]-n)#enlist ".."),n _ b}

/ ------------------------------------------------------------------ the HDB

/ The date partitions of a root, ascending. A name is one only when it round-trips as a date.
.qcmpo.partitions:{[root]
    k:string key root;
    ok:{[n] $[null d:"D"$n; 0b; n~string d]} each k;
    asc "D"$k where ok}

.qcmpo.tdir:{[root;d;tbl] (1_string root),"/",(string d),"/",string tbl}

/ The files of one column: c, and c# and c## when they exist.
.qcmpo.files:{[tdir;col]
    have:string key .qcmpo.hp tdir;
    names:(string col),/:("";"#";"##");
    names where names in have}

.qcmpo.header:{[tdir;f] -21!.qcmpo.hp tdir,"/",f}
.qcmpo.is_target:{[c;h] $[0=count h; 0b; (h[`algorithm]=c`alg) and (h[`logicalBlockSize]=c`blk) and $[2=c`alg; h[`zipLevel]=c`lvl; 1b]]}

/ What one column looks like now: its files, their bytes, whether any is a nested column's, and
/ whether every file already has the requested compression.
.qcmpo.info:{[c;tdir;col]
    fs:.qcmpo.files[tdir;col];
    if[0=count fs; :`files`bytes`nested`at_target!("";0;0b;0b)];
    heads:.qcmpo.header[tdir] each fs;
    at:.qcmpo.is_target[c] each heads;
    size:sum .qcmpo.bytes each tdir,/:"/",/:fs;
    `files`bytes`nested`at_target!("," sv fs;size;any fs like "*#";all at)}

/ ------------------------------------------------------------------ the policy

/ The algorithms q's `set` writes, by number, as the journal and the plan name them.
.qcmpo.algnames:1 2 3!`qipc`gzip`snappy

/ The policy's rows from its CSV, in .cmp's columns: refused unless it has them.
.qcmpo.read_policy:{[path]
    t:.[0:;(("SISIII";enlist ",");.qcmpo.hp path);{[path;e] .qcmpo.refuse "the compression policy ",path," cannot be read: ",e}[path]];
    want:`table`minage`column`calgo`cblocksize`clevel;
    if[not want~cols t; .qcmpo.refuse "the compression policy ",path," has columns ",(", " sv string cols t),", not ",", " sv string want];
    t}

/ c with one column's codec - alg, blk, lvl, algname - and `held`, why it is not to be
/ compressed ("" when it is): its policy row's, each field replaced by the run's own
/ --algo, --blocksize or --gzip-level when given.
.qcmpo.codec:{[c;d;tbl;col]
    r:.qtorq.compress.policy_row[c`policy;tbl;col];
    alg:`long$$[null c`ovalg; r`calgo; c`ovalg];
    blk:`long$$[null c`ovblk; r`cblocksize; c`ovblk];
    / a level is its algorithm's: a row moved to another algorithm has no level of its own, so takes
    / gzip's default 6 (0 would store, H1), or 0 for the others
    lvl:`long$$[not null c`ovlvl; c`ovlvl; (not null c`ovalg) and not alg=r`calgo; $[2=alg; 6; 0]; r`clevel];
    why:$[null r`minage; "no row of the compression policy reaches it";
        0=r`calgo; "the compression policy leaves it uncompressed (algorithm 0)";
        (.z.D-d)<r`minage; "its partition is younger than ",(string r`minage)," days, the least age this run compresses (the policy's minimum age, or --older-than)";
        ""];
    c,`alg`blk`lvl`algname`held!(alg;blk;lvl;$[count why; ""; string .qcmpo.algnames alg];why)}

.qcmpo.row:{[d;tbl;col;state;before;after;msg]
    `partition`table`column`state`bytes_before`bytes_after`error!(string d;string tbl;string col;state;before;after;msg)}

/ ------------------------------------------------------------------ the plan

.qcmpo.plan_row:{[d;tbl;col;i;state;cc]
    `partition`table`column`files`bytes`nested`at_target`state`algo`blocksize`level`why!(
        string d;string tbl;col;i`files;i`bytes;i`nested;i`at_target;state;cc`algname;cc`blk;cc`lvl;cc`held)}

/ A plan row as a run's row: what a column the run does not convert reports.
.qcmpo.as_row:{[r] .qcmpo.row["D"$r`partition;`$r`table;`$r`column;r`state;r`bytes;r`bytes;r`why]}

/ The columns of the selected partitions, read-only, one row each, as a table. Refuses a
/ range whose last day names the newest partition; a range with no last day (--from
/ alone, --older-than alone) leaves it out (CLIA3-2).
.qcmpo.plan:{[c]
    every:.qcmpo.partitions c`root;
    if[0=count every; '"no date partitions under ",1_string c`root];
    inside:{[c;d] (null[c`first] or d>=c`first) and null[c`last] or d<=c`last}[c] each every;
    sel:every where inside;
    named:not null c`last;
    if[(last every) in sel;
        if[named; '"the newest partition ",(string last every)," is never compressed: it is the one a writer may be writing - end the range before it"];
        sel:sel except last every];
    rows:raze .qcmpo.plan_day[c] each sel;
    `newest`rows!(string last every;rows)}

.qcmpo.plan_day:{[c;d] raze .qcmpo.plan_table[c;d] each c`tables}

/ The plan reads partitions no claim holds yet, so a writer's swap (two renames) can change a table under it. A plan is
/ taken again while the table's directory changed meanwhile or reads missing; a table whose directory kept changing
/ is listed as `changed`, never converted. Any error of a directory that held still is real and fails the run.
.qcmpo.plan_table:{[c;d;tbl]
    tdir:.qcmpo.tdir[c`root;d;tbl];
    / a table that is simply not there is not stamped or retried: only a writer's retired copy in the staging area, or a
    / date directory that cannot be listed (an error to report, not a table to wait for), says it may be changing
    day:.qcmpo.hp "/" sv -1_"/" vs tdir;
    if[@[{(()~key x 0) and (not ()~key x 1) and ()~key x 2};(.qcmpo.hp tdir,"/.d";day;.qcmpo.hp .qcmpo.retired[c;d;tbl]);{[e] 0b}];
        :.qcmpo.plan_once[c;d;tbl]];
    n:0;
    while[1b;
        s0:.qcmpo.stamp tdir;
        r:.[.qcmpo.plan_once;(c;d;tbl);{[e] e}];
        if[()~r; :r];
        e:10h=type r;
        held:s0~.qcmpo.stamp tdir;
        bad:$[e; 1b; any (r`state) in `missing`absent];
        if[held and not bad; :r];
        n+:1;
        if[n>=$[e; 30; $[held and all (r`state) in `absent; 2; 30]];
            / an error of a directory that held still is the real one - a date directory that cannot be entered, say - but one
            / that was away at both looks, in a day that can be listed, was between a writer's renames
            if[e and held and (0<count s0) or ()~@[key;day;{[e] ()}]; 'r];
            :$[held and not e; r; .qcmpo.changed_rows[c;d;tbl;r]]];
        system "sleep 0.01"]}

/ Where a writer's swap puts the table's live copy while it swaps in the new one (io_hdb_staging.q's `old`).
.qcmpo.retired:{[c;d;tbl] (1_string c`root),".staging/old/",(string d),"/",string tbl}

/ The identity of a table's directory - its inode and mtime - or "" when it is not there: a swap changes it.
.qcmpo.stamp:{[tdir] @[{first system "stat -c %i:%.9Y:%.9Z ",.qcmpo.sw[x]," 2>/dev/null || stat -f %i:%Fm:%Fc ",.qcmpo.sw[x]," 2>/dev/null"};tdir;{[e] ""}]}

/ The plan rows of a table a writer kept changing: one `changed` row, or each of the plan's columns re-labelled.
.qcmpo.changed_rows:{[c;d;tbl;r]
    msg:"a writer replaced it while the plan was read - left unchanged; run again to compress it";
    none:`files`bytes`nested`at_target!("";0;0b;0b);
    cc:`algname`blk`lvl`held!("";0;0;msg);
    $[10h=type r; enlist .qcmpo.plan_row[d;tbl;"";none;`changed;cc]; update state:`changed, why:(count r)#enlist msg from r]}

/ One table's plan rows, read once.
.qcmpo.plan_once:{[c;d;tbl]
    tdir:.qcmpo.tdir[c`root;d;tbl];
    none:`files`bytes`nested`at_target!("";0;0b;0b);
    if[()~key .qcmpo.hp tdir,"/.d"; :enlist .qcmpo.plan_row[d;tbl;"";none;`absent;`algname`blk`lvl`held!("";0;0;"")]];
    names:get .qcmpo.hp tdir,"/.d";
    raze {[c;d;tbl;tdir;col]
        cc:.qcmpo.codec[c;d;tbl;col];
        i:.qcmpo.info[cc;tdir;col];
        enlist .qcmpo.plan_row[d;tbl;string col;i;$[0=count i`files;`missing;count cc`held;`held;i`at_target;`skipped;`todo];cc]}[c;d;tbl;tdir] each names}

/ ------------------------------------------------------------------ the journal

.qcmpo.jdir:{[c] (c`scratch),"/journal"}
.qcmpo.jpath:{[c;d;tbl;col] (.qcmpo.jdir c),"/",(string tbl),".",(string d),".",string[col],".json"}
.qcmpo.entries:{[c]
    dir:.qcmpo.jdir c;
    names:string key .qcmpo.hp dir;
    names:names where names like "*.json";
    {[dir;n] .j.k raze read0 .qcmpo.hp dir,"/",n}[dir] each names}
.qcmpo.journal:{[c;d;tbl;col;fields]
    .qcmpo.mkdir .qcmpo.jdir c;
    base:`table`partition`column`algo`blocksize`level!(string tbl;string d;string col;c`algname;c`blk;c`lvl);
    stamp:(enlist `at)!enlist string .z.p;
    .qcmpo.atomic[.qcmpo.jpath[c;d;tbl;col];.j.j (base,fields),stamp];}

/ An interrupted install, as a rerun is told of it: each file's live and backup path, and the one
/ fix that is always right - the original is whole in its backup.
.qcmpo.recovery:{[c;e]
    d:"D"$e`partition;
    live:(.qcmpo.tdir[c`root;d;`$e`table]),"/";
    bak:(c`scratch),"/backup/",(e`partition),"/",(e`table),"/";
    one:{[l;b;f] `live`backup`backup_present!(l,f;b,f;.qcmpo.exists b,f)}[live;bak];
    `table`partition`column`journal`files!(e`table;e`partition;e`column;.qcmpo.jpath[c;d;`$e`table;`$e`column];one each "," vs e`files)}

.qcmpo.interrupted:{[c] es:.qcmpo.entries c; .qcmpo.recovery[c] each es where {[e] "installing"~e`state} each es}

/ ------------------------------------------------------------------ one column

/ The type of a column as read back, a mapped nested column being 77 whichever way it is shown: KDB-X reads a nested file as 77 plain or compressed,
/ PeachQ as 87 plain and 77 compressed, the same values in the same layout (#3531).
.qcmpo.ty:{[x] t:type x; $[t within 77 97h; 77h; t]}

.qcmpo.verify_copy:{[c;col;fs;v]
    work:(c`scratch),"/work";
    made:string key .qcmpo.hp work;
    if[not (asc made)~asc fs; '"the copy's files (",(", " sv made),") are not the source's (",(", " sv fs),")"];
    w:get .qcmpo.hp work,"/",string col;
    if[not .qcmpo.ty[w]=.qcmpo.ty v; '"the copy's type is ",string[type w]," not ",string type v];
    if[not attr[w]=attr v; '"the copy's attribute is ",string[attr w]," not ",string attr v];
    if[not w~v; '"the copy's content differs from the source"];
    {[c;work;f]
        h:.qcmpo.header[work;f];
        if[not .qcmpo.is_target[c;h]; '"the copy file ",f," does not report the requested algorithm, block size and level"]}[c;work] each fs;
    1b}

.qcmpo.write_copy:{[c;col;v]
    work:(c`scratch),"/work";
    .qcmpo.rm work; .qcmpo.mkdir work;
    (.qcmpo.hp work,"/",string col;c`blk;c`alg;c`lvl) set v;
    .qcmpo.fsync each work,/:"/",/:string key .qcmpo.hp work;
    1b}

/ What install throws when the source changed under it and is back in place: nothing is left to recover.
.qcmpo.changed:"the source changed as it was being replaced: it was put back as it is, and is not compressed"

/ Put a column's files back from the backup. A file another process began in their place holds its rows alone: they are
/ added to the column. A nested column's two files cannot be joined so, and are left for a person, as an install that died is.
/ @throws error naming both when the rows cannot be added
.qcmpo.put_back:{[c;tdir;bdir;fs]
    begun:fs where .qcmpo.exists each tdir,/:"/",/:fs;
    aside:(c`scratch),"/begun";
    if[count begun;
        if[1<count fs; '"another process wrote to the column during the install - before you put the backup back, append the live file's rows to it; live ",tdir,", backup ",bdir];
        / it is one write, over by the time this looks again
        system "sleep 0.2"; .qcmpo.rm aside; .qcmpo.mv[tdir,"/",first fs;aside]];
    if[not all {[tdir;bdir;f] .qcmpo.place[bdir,"/",f;tdir,"/",f]}[tdir;bdir] each fs;
        '"another process keeps writing to the column - before you put the backup back, append the live file's rows",$[count begun; " and those of ",aside; ""]," to it; live ",tdir,", backup ",bdir];
    if[count begun; .[.qcmpo.hp tdir,"/",first fs;();,;{x til count x} get .qcmpo.hp aside]; .qcmpo.rm aside];}

.qcmpo.install:{[c;d;tbl;col;fs;v]
    tdir:.qcmpo.tdir[c`root;d;tbl];
    bdir:(c`scratch),"/backup/",(string d),"/",string tbl;
    work:(c`scratch),"/work";
    .qcmpo.mkdir bdir;
    {[tdir;bdir;f] .qcmpo.mv[tdir,"/",f;bdir,"/",f]}[tdir;bdir] each fs;
    .qcmpo.hook[`moved] c;
    / A writer that takes no claim may have appended since the source was last compared: where it is now nobody opens it by
    / its path, so it is compared again and put back if it changed. One that finds no file here makes one of its own, which
    / is never written over (place): the source is put back, with those rows added.
    moved:c[`prints]~.qcmpo.fingerprint each bdir,/:"/",/:fs;
    if[moved; moved:all {[tdir;work;f] .qcmpo.place[work,"/",f;tdir,"/",f]}[tdir;work] each fs];
    if[not moved; .qcmpo.put_back[c;tdir;bdir;fs]; '.qcmpo.changed];
    .qcmpo.fsync tdir;
    w:get .qcmpo.hp tdir,"/",string col;
    / rows another process has appended since are after ours, and its append took the attribute off
    more:count[w]>count v;
    if[not ($[more; count[v]#w; w]~v) and (.qcmpo.ty[w]=.qcmpo.ty v) and more or attr[w]=attr v; '"the installed column differs from the source"];
    {[c;tdir;f] if[not .qcmpo.is_target[c;.qcmpo.header[tdir;f]]; '"the installed file ",f," does not report the requested compression"]}[c;tdir] each fs;
    1b}

.qcmpo.copy_and_check:{[c;col;tdir;fs]
    v:get .qcmpo.hp tdir,"/",string col;
    .qcmpo.write_copy[c;col;v];
    .qcmpo.hook[`copied] c;
    .qcmpo.verify_copy[c;col;fs;v];
    v}

/ Why a column cannot be started - too little free space on either filesystem, or a scratch that is not
/ the HDB's, so the install would copy - or "".
.qcmpo.preflight:{[c;tdir;size]
    need:size+c`reserve;
    short:.qcmpo.short[c`scratch;need],.qcmpo.short[tdir;need];
    if[count short; :short];
    $[.qcmpo.device[c`scratch]~.qcmpo.device tdir; ""; "the scratch directory is not on the HDB's filesystem: the install would copy, not rename"]}

.qcmpo.short:{[p;n] $[n>free:.qcmpo.free_bytes p; "not enough free space on ",p,": ",(string n)," bytes needed (the column and --reserve-bytes), ",(string free)," free"; ""]}

/ Whether the source moved while its copy was made: "" or the reason to abandon the column, source untouched.
.qcmpo.stale:{[c;d;tdir;fs;prints]
    if[not prints~.qcmpo.fingerprint each tdir,/:"/",/:fs; :"the source changed while the copy was made (size or mtime): it was not touched"];
    if[not d<last .qcmpo.partitions c`root; :"the partition is the newest now: it was not touched"];
    ""}

/ One column's row, in its own codec (.qcmpo.codec); its state is converted, skipped, held,
/ failed or recovery-required.
.qcmpo.column:{[c;d;tbl;col]
    c:.qcmpo.codec[c;d;tbl;col];
    tdir:.qcmpo.tdir[c`root;d;tbl];
    ctx:c,`partition`table`column!(d;tbl;col);
    info:.qcmpo.info[c;tdir;col];
    size:info`bytes;
    fs:"," vs info`files;
    if[0=count info`files; :.qcmpo.row[d;tbl;col;`failed;0;0;"the column has no file in the partition"]];
    if[count c`held; :.qcmpo.row[d;tbl;col;`held;size;size;c`held]];
    if[info`at_target; :.qcmpo.row[d;tbl;col;`skipped;size;size;""]];
    bad:.qcmpo.preflight[c;tdir;size];
    if[count bad; :.qcmpo.row[d;tbl;col;`failed;size;size;bad]];
    prints:.qcmpo.fingerprint each tdir,/:"/",/:fs;
    .qcmpo.journal[c;d;tbl;col;`state`files`fingerprints!("started";info`files;"," sv prints)];
    pre:.qcmpo.try[.qcmpo.copy_and_check[ctx;col;tdir];enlist fs];
    why:$[first pre; .qcmpo.stale[c;d;tdir;fs;prints]; last pre];
    if[count why;
        .qcmpo.rm (c`scratch),"/work";
        .qcmpo.journal[c;d;tbl;col;`state`error!("failed";why)];
        :.qcmpo.row[d;tbl;col;`failed;size;size;why]];
    .qcmpo.swap[ctx;info;prints;last pre]}

/ Journal `installing`, swap the verified copy in, journal `installed`: the row of a column that got this far.
.qcmpo.swap:{[ctx;info;prints;v]
    d:ctx`partition; tbl:ctx`table; col:ctx`column;
    tdir:.qcmpo.tdir[ctx`root;d;tbl];
    fs:"," vs info`files;
    .qcmpo.journal[ctx;d;tbl;col;`state`files`fingerprints!("installing";info`files;"," sv prints)];
    / the HDB's writers cannot see this scratch: the staging area beside the root names the journal (io_hdb_staging.q, quarantine_incomplete)
    mk:.qetl.io.compress_marker[ctx`root;d;tbl];
    .qcmpo.mkdir "/" sv -1_"/" vs mk;
    j:.qcmpo.jpath[ctx;d;tbl;col]; at:.qetl.job.bounded.state.real_path 1_string ctx`root;
    .qcmpo.atomic[mk;"\n" sv (j;at;.qcmpo.relative[at;.qetl.job.bounded.state.real_path .qcmpo.jdir ctx],"/",last "/" vs j)];
    .qcmpo.hook[`installing] ctx;
    done:.qcmpo.try[.qcmpo.install[ctx,enlist[`prints]!enlist prints;d;tbl;col;fs];enlist v];
    if[done~(0b;.qcmpo.changed);
        .qcmpo.journal[ctx;d;tbl;col;`state`error!("failed";last done)];
        .qcmpo.rm mk;
        .qcmpo.rm (ctx`scratch),"/work";
        :.qcmpo.row[d;tbl;col;`failed;info`bytes;info`bytes;last done]];
    if[not first done; :.qcmpo.row[d;tbl;col;.qcmpo.rr;info`bytes;0;last done]];
    after:.qcmpo.info[ctx;tdir;col];
    / journal `installed` FIRST, the marker last: a marker gone while the entry still says `installing` lets a writer in over a partition whose
    / recovery text puts the old rows back (a kill, or a full disk, between the two). compress_pending drops a marker whose entry says installed.
    .qcmpo.journal[ctx;d;tbl;col;`state`files`bytes_before`bytes_after!("installed";info`files;info`bytes;after`bytes)];
    .qcmpo.rm mk;
    .qcmpo.rm (ctx`scratch),"/backup/",(string d),"/",string tbl;
    .qcmpo.rmdir_empty (ctx`scratch),"/backup/",string d;
    .qcmpo.rm (ctx`scratch),"/work";
    / a finished column's entry is dropped: the journal holds only unfinished work, so
    / it no longer grows by a file per column for ever, read whole by every run (OPSSCR3-10)
    .qcmpo.rm .qcmpo.jpath[ctx;d;tbl;col];
    .qcmpo.row[d;tbl;col;`converted;info`bytes;after`bytes;""]}

/ ------------------------------------------------------------------ the run

/ Why the run should stop before the next column: uqs was signalled or is gone (stop_signal.q), the stop file exists, or the stop time has come. "" otherwise.
.qcmpo.stop_reason:{[c]
    if[count why:.qstop.reason[]; :why];
    if[count c`stopfile; if[.qcmpo.exists c`stopfile; :"the stop file ",(c`stopfile)," exists"]];
    if[not null c`stopat; if[.z.p>=c`stopat; :"the stop time has passed"]];
    ""}

.qcmpo.record:{[row] .qcmpo.rows,:enlist row; .qcmpo.say["COLUMN";row];}

/ Run the columns of one table in one partition; each row goes to .qcmpo.rows. Called holding the claim.
.qcmpo.group:{[c;d;tbl;colnames]
    {[c;d;tbl;col]
        why:$[null .qcmpo.halt; .qcmpo.stop_reason c; ""];
        if[count why; .qcmpo.halt:`stopped; .qcmpo.reason:why];
        row:$[null .qcmpo.halt; .qcmpo.column[c;d;tbl;col]; .qcmpo.row[d;tbl;col;$[.qcmpo.halt=`stopped;`stopped;`pending];0;0;""]];
        if[row[`state] in (`failed;.qcmpo.rr); .qcmpo.halt:row`state; .qcmpo.reason:row`error];
        .qcmpo.record row}[c;d;tbl] each colnames;
    1b}

/ One (partition;table) of the plan, claimed as table/partition for as long as it takes.
.qcmpo.run_group:{[c;g]
    d:"D"$g 0; tbl:`$g 1;
    res:`$(g 1),"/",g 0;
    mine:.qcmpo.mine g;
    colnames:`$(mine where mine[`state] in `todo`skipped)`column;
    r:.qcmpo.try[{[c;res;d;tbl;colnames] .qetl.io.claimed[c`root;res;.qcmpo.group;(c;d;tbl;colnames)]}[c;res;d;tbl];enlist colnames];
    if[not first r;
        .qcmpo.halt:`failed; .qcmpo.reason:last r;
        .qcmpo.record each {[d;tbl;msg;col] .qcmpo.row[d;tbl;col;`failed;0;0;msg]}[d;tbl;last r] each colnames];
    .qcmpo.record each .qcmpo.as_row each mine where mine[`state] in `held`changed;}

/ The tiny write that proves a codec before anything is touched: gzip, qipc etc. may be absent from a q build.
/ Also whether this q lays a nested column out as KX does (c and c#): PeachQ before v0.94 wrote c alone, and is then refused.
.qcmpo.probe:{[c]
    dir:(c`scratch),"/probe";
    .qcmpo.rm dir; .qcmpo.mkdir dir;
    v:`float$til 64;
    r:.qcmpo.try[{[c;dir;v]
        (.qcmpo.hp dir,"/p";c`blk;c`alg;c`lvl) set v;
        if[not .qcmpo.is_target[c;.qcmpo.header[dir;"p"]]; '"the probe file does not report the requested compression"];
        if[not v~get .qcmpo.hp dir,"/p"; '"the probe file reads back differently"]}[c;dir];enlist v];
    if[not first r; .qcmpo.rm dir; .qcmpo.refuse "the ",(c`algname)," codec cannot be written by this q: ",200#last r];
    n:.qcmpo.try[{[c;dir] (.qcmpo.hp dir,"/n";c`blk;c`alg;c`lvl) set (enlist "a";"bc"); all (enlist["n"];"n#") in string key .qcmpo.hp dir};(c;dir)];
    .qcmpo.rm dir;
    (first n) and last n}

/ Compress the plan's columns. Returns the run's document.
.qcmpo.apply:{[c]
    p:.qcmpo.plan c;
    stuck:.qcmpo.interrupted c;
    if[count stuck; :`state`reason`rows`interrupted!(.qcmpo.rr;"an earlier run's install was interrupted";();stuck)];
    plan_all:p`rows;
    / a range holding no partition has nothing to compress: an empty, completed run, as its plan is empty (OPSSCR-6)
    if[0=count plan_all; :.qcmpo.finish[]];
    broken:plan_all where plan_all[`state]=`missing;
    if[count broken; .qcmpo.refuse "a column in .d has no file: ",", " sv {[r] (r`table),"/",(r`partition),"/",r`column} each broken];
    / each codec the run will write is proven first; none to write, nothing to prove
    todo:plan_all where plan_all[`state]=`todo;
    codecs:distinct {[r] (r`algo;r`blocksize;r`level)} each todo;
    nested_ok:all {[c;k] .qcmpo.probe c,`algname`alg`blk`lvl!(k 0;(`qipc`gzip`snappy!1 2 3) `$k 0;k 1;k 2)}[c] each codecs;
    .qcmpo.plan_rows::plan_all;
    wantnested:plan_all where (plan_all[`state]=`todo) and plan_all`nested;
    if[(count wantnested) and not nested_ok;
        .qcmpo.refuse "nested columns cannot be written in KX's layout by this q (they would not read back on KDB-X): ",", " sv {[r] (r`table),"/",(r`partition),"/",r`column} each wantnested];
    groups:distinct flip (plan_all`partition;plan_all`table);
    .qcmpo.run_one[c] each groups;
    .qcmpo.finish[]}

/ The plan's rows of one (partition;table) group.
.qcmpo.mine:{[g] r:.qcmpo.plan_rows; r where (r[`partition]~\:g 0) and r[`table]~\:g 1}

/ A group with nothing to convert is recorded as the plan found it; one with columns is run under its claim.
.qcmpo.run_one:{[c;g]
    mine:.qcmpo.mine g;
    $[any mine[`state]=`todo;
        .qcmpo.run_group[c;g];
        .qcmpo.record each .qcmpo.as_row each mine];}

.qcmpo.finish:{[]
    states:$[count .qcmpo.rows; .qcmpo.rows`state; `symbol$()];
    state:$[.qcmpo.rr in states; .qcmpo.rr; `failed in states; `failed; not null .qcmpo.halt; .qcmpo.halt; `completed];
    `state`reason`rows`interrupted!(state;.qcmpo.reason;.qcmpo.rows;())}

/ The plan, and what a journal says is unfinished, for preview and report. Reads only.
.qcmpo.report:{[c]
    p:.qcmpo.plan c;
    es:.qcmpo.entries c;
    open:es where {[e] not "installed"~e`state} each es;
    `newest`rows`incomplete`interrupted!(p`newest;p`rows;open;.qcmpo.interrupted c)}
