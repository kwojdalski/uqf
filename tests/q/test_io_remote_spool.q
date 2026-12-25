/ test_io_remote_spool.q - a remote backfill shipped as a spool and imported (#3548).
/ .
/ The spool is written by a manager whose `call` is .qetl.io.remote.spool.call, then replayed through the
/ receiver's own entry points: the admission, journal and manager a connection reaches.

.qt.qetl.io.remote.spool.dir:{[] "/tmp/uqf_test_io_remote_spool_",string .z.i}

/ A fresh receiver with a grant for user w, and an empty spool.
.qt.qetl.io.remote.spool.reset:{[]
    `.qetl.io.remote.grants set (enlist `)!enlist (::);
    .qetl.io.remote.open `;
    if[`sdeals in tables `.; delete sdeals from `.];
    d:.qt.qetl.io.remote.spool.dir[];
    system "rm -rf '",d,"'";
    system "mkdir -p '",d,"'";
    .qetl.io.remote.serve[`uat;`deals;`mgr`target`schema`max_rows`users!(.qetl.io.memory;`sdeals;
        ([] time:`timestamp$(); sym:`symbol$(); notional:`float$());100;enlist `w)];
    d}

.qt.qetl.io.remote.spool.opts:{[]
    `on_conflict`row_key`time_column`range_from`range_to`source_version!
        (`append;`sym`time;`time;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000;`v1)}

.qt.qetl.io.remote.spool.batch:{[n] ([] time:2026.01.02D09:00:00.000000000+1000000000*til n; sym:n#`EURUSD; notional:n#1e6)}

/ What the extractor does for one window: write_keyed through a manager that spools.
.qt.qetl.io.remote.spool.write:{[d;b]
    .qetl.io.write_keyed[.qetl.io.remote.manager[.qetl.io.remote.spool.call[d];`uat;`deals];`sdeals;b;.qt.qetl.io.remote.spool.opts[]]}

.qt.qetl.io.remote.spool.test_a_spooled_batch_writes_nothing_until_it_is_imported:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    n:.qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch 3];
    .qunit.assertEquals[n;3;"the extractor is answered as if it were committed"];
    .qunit.assertEquals[count .qetl.io.remote.spool.files d;1;"one message, one file"];
    .qunit.assertEquals[0=count .qetl.io.remote.journal;1b;"the journal holds nothing yet"];
    .qunit.assertEquals[`sdeals in tables `.;0b;"and no target was written"]};

.qt.qetl.io.remote.spool.test_a_replay_commits_once_and_a_second_replay_is_all_duplicates:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    .qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch 3];
    r:.qetl.io.remote.spool.replay[d;`w];
    .qunit.assertEquals[exec status from r;enlist `committed;"the batch is committed"];
    .qunit.assertEquals[count sdeals;3;"its rows are in the target"];
    r2:.qetl.io.remote.spool.replay[d;`w];
    .qunit.assertEquals[exec status from r2;enlist `duplicate;"the second replay is a duplicate"];
    .qunit.assertEquals[count sdeals;3;"and appends nothing"];
    rep:.qetl.io.remote.spool.report[r2;`reloaded];
    .qunit.assertEquals[rep`committed;rep`duplicate;"a duplicate is held, so it is reported committed"]};

.qt.qetl.io.remote.spool.test_a_refused_batch_is_reported_not_dropped:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    .qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch 3];
    r:.qetl.io.remote.spool.replay[d;`stranger];
    .qunit.assertEquals[exec status from r;enlist `refused;"a user the grant does not name is refused"];
    rep:.qetl.io.remote.spool.report[r;`reloaded];
    .qunit.assertEquals[count rep`committed;0;"nothing is committed"];
    .qunit.assertEquals[count rep`refused;1;"the refusal is in the report"];
    .qunit.assertEquals[(first rep`refused)[`error] like "*may not write*";1b;"with its reason"];
    .qunit.assertEquals[`sdeals in tables `.;0b;"and nothing was written"]};

.qt.qetl.io.remote.spool.test_a_batch_missing_chunks_is_refused_whole:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    big:.qetl.io.remote.chunk_rows+5;
    / the shipment lost its last chunk
    .qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch big];
    .qunit.assertEquals[count .qetl.io.remote.spool.files d;2;"a batch over chunk_rows is spooled in chunks"];
    system "rm '",d,"/",string[last .qetl.io.remote.spool.files d],"'";
    r:.qetl.io.remote.spool.replay[d;`w];
    .qunit.assertEquals[exec status from r;enlist `refused;"half a batch is not committed"];
    .qunit.assertEquals[`sdeals in tables `.;0b;"and none of it is written"]};

.qt.qetl.io.remote.spool.test_unreloaded_batches_are_committed_but_reported_apart:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    .qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch 2];
    rep:.qetl.io.remote.spool.report[.qetl.io.remote.spool.replay[d;`w];`failed];
    .qunit.assertEquals[rep`unreloaded;rep`committed;"readers that did not reload leave them unqueryable"]};

.qt.qetl.io.remote.spool.test_batches_lists_each_spooled_batch_once:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    .qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch .qetl.io.remote.chunk_rows+5];
    .qunit.assertEquals[count .qetl.io.remote.spool.files d;2;"two chunk files"];
    .qunit.assertEquals[count .qetl.io.remote.spool.batches d;1;"one batch"]};

/ a stack that rolls at 22:00 UTC files a 23:00 row under the next day: the claim names that partition, not the UTC date
.qt.qetl.io.remote.spool.test_touched_names_the_roll_calendar_days_not_utc_dates:{[t]
    old:(.qetl.io.calendar;.qetl.io.native_day_fn);
    .qetl.io.calendar:"stub";
    .qetl.io.native_day_fn:{[x] `date$x+0D02};
    r:@[.qetl.io.remote.spool.touched[([] time:2026.10.01D10:00 2026.10.02D10:00 2026.10.02D23:00);];`time;{x}];
    .qetl.io.calendar:old 0; .qetl.io.native_day_fn:old 1;
    .qunit.assertEquals[r;2026.10.01 2026.10.02 2026.10.03;"the 23:00 row is in partition 10.03"];
    .qunit.assertEquals[.qetl.io.remote.spool.touched[([] time:enlist 2026.10.01D10:00);`];`date$();"no time column, no days"]}

/ An error raised while a batch is taken, in place of the write; the real one is put back after.
.qt.qetl.io.remote.spool.replay_failing:{[d;e]
    old:.qetl.io.remote.accept;
    `.qetl.io.remote.accept set {[e;req;user] 'e}[e];
    r:.[.qetl.io.remote.spool.replay;(d;`w);{[e] e}];
    `.qetl.io.remote.accept set old;
    r}

/ an interrupt is not a verdict on the batch in hand: reported refused, it was never imported again
.qt.qetl.io.remote.spool.test_an_interrupt_ends_the_replay_and_refuses_no_batch:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    .qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch 3];
    .qunit.assertEquals[.qt.qetl.io.remote.spool.replay_failing[d;"stop"];"stop";"the interrupt is passed on"];
    .qunit.assertEquals[exec status from .qt.qetl.io.remote.spool.replay_failing[d;"no"];enlist `refused;"any other error is a refusal"]};

.qt.qetl.io.remote.spool.test_a_replay_asked_to_stop_takes_no_further_batch:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    .qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch 3];
    stop:d,"/x.stop";
    .qetl.io.remote.spool.stop_file:stop;
    (hsym `$stop) 0: enlist "";
    asked:.[.qetl.io.remote.spool.replay;(d;`w);{[e] e}];
    n:count .qetl.io.remote.journal;
    hdel hsym `$stop;
    r:.[.qetl.io.remote.spool.replay;(d;`w);{[e] e}];
    .qetl.io.remote.spool.stop_file:"";
    .qunit.assertEquals[asked;"stop";"the request ends the replay"];
    .qunit.assertEquals[n;0;"before the batch, not inside it"];
    .qunit.assertEquals[exec status from r;enlist `committed;"with no request it is taken"]};

/ an import killed before it finished its partitions: the next one's batches are all duplicates, and write nothing
.qt.qetl.io.remote.spool.test_a_duplicate_s_partitions_are_queued_for_the_finish:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    .qt.qetl.io.remote.spool.write[d;.qt.qetl.io.remote.spool.batch 3];
    .qt.qetl.io.remote.spool.queued:();
    mgr:.qetl.io.memory,enlist[`recover]!enlist {[t;f;e] .qt.qetl.io.remote.spool.queued,:enlist (t;f;e); 1};
    k:.qetl.io.remote.grant_key[`uat;`deals];
    .qetl.io.remote.grants[k]:@[.qetl.io.remote.grants k;`mgr;:;mgr];
    .qetl.io.remote.spool.replay[d;`w];
    .qunit.assertEquals[count .qt.qetl.io.remote.spool.queued;0;"a batch just written is the writer's own to queue"];
    .qetl.io.remote.spool.replay[d;`w];
    .qunit.assertEquals[.qt.qetl.io.remote.spool.queued;enlist (`sdeals;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000);"the duplicate's window is looked at"];
    .qunit.assertEquals[.qetl.io.remote.spool.requeue `symbol$();0;"no duplicate, nothing to queue"]};

/ an import of no batch only asks the readers, so what they answered is all it can report
.qt.qetl.io.remote.spool.test_an_empty_spool_reports_what_the_readers_answered:{[t]
    d:.qt.qetl.io.remote.spool.reset[];
    r:.qetl.io.remote.spool.replay[d;`w];
    .qunit.assertEquals[count r;0;"no batch"];
    rep:.qetl.io.remote.spool.report[r;`failed];
    .qunit.assertEquals[count each rep`committed`unreloaded`refused;0 0 0;"none is named"];
    .qunit.assertEquals[rep`reload;`failed;"but the readers' answer is there"]};
