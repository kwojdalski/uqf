/ test_attached_unfinished.q - a re-import of a spool over a real HDB: which partitions are its own to finish
/ (scripts/jobs/attached_unfinished.q). Load qunit.q and support.q first.

system "l scripts/jobs/attached_lib.q";
system "l scripts/jobs/attached_unfinished.q";

.qt.qetl.attached_unfinished.opts:`on_conflict`row_key`time_column`range_from`range_to`source_version!
    (`append;`sym`time;`time;2026.01.02D00:00:00.000000000;2026.01.06D00:00:00.000000000;`v1)

.qt.qetl.attached_unfinished.batch:{[n] ([] time:2026.01.02D09:00:00.000000000+1000000000*til n; sym:n#`EURUSD; notional:n#1e6)}

/ the journal and the hook are the process's: a later suite's replay notes nothing
.qt.qetl.attached_unfinished.tearDown_release:{[]
    `.qetl.io.remote.spool.on_taking set {[m] (::)};
    `.qetl.io.remote.spool.on_taken set {[x] (::)};
    .qetl.io.remote.open `;
    `.qetl.io.touched set 0#.qetl.io.touched;}

/ An HDB holding native days beside an empty journal, and the spool of one batch: its window spans every day, its rows
/ fall on 01.02 alone, and a second window has no row at all.
.qt.qetl.attached_unfinished.native:{[]
    d:"/tmp/uqf_test_attached_unfinished_",string .z.i;
    `.qetl.io.remote.grants set (enlist `)!enlist (::);
    system "rm -rf '",d,"'"; system "mkdir -p '",d,"'";
    `.qetl.io.touched set 0#.qetl.io.touched;
    system "rm -rf '",d,"_hdb'* '",d,"_journal'*"; system "mkdir -p '",d,"_hdb'";
    root:hsym `$d,"_hdb";
    {[root;day] (` sv root,(`$string day),`sdeals`) set .Q.en[root] update `s#time from
        ([] time:(`timestamp$day)+0D01*til 6; sym:`b`a`b`a`b`a; notional:6#1f)}[root] each 2026.01.02+til 4;
    / 01.03 is the stack's own, sorted by time; 01.04 lacks a column file; 01.05 is one a native writer is filling
    hdel ` sv root,`2026.01.04`sdeals`notional;
    f:` sv root,`2026.01.05`sdeals`notional; f set 4#get f;
    .qetl.io.remote.open hsym `$d,"_journal";
    .qetl.io.remote.serve[`uat;`deals;`mgr`target`schema`max_rows`users!(.qetl.io.hdb_scoped[root;`time;`max_date`deadline`destination!(2026.02.01;.z.p+1D;`d)];`sdeals;
        ([] time:`timestamp$(); sym:`symbol$(); notional:`float$());100;enlist `w)];
    o:.qt.qetl.attached_unfinished.opts;
    mgr:.qetl.io.remote.manager[.qetl.io.remote.spool.call d;`uat;`deals];
    .qetl.io.write_keyed[mgr;`sdeals;.qt.qetl.attached_unfinished.batch 3;o];
    .qetl.io.write_keyed[mgr;`sdeals;0#.qt.qetl.attached_unfinished.batch 1;@[o;`range_from`range_to;:;2026.01.03D00 2026.01.04D00]];
    (d;root)}

/ Every file of a day's table: its name and bytes.
.qt.qetl.attached_unfinished.bytes:{[root;day] p:` sv root,(`$string day),`sdeals; f!read1 each ` sv/: p,/:f:asc key p}

/ An import whose finish never came: its process, and the to-do list in it, are gone.
.qt.qetl.attached_unfinished.import_killed:{[d] .qdev.receiver.begin_note[hsym `$d,"_hdb";`time]; r:.qetl.io.remote.spool.replay[d;`w]; `.qetl.io.touched set 0#.qetl.io.touched; r}

/ An import to its end, as attached_receiver.q runs it: the statuses, and what it left alone.
.qt.qetl.attached_unfinished.import_whole:{[d]
    .qdev.receiver.begin_note[hsym `$d,"_hdb";`time];
    r:.qetl.io.remote.spool.replay[d;`w];
    .qdev.receiver.requeue[];
    .qetl.io.remote.finish[`uat;`deals];
    (exec status from r;.qdev.receiver.left_unsorted[])}

.qt.qetl.attached_unfinished.test_importing_again_touches_no_native_partition:{[t]
    x:.qt.qetl.attached_unfinished.native[]; d:x 0; root:x 1;
    days:2026.01.03 2026.01.04 2026.01.05;
    before:.qt.qetl.attached_unfinished.bytes[root] each days;
    .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(`committed`committed;());"the first import"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.bytes[root] each days;before;"writes only the day its rows fall on"];
    / the stack writes to the shared day afterwards
    (` sv root,`2026.01.02`sdeals`) upsert .Q.en[root] ([] time:enlist 2026.01.02D01:30; sym:enlist `a; notional:enlist 5f);
    shared:.qt.qetl.attached_unfinished.bytes[root;2026.01.02];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(`duplicate`duplicate;());"the second is all duplicates"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.bytes[root] each days;before;"a day sorted its own way, one lacking a column and one being filled are byte for byte the same"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.bytes[root;2026.01.02];shared;"and so is the shared day, which our import had finished"]};

.qt.qetl.attached_unfinished.test_what_a_killed_import_left_unsorted_is_finished_by_the_next:{[t]
    x:.qt.qetl.attached_unfinished.native[]; d:x 0; root:x 1;
    others:.qt.qetl.attached_unfinished.bytes[root] each 2026.01.03 2026.01.04 2026.01.05;
    .qt.qetl.attached_unfinished.import_killed d;
    .qunit.assertEquals[exec dt from .qdev.receiver.unfinished;enlist 2026.01.02;"the note names the day it wrote"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(`duplicate`duplicate;());"every batch is a duplicate"];
    .qunit.assertEquals[attr get ` sv root,`2026.01.02`sdeals`sym;`p;"and its partition is sorted now"];
    .qunit.assertEquals[count get ` sv root,`2026.01.02`sdeals`sym;9;"with every row, ours and the stack's"];
    .qunit.assertEquals[count .qdev.receiver.unfinished;0;"nothing is owed"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.bytes[root] each 2026.01.03 2026.01.04 2026.01.05;others;"no other day was touched"]};

/ the same, but something else wrote to the day before the next import: whose rows are unsorted cannot be told
.qt.qetl.attached_unfinished.test_a_partition_changed_since_the_kill_is_left_alone_and_named:{[t]
    {[change;what]
        x:.qt.qetl.attached_unfinished.native[]; d:x 0; root:x 1;
        .qt.qetl.attached_unfinished.import_killed d;
        change root;
        before:.qt.qetl.attached_unfinished.bytes[root;2026.01.02];
        / a duplicate, or - PeachQ cannot count a table with uneven columns - refused; never written again
        do[2; r:.qt.qetl.attached_unfinished.import_whole d;
            .qunit.assertEquals[(`committed in r 0;r 1);(0b;enlist "2026.01.02 sdeals");what,": named by every import until it is finished"]];
        .qunit.assertEquals[.qt.qetl.attached_unfinished.bytes[root;2026.01.02];before;what,": not repaired, trimmed, quarantined or sorted"]}'[
        ({[root] (` sv root,`2026.01.02`sdeals`) upsert .Q.en[root] ([] time:enlist 2026.01.02D01:30; sym:enlist `a; notional:enlist 5f)};
         {[root] f:` sv root,`2026.01.02`sdeals`notional; f set 4#get f};
         {[root] hdel ` sv root,`2026.01.02`sdeals`notional});
        ("a native append";"uneven columns";"a missing column")];};

/ An import stopped dead at one of the spool's two calls, before or after it did its work; what it would have finished
/ dies with it.
.qt.qetl.attached_unfinished.killed_at:{[d;hook;early]
    .qdev.receiver.begin_note[hsym `$d,"_hdb";`time];
    h:`$".qetl.io.remote.spool.",string hook; f:get h;
    h set {[f;early;x] if[not early; f x]; '"killed"}[f;early];
    r:@[.qetl.io.remote.spool.replay[;`w];d;{[e] e}];
    `.qetl.io.touched set 0#.qetl.io.touched;
    r}

/ Killed once the batch is committed and before its note: the day was unsorted, and nothing said so.
.qt.qetl.attached_unfinished.test_a_batch_committed_but_not_noted_is_named_and_not_sorted:{[t]
    x:.qt.qetl.attached_unfinished.native[]; d:x 0; root:x 1;
    .qunit.assertEquals[.qt.qetl.attached_unfinished.killed_at[d;`on_taken;1b];"killed";"after the commit"];
    .qunit.assertEquals[count get ` sv root,`2026.01.02`sdeals`time;9;"the rows are there"];
    before:.qt.qetl.attached_unfinished.bytes[root;2026.01.02];
    do[2; .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(`duplicate`committed;enlist "2026.01.02 sdeals");"the next import names the day"]; .qunit.assertEquals[.qt.qetl.attached_unfinished.bytes[root;2026.01.02];before;"and leaves it as it is"]; .qetl.io.remote.forget last .qetl.io.remote.spool.batches d];
    / a later batch into the day is this import's own write: it finishes the day, and the name goes
    o:@[.qt.qetl.attached_unfinished.opts;`source_version;:;`v2];
    .qetl.io.write_keyed[.qetl.io.remote.manager[.qetl.io.remote.spool.call d;`uat;`deals];`sdeals;.qt.qetl.attached_unfinished.batch 2;o];
    .qunit.assertEquals[last .qt.qetl.attached_unfinished.import_whole d;();"nothing is named any more"];
    .qunit.assertEquals[(attr;count)@\:get ` sv root,`2026.01.02`sdeals`sym;(`p;11);"the day is sorted"]};

/ Killed when the note is written and the batch not begun: nothing of ours is there, so there is nothing to say.
.qt.qetl.attached_unfinished.test_a_batch_noted_but_never_begun_is_not_named:{[t]
    x:.qt.qetl.attached_unfinished.native[]; d:x 0; root:x 1;
    native:.qt.qetl.attached_unfinished.bytes[root;2026.01.02];
    .qt.qetl.attached_unfinished.killed_at[d;`on_taking;0b];
    .qunit.assertEquals[exec dt from .qdev.receiver.unfinished;enlist 2026.01.02;"the note was written first"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.bytes[root;2026.01.02];native;"the day was not touched"];
    .qdev.receiver.begin_note[root;`time];
    .qunit.assertEquals[(.qdev.receiver.requeue[];.qdev.receiver.left_unsorted[]);(0;());"neither sorted nor named"];
    .qunit.assertEquals[count .qdev.receiver.unfinished;0;"and forgotten"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(`committed`committed;());"the import then runs as the first"]};

/ A note that cannot be written: the batch was committed first, and its day unsorted with no trace of it.
.qt.qetl.attached_unfinished.test_a_batch_whose_note_cannot_be_written_is_not_taken:{[t]
    x:.qt.qetl.attached_unfinished.native[]; d:x 0; root:x 1;
    native:.qt.qetl.attached_unfinished.bytes[root;2026.01.02];
    block:.qdev.receiver.note_file[],".tmp"; system "mkdir -p '",block,"/x'";
    .qdev.receiver.begin_note[root;`time];
    r:@[.qetl.io.remote.spool.replay[;`w];d;{[e] (`threw;e)}];
    system "rm -r '",block,"'";
    .qunit.assertEquals[(first r;last[r] like "cannot write the note of unfinished partitions*");(`threw;1b);"the import ends, saying why"];
    .qunit.assertEquals[(count .qetl.io.remote.journal;.qt.qetl.attached_unfinished.bytes[root;2026.01.02]);(0;native);"with nothing committed"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(`committed`committed;());"and with room again it is done"]};

/ A batch in chunks writes at its last one: its partitions, of every chunk, are noted by then.
.qt.qetl.attached_unfinished.test_a_batch_in_chunks_is_noted_whole_before_its_last:{[t]
    root:last .qt.qetl.attached_unfinished.native[];
    .qdev.receiver.begin_note[root;`time];
    chunk:{[i;t] (`.qetl.io.remote.submit_chunk;`target`batch_id`opts`seq`of`rows!(`sdeals;`x;.qt.qetl.attached_unfinished.opts;i;2;([] time:enlist t)))};
    .qdev.receiver.before_batch chunk[0;2026.01.02D09:00:00.000000000];
    .qunit.assertEquals[count .qdev.receiver.unfinished;0;"a chunk that is only staged writes nothing"];
    .qdev.receiver.after_batch[];
    .qdev.receiver.before_batch chunk[1;2026.01.03D09:00:00.000000000];
    .qunit.assertEquals[exec dt from .qdev.receiver.unfinished;2026.01.02 2026.01.03;"both days are noted before the batch is written"];
    .qdev.receiver.after_batch[];
    .qunit.assertEquals[count .qdev.receiver.unfinished;0;"and neither once it proved refused"]};

/ Spool one batch in place of what is there.
.qt.qetl.attached_unfinished.spool:{[d;t;o] system "rm -f '",d,"'/*"; .qt.qetl.attached_unfinished.spool_more[d;t;o]}
.qt.qetl.attached_unfinished.spool_more:{[d;t;o] .qetl.io.write_keyed[.qetl.io.remote.manager[.qetl.io.remote.spool.call d;`uat;`deals];`sdeals;t;.qt.qetl.attached_unfinished.opts,o]}

/ A replace rewrites every day of its window to clear it, rows or not: such a day was neither sorted nor named.
.qt.qetl.attached_unfinished.test_a_day_a_replace_only_cleared_is_finished_by_the_next_import:{[t]
    x:.qt.qetl.attached_unfinished.native[]; d:x 0; root:x 1;
    / the day the window ends in, sorted by sym as a finished one is, loses its rows before 03:30
    p:` sv root,`2026.01.03`sdeals`; p set .Q.en[root] update `p#sym from ([] time:2026.01.03D00+0D05 0D03 0D06 0D04; sym:`a`a`b`b; notional:4#1f);
    .qt.qetl.attached_unfinished.spool[d;.qt.qetl.attached_unfinished.batch 2;`on_conflict`range_to!(`replace;2026.01.03D03:30:00.000000000)];
    .qunit.assertEquals[exec status from .qt.qetl.attached_unfinished.import_killed d;enlist `committed;"committed, and killed before its finish"];
    .qunit.assertEquals[exec dt from .qdev.receiver.unfinished;2026.01.02 2026.01.03;"both days it wrote are noted"];
    .qunit.assertEquals[(count get ` sv p,`sym;attr get ` sv p,`sym);(3;`);"the cleared one is unsorted"];
    .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(enlist `duplicate;());"the next import is a duplicate, and leaves nothing"];
    .qunit.assertEquals[{[root;c] attr get ` sv root,c,`sdeals`sym}[root] each `2026.01.02`2026.01.03;`p`p;"both days are sorted"]};

/ As many rows as before, and no attribute before or after: only the files tell that it was written.
.qt.qetl.attached_unfinished.test_a_rewrite_of_as_many_rows_is_noted:{[t]
    {[hook]
        x:.qt.qetl.attached_unfinished.native[]; d:x 0; root:x 1;
        (` sv root,`2026.01.02`sdeals`) set .Q.en[root] ([] time:2026.01.02D00+0D05 0D03 0D04; sym:`b`a`b; notional:3#1f);
        .qt.qetl.attached_unfinished.spool[d;([] time:2026.01.02D00+0D05 0D02 0D01; sym:`b`a`b; notional:3#9f);`on_conflict`range_to!(`replace;2026.01.03D00:00:00.000000000)];
        $[hook=`none; .qt.qetl.attached_unfinished.import_killed d; .qt.qetl.attached_unfinished.killed_at[d;hook;1b]];
        r:.qt.qetl.attached_unfinished.import_whole d;
        / noted, it is sorted; killed before that, it is named
        .qunit.assertEquals[(r 0;$[hook=`none; attr get ` sv root,`2026.01.02`sdeals`sym; r 1]);(enlist `duplicate;$[hook=`none; `p; enlist "2026.01.02 sdeals"]);string hook]} each `none`on_taken;};

/ Its days cannot be told, and the import ended there on every run: the batch is refused, as it is without a note.
.qt.qetl.attached_unfinished.test_a_batch_whose_time_is_no_timestamp_is_refused_alone:{[t]
    {[times]
        x:.qt.qetl.attached_unfinished.native[]; d:x 0;
        .qt.qetl.attached_unfinished.spool_more[d;([] time:times; sym:`a`b; notional:1 2f);enlist[`source_version]!enlist `v2];
        .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(`committed`committed`refused;());"the others are taken"]} each (`a`b;0D01 0D02;1 2);};

/ The note of an earlier version has no `before.
.qt.qetl.attached_unfinished.test_a_note_without_the_before_column_is_read:{[t]
    x:.qt.qetl.attached_unfinished.native[]; d:x 0;
    .qt.qetl.attached_unfinished.import_killed d;
    f:hsym `$.qdev.receiver.note_file[];
    f set `hdb_root`dt`tbl xkey delete before from 0!get f;
    .qunit.assertEquals[.qt.qetl.attached_unfinished.import_whole d;(`duplicate`duplicate;());"and what it names is finished"]};

/ Killed after a commit, then again when the next batch for the day was noted and not begun: the second note said the day
/ stood as it did before it, which was true, and hid that the first had left it unsorted.
.qt.qetl.attached_unfinished.test_a_second_kill_does_not_hide_what_the_first_left:{[t]
    x:.qt.qetl.attached_unfinished.native[]; d:x 0;
    .qt.qetl.attached_unfinished.killed_at[d;`on_taken;1b];
    .qt.qetl.attached_unfinished.spool[d;.qt.qetl.attached_unfinished.batch 2;enlist[`source_version]!enlist `v2];
    .qt.qetl.attached_unfinished.killed_at[d;`on_taking;0b];
    .qdev.receiver.begin_note[x 1;`time];
    .qunit.assertEquals[(.qdev.receiver.requeue[];.qdev.receiver.left_unsorted[]);(0;enlist "2026.01.02 sdeals");"the day is still named"]};

/ Hunt 1225: every noted partition went into one `stat` command, too long for the shell after a few years of days, so the
/ import that wrote them, and every later one, ended in 'os before it reported.
.qt.qetl.attached_unfinished.test_years_of_noted_days_are_looked_at_in_more_than_one_command:{[t]
    x:.qt.qetl.attached_unfinished.native[];
    k:([] hdb_root:enlist x 1; dt:enlist 2026.01.03; tbl:enlist `sdeals);
    one:.qdev.receiver.left_as k;
    .qunit.assertFalse[null first one;"the partition is there"];
    .qunit.assertEquals[.qdev.receiver.left_as 4000#k;4000#one;"and reads the same four thousand times over"]};
