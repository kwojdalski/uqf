/ compress_offline.q - the engine of `uqs data compress --offline`: compress an
/ HDB's partitions column by column, in this one q process, with no
/ housekeeping, no IPC and no reload.
/ .
/ Loaded by compress_offline_main.q, which runs it; a test loads it and replaces a
/ hook (.cmpo.hook) to interrupt or disturb one step. Run from the repository
/ root: the lock modules are loaded by relative path, as lock.q does.
/ .
/ ONE COLUMN, IN ORDER (.cmpo.column), and every step leaves an under-claim:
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
/   9  journal `installed`, then the backups removed
/ A column already at the target is skipped: that is how a rerun resumes.
/ .
/ THE INSTALL IS NOT ATOMIC for a column of several files (a nested column is c,
/ c#): between the first move and the last the column is half converted, which is
/ why `installing` is journaled first. A run that finds `installing` refuses
/ (state recovery-required) and repairs nothing: the original is whole in the
/ backup, and the fix is a mv, named in the message.
/ .
/ THE JOURNAL is one JSON file per column under <scratch>/journal, each
/ rewritten by temp file + fsync + rename. Backups are removed as soon as their
/ column is journaled installed - the scratch holds one column at a time.
/ .
/ Output, on stdout: COLUMN|<json> as each column ends, then PLAN|<json> or RESULT|<json>.

\l src/etl/core/backfill_state.q
\l src/etl/core/lock_wait.q
\l src/etl/core/io_hdb.q
\l src/etl/core/io_hdb_claims.q

.cmpo.sw:{[path] .qetl.job.bounded.state.shell_word path}
/ Test seam: each hook is called with the column's context dict, at the step it names.
.cmpo.hook:`copied`installing`moved!3#enlist {[ctx] ::}
.cmpo.fsyncpy:"none"
.cmpo.halt:`
.cmpo.rr:`$"recovery-required"
.cmpo.reason:""
.cmpo.rows:()

.cmpo.hp:{[path] hsym `$path}
.cmpo.say:{[tag;doc] -1 tag,"|",.j.j doc;}
.cmpo.refuse:{[msg] -2 "compress_offline: ",msg; exit 1}
.cmpo.try:{[f;a] .[{[g;b] (1b;g . b)};(f;a);{[e] (0b;e)}]}
.cmpo.mv:{[src;dst] system "mv -f ",.cmpo.sw[src]," ",.cmpo.sw dst;}
.cmpo.rm:{[path] system "rm -rf ",.cmpo.sw path;}
.cmpo.mkdir:{[path] system "mkdir -p ",.cmpo.sw path;}
.cmpo.exists:{[path] not ()~key .cmpo.hp path}
.cmpo.mtime:{[path] first system "stat -c %.9Y ",.cmpo.sw[path]," 2>/dev/null || stat -f %Fm ",.cmpo.sw path}
.cmpo.device:{[path] first system "stat -c %d ",.cmpo.sw[path]," 2>/dev/null || stat -f %d ",.cmpo.sw path}
/ The size on disk by stat, not hcount: q keeps what it mapped, so hcount reports a replaced file as it was.
.cmpo.bytes:{[path] "J"$first system "stat -c %s ",.cmpo.sw[path]," 2>/dev/null || stat -f %z ",.cmpo.sw path}
.cmpo.fingerprint:{[path] (string .cmpo.bytes path),":",.cmpo.mtime path}

/ Free bytes on the filesystem holding path: POSIX df's Available column, in KB.
.cmpo.free_bytes:{[path] 1024*"J"$((" " vs last system "df -Pk ",.cmpo.sw path) except enlist "") 3}

/ Flush a file or directory to disk through the Python that started this run, else
/ everything through sync(1): q cannot fsync.
.cmpo.fsync:{[path]
    $[.cmpo.fsyncpy~"none";
        system "sync";
        system .cmpo.sw[.cmpo.fsyncpy]," -I -c ",.cmpo.sw["import os,sys;fd=os.open(sys.argv[1],os.O_RDONLY);os.fsync(fd);os.close(fd)"]," ",.cmpo.sw path];}

/ Write text to path so that a reader sees all of it or none: temp file, fsync, rename, then the directory.
.cmpo.atomic:{[path;text]
    tmp:path,".tmp";
    (.cmpo.hp tmp) 0: enlist text;
    .cmpo.fsync tmp;
    .cmpo.mv[tmp;path];
    .cmpo.fsync "/" sv -1_"/" vs path;}

/ ------------------------------------------------------------------ the HDB

/ The date partitions of a root, ascending. A name is one only when it round-trips as a date.
.cmpo.partitions:{[root]
    k:string key root;
    ok:{[n] $[null d:"D"$n; 0b; n~string d]} each k;
    asc "D"$k where ok}

.cmpo.tdir:{[root;d;tbl] (1_string root),"/",(string d),"/",string tbl}

/ The files of one column: c, and c# and c## when they exist.
.cmpo.files:{[tdir;col]
    have:string key .cmpo.hp tdir;
    names:(string col),/:("";"#";"##");
    names where names in have}

.cmpo.header:{[tdir;f] -21!.cmpo.hp tdir,"/",f}
.cmpo.is_target:{[c;h] $[0=count h; 0b; (h[`algorithm]=c`alg) and (h[`logicalBlockSize]=c`blk) and $[2=c`alg; h[`zipLevel]=c`lvl; 1b]]}

/ What one column looks like now: its files, their bytes, whether any is a nested column's, and
/ whether every file already has the requested compression.
.cmpo.info:{[c;tdir;col]
    fs:.cmpo.files[tdir;col];
    if[0=count fs; :`files`bytes`nested`at_target!("";0;0b;0b)];
    heads:.cmpo.header[tdir] each fs;
    at:.cmpo.is_target[c] each heads;
    size:sum .cmpo.bytes each tdir,/:"/",/:fs;
    `files`bytes`nested`at_target!("," sv fs;size;any fs like "*#";all at)}

.cmpo.row:{[d;tbl;col;state;before;after;msg]
    `partition`table`column`state`bytes_before`bytes_after`error!(string d;string tbl;string col;state;before;after;msg)}

/ ------------------------------------------------------------------ the plan

.cmpo.plan_row:{[d;tbl;col;i;state] `partition`table`column`files`bytes`nested`at_target`state!(string d;string tbl;col;i`files;i`bytes;i`nested;i`at_target;state)}

/ The columns of the selected partitions, read-only, one row each, as a table. Refuses the newest partition.
.cmpo.plan:{[c]
    every:.cmpo.partitions c`root;
    if[0=count every; '"no date partitions under ",1_string c`root];
    inside:{[c;d] (null[c`first] or d>=c`first) and null[c`last] or d<=c`last}[c] each every;
    sel:every where inside;
    if[(last every) in sel; '"the newest partition ",(string last every)," is never compressed: it is the one a writer may be writing - end the range before it"];
    rows:raze .cmpo.plan_day[c] each sel;
    `newest`rows!(string last every;rows)}

.cmpo.plan_day:{[c;d] raze .cmpo.plan_table[c;d] each c`tables}

.cmpo.plan_table:{[c;d;tbl]
    tdir:.cmpo.tdir[c`root;d;tbl];
    none:`files`bytes`nested`at_target!("";0;0b;0b);
    if[()~key .cmpo.hp tdir,"/.d"; :enlist .cmpo.plan_row[d;tbl;"";none;`absent]];
    names:get .cmpo.hp tdir,"/.d";
    raze {[c;d;tbl;tdir;col]
        i:.cmpo.info[c;tdir;col];
        enlist .cmpo.plan_row[d;tbl;string col;i;$[0=count i`files;`missing;i`at_target;`skipped;`todo]]}[c;d;tbl;tdir] each names}

/ ------------------------------------------------------------------ the journal

.cmpo.jdir:{[c] (c`scratch),"/journal"}
.cmpo.jpath:{[c;d;tbl;col] (.cmpo.jdir c),"/",(string tbl),".",(string d),".",string[col],".json"}
.cmpo.entries:{[c]
    dir:.cmpo.jdir c;
    names:string key .cmpo.hp dir;
    names:names where names like "*.json";
    {[dir;n] .j.k raze read0 .cmpo.hp dir,"/",n}[dir] each names}
.cmpo.journal:{[c;d;tbl;col;fields]
    .cmpo.mkdir .cmpo.jdir c;
    base:`table`partition`column`algo`blocksize`level!(string tbl;string d;string col;c`algname;c`blk;c`lvl);
    stamp:(enlist `at)!enlist string .z.p;
    .cmpo.atomic[.cmpo.jpath[c;d;tbl;col];.j.j (base,fields),stamp];}

/ An interrupted install, as a rerun is told of it: each file's live and backup path, and the one
/ fix that is always right - the original is whole in its backup.
.cmpo.recovery:{[c;e]
    d:"D"$e`partition;
    live:(.cmpo.tdir[c`root;d;`$e`table]),"/";
    bak:(c`scratch),"/backup/",(e`partition),"/",(e`table),"/";
    one:{[l;b;f] `live`backup`backup_present!(l,f;b,f;.cmpo.exists b,f)}[live;bak];
    `table`partition`column`journal`files!(e`table;e`partition;e`column;.cmpo.jpath[c;d;`$e`table;`$e`column];one each "," vs e`files)}

.cmpo.interrupted:{[c] es:.cmpo.entries c; .cmpo.recovery[c] each es where {[e] "installing"~e`state} each es}

/ ------------------------------------------------------------------ one column

.cmpo.verify_copy:{[c;col;fs;v]
    work:(c`scratch),"/work";
    made:string key .cmpo.hp work;
    if[not (asc made)~asc fs; '"the copy's files (",(", " sv made),") are not the source's (",(", " sv fs),")"];
    w:get .cmpo.hp work,"/",string col;
    if[not type[w]=type v; '"the copy's type is ",string[type w]," not ",string type v];
    if[not attr[w]=attr v; '"the copy's attribute is ",string[attr w]," not ",string attr v];
    if[not w~v; '"the copy's content differs from the source"];
    {[c;work;f]
        h:.cmpo.header[work;f];
        if[not .cmpo.is_target[c;h]; '"the copy file ",f," does not report the requested algorithm, block size and level"]}[c;work] each fs;
    1b}

.cmpo.write_copy:{[c;col;v]
    work:(c`scratch),"/work";
    .cmpo.rm work; .cmpo.mkdir work;
    (.cmpo.hp work,"/",string col;c`blk;c`alg;c`lvl) set v;
    .cmpo.fsync each work,/:"/",/:string key .cmpo.hp work;
    1b}

.cmpo.install:{[c;d;tbl;col;fs;v]
    tdir:.cmpo.tdir[c`root;d;tbl];
    bdir:(c`scratch),"/backup/",(string d),"/",string tbl;
    work:(c`scratch),"/work";
    .cmpo.mkdir bdir;
    {[tdir;bdir;f] .cmpo.mv[tdir,"/",f;bdir,"/",f]}[tdir;bdir] each fs;
    .cmpo.hook[`moved] c;
    {[tdir;work;f] .cmpo.mv[work,"/",f;tdir,"/",f]}[tdir;work] each fs;
    .cmpo.fsync tdir;
    w:get .cmpo.hp tdir,"/",string col;
    if[not (w~v) and (type[w]=type v) and attr[w]=attr v; '"the installed column differs from the source"];
    {[c;tdir;f] if[not .cmpo.is_target[c;.cmpo.header[tdir;f]]; '"the installed file ",f," does not report the requested compression"]}[c;tdir] each fs;
    1b}

.cmpo.copy_and_check:{[c;col;tdir;fs]
    v:get .cmpo.hp tdir,"/",string col;
    .cmpo.write_copy[c;col;v];
    .cmpo.hook[`copied] c;
    .cmpo.verify_copy[c;col;fs;v];
    v}

/ Why a column cannot be started - too little free space on either filesystem, or a scratch that is not
/ the HDB's, so the install would copy - or "".
.cmpo.preflight:{[c;tdir;size]
    need:size+c`reserve;
    short:.cmpo.short[c`scratch;need],.cmpo.short[tdir;need];
    if[count short; :short];
    $[.cmpo.device[c`scratch]~.cmpo.device tdir; ""; "the scratch directory is not on the HDB's filesystem: the install would copy, not rename"]}

.cmpo.short:{[p;n] $[n>free:.cmpo.free_bytes p; "not enough free space on ",p,": ",(string n)," bytes needed (the column and --reserve-bytes), ",(string free)," free"; ""]}

/ Whether the source moved while its copy was made: "" or the reason to abandon the column, source untouched.
.cmpo.stale:{[c;d;tdir;fs;prints]
    if[not prints~.cmpo.fingerprint each tdir,/:"/",/:fs; :"the source changed while the copy was made (size or mtime): it was not touched"];
    if[not d<last .cmpo.partitions c`root; :"the partition is the newest now: it was not touched"];
    ""}

/ One column's row; its state is converted, skipped, failed or recovery-required.
.cmpo.column:{[c;d;tbl;col]
    tdir:.cmpo.tdir[c`root;d;tbl];
    ctx:c,`partition`table`column!(d;tbl;col);
    info:.cmpo.info[c;tdir;col];
    size:info`bytes;
    fs:"," vs info`files;
    if[0=count info`files; :.cmpo.row[d;tbl;col;`failed;0;0;"the column has no file in the partition"]];
    if[info`at_target; :.cmpo.row[d;tbl;col;`skipped;size;size;""]];
    bad:.cmpo.preflight[c;tdir;size];
    if[count bad; :.cmpo.row[d;tbl;col;`failed;size;size;bad]];
    prints:.cmpo.fingerprint each tdir,/:"/",/:fs;
    .cmpo.journal[c;d;tbl;col;`state`files`fingerprints!("started";info`files;"," sv prints)];
    pre:.cmpo.try[.cmpo.copy_and_check[ctx;col;tdir];enlist fs];
    why:$[first pre; .cmpo.stale[c;d;tdir;fs;prints]; last pre];
    if[count why;
        .cmpo.rm (c`scratch),"/work";
        .cmpo.journal[c;d;tbl;col;`state`error!("failed";why)];
        :.cmpo.row[d;tbl;col;`failed;size;size;why]];
    .cmpo.swap[ctx;info;prints;last pre]}

/ Journal `installing`, swap the verified copy in, journal `installed`: the row of a column that got this far.
.cmpo.swap:{[ctx;info;prints;v]
    d:ctx`partition; tbl:ctx`table; col:ctx`column;
    tdir:.cmpo.tdir[ctx`root;d;tbl];
    fs:"," vs info`files;
    .cmpo.journal[ctx;d;tbl;col;`state`files`fingerprints!("installing";info`files;"," sv prints)];
    .cmpo.hook[`installing] ctx;
    done:.cmpo.try[.cmpo.install[ctx;d;tbl;col;fs];enlist v];
    if[not first done; :.cmpo.row[d;tbl;col;.cmpo.rr;info`bytes;0;last done]];
    after:.cmpo.info[ctx;tdir;col];
    .cmpo.journal[ctx;d;tbl;col;`state`files`bytes_before`bytes_after!("installed";info`files;info`bytes;after`bytes)];
    .cmpo.rm (ctx`scratch),"/backup/",(string d),"/",string tbl;
    .cmpo.rm (ctx`scratch),"/work";
    .cmpo.row[d;tbl;col;`converted;info`bytes;after`bytes;""]}

/ ------------------------------------------------------------------ the run

/ Why the run should stop before the next column: the stop file exists, or the stop time has come. "" otherwise.
.cmpo.stop_reason:{[c]
    if[count c`stopfile; if[.cmpo.exists c`stopfile; :"the stop file ",(c`stopfile)," exists"]];
    if[not null c`stopat; if[.z.p>=c`stopat; :"the stop time has passed"]];
    ""}

.cmpo.record:{[row] .cmpo.rows,:enlist row; .cmpo.say["COLUMN";row];}

/ Run the columns of one table in one partition; each row goes to .cmpo.rows. Called holding the claim.
.cmpo.group:{[c;d;tbl;colnames]
    {[c;d;tbl;col]
        why:$[null .cmpo.halt; .cmpo.stop_reason c; ""];
        if[count why; .cmpo.halt:`stopped; .cmpo.reason:why];
        row:$[null .cmpo.halt; .cmpo.column[c;d;tbl;col]; .cmpo.row[d;tbl;col;$[.cmpo.halt=`stopped;`stopped;`pending];0;0;""]];
        if[row[`state] in (`failed;.cmpo.rr); .cmpo.halt:row`state; .cmpo.reason:row`error];
        .cmpo.record row}[c;d;tbl] each colnames;
    1b}

/ One (partition;table) of the plan, claimed as table/partition for as long as it takes.
.cmpo.run_group:{[c;g]
    d:"D"$g 0; tbl:`$g 1;
    res:`$(g 1),"/",g 0;
    mine:.cmpo.mine g;
    colnames:`$(mine where mine[`state] in `todo`skipped)`column;
    r:.cmpo.try[{[c;res;d;tbl;colnames] .qetl.io.claimed[c`root;res;.cmpo.group;(c;d;tbl;colnames)]}[c;res;d;tbl];enlist colnames];
    if[not first r;
        .cmpo.halt:`failed; .cmpo.reason:last r;
        .cmpo.record each {[d;tbl;msg;col] .cmpo.row[d;tbl;col;`failed;0;0;msg]}[d;tbl;last r] each colnames];}

/ The tiny write that proves a codec before anything is touched: gzip, qipc etc. may be absent from a q build.
/ Also whether this q lays a nested column out as KX does (c and c#): PeachQ writes c alone.
.cmpo.probe:{[c]
    dir:(c`scratch),"/probe";
    .cmpo.rm dir; .cmpo.mkdir dir;
    v:`float$til 64;
    r:.cmpo.try[{[c;dir;v]
        (.cmpo.hp dir,"/p";c`blk;c`alg;c`lvl) set v;
        if[not .cmpo.is_target[c;.cmpo.header[dir;"p"]]; '"the probe file does not report the requested compression"];
        if[not v~get .cmpo.hp dir,"/p"; '"the probe file reads back differently"]}[c;dir];enlist v];
    if[not first r; .cmpo.rm dir; .cmpo.refuse "the ",(c`algname)," codec cannot be written by this q: ",200#last r];
    n:.cmpo.try[{[c;dir] (.cmpo.hp dir,"/n";c`blk;c`alg;c`lvl) set (enlist "a";"bc"); all (enlist["n"];"n#") in string key .cmpo.hp dir};(c;dir)];
    .cmpo.rm dir;
    (first n) and last n}

/ Compress the plan's columns. Returns the run's document.
.cmpo.apply:{[c]
    p:.cmpo.plan c;
    stuck:.cmpo.interrupted c;
    if[count stuck; :`state`reason`rows`interrupted!(.cmpo.rr;"an earlier run's install was interrupted";();stuck)];
    plan_all:p`rows;
    broken:plan_all where plan_all[`state]=`missing;
    if[count broken; .cmpo.refuse "a column in .d has no file: ",", " sv {[r] (r`table),"/",(r`partition),"/",r`column} each broken];
    nested_ok:.cmpo.probe c;
    .cmpo.plan_rows::plan_all;
    wantnested:plan_all where (plan_all[`state]=`todo) and plan_all`nested;
    if[(count wantnested) and not nested_ok;
        .cmpo.refuse "nested columns cannot be written in KX's layout by this q (they would not read back on KDB-X): ",", " sv {[r] (r`table),"/",(r`partition),"/",r`column} each wantnested];
    groups:distinct flip (plan_all`partition;plan_all`table);
    .cmpo.run_one[c] each groups;
    .cmpo.finish[]}

/ The plan's rows of one (partition;table) group.
.cmpo.mine:{[g] r:.cmpo.plan_rows; r where (r[`partition]~\:g 0) and r[`table]~\:g 1}

/ A group with nothing to convert is recorded as the plan found it; one with columns is run under its claim.
.cmpo.run_one:{[c;g]
    mine:.cmpo.mine g;
    $[any mine[`state]=`todo;
        .cmpo.run_group[c;g];
        .cmpo.record each {[r] .cmpo.row["D"$r`partition;`$r`table;`$r`column;r`state;r`bytes;r`bytes;""]} each mine];}

.cmpo.finish:{[]
    states:$[count .cmpo.rows; .cmpo.rows`state; `symbol$()];
    state:$[.cmpo.rr in states; .cmpo.rr; `failed in states; `failed; not null .cmpo.halt; .cmpo.halt; `completed];
    `state`reason`rows`interrupted!(state;.cmpo.reason;.cmpo.rows;())}

/ The plan, and what a journal says is unfinished, for preview and report. Reads only.
.cmpo.report:{[c]
    p:.cmpo.plan c;
    es:.cmpo.entries c;
    open:es where {[e] not "installed"~e`state} each es;
    `newest`rows`incomplete`interrupted!(p`newest;p`rows;open;.cmpo.interrupted c)}
