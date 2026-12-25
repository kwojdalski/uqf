/ io_remote_spool.q - a remote backfill SHIPPED instead of streamed (#3548): .qetl.io.remote.spool.
/ .
/ WHY. A receiver that must run for the whole backfill (io_remote.q) dies with a flaky link. Here the
/ extractor's `call` writes each message to a local spool instead of sending it, the spool is copied to
/ the stack's machine, and a one-shot import replays it through the receiver's OWN entry points - the
/ same admission, journal and manager (.qetl.io.hdb_scoped) a connection reaches - so a spooled batch is
/ admitted exactly as a streamed one, and a resent one is a journal duplicate, not a second append.
/ .
/ THE SPOOL holds each message exactly as the manager would send it - the request_keys shape, a batch
/ larger than chunk_rows already cut by send_chunks - one file each, written atomically
/ (durable_set: a temp file, then a rename), named by its order so a replay keeps it. Nothing here
/ writes an HDB, and nothing here moves coverage: the answers the extractor is given are the spool's
/ own, `committed for a message kept, and the extractor's coverage lives in a throwaway state
/ directory. What the import reports committed is what moves the real one (attached_ship_cover.q).
/ .
/ THE IMPORT reports three disjoint things for every batch the spool holds: committed (written now or
/ held already - a duplicate says so in `duplicate`), refused with the reason, or incomplete (a chunked
/ batch whose chunks are not all in the spool, refused as such). A refusal is reported, never dropped.

\d .

/ The files a spool holds, in the order their messages were written.
.qetl.io.remote.spool.suffix:".msg"

/ The messages that carry rows; the others a manager sends (finish, flush, recover) are answered, not kept.
.qetl.io.remote.spool.carrying:`.qetl.io.remote.submit`.qetl.io.remote.submit_chunk

/ Private: the spool's message files, oldest first.
/ @private
.qetl.io.remote.spool.files:{[dir]
    f:key hsym `$dir;
    $[(11h=type f); asc f where string[f] like "*",.qetl.io.remote.spool.suffix; `symbol$()]}

/ The `call` of a manager that spools: keep a message that carries rows, answer the rest as a receiver
/ with nothing to do would, so the extractor's lifecycle runs to its end.
/ @param dir the spool directory, as a string
/ @param m the message the manager would send
/ @return the answer the manager expects
/ @eg .qetl.io.remote.spool.call["/tmp/spool_eg";(`.qetl.io.remote.finish;`uat;`deals)]`reload  ->  `reloaded
.qetl.io.remote.spool.call:{[dir;m]
    f:first m;
    if[f in .qetl.io.remote.spool.carrying;
        r:m 1;
        n:1+count .qetl.io.remote.spool.files dir;
        name:dir,"/",string[10000000+n],.qetl.io.remote.spool.suffix;
        .qetl.job.bounded.state.durable_set[name;-8!m];
        :`status`batch_id`rows!(`committed;r`batch_id;count $[f~`.qetl.io.remote.submit;r`batch;r`rows])];
    if[f~`.qetl.io.remote.finish; :`finished`reload`error!(0;`reloaded;"")];
    if[f~`.qetl.io.remote.flush; :`finished`pending`reload`error!(0;0;`reloaded;"")];
    0}

/ The batch ids a spool holds, each once, in the order they were spooled.
/ @param dir the spool directory, as a string
/ @return a symbol list
.qetl.io.remote.spool.batches:{[dir]
    distinct {((-9!get hsym `$x,"/",string y) 1)`batch_id}[dir] each .qetl.io.remote.spool.files dir}

/ The file that asks a replay to stop, a path as a string; "" for none. Looked for between two messages, never
/ inside one, so a batch is committed or untouched (bounded_stop.q gives the reason a signal cannot do this).
.qetl.io.remote.spool.stop_file:""

/ Private: take one spooled message as `user`, noting what became of its batch in `acc`. A replay asked to stop
/ throws "stop", as an interrupt (SIGINT) does; neither is a refusal of the batch in hand.
/ @private
.qetl.io.remote.spool.step:{[dir;user;acc;f]
    if[count s:.qetl.io.remote.spool.stop_file; if[not ()~key hsym `$s; '"stop"]];
    m:-9!get hsym `$dir,"/",string f;
    id:(m 1)`batch_id;
    / a refused batch's later chunks are not staged
    if[id in key acc; if[`refused~first acc id; :acc]];
    take:{[m;user] $[(first m)~`.qetl.io.remote.submit; .qetl.io.remote.accept[m 1;user]; .qetl.io.remote.accept_chunk[m 1;user]]};
    a:@[take[m];user;{[e] if[e~"stop"; 'e]; `status`rows`error!(`refused;0;e)}];
    acc,enlist[id]!enlist (a`status;$[`rows in key a; a`rows; 0];$[`error in key a; a`error; ""])}

/ Private: queue for the next finish the partitions these batches wrote and nobody finished: an import killed
/ after it committed them left its to-do list behind, and a duplicate writes nothing that would queue them.
/ @param ids batch ids the journal holds
/ @return how many partitions were queued
/ @private
.qetl.io.remote.spool.requeue:{[ids]
    j:select attachment, dataset, range_from, range_to from .qetl.io.remote.journal where batch_id in ids;
    0+/{[j;k]
        w:.qetl.coverage.compose select range_from, range_to from j where attachment=k`attachment, dataset=k`dataset;
        0+/.qetl.io.remote.recover[k`attachment;k`dataset]'[w`range_from;w`range_to]}[j] each distinct select attachment, dataset from j}

/ Replay a spool through the receiver's entry points as `user`, and say what became of each batch.
/ .
/ A message is taken by .qetl.io.remote.accept or accept_chunk - the calls .z.pg admits - so a grant, user,
/ contract, window and journal govern it as they would on the wire. One that is not admitted is recorded
/ against its batch and does not stop the others.
/ @param dir the spool directory, as a string
/ @param user the writer the batches are admitted as
/ @throws "stop" when it was asked to stop (stop_file) or interrupted, with the batches before that committed
/ @return a table batch_id, status (`committed, `duplicate or `refused), rows and error
.qetl.io.remote.spool.replay:{[dir;user]
    if[0=count fs:.qetl.io.remote.spool.files dir; :([] batch_id:`symbol$(); status:`symbol$(); rows:`long$(); error:())];
    acc:.qetl.io.remote.spool.step[dir;user]/[(`symbol$())!(); fs];
    v:value acc;
    .qetl.io.remote.spool.requeue key[acc] where `duplicate=v[;0];
    / a chunked batch still `staged when the spool ends is missing chunks
    short:{[s] s=`staged} each v[;0];
    ([] batch_id:key acc;
        status:`symbol$?[short;`refused;v[;0]];
        rows:`long$v[;1];
        error:?[short;count[v]#enlist "the spool holds only some of this batch's chunks";v[;2]])}

/ What an import reports: the batch ids by outcome, as one dictionary for .j.j.
/ @param t the table replay returned
/ @param reload what finishing the receiver's grant said of the readers: `reloaded, `failed or `none
/ @return dict committed (every batch the destination now holds), duplicate (those it held already),
/   unreloaded (committed ones its readers do not show), refused (each batch_id and error), reload (as given)
/ @eg count .qetl.io.remote.spool.report[([] batch_id:enlist `a; status:enlist `duplicate; rows:enlist 1; error:enlist "");`reloaded]`duplicate  ->  1
.qetl.io.remote.spool.report:{[t;reload]
    ok:exec string batch_id from t where status in `committed`duplicate;
    r:select batch_id:string batch_id, error from t where status=`refused;
    `committed`duplicate`unreloaded`refused`reload!(
        ok;
        exec string batch_id from t where status=`duplicate;
        $[reload=`reloaded; (); ok];
        flip `batch_id`error!(r`batch_id;r`error);
        reload)}

/ The partitions a shipped batch's rows were filed under, as its coverage claim names them: the destination's roll
/ calendar's days (#2549), which a UTC date is not for a stack that rolls off midnight.
/ @param t the batch's rows
/ @param tc the time column, or null for none
/ @return the sorted distinct plant days, empty for no time column
/ @eg .qetl.io.remote.spool.touched[([] time:enlist 2026.10.01D10:00:00);`time]  ->  enlist 2026.10.01
.qetl.io.remote.spool.touched:{[t;tc] $[null tc; `date$(); asc distinct .qetl.io.scoped_day_of t tc]}

\d .
