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

/ Private: how each partition of ks stands: its columns' one length, each one's attribute, and which files its .d and first
/ column are, since a rewrite of as many rows looks the same otherwise. Null when it is not there, or a column is missing,
/ unreadable or of another length.
/ @param ks a table of hdb_root, dt and tbl
/ @return a symbol per row
/ @private
.qdev.receiver.left_as:{[ks]
    if[0=count ks; :`symbol$()];
    look:{[k]
        base:.qetl.io.part_path[k`hdb_root;k`dt;k`tbl];
        if[()~key hsym `$base,"/.d"; :()];
        c:get hsym `$base,"/.d";
        v:@[{[base;c] {[base;c] v:get hsym `$base,"/",string c; (count v;attr v)}[base] each c}[base];c;{[e] ()}];
        $[1=count distinct v[;0]; (string[first v[;0]],"|","," sv string v[;1];(base,"/.d";base,"/",string first c)); ()]} each ks;
    at:where 0<count each look;
    if[0=count at; :count[ks]#`];
    / a hundred partitions at a time: Linux takes 128 KiB in one shell command, which a few years of days pass
    ids:2 cut raze {[fs] files:" " sv .qetl.job.bounded.state.shell_word each fs;
        system "stat -c %i:%.9Y ",files," 2>/dev/null || stat -f %i:%Fm ",files} each 200 cut raze look[at][;1];
    @[count[ks]#`;at;:;`${[l;i] l,"|","," sv i}'[look[at][;0];ids]]}

/ Private: the note's file, "" for a journal kept in memory.
/ @private
.qdev.receiver.note_file:{[] $[null f:.qetl.io.remote.journal_file; ""; (1_string f),".unfinished"]}

/ Private: replace the note, and persist it where the journal is.
/ @private
.qdev.receiver.set_note:{[t]
    `.qdev.receiver.unfinished set t;
    if[count f:.qdev.receiver.note_file[];
        .[.qetl.job.bounded.state.durable_set;(f;t);{[f;e] '"cannot write the note of unfinished partitions (",e,"): ",f}[f]]];}

/ Private: the root an import writes and the time column of a batch without `time; and of the batch in hand, its partitions,
/ how each stood, the note as it was, how many rows .qetl.io.touched had, and - in chunks - the partitions so far.
/ @private
.qdev.receiver.target:`root`col!(`;`time)
.qdev.receiver.in_hand:0#key .qdev.receiver.unfinished
.qdev.receiver.stood:`symbol$()
.qdev.receiver.prior:.qdev.receiver.unfinished
.qdev.receiver.touched_then:0
.qdev.receiver.chunks:0#key .qdev.receiver.unfinished

/ Private: the partitions a spooled message may write: those its rows fall in and, of the ones that hold the table, those of
/ a replaced window, which are cleared, and the day after a keyed one, which may lose the window's late-filed rows.
/ @private
.qdev.receiver.partitions_of:{[req]
    root:.qdev.receiver.target`root;
    rows:$[`batch in key req; req`batch; req`rows]; o:req`opts;
    c:$[`time in cols rows; `time; .qdev.receiver.target`col];
    ds:$[(0<count rows) and c in cols rows; distinct .qetl.io.days_of[root;rows c]; `date$()];
    if[(o`on_conflict) in `replace`upsert;
        / listed from the root, not counted off the calendar: a window may span years
        held:held where not null held:"D"$string key root;
        lo:.qetl.io.days_of[root;o`range_from]; hi:.qetl.io.days_of[root;o`range_to];
        span:held where held within ($[`replace=o`on_conflict; lo; hi];hi);
        ds:distinct ds,span where {[root;t;d] not ()~key hsym `$.qetl.io.part_path[root;d;t],"/.d"}[root;req`target] each span];
    ([] hdb_root:count[ds]#root; dt:ds; tbl:count[ds]#req`target)}

/ Private: note the partitions a message may write, before it does: the spool's on_taking. A chunk that only stages its
/ rows writes nothing: the batch is noted whole, at its last. Nor does a batch the journal holds, while the partitions it
/ wrote hold rows. A message whose days cannot be told - its time is no timestamp - is noted nowhere: it is refused next.
/ @throws error when the note cannot be written: the batch is then not taken
/ @private
.qdev.receiver.before_batch:{[m]
    req:m 1;
    chunk:`of in key req;
    ks:@[.qdev.receiver.partitions_of;req;{[e] 0#.qdev.receiver.chunks}];
    if[chunk; if[0<req`seq; ks:distinct .qdev.receiver.chunks,ks]];
    last_one:$[chunk; req[`seq]=req[`of]-1; 1b];
    `.qdev.receiver.chunks set $[last_one; 0#ks; ks];
    held:$[(req`batch_id) in exec batch_id from .qetl.io.remote.journal where state=`committed;
        @[{all 0<.qetl.io.part_rows'[x`hdb_root;x`dt;x`tbl]};ks;{[e] 0b}]; 0b]; / PeachQ throws on uneven columns
    ks:$[last_one and not held; ks; 0#ks];
    `.qdev.receiver.in_hand set ks;
    `.qdev.receiver.prior set .qdev.receiver.unfinished;
    `.qdev.receiver.touched_then set count .qetl.io.touched;
    `.qdev.receiver.stood set `none^.qdev.receiver.left_as ks;
    if[count ks;
        was:.qdev.receiver.unfinished ks;
        / a write an earlier import began and never noted stays in doubt: its `before is the one that can show it
        .qdev.receiver.set_note .qdev.receiver.unfinished upsert update state:was`state, before:.qdev.receiver.stood^was`before from ks];}

/ Private: note what the batch in hand left, after it: the spool's on_taken. What it wrote is what the writer queued for the
/ finish, not what looks changed. A partition it did not write - refused, a duplicate, a day with nothing to clear - is
/ noted as it was; one that is not as it stood all the same was left part way, and stays as about to be written.
/ @private
.qdev.receiver.after_batch:{[x]
    ks:.qdev.receiver.in_hand;
    if[0=count ks; :(::)];
    `.qdev.receiver.in_hand set 0#ks;
    n:.qdev.receiver.touched_then;
    wrote:distinct (n*n<=count .qetl.io.touched)_.qetl.io.touched;
    same:ks where .qdev.receiver.stood=`none^.qdev.receiver.left_as ks;
    back:same where not same in wrote;
    p:0!.qdev.receiver.prior;
    t:0!.qdev.receiver.unfinished upsert update state:.qdev.receiver.left_as wrote, before:` from wrote;
    t:t where not (`hdb_root`dt`tbl#t) in back;
    .qdev.receiver.set_note `hdb_root`dt`tbl xkey t,p where (`hdb_root`dt`tbl#p) in back;}

/ Private: is there no table at a noted partition any more?
/ @private
.qdev.receiver.is_gone:{[k] ()~key hsym `$.qetl.io.part_path[k`hdb_root;k`dt;k`tbl],"/.d"}

/ Private: which noted partitions stand as a batch left them, with no later one known to have changed them.
/ @private
.qdev.receiver.as_left:{[ks] now:.qdev.receiver.left_as ks; (not null now) and (now=ks`state) and (null ks`before) or now=ks`before}

/ Begin an import into a root: read the note an earlier one left beside the journal, and note what this one writes.
/ @param root the HDB root
/ @param col the time column of a batch that has no `time
/ @return how many partitions the note names
.qdev.receiver.begin_note:{[root;col]
    f:.qdev.receiver.note_file[];
    t:$[0=count f; (); ()~key hsym `$f; (); 0!.qetl.job.bounded.state.durable_get f];
    / a note from before `before was kept
    if[count t; if[not `before in cols t; t:update before:` from t]];
    `.qdev.receiver.unfinished set (0#.qdev.receiver.unfinished) upsert t;
    `.qdev.receiver.target set `root`col!(root;col);
    `.qdev.receiver.chunks set 0#.qdev.receiver.chunks;
    `.qetl.io.remote.spool.on_taking set .qdev.receiver.before_batch;
    `.qetl.io.remote.spool.on_taken set .qdev.receiver.after_batch;
    count .qdev.receiver.unfinished}

/ Queue for the finish what an earlier import noted and left exactly so. See above.
/ @return how many partitions were queued
.qdev.receiver.requeue:{[]
    ks:0!.qdev.receiver.unfinished;
    ks:ks where not (`hdb_root`dt`tbl#ks) in .qetl.io.touched;
    ks:ks where .qdev.receiver.as_left ks;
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
    done:{[k;now] $[.qdev.receiver.is_gone k; 1b; null now; 0b; (null k`state) and now=k`before; 1b; .qetl.io.is_finished[k`hdb_root;k`dt;k`tbl]]}'[ks;.qdev.receiver.left_as ks];
    ks:ks where not done;
    .qdev.receiver.set_note `hdb_root`dt`tbl xkey ks;
    / one still as it was left waits for a finish that failed: the next import's
    ks:ks where not .qdev.receiver.as_left ks;
    {[k] string[k`dt]," ",string k`tbl} each ks}
