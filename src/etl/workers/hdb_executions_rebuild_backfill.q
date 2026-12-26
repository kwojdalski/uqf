/ hdb_executions_rebuild_backfill.q - rebuild a date of `executions` from trades, crypto_trades and orders (.qpipe.job.hdb_executions_rebuild_backfill, #3566).
/ .
/ The live normalizer (executions1) does not replay: what its sources sent while it was down is never normalized, and a change of mapping does not
/ reach what it published before. This worker re-derives a date from the HDB's source tables through the normalizer's OWN mappings
/ (src/etl/sources/hdb_executions_sources.q) and REPLACES the canonical date with the result. It runs per date range like any bounded backfill, and
/ nothing starts it.
/ .
/ HOW A DATE IS WRITTEN. The fetch streams the date a sym at a time into the HDB writer's staging area, holding the table's write claim (io_hdb_stream.q);
/ the publish phase commits it with the writer's atomic swap, inside the framework's coverage, version and run facts. At most one sym's rows are in
/ memory; a reader sees the old date or the new. The process's own HDB writer does it, so its reload hook (on_ready) is told through flush and finish as for any write.
/ .
/ WHAT IT SPARES. `executions` is also filled by other workers, each as a partition of its own on `venue` (eq_fills_backfill's XNAS): the declared
/ spare_by column names it, and the rows of every partition another worker declares for the dataset, or has a coverage for, are carried over
/ into the new date unchanged. So are the rows of a venue the date holds and the sources made none of, named in the log. Every other worker keeps the writer's refusal of a whole-date replace.
/ .
/ A rebuilt row keeps its source row's own `time`, the plant stamp. Rows equal in every column of the source's row_key collapse to one only in a
/ fixture run through the writer's replace.

\d .

/ The canonical rows as the source gave them: the mapping ran in the read.
/ @param x canonical rows
/ @return x
/ @eg count .qpipe.job.hdb_executions_rebuild_backfill.same .qpipe.source.hdb_executions_sources.fixture[]  ->  2
.qpipe.job.hdb_executions_rebuild_backfill.same:{[x] x}

\d .

.qetl.transform.define[`hdb_executions_rebuild;`inputs`output`fn`examples!(
    enlist[`executions]!enlist .qetl.plant.shape `executions;
    .qetl.plant.shape `executions;
    .qpipe.job.hdb_executions_rebuild_backfill.same;
    enlist `inputs`expected!(enlist[`executions]!enlist .qpipe.source.hdb_executions_sources.fixture[]; .qpipe.source.hdb_executions_sources.fixture[]))];

/ align 1D: the window is ONE date, [midnight; the next midnight), so init refuses any other range up front. A stack whose day rolls off
/ UTC midnight is refused by the plan (.qetl.job.stream.normalizer.plan): its plant day is not a UTC day.
.qetl.job.bounded.define[`hdb_executions_rebuild_backfill;
    `source`outputs`width`transform`procname`note`target_key`window_column`align`twin_of`on_conflict`spare_by!
    (`hdb_executions_sources;enlist `executions;1D;`hdb_executions_rebuild;`hdb_executions_rebuild_backfill1;
     "bounded: rebuilds a date of executions from trades, crypto_trades and orders through the executions normalizer's own mappings, a sym at a time, replacing the date and sparing other workers' venue partitions";
     .qpipe.source.hdb_executions_sources.row_key;`time;1D;`executions;`replace;`venue)];

/ The normalizer this worker rebuilds, held to what a rebuild can honour (no replay key). Naming it here, in the worker, is what makes the load plan load the
/ normalizer with the worker; the source reaches it by this worker's dataset.
/ @private
.qpipe.job.hdb_executions_rebuild_backfill.normalizer:{[] .qetl.job.stream.normalizer.require_rebuildable[`executions]}

/ The plan, refusing a stack whose day rolls off UTC midnight before any window runs.
.qpipe.job.hdb_executions_rebuild_backfill.plan:{[] .qetl.job.stream.normalizer.plan `hdb_executions_rebuild_backfill}
