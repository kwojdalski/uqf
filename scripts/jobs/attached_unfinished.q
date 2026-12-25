/ attached_unfinished.q - the partitions an import killed before its finish left unsorted (.qdev.receiver).
/ .
/ Loaded by scripts/jobs/attached_receiver.q after attached_lib.q, and by its test. Every name is defined from the root.
/ .
/ A killed import's rows are committed but their partitions are not sorted, and its to-do list (.qetl.io.touched) died with it; the
/ next import finds only duplicates, writes nothing and so finishes nothing. A partition's files cannot say who left
/ them so: one without our sort is as likely the stack's own table, sorted its own way or still being filled. So the
/ import notes each partition beside the journal: before a batch, as about to be written, with how it stood; after it,
/ with what the batch left there; until the partition is finished. The next import finishes only what the note says a
/ batch left AND finds exactly so. Changed since - by a write the kill cut short or came right after, a native writer's
/ rows, a sort - it is left alone and named: its rows are there, but unsorted, and an as-of join on it can be wrong.
/ A write that was about to begin and changed nothing leaves the note as it was before.

/ What imports wrote and have not seen finished: root, date and table -> the partition as a batch left it (left_as;
/ null for none yet), and as it stood before a batch whose outcome is not noted (`none when there was no telling).
.qdev.receiver.unfinished:([hdb_root:`symbol$(); dt:`date$(); tbl:`symbol$()] state:`symbol$(); before:`symbol$())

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
    if[count f:.qdev.receiver.note_file[];
        .[.qetl.job.bounded.state.durable_set;(f;t);{[f;e] '"cannot write the note of unfinished partitions (",e,"): ",f}[f]]];}

/ Private: the root an import writes, the time column of a batch without `time, and the batch in hand: its partitions,
/ the note as it was before it, and - of a batch in chunks - the partitions of the chunks so far.
/ @private
.qdev.receiver.target:`root`col!(`;`time)
.qdev.receiver.in_hand:0#key .qdev.receiver.unfinished
.qdev.receiver.prior:.qdev.receiver.unfinished
.qdev.receiver.chunks:0#key .qdev.receiver.unfinished

/ Private: the partitions a spooled message's rows fall in.
/ @private
.qdev.receiver.partitions_of:{[req]
    rows:$[`batch in key req; req`batch; req`rows];
    c:$[`time in cols rows; `time; .qdev.receiver.target`col];
    ds:$[(0<count rows) and c in cols rows; distinct .qetl.io.days_of[.qdev.receiver.target`root;rows c]; `date$()];
    ([] hdb_root:count[ds]#.qdev.receiver.target`root; dt:ds; tbl:count[ds]#req`target)}

/ Private: note the partitions a message is about to write, before it does: the spool's on_taking. A chunk that only
/ stages its rows writes nothing: the batch is noted whole, at its last. Nor does a batch the journal holds, while the
/ partitions it wrote hold rows.
/ @throws error when the note cannot be written: the batch is then not taken
/ @private
.qdev.receiver.before_batch:{[m]
    req:m 1;
    ks:distinct $[`of in key req; $[0<req`seq; .qdev.receiver.chunks; 0#.qdev.receiver.chunks]; 0#.qdev.receiver.chunks],.qdev.receiver.partitions_of req;
    last_one:$[`of in key req; req[`seq]=req[`of]-1; 1b];
    `.qdev.receiver.chunks set $[last_one; 0#ks; ks];
    held:$[(req`batch_id) in exec batch_id from .qetl.io.remote.journal where state=`committed;
        @[{all 0<.qetl.io.part_rows'[x`hdb_root;x`dt;x`tbl]};ks;{[e] 0b}]; 0b]; / PeachQ throws on uneven columns
    `.qdev.receiver.in_hand set $[last_one and not held; ks; 0#ks];
    `.qdev.receiver.prior set .qdev.receiver.unfinished;
    if[count .qdev.receiver.in_hand;
        .qdev.receiver.set_note .qdev.receiver.unfinished upsert update state:(.qdev.receiver.unfinished ks)`state, before:`none^.qdev.receiver.left_as'[hdb_root;dt;tbl] from ks];}

/ Private: note what the batch in hand left, after it: the spool's on_taken. One that changed nothing - refused, or a
/ duplicate - leaves its partitions noted as they were; one that left a partition unreadable leaves it as about to be
/ written, which no later import takes for a batch's work.
/ @private
.qdev.receiver.after_batch:{[x]
    ks:.qdev.receiver.in_hand;
    if[0=count ks; :(::)];
    `.qdev.receiver.in_hand set 0#ks;
    now:.qdev.receiver.left_as'[ks`hdb_root;ks`dt;ks`tbl];
    same:(now=(.qdev.receiver.unfinished ks)`before) or .qdev.receiver.is_gone each ks;
    / unchanged: the note's own row for it, or none
    back:ks where same;
    left:update state:now, before:` from ks;
    t:0!.qdev.receiver.unfinished upsert left where (not same) and not null now;
    t:t where not (`hdb_root`dt`tbl#t) in back;
    p:0!.qdev.receiver.prior;
    .qdev.receiver.set_note `hdb_root`dt`tbl xkey t,p where (`hdb_root`dt`tbl#p) in back;}

/ Private: is there no table at a noted partition any more?
/ @private
.qdev.receiver.is_gone:{[k] ()~key hsym `$.qetl.io.part_path[k`hdb_root;k`dt;k`tbl],"/.d"}

/ Private: does a noted partition stand as a batch left it - and no later one is known to have changed it?
/ @private
.qdev.receiver.as_left:{[k] now:.qdev.receiver.left_as[k`hdb_root;k`dt;k`tbl]; $[null now; 0b; (now=k`state) and k[`before] in (`;now)]}

/ Begin an import into a root: read the note an earlier one left beside the journal, and note what this one writes.
/ @param root the HDB root
/ @param col the time column of a batch that has no `time
/ @return how many partitions the note names
.qdev.receiver.begin_note:{[root;col]
    f:.qdev.receiver.note_file[];
    `.qdev.receiver.unfinished set $[0=count f; 0#.qdev.receiver.unfinished; ()~key hsym `$f; 0#.qdev.receiver.unfinished; .qetl.job.bounded.state.durable_get f];
    `.qdev.receiver.target set `root`col!(root;col);
    `.qetl.io.remote.spool.on_taking set .qdev.receiver.before_batch;
    `.qetl.io.remote.spool.on_taken set .qdev.receiver.after_batch;
    count .qdev.receiver.unfinished}

/ Queue for the finish what an earlier import noted and left exactly so. See above.
/ @return how many partitions were queued
.qdev.receiver.requeue:{[]
    ks:0!.qdev.receiver.unfinished;
    ks:ks where not (`hdb_root`dt`tbl#ks) in .qetl.io.touched;
    ks:ks where .qdev.receiver.as_left each ks;
    `.qetl.io.touched upsert `hdb_root`dt`tbl#ks;
    count ks}

/ Drop from the note the partitions that are finished now, gone, or never written after all, and name the rest: an
/ import never finished them, and they are not as a batch is known to have left them. Called once a receiver has finished.
/ @return "date table" for each partition left as it is
/ @eg count .qdev.receiver.left_unsorted[]  ->  0
.qdev.receiver.left_unsorted:{[]
    ks:0!.qdev.receiver.unfinished;
    if[0=count ks; :()];
    / a column that cannot be read is not a finished partition
    done:{[k]
        now:.qdev.receiver.left_as[k`hdb_root;k`dt;k`tbl];
        $[.qdev.receiver.is_gone k; 1b; null now; 0b; (null k`state) and now=k`before; 1b; .qetl.io.is_finished[k`hdb_root;k`dt;k`tbl]]} each ks;
    ks:ks where not done;
    .qdev.receiver.set_note `hdb_root`dt`tbl xkey ks;
    / one still as it was left waits for a finish that failed: the next import's
    ks:ks where not .qdev.receiver.as_left each ks;
    {[k] string[k`dt]," ",string k`tbl} each ks}
