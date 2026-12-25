/ test_io_hdb_unclaimed.q - a native writer, which takes no claim, at a partition while uqf rewrites it (.qt.qetl.io.unclaimed).
/ .
/ The other writer appends at a named step of the rewrite (.qetl.io.step), so every case is one interleaving and the
/ same each time; whatever the interleaving, its rows are there afterwards, once each and whole.

.qt.qetl.io.unclaimed.day:2026.01.02

/ n rows from id `from`, every column a function of the id.
.qt.qetl.io.unclaimed.rows:{[from;n]
    id:from+til n;
    ([] time:2026.01.02D00:00:00.000000000+1000000*neg[id] mod 1000; sym:`$"s",/:string id mod 5; id:id; k:id*3)}

/ A root holding forty rows, sorted and finished, with its manager.
.qt.qetl.io.unclaimed.fresh:{[]
    root:`$":",first system"mktemp -d";
    m:.qetl.io.hdb[root;`time];
    m[`write][`hun;.qt.qetl.io.unclaimed.rows[0;40]];
    m[`finish][::];
    (root;m)}

/ The other writer: an upsert straight into the live directory.
.qt.qetl.io.unclaimed.native:{[root;from] (hsym `$.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun],"/") upsert .Q.en[root;.qt.qetl.io.unclaimed.rows[from;3]]}

/ Run f with the other writer appending three rows the first `times` times step `name` is passed.
.qt.qetl.io.unclaimed.beside:{[root;name;times;f]
    `.qt.qetl.io.unclaimed.wrote set 0;
    `.qetl.io.step set {[root;name;times;s]
        if[(s=name) and .qt.qetl.io.unclaimed.wrote<times;
            .qt.qetl.io.unclaimed.native[root;1010+10*.qt.qetl.io.unclaimed.wrote]; `.qt.qetl.io.unclaimed.wrote set .qt.qetl.io.unclaimed.wrote+1]}[root;name;times];
    r:@[f;::;{[e] e}];
    `.qetl.io.step set {[name] (::)};
    r}

/ The ids the date holds, ascending - refused as a test failure when a row's columns are not its own.
.qt.qetl.io.unclaimed.held:{[root]
    p:.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun];
    c:get hsym `$p,"/.d";
    / positions against the root's own file: the process's `sym may be another suite's
    dom:get ` sv root,`sym;
    t:flip c!{[p;dom;c] v:get hsym `$p,"/",string c; $[c=`sym; dom "j"$v; v til count v]}[p;dom] each c;
    if[not (all t[`k]=3*t`id) and all t[`sym]=`$"s",/:string t[`id] mod 5; '"crossed rows"];
    asc t`id}

.qt.qetl.io.unclaimed.setUp_quick:{[] `.qetl.io.touched set 0#.qetl.io.touched; `.qetl.io.rewrite_pauses set 0 0 0f}
.qt.qetl.io.unclaimed.tearDown_release:{[] `.qetl.io.rewrite_pauses set 0.05 0.2 0.5; `.qetl.io.step set {[name] (::)}}

.qt.qetl.io.unclaimed.finish:{[root;m;ignored] `.qetl.io.touched upsert (root;.qt.qetl.io.unclaimed.day;`hun); m[`finish][::]}

/ race.q: rows appended while the staged copy was sorted went with the old directory
.qt.qetl.io.unclaimed.test_rows_appended_while_a_date_is_sorted_are_kept_and_sorted_too:{[t]
    {[name]
        x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
        .qt.qetl.io.unclaimed.beside[root;name;1;.qt.qetl.io.unclaimed.finish[root;x 1]];
        .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],1010 1011 1012;string[name],": every row of both"];
        .qunit.assertEquals[attr get hsym `$.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun],"/sym";`p;"and the date is sorted, by a second attempt"]} each `staged`sorted;};

/ between the two renames the append finds no table, and begins one of its own where the replacement is to go
.qt.qetl.io.unclaimed.test_rows_appended_between_the_renames_join_the_date:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
    .qt.qetl.io.unclaimed.beside[root;`live_retired;1;.qt.qetl.io.unclaimed.finish[root;x 1]];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],1010 1011 1012;"every row of both"];
    .qunit.assertEquals[key hsym `$.qetl.io.staging[root],"/quarantine/2026.01.02";`symbol$();"nothing is left aside"]};

/ The same with our process killed there: the next write took the other writer's table for the replacement, and deleted the
/ parked date - every row but the appended ones.
.qt.qetl.io.unclaimed.test_a_date_parked_by_a_kill_and_begun_by_another_process_is_joined:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
    `.qetl.io.step set {[s] if[s=`live_retired; '"killed"]};
    @[.qt.qetl.io.unclaimed.finish[root;x 1];::;{[e] e}];
    `.qetl.io.step set {[name] (::)}; `.qetl.io.touched set 0#.qetl.io.touched;
    .qt.qetl.io.unclaimed.native[root;1010];
    (x 1)[`recover][`hun;2026.01.02D00:00;2026.01.03D00:00];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],1010 1011 1012;"every row of both"];
    / with no replacement staged the live table is the one that landed, or a removed date begun again
    .qetl.io.sh["mkdir -p";.qetl.io.staging[root],"/old/2026.01.02"]; .qetl.io.sh["cp -R";(.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun];.qetl.io.staged[root;`old;.qt.qetl.io.unclaimed.day;`hun])];
    .qetl.io.restore_retired[root;`hun];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],1010 1011 1012;"and the parked copy goes"]};

/ a writer refused half way through that: its one column cannot be matched to the date's others, and is kept
.qt.qetl.io.unclaimed.test_half_an_append_between_the_renames_is_kept_aside_and_named:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
    `.qetl.io.step set {[root;s] if[s=`live_retired; (hsym `$.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun],"/id") upsert 7 8 9; `.qetl.io.step set {[s] (::)}]}[root];
    r:@[.qt.qetl.io.unclaimed.finish[root;x 1];::;{[e] e}];
    kept:key hsym `$q:.qetl.io.staging[root],"/quarantine/2026.01.02";
    .qunit.assertEquals[r like "*rows another process appended while it was being swapped are in *";1b;"refused, naming where they are"];
    .qunit.assertEquals[(count kept;get hsym `$q,"/",string[first kept],"/id");(1;7 8 9);"they are there"];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;til 40;"and the date is as it was"]};

/ a writer that never pauses is not outrun: the rows matter more than the order
.qt.qetl.io.unclaimed.test_a_date_that_keeps_changing_is_left_whole_and_unsorted:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
    .qt.qetl.io.unclaimed.beside[root;`staged;99;.qt.qetl.io.unclaimed.finish[root;x 1]];
    n:.qt.qetl.io.unclaimed.wrote;
    .qunit.assertEquals[n;4;"it was tried a few times"];
    .qunit.assertEquals[count .qt.qetl.io.unclaimed.held root;40+3*n;"every row is there"];
    .qunit.assertEquals[.qetl.io.is_finished[root;.qt.qetl.io.unclaimed.day;`hun];0b;"the date reads as unfinished"];
    .qunit.assertEquals[key hsym `$.qetl.io.staging[root],"/new/2026.01.02";`symbol$();"no staged copy is left"]};

/ upsert and replace resolve against the date as they read it, and wrote that back
.qt.qetl.io.unclaimed.test_rows_appended_during_a_keyed_write_are_kept:{[t]
    {[strategy]
        x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
        / ids 1 and 2 are there: a rewrite, not an append
        b:.qt.qetl.io.unclaimed.rows[1;2];
        / the window holds those two rows alone
        o:`on_conflict`row_key`time_column`range_from`range_to!(strategy;enlist `id;`time;min b`time;1+max b`time);
        r:.qt.qetl.io.unclaimed.beside[root;`staged;1;{[m;b;o;x] m[`write_keyed][`hun;b;o]}[x 1;b;o]];
        .qunit.assertEquals[(r;.qt.qetl.io.unclaimed.wrote);(2;1);string[strategy],": written, with an append beside it"];
        .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],1010 1011 1012;string[strategy],": ours and theirs, once each"]} each `upsert`replace;};

/ the first write of a date replaced whatever had appeared there since it looked
.qt.qetl.io.unclaimed.test_a_first_write_appends_to_a_date_another_process_began:{[t]
    root:`$":",first system"mktemp -d"; m:.qetl.io.hdb[root;`time];
    .qt.qetl.io.unclaimed.beside[root;`staged;1;{[m;x] m[`write][`hun;.qt.qetl.io.unclaimed.rows[0;4]]}[m]];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[4],1010 1011 1012;"both writers' rows"]};

/ Two appends in place lose nothing, but one column took the other's rows before ours and the next after them.
.qt.qetl.io.unclaimed.test_an_append_that_crossed_ours_is_lined_up_again:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0; p:.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun];
    ours:.Q.en[root;.qt.qetl.io.unclaimed.rows[100;2]]; theirs:.Q.en[root;.qt.qetl.io.unclaimed.rows[200;3]];
    {[p;ours;theirs;c] f:hsym `$p,"/",string c; f set (`#get f),$[not c=`k; ours[c],theirs c; theirs[c],ours c]}[p;ours;theirs] each cols ours;
    .qunit.assertThrows[.qt.qetl.io.unclaimed.held;root;"crossed rows";"as the two writers left it"];
    .qunit.assertEquals[.qetl.io.realign[root;.qt.qetl.io.unclaimed.day;`hun;40;ours];1b;"seen"];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],100 101 200 201 202;"and every row is whole again"];
    / of two columns' values that repeat, one is settled by its neighbors and the other, at the end, by nothing
    .qunit.assertEquals[.qetl.io.placed[(1 2 3 1 9;`a`b`c`a`b;7 8 9 6 5);(enlist 0;0 3;enlist 0);2];0 0 0;"its neighbors agree"];
    .qunit.assertEquals[.qetl.io.placed[(1 2 3 1 9;`a`b`c`a`b);(enlist 0;0 3);2];0 0N;"nothing decides, so it is not guessed"];
    .qunit.assertEquals[.qetl.io.placed[(1 2 3 1;`a`a`a`a);(enlist 1;0 1 2);2];1 0;"any place gives the same"];
    n:.qetl.io.part_rows[root;.qt.qetl.io.unclaimed.day;`hun];
    .qunit.assertEquals[.qetl.io.realign[root;.qt.qetl.io.unclaimed.day;`hun;n-2;ours];0b;"ours come last, so a second look finds nothing"]};

/ Taking p# off a column rewrote its file under whoever was appending to it.
.qt.qetl.io.unclaimed.test_an_attribute_comes_off_without_dropping_what_was_appended:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0; f:hsym `$.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun],"/sym";
    w:.qetl.io.swap_step;
    / the other writer gets in after the file was noted, once
    `.qt.qetl.io.unclaimed.once set 1b;
    `.qetl.io.swap_step set {[w;root;f;a] if[("over"~a 0) and .qt.qetl.io.unclaimed.once; `.qt.qetl.io.unclaimed.once set 0b; f upsert 1#get f]; w a}[w;root;f];
    r:.[.qetl.io.strip_attribute;(root;.qt.qetl.io.unclaimed.day;`hun;`sym);{[e] e}];
    `.qetl.io.swap_step set w;
    .qunit.assertEquals[(r;attr get f;count get f);(1b;`;41);"off, with the row appended meanwhile"]};

/ A native append leaves the columns uneven while it runs, and a trim took that for one that was killed.
.qt.qetl.io.unclaimed.test_an_append_still_running_is_waited_for_not_trimmed:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0; p:.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun];
    new:.Q.en[root;.qt.qetl.io.unclaimed.rows[300;3]]; side:p,".side/"; (hsym `$side) set new;
    / half of it now, the rest from another process in a moment
    {[p;new;c] f:hsym `$p,"/",string c; f set (`#get f),new c}[p;new] each `time`sym;
    {[p;new;c] (hsym `$p,".side/",string c) set (`#get hsym `$p,"/",string c),new c}[p;new] each `id`k;
    system "(sleep 0.4; cp ",side,"id ",p,"/id; cp ",side,"k ",p,"/k) >/dev/null 2>&1 &";
    r:.qetl.io.align_part[root;.qt.qetl.io.unclaimed.day;`hun];
    system "rm -r ",side;
    .qunit.assertEquals[r;0b;"nothing was trimmed"];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],300 301 302;"and the append is whole"]};
