// attached_receiver.q - the destination side of a backfill extracted on another machine (#1650).
//
//   q scripts/jobs/attached_receiver.q -p PORT -contract RECORD -attachment NAME -destid ID \
//       -hdb /path/to/native/hdb -max_date 2026.10.15 -deadline 2026.10.16D23:00 \
//       -readers name@host:port,... -gateways name@host:port,... -user U -journal /path/to/journal -writers alice,bob [-max_rows N]
//
// Started on the stack's machine by `uqs job receive --contract ID --attach NAME`
// (uqs.attach.backfill_remote), which has resolved the destination from the saved attachment and admitted
// it against the live stack exactly as an attached backfill does (uqs.attach.backfill_admission) - so the
// bounds, the readers and the HDB are the verified ones, and nothing is read from $KDBHDB.
//
// IT LOADS NO JOB (#1717). What the batches look like comes from -contract, the receiver contract the
// stack's operator approved (`uqs job attachment contract approve`): the dataset, its columns and types, the
// timestamp column the HDB is partitioned by, the window column, row key, partition and the conflict
// policies the approval permits (.qetl.io.remote.contract.read). No source, transform or worker
// declaration is loaded - this machine need not have the job's code - and a contract that is malformed
// or of a version this receiver does not read stops it before a grant is made.
//
// It grants ONE (attachment; dataset) to remote writers (.qetl.io.remote.serve): an extractor running
// `uqs job backfill W --attach NAME --writer host:PORT` sends each window's batch here, and this
// process admits it (the grant, the user, the contract - schema, window column, row key, partition,
// conflict policy - a row limit, the window) and
// commits it through .qetl.io.hdb_scoped - the same lock, date bounds, end-of-day fence, staging and
// recovery as a backfill writing the HDB itself. The journal (.qetl.io.remote) makes a resent batch a
// duplicate rather than a second append, across a restart of this process too.
//
//   -writers     the users an extractor may connect as (.z.u); everyone else is refused per batch
//   -journal     where the batch journal persists - in the destination's state directory
//   -max_rows    the most rows one message may carry (default 100000), at least
//                .qetl.io.remote.chunk_rows; a larger window arrives in chunks of
//                chunk_rows, staged and committed whole (src/etl/core/io_remote_chunks.q)
//   -max_staged_rows  the most rows held staged across batches in flight (default 5000000)
//   the rest     as scripts/jobs/attached_backfill.q; the readers' password is $UQF_ATTACH_REACH_PASSWORD
//
// THE GATE. .z.pg admits the receiver's entry points with plain-data arguments and nothing else
// (.qetl.io.remote.permitted); .z.ps, HTTP and websockets are refused (.qdev.receiver.gate). Authentication is q's own: start it with
// -u or -U, as uqs does, so a connection carries a user to check.
//
// With -spool DIR (and no -p) it is the one-shot import of a shipped backfill instead - see IMPORT MODE below.
//
// It stops itself at the deadline: past the end-of-day fence the writer refuses every batch anyway.

if[not all `contract`attachment in key opts:.Q.opt .z.x;
    -1 "attached_receiver: -contract and -attachment are required";
    exit 2];
/ -await_claim (uqs.attach.backfill_child): do nothing until the launcher says its owner record names this process;
/ a launcher that died before that closes stdin instead
if[`await_claim in key opts; if[not "go\n"~@[read0;0;""]; -1 "attached_receiver: the launcher ended before it recorded this run"; exit 2]];

\l src/init.q
/ no declarations at all: the contract says what the batches are
.qetl.load.only:`symbol$()
\l src/etl/init.q
\l scripts/jobs/attached_lib.q
\l scripts/jobs/attached_unfinished.q

\d .

.qdev.receiver.required:`destid`hdb`max_date`deadline`readers`gateways`user`journal`writers

/ The receiver's on_ready: on a run's final call, ask every reader whatever is owed - an earlier
/ run's reload may have failed before this process restarted - and mid-run as .qetl.io.due says.
/ Throws on a final call that leaves a reader without the rows, so the extractor is told the rows
/ are written and NOT queryable (.qetl.io.remote.reload records it apart from the write).
/ @param status `finished`pending`final
/ @return 1b when it asked
.qdev.receiver.on_ready:{[status]
    s:.qdev.attached.reload_state;
    act:$[status`final; 1b; (.qetl.io.due[s;status;.z.p;.qdev.attached.reload_interval[]])`act];
    if[not act; `.qdev.attached.reload_state set @[s;`dirty;|;0<status`finished]; :0b];
    r:.qdev.receiver.reload_owed root;
    `.qdev.attached.reload_state set .qetl.io.acknowledged[`dirty`last!(0b;.z.p);r];
    `.qdev.attached.last_failed set r`failed;
    if[.qdev.attached.reload_state`dirty;
        '"readers did not reload: ",", " sv r`failed];
    1b}

\d .

o:opts;
if[count missing:.qdev.receiver.required except key o;
    -1 "attached_receiver: missing ",", " sv "-",/:string missing; exit 2];
contract:@[.qetl.io.remote.contract.read;hsym `$first o`contract;{[e] -1 "attached_receiver: ",e; exit 2}];
root:hsym `$first o`hdb;
col:contract`time_column;
bounds:(`max_date`deadline`destination!("D"$first o`max_date;"P"$first o`deadline;`$first o`destid)),.qetl.io.calendar_bound o;
if[any null bounds`max_date`deadline; -1 "attached_receiver: bad -max_date or -deadline"; exit 2];
mgr:.[.qetl.io.hdb_scoped;(root;col;bounds);{[e] -1 "attached_receiver: ",e; exit 2}];
.qdev.attached.readers_named:.qdev.attached.readers o;
.qdev.attached.gateways_named:.qdev.attached.gateways o;
.qdev.attached.dataset:contract`dataset;
.qdev.attached.reach_user:first o`user;
.qdev.attached.attachment:first o`attachment;
/ the batch a worker publishes, as the contract describes it
schema:.qetl.io.remote.contract.schema contract;
.qdev.attached.shape:.qdev.attached.shape_of schema;
max_rows:$[`max_rows in key o; "J"$first o`max_rows; 100000];
/ the extractor chunks at chunk_rows, not at this limit: under it, every window
/ larger than max_rows would be refused whole or chunk by chunk (#2610)
if[not max_rows>=.qetl.io.remote.chunk_rows;
    -1 "attached_receiver: -max_rows ",string[max_rows]," is under ",string[.qetl.io.remote.chunk_rows],
     ", the rows an extractor puts in one chunk - no window larger than it could be written"; exit 2];
/ a window larger than one message arrives in chunks (io_remote_chunks.q): how many rows may wait
if[`max_staged_rows in key o;
    .qetl.io.remote.max_staged_rows:@[.qdev.receiver.staged_limit;first o`max_staged_rows;{[e] -1 "attached_receiver: ",e; exit 2}]];
.qetl.io.remote.open hsym `$first o`journal;
.qetl.io.remote.serve[`$first o`attachment;contract`dataset;`mgr`target`schema`max_rows`users`contract!(
    mgr,enlist[`on_ready]!enlist .qdev.receiver.on_ready;contract`dataset;schema;max_rows;`$"," vs first o`writers;contract)];

/ IMPORT MODE (#3548): with -spool DIR this is not served at all. The spool an extractor shipped here
/ (src/etl/core/io_remote_spool.q) is replayed through the grant just made - the same admission, journal and
/ writer a connection reaches - as the first of -writers; the grant is then finished, which asks the readers.
/ One line, IMPORT {json}, names the committed, duplicate, unreloaded and refused batch ids, and the partitions an
/ import that did not finish left unsorted, and that are not as it is known to have left them (left_unsorted); the exit is 1 when
/ any batch was refused, 3 when the readers did not reload, else 0. A spool of no batch only asks the readers: how
/ a shipped backfill asks again about rows an earlier import committed.
/ -stop_file PATH is looked for between two messages: found, or on an interrupt, the replay ends there, what it
/ committed is finished, no IMPORT line is printed and the exit is a stopped run's (.qetl.job.bounded.stop.code).
/ Another import of the spool does the rest.
if[`spool in key o;
    if[`dry_run in key o;
        ids:.qetl.io.remote.spool.batches first o`spool;
        held:ids inter exec batch_id from .qetl.io.remote.journal where state=`committed;
        -1 "IMPORT ",.j.j `dry_run`batches`held!(1b;string ids;string held);
        exit 0];
    if[`stop_file in key o; .qetl.io.remote.spool.stop_file:first o`stop_file];
    .qdev.receiver.begin_note[root;col];
    t:.[.qetl.io.remote.spool.replay;(first o`spool;first `$"," vs first o`writers);{[e] e}];
    .qdev.receiver.requeue[];
    f:.[.qetl.io.remote.finish;(`$first o`attachment;contract`dataset);{[e] `finished`reload`error!(0;`failed;e)}];
    / what it committed is finished whatever ended the replay
    if[(10h=type t) and not t~"stop"; -1 "attached_receiver: import ended before the spool's end: ",t; exit 1];
    left:.qdev.receiver.left_unsorted[];
    if[any "stop"~/:(t;f`error);
        if[`stop_file in key o; @[hdel;hsym `$first o`stop_file;{[e] (::)}]];
        -1 "attached_receiver: import stopped before the spool's end"; exit .qetl.job.bounded.stop.code];
    rep:.qetl.io.remote.spool.report[t;f`reload],enlist[`left_unsorted]!enlist left;
    -1 "IMPORT ",.j.j rep;
    exit $[count rep`refused; 1; (`failed=f`reload) or 0<count rep`unreloaded; 3; 0]];
if[not system"p"; -1 "attached_receiver: start it with -p PORT - the extractor connects to it"; exit 2];

.qdev.receiver.gate[]
/ past the end-of-day fence nothing is admitted: stop rather than refuse every batch
.z.ts:{[ignored] if[.z.p>bounds`deadline; -1 "attached_receiver: the end-of-day fence began - stopping"; exit 0]}
\t 60000

-1 "attached_receiver: serving ",string[contract`dataset]," of attachment ",(first o`attachment),
    " under contract ",string[contract`identity],
    " (",(", " sv string contract`conflict_policies),")",
    " into ",(1_string root)," on port ",string[system"p"],
    "; writers ",(first o`writers),"; until ",string bounds`deadline;
