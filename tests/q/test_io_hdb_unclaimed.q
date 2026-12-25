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
    `.qetl.io.step set .qetl.io.no_step;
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
.qt.qetl.io.unclaimed.tearDown_release:{[] `.qetl.io.rewrite_pauses set 0.05 0.2 0.5; `.qetl.io.step set .qetl.io.no_step}

.qt.qetl.io.unclaimed.finish:{[root;m;ignored] `.qetl.io.touched upsert (root;.qt.qetl.io.unclaimed.day;`hun); m[`finish][::]}

/ race.q: rows appended while the staged copy was sorted went with the old directory
.qt.qetl.io.unclaimed.test_rows_appended_while_a_date_is_sorted_are_kept_and_sorted_too:{[t]
    {[name]
        x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
        .qt.qetl.io.unclaimed.beside[root;name;1;.qt.qetl.io.unclaimed.finish[root;x 1]];
        .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],1010 1011 1012;string[name],": every row of both"];
        .qunit.assertEquals[attr get hsym `$.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun],"/sym";`p;"and the date is sorted, by a second attempt"]} each `staged`sorted;};

/ An error's text, or the result as text.
.qt.qetl.io.unclaimed.text:{[f] @[{[f] -3!f[]};f;{[e] e}]}

/ What each copy of the date holds, live then retired, by id.
.qt.qetl.io.unclaimed.both:{[root] {asc get hsym `$x,"/id"} each (.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun];.qetl.io.staged[root;`old;.qt.qetl.io.unclaimed.day;`hun])}

/ Between the two renames the append finds no table, and begins one of its own. Nothing can tell later which rows are
/ whose, so nothing is joined or deleted, in the run it happens to or - our process killed there - in the next: the next
/ write took the other writer's table for the replacement and deleted the retired date, every row but the appended ones.
.qt.qetl.io.unclaimed.test_a_table_begun_between_the_renames_is_kept_beside_the_date_and_every_write_refused:{[t]
    {[killed]
        x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
        `.qetl.io.step set {[root;killed;s] if[s=`live_retired; .qt.qetl.io.unclaimed.native[root;1010]; if[killed; '"killed"]]}[root;killed];
        r:.qt.qetl.io.unclaimed.text .qt.qetl.io.unclaimed.finish[root;x 1];
        `.qetl.io.step set .qetl.io.no_step; `.qetl.io.touched set 0#.qetl.io.touched;
        if[not killed; .qunit.assertEquals[r like "hdb: hun on 2026.01.02 has two copies. *";1b;"the finish says so"]];
        (x 1)[`recover][`hun;2026.01.02D00:00;2026.01.03D00:00];
        e:.[x[1]`write;(`hun;.qt.qetl.io.unclaimed.rows[50;2]);{[e] e}];
        .qunit.assertEquals[e like "hdb: hun on 2026.01.02 has two copies. *";1b;"a write to the date is refused"];
        .qunit.assertThrows[.qetl.io.retire[root;.qt.qetl.io.unclaimed.day];`hun;"hdb: hun on 2026.01.02 has two copies. *";"nor is it removed"];
        .qunit.assertEquals[.qt.qetl.io.unclaimed.both root;(1010 1011 1012;til 40);"both copies are whole"]} each 01b;};

/ A date left in two copies: another process began a table in the gap ("theirs"), or an older uqs died before it deleted the
/ retired copy, and left no record ("ours").
.qt.qetl.io.unclaimed.in_two:{[root;live]
    d:.qt.qetl.io.unclaimed.day; l:.qetl.io.part_path[root;d;`hun]; o:.qetl.io.staged[root;`old;d;`hun];
    .qetl.io.sh["mkdir -p";.qetl.io.staging[root],"/old/2026.01.02"]; .qetl.io.sh["cp -Rp";(l;o)];
    if[live=`theirs; .qetl.io.sh["rm -r";l]; .qt.qetl.io.unclaimed.native[root;1010]];
    (l;o)}

/ One such date stopped `uqs data alter` and `check --apply` over the whole root: they load no logger, and its missing
/ name was thrown on as if the date could not be read.
.qt.qetl.io.unclaimed.test_a_date_in_two_copies_does_not_stop_a_tool_that_loads_no_logger:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0; .qt.qetl.io.unclaimed.in_two[root;`ours];
    err:.qetl.log.ch.err; `.qetl.log.ch.err set {[channel;msg;ctx] '".qetl.log.ch.err"};
    r:@[.qetl.io.restore_every_retired;root;{[e] e}];
    `.qetl.log.ch.err set err;
    .qunit.assertEquals[r;0;"the others go on"]};

/ The way out the refusal prints, to the letter: moved back over a live table, the retired one landed inside it.
.qt.qetl.io.unclaimed.test_the_way_out_of_two_copies_works_as_it_is_written:{[t]
    {[live]
        x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
        p:.qt.qetl.io.unclaimed.in_two[root;live]; l:p 0; o:p 1;
        e:.[x[1]`write;(`hun;.qt.qetl.io.unclaimed.rows[50;2]);{[e] e}];
        .qunit.assertEquals[e like "*If the live one has every row, delete the retired one; if not, move the live one aside, add the rows only it has to the retired one, and move that back. Retired: *";1b;"it says how"];
        $[live=`ours; .qetl.io.sh["rm -r";o];
          [.qetl.io.sh["mv";(l;aside:(1_string root),".aside")];
           (hsym `$o,"/") upsert select from get hsym `$aside,"/";
           .qetl.io.sh["mv";(o;l)]]];
        x[1][`write][`hun;.qt.qetl.io.unclaimed.rows[50;2]];
        .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],50 51,$[live=`ours; (); 1010 1011 1012];string[live],": every row, and it is written again"]} each `ours`theirs;};

/ A relative link leads nowhere once it is renamed, so its table was refused every time as written to by another process.
.qt.qetl.io.unclaimed.test_a_table_directory_that_is_a_relative_link_is_rewritten_where_it_points:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0; l:.qetl.io.part_path[root;.qt.qetl.io.unclaimed.day;`hun];
    real:(1_string root),".real"; .qetl.io.sh["mv";(l;real)];
    .qetl.io.sh["ln -s";("../../",last["/" vs 1_string root],".real";l)];
    x[1][`write][`hun;.qt.qetl.io.unclaimed.rows[50;2]]; x[1][`finish][::];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],50 51;"written and finished"];
    .qunit.assertEquals[(attr get hsym `$real,"/sym";first system "readlink ",l);(`p;"../../",last["/" vs 1_string root],".real");"where the link points, and it still does"]};

/ On another volume the date is deleted once it is copied to staging: with that copy gone by then, it was the last one.
.qt.qetl.io.unclaimed.test_a_date_on_another_volume_is_not_deleted_when_its_copy_is_gone:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
    script:.qetl.io.swap_script;
    `.qetl.io.swap_script set "BEGIN{*CORE::GLOBAL::rename=sub{my($x,$y)=@_;if(($x=~/staging/)!=($y=~/staging/)){$!=18;return 0}my $r=CORE::rename($x,$y);if($y=~/uqf-/&&!-e \"$ARGV[4].once\"){mkdir \"$ARGV[4].once\";system(\"rm\",\"-rf\",$ARGV[3])}$r}}",script;
    `.qetl.io.step set {[s] if[s=`live_retired; '"killed"]};
    r:.qt.qetl.io.unclaimed.text .qt.qetl.io.unclaimed.finish[root;x 1];
    `.qetl.io.step set .qetl.io.no_step; `.qetl.io.swap_script set script; `.qetl.io.touched set 0#.qetl.io.touched;
    (x 1)[`recover][`hun;2026.01.02D00:00;2026.01.03D00:00];
    .qunit.assertEquals[(r;.qt.qetl.io.unclaimed.held root);("killed";til 40);"every row"]};

/ Our own replacement landed and only the deleting of the retired copy was lost: joined to it, the day was doubled.
.qt.qetl.io.unclaimed.test_a_kill_after_the_replacement_landed_neither_doubles_nor_loses_the_date:{[t]
    {[far]
        x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
        script:.qetl.io.swap_script;
        / a rename between the staging area and the root fails as it does between two filesystems
        if[far; `.qetl.io.swap_script set "BEGIN{*CORE::GLOBAL::rename=sub{my($x,$y)=@_;if(($x=~/staging/)!=($y=~/staging/)){$!=18;return 0}CORE::rename($x,$y)}}",script];
        {[root;m;at]
            `.qetl.io.step set {[at;s] if[s=at; '"killed"]}[at];
            .qunit.assertEquals[.qt.qetl.io.unclaimed.text .qt.qetl.io.unclaimed.finish[root;m];"killed";string[at],": killed there"];
            `.qetl.io.step set .qetl.io.no_step; `.qetl.io.touched set 0#.qetl.io.touched;
            / another process appends to it in the meantime
            if[at=`swapped_in; .qt.qetl.io.unclaimed.native[root;1010]];
            m[`recover][`hun;2026.01.02D00:00;2026.01.03D00:00];
            .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],$[at=`swapped_in; 1010 1011 1012; ()];string[at],": every row, once"];
            .qunit.assertEquals[count each key each hsym `$(.qetl.io.staging[root],"/"),/:("old/2026.01.02";"new/2026.01.02";"swap");0 0 0;string[at],": and nothing is left in staging"]}[root;x 1] each `live_retired`swapped_in;
        / an append to a finished date takes its attribute off, one file over another
        x[1][`write][`hun;.qt.qetl.io.unclaimed.rows[50;2]];
        .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;asc til[40],50 51 1010 1011 1012;"and it is appended to"];
        .qunit.assertEquals[key hsym `$1_string[root],"/2026.01.02";enlist `hun;"nothing is left beside the table"];
        `.qetl.io.swap_script set script} each 01b;};

/ A writer that has a file of the partition open writes into the retired copy: with that copy deleted its rows were gone.
.qt.qetl.io.unclaimed.test_rows_written_into_a_retired_copy_are_kept_and_named_by_every_run:{[t]
    x:.qt.qetl.io.unclaimed.fresh[]; root:x 0;
    `.qetl.io.step set {[root;s] if[s=`swapped_in; (hsym `$.qetl.io.staged[root;`old;.qt.qetl.io.unclaimed.day;`hun],"/id") upsert 7 8 9]}[root];
    .qt.qetl.io.unclaimed.finish[root;x 1][];
    `.qetl.io.step set .qetl.io.no_step;
    kept:key hsym `$q:.qetl.io.staging[root],"/quarantine/2026.01.02";
    .qunit.assertEquals[-3#get hsym `$q,"/",string[first kept],"/id";7 8 9;"they are there"];
    .qunit.assertEquals[.qt.qetl.io.unclaimed.held root;til 40;"and the date is whole"];
    / another process, at its first look at the table, names it too
    `.qetl.io.named_kept set `symbol$(); .qetl.io.restore_retired[root;`hun];
    .qunit.assertEquals[.qetl.io.named_kept;`$(q,"/"),/:string kept;"the next run names it"]};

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
