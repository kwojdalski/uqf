/ hdb_market_data.q - the normalized books the plant recorded, from the HDB (.qpipe.source.hdb_market_data).
/ .
/ The live liquidity job (src/etl/streaming/book_liquidity_1m.q) averages books as
/ they stream past, in memory that dies with its process: a minute it was down for
/ has no row. This source is what hdb_book_liquidity_1m_backfill reads instead -
/ the HDB's `market_data`, which end of day saved - and the worker applies the
/ same calculation to it.
/ .
/ The window is on source_time, the clock the live minutes are cut on, not the
/ plant's `time` the HDB is partitioned and sorted by. A book is stamped at the
/ plant after the source stamped it, so one just before midnight can sit in the
/ next date's partition: the query reads one date either side.
/ .
/ Only the columns the calculation reads are fetched; which of the books are
/ eligible (FX only) is the calculation's decision, not the query's.
/ .
/ READ OVER IPC OR FROM THE FILES (#3488). The query is one read
/ (.qetl.source.hdb_read): over a handle to an HDB process it is a select there;
/ given the HDB's directory it is read from the partitions themselves - mapped,
/ under a read claim on each date, refusing a date a writer has not finished -
/ so a backfill needs no HDB process at all.
/ .
/ Live: the stack's HDB, shared by the sources that read it (shared_credential
/ `hdb): export UQF_SOURCE_CRED_HDB=localhost:<hdb1's port> (over IPC) or
/ UQF_SOURCE_CRED_HDB=/path/to/hdb (from the files), or give `hdb` a row in
/ sources.csv. UQF_SOURCE_CRED_HDB_MARKET_DATA, or a row of its own, points this
/ source alone elsewhere. Without any, the fixture below is used.

\d .

.qpipe.source.hdb_market_data.source_name:`hdb_market_data

/ The ladders are float vectors per row: a general column, whose meta type is " ".
.qpipe.source.hdb_market_data.columns:`source_time`sym`venue`market`bid_prices`bid_sizes`ask_prices`ask_sizes
.qpipe.source.hdb_market_data.types:"psss    "

.qpipe.source.hdb_market_data.time_column:`source_time

/ Two books of one (sym, venue) can share a source_time, so this is not unique to
/ a row; the worker writes by its own target_key and the calculation resolves
/ such ties by content.
.qpipe.source.hdb_market_data.row_key:`sym`venue`source_time

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_market_data.tz:`UTC

/ What the query reads: the columns, half-open on source_time, one date either
/ side for the reason in the header, and only partitions their writer finished.
.qpipe.source.hdb_market_data.read:`table`columns`time`date_skew`finished!(
    `market_data;.qpipe.source.hdb_market_data.columns;`source_time;1;1b)

/ The window's books, from the HDB, over IPC or from its files (see the header).
/ @param h a handle to the HDB process, or the HDB's directory
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the books, by source_time
.qpipe.source.hdb_market_data.query:{[h;range_from;range_to]
    `source_time xasc .qetl.source.hdb_read[h;.qpipe.source.hdb_market_data.read;range_from;range_to]}

/ The instant through which the HDB holds the books: the newest source stamp, capped by the newest partition's date (.qetl.mapped.held_cap,
/ #3342) - a row stamped before it can still be in the next date's partition, so a window past it is not claimed yet. -0Wp when the HDB holds none.
/ @param h an open handle to the HDB (or its directory)
/ @return the exclusive instant through which the books are present
/ @eg .qpipe.source.hdb_market_data.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:25.000000000
.qpipe.source.hdb_market_data.complete_through:{[h]
    .qetl.source.mapped_call[h;{[a] f:@[value;".qetl.mapped.newest";{[e] '"complete_through: the HDB process has no uqf tree loaded (.qetl.mapped.newest is undefined) - load src/etl/core/mapped_books.q there"}]; f a};enlist `order`market!(.qetl.mapped.market_order[];`)]}

/ The fixture's books: the liquidity example of book_liquidity_1m.q (UQFDEPTH twice in
/ the 10:00 minute and once on 10:01:00, a crypto book and a malformed LP_B book),
/ plus one UQFDEPTH book in the 11:00 hour, so two one-hour windows each own books.
/ @return books on 2026.10.09
/ @eg count .qpipe.source.hdb_market_data.fixture[]  ->  6
.qpipe.source.hdb_market_data.fixture:{[]
    ([] source_time:2026.10.09D10:00:10 2026.10.09D10:00:20 2026.10.09D10:00:40 2026.10.09D10:00:50 2026.10.09D10:01:00 2026.10.09D11:00:30;
        sym:`EURUSD`BTCUSD`EURUSD`EURUSD`EURUSD`EURUSD; venue:`UQFDEPTH`binance`UQFDEPTH`LP_B`UQFDEPTH`UQFDEPTH;
        market:`fx`crypto`fx`fx`fx`fx;
        bid_prices:(1.1000 1.0999;enlist 61999f;1.1002 1.1001;1.1 1.09;enlist 1.2;enlist 1.3);
        bid_sizes:(2e6 4e6;enlist 1f;1e6 6e6;enlist 1e6;enlist 1e6;enlist 1e6);
        ask_prices:(1.1001 1.1003;enlist 62001f;1.1004 1.1005;1.2 1.21;enlist 1.2001;enlist 1.3001);
        ask_sizes:(2e6 4e6;enlist 1f;1e6 6e6;1e6 1e6;enlist 1e6;enlist 1e6))}

.qetl.source.define[.qpipe.source.hdb_market_data.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transports`shared_credential`complete_through!
    (.qpipe.source.hdb_market_data.source_name;`market_data;.qpipe.source.hdb_market_data.time_column;.qpipe.source.hdb_market_data.row_key;.qpipe.source.hdb_market_data.columns;.qpipe.source.hdb_market_data.types;.qpipe.source.hdb_market_data.query;.qpipe.source.hdb_market_data.fixture;.qpipe.source.hdb_market_data.tz;`ipc`local;`hdb;.qpipe.source.hdb_market_data.complete_through)];

\d .
