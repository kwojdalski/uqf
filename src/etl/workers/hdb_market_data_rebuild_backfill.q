/ hdb_market_data_rebuild_backfill.q - rebuild a date of `market_data` from quote, fx_orderbook and crypto_book (.qpipe.job.hdb_market_data_rebuild_backfill, #3566).
/ .
/ The live normalizer (marketdata1) does not replay: what their sources sent while they were down is never normalized, and a
/ change of mapping does not reach what they published before. This worker re-derives a date from the HDB's source tables through the
/ normalizer's OWN mappings (src/etl/sources/hdb_market_data_sources.q), and REPLACE the canonical date with the result - on_conflict `replace over
/ the window on `time`, so what a source no longer holds does not stay. A date is committed once, by the HDB writer, so a reader never sees half
/ a date. They run per date range like any bounded backfill, and nothing starts them.
/ .
/ HOW A DATE IS WRITTEN. The fetch streams the date a sym at a time into the HDB writer's staging area, holding the table's write claim
/ (io_hdb_stream.q); the publish phase commits it with the writer's atomic swap, inside the framework's coverage, version and run facts. At most
/ one sym's rows are in memory; a reader sees the old date or the new. The process's own HDB writer does it, so its reload hook (on_ready) is told through flush and finish as for any write.
/ .
/ WHAT IT LEAVES. market_data has other producers (the databento bundle's eq_orderbook, venue XNAS), whose books no source here holds. Only the
/ venues the sources make for the date are replaced (spare_by `venue`, normalizer_rebuild.q); any other venue's rows are carried over, and named
/ in the log. A date holding book_levels books of a feed with no declared ladder kind is refused by name (hdb_market_data_sources.q).
/ .
/ A rebuilt row keeps its source row's own `time`, the plant stamp, as the live row has it. A row the live normalizer published twice
/ for one source row is one row here; rows equal in every column of the source's row_key collapse to one, as an upsert's would.

\d .

/ @param x canonical rows
/ @return x
/ @eg count .qpipe.job.hdb_market_data_rebuild_backfill.same .qpipe.source.hdb_market_data_sources.fixture[]  ->  2
.qpipe.job.hdb_market_data_rebuild_backfill.same:{[x] x}

\d .

.qetl.transform.define[`hdb_market_data_rebuild;`inputs`output`fn`examples!(
    enlist[`market_data]!enlist .qetl.plant.shape `market_data;
    .qetl.plant.shape `market_data;
    .qpipe.job.hdb_market_data_rebuild_backfill.same;
    enlist `inputs`expected!(enlist[`market_data]!enlist .qpipe.source.hdb_market_data_sources.fixture[]; .qpipe.source.hdb_market_data_sources.fixture[]))];

/ align 1D: the window is ONE date, [midnight; the next midnight), so init refuses any other range up front. A stack whose day rolls off
/ UTC midnight is refused by the plan (.qetl.job.stream.normalizer.plan): its plant day is not a UTC day.
.qetl.job.bounded.define[`hdb_market_data_rebuild_backfill;
    `source`outputs`width`transform`procname`note`target_key`window_column`align`twin_of`on_conflict`spare_by!
    (`hdb_market_data_sources;enlist `market_data;1D;`hdb_market_data_rebuild;`hdb_market_data_rebuild_backfill1;
     "bounded: rebuilds a date of market_data from quote, fx_orderbook and crypto_book through the market_data normalizer's own mappings, replacing the date's rows of the venues they make";
     .qpipe.source.hdb_market_data_sources.row_key;`time;1D;`market_data;`replace;`venue)];

/ The normalizer this worker rebuilds, held to what a rebuild can honour (no replay key). Naming it here, in the worker, is what makes the load plan load the
/ normalizer with the worker; the source reaches it by this worker's dataset.
/ @private
.qpipe.job.hdb_market_data_rebuild_backfill.normalizer:{[] .qetl.job.stream.normalizer.require_rebuildable[`market_data]}

/ The plan, refusing a stack whose day rolls off UTC midnight before any window runs.
.qpipe.job.hdb_market_data_rebuild_backfill.plan:{[] .qetl.job.stream.normalizer.plan `hdb_market_data_rebuild_backfill}
