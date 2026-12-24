/ databento_mbp10.q - Databento MBP-10 order-book records over ODBC
/ (.qpipe.source.databento_mbp10).
/ .
/ The first source in this tree reached through ODBC and carrying real market
/ data: Databento's MBP-10 schema (market by price, ten levels) for US
/ equities, loaded into DuckDB by scripts/dev/make_databento_duckdb.py. Each row
/ is one book event - an add, cancel or trade - with the book's top ten levels
/ on each side AFTER that event.
/ .
/ The credential, UQF_SOURCE_CRED_DATABENTO_MBP10, is an ODBC connection
/ string, e.g. "DRIVER=DuckDB;Database=/path/databento.duckdb;
/ access_mode=READ_ONLY". scripts/dev/odbc_rosetta.sh sets it up on macOS.
/ .
/ WHAT THE DRIVER GETS WRONG, AND THE QUERY FIXES
/ .
/   ts_event    KX's ODBC client returns a SQL timestamp as a q DATETIME -
/               milliseconds, as a float. Databento stamps nanoseconds, and a
/               datetime window column is exactly what the contract
/               refuses. So the
/               SQL selects epoch_ns(ts_event), a BIGINT, and the query turns
/               it back into a timestamp exactly.
/   size, *_sz  UINTEGER in DuckDB, which the driver hands over as a SIGNED
/               32-bit int: anything above 2,147,483,647 would come back
/               negative. Cast to BIGINT in the SQL.
/   sequence    the same, and more likely to reach it: it is a feed-wide
/               counter, not a per-symbol one.
/   symbol, action, side  arrive as strings; cast to symbols here.
/ .
/ The window bounds are compared as make_timestamp_ns(<epoch ns>), not by
/ applying epoch_ns() to the column: a function on the column stops DuckDB
/ skipping row groups by their min/max, so every window would scan every row.

\d .

.qpipe.source.databento_mbp10.source_name:`databento_mbp10

/ "00".."09", Databento's level suffixes.
.qpipe.source.databento_mbp10.levels:{-2#"0",string x} each til 10

/ Per level: bid price, bid size, ask price, ask size. Counts (bid_ct_*)
/ are not read - nothing downstream uses them (columns are what you READ).
.qpipe.source.databento_mbp10.level_fields:raze {`$("bid_px_";"bid_sz_";"ask_px_";"ask_sz_"),\:x} each .qpipe.source.databento_mbp10.levels

.qpipe.source.databento_mbp10.columns:`ts_event`symbol`action`side`price`size`sequence,.qpipe.source.databento_mbp10.level_fields
.qpipe.source.databento_mbp10.types:"psssfjj",raze 10#enlist "fjfj"

.qpipe.source.databento_mbp10.table_name:`mbp10
.qpipe.source.databento_mbp10.time_column:`ts_event

/ NOT Databento's documented key, and deliberately said so. (symbol,
/ ts_event, sequence) is the obvious candidate and is not unique - one event
/ can emit several records, and 1,557,920 of the 46,038,453 rows loaded
/ share it. Adding action, side, price and size made every row distinct in
/ that load (2026-09-17). An observation about this data, then, not a
/ guarantee from the vendor: re-check it on a new extract before relying on
/ it to deduplicate.
.qpipe.source.databento_mbp10.row_key:`symbol`ts_event`sequence`action`side`price`size

.qpipe.source.databento_mbp10.tz:`UTC
.qpipe.source.databento_mbp10.transport:`odbc

/ What UQF_SOURCE_CRED_DATABENTO_MBP10 looks like. Declared rather than
/ left to the per-transport default, which is a networked-database string:
/ DuckDB is embedded, so this is a file path and a mode, with no host, user
/ or password to supply.
.qpipe.source.databento_mbp10.credential_example:"DRIVER=DuckDB;Database=/path/databento.duckdb;access_mode=READ_ONLY"

/ Private: the SQL expression selecting each field, in `columns` order.
/ @private
.qpipe.source.databento_mbp10.select_list:{[]
    exprs:{[f]
        s:string f;
        $[f=`ts_event; "epoch_ns(ts_event) AS ts_event";
          (f in `size`sequence) or s like "*_sz_*"; "CAST(",s," AS BIGINT) AS ",s;
          s]} each .qpipe.source.databento_mbp10.columns;
    ", " sv exprs}

/ Private: the driver's table in the declared types.
/ @private
.qpipe.source.databento_mbp10.adapt:{[raw]
    t:update ts_event:1970.01.01D00:00+ts_event from raw;
    t:@[t;`symbol`action`side;{`$x}];
    `ts_event`symbol`action`side`price`size`sequence xcols t}

/ One window of records, half-open [range_from;range_to) on ts_event,
/ built through .qetl.io.odbc's one escape function and returned in the
/ declared types. Ordered so a window is the same table on every fetch.
/ @param h an ODBC handle from .qetl.io.odbc.open
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the records in the window, in the contract's shape
.qpipe.source.databento_mbp10.query:{[h;range_from;range_to]
    sql:"SELECT ",.qpipe.source.databento_mbp10.select_list[]," FROM mbp10",
        " WHERE ts_event >= ",.qetl.io.odbc.duckdb_timestamp[range_from],
        " AND ts_event < ",.qetl.io.odbc.duckdb_timestamp[range_to],
        " ORDER BY symbol, ts_event, sequence";
    .qpipe.source.databento_mbp10.adapt[.qetl.io.odbc.run_sql[h;sql]]}

/ Private: one fixture row's ten levels, flattened in level_fields order.
/ Prices step one cent away from the touch per level, sizes by 100.
/ @private
.qpipe.source.databento_mbp10.fixture_levels:{[bid;ask;sz] raze {[bid;ask;sz;i] (bid-(0.01*i);sz+(100*i);ask+(0.01*i);sz+(100*i))}[bid;ask;sz] each til 10}

/ Four records for two symbols, taken from the shape of the real data: an
/ add on each side and a trade, with the touch moving between them.
.qpipe.source.databento_mbp10.fixture:{[]
    base:([] ts_event:2026.02.25D14:30:00.016039462 2026.02.25D14:30:00.024566996 2026.02.25D14:30:00.003676482 2026.02.25D14:30:01.000000000;
        symbol:`AAPL`AAPL`META`META;
        action:`A`T`A`C;
        side:`B`N`A`A;
        price:271.2 271.65 643.48 643.48;
        size:200 21 10 10;
        sequence:28151775 28158778 29559422 29563793);
    lv:flip .qpipe.source.databento_mbp10.level_fields!raze each flip (.qpipe.source.databento_mbp10.fixture_levels[271.45;271.66;500];.qpipe.source.databento_mbp10.fixture_levels[271.45;271.66;479];.qpipe.source.databento_mbp10.fixture_levels[642;643.;100];.qpipe.source.databento_mbp10.fixture_levels[642;643.01;100]);
    base,'lv}

/ The physical table, as the live check reads it (#1077): the same names the
/ query reads, but the driver's types, not the adapter's. A DOUBLE reaches q
/ as a float (measured on duckdb_deals' driver), so prices are typed; an
/ empty TIMESTAMP reports as a date, strings as general and UINTEGER sizes as
/ 32-bit ints, so those are general - their types the output contract's to
/ check after `adapt`. Without this the live check failed a correctly
/ configured source at `schema`.
.qpipe.source.databento_mbp10.raw:enlist[.qpipe.source.databento_mbp10.table_name]!enlist flip .qpipe.source.databento_mbp10.columns!{$[x="f"; `float$(); ()]} each .qpipe.source.databento_mbp10.types

.qetl.source.define[.qpipe.source.databento_mbp10.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`transport`credential_example`raw!
    (.qpipe.source.databento_mbp10.source_name;.qpipe.source.databento_mbp10.table_name;.qpipe.source.databento_mbp10.time_column;.qpipe.source.databento_mbp10.row_key;.qpipe.source.databento_mbp10.columns;.qpipe.source.databento_mbp10.types;.qpipe.source.databento_mbp10.query;.qpipe.source.databento_mbp10.fixture;.qpipe.source.databento_mbp10.tz;.qpipe.source.databento_mbp10.transport;.qpipe.source.databento_mbp10.credential_example;.qpipe.source.databento_mbp10.raw)];


/ --- the eq_orderbook transform ---------------------------------------------
/ The shared MBP-10 fold used by the live job (eq_orderbook.q) and the backfill
/ (eq_orderbook_backfill.q). The source contract and worked example belong to the
/ transform, independently of either job lifecycle.
/ .
/ It sits in the source's own file because both jobs already reach this file
/ (each reads the source), and a bundle's file is placed by what it declares: a
/ transform has no directory of its own to be installed into. It was
/ transforms/eq_orderbook.q while the tree held it.

/ The source contract, as the empty table the transform reads.
.qpipe.transform.eq_orderbook.contract:flip .qpipe.source.databento_mbp10.columns!{[c] c$()} each .qpipe.source.databento_mbp10.types

/ The plant's own shape, `time` kept: a backfill has no receipt time, so the
/ event time is what it writes (see to_book). Derived, not copied (#1360).
.qpipe.transform.eq_orderbook.book:.qetl.plant.shape `eq_orderbook

/ Private: one side and quantity's ten level columns, as a vector per row.
/ `flip` over the columns rather than `each` over rows: one pass per column.
/ @private
.qpipe.transform.eq_orderbook.fold:{[batch;prefix] flip batch `$prefix,/:.qpipe.source.databento_mbp10.levels}

/ Private: one side's ten sizes per row, null where the level's price is undefined. Databento pads an empty level's size
/ with 0, and the live feed handler sends it null (databento_streamer.py _level, and eq_orderbook.q's contract: "UNDEF_PRICE
/ and a null size"): a backfill read the 0 from the HDB, so a thin book had sizes of 0 in history and null live, and an
/ average over sizes differed by the same.
/ @private
.qpipe.transform.eq_orderbook.fold_sizes:{[batch;side]
    / per level, whole columns at a time: about four times faster than the same over each row's ten
    flip {[b;s;l] ?[null b `$s,"_px_",l;0N;b `$s,"_sz_",l]}[batch;side] each .qpipe.source.databento_mbp10.levels}

/ Fold Databento's per-level columns into level-0-first vectors.
/ .
/ The output is eq_orderbook's plant shape, column for column (#1076):
/ `ts_event` is the venue's clock, and so is `time` - which the live job
/ drops, since the tickerplant stamps its own receipt time, and which a
/ backfill keeps: history has no receipt time, so the event time is the only
/ honest one, and it is what partitions the row. Live and historical
/ partitions then carry the same columns, and ts_event means the same thing
/ in both. symbol is renamed sym; everything else passes through. An empty
/ batch yields a typed empty book - flip over ten empty columns would
/ otherwise give a list with no rows to type.
/ @param batch MBP-10 records in the source contract's shape
/ @return one book row per record
.qpipe.transform.eq_orderbook.to_book:{[batch]
    if[0=count batch; :.qpipe.transform.eq_orderbook.book];
    ([] time:batch`ts_event; sym:batch`symbol; ts_event:batch`ts_event; action:batch`action; side:batch`side;
        price:batch`price; size:batch`size; sequence:batch`sequence;
        bid_prices:.qpipe.transform.eq_orderbook.fold[batch;"bid_px_"]; bid_sizes:.qpipe.transform.eq_orderbook.fold_sizes[batch;"bid"];
        ask_prices:.qpipe.transform.eq_orderbook.fold[batch;"ask_px_"]; ask_sizes:.qpipe.transform.eq_orderbook.fold_sizes[batch;"ask"])}

/ The example is the source's own fixture, and the expected book is written
/ out: the fixture's levels step one cent from the touch and 100 in size.
.qpipe.transform.eq_orderbook.example_book:{[]
    f:.qpipe.source.databento_mbp10.fixture[];
    px:{[touch;dir] touch+(dir*0.01*til 10)};
    sz:{[s] s+(100*til 10)};
    ([] time:f`ts_event; sym:`AAPL`AAPL`META`META; ts_event:f`ts_event; action:`A`T`A`C; side:`B`N`A`A;
        price:271.2 271.65 643.48 643.48; size:200 21 10 10; sequence:28151775 28158778 29559422 29563793;
        bid_prices:(px[271.45;-1];px[271.45;-1];px[642f;-1];px[642f;-1]);
        bid_sizes:(sz 500;sz 479;sz 100;sz 100);
        ask_prices:(px[271.66;1];px[271.66;1];px[643f;1];px[643.01;1]);
        ask_sizes:(sz 500;sz 479;sz 100;sz 100))}

.qetl.transform.define[`eq_orderbook;`inputs`output`fn`examples!(
    enlist[`batch]!enlist .qpipe.transform.eq_orderbook.contract;
    .qpipe.transform.eq_orderbook.book;
    .qpipe.transform.eq_orderbook.to_book;
    enlist `inputs`expected!(enlist[`batch]!enlist .qpipe.source.databento_mbp10.fixture[];.qpipe.transform.eq_orderbook.example_book[]))];


\d .
