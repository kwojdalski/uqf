/ hdb_executions_sources.q - `executions` re-derived from its normalizer's source tables (.qpipe.source.hdb_executions_sources, #3566).
/ .
/ The executions normalizer publishes what its sources send while it is running; what they sent while it was down is never normalized. This
/ source is what the rebuild worker reads instead: a date of `executions`, mapped from the normalizer's declared source tables in the HDB (trades,
/ crypto_trades, orders) by the normalizer's own mappings, a sym at a time (.qetl.job.stream.normalizer.rebuild_stream). The query streams the date
/ into the process's HDB writer and returns the date's marker row; the worker's publish phase commits the stream.
/ .
/ The window is ONE DATE on the plant's `time`, [midnight; the next midnight). Live: export UQF_SOURCE_CRED_HDB=localhost:<hdb1's port> (over
/ IPC) or UQF_SOURCE_CRED_HDB=/path/to/hdb (from the files). Without it, the fixture below is used.

\d .

.qpipe.source.hdb_executions_sources.source_name:`hdb_executions_sources
.qpipe.source.hdb_executions_sources.columns:cols .qetl.plant.shape `executions
.qpipe.source.hdb_executions_sources.types:"ppssjfffsCsss"
.qpipe.source.hdb_executions_sources.time_column:`time

/ Not a key of a row - the worker REPLACES the date - but what the declaration needs, so it names every flat column.
.qpipe.source.hdb_executions_sources.row_key:`time`source_time`sym`venue`side`size`price`fee`clock
.qpipe.source.hdb_executions_sources.tz:`UTC

/ A date of executions, streamed into the process's HDB writer.
/ @param h the HDB: a handle, or its root
/ @param range_from the date's midnight
/ @param range_to the next midnight
/ @return a one-row marker for the date
/ @throws error when the window is not one date, a source table has no partition for it, or the process cannot stream
.qpipe.source.hdb_executions_sources.query:{[h;range_from;range_to] .qetl.job.stream.normalizer.rebuild_stream[.qpipe.source.hdb_executions_sources.source_name;h;range_from;range_to]}

/ Two fills, the shape the normalizer gives (one FX and one crypto), on 2026.10.09.
/ @return executions
/ @eg count .qpipe.source.hdb_executions_sources.fixture[]  ->  2
.qpipe.source.hdb_executions_sources.fixture:{[]
    ([] time:2026.10.09D10:00:00.100000000 2026.10.09D10:00:01.100000000; source_time:2026.10.09D10:00:00.100000000 2026.10.09D10:00:01.000000000;
        sym:`EURUSD`BTCUSD; venue:`fx`binance; side:1 -1j; size:1e6 0.5; price:1.1 61999f; fee:0 1.5; fee_ccy:(`;`USD);
        fill_id:("";"x1"); book:(`;`); product:(`;`); clock:`receipt`venue)}

.qetl.source.define[`hdb_executions_sources;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transports`shared_credential!
    (`hdb_executions_sources;`executions;.qpipe.source.hdb_executions_sources.time_column;.qpipe.source.hdb_executions_sources.row_key;.qpipe.source.hdb_executions_sources.columns;.qpipe.source.hdb_executions_sources.types;.qpipe.source.hdb_executions_sources.query;.qpipe.source.hdb_executions_sources.fixture;.qpipe.source.hdb_executions_sources.tz;`ipc`local;`hdb)];

\d .
