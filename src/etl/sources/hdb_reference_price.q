/ hdb_reference_price.q - reference prices, computed from the local HDB's market_data (.qpipe.source.hdb_reference_price, #3009).
/ .
/ The live job (reference_price) produces a definition's prices as books stream past, from a buffer that dies with its process: an
/ instant it was down for, or one before a definition existed, or one under a CHANGED definition (a new rule set is a new config_id)
/ is never priced. This is what its bounded twin reads instead: for each definition declared with .qetl.refprice.define, the prices
/ of every instant its rules produce in the window, computed by the same core (.qetl.refprice.rows) over a reader of the HDB.
/ .
/ MEMORY STAYS PROPORTIONAL TO THE INSTANTS PRODUCED. The books are never selected into this process: the book changes, the
/ trailing windows and the books at an instant are read where the partitions are memory-mapped (.qetl.mapped.win, mapped_windows.q;
/ .qetl.mapped.gather), by two bisections per (instant; venue) over the declared sort and by index, and what comes back is a price
/ per instant. No query here selects market_data with a where beyond the date, and none reads a ladder. The window rows of a
/ chunk are held while it is reduced - `cap` rows at a time, whatever the market's size.
/ .
/ The window is on the instant the price is FOR (`source_time`, which the row's `time` is set to here): a price is a row of the
/ instant, not of the moment it was stamped at the plant. Because the HDB is partitioned on the plant's receipt time, which can fall on the other side of a roll from a venue's stamp,
/ the query reads the dates the window maps to through the calendar in force, and a neighbor
/ partition only when its own range of the filter column reaches into the window (.qetl.io.partition_span, .qetl.io.hdb_dates): a lag of
/ either sign up to a day is found without being assumed, one beyond a day is missed, as the old blanket day missed it.
/ .
/ Live: export UQF_SOURCE_CRED_HDB_REFERENCE_PRICE=localhost:<hdb1's port> in the shell `uqs job backfill` runs from. Without it, the
/ fixture below is used. The definitions are the ones loaded in this process (.qetl.refprice.define).

\d .

.qpipe.source.hdb_reference_price.source_name:`hdb_reference_price

/ The columns this adapter RETURNS: the instant twice (`time`, which the worker's window is on, and `source_time`), then the price.
.qpipe.source.hdb_reference_price.columns:`time`source_time`sym`definition`bid`ask`mid`rule`config_id
.qpipe.source.hdb_reference_price.types:"ppssfffss"

/ The column the window is taken on.
.qpipe.source.hdb_reference_price.time_column:`time

/ A price is one (definition; instrument; instant): two rows of it are one price, the later written replacing the earlier.
.qpipe.source.hdb_reference_price.row_key:`definition`sym`source_time

/ The prices are stamped in UTC, as the sources' own stamps are; a definition's own zone only decides which rule an instant falls under.
.qpipe.source.hdb_reference_price.tz:`UTC

/ The definitions the target already holds prices of in a window: from the HDB process over IPC, or from its files given the
/ HDB's directory. A table never written holds none.
/ @param h a handle to the HDB, or its directory
/ @param range_from inclusive lower bound, on source_time
/ @param range_to exclusive upper bound
/ @return a symbol list
/ @eg .qpipe.source.hdb_reference_price.held_definitions[{`symbol$()};2026.09.18D00:00:00;2026.09.19D00:00:00]  ->  `symbol$()
.qpipe.source.hdb_reference_price.held_definitions:{[h;range_from;range_to]
    if[-11h=type h;
        / the read runs inside the trap: an HDB with no reference_price partition yet holds no definition
        :.[{[h;a;b] .qetl.source.local[h;{[read;a;b] distinct (read[`table`columns`time!(`reference_price;enlist `definition;`source_time);a;b])`definition};a;b]};
            (h;range_from;range_to);{[e] $[e like "*no partition of reference_price*"; `symbol$(); 'e]}]];
    .qetl.source.ipc_span[h;{[a;b;span;prune]
        if[not `reference_price in tables[]; :`symbol$()];
        ds:prune[`reference_price;`source_time;a;b;span];
        $[`date in cols reference_price;
          exec distinct definition from select definition from reference_price where date in ds, source_time>=a, source_time<b;
          exec distinct definition from reference_price where source_time>=a, source_time<b]};range_from;range_to]}

/ Refuse a window whose target holds prices of a definition this process has not loaded: the worker's `replace clears the whole
/ window, so it would delete those prices and the window would be claimed covered (#3519). `ready refuses a process that loaded none;
/ this refuses one that loaded only some, naming the rest.
/ @param h a handle to the HDB, or its directory
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the generic null when every definition held is loaded
/ @throws error naming the definitions held and not loaded
.qpipe.source.hdb_reference_price.require_defs_loaded:{[h;range_from;range_to]
    missing:.qpipe.source.hdb_reference_price.held_definitions[h;range_from;range_to] except key .qetl.refprice.defs;
    if[count missing;
        '"hdb_reference_price: the target holds prices of ",(", " sv string missing)," in the window, which no definition loaded in this process computes (.qetl.refprice.define) - a replace would delete them: load ",$[1=count missing;"that definition";"those definitions"],", then run again"];
    }

/ The prices of every defined reference for a window, computed where the partitions are mapped: on the HDB process over
/ IPC, or here from the HDB's files (#3488) - the same mapped readers either way (.qetl.source.hdb_call). Live: the
/ stack's HDB, shared by the sources that read it - UQF_SOURCE_CRED_HDB=localhost:<hdb1's port> or =/path/to/hdb, or
/ a row for `hdb` in sources.csv.
/ @param h a handle to the HDB process, or the HDB's directory
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return table time, source_time, sym, definition, bid, ask, mid, rule, config_id; empty when nothing is defined
/ @eg count .qpipe.source.hdb_reference_price.query[{value x};2026.09.17D00:00:00;2026.09.17D00:00:00]  ->  0
.qpipe.source.hdb_reference_price.query:{[h;range_from;range_to]
    / an empty window has no instants
    / (time is the instant the price is for, as the plant stamps it; amended in place, so no `from` names anything but a table)
    if[not range_to>range_from; e:.qetl.refprice.empty_rows[]; :.qpipe.source.hdb_reference_price.columns#@[e;`time;:;e`source_time]];
    .qpipe.source.hdb_reference_price.require_defs_loaded[h;range_from;range_to];
    reader:.qetl.refprice.hdb h;
    got:.qetl.refprice.empty_rows[],raze {[reader;f;t;name] .qetl.refprice.rows[name;reader;f;t]}[reader;range_from;range_to] each key .qetl.refprice.defs;
    .qpipe.source.hdb_reference_price.columns#@[got;`time;:;got`source_time]}

/ How far the HDB's books reach: a window ending at or before this has every book its prices are read from. A recorder that has not
/ landed any gives -0Wp, and a -0Wp bound means nothing is complete yet, so no window is planned.
/ @param h an open handle to the HDB
/ @return the exclusive instant through which the books are present
/ @eg .qpipe.source.hdb_reference_price.complete_through[{2026.09.17D10:00:25}]  ->  2026.09.17D10:00:25.000000000
.qpipe.source.hdb_reference_price.complete_through:{[h]
    .qetl.source.mapped_call[h;{[a] .qetl.mapped.newest a};enlist `order`market!(.qetl.mapped.market_order[];`)]}

/ Can this window be priced? The definitions are this process's (.qetl.refprice.define), not the HDB's: a process that loaded none prices
/ nothing, and the worker's `replace would then delete the live job's prices of the window. A LIVE window read while nothing is defined is
/ therefore not ready - nothing is published or claimed (#3264). The fixture stands in for the query, definitions included, so a fixture run
/ is never refused: its empty hours are a real answer.
/ @param batch the query's rows
/ @param range_from inclusive lower bound
/ @param range_to exclusive upper bound
/ @return the unmet requirements, as a list of strings; () when ready
/ @eg .qpipe.source.hdb_reference_price.ready[.qpipe.source.hdb_reference_price.fixture[];2026.09.18D00:00:00;2026.09.20D00:00:00]  ->  ()
.qpipe.source.hdb_reference_price.ready:{[batch;range_from;range_to]
    live:1b~@[.qetl.job.bounded.read_state[`hdb_reference_price_backfill;];`live;0b];
    $[live and 0=count .qetl.refprice.defs;
      enlist "no reference price is defined in this process (.qetl.refprice.define): load the definitions the prices are computed from, then run again";
      ()]}

/ Deterministic: three prices of one definition across a regime change - two events of the weekday rule on a Friday and the first
/ grid tick of the weekend rule on the Saturday - worked in tests/q/test_refprice.q.
/ @return the rows, as the HDB's reference_price holds them
/ @eg count .qpipe.source.hdb_reference_price.fixture[]  ->  3
.qpipe.source.hdb_reference_price.fixture:{[]
    ([] time:2026.09.18D23:59:58.000000000 2026.09.18D23:59:58.500000000 2026.09.19D00:00:00.000000000;
        source_time:2026.09.18D23:59:58.000000000 2026.09.18D23:59:58.500000000 2026.09.19D00:00:00.000000000;
        sym:3#`$"BTC-USDT"; definition:3#`btc_ref; bid:100 150 101f; ask:102 152 103f; mid:101 151 102f; rule:`r2`r2`r1;
        config_id:3#`refprice_fixture)}

/ Register on load, so the declaration and the implementation cannot drift.
.qetl.source.define[.qpipe.source.hdb_reference_price.source_name;
    `source`table_name`time_column`row_key`columns`types`query`fixture`tz`complete_through`ready`transports`shared_credential!
    (.qpipe.source.hdb_reference_price.source_name;`reference_price;.qpipe.source.hdb_reference_price.time_column;.qpipe.source.hdb_reference_price.row_key;.qpipe.source.hdb_reference_price.columns;.qpipe.source.hdb_reference_price.types;.qpipe.source.hdb_reference_price.query;.qpipe.source.hdb_reference_price.fixture;.qpipe.source.hdb_reference_price.tz;.qpipe.source.hdb_reference_price.complete_through;.qpipe.source.hdb_reference_price.ready;`ipc`local;`hdb)];

\d .
