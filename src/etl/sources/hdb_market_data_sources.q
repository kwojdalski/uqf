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
.qpipe.source.hdb_market_data_sources.row_key:`time`sym`venue`market`source_time`clock`bid`ask
.qpipe.source.hdb_market_data_sources.tz:`UTC

/ Refuse a date whose book_levels hold usable books of a feed with no declared ladder kind: the mapping leaves them out, the date would be
/ covered, and declaring the feed and running again would make nothing. Only the venues are read unless one is undeclared.
/ @param h the HDB: a handle, or its root
/ @param range_from the date's midnight
/ @param range_to the next midnight
/ @return the generic null when every feed that matters is declared
/ @throws error naming the feeds
.qpipe.source.hdb_market_data_sources.require_feeds_declared:{[h;range_from;range_to]
    / a date with no book_levels partition is refused by the rebuild itself
    if[not .qetl.job.stream.normalizer.holds[h;`book_levels;.qetl.io.scoped_day_of range_from]; :(::)];
    rd:{[h;a;b;cs] .qetl.job.stream.normalizer.read[h;`table`columns`time!(`book_levels;cs;`time);a;b]}[h;range_from;range_to];
    if[not any null .qetl.venue.ladder_sources distinct (rd `time`venue)`venue; :(::)];
    feeds:.qpipe.transform.fx_source_adapters.undeclared_feeds rd cols .qetl.plant.shape `book_levels;
    if[count feeds;
        '"rebuild: book_levels holds books of ",(", " sv string feeds),", with no ladder kind declared in .qetl.venue.ladder_sources - ",string[.qetl.io.scoped_day_of range_from]," would be covered without them: declare each full_amount (or additive, to leave its books out), then run again"];
    }

/ A date of market_data, rebuilt from quote, fx_orderbook and crypto_book a sym at a time into a stream of the process's HDB writer, which the
/ worker's publish phase commits (the writer's write_keyed). What it returns is the date's marker row, not the date.
/ @param h the HDB: a handle, or its root
/ @param range_from the date's midnight
/ @param range_to the next midnight
/ @return a one-row marker for the date
/ @throws error when the window is not one date, a source table has no partition for it, or a feed's ladder kind is not declared
.qpipe.source.hdb_market_data_sources.query:{[h;range_from;range_to]
    .qpipe.source.hdb_market_data_sources.require_feeds_declared[h;range_from;range_to];
    .qetl.job.stream.normalizer.rebuild_stream[.qpipe.source.hdb_market_data_sources.source_name;h;range_from;range_to]}

/ Two books on 2026.10.09: an FX book and a crypto one.
/ @return market_data
/ @eg count .qpipe.source.hdb_market_data_sources.fixture[]  ->  2
.qpipe.source.hdb_market_data_sources.fixture:{[]
    ([] time:2026.10.09D10:00:10.100000000 2026.10.09D10:00:20.100000000; sym:`EURUSD`BTCUSD; venue:`UQFDEPTH`binance; market:`fx`crypto;
        source_time:2026.10.09D10:00:10 2026.10.09D10:00:20; bid_prices:(1.1000 1.0999;enlist 61999f); bid_sizes:(2e6 4e6;enlist 1f);
        ask_prices:(1.1001 1.1003;enlist 62001f); ask_sizes:(2e6 4e6;enlist 1f); clock:`venue`venue; bid:1.1 61999f; ask:1.1001 62001f;
        rid:2#0N; two_sided_rid:2#0N)}

.qetl.source.define[`hdb_market_data_sources;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transports`shared_credential!
    (`hdb_market_data_sources;`market_data;.qpipe.source.hdb_market_data_sources.time_column;.qpipe.source.hdb_market_data_sources.row_key;.qpipe.source.hdb_market_data_sources.columns;.qpipe.source.hdb_market_data_sources.types;.qpipe.source.hdb_market_data_sources.query;.qpipe.source.hdb_market_data_sources.fixture;.qpipe.source.hdb_market_data_sources.tz;`ipc`local;`hdb)];

\d .
