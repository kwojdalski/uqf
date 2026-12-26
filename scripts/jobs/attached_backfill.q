// attached_backfill.q - run one bounded worker into an ATTACHED native stack's HDB (#1454).
//
//   q scripts/jobs/attached_backfill.q -worker W -version V -from F -to T \
//       -hdb /path/to/native/hdb -destid <identity> -attachment <name> \
//       -max_date 2026.10.15 -deadline 2026.10.16D23:00 [-mode dry_run] [-on_conflict replace]
//
// Started by `uqs job backfill --attach NAME --mode run|dry-run` (uqs.attach.backfill_run), which has
// already resolved the destination from the saved attachment, admitted it against the live stack
// (uqs.attach.backfill_admission) and worked out the two bounds below. Everything it needs about the
// destination arrives here as a flag. NOTHING is read from $KDBHDB or defaulted: a flag that is missing
// is a refusal, because a backfill that guessed its destination would write uqf's own HDB or none.
//
//   -hdb         the destination HDB root; it must exist, and is never created
//   -destid      the destination's identity (host, stack id, canonical HDB). $UQF_STATUS_DIR must be the
//                directory made for it, so one destination's coverage, checkpoint and lock can never be
//                read as another's
//   -attachment  the attachment's name, for the log and the owner record
//   -max_date    the last date this run may write (the native writers' active date, less one)
//   -deadline    no write after this instant: where the end-of-day fence begins; 0Wp when the fence
//                was waived (--skip-eod-fence), so no write is refused for the time
//   -owner       the run owner record to write while running and remove on the way out
//   -readers     name@host:port,... - the HDB readers that serve the destination (verified by the
//                launcher), the only processes told to reload; _none_ when there are none
//   -gateways    name@host:port,... - the stack's gateways, told reloadend after each reload so they
//                route the new dates (#3315), never reloadstart (#3383); _none_ for none
//   -user        the user the readers are reached as; its password is $UQF_ATTACH_REACH_PASSWORD
//
// Or, when the HDB is on another machine (#1650), in place of -hdb, -max_date, -deadline, -readers
// and -user:
//
//   -writer      host:port of the destination's receiver (scripts/jobs/attached_receiver.q), which
//                admits each batch, commits it through its own fenced HDB writer and reloads the
//                readers; this process extracts, files coverage here and writes no HDB
//   -writer_user the user the receiver is reached as; its password is $UQF_ATTACH_WRITER_PASSWORD
//
// With -spool DIR as well (#3548), -writer only names the destination (`[USER@]HOST:/PATH`): no receiver is
// dialed, each message goes to a file of DIR (src/etl/core/io_remote_spool.q), and `uqs job backfill` ships
// DIR to the stack's machine for `uqs job receiver import`. $UQF_STATUS_DIR is then a throwaway copy, so no
// coverage moves here until the import says which batches it committed (scripts/jobs/attached_ship_cover.q).
//
// With -force as well (`uqs job backfill --writer HOST:PORT --any-writer`), -writer is ANY q process of the
// stack - its wdb - running none of uqf's code: each date's rows are sent as a lambda that process
// evaluates, appending them into its own HDB (`.wdb.hdbdir`, or -force_hdb when it is not _own_).
// NOTHING is checked there: no receiver, contract, schema or batch journal, so a retry or a re-run
// appends twice, and no reader is told to reload. Append only. Coverage is recorded here as each
// window is acknowledged. ONE check stays, because no waiver lifts it (#1828, #1866): completed
// history only. -max_date is required with -force (the launcher asks the writer which date it is
// filling), and a batch with a row dated after it is refused BEFORE anything is sent, by the same
// check and with the same message as the scoped writer (.qetl.io.scoped_check_date).
//
// The rest are torq_backfill.q's flags, parsed by the same functions (.qetl.job.bounded.spec_from_flags,
// .qetl.job.bounded.runtime.use_on_conflict, use_mode). -mode is dry_run or run; validate and plan are
// the launcher's. There is no -fixture: a fixture in a native HDB is indistinguishable from data.
//
// It is the bounded-worker lifecycle and the HDB writer, unchanged - init, run, finish_window's
// publish-then-coverage-then-checkpoint order, the staged swap and recovery - with the destination
// handed to the writer explicitly (.qetl.io.hdb_scoped) and coverage deferred until every verified
// reader has acknowledged a reload (the writer's on_ready defers it, then release_ready). It does not register
// with discovery: the launcher names the readers, and ONLY those are asked to reload.
//
// WRITTEN IS NOT QUERYABLE, and the outcome says which it is. A window's rows are on disk and covered
// when the write commits; a reader serves them once it reloads. If a reader does not (down, refused,
// slow), the rows stay written and covered, the readiness watermark is not advanced, the run exits 3
// and its RESULT line says outcome=written_not_queryable with the readers that failed. Running the
// same command again rewrites nothing - every window is covered - and asks the readers again.
//
//   outcome   exit  meaning
//   queryable    0  written, covered, and every reader reloaded (or there is none to ask)
//   dry_run      0  nothing written
//   written_not_queryable  3  written and covered; some reader has not reloaded: re-run to retry
//   written_forced  0  -force: appended into the writer's HDB unchecked; no reader was told to reload
//   not_in_hdb   1  the range is covered, but a date of it holds no row on disk: it was removed under its
//                   coverage. Nothing was planned for it, and no reload brings it back
//   incomplete   1  the plan stopped short of -to (the source is not complete after it, or the run
//                   reached its max_duration): what it did is written, the rest is not covered (#3317)
//   partial      1  some windows failed; those are neither written nor covered
//   stopped      4  an operator asked for a stop (<state>/<worker>.<pid>.stop, bounded_stop.q): the run
//                   stopped between two windows, what it finished is written and covered, the rest
//                   is for a re-run
//   failed       1  the run did not do its job
//
// While it runs it holds the run owner record named by -owner, which `uqs job attachment remove` reads: an
// attachment with a live owner cannot be detached. It removes it on the way out; a run that dies leaves
// a record whose pid is gone, which reads as no owner.

if[not `worker in key opts:.Q.opt .z.x;
    -1 "attached_backfill: -worker is required";
    exit 2];

\l src/init.q
.qetl.load.only:`$first opts`worker
\l src/etl/init.q

\d .

/ The flags every run takes; then the ones that name a destination this process writes itself,
/ or, with -writer, the receiver on the destination's machine that writes it (#1650).
.qdev.attached.local_flags:`hdb`destid`attachment`max_date`deadline`owner`readers`gateways`user
.qdev.attached.remote_flags:`destid`attachment`owner`writer`writer_user
/ -force adds the one bound it never waives
.qdev.attached.forced_flags:`max_date

/ Refuse a missing destination flag, and the flags this launcher does not take.
/ @param opts the parsed command line
/ @throws error naming every missing flag, or the forbidden ones
.qdev.attached.require_flags:{[opts]
    needed:$[`writer in key opts;
        .qdev.attached.remote_flags,$[`force in key opts; .qdev.attached.forced_flags; `$()];
        .qdev.attached.local_flags];
    missing:needed except key opts;
    if[count missing; '"attached_backfill: missing ",", " sv "-",/:string missing];
    if[`fixture in key opts; '"attached_backfill: -fixture is refused: a fixture in a native HDB is indistinguishable from data"];
    if[count bad:(.qetl.job.bounded.runtime.read_only_modes) inter `$first opts`mode;
        '"attached_backfill: -mode ",string[first bad]," is the launcher's; this runs ",(" or " sv string .qetl.job.bounded.runtime.modes except .qetl.job.bounded.runtime.read_only_modes)];
    if[.qetl.source.fixture_writes_allowed[];
        '"attached_backfill: fixture writes are enabled (UQF_FIXTURE_WRITES): unset it - nothing here writes a fixture"]}

/ The state directory must be the one made for this destination.
/ @param destid the destination identity
/ @return the directory
/ @throws error when UQF_STATUS_DIR is unset or not this destination's
.qdev.attached.state_dir:{[destid]
    d:getenv `UQF_STATUS_DIR;
    if[0=count d; '"attached_backfill: UQF_STATUS_DIR is unset - coverage and checkpoints are filed per destination"];
    if[not (last "/" vs d) like "*",destid; '"attached_backfill: UQF_STATUS_DIR ",d," is not the directory for destination ",destid];
    d}

/ The fence handed to the writer. -deadline 0Wp is a waived end-of-day fence (`--skip-eod-fence`,
/ #1828): no instant passes it, so no write is refused for the time; -max_date is never waived.
/ @param opts the parsed command line
/ @return dict of max_date, deadline and destination
/ @throws error when -deadline is not a timestamp: a null one would refuse every write, unexplained
.qdev.attached.bounds:{[opts]
    text:first opts`deadline;
    / read by coercion.q, not "P"$: PeachQ's "P"$ reads "2099.01.01D00:00" as null (#3262)
    deadline:$["0Wp"~text; 0Wp; .qetl.coerce.is_date_only text; .qetl.coerce.to_date_as_midnight text; .qetl.coerce.to_timestamp text];
    if[null deadline; '"-deadline ",text," is not a timestamp (0Wp for none)"];
    base:`max_date`deadline`destination!("D"$first opts`max_date;deadline;`$first opts`destid);
    base,.qetl.io.calendar_bound opts}

/ The owner record - .qdev.attached.claim and .qdev.attached.release - is attached_lib.q's.

/ ------------------------------------------------------------ READERS
/ .
/ Naming the readers, asking each to reload, the reload state, and TorQ's calendar:
/ scripts/jobs/attached_lib.q, which the destination's receiver (scripts/jobs/attached_receiver.q,
/ #1650) loads too.
system"l scripts/jobs/attached_lib.q";

/ The writer's on_ready: reload the named readers when .qetl.io.due says so, and release coverage to the
/ readers only when every one acknowledged with nothing open. A reader that failed is asked again at the
/ next on_ready; the run's final call that still falls short says so - the rows are written and covered.
/ @param status `finished`pending`final from .qetl.io.flush or finish
/ @return 1b when it asked
.qdev.attached.on_ready:{[status]
    d:.qetl.io.due[.qdev.attached.reload_state;status;.z.p;.qdev.attached.reload_interval[]];
    s:d`state;
    if[d`act;
        / taken BEFORE the reload is asked: what it maps is what was on disk then
        asked:.z.p;
        / every claim this release will let through, an earlier run's included (#1773): the readers
        / must serve the dates of all of them, or the watermark does not move
        rel:.qetl.coverage.release_dates[.qetl.coverage.unready;asked];
        r:.qdev.attached.reload_all[exec date from rel where dataset=.qdev.attached.dataset];
        s:.qetl.io.acknowledged[s;r];
        `.qdev.attached.last_failed set r`failed;
        if[not s`dirty; .qetl.coverage.release_ready asked];
        if[s[`dirty] and status`final;
            .qetl.log.ch.err[`storage;"rows are written and covered but NOT queryable: a reader has not reloaded - re-run the same command to ask again, nothing will be rewritten";
                `readers`failed!(`$", " sv string .qdev.attached.readers_named`name;", " sv r`failed)]]];
    `.qdev.attached.reload_state set s;
    d`act}

/ A run on a key whose coverage its readers may not show yet - an earlier run ended before they
/ reloaded - owes them a reload even if it writes nothing, or an idle re-run would leave those windows
/ unqueryable for good (#1094).
/ @param worker the worker being run
/ @return 1b when this run took the debt on
.qdev.attached.catch_up:{[worker]
    if[not .qetl.job.bounded.runtime.allows`finish_store; :0b];
    cfg:.qetl.job.bounded.def worker;
    v:(.qetl.job.bounded.spec worker)`source_version;
    if[not .qetl.coverage.outstanding[cfg`dataset;cfg`partition;v]; :0b];
    `.qetl.coverage.unready set distinct .qetl.coverage.unready,([] dataset:enlist cfg`dataset; partition:enlist cfg`partition; source_version:enlist v);
    @[`.qdev.attached.reload_state;`dirty;:;1b];
    .qetl.log.ch.info[`coverage;"coverage the readers have not loaded yet - this run asks them to reload";(enlist[`worker]!enlist worker),`dataset`source_version!(cfg`dataset;v)];
    1b}

/ ------------------------------------------------------------ REMOTE WRITER (#1650)
/ .
/ With -writer host:port the run extracts here and the destination's receiver
/ (scripts/jobs/attached_receiver.q) commits every batch through its own HDB writer and tells
/ the readers, so this machine needs neither the HDB nor the readers. Coverage is filed
/ here, deferred as above, and released only when the receiver says its readers reloaded.

/ The receiver, as one synchronous call per message; refused when it cannot be reached.
/ @param opts the parsed command line
/ @return a function of one message
.qdev.attached.writer_call:{[opts]
    / -writer_connect: where to dial when that is not -writer (an ssh forward's local end, #3544)
    via:first $[`writer_connect in key opts; opts`writer_connect; opts`writer];
    addr:`$":",via,":",(first opts`writer_user),":",getenv `UQF_ATTACH_WRITER_PASSWORD;
    h:@[hopen;(addr;10000);{[e] e}];
    if[10h=type h; '"attached_backfill: cannot reach the receiver at ",(first opts`writer),": ",h];
    {[h;m] h m}[h]}

/ ------------------------------------------------------------ FORCED WRITER
/ .
/ -force: the lambdas the writer evaluates, the manager that sends them, and the one check it keeps
/ (completed history): scripts/jobs/attached_forced.q.
system"l scripts/jobs/attached_forced.q";

/ The remote manager's on_ready: the receiver has told its readers already; release coverage
/ when it reports they reloaded, and keep it owed when they did not.
/ @param status `finished`pending`final, as .qetl.io.flush and finish pass it
/ @return 1b when coverage was released
.qdev.attached.remote_ready:{[status]
    r:.qetl.io.remote.last_reload;
    s:.qdev.attached.reload_state;
    s[`dirty]:s[`dirty] or 0<status`finished;
    done:(`reloaded=r`outcome) and 0=status`pending;
    if[done; s[`dirty]:0b; .qetl.coverage.release_ready r`asked];
    if[`failed=r`outcome; `.qdev.attached.last_failed set enlist r`error];
    `.qdev.attached.reload_state set s;
    done}

\d .

o:.Q.opt .z.x;
/ A refusal is one line and exit 2 (the launchers' convention), not a q trace.
@[.qdev.attached.require_flags;o;{[e] -1 e; exit 2}];
state:@[.qdev.attached.state_dir;first o`destid;{[e] -1 e; exit 2}];
/ as one shell word, as the claim's directory above: a path with a space made two directories (GH2-16)
.qetl.job.bounded.state.ensure_dir state;
worker:`$first o`worker;
s:@[.qetl.job.bounded.spec_from_flags;o;{[e] -1 "attached_backfill: ",e; exit 2}];
decl:.qetl.job.bounded.def worker;
@[{[o] if[.qetl.window_order.is_newest_first[]; '"an attached backfill runs oldest first - unset UQF_WINDOW_ORDER"]; .qetl.job.bounded.runtime.use_on_conflict["attached_backfill";o]; .qetl.job.bounded.runtime.use_mode["attached_backfill";o]; .qetl.io.use_no_lock o};
    o;{[e] -1 e; exit 2}];
if[`verbose in key o; .qetl.log.debug 1b];
if[`trace in key o; .qetl.log.debug 1b; .qetl.log.trace 1b];

if[not .qetl.source.has_credentials decl`source;
    -1 "attached_backfill: ",string[decl`source]," has no credential configured: without one this would write its fixture into a native HDB";
    exit 2];
if[not (::)~decl`io;
    -1 "attached_backfill: ",string[worker]," declares its own IO manager, which would write where it likes";
    exit 2];

remote:`writer in key o;
forced:remote and `force in key o;
.qdev.attached.dataset:decl`dataset;
.qdev.attached.shape:.qdev.attached.shape_of (.qetl.transform.def[decl`transform])`output;
$[remote;
    [bounds:enlist[`destination]!enlist `$first o`destid;
     / the sources are read here, so their window is mapped by the stack's calendar here too (.qetl.io.partition_span); the receiver files the rows
     if[`calendar in key o; .qetl.io.use_calendar first o`calendar];
     / -spool DIR (#3548): ship - each message is kept in DIR, none is sent, and this run's coverage is a throwaway's
     call:$[`spool in key o; .qetl.io.remote.spool.call first o`spool; @[.qdev.attached.writer_call;o;{[e] -1 e; exit 2}]];
     / the receiver tells the readers: none are asked from here
     .qdev.attached.readers_named:.qdev.attached.readers enlist[`readers]!enlist enlist "_none_";
     $[forced;
        [froot:$["_own_"~first o`force_hdb; `; hsym `$first o`force_hdb];
         fbounds:(`max_date`destination!(@[.qdev.attached.forced_max_date;o;{[e] -1 e; exit 2}];bounds`destination)),.qetl.io.calendar_bound o;
         .qetl.io.default:.qdev.attached.forced_manager[call;froot;(.qetl.source.def decl`source)`time_column;fbounds];
         .qetl.log.ch.warn[`storage;"FORCED: appending straight into the writer's HDB - nothing is checked there, a re-run duplicates rows, and no reader is told to reload";
            (enlist[`worker]!enlist worker),`attachment`destination`writer`root`state`max_date!(`$first o`attachment;bounds`destination;`$first o`writer;$[null froot;`$".wdb.hdbdir";froot];state;fbounds`max_date)]];
        / partition_column: a batch with a `time` is filed by it, as the receiver files it (the contract's time_column is the output's own `time`); one without folds a key once per date of the source's time column (fold_key), which the contract then names
        [.qetl.io.default:.qetl.io.remote.manager[call;`$first o`attachment;decl`dataset],`partition_column`on_ready!((.qetl.source.def decl`source)`time_column;.qdev.attached.remote_ready);
         .qetl.log.ch.info[`lifecycle;"extracting here; the receiver on the destination's machine writes the HDB";
            (enlist[`worker]!enlist worker),`attachment`destination`writer`state!(`$first o`attachment;bounds`destination;`$first o`writer;state)]]]];
    [root:hsym `$first o`hdb;
     col:(.qetl.source.def decl`source)`time_column;
     bounds:@[.qdev.attached.bounds;o;{[e] -1 "attached_backfill: bad bounds: ",e; exit 2}];
     / its volume not mounted: refused before anything is written into the mount point
     .[.qetl.job.bounded.require_mounted;(worker;s`spec;root);{[e] -1 "attached_backfill: ",e; exit 2}];
     mgr:.[.qetl.io.hdb_scoped;(root;col;bounds);{[e] -1 "attached_backfill: ",e; exit 2}];
     / written is not queryable: coverage is released to the readers only once each has reloaded (#1094)
     .qdev.attached.readers_named:.qdev.attached.readers o;
     .qdev.attached.gateways_named:.qdev.attached.gateways o;
     .qdev.attached.reach_user:first o`user;
     .qdev.attached.attachment:first o`attachment;
     .qetl.io.default:mgr,enlist[`on_ready]!enlist .qdev.attached.on_ready;
     .qetl.log.ch.info[`storage;"writing into an attached stack's HDB";
        (enlist[`worker]!enlist worker),`attachment`destination`root`partition_col`max_date`deadline`state`readers!(`$first o`attachment;bounds`destination;root;col;bounds`max_date;bounds`deadline;state;`$", " sv string .qdev.attached.readers_named`name)]]];
.qdev.attached.claim o;
if[.qetl.job.bounded.runtime.allows`record_run; .qetl.run.attach[]];
/ Three named parameters so {...}[ns;spec] is a PROJECTION .Q.trp can call with one argument. The
/ catch-up sits between init and run: it is what lets an idle re-run ask the readers again.
result:.Q.trp[{[ns;spec;w;ignored] (` sv ns,`init)[spec]; .qdev.attached.catch_up w; (` sv ns,`run)[]}[decl`ns;s`spec;worker];::;
    {[e;bt]
        .qetl.log.ch.err[`lifecycle;"run failed";enlist[`error]!enlist e];
        .qetl.log.ch.err[`lifecycle;"backtrace";enlist[`trace]!enlist .Q.sbt bt];
        `state`error!(`failed;e)}];
/ An idle run never finishes its store, so what catch_up took on is asked here; a run that wrote has
/ already asked and released, or failed to.
/ Remotely, the receiver's finish asks its readers whatever it finished (attached_receiver.q).
if[count .qetl.coverage.unready;
    $[remote; [.qetl.io.finish .qetl.io.default]; .qdev.attached.on_ready `finished`pending`final!(0;0;1b)]];
.qdev.attached.release o;
/ the destination on another machine is the receiver's to read, not this process's
if[(not remote) and .qetl.job.bounded.runtime.allows`finish_store; result:.qdev.attached.with_lost[result;root;worker]];
fin:.qdev.attached.outcome[result;not .qetl.job.bounded.runtime.allows`finish_store;forced];
.qetl.log.ch.info[`lifecycle;"attached backfill finished";(enlist[`worker]!enlist worker),result,fin,`destination`reload_owed!(bounds`destination;.qdev.attached.reload_state`dirty)];
/ the launcher reads this line: written and queryable are different things
-1 "RESULT ",.j.j `worker`state`outcome`queryable`error`destination`readers`failed_readers!(string worker;string result`state;string fin`outcome;fin`queryable;$[`lost in key result;result`lost;`uncovered in key result;result`uncovered;`error in key result;$[10h=type e:result`error;e;string e];""];string bounds`destination;string .qdev.attached.readers_named`name;.qdev.attached.last_failed);
exit fin`code;
