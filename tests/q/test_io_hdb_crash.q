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
    .qunit.assertTrue[(0<count ss[msg;"uqs data compress --offline --apply --quiesced --hdb "]) and 0<count ss[msg;"--table hcrash --date 2026.01.02 --tmp-dir '",tmp,"'\n"];"and the command that reruns it, with the --tmp-dir it was given"];
    .qunit.assertEquals[last msg;"\n";"the text ends with a newline"];
    .qunit.assertEquals[(not ()~key hsym `$base,"/time";()~key hsym `$(.qetl.io.staging root),"/quarantine");(1b;1b);"the partition stays"];
    / the recovery, followed literally: the mv, the rm of the journal entry
    cmds:"\n" vs msg;
    {system 2_x} each cmds where {x like "  mv *"} each cmds;
    {system 2_x} each cmds where {x like "  rm -f *"} each cmds;
    .qt.qetl.hdb_crash.window m;
    .qunit.assertEquals[(count get hsym `$base,"/px";()~key hsym `$(.qetl.io.staging root),"/quarantine");(20;1b);"the marker is stale, nothing is set aside, and the original column is back"]};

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

/ Another partition's claim over the same hours covers other rows: the torn tail is still cut.
.qt.qetl.hdb_crash.test_another_partitions_claim_over_the_same_hours_does_not_stop_the_repair:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root;`time]; .qt.qetl.hdb_crash.ragged[root;`sym];
    r:.qt.qetl.hdb_crash.with_claim[`elsewhere;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[root]];
    .qunit.assertEquals[(r;count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/time");(1b;20);"cut to the shortest"];
    root2:.qt.qetl.hdb_crash.root[]; m2:.qetl.io.hdb[root2;`time];
    m2[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
    .qt.qetl.hdb_crash.ragged[root2;`time]; .qt.qetl.hdb_crash.ragged[root2;`sym];
    / the last row's sym is s3 (id 13): a claim of that partition covers what would be cut
    r:.[{[x;ps] .qt.qetl.hdb_crash.with_claim[ps;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[x]]};(root2;`s3);{x}];
    .qunit.assertTrue[r like "*the ledger covers*";"a claim of a partition among the tail's syms does stop it"]};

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

/ Whichever symbol column partitions the table is compared with the claim's partition, not only `sym`.
.qt.qetl.hdb_crash.test_the_claims_partition_is_compared_with_every_symbol_column_of_the_tail:{[t]
    root:.qt.qetl.hdb_crash.root[];
    .qt.qetl.hdb_crash.manual[root;`time`feed`px;30 30 21];
    r:.[{[x;p] .qt.qetl.hdb_crash.with_claim[p;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[x]]};(root;`fill);{x}];
    .qunit.assertTrue[r like "*the ledger covers*";"a claim of the partition `fill, the value of the tail's feed, stops the cut"];
    .qt.qetl.hdb_crash.manual[root;`time`feed`px;30 30 21];
    r:.qt.qetl.hdb_crash.with_claim[`quote;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[root]];
    .qunit.assertEquals[r;1b;"another feed's claim over the same hours does not"]};

/ A killed append is repaired whatever the table looks like: finished, without sym, or with `time` not its first column.
.qt.qetl.hdb_crash.test_a_finished_table_without_sym_is_repaired:{[t]
    root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
    m[`write][`hragged;([] time:2026.01.02D00:00:00.000000000+1000000*til 20; id:til 20; px:(til 20)%7)]; m[`finish][::];
    .qt.qetl.hdb_crash.ragged[root;`px];
    r:.qetl.io.align_part[root;2026.01.02;`hragged];
    .qunit.assertEquals[(r;count get hsym `$(.qetl.io.part_path[root;2026.01.02;`hragged]),"/px");(1b;20);"trimmed: a finished table is no reason to keep a torn tail"]};

.qt.qetl.hdb_crash.test_a_tail_with_no_time_in_the_long_columns_is_cut:{[t]
    root:.qt.qetl.hdb_crash.root[];
    base:.qetl.io.part_path[root;2026.01.02;`hragged]; system"mkdir -p ",base;
    (hsym `$base,"/.d") set `id`time`px;
    (hsym `$base,"/id") set til 23; (hsym `$base,"/time") set 2026.01.02D00:00:00.000000000+1000000*til 20; (hsym `$base,"/px") set 1f*til 20;
    r:.qt.qetl.hdb_crash.with_claim[`;{[x;u] .qetl.io.align_part[x;2026.01.02;`hragged]}[root]];
    .qunit.assertEquals[(r;count get hsym `$base,"/id");(1b;20);"the rows past the shortest column have no time: nothing to be covered"]};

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
    / and one whose window meets the day but wrote another date does not cover it
    r:.qt.qetl.hdb_crash.under_ledger[.qt.qetl.hdb_crash.ledger_claim[`hcrash;`;2026.01.06D00:00;2026.01.07D00:00;20;enlist 2026.01.07];{[x;u] .qetl.io.quarantine_incomplete[x;2026.01.06;`hcrash]}[root]];
    .qunit.assertEquals[(r;()~key hsym `$base);(1b;1b);"set aside, its rows are another date's"]};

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

/ The torn tail of a killed append is repaired when the claims over the day provably hold none of it - however the claim's hours
/ overlap the tail: an empty window's claim, or an older release's claim of the rows already there, is no claim on rows
/ the killed append wrote. A claim of more rows than the columns hold, or a remainder (rows unknown), still refuses.
.qt.qetl.hdb_crash.test_a_torn_tail_the_claims_provably_do_not_hold_is_cut:{[t]
    {[claim;want]
        root:.qt.qetl.hdb_crash.root[]; m:.qetl.io.hdb[root;`time];
        m[`write][`hragged;.qt.qetl.hdb_crash.rows[]];
        .qt.qetl.hdb_crash.ragged[root;`time]; .qt.qetl.hdb_crash.ragged[root;`sym];
        r:@[{.qt.qetl.hdb_crash.under_ledger[x;{[root;u] .qetl.io.align_part[root;2026.01.02;`hragged]}[y]]}[claim];root;{x}];
        .qunit.assertEquals[$[1b~r;`cut;r like "*the ledger covers*";`refused;`other];want;"the claim's verdict"]}'[
        (.qt.qetl.hdb_crash.ledger_of[`hragged;`;0];                 / an empty window, restated
         .qt.qetl.hdb_crash.ledger_of[`hragged;`;20];                / the 20 rows the partition held
         .qt.qetl.hdb_crash.ledger_of[`hragged;`;23];                / more than the shortest column holds: one is lost
         .qt.qetl.hdb_crash.ledger_remainder`hragged);
        `cut`cut`refused`refused]};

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
    .qunit.assertEquals[(key hsym `$base,"/prod";asc key hsym `$base,"/uqf prod");(();asc (`hdb;`$"hdb.staging"));"nothing stray beside it"]};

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
