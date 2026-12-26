// attached_ship_cover.q - move coverage for the batches an import committed (#3548).
//
//   UQF_STATUS_DIR=<destination's state dir> q scripts/jobs/attached_ship_cover.q -spool DIR \
//       -committed FILE [-refused FILE] [-unreloaded] [-owed DATASET] [-asked TIME] [-calendar TEXT]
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
// The two files together must name the spool's batches. Those of the spool in neither are printed as `unnamed`: the
// import never said what became of them. One named that the spool does not hold is `foreign`: the report is another
// spool's, and nothing is filed.
//
// Coverage is released to the readers (the readiness watermark) only when the import's readers reloaded
// (no -unreloaded); otherwise it is filed and the next run on the key asks again (#1094): that run's import
// may commit nothing, and -owed names the dataset. A release covers the dataset's claims an earlier run filed too,
// the import having asked for every date its journal holds - but only those filed before -asked, when that import
// began: a report covered late says nothing of a claim filed since, whose own readers may have failed. A key (partition
// and source version) holding such a claim is not released at all, a watermark being one time per key: it is counted
// in `held`, and the next run asks again.
// -calendar is the destination stack's roll calendar (the import's report names it): a claim names the
// partitions the stack filed the rows under, which a UTC date is not for a stack that rolls off midnight.
// Prints COVERED {json}: the batch ids it filed and those already covered, `held`, and `unnamed` - or `foreign` alone.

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
named:ids,$[`refused in key o; `$read0 hsym `$first o`refused; `symbol$()];
if[count foreign:distinct named except key by_id;
    -1 "COVERED ",.j.j enlist[`foreign]!enlist string foreign; exit 0];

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

asked:$[`asked in key o; "P"$first o`asked; 0Np];
ds:distinct (`$$[`owed in key o; o`owed; ()]),(reqs first each by_id ids)@\:`dataset;
/ the claims the readers may not show yet, before this report's own are filed: `late when one was filed after the asking
owed:select last_filed:max recorded_at by dataset, partition, source_version from .qetl.coverage.read_disk[] where dataset in ds, superseded_at=.qetl.coverage.still_current;
owed:(0!owed) where {.qetl.coverage.outstanding . x`dataset`partition`source_version} each 0!owed;
late:select dataset, partition, source_version from owed where last_filed>asked;
early:(select dataset, partition, source_version from owed) except late;
how:cover[reqs;by_id] each ids;
if[not `unreloaded in key o;
    .qetl.coverage.mark_ready[early;asked];
    / this report's own claims were recorded just now, so their keys are released as of now
    `.qetl.coverage.unready set .qetl.coverage.unready except late;
    .qetl.coverage.release_ready .z.p];
-1 "COVERED ",.j.j `filed`already`held`unnamed!(string ids where how=`filed;string ids where how=`seen;count late;string (key by_id) except named);
exit 0;
