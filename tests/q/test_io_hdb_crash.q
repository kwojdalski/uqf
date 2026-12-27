/ test_io_hdb_crash.q - the HDB writer killed part way (.qt.qetl.hdb_crash, #2184 #2185 #2187).
/ .
/ A kill is simulated by .qetl.io.step, the marker the stage-and-swap protocol calls after each
/ step: the tests replace it with a function that throws at one named step. Nothing cleans up after
/ a throw, so the disk is left exactly as a kill at that step leaves it. Each case then runs what
/ the next run does - recover, then finish - and holds the partition to one of two states: the one
/ before the run, or the whole one after it. Rows are checked for ALIGNMENT, not for count: sym,
/ k and px are functions of id, so a row carrying another row's sym is counted.

.qt.qetl.hdb_crash.n:20

/ Unsorted rows whose sym, k and px are functions of id.
.qt.qetl.hdb_crash.rows:{[]
    id:(7*til .qt.qetl.hdb_crash.n) mod .qt.qetl.hdb_crash.n;
    ([] time:2026.01.02D00:00:00.000000000+(1000000*id); sym:`$"s",/:string id mod 5; id:id; k:id*3; px:id%7)}

.qt.qetl.hdb_crash.root:{[] `$":",first system"mktemp -d"}

/ The partition as a table with symbols decoded, or () when it is absent.
.qt.qetl.hdb_crash.read:{[root;t]
    p:.Q.par[root;2026.01.02;t];
    $[()~key hsym `$(string p),"/.d"; (); .qt.qetl.hdb_crash.decoded string p]}

/ A splayed table on disk, column by column, its symbols decoded.
.qt.qetl.hdb_crash.decoded:{[base]
    c:get hsym `$base,"/.d";
    flip c!{[base;x] v:get hsym `$base,"/",string x; $[type[v] within 20 76h; value v; v]}[base] each c}

/ Is every row of the table its own - sym, k and px the functions of its id?
.qt.qetl.hdb_crash.aligned:{[x]
    (all (x`sym)=`$"s",/:string (x`id) mod 5) and (all (x`k)=3*x`id) and all (x`px)=(x`id)%7}

/ The whole state after finish, for comparison.
.qt.qetl.hdb_crash.sorted:{[] `sym`time xasc .qt.qetl.hdb_crash.rows[]}

/ Run f (a function of one ignored argument, so it is not a call until here) with the step marker
/ throwing at `name`; 1b when the kill fired.
.qt.qetl.hdb_crash.kill_at:{[name;f]
    `.qt.qetl.hdb_crash.fired set 0b;
    `.qetl.io.step set {[name;s] if[s=name; `.qt.qetl.hdb_crash.fired set 1b; '"killed at ",string name]}[name];
    @[f;::;{[e] (::)}];
    `.qetl.io.step set {[name] (::)};
    .qt.qetl.hdb_crash.fired}

.qt.qetl.hdb_crash.setUp_reset:{[]
    `.qetl.io.touched set 0#.qetl.io.touched;
    / a claim a test left on disk would make the next one's missing column a covered one
    .qt.support.reset_coverage_ledger[];
    `.qetl.io.step set {[name] (::)}}

/ An unsorted, unfinished partition, as a worker's append leaves it.
.qt.qetl.hdb_crash.written:{[]
    root:.qt.qetl.hdb_crash.root[];
    m:.qetl.io.hdb[root;`time];
    m[`write][`hcrash;.qt.qetl.hdb_crash.rows[]];
    (root;m)}

.qt.qetl.hdb_crash.window:{[m] m[`recover][`hcrash;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000]}

/ --- #2184: finish never sorts the live partition ----------------------------

/ At the moment the sort is done and before the swap, the live partition is untouched.
.qt.qetl.hdb_crash.test_finish_leaves_the_live_partition_alone_while_it_sorts:{[t]
    rm:.qt.qetl.hdb_crash.written[]; root:rm 0; m:rm 1;
    before:.qt.qetl.hdb_crash.read[root;`hcrash];
    `.qt.qetl.hdb_crash.seen set ();
    `.qetl.io.step set {[root;s] if[s=`sorted; `.qt.qetl.hdb_crash.seen set .qt.qetl.hdb_crash.read[root;`hcrash]]}[root];
    m[`finish][::];
    .qunit.assertEquals[.qt.qetl.hdb_crash.seen;before;"mid-finish, the live partition is byte-for-byte what it was"];
    .qunit.assertEquals[.qt.qetl.hdb_crash.read[root;`hcrash];.qt.qetl.hdb_crash.sorted[];"and after the swap it is the sorted copy"]};

/ A kill at each step of finish, then the next run's recover and finish.
.qt.qetl.hdb_crash.finish_killed_at:{[name]
    rm:.qt.qetl.hdb_crash.written[]; root:rm 0; m:rm 1;
    pre:.qt.qetl.hdb_crash.read[root;`hcrash];
    post:.qt.qetl.hdb_crash.sorted[];
    fired:.qt.qetl.hdb_crash.kill_at[name;{[m;u] m[`finish][::]}[m]];
    mid:.qt.qetl.hdb_crash.read[root;`hcrash];
    / what a reader sees right after the kill: the old partition, the new one, or (between the
    / two renames, for an instant) none - never a mix
    ok_mid:(mid~()) or (mid~pre) or mid~post;
    `.qetl.io.touched set 0#.qetl.io.touched;
    .qt.qetl.hdb_crash.window m;
    rec:.qt.qetl.hdb_crash.read[root;`hcrash];
    ok_rec:(rec~pre) or rec~post;
    `.qetl.io.touched set 0#.qetl.io.touched;
    .qt.qetl.hdb_crash.window m;
    m[`finish][::];
    fin:.qt.qetl.hdb_crash.read[root;`hcrash];
    / off the column file: decoding the enumeration drops p# on PeachQ v0.92 (KDB-X keeps it)
    (fired;ok_mid;ok_rec;fin~post;.qt.qetl.hdb_crash.aligned fin;attr get hsym `$(string .Q.par[root;2026.01.02;`hcrash]),"/sym")}

.qt.qetl.hdb_crash.test_finish_killed_after_the_copy_is_staged:{[t]
    .qunit.assertEquals[.qt.qetl.hdb_crash.finish_killed_at`staged;(1b;1b;1b;1b;1b;`p);"old or new, aligned, finished"]};

.qt.qetl.hdb_crash.test_finish_killed_after_the_sort_before_the_swap:{[t]
    .qunit.assertEquals[.qt.qetl.hdb_crash.finish_killed_at`sorted;(1b;1b;1b;1b;1b;`p);"old or new, aligned, finished"]};

.qt.qetl.hdb_crash.test_finish_killed_between_the_two_renames:{[t]
    .qunit.assertEquals[.qt.qetl.hdb_crash.finish_killed_at`live_retired;(1b;1b;1b;1b;1b;`p);"old or new, aligned, finished"]};

.qt.qetl.hdb_crash.test_finish_killed_after_the_swap_before_the_cleanup:{[t]
    .qunit.assertEquals[.qt.qetl.hdb_crash.finish_killed_at`swapped_in;(1b;1b;1b;1b;1b;`p);"old or new, aligned, finished"]};

/ A kill and its recovery never leave coverage ahead of the data: the ledger is staged by
/ finish_window only after publication returns, so a publication killed mid-protocol claims nothing,
/ and one that completes claims exactly its window.
.qt.qetl.hdb_crash.beforeNamespace_isolate:{[]
    setenv[`UQF_STATUS_DIR;"build/test-status"];
    system"mkdir -p build/test-status";
    .qt.support.reset_coverage_ledger[]}

.qt.qetl.hdb_crash.publish:{[m;ignored]
    m[`write][`hcrash;.qt.qetl.hdb_crash.rows[]]; m[`finish][::]; .qt.qetl.hdb_crash.n}

.qt.qetl.hdb_crash.test_coverage_agrees_with_the_data_after_a_kill:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    spec:`source_version`range_from`range_to!(`v1;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000);
    killed:.qt.qetl.hdb_crash.kill_at[`sorted;{[m;spec;u]
        .qetl.job.bounded.runtime.finish_window[`hcrash_w;`hcrash;`;spec;spec`range_from;spec`range_to;.qt.qetl.hdb_crash.publish[m;]]}[m;spec]];
    claimed_after_kill:count value `etl_coverage;
    .qt.qetl.hdb_crash.window m;
    m[`finish][::];
    .qunit.assertEquals[(killed;claimed_after_kill);(1b;0);"a killed publication claimed nothing"];
    / the rerun, as the worker does it: the first write is gone or whole; write what is missing
    if[()~.qt.qetl.hdb_crash.read[root;`hcrash]; m[`write][`hcrash;.qt.qetl.hdb_crash.rows[]]; m[`finish][::]];
    .qetl.job.bounded.runtime.finish_window[`hcrash_w;`hcrash;`;spec;spec`range_from;spec`range_to;{20}];
    p:.qt.qetl.hdb_crash.read[root;`hcrash];
    .qunit.assertEquals[(count value `etl_coverage;p~.qt.qetl.hdb_crash.sorted[]);(1;1b);"the claim is made only with the data whole"]};

/ --- #2185: the first write of a table into a date is staged -----------------

.qt.qetl.hdb_crash.first_write_killed_at:{[name]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    whole:.qt.qetl.hdb_crash.rows[];
    fired:.qt.qetl.hdb_crash.kill_at[name;{[m;u] m[`write][`hcrash;.qt.qetl.hdb_crash.rows[]]}[m]];
    mid:.qt.qetl.hdb_crash.read[root;`hcrash];
    / absent, or whole - never a partition whose .d lists a column that has no file
    ok_mid:(mid~()) or mid~whole;
    `.qetl.io.touched set 0#.qetl.io.touched;
    threw:@[{.qt.qetl.hdb_crash.window x; 0b};m;{[e] 1b}];
    rec:.qt.qetl.hdb_crash.read[root;`hcrash];
    / the HDB answers a query over every column, on the date
    qry:$[()~rec; 1b; @[{select max px, max k from x; 1b};rec;{[e] 0b}]];
    (fired;ok_mid;threw;(rec~()) or rec~whole;qry)}

.qt.qetl.hdb_crash.test_first_write_killed_after_the_directory_is_made:{[t]
    .qunit.assertEquals[.qt.qetl.hdb_crash.first_write_killed_at`staged_dir;(1b;1b;0b;1b;1b);"absent or whole, recover does not throw"]};

.qt.qetl.hdb_crash.test_first_write_killed_after_the_rows_are_staged:{[t]
    .qunit.assertEquals[.qt.qetl.hdb_crash.first_write_killed_at`staged;(1b;1b;0b;1b;1b);"absent or whole, recover does not throw"]};

.qt.qetl.hdb_crash.test_first_write_killed_before_the_rename:{[t]
    .qunit.assertEquals[.qt.qetl.hdb_crash.first_write_killed_at`live_retired;(1b;1b;0b;1b;1b);"absent or whole, recover does not throw"]};

.qt.qetl.hdb_crash.test_first_write_killed_after_the_rename:{[t]
    .qunit.assertEquals[.qt.qetl.hdb_crash.first_write_killed_at`swapped_in;(1b;1b;0b;1b;1b);"absent or whole, recover does not throw"]};

/ A partition left as the OLD unstaged write left it - .d naming columns with no file - is set aside
/ by recover, which no longer throws, and the next write lands whole.
.qt.qetl.hdb_crash.test_recover_sets_aside_a_table_with_a_column_file_missing:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    base:.qetl.io.part_path[root;2026.01.02;`hcrash];
    system"mkdir -p ",base;
    (hsym `$base,"/.d") set `time`sym`id`k`px;
    (hsym `$base,"/time") set 2026.01.02D00:00:00.000000000+(1000000*til 20);
    n:.qt.qetl.hdb_crash.window m;
    q:(.qetl.io.staging root),"/quarantine/2026.01.02/hcrash";
    .qunit.assertEquals[(n;()~key hsym `$base;not ()~key hsym `$q,"/time");(0;1b;1b);
        "nothing left to finish, the date reads as absent, and the remains are kept"];
    m[`write][`hcrash;.qt.qetl.hdb_crash.rows[]];
    m[`finish][::];
    .qunit.assertEquals[.qt.qetl.hdb_crash.read[root;`hcrash];.qt.qetl.hdb_crash.sorted[];"the next write is whole and sorted"]};

/ A table with a column missing is not always a first write a kill cut short: an offline compression
/ killed after moving a column to its backup leaves the same shape, and the partition is whole there.
/ A partition the ledger calls covered held its rows once. Neither is moved away.
.qt.qetl.hdb_crash.lacking:{[root]
    base:.qetl.io.part_path[root;2026.01.02;`hcrash];
    system"mkdir -p ",base;
    (hsym `$base,"/.d") set `time`sym`id`k`px;
    (hsym `$base,"/time") set 2026.01.02D00:00:00.000000000+(1000000*til 20);
    base}

/ An offline compression killed between its backup and its install: the journal entry and the backup in its scratch, the marker beside the
/ staging area, the column file gone from the partition. Returns `base`journal`backup`scratch.
.qt.qetl.hdb_crash.compression_killed:{[root]
    base:.qt.qetl.hdb_crash.lacking root;
    / a whole partition but for the column the compression had moved: 20 rows in each of the others
    {[base;c;v] (hsym `$base,"/",string c) set v}[base]'[`sym`id`k;(20#`a;til 20;3*til 20)];
    scratch:first system"mktemp -d";
    system"mkdir -p ",scratch,"/journal ",scratch,"/backup/2026.01.02/hcrash";
    j:scratch,"/journal/hcrash.2026.01.02.px.json"; (hsym `$j) 0: enlist "{}";
    bk:scratch,"/backup/2026.01.02/hcrash/px"; (hsym `$bk) set 1f*til 20;
    mk:.qetl.io.compress_marker[root;2026.01.02;`hcrash];
    system"mkdir -p ","/" sv -1_"/" vs mk;
    (hsym `$mk) 0: enlist j;
    `base`journal`backup`scratch!(base;j;bk;scratch)}

.qt.qetl.hdb_crash.test_recover_refuses_to_move_a_partition_with_an_unfinished_compression:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    c:.qt.qetl.hdb_crash.compression_killed root; base:c`base;
    lines:.qt.support.captured_log[0b;{[m;u] .[{.qt.qetl.hdb_crash.window x};enlist m;{[e] (::)}]}[m]];
    short:@[{.qt.qetl.hdb_crash.window x;"no error"};m;{x}];
    .qunit.assertTrue[short like "*has an unfinished offline compression*";"refused, naming the compression"];
    msg:first (lines where lines[;0]~\:`ERROR)[;2];
    .qunit.assertTrue[msg like "*  mv '",(c`backup),"' '",base,"/px'*";"with the exact mv"];
    tmp:"/" sv -1_"/" vs c`scratch;
    .qunit.assertTrue[(0<count ss[msg;"uqs data compress --offline --apply --quiesced --yes --hdb "]) and 0<count ss[msg;"--table hcrash --date 2026.01.02 --tmp-dir '",tmp,"'\n"];"and the command that reruns it, with the --tmp-dir it was given"];
    .qunit.assertEquals[last msg;"\n";"the text ends with a newline"];
    .qunit.assertEquals[(not ()~key hsym `$base,"/time";()~key hsym `$(.qetl.io.staging root),"/quarantine");(1b;1b);"the partition stays"];
    / the recovery, followed literally: the mv, the rm of the journal entry
    cmds:"\n" vs msg;
    {system 2_x} each cmds where {x like "  mv *"} each cmds;
    {system 2_x} each cmds where {x like "  rm -f *"} each cmds;
    .qt.qetl.hdb_crash.window m;
    .qunit.assertEquals[(count get hsym `$base,"/px";()~key hsym `$(.qetl.io.staging root),"/quarantine");(20;1b);"the marker is stale, nothing is set aside, and the original column is back"]};

/ The marker names its journal entry from the root too: after a move, or in a copy, the absolute path was gone, the marker read as
/ stale, and the next write put the partition away as a torn one and kept its own rows alone.
.qt.qetl.hdb_crash.test_a_compression_killed_before_a_move_is_still_unfinished_after_it:{[t]
    top:.qetl.job.bounded.state.real_path first system"mktemp -d"; system"mkdir ",top,"/was ",top,"/was/hdb";
    c:.qt.qetl.hdb_crash.compression_killed hsym `$top,"/was/hdb"; mk:.qetl.io.compress_marker[;2026.01.02;`hcrash];
    system"mv ",(c`scratch)," ",top,"/was/scratch";
    entry:"/scratch/journal/hcrash.2026.01.02.px.json";
    (hsym `$mk hsym `$top,"/was/hdb") 0: (top,"/was",entry;top,"/was/hdb";"..",entry);
    ask:{[mk;top;at] .qetl.io.compress_pending[hsym `$top,"/",at,"/hdb";2026.01.02;`hcrash]}[mk;top];
    .qunit.assertEquals[ask "was";top,"/was",entry;"in place"];
    system"cp -Rp ",top,"/was ",top,"/copy";
    .qunit.assertEquals[ask "copy";top,"/copy/hdb/..",entry;"a copy has its own entry"];
    system"mv ",top,"/was ",top,"/now";
    .qunit.assertEquals[ask "now";top,"/now/hdb/..",entry;"after a move the entry that came along"];
    root:hsym `$top,"/now/hdb"; m:.qetl.io.hdb[root;`time];
    lines:.qt.support.captured_log[0b;{[m;u] .[{.qt.qetl.hdb_crash.window x};enlist m;{[e] (::)}]}[m]];
    msg:first (lines where lines[;0]~\:`ERROR)[;2]; cmds:"\n" vs msg;
    .qunit.assertTrue[msg like "*begun at ",top,"/was/hdb, so this HDB is a copy of that one or was moved*";"the refusal says so"];
    {system 2_x} each cmds where any cmds like/: ("  mv *";"  rm -f *");
    .qt.qetl.hdb_crash.window m;
    .qunit.assertEquals[(count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hcrash]),"/px";()~key hsym `$(.qetl.io.staging root),"/quarantine");(20;1b);"followed, the column is back and writes go on"];
    / its entry and backup went with the marker: neither a later compression nor a move back can put the old column over new rows
    .qunit.assertEquals[(key hsym `$top,"/now/scratch/journal";key hsym `$top,"/now/scratch/backup/2026.01.02/hcrash");(`symbol$();`symbol$());"the entry and the backup are gone"];
    system"mv ",top,"/now ",top,"/was";
    .qunit.assertEquals[ask "was";"";"moved back, nothing is unfinished"];
    system"mv ",top,"/was ",top,"/now";
    system"rm -rf ",top};

/ Without its scratch directory nothing in the copy can tell what the backup holds.
.qt.qetl.hdb_crash.test_a_copy_without_the_backup_is_given_no_command_to_paste:{[t]
    top:first system"mktemp -d"; system"mkdir -p ",top,"/copy/hdb"; root:hsym `$top,"/copy/hdb"; entry:top,"/was/scratch/journal/hcrash.2026.01.02.px.json";
    .qt.qetl.hdb_crash.compression_killed root;
    (hsym `$.qetl.io.compress_marker[root;2026.01.02;`hcrash]) 0: (entry;top,"/was/hdb";"../scratch/journal/hcrash.2026.01.02.px.json");
    j:.qetl.io.compress_pending[root;2026.01.02;`hcrash];
    .qunit.assertEquals[j;entry;"it stands, naming the entry it was given"];
    say:.qetl.io.compress_recovery[root;2026.01.02;`hcrash;j];
    .qunit.assertFalse[any ("\n" vs say) like "  *";"no command is there to paste"];
    .qunit.assertTrue[(0<count say ss "Missing here: px.") and 0<count say ss "Only if a column cannot be recovered";"it says which column, and what deleting the marker costs"];
    system"rm -rf ",top};

/ A copy beside its original, whose scratch lies elsewhere: the entry and the backup are the original's, copied from and left.
.qt.qetl.hdb_crash.test_a_copys_recovery_leaves_the_originals_entry_and_backup:{[t]
    top:.qetl.job.bounded.state.real_path first system"mktemp -d"; system"mkdir -p ",top,"/a/hdb";
    c:.qt.qetl.hdb_crash.compression_killed hsym `$top,"/a/hdb";
    (hsym `$.qetl.io.compress_marker[hsym `$top,"/a/hdb";2026.01.02;`hcrash]) 0: (c`journal;top,"/a/hdb";"../nowhere.json");
    system"cp -Rp ",top,"/a ",top,"/b"; root:hsym `$top,"/b/hdb";
    cmds:"\n" vs .qetl.io.compress_recovery[root;2026.01.02;`hcrash;.qetl.io.compress_pending[root;2026.01.02;`hcrash]];
    {system 2_x} each cmds where any cmds like/: ("  cp -p *";"  mv *";"  rm -f *");
    .qunit.assertEquals[(count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hcrash]),"/px";.qetl.io.compress_pending[root;2026.01.02;`hcrash]);(20;"");"the copy is whole and open to writes"];
    .qunit.assertEquals[{()~key hsym `$x} each c`journal`backup;00b;"the original keeps its entry and backup"];
    system"rm -rf ",top," ",c`scratch};

/ A marker of an older version is the entry's path alone. Its entry gone: stale over a whole partition, not over one with a column missing.
.qt.qetl.hdb_crash.test_an_older_marker_without_its_entry_stands_while_a_column_is_missing:{[t]
    root:.qt.qetl.hdb_crash.root[]; c:.qt.qetl.hdb_crash.compression_killed root;
    ask:.qetl.io.compress_pending[;2026.01.02;`hcrash];
    system"rm -f ",c`journal;
    .qunit.assertEquals[ask root;c`journal;"moved away with a column in a backup: it stands"];
    system"mv ",(c`backup)," ",(c`base),"/px";
    .qunit.assertEquals[ask root;"";"put back: stale"];
    .qunit.assertTrue[()~key hsym `$.qetl.io.compress_marker[root;2026.01.02;`hcrash];"and dropped"]};

/ A WHOLE partition is refused too while the marker stands: the compression's recovery moves the original columns back
/ over the partition, so rows written meanwhile would be replaced by the old ones. Every writer is refused - append, keyed
/ replace, finish, retire - the date is unchanged, and once the person has followed the recovery the write goes in whole.
/ KDB-X refuses a table directory holding a file that is no column ('parse): the marker stays outside the table.
.qt.qetl.hdb_crash.test_every_writer_is_refused_while_a_compression_marker_stands:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hcrash;.qt.qetl.hdb_crash.rows[]];
    j:(first system"mktemp -d"),"/journal/hcrash.2026.01.02.px.json"; system"mkdir -p ","/" sv -1_"/" vs j; (hsym `$j) 0: enlist "{}";
    mk:.qetl.io.compress_marker[root;2026.01.02;`hcrash]; system"mkdir -p ","/" sv -1_"/" vs mk; (hsym `$mk) 0: enlist j;
    ids:100+til 20;
    more:([] time:2026.01.02D12:00:00.000000000+1000000*til 20; sym:`$"s",/:string ids mod 5; id:ids; k:ids*3; px:ids%7);
    o:`on_conflict`row_key`time_column`range_from`range_to!(`replace;`sym`id;`time;2026.01.02D12:00:00.000000000;2026.01.03D00:00:00.000000000);
    before:.qt.qetl.hdb_crash.read[root;`hcrash];
    ops:(
        {[m;root;more;o] m[`write][`hcrash;more]};
        {[m;root;more;o] m[`write_keyed][`hcrash;more;o]};
        {[m;root;more;o] .qetl.io.finish_parts[root;([] dt:enlist 2026.01.02; tbl:enlist `hcrash)]};
        {[m;root;more;o] .qetl.io.retire[root;2026.01.02;`hcrash]});
    r:{[m;root;more;o;f] .[{[f;m;root;more;o] f[m;root;more;o]; "no error"};(f;m;root;more;o);{x}]}[m;root;more;o] each ops;
    .qunit.assertEquals[{x like "*has an unfinished offline compression*"} each r;1111b;"each writer is refused, naming the compression"];
    .qunit.assertEquals[.qt.qetl.hdb_crash.read[root;`hcrash];before;"and the partition is as it was"];
    system "rm -f ",j;
    m[`write][`hcrash;more]; m[`finish][::];
    r:.qt.qetl.hdb_crash.read[root;`hcrash];
    .qunit.assertEquals[(count r;.qt.qetl.hdb_crash.aligned r);(40;1b);"after the recovery the write is appended and sorted"];
    .qunit.assertEquals[count (key hsym `$.qetl.io.part_path[root;2026.01.02;`hcrash]) except `.d`time`sym`id`k`px;0;"nothing but columns is in the table directory"]};

.qt.qetl.hdb_crash.test_recover_refuses_to_move_a_partition_the_ledger_calls_covered:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    base:.qt.qetl.hdb_crash.lacking root;
    old:.qetl.coverage.read_disk;
    `.qetl.coverage.read_disk set .qt.qetl.hdb_crash.ledger_of[`hcrash;`;1000];
    r:@[{.qt.qetl.hdb_crash.window x;"no error"};m;{x}];
    `.qetl.coverage.read_disk set old;
    .qunit.assertTrue[r like "*calls 2026.01.02 covered for hcrash*";"refused, naming the date and table"];
    .qunit.assertEquals[not ()~key hsym `$base,"/time";1b;"the partition stays"]};

/ --- a sibling's append onto the partition a dead append left ragged -------------

/ Make `col` of the partition longer than its siblings, as a writer killed between two columns' upserts leaves it.
.qt.qetl.hdb_crash.ragged:{[root;col]
    f:hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/",string col;
    f set (get f),3#last get f}

.qt.qetl.hdb_crash.test_an_append_onto_a_ragged_partition_trims_it_first:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root;`px];
    ids:100+til 20;
    m[`write][`hragged;([] time:2026.01.02D12:00:00.000000000+1000000*til 20; sym:`$"s",/:string ids mod 5; id:ids; k:ids*3; px:ids%7)];
    m[`finish][::];
    r:.qt.qetl.hdb_crash.read[root;`hragged];
    .qunit.assertEquals[(count r;.qt.qetl.hdb_crash.aligned r);(40;1b);"every row keeps its own columns, the torn tail is gone"]};

/ The replace of a window with nothing on disk is an append (window_append -> write_hdb): its own path to the same refusal.
.qt.qetl.hdb_crash.test_a_replace_that_appends_onto_a_ragged_partition_trims_it_first:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    o:{`on_conflict`row_key`time_column`range_from`range_to!(`replace;`sym`id;`time;x;y)};
    m[`write_keyed][`hragged;.qt.qetl.hdb_crash.keyed_rows[1 2];o[2026.01.02D00:00:00.000000000;2026.01.02D12:00:00.000000000]];
    .qt.qetl.hdb_crash.ragged[root;`id];
    later:update time:time+8h from .qt.qetl.hdb_crash.keyed_rows[3 4];
    m[`write_keyed][`hragged;later;o[2026.01.02D12:00:00.000000000;2026.01.03D00:00:00.000000000]];
    m[`finish][::];
    r:.qt.qetl.hdb_crash.read[root;`hragged];
    .qunit.assertEquals[(count r;asc r`id;all r[`px]=1.1);(4;1 2 3 4;1b);"the second window lands on whole columns"]};

/ The ledger, as a function, with one current claim of `part over 2026.01.02 for `ds that published `rows rows and recorded no touched
/ dates, in the ledger's whole schema (day_claims reads rows_published, touched, recorded_at and run_id).
.qt.qetl.hdb_crash.ledger_of:{[ds;part;rows] .qt.qetl.hdb_crash.ledger_claim[ds;part;2026.01.02D00:00;2026.01.03D00:00;rows;`date$()]}

/ ledger_of for any window and touched dates: a function returning the one-claim ledger.
.qt.qetl.hdb_crash.ledger_claim:{[ds;part;from;to;rows;touched]
    {[ds;part;from;to;rows;touched;u] ([] dataset:enlist ds; partition:enlist part; source_version:enlist `v1; superseded_at:enlist .qetl.coverage.still_current; range_from:enlist from; range_to:enlist to; rows_published:enlist rows; recorded_at:enlist 2026.01.02D00:00; run_id:enlist 0Ng; touched:enlist touched)}[ds;part;from;to;rows;touched]}

/ A ledger holding a REMAINDER over 2026.01.02: a current claim of no rows that shares its recorded_at and run_id with a superseded parent.
.qt.qetl.hdb_crash.ledger_remainder:{[ds]
    {[ds;u] ([] dataset:2#ds; partition:2#`; source_version:2#`v1; superseded_at:(.qetl.coverage.still_current;2026.01.02D01:00); range_from:2#2026.01.02D00:00; range_to:2#2026.01.03D00:00; rows_published:0 100; recorded_at:2#2026.01.02D00:00; run_id:2#0Ng; touched:2#enlist `date$())}[ds]}

/ f with `ledger as the persisted one; the result, the ledger put back.
.qt.qetl.hdb_crash.under_ledger:{[ledger;f]
    old:.qetl.coverage.read_disk;
    `.qetl.coverage.read_disk set ledger;
    r:@[{(1b;x[::])};f;{(0b;x)}];
    `.qetl.coverage.read_disk set old;
    $[first r; last r; 'last r]}

/ f with the ledger a stub: one current claim of `part over the day, for dataset `hragged; the result.
.qt.qetl.hdb_crash.with_claim:{[part;f]
    old:.qetl.coverage.read_disk;
    `.qetl.coverage.read_disk set .qt.qetl.hdb_crash.ledger_of[`hragged;part;1000];
    r:@[{(1b;x[::])};f;{(0b;x)}];
    `.qetl.coverage.read_disk set old;
    $[first r; last r; 'last r]}

/ The trim names what it cut, keeps only the cut rows in quarantine, and refuses to cut rows a like claim covers.
.qt.qetl.hdb_crash.test_a_trim_logs_the_short_columns_and_keeps_only_the_cut_rows_in_quarantine:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root;`px];
    lines:.qt.support.captured_log[0b;{[root;u] .qetl.io.align_part[root;2026.01.02;`hragged]}[root]];
    w:first lines where lines[;2]~\:"trimmed the ragged columns a killed append left";
    .qunit.assertEquals[(w[3]`short;(w[3]`rows)`px;w[3]`kept);(`time`sym`id`k;23;20);"the short columns, the row counts and the length kept"];
    q:(.qetl.io.staging root),"/quarantine/2026.01.02/hragged.torn";
    .qunit.assertEquals[(count get hsym `$q,"/px";key hsym `$q);(3;enlist `px);"the three cut rows of the one long column, and nothing else"]};

.qt.qetl.hdb_crash.test_a_ragged_partition_whose_tail_a_like_claim_covers_is_not_cut:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root;`time];
    lines:.qt.support.captured_log[0b;{[root;u] @[{.qt.qetl.hdb_crash.with_claim[`;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[x]]};root;{[e] (::)}]}[root]];
    r:@[{.qt.qetl.hdb_crash.with_claim[`;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[x]]};root;{x}];
    .qunit.assertTrue[r like "*the ledger covers the rows past 20*";"refused, saying why"];
    .qunit.assertTrue[0<count lines where lines[;2] like "columns of different lengths*";"and the repair steps are logged"];
    .qunit.assertEquals[count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/time";23;"nothing was cut"]};

/ A claim of ANOTHER partition over the same date is still a claim over rows that may be in the tail: without the marker nothing is cut.
.qt.qetl.hdb_crash.test_another_partitions_claim_does_not_let_an_unproven_tail_be_cut:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root;`time]; .qt.qetl.hdb_crash.ragged[root;`sym];
    r:@[{.qt.qetl.hdb_crash.with_claim[`elsewhere;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[x]]};root;{x}];
    .qunit.assertTrue[r like "*the ledger covers*";"refused"];
    .qetl.io.append_begin[root;2026.01.02;`hragged;20;3];
    r:.qt.qetl.hdb_crash.with_claim[`elsewhere;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[root]];
    .qunit.assertEquals[(r;count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/time");(1b;20);"cut once the marker proves it"]};

/ A partition written by hand: the columns of `.d` with these lengths, `time` a day's instants, the symbol columns plain.
.qt.qetl.hdb_crash.manual:{[root;cs;lens]
    base:.qetl.io.part_path[root;2026.01.02;`hragged]; system"mkdir -p ",base;
    (hsym `$base,"/.d") set cs;
    {[base;c;n] (hsym `$base,"/",string c) set $[c=`time; 2026.01.02D00:00:00.000000000+1000000*til n; c in `sym`venue`feed; n#`fill; til n]}[base]'[cs;lens];
    base}

/ A column shorter than a LATER one is a truncated file, not a killed append (which writes in .d order): it is not cut when the day
/ has any claim - whatever the claim's partition, and whichever column is short.
.qt.qetl.hdb_crash.test_a_column_shorter_than_a_later_one_is_not_cut_under_any_claim:{[t]
    root:.qt.qetl.hdb_crash.root[];
    {[root;lens]
        .qt.qetl.hdb_crash.manual[root;`time`sym`id`px;lens];
        r:@[{.qt.qetl.hdb_crash.with_claim[`unrelated;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[x]]};root;{x}];
        .qunit.assertTrue[r like "*the ledger covers*";"refused for lengths ",-3!lens]}[root] each (21 30 30 30;30 21 30 30;30 30 21 30);
    .qt.qetl.hdb_crash.manual[root;`time`sym`id`px;21 30 30 30];
    .qunit.assertEquals[.qetl.io.align_part[root;2026.01.02;`hragged];1b;"and with no claim over the day it is cut, as before"]};

/ A killed append is repaired whatever the table looks like: finished, without sym, or with `time` not its first column.
.qt.qetl.hdb_crash.test_a_finished_table_without_sym_is_repaired:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;([] time:2026.01.02D00:00:00.000000000+1000000*til 20; id:til 20; px:(til 20)%7)]; m[`finish][::];
    .qt.qetl.hdb_crash.ragged[root;`px];
    r:.qetl.io.align_part[root;2026.01.02;`hragged];
    .qunit.assertEquals[(r;count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/px");(1b;20);"trimmed: a finished table is no reason to keep a torn tail"]};

.qt.qetl.hdb_crash.test_a_tail_with_no_time_in_the_long_columns_is_cut_only_when_the_marker_proves_it:{[t]
    root:.qt.qetl.hdb_crash.root[];
    base:.qetl.io.part_path[root;2026.01.02;`hragged]; system"mkdir -p ",base;
    (hsym `$base,"/.d") set `id`time`px;
    (hsym `$base,"/id") set til 23; (hsym `$base,"/time") set 2026.01.02D00:00:00.000000000+1000000*til 20; (hsym `$base,"/px") set 1f*til 20;
    r:@[{.qt.qetl.hdb_crash.with_claim[`;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[x]]};root;{x}];
    .qunit.assertTrue[r like "*the ledger covers*";"a claim over the day and no marker: nothing proves the rows past the shortest column are not covered"];
    .qetl.io.append_begin[root;2026.01.02;`hragged;20;3];
    r:.qt.qetl.hdb_crash.with_claim[`;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[root]];
    .qunit.assertEquals[(r;count get hsym `$base,"/id");(1b;20);"the marker proves it"]};

/ Nothing is lost by moving away a table whose every column present has no rows, covered or not.
.qt.qetl.hdb_crash.test_an_empty_partition_is_set_aside_even_when_the_ledger_covers_the_day:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    base:.qt.qetl.hdb_crash.lacking root;
    (hsym `$base,"/time") set `timestamp$();
    old:.qetl.coverage.read_disk;
    `.qetl.coverage.read_disk set .qt.qetl.hdb_crash.ledger_of[`hcrash;`;1000];
    .qt.qetl.hdb_crash.window m;
    `.qetl.coverage.read_disk set old;
    .qunit.assertEquals[()~key hsym `$base;1b;"set aside"]};

.qt.qetl.hdb_crash.test_a_partition_holding_only_its_dot_d_is_set_aside_even_when_covered:{[t]
    root:.qt.qetl.hdb_crash.root[]; base:.qetl.io.part_path[root;2026.01.02;`hcrash];
    system"mkdir -p ",base; (hsym `$base,"/.d") set `time`sym;
    old:.qetl.coverage.read_disk;
    `.qetl.coverage.read_disk set .qt.qetl.hdb_crash.ledger_of[`hcrash;`;1000];
    r:.qetl.io.quarantine_incomplete[root;2026.01.02;`hcrash];
    `.qetl.coverage.read_disk set old;
    .qunit.assertEquals[r;1b;"nothing in it to lose"]};

/ --- the ledger is read on the plant's day, and a torn tail is repaired when the ledger provably holds none of it ----

/ A partition of the 17:00-roll day 2026.01.06 (2026.01.05 17:00 to 2026.01.06 17:00) that lost its px column.
.qt.qetl.hdb_crash.rolled_lacking:{[root]
    base:.qetl.io.part_path[root;2026.01.06;`hcrash]; system"mkdir -p ",base;
    (hsym `$base,"/.d") set `time`px;
    (hsym `$base,"/time") set 2026.01.05D18:00:00.000000000+1000000*til 20;
    base}

/ A claim over the evening that opens a 17:00-roll day is a claim over THAT day's partition: cut at UTC midnight, the day looked
/ uncovered and its remains were moved away.
.qt.qetl.hdb_crash.test_a_claim_over_the_evening_of_a_rolled_day_covers_its_partition:{[t]
    root:.qt.qetl.hdb_crash.root[];
    base:.qt.qetl.hdb_crash.rolled_lacking root;
    .qetl.io.use_calendar "off=-25200000000000,adj=0";
    r:@[{.qt.qetl.hdb_crash.under_ledger[.qt.qetl.hdb_crash.ledger_claim[`hcrash;`;2026.01.05D17:00;2026.01.05D22:00;20;`date$()];{[x;u] .qetl.io.quarantine_incomplete[x;2026.01.06;`hcrash]}[x]]};root;{x}];
    d:.qetl.io.plant_day_start 2026.01.06;
    .qetl.io.use_calendar "";
    .qunit.assertEquals[d;2026.01.05D17:00:00.000000000;"the calendar puts the day's start at the previous evening"];
    .qunit.assertTrue[r like "*calls 2026.01.06 covered for hcrash*";"refused, naming the date"];
    .qunit.assertEquals[not ()~key hsym `$base,"/time";1b;"the partition stays"]};

/ A claim that recorded the dates it wrote covers those, wherever its window lies (a window's rows can land a day past it).
.qt.qetl.hdb_crash.test_a_claim_covers_the_dates_it_touched_not_those_of_its_window:{[t]
    root:.qt.qetl.hdb_crash.root[];
    base:.qt.qetl.hdb_crash.rolled_lacking root;
    / UTC stack: 2026.01.06 is a plain day, the claim's window is the day before and says it wrote 2026.01.06
    r:@[{.qt.qetl.hdb_crash.under_ledger[.qt.qetl.hdb_crash.ledger_claim[`hcrash;`;2026.01.05D23:00;2026.01.06D00:00;20;enlist 2026.01.06];{[x;u] .qetl.io.quarantine_incomplete[x;2026.01.06;`hcrash]}[x]]};root;{x}];
    .qunit.assertTrue[r like "*calls 2026.01.06 covered for hcrash*";"refused"];
    / a claim whose window meets the UTC day still counts when it says it wrote another date: attributing by touched only adds
    r:@[{.qt.qetl.hdb_crash.under_ledger[.qt.qetl.hdb_crash.ledger_claim[`hcrash;`;2026.01.06D00:00;2026.01.07D00:00;20;enlist 2026.01.07];{[x;u] .qetl.io.quarantine_incomplete[x;2026.01.06;`hcrash]}[x]]};root;{x}];
    .qunit.assertTrue[r like "*calls 2026.01.06 covered for hcrash*";"refused, as master refuses"];
    / and a claim whose window meets neither the UTC day nor the plant day, and names no date for it, does not
    r:.qt.qetl.hdb_crash.under_ledger[.qt.qetl.hdb_crash.ledger_claim[`hcrash;`;2026.01.08D00:00;2026.01.09D00:00;20;`date$()];{[x;u] .qetl.io.quarantine_incomplete[x;2026.01.06;`hcrash]}[root]];
    .qunit.assertEquals[(r;()~key hsym `$base);(1b;1b);"set aside, no claim reaches it"]};

/ A truncated column (a short one before a longer one) is cut under no claim over the plant's day: on a 17:00 roll the claim sits before UTC midnight.
.qt.qetl.hdb_crash.test_a_truncated_column_of_a_rolled_day_is_not_cut_under_its_claim:{[t]
    root:.qt.qetl.hdb_crash.root[];
    base:.qetl.io.part_path[root;2026.01.06;`hragged]; system"mkdir -p ",base;
    (hsym `$base,"/.d") set `time`sym`px;
    (hsym `$base,"/time") set 2026.01.05D18:00:00.000000000+1000000*til 30; (hsym `$base,"/sym") set 21#`a; (hsym `$base,"/px") set 1f*til 30;
    .qetl.io.use_calendar "off=-25200000000000,adj=0";
    r:@[{.qt.qetl.hdb_crash.under_ledger[.qt.qetl.hdb_crash.ledger_claim[`hragged;`;2026.01.05D17:00;2026.01.05D22:00;30;`date$()];{[x;u] .qetl.io.trim_ragged[x;2026.01.06;`hragged]}[x]]};root;{x}];
    .qetl.io.use_calendar "";
    .qunit.assertTrue[r like "*the ledger covers*";"refused"];
    .qunit.assertEquals[count get hsym `$base,"/px";30;"nothing was cut"]};

/ A torn tail is cut under a claim only when the append's own marker PROVES the rows past the shortest column are its - never on the
/ ledger's say that its claims hold fewer rows (the covered rows need not be the first in the file, and unclaimed rows are good data).
.qt.qetl.hdb_crash.torn_under:{[claim;marker]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root;`time]; .qt.qetl.hdb_crash.ragged[root;`sym];
    if[count marker; .qetl.io.append_begin[root;2026.01.02;`hragged;marker 0;marker 1]];
    r:@[{.qt.qetl.hdb_crash.under_ledger[x;{[root;u] .qetl.io.align_part[root;2026.01.02;`hragged]}[y]]}[claim];root;{x}];
    (r;count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/time";.qetl.io.append_intent[root;2026.01.02;`hragged])}

.qt.qetl.hdb_crash.test_a_torn_tail_is_cut_under_a_claim_only_when_the_appends_marker_proves_it:{[t]
    clm:.qt.qetl.hdb_crash.ledger_of[`hragged;`;23];
    r:.qt.qetl.hdb_crash.torn_under[clm;()];
    .qunit.assertTrue[(first r) like "*the ledger covers*";"no marker: a claim over the tail refuses, whatever its row count"];
    .qunit.assertEquals[r 1;23;"and nothing is cut"];
    r:.qt.qetl.hdb_crash.torn_under[clm;20 3];
    .qunit.assertEquals[(r 0;r 1;r 2);(1b;20;());"the marker (20 rows held, 3 appended) proves the tail is the append's: cut, marker dropped"];
    r:.qt.qetl.hdb_crash.torn_under[clm;21 3];
    .qunit.assertTrue[(first r) like "*the ledger covers*";"a shortest column below the rows the date held is a truncation: refused despite the marker"];
    r:.qt.qetl.hdb_crash.torn_under[clm;10 3];
    .qunit.assertTrue[(first r) like "*the ledger covers*";"a longest column past pre+n is not that append's: refused"];
    r:.qt.qetl.hdb_crash.torn_under[.qt.qetl.hdb_crash.ledger_remainder`hragged;20 3];
    .qunit.assertEquals[r 0;1b;"a remainder over the day does not matter when the marker proves the tail"]};

/ The cut is resumable: a kill inside it leaves lengths that RISE along .d, and the marker still proves the tail.
.qt.qetl.hdb_crash.test_a_kill_inside_the_trim_is_resumed_under_the_marker:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qetl.io.append_begin[root;2026.01.02;`hragged;20;3];
    {.qt.qetl.hdb_crash.ragged[x;y]}[root] each `time`sym`id;
    b:.qetl.io.part_path[root;2026.01.02;`hragged];
    (hsym `$b,"/time") set 20#get hsym `$b,"/time";
    r:.qt.qetl.hdb_crash.under_ledger[.qt.qetl.hdb_crash.ledger_of[`hragged;`;23];{[root;u] .qetl.io.align_part[root;2026.01.02;`hragged]}[root]];
    .qunit.assertEquals[(r;{count get hsym `$x,"/",string y}[b] each `time`sym`id`k`px);(1b;5#20);"every column ends at 20"]};

/ The append's own write leaves the marker while it writes and none when it is done; a kill in between leaves it.
.qt.qetl.hdb_crash.test_an_append_leaves_its_marker_only_until_it_is_done:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    `.qt.qetl.hdb_crash.seen set ();
    old:.qetl.io.append_end;
    `.qetl.io.append_end set {[root;d;t] `.qt.qetl.hdb_crash.seen set .qetl.io.append_intent[root;d;t]};
    ids:100+til 5;
    m[`write][`hragged;([] time:2026.01.02D12:00:00.000000000+1000000*til 5; sym:`$"s",/:string ids mod 5; id:ids; k:ids*3; px:ids%7)];
    `.qetl.io.append_end set old;
    .qunit.assertEquals[2#.qt.qetl.hdb_crash.seen;20 5;"the marker holds the rows the date had and the rows the append adds"];
    .qunit.assertTrue[(5=count .qt.qetl.hdb_crash.seen) and .qt.qetl.hdb_crash.seen[2]<=.z.p;"and the time it began and its run"];
    .qunit.assertTrue[not "-"~last .qt.qetl.hdb_crash.seen;"and the identity of the partition it speaks of"];
    .qetl.io.append_end[root;2026.01.02;`hragged];
    .qunit.assertEquals[.qetl.io.append_intent[root;2026.01.02;`hragged];();"and append_end drops it"];
    m[`write][`hragged;([] time:2026.01.02D13:00:00.000000000+1000000*til 5; sym:`$"s",/:string ids mod 5; id:ids; k:ids*3; px:ids%7)];
    .qunit.assertEquals[.qetl.io.append_intent[root;2026.01.02;`hragged];();"a finished append leaves none"]};

/ A second tear of the same date and table keeps the first copy.
.qt.qetl.hdb_crash.test_a_second_tear_keeps_the_first_quarantined_copy:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    {[root] .qt.qetl.hdb_crash.ragged[root;`px]; .qetl.io.align_part[root;2026.01.02;`hragged]} each root,root;
    q:(.qetl.io.staging root),"/quarantine/2026.01.02/";
    .qunit.assertEquals[asc key hsym `$q;asc `hragged.torn`hragged.torn.2;"both copies stand"]};

/ A claim whose window meets the UTC day of the date and says nothing of what it wrote counts, though the stack's roll puts the window in
/ the next plant day: the calendar adopted now may not be the one the partition was filed under.
.qt.qetl.hdb_crash.test_a_claim_meeting_only_the_utc_day_covers_the_partition_under_a_rolling_calendar:{[t]
    root:.qt.qetl.hdb_crash.root[];
    .qt.qetl.hdb_crash.rolled_lacking root;
    .qetl.io.use_calendar "off=-25200000000000,adj=0";
    r:@[{.qt.qetl.hdb_crash.under_ledger[.qt.qetl.hdb_crash.ledger_claim[`hcrash;`;2026.01.06D18:00;2026.01.06D20:00;20;`date$()];{[x;u] .qetl.io.quarantine_incomplete[x;2026.01.06;`hcrash]}[x]]};root;{x}];
    .qetl.io.use_calendar "";
    .qunit.assertTrue[r like "*calls 2026.01.06 covered for hcrash*";"refused: the window is in the UTC day 2026.01.06 though not in its 17:00-roll day"]};

/ retire checks every table it would remove before it removes one: a pending compression on the target must not leave the date's empty tables gone.
.qt.qetl.hdb_crash.test_retire_refuses_before_it_drops_the_empty_tables_of_the_date:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hcrash;.qt.qetl.hdb_crash.rows[]];
    m[`write][`hother;.qt.qetl.hdb_crash.rows[]]; m[`finish][::]; .qetl.io.retire[root;2026.01.02;`hother];
    before:key hsym `$(string root),"/2026.01.02";
    j:(first system"mktemp -d"),"/journal/hcrash.json"; system"mkdir -p ","/" sv -1_"/" vs j; (hsym `$j) 0: enlist "{}";
    mk:.qetl.io.compress_marker[root;2026.01.02;`hcrash]; system"mkdir -p ","/" sv -1_"/" vs mk; (hsym `$mk) 0: enlist j;
    r:@[{.qetl.io.retire[x;2026.01.02;`hcrash]; "no error"};root;{x}];
    .qunit.assertTrue[r like "*has an unfinished offline compression*";"refused"];
    .qunit.assertEquals[key hsym `$(string root),"/2026.01.02";before;"and the date still holds every table it held"]};

/ A marker whose journal entry says installed is a finished install a kill left: dropped, no refusal.
.qt.qetl.hdb_crash.test_a_marker_whose_entry_says_installed_is_dropped:{[t]
    root:.qt.qetl.hdb_crash.root[];
    j:(first system"mktemp -d"),"/journal/hcrash.json"; system"mkdir -p ","/" sv -1_"/" vs j; (hsym `$j) 0: enlist "{\"state\":\"installing\"}";
    mk:.qetl.io.compress_marker[root;2026.01.02;`hcrash]; system"mkdir -p ","/" sv -1_"/" vs mk; (hsym `$mk) 0: enlist j;
    .qunit.assertEquals[.qetl.io.compress_pending[root;2026.01.02;`hcrash];j;"installing: pending"];
    (hsym `$j) 0: enlist "{\"state\":\"installed\"}";
    r:.qetl.io.compress_pending[root;2026.01.02;`hcrash];
    .qunit.assertEquals[(r;()~key hsym `$mk);("";1b);"installed: not pending, marker dropped"]};

/ What a recover or a write does costs nothing in other dates: no partition listing of the root, and a flat column beside dates where
/ it is nested (an older date, written before the column became nested) is a valid partition.
.qt.qetl.hdb_crash.test_a_write_or_recover_looks_at_no_other_date_and_a_flat_beside_a_nested_one_is_valid:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    nested:{[d] ([] time:d+1000000*til 5; sym:5#`a; id:til 5; note:{"n",string x} each til 5)};
    m[`write][`hnest;nested 2026.01.02D00:00:00.000000000]; m[`finish][::];
    b:.qetl.io.part_path[root;2026.01.03;`hnest]; system "mkdir -p ",b;
    (hsym `$b,"/") set .Q.en[root;([] time:2026.01.03D00:00:00.000000000+1000000*til 5; sym:5#`a; id:til 5; note:`$"n",/:string til 5)];
    old:.qetl.io.part_dates;
    `.qt.qetl.hdb_crash.listed set 0;
    `.qetl.io.part_dates set {`.qt.qetl.hdb_crash.listed set 1+.qt.qetl.hdb_crash.listed; x};
    r:.[{[x;m] .qetl.io.align_part[x;2026.01.03;`hnest]; .qetl.io.quarantine_incomplete[x;2026.01.03;`hnest]; m[`recover][`hnest;2026.01.03D00:00:00.000000000;2026.01.04D00:00:00.000000000]};(root;m);{x}];
    `.qetl.io.part_dates set old;
    .qunit.assertEquals[.qt.qetl.hdb_crash.listed;0;"no root listing"];
    .qunit.assertEquals[$[10h=type r;r;`ok];`ok;"the flat partition beside a nested one is not refused"]};

/ A torn nested column: its index ran ahead of its data (the natural kill between the two files). With the append's marker EVERY column
/ is cut to the rows the date held, reading only that many rows - also when all the lengths agree (the nested column last) - and the
/ nested tail is not copied, which crashed KDB-X on every retry.
.qt.qetl.hdb_crash.torn_nested:{[nested_last]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    mk:{[nl;h;n;i] x:([] time:2026.01.02D00:00:00.000000000+h+1000000*til n; sym:n#`a; id:i+til n; note:{"n",string x} each i+til n); $[nl; x; `time`sym`note`id#x]}[nested_last];
    m[`write][`hnest;mk[0;20;0]];
    b:.qetl.io.part_path[root;2026.01.02;`hnest];
    s0:hcount hsym `$b,"/note#";
    .qetl.io.append_begin[root;2026.01.02;`hnest;20;20];
    (hsym `$b,"/") upsert .Q.en[root;mk[1000000000;20;100]];
    system "perl -e 'truncate($ARGV[0],",(string s0),")' '",b,"/note#'";
    if[not nested_last; (hsym `$b,"/id") set 20#get hsym `$b,"/id"];
    r:@[{.qetl.io.align_part[x;2026.01.02;`hnest]};root;{x}];
    (r;{@[{count get x};hsym `$x,"/",string y;{[e] 0N}]}[b] each `time`sym`id`note;key hsym `$(.qetl.io.staging root),"/quarantine/2026.01.02";.qetl.io.append_intent[root;2026.01.02;`hnest])}

.qt.qetl.hdb_crash.test_a_torn_nested_column_is_cut_to_the_rows_the_marker_says_the_date_held:{[t]
    {[nl]
        r:.qt.qetl.hdb_crash.torn_nested nl;
        $[.qetl.io.on_peachq;
            / PeachQ maps no nested column whose data is short: it is refused, loudly, with the date untouched
            .qunit.assertTrue[(10h=type first r) and (first r) like "*has a column that cannot be read*";"PeachQ: refused, naming the column"];
            [.qunit.assertEquals[(r 1;r 3);(4#20;());"every column holds the 20 rows the date held, the marker is gone (nested last: ",string[nl],")"];
             .qunit.assertTrue[not 10h=type first r;"and nothing was thrown"]]]} each 01b};

/ An append killed and a marker that outlives it (a power loss brings the file back after the append's claim was staged): the proof needs
/ that no claim over the date was recorded since the marker was written. An empty, garbled or null marker is no marker.
.qt.qetl.hdb_crash.marker_state:{[claim_at;marker_text]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root;`time]; .qt.qetl.hdb_crash.ragged[root;`sym];
    mf:.qetl.io.append_marker[root;2026.01.02;`hragged]; system "mkdir -p ","/" sv -1_"/" vs mf;
    if[not ()~marker_text; (hsym `$mf) 0: marker_text];
    ledger:{[at;u] ([] dataset:enlist `hragged; partition:enlist `; source_version:enlist `v1; superseded_at:enlist .qetl.coverage.still_current; range_from:enlist 2026.01.02D00:00; range_to:enlist 2026.01.03D00:00; rows_published:enlist 23; recorded_at:enlist at; run_id:enlist 0Ng; touched:enlist `date$())}[claim_at];
    r:@[{.qt.qetl.hdb_crash.under_ledger[x;{[root;u] .qetl.io.align_part[root;2026.01.02;`hragged]}[y]]}[ledger];root;{x}];
    (r;count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/time")}

/ a marker with no run
.qt.qetl.hdb_crash.runless:{[ts] "20 3 ",ts," 00000000-0000-0000-0000-000000000000"}

.qt.qetl.hdb_crash.refused:{[x] (10h=type x) and x like "*the ledger covers*"}

.qt.qetl.hdb_crash.test_a_marker_that_outlives_its_append_proves_nothing_once_a_claim_was_recorded_since:{[t]
    ts:string `long$.z.p-0D00:00:01;
    ok:.qt.qetl.hdb_crash.refused;
    r:.qt.qetl.hdb_crash.marker_state[2026.01.02D00:00;enlist .qt.qetl.hdb_crash.runless ts];
    .qunit.assertEquals[r;(1b;20);"a claim recorded before the marker: proven, cut"];
    r:.qt.qetl.hdb_crash.marker_state[.z.p+0D00:10;enlist .qt.qetl.hdb_crash.runless ts];
    .qunit.assertTrue[ok first r;"a claim recorded after it: refused"];
    r:.qt.qetl.hdb_crash.marker_state[`timestamp$"j"$"J"$ts;enlist .qt.qetl.hdb_crash.runless ts];
    .qunit.assertTrue[ok first r;"a claim recorded at the very instant: refused"];
    r:.qt.qetl.hdb_crash.marker_state[2026.01.02D00:00;enlist .qt.qetl.hdb_crash.runless string `long$.z.p+1D];
    .qunit.assertTrue[ok first r;"a marker from the future (the clock stepped back): refused"];
    {[x] r:.qt.qetl.hdb_crash.marker_state[2026.01.02D00:00;x];
        .qunit.assertTrue[(.qt.qetl.hdb_crash.refused first r) and not (first r) like "*type*";"no marker: refused as with none, never a type error: ",-3!x]} each (enlist "";enlist "20";enlist "20 3";enlist "20 3 x";enlist "20 3 ";enlist "0N 3 1";enlist "-5 3 1";enlist "20 3 1 9";enlist "a b c";enlist "  ");
    r:.qt.qetl.hdb_crash.marker_state[2026.01.02D00:00;()];
    .qunit.assertTrue[ok first r;"an empty marker file likewise"]};

/ A marker that names its run is voided only by the append's OWN claim: one of the same run recorded since, current or superseded. A
/ sibling worker's claim, on any hours, or an earlier claim of the same run, does not: the killed append is repaired, as without a sibling. A claim only counts at or after the marker's time.
.qt.qetl.hdb_crash.run_state:{[claims;mruns]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root;`time]; .qt.qetl.hdb_crash.ragged[root;`sym];
    mf:.qetl.io.append_marker[root;2026.01.02;`hragged]; system "mkdir -p ","/" sv -1_"/" vs mf;
    ts:`long$.z.p-0D00:01; (hsym `$mf) 0: enlist " " sv (string (20;3;ts)),enlist string mruns;
    n:count claims;
    led:([] dataset:n#`hragged; partition:n#`; source_version:n#`v1; superseded_at:{$[4<count x;x 4;.qetl.coverage.still_current]} each claims; range_from:claims[;2]; range_to:claims[;3]; rows_published:n#10; recorded_at:claims[;0]; run_id:claims[;1]; touched:n#enlist `date$());
    r:@[{.qt.qetl.hdb_crash.under_ledger[x;{[root;u] .qetl.io.align_part[root;2026.01.02;`hragged]}[y]]}[{[l;u] l}[led]];root;{x}];
    (r;count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/time")}

.qt.qetl.hdb_crash.test_a_marker_naming_its_run_is_voided_only_by_the_appends_own_claim:{[t]
    g:"G"$"11111111-1111-1111-1111-111111111111"; h:"G"$"22222222-2222-2222-2222-222222222222"; later:.z.p+0D00:00:10; early:.z.p-0D00:10;
    sib:2026.01.02D10:00; sib2:2026.01.02D11:00;
    r:.qt.qetl.hdb_crash.run_state[enlist (later;h;sib;sib2);g];
    .qunit.assertEquals[r;(1b;20);"a sibling worker's claim on other hours recorded since: the killed append is repaired"];
    r:.qt.qetl.hdb_crash.run_state[enlist (early;g;2026.01.02D00:00;2026.01.02D01:00);g];
    .qunit.assertEquals[r;(1b;20);"an earlier window of the same run, recorded before the marker: repaired"];
    r:.qt.qetl.hdb_crash.run_state[enlist (later;g;sib;sib2);g];
    .qunit.assertTrue[.qt.qetl.hdb_crash.refused first r;"a claim of the same run recorded since: the marker outlived its append, refused"];
    r:.qt.qetl.hdb_crash.run_state[enlist (later;h;2026.01.02D00:00;2026.01.02D00:00:30);g];
    .qunit.assertEquals[r;(1b;20);"a sibling's claim over the very hours of the rows (it found none there): repaired, or every retry is refused for good"];
    chain:((later;g;2026.01.02D00:00;2026.01.02D00:00:30;later+0D00:01);(later+0D00:01;h;2026.01.02D00:00;2026.01.02D00:00:30));
    r:.qt.qetl.hdb_crash.run_state[chain;g];
    .qunit.assertTrue[.qt.qetl.hdb_crash.refused first r;"the append's own claim, since superseded by another run's overwrite: refused"];
    r:.qt.qetl.hdb_crash.run_state[enlist (later;h;sib;sib2);0Ng];
    .qunit.assertTrue[.qt.qetl.hdb_crash.refused first r;"a marker with no run: any claim since voids it"]};

/ The marker holds no timestamp of the rows, so a date before 2000 (negative in q) is repaired like any other.
.qt.qetl.hdb_crash.test_an_append_to_a_date_before_2000_leaves_a_marker_that_reads_back:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    old_rows:update time:1999.01.05D10:00:00+1000000*i from .qt.qetl.hdb_crash.rows[];
    m[`write][`hragged;old_rows];
    `.qt.qetl.hdb_crash.seen set ();
    old:.qetl.io.append_end;
    `.qetl.io.append_end set {[root;d;t] `.qt.qetl.hdb_crash.seen set .qetl.io.append_intent[root;d;t]};
    r:.[{x[`write][`hragged;y]; `ok};(m;update id:id+100 from old_rows);{x}];
    `.qetl.io.append_end set old;
    .qunit.assertEquals[(r;2#.qt.qetl.hdb_crash.seen);(`ok;20 20);"the rows held and the rows added"]};

/ finish does not sort a date a live process's failed append tore: it is cut first.
.qt.qetl.hdb_crash.test_finish_cuts_a_torn_date_before_it_sorts:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qetl.io.append_begin[root;2026.01.02;`hragged;20;3];
    .qt.qetl.hdb_crash.ragged[root;`time]; .qt.qetl.hdb_crash.ragged[root;`sym];
    m[`finish][::];
    b:.qetl.io.part_path[root;2026.01.02;`hragged];
    .qunit.assertEquals[{count get hsym `$x,"/",string y}[b] each `time`sym`id`k`px;5#20;"every column holds the 20 rows"];
    .qunit.assertEquals[`long$sum null (.qt.qetl.hdb_crash.read[root;`hragged])`px;0;"no nulls were sorted in"]};

/ retire drops the table's append marker with the table.
.qt.qetl.hdb_crash.test_a_dropped_table_takes_its_append_marker:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qetl.io.append_begin[root;2026.01.02;`hragged;20;3];
    .qetl.io.retire[root;2026.01.02;`hragged];
    .qunit.assertEquals[.qetl.io.append_intent[root;2026.01.02;`hragged];();"gone"]};

/ --- #2496: a later write restores a dead writer's retired copy first -----------

.qt.qetl.hdb_crash.keyed_rows:{[ids] ([] time:2026.01.02D10:00:00.000000000+(60000000000*ids); sym:(count ids)#`EURUSD; id:ids; px:(count ids)#1.1)}

/ A writer killed between the two renames leaves the date with no table and every row in
/ staging/old. A sibling writer under the root lock, which runs no recover, must put it back
/ before it reads the date - not read it as empty and then delete the retired copy in its swap.
.qt.qetl.hdb_crash.test_a_write_after_a_kill_between_renames_keeps_the_retired_rows:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    o:`on_conflict`row_key`time_column`range_from`range_to!(`upsert;`sym`id;`time;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000);
    m[`write_keyed][`hkeyed;.qt.qetl.hdb_crash.keyed_rows[1 2];o];
    fired:.qt.qetl.hdb_crash.kill_at[`live_retired;{[m;o;u] m[`write_keyed][`hkeyed;.qt.qetl.hdb_crash.keyed_rows[1 2 3];o]}[m;o]];
    m[`write_keyed][`hkeyed;.qt.qetl.hdb_crash.keyed_rows[enlist 4];o];
    got:.qt.qetl.hdb_crash.read[root;`hkeyed];
    .qunit.assertEquals[(fired;asc got`id);(1b;1 2 4);"the rows the killed writer retired are back, with the new key"];
    .qunit.assertEquals[key hsym `$(.qetl.io.staging root),"/old/2026.01.02";`symbol$();"and nothing is left in staging"]};

/ #2866: the owner killed between its finish's renames, then ANOTHER table's
/ finish on the same root. Its .Q.chk filled the date's missing table with an
/ empty one, and the owner's recover took the fill for a replacement and
/ deleted the retired rows.
.qt.qetl.hdb_crash.test_another_tables_finish_does_not_fill_over_a_retired_partition:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    o:`on_conflict`row_key`time_column`range_from`range_to!(`upsert;`sym`id;`time;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000);
    / a later date holding the table too: .Q.chk fills from the last date's tables
    next_day:update time:time+1D from .qt.qetl.hdb_crash.keyed_rows[7 8];
    m[`write_keyed][`hkeyed;.qt.qetl.hdb_crash.keyed_rows[1 2],next_day;o]; m[`finish][];
    m[`write_keyed][`hkeyed;.qt.qetl.hdb_crash.keyed_rows[enlist 3];o];
    fired:.qt.qetl.hdb_crash.kill_at[`live_retired;{[m;u] m[`finish][]}[m]];
    / the killed process is gone, and what it had touched with it
    delete from `.qetl.io.touched where tbl=`hkeyed;
    m[`write_keyed][`hother;update time:time+1D from .qt.qetl.hdb_crash.keyed_rows[enlist 9];o]; m[`finish][];
    m[`recover][`hkeyed;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000];
    got:.qt.qetl.hdb_crash.read[root;`hkeyed];
    .qunit.assertEquals[(fired;asc got`id);(1b;1 2 3);"the retired rows are back, not a .Q.chk fill"];
    .qunit.assertEquals[key hsym `$(.qetl.io.staging root),"/old/2026.01.02";`symbol$();"and nothing is left in staging"]};

/ --- #2187: every path is one shell word -------------------------------------

.qt.qetl.hdb_crash.test_a_root_with_a_space_touches_only_its_own_paths:{[t]
    base:first system"mktemp -d";
    system"mkdir -p '",base,"/uqf/hdb' '",base,"/uqf prod'";
    (hsym `$base,"/uqf/hdb/precious.txt") 0: enlist "precious";
    root:hsym `$base,"/uqf prod/hdb";
    system"mkdir -p '",base,"/uqf prod/hdb'";
    m:.qetl.io.hdb[root;`time];
    m[`write][`hcrash;.qt.qetl.hdb_crash.rows[]];
    opts:`on_conflict`row_key`time_column`range_from`range_to!(`replace;`sym`time;`time;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000);
    m[`write_keyed][`hcrash;.qt.qetl.hdb_crash.rows[];opts];
    m[`finish][::];
    sweep:.qetl.io.sweep_staging[root;`hcrash];
    retired:.qetl.io.retire[root;2026.01.02;`hcrash];
    .qunit.assertEquals[(key hsym `$base,"/uqf/hdb";key hsym `$base,"/uqf";sweep;retired);
        (enlist `precious.txt;enlist `hdb;0;1b);"the sibling directory survives every step"];
    .qunit.assertEquals[(key hsym `$base,"/prod";asc key hsym `$base,"/uqf prod");(();asc (`hdb;`$"hdb.staging";`$"hdb.write.size"));"nothing stray beside it: the staging area and the sym file's recorded size"]};

/ --- #2274: the repair a recovery reports is on the storage channel ------------

.qt.qetl.hdb_crash.test_a_recovery_reports_its_repair_on_the_storage_channel:{[t]
    rm:.qt.qetl.hdb_crash.written[]; m:rm 1;
    .qt.qetl.hdb_crash.kill_at[`live_retired;{[m;u] m[`finish][::]}[m]];
    `.qetl.io.touched set 0#.qetl.io.touched;
    lines:.qt.support.captured_log[0b;{[m;u] .qt.qetl.hdb_crash.window m}[m]];
    repaired:lines where lines[;2]~\:"repaired partitions a killed write left behind";
    .qunit.assertEquals[(count repaired;distinct repaired[;1]);(1;enlist `storage);
        "one repair line, on the storage channel, not under a component name"]};

/ --- #2285: one sym, at the HDB root -----------------------------------------

/ Every file called sym anywhere under the root, as paths relative to it. A table with a symbol
/ column named sym has a column file of that name, so those are excluded by looking only at the
/ levels a sym FILE can wrongly sit at: the root itself and the date folders.
.qt.qetl.hdb_crash.stray_syms:{[root]
    r:1_string root;
    all_found:system "find ",r," -name sym -type f";
    rel:(1+count r)_/:all_found;
    rel where 2>=count each "/" vs/: rel}

/ After a first write and an append into the same date, the only sym FILE is the root's, and the
/ symbols still decode to what was written. KDB-X refuses an HDB with a sym inside a partition.
.qt.qetl.hdb_crash.test_a_write_leaves_one_sym_at_the_root_and_none_in_a_partition:{[t]
    rm:.qt.qetl.hdb_crash.written[]; root:rm 0; m:rm 1;
    base:.qt.qetl.hdb_crash.rows[];
    more:base;
    more[`id]:100+base`id;
    more[`sym]:`$"t",/:string (base`id) mod 3;
    m[`write][`hcrash;more];
    m[`finish][::];
    .qunit.assertEquals[.qt.qetl.hdb_crash.stray_syms root;enlist "sym";"the HDB root holds the only sym file"];
    got:.qt.qetl.hdb_crash.read[root;`hcrash];
    .qunit.assertEquals[count got;2*.qt.qetl.hdb_crash.n;"both writes are in the partition"];
    .qunit.assertEquals[asc distinct got`sym;asc distinct (.qt.qetl.hdb_crash.rows[]`sym),more`sym;"the symbols decode to what was written"]};

/ --- #3151: one staging area per root, however the root is spelled ----------

.qt.qetl.hdb_crash.test_every_spelling_of_a_root_shares_one_staging_area:{[t]
    s:1_string .qt.qetl.hdb_crash.root[];
    spellings:hsym `$(s,"/hdb";s,"/hdb/";s,"/./hdb";s,"/x/../hdb");
    .qunit.assertEquals[count distinct .qetl.io.staging each spellings;1;"one staging area, as there is one lock"];
    .qunit.assertEquals[first .qetl.io.staging each spellings;(-11_.qetl.io.hdb_lock first spellings),".staging";
        "beside the root's lock, never inside the root"]};

/ A writer killed between the swap's renames under one spelling; the next writer under another must
/ still find and restore what it left in staging/old - not write the date afresh over it.
.qt.qetl.hdb_crash.test_a_write_under_another_spelling_keeps_the_retired_rows:{[t]
    s:1_string .qt.qetl.hdb_crash.root[];
    system"mkdir -p ",s,"/hdb";
    plain:hsym `$s,"/hdb"; slashed:hsym `$s,"/hdb/";
    o:`on_conflict`row_key`time_column`range_from`range_to!(`upsert;`sym`id;`time;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000);
    m:.qetl.io.hdb[plain;`time];
    m[`write_keyed][`hspell;.qt.qetl.hdb_crash.keyed_rows[1 2];o];
    fired:.qt.qetl.hdb_crash.kill_at[`live_retired;{[m;o;u] m[`write_keyed][`hspell;.qt.qetl.hdb_crash.keyed_rows[1 2 3];o]}[m;o]];
    .qetl.io.hdb[slashed;`time][`write_keyed][`hspell;.qt.qetl.hdb_crash.keyed_rows[enlist 4];o];
    .qunit.assertEquals[(fired;asc .qt.qetl.hdb_crash.read[plain;`hspell]`id);(1b;1 2 4);
        "the retired rows are back, with the new key"]};

/ Only PeachQ reaches this from a trim (KDB-X maps a nested column whose data is short), so the refusal is called by name here.
.qt.qetl.hdb_crash.test_a_column_that_cannot_be_read_is_refused_by_name:{[t]
    old:.qetl.log.ch.err; `.qt.qetl.hdb_crash.said set "";
    `.qetl.log.ch.err set {[c;m;x] `.qt.qetl.hdb_crash.said set m};
    r:{.[.qetl.io.refuse_unreadable;(`hnest;2026.01.02;"/hdb/2026.01.02/hnest";`time`note;5 0N;x);{x}]} each 10b;
    `.qetl.log.ch.err set old;
    .qunit.assertTrue[all r like\: "refused: /hdb/2026.01.02/hnest has a column that cannot be read (note)*";"names the column"];
    .qunit.assertTrue[(.qt.qetl.hdb_crash.said like "*Restore note (and note#) from a backup*") and not .qt.qetl.hdb_crash.said like "*KDB-X*";"with no marker the only way back is a backup"]};

/ A killed append's marker outlives a rebuild of the date by a writer that does not know it (`uqs data replay`: TorQ's clean
/ deletes the table, then writes it anew). The marker speaks of the partition it was written for: the rebuilt one keeps every row.
.qt.qetl.hdb_crash.rebuilt:{[kill_after_first_column]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qetl.io.append_begin[root;2026.01.02;`hragged;20;5];
    if[kill_after_first_column; .qt.qetl.hdb_crash.ragged[root;`time]];
    p:.qetl.io.part_path[root;2026.01.02;`hragged]; system "rm -rf ",p;
    b:.qt.qetl.hdb_crash.rows[],.qt.qetl.hdb_crash.rows[] 0 1 2 3 4;
    (hsym `$p,"/") set .Q.en[root;`sym`time xasc b];
    trimmed:.qetl.io.align_part[root;2026.01.02;`hragged];
    (root;trimmed;count get hsym `$p,"/time";.qetl.io.append_intent[root;2026.01.02;`hragged])}

.qt.qetl.hdb_crash.test_a_stale_append_marker_does_not_cut_a_rebuilt_date:{[t]
    r:.qt.qetl.hdb_crash.rebuilt[0b];
    .qunit.assertEquals[r 1 2 3;(0b;25;());"killed before its first column: all 25 rows kept, the marker dropped"];
    r:.qt.qetl.hdb_crash.rebuilt[1b];
    .qunit.assertEquals[r 1 2 3;(0b;25;());"killed after a column: likewise"]};
