// attached_ship_cover.q - move coverage for the batches an import committed (#3548).
//
//   UQF_STATUS_DIR=<destination's state dir> q scripts/jobs/attached_ship_cover.q -spool DIR \
//       -committed FILE [-unreloaded] [-owed DATASET] [-calendar TEXT]
//
// Run by `uqs job backfill --writer [USER@]HOST:/PATH` on the EXTRACTING machine, after the spool it
// wrote (src/etl/core/io_remote_spool.q) was shipped and `uqs job receiver import` named what it committed.
// -committed names a file of batch ids, one a line: a long backfill's do not fit on a command line.
// Each committed batch's request, still in the spool, says its dataset, partition, source version and
// window; its coverage is filed as the bounded shell files a window it published (finish_window) - a
// window the batch overwrote withdraws the other versions' claims first - and nothing else is: a batch
// the import refused or never reported moves nothing. A window already covered is left alone, so a second
// run over the same spool files no second claim.
//
// Coverage is released to the readers (the readiness watermark) only when the import's readers reloaded
// (no -unreloaded); otherwise it is filed and the next run on the key asks again (#1094): that run's import
// may commit nothing, and -owed names the dataset. A release covers every claim on the dataset, an earlier run's
// included: the import asked the readers for every date its journal holds.
// -calendar is the destination stack's roll calendar (the import's report names it): a claim names the
// partitions the stack filed the rows under, which a UTC date is not for a stack that rolls off midnight.
// Prints COVERED {json}: the batch ids it filed and those already covered.

if[not all `spool`committed in key opts:.Q.opt .z.x;
    -1 "attached_ship_cover: -spool and -committed are required";
    exit 2];
/ -await_claim (uqs.attach.backfill_child): do nothing until the launcher says its owner record names this process;
/ a launcher that died before that closes stdin instead
if[`await_claim in key opts; if[not "go\n"~@[read0;0;""]; -1 "attached_ship_cover: the launcher ended before it recorded this run"; exit 2]];

\l src/init.q
.qetl.load.only:`symbol$()
\l src/etl/init.q
\l scripts/jobs/attached_lib.q

o:opts;
if[`calendar in key o; .qetl.io.use_calendar first o`calendar];
ids:`$read0 hsym `$first o`committed;
dir:first o`spool;
msgs:{[dir;f] -9!get hsym `$dir,"/",string f}[dir] each .qetl.io.remote.spool.files dir;
reqs:msgs[;1];
by_id:group `symbol$reqs[;`batch_id];
if[count missing:ids except key by_id;
    -1 "attached_ship_cover: the spool holds no batch ",", " sv string missing; exit 2];

/ the ledger as earlier runs left it: is_covered reads memory, which a new process starts without
.qetl.coverage.attach[];

/ File one committed batch's window; `filed or `seen when it was covered already.
cover:{[reqs;by_id;id]
    r:reqs by_id id;
    w:first r;
    o:w`opts;
    ds:w`dataset;
    part:.qetl.io.remote.opt[o;`partition];
    v:o`source_version;
    if[.qetl.coverage.is_covered[ds;part;v;.z.p;o`range_from;o`range_to]; :`seen];
    t:raze {$[`batch in key x; x`batch; x`rows]} each r;
    tc:.qetl.io.remote.opt[o;`time_column];
    touched:.qetl.io.remote.spool.touched[t;tc];
    stage:$[o[`on_conflict] in `upsert`replace; .qetl.coverage.stage_overwriting; .qetl.coverage.stage_written];
    stage[ds;part;v;o`range_from;o`range_to;count t;touched];
    .qetl.coverage.note_written[ds;part;v;1b];
    `filed}

how:cover[reqs;by_id] each ids;
if[not `unreloaded in key o;
    ds:distinct (`$$[`owed in key o; o`owed; ()]),(reqs first each by_id ids)@\:`dataset;
    owed:distinct select dataset, partition, source_version from .qetl.coverage.read_disk[] where dataset in ds;
    `.qetl.coverage.unready set owed where {.qetl.coverage.outstanding . x`dataset`partition`source_version} each owed;
    .qetl.coverage.release_ready .z.p];
-1 "COVERED ",.j.j `filed`already!(string ids where how=`filed;string ids where how=`seen);
exit 0;
