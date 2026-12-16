/ hdb_market_data_sources.q - `market_data` re-derived from their normalizers' source tables (.qpipe.source.hdb_executions_sources,
/ .qpipe.source.hdb_market_data_sources, #3566).
/ .
/ A normalizer publishes what its sources send while it is running; what they sent while it was down is never normalized. These two
/ sources are what the rebuild workers read instead: a date of `executions` or `market_data`, mapped from the normalizer's declared
/ source tables in the HDB by the normalizer's own mappings (.qetl.job.stream.normalizer.rebuild_date), each source read for the date
/ one sym at a time and its rows given back the plant's `time` the mapping dropped. The rows a window returns are the canonical
/ table's own: the worker replaces the date with them.
/ .
/ The window is ONE DATE on the plant's `time`, [midnight; the next midnight): the partition column, so the read touches that date and no other.
/ .
/ Live: export UQF_SOURCE_CRED_HDB=localhost:<hdb1's port> (over IPC) or UQF_SOURCE_CRED_HDB=/path/to/hdb (from the files).
/ Without it, the fixture below is used.

\d .

.qpipe.source.hdb_market_data_sources.source_name:`hdb_market_data_sources
.qpipe.source.hdb_market_data_sources.columns:cols .qetl.plant.shape `market_data
.qpipe.source.hdb_market_data_sources.types:"psssp    sffjj"
.qpipe.source.hdb_market_data_sources.time_column:`time

/ As for executions: every flat column; the ladders are nested and not part of it.
.qpipe.source.hdb_market_data_sources.row_key:`time`sym`source`market`source_time`clock`bid`ask
.qpipe.source.hdb_market_data_sources.tz:`UTC

/ A date of market_data, rebuilt from quote, fx_orderbook and crypto_book a sym at a time into a stream of the process's HDB writer, which the
/ worker's publish phase commits (.qetl.job.stream.normalizer.rebuild_io). What it returns is the date's marker row, not the date.
/ @param h the HDB: a handle, or its root
/ @param range_from the date's midnight
/ @param range_to the next midnight
/ @return a one-row marker for the date
/ @throws error when the window is not one date, or a source table has no partition for it
.qpipe.source.hdb_market_data_sources.query:{[h;range_from;range_to] .qetl.job.stream.normalizer.rebuild_stream[`market_data;`hdb_market_data_rebuild_backfill;h;range_from;range_to]}

/ Two books on 2026.10.09: an FX book and a crypto one.
/ @return market_data
/ @eg count .qpipe.source.hdb_market_data_sources.fixture[]  ->  2
.qpipe.source.hdb_market_data_sources.fixture:{[]
    ([] time:2026.10.09D10:00:10.100000000 2026.10.09D10:00:20.100000000; sym:`EURUSD`BTCUSD; source:`UQFDEPTH`binance; market:`fx`crypto;
        source_time:2026.10.09D10:00:10 2026.10.09D10:00:20; bid_prices:(1.1000 1.0999;enlist 61999f); bid_sizes:(2e6 4e6;enlist 1f);
        ask_prices:(1.1001 1.1003;enlist 62001f); ask_sizes:(2e6 4e6;enlist 1f); clock:`venue`venue; bid:1.1 61999f; ask:1.1001 62001f;
        rid:2#0N; two_sided_rid:2#0N)}

.qetl.source.define[`hdb_market_data_sources;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transports`shared_credential!
    (`hdb_market_data_sources;`market_data;.qpipe.source.hdb_market_data_sources.time_column;.qpipe.source.hdb_market_data_sources.row_key;.qpipe.source.hdb_market_data_sources.columns;.qpipe.source.hdb_market_data_sources.types;.qpipe.source.hdb_market_data_sources.query;.qpipe.source.hdb_market_data_sources.fixture;.qpipe.source.hdb_market_data_sources.tz;`ipc`local;`hdb)];

\d .
