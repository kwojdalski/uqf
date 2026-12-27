/ test_io_remote.q - extraction on one side, a receiver that owns the HDB on the other (#1650).
/ .
/ The client's `call` is in-process here ({[m] value m}), which is exactly the
/ message a q handle would carry; what a connection adds - the user - is
/ given to accept directly where a case needs it.

/ A fresh receiver: no grants, an in-memory journal, no reloads, no target table.
.qt.qetl.io.remote.reset:{[]
    `.qetl.io.remote.grants set (enlist `)!enlist (::);
    .qetl.io.remote.open `;
    `.qetl.io.remote.reloads set 0#.qetl.io.remote.reloads;
    if[`rdeals in tables `.; delete rdeals from `.];
    }

.qt.qetl.io.remote.schema:{[] ([] time:`timestamp$(); sym:`symbol$(); notional:`float$())}

.qt.qetl.io.remote.grant:{[mgr;users]
    .qetl.io.remote.serve[`uat;`deals;`mgr`target`schema`max_rows`users!(mgr;`rdeals;.qt.qetl.io.remote.schema[];100;users)]}

.qt.qetl.io.remote.opts:{[s]
    `on_conflict`row_key`time_column`range_from`range_to`source_version!
        (s;`sym`time;`time;2026.01.02D00:00:00.000000000;2026.01.03D00:00:00.000000000;`v1)}

.qt.qetl.io.remote.batch:{[] ([] time:2026.01.02D09:00:00.000000000 2026.01.02D10:00:00.000000000; sym:`EURUSD`GBPUSD; notional:1e6 2e6)}

.qt.qetl.io.remote.client:{[] .qetl.io.remote.manager[{[m] value m};`uat;`deals]}

.qt.qetl.io.remote.send:{[s;b] .qetl.io.write_keyed[.qt.qetl.io.remote.client[];`rdeals;b;.qt.qetl.io.remote.opts[s]]}

/ The request a client would send, for cases that tamper with one.
.qt.qetl.io.remote.request:{[s;b]
    o:.qt.qetl.io.remote.opts[s];
    .qetl.io.remote.request_keys!(`uat;`deals;`rdeals;.qetl.io.remote.batch_id[`uat;`deals;`rdeals;o;b];o;b)}

/ --- a batch lands through the receiver's manager -------------------------------------

.qt.qetl.io.remote.test_a_batch_is_committed_by_the_receivers_manager:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    n:.qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];
    .qunit.assertEquals[n;2;"the client reports the rows the receiver wrote"];
    .qunit.assertEquals[count rdeals;2;"and the receiver's target holds them"];
    .qunit.assertEquals[exec state from .qetl.io.remote.journal;enlist `committed;"the journal says committed"]};

.qt.qetl.io.remote.test_a_retry_after_a_lost_acknowledgement_appends_nothing:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    / the receiver commits, the answer is lost on the way back
    lossy:.qetl.io.remote.manager[{[m] value m; '"connection lost"};`uat;`deals];
    .qunit.assertThrows[{[mgr;b] .qetl.io.write_keyed[mgr;`rdeals;b;.qt.qetl.io.remote.opts[`append]]}[lossy];
        .qt.qetl.io.remote.batch[];"connection lost";"the client saw a failure"];
    .qunit.assertEquals[count rdeals;2;"though the receiver committed"];
    .qunit.assertEquals[.qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];2;"the retry is acknowledged"];
    .qunit.assertEquals[count rdeals;2;"and appends nothing a second time"]};

.qt.qetl.io.remote.test_a_different_batch_for_a_committed_append_window_is_refused:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];
    refetched:update notional:notional+1 from .qt.qetl.io.remote.batch[];
    .qunit.assertThrows[{[ignored;b] .qt.qetl.io.remote.send[`append;b]}[::];refetched;
        "remote: window 2026.01.02D00:00:00.000000000 - 2026.01.03D00:00:00.000000000 of deals was committed by batch*";
        "a re-fetch with other rows would append beside the first"];
    .qunit.assertEquals[count rdeals;2;"nothing was added"]};

/ A replace that spares rows by what its run read (life_columns, read_spans) is the same write at the receiver.
.qt.qetl.io.remote.test_a_sparing_replace_reaches_the_receiver:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    `rdeals set ([] time:2026.01.02D11:00:00 2026.01.02D12:00:00; sym:`STALE`OLD; notional:1 2f);
    o:.qt.qetl.io.remote.opts[`replace],`life_columns`read_spans`settled!(`time`time;([] range_from:enlist 2026.01.02D; range_to:enlist 2026.01.02D12:00:00);([] sym:`STALE`OLD));
    .qetl.io.write_keyed[.qt.qetl.io.remote.client[];`rdeals;.qt.qetl.io.remote.batch[];o];
    .qunit.assertEquals[asc exec sym from rdeals;asc `EURUSD`GBPUSD`OLD;"the row inside what was read is cleared, the one outside it kept"]};

.qt.qetl.io.remote.test_an_upsert_window_may_be_written_again:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qt.qetl.io.remote.send[`upsert;.qt.qetl.io.remote.batch[]];
    .qt.qetl.io.remote.send[`upsert;update notional:9e6 from .qt.qetl.io.remote.batch[]];
    .qunit.assertEquals[exec notional from rdeals;9e6 9e6;"the keyed write corrects the rows in place"]};

/ #2495: the journal kept every id it ever committed, so a re-send of X after Y
/ replaced it was answered `duplicate and never written - the destination kept
/ Y, where a direct write of X, Y, X leaves X.
.qt.qetl.io.remote.test_a_resend_after_a_later_batch_replaced_it_is_written:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    first_req:.qt.qetl.io.remote.request[`upsert;.qt.qetl.io.remote.batch[]];
    later_req:.qt.qetl.io.remote.request[`upsert;update notional:9e6 from .qt.qetl.io.remote.batch[]];
    .qetl.io.remote.accept[first_req;`];
    .qetl.io.remote.accept[later_req;`];
    r:.qetl.io.remote.accept[first_req;`];
    .qunit.assertEquals[(r`status;exec notional from rdeals);(`committed;1e6 2e6);"X is written again, as a direct write would"];
    .qunit.assertEquals[.qetl.io.remote.accept[first_req;`]`status;`duplicate;"and a retry of the latest batch is still a duplicate"]};

/ #2845: the other half of #2495's title - the batch's partition was removed
/ (retention, retire) and the refill, the same batch, was still answered
/ `duplicate: nothing written, the window recorded as covered over nothing.
.qt.qetl.io.remote.test_a_resend_after_its_partition_was_removed_is_written:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
    req:.qt.qetl.io.remote.request[`append;.qt.qetl.io.remote.batch[]];
    .qetl.io.remote.accept[req;`];
    .qetl.io.retire[root;2026.01.02;`rdeals];
    r:.qetl.io.remote.accept[req;`];
    .qunit.assertEquals[(r`status;r`rows);(`committed;2);"written again, not answered duplicate"];
    .qunit.assertEquals[count get hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/";2;"and the partition holds it"];
    .qunit.assertEquals[.qetl.io.remote.accept[req;`]`status;`duplicate;"a retry while it is held is still a duplicate"]};

/ `uqs data replay` replaced the partition: the log's rows are held there, and passed for the batch's own.
.qt.qetl.io.remote.test_a_resend_after_a_replay_of_its_day_is_written:{[t]
    {[how]
        .qt.qetl.io.remote.reset[];
        root:`$":",first system"mktemp -d"; journal:(1_string root),".journal";
        .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
        .qetl.io.remote.open hsym `$journal;
        req:.qt.qetl.io.remote.request[how;.qt.qetl.io.remote.batch[]]; o:req`opts;
        .qetl.io.remote.accept[req;`];
        cl:([] dataset:enlist `rdeals; range_from:enlist o`range_from; range_to:enlist o`range_to; touched:enlist enlist 2026.01.02);
        .qunit.assertEquals[count .qetl.io.remote.replaced[journal;cl;2026.01.02;0b];1;"it is counted"];
        both:update touched:enlist 2026.01.02 2026.01.03 from cl; / a claim of rows in two days: under append only when both go
        .qunit.assertEquals[count .qetl.io.remote.replaced[journal;both;2026.01.02 2026.01.03;0b];1;string[how],": both its days go"];
        .qunit.assertEquals[count .qetl.io.remote.replaced[journal;both;2026.01.02;0b];"j"$how=`upsert;string[how],": one of them goes"];
        .qunit.assertEquals[.qetl.io.remote.accept[req;`]`status;`duplicate;"counting changes nothing"];
        marked:.qetl.io.remote.replaced[journal;cl;2026.01.02;1b];
        .qetl.io.remote.put_back[journal;marked`batch_id];
        .qunit.assertEquals[.qetl.io.remote.accept[req;`]`status;`duplicate;"put back: the rows were not deleted after all"];
        / the replay: other rows in the partition's place
        p:hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/"; p set update time:time+0D03 from select from get p;
        .qetl.io.remote.replaced[journal;cl;2026.01.02;1b];
        .qetl.io.remote.open hsym `$journal; / as the next receiver does
        .qunit.assertEquals[.qetl.io.remote.accept[req;`]`status;`committed;string[how],": written again"];
        .qunit.assertEquals[count get p;4;"beside the log's rows"];
        .qetl.io.remote.open `} each `append`upsert;};

/ A finish of a manager killed at a step of its swap, and the process with it: nothing stays queued.
.qt.qetl.io.remote.kill_finish:{[mgr;name]
    `.qetl.io.step set {[name;s] if[s=name; '"killed"]}[name];
    r:@[mgr`finish;::;{[e] e}];
    `.qetl.io.step set {[name] (::)};
    `.qetl.io.touched set 0#.qetl.io.touched;
    r}

/ What a retire killed after its one rename leaves: the date only in staging, and no replacement beside it.
.qt.qetl.io.remote.park:{[root;d]
    `.qetl.io.touched set 0#.qetl.io.touched;
    .qetl.io.sh["mkdir -p";.qetl.io.staging[root],"/old/",string d];
    .qetl.io.sh["mv";(.qetl.io.part_path[root;d;`rdeals];.qetl.io.staged[root;`old;d;`rdeals])];}

/ The resend found the date missing, was judged gone, and the write restored the parked rows and appended them again.
.qt.qetl.io.remote.test_a_resend_while_its_partition_is_parked_in_staging_is_a_duplicate:{[t]
    {[strategy]
        .qt.qetl.io.remote.reset[];
        root:`$":",first system"mktemp -d";
        .qt.qetl.io.remote.grant[mgr:.qetl.io.hdb[root;`time];`symbol$()];
        req:.qt.qetl.io.remote.request[strategy;.qt.qetl.io.remote.batch[]];
        .qetl.io.remote.accept[req;`];
        .qunit.assertEquals[.qt.qetl.io.remote.kill_finish[mgr;`live_retired];"killed";"between the two renames"];
        .qunit.assertEquals[.qetl.io.parked[root;2026.01.02;`rdeals];1b;"the only copy is in staging"];
        .qunit.assertEquals[.qetl.io.remote.accept[req;`]`status;`duplicate;string[strategy],": it is held, not gone"];
        .qunit.assertEquals[count get hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/";2;"it is back, once"];
        .qunit.assertEquals[(mgr`finish)[];1;"and queued for the finish that never happened"];
        .qunit.assertEquals[.qetl.io.parked[root;2026.01.02;`rdeals];0b;"nothing is left parked"]} each `append`upsert`replace;};

/ upsert and replace doubled nothing, but the batch written again put its values back over a later release's
.qt.qetl.io.remote.test_a_resend_of_a_parked_batch_does_not_undo_a_later_release:{[t]
    {[strategy]
        .qt.qetl.io.remote.reset[];
        root:`$":",first system"mktemp -d";
        .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
        req:.qt.qetl.io.remote.request[strategy;b:.qt.qetl.io.remote.batch[]];
        .qetl.io.remote.accept[req;`];
        o:@[.qt.qetl.io.remote.opts strategy;`source_version;:;`v2]; b2:update notional:9e6 from b;
        .qetl.io.remote.accept[.qetl.io.remote.request_keys!(`uat;`deals;`rdeals;.qetl.io.remote.batch_id[`uat;`deals;`rdeals;o;b2];o;b2);`];
        .qt.qetl.io.remote.park[root;2026.01.02];
        .qunit.assertEquals[.qetl.io.remote.accept[req;`]`status;`duplicate;string[strategy],": the first release is not written again"];
        .qunit.assertEquals[get hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/notional";9e6 9e6;"the later one stands"]} each `upsert`replace;};

/ a kill after the replacement landed leaves both copies: the live one is the newer, and stays
.qt.qetl.io.remote.test_a_parked_copy_never_replaces_a_partition_that_landed:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    mgr:.qetl.io.hdb[root;`time];
    b:.qt.qetl.io.remote.batch[];
    mgr[`write][`rdeals;1#b];
    .qt.qetl.io.remote.park[root;2026.01.02];
    .qetl.io.stage[root;2026.01.02;`rdeals;.Q.en[root;b]];
    .qetl.io.sh["mv";(.qetl.io.staged[root;`new;2026.01.02;`rdeals];.qetl.io.part_path[root;2026.01.02;`rdeals])];
    .qunit.assertEquals[.qetl.io.parked[root;2026.01.02;`rdeals];0b;"a date with a live table is not parked"];
    .qunit.assertEquals[(mgr`holds)[`rdeals;b;()!()];enlist `all;"it is held"];
    .qunit.assertEquals[(mgr`holds)[`rdeals;b,update time:time+1D from b;()!()];`all`none;"also when another date is missing"];
    .qunit.assertEquals[count get hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/";2;"by the new partition, not the old one"]};

/ no replacement was staged, so no finish was owed: the partition comes back as it stood, and stays so
.qt.qetl.io.remote.test_a_date_put_back_from_a_retire_is_not_sorted:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    mgr:.qetl.io.hdb[root;`time];
    b:.qt.qetl.io.remote.batch[];
    mgr[`write][`rdeals;b];
    before:.qt.qetl.io.remote.bytes .qetl.io.part_path[root;2026.01.02;`rdeals];
    .qt.qetl.io.remote.park[root;2026.01.02];
    .qunit.assertEquals[(mgr`holds)[`rdeals;b;()!()];enlist `all;"it is held"];
    .qunit.assertEquals[(mgr`finish)[];0;"nothing is queued"];
    .qunit.assertEquals[.qt.qetl.io.remote.bytes .qetl.io.part_path[root;2026.01.02;`rdeals];before;"and every file is as it was"]};

/ Every file of a directory: its name and bytes.
.qt.qetl.io.remote.bytes:{[dir] f:asc key hsym `$dir; f!{[dir;f] read1 hsym `$dir,"/",string f}[dir] each f}

/ a writer alive between its renames holds the table's claim: the judgement waits for it, and is refused if it cannot have it
.qt.qetl.io.remote.test_a_missing_date_is_not_judged_while_a_live_writer_holds_the_table:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    mgr:.qetl.io.hdb[root;`time];
    b:.qt.qetl.io.remote.batch[];
    mgr[`write][`rdeals;b];
    .qt.qetl.io.remote.park[root;2026.01.02];
    / the parent process stands for another writer: alive, and not this one
    e:.qetl.io.claim_take[root;`$"rdeals/*";0D;.qetl.io.parent_pid[]];
    old:.qetl.io.hdb_lock_wait; .qetl.io.hdb_lock_wait:0D00:00:00.2;
    r:.[mgr`holds;(`rdeals;b;()!());{[e] e}];
    .qetl.io.hdb_lock_wait:old;
    .qunit.assertEquals[r like "hdb claim: could not claim rdeals/*";1b;"refused, not called gone"];
    .qunit.assertEquals[.qetl.io.parked[root;2026.01.02;`rdeals];1b;"and the other writer's parked copy is untouched"];
    .qetl.io.claim_give e;
    .qunit.assertEquals[(mgr`holds)[`rdeals;b;()!()];enlist `all;"once it has let go, the date is put back"]};

/ A day removed and filled again a window at a time: window 1, written, made the partition exist, and window 2 was answered
/ `duplicate for it and never written, both reported covered. A batch is judged by its own rows.
.qt.qetl.io.remote.test_a_window_of_a_removed_day_is_written_again_beside_its_sibling:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
    noon:2026.01.02D12:00:00.000000000;
    b:.qt.qetl.io.remote.batch[];
    reqs:{[strategy;b;w]
        o:@[.qt.qetl.io.remote.opts[strategy];`range_from`range_to;:;w];
        rows:update time:time+w[0]-2026.01.02D00:00 from b;
        .qetl.io.remote.request_keys!(`uat;`deals;`rdeals;.qetl.io.remote.batch_id[`uat;`deals;`rdeals;o;rows];o;rows)};
    ws:((2026.01.02D00:00:00.000000000;noon);(noon;2026.01.03D00:00:00.000000000));
    r:{[root;b;ws;reqs;strategy]
        q:reqs[strategy;b] each ws;
        first_:.qetl.io.remote.accept[;`] each q;
        again:.qetl.io.remote.accept[;`] each q;
        .qetl.io.retire[root;2026.01.02;`rdeals];
        refill:.qetl.io.remote.accept[;`] each q;
        n:count get hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/time";
        .qetl.io.retire[root;2026.01.02;`rdeals]; .qetl.io.remote.forget each q`batch_id;
        ((first_;again;refill)@\:\:`status;n)}[root;b;ws;reqs] each `upsert`append;
    want:((`committed`committed;`duplicate`duplicate;`committed`committed);4);
    .qunit.assertEquals[r;(want;want);"both windows are written again, and neither twice"]};

/ A batch another release has since replaced, sent again late, put its older rows over the newer: a row the later batch dropped
/ read as "part of it is gone".
.qt.qetl.io.remote.test_a_late_resend_never_overwrites_a_later_batch:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
    send:{[v;b] o:@[.qt.qetl.io.remote.opts[`replace];`source_version;:;v];
        .qetl.io.remote.accept[.qetl.io.remote.request_keys!(`uat;`deals;`rdeals;.qetl.io.remote.batch_id[`uat;`deals;`rdeals;o;b];o;b);`]`status};
    old:.qt.qetl.io.remote.batch[]; new:update notional:9e6 from 1#old;
    said:send'[`v1`v2`v1;(old;new;old)];
    now:get hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/notional";
    .qetl.io.retire[root;2026.01.02;`rdeals];
    .qunit.assertEquals[(said;now;send[`v1;old]);(`committed`committed`duplicate;enlist 9e6;`committed);"the newer row stands; with the day gone there is nothing newer to protect"]};

/ A sibling worker's later batch, of another partition of the same days, says nothing of this one's rows: some of them gone are
/ lost, and are written again.
.qt.qetl.io.remote.test_a_sibling_partition_s_later_batch_hides_no_loss:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
    send:{[pt;b] o:.qt.qetl.io.remote.opts[`upsert],enlist[`partition]!enlist pt;
        .qetl.io.remote.accept[.qetl.io.remote.request_keys!(`uat;`deals;`rdeals;.qetl.io.remote.batch_id[`uat;`deals;`rdeals;o;b];o;b);`]`status};
    mine:.qt.qetl.io.remote.batch[]; theirs:update sym:`USDJPY`USDCHF from mine;
    send'[`a`b;(mine;theirs)];
    p:hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/"; p set select from (select from get p) where not sym=`GBPUSD;
    .qunit.assertEquals[send[`a;mine];`committed;"part of it is gone, and no batch of its own partition replaced it"];
    .qunit.assertEquals[asc value exec sym from get p;`s#`EURUSD`GBPUSD`USDCHF`USDJPY;"its lost row is back beside the sibling's"]};

/ What the destination holds of a batch, date by date: a corrected row is still there, a missing one is not.
.qt.qetl.io.remote.test_holds_is_told_by_the_batch_s_own_rows:{[t]
    root:`$":",first system"mktemp -d";
    mgr:.qetl.io.hdb[root;`time];
    b:([] time:2026.01.02D+0D01*1+til 4;id:1 2 3 4;sym:`a`b`a`c);
    mgr[`write][`rdeals;2#b];
    ask:{[mgr;k;b] first (mgr`holds)[`rdeals;b;$[count k; enlist[`row_key]!enlist k; ()!()]]}[mgr];
    moved:update time:time+0D00:30 from 1#b;
    .qunit.assertEquals[ask[;2#b] each (`symbol$();`id;`sym;`sym`id);4#`all;"its rows are there by time, by key, by an enumerated key"];
    .qunit.assertEquals[ask[;b] each (`symbol$();`id;`sym`id);3#`part;"two of its four rows are"];
    .qunit.assertEquals[ask[;2_b] each (`symbol$();`id;`sym`id);3#`none;"rows of the same day that never came"];
    .qunit.assertEquals[ask[;moved] each (`id;`symbol$());`all`none;"a keyed row is there under any time"]};

.qt.qetl.io.remote.test_an_append_resend_with_part_of_it_removed_is_refused_as_in_doubt:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
    o:@[.qt.qetl.io.remote.opts[`append];`range_to;:;2026.01.04D00:00:00.000000000];
    b:update time:time+0D 1D from .qt.qetl.io.remote.batch[];
    req:.qetl.io.remote.request_keys!(`uat;`deals;`rdeals;.qetl.io.remote.batch_id[`uat;`deals;`rdeals;o;b];o;b);
    .qetl.io.remote.accept[req;`];
    .qetl.io.retire[root;2026.01.02;`rdeals];
    .qunit.assertThrows[.qetl.io.remote.accept[;`];req;"*was committed but part of it is gone from rdeals*";
        "01-03 still holds its row: appending the batch again would double it"];
    .qunit.assertEquals[count get hsym `$.qetl.io.part_path[root;2026.01.03;`rdeals],"/";1;"and nothing was written"]};

.qt.qetl.io.remote.test_a_resend_whose_first_chunk_was_removed_is_not_answered_duplicate:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
    req:.qt.qetl.io.remote.request[`upsert;.qt.qetl.io.remote.batch[]];
    .qetl.io.remote.accept[req;`];
    .qetl.io.retire[root;2026.01.02;`rdeals];
    c:.qetl.io.remote.chunk_keys!(`uat;`deals;`rdeals;req`batch_id;req`opts;0;1;req`batch);
    .qunit.assertEquals[.qetl.io.remote.accept_chunk[c;`]`status;`committed;"its one chunk is written again"]};

/ #3339: accept_chunk asked holds about the FIRST chunk's rows only, so a
/ resend whose later partition was removed was answered `duplicate at its
/ first chunk and the missing rows never written again.
.qt.qetl.io.remote.test_a_chunked_resend_whose_later_partition_was_removed_is_written:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    .qt.qetl.io.remote.grant[.qetl.io.hdb[root;`time];`symbol$()];
    o:@[.qt.qetl.io.remote.opts[`upsert];`range_to;:;2026.01.04D00:00:00.000000000];
    b:update time:time+0D 1D from .qt.qetl.io.remote.batch[];
    mgr:.qt.qetl.io.remote.client[];
    send:{[mgr;o;b] .qt.qetl.io.remote.chunked[{[mgr;o;b;x] .qetl.io.write_keyed[mgr;`rdeals;b;o]}[mgr;o;b]]};
    send[mgr;o;b];
    .qetl.io.retire[root;2026.01.03;`rdeals];
    .qunit.assertEquals[send[mgr;o;b];2;"the resend is acknowledged"];
    .qunit.assertEquals[count get hsym `$.qetl.io.part_path[root;2026.01.03;`rdeals],"/";1;
        "and the removed partition holds its row again"];
    c:{[o;b;i] .qetl.io.remote.chunk_keys!(`uat;`deals;`rdeals;.qetl.io.remote.batch_id[`uat;`deals;`rdeals;o;b];o;i;2;enlist b i)}[o;b];
    r:.qt.qetl.io.remote.chunked[{[c;x] a:.qetl.io.remote.accept_chunk[c 0;`]`status; (a;.qetl.io.remote.accept_chunk[c 1;`]`status)}[c]];
    .qunit.assertEquals[r;`staged`duplicate;"with every row held, the first chunk is staged and the whole batch is the duplicate"];
    .qunit.assertEquals[count get hsym `$.qetl.io.part_path[root;2026.01.02;`rdeals],"/";1;"nothing doubled"]};

.qt.qetl.io.remote.test_a_restatement_is_a_new_window:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];
    o:@[.qt.qetl.io.remote.opts[`append];`source_version;:;`v2];
    .qetl.io.write_keyed[.qt.qetl.io.remote.client[];`rdeals;update notional:5e6 from .qt.qetl.io.remote.batch[];o];
    .qunit.assertEquals[count rdeals;4;"under a new source_version, append does what it says"]};

/ --- a pending batch the receiver cannot vouch for -----------------------------------

.qt.qetl.io.remote.test_a_pending_append_is_refused_as_in_doubt:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    req:.qt.qetl.io.remote.request[`append;.qt.qetl.io.remote.batch[]];
    / a receiver that died between recording the batch and committing it
    .qetl.io.remote.record[req`batch_id;req;`pending;2];
    .qunit.assertThrows[{[r;u] .qetl.io.remote.accept[r;u]}[req];`;
        "*was pending when the receiver stopped*";"refused, not appended again"];
    .qunit.assertEquals[`rdeals in tables `.;0b;"nothing was written"];
    .qetl.io.remote.forget req`batch_id;
    .qunit.assertEquals[(.qetl.io.remote.accept[req;`])`status;`committed;"once the operator forgets it, it goes"]};

.qt.qetl.io.remote.test_a_pending_upsert_is_written_again:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    req:.qt.qetl.io.remote.request[`upsert;.qt.qetl.io.remote.batch[]];
    .qetl.io.remote.record[req`batch_id;req;`pending;2];
    .qunit.assertEquals[(.qetl.io.remote.accept[req;`])`status;`committed;"an idempotent write is safe to repeat"]};

.qt.qetl.io.remote.test_a_restarted_receiver_keeps_its_journal:{[t]
    .qt.qetl.io.remote.reset[];
    f:hsym `$(first system"mktemp -d"),"/journal";
    .qetl.io.remote.open f;
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];
    `.qetl.io.remote.journal set .qetl.io.remote.empty_journal[];
    .qunit.assertEquals[.qetl.io.remote.open f;1;"the committed batch is read back"];
    .qunit.assertEquals[.qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];2;"so a resend is a duplicate"];
    .qunit.assertEquals[count rdeals;2;"not a second append"];
    .qetl.io.remote.open `};

.qt.qetl.io.remote.test_a_journal_cut_mid_write_reopens_its_previous_generation:{[t]
    / a kill part way through persist: the journal file is half its bytes (#2436)
    .qt.qetl.io.remote.reset[];
    f:hsym `$(first system"mktemp -d"),"/journal";
    .qetl.io.remote.open f;
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];
    system"truncate -s ",string[(hcount f) div 2]," ",1_string f;
    `.qetl.io.remote.journal set .qetl.io.remote.empty_journal[];
    n:@[.qetl.io.remote.open;f;{[e] "ERR: ",e}];
    .qunit.assertEquals[n;1;"the receiver reopens the journal it last wrote whole"];
    .qunit.assertTrue[all (exec state from .qetl.io.remote.journal) in `pending`committed;"with a state it recorded"];
    .qetl.io.remote.open `};

/ --- admission ---------------------------------------------------------------------

.qt.qetl.io.remote.test_an_ungranted_dataset_is_refused:{[t]
    .qt.qetl.io.remote.reset[];
    .qunit.assertThrows[{[ignored;b] .qt.qetl.io.remote.send[`append;b]}[::];.qt.qetl.io.remote.batch[];
        "remote: nothing is granted for deals of attachment uat";"refused"]};

.qt.qetl.io.remote.test_two_distinct_pairs_never_share_a_grant:{[t]
    / joined with "|", (a|b; c) and (a; b|c) were one key (#2316)
    .qt.qetl.io.remote.reset[];
    g:{[tgt] `mgr`target`schema`max_rows`users!(.qetl.io.memory;tgt;.qt.qetl.io.remote.schema[];100;`symbol$())};
    .qetl.io.remote.serve[`$"a|b";`c;g `ra];
    .qetl.io.remote.serve[`a;`$"b|c";g `rb];
    .qunit.assertEquals[count 1_key .qetl.io.remote.grants;2;"two grants"];
    .qunit.assertEquals[.qetl.io.remote.withdraw[`a;`$"b|c"];1b;"the second is withdrawn"];
    .qunit.assertEquals[.qetl.io.remote.grant_for[`$"a|b";`c]`target;`ra;"the first is still granted, to its own target"]};

.qt.qetl.io.remote.test_a_user_the_grant_does_not_name_is_refused:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;enlist `extractor];
    req:.qt.qetl.io.remote.request[`append;.qt.qetl.io.remote.batch[]];
    .qunit.assertThrows[{[r;u] .qetl.io.remote.accept[r;u]}[req];`mallory;
        "remote: mallory may not write deals of attachment uat";"refused"];
    .qunit.assertEquals[(.qetl.io.remote.accept[req;`extractor])`status;`committed;"the named user may"]};

.qt.qetl.io.remote.test_a_schema_mismatch_is_refused_before_anything_is_written:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qunit.assertThrows[{[ignored;b] .qt.qetl.io.remote.send[`append;b]}[::];
        update notional:`long$notional from .qt.qetl.io.remote.batch[];
        "remote: rdeals's batch types differ from its schema";"wrong types"];
    .qunit.assertThrows[{[ignored;b] .qt.qetl.io.remote.send[`append;b]}[::];
        delete notional from .qt.qetl.io.remote.batch[];
        "remote: rdeals takes columns time sym notional, not time sym";"wrong columns"];
    .qunit.assertEquals[`rdeals in tables `.;0b;"nothing was written"]};

.qt.qetl.io.remote.test_rows_outside_the_window_are_refused:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qunit.assertThrows[{[ignored;b] .qt.qetl.io.remote.send[`append;b]}[::];
        update time:time+1D from .qt.qetl.io.remote.batch[];"remote: rows of rdeals lie outside the window*";"refused"]};

.qt.qetl.io.remote.test_a_batch_over_the_limit_is_refused:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    big:101#.qt.qetl.io.remote.batch[];
    .qunit.assertThrows[{[ignored;b] .qt.qetl.io.remote.send[`append;b]}[::];big;
        "remote: a batch of 101 rows is over rdeals's limit of 100";"refused"]};

.qt.qetl.io.remote.test_a_request_carries_data_only:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    req:.qt.qetl.io.remote.request[`append;.qt.qetl.io.remote.batch[]];
    .qunit.assertThrows[{[r;u] .qetl.io.remote.accept[r;u]}[req,enlist[`root]!enlist `:/elsewhere];`;
        "remote: a request carries exactly*";"no extra key, such as a root"];
    bad:@[req;`opts;,;enlist[`partition]!enlist `:/elsewhere];
    .qunit.assertThrows[{[r;u] .qetl.io.remote.accept[r;u]}[bad];`;
        "remote: opts carry data only - no function and no path";"no path in an option"];
    bad:@[req;`opts;,;enlist[`row_key]!enlist {[x] x}];
    .qunit.assertThrows[{[r;u] .qetl.io.remote.accept[r;u]}[bad];`;
        "remote: opts carry data only - no function and no path";"no code in an option"];
    bad:@[req;`batch;:;update notional:2*notional from req`batch];
    .qunit.assertThrows[{[r;u] .qetl.io.remote.accept[r;u]}[bad];`;
        "remote: the batch does not match its id - altered in transit";"an id that does not match"]};

.qt.qetl.io.remote.test_the_gate_admits_entry_points_only:{[t]
    req:.qt.qetl.io.remote.request[`append;.qt.qetl.io.remote.batch[]];
    .qunit.assertTrue[.qetl.io.remote.permitted (`.qetl.io.remote.submit;req);"a submit"];
    .qunit.assertTrue[.qetl.io.remote.permitted (`.qetl.io.remote.finish;`uat;`deals);"a finish"];
    .qunit.assertFalse[.qetl.io.remote.permitted "exit 0";"a string of q"];
    .qunit.assertFalse[.qetl.io.remote.permitted (`.qetl.io.remote.forget;`x);"the operator's own call"];
    .qunit.assertFalse[.qetl.io.remote.permitted (`.qetl.io.remote.finish;`uat);"the wrong number of arguments"];
    .qunit.assertFalse[.qetl.io.remote.permitted (`.qetl.io.remote.finish;`uat;{[x] x});"a function as an argument"]};

/ --- durable is not queryable ----------------------------------------------------------

.qt.qetl.io.remote.test_a_failed_reload_is_reported_apart_from_the_durable_write:{[t]
    .qt.qetl.io.remote.reset[];
    m:.qetl.io.memory,`finish`on_ready!({[x] 1};{[s] '"hdb1 refused the reload"});
    .qt.qetl.io.remote.grant[m;`symbol$()];
    .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];
    r:.qetl.io.remote.finish[`uat;`deals];
    .qunit.assertEquals[r`finished`reload;(1;`failed);"finished durably, not reloaded"];
    .qunit.assertEquals[r`error;"hdb1 refused the reload";"with the reader's error"];
    .qunit.assertEquals[.qetl.io.finish .qt.qetl.io.remote.client[];1;"the client's finish still reports what is durable"];
    s:.qetl.io.remote.status[];
    .qunit.assertEquals[exec state from 0!s`journal;enlist `committed;"the journal still says committed"];
    .qunit.assertEquals[exec outcome from 0!s`reloads;enlist `failed;"and the reload says failed"]};

/ --- a real HDB, written by the receiver's scoped writer ----------------------------------

.qt.qetl.io.remote.test_the_receiver_writes_a_native_hdb_through_hdb_scoped:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    (` sv root,`sym) set `symbol$();
    b:`max_date`deadline`destination!(2026.01.31;2099.01.01D00:00:00.000000000;`dest_test);
    .qt.qetl.io.remote.grant[.qetl.io.hdb_scoped[root;`time;b];`symbol$()];
    .qt.qetl.io.remote.send[`upsert;.qt.qetl.io.remote.batch[]];
    .qunit.assertEquals[.qetl.io.finish .qt.qetl.io.remote.client[];1;"one partition finished"];
    .qunit.assertEquals[count get ` sv .Q.par[root;2026.01.02;`rdeals],`sym;2;"the rows are in the day's partition"];
    late:update time:2026.02.01D09:00:00.000000000 from .qt.qetl.io.remote.batch[];
    o:@[.qt.qetl.io.remote.opts[`upsert];`range_from`range_to;:;2026.02.01D00:00:00.000000000 2026.02.02D00:00:00.000000000];
    .qunit.assertThrows[{[mgr;x] .qetl.io.write_keyed[mgr;`rdeals;x 0;x 1]}[.qt.qetl.io.remote.client[]];(late;o);
        "hdb_scoped: rdeals would write 2026.02.01*";"the scoped writer's date bounds still hold"];
    .qunit.assertEquals[exec state from .qetl.io.remote.journal where range_from=2026.02.01D00:00:00.000000000;
        `symbol$();"refused by the writer before it wrote: never committed, and not left in doubt"]};

/ Past the deadline - where the stack's end-of-day fence begins - the receiver's
/ writer refuses the batch, and nothing reaches the HDB or the journal's commits
/ (#1650). attached_receiver.q also stops itself there, on a one-minute timer.
.qt.qetl.io.remote.test_past_the_end_of_day_fence_the_receiver_writes_nothing:{[t]
    .qt.qetl.io.remote.reset[];
    root:`$":",first system"mktemp -d";
    (` sv root,`sym) set `symbol$();
    b:`max_date`deadline`destination!(2026.01.31;2000.01.01D00:00:00.000000000;`dest_test);
    .qt.qetl.io.remote.grant[.qetl.io.hdb_scoped[root;`time;b];`symbol$()];
    .qunit.assertThrows[{[mgr;x] .qetl.io.write_keyed[mgr;`rdeals;x 0;x 1]}[.qt.qetl.io.remote.client[]];
        (.qt.qetl.io.remote.batch[];.qt.qetl.io.remote.opts[`upsert]);
        "hdb_scoped: rdeals - the end-of-day fence began at 2000.01.01D00:00:00*";"refused at the fence"];
    .qunit.assertEquals[key root;enlist `sym;"no partition was written"];
    .qunit.assertEquals[exec state from .qetl.io.remote.journal;`symbol$();"nothing committed, nothing left pending"];
    / the next session's receiver, its fence ahead: the window was wedged "pending when the receiver stopped"
    .qt.qetl.io.remote.grant[.qetl.io.hdb_scoped[root;`time;@[b;`deadline;:;2099.01.01D00:00:00.000000000]];`symbol$()];
    .qunit.assertEquals[.qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];2;"the same window is written on retry"]};

/ --- what the client forwards ---------------------------------------------------------

.qt.qetl.io.remote.test_flush_and_recover_are_forwarded_to_the_grants_manager:{[t]
    .qt.qetl.io.remote.reset[];
    m:.qetl.io.memory,`flush`recover!({[upto] `finished`pending!1 0};{[tgt;f;e] $[tgt=`rdeals; 2; 0]});
    .qt.qetl.io.remote.grant[m;`symbol$()];
    c:.qt.qetl.io.remote.client[];
    .qunit.assertEquals[.qetl.io.flush[c;2026.01.03D00:00:00.000000000];`finished`pending!1 0;"flush answers as the receiver's manager did"];
    .qunit.assertEquals[.qetl.io.recover[c;`ignored;2026.01.01D00:00:00.000000000;2026.01.03D00:00:00.000000000];2;
        "recover runs on the grant's own target, whatever the client names"]};

.qt.qetl.io.remote.test_an_unkeyed_write_is_refused:{[t]
    .qunit.assertThrows[{[ignored;b] .qetl.io.write[.qt.qetl.io.remote.client[];`rdeals;b]}[::];.qt.qetl.io.remote.batch[];
        "remote: rdeals takes keyed writes from the bounded shell, with their window";"no window, no write"]};

/ --- a batch larger than one message, in chunks ------------------------------------------

.qt.qetl.io.remote.chunked:{[f]
    saved:.qetl.io.remote`chunk_rows`max_staged_rows`staged;
    `.qetl.io.remote.chunk_rows set 1;
    `.qetl.io.remote.staged set (enlist `)!enlist (::);
    r:@[f;::;{[e] (`error;e)}];
    `.qetl.io.remote.chunk_rows set saved 0;
    `.qetl.io.remote.max_staged_rows set saved 1;
    `.qetl.io.remote.staged set saved 2;
    $[(0h=type r) and `error~first r; 'last r; r]}

.qt.qetl.io.remote.chunk:{[s;seq;of;b]
    o:.qt.qetl.io.remote.opts[s];
    .qetl.io.remote.chunk_keys!(`uat;`deals;`rdeals;.qetl.io.remote.batch_id[`uat;`deals;`rdeals;o;b];o;seq;of;$[of=1; b; enlist b seq])}

.qt.qetl.io.remote.test_a_batch_in_chunks_commits_once_it_is_whole:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    n:.qt.qetl.io.remote.chunked[{[x] .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]]}];
    .qunit.assertEquals[n;2;"two one-row chunks, one batch of two rows"];
    .qunit.assertEquals[count rdeals;2;"written once whole"];
    .qunit.assertEquals[count .qetl.io.remote.journal;1;"journalled as one batch"]};

/ A grant whose messages carry at most n rows, and a batch of four rows inside the window.
.qt.qetl.io.remote.grant_rows:{[n]
    .qetl.io.remote.serve[`uat;`deals;`mgr`target`schema`max_rows`users!(.qetl.io.memory;`rdeals;.qt.qetl.io.remote.schema[];n;`symbol$())]}

.qt.qetl.io.remote.four:{[] ([] time:2026.01.02D09:00:00.000000000+(0D01*til 4); sym:`EURUSD`GBPUSD`USDJPY`AUDUSD; notional:1e6 2e6 3e6 4e6)}

.qt.qetl.io.remote.test_a_batch_over_max_rows_commits_in_chunks_that_keep_to_it:{[t]
    / max_rows bounds a message, not the window its chunks reassemble (#2313)
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant_rows[2];
    n:.qt.qetl.io.remote.chunked[{[x] .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.four[]]}];
    .qunit.assertEquals[n;4;"four one-row chunks commit one batch of four rows"];
    .qunit.assertEquals[count rdeals;4;"written once whole"]};

.qt.qetl.io.remote.test_a_batch_over_max_rows_sent_whole_is_still_refused:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant_rows[2];
    .qunit.assertThrows[{[ignored;b] .qt.qetl.io.remote.send[`append;b]}[::];.qt.qetl.io.remote.four[];
        "remote: a batch of 4 rows is over rdeals's limit of 2";"one message keeps to max_rows"]};

.qt.qetl.io.remote.test_a_chunked_batch_over_the_staging_limit_is_refused:{[t]
    / the reassembled batch's own limit is max_staged_rows (#2313); four one-row
    / chunks can never fit three slots, so the first chunk refuses it whole (#2327)
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant_rows[2];
    .qunit.assertThrows[{[ignored;x] .qt.qetl.io.remote.chunked[{[y]
            `.qetl.io.remote.max_staged_rows set 3;
            .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.four[]]}]}[::];::;
        "remote: a batch of 4 chunks is over the 3 rows this receiver stages";"four rows are over a staging limit of three"];
    .qunit.assertEquals[`rdeals in tables `.;0b;"nothing written"]};

.qt.qetl.io.remote.test_a_batch_whose_chunks_stop_half_way_writes_nothing:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    r:.qt.qetl.io.remote.chunked[{[x] .qetl.io.remote.accept_chunk[.qt.qetl.io.remote.chunk[`append;0;2;.qt.qetl.io.remote.batch[]];`]}];
    .qunit.assertEquals[r`status;`staged;"the first chunk is staged"];
    .qunit.assertEquals[`rdeals in tables `.;0b;"nothing is written until the last"]};

.qt.qetl.io.remote.test_a_committed_batch_answers_duplicate_at_its_first_chunk:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qt.qetl.io.remote.send[`append;.qt.qetl.io.remote.batch[]];
    r:.qt.qetl.io.remote.chunked[{[x] .qetl.io.remote.accept_chunk[.qt.qetl.io.remote.chunk[`append;0;2;.qt.qetl.io.remote.batch[]];`]}];
    .qunit.assertEquals[r`status;`duplicate;"not staged again"];
    .qunit.assertEquals[count rdeals;2;"nor written"]};

.qt.qetl.io.remote.test_a_receiver_over_its_staging_limit_refuses_as_busy:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    / two: the first batch's chunk not yet in is held at a row (#2327)
    .qunit.assertThrows[{[ignored;x] .qt.qetl.io.remote.chunked[{[y]
            `.qetl.io.remote.max_staged_rows set 2;
            .qetl.io.remote.accept_chunk[.qt.qetl.io.remote.chunk[`append;0;2;.qt.qetl.io.remote.batch[]];`];
            .qetl.io.remote.accept_chunk[.qt.qetl.io.remote.chunk[`upsert;0;2;.qt.qetl.io.remote.batch[]];`]}]}[::];::;
        "remote: busy*";"a second batch's chunk past the limit is refused"]};

.qt.qetl.io.remote.test_announcing_more_chunks_than_the_receiver_stages_is_refused:{[t]
    / a slot per chunk would be made before any row was charged (#2327)
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    r:.qt.qetl.io.remote.chunked[{[x]
        `.qetl.io.remote.max_staged_rows set 10;
        c:.qt.qetl.io.remote.chunk[`append;0;100000;.qt.qetl.io.remote.batch[]];
        (.[.qetl.io.remote.accept_chunk;(c;`);{[e] e}];count .qetl.io.remote.staged)}];
    .qunit.assertEquals[r 0;"remote: a batch of 100000 chunks is over the 10 rows this receiver stages";"refused"];
    .qunit.assertEquals[r 1;1;"before a slot is made: nothing staged"]};

.qt.qetl.io.remote.test_chunks_not_yet_in_are_charged_against_the_staging_limit:{[t]
    / three announced chunks hold three rows of four, though one row has come (#2327)
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    .qunit.assertThrows[{[ignored;x] .qt.qetl.io.remote.chunked[{[y]
            `.qetl.io.remote.max_staged_rows set 4;
            .qetl.io.remote.accept_chunk[.qt.qetl.io.remote.chunk[`append;0;3;.qt.qetl.io.remote.batch[]];`];
            .qetl.io.remote.accept_chunk[.qt.qetl.io.remote.chunk[`upsert;0;2;.qt.qetl.io.remote.batch[]];`]}]}[::];::;
        "remote: busy - 3 rows are staged, the limit is 4*";"the second batch has no room left"]};

.qt.qetl.io.remote.test_an_empty_chunk_is_refused:{[t]
    / an empty chunk would hold its slot open without spending a row (#2327)
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    c:@[.qt.qetl.io.remote.chunk[`append;0;2;.qt.qetl.io.remote.batch[]];`rows;0#];
    r:.qt.qetl.io.remote.chunked[{[c;x] (.[.qetl.io.remote.accept_chunk;(c;`);{[e] e}];count .qetl.io.remote.staged)}[c]];
    .qunit.assertEquals[r 0;"remote: a chunk carries at least one row";"refused"];
    .qunit.assertEquals[r 1;1;"nothing staged"]};

.qt.qetl.io.remote.test_a_stale_staged_batch_is_dropped:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    n:.qt.qetl.io.remote.chunked[{[x]
        .qetl.io.remote.accept_chunk[.qt.qetl.io.remote.chunk[`append;0;2;.qt.qetl.io.remote.batch[]];`];
        .qetl.io.remote.expire_staged[.z.p+.qetl.io.remote.stage_ttl+0D00:00:01]}];
    .qunit.assertEquals[n;1;"its client gave up: the next run sends it whole"]};

.qt.qetl.io.remote.test_a_sorted_batch_sent_in_chunks_matches_its_id:{[t]
    / xasc leaves s# on the sort column and the receiver's raze of the chunks drops it (#2439)
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    b:`time xasc ([] time:2026.01.02D11:00:00.000000000 2026.01.02D09:00:00.000000000 2026.01.02D10:00:00.000000000;
        sym:`USDJPY`EURUSD`GBPUSD; notional:3e6 1e6 2e6);
    n:.qt.qetl.io.remote.chunked[{[b;x] .qt.qetl.io.remote.send[`append;b]}[b]];
    .qunit.assertEquals[n;3;"three one-row chunks of a sorted window commit"];
    .qunit.assertEquals[count rdeals;3;"and every row is written"]};

.qt.qetl.io.remote.test_a_batch_still_arriving_is_not_dropped_however_long_it_takes:{[t]
    / expiry judges inactivity, not age: every chunk lands inside the time-to-live,
    / the whole takes longer than it (#2435)
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    ttl:.qetl.io.remote.stage_ttl;
    `.qetl.io.remote.stage_ttl set 0D00:00:00.3;
    slow:.qetl.io.remote.manager[{[m] r:value m; system"sleep 0.2"; r};`uat;`deals];
    b:([] time:2026.01.02D09:00:00.000000000+(0D01*til 3); sym:`EURUSD`GBPUSD`USDJPY; notional:1e6 2e6 3e6);
    n:@[.qt.qetl.io.remote.chunked;{[mgr;b;x] .qetl.io.write_keyed[mgr;`rdeals;b;.qt.qetl.io.remote.opts[`append]]}[slow;b];{[e] e}];
    `.qetl.io.remote.stage_ttl set ttl;
    .qunit.assertEquals[n;3;"three chunks over 0.6s against a 0.3s time-to-live commit"];
    .qunit.assertEquals[count rdeals;3;"and every row is written"]};

.qt.qetl.io.remote.test_chunks_that_do_not_reassemble_their_batch_are_refused:{[t]
    .qt.qetl.io.remote.reset[];
    .qt.qetl.io.remote.grant[.qetl.io.memory;`symbol$()];
    b:.qt.qetl.io.remote.batch[];
    c0:.qt.qetl.io.remote.chunk[`append;0;2;b];
    c1:@[.qt.qetl.io.remote.chunk[`append;1;2;b];`rows;{[r] update notional:9e9 from r}];
    .qunit.assertThrows[{[cs;x] .qt.qetl.io.remote.chunked[{[cs;y] .qetl.io.remote.accept_chunk[;`] each cs}[cs]]}[(c0;c1)];::;
        "remote: the batch does not match its id - altered in transit";"refused, nothing written"];
    .qunit.assertEquals[`rdeals in tables `.;0b;"nothing written"]};

.qt.qetl.io.remote.test_the_gate_admits_a_chunk:{[t]
    .qunit.assertTrue[.qetl.io.remote.permitted (`.qetl.io.remote.submit_chunk;.qt.qetl.io.remote.chunk[`append;0;1;.qt.qetl.io.remote.batch[]]);"a chunk"]};

/ --- #3260 ---------------------------------------------------------------------------------

/ COREB-16: ` means in-process to every grant; a remote connection with no user was handed on as `.
.qt.qetl.io.remote.test_a_remote_connection_with_no_user_is_refused:{[t]
    .qunit.assertEquals[(.qetl.io.remote.caller[0i;`];.qetl.io.remote.caller[5i;`alice]);(`;`alice);
        "in-process is `, a connection is its user"];
    .qunit.assertThrows[{.qetl.io.remote.caller[5i;x]};`;
        "remote: a connection with no user may not write*";"no user is no writer, not an in-process call"]};

/ GROWTH-9: one reload outcome per grant is kept - status reads only the last.
.qt.qetl.io.remote.test_reloads_keep_the_last_outcome_per_grant:{[t]
    .qt.qetl.io.remote.reset[];
    m:.qetl.io.memory,enlist[`on_ready]!enlist {[s] 1b};
    {[m;i] .qetl.io.remote.reload[`uat;`deals;m;`finished`pending`final!(i;0;1b)]}[m] each 1 2 3;
    .qetl.io.remote.reload[`uat;`other;m;`finished`pending`final!(9;0;1b)];
    .qunit.assertEquals[select dataset, finished from .qetl.io.remote.reloads;([] dataset:`deals`other; finished:3 9);
        "the last of each, not a row per reload"]};

.qt.qetl.io.remote.test_plain_looks_inside_a_table:{[t]
    .qunit.assertEquals[.qetl.io.remote.plain ([] a:1 2; s:`x`y);1b;"plain data"];
    .qunit.assertEquals[.qetl.io.remote.plain ([] f:({1};{x}));0b;"a column of lambdas"];
    .qunit.assertEquals[.qetl.io.remote.plain ([] s:`:/etc/passwd`b);0b;"a column of file symbols"];
    .qunit.assertEquals[.qetl.io.remote.plain ([k:1 2] f:({1};{x}));0b;"a keyed table's value column"]};
