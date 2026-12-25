/ attached_unfinished.q - the partitions an import killed before its finish left unsorted (.qdev.receiver).
/ .
/ Loaded by scripts/jobs/attached_receiver.q after attached_lib.q, and by its test. Every name is defined from the root.
/ .
/ A killed import's rows are committed but their partitions are not sorted, and its to-do list (.qetl.io.touched) died with it; the
/ next import finds only duplicates, writes nothing and so finishes nothing. A partition's files cannot say who left
/ them so: one without our sort is as likely the stack's own table, sorted its own way or still being filled. So the
/ import notes each partition it writes, beside the journal, with what it left there, until the partition is finished.
/ The next import finishes only what the note names AND finds as the note left it: anything else written to it since
/ - a native writer's rows, a sort, an append the kill tore - and it is left alone and reported. A partition with no
/ note, the import killed between a write and its note, is not touched either.

/ What imports wrote and have not seen finished: root, date and table -> the partition as it was left (left_as).
.qdev.receiver.unfinished:([hdb_root:`symbol$(); dt:`date$(); tbl:`symbol$()] state:`symbol$())

/ Private: how a partition stands: its columns' one length and each one's attribute; null when it is not there, or
/ a column is missing, unreadable or of another length.
/ @private
.qdev.receiver.left_as:{[root;d;t]
    base:.qetl.io.part_path[root;d;t];
    if[()~key hsym `$base,"/.d"; :`];
    v:@[{[base] {[base;c] v:get hsym `$base,"/",string c; (count v;attr v)}[base] each get hsym `$base,"/.d"};base;{[e] ()}];
    $[1=count distinct v[;0]; `$string[first v[;0]],"|","," sv string v[;1]; `]}

/ Private: the note's file, "" for a journal kept in memory.
/ @private
.qdev.receiver.note_file:{[] $[null f:.qetl.io.remote.journal_file; ""; (1_string f),".unfinished"]}

/ Private: replace the note, and persist it where the journal is.
/ @private
.qdev.receiver.set_note:{[t]
    `.qdev.receiver.unfinished set t;
    if[count f:.qdev.receiver.note_file[]; .qetl.job.bounded.state.durable_set[f;t]];}

/ How many rows of .qetl.io.touched are noted already.
.qdev.receiver.noted:0

/ Private: note the partitions written since the last call. The spool's on_taken.
/ @private
.qdev.receiver.note:{[x]
    n:.qdev.receiver.noted;
    ks:distinct (n*n<=count .qetl.io.touched)_.qetl.io.touched;
    `.qdev.receiver.noted set count .qetl.io.touched;
    if[count ks;
        .qdev.receiver.set_note .qdev.receiver.unfinished upsert update state:.qdev.receiver.left_as'[hdb_root;dt;tbl] from ks];}

/ Begin an import: read the note an earlier one left beside the journal, and note what this one writes.
/ @return how many partitions the note names
.qdev.receiver.begin_note:{[]
    f:.qdev.receiver.note_file[];
    `.qdev.receiver.unfinished set $[0=count f; 0#.qdev.receiver.unfinished; ()~key hsym `$f; 0#.qdev.receiver.unfinished; .qetl.job.bounded.state.durable_get f];
    `.qdev.receiver.noted set count .qetl.io.touched;
    `.qetl.io.remote.spool.on_taken set .qdev.receiver.note;
    count .qdev.receiver.unfinished}

/ Queue for the finish what an earlier import noted and left exactly so. See above.
/ @return how many partitions were queued
.qdev.receiver.requeue:{[]
    ks:0!.qdev.receiver.unfinished;
    ks:ks where not (`hdb_root`dt`tbl#ks) in .qetl.io.touched;
    ks:ks where {[k] $[null k`state; 0b; k[`state]=.qdev.receiver.left_as[k`hdb_root;k`dt;k`tbl]]} each ks;
    `.qetl.io.touched upsert `hdb_root`dt`tbl#ks;
    count ks}

/ Drop from the note the partitions that are finished now, or gone, and name the rest: written by an import that never
/ finished them, and changed since by something else, so nothing here sorts them. Called once a receiver has finished.
/ @return "date table" for each partition left as it is
/ @eg count .qdev.receiver.left_unsorted[]  ->  0
.qdev.receiver.left_unsorted:{[]
    ks:0!.qdev.receiver.unfinished;
    if[0=count ks; :()];
    / a column that cannot be read is not a finished partition
    done:{[k] $[()~key hsym `$.qetl.io.part_path[k`hdb_root;k`dt;k`tbl],"/.d"; 1b; null .qdev.receiver.left_as[k`hdb_root;k`dt;k`tbl]; 0b; .qetl.io.is_finished[k`hdb_root;k`dt;k`tbl]]} each ks;
    ks:ks where not done;
    .qdev.receiver.set_note `hdb_root`dt`tbl xkey ks;
    / one still as it was left waits for a finish that failed: the next import's
    ks:ks where not {[k] k[`state]=.qdev.receiver.left_as[k`hdb_root;k`dt;k`tbl]} each ks;
    {[k] string[k`dt]," ",string k`tbl} each ks}
