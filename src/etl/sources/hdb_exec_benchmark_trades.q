/ hdb_exec_benchmark_trades.q - the public prints to judge, and the books to judge them against, out of the local HDB (.qpipe.source.hdb_exec_benchmark_trades, #3067).
/ .
/ The live job (exec_benchmark_trades1) judges prints as they stream past, from buffers that die with their process: a print it never saw - it was down,
/ restarting, or the print predates it - is never judged. This is what its bounded twin reads instead, two inputs from what the HDB holds:
/ .
/   `crypto_public_trades   the HDB's public trades, narrowed to what judging reads. The PRIMARY input: it owns the window and its rows are what a
/                           run counts
/   `market_data            the TOP OF BOOK of each print's sym at exactly the instants the benchmarks ask about - at the print and at each horizon of the
/                           reversion after it - as the latest book of each venue at or before the instant, read where the partitions are memory-mapped
/                           (.qetl.mapped): memory stays proportional to the prints, never to the books. A supporting input: context, never cut to the window
/ .
/ The window is on the print's source_time, the clock it is judged on, not the plant's `time` the HDB is partitioned by, so the query reads the dates the window maps to through the calendar in force, and a neighbor
/ partition only when its own range of the filter column reaches into the window (.qetl.io.partition_span, .qetl.io.hdb_dates): a lag of
/ either sign up to a day is found without being assumed, one beyond a day is missed, as the old blanket day missed it. A print with no source_time is in no window; the live job does not keep it either (.qpipe.transform.exec_benchmark.keep).
/ .
/ COMPLETE THROUGH the instant the books reach less the furthest horizon (and the newest print): a window ending at or before it has every book its prints
/ are judged against, which is what makes a re-derived window the live job's.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_EXEC_BENCHMARK_TRADES=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the fixture below is used.

\d .

.qpipe.source.hdb_exec_benchmark_trades.source_name:`hdb_exec_benchmark_trades

/ The primary input: the HDB's public trades, narrowed to what judging reads. trade_id is a string column.
.qpipe.source.hdb_exec_benchmark_trades.columns:`source_time`venue`sym`side`price`size`trade_id
.qpipe.source.hdb_exec_benchmark_trades.types:"pssjffC"

.qpipe.source.hdb_exec_benchmark_trades.time_column:`source_time

/ A print is (venue; sym; trade_id): a venue's trade id is not unique across syms. The worker writes by its own target_key.
.qpipe.source.hdb_exec_benchmark_trades.row_key:`venue`sym`trade_id

/ The supporting input: the books, read by the transform as `market_data`.
.qpipe.source.hdb_exec_benchmark_trades.supporting:enlist[`market_data]!enlist .qetl.plant.columns[`market_data;`source_time`sym`venue`bid`ask`clock]

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_exec_benchmark_trades.tz:`UTC

/ The window's public trades, and the books they are judged against, both from the HDB.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `crypto_public_trades`market_data!(the window's trades; the books they need)
.qpipe.source.hdb_exec_benchmark_trades.query:{[h;range_from;range_to]
    trades:.qetl.source.ipc_span[h;{[from_ts;to_ts;span;prune]
        ds:prune[`crypto_public_trades;`source_time;from_ts;to_ts;span];
        / the last delivery of a key wins, THEN the stamp orders them: sorting first made the latest-stamped win (#3537 ETL2-1)
        / a key's last delivery is found across the read, THEN the window keeps it or not: windowing first scored a
        / superseded delivery in the window it fell in while its correction was scored in the next
        / an id-less row has no identity, so each is kept as it is; an untimed redelivery replaces no timed one
        w:select source_time, venue, sym, side, price, size, trade_id from `crypto_public_trades where date in ds, source_time>=from_ts, source_time<to_ts;
        k:0<count each w`trade_id;
        ids:distinct w[`trade_id] where k;
        r:0!select last source_time, last side, last price, last size by venue, sym, trade_id from `crypto_public_trades
            where date in ds, trade_id in ids, not null source_time;
        r:`source_time xasc ((`source_time`venue`sym`side`price`size`trade_id)#r where (from_ts<=r`source_time)&r[`source_time]<to_ts),w where not k;
        flip {[c] $[(abs type c) within 20 76h; value c; c]} each flip r
      };range_from;range_to];
    / not a print the live job would not keep
    trades:trades where .qpipe.transform.exec_benchmark.keep trades;
    if[0=count trades; :`crypto_public_trades`market_data!(trades;0#.qpipe.source.hdb_exec_benchmark_trades.supporting`market_data)];
    books:.qpipe.transform.exec_benchmark.books_at[h;trades`sym;trades`source_time;.qpipe.transform.exec_benchmark.steps[] except 0D;0#([] sym:`symbol$(); time:`timestamp$());range_from-.qpipe.transform.exec_benchmark.reach_before[]];
    `crypto_public_trades`market_data!(trades;books)}

/ How far the HDB holds what the window needs: the books' reach less the furthest horizon, and no further than the newest print.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the prints and their books are present
/ @eg .qpipe.source.hdb_exec_benchmark_trades.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D09:59:25.000000000
.qpipe.source.hdb_exec_benchmark_trades.complete_through:{[h]
    books:.qpipe.transform.exec_benchmark.books_through[h;`crypto;last .qpipe.transform.exec_benchmark.steps[]];
    prints:.qetl.source.ipc_call[h;{[a] .qetl.mapped.newest_stamp[a;`source_time]};enlist `crypto_public_trades];
    $[(books<=-0Wp) or prints<=-0Wp; -0Wp; books&prints]}

/ Can this window be judged, or are its books absent? A window that has prints and NO books at all is not ready, because every row it made would have
/ no value and coverage would then keep that for good.
/ @param batch `crypto_public_trades`market_data!(...) as the query returns them
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the unmet requirements, as a list of strings; () when ready
/ @eg .qpipe.source.hdb_exec_benchmark_trades.ready[.qpipe.source.hdb_exec_benchmark_trades.fixture[];2026.09.17D00:00;2026.09.18D00:00]  ->  ()
.qpipe.source.hdb_exec_benchmark_trades.ready:{[batch;range_from;range_to] / noqa: QF016 the hook's fixed signature
    $[(0<count batch`crypto_public_trades) and 0=count batch`market_data; enlist "the window has public trades and no books to judge them against"; ()]}

/ Five public trades on 2026.09.17 on sym X: a buy and a sell on V1, a buy on V2, one with no aggressor, and one after the books' last.
/ @return the trades, as the HDB's crypto_public_trades holds them
/ @eg count .qpipe.source.hdb_exec_benchmark_trades.raw_trades[]  ->  5
.qpipe.source.hdb_exec_benchmark_trades.raw_trades:{[]
    ([] source_time:2026.09.17D10:00:05 2026.09.17D10:00:20 2026.09.17D10:00:30 2026.09.17D10:00:31 2026.09.17D10:05:00;
        venue:`V1`V1`V2`V1`V1; sym:5#`X; side:1 -1 1 0 1;
        price:100.02 100.07 100.03 100.04 101f; size:2 1 3 1 1f;
        trade_id:("t1";"t2";"t3";"t4";"t5"))}

/ The books: both venues quoting at 10:00:00 and then re-quoted within the age limit of every instant the first three trades read (their own and the
/ reversion's horizons after them), and none for the fifth, which has no book at all.
/ @return the books, as the HDB's market_data holds them
/ @eg count .qpipe.source.hdb_exec_benchmark_trades.raw_market_data[]  ->  14
.qpipe.source.hdb_exec_benchmark_trades.raw_market_data:{[]
    src:`V1`V2`V1`V1`V2`V1`V1`V1`V2`V2`V1`V2`V1`V1;
    / the second venue's books a millisecond after the first's: two books of a sym stamped the same instant have no order, and "the latest book" would be either
    t:(2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:06 2026.09.17D10:00:15 2026.09.17D10:00:15 2026.09.17D10:00:19 2026.09.17D10:00:21 2026.09.17D10:00:30 2026.09.17D10:00:30 2026.09.17D10:00:31 2026.09.17D10:00:40 2026.09.17D10:00:40 2026.09.17D10:01:05 2026.09.17D10:01:30);
    off:0D00:00:00.001*`long$src=`V2;
    ([] source_time:t+off; sym:14#`X;
        venue:src;
        bid:99.99 99.98 100.0 100.05 100.04 100.06 100.07 100.06 100.05 100.05 100.08 100.07 100.1 100.12;
        ask:100.01 100.02 100.02 100.07 100.06 100.08 100.09 100.08 100.07 100.07 100.1 100.09 100.12 100.14;
        clock:14#`venue)}

/ What query returns for the fixture's day.
/ @return `crypto_public_trades`market_data!(raw_trades[];raw_market_data[])
/ @eg key .qpipe.source.hdb_exec_benchmark_trades.fixture[]  ->  `crypto_public_trades`market_data
.qpipe.source.hdb_exec_benchmark_trades.fixture:{[] `crypto_public_trades`market_data!(.qpipe.source.hdb_exec_benchmark_trades.raw_trades[];.qpipe.source.hdb_exec_benchmark_trades.raw_market_data[])}

.qetl.source.define[.qpipe.source.hdb_exec_benchmark_trades.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`complete_through`ready!
    (.qpipe.source.hdb_exec_benchmark_trades.source_name;`crypto_public_trades;.qpipe.source.hdb_exec_benchmark_trades.time_column;.qpipe.source.hdb_exec_benchmark_trades.row_key;.qpipe.source.hdb_exec_benchmark_trades.columns;.qpipe.source.hdb_exec_benchmark_trades.types;.qpipe.source.hdb_exec_benchmark_trades.query;.qpipe.source.hdb_exec_benchmark_trades.fixture;.qpipe.source.hdb_exec_benchmark_trades.tz;.qpipe.source.hdb_exec_benchmark_trades.supporting;.qpipe.source.hdb_exec_benchmark_trades.complete_through;.qpipe.source.hdb_exec_benchmark_trades.ready)];

\d .
