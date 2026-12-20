/ hdb_crypto_trade_markouts.q - the public crypto trades to mark out, and the books to mark them against, from
/ the local HDB (.qpipe.source.hdb_crypto_trade_markouts, #3013).
/ .
/ The live job (crypto_trade_markout) scores trades as they stream past, from buffers that die with their
/ process: a trade it never saw - it was down, restarting, or the trade predates it - is never marked out. This
/ is what its bounded twin reads instead, two inputs from what the HDB holds, as hdb_crypto_markouts does for
/ our own fills:
/ .
/   `crypto_public_trades   the HDB's public trades, narrowed to what scoring reads. The PRIMARY input: it
/                           owns the window and its rows are what a run counts
/   `market_data            the TOP OF BOOK of every pair a trade's route needs, at exactly the instants the
/                           scoring asks about, read where the partitions are memory-mapped (.qetl.mapped,
/                           #2288): memory stays proportional to the trades, never to the books
/ .
/ The window is on the trade's source_time, the clock it is scored on, not the plant's `time` the HDB is
/ partitioned by, so each query reads one date either side. A trade with no source_time is in no window:
/ the live job does not score it either (crypto_trade_markout_outputs.keep).
/ .
/ Live: export UQF_SOURCE_CRED_HDB_CRYPTO_TRADE_MARKOUTS=localhost:<hdb1's port> in the shell
/ `uqs job backfill` runs from. Without it, the fixture below is used.

\d .

.qpipe.source.hdb_crypto_trade_markouts.source_name:`hdb_crypto_trade_markouts

/ The primary input: the HDB's public trades, narrowed to what scoring reads. trade_id is a string column.
.qpipe.source.hdb_crypto_trade_markouts.columns:`source_time`venue`sym`side`price`size`trade_id
.qpipe.source.hdb_crypto_trade_markouts.types:"pssjffC"

.qpipe.source.hdb_crypto_trade_markouts.time_column:`source_time

/ A trade is (venue; sym; trade_id): a venue numbers its public trades per symbol (#3149); the worker writes by its own target_key.
.qpipe.source.hdb_crypto_trade_markouts.row_key:`venue`sym`trade_id

/ The supporting input: the books, read by the transform as `market_data`.
.qpipe.source.hdb_crypto_trade_markouts.supporting:enlist[`market_data]!enlist .qetl.plant.columns[`market_data;`source_time`sym`venue`bid`ask`clock]

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_crypto_trade_markouts.tz:`UTC

/ The market_data symbols the window's references are read for: the legs of every trade's route, and the
/ conversion pairs the spec reads a rate from (none while every rate is fixed, as the shipped spec's is).
/ @param spec the job's spec
/ @param rows the window's public trades
/ @return a symbol vector, distinct
/ @eg .qpipe.source.hdb_crypto_trade_markouts.reference_symbols[.qpipe.transform.crypto_markout_outputs.job_spec;([] sym:enlist `$"BTC-USDT"; side:enlist 1; size:enlist 1f; price:enlist 1f; source_time:enlist 2026.09.17D10:00:00; venue:enlist `a; trade_id:enlist enlist "t")]  ->  enlist `$"BTC-USDT"
.qpipe.source.hdb_crypto_trade_markouts.reference_symbols:{[spec;rows]
    exe:.qpipe.transform.crypto_trade_markout_outputs.as_executions rows;
    legs:distinct raze .qpipe.transform.crypto_markout_outputs.legs exe;
    distinct legs,(.qpipe.transform.markout_core.conversion_pairs[.qpipe.transform.crypto_markout.domain;spec;exe])`sym}

/ What the source reads of its books, declared (.qetl.source REFERENCE READ): one day of skew either side
/ (the window is on source_time, the HDB is partitioned on `time`), the look-back capped at 7 days
/ for a spec whose max_age is unbounded, and the symbols reference_symbols names.
.qpipe.source.hdb_crypto_trade_markouts.reference_read:`date_skew`lookback_cap`symbols!(1;7D;.qpipe.source.hdb_crypto_trade_markouts.reference_symbols)

/ The window's public trades, and the books they are scored against, both from the HDB.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `crypto_public_trades`market_data!(the window's trades; the books they need)
.qpipe.source.hdb_crypto_trade_markouts.query:{[h;range_from;range_to]
    .qetl.mapped.require_probed_reference[.qpipe.source.hdb_crypto_trade_markouts.source_name;.qpipe.transform.crypto_markout_outputs.job_spec];
    rr:.qetl.source.reference_read .qpipe.source.hdb_crypto_trade_markouts.source_name;
    skew:rr`date_skew;
    / crypto is open: every venue the closed markets do not claim, so the HDB drops the claimed ones (#3102)
    claimed:raze value .qetl.venue.closed;
    trades:.qetl.source.ipc[h;{[claimed;skew;from_ts;to_ts]
        / the last delivery of a key wins, THEN the stamp orders them: sorting first made the latest-stamped win (#3537 ETL2-1)
        / a key's last delivery is found across the read, THEN the window keeps it or not: windowing first scored a
        / superseded delivery in the window it fell in while its correction was scored in the next
        d:(neg[skew],skew)+`date$(from_ts;to_ts-1);
        / an id-less row has no identity, so each is kept as it is; an untimed redelivery replaces no timed one
        w:select source_time, venue, sym, side, price, size, trade_id from `crypto_public_trades where date within d, source_time>=from_ts, source_time<to_ts, not venue in claimed;
        k:0<count each w`trade_id;
        ids:distinct w[`trade_id] where k;
        r:0!select last source_time, last side, last price, last size by venue, sym, trade_id from `crypto_public_trades
            where date within d, trade_id in ids, not venue in claimed, not null source_time;
        `source_time xasc ((`source_time`venue`sym`side`price`size`trade_id)#r where (from_ts<=r`source_time)&r[`source_time]<to_ts),w where not k
      }[claimed;skew];range_from;range_to];
    / not another market's trades (#2650), and none the live job would not keep
    trades:trades where .qetl.venue.in_market[`crypto;trades`venue];
    if[0=count trades; :`crypto_public_trades`market_data!(trades;0#.qpipe.source.hdb_crypto_trade_markouts.supporting`market_data)];
    spec:.qpipe.transform.crypto_markout_outputs.job_spec;
    early:.qpipe.transform.crypto_markout_outputs.lookback[];
    lb:.qetl.source.reference_lookback[.qpipe.source.hdb_crypto_trade_markouts.source_name;spec`max_age;early];
    exe:.qpipe.transform.crypto_trade_markout_outputs.as_executions trades;
    legs:.qpipe.transform.markout_core.legs_of[.qpipe.transform.crypto_markout.domain;spec;exe];
    probes:.qetl.mapped.probes[legs;trades`source_time;.qpipe.transform.markout_routes.probe_offsets spec];
    `crypto_public_trades`market_data!(trades;.qetl.mapped.read_books[h;probes;range_from-lb;skew;`all])}

/ How far the HDB holds both inputs: the crypto books' reach less the furthest horizon, and no further than the
/ newest public trade of a venue the closed markets do not claim (#3147). A window ending at or before this has
/ every book its trades are scored against (#1927) and every trade it owns: a day whose books have landed and whose
/ trades have not would otherwise be planned, read empty and covered for good. A recorder that has not landed any
/ gives -0Wp, and a -0Wp bound means nothing is complete yet, so no window is planned.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the books the scoring needs, and the trades, are present
/ @eg .qpipe.source.hdb_crypto_trade_markouts.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:15.000000000
.qpipe.source.hdb_crypto_trade_markouts.complete_through:{[h]
    latest:.qetl.source.ipc_call[h;{[a] .qetl.mapped.newest a};enlist `order`market!(.qetl.mapped.market_order[];`crypto)];
    claimed:raze value .qetl.venue.closed;
    prints:.qetl.source.ipc_call[h;{[t;c;w] .qetl.mapped.newest_stamp_where[t;c;w]};(`crypto_public_trades;`source_time;enlist (not;(in;(lower;`venue);enlist lower claimed)))];
    / max of no rows is -0Wp, and arithmetic on it wraps to a far-future instant
    $[(latest<=-0Wp) or prints<=-0Wp; -0Wp; prints&latest-.qpipe.transform.markout_core.reach .qpipe.transform.crypto_markout_outputs.job_spec]}

/ Can this window be scored, or are its books absent? The core's own `unmet` says which, so the gate and the
/ scoring agree: a window with trades and NO books is not ready, because every row it scored would be
/ unavailable and coverage would then keep them for good (#1927).
/ @param batch `crypto_public_trades`market_data!(...) as the query returns them
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the unmet requirements, as a list of strings; () when ready
/ @eg .qpipe.source.hdb_crypto_trade_markouts.ready[.qpipe.source.hdb_crypto_trade_markouts.fixture[];2026.09.17D00:00;2026.09.18D00:00]  ->  ()
.qpipe.source.hdb_crypto_trade_markouts.ready:{[batch;range_from;range_to] / noqa: QF016 the hook's fixed signature
    .qpipe.transform.markout_core.unmet[.qpipe.transform.crypto_markout.domain;.qpipe.transform.crypto_markout_outputs.job_spec;.qpipe.transform.crypto_trade_markout_outputs.as_executions batch`crypto_public_trades;batch`market_data]}

/ Five public trades on 2026.09.17: a BTC-USDT buy and a sell and one with no aggressor on venue a, an ETH-USDT sell on
/ venue b, and a EURUSD print the calculation cannot route and so excludes.
/ @return the trades, as the HDB's crypto_public_trades holds them
/ @eg count .qpipe.source.hdb_crypto_trade_markouts.raw_trades[]  ->  5
.qpipe.source.hdb_crypto_trade_markouts.raw_trades:{[]
    ([] source_time:2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:00 2026.09.17D10:00:20 2026.09.17D10:00:22;
        venue:`a`a`a`b`a; sym:(`$"BTC-USDT";`$"BTC-USDT";`$"BTC-USDT";`$"ETH-USDT";`EURUSD); side:1 -1 0 -1 1;
        price:62000 62010 62000 3000 1.1f; size:0.25 0.5 0.1 2 1e6;
        trade_id:("t1";"t2";"t3";"t4";"t5"))}

/ The books: the same eleven as hdb_crypto_markouts' fixture - BTC-USDT on venues a and b a second before 10:00:00, ETH-USDT on both
/ around the ETH trade, and BTC-USDT closing the window - each re-quoted within the reference's max_age of every
/ instant a trade is scored at (a book older than that is not a reference, #1410).
/ @return the books, as the HDB's market_data holds them
/ @eg count .qpipe.source.hdb_crypto_trade_markouts.raw_market_data[]  ->  11
.qpipe.source.hdb_crypto_trade_markouts.raw_market_data:{[]
    ([] source_time:2026.09.17D09:59:59 2026.09.17D09:59:59 2026.09.17D10:00:09 2026.09.17D10:00:19 2026.09.17D10:00:19 2026.09.17D10:00:20 2026.09.17D10:00:21 2026.09.17D10:00:21 2026.09.17D10:00:28 2026.09.17D10:00:28 2026.09.17D10:00:30;
        sym:`$("BTC-USDT";"BTC-USDT";"BTC-USDT";"ETH-USDT";"ETH-USDT";"BTC-USDT";"ETH-USDT";"ETH-USDT";"ETH-USDT";"ETH-USDT";"BTC-USDT");
        venue:`a`b`a`a`b`a`a`b`a`b`a;
        bid:62000 62004 62010 2999 2998 62005 2997 2996 2990 2989 62005f;
        ask:62010 62008 62020 3001 3002 62015 2999 3000 2992 2993 62015f;
        clock:11#`venue)}

/ What query returns for the fixture's day.
/ @return `crypto_public_trades`market_data!(raw_trades[];raw_market_data[])
/ @eg key .qpipe.source.hdb_crypto_trade_markouts.fixture[]  ->  `crypto_public_trades`market_data
.qpipe.source.hdb_crypto_trade_markouts.fixture:{[] `crypto_public_trades`market_data!(.qpipe.source.hdb_crypto_trade_markouts.raw_trades[];.qpipe.source.hdb_crypto_trade_markouts.raw_market_data[])}

/ How much more than its window a read of this source reaches: the reference lookback before the window
/ (the spec's max_age plus the furthest look-back horizon) plus the horizon reach after it. What
/ `-max_read_span` adds to a window's width.
/ @return a timespan
/ @eg .qpipe.source.hdb_crypto_trade_markouts.read_margin[] >= 0D  ->  1b
.qpipe.source.hdb_crypto_trade_markouts.read_margin:{[]
    spec:.qpipe.transform.crypto_markout_outputs.job_spec;
    lb:.qetl.source.reference_lookback[.qpipe.source.hdb_crypto_trade_markouts.source_name;spec`max_age;.qpipe.transform.crypto_markout_outputs.lookback[]];
    lb+.qpipe.transform.markout_core.reach spec}

.qetl.source.define[.qpipe.source.hdb_crypto_trade_markouts.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`reference_read`complete_through`ready`read_margin!
    (.qpipe.source.hdb_crypto_trade_markouts.source_name;`crypto_public_trades;.qpipe.source.hdb_crypto_trade_markouts.time_column;.qpipe.source.hdb_crypto_trade_markouts.row_key;.qpipe.source.hdb_crypto_trade_markouts.columns;.qpipe.source.hdb_crypto_trade_markouts.types;.qpipe.source.hdb_crypto_trade_markouts.query;.qpipe.source.hdb_crypto_trade_markouts.fixture;.qpipe.source.hdb_crypto_trade_markouts.tz;.qpipe.source.hdb_crypto_trade_markouts.supporting;.qpipe.source.hdb_crypto_trade_markouts.reference_read;.qpipe.source.hdb_crypto_trade_markouts.complete_through;.qpipe.source.hdb_crypto_trade_markouts.ready;.qpipe.source.hdb_crypto_trade_markouts.read_margin)];

\d .
