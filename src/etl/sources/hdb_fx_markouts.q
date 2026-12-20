/ hdb_fx_markouts.q - the executions to mark out, and the books to mark them against, from the local HDB
/ (.qpipe.source.hdb_fx_markouts, #1395).
/ .
/ The live markout jobs (fx_markout, fx_markout_wide) score executions as they
/ stream past, from buffers that die with their process: an execution they never
/ saw - they were down, restarting, or it predates them - is never marked out.
/ This source is what the bounded twins read instead, two inputs from what the HDB
/ holds:
/ .
/   `executions   the canonical executions end of day saved. The PRIMARY input: it
/                 owns the window and its rows are what a run counts
/   `market_data  the TOP OF BOOK of every pair an execution's route needs, at exactly the instants the
/                 scoring asks about: each leg at the execution and at every horizon, as the latest book of
/                 each source at or before the instant (looking back to the reference's age limit, across
/                 midnight into the earlier partitions). A supporting input: context, validated against
/                 its own contract, never cut to the window
/ .
/ MEMORY STAYS PROPORTIONAL TO THE EXECUTIONS (#2288). The books are not selected into this process: the as-of
/ join runs where the partitions are memory-mapped (the HDB, .qetl.mapped.tob_at) and only the matched books
/ come back, so a window of M executions costs M's worth of memory whether the market holds a million rows or
/ ten terabytes. No query here selects market_data with a where beyond the date, and none reads a depth column.
/ .
/ Nothing here knows a vendor: both tables are the canonical ones. The scoring is the
/ worker's transform, the live job's own (src/etl/transforms/fx_markout_outputs.q), so
/ a refilled row is the row the live job publishes.
/ .
/ The window is on the execution's source_time, the clock it is scored on, not the
/ plant's `time` the HDB is partitioned and sorted by: an execution stamped at the
/ plant after midnight can carry a source_time before it, so each query reads one
/ date either side.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_FX_MARKOUTS=localhost:<hdb1's port> in the shell
/ `uqs job backfill` runs from. Without it, the fixture below is used.

\d .

.qpipe.source.hdb_fx_markouts.source_name:`hdb_fx_markouts

/ The primary input: the HDB's executions, narrowed to what scoring reads.
.qpipe.source.hdb_fx_markouts.columns:`source_time`venue`sym`side`size`price`fill_id`clock
.qpipe.source.hdb_fx_markouts.types:"pssjffCs"

.qpipe.source.hdb_fx_markouts.time_column:`source_time

/ An execution is (venue; sym; fill_id): a venue numbers its fills per symbol (#3312); the worker writes by its own target_key.
.qpipe.source.hdb_fx_markouts.row_key:`venue`sym`fill_id

/ The supporting input: the books, read by the transform as `market_data`.
.qpipe.source.hdb_fx_markouts.supporting:enlist[`market_data]!enlist .qetl.plant.columns[`market_data;`source_time`sym`venue`bid`ask`clock]

/ .u.upd stamps `time` in UTC, and the sources' own stamps are UTC.
.qpipe.source.hdb_fx_markouts.tz:`UTC

/ The pairs a scored execution needs a reference for beyond its own route's legs:
/ the conversion pair that takes its money to the reporting currency (#1931), the
/ market_data sym of every rate the spec reads from a book, for the quote currencies
/ the window's executions are in. The core's (markout_core.conversion_pairs), so the
/ live job's readiness legs, this source's symbol filter and its ready hook name the
/ same books.
/ @param spec the job's spec
/ @param rows the window's executions
/ @return a symbol vector
/ @eg .qpipe.source.hdb_fx_markouts.conversion_pairs[.qpipe.transform.fx_markout.default_spec;([] sym:enlist `EURUSD)]  ->  `symbol$()
.qpipe.source.hdb_fx_markouts.conversion_pairs:{[spec;rows]
    (.qpipe.transform.markout_core.conversion_pairs[.qpipe.transform.fx_domain.domain;spec;rows])`sym}

/ The symbols the window's references are read for: the legs of every execution's
/ route (the live job's own `legs`), and its conversion pairs.
/ @param spec the job's spec
/ @param rows the window's executions
/ @return a symbol vector, distinct
/ @eg .qpipe.source.hdb_fx_markouts.reference_symbols[.qpipe.transform.fx_markout.default_spec;([] sym:enlist `USDPLN)]  ->  `EURUSD`EURPLN
.qpipe.source.hdb_fx_markouts.reference_symbols:{[spec;rows]
    legs:distinct raze .qpipe.transform.fx_markout.legs_of[spec;rows];
    distinct legs,.qpipe.source.hdb_fx_markouts.conversion_pairs[spec;rows]}

/ What the source reads of its books, declared (.qetl.source REFERENCE READ):
/   date_skew     1 day either side. The window is on source_time but the HDB is
/                 partitioned on the plant's `time`, which can fall on the other
/                 side of midnight from the source's stamp
/   lookback_cap  7 days, for a spec whose max_age is 0Wn. A finite max_age sets
/                 the look-back itself: a book older than max_age plus the furthest
/                 look-back horizon is not a reference, so reading back further
/                 is rescanning the market for nothing (#1926). A pair unquoted for
/                 longer than the look-back is unpriced, as the live job would leave
/                 it after a restart; without any look-back an execution early in a
/                 window would have nothing to be priced against and the target key
/                 would replace the live job's correct row with nulls
/   symbols       reference_symbols
.qpipe.source.hdb_fx_markouts.reference_read:`date_skew`lookback_cap`symbols!(1;7D;.qpipe.source.hdb_fx_markouts.reference_symbols)

/ The executions query sent to the HDB: the date partition is constrained first (widened by the
/ declared date_skew) and the table is named as a symbol so it resolves at the HDB's root.
/ @param skew the declared date_skew
/ @return a lambda of (from_ts; to_ts) for the HDB to run
/ @private
.qpipe.source.hdb_fx_markouts.deals_remote:{[skew]
    {[skew;from_ts;to_ts]
        / the last delivery of a key wins, THEN the stamp orders them: sorting first made the latest-stamped win (#3537 ETL2-1)
        / a key's last delivery is found across the read, THEN the window keeps it or not: windowing first scored a
        / superseded delivery in the window it fell in while its correction was scored in the next
        d:(neg[skew],skew)+`date$(from_ts;to_ts);
        / an id-less row has no identity, so each is kept as it is; an untimed redelivery replaces no timed one
        w:select source_time, venue, sym, side, size, price, fill_id, clock from `executions where date within d, source_time>=from_ts, source_time<to_ts;
        k:0<count each w`fill_id;
        ids:distinct w[`fill_id] where k;
        r:0!select last source_time, last side, last size, last price, last clock by venue, sym, fill_id from `executions
            where date within d, fill_id in ids, not null source_time;
        `source_time xasc ((`source_time`venue`sym`side`size`price`fill_id`clock)#r where (from_ts<=r`source_time)&r[`source_time]<to_ts),w where not k
    }[skew]}

/ The window's executions, from the HDB.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the executions, sorted by source_time
.qpipe.source.hdb_fx_markouts.read_executions:{[h;range_from;range_to]
    skew:(.qetl.source.reference_read .qpipe.source.hdb_fx_markouts.source_name)`date_skew;
    .qetl.source.ipc[h;.qpipe.source.hdb_fx_markouts.deals_remote[skew];range_from;range_to]}

/ The oldest source_time a book may have and still price the window: the window's start less the
/ look-back the spec's max_age sets (which already includes the furthest look-back horizon). A book
/ older than that is not a reference, so reading back further would only fetch rows scoring ignores.
/ @param range_from the window's inclusive lower bound
/ @return a timestamp
/ @eg .qpipe.source.hdb_fx_markouts.read_from[2026.09.17D10:00:00]  ->  2026.09.17D09:59:54.000000000
.qpipe.source.hdb_fx_markouts.read_from:{[range_from]
    spec:.qpipe.transform.fx_markout_outputs.job_spec;
    early:.qpipe.transform.fx_markout.lookback[spec];
    range_from-.qetl.source.reference_lookback[.qpipe.source.hdb_fx_markouts.source_name;spec`max_age;early]}

/ The top of book the window's executions are scored against: the instants the scoring asks about (every leg
/ of every route, conversion pair included, at the execution and at each horizon), priced by the as-of join in
/ the process that maps market_data.
/ @param h an open handle to the HDB
/ @param deals the window's executions
/ @param range_from the window's inclusive lower bound
/ @param only the syms to read books for, or ` for every one the executions need
/ @return the top-of-book table: sym, source, source_time, bid, ask and clock, arranged
.qpipe.source.hdb_fx_markouts.read_books:{[h;deals;range_from;only]
    spec:.qetl.mapped.require_probed_reference[.qpipe.source.hdb_fx_markouts.source_name;.qpipe.transform.fx_markout_outputs.job_spec];
    rr:.qetl.source.reference_read .qpipe.source.hdb_fx_markouts.source_name;
    legs:.qpipe.transform.markout_core.legs_of[.qpipe.transform.fx_domain.domain;spec;deals];
    probes:.qetl.mapped.probes[legs;deals`source_time;.qpipe.transform.markout_routes.probe_offsets spec];
    / ` means every sym the executions need; a symbol list narrows to those
    if[not $[-11h=type only; null only; 0b]; probes:select from probes where sym in only];
    .qetl.mapped.read_books[h;probes;.qpipe.source.hdb_fx_markouts.read_from range_from;rr`date_skew;`all]}

/ The window's executions, and the books they are scored against, both from the HDB: the
/ executions of the window, then the top of book at the instants they are scored at.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `executions`market_data!(the window's executions; the books they need)
.qpipe.source.hdb_fx_markouts.query:{[h;range_from;range_to]
    deals:.qetl.source.ipc[h;.qpipe.source.hdb_fx_markouts.deals_remote[(.qetl.source.reference_read .qpipe.source.hdb_fx_markouts.source_name)`date_skew];range_from;range_to];
    if[0=count deals; :`executions`market_data!(deals;0#.qpipe.source.hdb_fx_markouts.supporting`market_data)];
    `executions`market_data!(deals;.qpipe.source.hdb_fx_markouts.read_books[h;deals;range_from;`])}

/ The window's executions and a PRESENCE SUMMARY of their books (a batch_read `window`): the books the scoring
/ is priced against are already only the matched ones - memory proportional to the executions - so the
/ summary is the books themselves, which holds at least one row for every (pair, source) the window needs
/ that the HDB has a book of. What `ready` judges, over the whole window, before any batch is read.
/ @param h an open handle to the HDB
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return `executions`market_data!(the window's executions; their books)
.qpipe.source.hdb_fx_markouts.window:{[h;range_from;range_to] .qpipe.source.hdb_fx_markouts.query[h;range_from;range_to]}

/ The books of exactly these symbols over the window: a batch's own. The window's executions are read
/ again (they are small) and only the probes of these symbols are priced.
/ @param h an open handle to the HDB
/ @param range_from the window's inclusive lower bound
/ @param range_to the window's exclusive upper bound
/ @param syms the market_data syms
/ @return enlist[`market_data]!enlist books
.qpipe.source.hdb_fx_markouts.read_batch:{[h;range_from;range_to;syms]
    deals:.qpipe.source.hdb_fx_markouts.read_executions[h;range_from;range_to];
    if[0=count deals; :enlist[`market_data]!enlist 0#.qpipe.source.hdb_fx_markouts.supporting`market_data];
    enlist[`market_data]!enlist .qpipe.source.hdb_fx_markouts.read_books[h;deals;range_from;syms]}

/ The reference keys a batch of executions needs: reference_read's `symbols`, conversion pairs included.
/ @param rows the batch's executions
/ @return a symbol vector
/ @eg .qpipe.source.hdb_fx_markouts.needs[([] sym:enlist `USDPLN)]  ->  `EURUSD`EURPLN
.qpipe.source.hdb_fx_markouts.needs:{[rows]
    (.qetl.source.reference_read .qpipe.source.hdb_fx_markouts.source_name)[`symbols][.qpipe.transform.fx_markout_outputs.job_spec;rows]}

/ How the source reads a window a batch at a time (.qetl.source BATCH READ, source_batch_read.q).
.qpipe.source.hdb_fx_markouts.batch_read:`window`needs`read`keys`sort!(.qpipe.source.hdb_fx_markouts.window;.qpipe.source.hdb_fx_markouts.needs;.qpipe.source.hdb_fx_markouts.read_batch;enlist[`market_data]!enlist `sym;enlist[`market_data]!enlist `source_time)

/ How far the HDB holds both inputs: the FX books' reach less the furthest horizon, and no
/ further than the newest execution (#3147). A window ending at or before this has every book
/ its executions are scored against (#1927) and every execution it owns: a day whose books have
/ landed and whose fills have not would otherwise be planned, read empty and covered for good.
/ The latest book is read from the newest partition holding FX's only (#2416): a crypto or
/ equity book newer than the last FX one would overstate it. The executions are read as the
/ query reads them, but only an FX pair's: a crypto or equity fill is not one the FX windows wait for.
/ A recorder that has not landed any gives -0Wp, and a -0Wp
/ bound means nothing is complete yet, so no window is planned.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the books the scoring needs, and the executions, are present
/ @eg .qpipe.source.hdb_fx_markouts.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:15.000000000
.qpipe.source.hdb_fx_markouts.complete_through:{[h]
    latest:.qetl.source.ipc_call[h;{[a] .qetl.mapped.newest a};enlist `order`market!(.qetl.mapped.market_order[];`fx)];
    / an FX fill is a pair the convention routes, not any six letters (BTCUSD, ETHBTC): shipped as data, the HDB need not load the convention (#3147)
    cc:.qf.mkt.attribution_convention[`currencies]`ccy;
    cand:raze {[cc;a] `$(string a),/:string cc}[cc] each cc;
    pairs:cand where .qpipe.transform.fx_domain.routable[.qf.mkt.attribution_convention;cand];
    deals:.qetl.source.ipc_call[h;{[t;c;w] .qetl.mapped.newest_stamp_where[t;c;w]};(`executions;`source_time;enlist (in;`sym;enlist pairs))];
    / max of no rows is -0Wp, and arithmetic on it wraps to a far-future instant
    $[(latest<=-0Wp) or deals<=-0Wp; -0Wp; deals&latest-.qpipe.transform.markout_core.reach .qpipe.transform.fx_markout_outputs.job_spec]}

/ Can this window be scored, or are its books absent? The core's gate (markout_core.unmet,
/ #1927): an execution with no book for one of its route's legs is a legitimate
/ unavailable row and is ready, but a window that has scoreable executions and NO books
/ at all is not, and neither is one whose conversion pair has no book of its declared
/ source, because every row it scored would be unavailable or no_rate and coverage would
/ then keep them for good. A window with no executions, or none a route can be built
/ for, has nothing to score and is ready.
/ @param batch `executions`market_data!(...) as the query returns them
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the unmet requirements, as a list of strings; () when ready
/ @eg .qpipe.source.hdb_fx_markouts.ready[.qpipe.source.hdb_fx_markouts.fixture[];2026.09.17D00:00;2026.09.18D00:00]  ->  ()
.qpipe.source.hdb_fx_markouts.ready:{[batch;range_from;range_to] / noqa: QF016 the hook's fixed signature
    .qpipe.transform.markout_core.unmet[.qpipe.transform.fx_domain.domain;.qpipe.transform.fx_markout_outputs.job_spec;batch`executions;batch`market_data]}

/ Three fills on 2026.09.17 and the books around them: a EURUSD buy at 1.1001 against
/ two sources, a USDPLN sell that routes EURUSD (inverted) and EURPLN, and a crypto
/ fill the calculation cannot route and so excludes.
/ @return the executions, as the HDB's executions holds them
/ @eg count .qpipe.source.hdb_fx_markouts.raw_executions[]  ->  3
.qpipe.source.hdb_fx_markouts.raw_executions:{[]
    ([] source_time:2026.09.17D10:00:00 2026.09.17D10:00:20 2026.09.17D10:00:21;
        venue:`a`a`binance_spot; sym:(`EURUSD;`USDPLN;`$"BTC-USDT"); side:1 -1 1;
        size:1e6 1e6 0.5; price:1.1001 3.99 62000f; fill_id:("x1";"y1";"z1"); clock:3#`venue)}

/ The books: EURUSD on sources a and b, and EURPLN on a. Each is re-quoted within
/ the reference's max_age (.qf.mkt.reference_max_age, 5s) of every instant a fill is
/ scored at, with the same prices, because a book older than that is not a reference
/ (#1410): the +18s and +25s rows repeat what was already quoted.
/ @return the books, as the HDB's market_data holds them
/ @eg count .qpipe.source.hdb_fx_markouts.raw_market_data[]  ->  12
.qpipe.source.hdb_fx_markouts.raw_market_data:{[]
    ([] source_time:2026.09.17D09:59:59 2026.09.17D10:00:00.5 2026.09.17D10:00:05 2026.09.17D10:00:00.5 2026.09.17D10:00:08 2026.09.17D09:59:59 2026.09.17D10:00:25,2026.09.17D10:00:18 2026.09.17D10:00:18 2026.09.17D10:00:18 2026.09.17D10:00:25 2026.09.17D10:00:25;
        sym:`EURUSD`EURUSD`EURUSD`EURUSD`EURUSD`EURPLN`EURPLN`EURUSD`EURUSD`EURPLN`EURUSD`EURUSD;
        venue:`a`a`a`b`b`a`a`a`b`a`a`b;
        bid:1.0999 1.1004 1.1009 1.1003 1.1008 4.9999 5.0999 1.1009 1.1008 4.9999 1.1009 1.1008f;
        ask:1.1001 1.1006 1.1011 1.1007 1.1010 5.0001 5.1001 1.1011 1.1010 5.0001 1.1011 1.1010f; clock:12#`venue)}

/ What query returns for the fixture's day.
/ @return `executions`market_data!(raw_executions[];raw_market_data[])
.qpipe.source.hdb_fx_markouts.fixture:{[] `executions`market_data!(.qpipe.source.hdb_fx_markouts.raw_executions[];.qpipe.source.hdb_fx_markouts.raw_market_data[])}

/ How much more than its window a read of this source reaches: the reference lookback before the window
/ (the spec's max_age plus the furthest look-back horizon) plus the horizon reach after it. What
/ `-max_read_span` adds to a window's width.
/ @return a timespan
/ @eg .qpipe.source.hdb_fx_markouts.read_margin[] >= 0D  ->  1b
.qpipe.source.hdb_fx_markouts.read_margin:{[]
    spec:.qpipe.transform.fx_markout_outputs.job_spec;
    lb:.qetl.source.reference_lookback[.qpipe.source.hdb_fx_markouts.source_name;spec`max_age;.qpipe.transform.fx_markout.lookback[spec]];
    lb+.qpipe.transform.markout_core.reach spec}

.qetl.source.define[.qpipe.source.hdb_fx_markouts.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`supporting`reference_read`batch_read`complete_through`ready`read_margin!
    (.qpipe.source.hdb_fx_markouts.source_name;`executions;.qpipe.source.hdb_fx_markouts.time_column;.qpipe.source.hdb_fx_markouts.row_key;.qpipe.source.hdb_fx_markouts.columns;.qpipe.source.hdb_fx_markouts.types;.qpipe.source.hdb_fx_markouts.query;.qpipe.source.hdb_fx_markouts.fixture;.qpipe.source.hdb_fx_markouts.tz;.qpipe.source.hdb_fx_markouts.supporting;.qpipe.source.hdb_fx_markouts.reference_read;.qpipe.source.hdb_fx_markouts.batch_read;.qpipe.source.hdb_fx_markouts.complete_through;.qpipe.source.hdb_fx_markouts.ready;.qpipe.source.hdb_fx_markouts.read_margin)];

\d .
