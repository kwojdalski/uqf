/ hdb_market_data_rebuild_backfill.q - rebuild a date of `market_data` from quote, fx_orderbook and crypto_book (.qpipe.job.hdb_market_data_rebuild_backfill, #3566).
/ .
/ The live normalizer (marketdata1) does not replay: what their sources sent while they were down is never normalized, and a
/ change of mapping does not reach what they published before. This worker re-derives a date from the HDB's source tables through the
/ normalizer's OWN mappings (src/etl/sources/hdb_market_data_sources.q), and REPLACE the canonical date with the result - on_conflict `replace over
/ the window on `time`, so what a source no longer holds does not stay. A date is committed once, by the HDB writer, so a reader never sees half
/ a date. They run per date range like any bounded backfill, and nothing starts them.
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

.qetl.job.bounded.define[`hdb_market_data_rebuild_backfill;
    `source`outputs`width`transform`procname`note`target_key`window_column`align`twin_of`on_conflict!
    (`hdb_market_data_sources;enlist `market_data;1D;`hdb_market_data_rebuild;`hdb_market_data_rebuild_backfill1;
     "bounded: rebuilds a date of market_data from quote, fx_orderbook and crypto_book through the market_data normalizer's own mappings, replacing the date";
     .qpipe.source.hdb_market_data_sources.row_key;`time;1D;`market_data;`replace)];

/ There is no executions twin yet: `executions` is also filled, as a venue's partition, by eq_fills_backfill, so a whole-date replace of it would delete
/ those fills and the writer refuses it (on_conflict replace needs a partition_column that tells the worker's rows from theirs). The generic
/ rebuild (.qetl.job.stream.normalizer.rebuild_date) already serves executions; what is missing is that scoping rule.
