/ hdb_vol_book.q - the books the volatility measures are computed from, out of the local HDB (.qpipe.source.hdb_vol_book, #3064).
/ .
/ hdb_vol_measure_backfill re-derives vol_measure from these rows with the live job's own statistic
/ (.qpipe.transform.vol_measure.book_stats, through the rolling kind's cut), so a past window - before vol_measure1 ran, or while it was down -
/ has the rows the live job would have published. Only the columns a book window is made of are read: the venue stamp, sym, venue, the
/ four ladders and the plant's `time`, the receipt the rolling kind cuts a grid point on (a book received after a point is not in it) and drops a
/ late book by.
/ .
/ Two inputs, because a rolling window looks back:
/ .
/   `market_data   the window's books, [range_from; range_to) on source_time, the clock the windows are cut on - the primary input
/   `books_before  the books in the longest window BEFORE it, so the first publications of the window hold what the live job's buffer did
/                  - a supporting input: context, never cut to the window
/ .
/ The window is on source_time, not the plant's `time` the HDB is partitioned and sorted by. A book is stamped at the plant after its source
/ stamped it, so one just before midnight can sit in the next date's partition: the query reads the dates the window maps to through the calendar in force, and a neighbor
/ partition only when its own range of the filter column reaches into the window (.qetl.io.partition_span, .qetl.io.hdb_dates): a lag of
/ either sign up to a day is found without being assumed, one beyond a day is missed, as the old blanket day missed it.
/ .
/ COMPLETE THROUGH the newest book the HDB holds, capped by its newest partition's date (.qetl.mapped.held_cap, #3342): the end of day save
/ lands a day's books together, and a window beyond the last one saved would be derived over books that have not arrived and recorded as
/ done; and a book stamped before the newest one held can still be in the next date's partition. The twin never claims what its input cannot
/ vouch for.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_VOL_BOOK=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture below
/ is used.

\d .

.qpipe.source.hdb_vol_book.source_name:`hdb_vol_book

/ The ladders are float vectors per row: a general column, whose meta type is " ".
.qpipe.source.hdb_vol_book.columns:`source_time`sym`venue`bid_prices`bid_sizes`ask_prices`ask_sizes`time
.qpipe.source.hdb_vol_book.types:"pss    p"

.qpipe.source.hdb_vol_book.time_column:`source_time

/ Two books of one (sym, venue) can share a source_time, so this is not unique to a row; the worker writes by its own target_key.
.qpipe.source.hdb_vol_book.row_key:`sym`venue`source_time

/ The supporting input: the books before the window, read by the transform as `books_before`.
.qpipe.source.hdb_vol_book.supporting:enlist[`books_before]!enlist .qetl.plant.columns[`market_data;.qpipe.source.hdb_vol_book.columns]

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_vol_book.tz:`UTC

/ How far before a window its books are read: the longest window published. A function, so it follows the statistic.
/ @return a timespan
/ @eg .qpipe.source.hdb_vol_book.reach[]  ->  0D01
.qpipe.source.hdb_vol_book.reach:{[] last .qpipe.transform.vol_measure.windows}

/ The books of [from_ts; to_ts), from the HDB; the enumerated symbols are decoded there, so the rows arrive as plain symbols however the handle
/ carries an enumeration.
/ What runs on the HDB: `query` sends it through .qetl.source.ipc.
/ @param from_ts inclusive lower bound
/ @param to_ts exclusive upper bound
/ @return the books, by source_time
/ @private
.qpipe.source.hdb_vol_book.rows:{[from_ts;to_ts;span;prune]
    ds:prune[`market_data;`source_time;from_ts;to_ts;span];
    r:`source_time xasc select source_time, sym, venue, bid_prices, bid_sizes, ask_prices, ask_sizes, time from `market_data
        where date in ds, source_time>=from_ts, source_time<to_ts;
    flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r}

/ The window's books, and the longest window's worth before it. The tables are date-partitioned, so the partition is constrained first.
/ One read of [range_from - reach; range_to), split at range_from: the look-back was a second scan of the same partitions (#3102).
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `market_data`books_before!(the window's books; the books before it)
.qpipe.source.hdb_vol_book.query:{[h;range_from;range_to]
    r:.qetl.source.ipc_span[h;.qpipe.source.hdb_vol_book.rows;range_from-.qpipe.source.hdb_vol_book.reach[];range_to];
    before:r[`source_time]<range_from;
    `market_data`books_before!(r where not before;r where before)}

/ The instant through which the HDB holds the books: its newest book's source stamp, capped by its newest partition's date, -0Wp when it holds none.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the books are present
/ @eg .qpipe.source.hdb_vol_book.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:25.000000000
.qpipe.source.hdb_vol_book.complete_through:{[h]
    .qetl.source.ipc_call[h;{[a] .qetl.mapped.newest a};enlist `order`market!(.qetl.mapped.market_order[];`)]}

/ The fixture's books on 2026.09.17: sym X from source LP_A, forty one-level books a second apart from 10:00:00, the mid walking the 0.25 steps
/ the library's tests use, and one book at 09:59:00 (before the window, inside the hour that precedes it).
/ @return `market_data`books_before!(...)
/ @eg count .qpipe.source.hdb_vol_book.fixture[]`market_data  ->  40
.qpipe.source.hdb_vol_book.fixture:{[]
    mid:100f+(0.25f*40#0 1 2 1 0 -1 0 1 3 2);
    b:([] source_time:2026.09.17D10:00:00.000000000+(1000000000*til 40); sym:40#`X; venue:40#`LP_A;
        bid_prices:enlist each mid-0.05; bid_sizes:enlist each 40#1e6; ask_prices:enlist each mid+0.05; ask_sizes:enlist each 40#2e6);
    b:update time:source_time from b;
    before:([] source_time:enlist 2026.09.17D09:59:00; sym:enlist `X; venue:enlist `LP_A;
        bid_prices:enlist enlist 99.95; bid_sizes:enlist enlist 1e6; ask_prices:enlist enlist 100.05; ask_sizes:enlist enlist 2e6; time:enlist 2026.09.17D09:59:00);
    `market_data`books_before!(b;before)}

.qetl.source.define[.qpipe.source.hdb_vol_book.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through`read_margin!
    (.qpipe.source.hdb_vol_book.source_name;`market_data;.qpipe.source.hdb_vol_book.time_column;.qpipe.source.hdb_vol_book.row_key;.qpipe.source.hdb_vol_book.columns;.qpipe.source.hdb_vol_book.types;.qpipe.source.hdb_vol_book.query;.qpipe.source.hdb_vol_book.fixture;.qpipe.source.hdb_vol_book.tz;.qpipe.source.hdb_vol_book.supporting;.qpipe.source.hdb_vol_book.complete_through;{[] .qpipe.source.hdb_vol_book.reach[]})];

\d .
